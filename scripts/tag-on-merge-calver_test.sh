#!/usr/bin/env bash
# tag-on-merge-calver_test.sh — the tags of a merge.
#
# It extracts the SHIPPED `releaseTags`, `findModules` and `planCalver` from the reusable workflow and
# runs THEM with fixtures — never a fake API (they are pure; the workflow binds the real reads).
#
#   bash scripts/tag-on-merge-calver_test.sh [--source <workflow.yml>]
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_file="$root/.github/workflows/tag-on-merge.yml"
if [[ "${1:-}" == "--source" ]]; then source_file="${2:?--source needs a file}"; fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for fn in releaseTags findModules planCalver; do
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
// A tree by its sha, as git answers it: `name/` is a directory whose tree is named after it.
const find = (trees) => findModules('plugin-x', 'commit', async (sha) => trees[sha].map((n) =>
  (n.endsWith('/') ? { path: n.slice(0, -1), type: 'tree', sha: n } : { path: n, type: 'blob', sha: 'b' })));
(async () => {
  is('go.mod at the root', await find({ commit: ['README.md', 'go.mod'] }), ['']);
  is('go.mod in candy/<repo>/', await find({ commit: ['candy/'], 'candy/': ['plugin-x/'], 'plugin-x/': ['go.mod'] }), [candy]);
  is('go.mod at both', await find({ commit: ['candy/', 'go.mod'], 'candy/': ['plugin-x/'], 'plugin-x/': ['go.mod'] }), ['', candy]);
  is('no go.mod', await find({ commit: ['candy/', 'README.md'], 'candy/': ['plugin-x/'], 'plugin-x/': ['charly.yml'] }), []);
  is('go.mod in another candy', await find({ commit: ['candy/'], 'candy/': ['other/'], 'other/': ['go.mod'] }), []);
  is('a file named candy', await find({ commit: ['candy', 'go.mod'] }), ['']);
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
