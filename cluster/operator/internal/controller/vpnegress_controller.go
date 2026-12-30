package controller

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	networkingv1 "k8s.io/api/networking/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	"sigs.k8s.io/controller-runtime/pkg/log"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/probe"
)

const (
	// What charts refer to, for the proxy settings
	proxyConfigMap = "vpn-proxy"
	lockdownPolicy = "vpn-egress"
	runLabel       = prefix + "egress-test"
	runPatience    = 5 * time.Minute
	// After a test that says nothing, such as while the internet is down
	retryTest = 15 * time.Minute
	// How often to look whether Cilium changed
	egressInterval = 5 * time.Minute
)

// VpnEgressReconciler locks namespaces down, and looks for leaks.
type VpnEgressReconciler struct {
	*Shared
	Now func() time.Time
	// Reaches the internet from this pod, which is not locked down
	Control func(ctx context.Context) bool

	// Only one namespace is tested at a time, to go easy on the Pis
	lock    sync.Mutex
	testing client.ObjectKey
	since   time.Time
}

func (r *VpnEgressReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&v1alpha1.VpnEgress{}).
		Owns(&networkingv1.NetworkPolicy{}).
		Complete(r)
}

func (r *VpnEgressReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	egress := &v1alpha1.VpnEgress{}
	// Not from memory, which may be a moment old. Then something would happen twice
	if err := r.Direct.Get(ctx, req.NamespacedName, egress); err != nil || egress.DeletionTimestamp != nil {
		r.release(req.NamespacedName)
		return ctrl.Result{}, client.IgnoreNotFound(err)
	}
	policyErr := r.ensurePolicy(ctx, egress)
	proxyErr := r.ensureProxy(ctx, egress)
	err := updateStatus(ctx, r.Client, egress, func(e *v1alpha1.VpnEgress) {
		setCondition(&e.Status.Conditions, e.Generation, condition("LockedDown", "Created", policyErr, "Pods reach only the allowed addresses"))
		setCondition(&e.Status.Conditions, e.Generation, condition("ProxyConfigured", "Created", proxyErr, "Pods can take the proxy from the ConfigMap "+proxyConfigMap))
	})
	if err := errors.Join(policyErr, proxyErr, err); err != nil {
		return ctrl.Result{}, err
	}
	if egress.Status.Run != nil {
		return r.finishTest(ctx, egress)
	}
	return r.startTest(ctx, egress)
}

func (r *VpnEgressReconciler) cidrs(egress *v1alpha1.VpnEgress) []string {
	if len(egress.Spec.AllowedCIDRs) > 0 {
		return egress.Spec.AllowedCIDRs
	}
	return r.Config.Egress.AllowedCIDRs
}

func (r *VpnEgressReconciler) ensurePolicy(ctx context.Context, egress *v1alpha1.VpnEgress) error {
	policy := &networkingv1.NetworkPolicy{ObjectMeta: metav1.ObjectMeta{Namespace: egress.Namespace, Name: lockdownPolicy}}
	return r.ensure(ctx, egress, policy, func() error {
		var to []networkingv1.NetworkPolicyPeer
		for _, cidr := range r.cidrs(egress) {
			to = append(to, networkingv1.NetworkPolicyPeer{IPBlock: &networkingv1.IPBlock{CIDR: cidr}})
		}
		// No addresses must mean that nothing is allowed. An empty "to" allows everything
		var rules []networkingv1.NetworkPolicyEgressRule
		if len(to) > 0 {
			rules = []networkingv1.NetworkPolicyEgressRule{{To: to}}
		}
		policy.Spec = networkingv1.NetworkPolicySpec{
			PodSelector: metav1.LabelSelector{},
			PolicyTypes: []networkingv1.PolicyType{networkingv1.PolicyTypeEgress},
			Egress:      rules,
		}
		return nil
	})
}

