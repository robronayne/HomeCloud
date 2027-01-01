// The operator of HomeCloud. One program with three jobs:
//
//	manager  watches the custom resources
//	agent    runs on each Pi and measures its volumes
//	probe    runs in a test pod and tries to get around the VPN
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"strings"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/runtime"
	utilruntime "k8s.io/apimachinery/pkg/util/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/cache"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/healthz"
	"sigs.k8s.io/controller-runtime/pkg/log/zap"
	"sigs.k8s.io/controller-runtime/pkg/metrics"
	metricsserver "sigs.k8s.io/controller-runtime/pkg/metrics/server"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/config"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/controller"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/probe"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/volumes"
)

func main() {
	command, args := "manager", os.Args[1:]
	if len(args) > 0 && !strings.HasPrefix(args[0], "-") {
		command, args = args[0], args[1:]
	}
	run, known := map[string]func(context.Context, []string) error{"manager": manager, "agent": agent, "probe": test}[command]
	if !known {
		fmt.Fprintln(os.Stderr, "ERROR Unknown command:", command)
		os.Exit(2)
	}
	if err := run(ctrl.SetupSignalHandler(), args); err != nil {
		fmt.Fprintln(os.Stderr, "ERROR", err)
		os.Exit(1)
	}
}

func agent(ctx context.Context, args []string) error {
	flags := flag.NewFlagSet("agent", flag.ExitOnError)
	root := flags.String("root", "/volumes", "the folder of local-path")
	address := flags.String("address", ":8082", "where to serve the sizes")
	interval := flags.Duration("interval", 5*time.Minute, "how often to measure")
	_ = flags.Parse(args)
	return volumes.RunAgent(ctx, *root, os.Getenv("NODE_NAME"), *address, *interval)
}

func test(ctx context.Context, args []string) error {
	flags := flag.NewFlagSet("probe", flag.ExitOnError)
	inside := flags.String("inside", "", "an address in the cluster that has to answer")
	targets := flags.String("targets", "", "addresses on the internet that must not answer")
	settle := flags.Duration("settle", 10*time.Second, "how long to wait first")
	output := flags.String("output", "/dev/termination-log", "where to write the result")
	_ = flags.Parse(args)
	return probe.Run(ctx, *inside, strings.Split(*targets, ","), *settle, *output)
}

func manager(ctx context.Context, args []string) error {
	flags := flag.NewFlagSet("manager", flag.ExitOnError)
	path := flags.String("config", "/etc/homecloud-operator/config.yaml", "the settings")
	secrets := flags.String("secret-namespaces", "", "where secrets may be read")
	_ = flags.Parse(args)
	ctrl.SetLogger(zap.New(zap.UseDevMode(false)))

	settings, err := config.Load(*path)
	if err != nil {
		return err
	}
	scheme := runtime.NewScheme()
	utilruntime.Must(clientgoscheme.AddToScheme(scheme))
	utilruntime.Must(v1alpha1.AddToScheme(scheme))

	readable := map[string]cache.Config{}
	for namespace := range strings.SplitSeq(*secrets, ",") {
		readable[namespace] = cache.Config{}
	}
	mgr, err := ctrl.NewManager(ctrl.GetConfigOrDie(), ctrl.Options{
		Scheme:                 scheme,
		Metrics:                metricsserver.Options{BindAddress: ":8080"},
		HealthProbeBindAddress: ":8081",
		// The Deployment stops the old pod before it starts a new one, so there is only one
		LeaderElection: false,
		Cache: cache.Options{
			DefaultTransform: cache.TransformStripManagedFields(),
			ByObject:         map[client.Object]cache.ByObject{&corev1.Secret{}: {Namespaces: readable}},
		},
		// Not worth keeping in memory, or not allowed to be listed everywhere
		Client: client.Options{Cache: &client.CacheOptions{DisableFor: []client.Object{&corev1.ConfigMap{}, &corev1.Pod{}, &corev1.PersistentVolumeClaim{}}}},
	})
	if err != nil {
		return err
	}
	// Starts with everything it needs, instead of at the first question
	for _, object := range []client.Object{&appsv1.Deployment{}, &appsv1.StatefulSet{}, &appsv1.DaemonSet{}} {
		if _, err := mgr.GetCache().GetInformer(ctx, object); err != nil {
			return err
		}
	}

	exec, err := controller.PodExec(mgr.GetConfig())
	if err != nil {
		return err
	}
	shared := &controller.Shared{Client: mgr.GetClient(), Direct: mgr.GetAPIReader(), Config: settings}
	egress := &controller.VpnEgressReconciler{Shared: shared, Now: time.Now, Control: func(ctx context.Context) bool {
		return len(probe.Direct(ctx, settings.Egress.Targets)) > 0
	}}
	for _, c := range []interface {
		SetupWithManager(ctrl.Manager) error
	}{
		&controller.HomeServiceReconciler{Shared: shared},
		&controller.HouseReconciler{Shared: shared, Now: time.Now},
		&controller.ExpiringCredentialReconciler{Shared: shared, Now: time.Now, Exec: exec, HomeAddress: controller.FindHomeAddress(settings.HomeAddressURLs)},
		&controller.MaintenanceWindowReconciler{Shared: shared, Now: time.Now},
		&controller.VolumeBudgetReconciler{Shared: shared, Now: time.Now, Measure: controller.AskAgents(shared)},
		egress,
	} {
		if err := c.SetupWithManager(mgr); err != nil {
			return err
		}
	}
	metrics.Registry.MustRegister(&controller.Metrics{Shared: shared})
	if err := mgr.AddHealthzCheck("ping", healthz.Ping); err != nil {
		return err
	}
	if err := mgr.AddReadyzCheck("locked-down", egress.LockedDown()); err != nil {
		return err
	}
	return mgr.Start(ctx)
}
