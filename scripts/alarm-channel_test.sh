#!/usr/bin/env bash
# The alarm channel's OWN coverage (opencharly/.github#408): the canary step and its
# FALLBACK, run from the shipped text.
#
# WHY THE COVERAGE WORKS ON THE SHIPPED TEXT. The step lives in the detector workflow and
# runs with the App token plus the workflow's own token; the fallback exists so that an
# alarm which cannot write still says so on the canary issue. Nothing in a normal run
# exercises the failure arm, so this test EXTRACTS the step's `run:` text out of
# .github/workflows/stalled-automerge-detector.yml (the same pattern as
# scripts/head-settle_test.sh and scripts/retired-sweep-arm_test.sh) and runs THAT text
# against a stub `gh`:
#
#   * the canary POST fails with the App token -> the step must post the diagnosis on
#     opencharly/.github#409 with the WORKFLOW token and exit 2;
#   * the canary POST succeeds -> the step must post and delete the canary and exit 0,
#     with NO fallback comment;
#   * control: the same failure arm over a step whose fallback was REMOVED must not post
#     the diagnosis, so the assertion has a red direction.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="${1:-$root/.github/workflows/stalled-automerge-detector.yml}"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

fail() { echo "alarm-channel_test: FAIL — $*" >&2; exit 1; }

extract_step() { # extract_step <file> <step-name>
  awk -v name="$2" '
    $0 ~ ("- name: " name) { found = 1 }
    found && /^        run: \|$/ { inrun = 1; next }
    inrun && /^      - / { exit }
    inrun { sub(/^          /, ""); print }
  ' "$1"
}

STEP="$(extract_step "$WF" "Prove the alarm channel")"
[[ -n "$STEP" ]] || fail "the canary step is not in $WF"
grep -q 'ALARM CHANNEL BROKEN' <<<"$STEP" || fail "the extracted step has no fallback"

# The step's own expressions are not expanded outside GitHub Actions; name them for the
# stub run. The step-level `env:` (GH_TOKEN: github.token) is simulated by WORKFLOW_TOKEN.
STEP="$(printf '%s\n' "$STEP" \
  | sed -e 's/\${{ steps\.app\.outputs\.token }}/$APP_TOKEN/g' \
        -e 's/\${{ github\.token }}/$WORKFLOW_TOKEN/g' \
        -e 's/\${{ github\.repository }}/opencharly\/.github/g')"

mkdir -p "$STATE/bin"
cat > "$STATE/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\t%s\n' "${GH_TOKEN:-}" "$*" >> "$STUB_LOG"
case "$*" in
  *"-X POST"*"issues/409/comments"*) echo '{"id": 409}'; exit 0 ;;
  *"-X POST"*)
    if [ "${GH_TOKEN:-}" = "app-token" ] && [ "${STUB_MODE:-fail}" = "fail" ]; then
      echo "gh: Resource not accessible by integration (HTTP 403)" >&2
      exit 1
    fi
    case "$*" in *"--jq .id"*) echo 4242 ;; *) echo '{"id":4242}' ;; esac
    exit 0 ;;
  *"-X DELETE"*) exit 0 ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$STATE/bin/gh"

run_step() { # run_step <label> <stub-mode> <step-text>
  local rc
  set +e
  PATH="$STATE/bin:$PATH" STUB_LOG="$STATE/$1.log" STUB_MODE="$2" APP_TOKEN=app-token WORKFLOW_TOKEN=workflow-token GH_TOKEN=workflow-token \
    bash -c "$3" >"$STATE/$1.out" 2>&1
  rc=$?
  set -e
  echo "$rc"
}

# ---- failing arm: the App token is refused, the fallback must speak -----------------
rc="$(run_step fail fail "$STEP")"
[[ "$rc" = "2" ]] || fail "the failing arm exited $rc, want 2"
grep -q $'^app-token\t.*-X POST repos/opencharly/opencharly/issues/1641/comments' "$STATE/fail.log" \
  || fail "the failing arm did not attempt the canary POST with the App token"
grep -q $'^workflow-token\t.*-X POST repos/opencharly/.github/issues/409/comments' "$STATE/fail.log" \
  || fail "the failing arm did not post the diagnosis with the WORKFLOW token — the alarm is silent"
grep -q "ALARM CHANNEL BROKEN" "$STATE/fail.out" || fail "the failing arm did not name the refusal"

# ---- passing arm: the canary lands, NO fallback ------------------------------------
rc="$(run_step pass pass "$STEP")"
[[ "$rc" = "0" ]] || fail "the passing arm exited $rc, want 0"
grep -q $'^app-token\t.*-X POST repos/opencharly/opencharly/issues/1641/comments' "$STATE/pass.log" \
  || fail "the passing arm did not post the canary"
grep -q $'^app-token\t.*-X DELETE' "$STATE/pass.log" || fail "the passing arm did not delete the canary"
grep -q $'^workflow-token\t.*issues/409/comments' "$STATE/pass.log" \
  && fail "the passing arm posted a fallback comment it did not need"

# ---- control: the same failing arm over a step WITHOUT the fallback must stay silent -
BROKEN="$(sed '/ALARM CHANNEL BROKEN/,/exit 2/d' <<<"$STEP")"
grep -q 'ALARM CHANNEL BROKEN' <<<"$BROKEN" && fail "control: the fixture still carries the fallback"
rc="$(run_step broken fail "$BROKEN")"
[[ "$rc" = "0" ]] || fail "control: the step without the fallback still exited $rc — the failing exit is not the fallback's"
grep -q $'^workflow-token\t.*issues/409/comments' "$STATE/broken.log" \
  && fail "control: the fixture without the fallback still posted the diagnosis"

echo "alarm-channel_test: OK (the canary is refused -> the diagnosis is posted with the workflow token and the step exits 2; a landed canary posts and removes itself with no fallback; the control without the fallback stays silent)"
