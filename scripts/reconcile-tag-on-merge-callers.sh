#!/usr/bin/env bash
# reconcile-tag-on-merge-callers.sh — the read-only verifier of every repo's tag-on-merge caller.
#
# Every repo's `.github/workflows/tag-on-merge.yml` is a COPY of this repo's canonical
# template, installed at bootstrap. `install_tag_caller()` (bootstrap-repo-main.sh) returns
# early when the file exists ("already present — untouched"), so the bootstrap installs into
# NEW repos and cannot update an existing one. This script reports how each copy compares
# with the template.
#
#   verify  (READ-ONLY, idempotent) — report every repo's caller state. This is the script's
#   ONLY mode: a caller change lands as a pull request through the validator and the merge
#   queue, never as a write from this tool.
#
# THREE ORTHOGONAL QUESTIONS, reported as three columns (one merged number read as `0` on the
# question that matters):
#   pin   — is the copy still running the MUTABLE action pin (`@v7`)?  (T3 / Node 20)
#   prose — does it differ from the canonical template otherwise?      (template revision)
#   ref   — which ref does the copy pin the reusable workflow to?      (reusable-ref pin)
# A copy can be any combination of them.  Every copy freezes at whatever template revision is
# current at its bootstrap: the norm is pin and prose.
#
# Every repository carries the canonical caller: the org has one caller rule, and no
# repository decides its own. A copy that pins the reusable to a 40-hex SHA keeps that policy
# at the current opencharly/.github commit (`sha-current`) or is `sha-stale`; the verify report
# counts and lists both, and `want_content`/`plan_action`/`render_canonical` below state the
# caller policy as a pure decision table. The scope selects the POPULATION (targets or forks
# and their default branches), never a different caller policy.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib-org.sh
source "$HERE/lib-org.sh"

TEMPLATE="$HERE/../.github/workflows/tag-on-merge-dispatcher.yml"
CALLER_PATH=".github/workflows/tag-on-merge.yml"
USES_RE='^[[:space:]]*- uses: actions/github-script@.*$'
REUSABLE_RE='^[[:space:]]*uses: opencharly/\.github/\.github/workflows/tag-on-merge\.yml@[^[:space:]]+.*$'
SHA_RE='^[0-9a-f]{40}$'

# norm — blank the github-script line AND the reusable's ref, so the prose comparison is
# about PROSE. Whether a SHA-pinned ref is CURRENT is a separate question (ref_state).
norm() { printf '%s\n' "$1" | sed -E "s#$USES_RE#  - uses: PIN#; s#$REUSABLE_RE#  - uses: REUSABLE#"; }

# pin_state — PURE. mutable | pinned | no-uses | absent
pin_state() {
  local c="$1" pin
  [[ -z "$c" ]] && { echo absent; return 0; }
  [[ "$c" =~ actions/github-script@[^[:space:]]* ]] || { echo no-uses; return 0; }
  pin="${BASH_REMATCH[0]}"
  if [[ "$pin" =~ @[0-9a-f]{40} ]]; then echo pinned; else echo mutable; fi
}

# prose_state — PURE. identical | drifted | absent
prose_state() {
  local can="$1" inst="$2"
  [[ -z "$inst" ]] && { echo absent; return 0; }
  if [[ "$(norm "$can")" == "$(norm "$inst")" ]]; then echo identical; else echo drifted; fi
}

# reusable_ref — the ref on the line `uses: opencharly/.github/.../tag-on-merge.yml@<ref>`.
# Empty when there is no such line. awk scans the WHOLE text (no early `exit`, which would
# SIGPIPE the printf feeding it under `set -o pipefail`).
reusable_ref() {
  printf '%s\n' "$1" | awk '/uses: opencharly\/\.github\/\.github\/workflows\/tag-on-merge\.yml@/ {
    sub(/.*tag-on-merge\.yml@/, ""); sub(/[[:space:]].*/, ""); ref=$0
  } END { print ref }'
}

