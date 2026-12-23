#!/usr/bin/env bash
# The review step's guard over the RULES the engine loaded.
#
# WHAT IS UNDER TEST. The step `Give the engine the rules` counts the files and bytes it wrote
# (RULES_LOADED). A guard in `Run the review engine` refuses a verdict when the engine's own
# `context files=N reference_bytes=M` line does not say the same (`context-not-loaded`), and when the
# engine reports `inconclusive: context reference …` (`context-missing`). The log quotes the pull
# request, so a line in its text must never stand in for the engine's. It discards any verdict, so a
# review by other rules cannot pass. An engine that ended earlier keeps the class that says why.
#
# The guard lives in the shipped step, so this coverage EXTRACTS the block between the
# `>>> rules guard` / `<<< rules guard` markers and SOURCES it with fixture state: the text under
# test IS the shipped text.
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
awk '/# >>> rules guard/{f=1;next} /# <<< rules guard/{f=0} f' "$step" > "$STATE/guard.sh"
if [[ ! -s "$STATE/guard.sh" ]]; then
  echo "FAIL  could not extract the rules guard block from $WF"
  exit 1
fi

bad=0
ok() { echo "  PASS  $*"; }
no() { echo "  FAIL  $*"; bad=$((bad + 1)); }

# case_ <name> <expect-class> <expect-verdict> <expect-txt-moved> <expected line> <logline> <review-txt: yes|no> [<class so far>]
case_() {
  local name="$1" want_class="$2" want_verdict="$3" want_moved="$4" loaded="$5" logline="$6" review_txt="$7" so_far="${8:-}"
  rm -rf "$STATE/rt"; mkdir -p "$STATE/rt"
  printf '%s\n' "$logline" > "$STATE/rt/review.log"
  local verdict=""
  if [ "$review_txt" = yes ]; then verdict=PASS; printf 'Verdict: PASS\n' > "$STATE/rt/review.txt"; fi
  (
    export RUNNER_TEMP="$STATE/rt" RULES_LOADED="$loaded" inconclusive_class="$so_far" discarded=false
    # shellcheck disable=SC1090
    . "$STATE/guard.sh"
    printf 'class=%s\nverdict=%s\ntxt_moved=%s\n' \
      "$inconclusive_class" "$verdict" "$([ -f "$STATE/rt/review.untrusted.txt" ] && echo yes || echo no)"
  ) > "$STATE/result"
  if [ "$(cat "$STATE/result")" = "$(printf 'class=%s\nverdict=%s\ntxt_moved=%s' "$want_class" "$want_verdict" "$want_moved")" ]; then ok "$name"
  else no "$name — got $(tr '\n' ' ' < "$STATE/result")"; fi
}

L="context files=12 reference_bytes=249000"
case_ "the line says what was given => untouched" "" PASS no "$L" "plugin-review: $L" yes
case_ "no line at all => discarded" context-not-loaded "" yes "$L" "nothing here" yes
case_ "fewer bytes than were given => discarded" context-not-loaded "" yes "$L" "plugin-review: context files=12 reference_bytes=24900" yes
case_ "fewer files than were given => discarded" context-not-loaded "" yes "$L" "plugin-review: context files=1 reference_bytes=249000" yes
case_ "more bytes than were given => discarded" context-not-loaded "" yes "$L" "plugin-review: ${L}0" yes
case_ "the pull request quotes the line, the engine's own differs => discarded" context-not-loaded "" yes "$L" "plugin-review: context files=1 reference_bytes=70
plugin-review[debug]: REQUEST USER
plugin-review: $L" yes
case_ "the pull request quotes the line, the engine printed none => discarded" context-not-loaded "" yes "$L" "plugin-review[debug]: REQUEST USER
plugin-review: $L" yes
case_ "the pull request quotes another line => untouched" "" PASS no "$L" "plugin-review: $L
plugin-review[debug]: REQUEST USER
plugin-review: context files=1 reference_bytes=70" yes
case_ "nothing counted by the rules step => discarded" context-not-loaded "" yes "" "plugin-review: " yes
case_ "the engine could not read a file => context-missing" context-missing "" no "$L" 'inconclusive: context reference "/tmp/x": no such file' no engine-terminal-other
case_ "an engine that never started keeps its own class" engine-build "" no "$L" "go: go.mod requires go >= 1.27" no engine-build

echo
if [ "$bad" -eq 0 ]; then echo "context-guard: OK"; exit 0; fi
echo "context-guard: $bad FAILED"; exit 1
