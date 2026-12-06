#!/usr/bin/env bash
# package-build_test.sh — the coverage for the reusable package-build workflow: its declared
# input contract, its per-format branches, and the ONE shared install assertion it calls from
# each format's install-test. It fails if the workflow is deleted, an input or a format branch
# is lost, or an install-test stops asserting the package contract.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
wf="$root/.github/workflows/package-build.yml"

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -f "$wf" ] || fail "the reusable package-build workflow is missing"

for input in format base-image repo-path org-ref version charly-lib-version; do
  grep -q "^      $input:" "$wf" || fail "input $input is not declared"
done

for format in deb rpm archlinux; do
  grep -q "if: inputs.format == '$format'" "$wf" || fail "no branch for format $format"
done

for step in 'Install-test (deb)' 'Install-test (rpm)' 'Install-test (archlinux, full)' 'Install-test (archlinux, minimal)'; do
  grep -q "name: $step" "$wf" || fail "the $step step is missing"
done

calls=$(grep -c 'package-install-assert.sh' "$wf")
[ "$calls" -ge 3 ] || fail "the shared install assertion is called $calls time(s), want 3 (deb, rpm, archlinux full)"

calls=$(grep -c 'package-arch-setup.sh' "$wf")
[ "$calls" -ge 2 ] || fail "the shared arch setup is called $calls time(s), want 2"

calls=$(grep -c 'package-gpg-import.sh' "$wf")
[ "$calls" -ge 3 ] || fail "the shared GPG import is sourced $calls time(s), want 3"

grep -q 'name: package-repo' "$wf" || fail "the package-repo artifact is not published"

echo "package-build_test: PASS"
