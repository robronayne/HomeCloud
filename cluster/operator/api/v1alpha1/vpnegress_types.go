package v1alpha1

import metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

const (
	EgressSafe         = "Safe"
	EgressLeak         = "Leak"
	EgressInconclusive = "Inconclusive"
)

// VpnEgressSpec lets the pods of this namespace reach the internet only through the VPN.
type VpnEgressSpec struct {
	// What pods can reach directly. The default is the cluster and the Pis.
	// +kubebuilder:validation:items:Pattern=`^[0-9.]+/[0-9]+$`
	AllowedCIDRs []string `json:"allowedCidrs,omitempty"`
	// +kubebuilder:default={}
	Test EgressTest `json:"test,omitempty"`
}

type EgressTest struct {
	// How often to look for a leak. It also runs after a change here, or to Cilium.
	// +kubebuilder:default="6h"
	Every Duration `json:"every,omitempty"`
	// How many pods try at the same time, each with labels of its own. One is not enough: a
	// mistake in Cilium let through only about half of all pods.
	// +kubebuilder:validation:Minimum=1
	// +kubebuilder:validation:Maximum=20
	// +kubebuilder:default=6
	Pods int32 `json:"pods,omitempty"`
}

type EgressRun struct {
	ID        string      `json:"id"`
	StartedAt metav1.Time `json:"startedAt"`
}

type VpnEgressStatus struct {
	// The last test: Safe, Leak or Inconclusive.
	Result string `json:"result,omitempty"`
	// How many pods reached the internet without the VPN, as in 0/6.
	Leaks    string       `json:"leaks,omitempty"`
	TestedAt *metav1.Time `json:"testedAt,omitempty"`
	// The last test that gave an answer.
	AnsweredAt *metav1.Time `json:"answeredAt,omitempty"`
	// What was tested: the settings here, and the version of Cilium.
	Tested string `json:"tested,omitempty"`
	// The test that is running now.
	Run *EgressRun `json:"run,omitempty"`
	// LockedDown and NoLeak.
	// +listType=map
	// +listMapKey=type
	Conditions []metav1.Condition `json:"conditions,omitempty"`
}

// VpnEgress keeps a namespace behind the VPN, and keeps testing that it is.
// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:shortName=vpn
// +kubebuilder:printcolumn:name="Locked",type=string,JSONPath=`.status.conditions[?(@.type=="LockedDown")].status`
// +kubebuilder:printcolumn:name="Result",type=string,JSONPath=`.status.result`
// +kubebuilder:printcolumn:name="Leaks",type=string,JSONPath=`.status.leaks`
// +kubebuilder:printcolumn:name="Tested",type=date,JSONPath=`.status.testedAt`
type VpnEgress struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   VpnEgressSpec   `json:"spec"`
	Status VpnEgressStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type VpnEgressList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []VpnEgress `json:"items"`
}

func init() { register(&VpnEgress{}, &VpnEgressList{}) }
