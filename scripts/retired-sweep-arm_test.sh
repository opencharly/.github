#!/usr/bin/env bash
# The org-wide SWEEP arm's own coverage (opencharly/opencharly#799, LEG C).
#
# WHY THE COVERAGE WORKS ON THE SHIPPED TEXT. The sweep runs inside the reusable
# validator, in the CALLER's repository: the reusable never checks out
# opencharly/.github, so a script in this repo does not exist in the caller's
# workspace and could not be the thing the caller runs. The coverage therefore
# EXTRACTS the shipped step's `run:` text out of .github/workflows/pr-validator.yml
# and RUNS THAT TEXT against fixtures — the same pattern scripts/head-settle_test.sh
# uses for the settle gate. The text under test IS the shipped text, so the two
# cannot drift.
#
# THE PIN IS NOT COPIED HERE. The contract's tag is READ out of the workflow the
# same way the step's text is, so this test follows the pin instead of asserting a
# second copy of it: two copies of a pin is how a pin drifts.
#
# WHAT IT PROVES — each case is a DISCRIMINATION, and the tree is built so that the
# rule decides the verdict:
#   * a CLEAN tree passes (exit 0): the arm must not redden the org for nothing;
#   * a tree carrying a CARRIER fails (exit 1) and NAMES it: the arm can go red, so
#     it is a gate and not a report;
#   * in opencharly/.github the records table is a FILE OF THE TREE, so it is read
#     from the tree and is not itself judged as a surface — a table update is then
#     judged by the table it updates;
#   * in every OTHER repository the table is read from the org checkout, OUTSIDE
#     the tree, and the tree is swept in full: a repository that carries a file at
#     the table's own path still has that file judged, so the arm has no hole for
#     a carrier to hide in;
#   * a hit the table COVERS is a RECORD and does not fail the arm, and a record
#     that covers NO hit is itself a finding: the table is a live classification,
#     not a list of excuses;
#   * the sweep is its own job, `static` judges it, the review needs `static`, and
#     the required `validate` job runs whatever happened (`always()`) and fails
#     unless `static` and the review succeeded: GitHub reports a SKIPPED job to the
#     merge gate as a SUCCESS, so the required job is never the skipped one; every
#     step of the sweep carries the same-repository guard;
#   * the sweep is HERMETIC against a workspace it does not own: a `go.work` left
#     at the runner's workspace root by a sibling job cannot decide the verdict,
#     which is opencharly/.github#264 — a green diff reported as a finding it
#     never made;
#   * a RE-RUN can clone: the fetch step clears its own destination, so the
#     previous attempt's `contract/` or `org-rules/` cannot make `git clone` exit
#     128 and produce a red required check with no verdict — opencharly/.github#265.
#
# THE NEGATIVE CONTROLS AT THE END prove the coverage can FAIL: each one mutates
# the shipped workflow in a copy, and the mutated workflow must turn this coverage
# RED. A control that stayed green would mean the assertion it exercises is a
# tautology, and a tautology is not coverage (C8).
#
# THIS TEST NEEDS THE NETWORK, and says so rather than claiming to be offline: it
# clones the contract at the pinned tag from GitHub, because the executable under
# test IS the contract's own Go command — the thing the arm runs is the thing this
# runs. `--contract <dir>` points it at an already-provisioned checkout instead.
#
# usage: scripts/retired-sweep-arm_test.sh [--workflow <path>] [--contract <dir>]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
WF="$root/.github/workflows/pr-validator.yml"
TABLE="$root/scripts/retired-records.json"
CONTRACT_URL="https://github.com/opencharly/spec.git"
CONTRACT_DIR=""
FIXTURE_REPO="opencharly/example-repo"
SKIP_CONTROLS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workflow) WF="$2"; shift 2 ;;
    --contract) CONTRACT_DIR="$2"; shift 2 ;;
    --no-controls) SKIP_CONTROLS=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

fail() { echo "FAIL: $*" >&2; exit 1; }

