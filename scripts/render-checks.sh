#!/usr/bin/env bash
# Render checks that helm-unittest cannot express (HU293).
#
# - Numbers from --set reach the templates as int64; helm-unittest's `set`
#   always gives float64, so the int64 path of the security helpers needs a
#   real `helm template`.
# - helm-unittest drops null keys; a null from --set on a chart whose
#   defaults lack the key reaches the template as nil.
# - The shared helpers' root paths (runAsUser 0) are stopped first by the
#   agent's own guards, so they are checked here on another chart, also
#   with -0.0, which only a values file brings (as float64).
# - Booleans of the aegis-agent (HU313), from two sides:
#   - every boolean of its values.yaml, read by a strict parser that fails on
#     YAML it cannot read safely, must refuse --set-string and --set ...=null;
#   - every .Values path that a condition reads in its templates, or in the
#     library helpers they include, must be in the guard list or in
#     NON_BOOLEANS (here). A boolean read by a template and missing from both,
#     even with no default in values.yaml, fails here.
# - The upstream TLS mode of the agent (HU314): nulls and int64/bool from
#   --set, and the SAC1 matrix of endpoints against Secret combinations.
# - NetworkPolicy rules (HU316): nulls, --set by position in a list, the keys
#   that Kubernetes would drop, and every chart that uses the library helper.
# - Labels without a value in a NetworkPolicy selector (HU320).
# - aegis-synthetics-browser (HU318): values that would open the network of the
#   browser or turn on private targets.
# - Booleans of the library helpers (HU323), in every chart that calls
#   aegis.labels: text, null and left out, messages without values, and the
#   conditions of the library defines against the guard list.
# - Booleans of every chart that uses the library (HU324), but the agent:
#   every boolean of its values.yaml, listed by Helm itself, must be in the
#   chart's call to aegis.booleanGuardsV2 and refuse text and null; and the
#   call still works in a parent chart with an older library.
#
# Usage: scripts/render-checks.sh   (from the repo root, or anywhere)
set -euo pipefail

cd "$(dirname "$0")/.."

fails=0
out=""
tmp=$(mktemp -d)
# The chart dependencies are local (file://): skip the Helm repos of the machine.
: >"${tmp}/no-repos.yaml"
export HELM_REPOSITORY_CONFIG="${tmp}/no-repos.yaml"
new_locks=()
# shellcheck disable=SC2317,SC2329 # called by the trap
cleanup() {
  rm -rf "${tmp}"
  # Some charts have no Chart.lock in git; do not leave the one we created.
  if [ "${#new_locks[@]}" -gt 0 ]; then rm -f "${new_locks[@]}"; fi
}
trap cleanup EXIT

