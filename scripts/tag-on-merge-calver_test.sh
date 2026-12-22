#!/usr/bin/env bash
# tag-on-merge-calver_test.sh — the tags of a merge.
#
# It extracts the SHIPPED `releaseTags` and `planCalver` from the reusable workflow and runs THEM
# with a fixture lookup — never a fake API (the choice is pure; the workflow binds the real probe).
#
#   bash scripts/tag-on-merge-calver_test.sh [--source <workflow.yml>]
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_file="$root/.github/workflows/tag-on-merge.yml"
if [[ "${1:-}" == "--source" ]]; then source_file="${2:?--source needs a file}"; fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for fn in releaseTags planCalver; do
  sed -n "/function $fn(/,/^            }\$/p" "$source_file" > "$tmp/one.js"
  [[ -s "$tmp/one.js" ]] || { echo "FAIL: could not extract $fn from $source_file" >&2; exit 1; }
  cat "$tmp/one.js" >> "$tmp/fn.js"
done

cat "$tmp/fn.js" > "$tmp/harness.js"
cat >> "$tmp/harness.js" <<'JS'
const base = new Date('2026-12-09T09:04:37Z');
const candy = 'candy/plugin-x/';
let failed = 0;
const is = (what, got, want) => {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  if (!ok) failed++;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}: ${JSON.stringify(got)}${ok ? '' : `, want ${JSON.stringify(want)}`}`);
};
const plan = (dirs, held = {}) => planCalver(base, async (t) => held[t] ?? 'free', dirs);
(async () => {
  is('no Go module', await plan([]), ['v2026.343.0904']);
  is('a module at the root', await plan(['']), ['v2026.343.0904', 'v0.2026343.904']);
  is('a module in candy/', await plan([candy]), ['v2026.343.0904', 'candy/plugin-x/v0.2026343.904']);
  is('every tag is already ours', await plan([''], { 'v2026.343.0904': 'ours', 'v0.2026343.904': 'ours' }), []);
  is('only the tag that is missing', await plan([''], { 'v0.2026343.904': 'ours' }), ['v2026.343.0904']);
  is('another merge has the CalVer tag', await plan([''], { 'v2026.343.0904': 'other' }), ['v2026.343.0905', 'v0.2026343.905']);
  is('another merge has the tag in Go\'s form', await plan([''], { 'v0.2026343.904': 'other' }), ['v2026.343.0905', 'v0.2026343.905']);
  is('no free minute within the hour', await planCalver(base, async () => 'other', []), null);
  process.exit(failed ? 1 : 0);
})();
JS
node "$tmp/harness.js"