# ---- the shipped text under test --------------------------------------------------
# The EXTRACTION is the shared one (lib-org.sh), so this test and the head-settle
# test cannot drift apart in HOW they read the shipped step — only in WHICH step
# they judge.
# shellcheck source=scripts/lib-org.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-org.sh"
extract_step_run "$WF" '^ *- name: Sweep the tree for withdrawn identifiers$' "$STATE/step.sh"
[[ -s "$STATE/step.sh" ]] \
  || fail "the shipped sweep step was not found in $WF"
grep -q 'retired-sweep' "$STATE/step.sh" \
  || fail "the extracted step runs no sweep — the extraction drifted"

# The pinned contract tag, read out of the workflow — the SAME place the step reads
# it, so this test never holds a second copy of the pin. The shipped step clones
# the tag without a credential, so the tag is read out of the clone command.
PIN="$(awk '
  /^ *- name: Fetch the pinned contract$/ { in_step = 1; next }
  in_step && /^ *- name: / { exit }
  in_step && /--branch/ { for (i = 1; i <= NF; i++) if ($i == "--branch") { print $(i + 1); exit } }
' "$WF")"
[[ -n "$PIN" ]] || fail "the contract's pinned tag was not found in $WF"
case "$PIN" in
  v[0-9]*) ;;
  *) fail "the contract's pin '$PIN' is not a tag" ;;
esac

# ---- the sweep is a job of its own that the required context cannot miss ---------
# WHY. The required check is `validate / validate`, and GitHub reports a SKIPPED job to the
# merge gate as a SUCCESS. So the sweep's failure has to reach a job that is never skipped:
# `validate` needs it, runs `always()` and fails on every result it does not expect; and
# `review` and `certify` need it, so no model reads, and no queue certifies, a refused tree.
job_of() { # job_of <workflow> <job>: the job's own lines
  awk -v job="  $2:" '$0 == job { on = 1; print; next } on && /^  [a-zA-Z0-9_-]+: *$/ { exit } on' "$1"
}
awk '
  /^jobs:$/ { in_jobs = 1; next }
  in_jobs && /^  [a-zA-Z0-9_-]+: *$/ { job = $1; sub(/:$/, "", job); next }
  /- name: Sweep the tree for withdrawn identifiers$/ { print job; exit }
' "$WF" >"$STATE/job.txt"
SWEEP_JOB="$(cat "$STATE/job.txt")"
[[ "$SWEEP_JOB" == "sweep" ]] \
  || fail "the sweep step lives in the job '$SWEEP_JOB', not in 'sweep'"
job_of "$WF" static >"$STATE/static.job"
grep -q -E '^    needs: \[.*\bsweep\b.*\]$' "$STATE/static.job" \
  || fail "the static job does not need the sweep"
grep -q '^    if: always()$' "$STATE/static.job" \
  || fail "the static job can be skipped"
job_of "$WF" validate >"$STATE/validate.job"
grep -q -E '^    needs: \[static, review, certify\]$' "$STATE/validate.job" \
  || fail "the required job does not need static, the review and the certification"
grep -q '^    if: always()$' "$STATE/validate.job" \
  || fail "the required job can be skipped — a skipped job counts as a success"
job_of "$WF" review >"$STATE/review.job"
grep -q '^    needs: \[static\]$' "$STATE/review.job" \
  || fail "the review does not need static — a model would read a refused tree"
job_of "$WF" certify >"$STATE/certify.job"
grep -q '^    needs: \[static\]$' "$STATE/certify.job" \
  || fail "the certification does not need static — the queue would certify a refused tree"
# GitHub skips a job whose `if` calls no status function as soon as ANY job before it was skipped,
# however far back. A check the plan leaves out is skipped, so every job after it names one.
python3 - "$WF" <<'PY' || fail "a job can be skipped with a check the plan leaves out"
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]
def before(name):
    needs = jobs[name].get("needs") or []
    needs = [needs] if isinstance(needs, str) else needs
    return set(needs).union(*[before(n) for n in needs])
bad = [name for name in jobs
       if any("if" in jobs[n] for n in before(name) if n in ("go", "config"))
       and not any(f in str(jobs[name].get("if", "")) for f in ("always()", "!cancelled()"))]