render() {
  local chart=$1
  shift
  case ${chart} in /*) ;; *) chart="charts/${chart}" ;; esac
  out=$(helm template t "${chart}" "$@" 2>&1)
}

ok() {
  echo "ok    $1"
}

ko() {
  echo "FAIL  $1: $2"
  printf '%s\n' "${out}" | tail -n 5 | sed 's/^/      /'
  fails=$((fails + 1))
}

# expect_render <name> <chart> <regex that must match> [--] <helm args...>
expect_render() {
  local name=$1 chart=$2 pattern=$3
  shift 3
  if ! render "${chart}" "$@"; then
    ko "${name}" "render failed"
    return
  fi
  if ! grep -Eq -- "${pattern}" <<<"${out}"; then
    ko "${name}" "no line matches /${pattern}/"
    return
  fi
  ok "${name}"
}

# expect_render_without <name> <chart> <regex that must match> <regex that must not match> <helm args...>
expect_render_without() {
  local name=$1 chart=$2 pattern=$3 forbidden=$4
  shift 4
  if ! render "${chart}" "$@"; then
    ko "${name}" "render failed"
    return
  fi
  if ! grep -Eq -- "${pattern}" <<<"${out}"; then
    ko "${name}" "no line matches /${pattern}/"
    return
  fi
  if grep -Eq -- "${forbidden}" <<<"${out}"; then
    ko "${name}" "a line matches /${forbidden}/"
    return
  fi
  ok "${name}"
}

# expect_fail <name> <chart> <regex the error must match> <regex it must not match or ""> <helm args...>
expect_fail() {
  local name=$1 chart=$2 pattern=$3 forbidden=$4
  shift 4
  if render "${chart}" "$@"; then
    ko "${name}" "render passed, expected a failure"
    return
  fi
  if ! grep -Eq -- "${pattern}" <<<"${out}"; then
    ko "${name}" "error does not match /${pattern}/"
    return
  fi
  if [ -n "${forbidden}" ] && grep -Eq -- "${forbidden}" <<<"${out}"; then
    ko "${name}" "error matches /${forbidden}/"
    return
  fi
  ok "${name}"
}

for chart in aegis-agent aegis-ingestor aegis-synthetics-browser; do
  helm dependency build --skip-refresh "charts/${chart}" >/dev/null
done

UID0='runAsUser cannot be 0 in the non-privileged mode'
CAPS='addCapabilities must be empty in the non-privileged mode'

echo "--- aegis-agent: values from --set (int64)"
expect_render "agent: uid from --set renders as an integer" aegis-agent \
  '^ +runAsUser: 61001$' \
  --set podSecurityContext.runAsUser=61001 --set podSecurityContext.runAsGroup=61002
expect_render "agent: gid from --set reaches the init container" aegis-agent \
  '^ +value: "61002"$' \
  --set podSecurityContext.runAsUser=61001 --set podSecurityContext.runAsGroup=61002
expect_render "agent: large fsGroup from --set is not in scientific notation" aegis-agent \
  '^ +fsGroup: 2000000000$' \
  --set podSecurityContext.fsGroup=2000000000
expect_fail "agent: uid 0 from --set is refused" aegis-agent \
  "${UID0}" "" \
  --set podSecurityContext.runAsUser=0 --set podSecurityContext.runAsNonRoot=false
expect_fail "agent: uid 0 from --set-string is refused" aegis-agent \
  'podSecurityContext\.runAsUser must be a non-negative integer' "" \
  --set-string podSecurityContext.runAsUser=0
expect_fail "agent: a capability from --set is refused" aegis-agent \
  "${CAPS}" "" \
  --set 'containerSecurityContext.addCapabilities={SYS_PTRACE}'
expect_render "agent: the privileged mode still renders with --set" aegis-agent \
  '^ +privileged: true$' \
  --set agent.privileged=true

echo "--- aegis-agent: booleans are true or false (HU313)"
# list_bools FILE: every key of a values file whose value is a boolean, as
# a dotted path. It reads block-style YAML only and fails, with the file,
# the line and the path, on anything it cannot read safely, so a boolean
# never escapes the --set-string and null checks below. Its own cases come
# first.
cat >"${tmp}/list-bools.awk" <<'AWK'
# Lists the boolean keys of a values file (block-style YAML) as dotted
# paths, and fails loudly on what it cannot read safely: flow collections
# with unquoted values, quoted keys, anchors, aliases and tags, booleans
# inside lists, keys with a dot and indents that match no open level.
# The stack keeps the indent of every open key, so any indent works.
function fail(msg) {
  printf "%s:%d: %s\n", FILENAME, FNR, msg > "/dev/stderr"
  bad = 1
  exit 1
}
function path_of(n,   i, p) {
  p = ""
  for (i = 1; i <= n; i++) {
    if (key[i] == "[]") p = p "[]"
    else p = p (p == "" ? "" : ".") key[i]
  }
  return p
}
function is_bool(v) {
  return tolower(v) ~ /^(true|false|yes|no|on|off|y|n)$/
}
function clean(v) {
  sub(/^[[:space:]]+/, "", v)
  if (v !~ /^["']/) sub(/(^|[[:space:]]+)#.*$/, "", v)
  sub(/[[:space:]]+$/, "", v)
  return v
}
function check_value(v, where,   w) {
  if (v ~ /^[&*!]/) fail(where ": anchor, alias or tag: write a plain value")
  if (v ~ /^[[{]/) {
    w = v
    gsub(/"[^"]*"/, "", w)
    gsub(/'[^']*'/, "", w)
    if (w ~ /[^][{}, ]/) fail(where ": flow collection with unquoted values: write it in block style")
  }
}
function in_list(n,   i) {
  for (i = 1; i <= n; i++) if (key[i] == "[]") return 1
  return 0
}
BEGIN {
  depth = 0
  indent[0] = -1
  opener[0] = 1
  blockind = -1
}
{
  raw = $0
  if (blockind >= 0) {
    if (raw ~ /^[[:space:]]*$/) next
    match(raw, /^ */)
    if (RLENGTH > blockind) next
    blockind = -1
  }
  if (raw ~ /^[[:space:]]*(#|$)/) next
  if (raw ~ /^ *\t/) fail("tab in the indent")
  match(raw, /^ */)
  ind = RLENGTH
  line = substr(raw, ind + 1)
  if (line ~ /^(---|\.\.\.)/ || line ~ /^\?( |$)/) fail("document markers and complex keys are not supported")
  dash = (line ~ /^-( |$)/)
  popped = 0
  sib = 0
  if (dash) {
    while (depth > 0 && indent[depth] > ind) { depth--; popped = 1 }
    if (depth > 0 && indent[depth] == ind) {
      if (key[depth] == "[]") { depth--; sib = 1 }
      else if (!opener[depth]) fail(path_of(depth) ": a list item under a key that has a value")
    } else if (popped) fail(path_of(depth) ": indent matches no open level")
  } else {
    while (depth > 0 && indent[depth] >= ind) {
      if (indent[depth] == ind) sib = 1
      depth--
      popped = 1
    }
    if (popped && !sib) fail(path_of(depth) ": indent matches no open level")
  }
  if (!sib && !opener[depth]) fail(path_of(depth) ": indented under a key that has a value")
  while (line ~ /^-( |$)/) {
    depth++
    indent[depth] = ind
    key[depth] = "[]"
    opener[depth] = 1
    line = substr(line, 2)
    match(line, /^ */)
    ind = ind + 1 + RLENGTH
    line = substr(line, RLENGTH + 1)
  }
  if (line == "") next
  if (line ~ /^("[^"]*"|'[^']*')[[:space:]]*:/ || (!dash && line ~ /^["']/)) {
    fail(path_of(depth) ": quoted key " line ": write the key without quotes")
  }
  if (!match(line, /^[^:#[:space:]][^:#]*:([[:space:]]|$)/)) {
    if (!dash) fail(path_of(depth) ": a line that is not a key: " line)
    v = clean(line)
    check_value(v, path_of(depth))
    if (is_bool(v)) fail(path_of(depth) ": boolean inside a list: no path for --set to reach")
    next
  }
  k = substr(line, 1, RLENGTH)
  v = clean(substr(line, RLENGTH + 1))
  sub(/[[:space:]]$/, "", k)
  sub(/[[:space:]]*:$/, "", k)
  depth++
  indent[depth] = ind
  key[depth] = k
  opener[depth] = (v == "")
  where = path_of(depth)
  if (v ~ /^[|>]/) {
    blockind = ind
    next
  }
  check_value(v, where)
  if (!is_bool(v)) next
  if (in_list(depth)) fail(where ": boolean inside a list: no path for --set to reach")
  for (i = 1; i <= depth; i++) if (key[i] ~ /[.\/]/) fail(where ": key with a dot or a slash: no path for --set to reach")
  print where
}
END {
  if (bad) exit 1
}
AWK
list_bools() {
  awk -f "${tmp}/list-bools.awk" "$1"
}

# parser_rejects <name> <values text> <regex the error must match>
parser_rejects() {
  local name=$1 pattern=$3
  printf '%s' "$2" >"${tmp}/parser.yaml"
  if out=$(list_bools "${tmp}/parser.yaml" 2>&1); then
    ko "${name}" "accepted, expected a failure"
    return
  fi
  if ! grep -Eq -- "${pattern}" <<<"${out}"; then
    ko "${name}" "error does not match /${pattern}/"
    return
  fi
  ok "${name}"
}

# parser_lists <name> <values text> <the paths it must list, one per line>
parser_lists() {
  local name=$1 want=$3
  printf '%s' "$2" >"${tmp}/parser.yaml"
  if ! out=$(list_bools "${tmp}/parser.yaml" 2>&1); then
    ko "${name}" "failed, expected the list"
    return
  fi
  if [ "${out}" != "${want}" ]; then
    ko "${name}" "listed something else"
    return
  fi
  ok "${name}"
}

parser_rejects "parser: a flow map with a boolean" \
  $'agent:\n  hostNetwork: {enabled: false}\n' \
  ':2: agent\.hostNetwork: flow collection'
parser_rejects "parser: a flow list with a boolean" \
  $'agent:\n  flags: [true]\n' \
  ':2: agent\.flags: flow collection'
parser_rejects "parser: a quoted key" \
  $'agent:\n  "hostPID": false\n' \
  ':2: agent: quoted key'
parser_rejects "parser: an anchor" \
  $'agent:\n  hostIPC: &off false\n' \
  ':2: agent\.hostIPC: anchor, alias or tag'
parser_rejects "parser: an alias" \
  $'agent:\n  hostIPC: &off false\n  hostPID: *off\n' \
  ':2: agent\.hostIPC: anchor, alias or tag'
parser_rejects "parser: a tag" \
  $'agent:\n  debug: !!bool false\n' \
  ':2: agent\.debug: anchor, alias or tag'
parser_rejects "parser: a boolean list item" \
  $'agent:\n  flags:\n    - true\n' \
  ':3: agent\.flags\[\]: boolean inside a list'
parser_rejects "parser: a boolean in a map inside a list" \
  $'agent:\n  items:\n    - name: a\n      on: true\n' \
  ':4: agent\.items\[\]\.on: boolean inside a list'
parser_rejects "parser: an indent that matches no open level" \
  $'a:\n    b: 1\n  c: true\n' \
  ':3: .*indent matches no open level'
parser_rejects "parser: a boolean key with a dot" \
  $'agent:\n  host.network: false\n' \
  ':2: agent\.host\.network: key with a dot'
parser_lists "parser: a deeper indent belongs to the key above" \
  $'c:\n  list: x\nd:\n    deep: true\n' \
  'd.deep'
parser_lists "parser: y, n, yes, no, on and off are booleans" \
  $'a:\n  b: y\n  c: N\n  d: yes\n  e: Off\n  f: "no"\n' \
  $'a.b\na.c\na.d\na.e'
parser_lists "parser: quoted, empty and block values are not booleans" \
  $'a:\n  ns: ["x", \'y\']\n  e: []\n  m: {}\n  s: |\n    x: true\n  t: "true"\n  b: false # off\n' \
  'a.b'
parser_lists "parser: a quoted list item is text, not a key" \
  $'a:\n  - "x: y"\n  - \'z\'\nb: false\n' \
  'b'
parser_lists "parser: list items at the parent indent" \
  $'a:\n- p\n- q\nb: true\n' \
  'b'

# Every key of the agent values.yaml whose default is a boolean.
if ! bool_paths=$(list_bools charts/aegis-agent/values.yaml 2>"${tmp}/list-bools.err") ||
  ! grep -qx 'agent\.privileged' <<<"${bool_paths}"; then
  echo "FAIL  could not list the booleans of charts/aegis-agent/values.yaml"
  sed 's/^/      /' "${tmp}/list-bools.err"
  exit 1
fi
in_list() {
  grep -qxF -- "$1" <<<"$2"
}

# cond_paths AGENT_TEMPLATES_DIR LIBRARY_TEMPLATES_DIR: every .Values path
# that a condition (if, with, and, or, not, ternary, default) reads in the
# agent templates and in the library helpers they include.
cat >"${tmp}/cond-paths.awk" <<'AWK'
# Nodes are the agent template files and every define; the agent ones are
# roots, and a library define counts only when a root includes it, directly
# or through other defines. Comments and the text inside quotes are not
# read. $var.key counts when $var := .Values.path in the same node.
FNR == 1 {
  islib = (index(FILENAME, lib) == 1)
  node = islib ? "" : "file:" FILENAME
  if (!islib) root[node] = 1
}
{
  if (match($0, /define "[^"]+"/)) {
    node = substr($0, RSTART + 8, RLENGTH - 9)
    if (!islib) root[node] = 1
  }
  if (node == "") next
  s = $0
  while (match(s, /include "[^"]+"/)) {
    edges[node] = edges[node] " " substr(s, RSTART + 9, RLENGTH - 10)
    s = substr(s, RSTART + RLENGTH)
  }
  s = $0
  while (match(s, /\{\{[^}]*\}\}/)) {
    act = substr(s, RSTART, RLENGTH)
    s = substr(s, RSTART + RLENGTH)
    if (act ~ /^\{\{-?[[:space:]]*\/\*/) continue
    gsub(/"[^"]*"/, "\"\"", act)
    a = act
    while (match(a, /\$[A-Za-z_][A-Za-z0-9_]*[[:space:]]*:?=[[:space:]]*\$?\.Values(\.[A-Za-z0-9_]+)+/)) {
      m = substr(a, RSTART, RLENGTH)
      a = substr(a, RSTART + RLENGTH)
      match(m, /^\$[A-Za-z_][A-Za-z0-9_]*/)
      var = substr(m, 1, RLENGTH)
      match(m, /\.Values(\.[A-Za-z0-9_]+)+/)
      alias[node, var] = substr(m, RSTART + 8, RLENGTH - 8)
    }
    if (act !~ /(^|[^A-Za-z0-9_.$])(if|with|and|or|not|ternary|default)([^A-Za-z0-9_]|$)/) continue
    a = act
    while (match(a, /\.Values(\.[A-Za-z0-9_]+)+/)) {
      paths[node] = paths[node] " " substr(a, RSTART + 8, RLENGTH - 8)
      a = substr(a, RSTART + RLENGTH)
    }
    a = act
    while (match(a, /\$[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+/)) {
      m = substr(a, RSTART, RLENGTH)
      a = substr(a, RSTART + RLENGTH)
      match(m, /^\$[A-Za-z_][A-Za-z0-9_]*/)
      var = substr(m, 1, RLENGTH)
      if ((node, var) in alias) paths[node] = paths[node] " " alias[node, var] substr(m, RLENGTH + 1)
    }
  }
}
END {
  n = 0
  for (r in root) {
    queue[++n] = r
    seen[r] = 1
  }
  for (q = 1; q <= n; q++) {
    k = split(edges[queue[q]], e, " ")
    for (i = 1; i <= k; i++) {
      if (!(e[i] in seen)) {
        seen[e[i]] = 1
        queue[++n] = e[i]
      }
    }
  }
  for (q = 1; q <= n; q++) {
    k = split(paths[queue[q]], p, " ")
    for (i = 1; i <= k; i++) found[p[i]] = 1
  }
  for (x in found) print x
}
AWK
cond_paths() {
  local files
  files=$(find "$1" "$2" -maxdepth 1 -type f \( -name '*.yaml' -o -name '*.tpl' \) | sort)
  # shellcheck disable=SC2086 # one path per word: chart file names have no spaces
  awk -v lib="$2/" -f "${tmp}/cond-paths.awk" ${files} | sort -u
}

# A fixture: the agent template, an alias of a values map, a library helper
# included through another one, and one that nobody includes.
mkdir -p "${tmp}/cond/agent" "${tmp}/cond/lib"
cat >"${tmp}/cond/agent/ds.yaml" <<'EOF'
{{- $logs := .Values.agent.collectors.logs -}}
{{- if .Values.agent.hostNetwork }}
{{- if and $logs.enabled (not $.Values.x.y) }}
{{ include "lib.used" . }}
{{- with .Values.tolerations }}
{{ .Values.plain.value }}
{{- $v := .Values.a.b | default "z" }}
{{- end }}
{{- end }}
{{- end }}
EOF
cat >"${tmp}/cond/lib/_helpers.tpl" <<'EOF'
{{- define "lib.used" -}}
{{- if .Values.used.flag }}x{{ end }}
{{ include "lib.inner" . }}
{{- end }}
{{- define "lib.unused" -}}
{{- if .Values.unused.flag }}x{{ end }}
{{- end }}
{{- define "lib.inner" -}}
{{- ternary "a" "b" .Values.inner.flag }}
{{- end }}
EOF
out=$(cond_paths "${tmp}/cond/agent" "${tmp}/cond/lib" 2>&1 || true)
want=$'a.b\nagent.collectors.logs.enabled\nagent.hostNetwork\ninner.flag\ntolerations\nused.flag\nx.y'
if [ "${out}" = "${want}" ]; then
  ok "templates: conditions are read from the agent and the library helpers it includes"
else
  ko "templates: conditions are read from the agent and the library helpers it includes" "listed something else"
fi

# Values that the agent templates read in a condition but that are not
# booleans: text, numbers, lists and maps, where empty means off on purpose.
# Every other path read in a condition must be in the guard list.
NON_BOOLEANS='
nameOverride
fullnameOverride
enrollment
component
gitSha
image.tag
image.pullPolicy
imagePullSecrets
resources.requests.cpu
resources.requests.memory
resources.limits.cpu
resources.limits.memory
health.type
health.liveness.path
health.liveness.port
health.liveness.initialDelay
health.liveness.period
health.liveness.timeout
health.liveness.failureThreshold
health.readiness.path
health.readiness.port
health.readiness.initialDelay
health.readiness.period
health.readiness.timeout
health.readiness.failureThreshold
serviceAccount.name
serviceAccount.annotations
podSecurityContext
containerSecurityContext
containerSecurityContext.addCapabilities
stateInit
stateInit.image
stateInit.resources
metrics.port
metrics.path
agent.logging.level
agent.labels.environment
tls.secretName
apiKey.secretName
apiKey.secretKey
enrollmentCA.secretName
enrollmentCA.secretKey
workflows.httpAllow
buffer.type
updateStrategy.type
tolerations
nodeSelector
networkPolicy.ingress
networkPolicy.egress
extraAnnotations
'
guard_paths=$(awk '
  /range \$path := list/ { f = 1; next }
  f && match($0, /"[^"]+"/) { print substr($0, RSTART + 1, RLENGTH - 2) }
  f && /-}}/ { f = 0 }
' charts/aegis-agent/templates/_helpers.tpl)
if ! read_paths=$(cond_paths charts/aegis-agent/templates charts/_library/templates) || [ -z "${read_paths}" ]; then
  echo "FAIL  could not list the values read in the agent template conditions"
  exit 1
fi
for path in ${NON_BOOLEANS}; do
  if ! in_list "${path}" "${read_paths}"; then
    ko "templates: ${path} is in NON_BOOLEANS but no condition reads it" "remove it from NON_BOOLEANS"
  fi
  if in_list "${path}" "${bool_paths}" || in_list "${path}" "${guard_paths}"; then
    ko "templates: ${path} is in NON_BOOLEANS but it is a boolean" "keep it only in the guard list"
  fi
done
for path in ${read_paths}; do
  if in_list "${path}" "${guard_paths}"; then
    continue
  fi
  if in_list "${path}" "${NON_BOOLEANS}"; then
    continue
  fi
  ko "templates: ${path} is read in a condition" "add it to the guard list, or to NON_BOOLEANS here if it is not a boolean"
done

# The guard's own lists of keys that may be left out ($optional: then
# false) or also null ($nullable: then the library default).
helpers=charts/aegis-agent/templates/_helpers.tpl
# shellcheck disable=SC2016 # the $ of the template variables is literal
optional_paths=$(sed -n 's/.*\$optional := list \(.*\) -}}.*/\1/p' "${helpers}" | tr -d '"' | tr ' ' '\n')
# shellcheck disable=SC2016
nullable_paths=$(sed -n 's/.*\$nullable := list \(.*\) -}}.*/\1/p' "${helpers}" | tr -d '"' | tr ' ' '\n')
for path in ${bool_paths}; do
  re=${path//./\\.}
  expect_fail "agent: --set-string ${path}=false is refused" aegis-agent \
    "${re} must be (a boolean \(true or false\)|true or false, or left out), got \"false\" \(string\)" "" \
    --set-string "${path}=false"
  if in_list "${path}" "${optional_paths}" || in_list "${path}" "${nullable_paths}"; then
    expect_render "agent: --set ${path}=null leaves it out" aegis-agent \
      '^kind: DaemonSet$' \
      --set "${path}=null"
    continue
  fi
  expect_fail "agent: --set ${path}=null is refused" aegis-agent \
    "${re} is missing or null: set it to true or false" "" \
    --set "${path}=null"
done
expect_fail "agent: a long text is cut at 32 characters, not bytes" aegis-agent \
  'got "a{31}é" \(string\)\. ' '' \
  --set-string 'tolerateMasters=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaéé'
expect_render "agent: a null runAsNonRoot means true" aegis-agent \
  '^ +runAsNonRoot: true$' \
  --set podSecurityContext.runAsNonRoot=null
expect_fail "agent: a runAsNonRoot map is refused without printing it" aegis-agent \
  'podSecurityContext\.runAsNonRoot must be true or false, or left out, got a map\. ' 'leak-me-123' \
  --set-json 'podSecurityContext.runAsNonRoot={"apiKey":"leak-me-123"}'
expect_fail "agent: a long runAsNonRoot text is cut to 32 characters" aegis-agent \
  'got "abcdefghijklmnopqrstuvwxyz012345" \(string\)' 'ABCD' \
  --set-string podSecurityContext.runAsNonRoot=abcdefghijklmnopqrstuvwxyz0123456789ABCD
for path in agent.privileged agent.collectors.logs.enabled workflows.allowScripts \
  agent.collectors.kubernetes tolerateMasters; do
  re=${path//./\\.}
  for n in 0 1; do
    expect_fail "agent: --set ${path}=${n} (int64) is refused" aegis-agent \
      "${re} must be a boolean \(true or false\), got ${n} \(int64\)" "" \
      --set "${path}=${n}"
  done
done
expect_fail "agent: --set agent.privileged= (empty text) is refused" aegis-agent \
  'agent\.privileged must be a boolean \(true or false\), got "" \(string\)' "" \
  --set agent.privileged=
cat >"${tmp}/privileged-quoted.yaml" <<'EOF'
agent:
  privileged: "false"
EOF
cat >"${tmp}/privileged-zero.yaml" <<'EOF'
agent:
  privileged: 0
EOF
expect_fail "agent: \"false\" quoted in a values file is refused" aegis-agent \
  'agent\.privileged must be a boolean \(true or false\), got "false" \(string\)\. .*Use --set \(not --set-string\)' "" \
  -f "${tmp}/privileged-quoted.yaml"
UPGRADE='For an existing release, keep its values and set it: helm upgrade <release> <chart> -n <namespace> --reset-then-reuse-values --set agent\.privileged=<true or false> \(Helm 3\.14\+\)\. Without --reuse-values or --reset-then-reuse-values, helm upgrade drops the values of the release\.'
expect_fail "agent: a null boolean explains the upgrade that keeps the release values" aegis-agent \
  "agent\\.privileged is missing or null: set it to true or false; deleting a null line is not enough\\. .*\\. ${UPGRADE}$" "" \
  --set agent.privileged=null
expect_fail "agent: a missing parent map explains the same upgrade" aegis-agent \
  "agent is missing or null: it must be a map holding collectors\\.cpu \\(true or false\\)\\. .*--reset-then-reuse-values --set agent\\.collectors\\.cpu=<true or false> \\(Helm 3\\.14\\+\\)" "" \
  --set agent=null
expect_fail "agent: 0 in a values file (float64) is refused" aegis-agent \
  'agent\.privileged must be a boolean \(true or false\), got 0 \(float64\)' "" \
  -f "${tmp}/privileged-zero.yaml"
expect_render_without "agent: mountDockerContainers left out keeps the Docker mount off" aegis-agent \
  '^ +- name: varlogpods$' 'dockercontainers' \
  --set agent.collectors.logs.enabled=true --set agent.collectors.logs.mountDockerContainers=null
expect_fail "agent: networkPolicy=false is refused by the chart" aegis-agent \
  'networkPolicy must be a map holding enabled, got false \(bool\)' "can't evaluate|nil pointer" \
  --set networkPolicy=false
expect_fail "agent: workflows=null is refused by the chart" aegis-agent \
  'workflows is missing or null: it must be a map holding allowScripts' "can't evaluate|nil pointer" \
  --set workflows=null
expect_fail "agent: --set-string agent.collectors=x is refused by the chart" aegis-agent \
  'agent\.collectors must be a map holding cpu, got "x" \(string\)' "can't evaluate|nil pointer" \
  --set-string agent.collectors=x
echo "--- aegis-agent: upstream TLS, nulls and types from --set (HU314)"
NEEDS_TLS='needs TLS: set apiKey\.secretName \(self-enrollment; the default is aegis-agent-credentials\) or tls\.secretName\. The agent \(0\.3\.0 or newer\) refuses plaintext outside loopback\. Upgrading with --reuse-values from chart 0\.6\.0 or older brings back the old empty defaults: use --reset-then-reuse-values \(Helm 3\.14\+\), and if the agent talks to an in-cluster ingestor, also set agent\.ingestorEndpoint \(and enrollment\.endpoint, for self-enrollment\): the new default is the public endpoint\.'
PAIR='is not the default endpoint, but enrollment\.endpoint is still the default one \(https://api\.stg\.dodo\.oppervision\.com\.br/v1/enroll\), where the agent would send the API key\. Pass the enrollment endpoint of your environment too: --set enrollment\.endpoint=https://<host>/v1/enroll'
MAP='must be a map \(with secretName\), got'
NAME='is not a usable Secret name'
PORT='agent\.port must be an integer from 1 to 65535'
HTTPS='enrollment\.endpoint must be an https:// URL'
expect_fail "agent: null Secrets are empty, so the default endpoint needs TLS" aegis-agent \
  "agent\\.ingestorEndpoint \"grpc\\.stg\\.dodo\\.oppervision\\.com\\.br:443\" ${NEEDS_TLS}" "" \
  --set tls.secretName=null --set apiKey.secretName=null
expect_fail "agent: a null endpoint is refused by name" aegis-agent \
  'agent\.ingestorEndpoint must be a string \(host:port\), got null' "" \
  --set agent.ingestorEndpoint=null
expect_fail "agent: a bool tls.secretName from --set is refused by name" aegis-agent \
  'tls\.secretName must be a string \(a Secret name\) or empty, got bool\..*--set-string' "" \
  --set tls.secretName=true
expect_fail "agent: an int64 apiKey.secretName from --set is refused by name" aegis-agent \
  'apiKey\.secretName must be a string \(a Secret name\) or empty, got int64' "" \
  --set apiKey.secretName=5
expect_fail "agent: an int64 endpoint from --set is refused by name" aegis-agent \
  'agent\.ingestorEndpoint must be a string \(host:port\), got int64' "" \
  --set agent.ingestorEndpoint=50051
expect_fail "agent: a null enrollment endpoint is refused in self-enrollment" aegis-agent \
  "${HTTPS}" "" \
  --set enrollment.endpoint=null
# Review item 5: tls and apiKey must be maps; a null from --set removes them.
expect_fail "agent: a null tls from --set is refused by name" aegis-agent \
  "tls ${MAP} null" "nil pointer" \
  --set tls=null
expect_fail "agent: a null apiKey from --set is refused by name" aegis-agent \
  "apiKey ${MAP} null" "nil pointer" \
  --set apiKey=null
expect_fail "agent: a bool tls from --set is refused by name" aegis-agent \
  "tls ${MAP} bool" "can't evaluate" \
  --set tls=false
expect_fail "agent: a text apiKey from --set is refused by name" aegis-agent \
  "apiKey ${MAP} string" "can't evaluate" \
  --set apiKey=x
# A Secret named null: --set-string keeps the text, but the DaemonSet writes
# the name unquoted, so YAML would read it as null. Refused: rename it.
expect_fail "agent: a Secret named null from --set-string is refused" aegis-agent \
  "tls\\.secretName ${NAME}" "" \
  --set-string tls.secretName=null
expect_fail "agent: a Secret named 123 from --set-string is refused" aegis-agent \
  "apiKey\\.secretName ${NAME}" "" \
  --set-string apiKey.secretName=123
expect_render "agent: a DNS-1123 Secret name from --set-string is kept" aegis-agent \
  '^ +secretName: agent-tls$' \
  --set-string tls.secretName=agent-tls

# Review item 7: agent.port is an integer.
expect_render "agent: an int64 agent.port from --set renders" aegis-agent \
  '^ +listen: "0\.0\.0\.0:9191"$' \
  --set agent.port=9191
expect_fail "agent: agent.port from --set-string is refused" aegis-agent \
  "${PORT}" "" \
  --set-string agent.port=9191
expect_fail "agent: agent.port 0 from --set is refused" aegis-agent \
  "${PORT}" "" \
  --set agent.port=0

# Review item 1: a custom endpoint needs its own enrollment endpoint.
expect_fail "agent: a custom endpoint with the default enrollment is refused" aegis-agent \
  "agent\\.ingestorEndpoint \"ingest\\.example\\.com:443\" ${PAIR}" "" \
  --set agent.ingestorEndpoint=ingest.example.com:443
expect_render "agent: a custom endpoint with its own enrollment renders" aegis-agent \
  '^ +enrollment_endpoint: "https://enroll\.example\.com/v1/enroll"$' \
  --set agent.ingestorEndpoint=ingest.example.com:443 \
  --set enrollment.endpoint=https://enroll.example.com/v1/enroll
expect_fail "agent: an enrollment endpoint with a space is refused" aegis-agent \
  "${HTTPS}" "" \
  --set 'enrollment.endpoint=https://enroll.example.com/v1/ enroll'

# SAC5 and review item 3: messages name values, never print a Secret name or
# a URL's userinfo.
expect_fail "agent: the userinfo of an endpoint with a scheme is masked" aegis-agent \
  'agent\.ingestorEndpoint "https://\*\*\*@h\.example\.com:443" must be host:port' 's3cr3t' \
  --set 'agent.ingestorEndpoint=https://svc:s3cr3t@h.example.com:443'
expect_fail "agent: the userinfo of an endpoint without a scheme is masked" aegis-agent \
  'agent\.ingestorEndpoint "\*\*\*@h\.example\.com:443" must be host:port' 's3cr3t' \
  --set 'agent.ingestorEndpoint=svc:s3cr3t@h.example.com:443' \
  --set tls.secretName= --set apiKey.secretName=
expect_fail "agent: the userinfo is masked with the static TLS secret too" aegis-agent \
  'must be host:port' 's3cr3t' \
  --set 'agent.ingestorEndpoint=svc:s3cr3t@h.example.com:443' --set tls.secretName=agent-tls
expect_fail "agent: a list Secret name is not printed" aegis-agent \
  'tls\.secretName must be a string \(a Secret name\) or empty, got slice' 's3cr3t' \
  --set 'tls.secretName={s3cr3t}'
expect_fail "agent: an http enrollment endpoint is not printed" aegis-agent \
  "${HTTPS}" 's3cr3t' \
  --set 'enrollment.endpoint=http://user:s3cr3t@enroll.example.com/v1/enroll'

# AC6 and SAC1: every endpoint against every Secret combination (nulls and
# empty strings as --set gives them). Each render must fail with the TLS
# message, or render TLS with verify_server, or be plaintext on one of the
# loopback endpoints; ConfigMap and DaemonSet must agree on the mode.
LOOPBACK=("localhost:50051" "127.0.0.1:50051" "127.5.6.7:50051" "[::1]:50051" "::1:50051")
ENDPOINTS=(
  "${LOOPBACK[@]}"
  "aegis-ingestor:50051" "aegis-ingestor.dodo.svc:50051"
  "aegis-ingestor.dodo.svc.cluster.local:50051" "10.0.0.5:50051"
  "grpc.example.com:443" "0.0.0.0:50051" "[::]:50051"
  "127.0.0.1.example.com:50051" "localhost.example.com:50051" "localhost.:50051"
  "LOCALHOST:50051" "127.256.0.1:50051" "[0:0:0:0:0:0:0:1]:50051"
  "[localhost]:50051" "[127.0.0.1]:50051" "127.0.0.01:50051" "127.1:50051"
)
# name|mode it must give (none: no TLS material)|--set arguments
COMBOS=(
  "defaults|enroll|"
  "both empty|none|tls.secretName=,apiKey.secretName="
  "both null|none|tls.secretName=null,apiKey.secretName=null"
  "null tls, empty apiKey|none|tls.secretName=null,apiKey.secretName="
  "empty tls, null apiKey|none|tls.secretName=,apiKey.secretName=null"
  "only tls|static|tls.secretName=agent-tls,apiKey.secretName=null"
  "only apiKey|enroll|tls.secretName=null,apiKey.secretName=agent-api-key"
  "both|static|tls.secretName=agent-tls,apiKey.secretName=agent-api-key"
)

is_loopback() {
  local e
  for e in "${LOOPBACK[@]}"; do
    [ "$1" = "${e}" ] && return 0
  done
  return 1
}

# upstream_check <endpoint> <combo>
upstream_check() {
  local ep=$1 name mode sets want got
  IFS='|' read -r name mode sets <<<"$2"
  # The enrollment endpoint is set apart from the default, so the matrix
  # tests the TLS mode only (the endpoint/enrollment pair is checked above).
  local args=(--set-string "agent.ingestorEndpoint=${ep}"
    --set "enrollment.endpoint=https://enroll.example.com/v1/enroll")
  if [ -n "${sets}" ]; then
    local s x
    IFS=',' read -r -a s <<<"${sets}"
    for x in "${s[@]}"; do args+=(--set "${x}"); done
  fi
  local label="agent: ${ep} with ${name}"
  want=${mode}
  if [ "${mode}" = none ]; then
    if is_loopback "${ep}"; then want=loopback; else want=fail; fi
  fi
  if ! render aegis-agent "${args[@]}"; then
    if [ "${want}" != fail ]; then
      ko "${label}" "render failed, expected ${want}"
    elif ! grep -Eq -- "${NEEDS_TLS}" <<<"${out}"; then
      ko "${label}" "error does not match the TLS message"
    else
      ok "${label}: fails"
    fi
    return
  fi
  local tls enabled verify ca mount key
  tls=$(grep -A5 -E '^    tls:$' <<<"${out}")
  enabled=$(sed -n 's/^      enabled: //p' <<<"${tls}")
  verify=$(sed -n 's/^      verify_server: //p' <<<"${tls}")
  ca=$(sed -n 's/^      ca_cert_path: //p' <<<"${tls}")
  mount=no
  grep -Eq '^ +mountPath: /etc/aegis/tls$' <<<"${out}" && mount=yes
  key=no
  grep -Eq '^ +- name: DODO_API_KEY$' <<<"${out}" && key=yes
  # SAC1 and SAC2, whatever the expected mode.
  if [ "${verify}" != true ]; then
    ko "${label}" "verify_server is '${verify}'"
    return
  fi
  if [ "${enabled}" != true ] && ! is_loopback "${ep}"; then
    ko "${label}" "plaintext outside loopback"
    return
  fi
  case "${enabled}|${ca}|${mount}|${key}" in
    'true|"/etc/aegis/tls/ca.crt"|yes|no') got=static ;;
    'true|"/var/lib/aegis-agent/certs/ca.pem"|no|yes') got=enroll ;;
    'false|""|no|no') got=loopback ;;
    *) got="mismatch (enabled=${enabled} ca=${ca} tls mount=${mount} api key=${key})" ;;
  esac
  if [ "${got}" != "${want}" ]; then
    ko "${label}" "rendered ${got}, expected ${want}"
    return
  fi
  ok "${label}: ${got}"
}

for ep in "${ENDPOINTS[@]}"; do
  for combo in "${COMBOS[@]}"; do
    upstream_check "${ep}" "${combo}"
  done
done

echo "--- aegis-ingestor: the shared helpers on a non-agent chart"
expect_render "ingestor: defaults keep 65534" aegis-ingestor \
  '^ +runAsUser: 65534$'
expect_fail "ingestor: root needs runAsNonRoot false" aegis-ingestor \
  'runAsUser is 0 but podSecurityContext\.runAsNonRoot is not false' 'reuse-values|privileged' \
  --set podSecurityContext.runAsUser=0
expect_render "ingestor: root with runAsNonRoot false renders" aegis-ingestor \
  '^ +runAsNonRoot: false$' \
  --set podSecurityContext.runAsUser=0 --set podSecurityContext.runAsNonRoot=false
expect_fail "ingestor: a capability on a root container is refused" aegis-ingestor \
  'addCapabilities must be empty when podSecurityContext\.runAsUser is 0' 'reuse-values|privileged' \
  --set podSecurityContext.runAsUser=0 --set podSecurityContext.runAsNonRoot=false \
  --set 'containerSecurityContext.addCapabilities={SYS_PTRACE}'
expect_render "ingestor: a capability on a non-root container is kept" aegis-ingestor \
  '^ +- NET_BIND_SERVICE$' \
  --set podSecurityContext.runAsUser=1000 \
  --set 'containerSecurityContext.addCapabilities={NET_BIND_SERVICE}'
expect_render "ingestor: a null runAsNonRoot from --set means true" aegis-ingestor \
  '^ +runAsNonRoot: true$' \
  --set podSecurityContext.runAsNonRoot=null
cat >"${tmp}/uid-neg-zero.yaml" <<'EOF'
podSecurityContext:
  runAsUser: -0.0
EOF
cat >"${tmp}/uid-neg-zero-caps.yaml" <<'EOF'
podSecurityContext:
  runAsNonRoot: false
  runAsUser: -0.0
containerSecurityContext:
  addCapabilities:
    - SYS_PTRACE
EOF
expect_fail "ingestor: uid -0.0 from a file needs runAsNonRoot false" aegis-ingestor \
  'runAsUser is 0 but podSecurityContext\.runAsNonRoot is not false' '' \
  -f "${tmp}/uid-neg-zero.yaml"
expect_fail "ingestor: a capability on uid -0.0 from a file is refused" aegis-ingestor \
  'addCapabilities must be empty when podSecurityContext\.runAsUser is 0' '' \
  -f "${tmp}/uid-neg-zero-caps.yaml"

echo "--- NetworkPolicy rules that would open the policy (HU316)"
# np_refused <name> <egress or ingress> <JSON of the list> <regex after the path>
# SAC4: no message may show the marker values (198.51.100.x, marker-label).
np_refused() {
  expect_fail "networkPolicy.$2: $1" aegis-agent "networkPolicy\\.$2$4" \
    'YAML parse error|nil pointer|198\.51\.100|marker-label' \
    --set-json "networkPolicy.$2=$3"
}

# SAC1: rules that Kubernetes reads as "allow all" (M2 to M7 in the story).
expect_fail "networkPolicy: egress[1]=null from --set leaves null rules" aegis-agent \
  'networkPolicy\.egress\[0\] is null or empty' '' --set 'networkPolicy.egress[1]=null'
expect_fail "networkPolicy: a rule added with --set egress[2] nulls the others" aegis-agent \
  'networkPolicy\.egress\[0\] is null or empty.*--set' '' --set 'networkPolicy.egress[2].ports[0].port=8443'
expect_fail "networkPolicy: ingress[0]=null from --set" aegis-agent \
  'networkPolicy\.ingress\[0\] is null or empty' '' --set 'networkPolicy.ingress[0]=null'
for dir in egress ingress; do
  if [ "${dir}" = egress ]; then peer=to other=from; else peer=from other=to; fi
  np_refused "null rule" "${dir}" '[null]' '\[0\] is null or empty'
  np_refused "empty rule after a valid one" "${dir}" '[{"ports":[{"port":443}]},{}]' '\[1\] is null or empty'
  np_refused "rule that is a list" "${dir}" '[[]]' '\[0\] must be a map with the keys .*, got slice'
  np_refused "rule that is a number" "${dir}" '[443]' "\\[0\\] must be a map with the keys ${peer}, ports, got float64"
  np_refused "port entry that is a number" "${dir}" '[{"ports":[443]}]' '\[0\]\.ports\[0\] must be a map with the keys port, protocol, endPort, got float64'
  np_refused "null ports" "${dir}" '[{"ports":null}]' '\[0\]\.ports is null or empty'
  np_refused "null peers" "${dir}" "[{\"${peer}\":null}]" "\\[0\\]\\.${peer} is null or empty"
  np_refused "port in the rule" "${dir}" '[{"port":443}]' '\[0\] has the unknown key "port"'
  np_refused "null port entry" "${dir}" '[{"ports":[null]}]' '\[0\]\.ports\[0\] is null or empty'
  np_refused "port entry with only the protocol" "${dir}" '[{"ports":[{"protocol":"TCP"}]}]' '\[0\]\.ports\[0\] has no port'
  np_refused "port entry with a typo" "${dir}" '[{"ports":[{"prot":443}]}]' '\[0\]\.ports\[0\] has the unknown key "prot"'
  np_refused "empty text as a value" "${dir}" '[{"ports":[{"port":443,"protocol":""}]}]' '\[0\]\.ports\[0\]\.protocol is null or empty'
  np_refused "second port entry null" "${dir}" '[{"ports":[{"port":443},{"port":null}]}]' '\[0\]\.ports\[1\]\.port is null or empty'

  # SAC2: a restriction that would be dropped (M8 to M13).
  P="{\"ipBlock\":{\"cidr\":\"198.51.100.0/24\"}}"
  np_refused "ports checked next to a peer" "${dir}" "[{\"${peer}\":[${P}],\"ports\":[{\"protocol\":\"marker-label\"}]}]" '\[0\]\.ports\[0\] has no port'
  np_refused "second peer with a typo" "${dir}" "[{\"${peer}\":[${P},{\"ipBlock\":{\"cidr\":\"0.0.0.0/0\",\"expect\":[\"198.51.100.0/24\"]}}]}]" "\\[0\\]\\.${peer}\\[1\\]\\.ipBlock has the unknown key \"expect\""
  np_refused "peer that is text" "${dir}" "[{\"${peer}\":[\"198.51.100.0/24\"]}]" "\\[0\\]\\.${peer}\\[0\\] must be a map with the keys ipBlock, podSelector, namespaceSelector, got string"
  np_refused "ipBlock that is text" "${dir}" "[{\"${peer}\":[{\"ipBlock\":\"198.51.100.0/24\"}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.ipBlock must be a map with the keys cidr, except, got string"
  np_refused "peer list that is text" "${dir}" "[{\"${peer}\":\"198.51.100.0/24\"}]" "\\[0\\]\\.${peer} must be a list, got string"
  np_refused "empty ports with a peer" "${dir}" "[{\"${peer}\":[${P}],\"ports\":[]}]" '\[0\]\.ports is null or empty'
  np_refused "empty peers with a port" "${dir}" "[{\"${peer}\":[],\"ports\":[{\"port\":443}]}]" "\\[0\\]\\.${peer} is null or empty"
  np_refused "peer key of the other direction" "${dir}" "[{\"${other}\":[${P}],\"ports\":[{\"port\":443}]}]" "\\[0\\] has the unknown key \"${other}\""
  np_refused "null peer" "${dir}" "[{\"${peer}\":[null]}]" "\\[0\\]\\.${peer}\\[0\\] is null or empty"
  np_refused "peer list that is a map" "${dir}" "[{\"${peer}\":${P}}]" "\\[0\\]\\.${peer} must be a list, got map"
  np_refused "ipBlock without cidr" "${dir}" "[{\"${peer}\":[{\"ipBlock\":{\"except\":[\"198.51.100.0/24\"]}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.ipBlock has no cidr"
  np_refused "expect for except" "${dir}" "[{\"${peer}\":[{\"ipBlock\":{\"cidr\":\"0.0.0.0/0\",\"expect\":[\"10.0.0.0/8\"]}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.ipBlock has the unknown key \"expect\""
  np_refused "null except" "${dir}" "[{\"${peer}\":[{\"ipBlock\":{\"cidr\":\"198.51.100.0/24\",\"except\":null}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.ipBlock\\.except is null or empty"
  for sel in podSelector namespaceSelector; do
    np_refused "matchLabel in ${sel}" "${dir}" "[{\"${peer}\":[{\"${sel}\":{\"matchLabel\":{\"a\":\"marker-label\"}}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.${sel} has the unknown key \"matchLabel\""
    np_refused "null matchLabels in ${sel}" "${dir}" "[{\"${peer}\":[{\"${sel}\":{\"matchLabels\":null}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.${sel}\\.matchLabels is null or empty"
    np_refused "empty matchLabels in ${sel}" "${dir}" "[{\"${peer}\":[{\"${sel}\":{\"matchLabels\":{}}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.${sel}\\.matchLabels is null or empty"
    np_refused "${sel} that is text" "${dir}" "[{\"${peer}\":[{\"${sel}\":\"marker-label\"}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.${sel} must be a map with the keys matchLabels, matchExpressions, got string"
    np_refused "matchExpressions that is text in ${sel}" "${dir}" "[{\"${peer}\":[{\"${sel}\":{\"matchExpressions\":\"marker-label\"}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.${sel}\\.matchExpressions must be a list, got string"
    # HU320: a label without a value disappears on some upgrades, and the YAML
    # merge key always does. The selector then matches more pods, or all.
    np_label() { # np_label <name> <JSON of matchLabels> <regex after matchLabels>
      np_refused "$1 in ${sel}" "${dir}" "[{\"${peer}\":[{\"${sel}\":{\"matchLabels\":$2}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.${sel}\\.matchLabels$3"
    }
    np_label "null label" '{"app":null}' ' has a label that is not text, got null'
    np_label "null label after a valid one" '{"app":"marker-label","tier":null}' ' has a label that is not text, got null'
    np_label "null label before a valid one" '{"app":null,"tier":"marker-label"}' ' has a label that is not text, got null'
    np_label "merge key {}" '{"<<":{}}' ' has a label that is not text, got map'
    np_label "merge key []" '{"<<":[]}' ' has a label that is not text, got slice'
    np_label "merge key [{}]" '{"<<":[{}]}' ' has a label that is not text, got slice'
    np_label "merge key next to a valid label" '{"<<":{"marker-label":"x"},"app":"x"}' ' has a label that is not text, got map'
    np_label "label that is a number" '{"marker-label":1}' ' has a label that is not text, got float64'
    np_label "label that is true" '{"app":true}' ' has a label that is not text, got bool'
    np_label "matchLabels that is a list" '["marker-label"]' ' must be a map, got slice'
    np_label "matchLabels that is text" '"marker-label"' ' must be a map, got string'
    np_expr() { # np_expr <name> <JSON of the expression> <regex after matchExpressions[0]>
      np_refused "$1 in ${sel}" "${dir}" "[{\"${peer}\":[{\"${sel}\":{\"matchExpressions\":[$2]}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.${sel}\\.matchExpressions\\[0\\]$3"
    }
    np_expr "value for values" '{"key":"tier","operator":"Exists","value":["marker-label"]}' ' has the unknown key "value"'
    np_expr "null value" '{"key":"tier","operator":"NotIn","values":["marker-label",null]}' '\.values\[1\] is null'
    np_expr "null expression" 'null' ' is null or empty'
    np_expr "expression without operator" '{"key":"marker-label"}' ' has no operator'
  done
  np_refused "null label in the second peer" "${dir}" "[{\"${peer}\":[${P},{\"podSelector\":{\"matchLabels\":{\"app\":null}}}]}]" "\\[0\\]\\.${peer}\\[1\\]\\.podSelector\\.matchLabels has a label that is not text, got null"
  # Second rule, second peer, two selectors, matchExpressions and ports: the
  # label is checked wherever it is.
  np_refused "null label in a full second rule" "${dir}" "[{\"ports\":[{\"port\":9090}]},{\"${peer}\":[${P},{\"podSelector\":{\"matchLabels\":{\"app\":\"x\"}},\"namespaceSelector\":{\"matchLabels\":{\"team\":null},\"matchExpressions\":[{\"key\":\"tier\",\"operator\":\"Exists\"}]}}],\"ports\":[{\"port\":9090}]}]" "\\[1\\]\\.${peer}\\[1\\]\\.namespaceSelector\\.matchLabels has a label that is not text, got null"
  expect_fail "networkPolicy.${dir}: number label from --set" aegis-agent \
    "networkPolicy\\.${dir}\\[0\\]\\.${peer}\\[0\\]\\.podSelector\\.matchLabels has a label that is not text, got int64" '' \
    --set "networkPolicy.${dir}[0].${peer}[0].podSelector.matchLabels.app=1"
  expect_fail "networkPolicy.${dir}: null label from --set" aegis-agent \
    "networkPolicy\\.${dir}\\[0\\]\\.${peer}\\[0\\]\\.podSelector\\.matchLabels (has a label that is not text, got null|is null or empty)" '' \
    --set "networkPolicy.${dir}[0].${peer}[0].podSelector.matchLabels.app=null"
  expect_render "networkPolicy.${dir}: an empty text is a valid label" aegis-agent '^ +app: ""$' \
    --set-json "networkPolicy.${dir}=[{\"${peer}\":[{\"podSelector\":{\"matchLabels\":{\"app\":\"\"}}}]}]"
  np_refused "null podSelector next to a namespaceSelector" "${dir}" "[{\"${peer}\":[{\"podSelector\":null,\"namespaceSelector\":{\"matchLabels\":{\"a\":\"b\"}}}]}]" "\\[0\\]\\.${peer}\\[0\\]\\.podSelector is null or empty"
  np_refused "endport for endPort" "${dir}" '[{"ports":[{"port":1000,"endport":1010}]}]' '\[0\]\.ports\[0\] has the unknown key "endport"'

  # AC4: the list itself.
  np_refused "a list that is a number" "${dir}" '443' ' must be a list of rules, got float64'
  np_refused "a list that is text" "${dir}" '"marker-label"' ' must be a list of rules, got string'
  np_refused "a list that is a map" "${dir}" '{"ports":[{"port":443}]}' ' must be a list of rules, got map'
  np_refused "a list that is false" "${dir}" 'false' ' must be a list of rules, got bool'
  expect_render "networkPolicy.${dir}: null is no rule" aegis-agent '^kind: NetworkPolicy$' --set "networkPolicy.${dir}=null"

  # The guard does not depend on allowDNS.
  expect_fail "networkPolicy.${dir}: a null rule with allowDNS false" aegis-agent \
    "networkPolicy\\.${dir}\\[0\\] is null or empty" '' \
    --set networkPolicy.allowDNS=false --set-json "networkPolicy.${dir}=[null]"

  # D7: how to allow everything is shown only for a null or empty part, with
  # the peer key of that direction.
  expect_fail "networkPolicy.${dir}: an empty rule shows how to allow everything" aegis-agent \
    "To allow everything on purpose, use a rule with only ${peer}: \\[\\{ipBlock: \\{cidr: 0\\.0\\.0\\.0/0\\}\\}\\]" '' \
    --set-json "networkPolicy.${dir}=[{}]"
  expect_fail "networkPolicy.${dir}: a typo does not show how to allow everything" aegis-agent \
    'would drop it and not apply the rule as written' 'To allow everything' \
    --set-json "networkPolicy.${dir}=[{\"prots\":[{\"port\":443}]}]"

  # SAC4: a message shows key names (at most 32 characters), never values.
  expect_fail "networkPolicy.${dir}: the message has no CIDR and no label" aegis-agent \
    "networkPolicy\\.${dir}\\[1\\] is null or empty" '198\.51\.100|marker-label' \
    --set-json "networkPolicy.${dir}=[{\"${peer}\":[{\"ipBlock\":{\"cidr\":\"198.51.100.0/24\"}},{\"podSelector\":{\"matchLabels\":{\"a\":\"marker-label\"}}}]},null]"
  # A missing space or a misplaced value turns a CIDR or a label into a key.
  for key in 'cidr:198.51.100.0/24' 'customer:marker-label' "$(printf 'a%.0s' $(seq 1 60))"; do
    expect_fail "networkPolicy.${dir}: a key that is not a plain name is not shown (${key:0:12})" aegis-agent \
      "networkPolicy\\.${dir}\\[0\\] has an unknown key \\(accepted: ${peer}, ports\\)" '198\.51\.100|marker-label|a{33}' \
      --set-json "networkPolicy.${dir}=[{\"${key}\":1}]"
  done
done

# AC8: the IPv6 rule of the README, in a file as a client writes it.
readme_rule=$(grep -oE -- '- to: \[\{ipBlock: \{cidr: [^ ]*::/0[^ ]*\}\}\]' README.md || true)
printf 'networkPolicy:\n  egress:\n    %s\n' "${readme_rule}" >"${tmp}/readme-ipv6.yaml"
expect_render "README: the IPv6 rule renders" aegis-agent 'cidr: ::/0$' -f "${tmp}/readme-ipv6.yaml"

# SAC1 in a parent chart: template names are global in Helm, so an older copy
# of the library, without the guard, can replace aegis.networkPolicy. The
# agent calls the guard itself.
mkdir -p "${tmp}/parent/charts" "${tmp}/parent/templates"
printf 'apiVersion: v2\nname: parent\nversion: 0.0.1\n' >"${tmp}/parent/Chart.yaml"
cat >"${tmp}/parent/templates/_old.tpl" <<'EOF'
{{- define "aegis.networkPolicy" -}}
kind: NetworkPolicy
egress:
  {{- toYaml .Values.networkPolicy.egress | nindent 2 }}
{{- end }}
EOF
cp -R charts/aegis-agent "${tmp}/parent/charts/"
expect_render "parent chart: the older helper is the one in use" "${tmp}/parent" '^egress:$'
expect_fail "parent chart: a null rule is refused with an older library" "${tmp}/parent" \
  'networkPolicy\.egress\[0\] is null or empty' '' --set-json 'aegis-agent.networkPolicy.egress=[null]'
# The library of 0.8.0 has a guard, without the label check (HU320). Its names
# must not replace the ones in use, so the names change when the rules change.
# These two let everything pass. Go ignores a define with an empty body.
cat >"${tmp}/parent/templates/_old_guards.tpl" <<'EOF'
{{- define "aegis.networkPolicyGuards" -}}{{- $old := "guards" -}}{{- end }}
{{- define "aegis.networkPolicyMap" -}}{{- $old := "map" -}}{{- end }}
EOF
expect_fail "parent chart: a null label is refused with the library of 0.8.0" "${tmp}/parent" \
  'networkPolicy\.ingress\[0\]\.from\[0\]\.podSelector\.matchLabels has a label that is not text, got null' '' \
  --set-json 'aegis-agent.networkPolicy.ingress=[{"from":[{"podSelector":{"matchLabels":{"app":null}}}]}]'
expect_fail "parent chart: an empty rule is refused with the library of 0.8.0" "${tmp}/parent" \
  'networkPolicy\.egress\[0\] is null or empty' '' --set-json 'aegis-agent.networkPolicy.egress=[{}]'

# AC6: every chart that uses the library helper, read from the templates. A
# chart with networkPolicy in its values has to be in the list, except the one
# with its own template: the list cannot lose a chart in silence.
np_charts=$(grep -lE '(include|template) +"aegis\.networkPolicy"' charts/*/templates/*.yaml | cut -d/ -f2 | sort -u || true)
np_values=$(grep -lE '^networkPolicy:' charts/*/values.yaml | cut -d/ -f2 | grep -vx aegis-synthetics-browser | sort -u || true)
out=$(diff <(echo "${np_charts}") <(echo "${np_values}") || true)
if [ -z "${np_charts}" ] || [ -n "${out}" ]; then
  ko "networkPolicy: charts that use the helper" "not the same as the charts with networkPolicy in values.yaml"
else
  ok "networkPolicy: every chart with networkPolicy in values.yaml uses the helper"
fi
for chart in ${np_charts}; do
  if [ ! -e "charts/${chart}/Chart.lock" ]; then new_locks+=("charts/${chart}/Chart.lock"); fi
  helm dependency build --skip-refresh "charts/${chart}" >/dev/null
  expect_render "${chart}: the default NetworkPolicy renders" "${chart}" '^kind: NetworkPolicy$' --set networkPolicy.enabled=true
  for dir in egress ingress; do
    expect_fail "${chart}: a null ${dir} rule is refused" "${chart}" \
      "networkPolicy\\.${dir}\\[0\\] is null or empty" '' \
      --set networkPolicy.enabled=true --set "networkPolicy.${dir}[0]=null"
  done
done

echo "--- aegis-synthetics-browser: values that would open its network (HU318)"
# sb_refused <name> <regex of the error> <helm args...>
# SAC4: no message may show the marker values (198.51.100.x, marker-label).
sb_refused() {
  local name=$1 pattern=$2
  shift 2
  expect_fail "synthetics-browser: ${name}" aegis-synthetics-browser "${pattern}" \
    'YAML parse error|nil pointer|198\.51\.100|marker-label' "$@"
}
sb_ranges=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10 127.0.0.0/8)

