// Package v1alpha1 has the custom resources of HomeCloud.
//
// None of them has a "Ready" condition or an observedGeneration in its status. Flux waits for
// those after each deployment, so one service that is down would hold up the chart it came with.
// +kubebuilder:object:generate=true
// +groupName=homecloud.internal
package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
)

var (
	GroupVersion = schema.GroupVersion{Group: "homecloud.internal", Version: "v1alpha1"}

	SchemeBuilder = runtime.NewSchemeBuilder(func(scheme *runtime.Scheme) error {
		metav1.AddToGroupVersion(scheme, GroupVersion)
		return nil
	})

	AddToScheme = SchemeBuilder.AddToScheme
)
