package controller

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"maps"
	"net"
	"net/http"
	"slices"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
)

const (
	verifyPending = "Pending"
	verifyPassed  = "Passed"
	verifyFailed  = "Failed"
	// How long a workload may take to restart, and how long the check may keep failing after it
	restartPatience = 15 * time.Minute
	verifyPatience  = 5 * time.Minute
	verifyAgain     = 10 * time.Minute
	fingerprintKey  = "homecloud-operator-fingerprint"
)

// ExpiringCredentialReconciler tracks when credentials expire, and restarts what uses them.
type ExpiringCredentialReconciler struct {
	*Shared
	Now func() time.Time
	// Runs a command in a pod and returns what it prints
	Exec func(ctx context.Context, pod *corev1.Pod, container, command string) (string, error)
	// The public address of the home connection
	HomeAddress func(ctx context.Context) (string, error)
}

func (r *ExpiringCredentialReconciler) SetupWithManager(mgr ctrl.Manager) error {
	ofSecret := func(ctx context.Context, secret client.Object) []reconcile.Request {
		list := &v1alpha1.ExpiringCredentialList{}
		if r.List(ctx, list, client.InNamespace(secret.GetNamespace())) != nil {
			return nil
		}
		var requests []reconcile.Request
		for i := range list.Items {
			c := &list.Items[i]
			if c.Spec.SecretName == secret.GetName() || dateName(c) == secret.GetName() {
				requests = append(requests, reconcile.Request{NamespacedName: client.ObjectKeyFromObject(c)})
			}
		}
		return requests
	}
	return ctrl.NewControllerManagedBy(mgr).
		For(&v1alpha1.ExpiringCredential{}).
		Watches(&corev1.Secret{}, handler.EnqueueRequestsFromMapFunc(ofSecret)).
		Complete(r)
}

func (r *ExpiringCredentialReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	credential := &v1alpha1.ExpiringCredential{}
	// Not from memory, which may be a moment old. Then something would happen twice
	if err := r.Direct.Get(ctx, req.NamespacedName, credential); err != nil || credential.DeletionTimestamp != nil {
		return ctrl.Result{}, client.IgnoreNotFound(err)
	}
	dateErr := r.trackDate(ctx, credential)
	restartErr := r.restart(ctx, credential)
	if restartErr != nil {
		return ctrl.Result{}, errors.Join(dateErr, restartErr)
	}
	again, err := r.verify(ctx, credential)
	if again == 0 {
		again = time.Hour
	}
	if err := errors.Join(dateErr, err); err != nil {
		return ctrl.Result{}, err
	}
	return ctrl.Result{RequeueAfter: again}, nil
}

// ----------------------------------------------------------------------------------- Date

func dateName(c *v1alpha1.ExpiringCredential) string { return c.Name + "-changed" }

// The date the password last changed. That is empty until it changes for the first time. The
// date of the last edit is no use, since a new name or note counts as an edit too.
const dateTemplate = `{{ $item := (.item | fromJson).data }}{{ with $item.login.passwordRevisionDate }}{{ . }}{{ else }}{{ $item.creationDate }}{{ end }}`

// ensureDate asks External Secrets for the date. The CLI that serves the vault has no login, so
// only External Secrets may talk to it, and only the date leaves it.
func (r *ExpiringCredentialReconciler) ensureDate(ctx context.Context, c *v1alpha1.ExpiringCredential) error {
	external := newUnstructured("external-secrets.io", "v1", "ExternalSecret")
	external.SetNamespace(c.Namespace)
	external.SetName(dateName(c))
	if c.Spec.VaultItem == "" || c.Spec.Lifetime == "" {
		return r.remove(ctx, c, external)
	}
	return r.ensure(ctx, c, external, func() error {
		// One at a time, because External Secrets fills in more settings around these
		for path, value := range map[string]any{
			"refreshInterval":              "15m",
			"secretStoreRef.kind":          "ClusterSecretStore",
			"secretStoreRef.name":          r.Config.VaultItemStore,
			"target.name":                  dateName(c),
			"target.template.data.changed": dateTemplate,
		} {
			if err := unstructured.SetNestedField(external.Object, value, append([]string{"spec"}, strings.Split(path, ".")...)...); err != nil {
				return err
			}
		}
		data, _, _ := unstructured.NestedSlice(external.Object, "spec", "data")
		if len(data) == 1 {
			if entry, ok := data[0].(map[string]any); ok {
				if ref, ok := entry["remoteRef"].(map[string]any); ok && ref["key"] == c.Spec.VaultItem {
					return nil
				}
			}
		}
		return unstructured.SetNestedField(external.Object, []any{map[string]any{
			"secretKey": "item", "remoteRef": map[string]any{"key": c.Spec.VaultItem},
		}}, "spec", "data")
	})
}

