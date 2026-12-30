package controller

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
)

func httpRequest(t *testing.T) *http.Request {
	return httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", nil)
}

func TestCredentialRestartsAndVerifies(t *testing.T) {
	ctx, clock := context.Background(), now
	credential := &v1alpha1.ExpiringCredential{
		ObjectMeta: metav1.ObjectMeta{Namespace: "vpn", Name: "protonvpn", UID: "1", CreationTimestamp: metav1.Time{Time: now}},
		Spec: v1alpha1.ExpiringCredentialSpec{
			SecretName: "key", Restart: []v1alpha1.Workload{{Kind: "Deployment", Name: "gluetun"}},
			Verify: &v1alpha1.Verify{Exec: "get address", MustNotEqual: v1alpha1.HomeAddress},
		},
	}
	secret := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Namespace: "vpn", Name: "key"}, Data: map[string][]byte{"key": []byte("old")}}
	gluetun := deploymentWith("gluetun", "", 1)
	gluetun.Namespace = "vpn"
	gluetun.Status = appsv1.DeploymentStatus{Replicas: 1, UpdatedReplicas: 1, AvailableReplicas: 1}
	pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Namespace: "vpn", Name: "gluetun-1", Labels: map[string]string{"app": "gluetun"}}}
	pod.Spec.Containers = []corev1.Container{{Name: "gluetun"}}
	pod.Status.Conditions = []corev1.PodCondition{{Type: corev1.PodReady, Status: corev1.ConditionTrue}}

	s := cluster(t, credential, secret, gluetun, pod)
	printed, home, homeErr := "198.51.100.7\n", "203.0.113.9", error(nil)
	r := &ExpiringCredentialReconciler{Shared: s, Now: func() time.Time { return clock },
		Exec: func(_ context.Context, _ *corev1.Pod, container, _ string) (string, error) {
			if container != "gluetun" {
				t.Errorf("the check ran in %q", container)
			}
			return printed, nil
		},
		HomeAddress: func(context.Context) (string, error) { return home, homeErr },
	}
	reconcile := func() v1alpha1.ExpiringCredentialStatus {
		t.Helper()
		if _, err := r.Reconcile(ctx, request(credential)); err != nil {
			t.Fatal(err)
		}
		return get(t, s, credential).Status
	}
	restarts := func() string {
		return get(t, s, gluetun).Spec.Template.Annotations[prefix+"credential-protonvpn"]
	}

	if status := reconcile(); status.Verified != verifyPassed || restarts() != "" {
		t.Fatalf("the first look restarted it (%q), or the check is %s", restarts(), status.Verified)
	}

	// A label or note does not change the key
	secret = get(t, s, secret)
	secret.Labels = map[string]string{"new": "label"}
	_ = s.Update(ctx, secret)
	if reconcile(); restarts() != "" {
		t.Fatal("it restarted without a new key")
	}

	secret.Data["key"] = []byte("new")
	_ = s.Update(ctx, secret)
	printed = home
	if status := reconcile(); restarts() == "" || status.Verified != verifyPending || status.RestartedAt == nil {
		t.Fatalf("after a new key: restarted %q, check %s", restarts(), status.Verified)
	}
	clock = clock.Add(verifyPatience + time.Minute)
	if status := reconcile(); status.Verified != verifyFailed {
		t.Fatalf("the home address counts as %s", status.Verified)
	}
	printed = "not an address"
	if status := reconcile(); status.Verified != verifyFailed {
		t.Fatalf("an answer that is no address counts as %s", status.Verified)
	}
	printed = "198.51.100.8"
	if status := reconcile(); status.Verified != verifyPassed {
		t.Fatalf("another address counts as %s", status.Verified)
	}

	// Not knowing the home address says nothing about the key
	secret = get(t, s, secret)
	secret.Data["key"] = []byte("newer")
	_ = s.Update(ctx, secret)
	homeErr = errors.New("offline")
	reconcile()
	clock = clock.Add(time.Hour)
	if status := reconcile(); status.Verified != verifyPending {
		t.Fatalf("without the home address the check is %s", status.Verified)
	}
}

func TestChanged(t *testing.T) {
	for _, test := range []struct {
		before, after string
		want          bool
	}{{"", "a-1", false}, {"a-1", "a-1", false}, {"a-1", "a-2", true}, {"a-1", "b-2", false}} {
		if changed(test.before, test.after) != test.want {
			t.Errorf("changed(%q, %q) is not %v", test.before, test.after, test.want)
		}
	}
}

func TestExpiry(t *testing.T) {
	c := &v1alpha1.ExpiringCredential{ObjectMeta: metav1.ObjectMeta{Namespace: "vpn", Name: "vm"}, Spec: v1alpha1.ExpiringCredentialSpec{VaultItem: "item", Lifetime: "365d"}}
	date := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Namespace: "vpn", Name: "vm-changed"}, Data: map[string][]byte{"changed": []byte("2026-12-27T21:14:03.120Z")}}
	r := &ExpiringCredentialReconciler{Shared: cluster(t, date)}
	_, expires, err := r.expiry(context.Background(), c)
	if err != nil || expires.Format(time.DateOnly) != "2027-12-27" {
		t.Errorf("it expires on %v (%v)", expires, err)
	}
	r = &ExpiringCredentialReconciler{Shared: cluster(t)}
	if _, _, err := r.expiry(context.Background(), c); err == nil {
		t.Error("a date that was never read is not an error")
	}
	c.Spec = v1alpha1.ExpiringCredentialSpec{Expires: "2027-03-01"}
	if _, expires, err := r.expiry(context.Background(), c); err != nil || expires.Format(time.DateOnly) != "2027-03-01" {
		t.Errorf("a fixed date became %v (%v)", expires, err)
	}
}
