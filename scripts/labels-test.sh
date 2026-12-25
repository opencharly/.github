#!/usr/bin/env bash
# labels-test.sh — coverage for scripts/labels.sh with a mock `gh` on PATH.
# The RED arms are the point: a taxonomy tool that cannot fail is not a tool.
# The form rewrite writes an `ISSUE` message with the umbrella's HOP tools (`scripts/gh/cli.ts`),
# from a fresh clone of the umbrella's `main` — the command the audit workflow runs — or from
# `HOP_CLI` when it names a checkout already on disk.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
export STATE
trap 'rm -rf "$STATE"' EXIT

if [ -z "${HOP_CLI:-}" ]; then
  git clone --quiet --depth 1 --filter=blob:none --no-checkout \
    --branch main https://github.com/opencharly/opencharly.git "$STATE/design-src"
  git -C "$STATE/design-src" checkout -q HEAD -- scripts/gh
  HOP_CLI="$STATE/design-src/scripts/gh/cli.ts"
fi
export HOP_CLI GH_STATE_DIR="$STATE/hop-state"

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$STATE/repo/scripts" "$STATE/repo/labels" "$STATE/bin"
cp "$root/scripts/labels.sh" "$root/scripts/lib-org.sh" "$STATE/repo/scripts/"
cp "$root/labels/taxonomy.json" "$root/labels/category-rules.json" "$STATE/repo/labels/"
jq -n '{used:["opencharly/repo1#10"],rounds:[]}' > "$STATE/repo/labels/cold-reader-used.json"

cat > "$STATE/bin/gh" <<'GH'
#!/usr/bin/env bash
set -uo pipefail
S="${STATE:?}"
cmd="${1:-}"; shift || true
record() { printf '%s\n' "$*" >> "$S/calls"; }
case "$cmd" in
  api)
    case "$*" in
      *"-X PATCH"*)
        # The body PATCH carries the new body on stdin (`-F body=@-`).
        cat > "$S/patched_body"
        record "api $*"
        printf '%s\n' "$*" >> "$S/patched"
        exit 0 ;;
      *"-X POST"*|*"-X DELETE"*)
        record "api $*"
        if [[ -f "$S/quota_apply" ]]; then echo 'API rate limit already exceeded for user ID 1' >&2; exit 1; fi
        exit 0 ;;
    esac
    url=""; jqexpr=""
    while (($#)); do
      case "$1" in
        --paginate) ;;
        --jq) shift; jqexpr="${1:-}" ;;
        *) url="$1" ;;
      esac
      shift
    done
    case "$url" in
      orgs/opencharly/repos*)
        printf 'repo1\tfalse\tfalse\tmain\nrepo2\tfalse\tfalse\tmain\narchived\ttrue\tfalse\tmain\n' ;;
      orgs/opencharly)
        printf '{"public_repos":3,"total_private_repos":0}' | jq -r "${jqexpr:-.}" ;;
      repos/opencharly/repo1/labels*)
        if [[ -f "$S/dead_token" ]]; then echo 'HTTP 401: Bad credentials (https://api.github.com/repos/opencharly/repo1/labels)' >&2; exit 1; fi
        if [[ -f "$S/labels_repo1" ]]; then
          if [[ "$jqexpr" == '.[].name' ]]; then cut -f1 "$S/labels_repo1"; else cat "$S/labels_repo1"; fi
        else printf 'category:runtime\tD93F0B\tThe charly host, loader/provider framework, cross-cutting contract, or host capability.\ntype:fix\tB60205\tstale description\nbug\td73a4a\tdefault\n'; fi ;;
      repos/opencharly/repo2/labels*)
        if [[ -f "$S/quota" ]]; then echo 'API rate limit exceeded' >&2; exit 1; fi
        if [[ -f "$S/perm" ]]; then echo 'Resource not accessible by integration' >&2; exit 1; fi
        if [[ -f "$S/issues_disabled" ]]; then printf 'bug\td73a4a\tdefault\n'; fi
        : ;;
      repos/opencharly/repo1/issues*labels=*)
        if [[ -f "$S/quota_migrate" ]]; then echo 'API rate limit exceeded' >&2; exit 1; fi
        cat "$S/carriers" 2>/dev/null || : ;;
      repos/opencharly/repo1/issues/19)
        if [[ "$jqexpr" == *".body"* ]]; then [[ -f "$S/form_body_19" ]] && cat "$S/form_body_19" || printf ''; else printf 'category:runtime\ntype:fix\nbasis:behavior\nrequires:kvm\n'; fi ;;
      repos/opencharly/repo1/issues/[0-9]*)
        if [[ "$jqexpr" == *".body"* ]]; then n="${url##*/}"; [[ -f "$S/body_$n" ]] && cat "$S/body_$n" || printf ''; else printf 'category:runtime\ntype:fix\nbasis:behavior\n'; fi ;;
      repos/opencharly/repo1/issues*)
        if [[ -f "$S/clean_issues" ]]; then
          if [[ "$jqexpr" == *".number"* && "$jqexpr" != *"@json"* ]]; then printf '20\n'
          else printf '%s\n' '{"number":20,"title":"clean","body":"","labels":["category:runtime","type:fix","basis:debt","bug"]}'; fi
        elif [[ "$jqexpr" == *".number"* && "$jqexpr" != *"@json"* ]]; then
          printf '10\n11\n12\n13\n15\n16\n'
        else
          printf '%s\n' \
            '{"number":10,"title":"missing type","body":"### Category\n\ncategory:runtime\n\n### Type\n\ntype:fix\n\n### Basis\n\nbasis:behavior\n","labels":["category:runtime"]}' \
            '{"number":11,"title":"two categories","body":"","labels":["category:runtime","category:delivery","type:fix","basis:debt"]}' \
            '{"number":12,"title":"retired and forbidden","body":"","labels":["category:runtime","type:fix","basis:behavior","bug","priority:high"]}' \
            '{"number":13,"title":"design amendment","body":"Amend DESIGN.md to add the rule","labels":[]}' \
            '{"number":15,"title":"extra one","body":"","labels":[]}' \
            '{"number":16,"title":"extra two","body":"","labels":[]}'
          [[ -f "$S/retired_axis" ]] && printf '%s\n' '{"number":14,"title":"retired axis value","body":"### Type\n\ntype:fix\n\n### Basis\n\nbasis:behavior\n","labels":["category:runtime","type:design","basis:behavior"]}'
          [[ -f "$S/multi_requires" ]] && printf '%s\n' '{"number":17,"title":"two requires","body":"### Category\n\ncategory:runtime\n\n### Type\n\ntype:fix\n\n### Basis\n\nbasis:behavior\n\n### Requires\n\nrequires:gpu-nvidia, requires:kvm\n","labels":["category:runtime","type:fix","basis:behavior"]}'
          [[ -f "$S/multi_requires_set" ]] && printf '%s\n' '{"number":18,"title":"requires already set","body":"### Category\n\ncategory:runtime\n\n### Type\n\ntype:fix\n\n### Basis\n\nbasis:behavior\n\n### Requires\n\nrequires:gpu-nvidia, requires:kvm\n","labels":["category:runtime","type:fix","basis:behavior","requires:gpu-nvidia","requires:kvm"]}'
          [[ -f "$S/form_body_19" ]] && jq -cn --arg b "$(cat "$S/form_body_19")" --argjson l "$(cat "$S/form_labels_19" 2>/dev/null || echo '[]')" '{number:19,title:"whole form",body:$b,user:"Some_Filer",labels:$l}'
        fi ;;
      repos/opencharly/repo1/pulls*)
        if [[ -f "$S/quota_pulls" ]]; then echo 'API rate limit exceeded' >&2; exit 1; fi
        : ;;
      repos/opencharly/repo2/issues*)
        if [[ -f "$S/quota" ]]; then echo 'API rate limit exceeded' >&2; exit 1; fi
        : ;;
      repos/opencharly/repo2/pulls*)
        if [[ -f "$S/merged_pull" ]]; then printf '99\t%s\tfix: x\tCloses #10\n' "$(cat "$S/merged_pull")"; fi ;;
      *) echo "unexpected api: $url" >&2; exit 1 ;;
    esac
    exit 0 ;;
  label)
    record "label $*"
    case "${1:-}" in delete) [[ -f "$S/delete_fail" ]] && exit 1 ;; esac
    exit 0 ;;
  issue)
    record "issue $*"
    case "${1:-}" in
      edit) [[ -f "$S/edit_fail" ]] && exit 1; exit 0 ;;
      list)
        if [[ -f "$S/issues_disabled" ]]; then
          echo "the 'opencharly/repo2' repository has disabled issues" >&2
          exit 1
        fi
        printf '1\n'; exit 0 ;;
      view)
        # The issue number selects the body: 31-38 exercise the basis proposals.
        body=""
        case "${2:-}" in
          31) body='## Problem statement\n\nD-CORE-3 does not hold:\n\n```\n$ cmd\nwrong output\nexit 1\n```\n' ;;
          32) body='## Root cause analysis\n\nThe script retries blindly, against AGENTS.md C5\n' ;;
          33) body='## Problem statement\n\nnone\n' ;;
          34) body='Amend DESIGN.cue to add #Deploy\n' ;;
          35) body='## Remedies\n\nnone; the last path it names is zz-unmapped/notes.txt\n' ;;
          36) body='none. Feature request: please add a plugin for X. Create a new repository plugin-x for it' ;;
          38) body='design debt: the config still declares the retired shape\n' ;;
          37) printf '{"title":"t","body":"","labels":["category:delivery","type:repo","basis:request"]}\n'; exit 0 ;;
          *) body='Amend DESIGN.md to add the rule' ;;
        esac
        if [[ "$*" == *"TITLE:"* ]]; then printf 'TITLE: t\nURL: u\n'; [[ "$*" == *"AUTHOR:"* ]] && printf 'AUTHOR: a\n'; printf 'BODY: b\n'
        elif [[ "${2:-}" == 10 ]]; then printf '{"title":"t","body":"%s","labels":["category:runtime","type:fix"]}\n' "$body"
        else printf '{"title":"t","body":"%s","labels":[]}\n' "$body"; fi
        exit 0 ;;
    esac ;;
  pr)
    record "pr $*"
    printf '{"title":"fix: x","body":"Closes #10","files":["candy/x/Containerfile"]}\n'
    exit 0 ;;
