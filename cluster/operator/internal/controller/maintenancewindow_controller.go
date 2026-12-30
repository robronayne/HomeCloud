package controller

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"time"

	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"

	v1alpha1 "github.com/robronayne/HomeCloud/cluster/operator/api/v1alpha1"
	"github.com/robronayne/HomeCloud/cluster/operator/internal/notify"
)

const (
	windowFinalizer = prefix + "maintenance"
	pausedBy        = prefix + "paused-by"
	// Falco reports this when a playbook runs or something is installed
	startupFilesRule = "Login or Startup Files Changed on a Pi"
)

// MaintenanceWindowReconciler makes the cluster expect trouble for a while.
type MaintenanceWindowReconciler struct {
	*Shared
	Now func() time.Time
}

func (r *MaintenanceWindowReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).For(&v1alpha1.MaintenanceWindow{}).Complete(r)
}

// times returns when a window opens and closes.
func times(window *v1alpha1.MaintenanceWindow) (time.Time, time.Time, error) {
	duration, err := window.Spec.Duration.Parse()
	if err != nil {
		return time.Time{}, time.Time{}, err
	}
	start := window.CreationTimestamp.Time
	if window.Spec.Start != nil {
		start = window.Spec.Start.Time
	}
	return start, start.Add(duration), nil
}

func (r *MaintenanceWindowReconciler) isOpen(window *v1alpha1.MaintenanceWindow) bool {
	start, end, err := times(window)
	now := r.Now()
	return err == nil && window.DeletionTimestamp == nil && !now.Before(start) && now.Before(end)
}

func (r *MaintenanceWindowReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	window := &v1alpha1.MaintenanceWindow{}
	// Not from memory, which may be a moment old. Then something would happen twice
	if err := r.Direct.Get(ctx, req.NamespacedName, window); err != nil {
		return ctrl.Result{}, client.IgnoreNotFound(err)
	}
	start, end, err := times(window)
	if err != nil {
		return ctrl.Result{}, updateStatus(ctx, r.Client, window, func(w *v1alpha1.MaintenanceWindow) { w.Status.Phase = v1alpha1.WindowInvalid })
	}
	open := r.isOpen(window)

	if window.DeletionTimestamp != nil {
		if !controllerutil.ContainsFinalizer(window, windowFinalizer) {
			return ctrl.Result{}, nil
		}
		// Not being able to reach something must not keep the window from being deleted forever
		_, silenceErr := r.silence(ctx, window, end, false)
		problem := errors.Join(silenceErr, r.pause(ctx))
		if problem == nil {
			problem = r.announceEnd(ctx, window)
		}
		if problem != nil && r.Now().Sub(window.DeletionTimestamp.Time) < 10*time.Minute {
			return ctrl.Result{}, problem
		}
		controllerutil.RemoveFinalizer(window, windowFinalizer)
		return ctrl.Result{}, r.Update(ctx, window)
	}
	if open && controllerutil.AddFinalizer(window, windowFinalizer) {
		if err := r.Update(ctx, window); err != nil {
			return ctrl.Result{}, err
		}
	}

	phase := v1alpha1.WindowClosed
	switch {
	case open:
		phase = v1alpha1.WindowOpen
	case r.Now().Before(start):
		phase = v1alpha1.WindowScheduled
	}
	var silences []string
	var silenceErr, pauseErr error
	// A window that closed long ago has nothing left to do
	settled := phase == window.Status.Phase && phase != v1alpha1.WindowOpen
	if !settled {
		silences, silenceErr = r.silence(ctx, window, end, open)
		pauseErr = r.pause(ctx)
	}
	statusErr := updateStatus(ctx, r.Client, window, func(w *v1alpha1.MaintenanceWindow) {
		// Closed only once everything is back, so that this is tried again otherwise
		if phase == v1alpha1.WindowOpen || (silenceErr == nil && pauseErr == nil) {
			w.Status.Phase = phase
		}
		w.Status.OpensAt, w.Status.ClosesAt = &metav1.Time{Time: start}, &metav1.Time{Time: end}
		if settled {
			return
		}
		// It was closed and then made longer, so it starts again
		if open && w.Status.EndAnnounced {
			w.Status.StartAnnounced, w.Status.EndAnnounced = false, false
		}
		w.Status.Silences = silences
		setCondition(&w.Status.Conditions, w.Generation, onOff("Silenced", open, silenceErr, "The alerts of these machines are silenced", "No alerts are silenced"))
		setCondition(&w.Status.Conditions, w.Generation, onOff("Paused", open, pauseErr, "Workflows and image updates are paused", "Nothing is paused by this"))
	})
	if statusErr != nil {
		return ctrl.Result{}, statusErr
	}

	var announceErr error
	if open && !window.Status.StartAnnounced {
		announceErr = r.announceStart(ctx, window, end)
	} else if phase == v1alpha1.WindowClosed && silenceErr == nil && pauseErr == nil {
		announceErr = r.announceEnd(ctx, window)
		if announceErr == nil && controllerutil.RemoveFinalizer(window, windowFinalizer) {
			announceErr = r.Update(ctx, window)
		}
	}
	if err := errors.Join(silenceErr, pauseErr, announceErr); err != nil {
		return ctrl.Result{}, err
	}
	switch phase {
	case v1alpha1.WindowScheduled:
		return ctrl.Result{RequeueAfter: start.Sub(r.Now()) + time.Second}, nil
	case v1alpha1.WindowOpen:
		// Alertmanager forgets its silences when it restarts, which patching causes
		return ctrl.Result{RequeueAfter: min(end.Sub(r.Now())+time.Second, 30*time.Second)}, nil
	}
	return ctrl.Result{}, nil
}

