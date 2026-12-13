#!/usr/bin/env bash
# The DESIGN REFERENCE fetch step's own coverage.
#
# WHAT IS UNDER TEST. The reusable validator's `Fetch the design reference` step clones the
# umbrella `opencharly/opencharly` at `main` (a PR head is a branch commit, never `main`, so
# the design is always the merged design), extracts DESIGN.md and HOP.md, fails closed on an
# empty or misnamed file, and exports both through AI_REVIEW_CONTEXT_FILES. The step lives inside the reusable, which
# runs in the CALLER's repository, so the coverage EXTRACTS the shipped step's `run:` text and
# runs THAT against a stubbed `git`; the text under test IS the shipped text.
#
# WHAT IT PROVES (each case a DISCRIMINATION):
#   * a normal fetch clones `--branch main` and exports both files in AI_REVIEW_CONTEXT_FILES;
#   * an empty DESIGN.md fails closed (nonzero);
#   * an empty HOP.md fails closed (nonzero).
# The NEGATIVE CONTROL removes the `test -s` and heading checks and shows the empty cases then
# pass — so the refusals exercise the checks, not something else.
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

# A git stub: clone records its args and creates the dest + DESIGN.md; -C … answers.
mkdir -p "$STATE/bin"
cat > "$STATE/bin/git" <<'GIT'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "clone" ]; then
  printf '%s\n' "$*" >> "${GITARGS:-/dev/null}"
  last=""; for a in "$@"; do last="$a"; done
  mkdir -p "$last"
  printf '%s' "${STUB_BODY-# DESIGN.md
body
}" > "$last/DESIGN.md"
  exit 0
fi
if [ "${1:-}" = "-C" ] && [ "${3:-}" = "rev-parse" ]; then printf '%s\n' "${STUB_SHA:-designsha}"; exit 0; fi
if [ "${1:-}" = "-C" ] && [ "${3:-}" = "show" ] && [ "${4:-}" = "HEAD:HOP.md" ]; then printf '%s' "${STUB_HOP-# HOP: The Hive Optimization Protocol
body
}"; exit 0; fi
if [ "${1:-}" = "-C" ] && [ "${3:-}" = "show" ]; then printf '%s' "${STUB_BODY-# DESIGN.md
body
}"; exit 0; fi
exit 0
GIT
chmod +x "$STATE/bin/git"

# run_case <script> <expect: zero|nonzero> <name> <design body> [<HOP body>]
run_case() {
  local script="$1" want="$2" name="$3" body="$4" hop="${5-# HOP: The Hive Optimization Protocol
body}" rc
  rm -rf "$STATE/work"; mkdir -p "$STATE/work"; : > "$STATE/env"; : > "$STATE/output"; : > "$STATE/gitargs"
  rc=0
  ( cd "$STATE/work"
    STUB_SHA="designsha" STUB_BODY="$body" STUB_HOP="$hop" GITARGS="$STATE/gitargs" \
      GITHUB_WORKSPACE="$STATE/work" GITHUB_ENV="$STATE/env" GITHUB_OUTPUT="$STATE/output" \
      PATH="$STATE/bin:$PATH" bash -eo pipefail "$script" ) >"$STATE/out" 2>"$STATE/err" || rc=$?
  if [ "$want" = "zero" ]; then
    if [ "$rc" -ne 0 ]; then no "$name — expected exit 0, got $rc ($(tail -1 "$STATE/err"))"; return; fi
    if ! grep -q "AI_REVIEW_CONTEXT_FILES=$STATE/work/design-src/DESIGN.md,$STATE/work/design-src/HOP.md" "$STATE/env"; then
      no "$name — AI_REVIEW_CONTEXT_FILES was not exported"; return
    fi
    if ! grep -q -- '--branch main' "$STATE/gitargs"; then no "$name — the clone did not use --branch main"; return; fi
    if ! grep -qx 'design_sha=designsha' "$STATE/output"; then no "$name — the step did not publish design_sha, which the contract's BLOCK cites"; return; fi
    ok "$name"
  else
    if [ "$rc" -eq 0 ]; then no "$name — expected a refusal, got exit 0"; return; fi
    ok "$name"
  fi
}

run_case "$step" zero    "a normal fetch clones --branch main and exports the reference path" "# DESIGN.md
| D-CODE-1 | x |"
run_case "$step" nonzero "an empty DESIGN.md fails closed" ""
run_case "$step" nonzero "an empty HOP.md fails closed" "# DESIGN.md
| D-CODE-1 | x |" ""
run_case "$step" nonzero "a file that is not HOP.md fails closed" "# DESIGN.md
| D-CODE-1 | x |" "# Something else"

# NEGATIVE CONTROL — remove the empty/header checks; the empty case must then pass.
sed -e '/test -s design-src\/DESIGN.md/d' -e '/grep -q .* <<<"$(head -1 design-src\/DESIGN.md)"/d' \
    -e '/test -s design-src\/HOP.md/d' -e '/grep -q .* <<<"$(head -1 design-src\/HOP.md)"/d' "$step" > "$STATE/step-notest.sh"
if cmp -s "$step" "$STATE/step-notest.sh"; then
  no "negative control: the empty/header checks were not found (the test would be a tautology)"
else
  run_case "$STATE/step-notest.sh" zero "negative control: without the empty/header checks the empty design is accepted" ""
  run_case "$STATE/step-notest.sh" zero "negative control: without the empty/header checks the empty HOP.md is accepted" "# DESIGN.md
| D-CODE-1 | x |" ""
fi

echo
if [ "$bad" -eq 0 ]; then echo "design-source: OK"; exit 0; fi
echo "design-source: $bad FAILED"; exit 1
