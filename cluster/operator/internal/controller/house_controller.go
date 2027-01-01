package controller

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"regexp"
	"slices"
	"strings"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	k8slabels "k8s.io/apimachinery/pkg/labels"
	"k8s.io/apimachinery/pkg/types"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/builder"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/predicate"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/config"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/kuma"
)

const (
	// Files in the ConfigMaps
	namesKey = "homecloud-vm.names"
	homeKey  = "services.json"
	// Uptime Kuma can lose its settings, so look now and then
	houseInterval = 10 * time.Minute
	// Where Kubernetes keeps a volume that lives on the disk of one Pi
	selectedNode = "volume.kubernetes.io/selected-node"
)

// HouseReconciler keeps what all services share: the names of the VM's services, the checks in
// Uptime Kuma, and the home page. Any change leads to one run for all of them.
type HouseReconciler struct {
	*Shared
	Now func() time.Time
}

func (r *HouseReconciler) SetupWithManager(mgr ctrl.Manager) error {
	everything := handler.EnqueueRequestsFromMapFunc(func(context.Context, client.Object) []reconcile.Request {
		return []reconcile.Request{{NamespacedName: client.ObjectKey{Name: "house"}}}
	})
	isVM := predicate.NewPredicateFuncs(func(object client.Object) bool {
		return object.GetNamespace() == r.Config.VM.Namespace && object.GetName() == r.Config.VM.Name
	})
	return ctrl.NewControllerManagedBy(mgr).
		Named("house").
		Watches(&v1alpha1.HomeService{}, everything, builder.WithPredicates(predicate.GenerationChangedPredicate{})).
		Watches(&corev1.Service{}, everything, builder.WithPredicates(isVM)).
		// Deleting one changes its generation too, before its finalizer is gone
		Watches(&v1alpha1.MaintenanceWindow{}, everything, builder.WithPredicates(predicate.GenerationChangedPredicate{})).
		Complete(r)
}

func (r *HouseReconciler) Reconcile(ctx context.Context, _ ctrl.Request) (ctrl.Result, error) {
	// A chart creates several services at once
	select {
	case <-ctx.Done():
		return ctrl.Result{}, ctx.Err()
	case <-time.After(2 * time.Second):
	}
	list := &v1alpha1.HomeServiceList{}
	if err := r.List(ctx, list); err != nil {
		return ctrl.Result{}, err
	}
	services := slices.DeleteFunc(list.Items, func(s v1alpha1.HomeService) bool { return s.DeletionTimestamp != nil })
	slices.SortFunc(services, func(a, b v1alpha1.HomeService) int {
		return cmp.Or(cmp.Compare(a.Namespace, b.Namespace), cmp.Compare(a.Name, b.Name))
	})

	namesErr := r.writeNames(ctx, services)
	homeErr := r.writeHome(ctx, services)
	paused, next, checksErr := r.pausedChecks(ctx, services)
	// Without knowing what to pause, it would resume something in the middle of a window
	if checksErr == nil {
		checksErr = r.writeChecks(ctx, services, paused)
	}

	problems := []error{namesErr, homeErr, checksErr}
	for i := range services {
		problems = append(problems, updateStatus(ctx, r.Client, &services[i], func(s *v1alpha1.HomeService) {
			set := func(kind string, used bool, err error, message string) {
				if !used {
					meta.RemoveStatusCondition(&s.Status.Conditions, kind)
					return
				}
				setCondition(&s.Status.Conditions, s.Generation, condition(kind, "Created", err, message))
			}
			checked := "Uptime Kuma checks it"
			if window := paused[s.UID]; window != "" {
				checked = "Paused while the MaintenanceWindow " + window + " is open"
			}
			set("Name", onVM(s), cmp.Or(firstWith(services, s, "address", hostOf), namesErr), "The name points at the VM")
			set("Home", s.Spec.Home != nil, homeErr, "It is on the home page")
			set("Check", s.Spec.Check != nil, cmp.Or(firstWith(services, s, "name", checkName), checksErr), checked)
		}))
	}
	if err := errors.Join(problems...); err != nil {
		return ctrl.Result{}, err
	}
	return ctrl.Result{RequeueAfter: min(houseInterval, next)}, nil
}

