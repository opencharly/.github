#!/usr/bin/env bash
# merge-queue.sh — the ONE owner of the per-repository MERGE QUEUE configuration.
#
# The queue is a REPOSITORY-level ruleset rule: an organization ruleset answers 422 for a
# `merge_queue` rule, a repository ruleset accepts it. This script applies and verifies ONE
# repository ruleset per repository, targeting the default branch and carrying the
# merge_queue rule alone — the org ruleset keeps the required checks and the required
# workflow, so nothing here duplicates them.
#
# The queue holds an armed PR until the required `validate / validate` runs green on the
# QUEUE head (a `merge_group` run the required workflow serves), which is what ends the
# strict-up-to-date livelock: a PR is never BEHIND, because the queue re-runs the checks
# against the current base for it.
#
# usage:
#   scripts/merge-queue.sh apply  <owner/repo>…
#   scripts/merge-queue.sh verify <owner/repo>…
#   scripts/merge-queue.sh remove <owner/repo>…
#
# REQUIRED PERMISSION: repository administration. The operator's token carries it; the
# charly-auto-merge App does not (it holds no `administration`), so this script is an
# operator/keeper act, never an agent-merge path.
set -euo pipefail

RULESET_NAME="merge queue"

# The queue's GitHub merge_queue parameters, named once. SQUASH is the org's landing
# method; ALLGREEN merges only when every required check on the queue head is green;
# the rest size the queue to the landing cadence — one hour of check time per entry,
# five entries building and five merging in one batch, a single-entry minimum, and a
# five-minute wait before a lone entry is merged on its own. Each is overridable for a
# repository that needs another cadence.
MQ_CHECK_TIMEOUT_MINUTES="${MQ_CHECK_TIMEOUT_MINUTES:-60}"
MQ_GROUPING_STRATEGY="${MQ_GROUPING_STRATEGY:-ALLGREEN}"
MQ_MAX_ENTRIES_TO_BUILD="${MQ_MAX_ENTRIES_TO_BUILD:-5}"
MQ_MAX_ENTRIES_TO_MERGE="${MQ_MAX_ENTRIES_TO_MERGE:-5}"
MQ_MERGE_METHOD="${MQ_MERGE_METHOD:-SQUASH}"
MQ_MIN_ENTRIES_TO_MERGE="${MQ_MIN_ENTRIES_TO_MERGE:-1}"
MQ_MIN_ENTRIES_MERGE_WAIT_MINUTES="${MQ_MIN_ENTRIES_MERGE_WAIT_MINUTES:-5}"

usage() { # prints the header comment block, then exits 2
  awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"
  exit 2
}

payload() {
  cat <<JSON
{
  "name": "$RULESET_NAME",
  "target": "branch",
  "enforcement": "active",
  "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
  "rules": [
    {"type": "merge_queue", "parameters": {"check_response_timeout_minutes": $MQ_CHECK_TIMEOUT_MINUTES, "grouping_strategy": "$MQ_GROUPING_STRATEGY", "max_entries_to_build": $MQ_MAX_ENTRIES_TO_BUILD, "max_entries_to_merge": $MQ_MAX_ENTRIES_TO_MERGE, "merge_method": "$MQ_MERGE_METHOD", "min_entries_to_merge": $MQ_MIN_ENTRIES_TO_MERGE, "min_entries_to_merge_wait_minutes": $MQ_MIN_ENTRIES_MERGE_WAIT_MINUTES}}
  ]
}
JSON
}

ruleset_id() { # ruleset_id <owner/repo> ; prints the id or nothing
  gh api "repos/$1/rulesets" --jq ".[] | select(.name == \"$RULESET_NAME\") | .id" 2>/dev/null || true
}

# TWO NAMED CONDITIONS MEAN A REPOSITORY CANNOT CARRY THE RULE YET, and each is reported by
# name — never a refusal to swallow: a repository that meets neither condition and still
# refuses the payload fails the batch.
#   - An EMPTY repository: ~DEFAULT_BRANCH names a ref it cannot have, so the payload is refused.
#   - A PRIVATE repository: the merge queue on a private repository requires Enterprise, and a
#     Team-plan org is refused the rule with an empty 422 reason.
skip_reason() { # skip_reason <owner/repo> ; prints why the rule cannot be applied, or nothing
  local repo="$1"
  if [[ "$(gh api "repos/$repo/branches" --jq length 2>/dev/null)" == "0" ]]; then
    echo "the repository has no branches, so a ~DEFAULT_BRANCH rule cannot exist yet"
    return 0
  fi
  if [[ "$(gh api "repos/$repo" --jq .private 2>/dev/null)" == "true" ]]; then
    echo "the repository is private: the merge queue on a private repository requires Enterprise"
    return 0
  fi
}

apply_one() {
  local repo="$1" id reason
  reason="$(skip_reason "$repo")"
  if [[ -n "$reason" ]]; then
    echo "apply $repo: SKIPPED — $reason"
    return 0
  fi
  id="$(ruleset_id "$repo")"
  if [[ -n "$id" ]]; then
    gh api --method PUT "repos/$repo/rulesets/$id" --input <(payload) --jq .id >/dev/null
    echo "apply $repo: updated ruleset $RULESET_NAME ($id)"
  else
    id="$(gh api --method POST "repos/$repo/rulesets" --input <(payload) --jq .id)"
    echo "apply $repo: created ruleset $RULESET_NAME ($id)"
  fi
}

verify_one() { # verify_one <owner/repo> ; exit 1 (via the caller's counter) on a miss
  local repo="$1" id reason
  reason="$(skip_reason "$repo")"
  if [[ -n "$reason" ]]; then
    echo "verify $repo: SKIPPED — $reason"
    return 0
  fi
  id="$(ruleset_id "$repo")"
  if [[ -z "$id" ]]; then
    echo "verify $repo: FAIL — no '$RULESET_NAME' ruleset" >&2
    return 1
  fi
  if ! grep -qx true < <(gh api "repos/$repo/rulesets/$id" \
      --jq '[.rules[] | select(.type == "merge_queue")] | length == 1'); then
    echo "verify $repo: FAIL — ruleset $id carries no merge_queue rule" >&2
    return 1
  fi
  if ! grep -qx true < <(gh api "repos/$repo/rulesets/$id" \
      --jq '[.conditions.ref_name.include[] | select(. == "~DEFAULT_BRANCH")] | length == 1'); then
    echo "verify $repo: FAIL — ruleset $id does not target ~DEFAULT_BRANCH" >&2
    return 1
  fi
  echo "verify $repo: OK — $RULESET_NAME on ~DEFAULT_BRANCH"
}

remove_one() {
  local repo="$1" id
  id="$(ruleset_id "$repo")"
  if [[ -z "$id" ]]; then
    echo "remove $repo: no '$RULESET_NAME' ruleset"
    return 0
  fi
  gh api --method DELETE "repos/$repo/rulesets/$id" >/dev/null
  echo "remove $repo: deleted ruleset $RULESET_NAME ($id)"
}

mode="${1:-}"
shift || true
[[ $# -ge 1 ]] || usage
case "$mode" in
  apply)
    for repo in "$@"; do apply_one "$repo"; done ;;
  verify)
    failed=0
    for repo in "$@"; do verify_one "$repo" || failed=$((failed + 1)); done
    [[ "$failed" -eq 0 ]] || { echo "verify: $failed of $# repositories FAIL" >&2; exit 1; } ;;
  remove)
    for repo in "$@"; do remove_one "$repo"; done ;;
  *) usage ;;
esac