esac
echo "unexpected gh: $cmd $*" >&2
exit 1
GH
chmod +x "$STATE/bin/gh"

OUT=""; RC=0
run() { PATH="$STATE/bin:$PATH" OPENCHARLY_ORG=opencharly LABELS_REPOS="${LABELS_REPOS:-}" TMPDIR="$STATE" bash "$STATE/repo/scripts/labels.sh" "$@"; }
capture() { set +e; OUT="$(run "$@" 2>&1)"; RC=$?; set -e; }

# 1. sync --dry-run plans creates/updates and writes nothing.
: > "$STATE/calls"
capture sync --repo repo1 --dry-run
[[ $RC -eq 0 ]] || fail "sync dry-run must succeed (rc=$RC): $OUT"
grep -q 'PLAN UPDATE repo1 type:fix' <<<"$OUT" || fail "dry-run must plan the stale type:fix update"
grep -q 'PLAN CREATE repo1 category:delivery' <<<"$OUT" || fail "dry-run must plan a missing label"
[[ ! -s "$STATE/calls" ]] || fail "dry-run must not write labels"
echo "ok   sync --dry-run plans creates/updates and writes nothing"

# 2. sync applies creates and edits.
: > "$STATE/calls"
capture sync --repo repo1
[[ $RC -eq 0 ]] || fail "sync must succeed (rc=$RC): $OUT"
grep -q 'label create category:delivery -R opencharly/repo1' "$STATE/calls" || fail "sync must create a missing label"
grep -q 'label edit type:fix -R opencharly/repo1' "$STATE/calls" || fail "sync must update a stale label"
echo "ok   sync creates missing labels and updates stale ones"

# 3. a quota refusal is one named class and the unevaluated set is printed.
: > "$STATE/quota"; : > "$STATE/perm"
capture sync --repo repo1,repo2
[[ $RC -ne 0 ]] || fail "a quota refusal must exit non-zero"
grep -q 'API RATE LIMITED' <<<"$OUT" || fail "the quota class must be named: $OUT"
grep -q 'NOT EVALUATED' <<<"$OUT" || fail "the unevaluated set must be printed: $OUT"
echo "ok   a quota refusal stops the sweep and names the unevaluated set"

# 3b. a refused token ends the run at the first refusal: no later repo is called.
: > "$STATE/dead_token"; : > "$STATE/calls"
capture sync --repo repo1,repo2
[[ $RC -ne 0 ]] || fail "a refused token must exit non-zero"
grep -q 'the token was refused (HTTP 401)' <<<"$OUT" || fail "the refused-token class must be named: $OUT"
! grep -q 'labels unreadable' <<<"$OUT" || fail "a refused token is not an unreadable repo: $OUT"
! grep -q 'repo2' "$STATE/calls" || fail "a refused token must stop before the next repo: $(cat "$STATE/calls")"
rm -f "$STATE/dead_token"
echo "ok   a refused token ends the sync at the first refusal"

# 3c. shards cuts the non-archived repos, in sync's order, into JSON lists of at most N.
capture shards --size 1
[[ $RC -eq 0 && "$OUT" == '["repo1","repo2"]' ]] || fail "shards --size 1 must list each repo alone (rc=$RC): $OUT"
capture shards --size 2
[[ $RC -eq 0 && "$OUT" == '["repo1 repo2"]' ]] || fail "shards --size 2 must put both repos in one shard (rc=$RC): $OUT"
capture shards --size 5 --repos repo2
[[ $RC -eq 0 && "$OUT" == '["repo2"]' ]] || fail "shards must honour the allow-list (rc=$RC): $OUT"
capture shards --size 0
[[ $RC -ne 0 ]] || fail "shards --size 0 must be refused: $OUT"
capture shards --size 2 --repos
[[ $RC -ne 0 ]] && grep -q -- '--repos needs a value' <<<"$OUT" || fail "shards --repos with no value must name the flag (rc=$RC): $OUT"
echo "ok   shards cuts the selected repos into lists of at most N"

# 4. a permission refusal aborts with the required permission.
rm -f "$STATE/quota"; : > "$STATE/perm"
capture sync --repo repo2
[[ $RC -ne 0 ]] || fail "a permission refusal must exit non-zero"
grep -q 'permission denied' <<<"$OUT" || fail "the permission class must abort: $OUT"
rm -f "$STATE/perm"
echo "ok   a permission refusal aborts with the required permission"

# 5. audit finds missing/multi/unknown and --strict reds.
capture audit --repo repo1 --strict
[[ $RC -ne 0 ]] || fail "audit --strict must exit 1 on findings"
grep -q 'FINDING opencharly/repo1#10 missing=2' <<<"$OUT" || fail "a missing type and a missing basis must be a finding: $OUT"
grep -q 'FINDING opencharly/repo1#13 missing=3' <<<"$OUT" || fail "an issue with no label is missing all three axes: $OUT"
grep -q 'FINDING opencharly/repo1#11 missing=0 multi=1' <<<"$OUT" || fail "two categories must be a finding: $OUT"
grep -q 'FINDING opencharly/repo1#12 .*unknown=bug' <<<"$OUT" || fail "a retired label must be a finding: $OUT"
grep -q 'FINDING opencharly/repo1#12 .*forbidden=priority:high' <<<"$OUT" || fail "a forbidden prefix must be a finding: $OUT"
echo "ok   audit finds missing, multi-value and unknown labels"

# 5b. the optional multi-valued requires axis: many values are not a finding, and --apply
# adds every selected answer in one edit, without re-adding or inventing one.
: > "$STATE/multi_requires"; : > "$STATE/multi_requires_set"
capture audit --repo repo1 --strict
! grep -q 'FINDING opencharly/repo1#17' <<<"$OUT" || fail "two requires values must not be a multi finding: $OUT"
! grep -q 'FINDING opencharly/repo1#18' <<<"$OUT" || fail "a fully labelled multi axis must not be a finding: $OUT"
: > "$STATE/calls"
capture audit --repo repo1 --apply
grep -q 'api -X POST repos/opencharly/repo1/issues/17/labels -f labels\[\]=requires:gpu-nvidia -f labels\[\]=requires:kvm' "$STATE/calls" || fail "every selected requires value must be applied in one edit: $STATE/calls"
! grep -q 'api -X POST repos/opencharly/repo1/issues/18/labels' "$STATE/calls" || fail "an already-applied multi axis must not be re-added: $STATE/calls"
! grep -q 'requires:none' "$STATE/calls" || fail "a multi apply must not invent requires:none: $STATE/calls"
rm -f "$STATE/multi_requires" "$STATE/multi_requires_set"
echo "ok   the optional multi axis allows many values and applies every selected answer"

