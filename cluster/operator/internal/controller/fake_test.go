package controller

import (
	"context"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/config"
)

var now = time.Date(2027, 1, 3, 12, 0, 0, 0, time.UTC)

// cluster is one that exists only in memory. It has none of the validation of a real one.
func cluster(t *testing.T, objects ...client.Object) *Shared {
	t.Helper()
	scheme := runtime.NewScheme()
	for _, add := range []func(*runtime.Scheme) error{clientgoscheme.AddToScheme, v1alpha1.AddToScheme} {
		if err := add(scheme); err != nil {
			t.Fatal(err)
		}
	}
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(objects...).WithStatusSubresource(
		&v1alpha1.HomeService{}, &v1alpha1.ExpiringCredential{}, &v1alpha1.VolumeBudget{}, &v1alpha1.VpnEgress{}, &v1alpha1.MaintenanceWindow{}, &corev1.Pod{},
	).Build()
	settings := &config.Config{Domain: "homecloud.internal", Namespace: "homecloud", Image: "operator:test"}
	settings.VM = config.Ref{Namespace: "networking", Name: "vm"}
	settings.Names = config.Ref{Namespace: "kube-system", Name: "coredns-custom"}
	settings.Egress.AllowedCIDRs = []string{"10.42.0.0/16", "10.43.0.0/16"}
	settings.Egress.ProxyURL = "http://gluetun.vpn.svc.cluster.local:8888"
	settings.Egress.Targets = []string{"1.1.1.1:443"}
	settings.Traefik.Namespace = "kube-system"
	return &Shared{Client: c, Direct: c, Config: settings}
}

func request(object client.Object) ctrl.Request {
	return ctrl.Request{NamespacedName: client.ObjectKeyFromObject(object)}
}

func get[T client.Object](t *testing.T, s *Shared, object T) T {
	t.Helper()
	if err := s.Get(context.Background(), client.ObjectKeyFromObject(object), object); err != nil {
		t.Fatal(err)
	}
	return object
}
