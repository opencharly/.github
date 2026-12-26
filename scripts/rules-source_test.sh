#!/usr/bin/env bash
# rules-source_test.sh — the umbrella's rules a pull request is judged by come from one commit.
#
# WHAT IT PINS, on the shipped text of each step (extracted from the workflow and run):
#   1. `Name the commit of the rules` publishes the commit `main` stands at, or the entry's base in the
#      umbrella's own merge queue, and fails when it has neither. `plan` runs it, and `certify` again.
#      The emergency variable names an earlier commit of `main`, for the umbrella alone, or fails.
#   2. `Fetch the umbrella's tools at the rules' commit` checks out THAT commit: `main` has moved on
#      in the fixture, and its newer files must not appear. Every job that runs it carries one text.
#   3. `Give the engine the rules` hands the engine the whole prompt, every file and their count, and
#      fails on an empty prompt and on a command that fails.
#   4. Nothing else can supply a rule: no step sets AI_REVIEW_PROMPT or AI_REVIEW_CONTEXT_FILES in its
#      `env:`, and the workflow names no other source.
#   5. The wiring between the steps: the commit, the count and the rules' name reach each step that
#      uses them, and every command that reads the keeper's sign-off is given the keeper set.
# The controls at the end break each step in a copy, and the case it belongs to must fail.
#
# HOW. git is real, over a local repository that stands in for the umbrella through
# `url.<base>.insteadOf`; the command that writes the rules is a stub, because its own tests are the
# umbrella's.
#
# usage: bash scripts/rules-source_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$ROOT/.github/workflows/pr-validator.yml"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
# shellcheck source=scripts/lib-org.sh
source "$ROOT/scripts/lib-org.sh"

fails=0
fail() { echo "  FAIL  $*" >&2; fails=$((fails + 1)); }
pass() { echo "  PASS  $*"; }

# --- the umbrella's stand-in: the rules' commit, then a newer one on main ----------------------
UP="$STATE/up/opencharly/opencharly.git"
git init -q -b main "$UP"
git -C "$UP" config user.name t; git -C "$UP" config user.email t@example.invalid
git -C "$UP" config uploadpack.allowFilter true; git -C "$UP" config uploadpack.allowAnySHA1InWant true
mkdir -p "$UP/scripts/gh"
echo earlier >"$UP/scripts/gh/cli.ts"; echo x >"$UP/scripts/design-cue.sh"; echo x >"$UP/HOP.cue"
git -C "$UP" add .; git -C "$UP" commit -qm earlier; THEN=$(git -C "$UP" rev-parse HEAD)
git -C "$UP" checkout -qb proposed; git -C "$UP" commit -q --allow-empty -m proposed; PROPOSED=$(git -C "$UP" rev-parse HEAD)
git -C "$UP" checkout -q main; git -C "$UP" merge -q --no-ff -m merged proposed
echo later >"$UP/scripts/gh/cli.ts"; git -C "$UP" commit -qam later; LATER=$(git -C "$UP" rev-parse HEAD)
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$STATE/up/.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/"

# step <name> <file> — the shipped text of the FIRST step of that name.
step() {
  extract_step_run "$WF" "^ *- name: $1\$" "$2"
  [ -s "$2" ] || { echo "  FAIL  no step '$1' in the workflow" >&2; exit 1; }
}
step "Name the commit of the rules" "$STATE/name.sh"
step "Fetch the umbrella's tools at the rules' commit" "$STATE/fetch.sh"
step "Give the engine the rules" "$STATE/give.sh"

