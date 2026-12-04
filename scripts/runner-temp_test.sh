#!/usr/bin/env bash
# runner-temp_test.sh — no org workflow keeps job state at a fixed /tmp path (opencharly/.github#364).
#
# Several runner instances share one host and its /tmp (charly-ci-qo-1 … -4), so a fixed path is
# shared by every job that runs there at the same time: one job's `rm -rf /tmp/charly-src` deleted
# another's checkout, and two reviews would read each other's /tmp/review.txt. Job state belongs in
# $RUNNER_TEMP (`runner.temp` in an expression), which each runner instance owns and empties per job.
#
# The check reads every workflow's non-comment lines and fails on any `/tmp/<name>`. A fixture with
# a fixed path proves the scan fires, and one with $RUNNER_TEMP proves it stays green.
set -euo pipefail
cd "$(dirname "$0")/.."

scan() {  # scan <file>... — print each non-comment line that names a fixed /tmp/<name> path
  grep -n -H -E '/tmp/[A-Za-z0-9._-]' "$@" | grep -v -E '^[^:]+:[0-9]+:[[:space:]]*#' || true
}

fx="$(mktemp -d)"
trap 'rm -rf "$fx"' EXIT
printf '      - run: |\n          rm -rf /tmp/charly-src\n' > "$fx/bad.yml"
# shellcheck disable=SC2016  # the fixture must carry the literal text $RUNNER_TEMP, unexpanded
printf '      - run: |\n          # /tmp/old is named in a comment only\n          rm -rf "$RUNNER_TEMP/charly-src"\n' > "$fx/good.yml"
[[ -n "$(scan "$fx/bad.yml")" ]] || { echo "FAIL: the scan missed a fixed /tmp path in a fixture" >&2; exit 1; }
[[ -z "$(scan "$fx/good.yml")" ]] || { echo "FAIL: the scan fired on \$RUNNER_TEMP or a comment" >&2; exit 1; }

found="$(scan .github/workflows/*.yml)"
if [[ -n "$found" ]]; then
  echo "FAIL: a workflow keeps job state at a fixed /tmp path; use \$RUNNER_TEMP (opencharly/.github#364):" >&2
  printf '%s\n' "$found" >&2
  exit 1
fi
echo "runner-temp_test: OK (no workflow names a fixed /tmp path; the scan fires on a fixture that does)"