if bad:
    print("skipped with a check the plan leaves out: " + " ".join(bad))
    sys.exit(1)
PY
extract_step_run "$WF" '^ *- name: Every job of the gate succeeded$' "$STATE/aggregate.sh"
RESULTS='static=success review=success' bash "$STATE/aggregate.sh" >/dev/null \
  || fail "the required job fails although every job succeeded"
extract_step_run "$WF" '^ *- name: Every planned check succeeded and no other ran$' "$STATE/static.sh"
static_run() { # static_run <sweep result> <go result> <go plan>
  GO="$3" CONFIG=false NEEDS="{\"plan\":{\"result\":\"success\"},\"sweep\":{\"result\":\"$1\"},\"go\":{\"result\":\"$2\"},\"config\":{\"result\":\"skipped\"}}" bash "$STATE/static.sh" >/dev/null
}
static_run success success '["x"]' || fail "static fails although every planned check succeeded"
static_run success skipped '[]' || fail "static fails although an unplanned check was skipped"
for bad in failure cancelled skipped; do
  if static_run "$bad" success '["x"]'; then fail "static passes although the sweep's result is $bad"; fi
  if static_run success "$bad" '["x"]'; then fail "static passes although a planned check is $bad"; fi
  if RESULTS="static=$bad review=success" bash "$STATE/aggregate.sh" >/dev/null; then
    fail "the required job passes although static is $bad"
  fi
done
if static_run success success '[]'; then fail "static passes although an unplanned check ran"; fi

# A JOB THAT READS THE PULL REQUEST GRANTS ITSELF THAT READ. On a public repository the endpoint
# answers anyway, so only this assertion sees a job that would fail on a private one.
python3 - "$WF" <<'PY' || fail "a job reads the pull request without the pull-requests permission"
import re, sys
jobs = open(sys.argv[1], encoding="utf-8").read().split("\njobs:\n", 1)[1]
parts = re.split(r"(?m)^  ([a-zA-Z0-9_-]+):[ \t]*$", jobs)
bad = []
for name, body in zip(parts[1::2], parts[2::2]):
    code = "\n".join(line for line in body.split("\n") if not line.lstrip().startswith("#"))
    reads = re.search(r"rest\.pulls\.|repos/[^ \"']*/pulls/|cli\.ts\" pr-check|HOP_CLI\" pr-check", code)
    granted = re.search(r"(?m)^    permissions:\n(?:      [^\n]*\n)*?      pull-requests: (?:read|write)", body)
    if reads and not granted:
        bad.append(name)
if bad:
    print("jobs without the permission:", " ".join(bad))
    sys.exit(1)
PY

# Every step of the arm carries the same-repository guard: a fork's head SHA is
# not in this repository, so the tree under judgement cannot be checked out there.
guard_count="$(awk '
  /^ *- name: (Check out the tree under judgement|Fetch the pinned contract|Fetch the org.s retired-records table|Set up Go \(the contract.s sweep is a Go command\)|Sweep the tree for withdrawn identifiers)$/ { in_step = 1; guarded = 0; next }
  in_step && /^ *if: (github\.event_name == .merge_group. \|\| )?github\.event\.pull_request\.head\.repo\.full_name == github\.repository$/ { guarded = 1; next }
  in_step && /^ *- name: / { if (guarded) n++; in_step = 0; guarded = 0; next }
  in_step && /^ *[a-z-]+:/ { if (guarded) { n++; in_step = 0; guarded = 0 } }
  END { print n + 0 }
' "$WF")"
[[ "$guard_count" -eq 5 ]] \
  || fail "$guard_count of the arm's 5 steps carry the same-repository guard — a fork's head would break the checkout"

