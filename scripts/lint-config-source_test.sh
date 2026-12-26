#!/usr/bin/env bash
# lint-config-source_test.sh — which configuration the declared lint of the gate judges by.
#
# WHAT IT PINS.
#   - `ci/lint_plan.py`: the base's configurations always count, whatever the pull request does to
#     its own. The pull request's own counts beside them where it differs, and alone where the base
#     has none.
#   - Every run by the base's comes before the first by the pull request's own.
#   - The lint step: both must pass. A base configuration that does not load gives way only to one
#     of the pull request that its module passes. The linter repairs nothing and writes no file that a
#     configuration names, in any format it lists.
#   - The step that plans starts the linter only when there is a run.
#   - The step that names the tree: the event's commit and its first parent, or on a manual dispatch
#     the head and the base branch. The checkouts take exactly these two.
#
# HOW. The plan runs on small trees. The steps' `run:` text is EXTRACTED from the workflow and run
# with stubs of `gh` and the linter: a module fails a configuration that holds the word `strict`.
#
# Usage: bash scripts/lint-config-source_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$ROOT/.github/workflows/pr-validator.yml"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
# shellcheck source=scripts/lib-org.sh
source "$ROOT/scripts/lib-org.sh"
extract_step_run "$WF" '^      - name: "golangci-lint' "$STATE/lint.sh"
extract_step_run "$WF" '^      - name: Name the tree and its base' "$STATE/name.sh"
extract_step_run "$WF" '^      - name: Plan the declared lint' "$STATE/plan.sh"

fails=0
W="$STATE/w"
fresh() { rm -rf "$W"; mkdir -p "$W/tree" "$W/lint-base"; }
# put <tree|lint-base> <path>=<text>...
put() {
  local into="$W/$1" f; shift
  for f in "$@"; do mkdir -p "$(dirname "$into/${f%%=*}")"; printf '%s\n' "${f#*=}" >"$into/${f%%=*}"; done
}
plan() { (cd "$W" && python3 -I "${PLAN:-$ROOT/ci/lint_plan.py}" --tree tree --base lint-base --out plan >/dev/null); }
# want <name> <run>...  Each run is `<own|base> <module> <configuration>`, in the order of the plan.
want() {
  local name="$1" got expected; shift
  plan || { echo "  FAIL  $name: the plan failed" >&2; fails=$((fails + 1)); return 0; }
  expected="$(printf '%s\n' "$@")"
  got="$(tr '\n\0' '?\n' <"$W/plan" | paste -d' ' - - - | sed -e "s# $W/tree # . #" -e "s# $W/tree/# #g" -e "s/base-[a-z0-9_]*[.]/base-_./")"
  if [ "$got" = "$expected" ]; then echo "  PASS  $name"
  else echo "  FAIL  $name: got [$got], want [$expected]" >&2; fails=$((fails + 1)); fi
}

fresh; put lint-base .golangci.yml=strict; put tree .golangci.yml=strict go.mod=m a/go.mod=m
want "an unchanged configuration judges each module once" "base . .golangci.base-_.yml" "base a .golangci.base-_.yml"
changed() { fresh; put lint-base .golangci.yml=strict; put tree .golangci.yml=loose go.mod=m; }
changed; want "a changed configuration counts beside the base's" "base . .golangci.base-_.yml" "own . .golangci.yml"
fresh; put lint-base .golangci.yml=strict; put tree go.mod=m
want "a deleted configuration judges on" "base . .golangci.base-_.yml"
fresh; put lint-base .golangci.yaml=strict; put tree .golangci.yaml=strict .golangci.yml=strict .golangci.json=loose go.mod=m
want "a second name does not shadow the base's" "base . .golangci.base-_.yaml" "own . .golangci.json"
fresh; put lint-base a/.golangci.yml=strict; put tree a/.golangci.yml=strict a/go.mod=m .golangci.yml=loose
want "a new one at the root does not replace a module's" "base a a/.golangci.base-_.yml" "own a .golangci.yml"
fresh; put lint-base a/.golangci.yml=strict c/.golangci.yml=loose; put tree a/.golangci.yml=strict a/b/go.mod=m
want "the nearest one above a module governs it, and no other" "base a/b a/.golangci.base-_.yml"
fresh; put lint-base a/.golangci.yml=strict c/.golangci.yml=loose; put tree a/.golangci.yml=strict a/b/c/go.mod=m
want "however far above it is" "base a/b/c a/.golangci.base-_.yml"
fresh; put lint-base .golangci.yml=strict; put tree .golangci.yml=loose go.mod=m a/go.mod=m
want "the base's judge every module before the first own one runs" "base . .golangci.base-_.yml" "base a .golangci.base-_.yml" "own . .golangci.yml" "own a .golangci.yml"
fresh; put lint-base .golangci.yml=strict; put tree $'\xff/go.mod=m'
want "a name that is no UTF-8 is judged" $'base \xff .golangci.base-_.yml'
for names in "json toml" "toml yaml" "yaml yml"; do # `golangci-lint config path` prints the first of each pair
  fresh; put tree ".golangci.${names% *}=x" ".golangci.${names#* }=x" go.mod=m
  want "of ${names/ / and } the linter takes the first" "own . .golangci.${names% *}"
