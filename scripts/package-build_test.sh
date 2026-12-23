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

# The resolve step packages the latest release and never a pre-release, for charly and for
# charly-lib. It runs here as it stands, with a `gh` that answers as GitHub does while a
# pre-release is the newest entry of the list, and an index that carries no version yet.
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
python3 -c '
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["resolve"]["steps"]
print(next(s["run"] for s in steps if s.get("id") == "pick"))' "$wf" > "$work/pick.sh"
mkdir "$work/bin"
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "release view") echo v2026.10.0001 ;;
  "release list")
    case " $* " in *" --exclude-pre-releases "*) echo v2026.10.0001 ;; *) echo v2026.20.0002 ;; esac ;;
  *) exit 1 ;;
esac
GH
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/bin/curl"
chmod +x "$work/bin/gh" "$work/bin/curl"
resolve() {
  : > "$work/out"
  env PATH="$work/bin:$PATH" GITHUB_REPOSITORY=opencharly/charly-debian GITHUB_OUTPUT="$work/out" \
    FORMAT=deb WANT_VERSION="$1" WANT_LIB="" FORCE=false PKGREL="" bash "$work/pick.sh" > "$work/log" 2>&1 \
    || fail "the resolve step failed: $(cat "$work/log")"
}
resolve ""
grep -qx 'version=2026.10.0001' "$work/out" || fail "without a version, $(head -1 "$work/out") is packaged, which is not the latest release"
grep -qx 'lib=v2026.10.0001' "$work/out" || fail "charly-lib is taken from $(sed -n 2p "$work/out"), which is not the latest release"
resolve 2026.20.0002
grep -qx 'version=2026.20.0002' "$work/out" || fail "the version that was asked for is not the one that is packaged"

echo "package-build_test: PASS"
