#!/usr/bin/env bash
# The way back that the gate prints: after a run without a verdict, and after a head that was not armed.
#
# The validator is a workflow that a ruleset requires. For its runs `gh run view` and `gh run rerun` answer
# 404, so a printed command has to be REST. This test extracts the shipped steps, reads the command out
# of the text or the output they write, and RUNS it against a `gh` that knows one run and its jobs.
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
  if grep -nE 'diagnostics below|stays open' "$STATE/inconclusive-comment.md" >&2; then fail "$label: the notice points to what it does not have"; fi
  # Beside the last step, a remedy may name a re-run of the release's own workflow, and what to do when
  # a class comes back.
  remedy | sed '/^```sh$/,/^```$/d' | grep -v "^$(remedy | grep -oE '^[0-9]\. ' | tail -1)" \
    | sed -E 's/re-run(ning)? `release-binary\.yml//; s/comes back after a re-run//' > "$STATE/beside"
  if grep -iE 're-?run' "$STATE/beside" >&2; then fail "$label: the notice says beside its last step when to re-run"; fi
}
# remedy — the notice from its remedy on.
remedy() { sed -n '/^\*\*Durable remedy/,$p' "$STATE/inconclusive-comment.md"; }
# steps <label> <numbers> <words>: the remedy's steps have these numbers, and the last one begins with these words.
steps() {
  local all got
  all="$(remedy | grep -E '^[0-9]\. ')"
  got="$(cut -c1-3 <<<"$all" | tr -d '\n')"
  [[ "$got" == "$2" ]] || fail "$1: the steps of the remedy are numbered '$got', not '$2'"
  [[ "${all##*$'\n'}" == "${got: -3}$3"* ]] || fail "$1: the last step does not begin with '$3'"
}
: > "$STATE/causes"
notice() { # notice <label> <now|fixed|the words of the last step> <VAR=value>…
  local label="$1" when="$2" words="once the cause is fixed, and not before"; shift 2
  build "$label" "$@"
  leads_to "$label" "$(fenced "$STATE/inconclusive-comment.md")" "api -X POST repos/o/r/actions/runs/4242/rerun"
  case "$when" in fixed) ;; now) words="RE-RUN this run now" ;; *) words="$when" ;; esac
  # The classes with one remedy; every other class has two.
  case "$label" in
    "class empty-completion"|"class engine-build"|"class context-not-loaded"|"class context-missing"|"provider unanswered") steps "$label" "1. 2. " "$words" ;;
    *) steps "$label" "1. 2. 3. " "$words" ;;
  esac
  grep -qF '**Thread policy.**' "$STATE/inconclusive-comment.md" || fail "$label: the notice of an open thread has no thread policy"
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
# The class of an HTTP answer: only a 4xx, which refuses the request, makes one of the two context classes.
http() { # http <notice|build> <code> <VAR=value> <the class line's first words> <words of the remedy>
  local label="HTTP $2 and $3"
  if [[ "$1" == notice ]]; then notice "$label" fixed PROVIDER_ERROR="$2" "$3"; else build "$label" PROVIDER_ERROR="$2" "$3"; fi
  grep -qF -- "- class: $4" "$STATE/inconclusive-comment.md" || { grep -- '- class:' "$STATE/inconclusive-comment.md" >&2; fail "$label: the class is not '$4'"; }
  grep -q "HTTP $2" "$STATE/inconclusive-comment.md" || fail "$label: the notice does not name the status"
  grep -qF "$5" "$STATE/inconclusive-comment.md" || fail "$label: the notice does not say '$5'"
}
http notice 402 ENGINE_DEFECTIVE=true "provider rejected a LATER request (HTTP 402)" "is the keeper's to lift"
http notice 402 PROVIDER_UNANSWERED=true "provider rejected the request (HTTP 402) and another attempt stalled" "is the keeper's to lift"
http notice 402 DISCARDED_VERDICT= "provider answered HTTP 402" "is the keeper's to fix"
http build 429 ENGINE_DEFECTIVE=true "provider rejected a LATER request (HTTP 429)" "is the keeper's to lift"
http build 429 PROVIDER_UNANSWERED=true "provider rejected the request (HTTP 429) and another attempt stalled" "is the keeper's to lift"
http build 400 DISCARDED_VERDICT= "provider answered HTTP 400" "is fixed in the review client"
http build 503 ENGINE_DEFECTIVE=true "engine-defective" "engine owner"
http build 503 PROVIDER_UNANSWERED=true "provider answered HTTP 503" "ask the keeper whether to wait"
http build 503 DISCARDED_VERDICT= "provider answered HTTP 503" "ask the keeper whether to wait"
notice "engine-defective" fixed ENGINE_DEFECTIVE=true INCONCLUSIVE_INFRA=""
notice "provider unanswered" fixed PROVIDER_UNANSWERED=true
notice "discarded verdict" fixed DISCARDED_VERDICT=true
grep -qF "the engine (opencharly/plugin-review), the runner or the provider" "$STATE/inconclusive-comment.md" || fail "discarded verdict: the notice does not name the three places of the fault"
built="$(sort -u "$STATE/causes" | wc -l)"; classes="$(grep -cE '^ *rootcause=' "$STATE/gate.sh")"
[[ "$(grep -cE '^ *remedy1=' "$STATE/gate.sh")" == "$classes" ]] || fail "a class of the step has no root cause or no remedy of its own"
[[ "$built" == "$classes" ]] || fail "$built of the step's $classes classes are built: add the new one above"
if grep -niE '(clean|fresh|new|another|successor) (pr|pull)|from scratch|gh run ' "$STATE/gate.sh" >&2; then
  fail "a notice asks for another pull request or for \`gh run\`, where the same run can be repeated over REST"
