#!/usr/bin/env bash
# ensure-charly_test.sh — the gate ALWAYS supplies the pinned release's plugin
# bundle, including when the on-PATH charly already equals the pin
# (opencharly/.github#398, #400).
#
# WHY THIS COVERAGE WORKS ON THE SHIPPED TEXT: the logic lives inside the
# reusable `pr-validator.yml`, which runs in the CALLER's repository and never
# checks out this repo, so a script here cannot be the thing the runner runs.
# The test EXTRACTS the shipped `Ensure charly` step's `run:` text (the shared
# extraction in scripts/lib-org.sh, the same one head-settle_test.sh uses) and
# RUNS THAT TEXT against fixtures — the text under test IS the text that runs.
#
# THE DEFECT IT PINS. The step used to `exit 0` on an on-PATH charly whose
# version equaled the pin, before fetching the release's plugin bundle. The
# review step then sets CHARLY_PLUGIN_ONLY, so the engine could not use the
# installed plugins and host-built the welded plugin-review with the job's own
# Go — which the setup-go a step earlier had set to the contract module's
# version (1.26.0), while plugin-review requires >= 1.26.4. Every such review
# produced no verdict.
#
# Fixtures:
#   (a) on-PATH charly == pin: the bundle IS fetched, the binary is not,
#       CHARLY_PLUGIN_DIR is exported, and plugin-review is present;
#   (b) no on-PATH charly: both assets are fetched, the engine is installed,
#       CHARLY_PLUGIN_DIR is exported;
#   (c) the bundle answers 404: engine_unresolved=true, asset_state=absent,
#       no CHARLY_PLUGIN_DIR — the INFRA path, not a review;
#   (d) the bundle extracts WITHOUT plugin-review: engine_unresolved=true,
#       asset_state=incomplete-bundle — it must never be host-built;
#   (e) NEGATIVE CONTROL: the pre-fix match shape (exit 0) leaves
#       CHARLY_PLUGIN_DIR unset, so the assertions above can fire.
#
# Offline: a stubbed curl serves fixture bytes; a stubbed charly reports the
# pin; tar/gzip are real.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="$root/.github/workflows/pr-validator.yml"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

# shellcheck source=scripts/lib-org.sh
source "$root/scripts/lib-org.sh"

extract_step_run "$WF" '^ *id: ensure-charly$' "$STATE/step.sh"
[[ -s "$STATE/step.sh" ]] \
  || { echo "FAIL: the shipped Ensure charly step was not found in $WF" >&2; exit 1; }

# The step is shipped with `${{ runner.temp }}`; the test substitutes a real dir.
# The step is shipped with `${{ runner.temp }}`, which GitHub expands to the
# RUNNER_TEMP env; the test substitutes the env name so each fixture gets a
# FRESH per-run dir (the workflow wipes runner.temp between jobs; a shared dir
# would let one fixture's extracted plugin satisfy the next).
sed 's|\${{ runner.temp }}|$RUNNER_TEMP|g' "$STATE/step.sh" > "$STATE/step-run.sh"
# The pattern is the LITERAL $RUNNER_TEMP in the shipped text, not an expansion.
# shellcheck disable=SC2016
grep -q 'D="\$RUNNER_TEMP/charly-' "$STATE/step-run.sh" \
  || { echo "FAIL: the runner.temp substitution drifted" >&2; exit 1; }

# ---- fixtures ---------------------------------------------------------------------
printf '\177ELF\x02\x01\x01\x00' > "$STATE/bin-elf"
: > "$STATE/plugin-review"; : > "$STATE/plugin-review.providers"
tar -czf "$STATE/plugins-ok.tar.gz" -C "$STATE" plugin-review plugin-review.providers
tar -czf "$STATE/plugins-incomplete.tar.gz" -C "$STATE" plugin-review.providers