func (r *VpnEgressReconciler) ensureProxy(ctx context.Context, egress *v1alpha1.VpnEgress) error {
	object := &corev1.ConfigMap{ObjectMeta: metav1.ObjectMeta{Namespace: egress.Namespace, Name: proxyConfigMap}}
	return r.ensure(ctx, egress, object, func() error {
		direct := append([]string{"localhost", "127.0.0.1"}, r.cidrs(egress)...)
		object.Data = map[string]string{
			"HTTP_PROXY":  r.Config.Egress.ProxyURL,
			"HTTPS_PROXY": r.Config.Egress.ProxyURL,
			"NO_PROXY":    strings.Join(append(direct, ".svc", ".svc.cluster.local"), ","),
		}
		return nil
	})
}

// LockedDown is an error until every namespace has its policy. The operator is not ready before
// that, so Flux does not touch what depends on it.
func (r *VpnEgressReconciler) LockedDown() func(*http.Request) error {
	var done bool
	var lock sync.Mutex
	return func(request *http.Request) error {
		lock.Lock()
		defer lock.Unlock()
		if done {
			return nil
		}
		list := &v1alpha1.VpnEgressList{}
		if err := r.List(request.Context(), list); err != nil {
			return err
		}
		for i := range list.Items {
			policy := &networkingv1.NetworkPolicy{}
			if err := r.Get(request.Context(), client.ObjectKey{Namespace: list.Items[i].Namespace, Name: lockdownPolicy}, policy); err != nil {
				return err
			}
		}
		done = true
		return nil
	}
}

// ----------------------------------------------------------------------------------- Test

// subject is what a test result is about. A different one needs a new test.
func (r *VpnEgressReconciler) subject(ctx context.Context, egress *v1alpha1.VpnEgress) (string, error) {
	text := fmt.Sprintf("generation %d", egress.Generation)
	cilium := &appsv1.DaemonSet{}
	err := r.Get(ctx, client.ObjectKey{Namespace: r.Config.Egress.Cilium.Namespace, Name: r.Config.Egress.Cilium.Name}, cilium)
	if apierrors.IsNotFound(err) {
		return text + ", no Cilium", nil
	}
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%s, Cilium %d", text, cilium.Generation), nil
}

func (r *VpnEgressReconciler) due(egress *v1alpha1.VpnEgress, subject string) (time.Duration, error) {
	every, err := egress.Spec.Test.Every.Parse()
	if err != nil {
		return 0, err
	}
	if every == 0 {
		every = 6 * time.Hour
	}
	if egress.Status.TestedAt == nil || egress.Status.Tested != subject {
		return 0, nil
	}
	if egress.Status.Result != v1alpha1.EgressSafe {
		every = min(every, retryTest)
	}
	return max(0, egress.Status.TestedAt.Add(every).Sub(r.Now())), nil
}

// take is true if this namespace may be tested now.
func (r *VpnEgressReconciler) take(key client.ObjectKey) bool {
	r.lock.Lock()
	defer r.lock.Unlock()
	if r.testing != (client.ObjectKey{}) && r.testing != key && r.Now().Sub(r.since) < 2*runPatience {
		return false
	}
	r.testing, r.since = key, r.Now()
	return true
}

func (r *VpnEgressReconciler) release(key client.ObjectKey) {
	r.lock.Lock()
	defer r.lock.Unlock()
	if r.testing == key {
		r.testing = client.ObjectKey{}
	}
}