# THE MERGE-QUEUE ENTRY IS VALIDATED LIKE A SAME-REPO PR (opencharly/.github#405): the
# required caller must trigger on merge_group, and the reusable must derive the PR number
# from the synthetic head_ref (gh-readonly-queue/<base>/pr-<N>-<sha>). Without both, an
# armed PR joins a queue and waits forever on a required check that never runs.
CALLER="$root/.github/workflows/org-wide-pr-validator-required.yml"
mq_check() { # mq_check <caller-workflow> <reusable-workflow>
  grep -q '^  merge_group:$' "$1" || { echo "the caller does not trigger on merge_group"; return 1; }
  grep -q 'gh-readonly-queue' "$1" || { echo "the caller does not derive a PR from a merge-group head_ref"; return 1; }
  grep -q "github.event_name == 'merge_group'" "$2" || { echo "the reusable's same-repo steps do not accept a merge group"; return 1; }
  return 0
}
mq_check "$CALLER" "$WF" \
  || fail "merge-group support missing: $(mq_check "$CALLER" "$WF")"
# control: the same check over a caller with the trigger REMOVED must fail, so the check
# has a red direction and is not a green no-op.
grep -v '^  merge_group:$' "$CALLER" > "$STATE/caller-no-mq.yml"
if mq_check "$STATE/caller-no-mq.yml" "$WF"; then
  fail "control: merge-group check passed without the trigger — it cannot discriminate"
fi

# ---- the contract at that pin -----------------------------------------------------
mkdir -p "$STATE/ws"
if [[ -n "$CONTRACT_DIR" ]]; then
  cp -a "$CONTRACT_DIR" "$STATE/ws/contract"
else
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$PIN" "$CONTRACT_URL" "$STATE/ws/contract" \
    || fail "the pinned contract tag $PIN could not be checked out"
fi
[[ -f "$STATE/ws/contract/retired/cmd/retired-sweep/main.go" ]] \
  || fail "the pinned contract carries no retired-sweep command"

# ---- the withdrawn name is DERIVED, never copied -----------------------------------
# The registry the contract publishes is the ONE list of withdrawn names, so the
# coverage READS it instead of holding a second copy (C4: two copies of one rule
# is how the copies drift). Copying the name would also make THIS repo a
# carrier of it — the name has to be spelled somewhere to be planted in a
# fixture, and spelling it here would put it in the tree this arm sweeps.
#
# The name picked is the FIRST UNSCOPED config-key in the registry: unscoped,
# because a scoped name is only swept inside its own Go type and would never
# appear in a text fixture; a config-key, because that is the shape a YAML
# fixture plants.
WITHDRAWN="$(python3 - "$STATE/ws/contract/retired/identifiers.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    registry = json.load(handle)
for entry in registry["identifiers"]:
    if entry.get("type"):
        continue
    if entry["kind"] != "config-key":
        continue
    print(entry["name"])
    break
PY
)"
[[ -n "$WITHDRAWN" ]] \
  || fail "the pinned contract's registry publishes no unscoped config-key to plant"
# The planted fixture is the ONLY place the name appears in this repo, and it
# appears in a TEMPORARY tree, not in this file.
plant() {
  printf 'defaults:\n  %s: 4\n' "$WITHDRAWN" >"$1"
}

# The org's table, in the org checkout — the layout the job builds.
mkdir -p "$STATE/ws/org-rules/scripts"
cp "$TABLE" "$STATE/ws/org-rules/scripts/retired-records.json"

# WS is the WORKSPACE ROOT the job builds (`repo/`, `contract/`, `org-rules/` as
# siblings). It is a variable and not a literal because one case below builds a
# SECOND workspace whose root carries a `go.work` the job does not own.
WS="$STATE/ws"

# reset_tree empties the tree under judgement.
reset_tree() {
  rm -rf "$WS/repo"
  mkdir -p "$WS/repo/candy/plugin-x"
}

# run_sweep runs the SHIPPED text with the job's own working directory.
# `GOTOOLCHAIN=local` is the job's own setting — `actions/setup-go` pins it so a
# build never silently downloads a toolchain — and the fixture sets it for the
# same reason, so a case can assert what the ARM decides and not what a download
# decided for it.
run_sweep() {
  ( cd "$WS/contract" && GOTOOLCHAIN=local GITHUB_REPOSITORY="$1" bash "$STATE/step.sh" ) 2>&1
}

