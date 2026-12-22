#!/usr/bin/env bash
# inconclusive-class_test.sh — how the gate classes a run that produced no verdict.
#
# WHAT IT ASSERTS. An engine the runner could not build, a stalled provider and rules that did not
# load are INFRA (excluded from AI_REVIEW_AUTO_CLOSE_AFTER), each under its own class; a
# verdict-less run with no such signature stays unclassed (EVAL, counted). It then proves the
# engine-build assertion is load-bearing: with the guard's grep line replaced by `false`, the
# build fixture is no longer classed as one.
#
# HOW IT RUNS. It extracts the SHIPPED classifier text from pr-validator.yml (from the
# `terminal=$(grep` line to the `} >> "$GITHUB_OUTPUT"` block) and runs THAT text with fixture
# logs, because a text assertion over the workflow cannot see the shipped logic drift — the
# repo's own rule for a step that lives inside the reusable.
#
# Usage: bash scripts/inconclusive-class_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$ROOT/.github/workflows/pr-validator.yml"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The shipped classifier, extracted once: terminal=… through the GITHUB_OUTPUT block.
awk '
  !on && /terminal=\$\(grep -m1 -oE .inconclusive: / { on = 1 }
  on { print }
  on && /} >> "\$GITHUB_OUTPUT"/ { exit }
' "$WF" >"$WORK/classify.sh"

if ! grep -q 'inconclusive_class="engine-build"' "$WORK/classify.sh"; then
  echo "  FAIL  the extracted classifier does not carry the engine-build class — the workflow changed shape; fix the extraction" >&2
  exit 1
fi

fails=0
fail() {
  echo "  FAIL  $*" >&2
  fails=$((fails + 1))
}

# run_case <name> <review.log body> <rc> <expected_class> <expected_infra> [<script>]
run_case() {
  local name="$1" log="$2" rc="$3" want_class="$4" want_infra="$5" script="${6:-$WORK/classify.sh}"
  local dir out got_class got_infra
  dir="$WORK/case-$name"
  mkdir -p "$dir"
  printf '%s\n' "$log" >"$dir/review.log"
  : >"$dir/out"
  RULES_LOADED="$LOADED" RUNNER_TEMP="$dir" GITHUB_OUTPUT="$dir/out" rc="$rc" bash "$script"
  out="$(grep -E '^(inconclusive_class|inconclusive_infra)=' "$dir/out" || true)"
  got_class="$(printf '%s\n' "$out" | sed -n 's/^inconclusive_class=//p')"
  got_infra="$(printf '%s\n' "$out" | sed -n 's/^inconclusive_infra=//p')"
  if [ "$got_class" = "$want_class" ] && [ "$got_infra" = "$want_infra" ]; then
    echo "  PASS  $name: class='$got_class' infra=$got_infra"
  else
    fail "$name: expected class='$want_class' infra=$want_infra, got class='$got_class' infra=$got_infra"
  fi
}

LOADED='context files=12 reference_bytes=249000'
ENGINE_BUILD='charly: error: command "command:review": welded plugin @github.com/opencharly/plugin-review/candy/plugin-review:v2026.271.0909: plugin "github.com/opencharly/plugin-review/candy/plugin-review": go build in /home/ubuntu/.cache/charly/repos/x/candy/plugin-review: exit status 1
               go: go.mod requires go >= 1.26.4 (running go 1.26.0; GOTOOLCHAIN=local)'

# 1. The rules loaded, no verdict and no recognised signature: the EVAL bucket (counted).
run_case verdict-less "plugin-review: $LOADED" 1 '' false
# 2. The rules did not load: the model judged by something else.
run_case rules-not-loaded 'plugin-review: context files=0 reference_bytes=0' 0 context-not-loaded true
# 3. A provider stall keeps its own INFRA class.
run_case provider-stall "plugin-review: $LOADED
inconclusive: provider never answered or stopped streaming" 1 provider-unanswered true
# 4. The welded plugin cannot be BUILT on the runner: INFRA, never a finding about the
#    diff (opencharly/.github#400). The engine never started.
run_case engine-build "$ENGINE_BUILD" 1 engine-build true

# 5. The engine-build guard is load-bearing: without its grep, the build fixture is classed as
#    rules that did not load, which names the wrong cause.
python3 - "$WORK/classify.sh" "$WORK/classify-nobuild.sh" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
n = 0
for i, line in enumerate(lines):
    if "welded plugin .*: (go build" in line:
        lines[i] = "         false; then"
        n += 1
assert n == 1, f"the engine-build guard moved ({n} matches)"
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(lines))
PY
run_case engine-build-noguard "$ENGINE_BUILD" 1 context-not-loaded true "$WORK/classify-nobuild.sh"

if [ "$fails" -ne 0 ]; then
  echo "inconclusive-class_test: FAILED ($fails finding(s))" >&2
  exit 1
fi
echo "inconclusive-class_test: OK (each infrastructure class is INFRA; verdict-less stays EVAL; the engine-build guard is load-bearing)"
