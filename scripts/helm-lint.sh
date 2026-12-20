#!/usr/bin/env bash
# helm lint that fails when a template calls `fail` with the chart's own
# values (zhoP6cXS).
#
# helm lint runs the templates in lint mode, where a `fail` is logged as
# "[INFO] Fail: <message>" (Helm 3, engine.go) or `funcMap fail` (Helm 4) and
# the exit code stays 0, even with --strict. A chart whose default values hit a
# guard passed the lint job and only broke in the later template job (or never,
# when the chart is not rendered there). Here the INFO line is an error.
#
# Usage: scripts/helm-lint.sh <chart-dir>...
set -uo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: $0 <chart-dir>..." >&2
  exit 2
fi

failed=0
for chart in "$@"; do
  echo "--- Linting ${chart} ---"
  out=$(helm lint "${chart}" 2>&1)
  status=$?
  printf '%s\n' "${out}"
  if [ "${status}" -ne 0 ]; then
    failed=1
  elif printf '%s\n' "${out}" | grep -Eq '\[INFO\] Fail:|funcMap fail'; then
    echo "ERROR: ${chart}: a template calls fail with the chart's default values (see the INFO line above). helm lint exits 0 on it; this script does not." >&2
    failed=1
  fi
done
exit "${failed}"
