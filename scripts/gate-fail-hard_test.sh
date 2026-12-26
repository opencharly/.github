#!/usr/bin/env bash
# The gate's steps fail when what they run fails.
#
# WHAT IS UNDER TEST. Four constructs of pr-validator.yml whose own failure must fail the step:
# the declared-lint step (a linter piped into `tee`), the plan of the lint (a tree it
# cannot read), the rules guard's discard of an untrusted review.txt, and the
# release-cache prune. Each is EXTRACTED from the shipped workflow and run with a failing input,
# under the shell the workflow itself declares.
#
# CONTROLS. Each case is re-run against a copy of the workflow with its guard taken out, and
# must then fail; a case that passes on that copy proves nothing.
#
# usage: scripts/gate-fail-hard_test.sh [--workflow <path>] [--no-controls]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$root/.github/workflows/pr-validator.yml"
controls=true
while [ $# -gt 0 ]; do
  case "$1" in
    --workflow) WF="$2"; shift 2 ;;
    --no-controls) controls=false; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
# The cases take read and write permission away from a directory; root ignores permissions.
[ "$(id -u)" != 0 ] || { echo "FAIL  run as a non-root user: root ignores the permissions these cases remove"; exit 1; }
STATE="$(mktemp -d)"
trap 'chmod -R u+rwx "$STATE"; rm -rf "$STATE"' EXIT

# shellcheck source=scripts/lib-org.sh
. "$root/scripts/lib-org.sh"

# The shell GitHub gives a `run:` step: the workflow's default, else `bash -e`.
defaults="$(awk '/^defaults:/{d=1;next} d&&/^[^ #]/{d=0} d' "$WF")"
if grep -qE '^ +shell: bash$' <<<"$defaults"; then
  SH=(bash --noprofile --norc -eo pipefail)
else
  SH=(bash -e)
fi

bad=0
ok() { echo "  PASS  $*"; }
no() { echo "  FAIL  $*"; bad=$((bad + 1)); }

# 1. A linter that reports a finding fails the lint step.
lint="$STATE/lint"; mkdir -p "$lint/w/tree" "$lint/rt" "$lint/home/.cache/charly/tools/golangci-lint-0.0.0"
cat > "$lint/home/.cache/charly/tools/golangci-lint-0.0.0/golangci-lint" <<'STUB'
#!/bin/sh
[ "$1" = version ] && { echo "version 0.0.0"; exit 0; }
[ "$2" = --help ] && { echo "  --output.text.path stdout"; exit 0; }
echo "x.go:1:1: x is unused (unused)" >&2
echo "1 issues:"
exit 1
STUB
chmod +x "$lint/home/.cache/charly/tools/golangci-lint-0.0.0/golangci-lint"
extract_step_run "$WF" '^      - name: "golangci-lint' "$lint/step.sh"
printf '%s\0' base "$lint/w/tree" /c.yml "" "" > "$lint/rt/lint.plan"
rc=0
( cd "$lint/w" && HOME="$lint/home" RUNNER_TEMP="$lint/rt" GITHUB_STEP_SUMMARY="$lint/summary" \
    GITHUB_WORKSPACE="$lint/w" GOLANGCI_LINT_VERSION=v0.0.0 \
    "${SH[@]}" "$lint/step.sh" ) > "$lint/log" 2>&1 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'the declared-lint gate FAILED' "$lint/log" && grep -q 'x is unused' "$lint/summary"; then ok "a lint finding fails the lint step"
else no "a lint finding fails the lint step — rc=$rc"; fi

# 2. A tree the plan of the lint cannot read fails it; it is not a tree without Go modules.
mods="$STATE/mods"; mkdir -p "$mods/w/tree/sub" "$mods/w/lint-base" "$mods/rt"; printf 'module x\n' > "$mods/w/tree/sub/go.mod"
ln -s "$root" "$mods/w/org-ci"; : > "$mods/w/lint-base/.golangci.yml"; chmod a-rx "$mods/w/tree/sub"
extract_step_run "$WF" '^      - name: Plan the declared lint' "$mods/step.sh"
rc=0
( cd "$mods/w" && GITHUB_OUTPUT="$mods/out" RUNNER_TEMP="$mods/rt" "${SH[@]}" "$mods/step.sh" ) > "$mods/log" 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then ok "an unreadable tree fails the plan of the lint"
else no "an unreadable tree fails the plan of the lint — rc=$rc"; fi

