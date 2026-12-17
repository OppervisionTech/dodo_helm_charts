{{/*
=======================================================================
AegisOps Library Chart — Shared Helpers
=======================================================================
All application charts include this library as a dependency.
Helpers follow Kubernetes recommended labels (app.kubernetes.io/*).
=======================================================================
*/}}

{{/*
----------------------------------------------------------------------
aegis.name — Chart name, truncated to 63 chars.
----------------------------------------------------------------------
*/}}
{{- define "aegis.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.fullname — Full resource name: <release>-<chart>, truncated to 63 chars.
If release name contains chart name, avoid duplication.
----------------------------------------------------------------------
*/}}
{{- define "aegis.fullname" -}}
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
----------------------------------------------------------------------
aegis.chart — Chart name and version for chart label.
----------------------------------------------------------------------
*/}}
{{- define "aegis.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.labels — Standard Kubernetes recommended labels.
  app.kubernetes.io/name
  app.kubernetes.io/instance
  app.kubernetes.io/version
  app.kubernetes.io/component
  app.kubernetes.io/managed-by
  helm.sh/chart
Runs aegis.booleanGuardsV1 first: every resource of every chart calls this
helper, also when a template skips its resource on a boolean.
----------------------------------------------------------------------
*/}}
{{- define "aegis.labels" -}}
{{- include "aegis.booleanGuardsV1" . -}}
helm.sh/chart: {{ include "aegis.chart" . }}
app.kubernetes.io/name: {{ include "aegis.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
{{- if .Values.component }}
app.kubernetes.io/component: {{ .Values.component }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: aegisops
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.booleanGuardsV1 — Fails the render when a boolean that the library
reads is not true or false (HU323).
A template `if` takes any non-empty text as true, so "false" given as text
(--set-string, quotes in a values file) kept the DNS rule open to every
destination, and readOnlyRootFilesystem is written into the securityContext
as it is: a text with a new line added fields, privileged: true among them.
A null, or a blank value in a values file, removes the key: no
NetworkPolicy, a writable root filesystem, the default ServiceAccount.
- Called by aegis.labels, so it runs for every resource of every chart, also
  when a template skips its resource on one of these booleans
  (networkpolicy.yaml and serviceaccount.yaml do).
- A boolean is checked only when its parent map is in the values: a chart
  that does not use the helper has no such map (aegis-kong).
  networkPolicy.allowDNS is checked in aegis.networkPolicy, the only helper
  that reads it.
- A boolean that a library helper reads goes in this list or in a "path"
  given to aegis.booleanV1. scripts/render-checks.sh fails when a template of
  the library reads a .Values path that is in neither, nor in its list of
  values that are not booleans, and when it reads .Values whole (index, dig,
  a variable) outside the call to aegis.booleanV1.
- Error messages show the path and the kind, never the value.
Template names are global: in a parent chart, an older copy of this library
can replace a helper of the same name. WHEN THE RULES CHANGE, CHANGE THE
NAMES of this helper and of aegis.booleanV1 (V2, and so on).
----------------------------------------------------------------------
*/}}
{{- define "aegis.booleanGuardsV1" -}}
{{- range $path := list
      "containerSecurityContext.readOnlyRootFilesystem"
      "networkPolicy.enabled"
      "serviceAccount.create"
      "metrics.enabled" -}}
{{- include "aegis.booleanV1" (dict "values" $.Values "path" $path) -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.booleanV1 — Internal. Fails unless .path (parent.key) is true or
false, when the parent map is in .values. See aegis.booleanGuardsV1.
Parameters: a dict with values (.Values) and path (parent.key, as text).
----------------------------------------------------------------------
*/}}
{{- define "aegis.booleanV1" -}}
{{- $keys := splitList "." .path -}}
{{- $parentName := first $keys -}}
{{- $key := last $keys -}}
{{- $fix := printf "For an existing release, keep its values and set it: helm upgrade <release> <chart> -n <namespace> --reset-then-reuse-values --set %s=<true or false> (Helm 3.14+)." .path -}}
{{- if hasKey .values $parentName -}}
{{- $parent := index .values $parentName -}}
{{- if not (kindIs "invalid" $parent) -}}
{{- if not (kindIs "map" $parent) -}}
{{- fail (printf "%s must be a map, got %s. It holds %s (true or false). %s" $parentName (kindOf $parent) .path $fix) -}}
{{- end -}}
{{- $value := index $parent $key -}}
{{- if or (not (hasKey $parent $key)) (kindIs "invalid" $value) -}}
{{- fail (printf "%s is missing or null: set it to true or false. A blank value or a null removes it: the chart would render as if it were off, and readOnlyRootFilesystem would leave the root filesystem writable. %s" .path $fix) -}}
{{- end -}}
{{- if not (kindIs "bool" $value) -}}
{{- fail (printf "%s must be a boolean (true or false), got %s. The chart templates take any non-empty text as true, and the library writes some of these values into the manifest as they are. Use --set (not --set-string) or an unquoted true or false in the values file. %s" .path (kindOf $value) $fix) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.booleanGuardsV2 — Fails the render when a boolean of the chart's
values.yaml is not true or false (HU324).
The chart templates read their own booleans in `if` (any non-empty text is
true) and a few print them as they are: a text with a new line added
origins to the CORS plugin of aegis-kong and lines to the broker config of
aegis-kafka. A null removes the key: no JWT plugin, no TLS on a route, no
rate limit, no disk.
- Each chart calls it on line 1 of its workload template (kongplugins.yaml
  in aegis-kong), outside any if, with every boolean of its values.yaml,
  the library ones too. Helm runs every template file and stops at the first
  fail, so the call guards every template of the chart.
- The call is in the chart, not in a library helper: in a parent chart, an
  older copy of this library replaces aegis.labels and the other helpers,
  but has no aegis.booleanGuardsV2, so the chart still finds this one.
- Every path must be there and be true or false; every level above it must
  be a map, or a list of maps where the path says key[].
- scripts/render-checks.sh fails when the list of a chart is not the
  booleans of its values.yaml, and when text or a null in any of them renders
  in a parent chart with an older library around the chart.
- Error messages show the path and the kind, never the value.
WHEN THE RULES CHANGE, CHANGE THE NAMES of this helper and of
aegis.booleanAtV2 (V3, and so on).
Parameters: a dict with values (.Values) and paths (a list of dotted paths).
----------------------------------------------------------------------
*/}}
{{- define "aegis.booleanGuardsV2" -}}
{{- $values := .values -}}
{{- range $path := .paths -}}
{{- include "aegis.booleanAtV2" (dict "node" $values "keys" (splitList "." $path) "where" "" "path" $path) -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.booleanAtV2 — Internal. Fails unless the path is true or false, with
a map at every level above it. A level written key[] is a list: every item
must be a map, and the rest of the path is checked in each one
(cronJobs.jobs[].enabled). See aegis.booleanGuardsV2.
Parameters: a dict with node (the map to read), keys (the rest of the path,
as a list), where (the path read so far, as text) and path (the whole path).
----------------------------------------------------------------------
*/}}
{{- define "aegis.booleanAtV2" -}}
{{- $path := .path -}}
{{- $fix := printf "For an existing release, keep its values and set it: helm upgrade <release> <chart> -n <namespace> --reset-then-reuse-values --set %s=<true or false> (Helm 3.14+; in a parent chart, the subchart name or alias goes in front of the path)." $path -}}
{{- if contains "[]" $path -}}
{{- $fix = "For an existing release, keep its values and fix the list in a values file: helm upgrade <release> <chart> -n <namespace> --reset-then-reuse-values -f <file> (Helm 3.14+; in a parent chart, the subchart name or alias goes in front of the path)." -}}
{{- end -}}
{{- $seg := first .keys -}}
{{- $rest := rest .keys -}}
{{- $key := trimSuffix "[]" $seg -}}
{{- $here := ternary $key (printf "%s.%s" .where $key) (eq .where "") -}}
{{- $value := index .node $key -}}
{{- if or (not (hasKey .node $key)) (kindIs "invalid" $value) -}}
{{- if $rest -}}
{{- fail (printf "%s is missing or null. It holds %s (true or false). %s" $here $path $fix) -}}
{{- end -}}
{{- fail (printf "%s is missing or null: set it to true or false. A blank value or a null removes it, and the chart would render as if it were off. %s" $here $fix) -}}
{{- end -}}
{{- if hasSuffix "[]" $seg -}}
{{- if not (kindIs "slice" $value) -}}
{{- fail (printf "%s must be a list, got %s. Its items hold %s (true or false). %s" $here (kindOf $value) $path $fix) -}}
{{- end -}}
{{- range $i, $item := $value -}}
{{- $at := printf "%s[%d]" $here $i -}}
{{- if not (kindIs "map" $item) -}}
{{- fail (printf "%s must be a map, got %s. It holds %s (true or false). %s" $at (kindOf $item) $path $fix) -}}
{{- end -}}
{{- include "aegis.booleanAtV2" (dict "node" $item "keys" $rest "where" $at "path" $path) -}}
{{- end -}}
{{- else if $rest -}}
{{- if not (kindIs "map" $value) -}}
{{- fail (printf "%s must be a map, got %s. It holds %s (true or false). %s" $here (kindOf $value) $path $fix) -}}
{{- end -}}
{{- include "aegis.booleanAtV2" (dict "node" $value "keys" $rest "where" $here "path" $path) -}}
{{- else if not (kindIs "bool" $value) -}}
{{- fail (printf "%s must be a boolean (true or false), got %s. The chart templates take any non-empty text as true, and some of them write the value into the manifest as it is. Use --set (not --set-string) or an unquoted true or false in the values file. %s" $here (kindOf $value) $fix) -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.selectorLabels — Subset of labels used in selectors.
Must be immutable after creation (no version).
----------------------------------------------------------------------
*/}}
{{- define "aegis.selectorLabels" -}}
app.kubernetes.io/name: {{ include "aegis.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.annotations — Standard annotations for all resources.
Includes deploy timestamp, version, and git-sha if available.
----------------------------------------------------------------------
*/}}
{{- define "aegis.annotations" -}}
aegisops.io/deploy-timestamp: {{ now | date "2006-01-02T15:04:05Z" | quote }}
{{- if .Chart.AppVersion }}
aegisops.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
{{- if .Values.gitSha }}
aegisops.io/git-sha: {{ .Values.gitSha | quote }}
{{- end }}
{{- with .Values.extraAnnotations }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.resourceLimits — Resource requests and limits.
Parameters (via .Values.resources):
  requests.cpu     (default: 100m)
  requests.memory  (default: 128Mi)
  limits.cpu       (default: 500m)
  limits.memory    (default: 512Mi)
----------------------------------------------------------------------
*/}}
{{- define "aegis.resourceLimits" -}}
resources:
  requests:
    cpu: {{ .Values.resources.requests.cpu | default "100m" }}
    memory: {{ .Values.resources.requests.memory | default "128Mi" }}
  limits:
    cpu: {{ .Values.resources.limits.cpu | default "500m" }}
    memory: {{ .Values.resources.limits.memory | default "512Mi" }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.healthCheck — Liveness and readiness probes.
Parameters (via .Values.health):
  liveness.path             (default: /healthz)
  liveness.port             (default: http)
  liveness.initialDelay     (default: 15)
  liveness.period           (default: 20)
  liveness.timeout          (default: 5)
  liveness.failureThreshold (default: 3)
  readiness.path            (default: /readyz)
  readiness.port            (default: http)
  readiness.initialDelay    (default: 5)
  readiness.period          (default: 10)
  readiness.timeout         (default: 3)
  readiness.failureThreshold(default: 3)
  type                      (default: http — options: http, grpc, tcp)
----------------------------------------------------------------------
*/}}
{{- define "aegis.healthCheck" -}}
{{- $type := .Values.health.type | default "http" }}
{{- if eq $type "http" }}
livenessProbe:
  httpGet:
    path: {{ .Values.health.liveness.path | default "/healthz" }}
    port: {{ .Values.health.liveness.port | default "http" }}
  initialDelaySeconds: {{ .Values.health.liveness.initialDelay | default 15 }}
  periodSeconds: {{ .Values.health.liveness.period | default 20 }}
  timeoutSeconds: {{ .Values.health.liveness.timeout | default 5 }}
  failureThreshold: {{ .Values.health.liveness.failureThreshold | default 3 }}
