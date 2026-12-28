#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

# Mock state: two target repos. `alpha` carries the per-repo ruleset + dispatcher;
# `beta` is clean. `allow_auto_merge` and `delete_branch_on_merge` are false on beta
# (the regressions the script must fix) and true on alpha. `alpha` also carries
# legacy branch protection (the script must remove it; verify must assert its
# absence).
printf 'true\n'  >"$STATE/set_allow_auto_merge_alpha"
printf 'false\n' >"$STATE/set_allow_auto_merge_beta"
printf 'true\n'  >"$STATE/set_delete_branch_on_merge_alpha"
printf 'PR_TITLE\n' >"$STATE/set_squash_merge_commit_title_alpha"
printf 'PR_BODY\n'  >"$STATE/set_squash_merge_commit_message_alpha"
printf 'false\n' >"$STATE/set_delete_branch_on_merge_beta"
printf 'present\n' >"$STATE/ruleset_alpha"
printf 'present\n' >"$STATE/disp_alpha"
printf 'present\n' >"$STATE/legacy_alpha"
: >"$STATE/transcript"

gh() {
  [[ "$1" == api ]] || return 90
  shift
  local raw="$*"

  # DISCOVERY (opencharly/.github#290). Each filter issues its OWN paged REST read, so
  # the mock answers every call and the counter below can fail the SECOND one. The
  # fixture is synthesised from the knobs the cases already use:
  #   alpha, beta            two clean targets (`main`, neither fork nor archived)
  #   MEMBERSHIP_LIST        `<name>\t<default>` rows, active and non-fork
  #   EXCLUDE_LIST           names served as ARCHIVED rows (real exclude content)
  #   DISCOVERY_TRUNCATE=1   the listing omits a row while the org still counts it — the
  #                          silent-understatement control this change adds
  #   FORCE_DISCOVERY_FAIL=1 the listing itself fails
  if [[ "$raw" == *"/repos?per_page="* ]]; then
    [[ "${FORCE_DISCOVERY_FAIL:-}" == 1 ]] && return 1
    # Each filter issues its OWN read (lib-org.sh does not memoise), so a failure can
    # land on the SECOND one after the first succeeded. FORCE_SECOND_DISCOVERY_FAIL
    # exercises exactly that: the targets read passes and the excludes read does not,
    # which is the only way to reach org-ruleset.sh's excludes abort.
    local calls=0
    [[ -f "$STATE/discovery_calls" ]] && calls="$(cat "$STATE/discovery_calls")"
    calls=$((calls + 1))
    printf '%s\n' "$calls" >"$STATE/discovery_calls"
    [[ "${FORCE_SECOND_DISCOVERY_FAIL:-}" == 1 && "$calls" -ge 2 ]] && return 1
    local rows
    rows=$'alpha\tfalse\tfalse\tmain\nbeta\tfalse\tfalse\tmain'
    if [[ -n "${MEMBERSHIP_LIST:-}" ]]; then
      rows+=$'\n'"$(printf '%s\n' "$MEMBERSHIP_LIST" | awk -F'\t' 'NF { printf "%s\tfalse\tfalse\t%s\n", $1, $2 }')"
    fi
    if [[ -n "${EXCLUDE_LIST:-}" ]]; then
      rows+=$'\n'"$(printf '%s\n' "$EXCLUDE_LIST" | awk -F'\t' 'NF { printf "%s\ttrue\tfalse\tmain\n", $1 }')"
    fi
    # FORK_LIST — `<name>\t<default>` rows served as ACTIVE FORKS (fork=true, archived=false).
    if [[ -n "${FORK_LIST:-}" ]]; then
      rows+=$'\n'"$(printf '%s\n' "$FORK_LIST" | awk -F'\t' 'NF { printf "%s\tfalse\ttrue\t%s\n", $1, $2 }')"
    fi
    # ARCHIVED_FORK_LIST — archived forks, named by verify and never gated.
    if [[ -n "${ARCHIVED_FORK_LIST:-}" ]]; then
      rows+=$'\n'"$(printf '%s\n' "$ARCHIVED_FORK_LIST" | awk -F'\t' 'NF { printf "%s\ttrue\ttrue\t%s\n", $1, $2 }')"
    fi
    local n; n="$(printf '%s\n' "$rows" | sed '/^$/d' | wc -l)"
    [[ "${DISCOVERY_TRUNCATE:-}" == 1 ]] && n=$((n + 1))
    # The opposite direction, measured on a runner: the org COUNT lagged the listing by
    # one. That is not truncation and must not fail — the invariant is a lower bound.
    [[ "${DISCOVERY_OVERCOUNT:-}" == 1 ]] && n=$((n - 1))
    printf '%s\n' "$n" >"$STATE/orgcount"
    printf '%s\n' "$rows" | sed '/^$/d'
    return 0
  fi
  if [[ "$raw" =~ ^orgs/test([[:space:]]|$) ]]; then
    if [[ -f "$STATE/orgcount" ]]; then cat "$STATE/orgcount"; else printf '0\n'; fi
    return 0
  fi
  local method=GET include=0 input="" path="" jqexpr=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --method) method="$2"; shift 2 ;;
      --include) include=1; shift ;;
      --input) input="$2"; shift 2 ;;
      --jq) jqexpr="$2"; shift 2 ;;
      --) shift ;;
      --*) shift ;;
      *) [[ -z "$path" ]] && path="$1"; shift ;;
    esac
  done
  [[ -n "$path" ]] || return 90

  emit() { # emit <status> <body>
    [[ $include == 1 ]] && printf 'HTTP/2.0 %s X\r\n\r\n' "$1"
    printf '%s' "$2"
    [[ "$1" == 404 ]] && return 1 || true
  }

  [[ "$path" == "apps/charly-auto-merge" ]] && { printf '123\n'; return; }
  [[ "$path" == "repos/test/.github" ]] && { printf '777\n'; return; }
  if [[ "$path" == "repos/test/.github/contents/.github/workflows/org-wide-pr-validator-required.yml"* ]]; then
    printf 'wfsha\n'; return
  fi
  if [[ "$path" == "orgs/test/rulesets" ]]; then
    if [[ "$method" == POST ]]; then
      # TWO rulesets come from ONE builder; route by the payload's own name and keep each
      # payload separately, so both scopes can be asserted. `--input` is a PROCESS
      # SUBSTITUTION (a pipe), so read it ONCE — a second read gets EOF.
      payload="$(cat "$input")"
      rname="$(printf '%s' "$payload" | jq -r '.name // ""' 2>/dev/null || echo "")"
      case "$rname" in
        "org-wide required workflow & main protection")
          printf '%s\n' "$payload" >"$STATE/payload_A.json"; printf '55\n' >"$STATE/org_ruleset_id"; printf '55\n' ;;
        "fork required workflow & main protection")
          printf '%s\n' "$payload" >"$STATE/payload_B.json"; printf '66\n' >"$STATE/fork_ruleset_id"; printf '66\n' ;;
        *) echo "FAIL: unexpected ruleset name '$rname'" >&2; return 91 ;;
      esac
      return
    fi
    # The mock returns the value the caller's `--jq` WOULD have selected (the same
    # contract as the pre-two-ruleset mock, which returned the already-filtered id).
    # `ruleset_id_by_name` puts the name inside the jq expression, so `$raw` names it.
    if [[ "$raw" == *"fork required workflow"* ]]; then
      cat "$STATE/fork_ruleset_id" 2>/dev/null || true
    else
      cat "$STATE/org_ruleset_id" 2>/dev/null || true
    fi
    return 0
  fi
    if [[ "$path" == "orgs/test/rulesets/"* ]]; then
      rid="${path##*/}"
      if [[ "$method" == DELETE ]]; then
        case "$rid" in
          55) rm -f "$STATE/org_ruleset_id" ;;
          66) rm -f "$STATE/fork_ruleset_id" ;;
        esac
        return
      fi
      if [[ "$method" == PUT ]]; then
        payload="$(cat "$input")"
        rname="$(printf '%s' "$payload" | jq -r '.name // ""' 2>/dev/null || echo "")"
        case "$rname" in
          "org-wide required workflow & main protection") printf '%s\n' "$payload" >"$STATE/payload_A.json" ;;
          "fork required workflow & main protection") printf '%s\n' "$payload" >"$STATE/payload_B.json" ;;
        esac
        printf '%s\n' "$rid"; return
      fi
      if [[ "$rid" == 55 ]]; then
        if [[ -f "$STATE/scope_mismatch" ]]; then
          # A drifted scope (wrong exclude) — verify must detect it.
          cat <<JSON
{"id":55,"enforcement":"active","conditions":{"repository_name":{"include":["~ALL"],"exclude":["some-other-repo"],"protected":false},"ref_name":{"include":["refs/heads/main"],"exclude":[]}},"rules":[{"type":"workflows","parameters":{"workflows":[{"path":".github/workflows/org-wide-pr-validator-required.yml"}]}},{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,"required_status_checks":[{"context":"validate / validate"}]}},{"type":"non_fast_forward"},{"type":"deletion"},{"type":"creation"}],"bypass_actors":[{"actor_id":123,"actor_type":"Integration"}]}
JSON
          return
        fi
        # The LIVE ruleset mirrors what `apply` posted: discovery now serves the exclude
        # set as well (opencharly/.github#290), so a population with a non-target row
        # legitimately posts a non-empty exclude set and verify must see THAT.
        live_exclude='[]'
        [[ -f "$STATE/payload_A.json" ]] && live_exclude="$(jq -c '.conditions.repository_name.exclude // []' "$STATE/payload_A.json" 2>/dev/null || echo '[]')"
        cat <<JSON | jq --argjson e "$live_exclude" '.conditions.repository_name.exclude = $e'
{"id":55,"enforcement":"active","conditions":{"repository_name":{"include":["~ALL"],"exclude":[],"protected":false},"ref_name":{"include":["refs/heads/main"],"exclude":[]}},"rules":[{"type":"workflows","parameters":{"workflows":[{"path":".github/workflows/org-wide-pr-validator-required.yml"}]}},{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,"required_status_checks":[{"context":"validate / validate"}]}},{"type":"non_fast_forward"},{"type":"deletion"},{"type":"creation"}],"bypass_actors":[{"actor_id":123,"actor_type":"Integration"}]}
JSON
        return
      fi
      if [[ "$rid" == 66 ]]; then
        live_include='[]'
        [[ -f "$STATE/payload_B.json" ]] && live_include="$(jq -c '.conditions.repository_name.include // []' "$STATE/payload_B.json" 2>/dev/null || echo '[]')"
        [[ -f "$STATE/fork_scope_mismatch" ]] && live_include='["some-other-fork"]'
        cat <<JSON | jq --argjson i "$live_include" '.conditions.repository_name.include = $i'
{"id":66,"enforcement":"active","conditions":{"repository_name":{"include":[],"exclude":[],"protected":false},"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}},"rules":[{"type":"workflows","parameters":{"workflows":[{"path":".github/workflows/org-wide-pr-validator-required.yml"}]}},{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,"required_status_checks":[{"context":"validate / validate"}]}},{"type":"non_fast_forward"},{"type":"deletion"},{"type":"creation"}],"bypass_actors":[{"actor_id":123,"actor_type":"Integration"}]}
JSON
        return
      fi
      return 91
    fi

  local repo=""
  [[ "$path" =~ ^repos/test/(alpha|beta|has-main|no-main|fork-a|fork-b|fork-c)(/|$) ]] && repo="${BASH_REMATCH[1]}"

  if [[ -n "$repo" ]]; then
    # The membership arm's remedy branches on whether a `main` ref exists at all (#180):
    # `has-main` has one, `no-main` does not.
    if [[ "$path" == "repos/test/$repo/git/ref/heads/main" ]]; then
      [[ "$repo" == has-main ]] && { printf 'c0ffee\n'; return 0; }
      return 1
    fi
    if [[ "$path" == "repos/test/$repo" && "$method" == GET ]]; then
      # The settings are read in ONE call: a `--jq` of comma-separated fields (`.a,.b,...`)
      # prints one value per line, in field order, as the real `gh` does. Each field comes from
      # set_<key>_<repo>, defaulting to GitHub's own default for a new repository, so one mock
      # endpoint serves every row of repo_settings(). Every settings read is counted, so the
      # test can assert ONE read of the repository per pass.
      printf 'READ %s\n' "$repo" >>"$STATE/settings_reads"
      local key fields
      fields="$(tr ',' ' ' <<<"$jqexpr")"
      # The short-read knob: answer the FIRST field only.
      [[ -f "$STATE/short_read_$repo" ]] && fields="${fields%% *}"
      for key in $fields; do
        key="${key#.}"
        if [[ -f "$STATE/set_${key}_$repo" ]]; then cat "$STATE/set_${key}_$repo"; continue; fi
        case "$key" in
          squash_merge_commit_title) printf 'COMMIT_OR_PR_TITLE\n' ;;
          squash_merge_commit_message) printf 'COMMIT_MESSAGES\n' ;;
          allow_auto_merge|delete_branch_on_merge|allow_update_branch) printf 'false\n' ;;
          *) echo "mock gh: unknown repo setting '$key'" >&2; return 97 ;;
        esac
      done
      return
    fi
    if [[ "$path" == "repos/test/$repo" && "$method" == PATCH ]]; then
      # Every `-f <key>=<value>` of ONE call is applied together. Like GitHub, a PATCH that
      # carries a squash message other than COMMIT_MESSAGES WITHOUT a title in the same
      # call is validated against the title's default and refused (HTTP 422,
      # invalid_squash_commit_setting_combo), whatever title is stored.
      local kvs kv k v
      kvs="$(grep -oE -- '-f [a-z_]+=[A-Za-z_]+' <<<"$raw" | sed 's/^-f //')"
      if grep -q '^squash_merge_commit_message=' <<<"$kvs" \
        && ! grep -q '^squash_merge_commit_message=COMMIT_MESSAGES$' <<<"$kvs" \
        && ! grep -q '^squash_merge_commit_title=' <<<"$kvs"; then
        echo "mock gh: HTTP 422 invalid_squash_commit_setting_combo (a squash message PATCHed without its title)" >&2; return 1
      fi
      printf 'PATCHCALL %s\n' "$repo" >>"$STATE/transcript"
      while read -r kv; do
        [[ -n "$kv" ]] || continue
        k="${kv%%=*}" v="${kv#*=}"
        printf '%s\n' "$v" >"$STATE/set_${k}_$repo"; printf 'PATCH %s %s\n' "$repo" "$k" >>"$STATE/transcript"
      done <<<"$kvs"
      return
    fi
    if [[ "${path%%\?*}" == "repos/test/$repo/rulesets" && "$method" == GET ]]; then
      if [[ -f "$STATE/forkrules_$repo" ]]; then
        # The caller's `--jq` is `.[].id`, so the mock returns the POST-JQ value: one id
        # per line (the mock does not run jq for the caller).
        for spec in $(cat "$STATE/forkrules_$repo"); do printf '%s\n' "${spec%%:*}"; done
        # Like GitHub, the endpoint ALSO returns the org ruleset a fork inherits (777, ruleset
        # B) unless the query excludes parents.
        [[ "$path" == *includes_parents=false* ]] || printf '777\n'
        return 0
      fi
      if [[ "$(cat "$STATE/ruleset_$repo" 2>/dev/null)" == present ]]; then printf '99\n'; fi
      return 0
    fi
    if [[ "$path" =~ ^repos/test/$repo/rulesets/([0-9]+)$ ]]; then
      fid2="${BASH_REMATCH[1]}"
      if [[ "$method" == DELETE ]]; then
        if [[ -f "$STATE/forkrules_$repo" ]]; then
          # Specs are SPACE-separated on one line; remove exactly one, keep the rest.
          tr ' ' '\n' <"$STATE/forkrules_$repo" | grep -v "^$fid2:" | paste -sd' ' - >"$STATE/forkrules_$repo.new" || true
          mv "$STATE/forkrules_$repo.new" "$STATE/forkrules_$repo"
        else
          rm -f "$STATE/ruleset_$repo"
        fi
        printf 'deleted %s ruleset %s\n' "$repo" "$fid2" >>"$STATE/transcript"; return
      fi
      if [[ "$method" == GET ]]; then
        if [[ -f "$STATE/forkrules_$repo" ]]; then
          tgt="$(tr ' ' '\n' <"$STATE/forkrules_$repo" | grep "^$fid2:" | cut -d: -f2)"
          # Post-JQ value for `--jq .target`.
          printf '%s\n' "${tgt:-branch}"
          return
        fi
        printf 'branch\n'; return
      fi
    fi
    if [[ "$path" == "repos/test/$repo/contents/.github/workflows/pr-validator.yml"* ]]; then
      if [[ "$repo" == alpha && "${FORCE_API_FAIL:-}" == 1 ]]; then emit 500 '{}'; return; fi
      if [[ "$(cat "$STATE/disp_$repo" 2>/dev/null)" == present ]]; then emit 200 '{"sha":"sha"}'; return; fi
      emit 404 '{}'; return
    fi
    if [[ "$path" == "repos/test/$repo/contents/.github/workflows/tag-on-merge.yml"* ]]; then
      if [[ "$(cat "$STATE/tagcaller_$repo" 2>/dev/null)" == present ]]; then emit 200 '{"sha":"tagsha"}'; return; fi
      emit 404 '{}'; return
    fi
    if [[ "$path" =~ ^repos/test/$repo/branches/[^/]+/protection$ ]]; then
      if [[ "$method" == DELETE ]]; then
        rm -f "$STATE/legacy_$repo"; printf 'deleted %s legacy\n' "$repo" >>"$STATE/transcript"; return 0
      fi
      if [[ "$repo" == alpha && "${FORCE_LEGACY_API_FAIL:-}" == 1 ]]; then emit 500 '{}'; return; fi
      if [[ "$(cat "$STATE/legacy_$repo" 2>/dev/null)" == present ]]; then emit 200 '{}'; return; fi
      emit 404 '{}'; return
    fi
  fi
  return 91
}
export -f gh
export STATE