# 3. An untrusted review.txt that cannot be moved away fails the step.
g="$STATE/guard"; mkdir -p "$g/rt"
extract_step_run "$WF" '^      - name: Run the review engine' "$g/review.sh"
awk '/# >>> rules guard/{f=1;next} /# <<< rules guard/{f=0} f' "$g/review.sh" > "$g/guard.sh"
[ -s "$g/guard.sh" ] || { echo "FAIL  could not extract the rules guard block from $WF"; exit 1; }
printf 'no provenance line\n' > "$g/rt/review.log"; printf 'Verdict: PASS\n' > "$g/rt/review.txt";
chmod a-w "$g/rt"
rc=0
( cd "$g" && RUNNER_TEMP="$g/rt" RULES_LOADED="context files=1 reference_bytes=9" \
    "${SH[@]}" -c 'inconclusive_class=; verdict=PASS; discarded=false; . ./guard.sh' ) > "$g/log" 2>&1 || rc=$?
chmod u+w "$g/rt"
if [ "$rc" -ne 0 ]; then ok "an untrusted review.txt that cannot be moved fails the step"
else no "an untrusted review.txt that cannot be moved fails the step — rc=0 and $(cat "$g/rt/review.txt" 2>/dev/null) is left for Parse verdict"; fi

# 4. A cache entry the prune cannot remove fails the step.
p="$STATE/prune"; mkdir -p "$p/cache/old/plugins" "$p/cache/keep"; : > "$p/cache/old/plugins/f"
touch -d '3 days ago' "$p/cache/old"; chmod a-w "$p/cache/old/plugins"
grep -E '^ +find "\$CACHE_ROOT" ' "$WF" > "$p/prune.sh" || { echo "FAIL  no release-cache prune line in $WF"; exit 1; }
rc=0
CACHE_ROOT="$p/cache" CACHE="$p/cache/keep" "${SH[@]}" "$p/prune.sh" > "$p/log" 2>&1 || rc=$?
chmod u+w "$p/cache/old/plugins"
if [ "$rc" -ne 0 ]; then ok "a cache entry the prune cannot remove fails the step"
else no "a cache entry the prune cannot remove fails the step — rc=0"; fi

if [ "$controls" = true ]; then
  # control <name> <sed program that takes one guard out> <case that must then fail>
  control() {
    local name="$1" prog="$2" want="$3"
    sed -E "$prog" "$WF" > "$STATE/control.yml"
    if cmp -s "$WF" "$STATE/control.yml"; then no "control '$name' changed nothing"; return; fi
    if bash "$0" --workflow "$STATE/control.yml" --no-controls > "$STATE/control.log" 2>&1; then
      no "control '$name' passed: the case proves nothing"
    elif grep -q "FAIL  $want" "$STATE/control.log"; then ok "control '$name' fails on: $want"
    else no "control '$name' failed for another reason"; sed 's/^/        /' "$STATE/control.log"; fi
  }
  control "no default shell" '/^defaults:$/,/^    shell: bash$/d' "a lint finding fails the lint step"
  control "plan suppressed" 's/(--out "\$RUNNER_TEMP\/lint\.plan")$/\1 || true/' "an unreadable tree fails the plan of the lint"
  control "mv suppressed" 's/(review\.untrusted\.txt")$/\1 2>\/dev\/null || true/' "an untrusted review.txt"
  control "prune suppressed" 's/(-exec rm -rf \{\} \+)$/\1 2>\/dev\/null || true/' "a cache entry the prune cannot remove"
fi

[ "$bad" -eq 0 ] || { echo "$bad case(s) failed"; exit 1; }
