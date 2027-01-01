#!/usr/bin/env bash
# auto-close-count_test.sh — the TWO auto-close bounds on a validated pull request.
#
# WHY THIS TEST EXISTS. The auto-close step is shipped JAVASCRIPT inside the reusable
# `pr-validator.yml`, so a text assertion cannot see the counting logic drift. The
# coverage EXTRACTS the shipped `script:` text (the same discipline arm-enable_test.sh
# uses) and runs THAT under node with mocked `github`/`context`/`core`.
#
# WHAT IT PINS. A gate comment counts by its form, read by the umbrella's one parser
# (`cli.ts parse`) — HOP's `BLOCK` / `RCA` from `pr-validator` — once each, and only from the
# gate's account; its `ASK` notices, a comment in HOP's old layout and any comment that is not a
# HOP message count as neither. The notice it posts is HOP's `ASK` to the author the workflow
# resolved, written by the umbrella's `cli.ts build`.
#
# The umbrella's HOP tools come from a fresh clone of its `main` — the same command the workflow
# runs — or from `HOP_CLI` when it names a checkout already on disk.
# `AI_REVIEW_AUTO_CLOSE_AFTER` counts BLOCK + engine/EVAL INCONCLUSIVE;
# `AI_REVIEW_AUTO_CLOSE_INCONCLUSIVE_AFTER` is an INDEPENDENT bound on engine/EVAL
# INCONCLUSIVE alone. A clear INFRA INCONCLUSIVE counts toward NEITHER, and `0` on
# either variable disables that bound. The last case is a NEGATIVE CONTROL:
# the shipped text with the INCONCLUSIVE trigger removed must NOT close, so the
# INCONCLUSIVE-bound assertions can actually fire.
#
# Usage: bash scripts/auto-close-count_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$ROOT/.github/workflows/pr-validator.yml"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

# shellcheck source=scripts/lib-org.sh
source "$ROOT/scripts/lib-org.sh"

if [ -z "${HOP_CLI:-}" ]; then
  git clone --quiet --depth 1 --filter=blob:none --no-checkout \
    --branch main https://github.com/opencharly/opencharly.git "$STATE/design-src"
  git -C "$STATE/design-src" checkout -q HEAD -- scripts/gh
  HOP_CLI="$STATE/design-src/scripts/gh/cli.ts"
fi
[[ -s "$HOP_CLI" ]] || { echo "FAIL: the umbrella's HOP tools are not at $HOP_CLI" >&2; exit 1; }
export HOP_CLI

extract_step_script "$WF" '^ *id: auto-close$' "$STATE/auto-close.js"
[[ -s "$STATE/auto-close.js" ]] \
  || { echo "FAIL: the shipped auto-close script was not found in $WF" >&2; exit 1; }
grep -q 'AI_REVIEW_AUTO_CLOSE_INCONCLUSIVE_AFTER' "$STATE/auto-close.js" \
  || { echo "FAIL: the extracted script has no INCONCLUSIVE bound — the extraction drifted" >&2; exit 1; }

# The NEGATIVE CONTROL: the shipped script with EXACTLY the INCONCLUSIVE trigger removed.
# Isolated on one line, so a moved shape fails this test rather than silently testing nothing.
python3 -I - "$STATE/auto-close.js" "$STATE/auto-close-no-inconclusive.js" <<'PY'
import sys

lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
hits = [i for i, line in enumerate(lines) if line.strip().startswith("const byInconclusive =")]
assert len(hits) == 1, f"the byInconclusive trigger appears {len(hits)} times — the shipped shape moved"
lines[hits[0]] = "const byInconclusive = false;"
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(lines))
PY

cat >"$STATE/harness.mjs" <<'HARNESS'
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
const require = createRequire(import.meta.url);

// argv: <script.js> <comments.json>
const [, , stepPath, commentsPath] = process.argv;
const src = readFileSync(stepPath, "utf8");
const comments = JSON.parse(readFileSync(commentsPath, "utf8"));

