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
#       the installed charly FAILS the (a) invariants, so those assertions can fire;
#   (i)-(j) the digests are the only trust anchor: a failed or empty digest lookup is
#       INFRA with nothing downloaded or run, and bytes that do not match are refused;
#   (k) an engine that fails its self-test is INFRA, never a warning;
#   (l) an unresolvable latest release names its cause;
#   (m) NEGATIVE CONTROL: the step with a digest check skipped on an empty digest runs
#       an unverified engine, so (i) can fire;
#   (n) the self-test runs in an empty directory, not on what an earlier job left.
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
# The engine fixtures are real ELF executables: the step runs `review --self-test` with
# the engine it installed, so the fixture must execute. `true` passes it, `false` fails it.
cp "$(type -P true)" "$STATE/bin-elf"
cp "$(type -P false)" "$STATE/bin-false"
# As the engine, bash runs the file `review` of its working directory, so it shows what lies there.
cp "$(type -P bash)" "$STATE/bin-reads-cwd"
: > "$STATE/plugin-review"; : > "$STATE/plugin-review.providers"
tar -czf "$STATE/plugins-ok.tar.gz" -C "$STATE" plugin-review plugin-review.providers
tar -czf "$STATE/plugins-incomplete.tar.gz" -C "$STATE" plugin-review.providers

