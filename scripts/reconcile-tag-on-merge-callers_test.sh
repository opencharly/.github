#!/usr/bin/env bash
# _test.sh — offline tests for the two ORTHOGONAL dimensions. Never touches the network.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/reconcile-tag-on-merge-callers.sh
source "$HERE/reconcile-tag-on-merge-callers.sh" --source-only

pass=0 fail=0
check() { if [[ "$1" == "$2" ]]; then pass=$((pass+1)); echo "  ok   $3"
          else fail=$((fail+1)); echo "  FAIL $3: expected=$1 actual=$2"; fi }

CANON='name: t
# canonical prose
jobs:
  d:
    steps:
      - uses: actions/github-script@3a2844b7e9c422d3c10d287c895573f7108da1b3 # v9.0.0, node24
        with: {script: "x"}'
MUT_ONLY='name: t
# canonical prose
jobs:
  d:
    steps:
      - uses: actions/github-script@v7
        with: {script: "x"}'
PROSE_ONLY='name: t
# OLD prose, frozen at an earlier template revision
jobs:
  d:
    steps:
      - uses: actions/github-script@3a2844b7e9c422d3c10d287c895573f7108da1b3 # v9.0.0, node24
        with: {script: "x"}'
BOTH='name: t
# OLD prose, frozen at an earlier template revision
jobs:
  d:
    steps:
      - uses: actions/github-script@v7
        with: {script: "x"}'
NO_USES='name: t
# canonical prose
jobs:
  d:
    steps:
      - run: echo hi'

check pinned    "$(pin_state "$CANON")"      "canonical carries an immutable pin"
check mutable   "$(pin_state "$MUT_ONLY")"   "unpinned @v7 -> mutable (the T3 question)"
check pinned    "$(pin_state "$PROSE_ONLY")" "pinned pin, old prose -> still pinned"
check mutable   "$(pin_state "$BOTH")"       "both defects -> mutable on column 1"
check no-uses   "$(pin_state "$NO_USES")"    "no github-script step -> no-uses"
check absent    "$(pin_state "")"            "no caller -> absent"

check identical "$(prose_state "$CANON" "$CANON")"      "canonical prose -> identical"
check identical "$(prose_state "$CANON" "$MUT_ONLY")"   "only the pin differs -> prose identical"
check drifted   "$(prose_state "$CANON" "$PROSE_ONLY")" "old prose -> drifted (the revision question)"
check drifted   "$(prose_state "$CANON" "$BOTH")"       "both defects -> drifted on column 2"
check absent    "$(prose_state "$CANON" "")"            "no caller -> absent"

IN=$'alpha\nbeta\ngamma\n'
check $'alpha\nbeta\ngamma' "$(printf '%s' "$IN" | select_repos "")"          "empty allow-list passes everything"
check $'beta'               "$(printf '%s' "$IN" | select_repos "beta")"      "a single name keeps only itself"
check $'alpha\ngamma'       "$(printf '%s' "$IN" | select_repos "alpha,gamma")" "comma-separated names keep both, in arrival order"
check $'alpha\nbeta'        "$(printf '%s' "$IN" | select_repos "beta alpha")"  "space-separated names keep both, in ARRIVAL order not request order"
check ''                    "$(printf '%s' "$IN" | select_repos "nope")"      "an unmatched allow-list selects nothing"
check $'alpha\nbeta\ngamma' "$(printf '%s' "$IN" | select_repos " , ")"       "a whitespace-only allow-list passes everything"


# --- the ref report's pure aggregation across the five ref states (offline) -------------------
CANON_REF="$(cat "$HERE/../.github/workflows/tag-on-merge-dispatcher.yml")"
REF_SHA="1111111111111111111111111111111111111111"
OLD_REF_SHA="2222222222222222222222222222222222222222"
pinned() { printf '%s\n' "$CANON_REF" | sed "s#tag-on-merge\.yml@main#tag-on-merge.yml@$1#"; } # a caller at this ref
REF_OTHER="$(pinned v1)"
REPOS=(r-main r-current r-stale r-other r-absent)
CONTENTS=("$CANON_REF" "$(pinned "$REF_SHA")" "$(pinned "$OLD_REF_SHA")" "$REF_OTHER" "")
check main        "$(ref_row r-main "$CANON_REF" "$REF_SHA" | cut -f1)"        "ref_row: @main -> main"
check sha-current "$(ref_row r-current "$(pinned "$REF_SHA")" "$REF_SHA" | cut -f1)" "ref_row: current-SHA pin -> sha-current"
check sha-stale   "$(ref_row r-stale "$(pinned "$OLD_REF_SHA")" "$REF_SHA" | cut -f1)" "ref_row: old-SHA pin -> sha-stale"
check sha-stale   "$(ref_row r-current "$(pinned "$REF_SHA")" "" | cut -f1)"     "ref_row: an unreadable current commit -> never sha-current"
check other       "$(ref_row r-other "$REF_OTHER" "$REF_SHA" | cut -f1)"       "ref_row: branch ref -> other"
check absent      "$(ref_row r-absent "" "$REF_SHA" | cut -f1)"                 "ref_row: no caller -> absent"
check "[ref-sha-stale] r-stale" "$(ref_row r-stale "$(pinned "$OLD_REF_SHA")" "$REF_SHA" | cut -f2)" "ref_row: stale lists its repo"
check "[ref-other]     r-other (ref: v1)" "$(ref_row r-other "$REF_OTHER" "$REF_SHA" | cut -f2)" "ref_row: other lists its repo and ref"
check ""          "$(ref_row r-main "$CANON_REF" "$REF_SHA" | cut -f2)"          "ref_row: main has no list line"
check 5 "${#REPOS[@]}" "ref fixture: five repo names"
check 5 "${#CONTENTS[@]}" "ref fixture: five caller bodies"
SEC="$(ref_section "$REF_SHA" REPOS CONTENTS)"
for want in '    ref-main                      : 1' '    ref-sha-current               : 1' \
            '    ref-sha-stale                 : 1' '    ref-other                     : 1' \
            '    ref-absent (no caller)        : 1' '  [ref-sha-stale] r-stale' \
            '  [ref-other]     r-other (ref: v1)'; do
  check 1 "$(grep -cFx -- "$want" <<<"$SEC" || true)" "ref_section: $want"
done
total="$(awk '/^    ref-(main|sha-current|sha-stale|other|absent)[^:]*: [0-9]+$/ { s+=$NF } END { print s+0 }' <<<"$SEC")"
check 5 "$total" "ref_section: the five counts sum to the five callers"

echo
echo "reconcile-tag-on-merge-callers_test: $pass passed, $fail failed"
[[ $fail -eq 0 ]]