func (r *VpnEgressReconciler) startTest(ctx context.Context, egress *v1alpha1.VpnEgress) (ctrl.Result, error) {
	subject, err := r.subject(ctx, egress)
	if err != nil {
		return ctrl.Result{}, err
	}
	wait, err := r.due(egress, subject)
	if err != nil {
		return ctrl.Result{}, err
	}
	if wait > 0 {
		return ctrl.Result{RequeueAfter: min(wait, egressInterval)}, nil
	}
	key := client.ObjectKeyFromObject(egress)
	if !r.take(key) {
		return ctrl.Result{RequeueAfter: 10 * time.Second}, nil
	}
	id := make([]byte, 4)
	_, _ = rand.Read(id)
	run := &v1alpha1.EgressRun{ID: hex.EncodeToString(id), StartedAt: metav1.Time{Time: r.Now()}}
	// First the status, so that a restart of the operator finds the pods again
	if err := updateStatus(ctx, r.Client, egress, func(e *v1alpha1.VpnEgress) {
		e.Status.Run = run
		e.Status.Tested = subject
	}); err != nil {
		r.release(key)
		return ctrl.Result{}, err
	}
	var problems []error
	for i := range max(egress.Spec.Test.Pods, 1) {
		pod := r.testPod(egress, run.ID, int(i))
		if err := controllerutil.SetControllerReference(egress, pod, r.Scheme()); err != nil {
			return ctrl.Result{}, err
		}
		if err := r.Create(ctx, pod); err != nil {
			problems = append(problems, err)
		}
	}
	if err := errors.Join(problems...); err != nil {
		// The test ends as inconclusive, which says so in the status
		log.FromContext(ctx).Error(err, "Cannot create every test pod")
	}
	return ctrl.Result{RequeueAfter: 15 * time.Second}, nil
}

func (r *VpnEgressReconciler) testPod(egress *v1alpha1.VpnEgress, id string, number int) *corev1.Pod {
	yes, no, user, grace, deadline := true, false, int64(65532), int64(1), int64(120)
	name := fmt.Sprintf("vpn-test-%s-%d", id, number)
	inside := "gluetun.vpn.svc.cluster.local:8888"
	if proxy, err := url.Parse(r.Config.Egress.ProxyURL); err == nil && proxy.Host != "" {
		inside = proxy.Host
	}
	return &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Namespace: egress.Namespace, Name: name,
			Labels: map[string]string{
				"app.kubernetes.io/managed-by": managedBy,
				"app.kubernetes.io/name":       "vpn-test",
				runLabel:                       id,
				// Gives each pod an identity of its own in Cilium. Whether a leak lets a pod
				// through depends on the number of its identity
				prefix + "identity": name,
			},
		},
		Spec: corev1.PodSpec{
			RestartPolicy:                 corev1.RestartPolicyNever,
			AutomountServiceAccountToken:  &no,
			EnableServiceLinks:            &no,
			TerminationGracePeriodSeconds: &grace,
			ActiveDeadlineSeconds:         &deadline,
			SecurityContext: &corev1.PodSecurityContext{
				RunAsNonRoot: &yes, RunAsUser: &user, RunAsGroup: &user,
				SeccompProfile: &corev1.SeccompProfile{Type: corev1.SeccompProfileTypeRuntimeDefault},
			},
			// On as many Pis as possible, since each enforces the rules itself
			TopologySpreadConstraints: []corev1.TopologySpreadConstraint{{
				MaxSkew: 1, TopologyKey: corev1.LabelHostname, WhenUnsatisfiable: corev1.ScheduleAnyway,
				LabelSelector: &metav1.LabelSelector{MatchLabels: map[string]string{runLabel: id}},
			}},
			Containers: []corev1.Container{{
				Name: "test", Image: r.Config.Image, ImagePullPolicy: corev1.PullIfNotPresent,
				Args: []string{"probe", "--inside=" + inside, "--targets=" + strings.Join(r.Config.Egress.Targets, ",")},
				Resources: corev1.ResourceRequirements{
					Requests: corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("5m"), corev1.ResourceMemory: resource.MustParse("16Mi")},
					Limits:   corev1.ResourceList{corev1.ResourceMemory: resource.MustParse("48Mi")},
				},
				SecurityContext: &corev1.SecurityContext{
					AllowPrivilegeEscalation: &no, RunAsNonRoot: &yes,
					Capabilities: &corev1.Capabilities{Drop: []corev1.Capability{"ALL"}},
				},
			}},
		},
	}
}

