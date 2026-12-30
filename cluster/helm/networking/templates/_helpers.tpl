{{/*
Expand the name of the chart.
*/}}
{{- define "networking.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "networking.fullname" -}}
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
{{- define "networking.chart" -}}
{{- printf "%s-%s" .Chart.Name (.Chart.Version | splitList "+" | first) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "networking.labels" -}}
helm.sh/chart: {{ include "networking.chart" . }}
{{ include "networking.selectorLabels" . }}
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
{{- define "networking.selectorLabels" -}}
app.kubernetes.io/name: {{ include "networking.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}


{{/*
Every name, for CoreDNS. "web" is the address of the services behind Traefik.
*/}}
{{- define "networking.dnsRecords" -}}
errors
cache 30
# The first match wins, so machines come before services
{{- range $name, $address := .Values.machines }}
template IN A {{ $.Values.domain }} {
    match "^{{ $name }}\.{{ $.Values.domain | replace "." "\\." }}\.$"
    answer "{{ "{{ .Name }}" }} 60 IN A {{ $address }}"
    fallthrough
}
{{- end }}
{{- if .Values.vm.address }}
# The VM and its services answer on the VM's own Tailscale address
template IN A {{ .Values.domain }} {
    match "^{{ .Values.vm.name }}\.{{ .Values.domain | replace "." "\\." }}\.$"
    answer "{{ "{{ .Name }}" }} 60 IN A {{ .Values.vm.address }}"
    fallthrough
}
{{- end }}
# homecloud-operator adds a file with the services on the VM to this ConfigMap
import /etc/coredns/custom/*.names
# Any other name is a service behind Traefik
template IN A {{ .Values.domain }} {
    answer "{{ "{{ .Name }}" }} 60 IN A {{ .web }}"
}
# No IPv6. An empty answer keeps clients from treating the name as missing
template IN ANY {{ .Values.domain }} {
    rcode NOERROR
}
{{- end }}
