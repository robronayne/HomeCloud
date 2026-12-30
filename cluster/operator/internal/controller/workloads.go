package controller

import (
	"context"
	"fmt"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
)

// workload has the parts that a Deployment, StatefulSet and DaemonSet share.
type workload struct {
	client.Object
	template *corev1.PodTemplateSpec
	selector *metav1.LabelSelector
	replicas **int32
	// Whether every pod runs the newest version
	rolledOut bool
}

func describe(object client.Object) workload {
	switch o := object.(type) {
	case *appsv1.Deployment:
		wanted := valueOr(o.Spec.Replicas, 1)
		return workload{o, &o.Spec.Template, o.Spec.Selector, &o.Spec.Replicas,
			o.Status.ObservedGeneration >= o.Generation && o.Status.UpdatedReplicas == wanted &&
				o.Status.Replicas == wanted && o.Status.AvailableReplicas == wanted}
	case *appsv1.StatefulSet:
		wanted := valueOr(o.Spec.Replicas, 1)
		return workload{o, &o.Spec.Template, o.Spec.Selector, &o.Spec.Replicas,
			o.Status.ObservedGeneration >= o.Generation && o.Status.UpdatedReplicas == wanted && o.Status.AvailableReplicas == wanted}
	case *appsv1.DaemonSet:
		return workload{o, &o.Spec.Template, o.Spec.Selector, nil,
			o.Status.ObservedGeneration >= o.Generation && o.Status.UpdatedNumberScheduled == o.Status.DesiredNumberScheduled &&
				o.Status.NumberAvailable == o.Status.DesiredNumberScheduled}
	}
	panic(fmt.Sprintf("%T is not a workload", object))
}

func valueOr[T any](pointer *T, fallback T) T {
	if pointer == nil {
		return fallback
	}
	return *pointer
}

func (s *Shared) workload(ctx context.Context, namespace string, ref v1alpha1.Workload) (workload, error) {
	var object client.Object
	switch ref.Kind {
	case "StatefulSet":
		object = &appsv1.StatefulSet{}
	case "DaemonSet":
		object = &appsv1.DaemonSet{}
	default:
		object = &appsv1.Deployment{}
	}
	if err := s.Get(ctx, client.ObjectKey{Namespace: namespace, Name: ref.Name}, object); err != nil {
		return workload{}, err
	}
	// The one in memory is shared, so never change it
	return describe(object.DeepCopyObject().(client.Object)), nil
}

// runningPod finds a pod of a workload that is ready.
func (s *Shared) runningPod(ctx context.Context, w workload) (*corev1.Pod, error) {
	selector, err := metav1.LabelSelectorAsSelector(w.selector)
	if err != nil {
		return nil, err
	}
	pods := &corev1.PodList{}
	if err := s.Direct.List(ctx, pods, client.InNamespace(w.GetNamespace()), client.MatchingLabelsSelector{Selector: selector}); err != nil {
		return nil, err
	}
	for i := range pods.Items {
		pod := &pods.Items[i]
		if pod.DeletionTimestamp != nil {
			continue
		}
		for _, c := range pod.Status.Conditions {
			if c.Type == corev1.PodReady && c.Status == corev1.ConditionTrue {
				return pod, nil
			}
		}
	}
	return nil, fmt.Errorf("no pod of %s is ready", w.GetName())
}