# 6. audit --apply maps ONLY the form answer and never guesses.
: > "$STATE/calls"
capture audit --repo repo1 --apply
grep -q 'api -X POST repos/opencharly/repo1/issues/10/labels -f labels\[\]=type:fix' "$STATE/calls" || fail "the form answer must be applied"
grep -q 'api -X POST repos/opencharly/repo1/issues/10/labels -f labels\[\]=basis:behavior' "$STATE/calls" || fail "the form's basis answer must be applied: every declared axis is read from the form"
! grep -q 'api -X POST repos/opencharly/repo1/issues/11/labels' "$STATE/calls" || fail "a multi-value axis must never be auto-picked"
! grep -q 'api -X POST repos/opencharly/repo1/issues/12/labels' "$STATE/calls" || fail "a complete axis must not be re-applied"
echo "ok   audit --apply maps the form answer only"

# 6f. the workflow's audit applies on every event, and a finding fails every run but an issue's.
mkdir -p "$STATE/audit-step/scripts"
echo 'echo "labels.sh $*"; exit 3' > "$STATE/audit-step/scripts/labels.sh"
python3 - "$root/.github/workflows/label-audit.yml" > "$STATE/audit-step/run.sh" <<'PY' || fail "label-audit.yml must run its audit with no variable to switch it and no tolerated failure"
import sys, yaml
text = open(sys.argv[1]).read()
job = yaml.safe_load(text)["jobs"]["audit"]
step = next(s for s in job["steps"] if s.get("name") == "Audit the org issue-label taxonomy")
print(step["run"])
sys.exit("vars.LABELS_" in text or "continue-on-error" in job or "continue-on-error" in step or "if" in step)
PY
while IFS='|' read -r event want; do
  rc=0; got="$(cd "$STATE/audit-step" && env -i PATH="$PATH" EVENT_NAME="$event" ISSUE_REPO=o/r ISSUE_NUM=7 bash run.sh)" || rc=$?
  [[ $rc -eq 3 ]] || fail "on $event the workflow must end with the audit's exit status, 3 here: $rc"
  [[ "$got" == "labels.sh $want" ]] || fail "on $event the workflow must run '$want': $got"
done <<'EVENTS'
schedule|audit --org --state open --apply --strict --close-pass
workflow_dispatch|audit --org --state open --apply --strict --close-pass
issues|audit --issue o/r#7 --apply
EVENTS
echo "ok   the workflow's audit applies on every event and fails on a finding, with no variable to switch it"

# 6g. a quota refusal during audit --apply stops it: no further write, the repo unevaluated.
# Issue 10 has two missing axes and issue 17 comes after it, so a lost stop writes again.
: > "$STATE/calls"; : > "$STATE/quota_apply"; : > "$STATE/multi_requires"
capture audit --repo repo1 --apply
[[ $RC -ne 0 ]] || fail "a quota refusal during audit --apply must exit non-zero"
grep -q 'API RATE LIMITED applying' <<<"$OUT" || fail "the quota class must be named for the write: $OUT"
[[ "$(grep -c 'api -X POST' "$STATE/calls")" -eq 1 ]] || fail "no write may follow the refusal: $(cat "$STATE/calls")"
grep -q 'LABELS_REPOS="repo1"' <<<"$OUT" || fail "the refused repo must be listed for retry: $OUT"
rm -f "$STATE/quota_apply" "$STATE/multi_requires"
echo "ok   audit --apply stops at a quota refusal"

# 6e. audit --issue scopes to ONE issue and applies only ITS form answer.
: > "$STATE/calls"
capture audit --issue opencharly/repo1#10 --apply
[[ $RC -eq 0 ]] || fail "audit --issue must succeed: $OUT"
grep -q 'api -X POST repos/opencharly/repo1/issues/10/labels -f labels\[\]=type:fix' "$STATE/calls" || fail "audit --issue must apply the issue's form answer"
! grep -q 'api -X POST repos/opencharly/repo1/issues/13/labels' "$STATE/calls" || fail "audit --issue must not touch another issue"
[[ "$(grep -c 'api -X POST' "$STATE/calls")" -eq 2 ]] || fail "audit --issue must apply exactly the two missing axes of that issue"
: > "$STATE/calls"
capture audit --issue opencharly/repo1#15 --apply
[[ $RC -eq 0 ]] || fail "audit --issue on a form-less issue must still succeed: $OUT"
! grep -q 'api -X POST' "$STATE/calls" || fail "audit --issue must never invent a form answer"
grep -q 'FINDING opencharly/repo1#15 missing=3' <<<"$OUT" || fail "audit --issue must report the missing axes"
capture audit --issue nope
[[ $RC -ne 0 ]] || fail "a malformed --issue must die"
echo "ok   audit --issue scopes to one issue and applies only its form answer"

# 6f. a repo with GitHub issues disabled is a PROPERTY, not a request failure.
: > "$STATE/issues_disabled"; : > "$STATE/calls"
capture retire --repo repo2 --dry-run
[[ $RC -eq 0 ]] || fail "retire must not fail on an issues-disabled repo: $OUT"
grep -q 'has issues disabled' <<<"$OUT" || fail "the issues-disabled state must be NAMED: $OUT"
[[ "$(grep -c 'has issues disabled' <<<"$OUT")" -eq 1 ]] || fail "it must be named ONCE per repo"
! grep -q 'request failed' <<<"$OUT" || fail "an issues-disabled repo must never be 'request failed'"
grep -q 'PLAN DELETE repo2 bug' <<<"$OUT" || fail "the deletion plan must still be produced"
rm -f "$STATE/issues_disabled"
echo "ok   an issues-disabled repo is a named property, not a request failure"

# 6b. classify + apply round-trip (the TSV path).
capture classify --repo repo1 --out "$STATE/class.tsv"
[[ $RC -eq 0 ]] || fail "classify must succeed: $OUT"
grep -q $'repo1\t13\tcategory:runtime\ttype:decision\tbasis:request' "$STATE/class.tsv" || fail "classify must resolve a DESIGN amendment to decision + request"
grep -q $'repo1\t10\tcategory:runtime\ttype:fix\tbasis:behavior' "$STATE/class.tsv" || fail "classify must read the form answers and keep the existing canonical category"
: > "$STATE/calls"
capture apply --from "$STATE/class.tsv"
[[ $RC -eq 0 ]] || fail "apply from classify must succeed: $OUT"
grep -q 'api -X POST repos/opencharly/repo1/issues/13/labels -f labels\[\]=category:runtime -f labels\[\]=type:decision -f labels\[\]=basis:request' "$STATE/calls" || fail "the classified row must be applied with all three axes through the REST label endpoint"
echo "ok   classify + apply round-trip from the issue text"

# 6c. the retire gate ignores retired labels; a real finding still reds it.
: > "$STATE/clean_issues"
capture audit --repo repo1 --strict
[[ $RC -ne 0 ]] || fail "a retired label is a normal-audit finding"
capture audit --repo repo1 --strict --ignore-retired
[[ $RC -eq 0 ]] || fail "audit --ignore-retired must clear a retired-only finding: $OUT"
capture retire --repo repo1 --after-backfill --dry-run
[[ $RC -eq 0 ]] || fail "retire --after-backfill must proceed when only retired labels remain: $OUT"
grep -q 'PLAN DELETE repo1 bug' <<<"$OUT" || fail "the clean retirement must plan the retired label"
rm -f "$STATE/clean_issues"
echo "ok   the retire gate ignores retired labels but keeps real findings"

# 6d. classify stops on a quota refusal and prints the retry set.
: > "$STATE/quota"
capture classify --repo repo1,repo2
[[ $RC -ne 0 ]] || fail "classify must exit non-zero on a quota refusal"
grep -q 'API RATE LIMITED' <<<"$OUT" || fail "classify must name the quota class: $OUT"
grep -q 'NOT EVALUATED' <<<"$OUT" || fail "classify must print the unevaluated set: $OUT"
rm -f "$STATE/quota"
echo "ok   classify stops on a quota refusal and prints the retry set"