readinessProbe:
  httpGet:
    path: {{ .Values.health.readiness.path | default "/readyz" }}
    port: {{ .Values.health.readiness.port | default "http" }}
  initialDelaySeconds: {{ .Values.health.readiness.initialDelay | default 5 }}
  periodSeconds: {{ .Values.health.readiness.period | default 10 }}
  timeoutSeconds: {{ .Values.health.readiness.timeout | default 3 }}
  failureThreshold: {{ .Values.health.readiness.failureThreshold | default 3 }}
{{- else if eq $type "grpc" }}
livenessProbe:
  grpc:
    port: {{ .Values.health.liveness.port | default 50051 }}
  initialDelaySeconds: {{ .Values.health.liveness.initialDelay | default 15 }}
  periodSeconds: {{ .Values.health.liveness.period | default 20 }}
  timeoutSeconds: {{ .Values.health.liveness.timeout | default 5 }}
  failureThreshold: {{ .Values.health.liveness.failureThreshold | default 3 }}
readinessProbe:
  grpc:
    port: {{ .Values.health.readiness.port | default 50051 }}
  initialDelaySeconds: {{ .Values.health.readiness.initialDelay | default 5 }}
  periodSeconds: {{ .Values.health.readiness.period | default 10 }}
  timeoutSeconds: {{ .Values.health.readiness.timeout | default 3 }}
  failureThreshold: {{ .Values.health.readiness.failureThreshold | default 3 }}
{{- else if eq $type "tcp" }}
livenessProbe:
  tcpSocket:
    port: {{ .Values.health.liveness.port | default "tcp" }}
  initialDelaySeconds: {{ .Values.health.liveness.initialDelay | default 15 }}
  periodSeconds: {{ .Values.health.liveness.period | default 20 }}
  timeoutSeconds: {{ .Values.health.liveness.timeout | default 5 }}
  failureThreshold: {{ .Values.health.liveness.failureThreshold | default 3 }}
