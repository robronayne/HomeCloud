package controller

import (
	"context"
	"errors"
	"fmt"

	corev1 "k8s.io/api/core/v1"
	networkingv1 "k8s.io/api/networking/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/util/intstr"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
)

// HomeServiceReconciler creates what one service has for itself: its page and network rule.
// What all of them share is in house_controller.go.
type HomeServiceReconciler struct{ *Shared }

func (r *HomeServiceReconciler) SetupWithManager(mgr ctrl.Manager) error {
	// The network rule is made from the Service, and the first service with a name gets it
	inNamespace := func(ctx context.Context, object client.Object) []reconcile.Request {
		list := &v1alpha1.HomeServiceList{}
		if r.List(ctx, list, client.InNamespace(object.GetNamespace())) != nil {
			return nil
		}
		var requests []reconcile.Request
		for i := range list.Items {
			if list.Items[i].ServiceName() == object.GetName() {
				requests = append(requests, reconcile.Request{NamespacedName: client.ObjectKeyFromObject(&list.Items[i])})
			}
		}
		return requests
	}
	return ctrl.NewControllerManagedBy(mgr).
		For(&v1alpha1.HomeService{}).
		Owns(&networkingv1.Ingress{}).
		Watches(&corev1.Service{}, handler.EnqueueRequestsFromMapFunc(inNamespace)).
		Complete(r)
}

func (r *HomeServiceReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	service := &v1alpha1.HomeService{}
	if err := r.Get(ctx, req.NamespacedName, service); err != nil || service.DeletionTimestamp != nil {
		return ctrl.Result{}, client.IgnoreNotFound(err)
	}

	page, rule := r.throughTraefik(service), service.Spec.Location == v1alpha1.LocationCluster
	var pageErr, ruleErr error
	if page {
		pageErr = r.ensurePage(ctx, service)
	} else {
		pageErr = r.remove(ctx, service, &networkingv1.Ingress{ObjectMeta: metav1.ObjectMeta{Namespace: service.Namespace, Name: objectName(service)}})
	}
	if rule {
		ruleErr = r.ensureRule(ctx, service)
	} else {
		ruleErr = r.remove(ctx, service, r.newRule(service))
	}

	err := updateStatus(ctx, r.Client, service, func(service *v1alpha1.HomeService) {
		service.Status.URL = r.url(service)
		set := func(kind string, used bool, err error, message string) {
			if used {
				setCondition(&service.Status.Conditions, service.Generation, condition(kind, "Created", err, message))
			} else {
				meta.RemoveStatusCondition(&service.Status.Conditions, kind)
			}
		}
		set("Page", page, pageErr, "Traefik opens it")
		set("NetworkRule", rule, ruleErr, "Traefik may connect to it")
	})
	// Cilium is optional. The page works without it
	if meta.IsNoMatchError(ruleErr) {
		ruleErr = nil
	}
	return ctrl.Result{}, errors.Join(pageErr, ruleErr, err)
}

func objectName(service *v1alpha1.HomeService) string { return "homeservice-" + service.Name }

func (r *HomeServiceReconciler) throughTraefik(service *v1alpha1.HomeService) bool {
	return service.Spec.Location == v1alpha1.LocationCluster ||
		service.Spec.Location == v1alpha1.LocationVM && service.Spec.HTTPS
}

func (s *Shared) url(service *v1alpha1.HomeService) string {
	scheme := "https"
	switch {
	case service.Spec.Location == v1alpha1.LocationExternal:
		return ""
	case service.Spec.Location == v1alpha1.LocationVM && !service.Spec.HTTPS:
		scheme = "http"
	}
	return fmt.Sprintf("%s://%s.%s", scheme, service.HostLabel(), s.Config.Domain)
}

// firstWith returns an error if an older service already uses the same value.
func firstWith(all []v1alpha1.HomeService, service *v1alpha1.HomeService, what string, value func(*v1alpha1.HomeService) string) error {
	for i := range all {
		other := &all[i]
		if other.UID == service.UID || value(other) == "" || value(other) != value(service) {
			continue
		}
		older := other.CreationTimestamp.Before(&service.CreationTimestamp)
		if other.CreationTimestamp.Equal(&service.CreationTimestamp) {
			older = other.Namespace+"/"+other.Name < service.Namespace+"/"+service.Name
		}
		if older {
			return fmt.Errorf("%s/%s already has the %s %s", other.Namespace, other.Name, what, value(service))
		}
	}
	return nil
}

func hostOf(service *v1alpha1.HomeService) string {
	if service.Spec.Location == v1alpha1.LocationExternal {
		return ""
	}
	return service.HostLabel()
}

