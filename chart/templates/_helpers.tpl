{{/* Format the chart name and version as a Kubernetes label value. */}}
{{- define "flask-aws-monitor.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- /* Share standard application labels across all resources in this release. */}}

{{- define "flask-aws-monitor.labels" -}}
helm.sh/chart: {{ include "flask-aws-monitor.chart" . }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- /* Include the application version when the chart declares one. */}}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}
