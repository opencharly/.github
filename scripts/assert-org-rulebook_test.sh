#!/usr/bin/env bash
# The ORG-RULEBOOK LOAD's own coverage.
#
# WHAT IS UNDER TEST. The reusable validator's `validate` job checks out
# opencharly/action-review into `runner-config/` and then runs `Load the org rulebook`:
# it reads `runner-config/rulebook/rulebook.md`, asserts it is this project's rulebook,
# and exports it as AI_REVIEW_PROMPT through GITHUB_ENV. AI_REVIEW_PROMPT REPLACES the
# engine's generic embedded prompt wholesale (the engine reads
# envStr("AI_REVIEW_PROMPT", embeddedPrompt)), so a missing rulebook does not fail — it
# silently falls back to the generic prompt, which still returns a plausible
# PASS/BLOCK. The asserts are what make that LOUD.
#
# WHY THE COVERAGE WORKS ON THE SHIPPED TEXT. The step lives INSIDE the reusable
# workflow, which runs in the CALLER's repository, so the coverage EXTRACTS the shipped
# step's `run:` text out of .github/workflows/pr-validator.yml and RUNS THAT TEXT against
# fixtures. The text under test IS the shipped text.
#
# WHAT IT PROVES — each case is a DISCRIMINATION:
#   * the project's rulebook -> exit 0, and GITHUB_ENV carries it whole as AI_REVIEW_PROMPT;
#   * a missing or EMPTY rulebook -> exit 1, naming the cause;
#   * a file that is not the project's rulebook -> exit 1: the engine's generic
#     fallback names no project, so a prompt that names none is the fallback.
#
# AND THE WIRING: the step runs AFTER the runner-config checkout it reads, and no step
# sets AI_REVIEW_PROMPT in its own `env:` — a step-level entry would override the export.
#
# THE NEGATIVE CONTROLS AT THE END prove the coverage can FAIL: each one neuters one
# branch of the shipped step in a copy, and the coverage must turn RED (C8).
#
# usage: scripts/assert-org-rulebook_test.sh [--workflow <path>] [--no-controls]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
WF="$root/.github/workflows/pr-validator.yml"
SKIP_CONTROLS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workflow) WF="$2"; shift 2 ;;
    --no-controls) SKIP_CONTROLS=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

fail() { echo "FAIL: $*" >&2; exit 1; }

# The project's rulebook, as a FIXTURE of several lines; the real one is never copied here.
PROJECT_PROMPT=$'You are a fresh, independent PR validation agent for the OpenCharly org.\n\n## L1\n\nThe body is complete.'
# The engine's GENERIC fallback, whose first line is its own (it names no project).
GENERIC_PROMPT="You are a fresh, independent pull-request review agent. You review a PR read-only."

# shellcheck source=scripts/lib-org.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-org.sh"
STEP='^ *- name: Load the org rulebook$'
extract_step_run "$WF" "$STEP" "$STATE/step.sh"
[[ -s "$STATE/step.sh" ]] \
  || fail "the shipped load step was not found in $WF"
grep -q 'AI_REVIEW_PROMPT' "$STATE/step.sh" \
  || fail "the extracted step exports no prompt — the extraction drifted"

# ---- the wiring ---------------------------------------------------------------------
checkout_line=$(grep -n '^ *path: runner-config$' "$WF" | head -1 | cut -d: -f1)
load_line=$(grep -nE "$STEP" "$WF" | head -1 | cut -d: -f1)
[[ -n "$checkout_line" && -n "$load_line" && "$load_line" -gt "$checkout_line" ]] \
  || fail "the load step does not come after the runner-config checkout it reads"
if grep -nE '^ +AI_REVIEW_PROMPT: ' "$WF"; then
  fail "a step sets AI_REVIEW_PROMPT in its env — it would override the loaded rulebook"
fi

# run_step <rulebook content | --missing> — runs the shipped text in a fresh workspace;
# leaves the exit code in rc, the output in out, and the GITHUB_ENV file in $STATE/work/env.
run_step() {
  rm -rf "$STATE/work"; mkdir -p "$STATE/work/runner-config/rulebook"
  git -C "$STATE/work/runner-config" init -q
  if [[ "$1" != "--missing" ]]; then printf '%s\n' "$1" > "$STATE/work/runner-config/rulebook/rulebook.md"; fi
  [[ "$1" == "" ]] && : > "$STATE/work/runner-config/rulebook/rulebook.md"
  : > "$STATE/work/env"
  out="$(cd "$STATE/work" && GITHUB_ENV="$STATE/work/env" bash "$STATE/step.sh" 2>&1)" && rc=0 || rc=$?
}

