#!/usr/bin/env bash
# The way back that the gate prints: after a run without a verdict, and after a head that was not armed.
#
# The validator is a workflow that a ruleset requires. For its runs `gh run view` and `gh run rerun` answer
# 404, so a printed command has to be REST. This test extracts the shipped steps, reads the command out
# of what they print, and RUNS it against a `gh` that knows one run and its jobs.
#
# usage: scripts/recovery-commands_test.sh [--workflow <path>] [--no-controls]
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
# shellcheck source=scripts/lib-org.sh
source "$root/scripts/lib-org.sh"
extract_step_run "$WF" '^ *- name: Gate [(]inconclusive[)]$' "$STATE/gate.sh"
extract_step_run "$WF" '^ *id: head-checks$' "$STATE/settle.sh"
for f in gate.sh settle.sh; do [[ -s "$STATE/$f" ]] || fail "the step for $f was not found in $WF"; done

# A `gh` that knows run 4242 of o/r with a called workflow's job names, applies --jq as gh does, and
# refuses everything else, `gh run` included.
mkdir "$STATE/bin"
cat > "$STATE/bin/gh" <<'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$MOCK_LOG"
case "$1 $2 $3 $4" in
  "api repos/o/r/actions/runs/4242/jobs?per_page=100 --jq "*)
    jq -r "$4" <<<'{"jobs":[{"id":7,"name":"validate / review"},{"id":9,"name":"validate / arm"}]}' ;;
  "api -X POST repos/o/r/actions/jobs/9/rerun" | "api -X POST repos/o/r/actions/runs/4242/rerun") ;;
  *) echo "HTTP 404: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$STATE/bin/gh"

# leads_to <label> <printed text> <the POST it must end in> — runs the one printed command.
leads_to() {
  local label="$1" text="$2" want="$3" cmd
  cmd="$(grep -oE 'gh (api|run) .*' "$text" || true)"
  [[ "$(grep -c . <<<"$cmd")" == 1 && -n "$cmd" ]] || { cat "$text" >&2; fail "$label: not exactly one command is printed"; }
  : > "$STATE/log"
  MOCK_LOG="$STATE/log" PATH="$STATE/bin:$PATH" bash -c "$cmd" >/dev/null 2>"$STATE/err" || { cat "$STATE/err" >&2; fail "$label: the printed command fails: $cmd"; }
  [[ "$(tail -1 "$STATE/log")" == "$want" ]] || fail "$label: the printed command ends in '$(tail -1 "$STATE/log")', not in '$want'"
}

# ---- a run without a verdict: every class names the re-run of this run, and no new pull request ----
notice() { # notice <label> <VAR=value>…
  local label="$1" rc=0; shift
  rm -f "$STATE/inconclusive-comment.md"
  env ENGINE_UNRESOLVED="" PIN_TAG="" PIN_FROM="" RELEASE_STATE="" ASSET_STATE="" ASSET_URL="" ASSET_HTTP="" \
    ASSET_BYTES="" ASSET_FORM="" INCONCLUSIVE_INFRA=true INCONCLUSIVE_CLASS="" PROVIDER_UNANSWERED="" \
    PROVIDER_ERROR="" ENGINE_DEFECTIVE="" DISCARDED_VERDICT="" REVIEW_RC=1 ENGINE_TERMINAL="" ENGINE_REQUEST="" \
    RUNNER_TEMP="$STATE" GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=4242 "$@" \
    bash -e -o pipefail "$STATE/gate.sh" > "$STATE/gate.log" 2>&1 || rc=$?
  [[ "$rc" == 3 ]] || { cat "$STATE/gate.log" >&2; fail "$label: the step ended with $rc, not 3"; }
  leads_to "$label" "$STATE/inconclusive-comment.md" "api -X POST repos/o/r/actions/runs/4242/rerun"
  if grep -niE 'clean pr|from scratch|new pull request' "$STATE/inconclusive-comment.md" >&2; then
    fail "$label: the notice asks for another pull request, where the same run can be repeated"
  fi
}
notice "no signature"
notice "HTTP 402" PROVIDER_ERROR=402
grep -q "the keeper's to fix" "$STATE/inconclusive-comment.md" || fail "HTTP 402: the notice does not name who restores the account"
notice "HTTP 400" PROVIDER_ERROR=400
notice "HTTP 429 and a stall" PROVIDER_ERROR=429 PROVIDER_UNANSWERED=true
notice "provider unanswered" PROVIDER_UNANSWERED=true
notice "engine-defective" ENGINE_DEFECTIVE=true INCONCLUSIVE_INFRA=""
notice "discarded verdict" DISCARDED_VERDICT=true
notice "a file of the rules is missing" INCONCLUSIVE_CLASS=context-missing
echo "ok  a run without a verdict -> the re-run of this run, for 8 classes"