# AC2, SAC1: the private ranges (M2, M3 in the story).
sb_refused "null privateRanges" 'networkPolicy\.privateRanges must be a list, got null' \
  --set networkPolicy.privateRanges=null
sb_refused "privateRanges[0] from --set drops the other ranges" \
  'networkPolicy\.privateRanges must have 172\.16\.0\.0/12, 192\.168\.0\.0/16, 169\.254\.0\.0/16, 100\.64\.0\.0/10, 127\.0\.0\.0/8\..*--set' \
  --set 'networkPolicy.privateRanges[0]=10.0.0.0/8'
sb_refused "a range added with --set leaves nulls" 'networkPolicy\.privateRanges\[0\] must be text, got null' \
  --set 'networkPolicy.privateRanges[6]=198.51.100.0/24'
sb_refused "privateRanges that is a map" 'networkPolicy\.privateRanges must be a list, got map' \
  --set-json 'networkPolicy.privateRanges={"a":"198.51.100.0/24"}'
sb_refused "privateRanges that is text" 'networkPolicy\.privateRanges must be a list, got string' \
  --set networkPolicy.privateRanges=198.51.100.0/24
for missing in "${sb_ranges[@]}"; do
  json=$(printf '%s\n' "${sb_ranges[@]}" 198.51.100.0/24 | grep -vxF "${missing}" | sed 's/.*/"&"/' | paste -sd, -)
  sb_refused "privateRanges without ${missing}" "networkPolicy\\.privateRanges must have ${missing//./\\.}\\. " \
    --set-json "networkPolicy.privateRanges=[${json}]"