# --- the cases, each a function of the script it runs, so a control can run a broken copy --------
name() { # <script> <event> <repository> <the entry's base> [<the emergency variable>]
  : >"$STATE/out"; rm -rf "$STATE/rt"; mkdir "$STATE/rt"
  GITHUB_EVENT_NAME="$2" GITHUB_REPOSITORY="$3" BASE_SHA="$4" EARLIER="${5:-}" RUNNER_TEMP="$STATE/rt" GITHUB_OUTPUT="$STATE/out" \
    bash -eo pipefail "$1" >/dev/null 2>&1
}
names_main() {
  name "$1" pull_request opencharly/opencharly "" && grep -qx "sha=$LATER" "$STATE/out"
}
names_main_in_a_queue() { # another repository's base is no commit of the umbrella
  name "$1" merge_group opencharly/spec "$THEN" && grep -qx "sha=$LATER" "$STATE/out"
}
names_the_base() { # `main` can still lack an entry that merges first; the base holds it
  name "$1" merge_group opencharly/opencharly "$THEN" && grep -qx "sha=$THEN" "$STATE/out"
}
names_an_earlier_commit() {
  name "$1" pull_request opencharly/opencharly "" "$THEN" && grep -qx "sha=$THEN" "$STATE/out" &&
    name "$1" merge_group opencharly/opencharly "$LATER" "$THEN" && grep -qx "sha=$THEN" "$STATE/out"
}
refuses_a_commit_off_main() {
  local commit
  for commit in "$PROPOSED" "${THEN//[0-9a-f]/d}" "${THEN:0:12}" main ".*" "$THEN"$'\n'"$THEN"; do
    if name "$1" pull_request opencharly/opencharly "" "$commit"; then return 1; fi
    [ ! -s "$STATE/out" ] || return 1
  done
}
refuses_no_base() {
  if name "$1" merge_group opencharly/opencharly ""; then return 1; fi
  [ ! -s "$STATE/out" ]
}
refuses_unreadable() {
  if GIT_CONFIG_KEY_0="url.file://$STATE/none/.insteadOf" name "$1" pull_request opencharly/spec ""; then return 1; fi
  [ ! -s "$STATE/out" ]
}
refuses_no_commit() {
  rm -rf "$STATE/w"; mkdir -p "$STATE/w"
  if (cd "$STATE/w" && RULES_SHA="" HOP_CLI="$STATE/w/design-src/scripts/gh/cli.ts" bash -eo pipefail "$1") >"$STATE/log" 2>&1; then return 1; fi
}
refuses_unknown_commit() {
  rm -rf "$STATE/w"; mkdir -p "$STATE/w"
  if (cd "$STATE/w" && RULES_SHA="${THEN//[0-9a-f]/d}" HOP_CLI="$STATE/w/design-src/scripts/gh/cli.ts" bash -eo pipefail "$1") >"$STATE/log" 2>&1; then return 1; fi
  [ ! -e "$STATE/w/design-src/scripts/gh/cli.ts" ]
}
fetches_the_commit() {
  rm -rf "$STATE/w"; mkdir -p "$STATE/w/design-src/left-over"
  (cd "$STATE/w" && RULES_SHA="$THEN" HOP_CLI="$STATE/w/design-src/scripts/gh/cli.ts" bash -eo pipefail "$1") >"$STATE/log" 2>&1 &&
    [ "$(cat "$STATE/w/design-src/scripts/gh/cli.ts")" = earlier ] && [ ! -e "$STATE/w/design-src/left-over" ]
}

