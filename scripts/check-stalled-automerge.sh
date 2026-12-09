#!/usr/bin/env bash
# check-stalled-automerge.sh — detect PRs that can never land, SILENTLY.
#
# Four shapes, each measured on a live stall. The subject of this script is not "a PR that is
# blocked" — a red PR gets read — but a PR that is blocked while reading as "queued".
#
#   1. ARMED + BEHIND (opencharly/.github#175). Native auto-merge armed + the org ruleset's
#      required_status_checks.strict = true + a head behind a moved base. GitHub's auto-merge does
#      not update the head branch when the base moves, a BEHIND head cannot merge, and nothing goes
#      red. Measured 2026-10-07T22:43 → 2026-10-08T09:09 (~10 h, zero landings) while at least seven
#      PRs sat green or armed (sdk#356, plugin-check#89, plugin-clean#12, plugin-deploy-pod#30, …).
#
#   2. ARMED + DIRTY (opencharly/.github#175 comment 6084457430). Strictly worse than BEHIND and
#      needing its own handling: `gh pr update-branch` CANNOT resolve a conflict, so an armed
#      conflicted PR waits forever with no signal at all (measured on charly#432: armed, DIRTY, ~30 h).
#
#   3. THE REQUIRED CHECK NEVER RESOLVED (opencharly/.github#186). A superseded validator run leaves
#      `validate / validate` CANCELLED on the head. Arming happens INSIDE the validator run — the run
#      that was cancelled — so the PR sits BLOCKED with autoMergeRequest == null and reads as
#      "queued": nothing re-dispatches it and no check ever concludes. MEASURED on this repo's own
#      #185: auto-merge armed = Y *and* the required check CANCELLED, waiting on a run that would
#      never conclude. The class is the whole non-resolving vocabulary, because a branch protection
#      rule requires EVERY same-name run on the head to pass: a completed CANCELLED / TIMED_OUT /
#      STALE / STARTUP_FAILURE / ACTION_REQUIRED run keeps the PR blocked even when a LATER run of
#      the same name succeeded (the POISON state) — so this reads EVERY run of the required context
#      on the head, never only the newest.
#
#   4. ARMED, GREEN and CLEAN, and still NOT MERGED (opencharly/.github#309). Every check on the head
#      passed, mergeStateStatus is CLEAN, auto-merge is armed — and the PR does not merge until
#      something moves the head. Measured on sdk#591 (armed 15:35:21Z, unmerged >20 min, merged at
#      once after an appended empty commit) while #1168, armed by the same app, merged in 8 s. The
#      org's measured PASS->merge bound is 7m41s, so an arm older than LAND_MIN (default 10) minutes
#      on a CLEAN, green head is selected. The "an arm made by a REST re-run" hypothesis of #309 is
#      refuted as the sole cause: opencharly/opencharly#1398's PASS came from a REST re-run
#      (2026-12-02 18:34Z) and it merged about three minutes later.
#
# SCOPE, stated so a later reader does not over-trust it (corrected 2026-10-12; this paragraph used to
# declare the cancelled shape out of scope):
#   * An UNARMED head that is BEHIND or DIRTY is NOT selected. The armed requirement is the shape
#     #175 measured; an unarmed behind head shows a disabled merge button and is not the silent stall
#     this script exists for.
#   * A head carrying NO run of the required context at all is NOT selected. Deciding whether that is
#     a stall or by design needs the ruleset SCOPE derivation (an archived repo, or a repo outside
#     both org rulesets, receives no org gate at all: opencharly/.github#179, scripts/lib-org.sh),
#     which this script deliberately does not read. FIRST-PARTY FORKS ARE NOW IN SCOPE (org ruleset
#     B, scripts/org-ruleset.sh), so a gated fork's head carries the required context and is judged
#     like any other repo; the ungated population is archived repos and the declared non-main
#     defaults. Under-reporting is the honest failure mode here: a detector that cries wolf on an
#     ungated repo is switched off, and then it detects nothing.
#
# THE ALARM REACHES THE OWNER. A red scheduled run is read by nobody, so a stalled PR also gets ONE
# comment per (class, head), keyed by a marker so a later scan never repeats it. A session's GitHub
# watcher wakes on a new comment by anyone else (the umbrella's scripts/gh watch, `comment` event),
# so the comment is what turns this detector into a wake for the PR's owner.
#
# Usage:   check-stalled-automerge.sh            scan the org, comment on each newly stalled PR, exit 1
#                                                when anything is stalled
#          check-stalled-automerge.sh --self-test
# Env:     CHARLY_ORG (default opencharly), REQUIRED_CHECK (default "validate / validate"),
#          LAND_MIN (default 10), NOW (epoch seconds; default the current time — the self-test pins it),
#          GH_TOKEN

set -euo pipefail

ORG="${CHARLY_ORG:-opencharly}"

# The ONE required context the org ruleset names (org-wide required workflow & main protection,
# required_status_checks.strict = true). It is named here rather than discovered because the ruleset
# API is a second, differently-shaped read; when the ruleset gains a second required context, this
# constant moves with it.
REQUIRED_CHECK="${REQUIRED_CHECK:-validate / validate}"

# The conclusions that do NOT resolve: a completed run with any of these blocks the merge gate, and
# none of them ever turns green on its own. FAILURE is deliberately absent — a red required check is a
# verdict, which is LOUD (the collapsed rollup renders it as failing), and this script's subject is
# the quiet ones.
NON_RESOLVING='["CANCELLED","TIMED_OUT","STALE","STARTUP_FAILURE","ACTION_REQUIRED"]'

