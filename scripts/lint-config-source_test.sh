#!/usr/bin/env bash
# lint-config-source_test.sh — a pull request is linted by its base branch's configuration.
#
# WHAT IT PINS, on the shipped text of `Put the base branch's lint configuration in force`:
#   - a configuration the pull request changes, deletes, shadows under another name or in a deeper
#     directory, or replaces by a link is not in force; the base's is;
#   - one it adds counts where the base has none in its directory, above it or below it;
#   - a directory it turned into a link is never written through.
# The controls break a copy: without the removal, and without the look below, a loosening must stay.
#
# usage: bash scripts/lint-config-source_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$ROOT/.github/workflows/pr-validator.yml"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
# shellcheck source=scripts/lib-org.sh
source "$ROOT/scripts/lib-org.sh"
extract_step_run "$WF" "^ *- name: Put the base branch's lint configuration in force\$" "$STATE/step.sh"
[ -s "$STATE/step.sh" ] || { echo "  FAIL  no such step in the workflow" >&2; exit 1; }

fails=0
# put <tree> <path>=<text> … — a fixture tree; the text `->x` makes a link to x.
put() {
  local tree="$1" kv p v; shift
  mkdir -p "$STATE/w/$tree"
  for kv in "$@"; do
    p="$STATE/w/$tree/${kv%%=*}" v="${kv#*=}"
    mkdir -p "$(dirname "$p")"
    if [ "${v#->}" != "$v" ]; then ln -s "${v#->}" "$p"; else printf '%s\n' "$v" >"$p"; fi
  done
}
# want <name> <path>=<text> … — the configurations in force afterwards, exactly these.
SCRIPT="$STATE/step.sh"
holds() {
  (cd "$STATE/w" && GITHUB_REPOSITORY=o/r BASE_REF=main bash -eo pipefail "$SCRIPT") >"$STATE/log" 2>&1 || return 1
  local got
  got="$(cd "$STATE/w/pr-head" && find . -name '.golangci.*' -printf '%P\n' | sort | while IFS= read -r p; do printf '%s=%s\n' "$p" "$(cat "$p")"; done)"
  [ "$got" = "$(printf '%s\n' "$@" | sort)" ] || { printf 'got: %s\n' "$got" >>"$STATE/log"; return 1; }
}
want() {
  local name="$1"; shift
  if holds "$@"; then echo "  PASS  $name"; else echo "  FAIL  $name: $(tr '\n' ' ' <"$STATE/log")" >&2; fails=$((fails + 1)); fi
}
fresh() { rm -rf "$STATE/w"; mkdir -p "$STATE/w/lint-base" "$STATE/w/pr-head"; }

fresh; put lint-base .golangci.yml=strict; put pr-head .golangci.yml=strict go.mod=m
want "an unchanged configuration stays" .golangci.yml=strict
[ "$(grep -c notice "$STATE/log")" = 0 ] || { echo "  FAIL  a notice for an unchanged configuration" >&2; fails=$((fails + 1)); }

loosen() { fresh; put lint-base .golangci.yml=strict; put pr-head .golangci.yml=loose go.mod=m; }
loosen; want "a loosened configuration is not in force" .golangci.yml=strict
grep -q '^::notice::.golangci.yml of this pull request is not in force' "$STATE/log" || { echo "  FAIL  the loosening is not named" >&2; fails=$((fails + 1)); }

fresh; put lint-base .golangci.yml=strict; put pr-head go.mod=m
want "a deleted configuration is in force" .golangci.yml=strict

fresh; put lint-base .golangci.yaml=strict; put pr-head .golangci.yaml=strict .golangci.yml=loose go.mod=m
want "a second name beside the base's does not shadow it" .golangci.yaml=strict

deeper() { fresh; put lint-base .golangci.yml=strict; put pr-head .golangci.yml=strict sub/go.mod=m sub/.golangci.toml=loose; }
deeper; want "a new one below the base's is not in force" .golangci.yml=strict

fresh; put lint-base .golangci.yml=strict; put pr-head loose.yml=loose ".golangci.yml=->loose.yml"
want "a link in its place is replaced" .golangci.yml=strict

fresh; put lint-base "a+b|c/.golangci.yml=strict"; put pr-head "a+b|c/.golangci.yml=loose" "a+b|c/d/.golangci.yml=loose"
want "a directory's name is no pattern" "a+b|c/.golangci.yml=strict"

fresh; put lint-base a/.golangci.yml=strict; put pr-head a/.golangci.yml=strict b/go.mod=m b/.golangci.yml=own
want "a module the base governs nowhere brings its own" a/.golangci.yml=strict b/.golangci.yml=own

above() { fresh; put lint-base a/.golangci.yml=strict; put pr-head a/.golangci.yml=strict a/go.mod=m .golangci.yml=loose; }
above; want "a new one at the root does not replace a module's" a/.golangci.yml=strict

fresh; put lint-base ab/.golangci.yml=strict; put pr-head ab/.golangci.yml=strict a/go.mod=m a/.golangci.yml=own
want "a directory whose name begins like another's is not that one" ab/.golangci.yml=strict a/.golangci.yml=own

fresh; put pr-head .golangci.yml=first go.mod=m
want "a repository's first configuration counts" .golangci.yml=first

fresh; put lint-base old/.golangci.yml=strict; put pr-head new/go.mod=m
want "a directory the pull request deleted is not brought back"
[ ! -e "$STATE/w/pr-head/old" ] || { echo "  FAIL  old/ was created" >&2; fails=$((fails + 1)); }

fresh; mkdir "$STATE/w/outside"; put lint-base sub/.golangci.yml=strict; put pr-head "sub=->../outside"
want "a linked directory is not written through"
[ -z "$(ls -A "$STATE/w/outside")" ] || { echo "  FAIL  a file was written outside the tree" >&2; fails=$((fails + 1)); }

grep -v 'rm "pr-head$c"' "$STATE/step.sh" >"$STATE/broken.sh"
if cmp -s "$STATE/step.sh" "$STATE/broken.sh"; then echo "  FAIL  control: the removal moved" >&2; fails=$((fails + 1)); fi
SCRIPT="$STATE/broken.sh"
deeper
if holds .golangci.yml=strict; then echo "  FAIL  control: without the removal nothing changes" >&2; fails=$((fails + 1))
else echo "  PASS  control: without the removal a deeper configuration stays"; fi

sed 's/ || \[ "${g#"$own"}" != "$g" \]//' "$STATE/step.sh" >"$STATE/broken.sh"
if cmp -s "$STATE/step.sh" "$STATE/broken.sh"; then echo "  FAIL  control: the look below moved" >&2; fails=$((fails + 1)); fi
above
if holds a/.golangci.yml=strict; then echo "  FAIL  control: without the look below nothing changes" >&2; fails=$((fails + 1))
else echo "  PASS  control: without the look below a new one at the root stays"; fi

if [ "$fails" -ne 0 ]; then echo "lint-config-source_test: FAILED ($fails finding(s))" >&2; exit 1; fi
echo "lint-config-source_test: OK"
