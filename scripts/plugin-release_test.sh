#!/usr/bin/env bash
# Coverage for the PLUGIN RELEASE image in .github/workflows/plugin-release.yml.
#
# WHAT IT PROVES. DESIGN §4.1: a plugin release is ONE multi-platform OCI image whose per-platform
# images carry that platform's binary and whose index lists the plugin candy, the CUE module and the
# repository document as typed artifacts. The workflow's steps run in the CALLER's repository, so
# this test EXTRACTS the shipped `run:` text of the build and assemble steps and executes THAT, in a
# fixture plugin repository (a root Go module with `cmd/serve`, a root `charly.yml` and `schema/`),
# with `push=false`: the image lands in a local OCI layout and is read back through skopeo.
#
# THE CONTROLS AT THE END prove the coverage can fail, each on a copy of the workflow that must go
# RED: an index without the arm64 image (control 1), a release without the document artifact
# (control 2), a document role holding go.mod (control 3), a stamp aimed at a missing symbol
# (control 4), and registry calls without the step's own auth file (control 5). A check that cannot
# fail is not coverage.
#
# TOOLS. go, podman, skopeo and jq are required. A missing tool is a failure, never a skip: a test
# that cannot run its subject proves nothing.
#
# usage: scripts/plugin-release_test.sh [--workflow <path>]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
WF="$root/.github/workflows/plugin-release.yml"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workflow) WF="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

fail() { echo "FAIL: $*" >&2; exit 1; }

for tool in go podman skopeo jq; do
  command -v "$tool" >/dev/null 2>&1 || fail "$tool is required to run the plugin release image test"
done

# shellcheck source=scripts/lib-org.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-org.sh"

# run_release <workflow> <fixture-dir> <out-dir>: extract and run the two shipped steps; the
# assemble step's digest output lands in <out-dir>/github_output.
run_release() {
  local wf="$1" fixture="$2" out="$3"
  mkdir -p "$out"
  extract_step_run "$wf" '^ *- name: Build the platform binaries$' "$out/build.sh"
  extract_step_run "$wf" '^ *- name: Assemble the release image$' "$out/assemble.sh"
  [[ -s "$out/build.sh" ]] || fail "the 'Build the platform binaries' step was not found in $wf"
  [[ -s "$out/assemble.sh" ]] || fail "the 'Assemble the release image' step was not found in $wf"
  if grep -q '${{' "$out/build.sh" "$out/assemble.sh"; then
    fail "a step body carries a GitHub expression, so it cannot be executed here — move it to env:"
  fi
  : >"$out/github_output"
  (
    cd "$fixture"
    export RUNNER_TEMP="$out/runner-temp" GITHUB_OUTPUT="$out/github_output"
    mkdir -p "$RUNNER_TEMP"
    TAG="v2026.353.0953" bash "$out/build.sh" >"$out/build.log" 2>&1
    TAG="v2026.353.0953" REPOSITORY="OpenCharly/plugin-fixture" PUSH="false" ACTOR="x" TOKEN="x" \
      bash "$out/assemble.sh" >"$out/assemble.log" 2>&1
  )
}

# The fixture: a plugin repository at its root.
fixture="$STATE/fixture"
mkdir -p "$fixture/cmd/serve" "$fixture/schema"
cat >"$fixture/go.mod" <<'EOF'
module github.com/opencharly/sdk

go 1.22
EOF
cat >"$fixture/sdk.go" <<'EOF'
package sdk

// PluginVersion is the variable the release build stamps from the tag.
var PluginVersion = "unstamped"
EOF
cat >"$fixture/cmd/serve/main.go" <<'EOF'
package main

import (
	"fmt"

	"github.com/opencharly/sdk"
)

func main() { fmt.Println(sdk.PluginVersion) }
EOF
printf 'plugin-fixture:\n    description: A fixture.\n    module: github.com/opencharly/sdk\n    provide:\n        subcommand: {fixture: {}}\n' >"$fixture/charly.yml"
printf '#Fixture: {name: string}\n' >"$fixture/schema/fixture.cue"

