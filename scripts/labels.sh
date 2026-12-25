#!/usr/bin/env bash
# labels.sh — the ONE org-wide issue-label taxonomy tool (opencharly/opencharly#1238).
#
# The taxonomy lives in labels/taxonomy.json (closed labels on the axes it declares:
# category, type and basis, required and single; requires, optional and multi-valued) and labels/category-rules.json (generic path/action evidence; no
# repository names and no repo→category defaults). This script owns every
# mechanical operation: sync, shards, audit, classify, apply, migrate, validate, retire, render,
# verify-close, sample and explain. There is NO fallback label: an issue that cannot be decided is
# under-specified or split, never stamped with a guess.
#
# Usage:
#   bash scripts/labels.sh sync       [--org] [--repo <name>]... [--repos "<a b>"] [--dry-run]
#   bash scripts/labels.sh shards     --size N [--repos "<a b>"]
#   bash scripts/labels.sh audit      [--org] [--repo ...] [--state open|closed|all] [--issue <owner/repo#N>] [--apply]
#                                     [--strict] [--json] [--close-pass] [--dry-run]
#                                     (--apply also rewrites a form-filed body into HOP's issue
#                                      template once its label answers are labels)
#   bash scripts/labels.sh classify   [--org] [--repo ...] [--state open] [--out FILE]
#   bash scripts/labels.sh apply      --from FILE [--dry-run] [--replace-axis AXIS]...
#   bash scripts/labels.sh migrate    [--from OLD --to NEW | --all] [--org] [--repo ...] [--repos "..."] [--dry-run]
#   bash scripts/labels.sh validate   [--design DESIGN.md]
#   bash scripts/labels.sh retire     [--org] [--repo ...] [--after-backfill] [--snapshot-out FILE] [--dry-run]
#   bash scripts/labels.sh render     [--out FILE]
#   bash scripts/labels.sh verify-close <owner/repo#pr> <owner/repo#issue>
#   bash scripts/labels.sh sample     [--n 20] [--out FILE] [--from FILE] [--record] [--set NAME] [--revision REV]
#   bash scripts/labels.sh explain    <owner/repo#issue>
#
# A quota refusal is the one named class (api_error_class 4): the run stops paying for
# doomed calls, prints the unevaluated set once, and exits 1 with a runnable retry line.
# A permission refusal (class 5) aborts with the required App permission, and a refused
# token (class 6) ends the run at once. A repo name is DATA: it travels in the
# environment/allow-list, never inside a command's text.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=scripts/lib-org.sh
. "$HERE/lib-org.sh"

readonly SPEC="$ROOT/labels/taxonomy.json"
readonly RULES="$ROOT/labels/category-rules.json"
readonly USED="$ROOT/labels/cold-reader-used.json"
# HOP's issue notice (HOP.md section 12) and the four sections of its issue template.
readonly HOP_NOTICE='All comments on this issue should use [HOP](https://github.com/opencharly/opencharly/blob/main/HOP.md).'
readonly HOP_SECTIONS='Problem statement|Root cause analysis|Spike|Remedies'

die()  { printf 'labels: FAIL — %s\n' "$*" >&2; exit 1; }
warn() { printf 'labels: %s\n' "$*" >&2; }
say()  { printf '%s\n' "$*"; }