# apply REFUSES while alpha's dispatcher survives (it would be a duplicate producer).
if OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null 2>&1; then
  echo "FAIL: apply must refuse while a per-repo dispatcher survives" >&2; exit 1
fi

# Simulate retire-per-repo-dispatchers.yml deleting the stub, then apply succeeds.
rm -f "$STATE/disp_alpha"
OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null
grep -q 'deleted alpha ruleset' "$STATE/transcript" || { echo "FAIL: alpha ruleset not deleted" >&2; exit 1; }
grep -q 'deleted alpha legacy'  "$STATE/transcript" || { echo "FAIL: alpha legacy protection not removed" >&2; exit 1; }
grep -q 'PATCH beta allow_auto_merge'       "$STATE/transcript" || { echo "FAIL: beta auto-merge not enabled" >&2; exit 1; }
[[ "$(cat "$STATE/set_allow_auto_merge_beta")" == true ]] || { echo "FAIL: beta auto-merge state not true" >&2; exit 1; }
grep -q 'PATCH beta delete_branch_on_merge'       "$STATE/transcript" || { echo "FAIL: beta delete-branch-on-merge not enabled" >&2; exit 1; }
[[ "$(cat "$STATE/set_delete_branch_on_merge_beta")" == true ]] || { echo "FAIL: beta delete-branch-on-merge state not true" >&2; exit 1; }
# The squash commit is the record of the merge: apply sends every differing setting of a
# repository in ONE PATCH (the mock refuses a message PATCHed without its title, as GitHub does).
n_patch="$(grep -cx 'PATCHCALL beta' "$STATE/transcript" || true)"
[[ "$n_patch" == 1 ]] || { echo "FAIL: apply must PATCH beta's settings in ONE call (made $n_patch)" >&2; exit 1; }