readinessProbe:
  tcpSocket:
    port: {{ .Values.health.readiness.port | default "tcp" }}
  initialDelaySeconds: {{ .Values.health.readiness.initialDelay | default 5 }}
  periodSeconds: {{ .Values.health.readiness.period | default 10 }}
  timeoutSeconds: {{ .Values.health.readiness.timeout | default 3 }}
  failureThreshold: {{ .Values.health.readiness.failureThreshold | default 3 }}
{{- end }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.serviceAccount — ServiceAccount with minimum privileges.
Creates a ServiceAccount with automountServiceAccountToken: false.
Parameters (via .Values.serviceAccount):
  create (default: true)
  name   (default: aegis.fullname)
  annotations (optional)
----------------------------------------------------------------------
*/}}
{{- define "aegis.serviceAccount" -}}
{{- if .Values.serviceAccount.create }}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .Values.serviceAccount.name | default (include "aegis.fullname" .) }}
  labels:
    {{- include "aegis.labels" . | nindent 4 }}
  {{- with .Values.serviceAccount.annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
automountServiceAccountToken: false
{{- end }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.serviceAccountName — Returns the ServiceAccount name to use.
----------------------------------------------------------------------
*/}}
{{- define "aegis.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- .Values.serviceAccount.name | default (include "aegis.fullname" .) }}
{{- else }}
{{- .Values.serviceAccount.name | default "default" }}
{{- end }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.securityId — Internal. One id of .Values.podSecurityContext
(runAsUser, runAsGroup or fsGroup), rendered as an integer.
  - Missing or null key: 65534.
  - Set key: must be an integer from 0 to 2147483647, or the render fails.
    Values files bring numbers as float64 and --set as int64; both render
    as plain integers (never 2e+09).
Never use `default` here: it treats 0 as missing and turns it into 65534.
Parameters: (dict "psc" <podSecurityContext map> "key" "<id name>")
----------------------------------------------------------------------
*/}}
{{- define "aegis.securityId" -}}
{{- $out := "65534" -}}
{{- if hasKey .psc .key -}}
{{- $raw := index .psc .key -}}
{{- if not (kindIs "invalid" $raw) -}}
{{- $isNumber := or (kindIs "int" $raw) (kindIs "int64" $raw) (kindIs "float64" $raw) -}}
{{- if or (not $isNumber) (lt (float64 $raw) 0.0) (gt (float64 $raw) 2147483647.0) (ne (float64 $raw) (floor $raw)) -}}
{{- fail (printf "podSecurityContext.%s must be a non-negative integer up to 2147483647, got %s." .key (kindOf $raw)) -}}
{{- end -}}
{{- $out = int64 $raw | toString -}}
{{- end -}}
{{- end -}}
{{- $out -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.runAsNonRoot — Internal. "true" or "false", from
.Values.podSecurityContext.runAsNonRoot (missing or null: true). The pod
and the container render the same value, so they never disagree.
Fails when runAsUser is 0 and runAsNonRoot is not false: running as root
must be explicit in the values, and the old defaults that
`helm upgrade --reuse-values` brings back must not render.
----------------------------------------------------------------------
*/}}
{{- define "aegis.runAsNonRoot" -}}
{{- $psc := .Values.podSecurityContext | default dict -}}
{{- if not (kindIs "map" $psc) -}}
{{- fail (printf "podSecurityContext must be a map, got %s" (kindOf $psc)) -}}
{{- end -}}
{{- $out := "true" -}}
{{- if hasKey $psc "runAsNonRoot" -}}
{{- $raw := index $psc "runAsNonRoot" -}}
{{- if kindIs "bool" $raw -}}
{{- $out = toString $raw -}}
{{- else if not (kindIs "invalid" $raw) -}}
{{- fail (printf "podSecurityContext.runAsNonRoot must be true or false, or left out (it means true), got %s. Use --set (not --set-string) or an unquoted true or false in the values file." (kindOf $raw)) -}}
{{- end -}}
{{- end -}}
{{- if and (eq $out "true") (eq (include "aegis.securityId" (dict "psc" $psc "key" "runAsUser")) "0") -}}
{{- fail "podSecurityContext.runAsUser is 0 but podSecurityContext.runAsNonRoot is not false: set runAsNonRoot: false to run as root, or use a non-zero runAsUser" -}}
{{- end -}}
{{- $out -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.podSecurityContext — Pod-level security context.
Follows CIS Kubernetes Benchmark:
  runAsNonRoot, fsGroup, seccompProfile.
Ids and runAsNonRoot come from .Values.podSecurityContext (see
aegis.securityId and aegis.runAsNonRoot). Root (runAsUser 0) only with
runAsNonRoot: false set explicitly.
----------------------------------------------------------------------
*/}}
{{- define "aegis.podSecurityContext" -}}
{{- $psc := .Values.podSecurityContext | default dict -}}
{{- $nonRoot := include "aegis.runAsNonRoot" . -}}
securityContext:
  runAsNonRoot: {{ $nonRoot }}
  runAsUser: {{ include "aegis.securityId" (dict "psc" $psc "key" "runAsUser") }}
  runAsGroup: {{ include "aegis.securityId" (dict "psc" $psc "key" "runAsGroup") }}
  fsGroup: {{ include "aegis.securityId" (dict "psc" $psc "key" "fsGroup") }}
  seccompProfile:
    type: RuntimeDefault
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.containerSecurityContext — Container-level security context.
Follows CIS Kubernetes Benchmark:
  readOnlyRootFilesystem, drop ALL capabilities, no privilege escalation.
runAsNonRoot is the pod's (aegis.runAsNonRoot). A root pod (runAsUser 0)
gets no added capability: on a root container a capability can reach the
node, for example SYS_PTRACE reads and writes the host root through a host
/proc mount (/proc/<pid>/root), even when that mount is read-only.
----------------------------------------------------------------------
*/}}
{{- define "aegis.containerSecurityContext" -}}
{{- include "aegis.booleanV1" (dict "values" .Values "path" "containerSecurityContext.readOnlyRootFilesystem") -}}
{{- $psc := .Values.podSecurityContext | default dict -}}
{{- $nonRoot := include "aegis.runAsNonRoot" . -}}
{{- $caps := .Values.containerSecurityContext.addCapabilities -}}
{{- if and $caps (eq (include "aegis.securityId" (dict "psc" $psc "key" "runAsUser")) "0") -}}
{{- fail "containerSecurityContext.addCapabilities must be empty when podSecurityContext.runAsUser is 0: a capability on a root container can reach the node (SYS_PTRACE, for one, reads and writes the host root through a host /proc mount). Remove the capabilities, or run the container as a non-root user" -}}
{{- end -}}
securityContext:
  readOnlyRootFilesystem: {{ .Values.containerSecurityContext.readOnlyRootFilesystem }}
  allowPrivilegeEscalation: false
  runAsNonRoot: {{ $nonRoot }}
  capabilities:
    drop:
      - ALL
    {{- with .Values.containerSecurityContext.addCapabilities }}
    add:
      {{- toYaml . | nindent 6 }}
    {{- end }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.networkPolicyGuardsV2 — Internal. Fails the render when a rule of
.Values.networkPolicy.egress or ingress would open the policy (HU316).
Kubernetes reads a null or empty rule as "allow all", and drops a key it
does not know: the rule is not the one written, and Helm only warns. So:
- Each list is a list, or null or missing (no rule: all closed).
- Each rule, port, peer, ipBlock, selector and expression is a map with only
  the keys below, all of them with a value. The one empty value that is accepted is
  podSelector: {} or namespaceSelector: {}, which means "all" on purpose.
- A port entry needs port (without it, every port of the protocol), an
  ipBlock needs cidr, and an expression needs key and operator.
- Each value of matchLabels is text (HU320). A null label disappears when an
  upgrade adds the rule, and the YAML merge key ("<<": {}) always does: the
  selector then matches more pods, or all. An empty text ("") is a valid label.
What the values mean (CIDR, port numbers, labels, operators) is left to the
API server, which refuses what is invalid.
Template names are global: in a parent chart, an older copy of this library
can replace aegis.networkPolicy, without this guard. A chart that clients
put in their own charts (aegis-agent) also calls this guard itself.
WHEN THE RULES CHANGE, CHANGE THE NAMES of this helper and of
aegis.networkPolicyMapV2 (V3, and so on): with the same name, the copy of an
older library could replace them, without the new rule. V1 is in 0.8.0.
Error messages show the path and key names, never a value.
A new field of the NetworkPolicy API needs its key added here.
----------------------------------------------------------------------
*/}}
{{- define "aegis.networkPolicyGuardsV2" -}}
{{- $np := .Values.networkPolicy -}}
{{- range $dir, $peer := dict "egress" "to" "ingress" "from" -}}
{{- $rules := index $np $dir -}}
{{- $root := printf "networkPolicy.%s" $dir -}}
{{- $hint := printf "Write the whole networkPolicy.%s list in a values file: --set on one item drops the default rules of the chart and leaves the items before it null." $dir -}}
{{- $open := printf "To allow everything on purpose, use a rule with only %s: [{ipBlock: {cidr: 0.0.0.0/0}}]." $peer -}}
{{- if not (kindIs "invalid" $rules) -}}
{{- if not (kindIs "slice" $rules) -}}
{{- fail (printf "%s must be a list of rules, got %s. %s" $root (kindOf $rules) $hint) -}}
{{- end -}}
{{- range $i, $rule := $rules -}}
{{- $at := printf "%s[%d]" $root $i -}}
{{- include "aegis.networkPolicyMapV2" (dict "at" $at "node" $rule "keys" (list $peer "ports") "hint" $hint "open" $open) -}}
{{- range $key := list $peer "ports" -}}
{{- if hasKey $rule $key -}}
{{- $items := index $rule $key -}}
{{- if not (kindIs "slice" $items) -}}
{{- fail (printf "%s.%s must be a list, got %s. %s" $at $key (kindOf $items) $hint) -}}
{{- end -}}
{{- range $j, $item := $items -}}
{{- $itemAt := printf "%s.%s[%d]" $at $key $j -}}
{{- if eq $key "ports" -}}
{{- include "aegis.networkPolicyMapV2" (dict "at" $itemAt "node" $item "keys" (list "port" "protocol" "endPort") "required" (list "port") "hint" $hint "open" $open) -}}
{{- else -}}
{{- include "aegis.networkPolicyMapV2" (dict "at" $itemAt "node" $item "keys" (list "ipBlock" "podSelector" "namespaceSelector") "mayBeEmpty" (list "podSelector" "namespaceSelector") "hint" $hint "open" $open) -}}
{{- range $part, $value := $item -}}
{{- $partAt := printf "%s.%s" $itemAt $part -}}
{{- if eq $part "ipBlock" -}}
{{- include "aegis.networkPolicyMapV2" (dict "at" $partAt "node" $value "keys" (list "cidr" "except") "required" (list "cidr") "hint" $hint "open" $open) -}}
{{- else if not (and (kindIs "map" $value) (empty $value)) -}}
{{- include "aegis.networkPolicyMapV2" (dict "at" $partAt "node" $value "keys" (list "matchLabels" "matchExpressions") "hint" $hint "open" $open) -}}
{{- if hasKey $value "matchLabels" -}}
{{- if not (kindIs "map" $value.matchLabels) -}}
{{- fail (printf "%s.matchLabels must be a map, got %s. %s" $partAt (kindOf $value.matchLabels) $hint) -}}
{{- end -}}
{{- range $label, $text := $value.matchLabels -}}
{{- if not (kindIs "string" $text) -}}
{{- fail (printf "%s.matchLabels has a label that is not text, got %s: the label could disappear, and the rule would match more pods, or all. Give it a text value or remove it. %s" $partAt (ternary "null" (kindOf $text) (kindIs "invalid" $text)) $hint) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if hasKey $value "matchExpressions" -}}
{{- if not (kindIs "slice" $value.matchExpressions) -}}
{{- fail (printf "%s.matchExpressions must be a list, got %s. %s" $partAt (kindOf $value.matchExpressions) $hint) -}}
{{- end -}}
{{- range $k, $expr := $value.matchExpressions -}}
{{- $exprAt := printf "%s.matchExpressions[%d]" $partAt $k -}}
{{- include "aegis.networkPolicyMapV2" (dict "at" $exprAt "node" $expr "keys" (list "key" "operator" "values") "required" (list "key" "operator") "hint" $hint "open" $open) -}}
{{- if kindIs "slice" $expr.values -}}
{{- range $v, $text := $expr.values -}}
{{- if kindIs "invalid" $text -}}
{{- fail (printf "%s.values[%d] is null: Kubernetes would read it as an empty text, and NotIn would match more than written. %s" $exprAt $v $hint) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.networkPolicyMapV2 — Internal. One map of a NetworkPolicy rule: not
null nor empty, only known keys, each one with a value, and the required
keys present. An unknown key is shown only when it is a plain name: a
missing space ("cidr:10.0.0.0/8") makes a key that holds the value.
Parameters: (dict "at" <path> "node" <value> "keys" <accepted keys>
  "required" <list of keys, optional> "mayBeEmpty" <keys that accept {}, optional>
  "hint" <end of the message> "open" <how to allow everything, for a null or
  empty part>)
----------------------------------------------------------------------
*/}}
{{- define "aegis.networkPolicyMapV2" -}}
{{- $why := "Kubernetes would not apply the rule as written, and could allow all traffic" -}}
{{- if or (kindIs "invalid" .node) (and (kindIs "map" .node) (empty .node)) -}}
{{- fail (printf "%s is null or empty: %s. %s %s" .at $why .hint .open) -}}
{{- else if not (kindIs "map" .node) -}}
{{- fail (printf "%s must be a map with the keys %s, got %s. %s" .at (join ", " .keys) (kindOf .node) .hint) -}}
{{- end -}}
{{- $mayBeEmpty := .mayBeEmpty | default list -}}
{{- range $key := keys .node | sortAlpha -}}
{{- if not (has $key $.keys) -}}
{{- $shown := ternary (printf "the unknown key %q" $key) "an unknown key" (regexMatch "^[A-Za-z]{1,32}$" $key) -}}
{{- fail (printf "%s has %s (accepted: %s): Kubernetes would drop it and not apply the rule as written, which could allow all traffic. %s" $.at $shown (join ", " $.keys) $.hint) -}}
{{- end -}}
{{- $value := index $.node $key -}}
{{- $sized := or (kindIs "map" $value) (kindIs "slice" $value) (kindIs "string" $value) -}}
{{- if or (kindIs "invalid" $value) (and $sized (empty $value) (not (and (kindIs "map" $value) (has $key $mayBeEmpty)))) -}}
{{- fail (printf "%s.%s is null or empty: %s. Give it a value or remove the key. %s %s" $.at $key $why $.hint $.open) -}}
{{- end -}}
{{- end -}}
{{- range $key := .required | default list -}}
{{- if not (hasKey $.node $key) -}}
{{- fail (printf "%s has no %s: %s. %s" $.at $key $why $.hint) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.networkPolicy — NetworkPolicy template.
Default: deny-all ingress/egress, then allow specific rules.
Parameters (via .Values.networkPolicy):
  enabled        (default: true)
  ingress        (list of rules)
  egress         (list of rules)
  allowDNS       (default: true — always allow DNS egress)
The rules go through aegis.networkPolicyGuardsV2 first.
----------------------------------------------------------------------
*/}}
{{- define "aegis.networkPolicy" -}}
{{- include "aegis.booleanV1" (dict "values" .Values "path" "networkPolicy.enabled") -}}
{{- if .Values.networkPolicy.enabled }}
{{- include "aegis.booleanV1" (dict "values" .Values "path" "networkPolicy.allowDNS") }}
{{- include "aegis.networkPolicyGuardsV2" . }}
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ include "aegis.fullname" . }}
  labels:
    {{- include "aegis.labels" . | nindent 4 }}
