#!/usr/bin/env bash
# reconcile-tag-on-merge-callers_report_test.sh — the verify report's ref column, live or visibly
# skipped when no GitHub credential is present.
#
# Drives the shipped script's verify over one real target repository (default opencharly/spec,
# overridable with RECONCILE_REPORT_REPO) and asserts the report carries COLUMN 3 with its five
# ref counts summing to the repositories examined.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$root/scripts/reconcile-tag-on-merge-callers.sh"
repo="${RECONCILE_REPORT_REPO:-spec}"

if ! command -v gh >/dev/null 2>&1 || ! gh auth status >/dev/null 2>&1; then
  echo "SKIP: no GitHub credential — the live report boundary is not exercised"
  exit 0
fi

out="$(SCOPE=targets RECONCILE_REPOS="$repo" bash "$script" verify)"
if ! grep -q '^  COLUMN 3 — ref (the reusable-ref pin question)$' <<<"$out"; then
  echo "FAIL: the verify report has no COLUMN 3 (ref)" >&2
  printf '%s\n' "$out" >&2
  exit 1
fi
counts="$(awk '/^    ref-(main|sha-current|sha-stale|other|absent)[^:]*: [0-9]+$/ { n=$NF; s+=n } END { print s+0 }' <<<"$out")"
examined="$(awk -F': ' '/^  repos examined/ { gsub(/ /, "", $2); print $2 }' <<<"$out")"
if [[ -z "$examined" || "$examined" -lt 1 || "$counts" != "$examined" ]]; then
  echo "FAIL: ref counts sum $counts, repos examined $examined" >&2
  printf '%s\n' "$out" >&2
  exit 1
fi
echo "PASS: verify report COLUMN 3 ref counts sum $counts over $examined repo(s) ($repo)"