sha() { printf 'sha256:%s' "$(sha256sum "$1" | cut -d' ' -f1)"; }
printf '%s' "$(sha "$STATE/bin-elf")" > "$STATE/digest-bin-ok"
printf '%s' "$(sha "$STATE/bin-false")" > "$STATE/digest-bin-false"
printf '%s' "$(sha "$STATE/bin-reads-cwd")" > "$STATE/digest-bin-reads-cwd"
printf '%s' "$(sha "$STATE/plugins-ok.tar.gz")" > "$STATE/digest-plg-ok"
printf '%s' "$(sha "$STATE/plugins-incomplete.tar.gz")" > "$STATE/digest-plg-incomplete"
printf '%s' "$(sha "$STATE/plugins-ok.tar.gz")" > "$STATE/digest-plg-absent"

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
  */charly-linux-amd64)
    case "${BIN_MODE:-ok}" in ok) cp "$FIXTURES/bin-elf" "$out" ;; *) cp "$FIXTURES/bin-$BIN_MODE" "$out" ;; esac
    printf '200' ;;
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
  # The release: its digests are the sha256 of the fixture each fetch serves, unless the
  # mode makes the lookup fail (a transport error), find no release (404), publish no
  # digests, or name other bytes. Every call names -o and -w, as curl is called there.
  */releases/tags/*)
    case "${TAGS_MODE:-ok}" in
      fail) echo "curl: (28) Connection timed out after 10001 milliseconds" >&2; exit 28 ;;
      notfound) body='{"message":"Not Found","status":"404"}'; code=404 ;;
      nodigest) body='{"assets":[{"name":"charly-linux-amd64"},{"name":"charly-plugins-linux-amd64.tar.gz"}]}'; code=200 ;;
      mismatch) body="$(printf '{"assets":[{"name":"charly-linux-amd64","digest":"sha256:%064d"},{"name":"charly-plugins-linux-amd64.tar.gz","digest":"sha256:%064d"}]}' 0 0)"; code=200 ;;
      *) body="$(printf '{"assets":[{"name":"charly-linux-amd64","digest":"%s"},{"name":"charly-plugins-linux-amd64.tar.gz","digest":"%s"}]}' \
           "$(cat "$FIXTURES/digest-bin-${BIN_MODE:-ok}")" "$(cat "$FIXTURES/digest-plg-${PLG_MODE:-ok}")")"; code=200 ;;
    esac
    if [[ -n "$out" ]]; then printf '%s' "$body" > "$out"; else printf '%s' "$body"; fi
    printf '%s' "$code"
    exit 0 ;;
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
    export LATEST_TAG="$latest" LATEST_MODE="$latest_mode" TAGS_MODE="${TAGS_MODE:-ok}" BIN_MODE="${BIN_MODE:-ok}"
    bash -eo pipefail "$script" > "$d/step.log" 2>&1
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
assert_has "$STATE/run-latest-unavail/out" "asset_form=no tag_name: the API answered a body that is not JSON: 000"
echo "ok  (f) release API answers no tag -> engine_unresolved + latest-unavailable (INFRA), naming what it answered"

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

# ---- (i) a failed or empty digest lookup is INFRA: nothing is downloaded or run ----
for mode in fail nodigest; do
  TAGS_MODE=$mode run_step "digest-$mode" "$STATE/step-run.sh" ok no
  d="$STATE/run-digest-$mode"
  assert_has "$d/out" "engine_unresolved=true"
  assert_has "$d/out" "asset_state=digest-unavailable"
  assert_lacks "$d/env" "CHARLY_PLUGIN_DIR"
  assert_lacks "$d/curl.log" "/charly-linux-amd64"
  [[ ! -e "$d/runner-temp/charly-v2026.313.0209/bin/charly" ]] \
    || { echo "FAIL: ($mode) an engine was installed without its digest" >&2; exit 1; }
done
assert_has "$STATE/run-digest-fail/out" "asset_form=curl exit 28: curl: (28) Connection timed out"
assert_has "$STATE/run-digest-nodigest/out" "asset_form=the release lists no sha256 digest"
echo "ok  (i) digest lookup failed (curl exit 28) or published no digest -> digest-unavailable (INFRA), nothing downloaded or run"

# ---- (i2) no release (404): the probe classifies it, and nothing unverified runs ---
TAGS_MODE=notfound run_step digest-notfound "$STATE/step-run.sh" ok no
assert_has "$STATE/run-digest-notfound/out" "engine_unresolved=true"
assert_lacks "$STATE/run-digest-notfound/env" "CHARLY_PLUGIN_DIR"
[[ ! -e "$STATE/run-digest-notfound/runner-temp/charly-v2026.313.0209/bin/charly" ]] \
  || { echo "FAIL: (notfound) an engine was installed with no digest to check it against" >&2; exit 1; }
echo "ok  (i2) no release for the tag (404) -> the probe's classes, and no engine runs without a digest"

# ---- (j) bytes that do not match the published digest are refused ---------------
TAGS_MODE=mismatch run_step digest-mismatch "$STATE/step-run.sh" ok no
assert_has "$STATE/run-digest-mismatch/out" "engine_unresolved=true"
assert_lacks "$STATE/run-digest-mismatch/env" "CHARLY_PLUGIN_DIR"
echo "ok  (j) digest published, bytes differ -> refused (INFRA), nothing run"

# ---- (k) an engine that fails its self-test is INFRA, never a warning ------------
BIN_MODE=false run_step selftest "$STATE/step-run.sh" ok no
assert_has "$STATE/run-selftest/out" "engine_unresolved=true"
assert_has "$STATE/run-selftest/out" "asset_state=self-test-failed"
assert_lacks "$STATE/run-selftest/env" "CHARLY_PLUGIN_DIR"
assert_lacks "$STATE/run-selftest/step.log" "continuing"
echo "ok  (k) the verified engine fails its self-test -> self-test-failed (INFRA), the review never runs"

# ---- (l) covered by (f): an unresolvable latest names what the API answered ------

# ---- (m) NEGATIVE CONTROL: skipping the check on an empty digest runs an unverified engine
# The shipped step, mutated back to the guard it replaced: the final re-check of the
# engine skipped when no digest was published, and the missing-digest refusal removed.
sed -e 's/^\(\s*\)if ! sha_matches "\$BIN_CACHE" "\$BIN_DIGEST"; then/\1if [ -n "$BIN_DIGEST" ] \&\& ! sha_matches "$BIN_CACHE" "$BIN_DIGEST"; then/' \
    -e 's/^\(\s*\)if \[ -n "\$DIGEST_WHY" \]; then/\1if false; then/' \
    -e 's/^\(\s*\)elif ! sha_matches "\$PART_BIN" "\$BIN_DIGEST"; then/\1elif [ -n "$BIN_DIGEST" ] \&\& ! sha_matches "$PART_BIN" "$BIN_DIGEST"; then/' \
    -e 's/^\(\s*\)elif ! sha_matches "\$PART_PLG" "\$PLG_DIGEST"; then/\1elif [ -n "$PLG_DIGEST" ] \&\& ! sha_matches "$PART_PLG" "$PLG_DIGEST"; then/' \
    -e 's/^\(\s*\)if ! sha_matches "\$PLG_CACHE" "\$PLG_DIGEST"; then/\1if [ -n "$PLG_DIGEST" ] \&\& ! sha_matches "$PLG_CACHE" "$PLG_DIGEST"; then/' \
    "$STATE/step-run.sh" > "$STATE/failopen.sh"
cmp -s "$STATE/step-run.sh" "$STATE/failopen.sh" \
  && { echo "FAIL: the shipped digest checks moved; the negative control cannot be built" >&2; exit 1; }
TAGS_MODE=nodigest run_step failopen "$STATE/failopen.sh" ok no
[[ -e "$STATE/run-failopen/runner-temp/charly-v2026.313.0209/bin/charly" ]] \
  || { echo "FAIL: the fail-open control did not install an engine — (i) cannot prove it fires" >&2; exit 1; }
echo "ok  (m) negative control -> the empty-digest skip installs an unverified engine, so (i) can fire"

# ---- (n) the self-test reads no project ------------------------------------------
# The workspace of a runner holds what an earlier job left there, and the engine loads a project it
# stands in. The runner empties its temp directory between jobs, but goes on when a file there
# cannot be deleted.
mkdir -p "$STATE/run-leftover/runner-temp/self-test"
printf 'touch "%s/leftover-read"\n' "$STATE" \
  | tee "$STATE/run-leftover/review" > "$STATE/run-leftover/runner-temp/self-test/review"
BIN_MODE=reads-cwd run_step leftover "$STATE/step-run.sh" ok no
[[ ! -e "$STATE/leftover-read" ]] \
  || { echo "FAIL: the self-test read what an earlier job left behind" >&2; exit 1; }
assert_has "$STATE/run-leftover/runner-temp/self-test.log" "review: No such file or directory"
echo "ok  (n) the self-test runs in an empty directory, never on what an earlier job left behind"

echo "ensure-charly self-test: OK (the engine is the release's digest-verified binary and bundle, never the runner's charly; a missing digest, an absent or incomplete bundle and a failing self-test are INFRA)"