# MESSAGE-ONLY drift: the stored title is already PR_TITLE and only the message differs — the
# state a run that set the title and died on the message leaves behind. The squash pair must
# still travel together: apply sends the title's target beside the message, in one PATCH.
printf 'PR_TITLE\n' >"$STATE/set_squash_merge_commit_title_beta"
printf 'COMMIT_MESSAGES\n' >"$STATE/set_squash_merge_commit_message_beta"
# A second field drifts too, so the run reports TWO changes for beta in its log.
printf 'false\n' >"$STATE/set_allow_auto_merge_beta"
: >"$STATE/transcript"
OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >"$STATE/msgonly.out" 2>"$STATE/msgonly.err" \
  || { echo "FAIL: apply must succeed on a message-only squash drift — $(cat "$STATE/msgonly.err")" >&2; exit 1; }
[[ "$(cat "$STATE/set_squash_merge_commit_message_beta")" == PR_BODY ]] \
  || { echo "FAIL: a message-only drift must end at PR_BODY" >&2; exit 1; }
grep -qx 'PATCH beta squash_merge_commit_title' "$STATE/transcript" \
  || { echo "FAIL: a message-only drift must send the title's target in the same PATCH" >&2; exit 1; }
n_patch="$(grep -cx 'PATCHCALL beta' "$STATE/transcript" || true)"
[[ "$n_patch" == 1 ]] || { echo "FAIL: a message-only drift must be ONE PATCH (made $n_patch)" >&2; exit 1; }
# The log is one line per change that was made, never a reused format: exactly these two.
want_log="$(printf '%s\n' 'beta: set allow_auto_merge=true (was false)' 'beta: set squash_merge_commit_message=PR_BODY (was COMMIT_MESSAGES)')"
got_log="$(grep '^beta: set ' "$STATE/msgonly.out" || true)"
[[ "$got_log" == "$want_log" ]] || { echo "FAIL: apply must log one line per change — got: $got_log" >&2; exit 1; }
[[ "$(grep -c ': set ' "$STATE/msgonly.out" || true)" == 2 ]] \
  || { echo "FAIL: apply must log exactly the changes it made — $(cat "$STATE/msgonly.out")" >&2; exit 1; }