// onVM is for names that lead straight to the VM. The ones with https go to Traefik, like every
// name that nothing else claims.
func onVM(service *v1alpha1.HomeService) bool {
	return service.Spec.Location == v1alpha1.LocationVM && !service.Spec.HTTPS
}

func checkName(service *v1alpha1.HomeService) string {
	if service.Spec.Check == nil {
		return ""
	}
	return service.Title()
}

// ---------------------------------------------------------------------------------- Names

func names(domain, address string, services []v1alpha1.HomeService) string {
	var hosts []string
	for i := range services {
		if onVM(&services[i]) {
			hosts = append(hosts, services[i].HostLabel())
		}
	}
	slices.Sort(hosts)
	hosts = slices.Compact(hosts)
	text := "# Written by homecloud-operator, from the HomeServices on the VM\n"
	if len(hosts) == 0 {
		return text
	}
	return text + fmt.Sprintf(`template IN A %[1]s {
    match "^(%[2]s)\.%[3]s\.$"
    answer "{{ .Name }} 60 IN A %[4]s"
    fallthrough
}
`, domain, strings.Join(hosts, "|"), regexp.QuoteMeta(domain), address)
}

// writeNames adds one file to the settings of CoreDNS, which belong to the networking chart.
func (r *HouseReconciler) writeNames(ctx context.Context, services []v1alpha1.HomeService) error {
	if !slices.ContainsFunc(services, func(s v1alpha1.HomeService) bool { return onVM(&s) }) {
		// Nothing to look up the address of the VM for
		return r.writeKey(ctx, r.Config.Names, namesKey, names(r.Config.Domain, "", nil), false)
	}
	vm := &corev1.Service{}
	if err := r.Get(ctx, client.ObjectKey{Namespace: r.Config.VM.Namespace, Name: r.Config.VM.Name}, vm); err != nil {
		return fmt.Errorf("the address of the VM: %w", err)
	}
	address := vm.Annotations[config.VMAddressAnnotation]
	if ip := net.ParseIP(address); ip == nil || ip.To4() == nil {
		return fmt.Errorf("the Service %s/%s has no address in %s", vm.Namespace, vm.Name, config.VMAddressAnnotation)
	}
	return r.writeKey(ctx, r.Config.Names, namesKey, names(r.Config.Domain, address, services), false)
}

// writeKey sets one file in a ConfigMap and leaves the rest alone.
func (r *HouseReconciler) writeKey(ctx context.Context, ref config.Ref, key, text string, create bool) error {
	object := &corev1.ConfigMap{ObjectMeta: metav1.ObjectMeta{Namespace: ref.Namespace, Name: ref.Name}}
	if !create {
		// Helm refuses to install a chart if something it wants to create exists already
		if err := r.Direct.Get(ctx, client.ObjectKeyFromObject(object), object); err != nil {
			if apierrors.IsNotFound(err) {
				return fmt.Errorf("waiting for the ConfigMap %s/%s", ref.Namespace, ref.Name)
			}
			return err
		}
		if object.Data[key] == text {
			return nil
		}
		patch := client.MergeFrom(object.DeepCopy())
		if object.Data == nil {
			object.Data = map[string]string{}
		}
		object.Data[key] = text
		return r.Patch(ctx, object, patch)
	}
	_, err := controllerutil.CreateOrUpdate(ctx, r.Client, object, func() error {
		object.Labels = labels()
		object.Data = map[string]string{key: text}
		return nil
	})
	return err
}

// ------------------------------------------------------------------------------ Home page

type tile struct {
	// What Prometheus knows it by: the check, or a Deployment or DaemonSet
	Key    string `json:"key"`
	Name   string `json:"name"`
	Icon   string `json:"icon,omitempty"`
	About  string `json:"about,omitempty"`
	Link   string `json:"link,omitempty"`
	Path   string `json:"path,omitempty"`
	Scheme string `json:"scheme,omitempty"`
	order  int32
}