# 7. apply reads a reviewed TSV, skips ?, and validates the closed set.
cat > "$STATE/apply.tsv" <<'TSV'
repo	issue	category	type	basis	confidence	evidence	title
repo1	10	category:runtime	type:fix	basis:behavior	high	x	y
repo1	11	?	?	?	low	x	y
TSV
: > "$STATE/calls"
capture apply --from "$STATE/apply.tsv"
[[ $RC -eq 0 ]] || fail "apply must succeed: $OUT"
grep -q 'api -X POST repos/opencharly/repo1/issues/10/labels -f labels\[\]=category:runtime -f labels\[\]=type:fix -f labels\[\]=basis:behavior' "$STATE/calls" || fail "apply must add all three reviewed labels through the REST label endpoint"
! grep -q 'repos/opencharly/repo1/issues/11' "$STATE/calls" || fail "apply must skip ?"
echo "ok   apply adds reviewed labels and skips under-specified rows"

# 7b. the closed-set validation has no pipefail/SIGPIPE race.
grep -q 'grep -qxF "\$value" <<<"\$(spec_axis_names "\$axis")"' "$STATE/repo/scripts/labels.sh" || fail "valid_axis_value must use a here-string"
! grep -q "printf .*| grep -q" "$STATE/repo/scripts/labels.sh" || fail "a printf|grep -q pipeline remains (SIGPIPE/pipefail race)"
echo "ok   the closed-set validation has no SIGPIPE/pipefail race"

# 8. sample excludes used ids, records the round, and never reuses a set.
capture sample --n 2 --out "$STATE/sample.txt" --record --set T --revision v18
[[ $RC -eq 0 ]] || fail "sample must succeed: $OUT"
grep -q '=== opencharly/repo1#11' "$STATE/sample.txt" || fail "sample must draw an unused id"
grep -q '=== opencharly/repo1#12' "$STATE/sample.txt" || fail "sample must draw the second unused id"
! grep -q 'repo1#10' "$STATE/sample.txt" || fail "sample must exclude a used id"
grep -q '^AUTHOR: a$' "$STATE/sample.txt" || fail "sample must carry each issue's author, which origin: is decided by"
[[ "$(jq -r '.used | length' "$STATE/repo/labels/cold-reader-used.json")" -eq 3 ]] || fail "sample --record must append the ids to used"
jq -e '.rounds[-1].set == "T" and .rounds[-1].revision == "v18"' "$STATE/repo/labels/cold-reader-used.json" >/dev/null || fail "sample --record must append the round"
echo "ok   sample excludes used ids and records a disjoint round"

# 8b. sample --from records the fixture that was ACTUALLY tested, not a redraw.
cat > "$STATE/from.txt" <<'F'
=== opencharly/repo1#13
=== opencharly/repo1#14
F
capture sample --from "$STATE/from.txt" --record --set R --revision vtest
[[ $RC -eq 0 ]] || fail "sample --from must succeed: $OUT"
[[ "$(jq -r '.used | length' "$STATE/repo/labels/cold-reader-used.json")" -eq 5 ]] || fail "sample --from must append the tested ids"
jq -e '.rounds[-1].set == "R" and .rounds[-1].revision == "vtest" and (.rounds[-1].issues | length) == 2' "$STATE/repo/labels/cold-reader-used.json" >/dev/null || fail "sample --from must record the tested round"
echo "ok   sample --from records the tested fixture exactly"

# 8c. sample dies when it cannot satisfy --n.
capture sample --n 5 --out "$STATE/short.txt"
[[ $RC -ne 0 ]] || fail "sample must die when it cannot draw --n"
grep -q 'cannot draw 5' <<<"$OUT" || fail "the short draw must be named: $OUT"
echo "ok   sample dies when it cannot satisfy --n"

# 8d. sample stops on a quota refusal.
: > "$STATE/quota"
capture sample --n 2 --out "$STATE/sampleq.txt"
[[ $RC -ne 0 ]] || fail "sample must exit non-zero on a quota refusal"
grep -q 'API RATE LIMITED' <<<"$OUT" || fail "sample must name the quota class: $OUT"
rm -f "$STATE/quota"
echo "ok   sample stops on a quota refusal"

# 9. retire --dry-run lists a retired label and deletes nothing.
: > "$STATE/calls"
capture retire --repo repo1 --dry-run
[[ $RC -eq 0 ]] || fail "retire --dry-run must succeed: $OUT"
grep -q 'PLAN DELETE repo1 bug' <<<"$OUT" || fail "a present retired label must be planned"
! grep -q 'label delete' "$STATE/calls" || fail "retire --dry-run must not delete"
echo "ok   retire --dry-run lists retired labels and deletes nothing"

# 9b. retire stops on a quota refusal.
: > "$STATE/quota"
capture retire --repo repo1,repo2 --dry-run
[[ $RC -ne 0 ]] || fail "retire must exit non-zero on a quota refusal"
grep -q 'API RATE LIMITED' <<<"$OUT" || fail "retire must name the quota class: $OUT"
rm -f "$STATE/quota"
echo "ok   retire stops on a quota refusal"

# 9c. audit --close-pass stops when the merged-PR read is refused.
: > "$STATE/quota_pulls"
capture audit --repo repo1 --close-pass
[[ $RC -ne 0 ]] || fail "audit --close-pass must exit non-zero on a quota refusal"
grep -q 'API RATE LIMITED' <<<"$OUT" || fail "the close-pass quota must be named: $OUT"
rm -f "$STATE/quota_pulls"
echo "ok   audit --close-pass stops on a quota refusal"

# 9d. a pull request merged in the last 7 days that does not fit its issue is a finding of the close pass.
date -u -d '6 days ago' +%Y-%m-%dT%H:%M:%SZ > "$STATE/merged_pull"
capture audit --repo repo2 --close-pass
[[ $RC -eq 0 ]] && grep -q 'findings=1 ' <<<"$OUT" || fail "without --strict the mismatch must only be reported (rc=$RC): $OUT"
capture audit --repo repo2 --close-pass --strict
[[ $RC -eq 1 ]] && grep -q 'MISMATCH opencharly/repo2#99 closes opencharly/repo2#10' <<<"$OUT" \
  || fail "with --strict the mismatch must fail the audit (rc=$RC): $OUT"
date -u -d '8 days ago' +%Y-%m-%dT%H:%M:%SZ > "$STATE/merged_pull"
capture audit --repo repo2 --close-pass --strict
[[ $RC -eq 0 ]] || fail "a merge older than 7 days must not be judged (rc=$RC): $OUT"
rm "$STATE/merged_pull"
echo "ok   audit --close-pass reports a recent pull request that does not fit its issue, and --strict fails on it"

# 10. render emits HOP's four issue sections then the label dropdowns and the closed sets, as
# YAML GitHub can load.
capture render --out "$STATE/issue.yml"
[[ $RC -eq 0 ]] || fail "render must succeed: $OUT"
python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1]))' "$STATE/issue.yml" || fail "the rendered form must be valid YAML"
for f in problem rca spike remedies category type basis requires hive rule design origin; do
  grep -q "^    id: $f$" "$STATE/issue.yml" || fail "the form must carry the field $f"
done
narr_last="$(grep -n '^    id: remedies$' "$STATE/issue.yml" | cut -d: -f1)"
axis_first="$(grep -n '^    id: category$' "$STATE/issue.yml" | cut -d: -f1)"
[[ -n "$narr_last" && -n "$axis_first" && "$narr_last" -lt "$axis_first" ]] || fail "the label dropdowns must come after the narrative fields"
for h in 'Problem statement' 'Root cause analysis' 'Spike' 'Remedies'; do
  grep -qxF "      label: \"$h\"" "$STATE/issue.yml" || fail "the form must ask for HOP's section '$h' under its exact heading"