[[ "$(cat "$STATE/set_squash_merge_commit_title_beta")" == PR_TITLE ]] || { echo "FAIL: beta squash title not PR_TITLE" >&2; exit 1; }
[[ "$(cat "$STATE/set_squash_merge_commit_message_beta")" == PR_BODY ]] || { echo "FAIL: beta squash message not PR_BODY" >&2; exit 1; }
grep -q 'PATCH alpha' "$STATE/transcript" && { echo "FAIL: alpha auto-merge must not be re-patched" >&2; exit 1; }

# The posted payload must render the `repository_name.exclude` set as the authorized
# exception alone — this fixture derives none — and never as `[""]` (the mapfile-on-empty
# bug). A plain grep on `"exclude": []` is INSUFFICIENT: the hardcoded `ref_name` line
# also carries `"exclude": []`. Assert the SPECIFIC field via jq.
jq -e '.conditions.repository_name.exclude == ["santas-workshop"]' "$STATE/payload_A.json" >/dev/null \
  || { echo "FAIL: derived-empty exclude must render the authorized exception alone (got: $(jq -c '.conditions.repository_name.exclude' "$STATE/payload_A.json"))" >&2; exit 1; }
jq -e '.conditions.repository_name.include == ["~ALL"]' "$STATE/payload_A.json" >/dev/null \
  || { echo "FAIL: ruleset must include ~ALL" >&2; exit 1; }

