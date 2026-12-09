#!/usr/bin/env bash
# The `Enable auto-merge` step's OWN coverage (opencharly/.github#316).
#
# WHY THIS TEST EXISTS. That step is shipped JAVASCRIPT (`uses: actions/github-script`),
# not a `run:` block, and the arm job's behaviour is decided by what it does with GitHub's
# refusals. #313 fixed the first refusal (`unstable` — a finding, reported not retried to
# death); #316 added the second (`Pull request is in clean status` — the head is GREEN and
# the merge is available now, so auto-merge has nothing to wait for). Shipping that branch
# without executed proof is what the review blocked, correctly: the only "proof" was the
# hope that the PR's own arm job would take the path.
#
# HOW IT WORKS. The step's `script:` text is EXTRACTED from the shipped workflow — the text
# under test IS the text that runs, the same discipline the shell steps get — and executed
# under node with mocks for `github` (the GraphQL client), `context` and `core`. The mock's
# mutation throws the refusal the case is about. TWO negative controls are DERIVED from the
# shipped text (one removes the clean-status branch, one removes the merge-queue lookup), so
# each branch is isolated and the coverage can fire:
#
#   1. clean-status refusal  -> the step RETURNS and notices CLEAN   (fails without #316)
#   2. the pre-#316 shape    -> the SAME input THROWS                (the hole, isolated)
#   3. any other refusal     -> still THROWS                         (the recogniser is narrow)
#   4. no refusal            -> arms and verifies the postcondition  (the happy path survives)
#   5. queue branch, SQUASH  -> PASSES though the request reads MERGE (fails when the queue is ignored)
#   6. queue branch, MERGE   -> still THROWS                         (the org's SQUASH policy)
#   7. queue lookup removed  -> case 5 THROWS                        (the queue-lookup control)
#   8. queue branch          -> the PR is ENQUEUED and its entry verified
#   9. enqueue removed       -> case 8 cannot be satisfied            (the enqueue control)
#  10. enqueue without an entry -> the step THROWS                     (the entry verification)
#  11. already queued       -> recognised as success                  (the idempotent catch)
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
WF="$root/.github/workflows/pr-validator.yml"

# shellcheck source=scripts/lib-org.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-org.sh"
extract_step_script "$WF" '^ *id: enable$' "$STATE/enable.js"
[[ -s "$STATE/enable.js" ]] \
  || { echo "FAIL: the shipped Enable auto-merge script was not found in $WF" >&2; exit 1; }
grep -q 'enablePullRequestAutoMerge' "$STATE/enable.js" \
  || { echo "FAIL: the extracted script has no arming mutation — the extraction drifted" >&2; exit 1; }
# The enqueue mutation selects the field its payload exposes (mergeQueueEntry). A selection of a
# field the payload does not carry throws on every queue-enabled PASS, and a mocked client cannot
# see the schema — so the shipped text is asserted here.
grep -Fq 'enqueuePullRequest(input: {pullRequestId: $id}) { mergeQueueEntry' "$STATE/enable.js" \
  || { echo "FAIL: the enqueue mutation does not select mergeQueueEntry — its payload exposes that field and the shipped text must select it" >&2; exit 1; }

# The NEGATIVE CONTROL: the shipped script with EXACTLY the clean-status branch removed.
# Isolated (one contiguous block), so if the shipped shape moves the removal count changes
# and this test fails rather than silently testing nothing.
python3 -I - "$STATE/enable.js" "$STATE/enable-no-clean.js" <<'PY'
import sys

lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
out, i, removed = [], 0, 0
while i < len(lines):
    if "is in clean status" in lines[i] and "test(message)" in lines[i]:
        # the `if` line, its body, and the closing brace
        j = i
        while j < len(lines) and lines[j].strip() != "}":
            j += 1
        assert j < len(lines), "the clean-status branch is not closed by `}` — the shipped shape moved"
        removed += 1
        i = j + 1
        continue
    out.append(lines[i])
    i += 1
assert removed == 1, f"the control removed {removed} clean-status branch(es) — the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(out))
PY