# ---- a head that was not armed: the settle step and the report print the same command ----
grep -E '^ *rerun_arm=' "$STATE/settle.sh" > "$STATE/arm.sh" || fail "the settle step has no rerun_arm"
# shellcheck disable=SC2016 # the variable is the extracted line's
echo 'cat <<<"$rerun_arm"' >> "$STATE/arm.sh"
GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=4242 bash "$STATE/arm.sh" > "$STATE/arm.txt"
leads_to "the settle step" "$STATE/arm.txt" "api -X POST repos/o/r/actions/jobs/9/rerun"
# shellcheck disable=SC2016 # the variable is the step's
[[ "$(grep -cF 'echo "::error::  $rerun_arm"' "$STATE/settle.sh")" == 2 ]] || fail "the settle step does not print the command for both classes that a re-run answers"

report() { # report <class>
  node "$root/scripts/unarmed-report_test.mjs" --workflow "$WF" --print "$1" > "$STATE/report.md" || fail "the report step failed for class $1"
}
for c in 2 3 4; do
  report "$c"
  leads_to "the report of class $c" "$STATE/report.md" "api -X POST repos/o/r/actions/jobs/9/rerun"
  [[ "$(grep -oE 'gh api .*' "$STATE/report.md")" == "$(cat "$STATE/arm.txt")" ]] || fail "the report of class $c and the settle step print different commands"
done
for c in 0 1; do
  report "$c"
  if grep -E 'gh (api|run) ' "$STATE/report.md" >&2; then fail "the report of class $c prints a re-run, which does not answer it"; fi
done
echo "ok  a head not armed -> the re-run of the arm job alone, the same command in both places"

# ---- the controls: each breaks one thing in a copy, and this test must see it ----
if [[ "$SKIP_CONTROLS" == 0 ]]; then
  control() { # control <what> <expected words> <python expression over text>
    python3 - "$WF" "$STATE/control.yml" "$3" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
out = eval(sys.argv[3])
assert out != text, "the control changed nothing"
open(sys.argv[2], "w", encoding="utf-8").write(out)
PY
    if bash "$0" --workflow "$STATE/control.yml" --no-controls > "$STATE/control.log" 2>&1; then fail "CONTROL $1: this test passed"; fi
    grep -q -- "$2" "$STATE/control.log" || { cat "$STATE/control.log" >&2; fail "CONTROL $1: failed for another reason"; }
  }
  control "gh run rerun in the notice" "the printed command fails" 'text.replace("gh api -X POST repos/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}/rerun", "gh run rerun ${GITHUB_RUN_ID}")'
  control "the job by its short name" "the printed command fails" 'text.replace("select(.name|endswith(\\\"/ arm\\\"))", "select(.name==\\\"arm\\\")")'
  control "the report by another name" "the printed command fails" 'text.replace("select(.name|endswith(\"/ arm\"))", "select(.name==\"arm\")")'
  control "a new pull request" "asks for another pull request" 'text.replace("remedy2=\"2. a balance,", "remedy2=\"2. open a CLEAN PR. A balance,")'
  echo "ok  4 controls turn this test red"
fi
echo "recovery-commands_test: OK"