# verify passes on the fully-migrated state — and reads each repository's settings ONCE:
# every repo_settings() field comes from one GET, never one GET per field.
: >"$STATE/settings_reads"
OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null
for r in alpha beta; do
  n="$(grep -cx "READ $r" "$STATE/settings_reads" || true)"
  [[ "$n" == 1 ]] || { echo "FAIL: verify must read $r's settings in ONE GET (read $n time(s))" >&2; exit 1; }
done

# A settings read that returns fewer values than the table has rows must FAIL loud, never
# compare an empty value: verify reaches it through `verify_repo_settings <repo> || fail=1`,
# where `set -e` is suspended.
: >"$STATE/short_read_beta"
if OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>"$STATE/short.err"; then
  echo "FAIL: verify must fail when a settings read is short" >&2; exit 1
fi
grep -q 'settings read returned 1 value(s) for 5 setting(s)' "$STATE/short.err" \
  || { echo "FAIL: a short settings read must be NAMED — $(cat "$STATE/short.err")" >&2; exit 1; }
# … and apply must stop on it too, before it PATCHes anything for that repository.
: >"$STATE/transcript"
if OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null 2>"$STATE/short-apply.err"; then
  echo "FAIL: apply must fail when a settings read is short" >&2; exit 1
fi
grep -q 'settings read returned 1 value(s) for 5 setting(s)' "$STATE/short-apply.err" \
  || { echo "FAIL: apply must NAME a short settings read — $(cat "$STATE/short-apply.err")" >&2; exit 1; }
grep -q '^PATCH beta ' "$STATE/transcript" && { echo "FAIL: apply must not PATCH a repository whose settings read was short" >&2; exit 1; }
rm -f "$STATE/short_read_beta"


# The OTHER direction must NOT abort: a listing that returns one MORE repo than the org
# count is not truncation. Measured on a runner, where 486 listed against 485 reported
# turned an equality test into `FATAL: discover_repos failed` for every org-wide script.
if ! DISCOVERY_OVERCOUNT=1 OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>&1; then
  echo "FAIL: verify must TOLERATE an org count that lags the listing by one (got > want)" >&2; exit 1
fi
# A real API failure on the dispatcher probe must ABORT verify (never read as
# "absent" — that would hide a surviving duplicate producer).
if FORCE_API_FAIL=1 OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>&1; then
  echo "FAIL: verify must abort on a non-404 dispatcher-probe failure" >&2; exit 1
fi

# A regression — a per-repo ruleset reappears — must fail verify.
printf 'present\n' >"$STATE/ruleset_beta"
if OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>&1; then
  echo "FAIL: verify must fail when a per-repo ruleset reappears" >&2; exit 1
fi
rm -f "$STATE/ruleset_beta"

# A regression — legacy branch protection reappears — must fail verify.
printf 'present\n' >"$STATE/legacy_beta"
if OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>&1; then
  echo "FAIL: verify must fail when legacy branch protection reappears" >&2; exit 1
fi
rm -f "$STATE/legacy_beta"

# A regression — delete_branch_on_merge drifts false — must fail verify.
printf 'false\n' >"$STATE/set_delete_branch_on_merge_beta"
if OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>&1; then
  echo "FAIL: verify must fail when delete_branch_on_merge is not true" >&2; exit 1
fi
printf 'true\n' >"$STATE/set_delete_branch_on_merge_beta"

# A regression — the squash message drifts back to the commit list — must fail verify.
printf 'COMMIT_MESSAGES\n' >"$STATE/set_squash_merge_commit_message_beta"
if OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>&1; then
  echo "FAIL: verify must fail when squash_merge_commit_message is not PR_BODY" >&2; exit 1
fi
printf 'PR_BODY\n' >"$STATE/set_squash_merge_commit_message_beta"

# A scope regression — the ruleset's exclude set drifts — must fail verify.
printf 'true\n' >"$STATE/scope_mismatch"
if OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>&1; then
  echo "FAIL: verify must fail when the ruleset's target scope drifts" >&2; exit 1