fi
echo "ok  a run without a verdict -> the re-run of this run, for all $classes classes"

# ---- the review gave an answer without a verdict line: the notice quotes it ----
answer() { # answer <label> <the answer>: the notice of a run whose log has it, and nothing else that names a class
  { printf 'plugin-review[debug]: CONTENT\nan answer of another request\n[plugin-review debug: end content 28 bytes]\n'
    printf 'plugin-review[debug]: CONTENT\n%s\n[plugin-review debug: end content %s bytes]\nreview: inconclusive: no verdict\n' "$2" "${#2}"; } > "$STATE/review.log"
  notice "$1" fixed INCONCLUSIVE_CLASS=engine-terminal-other
  rm "$STATE/review.log"
}
quoted() { grep '^>' "$STATE/inconclusive-comment.md" || true; }
answer "an answer" $'### Blocks\n\n1. **C8 — no test**\n- Verdict class: infra'
[[ "$(quoted)" == $'> ### Blocks\n> \n> 1. **C8 — no test**\n> - Verdict class: infra' ]] || { quoted >&2; fail "an answer: the notice does not quote it, and only it"; }
grep -qF 'It is **no verdict**' "$STATE/inconclusive-comment.md" || fail "an answer: the notice does not say that it is no verdict"
answer "a long answer" "$(printf 'x%.0s' {1..9999})yz"
[[ "$(quoted)" == "> $(printf 'x%.0s' {1..9999})y" ]] || fail "a long answer: the notice does not cut it after 10000 characters"
grep -qF 'The rest is in the evidence artifact.' "$STATE/inconclusive-comment.md" || fail "a long answer: the notice does not say where the rest is"
answer "an empty answer" ""
[[ -z "$(quoted)" ]] && ! grep -qF 'no verdict**' "$STATE/inconclusive-comment.md" || fail "an empty answer: the notice quotes something"
notice "class engine-build" fixed INCONCLUSIVE_CLASS=engine-build
[[ -z "$(quoted)" ]] || fail "no log: the notice quotes something"
echo "ok  an answer without a verdict line -> the notice quotes it, cut after 10000 characters"