# ---- case 1: the project's rulebook -> exported whole -------------------------------
run_step "$PROJECT_PROMPT"
[[ "$rc" -eq 0 ]] || { echo "$out" >&2; fail "the load refused a project rulebook (exit $rc)"; }
[[ "$out" != *"::error::"* ]] || { echo "$out" >&2; fail "the load emitted an error on a project rulebook"; }
got="$(python3 -I - "$STATE/work/env" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
head = lines[0]
assert head.startswith("AI_REVIEW_PROMPT<<"), head
delim = head.split("<<", 1)[1]
end = lines.index(delim, 1)
sys.stdout.write("\n".join(lines[1:end]))
PY
)" || fail "GITHUB_ENV does not carry AI_REVIEW_PROMPT in the heredoc form"
[[ "$got" == "$PROJECT_PROMPT" ]] \
  || fail "the exported AI_REVIEW_PROMPT is not the rulebook, whole: got '$got'"

# ---- case 2: an EMPTY or missing rulebook -> fails and names the cause --------------
for state in "" --missing; do
  run_step "$state"
  [[ "$rc" -ne 0 ]] \
    || { echo "$out" >&2; fail "a ${state:-empty} rulebook did not fail the load — the review would run on the generic fallback"; }
  [[ "$out" == *"missing or EMPTY"* ]] \
    || { echo "$out" >&2; fail "the ${state:-empty}-rulebook failure does not name the cause"; }
  [[ ! -s "$STATE/work/env" ]] || fail "a ${state:-empty} rulebook still exported a prompt"
done

# ---- case 3: a file that is NOT the project's rulebook -> fails ---------------------
run_step "$GENERIC_PROMPT"
[[ "$rc" -ne 0 ]] \
  || { echo "$out" >&2; fail "the generic fallback prompt did not fail the load — the review would run on it"; }
[[ "$out" == *"not this project's rulebook"* ]] \
  || { echo "$out" >&2; fail "the wrong-prompt failure does not say the prompt is not the project's"; }

# ---- the negative controls: the coverage can FAIL -----------------------------------
if [[ "$SKIP_CONTROLS" -eq 0 ]]; then
  CONTROLS="$STATE/controls"
  mkdir -p "$CONTROLS"
  # control <name> <python replacement program> <expected failure text>
  control() {
    local name="$1" prog="$2" want="$3"
    python3 -I -c "$prog" "$WF" "$CONTROLS/$name.yml"
    if bash "$0" --workflow "$CONTROLS/$name.yml" --no-controls >"$CONTROLS/$name.log" 2>&1; then
      fail "NEGATIVE CONTROL $name: the neutered workflow must fail this coverage, but it passed"
    fi
    grep -q "$want" "$CONTROLS/$name.log" \
      || { cat "$CONTROLS/$name.log"; fail "the $name control failed for the wrong reason"; }
  }
  control neutered-empty '
import sys
t = open(sys.argv[1], encoding="utf-8").read()
n = "          if [ ! -s \"$f\" ]; then\n"
assert n in t, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(t.replace(n, "          if false; then\n", 1))' "does not name the cause"
  control neutered-wrong '
import sys
t = open(sys.argv[1], encoding="utf-8").read()
n = "            *OpenCharly*) ;;\n"
assert n in t, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(t.replace(n, "            *) ;;\n", 1))' "generic fallback prompt did not fail"
  control env-override '
import sys
t = open(sys.argv[1], encoding="utf-8").read()
n = "          # KEEPER SET"
assert n in t, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(t.replace(n, "          AI_REVIEW_PROMPT: ${{ vars.AI_REVIEW_PROMPT }}\n" + n, 1))' "would override the loaded rulebook"
  control removed '
import sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
out, i, removed = [], 0, 0
while i < len(lines):
    if lines[i].strip() == "- name: Load the org rulebook":
        i += 1
        while i < len(lines) and not lines[i].strip().startswith("- name: ") and not lines[i].strip().startswith("- uses: "):
            i += 1
        removed += 1
        continue
    out.append(lines[i]); i += 1
assert removed == 1, removed
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(out))' "load step was not found"
fi

echo "assert-org-rulebook_test: OK (the project's rulebook is exported whole; an empty or missing one fails and names the cause; one that names no project fails; the load follows the checkout and nothing overrides it)"
