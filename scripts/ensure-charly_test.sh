#!/usr/bin/env bash
# ensure-charly_test.sh — the gate runs the resolved release's digest-verified binary and
# ALWAYS supplies that release's plugin bundle, whatever charly the runner has installed.
#
# WHY THIS COVERAGE WORKS ON THE SHIPPED TEXT: the logic lives inside the
# reusable `pr-validator.yml`, which runs in the CALLER's repository and never
# checks out this repo, so a script here cannot be the thing the runner runs.
# The test EXTRACTS the shipped `Ensure charly` step's `run:` text (the shared
# extraction in scripts/lib-org.sh, the same one head-settle_test.sh uses) and
# RUNS THAT TEXT against fixtures — the text under test IS the text that runs.
#
# THE INVARIANT IT PINS. A charly installed on the runner is never run, even when its
# version equals the resolved tag: it is a host build, whose freshness guard refuses a
# checkout newer than itself and whose plugin set is not the release's. The binary and
# the bundle both come from the release, into the job's own directory, and the review
# step's `charly` resolves to that binary. The engine never host-builds a plugin, so no
# runner toolchain is an input to a verdict.
#
# Fixtures:
#   (a) installed charly == resolved tag: binary and bundle are both fetched, the
#       installed charly is never executed, the job's bin dir is on GITHUB_PATH and
#       `charly` resolves to it, CHARLY_PLUGIN_DIR is exported with plugin-review;
#   (b) no charly installed: the same invariants;
#   (c) the bundle answers 404: engine_unresolved=true, asset_state=absent,
#       no CHARLY_PLUGIN_DIR — the INFRA path, not a review;
#   (d) the bundle extracts WITHOUT plugin-review: engine_unresolved=true,
#       asset_state=incomplete-bundle — it must never be host-built;
#   (e)-(g) release selection: latest by default, an unresolvable latest is INFRA,
#       an override is used and announced;
#   (h) NEGATIVE CONTROL: the shipped step with a version-match shortcut that keeps
#       the installed charly FAILS the (a) invariants, so those assertions can fire.
#
# Offline: a stubbed curl serves fixture bytes; a stubbed installed charly records
# every execution; tar/gzip are real. The release cache is per fixture, never $HOME's.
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
  # The engine-selection resolution reads the API on stdout (no -o), so this
  # branch prints JSON ONLY — a trailing status would make jq parse nothing.
  */releases/latest)
    if [[ "${LATEST_MODE:-ok}" == "unavailable" ]]; then printf '000'
    else printf '{"tag_name":"%s"}' "${LATEST_TAG:-v2026.343.0547}"; fi
    exit 0 ;;
  */releases/tags/*) printf '404' ;;
  */git/ref/tags/*)  printf '200' ;;
  *) printf '000' ;;
esac
STUB
chmod +x "$STATE/stub/curl"

# The charly "installed on the runner": every execution of it is recorded.
mkdir -p "$STATE/installed"
cat > "$STATE/installed/charly" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$INSTALLED_LOG"
[[ "${1:-}" == "version" ]] && printf '%s\n' "$STUB_CHARLY_VERSION"
exit 0
STUB
chmod +x "$STATE/installed/charly"

# The review step calls bare `charly`, so what the job PATH resolves is what reviews.
extract_step_run "$WF" '^ *id: review$' "$STATE/review.sh"
grep -qE '^ *charly review ' "$STATE/review.sh" \
  || { echo "FAIL: the shipped review step no longer calls 'charly review' through PATH" >&2; exit 1; }

# ---- the fixture runner -----------------------------------------------------------
run_step() { # run_step <name> <script> <plugins-mode> <installed?> [override] [latest-tag] [latest-mode]
  local name="$1" script="$2" plg="$3" installed="$4"
  local override="${5-v2026.313.0209}" latest="${6:-v2026.343.0547}" latest_mode="${7:-ok}"
  local d="$STATE/run-$name"
  mkdir -p "$d/runner-temp"
  : > "$d/out"; : > "$d/env"; : > "$d/path"; : > "$d/curl.log"; : > "$d/installed.log"
  local path="$STATE/stub:/usr/bin:/bin" tag="${override:-$latest}"
  [[ "$installed" == "yes" ]] && path="$STATE/installed:$path"
  printf '%s' "$path" > "$d/runner-path"
  (
    cd "$d"
    export PATH="$path" CHARLY_VERSION="$override" PIN_FROM="vars.CHARLY_VERSION"
    export GH_TOKEN="fixture" RUNNER_TEMP="$d/runner-temp" GITHUB_OUTPUT="$d/out" GITHUB_ENV="$d/env" GITHUB_PATH="$d/path"
    export CHARLY_RELEASE_CACHE="$d/cache" INSTALLED_LOG="$d/installed.log" STUB_CHARLY_VERSION="${tag#v}"
    export CURL_LOG="$d/curl.log" FIXTURES="$STATE" PLG_MODE="$plg"
    export LATEST_TAG="$latest" LATEST_MODE="$latest_mode"
    bash -e "$script" > "$d/step.log" 2>&1
  )
}

# The PATH of every later step: GitHub prepends each GITHUB_PATH entry to the runner's.
resolved_charly() { # <run-dir>
  local d="$1" path entry
  path="$(cat "$d/runner-path")"
  while IFS= read -r entry; do path="$entry:$path"; done < "$d/path"
  PATH="$path" command -v charly || true
}

assert_has() { grep -qF -- "$2" "$1" || { echo "FAIL: $1 does not contain: $2" >&2; cat "$1" >&2; exit 1; }; }
assert_lacks() { ! grep -qF -- "$2" "$1" || { echo "FAIL: $1 must not contain: $2" >&2; cat "$1" >&2; exit 1; }; }

# ---- the engine invariants, shared by (a), (b) and (h) ----------------------------
check_engine_invariants() { # <run-dir>
  local d="$1" bin="$1/runner-temp/charly-v2026.313.0209/bin/charly"
  [[ ! -s "$d/installed.log" ]] \
    || { echo "FAIL: the runner's installed charly was executed: $(cat "$d/installed.log")" >&2; exit 1; }
  assert_has "$d/curl.log" "v2026.313.0209/charly-linux-amd64"
  assert_has "$d/curl.log" "charly-plugins-linux-amd64.tar.gz"
  [[ -x "$bin" ]] && cmp -s "$bin" "$STATE/bin-elf" \
    || { echo "FAIL: the release binary was not installed to the job directory" >&2; exit 1; }
  [[ "$(resolved_charly "$d")" == "$bin" ]] \
    || { echo "FAIL: 'charly' resolves to $(resolved_charly "$d"), not the job's release binary" >&2; exit 1; }
  assert_has "$d/env" "CHARLY_PLUGIN_DIR=$d/runner-temp/charly-v2026.313.0209/plugins"
  assert_lacks "$d/out" "engine_unresolved=true"
  assert_has "$d/env" "ENGINE_SOURCE=override"
  assert_has "$d/env" "ENGINE_TAG=v2026.313.0209"
  [[ -e "$d/runner-temp/charly-v2026.313.0209/plugins/plugin-review" ]] \
    || { echo "FAIL: plugin-review was not extracted" >&2; exit 1; }
}

# ---- (a) a version-matching charly is installed on the runner ---------------------
run_step match "$STATE/step-run.sh" ok yes
check_engine_invariants "$STATE/run-match"
echo "ok  (a) installed charly == resolved tag -> never run; the release binary and bundle are used"

# ---- (b) no charly installed ------------------------------------------------------
run_step bare "$STATE/step-run.sh" ok no
check_engine_invariants "$STATE/run-bare"
echo "ok  (b) no installed charly -> the release binary and bundle are used"

# ---- (c) the bundle is absent: INFRA, no install ----------------------------------
run_step absent "$STATE/step-run.sh" absent no
assert_has "$STATE/run-absent/out" "engine_unresolved=true"
assert_has "$STATE/run-absent/out" "asset_state=absent"
assert_lacks "$STATE/run-absent/env" "CHARLY_PLUGIN_DIR"
echo "ok  (c) bundle 404 -> engine_unresolved + asset_state=absent (INFRA), no bundle used"

# ---- (d) an incomplete bundle is refused, never host-built ------------------------
run_step incomplete "$STATE/step-run.sh" incomplete no
assert_has "$STATE/run-incomplete/out" "engine_unresolved=true"
assert_has "$STATE/run-incomplete/out" "asset_state=incomplete-bundle"
assert_lacks "$STATE/run-incomplete/env" "CHARLY_PLUGIN_DIR"
echo "ok  (d) bundle without plugin-review -> incomplete-bundle (INFRA), never host-built"

# ---- (e) the DEFAULT is the latest release, not a pin ------------------------------
# No CHARLY_VERSION: the step resolves the release API and uses that tag. This is the
# state the org runs in by default.
run_step latest "$STATE/step-run.sh" ok yes "" v2026.343.0547 ok
assert_has "$STATE/run-latest/env" "ENGINE_SOURCE=latest"
assert_has "$STATE/run-latest/env" "ENGINE_TAG=v2026.343.0547"
assert_has "$STATE/run-latest/curl.log" "charly-plugins-linux-amd64.tar.gz"
assert_has "$STATE/run-latest/env" "CHARLY_PLUGIN_DIR=$STATE/run-latest/runner-temp/charly-v2026.343.0547/plugins"
assert_has "$STATE/run-latest/curl.log" "v2026.343.0547/charly-linux-amd64"
[[ -e "$STATE/run-latest/runner-temp/charly-v2026.343.0547/plugins/plugin-review" ]] \
  || { echo "FAIL: the latest path did not extract plugin-review" >&2; exit 1; }
echo "ok  (e) no override -> engine_source=latest, the release API's tag is used"

# ---- (f) an unresolvable latest release is INFRA, never a silent fallback ----------
run_step latest-unavail "$STATE/step-run.sh" ok no "" v2026.343.0547 unavailable
assert_has "$STATE/run-latest-unavail/out" "engine_unresolved=true"
assert_has "$STATE/run-latest-unavail/out" "asset_state=latest-unavailable"
assert_lacks "$STATE/run-latest-unavail/env" "CHARLY_PLUGIN_DIR"
echo "ok  (f) release API answers no tag -> engine_unresolved + latest-unavailable (INFRA)"

# ---- (g) an override is USED and ANNOUNCED, with latest named beside it ------------
run_step override "$STATE/step-run.sh" ok no "v2026.300.0000" v2026.343.0547 ok
assert_has "$STATE/run-override/env" "ENGINE_SOURCE=override"
assert_has "$STATE/run-override/env" "ENGINE_TAG=v2026.300.0000"
assert_has "$STATE/run-override/env" "ENGINE_LATEST=v2026.343.0547"
assert_has "$STATE/run-override/step.log" "engine OVERRIDE in force"
assert_has "$STATE/run-override/curl.log" "v2026.300.0000/charly-linux-amd64"
echo "ok  (g) override -> used, announced, latest named beside it"

# ---- (h) NEGATIVE CONTROL: a version-match shortcut fails (a) ----------------------
# The shipped step, mutated to keep a version-matching installed charly as the engine.
needle='          echo "$D/bin" >> "$GITHUB_PATH"'
needle="${needle#          }"
grep -qxF -- "$needle" "$STATE/step-run.sh" \
  || { echo "FAIL: the shipped install line moved; the negative control cannot be built" >&2; exit 1; }
awk -v n="$needle" '$0 == n { print "if ! charly version | grep -qF \"${TAG#v}\"; then " n "; fi"; next } { print }' \
  "$STATE/step-run.sh" > "$STATE/shortcut.sh"
run_step shortcut "$STATE/shortcut.sh" ok yes
if ( check_engine_invariants "$STATE/run-shortcut" ) 2>"$STATE/shortcut.err"; then
  echo "FAIL: a version-match shortcut PASSED the engine invariants — the control cannot fire" >&2
  exit 1
fi
grep -q "installed charly was executed" "$STATE/shortcut.err" \
  || { echo "FAIL: the shortcut control failed for the wrong reason" >&2; cat "$STATE/shortcut.err" >&2; exit 1; }
echo "ok  (h) negative control -> a version-match shortcut FAILS the engine invariants"

echo "ensure-charly self-test: OK (the engine is the release's binary and bundle, never the runner's charly; an absent or incomplete bundle is INFRA)"
