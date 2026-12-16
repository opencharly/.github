#!/usr/bin/env bash
# hop-gate-steps-skip_test.sh — the gate's HOP step test skips visibly when the GitHub GraphQL
# quota is spent (C9), instead of failing on RATE_LIMITED output that is not about the code.
#
# Stubs `gh` on PATH (a token and a fixture quota) and drives the shipped
# scripts/hop-gate-steps_test.sh:
#   * quota remaining 0 -> prints the quota SKIP and exits 0 before any clone or step;
#   * quota remaining 1 -> does not skip (the skip is conditional on the spent quota).
#
# usage: bash scripts/hop-gate-steps-skip_test.sh
# exit 0 clean · 1 finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

mkdir -p "$STATE/bin"
cat >"$STATE/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "auth token") echo "stub-token" ;;
  api\ rate_limit*) echo "${GH_STUB_QUOTA:-0 1797440065}" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$STATE/bin/gh"
: >"$STATE/hop-cli.mjs"

run() { # run <quota> — the shipped script with the stub gh and a stub HOP_CLI (no clone)
  local rc=0
  PATH="$STATE/bin:$PATH" GH_STUB_QUOTA="$1" HOP_CLI="$STATE/hop-cli.mjs" \
    bash "$ROOT/scripts/hop-gate-steps_test.sh" 2>&1 || rc=$?
  echo "rc=$rc"
}

reset=1797440065
want="SKIP  hop-gate-steps: GitHub GraphQL quota exhausted (remaining=0/5000; resets $(date -u -d "@$reset" +%Y-%m-%dT%H:%M:%SZ)) — the steps read a live thread (C9)"
out="$(run "0 $reset")"
if grep -q '^rc=0$' <<<"$out" && grep -qxF "$want" <<<"$out"; then
  echo "ok   a spent GraphQL quota skips visibly, naming the quota and its reset, before any clone"
else
  echo "FAIL the shipped test did not skip on a spent GraphQL quota:" >&2
  printf '%s\n' "$out" | head -6 >&2
  exit 1
fi

out="$(run "1 $reset")"
if grep -q '^rc=0$' <<<"$out" || grep -q '^SKIP' <<<"$out"; then
  echo "FAIL the test skipped although the GraphQL quota was not spent:" >&2
  printf '%s\n' "$out" | head -6 >&2
  exit 1
fi
echo "ok   a quota that is not spent does not skip"