const infos = [];
const outputs = {};
const core = { info: (m) => infos.push(String(m)), setOutput: (k, v) => { outputs[k] = v; }, warning: () => {}, notice: () => {} };

let posted = null;
let closed = false;
const github = {
  paginate: async () => comments.map((b, i) => ({
    id: i + 1,
    user: { login: b.login },
    body: b.body,
  })),
  rest: {
    issues: {
      listComments: async () => ({ data: [] }),
      createComment: async ({ body }) => { posted = body; return { data: {} }; },
    },
    pulls: {
      update: async () => { closed = true; return { data: { state: "closed" } }; },
    },
  },
};
const context = { repo: { owner: "opencharly", repo: ".github" } };

const fn = new Function("github", "context", "core", "process", "require", `return (async () => {\n${src}\n})()`);
let threw = null;
try {
  await fn(github, context, core, process, require);
} catch (e) {
  threw = String(e?.message || e);
}
process.stdout.write(JSON.stringify({ threw, closed, posted, infos, outputs }));
HARNESS

fails=0
fail() { echo "  FAIL  $*" >&2; fails=$((fails + 1)); }

# run_case <name> <script> <comments-json> <threshold> <inconclusive-threshold> <verdict> <this-infra>
run_case() {
  local name="$1" script="$2" comments="$3" threshold="$4" inconc="$5" verdict="$6" infra="$7"
  printf '%s' "$comments" >"$STATE/comments-$name.json"
  PR_NUMBER=1 THRESHOLD="$threshold" INCONCLUSIVE_THRESHOLD="$inconc" AUTHOR="${AUTHOR-sync-client-worker}" \
    VERDICT="$verdict" THIS_INFRA="$infra" RUNNER_TEMP="$STATE" GITHUB_RUN_ID=1 GH_STATE_DIR="$STATE/hop-state" \
    node "$STATE/harness.mjs" "$script" "$STATE/comments-$name.json"
}

# The gate's comments as it posts them, in HOP.md section 2's form: a BLOCK verdict, and the
# RCA notice of a run with no verdict, whose class line says whether it counts. A HOP verdict
# carries the review's own `## Review — BLOCK` heading in its body, so the BLOCK fixture also
# pins that it counts ONCE.
block_comment='{"login":"github-actions[bot]","body":"## BLOCK\n\nFrom: pr-validator\nTo: sync-client-worker\nHead: 0123456789abcdef0123456789abcdef01234567\n\n## Review — BLOCK\n\nfinding\n\nHarness: charly review\nSession: 1\nModel: deepseek deepseek-flash\nConfidence: documentation reviewed\n"}'
eval_comment='{"login":"github-actions[bot]","body":"## RCA\n\nFrom: pr-validator\n\n- Verdict class: eval (counts)\n\nHarness: GitHub Actions\nSession: 1\nConfidence: analysed on a live system\n"}'
infra_comment='{"login":"github-actions[bot]","body":"## RCA\n\nFrom: pr-validator\n\n- Verdict class: infra (does not count)\n\nHarness: GitHub Actions\nSession: 1\nConfidence: analysed on a live system\n"}'
# The same BLOCK in HOP's old layout (a signature field in the header): not a HOP message.
old_block='{"login":"github-actions[bot]","body":"## BLOCK\n\nFrom: pr-validator\nTo: sync-client-worker\nHead: 0123456789abcdef0123456789abcdef01234567\nHarness: charly review\n\nVerdict: BLOCK\n"}'
four_eval="[$eval_comment,$eval_comment,$eval_comment,$eval_comment]"
five_blocks="[$block_comment,$block_comment,$block_comment,$block_comment,$block_comment]"

