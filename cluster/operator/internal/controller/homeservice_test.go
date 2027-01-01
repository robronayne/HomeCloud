package controller

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	networkingv1 "k8s.io/api/networking/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/util/intstr"
	"sigs.k8s.io/controller-runtime/pkg/client"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/config"
)

func service(namespace, name, location string) *v1alpha1.HomeService {
	s := &v1alpha1.HomeService{ObjectMeta: metav1.ObjectMeta{Namespace: namespace, Name: name, UID: types.UID(namespace + "/" + name)}}
	s.Spec.Location = location
	port := intstr.FromString("http")
	s.Spec.Port = &port
	return s
}

func TestNamesAndHome(t *testing.T) {
	emby, vault, grafana := service("networking", "emby", "vm"), service("networking", "photos", "vm"), service("monitoring", "grafana", "cluster")
	vault.Spec.HTTPS = true
	emby.Spec.Home = &v1alpha1.Home{Section: "services", Order: 20, About: "Films"}
	emby.Spec.Check = &v1alpha1.Check{Type: "http", Group: "Services"}
	grafana.Spec.DisplayName = "Grafana"
	grafana.Spec.Home = &v1alpha1.Home{Section: "services", Order: 10}
	all := []v1alpha1.HomeService{*emby, *vault, *grafana}

	text := names("homecloud.internal", "100.64.0.5", all)
	if !strings.Contains(text, `match "^(emby)\.homecloud\.internal\.$"`) || !strings.Contains(text, "IN A 100.64.0.5") {
		t.Errorf("only emby leads straight to the VM:\n%s", text)
	}
	if text := names("homecloud.internal", "100.64.0.5", all[1:]); strings.Contains(text, "template") {
		t.Errorf("a template without names would match everything:\n%s", text)
	}

	page, err := home(all)
	if err != nil {
		t.Fatal(err)
	}
	var sections map[string][]map[string]string
	if err := json.Unmarshal([]byte(page), &sections); err != nil {
		t.Fatal(err)
	}
	tiles := sections["services"]
	if len(tiles) != 2 || tiles[0]["name"] != "Grafana" || tiles[1]["scheme"] != "http" || tiles[1]["link"] != "emby" {
		t.Errorf("the home page is wrong: %v", tiles)
	}
	if sections["machines"] == nil {
		t.Error("an empty section must be a list, or Glance shows an error")
	}
}

func TestChecks(t *testing.T) {
	r := &HouseReconciler{Shared: cluster(t)}
	emby, twin := service("networking", "emby", "vm"), service("networking", "twin", "vm")
	emby.UID, twin.UID = "1", "2"
	twin.CreationTimestamp = metav1.Time{Time: now}
	twin.Spec.DisplayName = "emby"
	for _, s := range []*v1alpha1.HomeService{emby, twin} {
		s.Spec.Check = &v1alpha1.Check{Type: "http", Path: "/ping"}
	}
	checks := r.checks([]v1alpha1.HomeService{*emby, *twin}, nil)
	if len(checks) != 1 {
		t.Fatalf("two checks with one name became %d", len(checks))
	}
	if m := checks[0].Monitor; m["url"] != "http://vm.networking.svc.cluster.local/ping" || m["headers"] != `{"Host": "emby.homecloud.internal"}` {
		t.Errorf("the check of a service on the VM is %v", m)
	}
}