func home(services []v1alpha1.HomeService) (string, error) {
	sections := map[string][]tile{"services": {}, "background": {}, "machines": {}}
	for i := range services {
		s := &services[i]
		if s.Spec.Home == nil {
			continue
		}
		t := tile{
			Key: s.Title(), Name: cmp.Or(s.Spec.Home.Name, s.Title()), Icon: s.Spec.Home.Icon, About: s.Spec.Home.About,
			Path: s.Spec.Home.Path, order: s.Spec.Home.Order,
		}
		if s.Spec.Check == nil {
			t.Key = cmp.Or(s.Spec.Home.Workload, s.Name)
		}
		if s.Spec.Home.Section == "services" {
			t.Link = cmp.Or(s.Spec.Home.Link, hostOf(s))
			if onVM(s) && s.Spec.Home.Link == "" {
				t.Scheme = "http"
			}
		}
		sections[s.Spec.Home.Section] = append(sections[s.Spec.Home.Section], t)
	}
	for _, list := range sections {
		slices.SortStableFunc(list, func(a, b tile) int {
			return cmp.Or(cmp.Compare(a.order, b.order), cmp.Compare(a.Name, b.Name))
		})
	}
	data, err := json.MarshalIndent(sections, "", "  ")
	return string(data) + "\n", err
}

func (r *HouseReconciler) writeHome(ctx context.Context, services []v1alpha1.HomeService) error {
	text, err := home(services)
	if err != nil {
		return err
	}
	return r.writeKey(ctx, r.Config.Glance, homeKey, text, true)
}

// --------------------------------------------------------------------------------- Checks

// pausedChecks returns the services whose own alert is expected, each with the open window that
// covers the Pi it is tied to, and how long until a window opens or closes.
func (r *HouseReconciler) pausedChecks(ctx context.Context, services []v1alpha1.HomeService) (map[types.UID]string, time.Duration, error) {
	windows := &v1alpha1.MaintenanceWindowList{}
	if err := r.List(ctx, windows); err != nil {
		return nil, houseInterval, err
	}
	now, next := r.Now(), houseInterval
	covered := map[string]string{}
	for i := range windows.Items {
		w := &windows.Items[i]
		start, end, err := times(w)
		if err != nil || w.DeletionTimestamp != nil {
			continue
		}
		for _, change := range []time.Time{start, end} {
			if change.After(now) {
				next = min(next, change.Sub(now)+time.Second)
			}
		}
		if isOpen(w, now) {
			for _, machine := range w.Spec.Machines {
				covered[machine] = w.Name
			}
		}
	}
	paused := map[types.UID]string{}
	if len(covered) == 0 {
		return paused, next, nil
	}
	for i := range services {
		s := &services[i]
		// The others send nothing, and their history should show that they were down
		if s.Spec.Check == nil || !s.Spec.Check.Alert || s.Spec.Location != v1alpha1.LocationCluster {
			continue
		}
		machines, err := r.tiedTo(ctx, s)
		if err != nil {
			return nil, next, fmt.Errorf("the Pi of %s: %w", s.Name, err)
		}
		for _, machine := range machines {
			if window := covered[machine]; window != "" {
				paused[s.UID] = window
			}
		}
	}
	return paused, next, nil
}

// tiedTo returns the Pis that hold the volumes of a service. Its pod does not say, because it has
// no Pi while it waits for its own to return. A service without volumes moves to another Pi.
func (r *HouseReconciler) tiedTo(ctx context.Context, service *v1alpha1.HomeService) ([]string, error) {
	target := &corev1.Service{}
	if err := r.Get(ctx, client.ObjectKey{Namespace: service.Namespace, Name: service.ServiceName()}, target); err != nil {
		return nil, client.IgnoreNotFound(err)
	}
	if len(target.Spec.Selector) == 0 {
		return nil, nil
	}
	deployments := &appsv1.DeploymentList{}
	if err := r.List(ctx, deployments, client.InNamespace(service.Namespace)); err != nil {
		return nil, err
	}
	var machines []string
	for i := range deployments.Items {
		template := &deployments.Items[i].Spec.Template
		if !k8slabels.SelectorFromSet(target.Spec.Selector).Matches(k8slabels.Set(template.Labels)) {
			continue
		}
		for _, volume := range template.Spec.Volumes {
			if volume.PersistentVolumeClaim == nil {
				continue
			}
			claim := &corev1.PersistentVolumeClaim{}
			key := client.ObjectKey{Namespace: service.Namespace, Name: volume.PersistentVolumeClaim.ClaimName}
			if err := r.Direct.Get(ctx, key, claim); client.IgnoreNotFound(err) != nil {
				return nil, err
			}
			if machine := claim.Annotations[selectedNode]; machine != "" {
				machines = append(machines, machine)
			}
		}
	}
	return machines, nil
}

