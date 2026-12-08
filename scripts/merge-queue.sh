#!/usr/bin/env bash
# merge-queue.sh — the ONE owner of the per-repository MERGE QUEUE configuration
# (opencharly/.github#405).
#
# The queue is a REPOSITORY-level ruleset rule: an organization ruleset answers 422 for a
# `merge_queue` rule, a repository ruleset accepts it. This script applies and verifies ONE
# repository ruleset per repository, targeting the default branch and carrying the
# merge_queue rule alone — the org ruleset keeps the required checks and the required
# workflow, so nothing here duplicates them.
#
# The queue holds an armed PR until the required `validate / validate` runs green on the
# QUEUE head (a `merge_group` run the required workflow now serves), which is what ends the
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

usage() {
  sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'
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
    {"type": "merge_queue", "parameters": {"check_response_timeout_minutes": 60, "grouping_strategy": "ALLGREEN", "max_entries_to_build": 5, "max_entries_to_merge": 5, "merge_method": "SQUASH", "min_entries_to_merge": 1, "min_entries_to_merge_wait_minutes": 5}}
  ]
}
JSON
}

ruleset_id() { # ruleset_id <owner/repo> ; prints the id or nothing
  gh api "repos/$1/rulesets" --jq ".[] | select(.name == \"$RULESET_NAME\") | .id" 2>/dev/null || true
}

apply_one() {
  local repo="$1" id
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
  local repo="$1" id
  id="$(ruleset_id "$repo")"
  if [[ -z "$id" ]]; then
    echo "verify $repo: FAIL — no '$RULESET_NAME' ruleset" >&2
    return 1
  fi
  if ! gh api "repos/$repo/rulesets/$id" \
      --jq '[.rules[] | select(.type == "merge_queue")] | length == 1' | grep -qx true; then
    echo "verify $repo: FAIL — ruleset $id carries no merge_queue rule" >&2
    return 1
  fi
  if ! gh api "repos/$repo/rulesets/$id" \
      --jq '[.conditions.ref_name.include[] | select(. == "~DEFAULT_BRANCH")] | length == 1' | grep -qx true; then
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