fi
rm -f "$STATE/scope_mismatch"

# MEMBERSHIP INTEGRITY (opencharly/.github#180). The target set is DEFINED by
# `defaultBranchRef == main`, so an active, non-fork repo that keeps another default is
# silently outside the org gate — no required check, no CalVer tag — and the loop over
# the target set can never notice. verify must fail, name the repo and its default, and
# print the exact remedy.
if MEMBERSHIP_LIST=$'has-main\tseed\nno-main\tfeat/x\n' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>"$STATE/mem.err"; then
  echo "FAIL: verify must fail on an active non-fork repo whose default branch is not main" >&2; exit 1
fi
grep -q "has-main: default branch is 'seed' but a 'main' ref exists" "$STATE/mem.err" \
  || { echo "FAIL: verify must name the repo, its default and the existing main ref" >&2; exit 1; }
grep -q 'PATCH repos/test/has-main -f default_branch=main' "$STATE/mem.err" \
  || { echo "FAIL: verify must print the exact PATCH remedy when a main ref exists" >&2; exit 1; }
grep -q "no-main: default branch is 'feat/x' and there is NO 'main' ref" "$STATE/mem.err" \
  || { echo "FAIL: verify must distinguish a repo that was never bootstrapped" >&2; exit 1; }
grep -q 'run scripts/bootstrap-repo-main.sh' "$STATE/mem.err" \
  || { echo "FAIL: the never-bootstrapped remedy must name the bootstrap script" >&2; exit 1; }

# The two NON-failures, both named rather than silently skipped: a by-design non-main
# default declared in lib-org.sh's declared_non_main_defaults(), and an EMPTY repo (no
# default branch yet — it cannot merge anything until it has one, and the moment it does
# this arm fails).
# apply FIRST with this same population: discovery now serves the exclude set too
# (opencharly/.github#290), so a repo with no default branch is a non-target and belongs
# in the ruleset's exclude set. Under the old two-read mock this case compared a live
# ruleset built from an EMPTY exclude set against a population that has one row more —
# a fixture artefact, not a behaviour. Applying makes the stored ruleset and the
# population consistent, which is the state verify is meant to judge.
MEMBERSHIP_LIST=$'pixelflux\tav1\nfresh\t\n' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply \
  >"$STATE/mem2apply.out" 2>"$STATE/mem2apply.err" \
  || { echo "FAIL: the mem2 fixture setup apply failed: $(cat "$STATE/mem2apply.err")" >&2; exit 1; }
if ! MEMBERSHIP_LIST=$'pixelflux\tav1\nfresh\t\n' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >"$STATE/mem2.out" 2>"$STATE/mem2.err"; then
  echo "FAIL: a declared by-design default and an empty repo must not fail verify — stderr: $(cat "$STATE/mem2.err")" >&2; exit 1
fi
grep -q 'pixelflux: default branch .av1. — declared by design' "$STATE/mem2.out" \
  || { echo "FAIL: a declared by-design default must be reported as declared" >&2; exit 1; }
grep -q 'fresh: no default branch yet (empty repo)' "$STATE/mem2.out" \
  || { echo "FAIL: an empty repo must be named, not silently skipped" >&2; exit 1; }
[[ -s "$STATE/mem2.err" ]] && { echo "FAIL: an undeclared failure must not appear for a declared/empty population: $(cat "$STATE/mem2.err")" >&2; exit 1; }

# A failed MEMBERSHIP read must ABORT the verify — a failed read can never read as a
# clean membership. Each filter issues its OWN read, so the knob is FORCE_DISCOVERY_FAIL:
# every discovery in the run fails, and the arm must abort at THIS call site (verify)
# rather than report a clean membership — which is what the case asserts.
if FORCE_DISCOVERY_FAIL=1 OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify >/dev/null 2>&1; then
  echo "FAIL: verify must refuse a clean membership from a failed read" >&2; exit 1
fi

# A TRUNCATED discovery must ABORT (opencharly/.github#290). The listing returns one
# row fewer than the org's own count — the shape a dropped page takes when it does NOT
# raise: every caller would silently see a smaller org. The count check inside
# discover_all is the control, and this case is the one that fails without it.
if DISCOVERY_TRUNCATE=1 OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null 2>&1; then
  echo "FAIL: apply must abort when the discovery is TRUNCATED, not understate the org" >&2; exit 1
fi


# A non-404 legacy-protection probe failure must ABORT (a transient error must never
# read as "absent" and silently skip the removal).
printf 'present\n' >"$STATE/legacy_alpha"
if FORCE_LEGACY_API_FAIL=1 OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null 2>&1; then
  echo "FAIL: apply must abort on a non-404 legacy-protection probe failure" >&2; exit 1
fi

# A failed DISCOVERY must ABORT apply at the targets call site.
if FORCE_DISCOVERY_FAIL=1 OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null 2>&1; then
  echo "FAIL: apply must abort when the targets read fails" >&2; exit 1
fi

# The EXCLUDES read is its OWN discovery, so it can fail AFTER the targets read
# succeeded — and then `exclude` would be `[]`, applying the ruleset to forks and
# archived repos too. This case fails only the second discovery; without the abort at
# that call site, apply would proceed on a partial picture. (It is a separate case, not
# a variant of the one above: the knob makes the FIRST call pass, so only the excludes
# path is exercised.)
rm -f "$STATE/discovery_calls"
if FORCE_SECOND_DISCOVERY_FAIL=1 OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null 2>&1; then
  echo "FAIL: apply must abort when the EXCLUDES read fails after a successful targets read" >&2; exit 1