# ---- case 1: a clean tree passes ---------------------------------------------------
reset_tree
out="$(run_sweep "$FIXTURE_REPO")" && rc=0 || rc=$?
[[ "$rc" -eq 0 ]] || fail "a clean tree must pass, got exit $rc: $out"
grep -q 'PASS' <<<"$out" || fail "a clean tree must report a PASS verdict: $out"

# ---- case 2: a carrier fails the arm, and is named ----------------------------------
reset_tree
plant "$STATE/ws/repo/candy/plugin-x/charly.yml"
out="$(run_sweep "$FIXTURE_REPO")" && rc=0 || rc=$?
[[ "$rc" -eq 1 ]] || fail "a tree carrying a withdrawn name must fail the arm, got exit $rc: $out"
grep -q 'CARRIER' <<<"$out" || fail "the carrier must be named in the output: $out"
grep -q 'candy/plugin-x/charly.yml' <<<"$out" || fail "the carrier must name its file: $out"
reset_tree

# ---- case 3: in the org's own repo the table is a file OF THE TREE -----------------
# The tree's own copy of the table NAMES the withdrawn names, so a control that
# failed to exclude it would report carriers — this case discriminates.
reset_tree
mkdir -p "$STATE/ws/repo/scripts"
cp "$TABLE" "$STATE/ws/repo/scripts/retired-records.json"
out="$(run_sweep "opencharly/.github")" && rc=0 || rc=$?
[[ "$rc" -eq 0 ]] \
  || fail "in opencharly/.github the table is a file of the tree and must not be judged as a surface: $out"
# ...and a carrier in that tree is still a carrier.
plant "$STATE/ws/repo/candy/plugin-x/charly.yml"
out="$(run_sweep "opencharly/.github")" && rc=0 || rc=$?
[[ "$rc" -eq 1 ]] || fail "a carrier in opencharly/.github must fail the arm, got exit $rc: $out"
reset_tree

# ---- case 4: in every other repo the tree is swept in FULL --------------------------
# The table's own path in a swept tree is NOT a hole: the file is judged like any
# other file of that tree, because the table is read from OUTSIDE that tree.
reset_tree
mkdir -p "$STATE/ws/repo/scripts"
printf '{"note": "%s"}\n' "$WITHDRAWN" >"$STATE/ws/repo/scripts/retired-records.json"
out="$(run_sweep "$FIXTURE_REPO")" && rc=0 || rc=$?
[[ "$rc" -eq 1 ]] \
  || fail "a withdrawn name at the table's own path must still fail the arm, got exit $rc: $out"
reset_tree

# ---- case 5: the table CLASSIFIES a hit: covered is a RECORD, uncovered is stale ----
# The table used here is a purpose-built one, so the case proves the MECHANISM and
# not today's table's contents; the org's real table is proven against the real
# trees by the org-wide sweep.
cat >"$STATE/ws/org-rules/scripts/retired-records.json" <<JSON
{
  "records": [
    {
      "repo": "$FIXTURE_REPO",
      "file": "candy/plugin-x/charly.yml",
      "identifier": "$WITHDRAWN",
      "contains": "$WITHDRAWN: 4",
      "why": "the fixture exercises the retired key on purpose"
    }
  ]
}
JSON
reset_tree
plant "$STATE/ws/repo/candy/plugin-x/charly.yml"
out="$(run_sweep "$FIXTURE_REPO")" && rc=0 || rc=$?
[[ "$rc" -eq 0 ]] || fail "a hit the table covers must not fail the arm, got exit $rc: $out"
grep -q 'RECORD' <<<"$out" || fail "a covered hit must be reported as a RECORD: $out"

# The same table over a tree the record no longer describes: the record covers no
# hit, and a record that covers nothing is ITSELF a finding.
printf 'defaults:\n  other: 1\n' >"$STATE/ws/repo/candy/plugin-x/charly.yml"
out="$(run_sweep "$FIXTURE_REPO")" && rc=0 || rc=$?
[[ "$rc" -eq 1 ]] || fail "a record that covers no hit must fail the arm, got exit $rc: $out"
grep -q 'STALE' <<<"$out" || fail "the stale record must be named in the output: $out"

