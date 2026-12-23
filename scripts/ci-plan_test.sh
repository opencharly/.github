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
printf 'version: "1"\n' >"$tree/charly.yml"
plan() { python3 -I "$root/ci/plan.py" --classes "$root/ci/classes.yml" --tree "$1" --repo "$2" "${@:3}"; }

[[ "$(plan "$tree" plugin-x)" == $'class=plugin\ngo=["candy/x"]\nconfig=true\ncorpus=false\nsubmodules=' ]] \
  || fail "a plugin repository plans its modules (testdata excluded) and config: $(plan "$tree" plugin-x)"
[[ "$(plan "$tree" layer-x)" == $'class=config-only\ngo=[]\nconfig=true\ncorpus=false\nsubmodules=' ]] || fail "a layer repository plans config only"
[[ "$(plan "$tree" sdk)" == class=core* ]] || fail "a core repository is classed by name"
[[ "$(plan "$tree" marketplace)" == $'class=corpus\ngo=["candy/x"]\nconfig=true\ncorpus=true\nsubmodules=' ]] || fail "the marketplace also proves its corpus"
[[ "$(plan "$tree" charly-streamer)" == class=product* ]] || fail "a named product repository comes before its prefix"
[[ "$(plan "$tree" widget --fork)" == $'class=fork\ngo=[]\nconfig=false\ncorpus=false\nsubmodules=' ]] || fail "a fork plans nothing"
# A data repository is a config-only class: it carries the pipeline's charly.yml and nothing else.
mkdir -p "$STATE/data"
printf 'repo: opencharly/asset-dgm-data\nimport:\n  pipeline: ./src\n' >"$STATE/data/charly.yml"
[[ "$(plan "$STATE/data" asset-x)" == class=config-only* ]] || fail "an asset- repository is config-only"
mkdir -p "$STATE/empty"
[[ "$(plan "$STATE/empty" pod-x)" == $'class=config-only\ngo=[]\nconfig=false\ncorpus=false\nsubmodules=' ]] || fail "no charly.yml, no config check"
[[ "$(plan "$STATE/empty" marketplace)" == $'class=corpus\ngo=[]\nconfig=true\ncorpus=true\nsubmodules=' ]] || fail "a corpus is proven even when charly.yml is gone"
if plan "$tree" widget >/dev/null 2>&1; then fail "an unknown name matched a class"; fi

umbrella="$STATE/umbrella"
mkdir -p "$umbrella"
printf '[submodule "a"]\n\tpath = a\n[submodule "b"]\n\tpath = b\n[submodule "c"]\n\tpath = c\n' >"$umbrella/.gitmodules"
printf 'import:\n  a: ./a\n  b:\n    path: ./b/sub\n  x: ./plain\n  c: "@github.com/opencharly/c:v2026.001.0000"\n' >"$umbrella/charly.yml"
[[ "$(plan "$umbrella" opencharly | grep '^submodules=')" == 'submodules=a b' ]] \
  || fail "only the submodules named by a local path are fetched: $(plan "$umbrella" opencharly)"
printf 'import:\n  - a: ./a\n  - ./b/sub\n' >"$umbrella/charly.yml"
[[ "$(plan "$umbrella" opencharly | grep '^submodules=')" == 'submodules=a b' ]] || fail "the list the release loads names the same submodules"

# This repository plans its passing self-test module and its document; the fixtures built to fail
# are testdata.
[[ "$(plan "$root" .github)" == $'class=core\ngo=[".github/selftest/go"]\nconfig=true\ncorpus=false\nsubmodules=' ]] \
  || fail "this repository's own plan: $(plan "$root" .github)"

# control: a config that drops the plugin class must turn the unknown-name arm on a plugin
sed 's/prefixes: \[plugin-\]/prefixes: [plugins-]/' "$root/ci/classes.yml" >"$STATE/broken.yml"
if python3 -I "$root/ci/plan.py" --classes "$STATE/broken.yml" --tree "$tree" --repo plugin-x >/dev/null 2>&1; then
  fail "control: a classes file without the prefix still classed the repository"
fi
echo "ci-plan_test: OK"
