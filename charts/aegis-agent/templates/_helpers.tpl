{{/*
----------------------------------------------------------------------
aegis-agent.booleanGuards — Fails the render when a boolean of the chart is
not true or false (HU313).
A template `if` takes any non-empty text as true, so "false" given as text
(--set-string, quotes in a values file, a tool that passes parameters as
strings) turned on root on the node, group 0 and the log mounts, workflow
scripts and the cluster RBAC, while the configmap, which prints the value
as is, said the opposite. A null was false in silence: no NetworkPolicy,
a writable root filesystem. Numbers, lists and maps are refused too.
Called on the first line of every template of the chart, outside any
`if`. Helm renders every template before it filters, so one failure stops
the whole chart, but it renders serviceaccount.yaml, rbac.yaml and
networkpolicy.yaml before daemonset.yaml: without the guard there, a parent
that is not a map (networkPolicy: false) stops at a Go template error
instead of this message. The list also covers the values that the library
helpers read.
- Every boolean added to values.yaml or read in a template condition goes
  in this list. scripts/render-checks.sh checks both sides: each boolean of
  values.yaml must fail as text and as null, and each .Values path read in
  an if, with, and, or, not, ternary or default of the agent templates (or
  of the library helpers they include) must be here or in its list of
  values that are not booleans.
- $optional may be left out, which means false:
  agent.collectors.logs.mountDockerContainers (#76; --reuse-values from
  0.4.x does not bring it), agent.hostPID and agent.hostNetwork (0.8.0;
  --reuse-values from 0.7.0 does not bring them). A null from --set leaves
  them out too.
- $nullable may be left out or null: podSecurityContext.runAsNonRoot, which
  the library then makes true (HU293). Any other value fails here, before
  the library, whose message would print the whole value. A parent that is
  missing or not a map is left to the library, which reports only its kind.
- Error messages show a wrong value through aegis-agent.shownValue: never a
  map or a list, and at most 32 characters of text.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.booleanGuards" -}}
{{- $optional := list "agent.collectors.logs.mountDockerContainers" "agent.hostPID" "agent.hostNetwork" -}}
{{- $nullable := list "podSecurityContext.runAsNonRoot" -}}
{{- range $path := list
      "serviceAccount.create"
      "podSecurityContext.runAsNonRoot"
      "containerSecurityContext.readOnlyRootFilesystem"
      "metrics.enabled"
      "agent.collectors.cpu"
      "agent.collectors.memory"
      "agent.collectors.disk"
      "agent.collectors.network"
      "agent.collectors.processes"
      "agent.collectors.kubernetes"
      "agent.collectors.logs.enabled"
      "agent.collectors.logs.mountDockerContainers"
      "agent.privileged"
      "agent.hostPID"
      "agent.hostNetwork"
      "agent.disableHealthChecks"
      "workflows.allowScripts"
      "workflows.createNamespaces"
      "workflows.allowHttp"
      "identity.mountHostMachineId"
      "tolerateMasters"
      "networkPolicy.enabled"
      "networkPolicy.allowDNS" -}}
{{- $keys := splitList "." $path -}}
{{- $last := sub (len $keys) 1 -}}
{{- $isNullable := has $path $nullable -}}
{{- $fix := printf "For an existing release, keep its values and set it: helm upgrade <release> <chart> -n <namespace> --reset-then-reuse-values --set %s=<true or false> (Helm 3.14+). Without --reuse-values or --reset-then-reuse-values, helm upgrade drops the values of the release." $path -}}
{{- $node := $.Values -}}
{{- $done := false -}}
{{- range $i, $key := $keys -}}
{{- if not $done -}}
{{- $here := slice $keys 0 (add1 $i) | join "." -}}
{{- $present := and (hasKey $node $key) (not (kindIs "invalid" (index $node $key))) -}}
{{- $value := index $node $key -}}
{{- if lt $i $last -}}
{{- $rest := slice $keys (add1 $i) | join "." -}}
{{- if $isNullable -}}
{{- /* A missing or non-map parent is the library's to report (by kind only). */ -}}
{{- if not (kindIs "map" $value) -}}
{{- $done = true -}}
{{- end -}}
{{- else if not $present -}}
{{- fail (printf "%s is missing or null: it must be a map holding %s (true or false). %s" $here $rest $fix) -}}
{{- else if not (kindIs "map" $value) -}}
{{- fail (printf "%s must be a map holding %s, got %s" $here $rest (include "aegis-agent.shownValue" $value)) -}}
{{- end -}}
{{- if not $done -}}
{{- $node = $value -}}
{{- end -}}
{{- else if not $present -}}
{{- if not (or $isNullable (and (has $path $optional) (not (hasKey $node $key)))) -}}
{{- fail (printf "%s is missing or null: set it to true or false; deleting a null line is not enough. Upgrading with --reuse-values from an older chart can leave it out. %s" $path $fix) -}}
{{- end -}}
{{- else if not (kindIs "bool" $value) -}}
{{- if $isNullable -}}
{{- fail (printf "%s must be true or false, or left out, got %s. Use --set (not --set-string) or an unquoted true or false in the values file. %s" $path (include "aegis-agent.shownValue" $value) $fix) -}}
{{- end -}}
{{- fail (printf "%s must be a boolean (true or false), got %s. The chart templates take any non-empty text or non-zero number as true, so \"false\" in quotes would turn it on. Use --set (not --set-string) or an unquoted true or false in the values file. %s" $path (include "aegis-agent.shownValue" $value) $fix) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis-agent.shownValue — Internal. A value of the wrong type, for an error
message: text quoted (at most 32 characters, cut by character, never
inside a multi-byte one), a number with its type, and only the kind of a
list or a map.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.shownValue" -}}
{{- if kindIs "string" . -}}
{{- printf "%q (string)" (regexFind "(?s)^.{0,32}" .) -}}
{{- else if or (kindIs "slice" .) (kindIs "map" .) -}}
{{- printf "a %s" (kindOf .) -}}
{{- else -}}
{{- printf "%v (%s)" . (kindOf .) -}}
{{- end -}}
{{- end }}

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
aegis-agent.bufferGuards — Fails the render when the buffer values promise
what the chart does not do (HU290 B2 and B3).
- buffer.type is hostPath only. A pvc buffer named a claim that the chart
  never created, and one claim cannot serve every pod of a DaemonSet.
- The node path of the buffer is fixed at /var/lib/aegis-agent (see
  host-identity in daemonset.yaml: it is a sibling of the identity
  directory, never a parent of another hostPath). buffer.hostPath was read
  by no template, so a custom path was silently ignored. It is now refused
  unless it is the old default, which every existing release carries and
  which changes nothing: /var/lib/aegis-agent/buffer is the directory
  inside the fixed mount. Refusing a path that would move the mount also
  keeps an operator from pointing the writable buffer at a parent of
  another hostPath (/, /var, /var/lib, /var/log), where the container could
  swap a directory for a symlink that the kubelet follows on the next start.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.bufferGuards" -}}
{{- $buffer := .Values.buffer -}}
{{- if not (kindIs "map" $buffer) -}}
{{- fail (printf "buffer must be a map with type: hostPath, got %s" (include "aegis-agent.shownValue" $buffer)) -}}
{{- end -}}
{{- if not (and (kindIs "string" $buffer.type) (eq $buffer.type "hostPath")) -}}
{{- fail (printf "buffer.type must be hostPath, got %s. A pvc buffer is not supported: the chart creates no PersistentVolumeClaim, and a DaemonSet cannot share one claim among its pods. Keep the default (hostPath); the buffer lives under /var/lib/aegis-agent on each node." (include "aegis-agent.shownValue" $buffer.type)) -}}
{{- end -}}
{{- $path := $buffer.hostPath -}}
{{- if not (or (kindIs "invalid" $path) (and (kindIs "string" $path) (has $path (list "/var/lib/aegis-agent" "/var/lib/aegis-agent/buffer")))) -}}
{{- fail (printf "buffer.hostPath cannot move the buffer: the node path is fixed at /var/lib/aegis-agent, got %s. The value was never read by the chart; remove it. A writable hostPath that is a parent of another hostPath (/, /var, /var/lib, /var/log) would let the container swap a directory for a symlink that the kubelet follows." (include "aegis-agent.shownValue" $path)) -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis-agent.hostNamespaceGuards — Fails the render when hostNetwork is on
with settings that cannot work there (6cQVpQWz).
In the node's network namespace the probe server listens on 127.0.0.1 and
the probes go to 127.0.0.1, which only the http probe type supports (grpc
probes take no host) and which needs the probe port to be free on the node.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.hostNamespaceGuards" -}}
{{- if .Values.agent.hostNetwork -}}
{{- $health := .Values.health -}}
{{- $type := "http" -}}
{{- if kindIs "map" $health -}}
{{- $type = $health.type | default "http" -}}
{{- end -}}
{{- if and (not .Values.agent.disableHealthChecks) (ne (toString $type) "http") -}}
{{- fail (printf "agent.hostNetwork needs health.type http, got %s: the probes go to 127.0.0.1 on the node, which grpc and tcp probes of this chart cannot do. Set health.type to http or agent.disableHealthChecks to true." (include "aegis-agent.shownValue" $type)) -}}
{{- end -}}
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

{{/*
----------------------------------------------------------------------
aegis-agent.upstream — The TLS mode of the agent's upstream (HU314):
"static" (tls.secretName), "enroll" (apiKey.secretName, self-enrollment)
or "loopback" (no Secret, plaintext to a loopback endpoint).
The agent (0.3.0 or newer) refuses plaintext outside loopback, so every
other combination fails the render instead of a pod in CrashLoop.
- tls and apiKey must be maps (a null from --set tls=null removes them).
  A null Secret name is empty, as for the DaemonSet's `if`; any other
  non-text value fails, so the ConfigMap and the DaemonSet always agree on
  the mode.
- The DaemonSet writes the two Secret names unquoted, so a name must be a
  DNS-1123 subdomain that YAML keeps as text: names like null, true, yes
  or 123 would turn into another type, and a line break would add YAML.
  A Secret with such a name needs a new name; the message never prints it.
- agent.ingestorEndpoint is host:port, no scheme, port 1-65535, without
  '@', '/' or spaces (the agent refuses them too). The host is what comes
  before the last ':' (an IPv6 host keeps its brackets).
- Loopback is a closed list, never wider than the agent's: localhost,
  127.a.b.c (octets 0-255, no leading zeros), ::1 and [::1]. The pod has no
  hostNetwork, so loopback never leaves the pod.
- In the self-enrollment mode, enrollment.endpoint must be https:// with a
  host and without '@' or spaces: the agent sends the API key there. With an endpoint other than the default,
  the default (production) enrollment endpoint is refused: the API key would
  go to a host the operator did not choose. get.sh refuses the same case
  (derive_enrollment_endpoint). The two defaults below match values.yaml,
  get.sh and the agent binary (HU-agent-producao). The old staging default
  (charts up to 0.13.0), which --reuse-values can bring back, is refused
  the same way with any endpoint other than its own.
Messages name the values and print only the ingestor endpoint, with any
userinfo (up to the last '@') masked as ***.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.upstream" -}}
{{- $defaultEndpoint := "ingest.dodo.oppervision.com.br:443" -}}
{{- $defaultEnrollment := "https://api.dodo.oppervision.com.br/v1/enroll" -}}
{{- $knownPairs := dict $defaultEnrollment $defaultEndpoint "https://api.stg.dodo.oppervision.com.br/v1/enroll" "grpc.stg.dodo.oppervision.com.br:443" -}}
{{- $reuse := "Upgrading with --reuse-values from chart 0.6.0 or older brings back the old empty defaults: use --reset-then-reuse-values (Helm 3.14+), and if the agent talks to an in-cluster ingestor, also set agent.ingestorEndpoint (and enrollment.endpoint, for self-enrollment): the new default is the public endpoint." -}}
{{- $ep := .Values.agent.ingestorEndpoint -}}
{{- if kindIs "invalid" $ep -}}
{{- fail "agent.ingestorEndpoint must be a string (host:port), got null" -}}
{{- else if not (kindIs "string" $ep) -}}
{{- fail (printf "agent.ingestorEndpoint must be a string (host:port), got %s" (kindOf $ep)) -}}
{{- end -}}
{{- $shown := regexReplaceAll `^([a-zA-Z][a-zA-Z0-9+.-]*://)?.*@` $ep "${1}***@" -}}
{{- $port := regexFind ":[0-9]{1,5}$" $ep -}}
{{- $host := trimSuffix $port $ep -}}
{{- $portNum := trimPrefix ":" $port | atoi -}}
{{- if or (eq $port "") (eq $host "") (regexMatch `[@/[:space:]]` $ep) (lt $portNum 1) (gt $portNum 65535) -}}
{{- fail (printf "agent.ingestorEndpoint %q must be host:port, without a scheme, '@', '/' or spaces and with a port from 1 to 65535 (for example ingest.dodo.oppervision.com.br:443)" $shown) -}}
{{- end -}}
{{- range $key := list "tls" "apiKey" -}}
{{- $m := index $.Values $key -}}
{{- if kindIs "invalid" $m -}}
{{- fail (printf "%s must be a map (with secretName), got null" $key) -}}
{{- else if not (kindIs "map" $m) -}}
{{- fail (printf "%s must be a map (with secretName), got %s" $key (kindOf $m)) -}}
{{- end -}}
{{- end -}}
{{- $tls := .Values.tls.secretName -}}
{{- $api := .Values.apiKey.secretName -}}
{{- $dns := `^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$` -}}
{{- range $pair := list (list "tls.secretName" $tls) (list "apiKey.secretName" $api) -}}
{{- $v := index $pair 1 -}}
{{- if not (or (kindIs "invalid" $v) (kindIs "string" $v)) -}}
{{- fail (printf "%s must be a string (a Secret name) or empty, got %s. --set reads true, false and numbers as such: pass text with --set-string or quotes in a values file. Names that YAML reads as null, a boolean or a number are refused anyway, because the DaemonSet writes the name unquoted: rename such a Secret." (index $pair 0) (kindOf $v)) -}}
{{- end -}}
{{- if and (kindIs "string" $v) (ne $v "") -}}
{{- $usable := and (le (len $v) 253) (regexMatch $dns $v) -}}
{{- if $usable -}}
{{- $usable = kindIs "string" (fromYaml (printf "v: %s" $v)).v -}}
{{- end -}}
{{- if not $usable -}}
{{- fail (printf "%s is not a usable Secret name: use a DNS-1123 name (lowercase letters, digits, '-' and '.', up to 253 characters) that YAML does not read as null, a boolean or a number, because the DaemonSet writes the name unquoted. A Secret named null, true or 123 needs a new name." (index $pair 0)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if kindIs "invalid" $tls -}}{{- $tls = "" -}}{{- end -}}
{{- if kindIs "invalid" $api -}}{{- $api = "" -}}{{- end -}}
{{- if ne $tls "" -}}
static
{{- else if ne $api "" -}}
{{- $enroll := "" -}}
{{- if kindIs "map" .Values.enrollment -}}{{- $enroll = .Values.enrollment.endpoint -}}{{- end -}}
{{- if not (and (kindIs "string" $enroll) (regexMatch `^https://[^@/[:space:]]+(/[^@[:space:]]*)?$` $enroll)) -}}
{{- fail "enrollment.endpoint must be an https:// URL with a host and without '@' or spaces in the self-enrollment mode (apiKey.secretName set, tls.secretName empty): the agent sends the API key there and refuses anything else" -}}
{{- end -}}
{{- if and (hasKey $knownPairs $enroll) (ne $ep (get $knownPairs $enroll)) -}}
{{- fail (printf "agent.ingestorEndpoint %q is not the default endpoint, but enrollment.endpoint is still the default one (%s), where the agent would send the API key. Pass the enrollment endpoint of your environment too: --set enrollment.endpoint=https://<host>/v1/enroll (get.sh asks for --enrollment-endpoint in the same case). %s" $shown $enroll $reuse) -}}
{{- end -}}
enroll
{{- else -}}
{{- $octet := `(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])` -}}
{{- $loopback := or (eq $host "localhost") (regexMatch (printf `^127(\.%s){3}$` $octet) $host) (has $host (list "::1" "[::1]")) -}}
{{- if not $loopback -}}
{{- fail (printf "agent.ingestorEndpoint %q needs TLS: set apiKey.secretName (self-enrollment; the default is aegis-agent-credentials) or tls.secretName. The agent (0.3.0 or newer) refuses plaintext outside loopback. %s" $shown $reuse) -}}
{{- end -}}
loopback
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis-agent.healthPort — agent.port, the probe port, as an integer from 1
to 65535 (review of HU314). It goes inside quotes in agent.yaml, so text
(--set-string or quotes) is refused: a quote or a line break would change
the config. --set gives int64, values files and helm-unittest float64.
----------------------------------------------------------------------
*/}}
{{- define "aegis-agent.healthPort" -}}
{{- $p := .Values.agent.port -}}
{{- $s := "" -}}
{{- if or (kindIs "int" $p) (kindIs "int64" $p) (kindIs "float64" $p) -}}
{{- $s = toString $p -}}
{{- end -}}
{{- if not (and (regexMatch "^[0-9]{1,5}$" $s) (ge (atoi $s) 1) (le (atoi $s) 65535)) -}}
{{- fail "agent.port must be an integer from 1 to 65535 (the probe port), as a number: --set agent.port=9090, not --set-string or quotes" -}}
{{- end -}}
{{- $s -}}
{{- end }}