done
grep -qxF '        - Observed behaviour:' "$STATE/issue.yml" || fail "the problem statement must be prefilled with HOP's prompts"
grep -q 'at most one origin' "$STATE/issue.yml" || fail "an optional single-valued axis must read 'at most one': $(grep -m1 '^description:' "$STATE/issue.yml")"
grep -q 'any number of hive' "$STATE/issue.yml" || fail "an optional multi-valued axis must read 'any number of'"
grep -q '^        ## Labels (applied by the label audit)$' "$STATE/issue.yml" || fail "the form must head the label group"
[[ "$(grep -c '^        - category:' "$STATE/issue.yml")" -eq 6 ]] || fail "the form must offer 6 categories"
[[ "$(grep -c '^        - type:' "$STATE/issue.yml")" -eq 7 ]] || fail "the form must offer 7 types"
[[ "$(grep -c '^        - basis:' "$STATE/issue.yml")" -eq 5 ]] || fail "the form must offer 5 bases"
[[ "$(grep -c '^        - requires:' "$STATE/issue.yml")" -eq 30 ]] || fail "the form must offer 30 requires values"
grep -q '^    id: requires$' "$STATE/issue.yml" || fail "the form must emit a requires dropdown"
grep -q '^      multiple: true$' "$STATE/issue.yml" || fail "the requires dropdown must be multiple-select"
grep -q '^      required: false$' "$STATE/issue.yml" || fail "the requires dropdown must be optional"
grep -q 'any number of requires' "$STATE/issue.yml" || fail "the form must describe requires as optional and multi-valued"
cmp -s "$STATE/issue.yml" "$root/.github/ISSUE_TEMPLATE/issue.yml" || fail "the committed issue form is not what render emits from the taxonomy"
echo "ok   render emits HOP's four sections then the label dropdowns as valid YAML, and the committed form is that output"

# 10b. the axes are the taxonomy's: a taxonomy whose form list and labels disagree is refused.
cp "$STATE/repo/labels/taxonomy.json" "$STATE/taxonomy.good"
jq '.issue_form.basis_values |= .[0:4]' "$STATE/taxonomy.good" > "$STATE/repo/labels/taxonomy.json"
capture audit --repo repo1
[[ $RC -ne 0 ]] || fail "a form list that omits a label of its axis must be refused"
grep -q "issue_form.basis_values must list exactly the labels of axis 'basis'" <<<"$OUT" || fail "the refusal must name the axis: $OUT"
jq '.labels += [{"name":"scope:x","axis":"scope","color":"000000","description":"x","test":"x"}]' "$STATE/taxonomy.good" > "$STATE/repo/labels/taxonomy.json"
capture audit --repo repo1
if [[ $RC -eq 0 ]] || ! grep -q 'label on an axis taxonomy.json does not declare: scope:x' <<<"$OUT"; then
  fail "a label on an undeclared axis must be refused: $OUT"
fi
# A fourth axis is a taxonomy edit only: render emits its dropdown and names it in the intro.
jq '.axes += [{"name":"scope","required":true,"single":true,"form_description":"The scope; exactly one."}]
    | .labels += [{"name":"scope:x","axis":"scope","color":"000000","description":"x","test":"The first scope."},
                  {"name":"scope:y","axis":"scope","color":"000000","description":"y","test":"The second scope."}]
    | .issue_form.scope_values = ["scope:x","scope:y"]' "$STATE/taxonomy.good" > "$STATE/repo/labels/taxonomy.json"
capture render --out "$STATE/issue4.yml"
[[ $RC -eq 0 ]] || fail "render must accept a fourth declared axis: $OUT"
grep -q '^    id: scope$' "$STATE/issue4.yml" || fail "render must emit a dropdown for a fourth axis declared only in the taxonomy"
grep -q '^        - scope:x$' "$STATE/issue4.yml" || fail "the fourth axis's options must come from its form list"
grep -q 'one category, one type, one basis and one scope' "$STATE/issue4.yml" || fail "the form's intro must name every declared axis"
cp "$STATE/taxonomy.good" "$STATE/repo/labels/taxonomy.json"
echo "ok   an axis is declared once, in the taxonomy: a mismatched form list or an undeclared axis is refused, and a fourth axis renders with no script edit"

# 10c. explain proposes the basis from what the issue cites — run, not grepped.
for case_ in '31 behavior a live wrong output with a repro' '32 rulebook a rule of the rulebook' '33 ? no normative text' '34 request a DESIGN amendment' '36 request a feature request'; do
  read -r num want why <<<"$case_"
  capture explain "opencharly/repo1#$num"
  [[ $RC -eq 0 ]] || fail "explain must succeed for #$num: $OUT"
  grep -qxF "basis:    $want" <<<"$OUT" || fail "an issue with $why must propose basis $want: $OUT"
done
echo "ok   explain proposes behavior for a repro, request for an amendment, rulebook for a rule, and no value when nothing decides"
# 10e. explain proposes the repo type for an issue whose deliverable is a new repository.
capture explain opencharly/repo1#36
grep -qxF 'type:     repo' <<<"$OUT" || fail "an issue asking to create a new repository must propose type repo: $OUT"
grep -q 'paths:    *$' <<<"$OUT" || fail "a form heading must not be read as a path the issue names: $OUT"
echo "ok   explain proposes type repo for a new repository, and reads no path from a form heading"
# 10d. explain exits 0 when its answer is printed, whatever the last path maps to.
capture explain opencharly/repo1#35
[[ $RC -eq 0 ]] || fail "explain must exit 0 when the last path it names maps to no category (rc=$RC): $OUT"
grep -q 'zz-unmapped/notes.txt' <<<"$OUT" || fail "the fixture must reach the path loop with an unmapped last path: $OUT"
echo "ok   explain exits 0 when the last path it names maps to no category"

# 11. verify-close reds when the PR paths do not match the issue category.
capture verify-close opencharly/repo1#99 opencharly/repo1#10
[[ $RC -ne 0 ]] || fail "a category mismatch must exit non-zero"
grep -q 'MISMATCH' <<<"$OUT" || fail "a category mismatch must be named: $OUT"
echo "ok   verify-close reds on a category mismatch"
# 11b. a new-repository issue is closed by a feat or chore PR, never a fix (the mock PR is "fix: x").
capture verify-close opencharly/repo1#99 opencharly/repo1#37
grep -q "PR subject type 'fix' does not match issue type 'type:repo'" <<<"$OUT" || fail "a type:repo issue closed by a fix PR must be a mismatch: $OUT"
echo "ok   verify-close holds a type:repo issue to a feat or chore PR"

# 12. explain resolves a DESIGN amendment to runtime + decision + request.
capture explain opencharly/repo1#10
[[ $RC -eq 0 ]] || fail "explain must succeed: $OUT"
grep -q 'category: runtime' <<<"$OUT" || fail "DESIGN.md must map to runtime"
grep -q 'type:     decision' <<<"$OUT" || fail "a DESIGN amendment must be decision, not docs"
grep -q 'basis:    request' <<<"$OUT" || fail "a DESIGN amendment has nothing violated, so its basis is request"
echo "ok   explain resolves a DESIGN amendment to runtime + decision + request"

# 13. genericity: the same issue body in an arbitrary repo gets the same answer.
capture explain opencharly/totally-new-repo#10
[[ $RC -eq 0 ]] || fail "explain must succeed for an arbitrary repo: $OUT"
grep -q 'category: runtime' <<<"$OUT" || fail "the repo name must not change the category"
grep -q 'type:     decision' <<<"$OUT" || fail "the repo name must not change the type"
echo "ok   genericity: the same body in an arbitrary repo gets the same category"

# 13a. the labels of the axis design are the areas that have a requirement row in DESIGN.md.
jq -r '.labels[] | select(.axis == "design") | "| \(.test)-1 | a requirement |"' \
  "$STATE/repo/labels/taxonomy.json" > "$STATE/DESIGN.md"
printf '%s\n' '| D-VAL-2 | a second requirement |' 'A sentence names D-PROSE-1.' '| D-HEAD | a table of areas |' >> "$STATE/DESIGN.md"
capture validate --design "$STATE/DESIGN.md"
[[ $RC -eq 0 ]] || fail "a DESIGN with exactly the labelled areas must pass: $OUT"
sed '/^| D-VAL-/d; /^| D-REC-1 /d' "$STATE/DESIGN.md" > "$STATE/DESIGN.less"
capture validate --design "$STATE/DESIGN.less"
[[ $RC -eq 1 ]] && grep -qxF 'labels: FAIL — label of an area DESIGN does not have: design:d-rec design:d-val' <<<"$OUT" \
  || fail "a label without its area must be refused by name (rc=$RC): $OUT"
{ cat "$STATE/DESIGN.md"; echo '| D-NEW-12 | a requirement |'; } > "$STATE/DESIGN.more"
capture validate --design "$STATE/DESIGN.more"
[[ $RC -eq 1 ]] && grep -qxF 'labels: FAIL — area of DESIGN without its label: design:d-new' <<<"$OUT" \
  || fail "an area without its label must be refused by name (rc=$RC): $OUT"
