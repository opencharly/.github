#!/usr/bin/env bash
# two-draws-certify_test.sh — the gate's model verdict, run as shipped.
#
# WHAT IT PINS.
#   - A `PASS` takes two draws: a first `PASS` is drawn again and the second draw is the run's
#     result. A first `BLOCK` and a failed draw are drawn once.
#   - The merge queue's `certify` step passes only when the latest verdict on the pull request is
#     the gate's `PASS` for its head, its description and the rules it was given. A later `BLOCK`, a
#     moved head, an edited description, changed rules, no verdict, and a verdict from another account
#     each fail it. Rules that cannot be read fail it too. A commit that changed no rule does not.
#   - A failed certification fails the required job, and `arm` runs only after that job succeeded.
#
# HOW. The steps' `run:` text is EXTRACTED from the workflow and run under `bash -eo pipefail`.
# `charly` and `gh` are stubs on PATH that serve fixtures; the message parser is the umbrella's
# own `cli.ts`, from a fresh clone of its `main` or from `HOP_CLI` when it names one on disk. Its
# command `rules` is a stub, because its own tests are the umbrella's. The `Rules:` line a verdict
# carries comes from the review job's own step, so the two jobs are tested against each other.
#
# Usage: bash scripts/two-draws-certify_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$ROOT/.github/workflows/pr-validator.yml"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

# shellcheck source=scripts/lib-org.sh
source "$ROOT/scripts/lib-org.sh"

REAL_CLI="${HOP_CLI:-}"
if [ -z "$REAL_CLI" ]; then
  git clone --quiet --depth 1 --filter=blob:none --no-checkout \
    --branch main https://github.com/opencharly/opencharly.git "$STATE/design-src"
  git -C "$STATE/design-src" checkout -q HEAD -- scripts/gh HOP.cue
  REAL_CLI="$STATE/design-src/scripts/gh/cli.ts"
fi
export REAL_CLI
[[ -s "$REAL_CLI" ]] || { echo "FAIL: the umbrella's HOP tools are not at $REAL_CLI" >&2; exit 1; }

fails=0
fail() { echo "  FAIL  $*" >&2; fails=$((fails + 1)); }
pass() { echo "  PASS  $*"; }

mkdir -p "$STATE/bin"

# --- the draws ---------------------------------------------------------------------------------
# The engine call: from the first line that clears the logs to the class derivation.
awk '
  !on && /rm -f "\$RUNNER_TEMP\/review.txt" "\$RUNNER_TEMP\/review.log" "\$RUNNER_TEMP\/review.first.log"/ { on = 1 }
  on && /# The engine names its terminal class/ { exit }
  on { print }
' "$WF" >"$STATE/draw.sh"
grep -q 'drawing again' "$STATE/draw.sh" || { echo "  FAIL  the review step draws once: no second draw in the extracted text" >&2; exit 1; }

