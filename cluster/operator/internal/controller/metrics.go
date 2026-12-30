package controller

import (
	"context"
	"strings"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"k8s.io/apimachinery/pkg/api/meta"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
)

// Metrics reads everything from the custom resources each time Prometheus asks, so the numbers
// are right after a restart too. The alerts are in cluster/helm/prometheus/files/alerts.yaml.
type Metrics struct{ *Shared }

func description(name, help string, labels ...string) *prometheus.Desc {
	return prometheus.NewDesc("homecloud_"+name, help, labels, nil)
}

var (
	credentialExpires  = description("credential_expires_timestamp_seconds", "When a credential expires", "namespace", "name", "title", "help")
	credentialRemind   = description("credential_remind_timestamp_seconds", "When to send an alert about a credential", "namespace", "name", "title", "help")
	credentialKnown    = description("credential_expiry_known", "Whether the date a credential expires can be read", "namespace", "name", "title")
	credentialVerified = description("credential_verified", "Whether the check after the last change passed", "namespace", "name", "title")
	volumeUsed         = description("volume_used_bytes", "What a claim takes up", "namespace", "claim", "node")
	volumeSoft         = description("volume_soft_limit_bytes", "Above this there is an alert", "namespace", "claim")
	volumeHard         = description("volume_hard_limit_bytes", "At this the service is stopped", "namespace", "claim")
	volumeStopped      = description("volume_stopped", "Whether the service was stopped", "namespace", "claim")
	volumeMeasured     = description("volume_measured", "Whether the size of a claim is known", "namespace", "claim")
	egressLeaks        = description("vpn_egress_leak", "Whether the last test found a way around the VPN", "namespace")
	egressLocked       = description("vpn_egress_locked_down", "Whether the namespace has its network policy", "namespace")
	egressAnswered     = description("vpn_egress_answered_timestamp_seconds", "When a test last gave an answer", "namespace")
	servicePart        = description("home_service_created", "Whether a part of a service was created", "namespace", "name", "part")
	windowOpen         = description("maintenance_window_open", "Whether a maintenance window is open", "name", "machines")
)

// Describe sends nothing, which tells Prometheus that these change.
func (m *Metrics) Describe(chan<- *prometheus.Desc) {}

func (m *Metrics) Collect(out chan<- prometheus.Metric) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	send := func(desc *prometheus.Desc, value float64, labels ...string) {
		out <- prometheus.MustNewConstMetric(desc, prometheus.GaugeValue, value, labels...)
	}
	yes := func(value bool) float64 {
		if value {
			return 1
		}
		return 0
	}

	credentials := &v1alpha1.ExpiringCredentialList{}
	if m.List(ctx, credentials) == nil {
		for i := range credentials.Items {
			c := &credentials.Items[i]
			title, help := c.Spec.DisplayName, c.Spec.Help
			if title == "" {
				title = c.Name
			}
			if c.Spec.Runbook != "" {
				help = strings.TrimSpace(help + " Steps: " + m.Config.RunbookURL + c.Spec.Runbook)
			}
			if c.Status.ExpiresAt != nil {
				before, _ := c.Spec.RemindBefore.Parse()
				send(credentialExpires, float64(c.Status.ExpiresAt.Unix()), c.Namespace, c.Name, title, help)
				send(credentialRemind, float64(c.Status.ExpiresAt.Add(-before).Unix()), c.Namespace, c.Name, title, help)
			}
			if c.Spec.Lifetime != "" || c.Spec.Expires != "" {
				send(credentialKnown, yes(meta.IsStatusConditionTrue(c.Status.Conditions, "ExpiryKnown")), c.Namespace, c.Name, title)
			}
			if c.Status.Verified == verifyPassed || c.Status.Verified == verifyFailed {
				send(credentialVerified, yes(c.Status.Verified == verifyPassed), c.Namespace, c.Name, title)
			}
		}
	}

	budgets := &v1alpha1.VolumeBudgetList{}
	if m.List(ctx, budgets) == nil {
		seen := map[string]bool{}
		for i := range budgets.Items {
			b := &budgets.Items[i]
			// Two budgets for one claim would be the same metric twice, which breaks all of them
			if key := b.Namespace + "/" + b.Spec.ClaimName; seen[key] {
				continue
			} else {
				seen[key] = true
			}
			measured := meta.IsStatusConditionTrue(b.Status.Conditions, "Measured")
			send(volumeMeasured, yes(measured), b.Namespace, b.Spec.ClaimName)
			if used, err := resource.ParseQuantity(b.Status.Used); err == nil && measured {
				send(volumeUsed, float64(used.Value()), b.Namespace, b.Spec.ClaimName, b.Status.Node)
			}
			send(volumeSoft, float64(b.Spec.SoftLimit.Value()), b.Namespace, b.Spec.ClaimName)
			if b.Spec.HardLimit != nil {
				send(volumeHard, float64(b.Spec.HardLimit.Value()), b.Namespace, b.Spec.ClaimName)
			}
			send(volumeStopped, yes(len(b.Status.Stopped) > 0), b.Namespace, b.Spec.ClaimName)
		}
	}

	egresses := &v1alpha1.VpnEgressList{}
	if m.List(ctx, egresses) == nil {
		seen := map[string]bool{}
		for i := range egresses.Items {
			e := &egresses.Items[i]
			if seen[e.Namespace] {
				continue
			}
			seen[e.Namespace] = true
			send(egressLocked, yes(meta.IsStatusConditionTrue(e.Status.Conditions, "LockedDown")), e.Namespace)
			send(egressLeaks, yes(e.Status.Result == v1alpha1.EgressLeak), e.Namespace)
			// Before the first answer, count from when it was created
			answered := e.CreationTimestamp
			if e.Status.AnsweredAt != nil {
				answered = *e.Status.AnsweredAt
			}
			send(egressAnswered, float64(answered.Unix()), e.Namespace)
		}
	}

	services := &v1alpha1.HomeServiceList{}
	if m.List(ctx, services) == nil {
		for i := range services.Items {
			for _, c := range services.Items[i].Status.Conditions {
				// Without Cilium there are no network rules, which is fine
				if c.Reason != "NotInstalled" {
					send(servicePart, yes(c.Status == metav1.ConditionTrue), services.Items[i].Namespace, services.Items[i].Name, c.Type)
				}
			}
		}
	}

	windows := &v1alpha1.MaintenanceWindowList{}
	if m.List(ctx, windows) == nil {
		for _, w := range windows.Items {
			if w.Status.Phase == v1alpha1.WindowOpen {
				send(windowOpen, 1, w.Name, strings.Join(w.Spec.Machines, ", "))
			}
		}
	}
}