echo 'no requirement here' > "$STATE/DESIGN.none"
capture validate --design "$STATE/DESIGN.none"
[[ $RC -eq 1 ]] && grep -q 'FAIL — no requirement row in ' <<<"$OUT" || fail "a file without a requirement must be refused (rc=$RC): $OUT"
capture validate --design
[[ $RC -eq 1 ]] && grep -q 'validate: --design needs the path of DESIGN.md' <<<"$OUT" || fail "--design without a path must be refused, never skipped (rc=$RC): $OUT"
capture validate --desing x
[[ $RC -eq 1 ]] && grep -q "FAIL — validate: unknown flag '--desing'" <<<"$OUT" || fail "an unknown flag must be refused (rc=$RC): $OUT"
python3 - "$root/.github/workflows/label-audit.yml" <<'PY' || fail "label-audit.yml must fetch DESIGN.md and compare the design labels with it on every run but an issue's"
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["audit"]["steps"]
found = [s for s in steps if s.get("run") == "bash scripts/labels.sh validate --design design-src/DESIGN.md"]
fetched = [s for s in steps[:steps.index(found[0])] if "checkout -q HEAD -- scripts/gh DESIGN.md" in s.get("run", "")] if found else []
sys.exit(not (len(found) == len(fetched) == 1 and "test -s design-src/DESIGN.md" in fetched[0]["run"]
              and found[0].get("if") == "${{ !cancelled() && github.event_name != 'issues' }}"))
PY
echo "ok   the design labels are compared with the areas of DESIGN.md, both ways, by the daily audit"

# 13b. a shared test is stated once, named by a label that exists, and never written out per label.
cp "$STATE/repo/labels/taxonomy.json" "$STATE/taxonomy.before-tests"
capture validate
[[ $RC -eq 0 ]] || fail "the shipped taxonomy must pass: $OUT"
while IFS='|' read -r edit want; do
  jq "${edit//@/|}" "$STATE/taxonomy.before-tests" > "$STATE/repo/labels/taxonomy.json"
  capture validate
  [[ $RC -eq 1 ]] || fail "validate must refuse '$want' (rc=$RC): $OUT"
  grep -qF "FAIL — $want" <<<"$OUT" || fail "the refusal must say '$want': $OUT"
done <<'EDITS'
(.labels[] @ select(.name == "type:fix")).test = " "|no test text: type:fix
(.labels[] @ select(.name == "type:fix")) @= del(.test)|no test text: type:fix
(.labels[] @ select(.name == "type:fix")).test = 1|no test text: type:fix
.shared_tests.rule = " "|no test text: shared_tests.rule
.shared_tests.rule = {"a": 1}|no test text: shared_tests.rule
(.labels[] @ select(.name == "hive:arch")).shared_test = "gone"|label without a shared test of its axis: hive:arch names gone
(.labels[] @ select(.name == "requires:kvm")).shared_test = "gone"|label without a shared test of its axis: requires:kvm names gone
del(.shared_tests.rule)|label without a shared test of its axis: rule:c0 names rule
(.labels[] @ select(.name == "hive:fedora")) @= del(.shared_test)|label without a shared test of its axis: hive:fedora names none
(.labels[] @ select(.name == "hive:ai")) @= (.sharedtest = .shared_test @ del(.shared_test))|label without a shared test of its axis: hive:ai names none
(.labels[] @ select(.name == "rule:c3")).shared_test = "design"|label without a shared test of its axis: rule:c3 names design
(.labels[] @ select(.name == "design:d-val")) @= del(.shared_test)|label without a shared test of its axis: design:d-val names none
.shared_tests.spare = "x"|shared test no label uses: spare
(.labels[] @ select(.name == "rule:c0")).test = "C1"|a label's test is its id exactly where its shared test says <ID>: rule:c0: C1
(.labels[] @ select(.name == "requires:distro-arch")).test = "rhel"|a label's test is its id exactly where its shared test says <ID>: requires:distro-arch: rhel
(.labels[] @ select(.name == "requires:distro-arch")) @= del(.shared_test)|a label's test is its id exactly where its shared test says <ID>: requires:distro-arch: arch
.shared_tests.design as $t @ (.labels[] @ select(.name == "design:d-val")).test = $t|a label's test is its id exactly where its shared test says <ID>: design:d-val: Set for the requirement area
(.labels[] @ select(.name == "hive:fedora")).shared_test = "area"|a hive's test holds more or other than its own facts: hive:fedora
(.labels[] @ select(.name == "hive:ai")).shared_test = "target"|a hive's test holds more or other than its own facts: hive:ai
(.labels[] @ select(.name == "hive:arch")).test @= sub("arch"; "fedora")|a hive's test holds more or other than its own facts: hive:arch
(.labels[] @ select(.name == "hive:arch")).test += " Set it when the remedy changes arch."|a hive's test holds more or other than its own facts: hive:arch
(.labels[] @ select(.name @ test("^type:(fix@feat@docs)$"))) @= (.test = "For \(.name @ split(":")[1]).")|one test written out per label (state it once in shared_tests): type:fix, type:feat, type:docs
(.labels[] @ select(.name @ test("^origin:(regression@block@person)$"))) @= (.test = "For \(.name @ split(":")[1]).")|one test written out per label (state it once in shared_tests): origin:regression, origin:block, origin:person
(.labels[] @ select(.name == "category:runtime")) @= del(.shared_test)|label without a shared test of its axis: category:runtime names none
(.labels[] @ select(.name == "type:fix")) @= del(.shared_test)|label without a shared test of its axis: type:fix names none
(.labels[] @ select(.name == "basis:debt")) @= del(.shared_test)|label without a shared test of its axis: basis:debt names none
(.labels[] @ select(.name @ test("^requires:gpu-"))) @= (.test = "A host with \(.name @ split("-")[-1]).")|one test written out per label (state it once in shared_tests): requires:gpu-nvidia, requires:gpu-amd, requires:gpu-intel
(.labels[] @ select(.name == "hive:ai")).test += " Set it when the subject is a GPU."|a hive's test holds more or other than its own facts: hive:ai
.shared_tests.area as $t @ (.labels[] @ select(.name == "hive:charly")).test += " " + $t|a hive's test holds more or other than its own facts: hive:charly
(.labels[] @ select(.name == "hive:ai")).test @= "Exactly one. " + .|a hive's test holds more or other than its own facts: hive:ai
(.labels[] @ select(.name == "hive:charly")).test @= sub("^Repositories"; "Things")|a hive's test holds more or other than its own facts: hive:charly
(.labels[] @ select(.name == "hive:charly")).test @= sub("Way-of-working"; "Some")|a hive's test holds more or other than its own facts: hive:charly
(.labels[] @ select(.name == "hive:arch")).test @= "Set it when: " + .|a hive's test holds more or other than its own facts: hive:arch
(.labels[] @ select(.name == "hive:arch")).test @= sub("#Distros"; "#Distros; set it when arch breaks")|a hive's test holds more or other than its own facts: hive:arch
(.labels[] @ select(.name == "hive:arch")).test @= sub("The distro"; "The issue is about the distro")|a hive's test holds more or other than its own facts: hive:arch
(.labels[] @ select(.name == "hive:arch")).test += "\n"|a hive's test holds more or other than its own facts: hive:arch
(.labels[] @ select(.name == "hive:ai")).test += "\n"|a hive's test holds more or other than its own facts: hive:ai
(.labels[] @ select(.name == "hive:ai")).test += "\nSet it when the subject is a GPU."|a hive's test holds more or other than its own facts: hive:ai
(.labels[] @ select(.name == "requires:kvm")).shared_test = "area"|a hive's test holds more or other than its own facts: requires:kvm
(.labels[] @ select(.name == "requires:kvm")).shared_test = false|label without a shared test of its axis: requires:kvm names none
(.labels[] @ select(.name == "requires:kvm")).shared_test = ""|label without a shared test of its axis: requires:kvm names 
(.axes[] @ select(.name == "hive")).shared_tests += ["gone"]|shared test no label uses: gone
(.labels[] @ select(.name == "rule:c0")).test = "c0"|a label's test is its id exactly where its shared test says <ID>: rule:c0: c0
(.labels[] @ select(.name == "requires:distro-arch")).test = "ARCH"|a label's test is its id exactly where its shared test says <ID>: requires:distro-arch: ARCH
EDITS
jq '(.labels[] | select(.name | test("^type:(fix|feat)$"))) |= (.test = "For \(.name | split(":")[1]).")' \
  "$STATE/taxonomy.before-tests" > "$STATE/repo/labels/taxonomy.json"
