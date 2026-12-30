package controller

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	networkingv1 "k8s.io/api/networking/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/probe"
)

func TestJudge(t *testing.T) {
	blocked, broken, leaked := probe.Result{Network: true}, probe.Result{}, probe.Result{Network: true, Reached: []string{"tcp 1.1.1.1:443"}}
	for _, test := range []struct {
		name     string
		results  []probe.Result
		internet bool
		want     string
	}{
		{"all blocked", []probe.Result{blocked, blocked, blocked}, true, v1alpha1.EgressSafe},
		{"one of three leaks", []probe.Result{blocked, leaked, blocked}, true, v1alpha1.EgressLeak},
		{"a leak counts even if the operator is offline", []probe.Result{leaked}, false, v1alpha1.EgressLeak},
		{"the internet is down", []probe.Result{blocked, blocked, blocked}, false, v1alpha1.EgressInconclusive},
		{"a pod without a network proves nothing", []probe.Result{blocked, broken, blocked}, true, v1alpha1.EgressInconclusive},
		{"a pod never answered", []probe.Result{blocked, blocked}, true, v1alpha1.EgressInconclusive},
		{"nothing answered", nil, true, v1alpha1.EgressInconclusive},
	} {
		if got, _, message := judge(test.results, 3, test.internet); got != test.want {
			t.Errorf("%s: %s (%s), not %s", test.name, got, message, test.want)
		}
	}
}

func TestVpnEgressLifecycle(t *testing.T) {
	ctx, clock := context.Background(), now
	egress := &v1alpha1.VpnEgress{ObjectMeta: metav1.ObjectMeta{Namespace: "apps", Name: "vpn", UID: "1"}}
	egress.Spec.Test = v1alpha1.EgressTest{Every: "6h", Pods: 6}
	s := cluster(t, egress)
	r := &VpnEgressReconciler{Shared: s, Now: func() time.Time { return clock }, Control: func(context.Context) bool { return true }}

	reconcile := func() {
		t.Helper()
		if _, err := r.Reconcile(ctx, request(egress)); err != nil {
			t.Fatal(err)
		}
	}
	pods := func() []corev1.Pod {
		list := &corev1.PodList{}
		if err := s.List(ctx, list, client.InNamespace("apps")); err != nil {
			t.Fatal(err)
		}
		return list.Items
	}
	finish := func(result probe.Result) {
		data, _ := json.Marshal(result)
		for _, pod := range pods() {
			pod.Status.Phase = corev1.PodSucceeded
			pod.Status.ContainerStatuses = []corev1.ContainerStatus{{State: corev1.ContainerState{Terminated: &corev1.ContainerStateTerminated{Message: string(data)}}}}
			if err := s.Status().Update(ctx, &pod); err != nil {
				t.Fatal(err)
			}
		}
	}

	reconcile()
	policy := get(t, s, &networkingv1.NetworkPolicy{ObjectMeta: metav1.ObjectMeta{Namespace: "apps", Name: lockdownPolicy}})
	if len(policy.Spec.Egress) != 1 || len(policy.Spec.Egress[0].To) != 2 || policy.Spec.PolicyTypes[0] != networkingv1.PolicyTypeEgress {
		t.Fatalf("the policy is wrong: %+v", policy.Spec)
	}
	identities := map[string]bool{}
	for _, pod := range pods() {
		identities[pod.Labels[prefix+"identity"]] = true
	}
	if len(identities) != 6 {
		t.Fatalf("%d pods with labels of their own, not 6", len(identities))
	}

	finish(probe.Result{Network: true, Reached: []string{"tcp 1.1.1.1:443"}})
	reconcile()
	if got := get(t, s, egress).Status; got.Result != v1alpha1.EgressLeak || got.Leaks != "6/6" {
		t.Fatalf("a leak is reported as %s %s", got.Result, got.Leaks)
	}
	if left := len(pods()); left != 0 {
		t.Errorf("%d test pods were left behind", left)
	}

	// A test that says nothing must not end the alert about the leak
	clock = clock.Add(retryTest + time.Minute)
	reconcile()
	finish(probe.Result{})
	reconcile()
	if got := get(t, s, egress).Status.Result; got != v1alpha1.EgressLeak {
		t.Errorf("an inconclusive test changed a leak to %s", got)
	}

	clock = clock.Add(retryTest + time.Minute)
	reconcile()
	finish(probe.Result{Network: true})
	reconcile()
	if got := get(t, s, egress).Status; got.Result != v1alpha1.EgressSafe {
		t.Errorf("a safe test is reported as %s", got.Result)
	}
	reconcile()
	if len(pods()) != 0 {
		t.Error("it tested again right after a test")
	}
}

func TestLockdownWithoutAddressesAllowsNothing(t *testing.T) {
	egress := &v1alpha1.VpnEgress{ObjectMeta: metav1.ObjectMeta{Namespace: "apps", Name: "vpn", UID: "1"}}
	s := cluster(t, egress)
	s.Config.Egress.AllowedCIDRs = nil
	r := &VpnEgressReconciler{Shared: s}
	if err := r.ensurePolicy(context.Background(), egress); err != nil {
		t.Fatal(err)
	}
	policy := get(t, s, &networkingv1.NetworkPolicy{ObjectMeta: metav1.ObjectMeta{Namespace: "apps", Name: lockdownPolicy}})
	if len(policy.Spec.Egress) != 0 {
		t.Error("an empty list of addresses allows something")
	}
}

func TestReadyOnlyWhenLockedDown(t *testing.T) {
	egress := &v1alpha1.VpnEgress{ObjectMeta: metav1.ObjectMeta{Namespace: "apps", Name: "vpn", UID: "1"}}
	r := &VpnEgressReconciler{Shared: cluster(t, egress)}
	ready := r.LockedDown()
	req := httpRequest(t)
	if ready(req) == nil {
		t.Error("it is ready without the policy")
	}
	if err := r.ensurePolicy(context.Background(), egress); err != nil {
		t.Fatal(err)
	}
	if err := ready(req); err != nil {
		t.Error(err)
	}
}
