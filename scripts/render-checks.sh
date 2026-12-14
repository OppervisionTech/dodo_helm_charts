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