# `charly review` stub: the n-th call writes the n-th verdict of $VERDICTS; FAILRC fails it.
cat >"$STATE/bin/charly" <<'STUB'
#!/usr/bin/env bash
n=$(($(cat "$CALLS" 2>/dev/null || echo 0) + 1)); echo "$n" >"$CALLS"
out=""; while [ $# -gt 0 ]; do [ "$1" = --out ] && out="$2"; shift; done
v=$(printf '%s' "$VERDICTS" | cut -d, -f"$n")
if [ -n "$v" ]; then printf 'draw %s\n\nVerdict: %s\n' "$n" "$v" >"$out"; fi
echo "stub draw $n"
exit "${FAILRC:-0}"
STUB
chmod +x "$STATE/bin/charly"

# draw_case <name> <verdicts> <failrc> <want_calls> <want_verdict>
draw_case() {
  local name="$1" dir="$STATE/draw-$1" calls verdict
  mkdir -p "$dir"
  PATH="$STATE/bin:$PATH" RUNNER_TEMP="$dir" CALLS="$dir/calls" VERDICTS="$2" FAILRC="$3" \
    bash -eo pipefail "$STATE/draw.sh" >"$dir/out" 2>&1 || { fail "$name: the step failed: $(tail -3 "$dir/out")"; return 0; }
  calls=$(cat "$dir/calls")
  verdict=$(sed -n 's/^Verdict: //p' "$dir/review.txt" 2>/dev/null || true)
  if [ "$calls" = "$4" ] && [ "$verdict" = "$5" ]; then pass "$name: $calls draw(s), verdict '${verdict:-none}'"
  else fail "$name: expected $4 draw(s) and '$5', got $calls and '$verdict'"; fi
}
draw_case pass-pass  PASS,PASS  0 2 PASS
draw_case pass-block PASS,BLOCK 0 2 BLOCK
draw_case block      BLOCK,PASS 0 1 BLOCK
draw_case failed     PASS,PASS  1 1 PASS

# --- the certification -------------------------------------------------------------------------
step() { # <name> <file>
  extract_step_run "$WF" "^ *- name: $1\$" "$2"
  [[ -s "$2" ]] || { echo "  FAIL  no step '$1' in the workflow" >&2; exit 1; }
}
step "The gate's PASS stands for this head, description and rules" "$STATE/certify.sh"
step "Give the engine the rules" "$STATE/give.sh"
step "Every job of the gate succeeded" "$STATE/validate.sh"

# `cli.ts`: the real one, but for `rules`, which gives the texts AGENTS and PROMPT name at --ref.
cat >"$STATE/cli.mjs" <<'STUB'
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
const a = process.argv.slice(2);
if (a[0] !== "rules") process.exit(spawnSync(process.execPath, [process.env.REAL_CLI, ...a], { stdio: "inherit" }).status);
if (process.env.RULES_RC) process.exit(Number(process.env.RULES_RC));
const flag = (n) => a[a.indexOf(n) + 1];
const dir = flag("--out");
mkdirSync(dir, { recursive: true });
const write = (name, text) => {
  writeFileSync(`${dir}/${name}`, text);
  return { path: `${dir}/${name}`, bytes: text.length, ...(process.env.NO_DIGEST ? {} : { sha256: createHash("sha256").update(text).digest("hex") }) };
};
const prompt = write("prompt.md", process.env.PROMPT ?? "You judge.");
console.log(JSON.stringify({ rules: `opencharly/opencharly@${flag("--ref")}`, prompt, files: [write("AGENTS.md", process.env.AGENTS ?? "C1"), write("DESIGN.md", "D-LAW-1")], reference_bytes: 9 }));
STUB

# `gh api` stub: the pull request, and its comments filtered by the step's own --jq.
cat >"$STATE/bin/gh" <<'STUB'
#!/usr/bin/env bash
jqf=""; path=""
while [ $# -gt 0 ]; do
  case "$1" in
    api|--paginate) ;;
    --jq) jqf="$2"; shift ;;
    *) path="$1" ;;
  esac
  shift
done
case "$path" in
  */pulls/*) cat "$FIX/pr.json" ;;
  */comments) jq -r "$jqf" "$FIX/comments.json" ;;
  *) echo "unexpected gh path $path" >&2; exit 1 ;;
esac
STUB
chmod +x "$STATE/bin/gh"

HEAD=1111111111111111111111111111111111111111
OTHER=2222222222222222222222222222222222222222
BODY=$'## PR\r\nFrom: someone\r\n\r\nthe description'
DIGEST=$(printf '%s' "$BODY" | sha256sum | cut -d' ' -f1)

THEN=3333333333333333333333333333333333333333 # the rules' commit at the review
NOW=4444444444444444444444444444444444444444  # and at the queue's run

