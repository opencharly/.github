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

# leads_to <label> <command> <the POST it must end in> — runs the printed command.
leads_to() {
  local label="$1" cmd="$2" want="$3"
  [[ -n "$cmd" && "$(wc -l <<<"$cmd")" == 1 ]] || fail "$label: not exactly one command is printed: '$cmd'"
  : > "$STATE/log"
  MOCK_LOG="$STATE/log" PATH="$STATE/bin:$PATH" bash -c "$cmd" >/dev/null 2>"$STATE/err" || { cat "$STATE/err" >&2; fail "$label: the printed command fails: $cmd"; }
  [[ "$(tail -1 "$STATE/log")" == "$want" ]] || fail "$label: the printed command ends in '$(tail -1 "$STATE/log")', not in '$want'"
}
# fenced <file> — the lines of its ```sh blocks.
fenced() { sed -n '/^```sh$/,/^```$/{/^```/d;p}' "$1"; }

# ---- a run without a verdict: every class ends with the re-run of this run ----
build() { # build <label> <VAR=value>…: the notice of these measurements
  local label="$1" rc=0; shift
  rm -f "$STATE/inconclusive-comment.md"
  env ENGINE_UNRESOLVED="" PIN_TAG=v1 PIN_FROM=latest RELEASE_STATE="" ASSET_STATE="" ASSET_URL=u ASSET_HTTP=504 \
    ASSET_BYTES=92 ASSET_FORM=f INCONCLUSIVE_INFRA=true INCONCLUSIVE_CLASS="" PROVIDER_UNANSWERED="" \
    PROVIDER_ERROR="" ENGINE_DEFECTIVE="" DISCARDED_VERDICT="" REVIEW_RC=1 ENGINE_TERMINAL="" ENGINE_REQUEST="" \
    THREAD_CLOSED="" RUNNER_TEMP="$STATE" GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=4242 "$@" \
    bash -e -o pipefail "$STATE/gate.sh" > "$STATE/gate.log" 2>&1 || rc=$?
  [[ "$rc" == 3 ]] || { cat "$STATE/gate.log" >&2; fail "$label: the step ended with $rc, not 3"; }
}
: > "$STATE/causes"
notice() { # notice <label> <now|fixed|the words of the last step> <VAR=value>…
  local label="$1" when="$2" words="once the cause is fixed, and not before"; shift 2
  build "$label" "$@"
  leads_to "$label" "$(fenced "$STATE/inconclusive-comment.md")" "api -X POST repos/o/r/actions/runs/4242/rerun"
  case "$when" in fixed) ;; now) words="RE-RUN this run now" ;; *) words="$when" ;; esac
  grep -qE "^[23]\. $words" "$STATE/inconclusive-comment.md" || fail "$label: the notice does not say '$words'"
  grep -m1 '^\*\*Root cause' "$STATE/inconclusive-comment.md" >> "$STATE/causes"
}
notice "no signature" fixed
notice "latest-unavailable" now ENGINE_UNRESOLVED=true ASSET_STATE=latest-unavailable
notice "no tag" fixed ENGINE_UNRESOLVED=true RELEASE_STATE=no-tag
notice "no release" fixed ENGINE_UNRESOLVED=true RELEASE_STATE=absent
notice "endpoint-failed" now ENGINE_UNRESOLVED=true ASSET_STATE=endpoint-failed
notice "asset digest-unavailable" "once the command above lists both digests" ENGINE_UNRESOLVED=true ASSET_STATE=digest-unavailable
for s in absent self-test-failed incomplete-bundle wrong-body; do
  notice "asset $s" fixed ENGINE_UNRESOLVED=true ASSET_STATE="$s"
done
for c in attempt-cap empty-completion engine-build context-not-loaded context-missing engine-terminal-other; do
  notice "class $c" fixed INCONCLUSIVE_CLASS="$c"
done
for v in "ENGINE_DEFECTIVE=true" "PROVIDER_UNANSWERED=true" "DISCARDED_VERDICT="; do
  notice "HTTP 402 and $v" fixed PROVIDER_ERROR=402 "$v"
  grep -q "the keeper's to" "$STATE/inconclusive-comment.md" || fail "HTTP 402 and $v: the notice does not name who restores the account"
done
notice "engine-defective" fixed ENGINE_DEFECTIVE=true INCONCLUSIVE_INFRA=""
notice "provider unanswered" fixed PROVIDER_UNANSWERED=true
notice "discarded verdict" fixed DISCARDED_VERDICT=true
for v in "ENGINE_DEFECTIVE=true" "PROVIDER_UNANSWERED=true" "DISCARDED_VERDICT="; do
  build "HTTP 503 and $v" PROVIDER_ERROR=503 "$v"
  if grep -niE 'provider rejected|the rejection|REFUSED|context-growth|unbounded' "$STATE/inconclusive-comment.md" >&2; then fail "HTTP 503 and $v: the provider's own failure is told as a refusal of the request"; fi
  grep -q 'HTTP 503' "$STATE/inconclusive-comment.md" || fail "HTTP 503 and $v: the notice does not name the status"