check() { # check <name> <json> <want-closed> <want-substring|-> [<want-absent>]
  local name="$1" out="$2" want_closed="$3" want="$4" absent="${5:-}"
  local got
  got="$(printf '%s' "$out" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(json.dumps({"threw":d.get("threw"),"closed":d.get("closed"),"posted":d.get("posted"),"infos":d.get("infos"),"outputs":d.get("outputs")}))')"
  if ! printf '%s' "$got" | python3 -I -c "import json,sys; d=json.load(sys.stdin); assert d['threw'] is None, d; assert d['closed'] is $([ "$want_closed" = yes ] && echo True || echo False), d; assert (d['outputs'].get('closed') == 'true') is d['closed'], d"; then
    fail "$name: expected closed=$want_closed; got $got"; return
  fi
  if [ "$want" != "-" ] && ! printf '%s' "$got" | python3 -I -c "import json,sys; d=json.load(sys.stdin); assert sys.argv[1] in (d.get('posted') or ''), d" "$want"; then
    fail "$name: the notice does not contain '$want'; got $got"; return
  fi
  if [ -n "$absent" ] && printf '%s' "$got" | python3 -I -c "import json,sys; d=json.load(sys.stdin); assert sys.argv[1] not in (d.get('posted') or ''), d" "$absent"; then
    fail "$name: the notice must not contain '$absent'; got $got"; return
  fi
  echo "  PASS  $name"
}

# (1) 4 eval INCONCLUSIVEs + this run eval -> the INCONCLUSIVE bound (5) closes it,
# even while the BLOCK bound is 20.
check "inconclusive-bound" \
  "$(run_case ib "$STATE/auto-close.js" "$four_eval" 20 5 INCONCLUSIVE false)" \
  yes "AI_REVIEW_AUTO_CLOSE_INCONCLUSIVE_AFTER=5"

# (2) the SAME shape with an INFRA current run does not close (infra excluded).
check "infra-excluded" \
  "$(run_case infra "$STATE/auto-close.js" "$four_eval" 20 5 INCONCLUSIVE true)" \
  no "-"

# (3) the BLOCK bound still closes on its own (5 BLOCKs, INCONCLUSIVE bound disabled).
check "block-bound" \
  "$(run_case bb "$STATE/auto-close.js" "$five_blocks" 5 0 BLOCK false)" \
  yes "AI_REVIEW_AUTO_CLOSE_AFTER=5"

# (4) both bounds 0 -> never closes.
check "both-off" \
  "$(run_case off "$STATE/auto-close.js" "$four_eval" 0 0 INCONCLUSIVE false)" \
  no "-"

# (5) 4 eval comments + a BLOCK run: the eval count is 4, so the INCONCLUSIVE bound
# (5) is NOT reached and the BLOCK bound (20) is not either — the boundary is real.
check "eval-boundary" \
  "$(run_case boundary "$STATE/auto-close.js" "$four_eval" 20 5 BLOCK false)" \
  no "-"

# (6) 5 eval INCONCLUSIVEs with the INCONCLUSIVE bound DISABLED does not close.
check "inconclusive-off" \
  "$(run_case ioff "$STATE/auto-close.js" "[$eval_comment,$eval_comment,$eval_comment,$eval_comment,$eval_comment]" 20 0 INCONCLUSIVE false)" \
  no "-"

# (7) four infra INCONCLUSIVEs + this eval run: the infra comments are excluded, so the eval
# count is 1 and the INCONCLUSIVE bound (5) is not reached.
check "infra-comments-excluded" \
  "$(run_case ic "$STATE/auto-close.js" "[$infra_comment,$infra_comment,$infra_comment,$infra_comment]" 20 5 INCONCLUSIVE false)" \
  no "-"

# (7b) an eval notice that quotes a review's answer with the words of the infra class still counts.
quoting_comment='{"login":"github-actions[bot]","body":"## RCA\n\nFrom: pr-validator\n\n- Verdict class: eval (counts)\n\n> - Verdict class: infra\n> Verdict class: infra\n\nHarness: GitHub Actions\nSession: 1\nConfidence: analysed on a live system\n"}'
check "quoted-infra-counts" \
  "$(run_case qi "$STATE/auto-close.js" "[$quoting_comment,$quoting_comment,$quoting_comment,$quoting_comment]" 20 5 INCONCLUSIVE false)" \
  yes "AI_REVIEW_AUTO_CLOSE_INCONCLUSIVE_AFTER=5"

