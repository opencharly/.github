#!/usr/bin/env bash
# rules-source_test.sh — the rules a pull request is judged by come from one commit of `main`.
#
# WHAT IT PINS, on the shipped text of each step (extracted from the workflow and run):
#   1. `Name the commit of the rules` publishes the commit `main` stands at, and fails when the
#      umbrella cannot be read.
#   2. `Fetch the umbrella's tools at the rules' commit` checks out THAT commit: `main` has moved on
#      in the fixture, and its newer files must not appear. Every job that runs it carries one text.
#   3. `Give the engine the rules` hands the engine the whole prompt, every file and their count, and
#      fails on an empty prompt and on a command that fails.
#   4. Nothing else can supply a rule: no step sets AI_REVIEW_PROMPT or AI_REVIEW_CONTEXT_FILES in its
#      `env:`, and the workflow names no other source.
#   5. Both commands that read the keeper's sign-off are given the keeper set.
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
names_main() {
  : >"$STATE/out"
  GITHUB_OUTPUT="$STATE/out" bash -eo pipefail "$1" >/dev/null 2>&1 && grep -qx "sha=$LATER" "$STATE/out"
}
refuses_unreadable() {
  : >"$STATE/out"
  if GIT_CONFIG_KEY_0="url.file://$STATE/none/.insteadOf" GITHUB_OUTPUT="$STATE/out" bash -eo pipefail "$1" >/dev/null 2>&1; then return 1; fi
  [ ! -s "$STATE/out" ]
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
const files = ["AGENTS.md", "DESIGN.md"].map((f) => ({ path: `${dir}/${f}`, bytes: 100 }));
console.log(JSON.stringify({ rules: `opencharly/opencharly@${flag("--ref")}`, prompt: { path: `${dir}/prompt.md` }, files, reference_bytes: 200 }));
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
  grep -qx "rules=opencharly/opencharly@$THEN" "$STATE/out" &&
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
check refuses_unreadable "$STATE/name.sh" "an umbrella that cannot be read names no commit"
check fetches_the_commit "$STATE/fetch.sh" "the tools are the named commit's, though main has moved on"
check gives_the_rules "$STATE/give.sh" "the engine is given the whole prompt, every file and their count"
check refuses_empty_prompt "$STATE/give.sh" "an empty prompt fails the step: the engine would use its own"
check refuses_failed_command "$STATE/give.sh" "a command that fails gives the engine nothing"

if python3 -I - "$WF" <<'PY'
import re, sys
import yaml
t = open(sys.argv[1], encoding="utf-8").read()
jobs = yaml.safe_load(t)["jobs"]
name = "Fetch the umbrella's tools at the rules' commit"
fetch = [(j, s) for j, d in jobs.items() for s in d.get("steps", []) if s.get("name") == name]
users = ["contract", "review", "certify", "arm"]
assert [j for j, _ in fetch] == users, fetch
assert all((s["run"], s["env"]) == (fetch[0][1]["run"], fetch[0][1]["env"]) for _, s in fetch), "the fetch steps differ"
report = next(s for s in jobs["arm"]["steps"] if s.get("name") == "Report an unarmed head")
assert fetch[3][1].get("if") == report["if"], "arm fetches the tools under another condition than the report that needs them"
assert t.count("opencharly/opencharly.git") == len(users) + 1, "the umbrella is fetched in another way too"
for j, d in jobs.items():
    for s in d.get("steps", []):
        given = set(s.get("env") or {}) & {"AI_REVIEW_PROMPT", "AI_REVIEW_CONTEXT_FILES"}
        assert not given, f"{j}: '{s.get('name')}' sets {given}"
for j in users:
    assert "plan" in jobs[j]["needs"], f"{j} does not wait for the commit"
# Both commands that read a sign-off are given the keeper set, by one text.
readers = [s for d in jobs.values() for s in d.get("steps", []) if re.search(r'"\$HOP_CLI" (rules|pr-check) ', s.get("run", ""))]
assert len(readers) == 2 and all(s["env"].get("AI_REVIEW_MAINTAINER") == "${{ vars.AI_REVIEW_MAINTAINER || '' }}" for s in readers), "a step reads the sign-off without the keeper set"
assert not re.search(r"REVIEW_CONFIG_REF|runner-config|opencharly/action-review", t), "a second source of rules is named"
PY
then pass "nothing else supplies a rule, and every job fetches the tools by one text"
else fail "the workflow's wiring"; fi

# --- the controls ---------------------------------------------------------------------------------
control() { # <case> <script> <sed program> <name>
  sed -E "$3" "$2" >"$STATE/broken.sh"
  if cmp -s "$2" "$STATE/broken.sh"; then fail "control '$4' changed nothing: its line moved"
  elif "$1" "$STATE/broken.sh"; then fail "control '$4' was not caught"
  else pass "control '$4' is caught"; fi
}
control fetches_the_commit "$STATE/fetch.sh" 's/origin "\$RULES_SHA"/origin main/' "the tools are main's newest"
control fetches_the_commit "$STATE/fetch.sh" '/rm -rf design-src/d' "a previous attempt's directory stays"
control refuses_empty_prompt "$STATE/give.sh" '/test -n "\$prompt"/d' "an empty prompt is given"
control gives_the_rules "$STATE/give.sh" 's/reference_bytes=.*reference_bytes\)"/reference_bytes=0"/' "the count is not the command's"
control refuses_unreadable "$STATE/name.sh" 's/line=\$\((.*)\)$/line=$(\1 || true)/; /=~/d' "an unread umbrella is accepted"

if [ "$fails" -ne 0 ]; then echo "rules-source_test: FAILED ($fails finding(s))" >&2; exit 1; fi
echo "rules-source_test: OK"
