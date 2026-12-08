#!/usr/bin/env bash
# The caller's PR-number resolution, proven against the REAL shapes the queue hands it: a
# merge-group head_ref arrives WITH its `refs/heads/` prefix, a pull_request event carries
# the number, and an unreadable head_ref must fail loudly.
#
# The step's `run:` text is EXTRACTED from the shipped caller workflow and RUN (the same
# pattern as scripts/head-settle_test.sh and scripts/alarm-channel_test.sh), so the text
# under test cannot drift from the shipped text. A CONTROL re-runs the fixtures against the
# same text with the prefix tolerance removed and requires the prefixed case to fail — a
# grep of the workflow string is not a test of the derivation.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="${1:-$root/.github/workflows/org-wide-pr-validator-required.yml}"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

fail() { echo "merge-group-resolve_test: FAIL — $*" >&2; exit 1; }

STEP="$(awk '
  /^  resolve:$/ { injob = 1 }
  injob && /^        run: \|$/ { inrun = 1; next }
  inrun && /^          / { sub(/^          /, ""); print; next }
  inrun { exit }
' "$WF")"
[[ -n "$STEP" ]] || fail "the caller's resolve step is not in $WF"
grep -q 'gh-readonly-queue' <<<"$STEP" || fail "the extracted resolve step has no head_ref derivation"

run_case() { # run_case <pr> <head-ref> <step-text> ; prints "<rc> <number>"
  local pr="$1" ref="$2" text="$3" out rc
  out="$STATE/out.$$"
  : >"$out"
  set +e
  PR="$pr" HEAD_REF="$ref" GITHUB_OUTPUT="$out" bash -c "$text" >"$STATE/stdout.$$" 2>&1
  rc=$?
  set -e
  printf '%s %s\n' "$rc" "$(sed -n 's/^number=//p' "$out" | head -1)"
}

# ---- a pull_request event passes the number straight through ------------------------
read -r rc num <<<"$(run_case 42 "" "$STEP")"
[[ "$rc" = "0" && "$num" = "42" ]] || fail "pull_request case: rc=$rc number='$num', want 0/42"

# ---- a merge-group head_ref WITH the refs/heads/ prefix (the real shape) -----------
read -r rc num <<<"$(run_case "" "refs/heads/gh-readonly-queue/main/pr-7-9222e43197c3454ce2a31be03bc6b9b1daaca3e5" "$STEP")"
[[ "$rc" = "0" && "$num" = "7" ]] || fail "prefixed merge-group case: rc=$rc number='$num', want 0/7"

# ---- and WITHOUT the prefix (a bare gh-readonly-queue/ ref) -----------------------
read -r rc num <<<"$(run_case "" "gh-readonly-queue/main/pr-9-9222e431" "$STEP")"
[[ "$rc" = "0" && "$num" = "9" ]] || fail "unprefixed merge-group case: rc=$rc number='$num', want 0/9"

# ---- an unreadable ref fails loudly, naming it -----------------------------------
read -r rc num <<<"$(run_case "" "refs/heads/some-branch" "$STEP")"
[[ "$rc" != "0" ]] || fail "garbage ref: exited 0, want a failure"
grep -q "some-branch" "$STATE/stdout.$$" || fail "garbage ref: the failure does not name the ref"

# ---- CONTROL: the same prefixed case against a step WITHOUT the prefix tolerance ---
BROKEN="$(sed 's@(refs/heads/)?@@' <<<"$STEP")"
grep -q 'gh-readonly-queue' <<<"$BROKEN" || fail "control: the fixture lost the derivation entirely"
read -r rc num <<<"$(run_case "" "refs/heads/gh-readonly-queue/main/pr-7-9222e431" "$BROKEN")"
[[ "$rc" != "0" || -z "$num" ]] || fail "control: the prefix-less derivation still matched the prefixed ref — the test cannot discriminate"

# ---- the concurrency GROUP separates a queue entry from another queue entry ---------
# A `merge_group` run has no pull_request payload, so the group must fall back to the queue
# head_ref; without it every entry in a repository shares one group and each entry's run
# cancels another's. The group line is read from the shipped workflow, expanded for both
# event shapes, and the same assertions must FAIL on a copy with the fallback removed.
python3 -I - "$WF" <<'PY' || fail "the concurrency group does not separate queue entries"
import re, sys

wf = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"^concurrency:\s*\n(?:[^\n]*\n)*?\s+group:\s*(.+?)\s*$", wf, re.M)
assert m, "the caller has no concurrency group"
group = m.group(1)

FALLBACK = re.compile(r"\$\{\{\s*github\.event\.pull_request\.number\s*\|\|\s*github\.event\.merge_group\.head_ref\s*\}\}")

def expand(text, pr_number, head_ref):
    body = FALLBACK.sub(lambda _: pr_number or head_ref, text)
    body = re.sub(r"\$\{\{\s*github\.repository\s*\}\}", "opencharly/charly", body)
    body = re.sub(r"\$\{\{\s*github\.event\.pull_request\.number\s*\}\}", pr_number or "", body)
    return body

def check(text):
    pr = expand(text, "42", "")
    e1 = expand(text, "", "gh-readonly-queue/main/pr-7-aaaa")
    e2 = expand(text, "", "gh-readonly-queue/main/pr-9-bbbb")
    return pr, e1, e2

pr, e1, e2 = check(group)
assert pr == "pr-validator-opencharly/charly-42", f"pull_request group: {pr}"
assert e1 == "pr-validator-opencharly/charly-gh-readonly-queue/main/pr-7-aaaa", f"queue group: {e1}"
assert e1 != e2, f"two queue entries share one group: {e1}"
assert not e1.endswith("-"), f"queue group ends empty: {e1}"
assert "${{" not in pr + e1 + e2, f"an expression is left unexpanded: {pr} / {e1} / {e2}"

control = FALLBACK.sub("${{ github.event.pull_request.number }}", group)
cpr, c1, c2 = check(control)
assert cpr == "pr-validator-opencharly/charly-42", f"control pull_request group: {cpr}"
assert c1 == c2, "control: two queue entries still get distinct groups — it cannot discriminate"
print("concurrency: pull_request group %s; queue groups %s / %s" % (pr, e1, e2))
PY

echo "merge-group-resolve_test: OK (a PR number passes through; a refs/heads/-prefixed merge-group head_ref and a bare one both resolve; an unreadable ref fails naming it; the control without the prefix tolerance cannot resolve the prefixed ref; the concurrency group gives every queue entry its own group and the fallback-less control collapses two entries into one)"
