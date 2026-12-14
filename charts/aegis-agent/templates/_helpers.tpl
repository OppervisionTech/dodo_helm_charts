{{/*
----------------------------------------------------------------------
aegis-agent.nonPrivilegedGuards — Fails the render when the non-privileged
agent would run as root, in group 0, as nobody or with an added capability
(HU293).
As root, the agent could write the node's cgroup files through the host
/sys mount and read other root processes through the host /proc mount;
with SYS_PTRACE it could read and write the host root. Group 0 comes only
from the logs collector (fsGroup is a supplementary group of every
container). 65534 is nobody, the uid of other workloads on the node, and
also what a missing or null runAsUser becomes. The non-privileged mode is a
dedicated non-root uid; host-level access is agent.privileged.
Ids are read through aegis.securityId, so text, -0.0 and int64 values get
the same treatment as in the pod security context.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.nonPrivilegedGuards" -}}
{{- $raw := .Values.podSecurityContext -}}
{{- if not (or (kindIs "invalid" $raw) (kindIs "map" $raw)) -}}
{{- fail (printf "podSecurityContext must be a map, got %s" (kindOf $raw)) -}}
{{- end -}}
{{- $psc := $raw | default dict -}}
{{- $reuse := "Upgrading with --reuse-values from chart 0.3.8 or older brings back its root defaults: upgrade with --reset-then-reuse-values instead" -}}
{{- range $key := list "runAsUser" "runAsGroup" "fsGroup" -}}
{{- if eq (include "aegis.securityId" (dict "psc" $psc "key" $key)) "0" -}}
{{- fail (printf "podSecurityContext.%s cannot be 0 in the non-privileged mode: the agent runs as a dedicated non-root uid and gid. Set runAsUser, runAsGroup and fsGroup to ids that no other process on the node uses (the default is 61000), or set agent.privileged=true to run as root on the node. %s" $key $reuse) -}}
{{- end -}}
{{- end -}}
{{- if eq (include "aegis.securityId" (dict "psc" $psc "key" "runAsUser")) "65534" -}}
{{- fail "podSecurityContext.runAsUser cannot be 65534 in the non-privileged mode: it is nobody, the uid of other workloads on the node, whose processes the agent could then read. A missing or null runAsUser is 65534 too. Set a uid that no other process on the node uses (the default is 61000)" -}}
{{- end -}}
{{- $csc := .Values.containerSecurityContext | default dict -}}
{{- if and (kindIs "map" $csc) $csc.addCapabilities -}}
{{- fail (printf "containerSecurityContext.addCapabilities must be empty in the non-privileged mode: the agent runs as a dedicated non-root uid, which gets no added capability, and a capability on a root container can reach the node. For host-level access, set agent.privileged=true. %s" $reuse) -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis-agent.stateInitImage — repository[:tag][@digest] of the
prepare-state init container, from .Values.stateInit.image.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.stateInitImage" -}}
{{- $si := .Values.stateInit | default dict -}}
{{- $img := $si.image | default dict -}}
{{- $repo := required "stateInit.image.repository is required: the prepare-state init container hands the agent state directories to the agent uid. Upgrading with --reuse-values from chart 0.3.8 or older leaves it out: upgrade with --reset-then-reuse-values instead" $img.repository -}}
{{- if and (not $img.tag) (not $img.digest) -}}
{{- fail "stateInit.image needs a tag or a digest" -}}
{{- end -}}
{{- if and $img.digest (not (regexMatch "^sha256:[a-f0-9]{64}$" (toString $img.digest))) -}}
{{- fail "stateInit.image.digest must be sha256: followed by 64 lowercase hex digits, or empty" -}}
{{- end -}}
{{- $repo -}}
{{- with $img.tag }}:{{ . }}{{ end -}}
{{- with $img.digest }}@{{ . }}{{ end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis-agent.stateInitPullPolicy — stateInit.image.pullPolicy, one of the
three Kubernetes values (empty: IfNotPresent).
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.stateInitPullPolicy" -}}
{{- $si := .Values.stateInit | default dict -}}
{{- $img := $si.image | default dict -}}
{{- $policy := $img.pullPolicy | default "IfNotPresent" | toString -}}
{{- if not (has $policy (list "Always" "IfNotPresent" "Never")) -}}
{{- fail "stateInit.image.pullPolicy must be Always, IfNotPresent or Never" -}}
{{- end -}}
{{- $policy -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis-agent.stateInitContainer — The prepare-state init container of the
non-privileged mode (HU293).
The kubelet creates the two state hostPaths as root 0755, and fsGroup does
not apply to hostPath, so this root container hands them to the agent uid
and gid and closes their top directories to 0700.
- CHOWN changes any owner. chmod runs first, while root still owns the top
  directory, because without FOWNER only the owner changes the mode.
- DAC_OVERRIDE lets it walk subdirectories the agent already owns (0700),
  after a uid change or a privileged run. Never DAC_READ_SEARCH: it allows
  open_by_handle_at, which opens any file of the node's filesystem from a
  hostPath.
- chown -h and find without -L never follow a link; -xdev stays on the
  volume; names go straight to chown, never through a shell.
- A file with other hard links is never handed over: a process of the node
  with the agent's uid could link a node file into the state directory
  (with fs.protected_hardlinks off), and chown -h does not stop that. The
  init fails and names the files instead.
- It cannot clear setuid from a file of another owner (that needs FOWNER):
  root's setuid files are cleared by the chown, and a setuid file of the
  agent's own uid only gives that uid.
- It mounts the two state directories and an empty dir over the service
  account token path, so it gets no API token. Nothing from the values
  reaches its command or security context, only the validated uid and gid.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.stateInitContainer" -}}
{{- $psc := .Values.podSecurityContext | default dict -}}
{{- $si := .Values.stateInit | default dict -}}
- name: prepare-state
  image: {{ include "aegis-agent.stateInitImage" . | quote }}
  imagePullPolicy: {{ include "aegis-agent.stateInitPullPolicy" . | quote }}
  command:
    - /bin/sh
    - -c
    - |
      set -eu
      for d in /state/agent /state/identity; do
        if [ "$(stat -c '%u:%g %a' "$d")" != "${AGENT_UID}:${AGENT_GID} 700" ]; then
          chown -h 0:0 "$d"
          chmod 0700 "$d"
        fi
        find "$d" -xdev \( ! -user "$AGENT_UID" -o ! -group "$AGENT_GID" \) \( -type d -o -links 1 \) -exec chown -h "${AGENT_UID}:${AGENT_GID}" {} +
        left=$(find "$d" -xdev \( ! -user "$AGENT_UID" -o ! -group "$AGENT_GID" \) -print)
        if [ -n "$left" ]; then
          echo "prepare-state: these files have other hard links and keep their owner: $left" >&2
          exit 1
        fi
      done
  env:
    - name: AGENT_UID
      value: {{ include "aegis.securityId" (dict "psc" $psc "key" "runAsUser") | quote }}
    - name: AGENT_GID
      value: {{ include "aegis.securityId" (dict "psc" $psc "key" "runAsGroup") | quote }}
  securityContext:
    runAsUser: 0
    runAsGroup: 0
    runAsNonRoot: false
    readOnlyRootFilesystem: true
    allowPrivilegeEscalation: false
    capabilities:
      drop:
        - ALL
      add:
        - CHOWN
        - DAC_OVERRIDE
  {{- with $si.resources }}
  resources:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  volumeMounts:
    - name: buffer
      mountPath: /state/agent
    - name: host-identity
      mountPath: /state/identity
    - name: no-sa-token
      mountPath: /var/run/secrets/kubernetes.io/serviceaccount
      readOnly: true
{{- end }}