done
fresh; put lint-base .golangci.yml=strict; put tree .golangci.yml=looser go.mod=m
touch -d @1 "$W/tree/.golangci.yml" "$W/lint-base/.golangci.yml"
want "a change that keeps the size and the time of the file counts" "base . .golangci.base-_.yml" "own . .golangci.yml"
fresh; put lint-base .golangci.yml=strict; put tree .git/refs/go.mod=m go.mod=m
want "git's own directory holds no module" "base . .golangci.base-_.yml"
fresh; put lint-base .golangci.yml=strict; put tree .golangci.yml/x=loose go.mod=m
want "a directory in its place changes nothing" "base . .golangci.base-_.yml"
fresh; put lint-base .golangci.yml=strict; put tree go.mod=m; ln -s nowhere/.golangci.yml "$W/tree/a"
want "a link in the tree changes nothing" "base . .golangci.base-_.yml"
moved() { fresh; put lint-base a/.golangci.yml=strict; put tree go.mod=m; }
moved; want "a module moved out of reach is judged by the base's, from its own directory" "base . .golangci.base-_.yml"
fresh; put lint-base a/.golangci.yml=strict; put tree b/go.mod=m b/.golangci.yml=loose
want "and by the one it brings" "base b b/.golangci.base-_.yml" "own b b/.golangci.yml"
fresh; put lint-base .golangci.yml=strict; put tree vendor/a/go.mod=m
want "a module under vendor is judged" "base vendor/a .golangci.base-_.yml"
fresh; put lint-base .golangci.yml=strict; put tree $'go.mod\nx/go.mod=m' go.mod=m
want "a line break in a name is part of the name" "base . .golangci.base-_.yml" "base go.mod?x .golangci.base-_.yml"
fresh; put lint-base a/.golangci.yml=strict; put tree b/go.mod=m a/README.md=x
want "nor from the old directory when that one is left behind" "base b b/.golangci.base-_.yml"
fresh; put lint-base a/.golangci.yml=strict; put tree b/go.mod=m; ln -s ../../outside "$W/tree/a"; mkdir "$W/../outside"
want "a link in the place of the configuration's directory is not followed" "base b b/.golangci.base-_.yml"
fresh; put lint-base .golangci.yml=strict; put tree .golangci.yml=loose go.mod=m a/x=1
before="$(cd "$W/tree" && find . -type f -exec sha256sum {} + | sort)"; plan
if [ "$before" = "$(cd "$W/tree" && find . -type f ! -name '.golangci.base-*' -exec sha256sum {} + | sort)" ] && [ -z "$(ls -A "$W/../outside")" ]; then
  echo "  PASS  the plan changes no file of the tree and writes nothing outside it"
else echo "  FAIL  the plan changed a file" >&2; fails=$((fails + 1)); fi
fresh; put tree .golangci.yml=first go.mod=m
want "a repository's first configuration counts" "own . .golangci.yml"
fresh; put tree go.mod=m
want "a module nobody declares a configuration for is not linted" ""

# --- the step that plans -------------------------------------------------------------------------
# present <name> <what the step tells the ones after it>
present() {
  ln -s "$ROOT" "$W/org-ci"; mkdir "$W/rt"; : >"$W/said"
  if (cd "$W" && RUNNER_TEMP="$W/rt" GITHUB_OUTPUT="$W/said" bash -eo pipefail "$STATE/plan.sh" >/dev/null) && [ "$(cat "$W/said")" = "$2" ]; then echo "  PASS  $1"
  else echo "  FAIL  $1: said [$(cat "$W/said")], want [$2]" >&2; fails=$((fails + 1)); fi
}
fresh; put tree .golangci.yml=first go.mod=m; present "a planned run starts the linter" present=true
fresh; put tree go.mod=m; present "an empty plan starts none" ""

