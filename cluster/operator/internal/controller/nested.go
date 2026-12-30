package controller

import "k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"

var (
	setNested   = unstructured.SetNestedField
	nestedSlice = unstructured.NestedSlice
)
