{{/*
Expand the name of the chart.
*/}}
{{- define "loki.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "loki.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
Flux adds "+<commit>" to the version. It is left out, or every commit would restart the pods.
*/}}
{{- define "loki.chart" -}}
{{- printf "%s-%s" .Chart.Name (.Chart.Version | splitList "+" | first) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "loki.labels" -}}
helm.sh/chart: {{ include "loki.chart" . }}
{{ include "loki.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- with .Values.metadata.labels }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "loki.selectorLabels" -}}
app.kubernetes.io/name: {{ include "loki.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Garage settings that Loki and the importer share
*/}}
{{- define "loki.garageEnv" -}}
- name: GARAGE_REGION
  value: {{ .Values.garage.region | quote }}
- name: LOKI_BUCKET
  value: {{ .Values.garage.bucket | quote }}
- name: GARAGE_ACCESS_KEY
  valueFrom:
    secretKeyRef:
      name: {{ .Values.garage.secretName }}
      key: accesskey
- name: GARAGE_SECRET_KEY
  valueFrom:
    secretKeyRef:
      name: {{ .Values.garage.secretName }}
      key: secretkey
{{- end }}

{{/*
Settings for import_logs.py
*/}}
{{- define "loki.importerEnv" -}}
- name: GARAGE_ENDPOINT
  value: "http://{{ .Values.garage.endpoint }}"
{{ include "loki.garageEnv" . }}
- name: GARAGE_BUCKET
  value: {{ .Values.importer.bucket | quote }}
- name: SERVICE
  value: {{ .Values.importer.service | quote }}
- name: LOKI_URL
  value: http://127.0.0.1:3100
- name: FILE_RETENTION
  value: {{ .Values.retention | quote }}
- name: INTERVAL_SECONDS
  value: {{ .Values.importer.intervalSeconds | quote }}
- name: STATE_FILE
  value: /loki/importer-state.json
{{- end }}