# ---- the same run closed the thread at its limit: no re-run ----
# scripts/auto-close-count_test.sh proves that the auto-close step sets the output when it closes.
build "closed thread" ENGINE_DEFECTIVE=true INCONCLUSIVE_INFRA="" THREAD_CLOSED=true
[[ -z "$(fenced "$STATE/inconclusive-comment.md")" ]] || fail "closed thread: the notice prints a re-run of a run whose thread is closed"
if grep -E 'NOT closed|Thread policy' "$STATE/inconclusive-comment.md" >&2; then fail "closed thread: the notice says that the thread is open"; fi
steps "closed thread" "1. 2. 3. " "do not re-run this run"
grep -qF 'The gate'"'"'s `ASK` on this thread says how the work continues.' "$STATE/inconclusive-comment.md" || fail "closed thread: the notice does not say where the work continues"
extract_step_yaml "$WF" '^ *- name: Gate [(]inconclusive[)]$' "$STATE/gate.yaml"
grep -qF 'THREAD_CLOSED: ${{ steps.auto-close.outputs.closed }}' "$STATE/gate.yaml" || fail "closed thread: the step does not read what the auto-close step did"
echo "ok  a run that closed its thread -> no re-run"

# ---- a head that was not armed: the settle step makes the command and hands it to the report ----
grep -E '^ *(rerun_arm=|echo "rerun=)' "$STATE/settle.sh" > "$STATE/arm.sh" || fail "the settle step makes no command"
: > "$STATE/arm.out"
GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=4242 GITHUB_OUTPUT="$STATE/arm.out" bash "$STATE/arm.sh"
rerun="$(sed -n 's/^rerun=//p' "$STATE/arm.out")"
leads_to "the settle step" "$rerun" "api -X POST repos/o/r/actions/jobs/9/rerun"
extract_step_yaml "$WF" '^ *- name: Report an unarmed head' "$STATE/report.yaml"
grep -qF 'RERUN: ${{ steps.head-checks.outputs.rerun }}' "$STATE/report.yaml" || fail "the report does not read the settle step's command"
# shellcheck disable=SC2016 # the variable is the step's
[[ "$(grep -cF 'echo "::error::  $rerun_arm"' "$STATE/settle.sh")" == 2 ]] || fail "the settle step does not print the command for both classes that a re-run answers"
if grep -E '^ *echo .*gh run ' "$STATE/settle.sh" >&2; then fail "the settle step prints a \`gh run\` command"; fi

report() { # report <class>
  RERUN="$rerun" node "$root/scripts/unarmed-report_test.mjs" --workflow "$WF" --print "$1" > "$STATE/report.md" || fail "the report step failed for class $1"
  if grep 'gh run ' "$STATE/report.md" >&2; then fail "the report of class $1 names a \`gh run\` command"; fi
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
  control "a class with its own re-run" "says beside its last step when to re-run" 'text.replace("remedy1=\"1. re-upload that asset;", "remedy1=\"1. re-upload that asset, and rerun the review;")'
  control "a class that is not built" "classes are built" 'text.replace("          elif [ \"$DISCARDED_VERDICT\" = \"true\" ]; then\n", "          elif [ \"$REVIEW_RC\" = 99 ]; then\n            rootcause=\"**Root cause.** New.\"\n            remedy1=\"1. new.\"\n          elif [ \"$DISCARDED_VERDICT\" = \"true\" ]; then\n")'
  control "a re-run of a closed thread" "closed thread" 'text.replace("if [ \"${THREAD_CLOSED:-}\" = \"true\" ]", "if false")'
  control "a closed thread called open" "the thread is open" 'text.replace("              echo \"$thread_note\"\n            fi\n", "            fi\n            echo \"$thread_note\"\n")'
  control "a 5xx after a turn told as the provider's class" "the class is not 'engine-defective'" 'text.replace("[ -n \"$PROVIDER_ERROR\" ] && [ \"$ENGINE_DEFECTIVE\" != \"true\" ]", "[ -n \"$PROVIDER_ERROR\" ]")'
  control "a step number printed twice" "are numbered" 'text.replace("echo \"$remedy2\"; last=3; fi", "echo \"$remedy2\"; fi")'
  control "a remedy left out" "are numbered" 'text.replace("if [ -n \"$remedy2\" ]; then echo \"$remedy2\"; last=3; fi", "")'
  echo "ok  11 controls turn this test red"
fi
echo "recovery-commands_test: OK"