func TestPausedChecks(t *testing.T) {
	prometheus, grafana := service("monitoring", "prometheus", "cluster"), service("monitoring", "grafana", "cluster")
	prometheus.Spec.Check = &v1alpha1.Check{Type: "http", Alert: true}
	grafana.Spec.Check = &v1alpha1.Check{Type: "http"}
	objects := []client.Object{}
	for _, name := range []string{"prometheus", "grafana"} {
		meta, labels := metav1.ObjectMeta{Namespace: "monitoring", Name: name}, map[string]string{"app": name}
		deployment := &appsv1.Deployment{ObjectMeta: meta}
		deployment.Spec.Template.Labels = labels
		deployment.Spec.Template.Spec.Volumes = []corev1.Volume{{Name: "data", VolumeSource: corev1.VolumeSource{
			PersistentVolumeClaim: &corev1.PersistentVolumeClaimVolumeSource{ClaimName: name},
		}}}
		claim := &corev1.PersistentVolumeClaim{ObjectMeta: *meta.DeepCopy()}
		claim.Annotations = map[string]string{selectedNode: "worker3"}
		// There is no pod, like in the middle of patching
		objects = append(objects, deployment, claim, &corev1.Service{ObjectMeta: meta, Spec: corev1.ServiceSpec{Selector: labels}})
	}
	all := []v1alpha1.HomeService{*prometheus, *grafana}

	for name, test := range map[string]struct {
		machine string
		start   time.Duration // From now. It takes an hour
		deleted bool
		paused  bool
		next    time.Duration
	}{
		"open":          {machine: "worker3", start: -55 * time.Minute, paused: true, next: 5*time.Minute + time.Second},
		"another Pi":    {machine: "worker1", start: -time.Minute, next: houseInterval},
		"not open yet":  {machine: "worker3", start: time.Minute, next: time.Minute + time.Second},
		"over":          {machine: "worker3", start: -time.Hour, next: houseInterval},
		"being deleted": {machine: "worker3", start: -time.Minute, deleted: true, next: houseInterval},
	} {
		t.Run(name, func(t *testing.T) {
			window := &v1alpha1.MaintenanceWindow{ObjectMeta: metav1.ObjectMeta{Name: "patching", Finalizers: []string{windowFinalizer}}}
			window.Spec.Machines, window.Spec.Duration = []string{test.machine}, "1h"
			window.Spec.Start = &metav1.Time{Time: now.Add(test.start)}
			if test.deleted {
				window.DeletionTimestamp = &metav1.Time{Time: now}
			}
			r := &HouseReconciler{Shared: cluster(t, append([]client.Object{window}, objects...)...), Now: func() time.Time { return now }}
			paused, next, err := r.pausedChecks(context.Background(), all)
			if err != nil {
				t.Fatal(err)
			}
			if (paused[prometheus.UID] == "patching") != test.paused {
				t.Errorf("paused is %v", paused)
			}
			if paused[grafana.UID] != "" {
				t.Error("a check without an alert was paused")
			}
			if next != test.next {
				t.Errorf("it looks again after %s", next)
			}
		})
	}
}

func TestPageBelongsToTheFirst(t *testing.T) {
	ctx := context.Background()
	first, second := service("monitoring", "grafana", "cluster"), service("apps", "other", "cluster")
	first.UID, second.UID = "1", "2"
	first.CreationTimestamp, second.CreationTimestamp = metav1.Time{Time: now}, metav1.Time{Time: now.Add(time.Hour)}
	second.Spec.Host = "grafana"
	r := &HomeServiceReconciler{cluster(t, first, second)}
	if err := r.ensurePage(ctx, first); err != nil {
		t.Fatal(err)
	}
	if err := r.ensurePage(ctx, second); err == nil {
		t.Error("two services got the same address")
	}
	ingress := get(t, r.Shared, &networkingv1.Ingress{ObjectMeta: metav1.ObjectMeta{Namespace: "monitoring", Name: "homeservice-grafana"}})
	if ingress.Spec.Rules[0].Host != "grafana.homecloud.internal" {
		t.Errorf("its address is %s", ingress.Spec.Rules[0].Host)
	}
}

func TestEnsureNeverTakesOver(t *testing.T) {
	existing := &networkingv1.Ingress{ObjectMeta: metav1.ObjectMeta{Namespace: "monitoring", Name: "homeservice-grafana"}}
	s := service("monitoring", "grafana", "cluster")
	r := &HomeServiceReconciler{cluster(t, s, existing)}
	if err := r.ensurePage(context.Background(), s); err == nil {
		t.Error("it took over an Ingress it did not make")
	}
	if err := r.remove(context.Background(), s, existing.DeepCopy()); err != nil {
		t.Fatal(err)
	}
	get(t, r.Shared, existing)
}

func TestWriteNamesKeepsTheRest(t *testing.T) {
	custom := &corev1.ConfigMap{ObjectMeta: metav1.ObjectMeta{Namespace: "kube-system", Name: "coredns-custom"}, Data: map[string]string{"homecloud.server": "mine"}}
	vm := &corev1.Service{ObjectMeta: metav1.ObjectMeta{Namespace: "networking", Name: "vm", Annotations: map[string]string{config.VMAddressAnnotation: "100.64.0.5"}}}
	r := &HouseReconciler{Shared: cluster(t, custom, vm)}
	if err := r.writeNames(context.Background(), []v1alpha1.HomeService{*service("networking", "emby", "vm")}); err != nil {
		t.Fatal(err)
	}
	data := get(t, r.Shared, custom).Data
	if data["homecloud.server"] != "mine" || !strings.Contains(data[namesKey], "emby") {
		t.Errorf("the settings of CoreDNS are %v", data)
	}
	vm.Annotations[config.VMAddressAnnotation] = "not an address"
	_ = r.Update(context.Background(), vm)
	if r.writeNames(context.Background(), []v1alpha1.HomeService{*service("networking", "emby", "vm")}) == nil {
		t.Error("a wrong address was written")
	}
}
