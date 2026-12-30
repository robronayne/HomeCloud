package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/util/intstr"
)

const (
	LocationCluster  = "cluster"
	LocationVM       = "vm"
	LocationExternal = "external"
)

// HomeServiceSpec describes a service once. Its web page, name, uptime check, place on the home
// page, and network rule all come from here.
// +kubebuilder:validation:XValidation:rule="self.location != 'cluster' || has(self.port)",message="a service in the cluster needs a port"
// +kubebuilder:validation:XValidation:rule="self.location != 'external' || (!has(self.port) && !has(self.host) && !has(self.page))",message="port, host and page are only for services in the cluster or on the VM"
// +kubebuilder:validation:XValidation:rule="!has(self.loginPaths) || self.location == 'vm'",message="loginPaths are only used by the proxy of the VM"
// +kubebuilder:validation:XValidation:rule="!has(self.https) || self.location == 'vm'",message="https is only for the VM. Services in the cluster always use it"
type HomeServiceSpec struct {
	// What people call it, such as Pi-hole. Also the name of its uptime check. The default is
	// the name of this object.
	DisplayName string `json:"displayName,omitempty"`
	// cluster: a Service in this namespace, opened through Traefik over https.
	// vm: on the WSL VM, whose own proxy picks the service by its name.
	// external: nothing to open, only a check or a place on the home page.
	// +kubebuilder:validation:Enum=cluster;vm;external
	// +kubebuilder:default=cluster
	Location string `json:"location,omitempty"`
	// The first part of its address, as in <host>.homecloud.internal. The default is the name
	// of this object.
	// +kubebuilder:validation:Pattern=`^[a-z0-9]([-a-z0-9]*[a-z0-9])?$`
	Host string `json:"host,omitempty"`
	// The Kubernetes Service. The default is the name of this object.
	Service string `json:"service,omitempty"`
	// In the cluster, a port of the Service. On the VM, the port it publishes there.
	// +kubebuilder:validation:XIntOrString
	Port *intstr.IntOrString `json:"port,omitempty"`
	// Opens a service on the VM over https, through Traefik.
	HTTPS bool `json:"https,omitempty"`
	// Where its page sends a password. The proxy of the VM logs those requests, for the alert
	// about wrong passwords.
	LoginPaths []string `json:"loginPaths,omitempty"`
	// Limits what can be opened. The default is everything.
	Page *Page `json:"page,omitempty"`
	// How Uptime Kuma checks that it is up. Without it, nothing does.
	Check *Check `json:"check,omitempty"`
	// Its place on the home page. Without it, it is not there.
	Home *Home `json:"home,omitempty"`
}

type Page struct {
	// +kubebuilder:default="/"
	Path string `json:"path,omitempty"`
	// +kubebuilder:validation:Enum=Prefix;Exact
	// +kubebuilder:default=Prefix
	PathType string `json:"pathType,omitempty"`
	// Traefik middlewares in this namespace, such as one that asks for a password.
	Middlewares []string `json:"middlewares,omitempty"`
}

// +kubebuilder:validation:XValidation:rule="self.type == 'http' || (has(self.hostname) && has(self.port))",message="a port or dns check needs a hostname and a port"
// +kubebuilder:validation:XValidation:rule="self.type != 'dns' || has(self.dnsServer)",message="a dns check needs a dnsServer"
type Check struct {
	// +kubebuilder:validation:Enum=http;port;dns
	// +kubebuilder:default=http
	Type string `json:"type,omitempty"`
	// The heading it is under in Uptime Kuma.
	// +kubebuilder:default=Services
	Group string `json:"group,omitempty"`
	// Opened at the service's own address, the way you open it.
	Path string `json:"path,omitempty"`
	// Checked instead of the service's own address.
	URL string `json:"url,omitempty"`
	// The answers that count as up. The default is 200-299.
	StatusCodes []string `json:"statusCodes,omitempty"`
	// For port, what to connect to. For dns, the name to look up.
	Hostname string `json:"hostname,omitempty"`
	// +kubebuilder:validation:Minimum=1
	// +kubebuilder:validation:Maximum=65535
	Port int32 `json:"port,omitempty"`
	// The address of the DNS server to ask.
	DNSServer string `json:"dnsServer,omitempty"`
	// Lets Uptime Kuma send its own alert, for the few things that Prometheus cannot report.
	Alert bool `json:"alert,omitempty"`
}

type Home struct {
	// services: a tile. background and machines: a dot and a name.
	// +kubebuilder:validation:Enum=services;background;machines
	// +kubebuilder:default=services
	Section string `json:"section,omitempty"`
	// Lower ones come first.
	// +kubebuilder:default=1000
	Order int32 `json:"order,omitempty"`
	// Shown instead of displayName.
	Name string `json:"name,omitempty"`
	// A file in cluster/helm/glance/files/icons, without .svg.
	Icon string `json:"icon,omitempty"`
	// One short line below the name.
	About string `json:"about,omitempty"`
	// The host to open instead of its own, for something that is shown by another service.
	Link string `json:"link,omitempty"`
	// Added to the address to open.
	Path string `json:"path,omitempty"`
	// The Deployment or DaemonSet that shows whether it runs, for something with no check.
	Workload string `json:"workload,omitempty"`
}

type HomeServiceStatus struct {
	URL string `json:"url,omitempty"`
	// What was created: Page, Name, NetworkRule, Check and Home.
	// +listType=map
	// +listMapKey=type
	Conditions []metav1.Condition `json:"conditions,omitempty"`
}

// HomeService is one service of the house.
// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:shortName=hs
// +kubebuilder:printcolumn:name="Where",type=string,JSONPath=`.spec.location`
// +kubebuilder:printcolumn:name="URL",type=string,JSONPath=`.status.url`
// +kubebuilder:printcolumn:name="Page",type=string,JSONPath=`.status.conditions[?(@.type=="Page")].status`
// +kubebuilder:printcolumn:name="Check",type=string,JSONPath=`.status.conditions[?(@.type=="Check")].status`
// +kubebuilder:printcolumn:name="Home",type=string,JSONPath=`.status.conditions[?(@.type=="Home")].status`
type HomeService struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   HomeServiceSpec   `json:"spec"`
	Status HomeServiceStatus `json:"status,omitempty"`
}

// Title is what people call it, and the name of its uptime check.
func (s *HomeService) Title() string { return firstOf(s.Spec.DisplayName, s.Name) }

// HostLabel is the first part of its address.
func (s *HomeService) HostLabel() string { return firstOf(s.Spec.Host, s.Name) }

// ServiceName is the Kubernetes Service behind its page.
func (s *HomeService) ServiceName() string { return firstOf(s.Spec.Service, s.Name) }

func firstOf(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}

// +kubebuilder:object:root=true
type HomeServiceList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []HomeService `json:"items"`
}

func init() { register(&HomeService{}, &HomeServiceList{}) }