mkdir -p "$STATE/stub"
cat > "$STATE/stub/curl" <<'STUB'
#!/usr/bin/env bash
# curl stub: every shipped call puts the URL LAST; -o names the destination.
args=("$@"); url="${args[${#args[@]}-1]}"; out=""
for ((i = 0; i < ${#args[@]}; i++)); do
  [[ "${args[i]}" == "-o" ]] && out="${args[i + 1]}"
done
printf '%s\n' "$url" >> "$CURL_LOG"
case "$url" in
  */charly-linux-amd64) cp "$FIXTURES/bin-elf" "$out"; printf '200' ;;
  */charly-plugins-linux-amd64.tar.gz)
    if [[ "${PLG_MODE:-ok}" == "absent" ]]; then printf '404'; : > "$out"
    elif [[ "${PLG_MODE:-ok}" == "incomplete" ]]; then cp "$FIXTURES/plugins-incomplete.tar.gz" "$out"; printf '200'
    else cp "$FIXTURES/plugins-ok.tar.gz" "$out"; printf '200'; fi ;;
  */releases/tags/*) printf '404' ;;
  */git/ref/tags/*)  printf '200' ;;
  *) printf '000' ;;
esac
STUB
chmod +x "$STATE/stub/curl"

cat > "$STATE/stub/charly" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  version) printf '%s\n' "${STUB_CHARLY_VERSION:-2026.313.0209}" ;;
  review)  printf 'plugin-review self-test: ok\n' ;;
esac
exit 0
STUB
chmod +x "$STATE/stub/charly"

# ---- the fixture runner -----------------------------------------------------------
run_step() { # run_step <name> <script> <plugins-mode> <on-path?> <extra-path>
  local name="$1" script="$2" plg="$3" onpath="$4"
  local d="$STATE/run-$name"
  mkdir -p "$d/bin" "$d/plugins" "$d/runner-temp"
  : > "$d/out"; : > "$d/env"; : > "$d/path"; : > "$d/curl.log"
  local path="$STATE/stub:/usr/bin:/bin"
  local stubver="2020.001.0000"
  [[ "$onpath" == "yes" ]] && stubver="2026.313.0209"
  (
    cd "$d"
    export PATH="$path" CHARLY_VERSION="v2026.313.0209" PIN_FROM="vars.CHARLY_VERSION"
    export GH_TOKEN="fixture" RUNNER_TEMP="$d/runner-temp" GITHUB_OUTPUT="$d/out" GITHUB_ENV="$d/env" GITHUB_PATH="$d/path"
    export CURL_LOG="$d/curl.log" FIXTURES="$STATE" PLG_MODE="$plg" STUB_CHARLY_VERSION="$stubver"
    bash -e "$script" > "$d/step.log" 2>&1
  )
}

assert_has() { grep -qF -- "$2" "$1" || { echo "FAIL: $1 does not contain: $2" >&2; cat "$1" >&2; exit 1; }; }
assert_lacks() { ! grep -qF -- "$2" "$1" || { echo "FAIL: $1 must not contain: $2" >&2; cat "$1" >&2; exit 1; }; }

# ---- (a) on-PATH charly == pin: the bundle is still supplied -----------------------
run_step match "$STATE/step-run.sh" ok yes ""
assert_has "$STATE/run-match/env" "CHARLY_PLUGIN_DIR=$STATE/run-match/runner-temp/charly-v2026.313.0209/plugins"
assert_has "$STATE/run-match/curl.log" "charly-plugins-linux-amd64.tar.gz"
assert_lacks "$STATE/run-match/curl.log" "charly-linux-amd64"
assert_lacks "$STATE/run-match/out" "engine_unresolved=true"
[[ -e "$STATE/run-match/runner-temp/charly-v2026.313.0209/plugins/plugin-review" ]] \
  || { echo "FAIL: the matched path did not extract plugin-review" >&2; exit 1; }
echo "ok  (a) on-PATH match -> bundle fetched, binary not fetched, CHARLY_PLUGIN_DIR set"

# ---- (b) on-PATH charly != pin: both assets, engine installed ---------------------
run_step download "$STATE/step-run.sh" ok no ""
assert_has "$STATE/run-download/curl.log" "charly-linux-amd64"
assert_has "$STATE/run-download/curl.log" "charly-plugins-linux-amd64.tar.gz"
assert_has "$STATE/run-download/env" "CHARLY_PLUGIN_DIR=$STATE/run-download/runner-temp/charly-v2026.313.0209/plugins"
assert_has "$STATE/run-download/path" "$STATE/run-download/runner-temp/charly-v2026.313.0209/bin"
[[ -e "$STATE/run-download/runner-temp/charly-v2026.313.0209/plugins/plugin-review" ]] \
  || { echo "FAIL: the downloaded path did not extract plugin-review" >&2; exit 1; }
echo "ok  (b) on-PATH charly != pin -> both assets fetched, engine installed, bundle used"

# ---- (c) the bundle is absent: INFRA, no install ----------------------------------
run_step absent "$STATE/step-run.sh" absent no ""
assert_has "$STATE/run-absent/out" "engine_unresolved=true"
assert_has "$STATE/run-absent/out" "asset_state=absent"
assert_lacks "$STATE/run-absent/env" "CHARLY_PLUGIN_DIR"
echo "ok  (c) bundle 404 -> engine_unresolved + asset_state=absent (INFRA), no bundle used"

# ---- (d) an incomplete bundle is refused, never host-built ------------------------
run_step incomplete "$STATE/step-run.sh" incomplete no ""
assert_has "$STATE/run-incomplete/out" "engine_unresolved=true"
assert_has "$STATE/run-incomplete/out" "asset_state=incomplete-bundle"
assert_lacks "$STATE/run-incomplete/env" "CHARLY_PLUGIN_DIR"
echo "ok  (d) bundle without plugin-review -> incomplete-bundle (INFRA), never host-built"

# ---- (e) NEGATIVE CONTROL: the pre-fix match shape leaves the dir unset -----------
# The pre-#398 shape: a version match exits before any bundle work.
cat > "$STATE/pre-fix.sh" <<'PRE'
TAG="$CHARLY_VERSION"
WANT="${TAG#v}"
if command -v charly >/dev/null 2>&1; then
  HAVE="$(charly version 2>/dev/null | grep -oE '[0-9]{4}\.[0-9]{3}\.[0-9]{4}' | head -1)"
  if [ "$HAVE" = "$WANT" ]; then
    echo "charly on PATH matches the pin ($HAVE) — using it"
    exit 0
  fi
fi
PRE
run_step prefix "$STATE/pre-fix.sh" ok yes ""
! grep -qF "CHARLY_PLUGIN_DIR" "$STATE/run-prefix/env" \
  || { echo "FAIL: the control cannot fire — the pre-fix shape set CHARLY_PLUGIN_DIR" >&2; exit 1; }
echo "ok  (e) negative control -> the pre-fix match path leaves CHARLY_PLUGIN_DIR unset"

echo "ensure-charly self-test: OK (the bundle is supplied on both paths; an absent or incomplete bundle is INFRA)"
