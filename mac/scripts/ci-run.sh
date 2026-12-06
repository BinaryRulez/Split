#!/bin/bash
# Runs a command and, if it fails, turns Swift compiler errors ("file:line:col: error: …") into
# GitHub Actions annotations, shown directly on the workflow summary and in pull requests.
#   scripts/ci-run.sh swift test
set -uo pipefail

LOG="$(mktemp)"
"$@" 2>&1 | tee "${LOG}"
status=${PIPESTATUS[0]}
if [ "${status}" -ne 0 ]; then
  root="${GITHUB_WORKSPACE:-${PWD}}/"
  grep -E '^[^ ]+:[0-9]+:[0-9]+: error: ' "${LOG}" | sort -u | head -50 | while IFS= read -r line; do
    file="${line%%:*}"; rest="${line#*:}"
    ln="${rest%%:*}"; rest="${rest#*:}"
    col="${rest%%:*}"; msg="${rest#*: error: }"
    echo "::error file=${file#"${root}"},line=${ln},col=${col}::${msg}"
  done
fi
exit "${status}"
