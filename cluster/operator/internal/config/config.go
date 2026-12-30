// Package config reads the settings of the operator, which the Helm chart writes.
package config

import (
	"errors"
	"os"

	"sigs.k8s.io/yaml"
)

// Ref names something in a namespace.
type Ref struct {
	Namespace string `json:"namespace"`
	Name      string `json:"name"`
}

type Config struct {
	// The ending of every name, such as homecloud.internal
	Domain string `json:"domain"`
	// Put in front of the runbook of a credential
	RunbookURL string `json:"runbookUrl"`
	// Pages that answer with the address they are asked from
	HomeAddressURLs []string `json:"homeAddressUrls"`
	// The External Secrets store that returns a whole Vaultwarden item
	VaultItemStore string `json:"vaultItemStore"`

	Traefik struct {
		Namespace string            `json:"namespace"`
		Labels    map[string]string `json:"labels"`
	} `json:"traefik"`

	// The Service that leads to the VM, which has the address of the VM as an annotation
	VM Ref `json:"vm"`
	// The settings of CoreDNS, where the names of the VM's services go
	Names Ref `json:"names"`
	// Where the services on the home page go
	Glance Ref `json:"glance"`

	UptimeKuma struct {
		URL           string `json:"url"`
		Secret        Ref    `json:"secret"`
		PageURL       string `json:"pageUrl"`
		HistoryDays   int    `json:"historyDays"`
		Interval      int    `json:"interval"`
		Retries       int    `json:"retries"`
		RetryInterval int    `json:"retryInterval"`
	} `json:"uptimeKuma"`

	Ntfy struct {
		URL    string `json:"url"`
		Topic  string `json:"topic"`
		Secret Ref    `json:"secret"`
	} `json:"ntfy"`

	AlertmanagerURL string `json:"alertmanagerUrl"`

	Egress struct {
		ProxyURL     string   `json:"proxyUrl"`
		AllowedCIDRs []string `json:"allowedCidrs"`
		// Addresses on the internet that the test tries to reach
		Targets []string `json:"targets"`
		// Changing this DaemonSet starts a new test
		Cilium Ref `json:"cilium"`
	} `json:"egress"`

	Agent struct {
		Labels map[string]string `json:"labels"`
		Port   int               `json:"port"`
	} `json:"agent"`

	// Where the operator runs, and from which image. From the environment.
	Namespace string `json:"-"`
	Image     string `json:"-"`
}

// VMAddressAnnotation is on the Service of the VM.
const VMAddressAnnotation = "homecloud.internal/address"

func Load(path string) (*Config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	config := &Config{}
	if err := yaml.UnmarshalStrict(data, config); err != nil {
		return nil, err
	}
	config.Namespace = os.Getenv("POD_NAMESPACE")
	config.Image = os.Getenv("OPERATOR_IMAGE")
	if config.Domain == "" || config.Namespace == "" || config.Image == "" {
		return nil, errors.New("domain, POD_NAMESPACE and OPERATOR_IMAGE must be set")
	}
	return config, nil
}