# ref_state <content> <current-dotgithub-sha> — main | sha-current | sha-stale | other | absent
ref_state() {
  local c="$1" sha="$2" ref
  [[ -z "$c" ]] && { echo absent; return 0; }
  ref="$(reusable_ref "$c")"
  case "$ref" in
    "")   echo other ;;
    main) echo main ;;
    *) if [[ "$ref" =~ $SHA_RE ]]; then
         [[ -n "$sha" && "$ref" == "$sha" ]] && echo sha-current || echo sha-stale
       else echo other; fi ;;
  esac
}

# ref_row <repo> <content> <sha> — PURE. A caller's ref state and the line the report lists it
# under, TAB-separated: `<state>\t<list-line>`. The list line is empty for main, sha-current and
# absent; sha-stale lists `[ref-sha-stale] <repo>`; other lists `[ref-other] <repo> (ref: <ref>)`.
ref_row() {
  local repo="$1" content="$2" sha="$3" state ref
  state="$(ref_state "$content" "$sha")"
  case "$state" in
    sha-stale) printf '%s\t[ref-sha-stale] %s\n' "$state" "$repo" ;;
    other) ref="$(reusable_ref "$content")"; printf '%s\t[ref-other]     %s (ref: %s)\n' "$state" "$repo" "$ref" ;;
    *) printf '%s\t\n' "$state" ;;
  esac
}

# ref_section <sha> <repos-nameref> <contents-nameref> — PURE. The COLUMN 3 block for the callers:
# its header, the five ref-state counts, and the stale and other list lines in input order.
ref_section() {
  local sha="$1" repo content state line i
  local -n repos="$2" contents="$3"
  local m=0 cur=0 stale=0 oth=0 abs=0
  local -a stale_list=() other_list=()
  for i in "${!repos[@]}"; do
    repo="${repos[$i]}"; content="${contents[$i]}"
    IFS=$'\t' read -r state line <<<"$(ref_row "$repo" "$content" "$sha")"
    case "$state" in
      main) m=$((m+1)) ;;
      sha-current) cur=$((cur+1)) ;;
      sha-stale) stale=$((stale+1)); stale_list+=("$line") ;;
      other) oth=$((oth+1)); other_list+=("$line") ;;
      absent) abs=$((abs+1)) ;;
    esac
  done
  echo "  COLUMN 3 — ref (the reusable-ref pin question)"
  echo "    ref-main                      : $m"
  echo "    ref-sha-current               : $cur"
  echo "    ref-sha-stale                 : $stale"
  echo "    ref-other                     : $oth"
  echo "    ref-absent (no caller)        : $abs"
  for line in "${stale_list[@]+"${stale_list[@]}"}"; do echo "  $line"; done
  for line in "${other_list[@]+"${other_list[@]}"}"; do echo "  $line"; done
}

# render_canonical <canonical> <sha> — the canonical caller with a policy repo's SHA pin.
# An empty <sha> leaves the canonical `@main` (the safe, mutable form).
render_canonical() {
  local can="$1" sha="$2"
  if [[ -z "$sha" ]]; then printf '%s\n' "$can"; return 0; fi
  printf '%s\n' "$can" | sed -E "s#(uses: opencharly/\.github/\.github/workflows/tag-on-merge\.yml)@[^[:space:]]+#\1@$sha#"
}

# want_content <content> <canonical> <dotgithub_sha> — the caller this repo SHOULD carry: the
# canonical template, rendered with the current dotgithub SHA when the copy pins the reusable to
# a SHA. PURE: no network, no repository.
want_content() {
  local content="$1" canonical="$2" sha="$3" ref
  ref="$(ref_state "$content" "$sha")"
  case "$ref" in
    sha-current|sha-stale)
      # A SHA-pinned copy whose current SHA could not be read is left UNCHANGED: converting the
      # pin to @main would silently drop the repo's pin policy (C5: no fallback). The caller has
      # already reported the failed read.
      if [[ -z "$sha" ]]; then printf '%s\n' "$content"; return 0; fi
      render_canonical "$canonical" "$sha" ;;
    *) printf '%s\n' "$canonical" ;;
  esac
}

