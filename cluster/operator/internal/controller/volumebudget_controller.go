package controller

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"slices"
	"strconv"
	"sync"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/volumes"
)

const (
	stoppedBy    = prefix + "stopped-by-volume-budget"
	replicasBack = prefix + "replicas-before-stop"
	// Older than this, a size says nothing about now
	sizeMaxAge     = 30 * time.Minute
	budgetInterval = time.Minute
)

// Measurement is the size of one volume, and the Pi it is on.
type Measurement struct {
	volumes.Size
	Node string
}

// VolumeBudgetReconciler compares what claims use with what they may use.
type VolumeBudgetReconciler struct {
	*Shared
	Now func() time.Time
	// The size of each PersistentVolume
	Measure func(ctx context.Context) (map[string]Measurement, error)
}

func (r *VolumeBudgetReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).For(&v1alpha1.VolumeBudget{}).Complete(r)
}

func (r *VolumeBudgetReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	budget := &v1alpha1.VolumeBudget{}
	err := r.Get(ctx, req.NamespacedName, budget)
	if client.IgnoreNotFound(err) != nil {
		return ctrl.Result{}, err
	}
	if err != nil || budget.DeletionTimestamp != nil {
		// Nothing would start it again otherwise
		_, err := r.start(ctx, req.Namespace, req.Name)
		return ctrl.Result{}, err
	}

	size, measureErr := r.used(ctx, budget)
	phase := decide(budget, size, measureErr)
	var actErr error
	switch phase {
	case v1alpha1.BudgetStopped:
		actErr = r.stop(ctx, budget)
	case v1alpha1.BudgetOK:
		_, actErr = r.start(ctx, budget.Namespace, budget.Name)
	case v1alpha1.BudgetOver:
		// Between the limits it stays as it is, or it would start and stop all the time
		if budget.Spec.HardLimit == nil {
			_, actErr = r.start(ctx, budget.Namespace, budget.Name)
		}
	}
	stopped, listErr := r.stopped(ctx, budget.Namespace, budget.Name)
	names := []string{}
	for _, w := range stopped {
		names = append(names, w.GetName())
	}
	if len(names) > 0 && phase == v1alpha1.BudgetOver {
		phase = v1alpha1.BudgetStopped
	}

	statusErr := updateStatus(ctx, r.Client, budget, func(b *v1alpha1.VolumeBudget) {
		b.Status.Phase = phase
		b.Status.Stopped = names
		if measureErr == nil {
			b.Status.Used = resource.NewQuantity(roundUp(size.Bytes), resource.BinarySI).String()
			b.Status.Node, b.Status.MeasuredAt = size.Node, &metav1.Time{Time: size.MeasuredAt}
		}
		setCondition(&b.Status.Conditions, b.Generation, condition("Measured", "Measured", measureErr, "The agent on its Pi measures it"))
		var problem error
		switch {
		case actErr != nil:
			problem = actErr
		case phase == v1alpha1.BudgetInvalid:
			problem = errors.New("the hard limit has to be above the soft limit")
		case phase == v1alpha1.BudgetStopped:
			problem = errors.New("it reached the hard limit, so what uses it is stopped until it is below the soft limit")
		case phase == v1alpha1.BudgetOver:
			problem = errors.New("it is above the soft limit")
		case phase == v1alpha1.BudgetUnknown:
			return
		}
		setCondition(&b.Status.Conditions, b.Generation, condition("WithinLimits", "Within", problem, "It is below the soft limit"))
	})
	if err := errors.Join(actErr, listErr, statusErr); err != nil {
		return ctrl.Result{}, err
	}
	return ctrl.Result{RequeueAfter: budgetInterval}, nil
}

// roundUp to whole MiB, or the status would change at every look.
func roundUp(bytes int64) int64 { return (bytes + 1<<20 - 1) >> 20 << 20 }

func decide(budget *v1alpha1.VolumeBudget, size Measurement, err error) string {
	soft, hard := budget.Spec.SoftLimit, budget.Spec.HardLimit
	switch {
	case hard != nil && hard.Cmp(soft) <= 0:
		return v1alpha1.BudgetInvalid
	// Never stop something because of a number that may be wrong
	case err != nil:
		return v1alpha1.BudgetUnknown
	case hard != nil && size.Bytes >= hard.Value():
		return v1alpha1.BudgetStopped
	case size.Bytes >= soft.Value():
		return v1alpha1.BudgetOver
	}
	return v1alpha1.BudgetOK
}

func (r *VolumeBudgetReconciler) used(ctx context.Context, budget *v1alpha1.VolumeBudget) (Measurement, error) {
	claim := &corev1.PersistentVolumeClaim{}
	if err := r.Get(ctx, client.ObjectKey{Namespace: budget.Namespace, Name: budget.Spec.ClaimName}, claim); err != nil {
		return Measurement{}, err
	}
	if claim.Spec.VolumeName == "" {
		return Measurement{}, errors.New("the claim has no volume yet")
	}
	sizes, err := r.Measure(ctx)
	size, found := sizes[claim.Spec.VolumeName]
	switch {
	case !found && err != nil:
		return Measurement{}, err
	case !found:
		return Measurement{}, errors.New("no agent has measured it. Is its Pi on?")
	case r.Now().Sub(size.MeasuredAt) > sizeMaxAge:
		return Measurement{}, fmt.Errorf("the last measurement is from %s", size.MeasuredAt.Format(time.RFC3339))
	}
	return size, nil
}