# The SECOND negative control: the shipped script with the merge-queue lookup replaced by a
# literal `null` — a script that judges a queue-enabled landing by the request's own (MERGE)
# own (MERGE) method. Exactly one line, so a moved shape fails here rather than testing nothing.
python3 -I - "$STATE/enable.js" "$STATE/enable-no-queue.js" <<'PY'
import sys

target = "const queueMethod = await queueLandingMethod(after.baseRefName);"
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
hits = [i for i, line in enumerate(lines) if line.strip() == target]
assert len(hits) == 1, f"the queue lookup appears {len(hits)} times — the shipped shape moved"
lines[hits[0]] = lines[hits[0]].replace(target, "const queueMethod = null;")
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(lines))
PY

# The THIRD negative control: the shipped script with the enqueue block removed — an
# armed-but-queueless landing, on which case 8 cannot be satisfied. Anchored on the block's
# own comment and the following verification line, so a moved shape fails here.
python3 -I - "$STATE/enable.js" "$STATE/enable-no-enqueue.js" <<'PY'
import sys

lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
start = [i for i, line in enumerate(lines) if "A MERGE-QUEUE BRANCH LANDS BY ENQUEUE" in line]
end = [i for i, line in enumerate(lines) if "Native squash auto-merge verified" in line]
assert len(start) == 1 and len(end) == 1, "the enqueue block anchors moved"
assert start[0] < end[0], "the enqueue block sits after its verification anchor"
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(lines[:start[0]] + lines[end[0]:]))
PY

cat >"$STATE/harness.mjs" <<'HARNESS'
import { readFileSync } from "node:fs";

// argv: <script.js> <mode>
const [, , stepPath, mode] = process.argv;
const src = readFileSync(stepPath, "utf8");

const notices = [];
const infos = [];
const warnings = [];
const core = {
  info: (m) => infos.push(String(m)),
  warning: (m) => warnings.push(String(m)),
  notice: (m) => notices.push(String(m)),
};

// A CLEAN pull request: no auto-merge yet, head matches, state OPEN. The mutation's answer
// is the variable under test. On a merge-queue branch the armed request reads MERGE (the
// queue performs the merge), which is what the queue modes reproduce.
const pr = { id: "PR_test", headRefOid: process.env.REVIEWED_HEAD, state: "OPEN", baseRefName: "main" };
const queued = mode.startsWith("queue");
let armed = false;
let entry = null;
const graphql = async (query) => {
  const q = String(query);
  if (q.includes("mergeQueue(branch:")) {
    if (mode === "queue-bad") return { repository: { mergeQueue: { configuration: { mergeMethod: "MERGE" } } } };
    if (mode.startsWith("queue")) return { repository: { mergeQueue: { configuration: { mergeMethod: "SQUASH" } } } };
    return { repository: { mergeQueue: null } };
  }
  if (q.includes("enablePullRequestAutoMerge")) {
    if (mode === "clean") {
      throw new Error("Request failed due to following response errors:\n - Pull request Pull request is in clean status");
    }
    if (mode === "other") {
      throw new Error("Resource not accessible by integration");
    }
    if (mode === "unstable") {
      throw new Error("Request failed due to following response errors:\n - Pull request Pull request is in unstable status");
    }
    // mode "armed": the mutation SUCCEEDS, and the next read must reflect it.
    armed = true;
    return { enablePullRequestAutoMerge: { pullRequest: { id: pr.id } } };
  }
  if (q.includes("disablePullRequestAutoMerge")) {
    return { disablePullRequestAutoMerge: { pullRequest: { id: pr.id } } };
  }
  if (q.includes("enqueuePullRequest")) {
    if (mode === "queue-already") {
      entry = { state: "QUEUED" };
      throw new Error("Request failed due to following response errors:\n - Pull request is already in the merge queue");
    }
    if (mode === "queue-no-entry") {
      return { enqueuePullRequest: { mergeQueueEntry: null } };
    }
    if (queued) entry = { state: "AWAITING_CHECKS" };
    // The real payload exposes mergeQueueEntry, not pullRequest.
    return { enqueuePullRequest: { mergeQueueEntry: entry } };
  }
  // Anything else is the PR read.
  return { repository: { pullRequest: { ...pr, autoMergeRequest: armed ? { mergeMethod: queued ? "MERGE" : "SQUASH" } : null, mergeQueueEntry: entry } } };
};
const github = { graphql };
const context = { repo: { owner: "opencharly", repo: ".github" } };