# ---- case 6: a `go.work` the job does not OWN cannot decide the sweep ----------------
# The workspace root above `contract/` belongs to the RUNNER, and `actions/checkout`
# cleans only the directory it manages. A sibling job that checked out at that root
# leaves its own `go.work` behind, Go walks UP into it, and when it names a toolchain
# this job does not have the sweep dies before judging anything — which is exactly
# opencharly/.github#264: a green PR reported as a finding it never made. The
# contract pins its own modules, so the arm must be HERMETIC against a workspace it
# does not own. `go 1.999.0` is a version no toolchain can satisfy, so this case
# decides whether the workspace was read at all, not which Go happens to be installed.
WS_FOREIGN="$STATE/ws-foreign"
mkdir -p "$WS_FOREIGN/org-rules/scripts"
cp -a "$STATE/ws/contract" "$WS_FOREIGN/contract"
cp "$TABLE" "$WS_FOREIGN/org-rules/scripts/retired-records.json"
printf 'go 1.999.0\n' >"$WS_FOREIGN/go.work"
WS="$WS_FOREIGN"
reset_tree
out="$(run_sweep "$FIXTURE_REPO")" && rc=0 || rc=$?
[[ "$rc" -eq 0 ]] \
  || fail "an enclosing go.work the job does not own must not decide the sweep, got exit $rc: $out"
grep -q 'PASS' <<<"$out" || fail "the sweep must still report a PASS verdict: $out"
WS="$STATE/ws"

# ---- case 7: a RE-RUN can clone over the previous attempt's checkout ------------------
# `contract/` and `org-rules/` are siblings of `repo/`, and `actions/checkout` cleans
# only the directory it manages — so the previous attempt's clone is still there when
# the same job runs again on the same persistent runner. `git clone` then refuses a
# non-empty destination and the required check dies with exit 128 and no verdict, which
# is why a RETRY is what triggers opencharly/.github#265. The extracted FETCH step is run
# over a pre-dirtied workspace, so the case decides whether the step cleared its own
# destination rather than whether the runner happened to be clean.
# EVERY fetch step that clones into the workspace root, not just the contract: the
# failure is a property of the SHAPE (clone into a sibling of `repo/`), so a step that
# keeps it would reintroduce the defect invisibly.
for pair in \
  "Fetch the pinned contract|contract|retired/cmd/retired-sweep/main.go" \
  "Fetch the org.s retired-records table|org-rules|scripts/retired-records.json"
do
  step_name="${pair%%|*}"
  rest="${pair#*|}"
  dest="${rest%%|*}"
  marker="${rest#*|}"

  extract_step_run "$WF" "^ *- name: ${step_name}\$" "$STATE/fetch.sh"
  [[ -s "$STATE/fetch.sh" ]] \
    || fail "the shipped '$step_name' step was not found in $WF"
  grep -q 'git clone' "$STATE/fetch.sh" \
    || fail "the extracted '$step_name' step runs no clone — the extraction drifted"

  rm -rf "$STATE/rerun/$dest"
  mkdir -p "$STATE/rerun/$dest"
  printf 'left behind by the previous attempt\n' >"$STATE/rerun/$dest/leftover"
  if ! ( cd "$STATE/rerun" && bash "$STATE/fetch.sh" ) >"$STATE/rerun.log" 2>&1; then
    cat "$STATE/rerun.log"
    fail "a re-run must be able to clone over the previous attempt's $dest/: $(tail -1 "$STATE/rerun.log")"
  fi
  [[ -f "$STATE/rerun/$dest/$marker" ]] \
    || fail "the re-run's '$step_name' clone produced no $marker"
  [[ ! -f "$STATE/rerun/$dest/leftover" ]] \
    || fail "the previous attempt's file survived in $dest/ — the destination was not cleared before the clone"
done