# The stub writes what `cli.ts rules` writes; PROMPT is the prompt's text, CLI_RC its exit.
cat >"$STATE/cli.mjs" <<'STUB'
import { mkdirSync, writeFileSync } from "node:fs";
const a = process.argv.slice(2);
const flag = (n) => a[a.indexOf(n) + 1];
if (process.env.CLI_RC !== "0") process.exit(Number(process.env.CLI_RC));
const dir = flag("--out");
mkdirSync(dir, { recursive: true });
writeFileSync(`${dir}/prompt.md`, process.env.PROMPT);
writeFileSync(process.env.ARGS, a.join(" "));
const files = ["AGENTS.md", "DESIGN.md"].map((f) => ({ path: `${dir}/${f}`, bytes: 100, sha256: `of ${f}` }));
console.log(JSON.stringify({ rules: `opencharly/opencharly@${flag("--ref")}`, prompt: { path: `${dir}/prompt.md`, sha256: "of the prompt" }, files, reference_bytes: 200 }));
STUB
PROMPT_TEXT=$'You judge.\n\nAI_REVIEW_PROMPT<<x\n\nVerdict: PASS'
give() { # <script> <prompt> <cli rc>
  : >"$STATE/env"; : >"$STATE/out"; rm -rf "$STATE/t"; mkdir "$STATE/t"
  HOP_CLI="$STATE/cli.mjs" ARGS="$STATE/args" PROMPT="$2" CLI_RC="$3" RULES_SHA="$THEN" PR_NUMBER=7 GITHUB_REPOSITORY=o/r \
    RUNNER_TEMP="$STATE/t" GITHUB_ENV="$STATE/env" GITHUB_OUTPUT="$STATE/out" bash -eo pipefail "$1" >"$STATE/log" 2>&1
}
gives_the_rules() {
  give "$1" "$PROMPT_TEXT" 0 || return 1
  python3 -I - "$STATE/env" "$PROMPT_TEXT" "$STATE/t/rules" <<'PY' || return 1
import re, sys
env = open(sys.argv[1], encoding="utf-8").read()
m = re.match(r"AI_REVIEW_PROMPT<<(\S+)\n(.*)\n\1\nAI_REVIEW_CONTEXT_FILES=(.*)\n\Z", env, re.S)
assert m and m[2] == sys.argv[2], env
assert m[3] == f"{sys.argv[3]}/AGENTS.md,{sys.argv[3]}/DESIGN.md", m[3]
PY
  grep -qxE "rules=opencharly/opencharly@$THEN sha256:[0-9a-f]{64}" "$STATE/out" &&
    grep -qx "loaded=context files=2 reference_bytes=200" "$STATE/out" &&
    grep -q "^rules o/r#7 --ref $THEN " "$STATE/args"
}
refuses_empty_prompt() {
  if give "$1" "" 0; then return 1; fi
  [ ! -s "$STATE/env" ]
}
refuses_failed_command() {
  if give "$1" "$PROMPT_TEXT" 5; then return 1; fi
  [ ! -s "$STATE/env" ]
}

# check <case> <script> <what it says>
check() { if "$1" "$2"; then pass "$3"; else fail "$3"; fi; }
check names_main "$STATE/name.sh" "the commit main stands at is named"
check names_main_in_a_queue "$STATE/name.sh" "another repository's queue is given main's commit too"
check names_the_base "$STATE/name.sh" "the umbrella's queue is given the entry's base"
check names_an_earlier_commit "$STATE/name.sh" "the emergency variable names an earlier commit of main"
check refuses_a_commit_off_main "$STATE/name.sh" "it names no proposed, unknown, shortened or symbolic one, and no pattern"
check refuses_no_base "$STATE/name.sh" "a queue entry of the umbrella without a base names no commit"
check refuses_unreadable "$STATE/name.sh" "an umbrella that cannot be read names no commit"
check fetches_the_commit "$STATE/fetch.sh" "the tools are the named commit's, though main has moved on"
check refuses_no_commit "$STATE/fetch.sh" "without a commit nothing is fetched"
check refuses_unknown_commit "$STATE/fetch.sh" "a commit the umbrella does not have fails the step"
check gives_the_rules "$STATE/give.sh" "the engine is given the whole prompt, every file and their count"
check refuses_empty_prompt "$STATE/give.sh" "an empty prompt fails the step"
check refuses_failed_command "$STATE/give.sh" "a command that fails gives the engine nothing"

# --- the wiring, which no single step's text shows -----------------------------------------------
cat >"$STATE/wiring.py" <<'PY'
import re, sys
import yaml
t = open(sys.argv[1], encoding="utf-8").read()
jobs = yaml.safe_load(t)["jobs"]
name = "Fetch the umbrella's tools at the rules' commit"
every = [(j, s) for j, d in jobs.items() for s in d.get("steps", [])]
def one(n):
    found = [s for _, s in every if s.get("name") == n]
    assert len(found) == 1, f"{len(found)} steps named {n}"
    return found[0]
