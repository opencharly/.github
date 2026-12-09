#!/usr/bin/env bash
# The post-run enqueue step's OWN coverage (opencharly/.github#448).
#
# WHY THIS TEST EXISTS. The arm step cannot enqueue: it runs INSIDE the required workflow, so GitHub
# refuses `enqueuePullRequest` with "Required workflow … is still running". The enqueue therefore
# lives in tag-on-merge, after the validator run completed. This test extracts the SHIPPED step text
# from the workflow and runs THAT (the same text production runs) against a mocked GitHub, asserting
# the four outcomes: an open armed PR on a queue branch is enqueued and verified; an unarmed PR is
# skipped; a base branch without a queue is skipped; a failing mutation warns and never throws.
#
#   node   — the extracted script executes under node with a mocked `github`, `context`, `core`.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
WF="$root/.github/workflows/tag-on-merge.yml"

# shellcheck source=scripts/lib-org.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-org.sh"
extract_step_script "$WF" '^ *id: enqueue-after-run$' "$STATE/enqueue.js"
[[ -s "$STATE/enqueue.js" ]] \
  || { echo "FAIL: the shipped enqueue step was not found in $WF" >&2; exit 1; }
grep -q 'enqueuePullRequest' "$STATE/enqueue.js" \
  || { echo "FAIL: the extracted script has no enqueue mutation — the extraction drifted" >&2; exit 1; }

cat >"$STATE/harness.mjs" <<'HARNESS'
import { readFileSync } from "node:fs";
const [, , stepPath, mode] = process.argv;
const src = readFileSync(stepPath, "utf8");
const infos = [], warnings = [];
const core = { info: (m) => infos.push(String(m)), warning: (m) => warnings.push(String(m)), notice: () => {} };
const armed = mode !== "unarmed";
const queuedBase = mode !== "no-queue";
const pr = { id: "PR_1", state: "OPEN", baseRefName: "main",
  autoMergeRequest: armed ? { mergeMethod: "MERGE" } : null, mergeQueueEntry: null };
let entry = null;
const graphql = async (q, vars) => {
  const s = String(q);
  if (s.includes("mergeQueue(branch:")) return { repository: { mergeQueue: queuedBase ? { configuration: { mergeMethod: "SQUASH" } } : null } };
  if (s.includes("enqueuePullRequest")) {
    if (mode === "post-fails") throw new Error("Resource not accessible by integration");
    entry = { state: "QUEUED" };
    return { enqueuePullRequest: { mergeQueueEntry: entry } };
  }
  return { repository: { pullRequest: { ...pr, mergeQueueEntry: entry } } };
};
const github = { graphql };
const context = { repo: { owner: "opencharly", repo: ".github" },
  payload: { workflow_run: { name: "charly/pr-validator", conclusion: "success", pull_requests: [{ number: 7 }] } } };
const fn = new Function("github", "context", "core", "process", `return (async () => {\n${src}\n})()`);
let threw = null;
try { await fn(github, context, core, process); } catch (e) { threw = String(e?.message || e); }
process.stdout.write(JSON.stringify({ threw, infos, warnings, entry }));
HARNESS

run_case() { node "$STATE/harness.mjs" "$1" "$2"; }

# (1) an open armed PR on a queue branch is enqueued and verified
out="$(run_case "$STATE/enqueue.js" armed)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] is None, "the enqueue must not throw, got: %r" % (d.get("threw"),)
assert any("enqueued" in m for m in d["infos"]), "no enqueue was reported: %r" % (d,)
assert d.get("entry") and d["entry"]["state"] == "QUEUED", "the entry was not verified: %r" % (d,)
' "$out" || { echo "FAIL: (1) an armed PR on a queue branch must be enqueued and verified; got: $out" >&2; exit 1; }
echo "ok  (1) armed + queue      -> enqueued and verified"

# (2) an UNARMED PR is skipped
out="$(run_case "$STATE/enqueue.js" unarmed)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] is None and d.get("entry") is None, "an unarmed PR must be skipped: %r" % (d,)
' "$out" || { echo "FAIL: (2) an unarmed PR must be skipped; got: $out" >&2; exit 1; }
echo "ok  (2) unarmed            -> skipped"

# (3) a base branch without a queue is skipped
out="$(run_case "$STATE/enqueue.js" no-queue)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] is None and d.get("entry") is None, "a base without a queue must be skipped: %r" % (d,)
' "$out" || { echo "FAIL: (3) a base without a queue must be skipped; got: $out" >&2; exit 1; }
echo "ok  (3) no merge queue     -> skipped"

# (4) a failing mutation warns and never throws (the tagging job must not redden)
out="$(run_case "$STATE/enqueue.js" post-fails)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] is None, "a failing enqueue must warn, not throw: %r" % (d,)
assert any("enqueue failed" in m for m in d["warnings"]), "the failure was not warned: %r" % (d,)
' "$out" || { echo "FAIL: (4) a failing enqueue must warn and not throw; got: $out" >&2; exit 1; }
echo "ok  (4) mutation fails     -> warned, not thrown"

# (5) the step runs only on a MINTED, repository-scoped token, and an empty token is reported
# (opencharly/.github#459): a token that fails to mint must not fall through to a read-only
# default, and the missing-token path must exist as a named warning rather than a silent skip.
python3 -I - "$WF" <<'PY' || { echo "FAIL: (5) the enqueue is not gated on a minted repository-scoped token, or no step reports an empty token" >&2; exit 1; }
import re, sys
wf = open(sys.argv[1]).read()
blocks = re.split(r"\n      - ", wf)
enq = [b for b in blocks if "id: enqueue-after-run" in b]
assert enq, "the enqueue step is missing"
assert "steps.token-enqueue.outputs.token != ''" in enq[0], "the enqueue is not gated on a minted token"
assert "github-token: ${{ steps.token-enqueue.outputs.token }}" in enq[0], "the enqueue does not use the minted token"
tok = [b for b in blocks if "id: token-enqueue" in b]
assert tok, "the token step is missing"
assert "repositories:" in tok[0], "the enqueue token is not scoped to this repository"
assert any("Report an unavailable enqueue token" in b for b in blocks), "no step reports an empty enqueue token"
PY
echo "ok  (5) empty token         -> gated + reported"
