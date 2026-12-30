package v1alpha1

import metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

const (
	WindowScheduled = "Scheduled"
	WindowOpen      = "Open"
	WindowClosed    = "Closed"
	WindowInvalid   = "Invalid"
)

// MaintenanceWindowSpec names the machines you are about to work on, and for how long.
type MaintenanceWindowSpec struct {
	// The Pis, such as worker1. Their alerts are silenced while the window is open.
	// +kubebuilder:validation:MinItems=1
	// +kubebuilder:validation:MaxItems=20
	// +kubebuilder:validation:items:Pattern=`^[a-z0-9]([-a-z0-9]*[a-z0-9])?$`
	// +listType=set
	Machines []string `json:"machines"`
	// When it opens, as 2027-01-03T03:00:00-08:00. The default is right away.
	Start *metav1.Time `json:"start,omitempty"`
	// How long it stays open. Delete the window to end it early.
	Duration Duration `json:"duration"`
	// Included in the message to your phone.
	Reason string `json:"reason,omitempty"`
	// Leaves the scheduled workflows running.
	KeepWorkflows bool `json:"keepWorkflows,omitempty"`
	// Leaves the image updates of Flux running.
	KeepImageUpdates bool `json:"keepImageUpdates,omitempty"`
}

type MaintenanceWindowStatus struct {
	// Scheduled, Open, Closed or Invalid.
	Phase    string       `json:"phase,omitempty"`
	OpensAt  *metav1.Time `json:"opensAt,omitempty"`
	ClosesAt *metav1.Time `json:"closesAt,omitempty"`
	// The silences in Alertmanager.
	Silences []string `json:"silences,omitempty"`
	// Whether your phone was told about the start and the end.
	StartAnnounced bool `json:"startAnnounced,omitempty"`
	EndAnnounced   bool `json:"endAnnounced,omitempty"`
	// Silenced, Paused and Announced.
	// +listType=map
	// +listMapKey=type
	Conditions []metav1.Condition `json:"conditions,omitempty"`
}

// MaintenanceWindow is a time in which alerts about some machines are expected.
// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:scope=Cluster,shortName=mw
// +kubebuilder:printcolumn:name="Machines",type=string,JSONPath=`.spec.machines`
// +kubebuilder:printcolumn:name="Phase",type=string,JSONPath=`.status.phase`
// +kubebuilder:printcolumn:name="Opens",type=string,JSONPath=`.status.opensAt`
// +kubebuilder:printcolumn:name="Closes",type=string,JSONPath=`.status.closesAt`
type MaintenanceWindow struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   MaintenanceWindowSpec   `json:"spec"`
	Status MaintenanceWindowStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type MaintenanceWindowList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []MaintenanceWindow `json:"items"`
}

func init() { register(&MaintenanceWindow{}, &MaintenanceWindowList{}) }