// expiry returns when it changed and when it expires. Both are nil if it does not expire.
func (r *ExpiringCredentialReconciler) expiry(ctx context.Context, c *v1alpha1.ExpiringCredential) (*metav1.Time, *metav1.Time, error) {
	if c.Spec.Expires != "" {
		date, err := time.Parse(time.DateOnly, c.Spec.Expires)
		return nil, &metav1.Time{Time: date}, err
	}
	if c.Spec.Lifetime == "" {
		return nil, nil, nil
	}
	lifetime, err := c.Spec.Lifetime.Parse()
	if err != nil {
		return nil, nil, err
	}
	secret := &corev1.Secret{}
	if err := r.Get(ctx, client.ObjectKey{Namespace: c.Namespace, Name: dateName(c)}, secret); err != nil {
		if apierrors.IsNotFound(err) {
			return nil, nil, fmt.Errorf("External Secrets has not read the date of %s yet", c.Spec.VaultItem)
		}
		return nil, nil, err
	}
	changed, err := time.Parse(time.RFC3339, strings.TrimSpace(string(secret.Data["changed"])))
	if err != nil {
		return nil, nil, fmt.Errorf("Vaultwarden has no date for %s", c.Spec.VaultItem)
	}
	return &metav1.Time{Time: changed}, &metav1.Time{Time: changed.Add(lifetime)}, nil
}

func (r *ExpiringCredentialReconciler) trackDate(ctx context.Context, c *v1alpha1.ExpiringCredential) error {
	err := r.ensureDate(ctx, c)
	if meta.IsNoMatchError(err) && c.Spec.Lifetime == "" {
		err = nil
	}
	changed, expires, dateErr := r.expiry(ctx, c)
	if err == nil {
		err = dateErr
	}
	statusErr := updateStatus(ctx, r.Client, c, func(c *v1alpha1.ExpiringCredential) {
		// A date that cannot be read now is still right until the item changes
		if err == nil {
			c.Status.ChangedAt, c.Status.ExpiresAt = changed, expires
		}
		if c.Spec.Lifetime == "" && c.Spec.Expires == "" {
			c.Status.ExpiresAt = nil
			meta.RemoveStatusCondition(&c.Status.Conditions, "ExpiryKnown")
			return
		}
		setCondition(&c.Status.Conditions, c.Generation, condition("ExpiryKnown", "Read", err, "The date it expires is known"))
	})
	// The date arrives by itself, and the watch on its secret notices. So this is not an error
	return statusErr
}

// -------------------------------------------------------------------------------- Restart

// fingerprint is keyed, so that nobody can guess a weak password by trying it against the status.
func (r *ExpiringCredentialReconciler) fingerprint(ctx context.Context, secret *corev1.Secret) (string, error) {
	store := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Namespace: r.Config.Namespace, Name: fingerprintKey, Labels: labels()}}
	err := r.Direct.Get(ctx, client.ObjectKeyFromObject(store), store)
	if apierrors.IsNotFound(err) {
		key := make([]byte, 32)
		_, _ = rand.Read(key)
		store.Data = map[string][]byte{"key": key}
		err = r.Create(ctx, store)
	}
	if err != nil {
		return "", err
	}
	key := store.Data["key"]
	id := sha256.Sum256(key)
	sum := hmac.New(sha256.New, key)
	for _, name := range slices.Sorted(maps.Keys(secret.Data)) {
		fmt.Fprintf(sum, "%d:%s=%d:", len(name), name, len(secret.Data[name]))
		sum.Write(secret.Data[name])
	}
	return hex.EncodeToString(id[:4]) + "-" + hex.EncodeToString(sum.Sum(nil)[:16]), nil
}

// changed tells whether the secret is a different one. With another key nothing can be compared.
func changed(before, after string) bool {
	oldKey, _, _ := strings.Cut(before, "-")
	newKey, _, _ := strings.Cut(after, "-")
	return before != "" && oldKey == newKey && before != after
}

func (r *ExpiringCredentialReconciler) restart(ctx context.Context, c *v1alpha1.ExpiringCredential) error {
	if c.Spec.SecretName == "" {
		return nil
	}
	secret := &corev1.Secret{}
	err := r.Get(ctx, client.ObjectKey{Namespace: c.Namespace, Name: c.Spec.SecretName}, secret)
	if apierrors.IsNotFound(err) {
		return updateStatus(ctx, r.Client, c, func(c *v1alpha1.ExpiringCredential) {
			setCondition(&c.Status.Conditions, c.Generation, condition("UpToDate", "", fmt.Errorf("the secret %s does not exist yet", c.Spec.SecretName), ""))
		})
	}
	if err != nil {
		return err
	}
	fingerprint, err := r.fingerprint(ctx, secret)
	if err != nil {
		return err
	}
	restart := changed(c.Status.Fingerprint, fingerprint)
	if restart {
		// Setting the same value again does nothing, so this can stop halfway and start over
		var problems []error
		for _, ref := range c.Spec.Restart {
			w, err := r.workload(ctx, c.Namespace, ref)
			if err == nil {
				patch := client.MergeFrom(w.DeepCopyObject().(client.Object))
				if w.template.Annotations == nil {
					w.template.Annotations = map[string]string{}
				}
				w.template.Annotations[prefix+"credential-"+c.Name] = fingerprint
				err = r.Patch(ctx, w.Object, patch)
			}
			if err != nil {
				problems = append(problems, fmt.Errorf("%s: %w", ref, err))
			}
		}
		if err := errors.Join(problems...); err != nil {
			return errors.Join(err, updateStatus(ctx, r.Client, c, func(c *v1alpha1.ExpiringCredential) {
				setCondition(&c.Status.Conditions, c.Generation, condition("UpToDate", "", err, ""))
			}))
		}
		log.FromContext(ctx).Info("Restarted what uses a credential that changed", "restarted", len(c.Spec.Restart))
	}
	return updateStatus(ctx, r.Client, c, func(c *v1alpha1.ExpiringCredential) {
		c.Status.Fingerprint = fingerprint
		if restart && len(c.Spec.Restart) > 0 {
			c.Status.RestartedAt = &metav1.Time{Time: r.Now()}
			if c.Spec.Verify != nil {
				c.Status.Verified = verifyPending
			}
		}
		setCondition(&c.Status.Conditions, c.Generation, condition("UpToDate", "Read", nil, "Everything that uses it has the newest one"))
	})
}

