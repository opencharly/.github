#!/usr/bin/env bash
set -euo pipefail

# check-ruleset-drift_test.sh — offline mock-`gh` coverage of scripts/check-ruleset-drift.sh.
#   PASS  no drift: the live exclude equals derived (archived) plus AUTHORIZED_EXCLUDES.
#   PASS  drift: a name in the live ruleset that nothing expects is reported by name, exit 1.
#   PASS  drift: an expected name missing from the live ruleset is reported by name, exit 1.
#   PASS  no ruleset of that name: exit 2, nothing derived from a guess.
#   PASS  without the authorized list the exception is reported as drift.
#   PASS  read-only: the check sends no request that names a write method.
# usage: bash scripts/check-ruleset-drift_test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

fails=0
fail() { echo "  FAIL  $*" >&2; fails=$((fails + 1)); }
pass() { echo "  PASS  $*"; }

# gh — the mock. Discovery answers three target repos (`alpha`, `beta`, the authorized
# `santas-workshop`) and one archived repo (`old-archived`). LIVE_EXCLUDE (newline- or
# comma-separated) is the live ruleset's exclude list; RULESET_ID empty hides the ruleset.
gh() {
  [[ "$1" == api ]] || return 90
  shift
  local raw="$*"
  printf '%s\n' "$raw" >>"$STATE/calls"
  case " $raw " in
    *" --method "*|*" -X "*) echo "mock gh: the read-only check sent a write request: $raw" >&2; return 91 ;;
  esac
  if [[ "$raw" == *"/repos?per_page="* ]]; then
    printf 'alpha\tfalse\tfalse\tmain\nbeta\tfalse\tfalse\tmain\nsantas-workshop\tfalse\tfalse\tmain\nold-archived\ttrue\tfalse\tmain\n'
    return 0
  fi
  if [[ "$raw" =~ ^orgs/[a-z]+[[:space:]]+\--jq ]]; then printf '4\n'; return 0; fi
  if [[ "$raw" == *"/rulesets?per_page="* ]]; then
    [[ -n "${RULESET_ID:-}" ]] && printf '%s\n' "$RULESET_ID"
    return 0
  fi
  if [[ "$raw" == *"/rulesets/${RULESET_ID:-55}"* && "$raw" == *"repository_name.exclude"* ]]; then
    printf '%s\n' "${LIVE_EXCLUDE:-}" | tr ',' '\n'
    return 0
  fi
  echo "mock gh: unexpected call: $raw" >&2
  return 92
}

export -f gh
export STATE

run() {
  export RULESET_ID LIVE_EXCLUDE AUTHORIZED_EXCLUDES
  set +e
  out="$(bash "$ROOT/scripts/check-ruleset-drift.sh" 2>&1)"
  rc=$?
  set -e
}

RULESET_ID=55
LIVE_EXCLUDE="old-archived,santas-workshop"
run
if [[ $rc -eq 0 && "$out" == *"no drift"* ]]; then pass "no drift: derived plus the authorized exception"; else fail "no drift: rc=$rc out=$out"; fi

LIVE_EXCLUDE="old-archived,santas-workshop,ghost"
run
if [[ $rc -eq 1 && "$out" == *"in the live ruleset, not expected: ghost"* ]]; then pass "a name in the live ruleset that nothing expects is reported"; else fail "live-extra: rc=$rc out=$out"; fi

LIVE_EXCLUDE="santas-workshop"
run
if [[ $rc -eq 1 && "$out" == *"expected, not in the live ruleset: old-archived"* ]]; then pass "an expected name missing from the live ruleset is reported"; else fail "live-missing: rc=$rc out=$out"; fi

AUTHORIZED_EXCLUDES=""
LIVE_EXCLUDE="old-archived,santas-workshop"
run
if [[ $rc -eq 1 && "$out" == *"in the live ruleset, not expected: santas-workshop"* ]]; then pass "without the authorized list the exception is reported as drift"; else fail "no-authorized: rc=$rc out=$out"; fi
AUTHORIZED_EXCLUDES="santas-workshop"

RULESET_ID=""
run
if [[ $rc -eq 2 && "$out" == *"no org ruleset named"* ]]; then pass "a missing ruleset aborts with exit 2"; else fail "no-ruleset: rc=$rc out=$out"; fi

if grep -qE -- '--method| -X ' "$STATE/calls"; then fail "the check sent a write request"; else pass "read-only: no request named a write method"; fi

[[ $fails -eq 0 ]] || { echo "check-ruleset-drift_test: $fails finding(s)" >&2; exit 1; }
echo "check-ruleset-drift_test: all cases pass"