# plan_action <content> <canonical> <dotgithub_sha> — PURE decision for one repo:
# install (no caller), replace (a caller that differs from want_content), or noop.
plan_action() {
  local content="$1" canonical="$2" sha="$3"
  if [[ -z "$content" ]]; then echo install; return 0; fi
  if [[ "$content" == "$(want_content "$content" "$canonical" "$sha")" ]]; then echo noop; else echo replace; fi
}

# filter_fork_rows lives in lib-org.sh (shared with sync-forks.sh, C4).

fetch_caller() {
  local repo="$1" ref="${2:-main}" b64
  if ! b64="$(gh api "repos/$ORG/$repo/contents/$CALLER_PATH?ref=$ref" --jq .content 2>/dev/null)"; then
    echo ""; return 0
  fi
  printf '%s' "$b64" | base64 -d 2>/dev/null || echo ""
}

show_how() { diff <(norm "$1") <(norm "$2") | grep -E '^[<>]' | head -4 | sed 's/^/        /' || true; }


# The allow-list narrows the report to a named few repos; empty means every discovered repo.
# `.github/workflows/reconcile-tag-on-merge-callers.yml` exposes it as its `repos` input.
main() {
  local mode="${1:-verify}"
  case "$mode" in verify) ;; *) echo "usage: $0 verify (read-only)" >&2; exit 2 ;; esac
  [[ -f "$TEMPLATE" ]] || { echo "missing canonical template: $TEMPLATE" >&2; exit 1; }
  local canonical; canonical="$(cat "$TEMPLATE")"
  local blob; blob="$(git -C "$HERE/.." rev-parse HEAD:.github/workflows/tag-on-merge-dispatcher.yml 2>/dev/null || true)"
  local sha; sha="$(git -C "$HERE/.." rev-parse HEAD 2>/dev/null || true)"
  SCOPE="${SCOPE:-targets}"
  case "$SCOPE" in targets|forks) ;; *) echo "SCOPE must be targets|forks" >&2; exit 2 ;; esac

  local rows raw
  if [[ "$SCOPE" == forks ]]; then
    rows="$(discover_forks)" || { echo "FATAL: discover_forks failed" >&2; exit 1; }
    rows="$(filter_fork_rows "$rows" "${RECONCILE_REPOS:-}")"
  else
    raw="$(discover_repos)" || { echo "FATAL: discover_repos failed" >&2; exit 1; }
    raw="$(printf '%s\n' "$raw" | select_repos "${RECONCILE_REPOS:-}")"
    rows="$(printf '%s\n' "$raw" | awk 'NF { print $0 "\tmain" }')"
  fi

  local m_pin=0 p_pin=0 n_pin=0 a_caller=0 prose_ok=0 prose_drift=0 both=0 neither=0
  local -a L_MUT=() L_DRIFT=() L_BOTH=() L_ABSENT=() REF_REPOS=() REF_CONTENTS=()
  local -A DEFAULTS=()
  local repo default content pin prose ref_block ref_issues
  while IFS=$'\t' read -r repo default; do
    [[ -z "$repo" ]] && continue
    default="${default:-main}"
    DEFAULTS["$repo"]="$default"
    # NEVER touch the SOURCE repo. Its `.github/workflows/tag-on-merge.yml` is the
    # REUSABLE workflow every caller invokes, not a copy of the caller template; writing
    # the template there replaces the reusable with a caller and breaks every
    # `uses: opencharly/.github/...@main` in the org (measured: opencharly/.github#294).
    if [[ "$repo" == "${SOURCE_REPO:-.github}" ]]; then
      echo "  skipped (the source repo holds the REUSABLE, not a caller): $repo"
      continue
    fi
    content="$(fetch_caller "$repo" "$default")"
    REF_REPOS+=("$repo"); REF_CONTENTS+=("$content")
    pin="$(pin_state "$content")"; prose="$(prose_state "$canonical" "$content")"
    case "$pin"  in mutable) m_pin=$((m_pin+1)); L_MUT+=("$repo") ;; pinned) p_pin=$((p_pin+1)) ;; no-uses) n_pin=$((n_pin+1)) ;; absent) a_caller=$((a_caller+1)); L_ABSENT+=("$repo") ;; esac
    case "$prose" in identical) prose_ok=$((prose_ok+1)) ;; drifted) prose_drift=$((prose_drift+1)); L_DRIFT+=("$repo") ;; esac
    [[ "$pin" == mutable && "$prose" == drifted ]] && { both=$((both+1)); L_BOTH+=("$repo"); }
    [[ "$pin" == pinned  && "$prose" == identical ]] && neither=$((neither+1))
  done <<<"$rows"
  ref_block="$(ref_section "$sha" REF_REPOS REF_CONTENTS)"
  ref_issues="$(awk '/^  \[ref-(sha-stale|other)\]/ { n++ } END { print n+0 }' <<<"$ref_block")"

  echo "reconcile-tag-on-merge-callers: mode=$mode scope=$SCOPE"
  echo "  canonical template : ${TEMPLATE#"$HERE/../"}  (blob ${blob:0:12})"
  echo "  canonical pin      : $(grep -m1 -oE 'actions/github-script@[^ ]*' "$TEMPLATE")"
  echo "  canonical reusable : $(grep -m1 -oE 'tag-on-merge\.yml@[^ ]*' "$TEMPLATE")  (checked-out commit ${sha:-unreadable})"
  echo "  repos examined     : $(printf '%s\n' "$rows" | sed '/^$/d' | wc -l)"
  echo "  repos allow-list   : ${RECONCILE_REPOS:-<all discovered>}"
  echo
  echo "  COLUMN 1 — pin (the T3 / Node-20 question)"
  echo "    pin-mutable (still unpinned)  : $m_pin"
  echo "    pin-pinned  (immutable)       : $p_pin"
  echo "    pin-no-uses (no such step)    : $n_pin"
  echo "    caller-absent                 : $a_caller"
  echo "  COLUMN 2 — prose (the template-revision question)"
  echo "    prose-canonical               : $prose_ok"
  echo "    prose-drifted                 : $prose_drift"
  printf '%s\n' "$ref_block"
  echo "  BOTH (mutable pin AND drifted prose) : $both"
  echo "  NEITHER (pinned pin AND canonical prose) : $neither"
  echo
  if [[ "$SCOPE" == forks ]]; then
    local arch
    arch="$(discover_archived_forks)" || { echo "FATAL: discover_archived_forks failed" >&2; exit 1; }
    echo "  could-not-see (archived forks) : $(printf '%s\n' "$arch" | sed '/^$/d' | wc -l)"
    while IFS= read -r repo; do [[ -n "$repo" ]] && echo "    [archived-fork] $repo"; done <<<"$arch"
  else
    local excludes_raw
    excludes_raw="$(discover_excludes)" || { echo "FATAL: discover_excludes failed" >&2; exit 1; }
    echo "  could-not-see (excluded by discover_repos — archived, fork, non-main default): $(printf '%s\n' "$excludes_raw" | sed '/^$/d' | wc -l)"
    while IFS= read -r repo; do [[ -n "$repo" ]] && echo "    [could-not-see] $repo"; done <<<"$excludes_raw"
  fi
  echo
  for repo in "${L_MUT[@]+"${L_MUT[@]}"}"; do echo "  [pin-mutable]  $repo"; done
  for repo in "${L_BOTH[@]+"${L_BOTH[@]}"}"; do echo "  [both]         $repo"; done
  for repo in "${L_DRIFT[@]+"${L_DRIFT[@]}"}"; do
    echo "  [prose-drifted] $repo"
    show_how "$canonical" "$(fetch_caller "$repo" "${DEFAULTS[$repo]:-main}")"
  done
  for repo in "${L_ABSENT[@]+"${L_ABSENT[@]}"}"; do echo "  [caller-absent] $repo"; done
  if (( m_pin + prose_drift + a_caller + ref_issues > 0 )); then
    echo
    echo "  (read-only. Drift is reported as debt; a caller change lands by pull request through"
    echo "   the validator and the merge queue. The scope selects the population.)"
  fi
}
if [[ "${1:-}" == "--source-only" ]]; then return 0 2>/dev/null || exit 0; fi
main "$@"