# Class 4's bound: an arm older than this many minutes on a CLEAN, green head is a stall. The org's
# measured PASS->merge bound is 7m41s (opencharly/.github#309); the umbrella watcher's LANDING wake
# uses the same 10.
LAND_MIN="${LAND_MIN:-10}"
QUEUE_GRACE="${QUEUE_GRACE:-10}"

# The marker that keys a stall comment to its (class, head), so a scan never comments twice.
MARKER_PREFIX="stalled-automerge"

# The ONE query: the org's open PRs with exactly the fields that decide all four shapes, plus the
# head and the recent comments the dedupe reads. One call for
# the whole org — a per-PR `gh pr view` (or a per-head `check-runs` read) would be N calls to answer a
# question the search index already carries.
query() {
	cat <<GRAPHQL
{ search(query: "org:${ORG} is:pr is:open", type: ISSUE, first: 100) {
    nodes { ... on PullRequest { number repository { nameWithOwner } headRefOid autoMergeRequest { enabledAt } mergeStateStatus
      mergeQueueEntry { state position enqueuedAt headCommit { oid } }
      comments(last: 30) { nodes { body } }
      statusCheckRollup { contexts(first: 100) { nodes { __typename ... on CheckRun { name status conclusion } } } } } } } }
GRAPHQL
}