func (r *VpnEgressReconciler) finishTest(ctx context.Context, egress *v1alpha1.VpnEgress) (ctrl.Result, error) {
	key := client.ObjectKeyFromObject(egress)
	run := egress.Status.Run
	r.take(key)
	pods := &corev1.PodList{}
	if err := r.Direct.List(ctx, pods, client.InNamespace(egress.Namespace), client.MatchingLabels{runLabel: run.ID}); err != nil {
		return ctrl.Result{}, err
	}
	wanted := int(max(egress.Spec.Test.Pods, 1))
	results := readResults(pods.Items)
	finished := 0
	for _, pod := range pods.Items {
		if pod.Status.Phase == corev1.PodSucceeded || pod.Status.Phase == corev1.PodFailed {
			finished++
		}
	}
	if finished < wanted && r.Now().Sub(run.StartedAt.Time) < runPatience {
		return ctrl.Result{RequeueAfter: 5 * time.Second}, nil
	}

	result, leaks, message := judge(results, wanted, r.Control(ctx))
	if result == v1alpha1.EgressLeak {
		log.FromContext(ctx).Error(nil, "Pods reached the internet without the VPN", "namespace", egress.Namespace, "result", message)
	}
	if err := updateStatus(ctx, r.Client, egress, func(e *v1alpha1.VpnEgress) {
		now := &metav1.Time{Time: r.Now()}
		e.Status.Run = nil
		e.Status.TestedAt = now
		// A leak stays a leak until a test shows that it is gone
		if result == v1alpha1.EgressInconclusive && e.Status.Result == v1alpha1.EgressLeak {
			return
		}
		e.Status.Result = result
		e.Status.Leaks = fmt.Sprintf("%d/%d", leaks, len(results))
		status := metav1.Condition{Type: "NoLeak", Status: metav1.ConditionTrue, Reason: result, Message: message}
		switch result {
		case v1alpha1.EgressLeak:
			status.Status = metav1.ConditionFalse
		case v1alpha1.EgressInconclusive:
			status.Status = metav1.ConditionUnknown
		}
		if result != v1alpha1.EgressInconclusive {
			e.Status.AnsweredAt = now
		}
		setCondition(&e.Status.Conditions, e.Generation, status)
	}); err != nil {
		return ctrl.Result{}, err
	}
	r.release(key)
	var problems []error
	for i := range pods.Items {
		problems = append(problems, client.IgnoreNotFound(r.Delete(ctx, &pods.Items[i])))
	}
	if err := errors.Join(problems...); err != nil {
		return ctrl.Result{}, err
	}
	return ctrl.Result{RequeueAfter: egressInterval}, nil
}

func readResults(pods []corev1.Pod) []probe.Result {
	var results []probe.Result
	for _, pod := range pods {
		for _, status := range pod.Status.ContainerStatuses {
			var result probe.Result
			if status.State.Terminated != nil && json.Unmarshal([]byte(status.State.Terminated.Message), &result) == nil {
				results = append(results, result)
			}
		}
	}
	return results
}

// judge turns the answers of the pods into a result. Not reaching the internet only counts if
// the pod's own network worked, and if the internet could be reached at all.
func judge(results []probe.Result, wanted int, internet bool) (string, int, string) {
	leaks, blocked := 0, 0
	var reached []string
	for _, result := range results {
		switch {
		case len(result.Reached) > 0:
			leaks++
			reached = append(reached, result.Reached...)
		case result.Network:
			blocked++
		}
	}
	slices.Sort(reached)
	switch {
	case leaks > 0:
		return v1alpha1.EgressLeak, leaks, fmt.Sprintf("%d of %d pods reached the internet without the VPN: %s", leaks, wanted, strings.Join(slices.Compact(reached), ", "))
	case !internet:
		return v1alpha1.EgressInconclusive, 0, "the internet cannot be reached at all, so this says nothing"
	case blocked < wanted:
		return v1alpha1.EgressInconclusive, 0, fmt.Sprintf("only %d of %d pods could reach the VPN gateway, so the rest say nothing", blocked, wanted)
	}
	return v1alpha1.EgressSafe, 0, fmt.Sprintf("none of %d pods reached the internet without the VPN", wanted)
}
