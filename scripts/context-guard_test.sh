#!/usr/bin/env bash
# The review step's fail-closed DESIGN-REFERENCE guard's own coverage.
#
# WHAT IS UNDER TEST. Inside the reusable `Run the review engine` step, a guard refuses a
# verdict when AI_REVIEW_CONTEXT_FILES was set but the engine did not load the reference
# (no `context files=N reference_bytes=M` provenance line), classifying `context-not-loaded`;
# or when the engine reports `inconclusive: context reference …` (`context-missing`). It
# discards any verdict, so a review that ran without the design the gate supplied cannot pass.
#
# The guard lives in the shipped step, so this coverage EXTRACTS the block between the
# `>>> design-reference guard` / `<<< design-reference guard` markers and SOURCES it with
# fixture state — the text under test IS the shipped text.
#
# CASES (each a discrimination):
#   1. var set, no provenance, a verdict present -> discarded, context-not-loaded;
#   2. var set, the engine's `inconclusive: context reference` -> context-missing;
#   3. var set, the provenance line present -> untouched (a real review);
#   4. var unset -> untouched (no reference was requested).
#
# usage: scripts/context-guard_test.sh [--workflow <path>]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
WF="$root/.github/workflows/pr-validator.yml"
if [[ "${1:-}" == "--workflow" ]]; then WF="$2"; fi

# shellcheck source=scripts/lib-org.sh
. "$root/scripts/lib-org.sh"
step="$STATE/review-step.sh"
extract_step_run "$WF" '^      - name: Run the review engine' "$step"
awk '/# >>> design-reference guard/{f=1;next} /# <<< design-reference guard/{f=0} f' "$step" > "$STATE/guard.sh"
if [[ ! -s "$STATE/guard.sh" ]]; then
  echo "FAIL  could not extract the design-reference guard block from $WF"
  exit 1
fi

bad=0
ok() { echo "  PASS  $*"; }
no() { echo "  FAIL  $*"; bad=$((bad + 1)); }

# case <name> <expect-class> <expect-verdict> <expect-txt-moved> <env-set> <logline> <start-verdict> <review-txt>
case_() {
  local name="$1" want_class="$2" want_verdict="$3" want_moved="$4" env_set="$5" logline="$6" start_verdict="$7" review_txt="$8"
  rm -rf "$STATE/rt"; mkdir -p "$STATE/rt"
  printf '%s\n' "$logline" > "$STATE/rt/review.log"
  if [ "$review_txt" = yes ]; then printf 'Verdict: PASS\n' > "$STATE/rt/review.txt"; fi
  local inconclusive_class="" verdict="$start_verdict" discarded=false
  (
    RUNNER_TEMP="$STATE/rt"; export RUNNER_TEMP
    if [ "$env_set" = yes ]; then
      AI_REVIEW_CONTEXT_FILES="$STATE/rt/DESIGN.md"; export AI_REVIEW_CONTEXT_FILES
      printf '# DESIGN.md\nrow\n' > "$AI_REVIEW_CONTEXT_FILES"
    else
      unset AI_REVIEW_CONTEXT_FILES
    fi
    # shellcheck disable=SC1090
    . "$STATE/guard.sh"
    printf 'class=%s\nverdict=%s\ndiscarded=%s\ntxt_moved=%s\n' \
      "$inconclusive_class" "$verdict" "$discarded" "$([ -f "$STATE/rt/review.untrusted.txt" ] && echo yes || echo no)"
  ) > "$STATE/result"
  if ! grep -qx "class=$want_class" "$STATE/result"; then no "$name — class mismatch: $(grep '^class=' "$STATE/result"), want $want_class"; return; fi
  if ! grep -qx "verdict=$want_verdict" "$STATE/result"; then no "$name — verdict mismatch: $(grep '^verdict=' "$STATE/result"), want '$want_verdict'"; return; fi
  if ! grep -qx "txt_moved=$want_moved" "$STATE/result"; then no "$name — review.txt move mismatch: $(grep '^txt_moved=' "$STATE/result"), want $want_moved"; return; fi
  ok "$name"
}

case_ "var set, no provenance, a verdict present => discarded, context-not-loaded" \
  context-not-loaded "" yes yes "no provenance here" "PASS" yes
case_ "the engine's context-reference error => context-missing" \
  context-missing "" no yes 'inconclusive: context reference "/tmp/x": no such file' "" no
case_ "the provenance line present => untouched" \
  "" "PASS" no yes "plugin-review: context files=1 reference_bytes=285360" "PASS" yes
case_ "var unset => untouched" \
  "" "PASS" no no "no provenance here" "PASS" no

echo
if [ "$bad" -eq 0 ]; then echo "context-guard: OK"; exit 0; fi
echo "context-guard: $bad FAILED"; exit 1