// --------------------------------------------------------------------------------- Verify

// verify returns when to look again, or 0 when there is nothing left to do.
func (r *ExpiringCredentialReconciler) verify(ctx context.Context, c *v1alpha1.ExpiringCredential) (time.Duration, error) {
	if c.Spec.Verify == nil {
		return 0, updateStatus(ctx, r.Client, c, func(c *v1alpha1.ExpiringCredential) {
			c.Status.Verified, c.Status.VerifiedAt = "", nil
			meta.RemoveStatusCondition(&c.Status.Conditions, "Verified")
		})
	}
	if c.Status.Verified == verifyPassed {
		return 0, nil
	}
	since := c.CreationTimestamp.Time
	if c.Status.RestartedAt != nil {
		since = c.Status.RestartedAt.Time
	}
	waited := r.Now().Sub(since)

	w, err := r.workload(ctx, c.Namespace, c.Spec.Restart[0])
	patience := verifyPatience
	if err == nil && !w.rolledOut {
		err, patience = fmt.Errorf("%s has not finished starting", c.Spec.Restart[0]), restartPatience
	}
	if err == nil {
		err = r.check(ctx, c, w)
	}
	result, again := verifyPassed, time.Duration(0)
	if err != nil {
		result, again = verifyPending, 15*time.Second
		// The address is only looked up to compare. Not knowing it says nothing about the key
		if waited > patience && !errors.Is(err, errHomeAddress) {
			result, again = verifyFailed, verifyAgain
		} else if waited > patience {
			again = verifyAgain
		}
	}
	return again, updateStatus(ctx, r.Client, c, func(c *v1alpha1.ExpiringCredential) {
		if result != c.Status.Verified && result != verifyPending {
			c.Status.VerifiedAt = &metav1.Time{Time: r.Now()}
		}
		c.Status.Verified = result
		setCondition(&c.Status.Conditions, c.Generation, condition("Verified", "Passed", err, "The check after the restart passed"))
	})
}

var errHomeAddress = errors.New("cannot find out the address of the home connection")

func (r *ExpiringCredentialReconciler) check(ctx context.Context, c *v1alpha1.ExpiringCredential, w workload) error {
	unwanted := c.Spec.Verify.MustNotEqual
	if unwanted == v1alpha1.HomeAddress {
		address, err := r.HomeAddress(ctx)
		if err != nil {
			return fmt.Errorf("%w: %w", errHomeAddress, err)
		}
		unwanted = address
	}
	pod, err := r.runningPod(ctx, w)
	if err != nil {
		return err
	}
	container := c.Spec.Verify.Container
	if container == "" {
		container = pod.Spec.Containers[0].Name
	}
	ctx, cancel := context.WithTimeout(ctx, 45*time.Second)
	defer cancel()
	output, err := r.Exec(ctx, pod, container, c.Spec.Verify.Exec)
	if err != nil {
		return fmt.Errorf("the check failed: %w", err)
	}
	output = strings.TrimSpace(output)
	switch {
	case unwanted == "":
		return nil
	case output == unwanted:
		return errors.New("the check printed what it must not")
	case c.Spec.Verify.MustNotEqual == v1alpha1.HomeAddress && net.ParseIP(output) == nil:
		return errors.New("the check did not print an address")
	}
	return nil
}

// FindHomeAddress asks a website which address this comes from.
func FindHomeAddress(urls []string) func(context.Context) (string, error) {
	httpClient := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{Proxy: nil}}
	return func(ctx context.Context) (string, error) {
		problem := errors.New("no website to ask")
		for _, url := range urls {
			request, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
			if err != nil {
				return "", err
			}
			response, err := httpClient.Do(request)
			if err != nil {
				problem = err
				continue
			}
			body, err := io.ReadAll(io.LimitReader(response.Body, 200))
			_ = response.Body.Close()
			address := strings.TrimSpace(string(body))
			if err == nil && response.StatusCode == http.StatusOK && net.ParseIP(address) != nil {
				return address, nil
			}
			problem = fmt.Errorf("%s answered %s", request.URL.Host, response.Status)
		}
		return "", problem
	}
}