done
json=$(printf '%s\n' "${sb_ranges[@]}" | sed 's/.*/"&"/' | paste -sd, -)
sb_refused "null after the six ranges" 'networkPolicy\.privateRanges\[6\] must be text, got null' \
  --set-json "networkPolicy.privateRanges=[${json},null]"
sb_refused "a map after the six ranges" 'networkPolicy\.privateRanges\[6\] must be text, got map' \
  --set-json "networkPolicy.privateRanges=[${json},{\"marker-label\":\"198.51.100.0/24\"}]"
expect_render "synthetics-browser: a range after the six" aegis-synthetics-browser '^ +- 198\.51\.100\.0/24$' \
  --set-json "networkPolicy.privateRanges=[${json},\"198.51.100.0/24\"]"

# AC3, SAC2: the ports (M4, M5, M6, M11).
sb_refused "null publicPorts" 'networkPolicy\.publicPorts must be a list, got null' --set networkPolicy.publicPorts=null
sb_refused "empty publicPorts" 'networkPolicy\.publicPorts must have at least one port' --set-json 'networkPolicy.publicPorts=[]'
sb_refused "publicPorts that is a number from --set" 'networkPolicy\.publicPorts must be a list, got int64' --set networkPolicy.publicPorts=443
sb_refused "publicPorts that is text" 'networkPolicy\.publicPorts must be a list, got string' --set networkPolicy.publicPorts=marker-label
sb_refused "publicPorts that is a map" 'networkPolicy\.publicPorts must be a list, got map' --set-json 'networkPolicy.publicPorts={"a":443}'
sb_refused "null port from --set" 'networkPolicy\.publicPorts\[0\] must be a number, got null' --set 'networkPolicy.publicPorts[1]=null'
sb_refused "null port after a valid one" 'networkPolicy\.publicPorts\[1\] must be a number, got null' --set-json 'networkPolicy.publicPorts=[443,null]'
sb_refused "port as text" 'networkPolicy\.publicPorts\[0\] must be a number, got string' --set-string 'networkPolicy.publicPorts[0]=443'
sb_refused "empty text as a port" 'networkPolicy\.publicPorts\[0\] must be a number, got string' --set-json 'networkPolicy.publicPorts=[""]'
sb_refused "text that adds a field" 'networkPolicy\.publicPorts\[0\] must be a number, got string' --set-json 'networkPolicy.publicPorts=["80, endPort: 65535, marker-label: 1"]'
sb_refused "port that is a map" 'networkPolicy\.publicPorts\[0\] must be a number, got map' --set-json 'networkPolicy.publicPorts=[{"marker-label":443}]'
sb_refused "port that is true" 'networkPolicy\.publicPorts\[0\] must be a number, got bool' --set-json 'networkPolicy.publicPorts=[true]'
expect_render_without "synthetics-browser: one port from --set" aegis-synthetics-browser \
  '\{protocol: TCP, port: 443\}$' 'port: 80\}' --set 'networkPolicy.publicPorts[0]=443'

