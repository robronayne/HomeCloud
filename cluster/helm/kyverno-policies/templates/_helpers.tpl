{{/*
Create chart name and version as used by the chart label.
Flux adds "+<commit>" to the version. It is left out, or every commit would change every rule.
*/}}
{{- define "kyverno-policies.chart" -}}
{{- printf "%s-%s" .Chart.Name (.Chart.Version | splitList "+" | first) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "kyverno-policies.labels" -}}
helm.sh/chart: {{ include "kyverno-policies.chart" . }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- with .Values.metadata.labels }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
The parts that every rule has. Usage:
  include "kyverno-policies.common" (dict "root" . "name" "rule" "apiGroups" "" "resources" "pods")
A rule for pods also checks what creates pods, so that deploying fails right away with the reason.
*/}}
{{- define "kyverno-policies.common" -}}
{{- $policy := index .root.Values.policies .name -}}
validationActions: [{{ $policy.action }}]
failurePolicy: Ignore
webhookConfiguration:
  timeoutSeconds: 5
{{- if eq .resources "pods" }}
autogen:
  podControllers:
    controllers: [deployments, statefulsets, daemonsets, jobs, cronjobs]
{{- end }}
matchConstraints:
  namespaceSelector:
    matchExpressions:
      - key: kubernetes.io/metadata.name
        operator: NotIn
        values: {{ concat .root.Values.systemNamespaces ($policy.exceptNamespaces | default list) | toJson }}
  resourceRules:
    - apiGroups: [""]
      apiVersions: [v1]
      operations: [CREATE, UPDATE]
      resources: [{{ .resources }}]
{{- end }}

{{/*
Every container of a pod, for the "variables" of a rule
*/}}
{{- define "kyverno-policies.containers" -}}
- name: containers
  expression: >-
    object.spec.containers
    + object.spec.?initContainers.orValue([])
    + object.spec.?ephemeralContainers.orValue([])
{{- end }}