// scalable lists what can be scaled in a namespace.
func (r *VolumeBudgetReconciler) scalable(ctx context.Context, namespace string) ([]workload, error) {
	deployments, sets := &appsv1.DeploymentList{}, &appsv1.StatefulSetList{}
	if err := errors.Join(r.List(ctx, deployments, client.InNamespace(namespace)), r.List(ctx, sets, client.InNamespace(namespace))); err != nil {
		return nil, err
	}
	var all []workload
	for i := range deployments.Items {
		all = append(all, describe(deployments.Items[i].DeepCopy()))
	}
	for i := range sets.Items {
		all = append(all, describe(sets.Items[i].DeepCopy()))
	}
	return all, nil
}

func kindOf(w workload) string {
	if _, ok := w.Object.(*appsv1.StatefulSet); ok {
		return "StatefulSet"
	}
	return "Deployment"
}

func (r *VolumeBudgetReconciler) stop(ctx context.Context, budget *v1alpha1.VolumeBudget) error {
	all, err := r.scalable(ctx, budget.Namespace)
	if err != nil {
		return err
	}
	found := 0
	var problems []error
	for _, w := range all {
		uses := slices.ContainsFunc(w.template.Spec.Volumes, func(v corev1.Volume) bool {
			return v.PersistentVolumeClaim != nil && v.PersistentVolumeClaim.ClaimName == budget.Spec.ClaimName
		})
		if len(budget.Spec.Stop) > 0 {
			uses = slices.Contains(budget.Spec.Stop, v1alpha1.Workload{Kind: kindOf(w), Name: w.GetName()})
		}
		if !uses {
			continue
		}
		found++
		replicas := valueOr(*w.replicas, 1)
		if replicas == 0 {
			continue
		}
		patch := client.MergeFrom(w.DeepCopyObject().(client.Object))
		annotations := w.GetAnnotations()
		if annotations == nil {
			annotations = map[string]string{}
		}
		annotations[stoppedBy], annotations[replicasBack] = budget.Name, strconv.Itoa(int(replicas))
		w.SetAnnotations(annotations)
		zero := int32(0)
		*w.replicas = &zero
		if err := r.Patch(ctx, w.Object, patch); err != nil {
			problems = append(problems, fmt.Errorf("cannot stop %s: %w", w.GetName(), err))
			continue
		}
		log.FromContext(ctx).Info("Stopped a service, because its volume reached the hard limit", "workload", w.GetName())
	}
	if found == 0 {
		return errors.New("it is over the hard limit, but nothing that can be stopped uses it")
	}
	return errors.Join(problems...)
}

func (r *VolumeBudgetReconciler) stopped(ctx context.Context, namespace, budget string) ([]workload, error) {
	all, err := r.scalable(ctx, namespace)
	return slices.DeleteFunc(all, func(w workload) bool { return w.GetAnnotations()[stoppedBy] != budget }), err
}

func (r *VolumeBudgetReconciler) start(ctx context.Context, namespace, budget string) (int, error) {
	stopped, err := r.stopped(ctx, namespace, budget)
	if err != nil {
		return 0, err
	}
	var problems []error
	for _, w := range stopped {
		patch := client.MergeFrom(w.DeepCopyObject().(client.Object))
		annotations := w.GetAnnotations()
		// Someone may have started it by hand, or Flux did
		if valueOr(*w.replicas, 1) == 0 {
			replicas, err := strconv.ParseInt(annotations[replicasBack], 10, 32)
			if err != nil || replicas < 1 {
				replicas = 1
			}
			number := int32(replicas)
			*w.replicas = &number
		}
		delete(annotations, stoppedBy)
		delete(annotations, replicasBack)
		w.SetAnnotations(annotations)
		if err := r.Patch(ctx, w.Object, patch); err != nil {
			problems = append(problems, fmt.Errorf("cannot start %s: %w", w.GetName(), err))
			continue
		}
		log.FromContext(ctx).Info("Started a service again", "workload", w.GetName())
	}
	return len(stopped), errors.Join(problems...)
}

// AskAgents gets the sizes from the agent on every Pi. Several budgets share one answer.
func AskAgents(s *Shared) func(ctx context.Context) (map[string]Measurement, error) {
	var lock sync.Mutex
	var last map[string]Measurement
	var lastErr error
	var asked time.Time
	httpClient := &http.Client{Timeout: 10 * time.Second}

	ask := func(ctx context.Context, address string, into map[string]Measurement) error {
		request, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://"+address+"/volumes", nil)
		if err != nil {
			return err
		}
		response, err := httpClient.Do(request)
		if err != nil {
			return err
		}
		defer response.Body.Close()
		var report volumes.Report
		if err := json.NewDecoder(response.Body).Decode(&report); err != nil {
			return err
		}
		for name, size := range report.Volumes {
			into[name] = Measurement{Size: size, Node: report.Node}
		}
		return nil
	}

	return func(ctx context.Context) (map[string]Measurement, error) {
		lock.Lock()
		defer lock.Unlock()
		if time.Since(asked) < 20*time.Second {
			return last, lastErr
		}
		pods := &corev1.PodList{}
		if err := s.Direct.List(ctx, pods, client.InNamespace(s.Config.Namespace), client.MatchingLabels(s.Config.Agent.Labels)); err != nil {
			return nil, err
		}
		result := map[string]Measurement{}
		var problems []error
		for _, pod := range pods.Items {
			if pod.Status.PodIP == "" || pod.DeletionTimestamp != nil {
				continue
			}
			if err := ask(ctx, net.JoinHostPort(pod.Status.PodIP, strconv.Itoa(s.Config.Agent.Port)), result); err != nil {
				problems = append(problems, fmt.Errorf("the agent on %s does not answer: %w", pod.Spec.NodeName, err))
			}
		}
		last, lastErr, asked = result, errors.Join(problems...), time.Now()
		return last, lastErr
	}
}
