#!/usr/bin/env bash
# config-load-class_test.sh — the gate's classification of a runner-config it cannot LOAD.
#
# WHAT IT ASSERTS. A run whose log carries `loading charly.yml:` and no verdict is classed
# `config-load` and INFRA (excluded from AI_REVIEW_AUTO_CLOSE_AFTER); a verdict-less run with
# no such signature stays unclassed (EVAL, counted); a provider stall keeps its own INFRA
# class. It then proves the first assertion is load-bearing: with the guard's grep line
# replaced by `false`, the load-error fixture falls back to EVAL — the path a tree without
# the class takes, so this test is RED there.
#
# HOW IT RUNS. It extracts the SHIPPED classifier text from pr-validator.yml (from the
# `terminal=$(grep` line to the `} >> "$GITHUB_OUTPUT"` block) and runs THAT text with fixture
# logs, because a text assertion over the workflow cannot see the shipped logic drift — the
# repo's own rule for a step that lives inside the reusable.
#
# Usage: bash scripts/config-load-class_test.sh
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

if ! grep -q 'inconclusive_class="config-load"' "$WORK/classify.sh"; then
  echo "  FAIL  the extracted classifier does not carry the config-load class — the workflow changed shape; fix the extraction" >&2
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
  RUNNER_TEMP="$dir" GITHUB_OUTPUT="$dir/out" rc="$rc" bash "$script"
  out="$(grep -E '^(inconclusive_class|inconclusive_infra)=' "$dir/out" || true)"
  got_class="$(printf '%s\n' "$out" | sed -n 's/^inconclusive_class=//p')"
  got_infra="$(printf '%s\n' "$out" | sed -n 's/^inconclusive_infra=//p')"
  if [ "$got_class" = "$want_class" ] && [ "$got_infra" = "$want_infra" ]; then
    echo "  PASS  $name: class='$got_class' infra=$got_infra"
  else
    fail "$name: expected class='$want_class' infra=$want_infra, got class='$got_class' infra=$got_infra"
  fi
}

LOAD_ERROR='charly: error: command "command:review": welded plugin @github.com/opencharly/plugin-review/candy/plugin-review:v1: loading charly.yml: /x/runner-config/charly.yml:doc0: node "defaults": #NodeDoc.defaults: field not allowed'
ENGINE_BUILD='charly: error: command "command:review": welded plugin @github.com/opencharly/plugin-review/candy/plugin-review:v2026.271.0909: plugin "github.com/opencharly/plugin-review/candy/plugin-review": go build in /home/ubuntu/.cache/charly/repos/x/candy/plugin-review: exit status 1
               go: go.mod requires go >= 1.26.4 (running go 1.26.0; GOTOOLCHAIN=local)'

# 1. The gate's own config cannot load: INFRA, never a finding about the diff.
run_case load-error "$LOAD_ERROR" 1 config-load true
# 2. Verdict-less with no recognised signature: the EVAL bucket (counted).
run_case verdict-less '' 1 '' false
# 3. A provider stall keeps its own INFRA class.
run_case provider-stall 'inconclusive: provider never answered or stopped streaming' 1 provider-unanswered true
# 4. The welded plugin cannot be BUILT on the runner: INFRA, never a finding about the
#    diff (opencharly/.github#400). The engine never started.
run_case engine-build "$ENGINE_BUILD" 1 engine-build true

# 5. The guard is load-bearing: without its grep, the load-error fixture is EVAL again.
sed 's/^ *grep -qE .loading charly\[\.\]yml:.*$/         false; then/' "$WORK/classify.sh" >"$WORK/classify-noguard.sh"
if cmp -s "$WORK/classify.sh" "$WORK/classify-noguard.sh"; then
  fail "the negative control mutated nothing — the guard line moved; fix the extraction"
else
  run_case load-error-noguard "$LOAD_ERROR" 1 '' false "$WORK/classify-noguard.sh"
fi

# 6. The engine-build guard is load-bearing too: without its grep, the build fixture
#    falls back to EVAL — the path a tree without the class takes.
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
run_case engine-build-noguard "$ENGINE_BUILD" 1 '' false "$WORK/classify-nobuild.sh"

if [ "$fails" -ne 0 ]; then
  echo "config-load-class_test: FAILED ($fails finding(s))" >&2
  exit 1
fi
echo "config-load-class_test: OK (config-load is INFRA; verdict-less stays EVAL; the guard is load-bearing)"
