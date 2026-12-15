{{ define "spartan.worker" }}
{{- $logSidecar := list $ true (include "spartan.logSidecar.sharedFrom" (list $ true)) }}
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ include "spartan.fullname" $ }}-worker-{{ .worker.name }}
  labels:
    {{- include "spartan.labels" $ | nindent 4 }}
    tier: "worker"
  {{- with .worker.deploymentAnnotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  {{- if not (or (.worker.autoscaling | default dict).enabled (.worker.keda | default dict).enabled) }}
  replicas: {{ .worker.replicaCount | default 1 }}
  {{- end }}
  {{- with .worker.progressDeadlineSeconds }}
  progressDeadlineSeconds: {{ . }}
  {{- end }}
  selector:
    matchLabels:
      {{- include "spartan.workerLabels" $ | nindent 6 }}
      tier: "worker"
  template:
    metadata:
      annotations:
        checksum/configmap: {{ include (print $.Template.BasePath "/configmap.yaml") $ | sha256sum }}
        checksum/secret: {{ include (print $.Template.BasePath "/secret.yaml") $ | sha256sum }}
        {{- if .worker.podAnnotations }}
        {{- with .worker.podAnnotations }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
        {{- else }}
        {{- with $.Values.podAnnotations }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
        {{- end }}
        {{- if .Values.observability.logs.fileSidecar.enabled }}
        checksum/log-sidecar: {{ include (print $.Template.BasePath "/log-sidecar-configmap.yaml") $ | sha256sum }}
        {{- end }}
      labels:
        {{- include "spartan.workerLabels" $ | nindent 8 }}
        tier: "worker"
        {{- include "spartan.podLabels" . | nindent 8 }}
    spec:
      {{- with .Values.imagePullSecrets }}
      imagePullSecrets:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      serviceAccountName: {{ include "spartan.serviceAccountName" $ }}
      securityContext:
        {{- toYaml .Values.podSecurityContext | nindent 8 }}
      terminationGracePeriodSeconds: {{ .worker.terminationGracePeriodSeconds | default 180 }}
      {{- if .Values.datadog.enabled }}
      shareProcessNamespace: true
      {{- end }}
      {{- if .Values.observability.logs.fileSidecar.enabled }}
      initContainers:
        {{- include "spartan.logSidecar.container" $logSidecar | nindent 8 }}
      {{- end }}
      containers:
        - name: {{ include "spartan.containerName" . }}
          {{- if .worker.command }}
          command:
            - {{ default "/bin/sh" .worker.shell }}
            - -c
            - {{ .worker.command }}
          {{- end }}
          securityContext:
            {{- toYaml .Values.securityContext | nindent 12 }}
          {{- if and (.worker.customImage) (.worker.customImage.enabled) }}
          image: {{ .worker.customImage.image }}
          {{- else }}
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag | default "latest" }}"
          {{- end }}
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          {{- with .worker.ports }}
          ports:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with .worker.livenessProbe }}
          livenessProbe: {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with .worker.startupProbe }}
          startupProbe: {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with .worker.readinessProbe }}
          readinessProbe: {{- toYaml . | nindent 12 }}
          {{- end }}
          resources:
            {{- toYaml .worker.resources | nindent 12 }}
          envFrom:
            {{- if .Values.secret.asEnv.enabled }}
            - secretRef:
                name: {{ include "spartan.secretAsEnv" $ }}
            {{- end }}
            {{- if .Values.secret.externalSecretEnv.enabled }}
            - secretRef:
                name: {{ .Values.secret.externalSecretEnv.name }}
            {{- end }}
            {{- if .Values.configMap.asEnv.enabled }}
            - configMapRef:
                name: {{ include "spartan.configMapAsEnv" $ }}
            {{- end }}
            {{- if .Values.configMap.externalConfigMapEnv.enabled }}
            - configMapRef:
                name: {{ .Values.configMap.externalConfigMapEnv.name }}
            {{- end }}
          env:
          {{- if .Values.datadog.enabled }}
            - name: DD_KUBERNETES_KUBELET_NODENAME
              valueFrom:
                fieldRef:
                  apiVersion: v1
                  fieldPath: spec.nodeName
            - name: DD_LOGS_ENABLED
              value: "true"
            - name: DD_LOGS_INJECTION
              value: "true"
            - name: DD_LOGS_CONFIG_CONTAINER_COLLECT_ALL
              value: "true"
            - name: DD_ORCHESTRATOR_EXPLORER_ENABLED
              value: {{ .Values.datadog.orchestratorExplorerEnabled | quote }}
            - name: DD_PROCESS_AGENT_ENABLED
              value: "true"
            - name: DD_CLUSTER_AGENT_ENABLED
              value: {{ .Values.datadog.clusterAgentEnabled | quote }}
            {{- if not .Values.datadog.cloudProviderMetadataEnabled }}
            - name: DD_CLOUD_PROVIDER_METADATA
              value: ""
            {{- end }}
          {{- end }}
          {{- if or .Values.extraEnvs .worker.extraEnvs }}
          {{- include "spartan.extraEnvs" (dict "lists" (list .Values.extraEnvs .worker.extraEnvs)) | nindent 12 }}
          {{- end }}
          volumeMounts:
          {{- if .Values.secret.asFile.enabled }}
            - name: {{ include "spartan.secretAsFile" $ }}
              readOnly: true
              mountPath: {{ .Values.secret.asFile.mountPath | quote }}
          {{- end }}
          {{- if .Values.secret.externalSecretFile.enabled }}
            - name: {{ .Values.secret.externalSecretFile.name }}
              readOnly: true
              mountPath: {{ .Values.secret.externalSecretFile.mountPath | quote }}
          {{- end }}
          {{- if .Values.configMap.asFile.enabled }}
            - name: {{ include "spartan.configMapAsFile" $ }}
              readOnly: true
              mountPath: {{ .Values.configMap.asFile.mountPath | quote }}
          {{- end }}
          {{- if .Values.configMap.externalConfigMapFile.enabled }}
            - name: {{ .Values.configMap.externalConfigMapFile.name }}
              readOnly: true
              mountPath: {{ .Values.configMap.externalConfigMapFile.mountPath | quote }}
          {{- end }}
          {{- range .Values.sidecars }}
          {{- if .sharedVolume }}
            - name: sidecar-volume
              readOnly: false
              mountPath: {{ .sharedVolume.mountPath }}
              subPath: {{ .name }}
          {{- end }}
          {{- end }}
          {{- if .Values.observability.logs.fileSidecar.enabled }}
            {{- include "spartan.logSidecar.appMount" $logSidecar | nindent 12 }}
          {{- end }}

        {{- range $sidecar := .Values.sidecars }}
        {{ include "sidecar.template" (dict "sidecar" $sidecar "Values" $.Values "Chart" $.Chart "Release" $.Release) | indent 8 }}
        {{- end }}
      {{- with .Values.nodeSelector }}
      nodeSelector:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.affinity }}
      affinity:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.tolerations }}
      tolerations:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- if .worker.topologySpreadConstraints }}
      topologySpreadConstraints:
        {{- toYaml .worker.topologySpreadConstraints | nindent 8 }}
      {{- else if .Values.topologySpreadConstraints }}
      topologySpreadConstraints:
        {{- toYaml .Values.topologySpreadConstraints | nindent 8 }}
      {{- end }}
      volumes:
      {{- if .Values.secret.asFile.enabled }}
        - name: {{ include "spartan.secretAsFile" $ }}
          secret:
            secretName: {{ include "spartan.secretAsFile" $ }}
      {{- end }}
      {{- if .Values.secret.externalSecretFile.enabled }}
        - name: {{ .Values.secret.externalSecretFile.name }}
          secret:
            secretName: {{ .Values.secret.externalSecretFile.name }}
      {{- end }}
      {{- if .Values.configMap.asFile.enabled }}
        - name: {{ include "spartan.configMapAsFile" $ }}
          configMap:
            name: {{ include "spartan.configMapAsFile" $ }}
      {{- end }}
      {{- if .Values.configMap.externalConfigMapFile.enabled }}
        - name: {{ .Values.configMap.externalConfigMapFile.name }}
          configMap:
            name: {{ .Values.configMap.externalConfigMapFile.name }}
      {{- end }}
      {{- if .Values.sidecars }}
        - name: sidecar-volume
          emptyDir: {}
      {{- end }}
      {{- if .Values.observability.logs.fileSidecar.enabled }}
        {{- include "spartan.logSidecar.volumes" $logSidecar | nindent 8 }}
      {{- end }}
{{ end }}