func (r *HouseReconciler) checks(services []v1alpha1.HomeService, paused map[types.UID]string) []kuma.Check {
	var checks []kuma.Check
	for i := range services {
		s := &services[i]
		// The oldest one gets the name, and the other has a condition that says so
		if s.Spec.Check == nil || firstWith(services, s, "name", checkName) != nil {
			continue
		}
		c := s.Spec.Check
		monitor := kuma.Monitor{"type": c.Type}
		switch c.Type {
		case "port":
			monitor["hostname"], monitor["port"] = c.Hostname, c.Port
		case "dns":
			monitor["hostname"], monitor["port"] = c.Hostname, c.Port
			monitor["dns_resolve_server"], monitor["dns_resolve_type"] = c.DNSServer, "A"
		default:
			codes := c.StatusCodes
			if len(codes) == 0 {
				codes = []string{"200-299"}
			}
			monitor["accepted_statuscodes"] = codes
			monitor["url"], monitor["headers"] = c.URL, nil
			if c.URL == "" {
				monitor["url"] = r.url(s) + cmp.Or(c.Path, "/")
				if onVM(s) {
					// Pods are not on the tailnet, so they go through the networking chart. The
					// proxy of the VM then picks the service by the name in "Host"
					monitor["url"] = fmt.Sprintf("http://%s.%s.svc.cluster.local%s", r.Config.VM.Name, r.Config.VM.Namespace, cmp.Or(c.Path, "/"))
					monitor["headers"] = fmt.Sprintf(`{"Host": "%s.%s"}`, s.HostLabel(), r.Config.Domain)
				}
			}
		}
		checks = append(checks, kuma.Check{Name: s.Title(), Group: c.Group, Alert: c.Alert, Paused: paused[s.UID] != "", Monitor: monitor})
	}
	return checks
}

func (r *HouseReconciler) writeChecks(ctx context.Context, services []v1alpha1.HomeService, paused map[types.UID]string) error {
	k := r.Config.UptimeKuma
	username, err := r.secretValue(ctx, k.Secret, "username")
	if err != nil {
		return fmt.Errorf("the login of Uptime Kuma: %w", err)
	}
	password, err := r.secretValue(ctx, k.Secret, "password")
	if err != nil {
		return fmt.Errorf("the login of Uptime Kuma: %w", err)
	}
	// Without it there is no alert, but the checks still work
	token, tokenErr := r.secretValue(ctx, r.Config.Ntfy.Secret, "token")
	if client.IgnoreNotFound(tokenErr) != nil {
		return tokenErr
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()
	logger := log.FromContext(ctx)
	return kuma.Sync(ctx, kuma.Options{
		URL: k.URL, Username: username, Password: password,
		Defaults: kuma.Monitor{"interval": k.Interval, "maxretries": k.Retries, "retryInterval": k.RetryInterval},
		Settings: map[string]any{
			"keepDataPeriodDays": k.HistoryDays, "primaryBaseURL": k.PageURL, "checkUpdate": false, "trustProxy": true,
		},
		NtfyURL: r.Config.Ntfy.URL, NtfyTopic: r.Config.Ntfy.Topic, NtfyToken: token,
	}, r.checks(services, paused), func(message string) { logger.Info(message, "in", "Uptime Kuma") })
}
