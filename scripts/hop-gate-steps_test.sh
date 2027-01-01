#!/usr/bin/env bash
# hop-gate-steps_test.sh — the reusable validator's HOP steps, run as shipped.
#
# WHAT IT PINS. Every HOP message the `contract` and `review` jobs read or write goes through the umbrella's
# ONE parser and writer (`scripts/gh/cli.ts`, HOP.md section 2):
#   - `Resolve the author the gate addresses` reads the `From:` of the `PR` description;
#   - `Name the threads the engine reads` names the issue that description implements;
#   - `Post the verdict` writes `PASS`/`BLOCK` to the author on the judged head, the review
#     without its `Verdict:` line, signed with the model, and refuses when no model is named;
#   - `Post the contract's BLOCK` writes every finding by its rule id, signed with no `Model:`;
#   - `Post INCONCLUSIVE evidence` writes the `RCA` notice, naming the head when it is a commit.
#
# HOW. Each step's `run:` text is EXTRACTED from the workflow (extract_step_run) and run under
# `bash -eo pipefail`, GitHub's own shell. The seam is `HOP_CLI`, the tool path the workflow
# configures: here it names a wrapper that adds `--dry-run` to `comment`, so the shipped command
# judges the message against the real thread and prints it, and nothing is posted. The thread
# is merged opencharly/opencharly#2795 — a `PR` description from `dgm-svc-worker` that implements
# opencharly/opencharly#2794 — read live from GitHub; with no GitHub credential the test is
# skipped visibly (C9). The umbrella's tools come from a fresh clone of its `main`, or from
# `HOP_CLI` when it names a checkout already on disk.
#
# Usage: bash scripts/hop-gate-steps_test.sh
# exit 0 clean (or skipped) · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$ROOT/.github/workflows/pr-validator.yml"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

# shellcheck source=scripts/lib-org.sh
source "$ROOT/scripts/lib-org.sh"

if ! gh auth token >/dev/null 2>&1 && [ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]; then
  echo "SKIP  hop-gate-steps: no GitHub credential — the steps read a live thread (C9)"
  exit 0
fi
GH_TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-$(gh auth token)}}"
export GH_TOKEN

# The steps read a live thread through GitHub's GraphQL API with this credential. A spent quota
# answers RATE_LIMITED on every step, which would read as a finding about the code, so the test
# skips visibly, naming the quota, before any clone or step runs (C9). A quota that cannot be
# read fails the test rather than skipping it.
quota="$(gh api rate_limit --jq '.resources.graphql | "\(.remaining) \(.reset)"')" \
  || { echo "FAIL: hop-gate-steps: cannot read the GitHub GraphQL quota" >&2; exit 1; }
read -r quota_remaining quota_reset <<<"$quota"
if [ "${quota_remaining:-0}" -le 0 ]; then
  echo "SKIP  hop-gate-steps: GitHub GraphQL quota exhausted (remaining=0/5000; resets $(date -u -d "@${quota_reset:-0}" +%Y-%m-%dT%H:%M:%SZ)) — the steps read a live thread (C9)"
  exit 0
fi

REAL_CLI="${HOP_CLI:-}"
if [ -z "$REAL_CLI" ]; then
  git clone --quiet --depth 1 --filter=blob:none --no-checkout \
    --branch main https://github.com/opencharly/opencharly.git "$STATE/design-src"
  git -C "$STATE/design-src" checkout -q HEAD -- scripts/gh
  REAL_CLI="$STATE/design-src/scripts/gh/cli.ts"
fi
[[ -s "$REAL_CLI" ]] || { echo "FAIL: the umbrella's HOP tools are not at $REAL_CLI" >&2; exit 1; }

cat >"$STATE/hop-dry.mjs" <<WRAP
import { spawnSync } from "node:child_process";
const args = process.argv.slice(2);
const r = spawnSync("node", ["$REAL_CLI", ...args, ...(args[0] === "comment" ? ["--dry-run"] : [])], { stdio: "inherit" });
process.exit(r.status ?? 1);
WRAP

export HOP_CLI="$STATE/hop-dry.mjs" GH_STATE_DIR="$STATE/hop-state" RUNNER_TEMP="$STATE" \
  GITHUB_REPOSITORY="opencharly/opencharly" GITHUB_SERVER_URL="https://github.com" GITHUB_RUN_ID=1 \
  PR_NUMBER=2795
HEAD_SHA=b187ca12837fd289cb4a16f3f5a5dcf4cf302a5b

fails=0
fail() { echo "  FAIL  $*" >&2; fails=$((fails + 1)); }
pass() { echo "  PASS  $*"; }

# run_step <selector> <outfile> — the step's shipped `run:` text, its stdout to <outfile>.
run_step() {
  local sel="$1" out="$2"
  extract_step_run "$WF" "$sel" "$STATE/step.sh"
  [[ -s "$STATE/step.sh" ]] || { fail "no shipped run: text for $sel"; return 1; }
  : >"$STATE/github-output"
  GITHUB_OUTPUT="$STATE/github-output" bash -eo pipefail "$STATE/step.sh" >"$out" 2>"$out.err"
}

# 1. the author: the `From:` of the PR description.
if run_step '^ *- name: Resolve the author the gate addresses$' "$STATE/author.out" &&
   grep -qx 'slug=dgm-svc-worker' "$STATE/github-output"; then
  pass "the author is the From: of the PR description (dgm-svc-worker)"
else fail "the author step did not name dgm-svc-worker: $(cat "$STATE/github-output" "$STATE/author.out.err" 2>/dev/null | head -3)"; fi