need() { command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"; }

validate_spec() {
  need jq
  need gh
  jq -e . "$SPEC" >/dev/null 2>&1 || die "taxonomy.json is not valid JSON"
  jq -e . "$RULES" >/dev/null 2>&1 || die "category-rules.json is not valid JSON"
  local bad dup
  bad="$(jq -r '(.axes | map(.name)) as $axes | .labels[] | select(.axis as $a | $axes | index($a) | not) | .name' "$SPEC")"
  [[ -z "$bad" ]] || die "label on an axis taxonomy.json does not declare: $bad"
  bad="$(jq -r '.labels[] | select((.description | length) > 100) | .name' "$SPEC")"
  [[ -z "$bad" ]] || die "label description over GitHub's 100-char limit: $bad"
  dup="$(jq -r '.labels[].name' "$SPEC" | sort | uniq -d)"
  [[ -z "$dup" ]] || die "duplicate label name: $dup"
  # A bare value names exactly one axis. Without this gate a type value and a basis
  # value could share a bare word, and a query on that word would be ambiguous. The one
  # exception is a pair of axes that DECLARES it shares values (`shares_values_with`):
  # both name the same closed word in two roles (hive:podman is the work, requires:podman
  # the proof's host), and every query names the full axis:value.
  local collision
  collision="$(jq -r '
    ([.axes[] | .name as $a | (.shares_values_with // [])[] | [$a, .] | sort]) as $shared
    | [.labels[] | {axis, value: (.name | split(":")[1])}]
    | group_by(.value)
    | map(select((map(.axis) | unique) as $ax | ($ax | length) > 1 and (($ax | length) != 2 or ($shared | index([$ax]) == null))))
    | .[] | "\(.[0].value) (axes: \((map(.axis) | unique | join(", "))))"
  ' "$SPEC")"
  [[ -z "$collision" ]] || die "cross-axis value collision: $collision"
  # A label's test is its shared test, where it names one, with the label's own text: a full
  # test under `remedy`, whose cases come first, and the label's own facts under every other. An axis
  # that lists shared_tests has a label name one of them, so a label never stands with its facts
  # alone. Under a shared test that says <ID>, the label's test is that id.
  bad="$(jq -r '(.labels[] | {name, test}), (.shared_tests // {} | to_entries[] | {name: "shared_tests.\(.key)", test: .value})
    | select((.test | type) != "string" or (.test | test("\\S") | not)) | .name' "$SPEC")"
  [[ -z "$bad" ]] || die "no test text: $bad"
  bad="$(jq -r '(.shared_tests // {}) as $s | (.axes | map({key: .name, value: .shared_tests}) | from_entries) as $of
    | .labels[] | select(.shared_test as $t
        | (has("shared_test") and (($t | type) != "string" or ($s | has($t) | not))) or ($of[.axis] != null and ($of[.axis] | index($t) == null)))
    | "\(.name) names \(.shared_test // "none")"' "$SPEC")"
  [[ -z "$bad" ]] || die "label without a shared test of its axis: $bad"
  bad="$(jq -r '([.labels[].shared_test // empty] | unique) as $used
    | ((.shared_tests // {} | keys[]), (.axes[].shared_tests // [])[])
    | select(. as $k | $used | index($k) | not)' "$SPEC")"
  [[ -z "$bad" ]] || die "shared test no label uses: $bad"
  bad="$(jq -r '(.shared_tests // {}) as $s | .labels[] | (.name | split(":")[1]) as $v
    | (($s[.shared_test // ""] // "") | contains("<ID>")) as $by_id
    | select($by_id != (.test == ($v | ascii_upcase) or "distro-" + .test == $v)) | "\(.name): \(.test[0:60])"' "$SPEC")"
  [[ -z "$bad" ]] || die "a label's test is its id exactly where its shared test says <ID>: $bad"
  bad="$(jq -r '.labels[] | (.name | split(":")[1]) as $v
    | select((.shared_test == "target" and (.test | test("^The (distro|container engine|VM backend|substrate) \($v) \\(spec/schema/[a-z_]+\\.cue [#_A-Za-z]+\\)\\. Dedicated repositories: [a-z0-9, -]+\\.\\z") | not))
        or (.shared_test == "area" and (.test | test("^((Repositories|Sections|Way-of-working surfaces): ([^.]|\\.(?!\\s|\\z))+\\.( |\\z))+\\z") | not))) | .name' "$SPEC")"
  [[ -z "$bad" ]] || die "a hive's test holds more or other than its own facts: $bad"
  bad="$(jq -r '[.labels[] | select(.shared_test | IN(null, "remedy")) | (.name | split(":")[1] | split("-")[-1]) as $v
      | {name, text: (.test | split($v) | join("<ID>"))}]
    | group_by(.text)[] | select(length > 2) | map(.name) | join(", ")' "$SPEC")"
  [[ -z "$bad" ]] || die "one test written out per label (state it once in shared_tests): $bad"
  # Every label's name starts with its declared axis.
  bad="$(jq -r '.labels[] | select((.name | split(":")[0]) != .axis) | .name' "$SPEC")"
  [[ -z "$bad" ]] || die "label name does not start with its axis: $bad"
  # renames[] maps one current label to another on the same axis, and records it retired.
  bad="$(jq -r '. as $root | $root.renames[]? | . as $r
    | select((.from|type)!="string" or (.to|type)!="string"
        or (.from|length)==0 or (.to|length)==0 or .from==.to
        or ((.from|split(":")[0]) != (.to|split(":")[0])))
    | "\($r.from // "?") -> \($r.to // "?")"' "$SPEC")"
  [[ -z "$bad" ]] || die "invalid rename (one axis, two different names required): $bad"
  local names_json
  names_json="$(spec_names | jq -R . | jq -s .)"
  bad="$(jq -r --argjson names "$names_json" '. as $root | $root.renames[]? | . as $r
    | select((($names | index($r.to)) == null)
        or ([$root.retired[]? | select(.name == $r.from and .replacement == $r.to)] | length) == 0)
    | "\($r.from) -> \($r.to)"' "$SPEC")"
  [[ -z "$bad" ]] || die "rename target is not current or has no matching retired entry: $bad"
  local a
  while IFS= read -r a; do
    [[ "$(jq -r --arg a "$a" '[.labels[] | select(.axis == $a)] | length' "$SPEC")" -ge 2 ]] \
      || die "axis '$a' must have at least two values"
    [[ "$(jq -c --arg a "$a" '[.labels[] | select(.axis == $a) | .name]' "$SPEC")" == "$(jq -c --arg k "${a}_values" '.issue_form[$k]' "$SPEC")" ]] \
      || die "issue_form.${a}_values must list exactly the labels of axis '$a', in order"
  done < <(spec_axes)
}

# gh_call <outvar> <gh args...> — run gh, capture stdout; return 0 on success, else the
# api_error_class (2 = issues disabled, 3 = absent, 4 = quota, 5 = permission, 1 = other). The class names the
# cause once; every verb owns its bookkeeping. A refused token (class 6) ends the run here, in
# every verb: no later call can succeed, and every verb is idempotent, so the remedy is to run
# the same repositories again with a fresh token.
gh_call() {
  local __outvar="$1"; shift
  local __err __out __rc __cls
  __err="$(mktemp)"
  __out="$(gh "$@" 2>"$__err")"; __rc=$?
  if [[ $__rc -eq 0 ]]; then rm -f "$__err"; printf -v "$__outvar" '%s' "$__out"; return 0; fi
  api_error_class "$__err"; __cls=$?
  if [[ "$__cls" == "6" ]]; then
    cat "$__err" >&2; rm -f "$__err"
    die "the token was refused (HTTP 401): it expired or was revoked, so every later call is refused too — run the same repositories again with a fresh token"
  fi
  [[ "$__cls" == "1" || "$__cls" == "5" ]] && cat "$__err" >&2
  rm -f "$__err"
  return "$__cls"
}

# handle_api_class <verb> <repo> <rc> — the ONE quota/permission/absent policy for
# every read and write. 4 = quota (the caller stops and prints the retry set);
# 5 = permission (abort with the required permission); 3 = absent; 2 = the repo has
# GitHub issues DISABLED (a property, not a failure — the caller treats it as "no
# issues"); 1 = other. The cause is named ONCE; the caller owns the bookkeeping.
handle_api_class() {
  local verb="$1" repo="$2" rc="$3"
  case "$rc" in
    4) warn "API RATE LIMITED at $repo — every later repo is NOT evaluated"; return 4 ;;
    5) die "$verb: permission denied at $repo — the token needs issues: write" ;;
    3) warn "$verb: absent: $repo"; return 3 ;;
    2) return 2 ;;  # the caller names it once; it is a property, not a failure
    *) warn "$verb: request failed: $repo"; return 1 ;;
  esac
}

# split_item <owner/repo#N> — sets ITEM_REPO and ITEM_NUM.
split_item() {
  local raw="${1:-}"
  [[ "$raw" == *#* ]] || die "malformed item '$raw' — want owner/repo#N"
  ITEM_REPO="${raw%%#*}"; ITEM_REPO="${ITEM_REPO##*/}"
  ITEM_NUM="${raw##*#}"
  [[ -n "$ITEM_REPO" && "$ITEM_NUM" =~ ^[0-9]+$ ]] || die "malformed item '$raw'"
}

# active_repos [allow-list] — every non-archived repo (forks included), filtered by the
# space/comma allow-list. Archived repos are read-only and cannot be written.
active_repos() {
  local allow="${1:-${LABELS_REPOS:-}}" rows
  rows="$(discover_all)" || return 1
  printf '%s\n' "$rows" | awk -F'\t' '$2 == "false" { print $1 }' | sort | select_repos "$allow"
}

# The axes the taxonomy declares, and the ones every issue must carry. Sync, audit, form
# application and render iterate these, so an axis is added in taxonomy.json; a per-axis
# proposer (classify, explain) is added beside it only when the axis should be proposed.
spec_axes()          { jq -r '.axes[].name' "$SPEC"; }
spec_required_axes() { jq -r '.axes[] | select(.required) | .name' "$SPEC"; }
spec_single_axes()   { jq -r '.axes[] | select(.single) | .name' "$SPEC"; }
# The form heading of an axis: its name, capitalised (category -> Category).
axis_heading()       { printf '%s%s' "$(tr '[:lower:]' '[:upper:]' <<<"${1:0:1}")" "${1:1}"; }

spec_labels_tsv() { jq -r '.labels[] | [.name, .axis, .color, .description] | @tsv' "$SPEC"; }
spec_names()     { jq -r '.labels[].name' "$SPEC"; }
spec_axis_names(){ jq -r --arg a "$1" '.labels[] | select(.axis == $a) | .name' "$SPEC"; }
retired_tsv()    { jq -r '.retired[] | [.name, (.replacement // ""), .reason] | @tsv' "$SPEC"; }

valid_axis_value() {
  local axis="$1" value="$2"
  # Here-string, NOT a pipeline: `grep -q` exits early and `printf` would take
  # SIGPIPE, which `set -o pipefail` turns into a false "not a taxonomy value"
  # (measured: 12 of 248 valid rows failed the apply nondeterministically).
  grep -qxF "$value" <<<"$(spec_axis_names "$axis")"
}

# map_path_category <path> — the first matching generic path rule, or nothing. The
# repository name is NOT an input: every category is available in every repository.
map_path_category() {
  local path="$1" g c
  while IFS=$'\t' read -r g c; do
    [[ -z "$g" ]] && continue
    # shellcheck disable=SC2053
    if [[ "$path" == $g ]]; then printf '%s\n' "$c"; return 0; fi
  done < <(jq -r '.path_rules[] | [.glob, .category] | @tsv' "$RULES")
}

# action_hits <body> — the generic keyword categories the body matches, one per line.
action_hits() {
  local body="$1" cat kw
  while IFS=$'\t' read -r cat kw; do
    [[ -z "$cat" ]] && continue
    if grep -qiF -- "$kw" <<<"$body"; then printf '%s\n' "$cat"; fi
  done < <(jq -r '.action_keywords | to_entries[] | .key as $c | .value[] | [$c, .] | @tsv' "$RULES") | sort -u
}

# extract_paths <text> — the path-like tokens the issue says the remedy will touch.
extract_paths() {
  # A Markdown heading is the form's own field label, never a path the issue names.
  grep -vE '^[[:space:]]*#{1,6}[[:space:]]' <<<"$1" | grep -oE '`[^`]+`|[A-Za-z0-9_.-]+/[A-Za-z0-9_./*-]+|[A-Za-z0-9_.-]+\.(go|cue|md|ya?ml|sh|ts|mjs|py|json)|Containerfile[^[:space:]]*' \
    | tr -d '`' \
    | sed -E 's/[),.;:]+$//' \
    | grep -vE '#|^[a-z]+://|^\.\.\.$|^[0-9]+$' \
    | sort -u
}

# propose_category <body> — one category, or ? when the evidence is split/absent.
# Paths first; only when no path decides, the generic action keywords. The repository
# name is NEVER consulted, so a new or future repository needs no rule change.
propose_category() {
  local body="$1" p c uniq actions given
  given="$(form_value "$body" Category)"
  case "$given" in
    category:runtime|category:delivery|category:verification|category:experience|category:governance|category:hygiene)
      printf '%s\n' "${given#category:}"; return 0 ;;
  esac
  local -a cats=()
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    c="$(map_path_category "$p")"
    [[ -n "$c" ]] && cats+=("$c")
  done < <(extract_paths "$body")
  if [[ ${#cats[@]} -gt 0 ]]; then
    uniq="$(printf '%s\n' "${cats[@]}" | sort -u)"
    if [[ "$(printf '%s\n' "$uniq" | wc -l)" -eq 1 ]]; then printf '%s\n' "$uniq"; return 0; fi
    printf '?\n'; return 0
  fi
  actions="$(action_hits "$body")"
  if [[ -n "$actions" ]]; then
    if [[ "$(printf '%s\n' "$actions" | wc -l)" -eq 1 ]]; then printf '%s\n' "$actions"; return 0; fi
  fi
  printf '?\n'
}

# propose_type <repo> <body> — the mechanical type signals, or ? when nothing decides.
propose_type() {
  local body="$1" paths="$2" p all_prose=1 all_spec=1 given
  given="$(form_value "$body" Type)"
  case "$given" in
    type:fix|type:repo|type:feat|type:decision|type:spec|type:docs|type:chore)
      printf '%s\n' "${given#type:}"; return 0 ;;
  esac
  if [[ -z "$paths" ]]; then all_prose=0; all_spec=0; fi
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    if [[ "$p" != *.md && "$p" != .agents/skills/* && "$p" != */.agents/skills/* && "$p" != docs/* && "$p" != marketplace/* ]]; then all_prose=0; fi
    if [[ "$p" != spec/schema/* ]]; then all_spec=0; fi
  done <<<"$paths"
  if grep -qiE 'DESIGN\.(md|cue)|design/|Amend DESIGN|DESIGN decision|D-[A-Z]+-[0-9]+' <<<"$body" \
     && grep -qiE 'amend|add|decision|change' <<<"$body" \
     && ! grep -qiE 'violat|conform|implement' <<<"$body"; then printf 'decision\n'; return 0; fi
  if grep -qiE 'new (repo|repository)|create (a|the) (repo|repository)|gh repo create' <<<"$body"; then printf 'repo\n'; return 0; fi
  if [[ "$all_prose" -eq 1 && -n "$paths" ]]; then
    if grep -qiE 'contradict|violat|stale|wrong|incorrect|does not match|disagree' <<<"$body" \
       && grep -qiE 'AGENTS|DESIGN|schema' <<<"$body"; then printf 'fix\n'; return 0; fi
    printf 'docs\n'; return 0
  fi
  if [[ "$all_spec" -eq 1 && -n "$paths" ]]; then printf 'spec\n'; return 0; fi
  if grep -qiE 'golangci|lint|go mod|pin|deps?|dependency|cleanup|refactor|dead code|typo' <<<"$body" \
     && ! grep -qiE 'FAIL|error:|fails|regression|broken|exit [1-9]|violat' <<<"$body"; then printf 'chore\n'; return 0; fi
  if grep -qiE 'FAIL|error:|fails|failed|regression|broken|exit [1-9]|violat|silently|missing|not found|crash|panic' <<<"$body"; then
    printf 'fix\n'; return 0
  fi
  if grep -qiE 'add|support|implement|new |introduce|feature|enable' <<<"$body"; then printf 'feat\n'; return 0; fi
  printf '?\n'
}

# form_value <body> <heading> — the strict first value after `### <heading>`; empty if
# absent. The issue form is the source; free text is never read as an answer. A heading
# quoted inside a ``` fence is evidence (a pasted log), never an answer.
form_value() {
  awk -v h="### $2" '
    /^[[:space:]]*```/ { fence = !fence; next }
    !fence && $0 == h { inb = 1; next }
    inb {
      if (!fence && $0 ~ /^[[:space:]]*$/) next
      print
      exit
    }
  ' <<<"$1"
}

# form_values <body> <heading> — every answer value of a multi-select field. GitHub renders a
# `multiple: true` dropdown comma-separated on ONE line; split on commas and newlines, and
# stop at the next `### ` heading so an empty optional answer does not leak the next field.
# A heading inside a ``` fence is evidence, not the next field.
form_values() {
  awk -v h="### $2" '
    /^[[:space:]]*```/ { fence = !fence; next }
    !fence && $0 == h { inb=1; next }
    inb && !fence && /^### / { exit }
    inb && !fence { print }
  ' <<<"$1" | tr -d '\r' | tr ',' '\n' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | sed '/^$/d'
}

# axis_headings — every declared axis's form heading, `|`-separated, in the taxonomy's order.
axis_headings() { spec_axes | while IFS= read -r a; do axis_heading "$a"; printf '\n'; done | paste -sd '|' -; }

# form_has_axis_answers <body> — true when an UNFENCED line is exactly the `### ` heading of a
# declared axis. A `### Category` quoted inside a ``` block is evidence, never an answer.
form_has_axis_answers() {
  awk -v axes="$(axis_headings)" '
    BEGIN { n = split(axes, a, "|"); for (i = 1; i <= n; i++) axis["### " a[i]] = 1 }
    { l = $0; sub(/\r$/, "", l) }
    l ~ /^[[:space:]]*```/ { fence = !fence; next }
    !fence && (l in axis) { found = 1; exit }
    END { exit found ? 0 : 1 }
  ' <<<"$1"
}

# form_to_hop <body> <filer-login> — the body a form-filed issue keeps once the audit has
# applied its label answers: an `ISSUE` message in HOP's issue template (HOP.md sections 2 and
# 12), written by the umbrella's `cli.ts build ISSUE --from <the filer's slug>` ($HOP_CLI), so
# the one writer of a HOP message writes it. Every declared axis's answer block leaves (from its
# exact `### <Axis>` heading to the next heading); HOP's four `### ` section headings become
# `## `; a section left as `_No response_` leaves, and so does a line the filer left as the
# form prefilled it (a field's `value_lines`, trailing blanks aside); HOP's notice is appended
# when the body lacks it. A heading inside a ``` fence is content and survives. Idempotent: an
# `ISSUE` message prints unchanged.
form_to_hop() {
  local out slug
  if [[ "$(head -n 1 <<<"$1")" == "## ISSUE" ]]; then printf '%s\n' "$1"; return 0; fi
  [[ -n "${HOP_CLI:-}" && -s "$HOP_CLI" ]] || die "form_to_hop: HOP_CLI must name the umbrella's scripts/gh/cli.ts"
  slug="$(node "$HOP_CLI" slug "$2")" || die "form_to_hop: no slug can be written for the filer '$2'"
  out="$(awk -v axes="$(axis_headings)" -v sections="$HOP_SECTIONS" \
    -v prefill="$(jq -r '[.issue_form.fields[].value_lines // [] | .[]] | join("\u001f")' "$SPEC")" '
    BEGIN {
      n = split(axes, a, "|"); for (i = 1; i <= n; i++) axis["### " a[i]] = 1
      n = split(prefill, p, "\037"); for (i = 1; i <= n; i++) unchanged[p[i]] = 1
      n = split(sections, s, "|"); for (i = 1; i <= n; i++) { hop["### " s[i]] = s[i]; hop["## " s[i]] = s[i] }
    }
    # A held section prints unless its only content is the empty answer of the form.
    function flush() {
      if (held != "" && !(content == 1 && empty == 1)) printf "%s", held
      held = ""; content = 0; empty = 0; holding = 0
    }
    {
      l = $0; sub(/\r$/, "", l)
      if (l ~ /^[[:space:]]*```/) fence = !fence
      else if (!fence && l ~ /^#{1,6}[[:space:]]/) {
        skip = 0
        flush()
        if (l in axis) { skip = 1; next }
        if (l in hop) { holding = 1; held = "## " hop[l] "\n"; next }
      }
      if (skip) next
      t = l; sub(/[[:space:]]+$/, "", t)
      if (!fence && (t in unchanged)) next
      if (holding) {
        held = held $0 "\n"
        if (l !~ /^[[:space:]]*$/) { content++; if (l == "_No response_") empty = 1 }
        next
      }
      print
    }
    END { flush() }
  ' <<<"$1")"
  if ! grep -qxF "$HOP_NOTICE" <<<"$out"; then
    out="$(printf '%s\n\n---\n\n%s' "$out" "$HOP_NOTICE")"
  fi
  node "$HOP_CLI" build ISSUE --from "$slug" --body-file <(printf '%s\n' "$out")
}

# ---------------------------------------------------------------------------
# shards — the selected non-archived repos, in sync's order, cut into lists of at most N, as
# one JSON array of space-separated lists: the matrix label-sync.yml runs, one job and one
# token per list, so a sync's length never exceeds one token's life.
# ---------------------------------------------------------------------------
cmd_shards() {
  local size="" allow="" rows flag
  while (($#)); do
    case "$1" in
      --size)  shift; [[ $# -gt 0 ]] || die "--size needs a value"; size="$1" ;;
      --repo|--repos) flag="$1"; shift; [[ $# -gt 0 ]] || die "$flag needs a value"; allow+=" $1" ;;
      *) die "shards: unknown flag '$1'" ;;
    esac
    shift
  done
  [[ "$size" =~ ^[1-9][0-9]*$ ]] || die "shards: --size must be a positive integer, got '$size'"
  rows="$(active_repos "$allow")" || die "shards: repo discovery failed"
  [[ -n "$rows" ]] || die "shards: no repository selected"
  printf '%s\n' "$rows" | sed '/^$/d' | jq -Rsc --argjson n "$size" '
    split("\n") | map(select(length > 0))
    | [range(0; length; $n) as $i | .[$i:$i + $n] | join(" ")]'
}

# ---------------------------------------------------------------------------
# sync — create/update the taxonomy's labels in every selected non-archived repo.
# ---------------------------------------------------------------------------
cmd_sync() {
  local dry=0 allow="" repo rc out out2 name axis color desc found ecolor edesc
  local created=0 updated=0 unchanged=0 failed=0
  local -a L_FAILED=() L_UNEVAL=()
  local RATE_LIMITED=0
  while (($#)); do
    case "$1" in
      --org) ;;
      --repo)  shift; [[ $# -gt 0 ]] || die "--repo needs a value"; allow+=" $1" ;;
      --repos) shift; [[ $# -gt 0 ]] || die "--repos needs a value"; allow+=" $1" ;;
      --dry-run) dry=1 ;;
      *) die "sync: unknown flag '$1'" ;;
    esac
    shift
  done
  local rows
  rows="$(active_repos "$allow")" || die "sync: repo discovery failed"
  while IFS= read -r repo; do
    [[ -z "$repo" ]] && continue
    if [[ $RATE_LIMITED -eq 1 ]]; then L_UNEVAL+=("$repo"); continue; fi
    gh_call out api --paginate "repos/$ORG/$repo/labels?per_page=100" --jq '.[] | [.name, .color, .description] | @tsv'
    rc=$?
    case $rc in
      0) ;;
      4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED at $repo — every later repo is NOT evaluated"; continue ;;
      5) die "sync: permission denied at $repo — the token needs issues: write" ;;
      *) failed=$((failed + 1)); L_FAILED+=("$repo"); warn "labels unreadable: $repo"; continue ;;
    esac
    while IFS=$'\t' read -r name axis color desc; do
      [[ -z "$name" ]] && continue
      found="$(printf '%s\n' "$out" | awk -F'\t' -v n="$name" '$1 == n { print; exit }')"
      if [[ -z "$found" ]]; then
        if [[ $dry -eq 1 ]]; then
          say "PLAN CREATE $repo $name"
        else
          gh_call out2 label create "$name" -R "$ORG/$repo" --color "$color" --description "$desc"; rc=$?
          case $rc in
            0) created=$((created + 1)) ;;
            5) die "sync: permission denied creating $name in $repo — the token needs issues: write" ;;
            4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED creating $name in $repo"; break ;;
            *) failed=$((failed + 1)); L_FAILED+=("$repo"); warn "label create failed: $repo $name"; break ;;
          esac
        fi
      else
        ecolor="$(cut -f2 <<<"$found")"
        edesc="$(cut -f3- <<<"$found")"
        if [[ "$ecolor" != "$color" || "$edesc" != "$desc" ]]; then
          if [[ $dry -eq 1 ]]; then
            say "PLAN UPDATE $repo $name"
          else
            gh_call out2 label edit "$name" -R "$ORG/$repo" --color "$color" --description "$desc"; rc=$?
            case $rc in
              0) updated=$((updated + 1)) ;;
              5) die "sync: permission denied editing $name in $repo — the token needs issues: write" ;;
              4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED editing $name in $repo"; break ;;
              *) failed=$((failed + 1)); L_FAILED+=("$repo"); warn "label edit failed: $repo $name"; break ;;
            esac
          fi
        else
          unchanged=$((unchanged + 1))
        fi
      fi
    done < <(spec_labels_tsv)
  done <<<"$rows"
  say "sync: mode=$([[ $dry -eq 1 ]] && echo plan || echo apply) created=$created updated=$updated unchanged=$unchanged failed=$failed"
  [[ ${#L_FAILED[@]} -gt 0 ]] && say "  FAILED: ${L_FAILED[*]}"
  if [[ ${#L_UNEVAL[@]} -gt 0 ]]; then
    say "  NOT EVALUATED (${#L_UNEVAL[@]}): ${L_UNEVAL[*]}"
    say "  retry with : LABELS_REPOS=\"${L_UNEVAL[*]}\" bash scripts/labels.sh sync"
    exit 1
  fi
  [[ $failed -eq 0 ]] || exit 1
  return 0
}

# ---------------------------------------------------------------------------
# audit — report missing/multi/forbidden/unknown labels; optionally map form answers.
# ---------------------------------------------------------------------------
cmd_audit() {
  local state=open apply=0 strict=0 json=0 close_pass=0 ignore_retired=0 allow="" repo rc out out2 line cls
  local number title body newbody l
  local only_item="" only_repo="" only_num=""
  local issues=0 findings=0 missing=0 multi=0 forbidden=0 unknown_n=0 applied=0 stripped=0 failed=0
  while (($#)); do
    case "$1" in
      --org) ;;
      --repo)  shift; allow+=" ${1:-}" ;;
      --repos) shift; allow+=" ${1:-}" ;;
      --state) shift; state="${1:-open}" ;;
      --issue) shift; only_item="${1:?audit: --issue needs owner/repo#N}" ;;
      --apply) apply=1 ;;
      --strict) strict=1 ;;
      --json) json=1 ;;
      --close-pass) close_pass=1 ;;
      --ignore-retired) ignore_retired=1 ;;
      --dry-run) ;;   # audit writes only with --apply; accepted so a runbook can always pass it
      *) die "audit: unknown flag '$1'" ;;
    esac
    shift
  done
  [[ "$state" =~ ^(open|closed|all)$ ]] || die "audit: --state must be open|closed|all"
  local rows
  rows="$(active_repos "$allow")" || die "audit: repo discovery failed"
  if [[ -n "$only_item" ]]; then
    split_item "$only_item"
    only_repo="$ITEM_REPO"; only_num="$ITEM_NUM"; state=all
    rows="$(printf '%s\n' "$rows" | grep -Fx "$only_repo" || true)"
    [[ -n "$rows" ]] || die "audit: --issue repo '$only_repo' is not an active repo"
  fi
  local RATE_LIMITED=0
  local -a L_UNEVAL=()
  local spec_all; spec_all="$(spec_names)"
  local forb_prefixes; forb_prefixes="$(jq -r '.forbidden_prefixes[]' "$SPEC")"
  local retired_names; retired_names="$(jq -r '.retired[].name' "$SPEC")"
  local axes; axes="$(spec_axes)"
  local required_axes; required_axes="$(spec_required_axes)"
  local single_axes; single_axes="$(spec_single_axes)"
  while IFS= read -r repo; do
    [[ -z "$repo" ]] && continue
    if [[ $RATE_LIMITED -eq 1 ]]; then L_UNEVAL+=("$repo"); continue; fi
    gh_call out api --paginate "repos/$ORG/$repo/issues?state=$state&per_page=100" \
      --jq '.[] | select(.pull_request == null) | {number, title, body, user: .user.login, labels: [.labels[].name]} | @json'
    rc=$?
    case $rc in
      0) ;;
      4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED at $repo — every later repo is NOT evaluated"; continue ;;
      5) die "audit: permission denied at $repo — the token needs issues: read" ;;
      *) failed=$((failed + 1)); warn "issues unreadable: $repo"; continue ;;
    esac
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      number="$(jq -r '.number' <<<"$line")"
      [[ -n "$only_num" && "$number" != "$only_num" ]] && continue
      issues=$((issues + 1))
      title="$(jq -r '.title' <<<"$line")"
      body="$(jq -r '.body // ""' <<<"$line")"
      local -a axl=() unknown=() forbidden_labels=()
      local applied_here=0
      while IFS= read -r l; do
        [[ -z "$l" ]] && continue
        local pref hit=0
        while IFS= read -r pref; do
          [[ -z "$pref" ]] && continue
          if [[ "$l" == "$pref"* ]]; then hit=1; break; fi
        done <<<"$forb_prefixes"
        if [[ $hit -eq 1 ]]; then forbidden_labels+=("$l"); continue; fi
        if grep -qxF "$l" <<<"$retired_names"; then
          [[ $ignore_retired -eq 1 ]] || unknown+=("$l")
        elif grep -qxF "${l%%:*}" <<<"$axes" && [[ "$l" == *:* ]]; then
          if valid_axis_value "${l%%:*}" "$l"; then axl+=("$l"); else unknown+=("$l"); fi
        elif ! grep -qxF "$l" <<<"$spec_all"; then
          unknown+=("$l")
        fi
      done < <(jq -r '.labels[]?' <<<"$line")
      # Per axis: apply the form's own answer (--apply). A single-valued axis takes its one
      # answer; a multi-valued axis takes every selected value not already present. Then
      # count a required axis with no value and a SINGLE axis with more than one.
      local miss=0 mult=0 ax n v stop=0 single=0
      local -a adds=() add_values=()
      while IFS= read -r ax; do
        [[ -z "$ax" ]] && continue
        single=0; grep -qxF "$ax" <<<"$single_axes" && single=1
        n=0; for l in "${axl[@]}"; do [[ "$l" == "$ax:"* ]] && n=$((n + 1)); done
        local bad_on_axis=0
        for l in "${unknown[@]}" "${forbidden_labels[@]}"; do [[ "$l" == "$ax:"* ]] && bad_on_axis=1; done
        if [[ $apply -eq 1 && $bad_on_axis -eq 0 ]]; then
          if [[ $single -eq 1 ]]; then
            if [[ $n -eq 0 ]]; then
              v="$(form_value "$body" "$(axis_heading "$ax")")"
              if [[ -n "$v" ]] && valid_axis_value "$ax" "$v"; then
                # REST, as cmd_apply: `gh issue edit` goes through GraphQL and its shared quota.
                gh_call out2 api -X POST "repos/$ORG/$repo/issues/$number/labels" -f "labels[]=$v"; rc=$?
                case $rc in
                  0) axl+=("$v"); n=1; applied=$((applied + 1)); applied_here=$((applied_here + 1)) ;;
                  5) die "audit: permission denied at $repo#$number — the token needs issues: write" ;;
                  4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED applying $v at $repo#$number"; stop=1; break ;;
                  *) failed=$((failed + 1)); warn "apply failed: $repo#$number $v" ;;
                esac
              fi
            fi
          else
            adds=(); add_values=()
            while IFS= read -r v; do
              [[ -z "$v" ]] && continue
              valid_axis_value "$ax" "$v" || continue
              local seen=0
              for l in "${axl[@]}" "${add_values[@]}"; do [[ "$l" == "$v" ]] && seen=1; done
              [[ $seen -eq 1 ]] && continue
              adds+=(-f "labels[]=$v"); add_values+=("$v")
            done < <(form_values "$body" "$(axis_heading "$ax")")
            if [[ ${#adds[@]} -gt 0 ]]; then
              gh_call out2 api -X POST "repos/$ORG/$repo/issues/$number/labels" "${adds[@]}"; rc=$?
              case $rc in
                0) for v in "${add_values[@]}"; do axl+=("$v"); n=$((n + 1)); applied=$((applied + 1)); applied_here=$((applied_here + 1)); done ;;
                5) die "audit: permission denied at $repo#$number — the token needs issues: write" ;;
                4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED applying $ax at $repo#$number"; stop=1; break ;;
                *) failed=$((failed + 1)); warn "apply failed: $repo#$number $ax" ;;
              esac
            fi
          fi
        fi
        [[ $n -eq 0 ]] && grep -qxF "$ax" <<<"$required_axes" && miss=$((miss + 1))
        [[ $single -eq 1 && $n -gt 1 ]] && mult=$((mult + 1))
      done <<<"$axes"
      # The form's label answers are now labels. Remove them from the body so a filed issue
      # never repeats what its labels say — but only when THIS run applied one (no mass
      # rewrite of historical issues) and every axis is complete and valid (the strip is
      # lossy: the label becomes the only record).
      if [[ $stop -eq 0 && $apply -eq 1 && $applied_here -gt 0 && $miss -eq 0 && $mult -eq 0 && ${#forbidden_labels[@]} -eq 0 && ${#unknown[@]} -eq 0 ]] && form_has_axis_answers "$body"; then
        newbody="$(form_to_hop "$body" "$(jq -r '.user // ""' <<<"$line")")"
        if [[ "$newbody" != "$body" ]]; then
          gh_call out2 api "repos/$ORG/$repo/issues/$number" --jq '.body // ""'; rc=$?
          case $rc in
            0)
              if [[ "$out2" != "$body" ]]; then
                warn "strip skipped at $repo#$number — the body changed during the audit"
              else
                printf '%s' "$newbody" | gh_call out2 api -X PATCH "repos/$ORG/$repo/issues/$number" -F body=@- --silent; rc=$?
                case $rc in
                  0) stripped=$((stripped + 1)) ;;
                  5) die "audit: permission denied at $repo#$number — the token needs issues: write" ;;
                  4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED stripping $repo#$number"; stop=1 ;;
                  *) failed=$((failed + 1)); warn "body strip failed: $repo#$number" ;;
                esac
              fi ;;
            4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED reading $repo#$number"; stop=1 ;;
            5) die "audit: permission denied reading $repo#$number — the token needs issues: read" ;;
            *) warn "strip skipped at $repo#$number — cannot re-read the body" ;;
          esac
        fi
      fi
      [[ $stop -eq 1 ]] && break
      if [[ $miss -gt 0 || $mult -gt 0 || ${#forbidden_labels[@]} -gt 0 || ${#unknown[@]} -gt 0 ]]; then
        findings=$((findings + 1))
        [[ $miss -gt 0 ]] && missing=$((missing + 1))
        [[ $mult -gt 0 ]] && multi=$((multi + 1))
        [[ ${#forbidden_labels[@]} -gt 0 ]] && forbidden=$((forbidden + 1))
        [[ ${#unknown[@]} -gt 0 ]] && unknown_n=$((unknown_n + 1))
        if [[ $json -eq 1 ]]; then
          jq -cn --arg repo "$ORG/$repo" --argjson issue "$number" --arg title "$title" \
            --argjson missing_axes "$miss" --argjson multi_axes "$mult" \
            --argjson categories "$(printf '%s\n' "${axl[@]}" | jq -R . | jq -s 'map(select(startswith("category:")))')" \
            --argjson types "$(printf '%s\n' "${axl[@]}" | jq -R . | jq -s 'map(select(startswith("type:")))')" \
            --argjson bases "$(printf '%s\n' "${axl[@]}" | jq -R . | jq -s 'map(select(startswith("basis:")))')" \
            --argjson forbidden "$(printf '%s\n' "${forbidden_labels[@]}" | jq -R . | jq -s 'map(select(. != ""))')" \
            --argjson unknown "$(printf '%s\n' "${unknown[@]}" | jq -R . | jq -s 'map(select(. != ""))')" \
            '{repo:$repo, issue:$issue, title:$title, missing_axes:$missing_axes, multi_axes:$multi_axes, categories:$categories, types:$types, bases:$bases, forbidden:$forbidden, unknown:$unknown}'
        else
          say "FINDING $ORG/$repo#$number missing=$miss multi=$mult forbidden=${forbidden_labels[*]:-} unknown=${unknown[*]:-} — $title"
        fi
      fi
    done <<<"$out"
  done <<<"$rows"
  if [[ $close_pass -eq 1 ]]; then
    local merged cutoff vrc
    while IFS= read -r repo; do
      [[ -z "$repo" ]] && continue
      if [[ $RATE_LIMITED -eq 1 ]]; then L_UNEVAL+=("$repo"); continue; fi
      gh_call merged api --paginate "repos/$ORG/$repo/pulls?state=closed&sort=updated&direction=desc&per_page=100" \
        --jq '.[] | select(.merged_at != null) | [.number, .merged_at, .title, .body] | @tsv'; rc=$?
      if [[ $rc -ne 0 ]]; then
        handle_api_class audit "$repo" "$rc"; cls=$?
        [[ $cls -eq 4 ]] && { RATE_LIMITED=1; L_UNEVAL+=("$repo"); break; }
        continue
      fi
      cutoff="$(date -u -d '7 days ago' +%Y-%m-%dT%H:%M:%SZ)"
      while IFS=$'\t' read -r pnum pmerged ptitle pbody; do
        [[ -z "$pnum" || "$pmerged" < "$cutoff" ]] && continue
        while IFS= read -r closes; do
          [[ -z "$closes" ]] && continue
          local inum="${closes##*#}"
          verify_close_one "$ORG/$repo#$pnum" "$ORG/$repo#$inum"; vrc=$?
          case $vrc in
            0) ;;
            4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); break 2 ;;
            *)
              findings=$((findings + 1))
              [[ $json -eq 1 ]] && jq -cn --arg pr "$ORG/$repo#$pnum" --arg issue "$ORG/$repo#$inum" '{repo:($pr|split("#")[0]), pr:($pr|split("#")[1]|tonumber), issue:($issue|split("#")[1]|tonumber), kind:"close-mismatch"}' ;;
          esac
        done < <(grep -oiE '(closes|fixes|resolves)[[:space:]]+#[0-9]+' <<<"$pbody" | grep -oE '#[0-9]+' | tr -d '#')
      done <<<"$merged"
    done <<<"$rows"
  fi
  say "audit: repos=$(printf '%s\n' "$rows" | sed '/^$/d' | wc -l) issues=$issues findings=$findings missing=$missing multi=$multi forbidden=$forbidden unknown=$unknown_n applied=$applied stripped=$stripped failed=$failed"
  [[ ${#L_UNEVAL[@]} -gt 0 ]] && { say "  NOT EVALUATED (${#L_UNEVAL[@]}): ${L_UNEVAL[*]}"; say "  retry with : LABELS_REPOS=\"${L_UNEVAL[*]}\" bash scripts/labels.sh audit --state $state"; exit 1; }
  [[ $failed -eq 0 ]] || exit 1
  [[ $strict -eq 1 && $findings -gt 0 ]] && exit 1
  return 0
}

# existing_axis_label <issue-json> <axis> — the issue's current label on that axis, or
# empty. A non-canonical value is NOT returned (the caller proposes ? and a reviewer fixes
# it): classify must never re-add a legacy spelling as if it were the closed set.
existing_axis_label() {
  jq -r --arg p "${2}:" '[.labels[]? | select(startswith($p))] | .[0] // ""' <<<"$1"
}

# ---------------------------------------------------------------------------
# classify — propose category/type/basis per open issue, with evidence. Never applies.
# ---------------------------------------------------------------------------
cmd_classify() {
  local state=open allow="" out_file="-" repo rc out line number title body cls
  while (($#)); do
    case "$1" in
      --org) ;;
      --repo)  shift; allow+=" ${1:-}" ;;
      --repos) shift; allow+=" ${1:-}" ;;
      --state) shift; state="${1:-open}" ;;
      --out) shift; out_file="${1:--}" ;;
      *) die "classify: unknown flag '$1'" ;;
    esac
    shift
  done
  local rows; rows="$(active_repos "$allow")" || die "classify: repo discovery failed"
  local tmp; tmp="$(mktemp)"
  printf 'repo\tissue\tcategory\ttype\tbasis\tconfidence\tevidence\ttitle\n' > "$tmp"
  local RATE_LIMITED=0
  local -a L_UNEVAL=()
  while IFS= read -r repo; do
    [[ -z "$repo" ]] && continue
    if [[ $RATE_LIMITED -eq 1 ]]; then L_UNEVAL+=("$repo"); continue; fi
    gh_call out api --paginate "repos/$ORG/$repo/issues?state=$state&per_page=100" \
      --jq '.[] | select(.pull_request == null) | {number, title, body, labels: [.labels[].name]} | @json'
    rc=$?
    if [[ $rc -ne 0 ]]; then
      handle_api_class classify "$repo" "$rc"; cls=$?
      case $cls in
        4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); continue ;;
        *) continue ;;
      esac
    fi
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      number="$(jq -r '.number' <<<"$line")"
      title="$(jq -r '.title' <<<"$line")"
      body="$(jq -r '.body // ""' <<<"$line")"
      local paths cat typ bas conf ev p cat_lab typ_lab bas_lab cur decided lab
      paths="$(extract_paths "$body")"
      cat="$(propose_category "$body")"
      typ="$(propose_type "$body" "$paths")"
      bas="$(propose_basis "$body")"
      # Each axis keeps the issue's EXISTING closed value when it has one; only a missing
      # axis is proposed. A legacy spelling yields ? so apply never re-adds it.
      cur="$(existing_axis_label "$line" category)"
      if [[ -n "$cur" ]]; then
        if valid_axis_value category "$cur"; then cat_lab="$cur"; else cat_lab="?"; fi
      else cat_lab="$cat"; [[ "$cat" != "?" ]] && cat_lab="category:$cat"; fi
      cur="$(existing_axis_label "$line" type)"
      if [[ -n "$cur" ]]; then
        if valid_axis_value type "$cur"; then typ_lab="$cur"; else typ_lab="?"; fi
      else typ_lab="$typ"; [[ "$typ" != "?" ]] && typ_lab="type:$typ"; fi
      cur="$(existing_axis_label "$line" basis)"
      if [[ -n "$cur" ]]; then
        if valid_axis_value basis "$cur"; then bas_lab="$cur"; else bas_lab="?"; fi
      else bas_lab="$bas"; [[ "$bas" != "?" ]] && bas_lab="basis:$bas"; fi
      ev="paths=$(printf '%s' "$paths" | tr '\n' ',' | sed 's/,$//'); actions=$(action_hits "$body" | tr '\n' ',' | sed 's/,$//')"
      decided=0; for lab in "$cat_lab" "$typ_lab" "$bas_lab"; do [[ "$lab" != "?" ]] && decided=$((decided + 1)); done
      if [[ $decided -eq 3 ]]; then conf=high; elif [[ $decided -gt 0 ]]; then conf=medium; else conf=low; fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$repo" "$number" "$cat_lab" "$typ_lab" "$bas_lab" "$conf" "$ev" "$title" >> "$tmp"
    done <<<"$out"
  done <<<"$rows"
  if [[ ${#L_UNEVAL[@]} -gt 0 ]]; then
    rm -f "$tmp"
    say "classify: NOT EVALUATED (${#L_UNEVAL[@]}): ${L_UNEVAL[*]}"
    say "  retry with : LABELS_REPOS=\"${L_UNEVAL[*]}\" bash scripts/labels.sh classify --state $state"
    exit 1
  fi
  if [[ "$out_file" == "-" ]]; then cat "$tmp"; else cp "$tmp" "$out_file"; say "classify: wrote $out_file"; fi
  rm -f "$tmp"
}

# ---------------------------------------------------------------------------
# apply — add the reviewed labels from a classify TSV. With --replace-axis, remove every
# other value on that axis first, so a reviewed reclassification leaves exactly one value.
# Idempotent; skips ?.
# ---------------------------------------------------------------------------
cmd_apply() {
  local from="" dry=0 replace_axes="" rc header
  while (($#)); do
    case "$1" in
      --from) shift; from="${1:-}" ;;
      --replace-axis) shift; replace_axes+=" ${1:-}" ;;
      --dry-run) dry=1 ;;
      *) die "apply: unknown flag '$1'" ;;
    esac
    shift
  done
  [[ -n "$from" && -f "$from" ]] || die "apply: --from FILE is required"
  local -a repl=() cur=() rm=()
  local ax want l
  for ax in $replace_axes; do
    grep -qxF "$ax" <<<"$(spec_axes)" || die "apply: --replace-axis '$ax' is not a taxonomy axis"
    grep -qxF "$ax" <<<"$(spec_single_axes)" || die "apply: --replace-axis '$ax' is multi-valued; a reclassification never removes values on a multi axis"
    repl+=("$ax")
  done
  local applied=0 skipped=0 failed=0 repo issue cat typ bas curjson out2 enc_l
  local expected=$'repo\tissue\tcategory\ttype\tbasis\tconfidence\tevidence\ttitle'
  IFS= read -r header < "$from"
  [[ "$header" == "$expected" ]] || die "apply: --from FILE must be the classify TSV header '$expected' (got '$header')"
  while IFS=$'\t' read -r repo issue cat typ bas _; do
    [[ -z "$repo" || "$repo" == "repo" ]] && continue
    if [[ "$cat" == "?" || "$typ" == "?" || "$bas" == "?" || -z "$cat" || -z "$typ" || -z "$bas" ]]; then
      skipped=$((skipped + 1)); continue
    fi
    if ! valid_axis_value category "$cat" || ! valid_axis_value type "$typ" || ! valid_axis_value basis "$bas"; then
      warn "apply: not a taxonomy value: $repo#$issue $cat $typ $bas"; failed=$((failed + 1)); continue
    fi
    rm=()
    if [[ ${#repl[@]} -gt 0 ]]; then
      gh_call curjson api "repos/$ORG/$repo/issues/$issue" --jq '.labels[].name'; rc=$?
      case $rc in
        0) ;;
        5) die "apply: permission denied at $repo#$issue — the token needs issues: read" ;;
        4) warn "API RATE LIMITED at $repo#$issue — the quota is exhausted; stop and retry this set"; exit 1 ;;
        *) failed=$((failed + 1)); warn "apply: cannot read labels at $repo#$issue"; continue ;;
      esac
      cur=(); while IFS= read -r l; do [[ -n "$l" ]] && cur+=("$l"); done <<<"$curjson"
      for ax in "${repl[@]}"; do
        case "$ax" in category) want="$cat" ;; type) want="$typ" ;; basis) want="$bas" ;; esac
        for l in "${cur[@]}"; do
          [[ "$l" == "$ax:"* && "$l" != "$want" ]] && rm+=("$l")
        done
      done
    fi
    if [[ $dry -eq 1 ]]; then
      say "PLAN $repo#$issue $cat $typ $bas${rm[*]:+ remove=${rm[*]}}"
    else
      # The label endpoints are REST. `gh issue edit` reads and mutates through GraphQL,
      # whose shared quota a 255-row wave exhausts; the read, the add and the remove here
      # all stay on the REST class the migration runbook names.
      gh_call out2 api -X POST "repos/$ORG/$repo/issues/$issue/labels" \
        -f "labels[]=$cat" -f "labels[]=$typ" -f "labels[]=$bas"; rc=$?
      case $rc in
        0) ;;
        4) warn "API RATE LIMITED at $repo#$issue — the quota is exhausted; stop and retry this set"; exit 1 ;;
        5) die "apply: permission denied at $repo#$issue — the token needs issues: write" ;;
        *) failed=$((failed + 1)); warn "apply failed: $repo#$issue"; continue ;;
      esac
      for l in "${rm[@]}"; do
        enc_l="$(jq -rn --arg s "$l" '$s|@uri')"
        gh_call out2 api -X DELETE "repos/$ORG/$repo/issues/$issue/labels/$enc_l"; rc=$?
        case $rc in
          0) ;;
          4) warn "API RATE LIMITED at $repo#$issue — the quota is exhausted; stop and retry this set"; exit 1 ;;
          5) die "apply: permission denied at $repo#$issue — the token needs issues: write" ;;
          *) failed=$((failed + 1)); warn "remove failed: $repo#$issue $l"; continue 2 ;;
        esac
      done
      applied=$((applied + 1))
    fi
  done < "$from"
  say "apply: applied=$applied skipped=$skipped failed=$failed"
  [[ $failed -eq 0 ]] || exit 1
}

# ---------------------------------------------------------------------------
# migrate — rename a label in place, preserving every issue/PR association; when both
# names exist, move every carrier then delete the old label. --all reads renames[].
# ---------------------------------------------------------------------------
cmd_migrate() {
  local allow="" dry=0 all=0 from="" to="" repo rc out out2 cls num kind stop f t i
  local renamed=0 backfilled=0 deleted=0 absent=0 failed=0
  while (($#)); do
    case "$1" in
      --org) ;;
      --repo)  shift; allow+=" ${1:-}" ;;
      --repos) shift; allow+=" ${1:-}" ;;
      --from)  shift; from="${1:-}" ;;
      --to)    shift; to="${1:-}" ;;
      --all)   all=1 ;;
      --dry-run) dry=1 ;;
      *) die "migrate: unknown flag '$1'" ;;
    esac
    shift
  done
  local -a pairs=()
  if [[ $all -eq 1 ]]; then
    [[ -z "$from$to" ]] || die "migrate: --all reads renames[]; do not combine it with --from/--to"
    while IFS=$'\t' read -r f t; do
      [[ -z "$f" ]] && continue
      pairs+=("$f" "$t")
    done < <(jq -r '.renames[]? | [.from, .to] | @tsv' "$SPEC")
  else
    [[ -n "$from" && -n "$to" ]] || die "migrate: pass --from <old> --to <new> or --all"
    pairs+=("$from" "$to")
  fi
  ((${#pairs[@]} > 0)) || die "migrate: the taxonomy declares no renames[] entry"
  for ((i=0; i<${#pairs[@]}; i+=2)); do
    f="${pairs[i]}"; t="${pairs[i+1]}"
    [[ "${f%%:*}" == "${t%%:*}" ]] || die "migrate: $f -> $t crosses axes"
    grep -qxF "$t" <<<"$(spec_names)" || die "migrate: '$t' is not a current label"
    jq -e --arg f "$f" --arg t "$t" '.retired[] | select(.name == $f and .replacement == $t)' "$SPEC" >/dev/null \
      || die "migrate: retired[] does not map $f -> $t"
  done
  local rows; rows="$(active_repos "$allow")" || die "migrate: repo discovery failed"
  local RATE_LIMITED=0
  local -a L_UNEVAL=()
  while IFS= read -r repo; do
    [[ -z "$repo" ]] && continue
    if [[ $RATE_LIMITED -eq 1 ]]; then L_UNEVAL+=("$repo"); continue; fi
    gh_call out api --paginate "repos/$ORG/$repo/labels?per_page=100" --jq '.[].name'; rc=$?
    case $rc in
      0) ;;
      4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED at $repo — later repos NOT evaluated"; continue ;;
      5) die "migrate: permission denied at $repo — the token needs issues: write" ;;
      *) failed=$((failed + 1)); warn "labels unreadable: $repo"; continue ;;
    esac
    for ((i=0; i<${#pairs[@]}; i+=2)); do
      f="${pairs[i]}"; t="${pairs[i+1]}"; stop=0
      if ! grep -qxF "$f" <<<"$out"; then absent=$((absent + 1)); say "migrate: $repo $f absent"; continue; fi
      if ! grep -qxF "$t" <<<"$out"; then
        if [[ $dry -eq 1 ]]; then
          say "PLAN RENAME $repo $f -> $t"
        else
          gh_call out2 label edit "$f" -R "$ORG/$repo" --name "$t"; rc=$?
          case $rc in
            0) renamed=$((renamed + 1)) ;;
            4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED renaming $f in $repo"; stop=1; break ;;
            5) die "migrate: permission denied at $repo — the token needs issues: write" ;;
            *) failed=$((failed + 1)); warn "rename failed: $repo $f -> $t" ;;
          esac
        fi
        [[ $stop -eq 1 ]] && break
        continue
      fi
      # Both names exist: move every carrier (open/closed, issue/PR), then delete the old.
      local enc_f; enc_f="$(jq -rn --arg s "$f" '$s|@uri')"
      gh_call out2 api --paginate "repos/$ORG/$repo/issues?state=all&labels=$enc_f&per_page=100" \
        --jq '.[] | [.number, (if .pull_request then "pr" else "issue" end)] | @tsv'; rc=$?
      case $rc in
        0) ;;
        4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED listing $f carriers in $repo"; stop=1; break ;;
        5) die "migrate: permission denied at $repo — the token needs issues: write" ;;
        *) failed=$((failed + 1)); warn "carriers unreadable: $repo $f"; continue ;;
      esac
      while IFS=$'\t' read -r num kind; do
        [[ -z "$num" ]] && continue
        if [[ $dry -eq 1 ]]; then
          say "PLAN BACKFILL $repo #$num $kind $f -> $t"; backfilled=$((backfilled + 1)); continue
        fi
        gh_call out2 api -X POST "repos/$ORG/$repo/issues/$num/labels" -f "labels[]=$t"; rc=$?
        case $rc in
          0) ;;
          4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED adding $t at $repo#$num"; stop=1; break ;;
          5) die "migrate: permission denied at $repo#$num — the token needs issues: write" ;;
          *) failed=$((failed + 1)); warn "add failed: $repo#$num $t"; continue ;;
        esac
        gh_call out2 api -X DELETE "repos/$ORG/$repo/issues/$num/labels/$enc_f"; rc=$?
        case $rc in
          0) backfilled=$((backfilled + 1)) ;;
          4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED removing $f at $repo#$num"; stop=1; break ;;
          5) die "migrate: permission denied at $repo#$num — the token needs issues: write" ;;
          *) failed=$((failed + 1)); warn "remove failed: $repo#$num $f" ;;
        esac
      done <<<"$out2"
      [[ $stop -eq 1 ]] && break
      if [[ $dry -eq 1 ]]; then
        say "PLAN DELETE $repo $f"
      else
        gh_call out2 label delete "$f" -R "$ORG/$repo" --yes; rc=$?
        case $rc in
          0) deleted=$((deleted + 1)) ;;
          3) absent=$((absent + 1)) ;;
          4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED deleting $f in $repo"; stop=1; break ;;
          5) die "migrate: permission denied deleting $f in $repo — the token needs issues: write" ;;
          *) failed=$((failed + 1)); warn "delete failed: $repo $f" ;;
        esac
      fi
      [[ $stop -eq 1 ]] && break
    done
  done <<<"$rows"
  say "migrate: mode=$([[ $dry -eq 1 ]] && echo plan || echo apply) renamed=$renamed backfilled=$backfilled deleted=$deleted absent=$absent failed=$failed"
  [[ ${#L_UNEVAL[@]} -gt 0 ]] && { say "  NOT EVALUATED (${#L_UNEVAL[@]}): ${L_UNEVAL[*]}"; say "  retry with : LABELS_REPOS=\"${L_UNEVAL[*]}\" bash scripts/labels.sh migrate --all $([[ $dry -eq 1 ]] && echo --dry-run)"; exit 1; }
  [[ $failed -eq 0 ]] || exit 1
}

# ---------------------------------------------------------------------------
# retire — snapshot, then delete the retired labels (after the backfill).
# ---------------------------------------------------------------------------
cmd_retire() {
  local allow="" after=0 snapshot="${TMPDIR:-/tmp}/opencharly-labels-retired-snapshot.tsv" dry=0 repo rc out name repl cls
  local deleted=0 absent=0 failed=0 carries=0
  while (($#)); do
    case "$1" in
      --org) ;;
      --repo)  shift; allow+=" ${1:-}" ;;
      --repos) shift; allow+=" ${1:-}" ;;
      --after-backfill) after=1 ;;
      --snapshot-out) shift; snapshot="${1:-$snapshot}" ;;
      --dry-run) dry=1 ;;
      *) die "retire: unknown flag '$1'" ;;
    esac
    shift
  done
  if [[ $after -eq 1 ]]; then
    if ! ( cmd_audit --org --state open --strict --ignore-retired ) >/dev/null 2>&1; then
      die "retire: audit still reports findings — finish the backfill (no fallback label exists)"
    fi
  fi
  local rows; rows="$(active_repos "$allow")" || die "retire: repo discovery failed"
  printf 'repo\tname\tcolor\tdescription\n' > "$snapshot"
  local RATE_LIMITED=0
  local -a L_UNEVAL=()
  while IFS= read -r repo; do
    [[ -z "$repo" ]] && continue
    if [[ $RATE_LIMITED -eq 1 ]]; then L_UNEVAL+=("$repo"); continue; fi
    gh_call out api --paginate "repos/$ORG/$repo/labels?per_page=100" --jq '.[] | [.name, .color, .description] | @tsv'
    rc=$?
    case $rc in
      0) ;;
      4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED at $repo — later repos NOT evaluated"; continue ;;
      5) die "retire: permission denied at $repo — the token needs issues: write" ;;
      *) failed=$((failed + 1)); warn "labels unreadable: $repo"; continue ;;
    esac
    while IFS=$'\t' read -r name color desc; do
      printf '%s\t%s\t%s\t%s\n' "$repo" "$name" "$color" "$desc" >> "$snapshot"
    done <<<"$out"
    local issues_disabled_noted=0
    while IFS=$'\t' read -r name repl _; do
      [[ -z "$name" ]] && continue
      if ! awk -F'\t' -v n="$name" '$1 == n { found=1 } END { exit !found }' <<<"$out"; then absent=$((absent + 1)); continue; fi
      local count="" cnt=""
      gh_call cnt issue list -R "$ORG/$repo" --label "$name" --state open --limit 1000 --json number --jq 'length' 2>/dev/null; rc=$?
      if [[ $rc -ne 0 ]]; then
        handle_api_class retire "$repo" "$rc"; cls=$?
        case $cls in
          4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); break 2 ;;
          2) count=0; if [[ $issues_disabled_noted -eq 0 ]]; then say "retire: $repo has issues disabled — carrier counts are 0"; issues_disabled_noted=1; fi ;;
          *) count=0 ;;
        esac
      else
        count="$cnt"
      fi
      if [[ -n "$count" ]]; then carries=$((carries + count)); fi
      if [[ $dry -eq 1 ]]; then
        say "PLAN DELETE $repo $name (open issues carrying it: ${count:-?})"
      else
        gh_call out2 label delete "$name" -R "$ORG/$repo" --yes; rc=$?
        case $rc in
          0) deleted=$((deleted + 1)) ;;
          3) absent=$((absent + 1)) ;;
          5) die "retire: permission denied deleting $name in $repo — the token needs issues: write" ;;
          4) RATE_LIMITED=1; L_UNEVAL+=("$repo"); warn "API RATE LIMITED deleting $name in $repo"; break ;;
          *) failed=$((failed + 1)); warn "delete failed: $repo $name" ;;
        esac
      fi
    done < <(retired_tsv)
  done <<<"$rows"
  say "retire: mode=$([[ $dry -eq 1 ]] && echo plan || echo apply) deleted=$deleted absent=$absent open_carriers=$carries failed=$failed snapshot=$snapshot"
  [[ ${#L_UNEVAL[@]} -gt 0 ]] && { say "  NOT EVALUATED (${#L_UNEVAL[@]}): ${L_UNEVAL[*]}"; say "  retry with : LABELS_REPOS=\"${L_UNEVAL[*]}\" bash scripts/labels.sh retire --dry-run"; exit 1; }
  [[ $failed -eq 0 ]] || exit 1
}

# ---------------------------------------------------------------------------
# render — emit the org issue form from the spec. No static fallback labels.
# ---------------------------------------------------------------------------
cmd_render() {
  local out="$ROOT/.github/ISSUE_TEMPLATE/issue.yml"
  while (($#)); do
    case "$1" in
      --out) shift; out="${1:-}" ;;
      *) die "render: unknown flag '$1'" ;;
    esac
    shift
  done
  mkdir -p "$(dirname "$out")"
  # The required axes read "one category, one type and one basis"; an optional axis is named
  # separately so the form never claims exactly one: "at most one" when it is single-valued,
  # "any number of" when it is multi-valued.
  local axes_phrase optional_phrase labels_section
  axes_phrase="$(spec_axes | while IFS= read -r a; do
      [[ "$(jq -r --arg a "$a" '.axes[] | select(.name == $a) | .required' "$SPEC")" == true ]] && printf 'one %s\n' "$a"
    done | paste -sd ',' - | sed -E 's/,([^,]*)$/ and \1/; s/,/, /g')"
  optional_phrase="$(spec_axes | while IFS= read -r a; do
      jq -r --arg a "$a" '.axes[] | select(.name == $a and .required == false) | if .single then "at most one \(.name)" else "any number of \(.name)" end' "$SPEC"
    done | paste -sd ',' - | sed -E 's/,([^,]*)$/ and \1/; s/,/, /g')"
  labels_section="$(jq -r '.issue_form.labels_section' "$SPEC")"
  {
    printf 'name: Issue\n'
    printf "description: File an org-wide issue in HOP's issue template - the problem statement, and the root cause analysis, spike and remedies the filer already has - carrying exactly %s%s.\n" "$axes_phrase" "${optional_phrase:+, and optionally $optional_phrase}"
    printf 'title: "[issue] "\n'
    printf 'labels: []\n'
    printf 'body:\n'
    printf '  - type: markdown\n'
    printf '    attributes:\n'
    printf '      value: |\n'
    printf "        This form writes HOP's issue template (HOP.md section 12). The problem statement is required; fill the root cause analysis, the spike and the remedies only when you already have something to put in them. Everything learned after filing goes on the thread, as HOP messages. Every issue carries exactly %s.%s There is no fallback: if the evidence does not decide, improve the issue or split it.\n" "$axes_phrase" "${optional_phrase:+ It may also carry $optional_phrase.}"
    # HOP's sections, in the taxonomy's order: the Problem statement, the Root cause analysis,
    # the Spike and the Remedies. GitHub submits a field's label as its `### ` heading, an
    # empty field as `_No response_`, and drops every markdown block; `audit --apply` turns
    # that body into HOP's template (form_to_hop).
    local field id kind required
    while IFS= read -r field; do
      id="$(jq -r '.id' <<<"$field")"
      kind="$(jq -r '.kind' <<<"$field")"
      required="$(jq -r '.required' <<<"$field")"
      printf '  - type: %s\n' "$kind"
      printf '    id: %s\n' "$id"
      printf '    attributes:\n'
      # @json gives a YAML double-quoted scalar: a label, a description or an option may carry
      # `: ` or `**`, either of which breaks an unquoted plain scalar. The axis dropdowns below
      # quote their descriptions the same way.
      printf '      label: %s\n' "$(jq -r '.label|@json' <<<"$field")"
      printf '      description: %s\n' "$(jq -r '.description // ""|@json' <<<"$field")"
      if [[ "$kind" == dropdown ]]; then
        printf '      options:\n'
        jq -r '.options[] | "        - " + (.|@json)' <<<"$field"
      fi
      if jq -e 'has("value_lines")' <<<"$field" >/dev/null; then
        printf '      value: |\n'
        jq -r '.value_lines[]' <<<"$field" | sed 's/^/        /'
      fi
      printf '    validations:\n'
      printf '      required: %s\n' "$required"
    done < <(jq -c '.issue_form.fields[]' "$SPEC")
    # The label axes LAST: their answers are the labels, and `audit --apply` removes them from
    # the body once they are labels, so a filed issue never repeats its labels.
    printf '  - type: markdown\n'
    printf '    attributes:\n'
    printf '      value: |\n'
    printf '        ## %s\n' "$labels_section"
    # One dropdown per declared axis, in the taxonomy's order: a new axis is a taxonomy edit.
    local axis
    while IFS= read -r axis; do
      printf '  - type: dropdown\n'
      printf '    id: %s\n' "$axis"
      printf '    attributes:\n'
      printf '      label: %s\n' "$(axis_heading "$axis")"
      printf '      description: %s\n' "$(jq -r --arg a "$axis" '.axes[] | select(.name == $a) | .form_description // "" | @json' "$SPEC")"
      [[ "$(jq -r --arg a "$axis" '.axes[] | select(.name == $a) | .single' "$SPEC")" == false ]] && printf '      multiple: true\n'
      printf '      options:\n'
      jq -r --arg a "$axis" '.issue_form[$a + "_values"][] | "        - " + .' "$SPEC"
      printf '    validations:\n'
      printf '      required: %s\n' "$(jq -r --arg a "$axis" '.axes[] | select(.name == $a) | .required' "$SPEC")"
    done < <(spec_axes)
  } > "$out"
  say "render: wrote $out"
}

# propose_basis <body> — why the issue exists; ? when the text does not decide. The form's
# own answer wins; then the body's own words. A D-id is evidence, not a basis: it corroborates
# behavior, request or debt. Explicit debt/gap words are matched before behavior so a
# design-debt issue is not read as a live defect.
propose_basis() {
  local body="$1" given
  given="$(form_value "$body" Basis)"
  case "$given" in
    basis:rulebook|basis:outdated|basis:behavior|basis:request|basis:debt)
      printf '%s' "${given#basis:}"; return 0 ;;
  esac
  if grep -qiE 'design debt|non-conforming|did not touch|untouched|pre-existing|filed from|has no |lacks|no DESIGN|undesigned|not DESIGN|duplicat|dead code|legacy|cleanup|refactor|untested|missing coverage|coverage gap|pin wave|dependency wave' <<<"$body"; then
    printf 'debt'; return 0
  fi
  if grep -qiE 'DESIGN\.(md|cue)|design/[a-z-]+\.tsv' <<<"$body" \
     && grep -qiE 'amend|add|decision|change' <<<"$body" \
     && ! grep -qiE 'violat|conform|implement|debt|gap|missing' <<<"$body"; then
    printf 'request'; return 0
  fi
  if grep -qE '(^|[^A-Za-z0-9])(C|R)[0-9]{1,2}([^0-9]|$)|AGENTS\.md|Part II|/charly-[a-z-]+:[a-z-]+' <<<"$body"; then printf 'rulebook'; return 0; fi
  if grep -qiE '^#+ *(feature request|request)|feature request|please add|would (like|need) (a|an|the)|new (capability|repository|repo)' <<<"$body"; then printf 'request'; return 0; fi
  if grep -qE '^```|^[[:space:]]*\\$ |exit [1-9]|steps to reproduce|reproduc' <<<"$body"; then printf 'behavior'; return 0; fi
  printf '?'
}

# ---------------------------------------------------------------------------
# verify-close — compare a merged PR to the issue it closes.
# ---------------------------------------------------------------------------
verify_close_one() {
  local pr_item="$1" issue_item="$2" pr_repo pr_num is_repo is_num
  split_item "$pr_item"; pr_repo="$ITEM_REPO"; pr_num="$ITEM_NUM"
  split_item "$issue_item"; is_repo="$ITEM_REPO"; is_num="$ITEM_NUM"
  local pr issue rc cls
  gh_call pr pr view "$pr_num" -R "$ORG/$pr_repo" --json title,body,files \
    --jq '{title, body, files: [.files[].path]}'; rc=$?
  if [[ $rc -ne 0 ]]; then
    handle_api_class audit "$pr_repo" "$rc"; cls=$?
    [[ $cls -eq 4 ]] && return 4
    return 1
  fi
  gh_call issue issue view "$is_num" -R "$ORG/$is_repo" --json title,body,labels \
    --jq '{title, body, labels: [.labels[].name]}'; rc=$?
  if [[ $rc -ne 0 ]]; then
    handle_api_class audit "$is_repo" "$rc"; cls=$?
    [[ $cls -eq 4 ]] && return 4
    return 1
  fi
  local icat itype ibasis ptitle
  icat="$(jq -r '[.labels[] | select(startswith("category:"))] | if length == 1 then .[0] else "" end' <<<"$issue")"
  itype="$(jq -r '[.labels[] | select(startswith("type:"))] | if length == 1 then .[0] else "" end' <<<"$issue")"
  ibasis="$(jq -r '[.labels[] | select(startswith("basis:"))] | if length == 1 then .[0] else "" end' <<<"$issue")"
  ptitle="$(jq -r '.title' <<<"$pr")"
  local -a cats=()
  local p
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    local c; c="$(map_path_category "$p")"
    [[ -n "$c" ]] && cats+=("$c")
  done < <(jq -r '.files[]' <<<"$pr")
  local bad=0
  if [[ -z "$icat" || -z "$itype" || -z "$ibasis" ]]; then
    say "MISMATCH $issue_item — the issue must carry exactly one category, one type and one basis (has '$icat' / '$itype' / '$ibasis')"
    bad=1
  fi
  if [[ -n "$icat" && ${#cats[@]} -gt 0 ]]; then
    if ! grep -qxF "$icat" <<<"$(printf '%s\n' "${cats[@]}")"; then
      say "MISMATCH $pr_item closes $issue_item — PR paths map to ${cats[*]}, issue says $icat"
      bad=1
    fi
  fi
  local expect=""
  case "$itype" in
    type:fix)   expect='fix' ;;
    type:feat)  expect='feat' ;;
    type:repo)  expect='feat|chore' ;;
    type:docs)  expect='docs' ;;
    type:chore) expect='chore|ci|refactor|test' ;;
    type:decision) expect='decision|design|docs|feat|fix' ;;
    type:spec)   expect='spec|fix|feat|refactor' ;;
  esac
  local ptype; ptype="$(sed -nE 's/^([a-z]+)(\([^)]*\))?!?:.*/\1/p' <<<"$ptitle" | head -1)"
  if [[ -n "$expect" && -n "$ptype" ]] && ! grep -qE "^($expect)$" <<<"$ptype"; then
    say "MISMATCH $pr_item — PR subject type '$ptype' does not match issue type '$itype'"
    bad=1
  fi
  [[ $bad -eq 0 ]]
}

cmd_verify_close() {
  [[ $# -eq 2 ]] || die "verify-close takes <owner/repo#pr> <owner/repo#issue>"
  verify_close_one "$1" "$2"
}

# ---------------------------------------------------------------------------
# sample — draw N unused issues for a held-out cold-reader round; record the ids.
# ---------------------------------------------------------------------------
cmd_sample() {
  local n=20 out="" record=0 set_name="" revision="unreleased" from_fixture=""
  while (($#)); do
    case "$1" in
      --n) shift; n="${1:-20}" ;;
      --out) shift; out="${1:-}" ;;
      --record) record=1 ;;
      --set) shift; set_name="${1:-}" ;;
      --revision) shift; revision="${1:-unreleased}" ;;
      --from) shift; from_fixture="${1:-}" ;;
      *) die "sample: unknown flag '$1'" ;;
    esac
    shift
  done
  [[ "$n" =~ ^[0-9]+$ && "$n" -gt 0 ]] || die "sample: --n must be a positive integer"
  [[ -f "$USED" ]] || die "sample: missing $USED"
  local used_tmp; used_tmp="$(mktemp)"
  jq -r '.used[]' "$USED" > "$used_tmp"
  # --from records the fixture that was ACTUALLY read by the cold reader. A later
  # --record redraw can differ when the live census changed between the two draws
  # (measured: a new issue displaced one in distro-cachyos), which would record a set
  # nobody tested. The tested fixture is the authority.
  if [[ -n "$from_fixture" ]]; then
    [[ -f "$from_fixture" ]] || die "sample --from: no such fixture: $from_fixture"
    local -a tested=()
    local line item
    while IFS= read -r line; do
      [[ "$line" == '=== '* ]] && tested+=("${line#=== }")
    done < "$from_fixture"
    [[ ${#tested[@]} -gt 0 ]] || die "sample --from: no '=== repo#N' headers in $from_fixture"
    for item in "${tested[@]}"; do
      split_item "$item"
      if grep -qxF "$item" "$used_tmp"; then die "sample --from: $item is already used"; fi
    done
    if [[ $record -eq 0 ]]; then printf '%s\n' "${tested[@]}"; rm -f "$used_tmp"; return 0; fi
    [[ -n "$set_name" ]] || set_name="$(date -u +%Y%m%dT%H%M%SZ)"
    local ids_json; ids_json="$(printf '%s\n' "${tested[@]}" | jq -R . | jq -s .)"
    local tmp; tmp="$(mktemp)"
    jq --argjson ids "$ids_json" --arg set "$set_name" --arg rev "$revision" \
      '.used = ((.used + $ids) | unique | sort) | .rounds += [{set: $set, revision: $rev, issues: $ids}]' \
      "$USED" > "$tmp" && mv "$tmp" "$USED"
    say "sample: recorded the tested fixture set=$set_name revision=$revision ids=${#tested[@]}"
    rm -f "$used_tmp"
    return 0
  fi
  local rows; rows="$(active_repos "")" || die "sample: repo discovery failed"
  local repo rc out ids cls
  declare -A groups=()
  local -a order=()
  while IFS= read -r repo; do
    [[ -z "$repo" ]] && continue
    gh_call ids api --paginate "repos/$ORG/$repo/issues?state=open&per_page=100" \
      --jq '.[] | select(.pull_request == null) | .number'; rc=$?
    if [[ $rc -ne 0 ]]; then
      handle_api_class sample "$repo" "$rc"; cls=$?
      if [[ $cls -eq 4 ]]; then rm -f "$used_tmp"; die "sample: API RATE LIMITED at $repo — retry after the quota resets"; fi
      continue
    fi
    while IFS= read -r inum; do
      [[ -z "$inum" ]] && continue
      local id="$ORG/$repo#$inum"
      grep -qxF "$id" "$used_tmp" && continue
      [[ -z "${groups[$repo]+x}" ]] && order+=("$repo")
      groups[$repo]+=" $id"
    done <<<"$ids"
  done <<<"$rows"
  local -a selected=()
  local i pass
  for pass in 1 2 3 4 5; do
    for repo in "${order[@]}"; do
      [[ ${#selected[@]} -ge $n ]] && break 2
      local -a list; read -ra list <<<"${groups[$repo]}"
      local idx=$((pass - 1))
      [[ $idx -lt ${#list[@]} ]] && selected+=("${list[$idx]}")
    done
  done
  [[ ${#selected[@]} -gt 0 ]] || die "sample: no unused open issues left"
  selected=("${selected[@]:0:$n}")
  [[ ${#selected[@]} -ge $n ]] || die "sample: cannot draw $n unused issues (got ${#selected[@]})"
  local fixture; fixture="$(mktemp)"
  local item one
  for item in "${selected[@]}"; do
    split_item "$item"
    printf '=== %s/%s#%s\n' "$ORG" "$ITEM_REPO" "$ITEM_NUM" >> "$fixture"
    # The author and the body's end decide origin: (a bot or workflow account; a signature that
    # closes the description), so the fixture carries both beside the opening of the body.
    gh_call one issue view "$ITEM_NUM" -R "$ORG/$ITEM_REPO" --json number,title,body,url,author \
      --jq '"TITLE: \(.title)\nURL: \(.url)\nAUTHOR: \(.author.login)\(if .author.is_bot then " (bot)" else "" end)\nBODY: \(.body[0:1400])\(if (.body | length) > 1400 then "\nBODY-END: …\(.body[-500:])" else "" end)"'; rc=$?
    if [[ $rc -ne 0 ]]; then
      handle_api_class sample "$ITEM_REPO" "$rc"; cls=$?
      rm -f "$fixture" "$used_tmp"
      [[ $cls -eq 4 ]] && die "sample: API RATE LIMITED at $ITEM_REPO — retry after the quota resets"
      die "sample: cannot read $item"
    fi
    printf '%s\n\n' "$one" >> "$fixture"
  done
  if [[ -n "$out" ]]; then cp "$fixture" "$out"; say "sample: wrote $out (${#selected[@]} issues)"; else cat "$fixture"; fi
  rm -f "$fixture" "$used_tmp"
  if [[ $record -eq 1 ]]; then
    [[ -n "$set_name" ]] || set_name="$(date -u +%Y%m%dT%H%M%SZ)"
    local ids_json; ids_json="$(printf '%s\n' "${selected[@]}" | jq -R . | jq -s .)"
    local tmp; tmp="$(mktemp)"
    jq --argjson ids "$ids_json" --arg set "$set_name" --arg rev "$revision" \
      '.used = ((.used + $ids) | unique | sort) | .rounds += [{set: $set, revision: $rev, issues: $ids}]' \
      "$USED" > "$tmp" && mv "$tmp" "$USED"
    say "sample: recorded set=$set_name revision=$revision ids=${#selected[@]}"
  fi
}

# ---------------------------------------------------------------------------
# explain — print the evidence and the proposal for ONE issue.
# ---------------------------------------------------------------------------
cmd_explain() {
  [[ $# -eq 1 ]] || die "explain takes <owner/repo#issue>"
  split_item "$1"
  local item="$1" body title
  gh_call out issue view "$ITEM_NUM" -R "$ORG/$ITEM_REPO" --json number,title,body,labels \
    --jq '{title, body, labels: [.labels[].name]}' || die "explain: cannot read $item"
  title="$(jq -r '.title' <<<"$out")"
  body="$(jq -r '.body // ""' <<<"$out")"
  local paths cat typ
  paths="$(extract_paths "$body")"
  cat="$(propose_category "$body")"
  typ="$(propose_type "$body" "$paths")"
  say "issue:    $ORG/$ITEM_REPO#$ITEM_NUM — $title"
  say "labels:   $(jq -r '.labels | join(", ")' <<<"$out")"
  say "paths:    $(printf '%s' "$paths" | tr '\n' ' ')"
  say "actions:  $(action_hits "$body" | tr '\n' ' ')"
  say "category: $cat"
  say "type:     $typ"
  say "basis:    $(propose_basis "$body")"
  local p c
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    c="$(map_path_category "$p")"
    if [[ -n "$c" ]]; then say "  $p -> $c"; fi
  done <<<"$paths"
}

# validate — the taxonomy's own invariants (axes, uniqueness, renames). No network. With --design it
# also compares the labels of the axis design with the areas that have a requirement row in that file.
cmd_validate() {
  local design="" areas labels bad
  while (($#)); do
    case "$1" in
      --design) shift; design="${1:?validate: --design needs the path of DESIGN.md}" ;;
      *) die "validate: unknown flag '$1'" ;;
    esac
    shift
  done
  validate_spec
  if [[ -n "$design" ]]; then
    areas="$(sed -nE 's/^\| (D-[A-Z]+)-[0-9]+ \|.*/design:\L\1/p' "$design" | sort -u)"
    [[ -n "$areas" ]] || die "no requirement row in $design"
    labels="$(spec_axis_names design | sort)"
    bad="$(comm -23 <(printf '%s\n' "$labels") <(printf '%s\n' "$areas") | paste -sd ' ')"
    [[ -z "$bad" ]] || die "label of an area DESIGN does not have: $bad"
    bad="$(comm -13 <(printf '%s\n' "$labels") <(printf '%s\n' "$areas") | paste -sd ' ')"
    [[ -z "$bad" ]] || die "area of DESIGN without its label: $bad"
  fi
  say "taxonomy: OK — $(spec_names | wc -l) labels on $(spec_axes | wc -l) axes"
}

usage() {
  sed -n '3,32p' "${BASH_SOURCE[0]}" | sed -E 's/^# ?//'
}

main() {
  local cmd="${1:-}"; shift || true
  case "$cmd" in
    sync) validate_spec; cmd_sync "$@" ;;
    shards) cmd_shards "$@" ;;
    audit) validate_spec; cmd_audit "$@" ;;
    classify) validate_spec; cmd_classify "$@" ;;
    apply) validate_spec; cmd_apply "$@" ;;
    migrate) validate_spec; cmd_migrate "$@" ;;
    validate) cmd_validate "$@" ;;
    retire) validate_spec; cmd_retire "$@" ;;
    render) validate_spec; cmd_render "$@" ;;
    verify-close) validate_spec; cmd_verify_close "$@" ;;
    sample) validate_spec; cmd_sample "$@" ;;
    explain) validate_spec; cmd_explain "$@" ;;
    -h|--help|help|"") usage; exit 0 ;;
    *) usage; die "unknown verb '$cmd'" ;;
  esac
}

main "$@"
