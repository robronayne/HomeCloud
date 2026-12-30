package v1alpha1

import (
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

const (
	BudgetOK      = "OK"
	BudgetOver    = "OverSoftLimit"
	BudgetStopped = "Stopped"
	BudgetUnknown = "Unknown"
	BudgetInvalid = "Invalid"
)

// VolumeBudgetSpec limits a claim, since local-path does not.
// +kubebuilder:validation:XValidation:rule="!has(self.stop) || has(self.hardLimit)",message="stop needs a hardLimit"
type VolumeBudgetSpec struct {
	// The claim, in this namespace.
	// +kubebuilder:validation:MinLength=1
	ClaimName string `json:"claimName"`
	// Above this you get an alert.
	SoftLimit resource.Quantity `json:"softLimit"`
	// At this, the service is scaled to zero. It starts again by itself once the claim is below
	// the soft limit. Without it, there is only the alert.
	HardLimit *resource.Quantity `json:"hardLimit,omitempty"`
	// What to scale to zero. The default is every Deployment and StatefulSet that uses the claim.
	Stop []Workload `json:"stop,omitempty"`
}

type VolumeBudgetStatus struct {
	// OK, OverSoftLimit, Stopped, Unknown or Invalid.
	Phase string `json:"phase,omitempty"`
	// What the files take up on the card.
	Used       string       `json:"used,omitempty"`
	Node       string       `json:"node,omitempty"`
	MeasuredAt *metav1.Time `json:"measuredAt,omitempty"`
	// What this has scaled to zero.
	Stopped []string `json:"stopped,omitempty"`
	// Measured and WithinLimits.
	// +listType=map
	// +listMapKey=type
	Conditions []metav1.Condition `json:"conditions,omitempty"`
}

// VolumeBudget protects the microSD card that a claim is on.
// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:shortName=vb
// +kubebuilder:printcolumn:name="Used",type=string,JSONPath=`.status.used`
// +kubebuilder:printcolumn:name="Soft",type=string,JSONPath=`.spec.softLimit`
// +kubebuilder:printcolumn:name="Hard",type=string,JSONPath=`.spec.hardLimit`
// +kubebuilder:printcolumn:name="Phase",type=string,JSONPath=`.status.phase`
// +kubebuilder:printcolumn:name="Node",type=string,JSONPath=`.status.node`
type VolumeBudget struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   VolumeBudgetSpec   `json:"spec"`
	Status VolumeBudgetStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type VolumeBudgetList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []VolumeBudget `json:"items"`
}

func init() { register(&VolumeBudget{}, &VolumeBudgetList{}) }
