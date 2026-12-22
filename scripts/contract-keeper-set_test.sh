#!/usr/bin/env bash
# contract-keeper-set_test.sh — the contract step reads the trusted keeper set.
#
# WHAT IT PINS. The pre-model contract judges a guarded surface's approval against the keeper
# set, so the step that runs it must receive that set: `AI_REVIEW_MAINTAINER`, the same org
# variable the review engine reads, never a list the pull request supplies. The set in two halves:
#   1. the shipped step's env block names `AI_REVIEW_MAINTAINER` from `vars.`;
#   2. the step's own `run:` text, executed with the variable set, hands it to the contract.
# It also pins what the step makes of each exit of the contract: a finding alone asks for a BLOCK, and
# an awaited approval (exit 3) is named as awaited.
#
# HOW. The step's text is EXTRACTED from the workflow and run under `bash -eo pipefail` with a
# stub `HOP_CLI` that prints the variable it sees. The stub stands in only for the umbrella's
# HOP tools; the shipped step text IS the text that runs.
#
# Usage: bash scripts/contract-keeper-set_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$ROOT/.github/workflows/pr-validator.yml"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

# shellcheck source=scripts/lib-org.sh
source "$ROOT/scripts/lib-org.sh"

fails=0
fail() { echo "  FAIL  $*" >&2; fails=$((fails + 1)); }
pass() { echo "  PASS  $*"; }

# 1. the shipped env block names the org variable, inside the contract step.
awk '/- name: Check the contract/ {on=1} on && /^ *- name: / && !/Check the contract/ {exit} on {print}' \
  "$WF" >"$STATE/step.yml"
grep -qE '^ +AI_REVIEW_MAINTAINER: \$\{\{ vars\.AI_REVIEW_MAINTAINER' "$STATE/step.yml" \
  && pass "the contract step reads AI_REVIEW_MAINTAINER from the org variable" \
  || fail "the contract step does not read AI_REVIEW_MAINTAINER from vars. (a guarded approval cannot be judged)"

# 2. the step text hands the variable to the contract.
extract_step_run "$WF" '^ *- name: Check the contract' "$STATE/run.sh"
[[ -s "$STATE/run.sh" ]] || fail "no shipped run: text for the contract step"
cat >"$STATE/hop.mjs" <<'STUB'
console.log(`keeper-set=${process.env.AI_REVIEW_MAINTAINER ?? "<unset>"}`)
STUB
: >"$STATE/out"
if AI_REVIEW_MAINTAINER=atrawog,aitrawog HOP_CLI="$STATE/hop.mjs" GITHUB_REPOSITORY=opencharly/fixture \
     GITHUB_OUTPUT="$STATE/out" RUNNER_TEMP="$STATE" GH_TOKEN=x PR_NUMBER=1 \
     bash -eo pipefail "$STATE/run.sh" >"$STATE/stdout" 2>&1; then
  if grep -q 'keeper-set=atrawog,aitrawog' "$STATE/contract.json" 2>/dev/null; then
    pass "the contract receives the keeper set"
  else
    fail "the contract did not receive the keeper set: $(head -3 "$STATE/stdout")"
  fi
else
  fail "the contract step failed under the stub: $(head -3 "$STATE/stdout")"
fi

# 3. Only a genuine finding needs an addressee. Keep the first error as the
# job's outcome when resolving the PR or reading the contract did not work.
awk '/- name: Check the contract/ {on=1} on && /- name: Resolve the author the gate addresses/ {author=1} author && /^ *if:/ {sub(/^ *if: /, "");print;exit}' "$WF" >"$STATE/author-if"
awk '/- name: Post the contract.s BLOCK/ {on=1} on && /^ *if:/ {sub(/^ *if: /, "");print;exit}' "$WF" >"$STATE/block-if"
want_guard="failure() && steps.contract.outputs.findings == 'true'"
if [[ $(cat "$STATE/author-if") == "$want_guard" && $(cat "$STATE/block-if") == "$want_guard" ]]; then
  pass "the contract author and BLOCK steps share the findings guard"
else
  fail "the contract author must be resolved only for an actual finding"
fi
cat >"$STATE/hop.mjs" <<'STUB'
process.exit(Number(process.env.CONTRACT_FIXTURE_EXIT));
STUB
for expected_rc in 0 1 3 5; do
  : >"$STATE/out"
  rc=0
  CONTRACT_FIXTURE_EXIT="$expected_rc" HOP_CLI="$STATE/hop.mjs" GITHUB_REPOSITORY=opencharly/fixture \
    GITHUB_OUTPUT="$STATE/out" RUNNER_TEMP="$STATE" PR_NUMBER=1 \
    bash -eo pipefail "$STATE/run.sh" >"$STATE/stdout" 2>&1 || rc=$?
  found="$(cat "$STATE/out")"
  expected_output=
  if [[ "$expected_rc" == 1 ]]; then expected_output=findings=true; fi
  if [[ "$rc" == "$expected_rc" && "$found" == "$expected_output" ]]; then
    pass "contract exit $rc remains unchanged with findings output ${found:-absent}"
  else
    fail "contract fixture $expected_rc returned $rc with findings output ${found:-absent}"
  fi
  cp "$STATE/stdout" "$STATE/stdout.$expected_rc"
done

# 4. An awaited approval (exit 3) is named as itself, never as a contract that could not be decided.
if grep -q "awaits the keeper's approval of this head" "$STATE/stdout.3" && ! grep -q 'could not be decided' "$STATE/stdout.3"; then
  pass "an awaited approval is named as awaited"
else
  fail "exit 3 is not named as an awaited approval: $(head -3 "$STATE/stdout.3")"
fi

[ "$fails" -eq 0 ] || { echo "contract-keeper-set: $fails finding(s)" >&2; exit 1; }
echo "contract-keeper-set: OK"
