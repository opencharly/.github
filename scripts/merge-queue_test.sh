#!/usr/bin/env bash
# The merge-queue rollout script's own coverage: apply, verify, remove — against a mock
# gh, so the payload, the idempotence and the red direction are PROVEN without touching
# a real repository, and the help text is PROVEN to carry no shell line.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$root/scripts/merge-queue.sh"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

fail() { echo "merge-queue_test: FAIL — $*" >&2; exit 1; }

export STATE
gh() {
  [[ "$1" == api ]] || return 90
  shift
  local method=GET input=""
  local args=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --method) method="$2"; shift 2 ;;
      --input) input="$2"; shift 2 ;;
      --jq) shift 2 ;;
      *) args+=("$1"); shift ;;
    esac
  done
  local path="${args[0]:-}"
  case "$method $path" in
    "GET "*/rulesets)
      local repo="${path#repos/}"; repo="${repo%/rulesets}"
      if [[ -f "$STATE/rs_${repo//\//_}" ]]; then printf '%s\n' 11; fi ;;
    "POST "*"/rulesets")
      local repo="${path#repos/}"; repo="${repo%/rulesets}"
      printf 'POST\n' >>"$STATE/calls_${repo//\//_}"
      cat "$input" >"$STATE/payload_${repo//\//_}"
      printf 'present\n' >"$STATE/rs_${repo//\//_}"
      printf '%s\n' 11 ;;
    "PUT "*"/rulesets/11")
      local repo="${path#repos/}"; repo="${repo%/rulesets/11}"
      printf 'PUT\n' >>"$STATE/calls_${repo//\//_}"
      cat "$input" >"$STATE/payload_${repo//\//_}"
      printf '%s\n' 11 ;;
    "GET "*"/rulesets/11")
      local repo="${path#repos/}"; repo="${repo%/rulesets/11}"
      if [[ -f "$STATE/dropped_${repo//\//_}" ]]; then
        printf 'false\n'
      else
        printf 'true\n'
      fi ;;
    "DELETE "*"/rulesets/11")
      local repo="${path#repos/}"; repo="${repo%/rulesets/11}"
      rm -f "$STATE/rs_${repo//\//_}"
      printf 'ok\n' ;;
    *) return 91 ;;
  esac
}
export -f gh 2>/dev/null || true

run() { bash "$SCRIPT" "$@"; }

# ---- usage prints the header comment block and NOT a shell line -----------------------
if help="$(run 2>&1)"; then fail "usage exited 0 — an argument-less run is a usage error (exit 2)"; fi
grep -q 'scripts/merge-queue.sh apply' <<<"$help" || fail "usage does not describe the verbs"
grep -q 'set -euo pipefail' <<<"$help" && fail "usage leaked a shell line into the help text"
grep -q '^REQUIRED PERMISSION' <<<"$help" || fail "usage dropped the permission paragraph"

# ---- apply creates, with the queue rule and the default-branch condition -------------
run apply acme/alpha >/dev/null
grep -q '"merge_queue"' "$STATE/payload_acme_alpha" \
  || fail "the apply payload carries no merge_queue rule"
grep -q '"~DEFAULT_BRANCH"' "$STATE/payload_acme_alpha" \
  || fail "the apply payload does not target ~DEFAULT_BRANCH"
grep -q '"merge_method": "SQUASH"' "$STATE/payload_acme_alpha" \
  || fail "the apply payload does not use the org's squash method"
grep -q '"check_response_timeout_minutes": 60' "$STATE/payload_acme_alpha" \
  || fail "the apply payload's default check timeout is not the documented 60 minutes"

# ---- the queue parameters come from the named settings, not literals in the payload ---
MQ_CHECK_TIMEOUT_MINUTES=90 MQ_MAX_ENTRIES_TO_BUILD=7 run apply acme/delta >/dev/null
grep -q '"check_response_timeout_minutes": 90' "$STATE/payload_acme_delta" \
  || fail "the check timeout is not read from MQ_CHECK_TIMEOUT_MINUTES"
grep -q '"max_entries_to_build": 7' "$STATE/payload_acme_delta" \
  || fail "the build fan-out is not read from MQ_MAX_ENTRIES_TO_BUILD"

# ---- apply is IDEMPOTENT: the second run UPDATES, it does not stack a second ruleset --
# The mock records the verbs it saw; an always-POST script (no id lookup, no update path)
# would leave two POST lines here and be caught.
run apply acme/alpha >/dev/null
[[ "$(printf '%s' "$(cat "$STATE/calls_acme_alpha" 2>/dev/null)" | tr -d '\n')" = "POSTPUT" ]] \
  || fail "idempotence: the second apply did not UPDATE (verbs seen: $(tr '\n' ' ' <"$STATE/calls_acme_alpha" 2>/dev/null))"
grep -q '"merge_queue"' "$STATE/payload_acme_alpha" || fail "the update payload lost the merge_queue rule"

# ---- verify passes on the applied state ---------------------------------------------
run verify acme/alpha >/dev/null \
  || fail "verify failed on a repository carrying the queue ruleset"

# ---- CONTROL: verify FAILS where no ruleset exists ----------------------------------
if run verify acme/beta >/dev/null 2>&1; then
  fail "control: verify passed for a repository without the ruleset — it cannot discriminate"
fi

# ---- CONTROL: verify FAILS when the rule is dropped --------------------------------
printf 'present\n' >"$STATE/rs_acme_gamma"
printf 'true\n' >"$STATE/dropped_acme_gamma"
if run verify acme/gamma >/dev/null 2>&1; then
  fail "control: verify passed on a ruleset WITHOUT the merge_queue rule"
fi

# ---- remove deletes it -------------------------------------------------------------
run remove acme/alpha >/dev/null
[[ -f "$STATE/rs_acme_alpha" ]] && fail "remove did not delete the ruleset"

echo "merge-queue_test: OK (usage prints the header comment block and no shell line; apply posts the merge_queue payload on ~DEFAULT_BRANCH with SQUASH and the documented defaults, read from the named settings; a second apply updates; verify passes on the applied state and FAILS on a missing ruleset and on one without the rule; remove deletes)"