fi
rm -f "$STATE/discovery_calls"

# exclude_json with REAL content: a non-empty exclude set must round-trip verbatim.
rm -f "$STATE/legacy_alpha"; rm -f "$STATE/disp_alpha"; rm -f "$STATE/org_ruleset_id"
EXCLUDE_LIST=$'fork-a\narchived-b' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null
jq -e '.conditions.repository_name.exclude == ["archived-b","fork-a","santas-workshop"]' "$STATE/payload_A.json" >/dev/null \
  || { echo "FAIL: non-empty exclude set must round-trip with the authorized exception (got: $(jq -c '.conditions.repository_name.exclude' "$STATE/payload_A.json"))" >&2; exit 1; }

# The exclude set an apply writes ignores AUTHORIZED_EXCLUDES from the environment;
# `EXCLUDE_LIST` above is only this test's mock-`gh` fixture knob.
rm -f "$STATE/legacy_alpha"; rm -f "$STATE/disp_alpha"; rm -f "$STATE/org_ruleset_id"
AUTHORIZED_EXCLUDES='ghost' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >/dev/null
jq -e '.conditions.repository_name.exclude == ["santas-workshop"]' "$STATE/payload_A.json" >/dev/null \
  || { echo "FAIL: AUTHORIZED_EXCLUDES in the environment must not change the exclude set (got: $(jq -c '.conditions.repository_name.exclude' "$STATE/payload_A.json"))" >&2; exit 1; }

# ─── THE FORK SET (org ruleset B) ──────────────────────────────────────────────
# Fixture: fork-a (main) carries a non-canonical branch repo ruleset (901), a
# tag-target repo ruleset (902) that must be KEPT, and no validator copy; fork-b
# (stable) carries legacy protection on `stable` (the default, not `main`). Both
# carry the tag caller. No per-fork pr-validator.yml exists, so apply must proceed.
printf 'false\n' >"$STATE/set_allow_auto_merge_fork-a"; printf 'false\n' >"$STATE/set_delete_branch_on_merge_fork-a"
printf 'false\n' >"$STATE/set_allow_auto_merge_fork-b"; printf 'false\n' >"$STATE/set_delete_branch_on_merge_fork-b"
printf 'present\n' >"$STATE/tagcaller_fork-a"; printf 'present\n' >"$STATE/tagcaller_fork-b"
printf '901:branch 902:tag\n' >"$STATE/forkrules_fork-a"
printf 'present\n' >"$STATE/legacy_fork-b"
rm -f "$STATE/fork_ruleset_id"; : >"$STATE/transcript"

if ! FORK_LIST=$'fork-a\tmain\nfork-b\tstable\n' OPENCHARLY_ORG=test \
    "$root/scripts/org-ruleset.sh" apply >"$STATE/forkapply.out" 2>"$STATE/forkapply.err"; then
  echo "FAIL: apply with a fork set failed: $(cat "$STATE/forkapply.err")" >&2; exit 1
fi
# B is created from the SAME builder, with the SAME rules as A, scoped to the forks.
jq -e '.conditions.repository_name.include == ["fork-a","fork-b"]' "$STATE/payload_B.json" >/dev/null \
  || { echo "FAIL: fork ruleset include must be the explicit fork list (got: $(jq -c '.conditions.repository_name.include' "$STATE/payload_B.json"))" >&2; exit 1; }
jq -e '.conditions.repository_name.exclude == []' "$STATE/payload_B.json" >/dev/null \
  || { echo "FAIL: fork ruleset exclude must be []" >&2; exit 1; }
jq -e '.conditions.ref_name.include == ["~DEFAULT_BRANCH"]' "$STATE/payload_B.json" >/dev/null \
  || { echo "FAIL: fork ruleset ref must be ~DEFAULT_BRANCH" >&2; exit 1; }
jq -e '[.rules[].type] | index("workflows") != null' "$STATE/payload_B.json" >/dev/null \
  || { echo "FAIL: the fork ruleset must require the org workflow (no per-fork copy)" >&2; exit 1; }
jq -e '[.rules[].type] | index("pull_request") == null' "$STATE/payload_B.json" >/dev/null \
  || { echo "FAIL: the fork ruleset must not add a pull_request rule" >&2; exit 1; }
jq -e '[.rules[]|select(.type=="required_status_checks")|.parameters.required_status_checks] | first | length == 1' "$STATE/payload_B.json" >/dev/null \
  || { echo "FAIL: the fork ruleset must require exactly one check" >&2; exit 1; }
jq -e '.bypass_actors[0].actor_id == 123' "$STATE/payload_B.json" >/dev/null \
  || { echo "FAIL: the fork ruleset must carry the App bypass" >&2; exit 1; }
# A is unchanged by the fork arm.
jq -e '.conditions.repository_name.include == ["~ALL"]' "$STATE/payload_A.json" >/dev/null \
  || { echo "FAIL: the target ruleset must still include ~ALL" >&2; exit 1; }
# Fork settings are set BEFORE the gate exists (#212), the branch repo ruleset is
# swept, and the tag-target repo ruleset is kept.
grep -q 'PATCH fork-a allow_auto_merge' "$STATE/transcript" || { echo "FAIL: fork allow_auto_merge not enabled" >&2; exit 1; }
grep -q 'PATCH fork-b delete_branch_on_merge' "$STATE/transcript" || { echo "FAIL: fork delete_branch_on_merge not enabled" >&2; exit 1; }
grep -q 'deleted fork-a ruleset 901' "$STATE/transcript" || { echo "FAIL: fork branch repo ruleset not removed" >&2; exit 1; }
grep -q 'ruleset 777' "$STATE/transcript" && { echo "FAIL: the inherited org fork ruleset (777) must never be deleted through a fork" >&2; exit 1; }
grep -q 'removed legacy branch protection on stable' "$STATE/forkapply.out" \
  || { echo "FAIL: legacy protection must be removed on the fork's DEFAULT branch" >&2; exit 1; }
