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
    "GET "*/branches)
      local repo="${path#repos/}"; repo="${repo%/branches}"
      if [[ -f "$STATE/nobranches_${repo//\//_}" ]]; then printf '0\n'; else printf '1\n'; fi ;;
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
    "GET repos/"*)
      local repo="${path#repos/}"
      if [[ -f "$STATE/private_${repo//\//_}" ]]; then printf 'true\n'; else printf 'false\n'; fi ;;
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

# ---- an EMPTY repository is SKIPPED with its reason, and the batch CONTINUES --------
# ~DEFAULT_BRANCH names a ref an empty repository cannot have, so the payload is refused
# there; the skip is keyed on the repository having no branches, and it names the reason.
printf '' >"$STATE/nobranches_acme_empty"
out="$(run apply acme/empty acme/alpha2 2>&1)" || fail "an empty repository aborted the batch: $out"
grep -q 'apply acme/empty: SKIPPED — the repository has no branches' <<<"$out" \
  || fail "the empty repository was not reported as a named skip: $out"
grep -q 'apply acme/alpha2: created ruleset' <<<"$out" \
  || fail "the repository after an empty one was not applied — the batch stopped: $out"
[[ -f "$STATE/payload_acme_empty" ]] && fail "a payload was posted for the empty repository"
run verify acme/empty >/dev/null || fail "verify failed on an empty repository instead of skipping it"
verify_out="$(run verify acme/empty 2>&1)"
grep -q 'verify acme/empty: SKIPPED' <<<"$verify_out" || fail "verify did not name the empty repository: $verify_out"

# ---- a PRIVATE repository is SKIPPED by name too (the merge queue needs Enterprise) --
printf '' >"$STATE/private_acme_secret"
out="$(run apply acme/secret acme/alpha3 2>&1)" || fail "a private repository aborted the batch: $out"
grep -q 'apply acme/secret: SKIPPED — the repository is private' <<<"$out" \
  || fail "the private repository was not reported as a named skip: $out"
grep -q 'apply acme/alpha3: created ruleset' <<<"$out" \
  || fail "the repository after a private one was not applied — the batch stopped: $out"
[[ -f "$STATE/payload_acme_secret" ]] && fail "a payload was posted for the private repository"
run verify acme/secret >/dev/null || fail "verify failed on a private repository instead of skipping it"

echo "merge-queue_test: OK (usage prints the header comment block and no shell line; apply posts the merge_queue payload on ~DEFAULT_BRANCH with SQUASH and the documented defaults, read from the named settings; a second apply updates; verify passes on the applied state and FAILS on a missing ruleset and on one without the rule; an empty repository and a private one are SKIPPED by name and the batch continues; remove deletes)"