spec:
  podSelector:
    matchLabels:
      {{- include "aegis.selectorLabels" . | nindent 6 }}
  policyTypes:
    - Ingress
    - Egress
  {{- if .Values.networkPolicy.ingress }}
  ingress:
    {{- toYaml .Values.networkPolicy.ingress | nindent 4 }}
  {{- end }}
  egress:
    {{- if .Values.networkPolicy.allowDNS }}
    # Always allow DNS
    - to: []
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    {{- end }}
    {{- with .Values.networkPolicy.egress }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
{{- end }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.secretRef — Reference to an ExternalSecret or SealedSecret.
Never stores secrets in plain text.
Parameters:
  name — name of the Kubernetes Secret to reference
----------------------------------------------------------------------
*/}}
{{- define "aegis.secretRef" -}}
envFrom:
  - secretRef:
      name: {{ . }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.prometheusAnnotations — Prometheus scraping annotations.
Parameters (via .Values.metrics):
  enabled  (default: true)
  port     (default: 9090)
  path     (default: /metrics)
----------------------------------------------------------------------
*/}}
{{- define "aegis.prometheusAnnotations" -}}
{{- if .Values.metrics.enabled }}
prometheus.io/scrape: "true"
prometheus.io/port: {{ .Values.metrics.port | default "9090" | quote }}
prometheus.io/path: {{ .Values.metrics.path | default "/metrics" | quote }}
{{- end }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.image — Container image reference.
Parameters (via .Values.image):
  repository
  tag (default: Chart.AppVersion)
  pullPolicy (default: IfNotPresent)
----------------------------------------------------------------------
*/}}
{{- define "aegis.image" -}}
image: "{{ .Values.image.repository }}:{{ .Values.image.tag | default .Chart.AppVersion }}"
imagePullPolicy: {{ .Values.image.pullPolicy | default "IfNotPresent" }}
{{- end }}

