#!/usr/bin/env bash
# reconcile-tag-on-merge-callers_live_test.sh — the GitHub boundary, live or visibly skipped.
#
# D-CODE-5: the contents-API boundary the reconciler writes through is exercised against the real
# service or skipped visibly when a credential is absent. The read-only verify leg always runs when
# a credential exists; the WRITE leg runs only on a repository the operator designates with
# RECONCILE_LIVE_REPO, and otherwise says so and exits 0.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$root/scripts/reconcile-tag-on-merge-callers.sh"

if ! command -v gh >/dev/null 2>&1 || ! gh auth status >/dev/null 2>&1; then
  echo "SKIP: no GitHub credential — the live boundary is not exercised"
  exit 0
fi

if [[ -z "${RECONCILE_LIVE_REPO:-}" ]]; then
  echo "SKIP: RECONCILE_LIVE_REPO unset — the live boundary is not exercised (CI has no designated repo)"
  exit 0
fi

echo "LIVE verify (read-only) on $RECONCILE_LIVE_REPO"
SCOPE=targets RECONCILE_REPOS="$RECONCILE_LIVE_REPO" bash "$script" verify

echo "LIVE apply on $RECONCILE_LIVE_REPO"
SCOPE=targets RECONCILE_REPOS="$RECONCILE_LIVE_REPO" bash "$script" --apply