func onOff(kind string, open bool, err error, on, off string) metav1.Condition {
	if err != nil || open {
		return condition(kind, "Open", err, on)
	}
	return metav1.Condition{Type: kind, Status: metav1.ConditionFalse, Reason: "NotOpen", Message: off}
}

func silencesFor(machines []string, start, end time.Time) []notify.Silence {
	quoted := make([]string, len(machines))
	for i, machine := range machines {
		quoted[i] = regexp.QuoteMeta(machine)
	}
	// Alertmanager matches the whole value, so worker1 is not worker10
	pattern := strings.Join(quoted, "|")
	regex := func(name, value string) notify.Matcher {
		return notify.Matcher{Name: name, Value: value, IsRegex: true, IsEqual: true}
	}
	exact := func(name, value string) notify.Matcher {
		return notify.Matcher{Name: name, Value: value, IsEqual: true}
	}
	return []notify.Silence{
		{StartsAt: start, EndsAt: end, Matchers: []notify.Matcher{regex("alertname", "PiDown|KubernetesDown"), regex("node", pattern)}},
		{StartsAt: start, EndsAt: end, Matchers: []notify.Matcher{
			exact("alertname", "SuspiciousActivity"), exact("rule_name", startupFilesRule), regex("instance", pattern),
		}},
	}
}

func (r *MaintenanceWindowReconciler) silence(ctx context.Context, window *v1alpha1.MaintenanceWindow, end time.Time, open bool) ([]string, error) {
	var wanted []notify.Silence
	if open {
		wanted = silencesFor(window.Spec.Machines, r.Now().UTC(), end.UTC())
	}
	return notify.Silences(ctx, r.Config.AlertmanagerURL, "MaintenanceWindow "+window.Name, wanted)
}

// pause suspends what any open window wants suspended, and resumes what no window does. Only
// what this suspended is ever resumed.
func (r *MaintenanceWindowReconciler) pause(ctx context.Context) error {
	windows := &v1alpha1.MaintenanceWindowList{}
	if err := r.List(ctx, windows); err != nil {
		return err
	}
	workflows, images := "", ""
	for i := range windows.Items {
		w := &windows.Items[i]
		if !r.isOpen(w) {
			continue
		}
		if !w.Spec.KeepWorkflows {
			workflows = w.Name
		}
		if !w.Spec.KeepImageUpdates {
			images = w.Name
		}
	}
	return errors.Join(
		r.suspend(ctx, schema.GroupVersionKind{Group: "argoproj.io", Version: "v1alpha1", Kind: "CronWorkflowList"}, workflows),
		r.suspend(ctx, schema.GroupVersionKind{Group: "image.toolkit.fluxcd.io", Version: "v1", Kind: "ImageUpdateAutomationList"}, images),
	)
}

