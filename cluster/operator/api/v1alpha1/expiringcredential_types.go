package v1alpha1

import metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

// ExpiringCredentialSpec has everything there is to know about a password or key: how long it
// lasts, what to restart when it changes, and how to tell that the new one works.
// +kubebuilder:validation:XValidation:rule="has(self.secretName) || has(self.vaultItem) || has(self.expires)",message="set secretName, vaultItem or expires"
// +kubebuilder:validation:XValidation:rule="!has(self.lifetime) || has(self.vaultItem)",message="lifetime needs vaultItem, which is where the date comes from"
// +kubebuilder:validation:XValidation:rule="!(has(self.lifetime) && has(self.expires))",message="set lifetime or expires, not both"
// +kubebuilder:validation:XValidation:rule="!has(self.restart) || has(self.secretName)",message="restart needs secretName"
// +kubebuilder:validation:XValidation:rule="!has(self.verify) || (has(self.restart) && size(self.restart) > 0)",message="verify runs in the first workload under restart"
type ExpiringCredentialSpec struct {
	// What alerts call it, such as "ProtonVPN key of the cluster". The default is the name.
	DisplayName string `json:"displayName,omitempty"`
	// The Kubernetes secret that holds it, in this namespace.
	SecretName string `json:"secretName,omitempty"`
	// The Vaultwarden item it comes from. Only the date its password last changed is read.
	VaultItem string `json:"vaultItem,omitempty"`
	// How long it lasts after the password of the item was last changed.
	Lifetime Duration `json:"lifetime,omitempty"`
	// The day it expires, as 2027-12-31, for something that is not in Vaultwarden.
	// +kubebuilder:validation:Pattern=`^[0-9]{4}-[0-9]{2}-[0-9]{2}$`
	Expires string `json:"expires,omitempty"`
	// How long before it expires to send an alert.
	// +kubebuilder:default="30d"
	RemindBefore Duration `json:"remindBefore,omitempty"`
	// What to restart when the secret changes.
	Restart []Workload `json:"restart,omitempty"`
	// Runs after the restart, and once when this is first created.
	Verify *Verify `json:"verify,omitempty"`
	// The steps to replace it, as a path in this repository.
	Runbook string `json:"runbook,omitempty"`
	// What the alert says beside the runbook, such as what stops and where to get a new one.
	Help string `json:"help,omitempty"`
}

// HomeAddress as mustNotEqual stands for the public address of the home connection.
const HomeAddress = "homeAddress"

// Verify is a command that shows whether the new credential works.
type Verify struct {
	// Runs with "sh -c" in the first workload under restart. It has to succeed.
	// +kubebuilder:validation:MinLength=1
	Exec string `json:"exec"`
	// The container to run it in. The default is the first one.
	Container string `json:"container,omitempty"`
	// What it must not print. homeAddress is the public address of the home connection, and
	// what is printed must then be an address too.
	MustNotEqual string `json:"mustNotEqual,omitempty"`
}

type ExpiringCredentialStatus struct {
	// When the password of the Vaultwarden item last changed.
	ChangedAt *metav1.Time `json:"changedAt,omitempty"`
	ExpiresAt *metav1.Time `json:"expiresAt,omitempty"`
	// A keyed fingerprint of the secret, to notice when it changes.
	Fingerprint string       `json:"fingerprint,omitempty"`
	RestartedAt *metav1.Time `json:"restartedAt,omitempty"`
	// Unknown, Pending, Passed or Failed.
	Verified   string       `json:"verified,omitempty"`
	VerifiedAt *metav1.Time `json:"verifiedAt,omitempty"`
	// +listType=map
	// +listMapKey=type
	Conditions []metav1.Condition `json:"conditions,omitempty"`
}

// ExpiringCredential is a password or key that expires, or that something has to restart for.
// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:shortName=cred
// +kubebuilder:printcolumn:name="Expires",type=string,JSONPath=`.status.expiresAt`
// +kubebuilder:printcolumn:name="Restarted",type=date,JSONPath=`.status.restartedAt`
// +kubebuilder:printcolumn:name="Verified",type=string,JSONPath=`.status.verified`
type ExpiringCredential struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   ExpiringCredentialSpec   `json:"spec"`
	Status ExpiringCredentialStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type ExpiringCredentialList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []ExpiringCredential `json:"items"`
}

func init() { register(&ExpiringCredential{}, &ExpiringCredentialList{}) }