# judged — the `rules` output of the review job at the commit THEN, for the texts of its environment.
judged() {
  local dir; dir=$(mktemp -d "$STATE/judged-XXXX")
  HOP_CLI="$STATE/cli.mjs" RULES_SHA="$THEN" PR_NUMBER=1 GITHUB_REPOSITORY=opencharly/fixture RUNNER_TEMP="$dir" \
    GITHUB_ENV="$dir/env" GITHUB_OUTPUT="$dir/out" bash -eo pipefail "$STATE/give.sh" >"$dir/log" 2>&1 || return 1
  sed -n 's/^rules=//p' "$dir/out"
}
RULES=$(judged)
[[ "$RULES" =~ ^opencharly/opencharly@$THEN\ sha256:[0-9a-f]{64}$ ]] || fail "the review job names its rules as '$RULES'"

# verdict <login> <PASS|BLOCK> <head> <digest> [<rules> [<the model's text>]] — one comment as JSON.
verdict() {
  printf '## %s\n\nFrom: pr-validator\nTo: someone\nHead: %s\n\n%s\n\nDescription: sha256:%s\n\n%s\n\nHarness: charly review\nSession: 77\nModel: DeepSeek Flash\nConfidence: documentation reviewed\n' \
    "$2" "$3" "${6:-Checked.}" "$4" "${5-Rules: $RULES}" | jq -Rs --arg login "$1" '{user: {login: $login}, body: .}'
}