func (r *MaintenanceWindowReconciler) suspend(ctx context.Context, kind schema.GroupVersionKind, window string) error {
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(kind)
	if err := r.Direct.List(ctx, list); err != nil {
		if meta.IsNoMatchError(err) {
			return nil
		}
		return err
	}
	var problems []error
	for i := range list.Items {
		object := &list.Items[i]
		suspended, _, _ := unstructured.NestedBool(object.Object, "spec", "suspend")
		annotations := object.GetAnnotations()
		_, ours := annotations[pausedBy]
		// Something that was suspended by hand stays that way
		if window != "" && suspended || window == "" && !ours {
			continue
		}
		patch := client.MergeFrom(object.DeepCopy())
		if annotations == nil {
			annotations = map[string]string{}
		}
		if window == "" {
			delete(annotations, pausedBy)
			unstructured.RemoveNestedField(object.Object, "spec", "suspend")
		} else {
			annotations[pausedBy] = window
			_ = unstructured.SetNestedField(object.Object, true, "spec", "suspend")
		}
		object.SetAnnotations(annotations)
		if err := r.Patch(ctx, object, patch); err != nil {
			problems = append(problems, fmt.Errorf("%s: %w", object.GetName(), err))
		}
	}
	return errors.Join(problems...)
}

func (r *MaintenanceWindowReconciler) announceStart(ctx context.Context, window *v1alpha1.MaintenanceWindow, end time.Time) error {
	message := fmt.Sprintf("Their alerts are silenced for %s.", readable(end.Sub(r.Now())))
	if window.Spec.Reason != "" {
		message = window.Spec.Reason + ". " + message
	}
	return r.announce(ctx, window, "Maintenance of "+strings.Join(window.Spec.Machines, ", ")+" has started", message,
		func(w *v1alpha1.MaintenanceWindow) { w.Status.StartAnnounced = true })
}

func (r *MaintenanceWindowReconciler) announceEnd(ctx context.Context, window *v1alpha1.MaintenanceWindow) error {
	// A window that never opened needs no message
	if !window.Status.StartAnnounced || window.Status.EndAnnounced {
		return nil
	}
	return r.announce(ctx, window, "Maintenance of "+strings.Join(window.Spec.Machines, ", ")+" is over", "Alerts are on again, and what was paused is running.",
		func(w *v1alpha1.MaintenanceWindow) { w.Status.EndAnnounced = true })
}

func (r *MaintenanceWindowReconciler) announce(ctx context.Context, window *v1alpha1.MaintenanceWindow, title, message string, done func(*v1alpha1.MaintenanceWindow)) error {
	token, err := r.secretValue(ctx, r.Config.Ntfy.Secret, "token")
	if err == nil {
		err = notify.Send(ctx, r.Config.Ntfy.URL, r.Config.Ntfy.Topic, token, title, message)
	}
	statusErr := updateStatus(ctx, r.Client, window, func(w *v1alpha1.MaintenanceWindow) {
		if err == nil {
			done(w)
		}
		setCondition(&w.Status.Conditions, w.Generation, condition("Announced", "Sent", err, title))
	})
	return errors.Join(err, statusErr)
}

// readable turns 90 minutes into "1 h 30 min".
func readable(d time.Duration) string {
	minutes := int(d.Round(time.Minute).Minutes())
	var parts []string
	for _, unit := range []struct {
		size int
		name string
	}{{24 * 60, "d"}, {60, "h"}, {1, "min"}} {
		if minutes >= unit.size {
			parts = append(parts, fmt.Sprintf("%d %s", minutes/unit.size, unit.name))
			minutes %= unit.size
		}
	}
	if len(parts) == 0 {
		return "less than a minute"
	}
	return strings.Join(parts, " ")
}