capture validate
[[ $RC -eq 0 ]] || fail "two labels may carry one text: $OUT"
cp "$STATE/taxonomy.before-tests" "$STATE/repo/labels/taxonomy.json"
echo "ok   validate refuses a missing test, a label without the shared test of its axis or with more than its own facts, an unused shared test, and a test written out per label"

# 14a. a bare value on two axes is refused.
cp "$STATE/repo/labels/taxonomy.json" "$STATE/taxonomy.before-collision"
jq '.labels += [{"name":"basis:decision","axis":"basis","color":"000000","description":"collision","test":"x"}]
    | .issue_form.basis_values += ["basis:decision"]' "$STATE/taxonomy.before-collision" > "$STATE/repo/labels/taxonomy.json"
capture audit --repo repo1
[[ $RC -ne 0 ]] || fail "a cross-axis value collision must be refused"
grep -q 'cross-axis value collision: decision' <<<"$OUT" || fail "the collision must be named: $OUT"
cp "$STATE/taxonomy.before-collision" "$STATE/repo/labels/taxonomy.json"
echo "ok   a bare value on two axes is refused"

# 14a2. a pair of axes that declares shares_values_with may share a bare word; dropping the
# declaration makes the same word a refused collision again.
grep -qx 1 < <(jq '[.axes[] | select(.shares_values_with)] | length' "$STATE/repo/labels/taxonomy.json") \
  || fail "the taxonomy must declare exactly one sharing axis"
capture validate
[[ $RC -eq 0 ]] || fail "a declared shared word (hive:podman beside requires:podman) must pass validate: $OUT"
jq 'del(.axes[].shares_values_with)' "$STATE/taxonomy.before-collision" > "$STATE/repo/labels/taxonomy.json"
capture validate
[[ $RC -ne 0 ]] || fail "an undeclared shared word must be refused"
grep -q 'cross-axis value collision: [a-z]* (axes: hive, requires)' <<<"$OUT" || fail "the undeclared collision must be named: $OUT"
cp "$STATE/taxonomy.before-collision" "$STATE/repo/labels/taxonomy.json"
echo "ok   a declared sharing passes; the same word undeclared is refused"

# 14b. migrate renames in place when the old label is the only one.
printf 'category:runtime\tD93F0B\tt\ntype:design\t5319E7\tt\nbug\td73a4a\tdefault\n' > "$STATE/labels_repo1"
: > "$STATE/calls"
capture migrate --from type:design --to type:decision --repo repo1
[[ $RC -eq 0 ]] || fail "migrate rename must succeed: $OUT"
grep -q 'label edit type:design -R opencharly/repo1 --name type:decision' "$STATE/calls" || fail "migrate must rename in place"
! grep -q 'api -X POST' "$STATE/calls" || fail "an in-place rename must not touch issues"
! grep -q 'label delete' "$STATE/calls" || fail "an in-place rename must not delete"
echo "ok   migrate renames a label in place, preserving associations"

# 14c. when both names exist, migrate moves every carrier (issue and PR) then deletes the old.
printf 'category:runtime\tD93F0B\tt\ntype:design\t5319E7\tt\ntype:decision\t5319E7\tt\n' > "$STATE/labels_repo1"
printf '10\tissue\n11\tpr\n' > "$STATE/carriers"
: > "$STATE/calls"
capture migrate --all --repo repo1
[[ $RC -eq 0 ]] || fail "migrate backfill must succeed: $OUT"
grep -q 'api -X POST repos/opencharly/repo1/issues/10/labels -f labels\[\]=type:decision' "$STATE/calls" || fail "the issue carrier must receive the new label: $STATE/calls"
grep -q 'api -X DELETE repos/opencharly/repo1/issues/10/labels/type%3Adesign' "$STATE/calls" || fail "the issue carrier must lose the old label: $STATE/calls"
grep -q 'api -X POST repos/opencharly/repo1/issues/11/labels -f labels\[\]=type:decision' "$STATE/calls" || fail "the PR carrier must receive the new label: $STATE/calls"
grep -q 'label delete type:design -R opencharly/repo1 --yes' "$STATE/calls" || fail "the old label must be deleted after the backfill"
echo "ok   migrate backfills issues and PRs before deleting the old label"

# 14d. migrate --dry-run plans and writes nothing.
: > "$STATE/calls"
capture migrate --all --repo repo1 --dry-run
[[ $RC -eq 0 ]] || fail "migrate --dry-run must succeed: $OUT"
grep -q 'PLAN BACKFILL repo1 #10 issue type:design -> type:decision' <<<"$OUT" || fail "the issue backfill must be planned: $OUT"
grep -q 'PLAN BACKFILL repo1 #11 pr type:design -> type:decision' <<<"$OUT" || fail "the PR backfill must be planned: $OUT"
grep -q 'PLAN DELETE repo1 type:design' <<<"$OUT" || fail "the delete must be planned: $OUT"
[[ ! -s "$STATE/calls" ]] || fail "migrate --dry-run must not write"
echo "ok   migrate --dry-run plans the backfill and deletes nothing"

# 14e. migrate is idempotent: an absent old label is reported, not an error.
printf 'category:runtime\tD93F0B\tt\ntype:decision\t5319E7\tt\n' > "$STATE/labels_repo1"
capture migrate --all --repo repo1
[[ $RC -eq 0 ]] || fail "a second migrate must be a no-op: $OUT"
grep -q 'type:design absent' <<<"$OUT" || fail "the absent label must be named: $OUT"
echo "ok   migrate is idempotent"

# 14f. migrate stops on a quota refusal and prints the retry set.
printf 'category:runtime\tD93F0B\tt\ntype:design\t5319E7\tt\ntype:decision\t5319E7\tt\n' > "$STATE/labels_repo1"
: > "$STATE/quota_migrate"
capture migrate --all --repo repo1
[[ $RC -ne 0 ]] || fail "migrate must exit non-zero on a quota refusal"
grep -q 'API RATE LIMITED' <<<"$OUT" || fail "migrate must name the quota class: $OUT"
grep -q 'NOT EVALUATED' <<<"$OUT" || fail "migrate must print the unevaluated set: $OUT"
rm -f "$STATE/quota_migrate"
echo "ok   migrate stops on a quota refusal and prints the retry set"

# 14g. a retired axis value is unknown, and --apply never adds a second value on that axis.
: > "$STATE/retired_axis"
capture audit --repo repo1 --strict
[[ $RC -ne 0 ]] || fail "a retired axis value must be a finding"
grep -q 'FINDING opencharly/repo1#14 missing=1' <<<"$OUT" || fail "the retired type must leave the type axis missing: $OUT"
grep -q 'unknown=type:design' <<<"$OUT" || fail "a retired axis value must be unknown: $OUT"
: > "$STATE/calls"
capture audit --repo repo1 --apply
! grep -q 'api -X POST repos/opencharly/repo1/issues/14/labels' "$STATE/calls" || fail "audit --apply must not add a second type beside a retired type"
rm -f "$STATE/retired_axis"
echo "ok   a retired axis value is unknown and blocks a second value on its axis"

# 14h. design debt proposes basis debt, not a DESIGN basis.
capture explain opencharly/repo1#38
grep -qxF 'basis:    debt' <<<"$OUT" || fail "design debt must propose basis debt: $OUT"
echo "ok   design debt proposes basis debt"

# 14i. apply --replace-axis removes the old value on that axis.
cat > "$STATE/reclass.tsv" <<'TSV'
repo	issue	category	type	basis	confidence	evidence	title
repo1	10	category:runtime	type:fix	basis:debt	high	x	y
TSV
: > "$STATE/calls"
capture apply --from "$STATE/reclass.tsv" --replace-axis basis
[[ $RC -eq 0 ]] || fail "apply --replace-axis must succeed: $OUT"
grep -q 'api -X POST repos/opencharly/repo1/issues/10/labels -f labels\[\]=category:runtime -f labels\[\]=type:fix -f labels\[\]=basis:debt' "$STATE/calls" || fail "the reviewed labels must be added through the REST label endpoint: $STATE/calls"
grep -q 'api -X DELETE repos/opencharly/repo1/issues/10/labels/basis%3Abehavior' "$STATE/calls" || fail "the old basis must be removed through the REST label endpoint: $STATE/calls"
echo "ok   apply --replace-axis leaves exactly one value on the axis"

