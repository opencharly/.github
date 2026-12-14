#!/usr/bin/env bash
# two-draws-certify_test.sh — the gate's model verdict, run as shipped.
#
# WHAT IT PINS.
#   - A `PASS` takes two draws: a first `PASS` is drawn again and the second draw is the run's
#     result. A first `BLOCK` and a failed draw are drawn once.
#   - The merge queue's `certify` step passes only when the latest verdict on the pull request is
#     the gate's `PASS` for its head and its description; a later `BLOCK`, a moved head, an edited
#     description, no verdict, and a verdict from another account each fail it.
#
# HOW. The steps' `run:` text is EXTRACTED from the workflow and run under `bash -eo pipefail`.
# `charly` and `gh` are stubs on PATH that serve fixtures; the message parser is the umbrella's
# own `cli.ts`, from a fresh clone of its `main` or from `HOP_CLI` when it names one on disk.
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
extract_step_run "$WF" "^ *- name: The gate's PASS stands for this head and description\$" "$STATE/certify.sh"
[[ -s "$STATE/certify.sh" ]] || { echo "  FAIL  no certify step: the queue run is not certified" >&2; exit 1; }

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

# verdict <login> <PASS|BLOCK> <head> <digest> — one comment as JSON.
verdict() {
  printf '## %s\n\nFrom: pr-validator\nTo: someone\nHead: %s\n\nChecked.\n\nDescription: sha256:%s\n\nHarness: charly review\nSession: 1\nModel: DeepSeek Flash\nConfidence: documentation reviewed\n' \
    "$2" "$3" "$4" | jq -Rs --arg login "$1" '{user: {login: $login}, body: .}'
}

# certify_case <name> <want: ok|refused> <comment json>...
certify_case() {
  local name="$1" want="$2" dir="$STATE/certify-$1" rc=0 got
  shift 2
  mkdir -p "$dir/fix"
  jq -n --arg head "$HEAD" --arg body "$BODY" '{head: {sha: $head}, body: $body}' >"$dir/fix/pr.json"
  if [ $# -gt 0 ]; then printf '%s\n' "$@" | jq -s . >"$dir/fix/comments.json"; else echo '[]' >"$dir/fix/comments.json"; fi
  PATH="$STATE/bin:$PATH" FIX="$dir/fix" RUNNER_TEMP="$dir" HOP_CLI="$REAL_CLI" PR_NUMBER=1 \
    GITHUB_REPOSITORY=opencharly/fixture bash -eo pipefail "$STATE/certify.sh" >"$dir/out" 2>&1 || rc=$?
  got=ok; [ "$rc" -eq 0 ] || got=refused
  if [ "$got" = "$want" ]; then pass "$name: $got"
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

[ "$fails" -eq 0 ] || { echo "two-draws-certify: $fails finding(s)" >&2; exit 1; }
echo "two-draws-certify: OK"