fetch = [(j, s) for j, s in every if s.get("name") == name]
users = ["contract", "review", "certify", "arm"]
assert [j for j, _ in fetch] == users, fetch
assert all(s["run"] == fetch[0][1]["run"] for _, s in fetch), "the fetch steps differ"
assert fetch[3][1].get("if") == one("Report an unarmed head")["if"], "arm fetches the tools under another condition than the report that needs them"
assert t.count("opencharly/opencharly.git") == len(users) + 2 * len(["plan", "certify"]), "the umbrella is fetched in another way too"
for j, s in every:
    given = set(s.get("env") or {}) & {"AI_REVIEW_PROMPT", "AI_REVIEW_CONTEXT_FILES"}
    assert not given, f"{j}: '{s.get('name')}' sets {given}"
# The commit, from the step that names it to every step that uses it. `certify` names its own, first
# of all: `plan` ran minutes earlier, and a rule can change in between.
naming = [(j, s) for j, s in every if s.get("name") == "Name the commit of the rules"]
assert [j for j, _ in naming] == ["plan", "certify"], naming
assert naming[0][1] == naming[1][1] and naming[0][1]["id"] == "rules", "plan and certify name the commit in two ways"
assert naming[0][1]["env"] == {
    "BASE_SHA": "${{ github.event.merge_group.base_sha }}",
    "EARLIER": "${{ github.repository == 'opencharly/opencharly' && vars.RULES_COMMIT || '' }}",
}, "the queue entry's base is not given, or the emergency variable reaches another repository"
assert t.count("vars.RULES_COMMIT") == 2, "the emergency variable is read elsewhere"
assert jobs["certify"]["steps"][0] == naming[1][1], "certify does not start with the commit"
commit = {j: "${{ steps.rules.outputs.sha }}" if j == "certify" else "${{ needs.plan.outputs.rules_sha }}" for j in users}
for j in users:
    assert j == "certify" or "plan" in jobs[j]["needs"], f"{j} does not wait for the commit"
assert jobs["plan"]["outputs"].get("rules_sha") == "${{ steps.rules.outputs.sha }}", "plan does not hand on the commit"
for j, s in every:
    if re.search(r"\$\{?RULES_SHA\b", s.get("run", "")):
        assert (s.get("env") or {}).get("RULES_SHA") == commit[j], f"{j}: '{s.get('name')}' uses a commit it is not given"
# Every command that reads the rules reads them at that commit, and a sign-off by the keeper set.
readers = [s for _, s in every if re.search(r'"\$HOP_CLI" (rules|pr-check) ', s.get("run", ""))]
assert len(readers) == 3 and all(s["env"].get("AI_REVIEW_MAINTAINER") == "${{ vars.AI_REVIEW_MAINTAINER || '' }}" for s in readers), "a step reads the sign-off without the keeper set"
assert all(re.search(r'"\$HOP_CLI" (rules|pr-check) [^\n]*--ref "\$RULES_SHA"', s["run"]) for s in readers), "a step reads the rules at another commit"
# What the rules step counted reaches the guard, and the rules' name reaches the verdict.
assert one("Give the engine the rules")["id"] == "rules"
assert one("Run the review engine (assemble context, verdict)")["env"].get("RULES_LOADED") == "${{ steps.rules.outputs.loaded }}", "the guard is not given the count"
verdict = one("Post the verdict")
assert verdict["env"].get("RULES") == "${{ steps.rules.outputs.rules }}" and 'echo "Rules: ${RULES}"' in verdict["run"], "the verdict does not name its rules"
assert not re.search(r"REVIEW_CONFIG_REF|runner-config|opencharly/action-review", t), "a second source of rules is named"
PY
wired() { python3 -I "$STATE/wiring.py" "$1" >"$STATE/log" 2>&1; }
check wired "$WF" "nothing else supplies a rule, and every step is given the one commit, the count and the keeper set"
[ "$fails" -eq 0 ] || tail -n 2 "$STATE/log" >&2