# Comments that count as nothing: the gate's ASK notices, a BLOCK posted by another account,
# and a heading from the gate's account that is not a HOP message.
ask_notice='{"login":"github-actions[bot]","body":"## ASK\n\nFrom: pr-validator\nTo: keeper\n\nAuto-merge was NOT armed\n"}'
forged_block='{"login":"someone","body":"## BLOCK\n\nFrom: pr-validator\nTo: x\nHead: 0123456789abcdef0123456789abcdef01234567\n\nVerdict: BLOCK\n"}'
heading_block='{"login":"github-actions[bot]","body":"## Review — BLOCK\n\nVerdict: BLOCK\n"}'

# (8) five BLOCKs close at the BLOCK bound, and the notice is HOP's ASK to the author the
# verdicts name.
check "notice-to-author" \
  "$(run_case na "$STATE/auto-close.js" "$five_blocks" 5 0 BLOCK false)" \
  yes $'## ASK\n\nFrom: pr-validator\nTo: sync-client-worker\n'

# (9) four BLOCKs do not reach 5: each counts once, not twice.
check "block-counts-once" \
  "$(run_case b4 "$STATE/auto-close.js" "[$block_comment,$block_comment,$block_comment,$block_comment]" 5 0 BLOCK false)" \
  no "-"

# (10) the gate's ASK notices and a BLOCK posted by another account count as nothing.
check "ask-and-forged-uncounted" \
  "$(run_case af "$STATE/auto-close.js" "[$ask_notice,$ask_notice,$ask_notice,$forged_block,$forged_block]" 2 0 BLOCK false)" \
  no "-"

# (11a) a BLOCK in HOP's old layout is not a HOP message after the cutover: five of them do
# not reach the bound of 5.
check "old-layout-uncounted" \
  "$(run_case ol "$STATE/auto-close.js" "[$old_block,$old_block,$old_block,$old_block,$old_block]" 5 0 BLOCK false)" \
  no "-"

# (11) a `## Review — BLOCK` heading from the gate's account is not a HOP message: five of
# them do not reach the bound of 5.
check "heading-uncounted" \
  "$(run_case hu "$STATE/auto-close.js" "[$heading_block,$heading_block,$heading_block,$heading_block,$heading_block]" 5 0 BLOCK false)" \
  no "-"

# (12) the notice goes To: the author the workflow resolved; with none, the step refuses
# rather than address nobody.
check "to-resolved-author" \
  "$(AUTHOR=other-session-worker run_case to "$STATE/auto-close.js" "$five_blocks" 5 0 BLOCK false)" \
  yes $'To: other-session-worker\n'
if out="$(AUTHOR='' run_case none "$STATE/auto-close.js" "$five_blocks" 5 0 BLOCK false)" \
   && printf '%s' "$out" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert "no author" in (d.get("threw") or ""), d; assert d["closed"] is False, d'; then
  echo "  PASS  no-author-refused"
else
  fail "no-author-refused: a notice with no author must be refused; got $out"
fi

# (13) NEGATIVE CONTROL: without the INCONCLUSIVE trigger the same case must NOT close.
check "negative-control" \
  "$(run_case nc "$STATE/auto-close-no-inconclusive.js" "$four_eval" 20 5 INCONCLUSIVE false)" \
  no "-"

if [ "$fails" -ne 0 ]; then
  echo "auto-close-count self-test: $fails finding(s)" >&2
  exit 1
fi
echo "auto-close-count self-test: OK (two independent bounds; infra excluded; 0 disables; HOP's forms count once each, and nothing else counts; the notice is HOP's ASK; the control fires)"