grep -q 'keeping tag-target repo ruleset 902' "$STATE/forkapply.out" \
  || { echo "FAIL: a tag-target repo ruleset must be kept" >&2; exit 1; }
[[ "$(cat "$STATE/forkrules_fork-a")" == "902:tag" ]] \
  || { echo "FAIL: only the branch ruleset should be gone (got: $(cat "$STATE/forkrules_fork-a"))" >&2; exit 1; }

# verify passes on the gated fork state.
FORK_LIST=$'fork-a\tmain\nfork-b\tstable\n' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify \
  >"$STATE/forkverify.out" 2>"$STATE/forkverify.err" \
  || { echo "FAIL: verify must pass on the gated fork set — $(cat "$STATE/forkverify.err")" >&2; exit 1; }

# A fork missing from B is the staleness control: verify fails and NAMES the scope.
if FORK_LIST=$'fork-a\tmain\nfork-b\tstable\nfork-c\tmain\n' OPENCHARLY_ORG=test \
    "$root/scripts/org-ruleset.sh" verify >/dev/null 2>"$STATE/stale.err"; then
  echo "FAIL: verify must fail when a discovered fork is missing from the fork ruleset" >&2; exit 1
fi
grep -q 'fork ruleset: repository_name.include does not match the derived set' "$STATE/stale.err" \
  || { echo "FAIL: the staleness failure must name the fork ruleset's scope" >&2; exit 1; }

# #225: a surviving repo-scoped BRANCH ruleset on a fork must fail verify, named.
printf '901:branch 902:tag\n' >"$STATE/forkrules_fork-a"
if FORK_LIST=$'fork-a\tmain\nfork-b\tstable\n' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify \
    >/dev/null 2>"$STATE/rs.err"; then
  echo "FAIL: verify must fail on a surviving fork branch repo ruleset" >&2; exit 1
fi
grep -q 'fork-a: repo-scoped branch ruleset 901 still present' "$STATE/rs.err" \
  || { echo "FAIL: the surviving fork ruleset must be named" >&2; exit 1; }
printf '902:tag\n' >"$STATE/forkrules_fork-a"

# A fork default outside the three the ref pattern covers must fail verify, named.
if FORK_LIST=$'fork-a\tav1\nfork-b\tstable\n' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" verify \
    >/dev/null 2>"$STATE/def.err"; then
  echo "FAIL: verify must fail when a fork's default branch is not main/master/stable" >&2; exit 1
fi
grep -q "fork-a: default branch 'av1' is not main/master/stable" "$STATE/def.err" \
  || { echo "FAIL: the unexpected default must be named with its repo" >&2; exit 1; }

# Archived forks are NAMED and do not fail the gate. Adding one changes A's exclude
# set, so converge the fixture with apply FIRST (the same shape the membership arm uses).
FORK_LIST=$'fork-a\tmain\nfork-b\tstable\n' ARCHIVED_FORK_LIST=$'old-fork\tmain\n' OPENCHARLY_ORG=test \
  "$root/scripts/org-ruleset.sh" apply >/dev/null 2>"$STATE/archapply.err" \
  || { echo "FAIL: archived-fork fixture apply failed: $(cat "$STATE/archapply.err")" >&2; exit 1; }
FORK_LIST=$'fork-a\tmain\nfork-b\tstable\n' ARCHIVED_FORK_LIST=$'old-fork\tmain\n' OPENCHARLY_ORG=test \
  "$root/scripts/org-ruleset.sh" verify >"$STATE/arch.out" 2>"$STATE/arch.err" \
  || { echo "FAIL: an archived fork must not fail verify — $(cat "$STATE/arch.err")" >&2; exit 1; }
grep -q 'old-fork: archived fork — outside the fork gate' "$STATE/arch.out" \
  || { echo "FAIL: an archived fork must be named" >&2; exit 1; }

# apply REFUSES while a fork still carries a per-fork validator copy (duplicate producer).
printf 'present\n' >"$STATE/disp_fork-a"
if FORK_LIST=$'fork-a\tmain\nfork-b\tstable\n' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply \
    >/dev/null 2>"$STATE/disp.err"; then
  echo "FAIL: apply must refuse while a fork carries a per-fork validator copy" >&2; exit 1
fi
grep -q 'fork-a still carries a per-fork validator copy' "$STATE/disp.err" \
  || { echo "FAIL: the fork duplicate-producer refusal must name the repo" >&2; exit 1; }
rm -f "$STATE/disp_fork-a"

# No active forks -> B is DELETED, not left targeting nothing.
FORK_LIST='' OPENCHARLY_ORG='test' "$root/scripts/org-ruleset.sh" apply >"$STATE/nofork.out" \
  || { echo "FAIL: apply with no forks failed" >&2; exit 1; }
[[ ! -f "$STATE/fork_ruleset_id" ]] || { echo "FAIL: the fork ruleset must be deleted when there are no active forks" >&2; exit 1; }
grep -q 'fork ruleset deleted (no active forks)' "$STATE/nofork.out" \
  || { echo "FAIL: the deletion must be reported" >&2; exit 1; }

echo "org-ruleset_test: all assertions passed (apply/verify/abort, targets + forks)"