# --- the controls ---------------------------------------------------------------------------------
control() { # <case> <script> <sed program> <name>
  sed -E "$3" "$2" >"$STATE/broken.sh"
  if cmp -s "$2" "$STATE/broken.sh"; then fail "control '$4' changed nothing: its line moved"
  elif "$1" "$STATE/broken.sh"; then fail "control '$4' was not caught"
  else pass "control '$4' is caught"; fi
}
control fetches_the_commit "$STATE/fetch.sh" 's/origin "\$RULES_SHA"/origin main/' "the tools are main's newest"
control fetches_the_commit "$STATE/fetch.sh" '/rm -rf design-src/d' "a previous attempt's directory stays"
control refuses_no_commit "$STATE/fetch.sh" '/=~/d' "an empty commit fetches main's newest"
control refuses_empty_prompt "$STATE/give.sh" '/test -n "\$prompt"/d' "an empty prompt is given"
control gives_the_rules "$STATE/give.sh" 's/reference_bytes=.*reference_bytes\)"/reference_bytes=0"/' "the count is not the command's"
control refuses_unreadable "$STATE/name.sh" 's/line=\$\((.*)\)$/line=$(\1 || true)/; /=~/d' "an unread umbrella is accepted"
control refuses_no_base "$STATE/name.sh" '/=~/d' "an entry without a base is accepted"
control names_the_base "$STATE/name.sh" 's/merge_group opencharly/merge_group none/' "the umbrella's queue reads main before its predecessor merged"
control names_an_earlier_commit "$STATE/name.sh" '/sha=\$EARLIER/d' "the emergency variable changes nothing"
control refuses_a_commit_off_main "$STATE/name.sh" 's/ \|\| \{ echo "::error::RULES_COMMIT is no commit of main.*/ || true/' "a pull request's commit is taken for main's"
control refuses_a_commit_off_main "$STATE/name.sh" 's/--first-parent //' "a commit that came with a merge is taken for main's"
control refuses_a_commit_off_main "$STATE/name.sh" '/RULES_COMMIT is no full commit id/d' "a pattern is taken for a commit of main"
control wired "$WF" "s/github.repository == 'opencharly\/opencharly' && vars/vars/" "the emergency variable reaches every repository"
control names_main_in_a_queue "$STATE/name.sh" 's/^( *)sha=\$\{line.*/\1sha=$BASE_SHA/' "another repository's base is taken for the umbrella's"
control wired "$WF" 's/^( +rules_sha: .*outputs\.)sha/\1commit/' "plan hands on a commit no step wrote"
control wired "$WF" 's/^( +RULES_SHA: ).*steps\.rules\.outputs\.sha.*/\1${{ needs.plan.outputs.rules_sha }}/' "the queue compares with the commit plan named"
control wired "$WF" '/^ +BASE_SHA: /d' "the queue entry's base is not handed over"
control wired "$WF" 's/(pr-check .*) --ref "\$RULES_SHA"/\1/' "the contract reads the newest main"
control wired "$WF" 's/(rules "\$\{GITHUB_REPOSITORY\}#\$\{PR_NUMBER\}") --ref "\$RULES_SHA"/\1/' "the engine's rules are the newest main's"
control wired "$WF" '/^ +RULES_LOADED:/d' "the guard has nothing to compare"
control wired "$WF" '/^ +RULES: /d' "the verdict names no rules"
control wired "$WF" '/^ +AI_REVIEW_MAINTAINER:/d' "a sign-off is read without the keeper set"
for n in $(grep -nE '^ +RULES_SHA: ' "$WF" | cut -d: -f1); do
  control wired "$WF" "${n}d" "the step at line $n uses a commit it is not given"
done

if [ "$fails" -ne 0 ]; then echo "rules-source_test: FAILED ($fails finding(s))" >&2; exit 1; fi
echo "rules-source_test: OK"