# 2. the threads: the issue the PR description implements.
if run_step '^ *- name: Name the threads the engine reads$' "$STATE/threads.out" &&
   grep -qx 'issues=opencharly/opencharly#2794' "$STATE/github-output"; then
  pass "the threads name the implemented issue (opencharly/opencharly#2794)"
else fail "the threads step did not name the issue: $(cat "$STATE/github-output" "$STATE/threads.out.err" 2>/dev/null | head -3)"; fi

# 3. the verdict: PASS to the author on the judged head, without its Verdict: line, signed.
printf '## Review — PASS\n\nChecked.\n\nVerdict: PASS\n' >"$STATE/review.txt"
if VERDICT=PASS AUTHOR=dgm-svc-worker REVIEWED_HEAD="$HEAD_SHA" PROVIDER=deepseek MODEL=deepseek-flash RULES=opencharly/opencharly@abc \
     run_step '^ *- name: Post the verdict$' "$STATE/verdict.out" &&
   python3 -I - "$STATE/verdict.out" "$HEAD_SHA" <<'PY'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
assert t.startswith(f"## PASS\n\nFrom: pr-validator\nTo: dgm-svc-worker\nHead: {sys.argv[2]}\n\n"), t[:200]
assert "Verdict:" not in t, "the Verdict: line was posted"
assert "\nRules: opencharly/opencharly@abc\n" in t, "the verdict does not name the commit of the rules"
assert "[View action run](https://github.com/opencharly/opencharly/actions/runs/1)" in t, t
assert t.rstrip().endswith("Harness: charly review\nSession: 1\nModel: deepseek deepseek-flash\nConfidence: documentation reviewed"), t[-200:]
PY
then pass "the verdict is HOP's PASS on the head, its Verdict: line dropped, signed with the model"
else fail "the verdict step: $(head -c 400 "$STATE/verdict.out" "$STATE/verdict.out.err" 2>/dev/null)"; fi

if VERDICT=PASS AUTHOR=dgm-svc-worker REVIEWED_HEAD="$HEAD_SHA" PROVIDER='' MODEL='' \
     run_step '^ *- name: Post the verdict$' "$STATE/verdict-nomodel.out"; then
  fail "the verdict step posted with no model named"
elif grep -q 'cannot name the model' "$STATE/verdict-nomodel.out"; then
  pass "the verdict step refuses when no model is named"
else fail "the verdict step failed without naming the model: $(head -c 300 "$STATE/verdict-nomodel.out.err")"; fi

# 4. the contract's BLOCK: every finding by its rule id, signed with no Model:.
printf '{"item":"opencharly/opencharly#2795","head":"%s","author":"dgm-svc-worker","findings":[{"id":"L1","what":"one"},{"id":"C3","what":"two"}]}' "$HEAD_SHA" >"$STATE/contract.json"
if AUTHOR=dgm-svc-worker RULES_SHA=abc run_step "^ *- name: Post the contract's BLOCK$" "$STATE/block.out" &&
   python3 -I - "$STATE/block.out" "$HEAD_SHA" <<'PY'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
assert t.startswith(f"## BLOCK\n\nFrom: pr-validator\nTo: dgm-svc-worker\nHead: {sys.argv[2]}\n\n"), t[:200]
assert "1. **L1 — one**\n2. **C3 — two**" in t, t
assert "from the umbrella at `abc`" in t, t
assert "Model:" not in t, "an automation signs with no Model:"
assert t.rstrip().endswith("Harness: node scripts/gh/cli.ts pr-check\nSession: 1\nConfidence: analysed on a live system"), t[-200:]
PY
then pass "the contract's BLOCK names each finding by its rule id, with no Model:"
else fail "the contract's BLOCK step: $(head -c 400 "$STATE/block.out" "$STATE/block.out.err" 2>/dev/null)"; fi

# 5. the RCA notice: the head when it is a commit, none otherwise.
printf '**validator INCONCLUSIVE** — no review verdict was produced\n\n- Verdict class: infra (does NOT count)\n' >"$STATE/inconclusive-comment.md"
if REVIEWED_HEAD="$HEAD_SHA" run_step '^ *- name: Post INCONCLUSIVE evidence$' "$STATE/rca.out" &&
   python3 -I - "$STATE/rca.out" "$HEAD_SHA" <<'PY'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
assert t.startswith(f"## RCA\n\nFrom: pr-validator\nHead: {sys.argv[2]}\n\n**validator INCONCLUSIVE**"), t[:200]
assert "Verdict class: infra" in t and "Model:" not in t, t
PY
then pass "the RCA notice names the judged head and signs with no Model:"
else fail "the RCA notice step: $(head -c 400 "$STATE/rca.out" "$STATE/rca.out.err" 2>/dev/null)"; fi
if REVIEWED_HEAD='' run_step '^ *- name: Post INCONCLUSIVE evidence$' "$STATE/rca-nohead.out" &&
   ! grep -q '^Head:' "$STATE/rca-nohead.out"; then
  pass "the RCA notice with no judged head carries no Head:"
else fail "the RCA notice without a head: $(head -c 300 "$STATE/rca-nohead.out" "$STATE/rca-nohead.out.err" 2>/dev/null)"; fi

if [ "$fails" -ne 0 ]; then
  echo "hop-gate-steps: $fails finding(s)" >&2
  exit 1
fi
echo "hop-gate-steps: OK (the author, the threads, the verdict, the contract's BLOCK and the RCA notice go through the umbrella's one parser and writer)"
