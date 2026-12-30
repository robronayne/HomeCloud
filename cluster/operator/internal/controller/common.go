// Package controller makes the cluster match the custom resources.
package controller

import (
	"context"
	"fmt"
	"strings"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/equality"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/util/retry"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"

	"github.com/robronayne/HomeCloud/cluster/operator/internal/config"
)

const (
	prefix    = "homecloud.internal/"
	managedBy = "homecloud-operator"
)

// Shared is what every controller needs.
type Shared struct {
	client.Client
	// Reads straight from Kubernetes, for things that are not worth keeping in memory
	Direct client.Reader
	Config *config.Config
}

func labels() map[string]string {
	return map[string]string{"app.kubernetes.io/managed-by": managedBy}
}

func newUnstructured(group, version, kind string) *unstructured.Unstructured {
	object := &unstructured.Unstructured{}
	object.SetGroupVersionKind(schema.GroupVersionKind{Group: group, Version: version, Kind: kind})
	return object
}

// ensure creates or updates something that belongs to owner. It never takes over something that
// was made by someone else.
func (s *Shared) ensure(ctx context.Context, owner, object client.Object, change func() error) error {
	_, err := controllerutil.CreateOrUpdate(ctx, s.Client, object, func() error {
		if object.GetResourceVersion() != "" && !metav1.IsControlledBy(object, owner) {
			return fmt.Errorf("%s exists already, and was not made for this", object.GetName())
		}
		merged := object.GetLabels()
		if merged == nil {
			merged = map[string]string{}
		}
		for key, value := range labels() {
			merged[key] = value
		}
		object.SetLabels(merged)
		if err := change(); err != nil {
			return err
		}
		return controllerutil.SetControllerReference(owner, object, s.Scheme())
	})
	return err
}

// remove deletes something, if it belongs to owner.
func (s *Shared) remove(ctx context.Context, owner, object client.Object) error {
	err := s.Get(ctx, client.ObjectKeyFromObject(object), object)
	if apierrors.IsNotFound(err) || meta.IsNoMatchError(err) {
		return nil
	}
	if err != nil || !metav1.IsControlledBy(object, owner) {
		return err
	}
	return client.IgnoreNotFound(s.Delete(ctx, object))
}

// secretValue reads one key of a secret.
func (s *Shared) secretValue(ctx context.Context, ref config.Ref, key string) (string, error) {
	secret := &corev1.Secret{}
	if err := s.Direct.Get(ctx, types.NamespacedName{Namespace: ref.Namespace, Name: ref.Name}, secret); err != nil {
		return "", err
	}
	if len(secret.Data[key]) == 0 {
		return "", fmt.Errorf("the secret %s/%s has no %s", ref.Namespace, ref.Name, key)
	}
	return string(secret.Data[key]), nil
}

// updateStatus changes the status of an object, and tries again if someone else did too.
func updateStatus[T client.Object](ctx context.Context, c client.Client, object T, change func(T)) error {
	return retry.RetryOnConflict(retry.DefaultRetry, func() error {
		before := object.DeepCopyObject()
		change(object)
		if equality.Semantic.DeepEqual(before, object) {
			return nil
		}
		err := c.Status().Update(ctx, object)
		if apierrors.IsConflict(err) {
			if getErr := c.Get(ctx, client.ObjectKeyFromObject(object), object); getErr != nil {
				return getErr
			}
		}
		return client.IgnoreNotFound(err)
	})
}

// condition is True without an error, and otherwise False with the error as its message.
func condition(kind, reason string, err error, message string) metav1.Condition {
	result := metav1.Condition{Type: kind, Status: metav1.ConditionTrue, Reason: reason, Message: message}
	if err != nil {
		result.Status = metav1.ConditionFalse
		result.Reason = "Failed"
		if meta.IsNoMatchError(err) {
			result.Reason = "NotInstalled"
		}
		result.Message = shorten(err.Error())
	}
	return result
}

func shorten(text string) string {
	text = strings.TrimSpace(text)
	if len(text) > 500 {
		text = strings.ToValidUTF8(text[:500], "") + "..."
	}
	return text
}

func setCondition(conditions *[]metav1.Condition, generation int64, new metav1.Condition) {
	new.ObservedGeneration = generation
	meta.SetStatusCondition(conditions, new)
}