func (r *HomeServiceReconciler) ensurePage(ctx context.Context, service *v1alpha1.HomeService) error {
	all := &v1alpha1.HomeServiceList{}
	if err := r.List(ctx, all); err != nil {
		return err
	}
	if err := firstWith(all.Items, service, "address", hostOf); err != nil {
		return err
	}

	page := v1alpha1.Page{Path: "/", PathType: "Prefix"}
	if service.Spec.Page != nil {
		page = *service.Spec.Page
	}
	backend := networkingv1.IngressServiceBackend{Name: service.ServiceName()}
	if service.Spec.Location == v1alpha1.LocationVM {
		// The proxy of the VM picks the service by its name
		if service.Namespace != r.Config.VM.Namespace {
			return fmt.Errorf("a service on the VM has to be in the namespace %s", r.Config.VM.Namespace)
		}
		backend = networkingv1.IngressServiceBackend{Name: r.Config.VM.Name, Port: networkingv1.ServiceBackendPort{Name: "web"}}
	} else if service.Spec.Port.Type == intstr.String {
		backend.Port.Name = service.Spec.Port.StrVal
	} else {
		backend.Port.Number = service.Spec.Port.IntVal
	}

	ingress := &networkingv1.Ingress{ObjectMeta: metav1.ObjectMeta{Namespace: service.Namespace, Name: objectName(service)}}
	return r.ensure(ctx, service, ingress, func() error {
		annotations := map[string]string{"traefik.ingress.kubernetes.io/router.entrypoints": "websecure"}
		list := ""
		for i, name := range page.Middlewares {
			if i > 0 {
				list += ","
			}
			list += service.Namespace + "-" + name + "@kubernetescrd"
		}
		if list != "" {
			annotations["traefik.ingress.kubernetes.io/router.middlewares"] = list
		}
		ingress.Annotations = annotations
		class, pathType := "traefik", networkingv1.PathType(page.PathType)
		ingress.Spec = networkingv1.IngressSpec{
			IngressClassName: &class,
			Rules: []networkingv1.IngressRule{{
				Host: service.HostLabel() + "." + r.Config.Domain,
				IngressRuleValue: networkingv1.IngressRuleValue{HTTP: &networkingv1.HTTPIngressRuleValue{
					Paths: []networkingv1.HTTPIngressPath{{
						Path: page.Path, PathType: &pathType,
						Backend: networkingv1.IngressBackend{Service: &backend},
					}},
				}},
			}},
		}
		return nil
	})
}

func (r *HomeServiceReconciler) newRule(service *v1alpha1.HomeService) client.Object {
	rule := newUnstructured("cilium.io", "v2", "CiliumNetworkPolicy")
	rule.SetNamespace(service.Namespace)
	rule.SetName(objectName(service))
	return rule
}

// ensureRule lets Traefik reach the pods. It blocks nobody else: that is up to cilium-policies,
// and a pod with only this rule stays open to everything.
func (r *HomeServiceReconciler) ensureRule(ctx context.Context, service *v1alpha1.HomeService) error {
	target := &corev1.Service{}
	key := client.ObjectKey{Namespace: service.Namespace, Name: service.ServiceName()}
	if err := r.Get(ctx, key, target); err != nil {
		if apierrors.IsNotFound(err) {
			return fmt.Errorf("there is no Service named %s", key.Name)
		}
		return err
	}
	port := ""
	for _, p := range target.Spec.Ports {
		if p.Name == service.Spec.Port.String() || fmt.Sprint(p.Port) == service.Spec.Port.String() {
			port = p.TargetPort.String()
			if port == "0" {
				port = fmt.Sprint(p.Port)
			}
		}
	}
	if port == "" {
		return fmt.Errorf("the Service %s has no port %s", key.Name, service.Spec.Port.String())
	}
	if len(target.Spec.Selector) == 0 {
		return fmt.Errorf("the Service %s has no selector", key.Name)
	}

	from := map[string]any{"k8s:io.kubernetes.pod.namespace": r.Config.Traefik.Namespace}
	for name, value := range r.Config.Traefik.Labels {
		from[name] = value
	}
	pods := map[string]any{}
	for name, value := range target.Spec.Selector {
		pods[name] = value
	}
	rule := r.newRule(service).(interface {
		client.Object
		UnstructuredContent() map[string]any
	})
	return r.ensure(ctx, service, rule, func() error {
		rule.UnstructuredContent()["spec"] = map[string]any{
			"endpointSelector":  map[string]any{"matchLabels": pods},
			"enableDefaultDeny": map[string]any{"ingress": false, "egress": false},
			"ingress": []any{map[string]any{
				"fromEndpoints": []any{map[string]any{"matchLabels": from}},
				"toPorts":       []any{map[string]any{"ports": []any{map[string]any{"port": port, "protocol": "TCP"}}}},
			}},
		}
		return nil
	})
}