# --- the lint step -----------------------------------------------------------------------------
BIN="$STATE/home/.cache/charly/tools/golangci-lint-0.0.0/golangci-lint"
mkdir -p "$(dirname "$BIN")"
cat >"$BIN" <<'STUB'
#!/usr/bin/env bash
command="$1"
paths=""
while [ $# -gt 0 ]; do
  case "$1" in
    --help) command=help ;;
    --config) config="$2" ;;
    --fix=false) fix=no ;;
    --output.*) paths="$paths $1" ;;
  esac
  shift
done
case "$command" in
  version) echo "version 0.0.0" ;;
  help) printf '      --output.%s.path stdout   Output path\n' text code-climate; echo '      --output.text.colors   Use colors.' ;;
  run)
    has() { grep -q "$1" "$config"; }
    [ "$GOWORK" = off ] || exit 1
    if has writes && [ "$paths" != " --output.text.path=stdout --output.code-climate.path=/dev/null" ]; then : >"$RUNNER_TEMP/written"; fi
    if has cancels; then : >"$RUNNER_TEMP/lint.plan"; fi
    if has mends; then find "$GITHUB_WORKSPACE/tree" -name go.mod -execdir touch mended ';'; fi
    if has broken; then exit 3; fi
    if [ "${PWD##*/}" = empty-module ]; then
      if ! grep -q '^module ' go.mod || ! grep -q '^package ' ./*.go; then exit 3; fi # as the linter does without them
      if has fussy; then exit 3; fi
      if has unsure; then exit 1; fi # and a doubtful one passes here
      exit 0
    fi
    if has fixes && [ "$fix" != no ]; then exit 0; fi
    if has 'unsure\|doubtful'; then exit 3; fi
    if has 'strict\|fixes' && [ ! -e mended ]; then exit 1; fi ;;
esac
STUB
chmod +x "$BIN"
# lints <name> <ok|refused>
lints() {
  local rc=0 got=ok
  plan
  mkdir -p "$W/rt"; cp "$W/plan" "$W/rt/lint.plan"
  (cd "$W" && HOME="$STATE/home" RUNNER_TEMP="$W/rt" GITHUB_STEP_SUMMARY="$W/summary" GITHUB_WORKSPACE="$W" \
    GOLANGCI_LINT_VERSION=v0.0.0 bash -eo pipefail "${LINT:-$STATE/lint.sh}") </dev/null >"$W/log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then got=refused; fi
  if [ "$got" = "$2" ]; then echo "  PASS  $1: $2"
  else echo "  FAIL  $1: $got, want $2" >&2; sed 's/^/        /' "$W/log" >&2; fails=$((fails + 1)); fi
}
# both <base> <own>
both() { fresh; put lint-base .golangci.yml="$1"; put tree .golangci.yml="$2" go.mod=m; }
both loose loose; lints "a clean module" ok
both strict loose; lints "a loosened configuration" refused
both loose strict; lints "a tightened one its code fails" refused
both loose broken; lints "one that does not load" refused
both broken loose; lints "the repair of a base that does not load" ok
both broken strict; lints "a repair its code fails" refused
both broken broken; lints "a base that does not load, not repaired" refused
both strict-fussy loose; lints "a base refused on the empty module alone still judges" refused
both unsure loose; lints "a base refused on the module alone still judges" refused
both doubtful loose; lints "and so does one that passes the empty module" refused
beside() { fresh; put lint-base a/.golangci.yml=loose b/.golangci.yml=broken; put tree go.mod=m; }
beside; lints "a module that one of two bases passed is no repair of the other" refused
fresh; put lint-base .golangci.yml=strict; put tree .golangci.yml=loose go.mod=m a/go.mod=m
lints "a finding in an earlier module" refused
if [ "$(grep -c '^== golangci-lint: ' "$W/summary")" = "$(($(tr -cd '\0' <"$W/plan" | wc -c) / 3))" ]; then echo "  PASS  and the summary holds every run"
else echo "  FAIL  the summary lacks a run:" >&2; cat "$W/summary" >&2; fails=$((fails + 1)); fi
cancelled() { both strict cancels; }
cancelled; lints "a configuration that makes the linter empty the plan" refused
mended() { both strict mends; put tree a/go.mod=m; }
mended; lints "a configuration that makes the linter write to the modules" refused
fixing() { both fixes fixes; }
fixing; lints "a configuration that repairs what it finds" refused
both strict-writes writes; lints "a configuration that names a file for the report" refused
if [ ! -e "$W/rt/written" ]; then echo "  PASS  and nothing is written there"
else echo "  FAIL  the linter wrote the file its configuration names" >&2; fails=$((fails + 1)); fi
half() { fresh; put lint-base .golangci.yml=broken; put tree a/.golangci.yml=loose a/go.mod=m b/.golangci.yml=strict b/go.mod=m; }
half; lints "a repair that one of two modules fails" refused
fresh; put lint-base a/.golangci.yml=broken b/.golangci.yml=broken; put tree a/.golangci.yml=loose a/go.mod=m b/go.mod=m
lints "a base that does not load, repaired for one of two modules" refused

# --- the tree and its base ---------------------------------------------------------------------
mkdir -p "$STATE/bin"
cat >"$STATE/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$2" in
  repos/o/r/commits/merged) json='{"sha":"merged","parents":[{"sha":"base"},{"sha":"head"}]}' ;;
  repos/o/r/pulls/7) json='{"head":{"sha":"head"},"base":{"ref":"main"}}' ;;
  *) exit 1 ;;
esac
jq -r "$4" <<<"$json"
STUB
chmod +x "$STATE/bin/gh"
# names <event> <output line>...
names() {
  local event="$1" out="$STATE/named" expected; shift
  expected="$(printf '%s\n' "$@")"; : >"$out"
  if PATH="$STATE/bin:$PATH" GITHUB_OUTPUT="$out" GITHUB_EVENT_NAME="$event" GITHUB_SHA=merged GITHUB_REPOSITORY=o/r PR_NUMBER=7 \
    bash -eo pipefail "$STATE/name.sh" >/dev/null && [ "$(cat "$out")" = "$expected" ]; then echo "  PASS  the tree of $event"
  else echo "  FAIL  the tree of $event: $(cat "$out")" >&2; fails=$((fails + 1)); fi
}
names pull_request tree=merged base=base
names merge_group tree=merged base=base
names workflow_dispatch tree=head base=main
if PATH="$STATE/bin:$PATH" GITHUB_OUTPUT="$STATE/named" GITHUB_EVENT_NAME=workflow_dispatch GITHUB_SHA=merged GITHUB_REPOSITORY=o/r PR_NUMBER=7/../7 \
  bash -eo pipefail "$STATE/name.sh" >"$STATE/log" 2>&1 || ! grep -q "must be a number" "$STATE/log"; then
  echo "  FAIL  a number that is none is not refused" >&2; fails=$((fails + 1))
else echo "  PASS  a number that is none is refused"; fi

# --- what the job hands to its steps ------------------------------------------------------------
# wires <workflow>: what each step of the lint job takes from another one, or from a repository
wires() {
  python3 -I - "$1" <<'PY'
import sys, yaml
for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["lint"]["steps"]:
    given = {k: step[k] for k in ("id", "if") if k in step}
    given.update((k, step["env"][k]) for k in ("GH_TOKEN", "PR_NUMBER") if k in step.get("env", {}))
    if "checkout" in step.get("uses", ""):
        given.update(step["with"])
    print(" | ".join(f"{k}: {v}" for k, v in given.items()))
PY
}
cat >"$STATE/wires" <<'WANT'
id: judged | GH_TOKEN: ${{ secrets.GITHUB_TOKEN }} | PR_NUMBER: ${{ inputs.pr-number }}
ref: ${{ steps.judged.outputs.tree }} | path: tree | fetch-depth: 1 | persist-credentials: False
ref: ${{ steps.judged.outputs.base }} | path: lint-base | fetch-depth: 1 | persist-credentials: False | sparse-checkout: .golangci.* | sparse-checkout-cone-mode: False
repository: opencharly/.github | ref: main | path: org-ci | sparse-checkout: ci | persist-credentials: False
id: go-modules
if: steps.go-modules.outputs.present == 'true'
id: golint | if: steps.go-modules.outputs.present == 'true'
WANT
if wires "$WF" | diff "$STATE/wires" - >"$STATE/log"; then echo "  PASS  the lint job lints the tree by its base's configurations, planned by main's copy of the plan"
else echo "  FAIL  a step of the lint job takes something else:" >&2; cat "$STATE/log" >&2; fails=$((fails + 1)); fi

# The controls break a copy, and a case above must then change.
# control <name> <file> <sed program> <PLAN|LINT> <case> <what it gives on the broken copy>
control() {
  local broken="$STATE/broken" got=ok
  sed "$3" "$2" >"$broken"
  if cmp -s "$2" "$broken"; then echo "  FAIL  control '$1' changed nothing: its line moved" >&2; fails=$((fails + 1)); return 0; fi
  "$5"
  lints_quiet "$4" "$broken" || got=refused
  if [ "$got" = "$6" ]; then echo "  PASS  control: $1"
  else echo "  FAIL  control: $1: still $got" >&2; fails=$((fails + 1)); fi
}
lints_quiet() {
  local before="$fails" rc=0
  if [ "$1" = PLAN ]; then PLAN="$2" lints quiet ok >/dev/null 2>&1; else LINT="$2" lints quiet ok >/dev/null 2>&1; fi
  if [ "$fails" -ne "$before" ]; then rc=1; fi
  fails="$before"
  return "$rc"
}
loosened() { both strict loose; }
repaired() { both broken loose; }
control "without the base's configuration a loosening passes" "$ROOT/ci/lint_plan.py" 's/for judge in judges:$/for judge in []:/' PLAN loosened ok
control "without every configuration of the base a moved module passes" "$ROOT/ci/lint_plan.py" 's/else list(of_base.values())/else []/' PLAN moved ok
fussy() { both strict-fussy loose; }
control "without the module's own refusal the empty module excuses a loosening" "$STATE/lint.sh" 's/"\$whose" = base \] && \[ "\$rc" -eq 3 \]/"$whose" = base ]/' LINT fussy ok
unsure() { both unsure loose; }
doubtful() { both doubtful loose; }
beside_last() { fresh; put lint-base a/.golangci.yml=broken b/.golangci.yml=loose; put tree go.mod=m; }
half_last() { fresh; put lint-base a/.golangci.yml=broken b/.golangci.yml=broken; put tree a/go.mod=m b/.golangci.yml=loose b/go.mod=m; }
unrepaired() { both broken broken; }
clean() { both loose loose; }
control "without the empty module's own refusal the module's excuses a finding" "$STATE/lint.sh" 's/^\( *\)if \[ "\$rc" -eq 3 \]; then$/\1if true; then/' LINT unsure ok
control "without its module file the empty module excuses every refusal" "$STATE/lint.sh" '/EMPTY\/go.mod"$/d' LINT doubtful ok
control "without a package the empty module excuses every refusal" "$STATE/lint.sh" '/EMPTY\/empty.go"$/d' LINT doubtful ok
control "without its owner a pass of the base excuses another base" "$STATE/lint.sh" 's/if \[ "\$whose" = own \]; then refused/if true; then refused/' LINT beside_last ok
control "without its module a repair excuses every other" "$STATE/lint.sh" 's/refused\["\$module"\]/refused[one]/' LINT half_last ok
control "without the exception a broken base cannot be repaired" "$STATE/lint.sh" 's/then refused\["\$module"\]=""; fi/then :; fi/' LINT repaired refused
control "without the count of the refused a base that does not load judges nothing" "$STATE/lint.sh" 's/if \[ -n "\$module" \]; then fail=1; fi/:/' LINT unrepaired ok
control "with the own runs first the plan can be cancelled" "$ROOT/ci/lint_plan.py" 's/last.append(\(.*\))$/yield \1/' PLAN mended ok
control "with the repair on a configuration mends what it finds" "$STATE/lint.sh" 's/ --fix=false//' LINT fixing ok
control "without GOWORK=off a workspace file decides what is linted" "$STATE/lint.sh" 's/GOWORK=off //' LINT clean refused
control "a linter whose formats cannot be read judges nothing" "$STATE/lint.sh" 's/ run --help / version /' LINT clean refused

[ "$fails" -eq 0 ] || { echo "lint-config-source_test: $fails finding(s)" >&2; exit 1; }
echo "lint-config-source_test: OK"
