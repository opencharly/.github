#!/usr/bin/env bash
set -euo pipefail

# check-ruleset-drift.sh — READ-ONLY: compare the live org ruleset's repository exclude
# list with what the scripts derive — discover_excludes() (archived, fork, non-main) plus
# lib-org.sh AUTHORIZED_EXCLUDES — and report each difference by name. It sends no write
# request and changes nothing: an apply is org-ruleset.sh apply, on the keeper's approval.
#
# usage: bash scripts/check-ruleset-drift.sh
# exit 0 no drift · 1 drift · 2 the comparison could not be read

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-org.sh
source "$ROOT/lib-org.sh"

RULESET_NAME="org-wide required workflow & main protection"
die() { echo "check-ruleset-drift: $*" >&2; exit 2; }

expected_raw="$(discover_excludes)" || die "the expected exclude set could not be derived"
ids="$(gh api "orgs/$ORG/rulesets?per_page=100" --paginate --jq ".[] | select(.name == \"$RULESET_NAME\") | .id")" \
  || die "the org rulesets could not be listed"
ruleset_id="$(printf '%s\n' "$ids" | sed -n 1p)"
[[ -n "$ruleset_id" ]] || die "no org ruleset named '$RULESET_NAME'"
live_raw="$(gh api "orgs/$ORG/rulesets/$ruleset_id" --jq '.conditions.repository_name.exclude[]')" \
  || die "ruleset $ruleset_id could not be read"

expected="$(printf '%s\n' "$expected_raw" | sed '/^$/d' | sort -u)"
live="$(printf '%s\n' "$live_raw" | sed '/^$/d' | sort -u)"
only_live="$(comm -23 <(printf '%s\n' "$live") <(printf '%s\n' "$expected") | sed '/^$/d')"
only_expected="$(comm -13 <(printf '%s\n' "$live") <(printf '%s\n' "$expected") | sed '/^$/d')"

drift=0
if [[ -n "$only_live" ]]; then
  while IFS= read -r name; do echo "in the live ruleset, not expected: $name"; drift=1; done <<<"$only_live"
fi
if [[ -n "$only_expected" ]]; then
  while IFS= read -r name; do echo "expected, not in the live ruleset: $name"; drift=1; done <<<"$only_expected"
fi
if [[ "$drift" == 0 ]]; then
  echo "check-ruleset-drift: no drift ($(printf '%s\n' "$expected" | sed '/^$/d' | wc -l) excluded names)"
fi
exit "$drift"