const fn = new Function("github", "context", "core", "process", `return (async () => {\n${src}\n})()`);
let threw = null;
try {
  await fn(github, context, core, process);
} catch (e) {
  threw = String(e?.message || e);
}
process.stdout.write(JSON.stringify({ threw, notices, warnings, infos }));
HARNESS

# The FOURTH negative control: the shipped script with the entry-verification throw removed — an
# armed-but-queueless landing that reports success. Exactly one line.
python3 -I - "$STATE/enable.js" "$STATE/enable-no-entrycheck.js" <<'CTRL'
import sys

target = "throw new Error('the landing is armed but not enqueued: the PR has no merge-queue entry');"
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
hits = [i for i, line in enumerate(lines) if line.strip() == target]
assert len(hits) == 1, f"the entry-verification throw appears {len(hits)} times — the shipped shape moved"
lines[hits[0]] = lines[hits[0]].replace(target, "")
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(lines))
CTRL

run_case() { # run_case <script> <mode> -> prints the harness JSON
  (
    export PR_NUMBER=1
    export REVIEWED_HEAD=deadbeef
    node "$STATE/harness.mjs" "$1" "$2"
  )
}

cat >"$STATE/check.py" <<'PY'
import json, sys

mode, raw = sys.argv[1], sys.argv[2]
d = json.loads(raw)
threw = d.get("threw")
notices = d.get("notices") or []
if mode == "clean-ok":
    assert threw is None, "a CLEAN refusal must not throw, got: %s" % threw
    assert any("CLEAN" in n for n in notices), "no CLEAN notice was emitted: %r" % (d,)
elif mode == "clean-throws":
    assert threw and "clean status" in threw, "the pre-#316 shape must throw, got: %r" % (d,)
elif mode == "other-throws":
    assert threw and "not accessible" in threw, "an unrelated refusal must still throw, got: %r" % (d,)
PY

# ---- (1) the CLEAN refusal: a notice, no throw -------------------------------------
out="$(run_case "$STATE/enable.js" clean)"
python3 -I "$STATE/check.py" clean-ok "$out" \
  || { echo "FAIL: (1) a clean-status refusal must return with a CLEAN notice; got: $out" >&2; exit 1; }
echo "ok  (1) clean-status refusal -> notice, no throw"

# ---- (2) the NEGATIVE CONTROL: without the branch, the same refusal THROWS ---------
out="$(run_case "$STATE/enable-no-clean.js" clean)"
python3 -I "$STATE/check.py" clean-throws "$out" \
  || { echo "FAIL: (2) the pre-#316 shape must FAIL on a clean-status refusal — the control is stale; got: $out" >&2; exit 1; }
echo "ok  (2) pre-#316 shape      -> throws (the hole this change closes)"

# ---- (3) the recogniser is NARROW: any other refusal still throws -------------------
out="$(run_case "$STATE/enable.js" other)"
python3 -I "$STATE/check.py" other-throws "$out" \
  || { echo "FAIL: (3) an unrelated arming refusal must still fail the step; got: $out" >&2; exit 1; }
echo "ok  (3) unrelated refusal   -> still throws (the recogniser is narrow)"

# ---- (4) the HAPPY PATH survives: a successful mutation arms and is verified ----------
out="$(run_case "$STATE/enable.js" armed)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] is None, "arming must succeed, got: %r" % (d.get("threw"),)
assert any("verified" in m.lower() for m in (d.get("infos") or [])), "the postcondition was not verified: %r" % (d,)
' "$out" || { echo "FAIL: (4) a successful mutation must arm and verify; got: $out" >&2; exit 1; }
echo "ok  (4) no refusal          -> arms and verifies the postcondition"

# ---- (5) A QUEUE-ENABLED branch: the request reads MERGE, the queue is SQUASH, PASS ---
out="$(run_case "$STATE/enable.js" queue-ok)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] is None, "a queue-enabled landing with a SQUASH queue must pass, got: %r" % (d.get("threw"),)
assert any("merge queue (SQUASH)" in m for m in (d.get("infos") or [])), "the queue method was not named in the verification: %r" % (d,)
' "$out" || { echo "FAIL: (5) a queue-enabled landing must verify against the queue's method; got: $out" >&2; exit 1; }
echo "ok  (5) queue SQUASH        -> passes though the request reads MERGE"