{{/*
----------------------------------------------------------------------
aegis.dbCredsEnv — Env entries sourced from the cluster's shared
`dodo-db-credentials` Secret, providing host/port/password components
for one or more backends. Apps then compose full DSNs using $(VAR)
substitution at pod start.

Caller passes a dict { components: [tsdb|pg|clickhouse|redis|kafka ...],
secretName: dodo-db-credentials (default) }. Falls back to the cluster
default name when secretName is not provided.

Example:
  env:
    {{- include "aegis.dbCredsEnv" (dict "components" (list "pg" "redis")) | nindent 12 }}
    - name: DODO_DATABASE_URL
      value: "postgresql://dodo_app:$(PG_PASSWORD)@$(PG_HOST):$(PG_PORT)/dodo_ai_core"
----------------------------------------------------------------------
*/}}
{{- define "aegis.dbCredsEnv" -}}
{{- $secret := .secretName | default "dodo-db-credentials" -}}
{{- range .components }}
  {{- if eq . "tsdb" }}
- name: TSDB_HOST
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: tsdb-host } }
- name: TSDB_PORT
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: tsdb-port } }
- name: TSDB_PASSWORD
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: tsdb-password } }
  {{- else if eq . "pg" }}
- name: PG_HOST
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: pg-host } }
- name: PG_PORT
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: pg-port } }
- name: PG_PASSWORD
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: pg-password } }
  {{- else if eq . "clickhouse" }}
- name: CLICKHOUSE_HOST
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: clickhouse-host } }
- name: CLICKHOUSE_HTTP_PORT
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: clickhouse-http-port } }
- name: CLICKHOUSE_NATIVE_PORT
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: clickhouse-native-port } }
- name: CLICKHOUSE_USERNAME
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: clickhouse-username } }
- name: CLICKHOUSE_PASSWORD
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: clickhouse-password } }
- name: CLICKHOUSE_DB
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: clickhouse-db, optional: true } }
  {{- else if eq . "redis" }}
- name: REDIS_HOST
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: redis-host } }
- name: REDIS_PORT
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: redis-port } }
- name: REDIS_PASSWORD
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: redis-password } }
  {{- else if eq . "kafka" }}
- name: KAFKA_BOOTSTRAP
  valueFrom: { secretKeyRef: { name: {{ $secret }}, key: kafka-bootstrap } }
  {{- end }}
{{- end }}
{{- end }}