done
built="$(sort -u "$STATE/causes" | wc -l)"; classes="$(grep -cE '^ *rootcause=' "$STATE/gate.sh")"
[[ "$(grep -cE '^ *remedy1=' "$STATE/gate.sh")" == "$classes" ]] || fail "a class of the step has no root cause or no remedy of its own"
[[ "$built" == "$classes" ]] || fail "$built of the step's $classes classes are built: add the new one above"
if grep -niE '(clean|fresh|new|another|successor) (pr|pull)|from scratch|gh run ' "$STATE/gate.sh" >&2; then
  fail "a notice asks for another pull request or for \`gh run\`, where the same run can be repeated over REST"
fi
# Two remedies may name a re-run: of the release's own workflow, and what to do when a class comes back.
if grep -E '^ *remedy[12]=' "$STATE/gate.sh" | sed -E 's/re-run(ning)? \\`release-binary\.yml//; s/comes back after a re-run//' | grep -iE 're-?run' >&2; then
  fail "a class says itself when to re-run, beside the notice's last step"
fi
echo "ok  a run without a verdict -> the re-run of this run, for all $classes classes"

# ---- the same run closed the thread at its limit: no re-run ----
# scripts/auto-close-count_test.sh proves that the auto-close step sets the output when it closes.
build "closed thread" ENGINE_DEFECTIVE=true INCONCLUSIVE_INFRA="" THREAD_CLOSED=true
[[ -z "$(fenced "$STATE/inconclusive-comment.md")" ]] || fail "closed thread: the notice prints a re-run of a run whose thread is closed"
if grep -E 'stays open|NOT closed|Thread policy' "$STATE/inconclusive-comment.md" >&2; then fail "closed thread: the notice says that the thread is open"; fi
grep -q '^3\. do not re-run this run' "$STATE/inconclusive-comment.md" || fail "closed thread: the notice does not say that a re-run is wrong"
extract_step_yaml "$WF" '^ *- name: Gate [(]inconclusive[)]$' "$STATE/gate.yaml"
grep -qF 'THREAD_CLOSED: ${{ steps.auto-close.outputs.closed }}' "$STATE/gate.yaml" || fail "closed thread: the step does not read what the auto-close step did"
echo "ok  a run that closed its thread -> no re-run"

# ---- a head that was not armed: the settle step makes the command and hands it to the report ----
grep -E '^ *(rerun_arm=|echo "rerun=)' "$STATE/settle.sh" > "$STATE/arm.sh" || fail "the settle step makes no command"
GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=4242 GITHUB_OUTPUT="$STATE/arm.out" bash "$STATE/arm.sh"
rerun="$(sed -n 's/^rerun=//p' "$STATE/arm.out")"
leads_to "the settle step" "$rerun" "api -X POST repos/o/r/actions/jobs/9/rerun"
extract_step_yaml "$WF" '^ *- name: Report an unarmed head' "$STATE/report.yaml"
grep -qF 'RERUN: ${{ steps.head-checks.outputs.rerun }}' "$STATE/report.yaml" || fail "the report does not read the settle step's command"
# shellcheck disable=SC2016 # the variable is the step's
[[ "$(grep -cF 'echo "::error::  $rerun_arm"' "$STATE/settle.sh")" == 2 ]] || fail "the settle step does not print the command for both classes that a re-run answers"

report() { # report <class>
  RERUN="$rerun" node "$root/scripts/unarmed-report_test.mjs" --workflow "$WF" --print "$1" > "$STATE/report.md" || fail "the report step failed for class $1"
}
for c in 2 3 4; do
  report "$c"
  [[ "$(fenced "$STATE/report.md")" == "$rerun" ]] || fail "the report of class $c does not print the settle step's command"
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
  control "a report that reads no command" "does not read the settle step" 'text.replace("steps.head-checks.outputs.rerun", "steps.head-checks.outputs.again")'
  control "a new pull request" "asks for another pull request" 'text.replace("remedy1=\"1. raise", "remedy1=\"1. open a CLEAN PR from scratch, or raise")'
  control "a class with its own re-run" "says itself when to re-run" 'text.replace("remedy1=\"1. re-upload that asset;", "remedy1=\"1. re-upload that asset, and rerun the review;")'
  control "a class that is not built" "classes are built" 'text.replace("          elif [ \"$DISCARDED_VERDICT\" = \"true\" ]; then\n", "          elif [ \"$REVIEW_RC\" = 99 ]; then\n            rootcause=\"**Root cause.** New.\"\n            remedy1=\"1. new.\"\n          elif [ \"$DISCARDED_VERDICT\" = \"true\" ]; then\n")'
  control "a re-run of a closed thread" "closed thread" 'text.replace("if [ \"${THREAD_CLOSED:-}\" = \"true\" ]", "if false")'
  control "a closed thread called open" "the thread is open" 'text.replace("if [ \"${THREAD_CLOSED:-}\" != \"true\" ]", "if true")'
  echo "ok  8 controls turn this test red"
fi
echo "recovery-commands_test: OK"