# ---- (6) a queue configured with MERGE still FAILS (the org lands by squash) ----------
out="$(run_case "$STATE/enable.js" queue-bad)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] and "landing method=MERGE" in d["threw"], "a MERGE queue must fail the step, got: %r" % (d,)
' "$out" || { echo "FAIL: (6) a queue configured MERGE must fail the squash policy; got: $out" >&2; exit 1; }
echo "ok  (6) queue MERGE         -> still throws (the org's SQUASH policy)"

# ---- (7) the NEGATIVE CONTROL: without the queue lookup, case 5 THROWS ---------------
out="$(run_case "$STATE/enable-no-queue.js" queue-ok)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] and "landing method=MERGE" in d["threw"], "the queue-less shape must FAIL on the queue fixture — the control is stale; got: %r" % (d,)
' "$out" || { echo "FAIL: (7) the script without the queue lookup must fail the queue case — the control is stale; got: $out" >&2; exit 1; }
echo "ok  (7) queue lookup removed -> the queue case throws (the queue-lookup control)"

# ---- (8) A QUEUE-ENABLED branch: the PR is ENQUEUED and its entry VERIFIED ------------
out="$(run_case "$STATE/enable.js" queue-ok)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] is None, "an armed queue landing must enqueue and verify, got: %r" % (d.get("threw"),)
infos = d.get("infos") or []
assert any("enqueued" in m for m in infos), "the PR was never enqueued: %r" % (d,)
assert any("entry verified" in m for m in infos), "the queue entry was not verified: %r" % (d,)
' "$out" || { echo "FAIL: (8) a queue-enabled landing must enqueue and verify the entry; got: $out" >&2; exit 1; }
echo "ok  (8) queue branch        -> enqueued and the entry verified"

# ---- (9) the NEGATIVE CONTROL: without the enqueue block, case 8 cannot be satisfied ---
out="$(run_case "$STATE/enable-no-enqueue.js" queue-ok)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
infos = d.get("infos") or []
assert not any("enqueued" in m for m in infos), "the control shape must not enqueue — the control is stale; got: %r" % (d,)
' "$out" || { echo "FAIL: (9) the script without the enqueue block must not enqueue — the control is stale; got: $out" >&2; exit 1; }
echo "ok  (9) enqueue removed     -> no enqueue (the enqueue control)"

# ---- (10) an enqueue that leaves no entry THROWS (the verification) -------------------
out="$(run_case "$STATE/enable.js" queue-no-entry)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] and "not enqueued" in d["threw"], "an enqueue without an entry must throw, got: %r" % (d,)
' "$out" || { echo "FAIL: (10) an enqueue that leaves no entry must throw; got: $out" >&2; exit 1; }
echo "ok  (10) no entry           -> throws (the entry verification)"

# ---- (10b) the NEGATIVE CONTROL: without the throw, the same input reports success -----
out="$(run_case "$STATE/enable-no-entrycheck.js" queue-no-entry)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert not (d["threw"] and "not enqueued" in d["threw"]), "the control without the entry throw must not report the entry verification — the control is stale; got: %r" % (d,)
' "$out" || { echo "FAIL: (10b) the script without the entry throw must pass — the control is stale; got: $out" >&2; exit 1; }
echo "ok  (10b) throw removed     -> case 10 cannot pass (the entry-verification control)"

# ---- (11) an ALREADY-QUEUED refusal is recognised as success --------------------------
out="$(run_case "$STATE/enable.js" queue-already)"
python3 -I -c '
import json,sys
d=json.loads(sys.argv[1])
assert d["threw"] is None, "an already-queued refusal must be recognised, got: %r" % (d.get("threw"),)
assert any("already queued" in m for m in (d.get("infos") or [])), "the already-queued path was not reported: %r" % (d,)
' "$out" || { echo "FAIL: (11) an already-queued refusal must not fail the step; got: $out" >&2; exit 1; }
echo "ok  (11) already queued     -> recognised as success"

echo "arm-enable_test: all assertions passed"