# AC4: who may call the runner (M7).
sb_refused "null aiCoreSelector" 'networkPolicy\.aiCoreSelector must be a map of labels, got null' --set networkPolicy.aiCoreSelector=null
sb_refused "aiCoreSelector whose only key is null" 'networkPolicy\.aiCoreSelector must have at least one label' \
  --set 'networkPolicy.aiCoreSelector.app\.kubernetes\.io/name=null'
sb_refused "aiCoreSelector that is text" 'networkPolicy\.aiCoreSelector must be a map of labels, got string' --set networkPolicy.aiCoreSelector=marker-label
sb_refused "aiCoreSelector that is a list" 'networkPolicy\.aiCoreSelector must be a map of labels, got slice' --set-json 'networkPolicy.aiCoreSelector=["marker-label"]'
sb_refused "null label next to a valid one" 'networkPolicy\.aiCoreSelector has a label that is not text, got null' \
  --set-json 'networkPolicy.aiCoreSelector={"app":"marker-label","marker-label":null}'
# The YAML merge key: toYaml writes it without quotes, and it disappears.
for merge in '{}' '[]' '[{}]'; do
  sb_refused "merge key ${merge} in aiCoreSelector" 'networkPolicy\.aiCoreSelector has a label that is not text, got (map|slice)' \
    --set-json "networkPolicy.aiCoreSelector={\"<<\":${merge},\"app.kubernetes.io/name\":null}"
done
sb_refused "label that is a number" 'networkPolicy\.aiCoreSelector has a label that is not text, got int64' --set networkPolicy.aiCoreSelector.team=1
# Helm merges maps: a new label narrows the selector, and a null drops the default one.
expect_render "synthetics-browser: another label in aiCoreSelector" aegis-synthetics-browser '^ +team: a$' --set networkPolicy.aiCoreSelector.team=a
expect_render "synthetics-browser: the default label stays with another one" aegis-synthetics-browser \
  '^ {14}app\.kubernetes\.io/name: aegis-ai-core$' --set networkPolicy.aiCoreSelector.team=a
expect_render_without "synthetics-browser: a null drops the default label" aegis-synthetics-browser '^ +team: a$' \
  '^ {14}app\.kubernetes\.io/name: aegis-ai-core$' \
  --set networkPolicy.aiCoreSelector.team=a --set 'networkPolicy.aiCoreSelector.app\.kubernetes\.io/name=null'

# The port of the ingress rule: without it, every port; text could add fields.
sb_refused "null runner.port" 'runner\.port must be a number, got null' --set runner.port=null
sb_refused "empty runner.port" 'runner\.port must be a number, got string' --set runner.port=
sb_refused "runner.port as text" 'runner\.port must be a number, got string' --set-string runner.port=8090
sb_refused "runner.port that adds fields" 'runner\.port must be a number, got string' \
  --set-json 'runner.port="8090\n  ingress: [{}]\n  foo: marker-label"'
expect_render "synthetics-browser: another runner.port" aegis-synthetics-browser '^ +port: 9090$' --set runner.port=9090

# AC5, SAC3: booleans (M8, M9).
for path in runner.allowPrivateTargets networkPolicy.enabled; do
  re=${path/./\\.}
  bad="${re} must be true or false, got"
  null="${re} must be true or false, got null"
  if [ "${path}" = networkPolicy.enabled ]; then
    # The library guard (HU323) runs first, in aegis.labels, with its message:
    # helm template and helm install render serviceaccount.yaml before the
    # templates that call this chart's own guard. Its unit tests still reach it.
    bad="${re} must be a boolean \\(true or false\\), got"
    null="${re} is missing or null: set it to true or false"
  fi
  for value in false true no marker-label ''; do
    sb_refused "${path} as the text '${value}'" "${bad} string" --set-string "${path}=${value}"
  done
  sb_refused "${path} null" "${null}" --set "${path}=null"
  sb_refused "${path} as a number" "${bad} int64" --set "${path}=1"
  sb_refused "${path} as an empty list" "${bad} slice" --set-json "${path}=[]"
  sb_refused "${path} as a list" "${bad} slice" --set-json "${path}=[\"marker-label\"]"
  sb_refused "${path} as a map" "${bad} map" --set-json "${path}={\"a\":\"marker-label\"}"
  sb_refused "${path%%.*} null" "${path%%.*} must be a map, got null" --set "${path%%.*}=null"
  sb_refused "${path%%.*} as text" "${path%%.*} must be a map, got string" --set "${path%%.*}=marker-label"
