#!/usr/bin/env bash
# The DESIGN REFERENCE fetch step's own coverage.
#
# WHAT IS UNDER TEST. The reusable validator's `Fetch the design reference` step clones
# the umbrella `opencharly/opencharly` at `main`, extracts DESIGN.md, exports it through
# `AI_REVIEW_CONTEXT_FILES`, and REFUSES a design that resolves to the PR head. The step
# lives inside the reusable, which runs in the CALLER's repository — a script here is not
# what runs there — so the coverage EXTRACTS the shipped step's `run:` text and runs THAT
# against a stubbed `git`; the text under test IS the shipped text.
#
# WHAT IT PROVES (each case a DISCRIMINATION):
#   * a normal fetch exports AI_REVIEW_CONTEXT_FILES to $GITHUB_ENV;
#   * a design that resolves to the PR head is REFUSED (nonzero);
#   * an empty DESIGN.md fails closed (nonzero).
# The NEGATIVE CONTROL neuters the head-guard in a copy and shows case 2's refusal
# disappears — so case 2 exercises the guard, not something else.
#
# usage: scripts/design-source_test.sh [--workflow <path>]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT
WF="$root/.github/workflows/pr-validator.yml"
if [[ "${1:-}" == "--workflow" ]]; then WF="$2"; fi

# shellcheck source=scripts/lib-org.sh
. "$root/scripts/lib-org.sh"
step="$STATE/step.sh"
extract_step_run "$WF" '^      - name: Fetch the design reference$' "$step"
if [[ ! -s "$step" ]]; then
  echo "FAIL  could not extract the 'Fetch the design reference' step from $WF"
  exit 1
fi

bad=0
ok()  { echo "  PASS  $*"; }
no()  { echo "  FAIL  $*"; bad=$((bad + 1)); }

# A git stub: clone creates the dest + DESIGN.md; -C <dir> rev-parse / show answer.
mkdir -p "$STATE/bin"
cat > "$STATE/bin/git" <<'GIT'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "clone" ]; then
  last=""; for a in "$@"; do last="$a"; done
  mkdir -p "$last"
  printf '%s' "${STUB_BODY-# DESIGN.md
body
}" > "$last/DESIGN.md"
  exit 0
fi
if [ "${1:-}" = "-C" ] && [ "${3:-}" = "rev-parse" ]; then printf '%s\n' "${STUB_SHA:-designsha}"; exit 0; fi
if [ "${1:-}" = "-C" ] && [ "${3:-}" = "show" ]; then printf '%s' "${STUB_BODY-# DESIGN.md
body
}"; exit 0; fi
exit 0
GIT
chmod +x "$STATE/bin/git"

# run_case <script> <expect: zero|nonzero> <name> <sha> <body>
run_case() {
  local script="$1" want="$2" name="$3" sha="$4" body="$5" rc
  rm -rf "$STATE/work"; mkdir -p "$STATE/work"; : > "$STATE/env"
  rc=0
  ( cd "$STATE/work"
    STUB_SHA="$sha" STUB_BODY="$body" PR_HEAD_SHA="headsha" \
      GITHUB_WORKSPACE="$STATE/work" GITHUB_ENV="$STATE/env" \
      PATH="$STATE/bin:$PATH" bash -eo pipefail "$script" ) >"$STATE/out" 2>"$STATE/err" || rc=$?
  if [ "$want" = "zero" ]; then
    if [ "$rc" -ne 0 ]; then no "$name — expected exit 0, got $rc ($(tail -1 "$STATE/err"))"; return; fi
    if ! grep -q "AI_REVIEW_CONTEXT_FILES=$STATE/work/design-src/DESIGN.md" "$STATE/env"; then
      no "$name — AI_REVIEW_CONTEXT_FILES was not exported"; return
    fi
    ok "$name"
  else
    if [ "$rc" -eq 0 ]; then no "$name — expected a refusal, got exit 0"; return; fi
    ok "$name"
  fi
}

run_case "$step" zero    "a normal fetch exports the reference path" designsha "# DESIGN.md
| D-CODE-1 | x |"
run_case "$step" nonzero "a design resolving to the PR head is refused" headsha "# DESIGN.md
body"
run_case "$step" nonzero "an empty DESIGN.md fails closed" designsha ""

# NEGATIVE CONTROL — neuter the head-guard; case 2's refusal must disappear.
sed 's/if \[ "\$design_sha" = "\$PR_HEAD_SHA" \]; then/if false; then/' "$step" > "$STATE/step-noguard.sh"
if cmp -s "$step" "$STATE/step-noguard.sh"; then
  no "negative control: the head-guard pattern was not found (the test would be a tautology)"
else
  run_case "$STATE/step-noguard.sh" zero "negative control: without the head-guard the PR-head design is accepted" headsha "# DESIGN.md
body"
fi

echo
if [ "$bad" -eq 0 ]; then echo "design-source: OK"; exit 0; fi
echo "design-source: $bad FAILED"; exit 1
