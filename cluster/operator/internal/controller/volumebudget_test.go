package controller

import (
	"context"
	"errors"
	"testing"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/volumes"
)

const mib = int64(1 << 20)

func deploymentWith(name, claim string, replicas int32) *appsv1.Deployment {
	d := &appsv1.Deployment{ObjectMeta: metav1.ObjectMeta{Namespace: "monitoring", Name: name}}
	d.Spec.Replicas = &replicas
	d.Spec.Selector = &metav1.LabelSelector{MatchLabels: map[string]string{"app": name}}
	if claim != "" {
		d.Spec.Template.Spec.Volumes = []corev1.Volume{{Name: "data", VolumeSource: corev1.VolumeSource{
			PersistentVolumeClaim: &corev1.PersistentVolumeClaimVolumeSource{ClaimName: claim},
		}}}
	}
	return d
}

func TestVolumeBudgetStopsAndStarts(t *testing.T) {
	hard := resource.MustParse("200Mi")
	budget := &v1alpha1.VolumeBudget{
		ObjectMeta: metav1.ObjectMeta{Namespace: "monitoring", Name: "loki"},
		Spec:       v1alpha1.VolumeBudgetSpec{ClaimName: "loki", SoftLimit: resource.MustParse("100Mi"), HardLimit: &hard},
	}
	claim := &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{Namespace: "monitoring", Name: "loki"}}
	claim.Spec.VolumeName = "pvc-1"
	s := cluster(t, budget, claim, deploymentWith("loki", "loki", 2), deploymentWith("grafana", "grafana", 1))
	var size int64
	var age time.Duration
	var problem error
	r := &VolumeBudgetReconciler{Shared: s, Now: func() time.Time { return now }, Measure: func(context.Context) (map[string]Measurement, error) {
		if problem != nil {
			return nil, problem
		}
		return map[string]Measurement{"pvc-1": {Size: volumes.Size{Bytes: size, MeasuredAt: now.Add(-age)}, Node: "worker1"}}, nil
	}}
	// In this order, because it depends on what happened before
	for _, step := range []struct {
		name     string
		size     int64
		age      time.Duration
		err      error
		phase    string
		replicas int32
	}{
		{"small", 50 * mib, 0, nil, v1alpha1.BudgetOK, 2},
		{"over the soft limit", 150 * mib, 0, nil, v1alpha1.BudgetOver, 2},
		{"over the hard limit, but measured long ago", 300 * mib, time.Hour, nil, v1alpha1.BudgetUnknown, 2},
		{"no agent answers", 300 * mib, 0, errors.New("no answer"), v1alpha1.BudgetUnknown, 2},
		{"at the hard limit", 200 * mib, 0, nil, v1alpha1.BudgetStopped, 0},
		{"between the limits it stays stopped", 150 * mib, 0, nil, v1alpha1.BudgetStopped, 0},
		{"it stays stopped while nobody knows the size", 0, 0, errors.New("no answer"), v1alpha1.BudgetUnknown, 0},
		{"below the soft limit it starts with as many as before", 99 * mib, 0, nil, v1alpha1.BudgetOK, 2},
	} {
		size, age, problem = step.size, step.age, step.err
		if _, err := r.Reconcile(context.Background(), request(budget)); err != nil {
			t.Fatalf("%s: %v", step.name, err)
		}
		if got := get(t, s, budget).Status.Phase; got != step.phase {
			t.Errorf("%s: phase is %s, not %s", step.name, got, step.phase)
		}
		if got := *get(t, s, deploymentWith("loki", "", 1)).Spec.Replicas; got != step.replicas {
			t.Errorf("%s: %d replicas, not %d", step.name, got, step.replicas)
		}
		if got := *get(t, s, deploymentWith("grafana", "", 1)).Spec.Replicas; got != 1 {
			t.Errorf("%s: another service was changed", step.name)
		}
	}

	// Deleting the budget must not leave the service stopped
	size, problem = 300*mib, nil
	if _, err := r.Reconcile(context.Background(), request(budget)); err != nil {
		t.Fatal(err)
	}
	if err := s.Delete(context.Background(), budget); err != nil {
		t.Fatal(err)
	}
	if _, err := r.Reconcile(context.Background(), request(budget)); err != nil {
		t.Fatal(err)
	}
	if got := *get(t, s, deploymentWith("loki", "", 1)).Spec.Replicas; got != 2 {
		t.Errorf("%d replicas after the budget was deleted, not 2", got)
	}
}

func TestDecideNeedsSensibleLimits(t *testing.T) {
	hard := resource.MustParse("50Mi")
	budget := &v1alpha1.VolumeBudget{Spec: v1alpha1.VolumeBudgetSpec{SoftLimit: resource.MustParse("100Mi"), HardLimit: &hard}}
	if got := decide(budget, Measurement{Size: volumes.Size{Bytes: 500 * mib}}, nil); got != v1alpha1.BudgetInvalid {
		t.Errorf("a hard limit below the soft limit is %s", got)
	}
	budget.Spec.HardLimit = nil
	if got := decide(budget, Measurement{Size: volumes.Size{Bytes: 500 * mib}}, nil); got != v1alpha1.BudgetOver {
		t.Errorf("without a hard limit it is %s", got)
	}
}