done
expect_render_without "synthetics-browser: no private targets with false" aegis-synthetics-browser \
  '^kind: Deployment$' 'SYNTHETICS_ALLOW_PRIVATE_TARGETS' --set runner.allowPrivateTargets=false
expect_render "synthetics-browser: private targets with true" aegis-synthetics-browser \
  'name: SYNTHETICS_ALLOW_PRIVATE_TARGETS$' --set runner.allowPrivateTargets=true
# D7: the six ranges are required with private targets too.
sb_refused "private targets with a short list" 'networkPolicy\.privateRanges must have 10\.0\.0\.0/8' \
  --set runner.allowPrivateTargets=true --set-json 'networkPolicy.privateRanges=[]'

# AC6: with the policy off only the booleans are checked.
expect_render_without "synthetics-browser: no policy and null lists" aegis-synthetics-browser '^kind: Deployment$' '^kind: NetworkPolicy$' \
  --set networkPolicy.enabled=false --set networkPolicy.privateRanges=null --set networkPolicy.publicPorts=null --set networkPolicy.aiCoreSelector=null

echo "--- library: booleans are true or false (HU323)"

# The guard paths, read from the library: the range list of
# aegis.booleanGuardsV1 and each "path" given to aegis.booleanV1.
lib_helpers=charts/_library/templates/_helpers.tpl
# lib_guard_paths HELPERS
lib_guard_paths() {
  awk '
    /define "aegis\.booleanGuardsV1"/ { f = 1 }
    f && /range \$path := list/ { r = 1 }
    r { s = $0; while (match(s, /"[^"]+"/)) { print substr(s, RSTART + 1, RLENGTH - 2); s = substr(s, RSTART + RLENGTH) } }
    r && /-}}/ { r = 0; f = 0 }
    { s = $0; while (match(s, /"path" "[^"]+"/)) { print substr(s, RSTART + 8, RLENGTH - 9); s = substr(s, RSTART + RLENGTH) } }
  ' "$(dirname "$1")"/*.tpl | sort -u
}
# lib_read_paths HELPERS: every .Values path read anywhere in the templates of
# the library (every .tpl next to HELPERS), outside comments: in a condition,
# through a variable, over two lines or written as it is. A boolean written
# into the manifest as it is, like readOnlyRootFilesystem, is the worst kind.
lib_strip_comments() {
  perl -0777 -pe 's/\{\{-?\s*\/\*.*?\*\/\s*-?\}\}//gs' "$(dirname "$1")"/*.tpl
}
lib_read_paths() {
  lib_strip_comments "$1" | grep -oE '\.Values(\.[A-Za-z0-9_]+)+' | sed 's/^\.Values\.//' | sort -u || true
}
# lib_whole_values HELPERS: prints ".Values" when .Values is read whole (index,
# dig, a variable), which this check cannot follow. The one form allowed hands
# it to aegis.booleanV1: (dict "values" .Values "path" ...).
lib_whole_values() {
  if lib_strip_comments "$1" | sed -E 's/"values" \$?\.Values "path"//g' | grep -qE '\.Values([^.A-Za-z0-9_]|$)'; then
    echo ".Values"
  fi
}
# Values that the library reads but that are not booleans: text, numbers,
# lists and maps. A map here (podSecurityContext) has its own checks.
LIB_NON_BOOLEANS='
nameOverride
fullnameOverride
component
gitSha
extraAnnotations
image.repository
image.tag
image.pullPolicy
resources.requests.cpu
resources.requests.memory
resources.limits.cpu
resources.limits.memory
health.type
health.liveness.path
health.liveness.port
health.liveness.initialDelay
health.liveness.period
health.liveness.timeout
health.liveness.failureThreshold
health.readiness.path
health.readiness.port
health.readiness.initialDelay
health.readiness.period
health.readiness.timeout
health.readiness.failureThreshold
serviceAccount.name
serviceAccount.annotations
podSecurityContext
containerSecurityContext.addCapabilities
networkPolicy
networkPolicy.ingress
networkPolicy.egress
metrics.port
metrics.path
'
# lib_unguarded HELPERS: the paths read that are neither in the guard nor in
# LIB_NON_BOOLEANS, and .Values when it is read whole.
lib_unguarded() {
  local guard read path
  guard=$(lib_guard_paths "$1")
  read=$(lib_read_paths "$1")
  for path in ${read}; do
    in_list "${path}" "${guard}" || in_list "${path}" "${LIB_NON_BOOLEANS}" || echo "${path}"
  done
  lib_whole_values "$1"
}

# AC5: fixtures, a copy of the library with a new value read in one of the
# ways a template can read it. Each must be found.
# lib_fixture <name> <file name> <template text>: prints what lib_unguarded finds.
lib_fixture() {
  rm -rf "${tmp}/lib-$1"
  cp -R "$(dirname "${lib_helpers}")" "${tmp}/lib-$1"
  printf '%s\n' "$3" >>"${tmp}/lib-$1/$2"
  lib_unguarded "${tmp}/lib-$1/_helpers.tpl"
}
lib_expect() {
  if [ "$2" = "$3" ]; then ok "library: a new value $1 is found"; else ko "library: a new value $1 is found" "listed something else"; fi
}
lib_expect "read in a condition" "$(lib_fixture cond _helpers.tpl '{{- define "aegis.n" -}}{{- if .Values.nt.enabled }}x{{ end }}{{- end }}')" nt.enabled
# shellcheck disable=SC2016 # the $ of the template variable is literal
lib_expect "read through a variable" "$(lib_fixture var _helpers.tpl '{{- define "aegis.n" -}}{{- $e := .Values.nt.enabled }}{{ if $e }}x{{ end }}{{- end }}')" nt.enabled
lib_expect "read in an action of two lines" "$(lib_fixture lines _helpers.tpl $'{{- define "aegis.n" -}}{{- if and\n  .Values.nt.enabled }}x{{ end }}{{- end }}')" nt.enabled
lib_expect "written into the manifest as it is" "$(lib_fixture print _helpers.tpl '{{- define "aegis.n" -}}flag: {{ .Values.nt.enabled }}{{- end }}')" nt.enabled
lib_expect "read in another file of the library" "$(lib_fixture file _other.tpl '{{- define "aegis.n" -}}{{- if .Values.nt.enabled }}x{{ end }}{{- end }}')" nt.enabled
lib_expect "read with index on the whole .Values" "$(lib_fixture index _helpers.tpl '{{- define "aegis.n" -}}{{- if index .Values "nt" "enabled" }}x{{ end }}{{- end }}')" ".Values"
lib_expect "named only in a comment" "$(lib_fixture comment _helpers.tpl '{{/* .Values.nt.enabled and .Values */}}')" ""
out=$(lib_unguarded "${lib_helpers}")
if [ -z "${out}" ]; then
  ok "library: every value that the library reads is in the guard or in LIB_NON_BOOLEANS"
else
  ko "library: every value that the library reads is in the guard or in LIB_NON_BOOLEANS" "add it to aegis.booleanGuardsV1, or to LIB_NON_BOOLEANS here if it is not a boolean; read .Values by path, never whole"
fi
lib_guard=$(lib_guard_paths "${lib_helpers}")
lib_read=$(lib_read_paths "${lib_helpers}")
for path in ${LIB_NON_BOOLEANS}; do
  if in_list "${path}" "${lib_guard}"; then
    ko "library: ${path} is in LIB_NON_BOOLEANS but the guard checks it" "keep it only in the guard"
  fi
  if ! in_list "${path}" "${lib_read}"; then
    ko "library: ${path} is in LIB_NON_BOOLEANS but the library does not read it" "remove it from LIB_NON_BOOLEANS"
  fi
done
# The guard list itself: a value moved to LIB_NON_BOOLEANS by mistake would pass the check above.
want=$'containerSecurityContext.readOnlyRootFilesystem\nmetrics.enabled\nnetworkPolicy.allowDNS\nnetworkPolicy.enabled\nserviceAccount.create'
out=${lib_guard}
if [ "${out}" = "${want}" ]; then
  ok "library: the guard checks the five booleans"
else
  ko "library: the guard checks the five booleans" "the guard list is not the expected one"
fi

# AC2, AC3, SAC2: every chart that calls aegis.labels, and every boolean whose
# parent map is in its values.yaml. networkPolicy only where the library policy is used.
lib_charts=$(grep -lE 'include +"aegis\.labels"' charts/*/templates/*.yaml | cut -d/ -f2 | grep -vx aegis-agent | sort -u || true)
if [ -z "${lib_charts}" ]; then
  ko "library: charts that call aegis.labels" "none found"
fi
for chart in ${lib_charts}; do
  if [ ! -e "charts/${chart}/Chart.lock" ]; then new_locks+=("charts/${chart}/Chart.lock"); fi
  helm dependency build --skip-refresh "charts/${chart}" >/dev/null
  checked=0
  for path in containerSecurityContext.readOnlyRootFilesystem networkPolicy.enabled serviceAccount.create metrics.enabled networkPolicy.allowDNS; do
    parent=${path%%.*}
    grep -q "^${parent}:" "charts/${chart}/values.yaml" || continue
    # A chart with its own NetworkPolicy template has its own guard (HU318).
    if [ "${parent}" = networkPolicy ] && ! in_list "${chart}" "${np_charts}"; then continue; fi
    re=${path//./\\.}
    checked=$((checked + 1))
    expect_fail "${chart}: --set-string ${path}=false is refused" "${chart}" \
      "${re} must be a boolean \\(true or false\\), got string\\. " '' \
      --set-string "${path}=false"
    expect_fail "${chart}: --set ${path}=null is refused" "${chart}" \
      "${re} is missing or null: set it to true or false" '' \
      --set "${path}=null"
  done
  if [ "${checked}" -eq 0 ]; then
    expect_render "${chart}: renders without any of the maps" "${chart}" '^kind: '
  fi
done

# AC3: a value left blank in a values file, as an operator writes it.
printf 'networkPolicy:\n  enabled:\n' >"${tmp}/np-blank.yaml"
expect_fail "ingestor: networkPolicy.enabled left blank is refused" aegis-ingestor \
  'networkPolicy\.enabled is missing or null: set it to true or false' '' -f "${tmp}/np-blank.yaml"
printf 'containerSecurityContext:\n  readOnlyRootFilesystem:\n' >"${tmp}/rofs-blank.yaml"
expect_fail "ingestor: readOnlyRootFilesystem left blank is refused" aegis-ingestor \
  'containerSecurityContext\.readOnlyRootFilesystem is missing or null: set it to true or false' '' -f "${tmp}/rofs-blank.yaml"
# The key deleted: what --reuse-values from an older chart can do.
printf 'serviceAccount:\n  create: null\n' >"${tmp}/sa-null.yaml"
expect_fail "ingestor: serviceAccount.create null in a file is refused" aegis-ingestor \
  'serviceAccount\.create is missing or null: set it to true or false' '' -f "${tmp}/sa-null.yaml"

# SAC1: a new line in readOnlyRootFilesystem adds no field to the securityContext.
printf 'containerSecurityContext:\n  readOnlyRootFilesystem: "true\\n  privileged: true"\n' >"${tmp}/rofs-inject.yaml"
expect_fail "ingestor: readOnlyRootFilesystem with a new line is refused" aegis-ingestor \
  'containerSecurityContext\.readOnlyRootFilesystem must be a boolean \(true or false\), got string\. ' 'privileged' \
  -f "${tmp}/rofs-inject.yaml"

# AC2: numbers from --set (int64), lists and maps.
expect_fail "ingestor: metrics.enabled=1 from --set is refused" aegis-ingestor \
  'metrics\.enabled must be a boolean \(true or false\), got int64\. ' '' --set metrics.enabled=1
# metrics: the chart templates read serviceAccount and networkPolicy before any
# helper, and stop at a Go template error on a parent that is not a map.
expect_fail "ingestor: a parent that is not a map is refused" aegis-ingestor \
  'metrics must be a map, got bool\. ' '' --set metrics=false

# SAC3: no message shows the value.
for path in containerSecurityContext.readOnlyRootFilesystem networkPolicy.enabled serviceAccount.create metrics.enabled networkPolicy.allowDNS; do
  expect_fail "ingestor: the message for ${path} does not show the value" aegis-ingestor \
    'must be a boolean' 'marker-bool-323' --set-string "${path}=marker-bool-323"
done
expect_fail "ingestor: the message for a parent does not show the value" aegis-ingestor \
  'metrics must be a map, got string\. ' 'marker-bool-323' --set-string metrics=marker-bool-323

# D2: in a parent chart, an older copy of the library can replace
# aegis.labels, without the guard. aegis.containerSecurityContext and
# aegis.networkPolicy call the guard themselves, for text; nulls are below.
# Go ignores a define with an empty body.
mkdir -p "${tmp}/parent-labels/charts" "${tmp}/parent-labels/templates"
printf 'apiVersion: v2\nname: parent-labels\nversion: 0.0.1\n' >"${tmp}/parent-labels/Chart.yaml"
cat >"${tmp}/parent-labels/templates/_old.tpl" <<'EOF'
{{- define "aegis.labels" -}}
app.kubernetes.io/name: old-library
{{- end }}
EOF
cp -R charts/aegis-ingestor "${tmp}/parent-labels/charts/"
expect_render "parent chart: the older aegis.labels is the one in use" "${tmp}/parent-labels" \
  'app\.kubernetes\.io/name: old-library'
expect_fail "parent chart: readOnlyRootFilesystem as text is refused with an older aegis.labels" "${tmp}/parent-labels" \
  'containerSecurityContext\.readOnlyRootFilesystem must be a boolean' '' \
  --set-string aegis-ingestor.containerSecurityContext.readOnlyRootFilesystem=false
expect_fail "parent chart: allowDNS as text is refused with an older aegis.labels" "${tmp}/parent-labels" \
  'networkPolicy\.allowDNS must be a boolean' '' \
  --set-string aegis-ingestor.networkPolicy.allowDNS=false
expect_fail "parent chart: networkPolicy.enabled as text is refused with an older aegis.labels" "${tmp}/parent-labels" \
  'networkPolicy\.enabled must be a boolean' '' \
  --set-string aegis-ingestor.networkPolicy.enabled=false
# HU323 left these three as residual risks: with an older aegis.labels, the
# chart templates skip the resource before any library helper runs. The
# chart's own call to aegis.booleanGuardsV2 (HU324) refuses them.
expect_fail "parent chart: metrics.enabled as text is refused with an older aegis.labels" "${tmp}/parent-labels" \
  'metrics\.enabled must be a boolean \(true or false\), got string\. ' '' \
  --set-string aegis-ingestor.metrics.enabled=false
expect_fail "parent chart: a null networkPolicy.enabled is refused with an older aegis.labels" "${tmp}/parent-labels" \
  'networkPolicy\.enabled is missing or null: set it to true or false' '' \
  --set aegis-ingestor.networkPolicy.enabled=null
expect_fail "parent chart: a null serviceAccount.create is refused with an older aegis.labels" "${tmp}/parent-labels" \
  'serviceAccount\.create is missing or null: set it to true or false' '' \
  --set aegis-ingestor.serviceAccount.create=null

# AC4: true and false are accepted.
for path in containerSecurityContext.readOnlyRootFilesystem networkPolicy.enabled serviceAccount.create metrics.enabled networkPolicy.allowDNS; do
  for v in true false; do
    expect_render "ingestor: --set ${path}=${v} renders" aegis-ingestor '^kind: Deployment$' --set "${path}=${v}"
  done
done

echo "--- charts: every boolean of values.yaml is true or false (HU324)"

# The booleans of a values.yaml, read by Helm itself, so the list is the one
# the templates see (YAML 1.1: yes and on are booleans for Helm, text for
# yq 4). The file becomes the values of a probe chart, which prints one
# comment line per boolean. In a list of maps, the path says key[] and stands
# for every item (cronJobs.jobs[].enabled). A boolean that is itself a list
# item, in the maps of a list inside a list, or under a key with a dot, has
# no path for the guard: refused. Text that only looks like a boolean is not.
mkdir -p "${tmp}/probe/templates"
printf 'apiVersion: v2\nname: probe\nversion: 0.0.1\n' >"${tmp}/probe/Chart.yaml"
cat >"${tmp}/probe/templates/list.yaml" <<'EOF'
{{- define "probe.walk" -}}
{{- $prefix := .prefix -}}
{{- $bad := .bad -}}
{{- range $k, $v := .node -}}
{{- $path := ternary $k (printf "%s.%s" $prefix $k) (eq $prefix "") -}}
{{- $why := $bad -}}
{{- if and (not $why) (contains "." $k) }}{{ $why = "key with a dot" }}{{ end -}}
{{- if kindIs "bool" $v -}}
{{- if $why }}{{ fail (printf "%s: %s: no path for the guard" $path $why) }}{{ end }}
# bool: {{ $path }}
{{- else if kindIs "map" $v -}}
{{- include "probe.walk" (dict "node" $v "prefix" $path "bad" $why) -}}
{{- else if kindIs "slice" $v -}}
{{- include "probe.list" (dict "node" $v "path" $path "bad" $why "depth" 1) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- define "probe.list" -}}
{{- $path := .path -}}
{{- $bad := .bad -}}
{{- $depth := .depth -}}
{{- range $item := .node -}}
{{- if kindIs "bool" $item -}}
{{- fail (printf "%s: boolean as a list item: no path for the guard" $path) -}}
{{- else if kindIs "map" $item -}}
{{- $why := $bad -}}
{{- if and (not $why) (gt $depth 1) }}{{ $why = "list inside a list" }}{{ end -}}
{{- include "probe.walk" (dict "node" $item "prefix" (printf "%s[]" $path) "bad" $why) -}}
{{- else if kindIs "slice" $item -}}
{{- include "probe.list" (dict "node" $item "path" $path "bad" $bad "depth" (add1 $depth)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- include "probe.walk" (dict "node" .Values "prefix" "" "bad" "") }}
EOF
# probe_bools <values file>: its boolean paths, sorted, one per line.
probe_bools() {
  local listed
  cp "$1" "${tmp}/probe/values.yaml"
  listed=$(helm template p "${tmp}/probe" 2>&1) || {
    printf '%s\n' "${listed}"
    return 1
  }
  sed -n 's/^# bool: //p' <<<"${listed}" | LC_ALL=C sort -u
}

# probe_lists <name> <values text> <the paths it must list> / probe_rejects <name> <values text> <regex>
probe_lists() {
  printf '%s' "$2" >"${tmp}/probe-case.yaml"
  if ! out=$(probe_bools "${tmp}/probe-case.yaml"); then
    ko "$1" "failed, expected the list"
  elif [ "${out}" != "$3" ]; then
    ko "$1" "listed something else"
  else
    ok "$1"
  fi
}
probe_rejects() {
  printf '%s' "$2" >"${tmp}/probe-case.yaml"
  if out=$(probe_bools "${tmp}/probe-case.yaml"); then
    ko "$1" "accepted, expected a failure"
  elif ! grep -Eq -- "$3" <<<"${out}"; then
    ko "$1" "error does not match /$3/"
  else
    ok "$1"
  fi
}
probe_lists "probe: nested maps, sorted" \
  $'b:\n  z: true\n  a:\n    en: false\na: true\n' \
  $'a\nb.a.en\nb.z'
# The same YAML 1.1 turns a key named on into "true": the path is the one
# Helm sees, and the one --set must use.
probe_lists "probe: a key named on is the key true for Helm" \
  $'a:\n  on: true\n' \
  'a.true'
probe_lists "probe: yes, no, on and off are booleans for Helm" \
  $'a:\n  b: yes\n  c: Off\n' \
  $'a.b\na.c'
probe_lists "probe: quoted, empty, null and text values are not booleans" \
  $'a:\n  t: "true"\n  e:\n  n: null\n  s: x\n  l: ["true"]\n  m: {}\nb: false\n' \
  'b'
probe_lists "probe: a boolean in the maps of a list is listed once" \
  $'a:\n  items:\n    - name: x\n      en: true\n    - en: false\n' \
  'a.items[].en'
probe_rejects "probe: a boolean as a list item" \
  $'a:\n  flags:\n    - x\n    - true\n' \
  'a\.flags: boolean as a list item'
probe_rejects "probe: a boolean in a list inside a list" \
  $'a:\n  m:\n    - [x, false]\n' \
  'a\.m: boolean as a list item'
probe_rejects "probe: a boolean in the maps of a list inside a list" \
  $'a:\n  m:\n    - - en: true\n' \
  'a\.m\[\]\.en: list inside a list'
probe_lists "probe: text with true in a list is not a boolean" \
  $'args:\n  - "--feature-gates=A:true,B:false"\n  - [x, "false"]\nb: true\n' \
  'b'
probe_rejects "probe: a boolean under a key with a dot" \
  $'a:\n  "x.y":\n    en: true\n' \
  'a\.x\.y\.en: key with a dot'

# guard_paths <chart dir>: the paths of the chart's one call to
# aegis.booleanGuardsV2, sorted. Exit 2 when there is no call or more than one,
# and 3 when anything but the HU324 comment, or the own guard of the
# aegis-synthetics-browser (HU318), comes before it in its file: an if around
# the call on a value that is not in the list would pass every other check.
# The line of the call has to start with it, so the if cannot open there.
guard_paths() {
  local files count
  files=$(grep -l 'include "aegis\.booleanGuardsV2"' "$1"/templates/*.yaml 2>/dev/null || true)
  # shellcheck disable=SC2086 # one path per word: chart file names have no spaces
  count=$(cat /dev/null ${files} | grep -c 'include "aegis\.booleanGuardsV2"' || true)
  if [ "${count}" != 1 ]; then return 2; fi
  # shellcheck disable=SC2086 # one path per word, as above
  if ! awk '
    /^\{\{- include "aegis\.booleanGuardsV2" \(dict "values" \.Values "paths" \(list$/ { exit 0 }
    /^\{\{- \/\* HU324: .* \*\/ -\}\}$/ { next }
    /^\{\{- include "aegis-synthetics-browser\.guards" \. \}\}$/ { next }
    { exit 1 }
  ' ${files}; then return 3; fi
  # shellcheck disable=SC2086 # one path per word, as above
  awk '
    /include "aegis\.booleanGuardsV2"/ { on = 1 }
    on {
      s = $0
      while (match(s, /"[^"]+"/)) {
        p = substr(s, RSTART + 1, RLENGTH - 2)
        s = substr(s, RSTART + RLENGTH)
        if (p != "aegis.booleanGuardsV2" && p != "values" && p != "paths") print p
      }
    }
    on && /\)\)/ { exit }
  ' ${files} | LC_ALL=C sort
}

# guard_list_matches <chart dir>: 0 when the call lists exactly the booleans
# of values.yaml; 1 when they differ (the difference is in out); 2 without one
# call; 3 when something comes before the call.
guard_list_matches() {
  local have want rc=0
  have=$(guard_paths "$1") || rc=$?
  if [ "${rc}" != 0 ]; then return "${rc}"; fi
  want=$(probe_bools "$1/values.yaml") || {
    out=${want}
    return 1
  }
  out=$(diff <(printf '%s\n' "${have}") <(printf '%s\n' "${want}")) && return 0
  return 1
}

# An older library, as in the aegis-agent 0.9.0 (AC6): the library of this
# branch with every guard call taken out and the guard defines renamed, plus a
# marker label to prove it is the copy in use. In a parent chart its helpers
# replace those of every subchart, aegis.labels among them.
sed -E \
  -e '/include "aegis\.boolean(GuardsV1|V1|GuardsV2|AtV2)"/d' \
  -e 's/define "aegis\.boolean(GuardsV1|V1|GuardsV2|AtV2)"/define "old.unused\1"/' \
  charts/_library/templates/_helpers.tpl |
  awk '{ print } /define "aegis\.labels"/ { print "old-library: \"true\"" }' >"${tmp}/old-library.tpl"
if grep -Eq '(include|define) "aegis\.boolean' "${tmp}/old-library.tpl"; then
  ko "older library: the copy has no guard left" "it still names a guard"
else
  ok "older library: the copy has no guard left"
fi

# wrap <chart dir> <name>: a parent chart, ${tmp}/wrap/<name>, with the older
# library and the chart as its only subchart.
wrap() {
  local dir="${tmp}/wrap/$2"
  rm -rf "${dir}"
  mkdir -p "${dir}/charts" "${dir}/templates"
  printf 'apiVersion: v2\nname: wrap\nversion: 0.0.1\n' >"${dir}/Chart.yaml"
  cp "${tmp}/old-library.tpl" "${dir}/templates/_old.tpl"
  cp -R "$1" "${dir}/charts/"
}

# refuses <parent chart> <subchart name> <path>: text and null in the path
# stop the render with the guard message, and the text is not in it. In the
# parent chart with the older library, the library guard of aegis.labels
# (HU323), which has the same words, cannot answer first: only the chart's
# own call can. The null case proves the call is outside any if. In a path
# with key[], --set goes to the first item (and replaces the list). The
# aegis-synthetics-browser guard (HU318) has its own words.
refuses() {
  local parent=$1 sub=$2 path=${3//\[\]/[0]} re
  re=${path//./\\.}
  re=${re//\[/\\[}
  re=${re//\]/\\]}
  path="${sub}.${path}"
  if render "${parent}" --set-string "${path}=marker-bool-324"; then
    out="text: render passed"
    return 1
  fi
  if ! grep -Eq "${re} must be (a boolean \\(true or false\\)|true or false), got string\\. " <<<"${out}" ||
    grep -q marker-bool-324 <<<"${out}"; then
    out="text: ${out}"
    return 1
  fi
  if render "${parent}" --set "${path}=null"; then
    out="null: render passed"
    return 1
  fi
  if ! grep -Eq "${re} (is missing or null: set it to true or false|must be true or false, got null\\. )" <<<"${out}"; then
    out="null: ${out}"
    return 1
  fi
}

# AC2, AC3, AC5, SAC2, SAC3: every chart with the library as a dependency, but
# the agent, which has its own guard for every boolean it reads (HU313, HU316).
v2_charts=$(grep -lE '^ *- name: aegis-library$' charts/*/Chart.yaml | cut -d/ -f2 | grep -vx aegis-agent | sort || true)
# Every chart directory is one of them, or one of the known others: a chart
# whose Chart.yaml writes the dependency another way is not left out quietly.
unclassified=""
for dir in charts/*/; do
  name=$(basename "${dir}")
  case ${name} in _library | aegis-agent | aegis-falco) continue ;; esac
  in_list "${name}" "${v2_charts}" || unclassified="${unclassified} ${name}"
done
if [ -z "${unclassified}" ] && in_list aegis-kong "${v2_charts}"; then
  ok "charts: every chart but the agent and falco has the library and is checked"
else
  out=""
  ko "charts: every chart but the agent and falco has the library and is checked" "left out:${unclassified:- aegis-kong}"
fi
total=0
for chart in ${v2_charts}; do
  if [ ! -e "charts/${chart}/Chart.lock" ]; then new_locks+=("charts/${chart}/Chart.lock"); fi
  helm dependency build --skip-refresh "charts/${chart}" >/dev/null
  rc=0
  guard_list_matches "charts/${chart}" || rc=$?
  case ${rc} in
  0) ok "${chart}: the aegis.booleanGuardsV2 call lists every boolean of values.yaml" ;;
  2)
    out=""
    ko "${chart}: one call to aegis.booleanGuardsV2" "found none, or more than one"
    continue
    ;;
  3)
    out=""
    ko "${chart}: the aegis.booleanGuardsV2 call is the first thing in its file" "something comes before it"
    ;;
  *) ko "${chart}: the aegis.booleanGuardsV2 call lists every boolean of values.yaml" "differs (< call, > values.yaml)" ;;
  esac
  refused=0
  bad=0
  wrap "charts/${chart}" "${chart}"
  expect_render "${chart}: the older library is the one in use around it" "${tmp}/wrap/${chart}" \
    '^ +old-library: "true"$'
  for path in $(probe_bools "charts/${chart}/values.yaml"); do
    total=$((total + 1))
    if refuses "${tmp}/wrap/${chart}" "${chart}" "${path}"; then
      refused=$((refused + 1))
    else
      bad=$((bad + 1))
      ko "${chart}: ${path} refuses text and null" "see below"
    fi
  done
  if [ "${bad}" -eq 0 ]; then ok "${chart}: ${refused} booleans refuse text and null"; fi
done
echo "      ${total} booleans checked"

# AC5: the forms that must break the CI.
mkdir -p "${tmp}/v2"
cp -R charts/aegis-redis "${tmp}/v2/new-bool"
printf 'zzNew:\n  enabled: true\n' >>"${tmp}/v2/new-bool/values.yaml"
rc=0
guard_list_matches "${tmp}/v2/new-bool" || rc=$?
if [ "${rc}" = 1 ] && grep -q '> zzNew\.enabled' <<<"${out}"; then
  ok "CI: a new boolean in values.yaml without a guard is caught"
else
  ko "CI: a new boolean in values.yaml without a guard is caught" "exit ${rc}"
fi
cp -R charts/aegis-redis "${tmp}/v2/stale"
awk '{ print } /include "aegis\.booleanGuardsV2"/ { print "  \"zz.stale\"" }' \
  charts/aegis-redis/templates/statefulset.yaml >"${tmp}/v2/stale/templates/statefulset.yaml"
rc=0
guard_list_matches "${tmp}/v2/stale" || rc=$?
if [ "${rc}" = 1 ] && grep -q '< zz\.stale' <<<"${out}"; then
  ok "CI: a guard path that is not in values.yaml is caught"
else
  ko "CI: a guard path that is not in values.yaml is caught" "exit ${rc}"
fi
cp -R charts/aegis-redis "${tmp}/v2/no-call"
grep -v 'aegis\.booleanGuardsV2' charts/aegis-redis/templates/statefulset.yaml >"${tmp}/v2/no-call/templates/statefulset.yaml" || true
rc=0
guard_list_matches "${tmp}/v2/no-call" || rc=$?
if [ "${rc}" = 2 ]; then
  ok "CI: a chart without the call is caught"
else
  ko "CI: a chart without the call is caught" "exit ${rc}"
fi
# The call moved inside an if on a library boolean that is on by default:
# text still fails, a null in that value skips the call, and refuses catches
# it, because the older library around the chart has no guard to answer.
cp -R charts/aegis-redis "${tmp}/v2/in-if"
awk '
  /include "aegis\.booleanGuardsV2"/ { print "{{- if .Values.networkPolicy.enabled }}"; on = 1 }
  { print }
  on && /\)\)/ { print "{{- end }}"; on = 0 }
' charts/aegis-redis/templates/statefulset.yaml >"${tmp}/v2/in-if/templates/statefulset.yaml"
wrap "${tmp}/v2/in-if" in-if
if ! grep -q 'if .Values.networkPolicy.enabled' "${tmp}/v2/in-if/templates/statefulset.yaml"; then
  ko "CI: a call inside an if is caught" "the fixture has no call to move"
elif refuses "${tmp}/wrap/in-if" aegis-redis networkPolicy.enabled; then
  ko "CI: a call inside an if is caught" "text and null were refused"
else
  ok "CI: a call inside an if is caught"
fi

# An if on a value that is not in the list (text): the null cases still fail,
# so only the check of what comes before the call catches it.
cp -R charts/aegis-redis "${tmp}/v2/text-if"
awk '
  /include "aegis\.booleanGuardsV2"/ { print "{{- if .Values.image.repository }}"; on = 1 }
  { print }
  on && /\)\)/ { print "{{- end }}"; on = 0 }
' charts/aegis-redis/templates/statefulset.yaml >"${tmp}/v2/text-if/templates/statefulset.yaml"
rc=0
guard_list_matches "${tmp}/v2/text-if" || rc=$?
if [ "${rc}" = 3 ]; then
  ok "CI: a call inside an if on text is caught"
else
  ko "CI: a call inside an if on text is caught" "exit ${rc}"
fi

# The same if, opened on the line of the call: nothing comes before that line,
# so the line itself has to start with the call.
cp -R charts/aegis-redis "${tmp}/v2/text-if-same-line"
awk '
  /include "aegis\.booleanGuardsV2"/ { sub(/^/, "{{- if .Values.image.repository }}"); on = 1 }
  on && /\)\)/ { sub(/$/, "{{- end }}"); on = 0 }
  { print }
' charts/aegis-redis/templates/statefulset.yaml >"${tmp}/v2/text-if-same-line/templates/statefulset.yaml"
rc=0
guard_list_matches "${tmp}/v2/text-if-same-line" || rc=$?
if [ "${rc}" = 3 ]; then
  ok "CI: an if opened on the line of the call is caught"
else
  ko "CI: an if opened on the line of the call is caught" "exit ${rc}"
fi

# AC2, SAC1: the values that go into the manifest as they are, by file, and
# the other kinds, in one chart of each group.
printf 'plugins:\n  corsApi:\n    credentials: "true\\n    origins: [\\"*\\"]"\n' >"${tmp}/cors-inject.yaml"
expect_fail "kong: corsApi.credentials with a new line is refused" aegis-kong \
  'plugins\.corsApi\.credentials must be a boolean \(true or false\), got string\. ' 'origins' \
  -f "${tmp}/cors-inject.yaml"
printf 'kafka:\n  config:\n    autoCreateTopicsEnable: "false\\n    delete.topic.enable: true"\n' >"${tmp}/kafka-inject.yaml"
expect_fail "kafka: autoCreateTopicsEnable with a new line is refused" aegis-kafka \
  'kafka\.config\.autoCreateTopicsEnable must be a boolean \(true or false\), got string\. ' 'delete\.topic' \
  -f "${tmp}/kafka-inject.yaml"
expect_fail "kong: jwtAuth.enabled=0 from --set (int64) is refused" aegis-kong \
  'plugins\.jwtAuth\.enabled must be a boolean \(true or false\), got int64\. ' '' --set plugins.jwtAuth.enabled=0
expect_fail "kong: a list in jwtAuth.enabled is refused" aegis-kong \
  'plugins\.jwtAuth\.enabled must be a boolean \(true or false\), got slice\. ' 'marker-bool-324' \
  --set-json 'plugins.jwtAuth.enabled=["marker-bool-324"]'
expect_fail "kong: a map in routes.ingestor.tls.enabled is refused" aegis-kong \
  'routes\.ingestor\.tls\.enabled must be a boolean \(true or false\), got map\. ' 'marker-bool-324' \
  --set-json 'routes.ingestor.tls.enabled={"k":"marker-bool-324"}'
expect_fail "kong: a level that is not a map is refused by name" aegis-kong \
  'routes\.ingestor must be a map, got string\. It holds routes\.ingestor\.' 'marker-bool-324' \
  --set-string routes.ingestor=marker-bool-324
expect_fail "kong: a null level is refused by name" aegis-kong \
  'routes\.ingestor is missing or null\. It holds routes\.ingestor\.enabled \(true or false\)\. ' '' \
  --set routes.ingestor=null
printf 'ingress:\n  enabled: 0\n' >"${tmp}/ingress-zero.yaml"
expect_fail "query-api: 0 in a values file (float64) is refused" aegis-query-api \
  'ingress\.enabled must be a boolean \(true or false\), got float64\. ' '' -f "${tmp}/ingress-zero.yaml"
printf 'ingress:\n  enabled:\n' >"${tmp}/ingress-blank.yaml"
expect_fail "query-api: ingress.enabled left blank is refused" aegis-query-api \
  'ingress\.enabled is missing or null: set it to true or false' '' -f "${tmp}/ingress-blank.yaml"
expect_fail "kong: the message for a null explains the upgrade that keeps the release values" aegis-kong \
  'helm upgrade <release> <chart> -n <namespace> --reset-then-reuse-values --set plugins\.jwtAuth\.enabled=<true or false> \(Helm 3\.14\+; in a parent chart, the subchart name or alias goes in front of the path\)\.' '' \
  --set plugins.jwtAuth.enabled=null

# A boolean in the maps of a list (cronJobs.jobs[].enabled): every item.
printf 'cronJobs:\n  jobs:\n    - name: a\n      enabled: true\n    - name: b\n' >"${tmp}/job-missing.yaml"
expect_fail "portal-bff: a job without enabled is refused by its position" aegis-portal-bff \
  'cronJobs\.jobs\[1\]\.enabled is missing or null: set it to true or false\. .* -f <file>' '' \
  -f "${tmp}/job-missing.yaml"
printf 'cronJobs:\n  jobs:\n    - name: a\n      enabled: true\n    - name: b\n      enabled: "false"\n' >"${tmp}/job-text.yaml"
expect_fail "portal-bff: a job with enabled as text in a file is refused" aegis-portal-bff \
  'cronJobs\.jobs\[1\]\.enabled must be a boolean \(true or false\), got string\. ' '' \
  -f "${tmp}/job-text.yaml"
expect_fail "portal-bff: a job that is not a map is refused" aegis-portal-bff \
  'cronJobs\.jobs\[0\] must be a map, got string\. It holds cronJobs\.jobs\[\]\.enabled' 'marker-bool-324' \
  --set-json 'cronJobs.jobs=["marker-bool-324"]'
expect_fail "portal-bff: jobs that is not a list is refused" aegis-portal-bff \
  'cronJobs\.jobs must be a list, got map\. Its items hold cronJobs\.jobs\[\]\.enabled' 'marker-bool-324' \
  --set-json 'cronJobs.jobs={"k":"marker-bool-324"}'
expect_render "portal-bff: an empty list of jobs renders" aegis-portal-bff \
  '^kind: Deployment$' --set-json 'cronJobs.jobs=[]'

# AC4: true and false are accepted, and do what they say.
expect_render_without "kong: jwtAuth.enabled=false renders without the JWT plugin" aegis-kong \
  '^kind: KongPlugin$' '^plugin: jwt$' --set plugins.jwtAuth.enabled=false
expect_render "query-api: ingress.enabled=true renders the Ingress" aegis-query-api \
  '^kind: Ingress$' --set ingress.enabled=true

# AC6: a parent chart with the older library (above) and two charts of this
# branch side by side. The chart's own call still finds aegis.booleanGuardsV2
# in the chart's copy of the library.
wrap charts/aegis-ingestor parent-old
cp -R charts/aegis-query-api "${tmp}/wrap/parent-old/charts/"
expect_render "parent chart (older library): it is the copy in use" "${tmp}/wrap/parent-old" \
  '^ +old-library: "true"$'
for path in hpa.enabled containerSecurityContext.readOnlyRootFilesystem metrics.enabled; do
  expect_fail "parent chart (older library): ${path} as text is refused" "${tmp}/wrap/parent-old" \
    "${path//./\\.} must be a boolean \\(true or false\\), got string\\. " '' \
    --set-string "aegis-ingestor.${path}=false"
done
for path in pdb.enabled networkPolicy.enabled serviceAccount.create; do
  expect_fail "parent chart (older library): a null ${path} is refused" "${tmp}/wrap/parent-old" \
    "${path//./\\.} is missing or null: set it to true or false" '' \
    --set "aegis-ingestor.${path}=null"
done
expect_fail "parent chart (older library): the sibling refuses its ingress.enabled as text" "${tmp}/wrap/parent-old" \
  'ingress\.enabled must be a boolean \(true or false\), got string\. ' '' \
  --set-string aegis-query-api.ingress.enabled=false

# AC7, SAC3: runAsNonRoot in the library shows the kind, not the value. The
# agent refuses it first, in its own guard (cases above).
expect_fail "ingestor: runAsNonRoot as text is refused without the value" aegis-ingestor \
  'podSecurityContext\.runAsNonRoot must be true or false, or left out \(it means true\), got string\. ' 'marker-bool-324' \
  --set-string podSecurityContext.runAsNonRoot=marker-bool-324
expect_fail "ingestor: runAsNonRoot as a map is refused without the value" aegis-ingestor \
  'podSecurityContext\.runAsNonRoot must be true or false, or left out \(it means true\), got map\. ' 'marker-bool-324' \
  --set-json 'podSecurityContext.runAsNonRoot={"k":"marker-bool-324"}'
expect_fail "ingestor: runAsUser as text is refused without the value" aegis-ingestor \
  'podSecurityContext\.runAsUser must be a non-negative integer up to 2147483647, got string\.' 'marker-bool-324' \
  --set-string podSecurityContext.runAsUser=marker-bool-324
expect_render "ingestor: runAsNonRoot true still renders" aegis-ingestor \
  '^ +runAsNonRoot: true$' --set podSecurityContext.runAsNonRoot=true
expect_render "ingestor: runAsNonRoot false still renders" aegis-ingestor \
  '^ +runAsNonRoot: false$' --set podSecurityContext.runAsNonRoot=false --set podSecurityContext.runAsUser=1000

if [ "${fails}" -gt 0 ]; then
  echo "${fails} render check(s) failed"
  exit 1
fi
echo "All render checks passed."
