package v1alpha1

import (
	"fmt"
	"strconv"
	"strings"
	"time"

	"k8s.io/apimachinery/pkg/runtime"
)

// Duration is a whole number with one unit: m, h or d, such as 90m or 365d.
// +kubebuilder:validation:Pattern=`^[1-9][0-9]{0,5}[mhd]$`
type Duration string

// Parse returns 0 for an empty duration.
func (d Duration) Parse() (time.Duration, error) {
	if d == "" {
		return 0, nil
	}
	units := map[string]time.Duration{"m": time.Minute, "h": time.Hour, "d": 24 * time.Hour}
	text := string(d)
	unit, known := units[text[len(text)-1:]]
	number, err := strconv.Atoi(strings.TrimRight(text, "mhd"))
	if !known || err != nil || number < 0 {
		return 0, fmt.Errorf("%q is not a duration such as 90m, 6h or 365d", text)
	}
	return time.Duration(number) * unit, nil
}

// Workload is something that runs pods, in the same namespace.
type Workload struct {
	// +kubebuilder:validation:Enum=Deployment;StatefulSet;DaemonSet
	// +kubebuilder:default=Deployment
	Kind string `json:"kind,omitempty"`
	// +kubebuilder:validation:MinLength=1
	Name string `json:"name"`
}

func (w Workload) String() string { return strings.ToLower(w.Kind) + "/" + w.Name }

func register(objects ...runtime.Object) {
	SchemeBuilder.Register(func(scheme *runtime.Scheme) error {
		scheme.AddKnownTypes(GroupVersion, objects...)
		return nil
	})
}