# Case 1: the shipped workflow publishes the image of DESIGN §4.1 into a local layout.
run_release "$WF" "$fixture" "$STATE/ok" || { cat "$STATE/ok/build.log" "$STATE/ok/assemble.log" >&2 || true; fail "the shipped steps did not assemble the image"; }
digest="$(sed -n 's/^digest=//p' "$STATE/ok/github_output")"
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || fail "the assemble step wrote no index digest: '$digest'"
layout="$STATE/ok/runner-temp/plugin-release/layout"
skopeo inspect --raw "oci:$layout:v2026.353.0953" >"$STATE/index.json" || fail "the layout holds no index at the release tag"
[[ "$(jq -r .mediaType "$STATE/index.json")" == "application/vnd.oci.image.index.v1+json" ]] || fail "the release is not an OCI image index"
layout_digest="$(jq -r '.manifests[0].digest' "$layout/index.json")"
[[ "$digest" == "$layout_digest" ]] || fail "the output digest $digest is not the digest of the index the layout holds ($layout_digest)"
[[ "$digest" == "sha256:$(sha256sum "$layout/blobs/sha256/${digest#sha256:}" | cut -d' ' -f1)" ]] || fail "the index blob the layout holds does not hash to the output digest"
[[ "$(jq '[.manifests[]|select(.platform!=null)]|length' "$STATE/index.json")" == "2" ]] || fail "the index does not list the two platform images"
for p in amd64 arm64; do
  jq -e --arg p "$p" '.manifests[]|select(.platform.os=="linux" and .platform.architecture==$p)' "$STATE/index.json" >/dev/null || fail "the index lists no linux/$p image"
done
for t in candy.v1+yaml cue.v1.tar document.v1; do
  jq -e --arg t "application/vnd.opencharly.plugin.$t" '.manifests[]|select(.artifactType==$t)' "$STATE/index.json" >/dev/null || fail "the index lists no $t artifact"
done
# Each platform image carries ITS binary.
for p in amd64 arm64; do
  skopeo copy --override-arch "$p" "oci:$layout:v2026.353.0953" "dir:$STATE/img-$p" >/dev/null 2>&1 || fail "cannot read the linux/$p image"
  layer="$(jq -r '.layers[0].digest' "$STATE/img-$p/manifest.json" | sed 's/^sha256://')"
  mkdir -p "$STATE/img-$p/root"
  tar -xf "$STATE/img-$p/$layer" -C "$STATE/img-$p/root"
  [[ -x "$STATE/img-$p/root/plugin" ]] || fail "the linux/$p image carries no /plugin"
done
if command -v file >/dev/null 2>&1; then
  kind_arm64="$(file "$STATE/img-arm64/root/plugin")"
  kind_amd64="$(file "$STATE/img-amd64/root/plugin")"
  [[ "$kind_arm64" == *aarch64* ]] || fail "the linux/arm64 image does not carry an arm64 binary: $kind_arm64"
  [[ "$kind_amd64" == *x86-64* ]] || fail "the linux/amd64 image does not carry an amd64 binary: $kind_amd64"
fi
# The release is stamped from the tag through the one variable the sdk reads.
bin_dir="$STATE/ok/runner-temp/plugin-release/bin"
if [[ "$(uname -m)" == "x86_64" ]]; then
  stamped="$("$bin_dir/plugin-amd64")"
  [[ "$stamped" == "v2026.353.0953" ]] || fail "the amd64 binary reports '$stamped', not the release tag: the stamp does not reach sdk.PluginVersion"
fi
grep -aq -- "v2026.353.0953" "$bin_dir/plugin-arm64" || fail "the arm64 binary does not carry the release tag: the stamp does not reach sdk.PluginVersion"
echo "PASS: case 1 — the release is one index with two platform images and three typed artifacts"

# Control 1: a workflow without the arm64 build must go RED.
python3 - "$WF" "$STATE/no-arm64.yml" <<'EOF'
import sys
s = open(sys.argv[1]).read()
needle = "for arch in amd64 arm64; do\n            printf"
assert needle in s, "the assemble loop was not found"
open(sys.argv[2], "w").write(s.replace(needle, "for arch in amd64; do\n            printf", 1))
EOF
if run_release "$STATE/no-arm64.yml" "$fixture" "$STATE/ctl1" 2>/dev/null; then
  fail "control 1: an index without the arm64 image still passed — the platform check is dead"
fi
grep -q 'does not list exactly the two platform images' "$STATE/ctl1/assemble.log" || fail "control 1: the release went RED, but not at the platform check"
echo "PASS: control 1 — an index without the arm64 image goes RED at the platform check"

# Control 2: a workflow without the document artifact must go RED.
python3 - "$WF" "$STATE/no-document.yml" <<'EOF'
import sys
lines = open(sys.argv[1]).read().split("\n")
kept = [l for l in lines if "plugin.document.v1" not in l]
assert len(kept) == len(lines) - 1, "the document artifact line was not found"
open(sys.argv[2], "w").write("\n".join(kept))
EOF
if run_release "$STATE/no-document.yml" "$fixture" "$STATE/ctl2" 2>/dev/null; then
  fail "control 2: a workflow without the document artifact still passed — the artifact check is dead"
fi
echo "PASS: control 2 — a release without the document artifact goes RED"
# Control 3: a document role that holds the module file instead of charly.yml must go RED.
python3 - "$WF" "$STATE/wrong-document.yml" <<'EOF'
import sys
s = open(sys.argv[1]).read()
needle = "plugin.document.v1 idx charly.yml"
assert needle in s, "the document artifact line was not found"
open(sys.argv[2], "w").write(s.replace(needle, "plugin.document.v1 idx go.mod", 1))
EOF
if run_release "$STATE/wrong-document.yml" "$fixture" "$STATE/ctl3" 2>/dev/null; then
  fail "control 3: a document role holding go.mod still passed — the content check is dead"
fi
grep -q 'artifact holds' "$STATE/ctl3/assemble.log" || fail "control 3: the release went RED, but not at the content check"
echo "PASS: control 3 — a document role that holds go.mod goes RED"
# Control 4: a stamp aimed at a symbol that does not exist must be seen. The linker ignores `-X` for an
# unknown symbol, so the build succeeds; the built binary then reports the unstamped value.
python3 - "$WF" "$STATE/wrong-symbol.yml" <<'EOF'
import sys
s = open(sys.argv[1]).read()
needle = "sdk.PluginVersion=${TAG}"
assert needle in s, "the stamp was not found"
open(sys.argv[2], "w").write(s.replace(needle, "sdk.PluginVersionMissing=${TAG}", 1))
EOF
run_release "$STATE/wrong-symbol.yml" "$fixture" "$STATE/ctl4" || fail "control 4: the build with a misspelled stamp symbol did not complete"
if [[ "$(uname -m)" == "x86_64" ]]; then
  [[ "$("$STATE/ctl4/runner-temp/plugin-release/bin/plugin-amd64")" != "v2026.353.0953" ]] || fail "control 4: a misspelled stamp symbol still reports the tag — the stamp check is dead"
fi
if grep -aq -- "v2026.353.0953" "$STATE/ctl4/runner-temp/plugin-release/bin/plugin-arm64"; then
  fail "control 4: the arm64 binary carries the tag with a misspelled stamp symbol — the stamp check is dead"
fi
echo "PASS: control 4 — a stamp aimed at a missing symbol is seen in the built binaries"
# Control 5: the step's registry calls must use the step's own auth file, never host credentials.
assemble="$STATE/ok/assemble.sh"
auth_line="$(grep -n 'export REGISTRY_AUTH_FILE="${work}/auth.json"' "$assemble" | cut -d: -f1 | head -1)"
login_line="$(grep -n ' login ghcr.io' "$assemble" | cut -d: -f1 | head -1)"
[[ -n "$auth_line" && -n "$login_line" && "$auth_line" -lt "$login_line" ]] || fail "the assemble step does not point its registry calls at its own auth file before it logs in"
grep -q 'rm -f "${work}/auth.json"' "$assemble" || fail "the assemble step does not remove its auth file on exit"
python3 - "$WF" "$STATE/host-auth.yml" <<'EOF'
import sys
s = open(sys.argv[1]).read()
needle = '          export REGISTRY_AUTH_FILE="${work}/auth.json"\n'
assert needle in s, "the auth file export was not found"
open(sys.argv[2], "w").write(s.replace(needle, "", 1))
EOF
extract_step_run "$STATE/host-auth.yml" '^ *- name: Assemble the release image$' "$STATE/host-auth-assemble.sh"
if grep -q 'export REGISTRY_AUTH_FILE=' "$STATE/host-auth-assemble.sh"; then
  fail "control 5: removing the auth file export left it in the step — the check is dead"
fi
echo "PASS: control 5 — the step's registry calls use its own auth file, and the control sees it removed"
echo "PASS: plugin-release image test"