# ---- the NEGATIVE CONTROLS: the coverage must be able to FAIL ------------------------
# Each control is the shipped workflow with ONE thing changed, in a copy. The
# mutated workflow must turn this coverage RED — otherwise the assertion it
# exercises is a tautology, and a tautology is not coverage (C8).
if [[ "$SKIP_CONTROLS" -eq 0 ]]; then
  CONTROLS="$STATE/controls"
  mkdir -p "$CONTROLS"

  # control 1: a required job that can be skipped, a review without the sweep among its needs,
  # and a required job that ignores the sweep's result. Each must fail this coverage.
  control_red() { # control_red <name> <needle> <replacement> <expected failure>
    python3 - "$WF" "$CONTROLS/$1.yml" "$2" "$3" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
needle = sys.argv[3]
assert needle in text, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(text.replace(needle, sys.argv[4], 1))
PY
    if bash "$0" --workflow "$CONTROLS/$1.yml" --contract "$STATE/ws/contract" --no-controls >"$CONTROLS/$1.log" 2>&1; then
      fail "NEGATIVE CONTROL $1: the mutated workflow must fail this coverage, but it passed"
    fi
    grep -q "$4" "$CONTROLS/$1.log" || { cat "$CONTROLS/$1.log"; fail "the $1 control failed for the wrong reason"; }
  }
  control_red unreadable $'    permissions:\n      contents: read\n      pull-requests: read\n    runs-on:' $'    permissions:\n      contents: read\n    runs-on:' "without the pull-requests permission"
  control_red skippable $'    if: always()\n    permissions:\n      contents: read\n    outputs:' $'    permissions:\n      contents: read\n    outputs:' "can be skipped"
  control_red unneeded $'  review:\n    name: review\n    needs: [static]' $'  review:\n    name: review\n    needs: []' "review does not need static"
  control_red skipped-review $'    if: ${{ !cancelled() && needs.static.result == \'success\' && github.event_name != \'merge_group\' }}\n' '' "skipped with a check the plan leaves out: review"
  control_red uncertified $'  certify:\n    name: certify\n    needs: [static]' $'  certify:\n    name: certify\n    needs: []' "certification does not need static"
  control_red skipped-arm "!cancelled() && needs.validate.result == 'success' && " '' "skipped with a check the plan leaves out: arm"
  control_red unjudged 'needs: [plan, sweep, contract, lint, go, config]' 'needs: [plan, contract, lint, go, config]' "does not need the sweep"

  # control 2: one of the arm's steps lost the same-repository guard.
  python3 - "$WF" "$CONTROLS/unguarded.yml" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
needle = "      - name: Sweep the tree for withdrawn identifiers\n        if: github.event_name == 'merge_group' || github.event.pull_request.head.repo.full_name == github.repository\n"
assert needle in text, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(text.replace(needle, "      - name: Sweep the tree for withdrawn identifiers\n", 1))
PY
  if bash "$0" --workflow "$CONTROLS/unguarded.yml" --contract "$STATE/ws/contract" --no-controls >"$CONTROLS/unguarded.log" 2>&1; then
    fail "NEGATIVE CONTROL: an unguarded step must fail this coverage, but it passed"
  fi
  grep -q "same-repository guard" "$CONTROLS/unguarded.log" \
    || { cat "$CONTROLS/unguarded.log"; fail "the unguarded control failed for the wrong reason"; }

  # control 3: the contract's pin is no longer a tag.
  python3 - "$WF" "$CONTROLS/floating.yml" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
needle = "          git clone --depth 1 --branch v"
i = text.index(needle)
j = text.index("\n", i)
open(sys.argv[2], "w", encoding="utf-8").write(text[:i] + "          git clone --depth 1 --branch main" + text[j:])
PY
  if bash "$0" --workflow "$CONTROLS/floating.yml" --contract "$STATE/ws/contract" --no-controls >"$CONTROLS/floating.log" 2>&1; then
    fail "NEGATIVE CONTROL: a floating contract ref must fail this coverage, but it passed"
  fi
  grep -q "is not a tag" "$CONTROLS/floating.log" \
    || { cat "$CONTROLS/floating.log"; fail "the floating-ref control failed for the wrong reason"; }

  # control 4: the org's own repo no longer reads the table from its OWN tree, so
  # the tree's copy of the table is judged as a surface and the sweep reports it.
  python3 - "$WF" "$CONTROLS/no-own-table.yml" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