# 14i2. a multi-valued axis is never the target of --replace-axis.
cat > "$STATE/reclass-req.tsv" <<'TSV'
repo	issue	category	type	basis	confidence	evidence	title
repo1	10	category:runtime	type:fix	basis:behavior	high	x	y
TSV
capture apply --from "$STATE/reclass-req.tsv" --replace-axis requires
[[ $RC -ne 0 ]] || fail "apply --replace-axis on a multi axis must be refused"
grep -q 'multi-valued' <<<"$OUT" || fail "the refusal must name the multi-valued axis: $OUT"
echo "ok   apply --replace-axis refuses a multi-valued axis"

# 14j. LABELS_REPOS scopes a retry to the named repos.
LABELS_REPOS=repo1 capture sync --dry-run
[[ $RC -eq 0 ]] || fail "a LABELS_REPOS scope must succeed: $OUT"
! grep -q 'repo2' <<<"$OUT" || fail "LABELS_REPOS must exclude an unlisted repo: $OUT"
echo "ok   LABELS_REPOS scopes the run to the named repos"

# 15. audit --apply turns a form-filed body into an `ISSUE` message in HOP's issue template
# once its label answers are labels, written by the umbrella's `cli.ts build` from the filer's
# slug: every axis's answer leaves, HOP's four headings become `## `, an empty section and an
# untouched prefill line leave, headings inside a ``` fence survive, and HOP's notice is
# appended once; a second run with the labels present does not PATCH again; a read-only audit
# and an invalid answer never rewrite.
cat > "$STATE/form_body_19" <<'BODY'
### Problem statement

expected A, actual B

- Observed behaviour: exit 1
- Expected behaviour:
- Steps to reproduce:
- Inputs, versions and environment:
- Impact:

### Root cause analysis

_No response_

### Spike

```
$ charly box build x
### Spike
### Category
category:LEAK
```

### Remedies

_No response_

### Category

category:runtime

### Type

type:fix

### Basis

basis:behavior

### Requires

requires:kvm

### Hive

hive:charly

### Rule

_No response_

### Design

_No response_

### Origin

origin:session
BODY
cp "$STATE/form_body_19" "$STATE/form_body_orig"
echo '[]' > "$STATE/form_labels_19"
rm -f "$STATE/patched" "$STATE/patched_body"
: > "$STATE/calls"
capture audit --issue opencharly/repo1#19 --apply
[[ $RC -eq 0 ]] || fail "audit --apply on a form issue must succeed (rc=$RC): $OUT"
grep -q 'api -X POST repos/opencharly/repo1/issues/19/labels -f labels\[\]=category:runtime' "$STATE/calls" || fail "the form's category must be applied: $STATE/calls"
grep -q 'api -X POST repos/opencharly/repo1/issues/19/labels -f labels\[\]=type:fix' "$STATE/calls" || fail "the form's type must be applied: $STATE/calls"
grep -q 'api -X POST repos/opencharly/repo1/issues/19/labels -f labels\[\]=basis:behavior' "$STATE/calls" || fail "the form's basis must be applied: $STATE/calls"
grep -q 'labels\[\]=hive:charly' "$STATE/calls" || fail "the form's hive must be applied: $STATE/calls"
grep -q 'labels\[\]=origin:session' "$STATE/calls" || fail "the form's origin must be applied: $STATE/calls"
[[ -f "$STATE/patched" ]] || fail "a form-filed body must be rewritten into HOP's template"
[[ "$(head -n 3 "$STATE/patched_body" | tr '\n' '|')" == "## ISSUE||From: some-filer|" ]] || fail "the body must open as an ISSUE message from the filer's slug: $(head -n 3 "$STATE/patched_body")"
node "$HOP_CLI" parse --as description --file "$STATE/patched_body" >/dev/null || fail "the rewritten body must parse as an ISSUE message"
grep -qx '## Problem statement' "$STATE/patched_body" || fail "the problem statement heading must become HOP's: $(cat "$STATE/patched_body")"
grep -qx '## Spike' "$STATE/patched_body" || fail "a filled spike section must become HOP's ## Spike"
! grep -qE '^## (Root cause analysis|Remedies)$' "$STATE/patched_body" || fail "a section left as _No response_ must leave the body"
! grep -qx '_No response_' "$STATE/patched_body" || fail "no empty form answer may remain"
grep -qx -- '- Observed behaviour: exit 1' "$STATE/patched_body" || fail "an answered prompt must survive"
! grep -qx -- '- Expected behaviour:' "$STATE/patched_body" || fail "an untouched prefill line must leave the body"
grep -qx 'category:LEAK' "$STATE/patched_body" || fail "a fenced ### Category block is evidence and must survive"
[[ "$(grep -c '^### Category$' "$STATE/patched_body")" -eq 1 ]] || fail "only the fenced ### Category may remain"
[[ "$(grep -c '^### Spike$' "$STATE/patched_body")" -eq 1 ]] || fail "a fenced ### Spike is content and must stay a ### line"
for h in Type Basis Requires Hive Rule Design Origin; do
  ! grep -qx "### $h" "$STATE/patched_body" || fail "the $h answer must leave the body"
done
! grep -qxE 'category:runtime|hive:charly|origin:session' "$STATE/patched_body" || fail "an applied answer must leave the body"
[[ "$(grep -cxF 'All comments on this issue should use [HOP](https://github.com/opencharly/opencharly/blob/main/HOP.md).' "$STATE/patched_body")" -eq 1 ]] || fail "HOP's notice must be appended once"
[[ "$(tail -n 3 "$STATE/patched_body" | head -n 1)" == "---" ]] || fail "the notice must follow a --- rule: $(tail -n 3 "$STATE/patched_body")"
echo "ok   audit --apply rewrites a form-filed body into an ISSUE message in HOP's template; fenced headings survive and the notice is appended once"

cp "$STATE/patched_body" "$STATE/form_body_19"
printf '%s\n' '["category:runtime","type:fix","basis:behavior","requires:kvm"]' > "$STATE/form_labels_19"
rm -f "$STATE/patched" "$STATE/patched_body"
capture audit --issue opencharly/repo1#19 --apply
[[ $RC -eq 0 ]] || fail "the second audit must succeed (rc=$RC): $OUT"
[[ ! -f "$STATE/patched" ]] || fail "a fully labelled, stripped issue must not be PATCHed again"
echo "ok   a second audit applies nothing and does not PATCH the body"

cp "$STATE/form_body_orig" "$STATE/form_body_19"
echo '[]' > "$STATE/form_labels_19"
rm -f "$STATE/patched" "$STATE/patched_body"
capture audit --issue opencharly/repo1#19
[[ ! -f "$STATE/patched" ]] || fail "a read-only audit must never PATCH the body"
echo "ok   audit without --apply never rewrites the body"

cp "$STATE/form_body_orig" "$STATE/form_body_19"
sed -i 's/^basis:behavior$/basis:design/' "$STATE/form_body_19"
printf '%s\n' '["category:runtime","type:fix"]' > "$STATE/form_labels_19"
rm -f "$STATE/patched" "$STATE/patched_body"
capture audit --issue opencharly/repo1#19 --apply
[[ ! -f "$STATE/patched" ]] || fail "an invalid axis answer must leave the body intact"
echo "ok   an invalid axis answer never rewrites the body"
rm -f "$STATE/form_body_19" "$STATE/form_body_orig" "$STATE/form_labels_19" "$STATE/patched" "$STATE/patched_body"

echo "PASS: the label taxonomy tool syncs (ending at a refused token), cuts the repos into shards, audits (forbidden prefixes + the retired gate), classifies and applies (including --replace-axis), migrates a label in place and by backfill, samples, retires, renders, verifies close, handles the quota/permission classes in every verb, rewrites a form-filed body into HOP's issue template, refuses a cross-axis collision, and classifies by the issue text alone (never the repo name)"