# certify_case <name> <want: ok|refused> <comment json>...
certify_case() {
  local name="$1" want="$2" dir="$STATE/certify-$1" rc=0 got
  shift 2
  mkdir -p "$dir/fix"
  jq -n --arg head "$HEAD" --arg body "$BODY" '{head: {sha: $head}, body: $body}' >"$dir/fix/pr.json"
  if [ $# -gt 0 ]; then printf '%s\n' "$@" | jq -s . >"$dir/fix/comments.json"; else echo '[]' >"$dir/fix/comments.json"; fi
  PATH="$STATE/bin:$PATH" FIX="$dir/fix" RUNNER_TEMP="$dir" HOP_CLI="$STATE/cli.mjs" PR_NUMBER=1 RULES_SHA="$NOW" \
    GITHUB_REPOSITORY=opencharly/fixture bash -eo pipefail "${CERTIFY:-$STATE/certify.sh}" >"$dir/out" 2>&1 || rc=$?
  got=ok; [ "$rc" -eq 0 ] || got=refused
  CERTIFIED=$got
  if [ -n "${CERTIFY:-}" ]; then return 0; fi
  if [ "$got" = "$want" ] && { [ -z "${SAYS:-}" ] || grep -q -- "$SAYS" "$dir/out"; }; then pass "$name: $got"
  else fail "$name: expected $want, got $got: $(tail -3 "$dir/out")"; fi
}
G='github-actions[bot]'
certify_case passed        ok      "$(verdict "$G" PASS "$HEAD" "$DIGEST")"
certify_case later-block   refused "$(verdict "$G" PASS "$HEAD" "$DIGEST")" "$(verdict "$G" BLOCK "$HEAD" "$DIGEST")"
certify_case later-pass    ok      "$(verdict "$G" BLOCK "$HEAD" "$DIGEST")" "$(verdict "$G" PASS "$HEAD" "$DIGEST")"
certify_case moved-head    refused "$(verdict "$G" PASS "$OTHER" "$DIGEST")"
certify_case edited-body   refused "$(verdict "$G" PASS "$HEAD" 0000000000000000000000000000000000000000000000000000000000000000)"
certify_case no-verdict    refused
certify_case other-account refused "$(verdict someone PASS "$HEAD" "$DIGEST")"

PASSED=$(verdict "$G" PASS "$HEAD" "$DIGEST")
SAYS="$NOW" AGENTS="C1, changed" certify_case changed-rules refused "$PASSED"
SAYS="actions/runs/77/rerun" PROMPT="You judge kindly." certify_case changed-prompt refused "$PASSED"
RULES_RC=5 certify_case rules-unreadable refused "$PASSED"
NO_DIGEST=1 certify_case rules-without-digest refused "$PASSED"
certify_case verdict-names-no-rules refused "$(verdict "$G" PASS "$HEAD" "$DIGEST" "")"
certify_case verdict-names-the-commit-alone refused "$(verdict "$G" PASS "$HEAD" "$DIGEST" "Rules: opencharly/opencharly@$NOW")"
# The model's text can quote the line the queue would like to read; the gate's own line follows it.
CHANGED=$(AGENTS="C1, changed" judged)
QUOTED_RULES=$(verdict "$G" PASS "$HEAD" "$DIGEST" "Rules: $RULES" "Rules: $CHANGED")
QUOTED_DIGEST=$(verdict "$G" PASS "$HEAD" 0000000000000000000000000000000000000000000000000000000000000000 "Rules: $RULES" "Description: sha256:$DIGEST")
AGENTS="C1, changed" certify_case quoted-rules refused "$QUOTED_RULES"
certify_case quoted-description refused "$QUOTED_DIGEST"

# --- the required job, and what arms -------------------------------------------------------------
# validate_case <name> <want> <queue> <results>
validate_case() {
  local got=ok
  RESULTS="$4" QUEUE="$3" bash -eo pipefail "$STATE/validate.sh" >"$STATE/validate.out" 2>&1 || got=refused
  if [ "$got" = "$2" ]; then pass "$1: $got"; else fail "$1: expected $2, got $got"; fi
}
validate_case queue-certified      ok      true  "static=success review=skipped certify=success"
validate_case queue-not-certified  refused true  "static=success review=skipped certify=failure"
validate_case queue-without-rules  refused true  "static=success review=skipped certify=skipped"
validate_case review-without-rules refused false "static=success review=failure certify=skipped"
if python3 -I - "$WF" <<'PY'
import sys
import yaml
jobs = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]
assert "certify" in jobs["validate"]["needs"]
# What the certification reads: the contents, the pull request and its comments.
assert jobs["certify"]["permissions"] == {"contents": "read", "pull-requests": "read", "issues": "read"}
assert "validate" in jobs["arm"]["needs"]
assert "needs.validate.result == 'success'" in jobs["arm"]["if"], jobs["arm"]["if"]
assert "needs.validate.outputs.verdict == 'PASS'" in jobs["arm"]["if"], jobs["arm"]["if"]
# Both jobs digest the rules by one line, or an unchanged rule would read as a changed one.
line = [l.strip() for l in open(sys.argv[1], encoding="utf-8") if l.strip().startswith("given=$(jq")]
assert len(line) == 2 and line[0] == line[1], line
PY
then pass "a run that is not certified arms nothing, and both jobs digest the rules alike"
else fail "the wiring of certify, validate and arm"; fi

# --- the controls: a broken copy of the step certifies what it must refuse ------------------------
# control <name> <sed program> <comment> — the rules' texts are the caller's environment.
control() {
  sed -E "$2" "$STATE/certify.sh" >"$STATE/broken.sh"
  if cmp -s "$STATE/certify.sh" "$STATE/broken.sh"; then fail "control '$1' changed nothing: its line moved"; return 0; fi
  CERTIFY="$STATE/broken.sh" certify_case "control-$1" refused "$3"
  if [ "$CERTIFIED" = ok ]; then pass "control '$1' is caught"; else fail "control '$1' was not caught"; fi
}
AGENTS="C1, changed" control "the rules are not compared" 's/!= "sha256:\$\{rules_sha256\}"/= never/' "$PASSED"
AGENTS="C1, changed" control "the first Rules line counts" 's/tail -n 1/head -n 1/' "$QUOTED_RULES"
control "the first Description line counts" 's/tail -n 1/head -n 1/' "$QUOTED_DIGEST"

[ "$fails" -eq 0 ] || { echo "two-draws-certify: $fails finding(s)" >&2; exit 1; }
echo "two-draws-certify: OK"
