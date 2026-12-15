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
#
# Usage: scripts/render-checks.sh   (from the repo root, or anywhere)
set -euo pipefail

cd "$(dirname "$0")/.."

fails=0
out=""
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

render() {
  local chart=$1
  shift
  out=$(helm template t "charts/${chart}" "$@" 2>&1)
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

for chart in aegis-agent aegis-ingestor; do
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

if [ "${fails}" -gt 0 ]; then
  echo "${fails} render check(s) failed"
  exit 1
fi
echo "All render checks passed."
