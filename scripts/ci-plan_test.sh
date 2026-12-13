#!/usr/bin/env bash
# The class plan (ci/plan.py over ci/classes.yml): each class plans its checks, only where their
# subject exists; an unknown name fails. The last arm proves the test can fail.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

tree="$STATE/tree"
mkdir -p "$tree/candy/x" "$tree/testdata/y"
printf 'module m\n' >"$tree/candy/x/go.mod"
printf 'module t\n' >"$tree/testdata/y/go.mod"
printf 'version: "1"\nci:\n  task:\n    description: the extra check\n' >"$tree/charly.yml"
plan() { python3 -I "$root/ci/plan.py" --classes "$root/ci/classes.yml" --tree "$1" --repo "$2" "${@:3}"; }

[[ "$(plan "$tree" plugin-x)" == $'class=plugin\ngo=["candy/x"]\nconfig=true\ntask=true' ]] \
  || fail "a plugin repository plans its modules (testdata excluded), config and its ci task: $(plan "$tree" plugin-x)"
[[ "$(plan "$tree" layer-x)" == $'class=config-only\ngo=[]\nconfig=true\ntask=true' ]] || fail "a layer repository plans config only"
[[ "$(plan "$tree" sdk)" == class=core* ]] || fail "a core repository is classed by name"
[[ "$(plan "$tree" charly-streamer)" == class=product* ]] || fail "a named product repository comes before its prefix"
[[ "$(plan "$tree" widget --fork)" == $'class=fork\ngo=[]\nconfig=false\ntask=false' ]] || fail "a fork plans nothing"
mkdir -p "$STATE/empty"
[[ "$(plan "$STATE/empty" pod-x)" == $'class=config-only\ngo=[]\nconfig=false\ntask=false' ]] || fail "no charly.yml, no config check"
if plan "$tree" widget >/dev/null 2>&1; then fail "an unknown name matched a class"; fi

# control: a config that drops the plugin class must turn the unknown-name arm on a plugin
sed 's/prefixes: \[plugin-\]/prefixes: [plugins-]/' "$root/ci/classes.yml" >"$STATE/broken.yml"
if python3 -I "$root/ci/plan.py" --classes "$STATE/broken.yml" --tree "$tree" --repo plugin-x >/dev/null 2>&1; then
  fail "control: a classes file without the prefix still classed the repository"
fi
echo "ci-plan_test: OK"