# select_stalled is a PURE filter over the GraphQL reply, so its rule can be tested against fixtures
# rather than only against whatever the live org happens to look like.
# Prints "<owner>/<repo>#<n>\t<class>\t<detail>\t<head>\t<commented>"; class is BEHIND | DIRTY |
# CHECK | LANDING, and <commented> is "yes" when the PR already carries this (class, head)'s marker.
select_stalled() {
	jq -r --arg required "${REQUIRED_CHECK}" --argjson nonresolving "${NON_RESOLVING}" \
		--argjson now "${NOW:-$(date +%s)}" --argjson landmin "${LAND_MIN}" --arg marker "${MARKER_PREFIX}" '
    def pr_name: "\(.repository.nameWithOwner)#\(.number)";
    def epoch: (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null);
    .data.search.nodes[]
    | . as $pr
    | ($pr.autoMergeRequest != null) as $armed
    | ([ (($pr.statusCheckRollup // {}) | .contexts.nodes // [])[] | select(.name == $required) ]) as $runs
    | ([ $runs[] | select((.conclusion // "") as $c | $nonresolving | index($c)) ] | first) as $unresolved
    | (($runs | length) > 0 and ([ $runs[] | select(.conclusion != "SUCCESS") ] | length) == 0) as $green
    | ((($pr.autoMergeRequest // {}).enabledAt // "") | epoch) as $armedAt
    | (if $armed and $pr.mergeStateStatus == "BEHIND" then ["BEHIND", $pr.mergeStateStatus]
       elif $armed and $pr.mergeStateStatus == "DIRTY" then ["DIRTY", $pr.mergeStateStatus]
       elif $unresolved != null then ["CHECK", "\($required): \($unresolved.conclusion)"]
       elif $armed and $pr.mergeStateStatus == "CLEAN" and $green and $armedAt != null
            and ($now - $armedAt) >= ($landmin * 60)
         then ["LANDING", "armed \((($now - $armedAt) / 60) | floor)m ago, CLEAN, \($required) green"]
       else null end) as $hit
    | select($hit != null)
    | ("<!-- \($marker):\($hit[0]):\($pr.headRefOid // "") -->") as $key
    | ([ (($pr.comments // {}).nodes // [])[] | select((.body // "") | contains($key)) ] | length > 0) as $done
    | "\($pr | pr_name)\t\($hit[0])\t\($hit[1])\t\($pr.headRefOid // "")\t\(if $done then "yes" else "no" end)"'
}

# select_queued_empty is the SECOND pure filter: a merge-queue entry that has sat at
# AWAITING_CHECKS past the grace while its synthetic head carries no required run at all
# (opencharly/.github#439). The zero-run read is one REST call per hit, so this filter is pure and
# narrows first. Prints "<owner>/<repo>#<n>\t<entry-head-oid>\t<commented>".
select_queued_empty() {
	jq -r --argjson grace "${QUEUE_GRACE}" --argjson now "${NOW:-$(date +%s)}" --arg marker "${MARKER_PREFIX}" '
    def pr_name: "\(.repository.nameWithOwner)#\(.number)";
    def epoch: (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null);
    .data.search.nodes[]
    | . as $pr
    | ($pr.mergeQueueEntry // null) as $e
    | select($e != null and $e.state == "AWAITING_CHECKS" and ($e.headCommit.oid // "") != "")
    | (($e.enqueuedAt // "") | epoch) as $at
    | select($at != null and ($now - $at) >= ($grace * 60))
    | ("<!-- \($marker):QUEUE-EMPTY:\($e.headCommit.oid) -->") as $key
    | ([ (($pr.comments // {}).nodes // [])[] | select((.body // "") | contains($key)) ] | length > 0) as $done
    | "\($pr | pr_name)\t\($e.headCommit.oid)\t\(if $done then "yes" else "no" end)"'
}

# queued_is_empty reads the entry head's latest check runs: true when they are ZERO (the run-less
# entry), false when a run exists, and it fails loud when the read itself fails (an unreadable head
# is never reported as healthy).
queued_is_empty() { # <owner/repo> <entry-head-oid>
	local raw n
	raw="$(gh api "repos/$1/commits/$2/check-runs?filter=latest" 2>/dev/null </dev/null)" \
		|| { echo "check-stalled-automerge: could not read the entry head's check-runs for $1@$2" >&2; return 2; }
	n="$(printf '%s' "${raw}" | jq -r '.total_count' 2>/dev/null)" \
		|| { echo "check-stalled-automerge: unparsable check-runs reply for $1@$2" >&2; return 2; }
	[[ "${n}" =~ ^[0-9]+$ ]] || { echo "check-stalled-automerge: the check-runs reply for $1@$2 carries no numeric total_count" >&2; return 2; }
	[[ "${n}" == "0" ]]
}

# scan_queued is the WIRED class-5 path: it filters, reads each candidate's entry head, and posts
# the alarm comment. Extracted so the self-test drives the same packing and POST that main runs.
scan_queued() { # <org reply>; returns 2 when an alarm could not be posted
	local qpr qoid qdone qbody
	while IFS=$'\t' read -r qpr qoid qdone; do
		[[ -z "${qpr}" ]] && continue
		[[ "${qdone}" == "yes" ]] && continue
		local rc=0
		queued_is_empty "${qpr%#*}" "${qoid}" || rc=$?
		[[ "${rc}" == "1" ]] && continue          # a healthy head (runs exist)
		[[ "${rc}" != "0" ]] && return 2          # an unreadable/unparsable head is NEVER skipped
		report_queued_empty "${qpr}" "${qoid}"
		qbody="$(queued_comment_body "${qoid}")"
		printf '%s' "${qbody}" | gh api -X POST "repos/${qpr%#*}/issues/${qpr##*#}/comments" -F body=@- >/dev/null || {
			echo "check-stalled-automerge: a run-less queue entry could not be told — the alarm did not reach ${qpr}" >&2
			return 2
		}
	done < <(printf '%s' "$1" | select_queued_empty)
}

# queued_comment_body is the posted alarm: the class, the entry head, and the ONE action.
queued_comment_body() { # <entry-head-oid>
	printf '<!-- %s:QUEUE-EMPTY:%s -->\n' "${MARKER_PREFIX}" "$1"
	printf '**Queue entry is run-less**, not slow: the synthetic head `%s` has ZERO check-runs past %sm.\n\n' "$1" "${QUEUE_GRACE}"
	printf '**The ONE action:** dequeue and re-enqueue once (`dequeuePullRequest` then `enqueuePullRequest`); a re-enqueue produces a fresh synthetic head, and on the measured case the next entry ran normally. If it drops or hangs again, RCA the dispatch on opencharly/.github#439.\n'
}

# report_queued_empty prints the alarm line for one class-5 hit; the caller has already proven the
# entry head has zero check-runs.
report_queued_empty() {
	local pr="$1" oid="$2"
	echo "${pr}  QUEUE-EMPTY  queue entry AWAITING_CHECKS past ${QUEUE_GRACE}m, its synthetic head ${oid:0:12} has ZERO check-runs — dequeue and re-enqueue ONCE (the sanctioned mechanism); if it drops again, RCA the dispatch (opencharly/.github#439)"
}

# report_stalled prints each stalled PR WITH the remedy for its class, one line per PR. Extracted from
# main so the stalled branch — the detector's actual output — is driven by the self-test rather than
# only by a live run that happened to take the exit-0 branch.
report_stalled() {
	local behind="" dirty="" check="" landing=""
	while IFS=$'\t' read -r pr class detail _head _done; do
		[[ -z "${pr}" ]] && continue
		case "${class}" in
		BEHIND) behind+="  ${pr}  (${detail})  →  $(remedy BEHIND "${pr}")"$'\n' ;;
		DIRTY) dirty+="  ${pr}  (${detail})  →  $(remedy DIRTY "${pr}")"$'\n' ;;
		CHECK) check+="  ${pr}  (${detail})  →  $(remedy CHECK "${pr}")"$'\n' ;;
		LANDING) landing+="  ${pr}  (${detail})  →  $(remedy LANDING "${pr}")"$'\n' ;;
		esac
	done <<<"$1"

	if [[ -n "${behind}" ]]; then
		echo "check-stalled-automerge: ARMED but BEHIND — these CANNOT merge and nothing else will say so:"
		printf '%s' "${behind}"
		echo "  A merge, never a force-push. The update and the body re-key are ONE act, in that order"
		echo "  (gh pr update-branch pushes a head the body then contradicts — opencharly/.github#175)."
	fi
	if [[ -n "${dirty}" ]]; then
		echo "check-stalled-automerge: ARMED but DIRTY — a moved base AND a conflict, so NO branch update can help:"
		printf '%s' "${dirty}"
	fi
	if [[ -n "${check}" ]]; then
		echo "check-stalled-automerge: THE REQUIRED CHECK NEVER RESOLVED — auto-merge cannot arm, or waits on nothing:"
		printf '%s' "${check}"
		echo "  RE-RUNNING IS A FRESH REVIEW and replaces the verdict — measured: a re-run turned a PASS"
		echo "  into a BLOCK carrying a finding the first run had not raised (opencharly/charly#871)."
		echo "  Never re-dispatch a head you have not read and fixed (opencharly/.github#186)."
	fi
	if [[ -n "${landing}" ]]; then
		echo "check-stalled-automerge: ARMED, GREEN and CLEAN past ${LAND_MIN}m — and still NOT MERGED:"
		printf '%s' "${landing}"
		echo "  ONE empty re-freeze commit is the remedy; a second stall on the new head is escalated, not"
		echo "  re-pushed (opencharly/.github#309)."
	fi
}

# remedy names the ONE action for a class, shared by the report and the PR comment so the two never
# drift apart. remedy <class> <owner/repo#n>: the PR lets CHECK name its own repository's run path.
remedy() {
	case "$1" in
	BEHIND) echo "merge the base in LOCALLY, re-gate the merged tree, re-key the body to the merge head, push once — never gh pr update-branch" ;;
	DIRTY) echo "a HUMAN resolves the conflict and merges: gh pr update-branch CANNOT" ;;
	CHECK) echo "read the run, fix what it names, then re-run it: gh api -X POST repos/${2%#*}/actions/runs/<id>/rerun (a re-run is a fresh review)" ;;
	LANDING) echo "append ONE empty re-freeze commit (git commit --allow-empty), re-key the body to the new head, push once; a second stall is escalated" ;;
	esac
}

# comment_body is the ONE comment a stalled PR receives for a (class, head). It carries the marker the
# dedupe keys on, and the class's remedy.
comment_body() { # comment_body <class> <detail> <head> <owner/repo#n>
	printf '%s\n\n%s\n\n%s\n' \
		"**Stalled auto-merge — \`$1\`** (\`$2\`, head \`$3\`): this PR cannot land on its own and nothing else will say so." \
		"**The one remedy:** $(remedy "$1" "$4")." \
		"<!-- ${MARKER_PREFIX}:$1:$3 --> *Posted by the org's stalled-automerge detector (opencharly/.github, scripts/check-stalled-automerge.sh; opencharly/.github#175, #309).*"
}

# comment_stalled posts the comment for every stalled PR not yet carrying its marker. A failed post is
# counted and returned: an alarm that silently did not reach its PR is no alarm.
comment_stalled() {
	local failed=0
	while IFS=$'\t' read -r pr class detail head told; do
		[[ -z "${pr}" || "${told}" == "yes" ]] && continue
		if ! comment_body "${class}" "${detail}" "${head}" "${pr}" | gh api -X POST "repos/${pr%#*}/issues/${pr##*#}/comments" -F body=@- >/dev/null; then
			echo "check-stalled-automerge: could not comment on ${pr}" >&2
			failed=1
		fi
	done <<<"$1"
	return $failed
}

run_self_test() {
	local failed=0
	# The clock is PINNED so class 4's age is a fixture, never the wall time: 2026-12-02T12:00:00Z.
	export NOW=1796212800

	# STALLED — one fixture per class. Each carries ONLY the field its class keys on, so a class cannot
	# pass by reading another class's field.
	local behind='{"data":{"search":{"nodes":[
		{"number":356,"repository":{"nameWithOwner":"opencharly/sdk"},"autoMergeRequest":{"enabledAt":"2026-10-07T22:43:58Z"},"mergeStateStatus":"BEHIND","statusCheckRollup":{"contexts":{"nodes":[]}}}]}}}'
	local dirty='{"data":{"search":{"nodes":[
		{"number":432,"repository":{"nameWithOwner":"opencharly/charly"},"autoMergeRequest":{"enabledAt":"2026-10-08T00:00:00Z"},"mergeStateStatus":"DIRTY","statusCheckRollup":{"contexts":{"nodes":[]}}}]}}}'
	# #186's filing instance: UNARMED, the required check CANCELLED, and nothing will re-dispatch it.
	local cancelled='{"data":{"search":{"nodes":[
		{"number":871,"repository":{"nameWithOwner":"opencharly/charly"},"autoMergeRequest":null,"mergeStateStatus":"BLOCKED","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"CANCELLED"}]}}}]}}}'
	# #185's instance: ARMED *and* cancelled — waiting on a run that will never conclude.
	local armed_cancelled='{"data":{"search":{"nodes":[
		{"number":185,"repository":{"nameWithOwner":"opencharly/.github"},"autoMergeRequest":{"enabledAt":"2026-10-09T21:05:00Z"},"mergeStateStatus":"BLOCKED","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"CANCELLED"}]}}}]}}}'
	# POISON: an OLDER cancelled run beside a NEWER success keeps the PR blocked forever, so reading
	# only the newest run would miss it. This fixture is the reason the filter scans every run.
	local poison='{"data":{"search":{"nodes":[
		{"number":460,"repository":{"nameWithOwner":"opencharly/opencharly"},"autoMergeRequest":{"enabledAt":"2026-10-09T00:00:00Z"},"mergeStateStatus":"BLOCKED","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"CANCELLED"},
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"SUCCESS"}]}}}]}}}'

	# NOT stalled — every near-miss this rule must reject.
	local not_stalled='{"data":{"search":{"nodes":[
		{"number":1,"repository":{"nameWithOwner":"opencharly/a"},"autoMergeRequest":{"enabledAt":"x"},"mergeStateStatus":"CLEAN","statusCheckRollup":{"contexts":{"nodes":[]}}},
		{"number":2,"repository":{"nameWithOwner":"opencharly/b"},"autoMergeRequest":null,"mergeStateStatus":"BEHIND","statusCheckRollup":{"contexts":{"nodes":[]}}},
		{"number":3,"repository":{"nameWithOwner":"opencharly/c"},"autoMergeRequest":null,"mergeStateStatus":"BLOCKED","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"FAILURE"}]}}},
		{"number":4,"repository":{"nameWithOwner":"opencharly/d"},"autoMergeRequest":{"enabledAt":"x"},"mergeStateStatus":"BLOCKED","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"SUCCESS"}]}}},
		{"number":5,"repository":{"nameWithOwner":"opencharly/e"},"autoMergeRequest":{"enabledAt":"x"},"mergeStateStatus":"BLOCKED","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"IN_PROGRESS","conclusion":null}]}}},
		{"number":6,"repository":{"nameWithOwner":"opencharly/f"},"autoMergeRequest":{"enabledAt":"x"},"mergeStateStatus":"UNSTABLE","statusCheckRollup":{"contexts":{"nodes":[]}}},
		{"number":7,"repository":{"nameWithOwner":"opencharly/g"},"autoMergeRequest":{"enabledAt":"x"},"mergeStateStatus":"BLOCKED","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"some other check","status":"COMPLETED","conclusion":"CANCELLED"}]}}}]}}}'

	# CLASS 4 — sdk#591's shape: armed 25 minutes before the pinned clock, CLEAN, the required check
	# green. Its near-misses: armed only 5 minutes ago (inside the bound); CLEAN and armed but the
	# required check still IN_PROGRESS; CLEAN and armed with a FAILURE (loud, a verdict); CLEAN and
	# armed with no required run at all; an arm whose timestamp does not parse.
	local landing='{"data":{"search":{"nodes":[
		{"number":591,"repository":{"nameWithOwner":"opencharly/sdk"},"headRefOid":"9d13c40bc9c5b2c6499f2247278e48d4c330797b","autoMergeRequest":{"enabledAt":"2026-12-02T11:35:00Z"},"mergeStateStatus":"CLEAN","comments":{"nodes":[]},"statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"SUCCESS"}]}}}]}}}'
	local landing_near='{"data":{"search":{"nodes":[
		{"number":11,"repository":{"nameWithOwner":"opencharly/k"},"headRefOid":"a","autoMergeRequest":{"enabledAt":"2026-12-02T11:55:00Z"},"mergeStateStatus":"CLEAN","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"SUCCESS"}]}}},
		{"number":12,"repository":{"nameWithOwner":"opencharly/l"},"headRefOid":"b","autoMergeRequest":{"enabledAt":"2026-12-02T11:00:00Z"},"mergeStateStatus":"CLEAN","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"IN_PROGRESS","conclusion":null}]}}},
		{"number":13,"repository":{"nameWithOwner":"opencharly/m"},"headRefOid":"c","autoMergeRequest":{"enabledAt":"2026-12-02T11:00:00Z"},"mergeStateStatus":"CLEAN","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"FAILURE"}]}}},
		{"number":14,"repository":{"nameWithOwner":"opencharly/n"},"headRefOid":"d","autoMergeRequest":{"enabledAt":"2026-12-02T11:00:00Z"},"mergeStateStatus":"CLEAN","statusCheckRollup":{"contexts":{"nodes":[]}}},
		{"number":15,"repository":{"nameWithOwner":"opencharly/o"},"headRefOid":"e","autoMergeRequest":{"enabledAt":"x"},"mergeStateStatus":"CLEAN","statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"SUCCESS"}]}}}]}}}'
	# THE DEDUPE: the same stall with its own marker already on the PR reads "yes"; a marker for an
	# OLDER head does not count for the new one (a re-frozen head that stalls again is a new alarm).
	local commented='{"data":{"search":{"nodes":[
		{"number":591,"repository":{"nameWithOwner":"opencharly/sdk"},"headRefOid":"9d13c40bc9c5b2c6499f2247278e48d4c330797b","autoMergeRequest":{"enabledAt":"2026-12-02T11:35:00Z"},"mergeStateStatus":"CLEAN","comments":{"nodes":[{"body":"x <!-- stalled-automerge:LANDING:9d13c40bc9c5b2c6499f2247278e48d4c330797b --> y"}]},"statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"SUCCESS"}]}}}]}}}'
	local commented_old_head='{"data":{"search":{"nodes":[
		{"number":591,"repository":{"nameWithOwner":"opencharly/sdk"},"headRefOid":"5c8d08fdf44ca1b54b001bbfcfae2187adf12b1a","autoMergeRequest":{"enabledAt":"2026-12-02T11:35:00Z"},"mergeStateStatus":"CLEAN","comments":{"nodes":[{"body":"x <!-- stalled-automerge:LANDING:9d13c40bc9c5b2c6499f2247278e48d4c330797b --> y"}]},"statusCheckRollup":{"contexts":{"nodes":[
			{"__typename":"CheckRun","name":"validate / validate","status":"COMPLETED","conclusion":"SUCCESS"}]}}}]}}}'

	expect() { # expect <label> <fixture> <expected output>
		local got; got="$(printf '%s' "$2" | select_stalled)"
		if [[ "$got" != "$3" ]]; then
			echo "self-test: $1: expected [${3}] got [${got}]" >&2
			failed=1
		fi
	}
	expect "armed+BEHIND"      "$behind"          $'opencharly/sdk#356\tBEHIND\tBEHIND\t\tno'
	expect "armed+DIRTY"       "$dirty"           $'opencharly/charly#432\tDIRTY\tDIRTY\t\tno'
	expect "unarmed+CANCELLED" "$cancelled"       $'opencharly/charly#871\tCHECK\tvalidate / validate: CANCELLED\t\tno'
	expect "armed+CANCELLED"   "$armed_cancelled" $'opencharly/.github#185\tCHECK\tvalidate / validate: CANCELLED\t\tno'
	expect "POISON pair"       "$poison"          $'opencharly/opencharly#460\tCHECK\tvalidate / validate: CANCELLED\t\tno'
	expect "every near-miss"   "$not_stalled"     ''
	expect "armed+green+CLEAN past the bound" "$landing" $'opencharly/sdk#591\tLANDING\tarmed 25m ago, CLEAN, validate / validate green\t9d13c40bc9c5b2c6499f2247278e48d4c330797b\tno'
	expect "LANDING near-misses" "$landing_near" ''
	expect "a PR already carrying its (class, head) marker" "$commented" $'opencharly/sdk#591\tLANDING\tarmed 25m ago, CLEAN, validate / validate green\t9d13c40bc9c5b2c6499f2247278e48d4c330797b\tyes'
	expect "an OLD head's marker does not count for the new head" "$commented_old_head" $'opencharly/sdk#591\tLANDING\tarmed 25m ago, CLEAN, validate / validate green\t5c8d08fdf44ca1b54b001bbfcfae2187adf12b1a\tno'
	# CLASS 5 — opencharly/.github#439: an entry at AWAITING_CHECKS past the grace whose synthetic
	# head has zero runs. Near-misses: inside the grace, a non-AWAITING state, no headCommit, and an
	# entry already carrying its marker.
	local queued='{"data":{"search":{"nodes":[
		{"number":598,"repository":{"nameWithOwner":"opencharly/spec"},"headRefOid":"c30b0bf7","updatedAt":"2026-12-02T10:00:00Z","mergeQueueEntry":{"state":"AWAITING_CHECKS","position":1,"enqueuedAt":"2026-12-02T10:00:00Z","headCommit":{"oid":"380991f83d3100147a02ad0956deddec7e72e908"}},"comments":{"nodes":[]}},
		{"number":21,"repository":{"nameWithOwner":"opencharly/spec"},"headRefOid":"a","updatedAt":"2026-12-02T11:55:00Z","mergeQueueEntry":{"state":"AWAITING_CHECKS","position":1,"enqueuedAt":"2026-12-02T11:55:00Z","headCommit":{"oid":"aaa"}},"comments":{"nodes":[]}},
		{"number":22,"repository":{"nameWithOwner":"opencharly/spec"},"headRefOid":"b","updatedAt":"2026-12-02T10:00:00Z","mergeQueueEntry":{"state":"MERGEABLE","position":1,"enqueuedAt":"2026-12-02T10:00:00Z","headCommit":{"oid":"bbb"}},"comments":{"nodes":[]}},
		{"number":23,"repository":{"nameWithOwner":"opencharly/spec"},"headRefOid":"c","updatedAt":"2026-12-02T10:00:00Z","mergeQueueEntry":{"state":"AWAITING_CHECKS","position":1,"enqueuedAt":"2026-12-02T10:00:00Z","headCommit":null},"comments":{"nodes":[]}},
		{"number":24,"repository":{"nameWithOwner":"opencharly/spec"},"headRefOid":"d","updatedAt":"2026-12-02T10:00:00Z","mergeQueueEntry":{"state":"AWAITING_CHECKS","position":1,"enqueuedAt":"2026-12-02T10:00:00Z","headCommit":{"oid":"ccc"}},"comments":{"nodes":[{"body":"x <!-- stalled-automerge:QUEUE-EMPTY:ccc --> y"}]}}]}}}'
	expectq() { # expectq <label> <fixture> <expected output>
		local got; got="$(printf '%s' "$2" | select_queued_empty)"
		if [[ "$got" != "$3" ]]; then
			echo "self-test: $1: expected [${3}] got [${got}]" >&2
			failed=1
		fi
	}
	expectq "an entry past the grace with zero runs" "$queued" $'opencharly/spec#598\t380991f83d3100147a02ad0956deddec7e72e908\tno\nopencharly/spec#24\tccc\tyes'
	line="$(report_queued_empty opencharly/spec#598 380991f83d3100147a02ad0956deddec7e72e908)"
	[[ "$line" == *"QUEUE-EMPTY"* && "$line" == *"dequeue and re-enqueue ONCE"* ]] || { echo "self-test: the QUEUE-EMPTY report lost its class or remedy; got: ${line}" >&2; failed=1; }

	# The STALLED BRANCH is the detector's actual product: the exit code says something is wrong, and
	# these lines say WHICH class it is and what to do. A live scan that took the exit-0 branch proves
	# nothing about them, so each class is driven here.
	local line
	line="$(report_stalled "$(printf '%s' "$behind" | select_stalled)")"
	[[ "$line" == *"ARMED but BEHIND"* ]]              || { echo "self-test: BEHIND branch lost its alarm header; got: ${line}" >&2; failed=1; }
	[[ "$line" == *"re-key the body"* ]]               || { echo "self-test: BEHIND branch lost its remedy; got: ${line}" >&2; failed=1; }
	line="$(report_stalled "$(printf '%s' "$dirty" | select_stalled)")"
	[[ "$line" == *"ARMED but DIRTY"* ]]               || { echo "self-test: DIRTY branch lost its alarm header; got: ${line}" >&2; failed=1; }
	[[ "$line" == *"a HUMAN resolves the conflict"* ]] || { echo "self-test: DIRTY branch lost its remedy; got: ${line}" >&2; failed=1; }
	line="$(report_stalled "$(printf '%s' "$cancelled" | select_stalled)")"
	[[ "$line" == *"NEVER RESOLVED"* ]]                || { echo "self-test: CHECK branch lost its alarm header; got: ${line}" >&2; failed=1; }
	[[ "$line" == *"actions/runs/<id>/rerun"* ]]       || { echo "self-test: CHECK branch lost its remedy; got: ${line}" >&2; failed=1; }
	[[ "$line" == *"RE-RUNNING IS A FRESH REVIEW"* ]]  || { echo "self-test: CHECK branch lost the re-opens-the-verdict caveat; got: ${line}" >&2; failed=1; }

	line="$(report_stalled "$(printf '%s' "$landing" | select_stalled)")"
	[[ "$line" == *"ARMED, GREEN and CLEAN past 10m"* ]] || { echo "self-test: LANDING branch lost its alarm header; got: ${line}" >&2; failed=1; }
	[[ "$line" == *"empty re-freeze commit"* ]]        || { echo "self-test: LANDING branch lost its remedy; got: ${line}" >&2; failed=1; }
	# THE COMMENT is the alarm that reaches the owner: it names the class and the head, carries the
	# remedy, and carries the exact marker the dedupe keys on.
	line="$(comment_body LANDING "armed 25m ago" 9d13c40bc9c5b2c6499f2247278e48d4c330797b opencharly/sdk#591)"
	[[ "$line" == *"<!-- stalled-automerge:LANDING:9d13c40bc9c5b2c6499f2247278e48d4c330797b -->"* ]] || { echo "self-test: the comment lost its dedupe marker; got: ${line}" >&2; failed=1; }
	[[ "$line" == *"empty re-freeze commit"* ]]        || { echo "self-test: the comment lost its remedy; got: ${line}" >&2; failed=1; }
	line="$(comment_body BEHIND BEHIND abc opencharly/sdk#356)"
	[[ "$line" == *"never gh pr update-branch"* ]]     || { echo "self-test: the BEHIND comment lost its one-act remedy; got: ${line}" >&2; failed=1; }

	# The report and the comment draw on ONE remedy: a CHECK stall's report line and its comment name the
	# same repository-specific run path.
	line="$(report_stalled "$(printf '%s' "$cancelled" | select_stalled)")"
	[[ "$line" == *"gh api -X POST repos/opencharly/charly/actions/runs/<id>/rerun"* ]] || { echo "self-test: the CHECK report lost its repository's run path; got: ${line}" >&2; failed=1; }
	line="$(comment_body CHECK "validate / validate: CANCELLED" abc opencharly/charly#871)"
	[[ "$line" == *"gh api -X POST repos/opencharly/charly/actions/runs/<id>/rerun"* ]] || { echo "self-test: the CHECK comment does not carry the report's remedy; got: ${line}" >&2; failed=1; }

	# THE POST, offline: comment_stalled against a stub `gh` that records every call. An untold stall is
	# posted ONCE, to its PR's issue-comments endpoint, with its marker; an already-told one is NOT
	# posted; a post that fails makes comment_stalled fail (an alarm that did not reach its PR).
	local stubdir calls; stubdir="$(mktemp -d)"; calls="${stubdir}/calls"
	cat >"${stubdir}/gh" <<'STUB'
#!/usr/bin/env bash
{ printf 'ARGS %s\n' "$*"; cat; printf '\nEND\n'; } >>"$GH_STUB_CALLS"
case "$*" in
  *issues/*comments*) exit "${GH_STUB_POST_EXIT:-${GH_STUB_EXIT:-0}}" ;;
esac
[ -n "${GH_STUB_STDOUT:-}" ] && printf '%s\n' "${GH_STUB_STDOUT}"
exit "${GH_STUB_EXIT:-0}"
STUB
	chmod +x "${stubdir}/gh"
	local lines=$'opencharly/sdk#591\tLANDING\tarmed 25m ago\t9d13c40bc9c5b2c6499f2247278e48d4c330797b\tno\nopencharly/charly#1369\tBEHIND\tBEHIND\t5ccdf2985277f4406486cf056c83fd94b73cbd0e\tyes'
	if ! PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" comment_stalled "${lines}"; then
		echo "self-test: comment_stalled failed against a succeeding gh" >&2; failed=1
	fi
	[[ "$(grep -c '^ARGS ' "${calls}" 2>/dev/null)" == "1" ]] || { echo "self-test: comment_stalled did not post EXACTLY once (the told PR must be skipped); calls: $(cat "${calls}" 2>/dev/null)" >&2; failed=1; }
	grep -q '^ARGS api -X POST repos/opencharly/sdk/issues/591/comments -F body=@-$' "${calls}" || { echo "self-test: comment_stalled posted to the wrong endpoint; calls: $(cat "${calls}")" >&2; failed=1; }
	grep -q '<!-- stalled-automerge:LANDING:9d13c40bc9c5b2c6499f2247278e48d4c330797b -->' "${calls}" || { echo "self-test: the posted body lost its marker" >&2; failed=1; }
	if grep -q 'charly/issues/1369' "${calls}"; then echo "self-test: an already-told PR was posted again" >&2; failed=1; fi
	if PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_EXIT=1 comment_stalled "${lines}" 2>/dev/null; then
		echo "self-test: a failed post did not make comment_stalled fail" >&2; failed=1
	fi
	# THE WIRED CLASS-5 PATH, offline: scan_queued on the fixture posts ONE alarm to the entry's PR
	# with the marker, and fails loud when the post fails. This is the packing/POST main runs.
	line="$(PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_STDOUT='{"total_count":0}' scan_queued "$(printf '%s' "$queued")")"
	[[ "$line" == *"QUEUE-EMPTY"* ]] || { echo "self-test: scan_queued printed no alarm line; got: ${line}" >&2; failed=1; }
	grep -q '^ARGS api -X POST repos/opencharly/spec/issues/598/comments -F body=@-$' "${calls}" \
		|| { echo "self-test: scan_queued posted to the wrong URL; calls: $(cat "${calls}")" >&2; failed=1; }
	grep -q 'stalled-automerge:QUEUE-EMPTY:380991f83d3100147a02ad0956deddec7e72e908' "${calls}" \
		|| { echo "self-test: the queued alarm body lost its marker" >&2; failed=1; }
	grep -q 'dequeue and re-enqueue once' "${calls}" \
		|| { echo "self-test: the queued alarm body lost its one action" >&2; failed=1; }
	# The POST failure itself: the read SUCCEEDS (STDOUT set), only the comment POST fails; the
	# branch is proven by BOTH its exit code and its own message, so removing the handler fails here.
	local pout prc
	set +e
	pout="$(PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_STDOUT='{"total_count":0}' GH_STUB_POST_EXIT=1 scan_queued "$(printf '%s' "$queued")" 2>&1)"
	prc=$?
	set -e
	[[ "${prc}" == "2" ]] || { echo "self-test: a failed queued alarm post must return 2; got rc=${prc}" >&2; failed=1; }
	[[ "${pout}" == *"could not be told"* ]] || { echo "self-test: the post-failure handler's own message is missing; got: ${pout}" >&2; failed=1; }

	# THE ZERO-RUN READ, offline: an entry head with zero runs is the class-5 alarm; a head with
	# runs is healthy; an unreadable head fails loud (never reported healthy).
	PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_STDOUT='{"total_count":0}' queued_is_empty opencharly/spec 380991f8 \
		|| { echo "self-test: a zero-run entry head must be class-5" >&2; failed=1; }
	PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_STDOUT='{"total_count":2}' queued_is_empty opencharly/spec 380991f8 \
		&& { echo "self-test: a head WITH runs must not be class-5" >&2; failed=1; }
	set +e
	PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_EXIT=1 queued_is_empty opencharly/spec 380991f8 </dev/null >/dev/null 2>&1; qrc=$?
	set -e
	[[ "${qrc}" == "2" ]] || { echo "self-test: an unreadable head must return 2 (the failure path); got rc=${qrc}" >&2; failed=1; }
	set +e
	PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_STDOUT='{"total_count":"abc"}' queued_is_empty opencharly/spec 380991f8 </dev/null >/dev/null 2>&1; qrc=$?
	set -e
	[[ "${qrc}" == "2" ]] || { echo "self-test: a non-numeric total_count must return 2 (the failure path); got rc=${qrc}" >&2; failed=1; }
	set +e
	PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_STDOUT='{}' queued_is_empty opencharly/spec 380991f8 </dev/null >/dev/null 2>&1; qrc=$?
	set -e
	[[ "${qrc}" == "2" ]] || { echo "self-test: a missing total_count must return 2 (the failure path); got rc=${qrc}" >&2; failed=1; }
	if PATH="${stubdir}:${PATH}" GH_STUB_CALLS="${calls}" GH_STUB_EXIT=1 scan_queued "$(printf '%s' "$queued")" </dev/null >/dev/null 2>&1; then
		echo "self-test: scan_queued skipped an unreadable entry head instead of failing" >&2; failed=1
	fi
	rm -rf "${stubdir}"

	if [[ $failed -eq 0 ]]; then echo "check-stalled-automerge: self-test ok"; fi
	return $failed
}

main() {
	if [[ "${1:-}" == "--self-test" ]]; then run_self_test; return; fi

	local reply
	if ! reply="$(gh api graphql -f query="$(query)")"; then
		echo "check-stalled-automerge: could not query the org — refusing to report 'nothing stalled' from a failed read" >&2
		return 2
	fi

	# CLASS 5 — a queue entry whose synthetic head has received no required run (opencharly/.github#439).
	if ! scan_queued "$reply"; then return 2; fi

	local stalled
	stalled="$(printf '%s' "$reply" | select_stalled)"

	if [[ -z "$stalled" ]]; then
		echo "check-stalled-automerge: no armed+BEHIND, armed+DIRTY, non-resolving required-check or armed+green+CLEAN-unmerged PRs in ${ORG} — nothing is silently parked"
		return 0
	fi

	report_stalled "$stalled"
	echo
	echo "The sanctioned remedies, per class, are above (opencharly/.github#175, #186, #309). A merge, never a force-push."
	if ! comment_stalled "$stalled"; then
		echo "check-stalled-automerge: at least one stalled PR could not be told — the alarm did not reach it" >&2
		return 2
	fi
	return 1
}

main "$@"