needle = '          if [ "$GITHUB_REPOSITORY" = "opencharly/.github" ]; then\n            records="../repo/scripts/retired-records.json"\n          fi\n'
assert needle in text, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(text.replace(needle, "", 1))
PY
  if bash "$0" --workflow "$CONTROLS/no-own-table.yml" --contract "$STATE/ws/contract" --no-controls >"$CONTROLS/no-own-table.log" 2>&1; then
    fail "NEGATIVE CONTROL: reading the table from outside the org's own tree must fail this coverage, but it passed"
  fi
  grep -q "must not be judged as a surface" "$CONTROLS/no-own-table.log" \
    || { cat "$CONTROLS/no-own-table.log"; fail "the no-own-table control failed for the wrong reason"; }

  # control 5: the sweep honours an enclosing `go.work` again, so a workspace the
  # runner left behind decides the verdict. This is the opencharly/.github#264
  # mechanism, and case 6 is only coverage if removing the guard turns this RED.
  python3 - "$WF" "$CONTROLS/foreign-workspace.yml" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
needle = "          GOWORK=off go run ./retired/cmd/retired-sweep \\\n"
assert needle in text, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(
    text.replace(needle, "          go run ./retired/cmd/retired-sweep \\\n", 1))
PY
  if bash "$0" --workflow "$CONTROLS/foreign-workspace.yml" --contract "$STATE/ws/contract" --no-controls >"$CONTROLS/foreign-workspace.log" 2>&1; then
    fail "NEGATIVE CONTROL: a sweep that honours an enclosing go.work must fail this coverage, but it passed"
  fi
  grep -q "must not decide the sweep" "$CONTROLS/foreign-workspace.log" \
    || { cat "$CONTROLS/foreign-workspace.log"; fail "the foreign-workspace control failed for the wrong reason"; }

  # control 6: the fetch step no longer clears its destination, so a re-run dies on the
  # previous attempt's directory — the opencharly/.github#265 mechanism.
  python3 - "$WF" "$CONTROLS/rerun-clone.yml" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
needle = "          rm -rf contract\n"
assert needle in text, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(text.replace(needle, "", 1))
PY
  if bash "$0" --workflow "$CONTROLS/rerun-clone.yml" --contract "$STATE/ws/contract" --no-controls >"$CONTROLS/rerun-clone.log" 2>&1; then
    fail "NEGATIVE CONTROL: a fetch step that leaves the previous attempt's directory must fail this coverage, but it passed"
  fi
  grep -q "must be able to clone over the previous attempt" "$CONTROLS/rerun-clone.log" \
    || { cat "$CONTROLS/rerun-clone.log"; fail "the rerun-clone control failed for the wrong reason"; }

  # control 7: the SECOND fetch step (the org's records table) no longer clears its
  # destination. Its own clear has to be load-bearing too, or the loop above would be
  # covering a step that only passes because the runner happened to be clean.
  python3 - "$WF" "$CONTROLS/rerun-clone-orgrules.yml" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
needle = "          rm -rf org-rules\n"
assert needle in text, "the shipped shape moved"
open(sys.argv[2], "w", encoding="utf-8").write(text.replace(needle, "", 1))
PY
  if bash "$0" --workflow "$CONTROLS/rerun-clone-orgrules.yml" --contract "$STATE/ws/contract" --no-controls >"$CONTROLS/rerun-clone-orgrules.log" 2>&1; then
    fail "NEGATIVE CONTROL: the records-table fetch leaving the previous attempt's directory must fail this coverage, but it passed"
  fi
  grep -q "must be able to clone over the previous attempt's org-rules/" "$CONTROLS/rerun-clone-orgrules.log" \
    || { cat "$CONTROLS/rerun-clone-orgrules.log"; fail "the rerun-clone-orgrules control failed for the wrong reason"; }
fi

echo "retired-sweep-arm_test: OK (clean tree passes; a carrier fails and is named; the table is read from the tree in opencharly/.github and from the org checkout everywhere else; a covered hit is a RECORD and a stale record fails; the sweep is a guarded job that static judges, the review needs static and the required validate job cannot miss it; a go.work the job does not own cannot decide the verdict; a re-run can clone over the previous attempt's checkout)"
