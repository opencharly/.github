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


# --- the WIRED verify report: COLUMN 3 (ref) through main(), mock gh --------------------------
# Five callers: @main, a SHA pin at this commit, a SHA pin at an old commit, a branch ref, and
# no caller.  main() must count each ref state and list the stale and other refs.
CANON_DISPATCHER="$(cat "$HERE/../.github/workflows/tag-on-merge-dispatcher.yml")"
HEAD_SHA="$(git -C "$HERE/.." rev-parse HEAD)"
OLD_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
enc() { printf '%s\n' "$1" | base64 -w0; }
CACHE_MAIN="$(enc "$CANON_DISPATCHER")"
CACHE_CUR="$(enc "$(render_canonical "$CANON_DISPATCHER" "$HEAD_SHA")")"
CACHE_STALE="$(enc "$(render_canonical "$CANON_DISPATCHER" "$OLD_SHA")")"
CACHE_OTHER="$(enc "$(printf '%s\n' "$CANON_DISPATCHER" | sed 's#tag-on-merge\.yml@main#tag-on-merge.yml@v1#')")"
gh() {
  [[ "$1" == api ]] || return 90
  shift
  local path=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --paginate|--include) shift ;;
      --jq) shift 2 ;;
      --*) shift ;;
      *) [[ -z "$path" ]] && path="$1"; shift ;;
    esac
  done
  case "$path" in
    orgs/opencharly/repos\?per_page=*)
      printf 'a-main\tfalse\tfalse\tmain\nb-current\tfalse\tfalse\tmain\nc-stale\tfalse\tfalse\tmain\nd-other\tfalse\tfalse\tmain\ne-absent\tfalse\tfalse\tmain\n'; return 0 ;;
    orgs/opencharly) printf '5\n'; return 0 ;;
    repos/opencharly/a-main/contents/*) printf '%s' "$CACHE_MAIN"; return 0 ;;
    repos/opencharly/b-current/contents/*) printf '%s' "$CACHE_CUR"; return 0 ;;
    repos/opencharly/c-stale/contents/*) printf '%s' "$CACHE_STALE"; return 0 ;;
    repos/opencharly/d-other/contents/*) printf '%s' "$CACHE_OTHER"; return 0 ;;
    repos/opencharly/e-absent/contents/*) return 1 ;;
  esac
  echo "mock gh: unhandled: $path" >&2
  return 97
}
REPORT="$(SCOPE=targets RECONCILE_REPOS="" main verify)"
for want in 'ref-main *: 1' 'ref-sha-current *: 1' 'ref-sha-stale *: 1' 'ref-other *: 1' 'ref-absent.*: 1'; do
  if grep -qE "^    $want\$" <<<"$REPORT"; then pass=$((pass+1)); echo "  ok   report counts $want"
  else fail=$((fail+1)); echo "  FAIL report missing count $want"; fi
done
for want in '[ref-sha-stale] c-stale' '[ref-other]     d-other (ref: v1)'; do
  if grep -qF "$want" <<<"$REPORT"; then pass=$((pass+1)); echo "  ok   report lists $want"
  else fail=$((fail+1)); echo "  FAIL report missing list $want"; fi
done
if grep -qE '^  \[caller-absent\] e-absent$' <<<"$REPORT"; then pass=$((pass+1)); echo "  ok   report lists the absent caller"
else fail=$((fail+1)); echo "  FAIL report missing [caller-absent] e-absent"; fi

echo
echo "reconcile-tag-on-merge-callers_test: $pass passed, $fail failed"
[[ $fail -eq 0 ]]
