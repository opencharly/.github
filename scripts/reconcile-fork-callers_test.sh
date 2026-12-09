#!/usr/bin/env bash
# reconcile-fork-callers_test.sh — the caller reconcile's PURE decision table.
#
# NO GITHUB BOUNDARY IS MOCKED HERE (D-CODE-5). This file proves the pure functions the apply is
# built from — state detection, the wanted caller (including the SHA-pin policy, which now applies
# in every scope), and the install/replace/noop decision. The transport (the contents API write)
# is exercised LIVE or visibly SKIPPED by reconcile-tag-on-merge-callers_live_test.sh.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=/dev/null
source "$root/scripts/reconcile-tag-on-merge-callers.sh" --source-only

CANON="$root/.github/workflows/tag-on-merge-dispatcher.yml"
CANON_S="$(cat "$CANON")"
DG_SHA="1111111111111111111111111111111111111111"
OLD_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

check() { [[ "$1" == "$2" ]] || { echo "FAIL: $3: expected=$1 actual=$2" >&2; exit 1; }; }

# --- state detection -------------------------------------------------------
check main        "$(ref_state "$CANON_S" "")"                                   "an @main caller is main"
check sha-current "$(ref_state "$(render_canonical "$CANON_S" "$DG_SHA")" "$DG_SHA")" "the current SHA is sha-current"
check sha-stale   "$(ref_state "$(render_canonical "$CANON_S" "$OLD_SHA")" "$DG_SHA")" "an old SHA is sha-stale"
check other       "$(ref_state "${CANON_S/@main/@v1}" "")"                       "a branch/tag ref is other"
check absent      "$(ref_state "" "")"                                          "no caller is absent"

# --- the wanted caller (the SHA policy is scope-independent) ---------------
check "$(render_canonical "$CANON_S" "$DG_SHA")" \
      "$(want_content "$(render_canonical "$CANON_S" "$OLD_SHA")" "$CANON_S" "$DG_SHA")" \
      "a SHA-pinned copy's wanted caller is the current SHA (any scope)"
check "$CANON_S" "$(want_content "$CANON_S" "$CANON_S" "$DG_SHA")" \
      "an @main copy's wanted caller is the canonical template"
check "$(render_canonical "$CANON_S" "$OLD_SHA")" \
      "$(want_content "$(render_canonical "$CANON_S" "$OLD_SHA")" "$CANON_S" "")" \
      "an UNREADABLE current SHA leaves a SHA-pinned copy UNCHANGED (no fallback to @main)"
check noop "$(plan_action "$(render_canonical "$CANON_S" "$OLD_SHA")" "$CANON_S" "")" \
      "an unreadable SHA -> noop (never a silent policy change)"
grep -q "tag-on-merge.yml@$DG_SHA" <(want_content "$(render_canonical "$CANON_S" "$OLD_SHA")" "$CANON_S" "$DG_SHA") \
  || { echo "FAIL: the wanted caller must name the current SHA" >&2; exit 1; }

# --- the decision ----------------------------------------------------------
check install "$(plan_action "" "$CANON_S" "$DG_SHA")"                         "no caller -> install (every scope)"
check replace "$(plan_action "$(render_canonical "$CANON_S" "$OLD_SHA")" "$CANON_S" "$DG_SHA")" "a stale SHA pin -> replace"
check replace "$(plan_action "$(printf '%s\n%s\n' "$CANON_S" '# drifted')" "$CANON_S" "$DG_SHA")" "drifted prose -> replace"
check noop    "$(plan_action "$CANON_S" "$CANON_S" "$DG_SHA")"                  "the canonical caller -> noop"

echo "PASS: caller plan — state detection, the wanted caller (SHA policy in every scope), install/replace/noop"
