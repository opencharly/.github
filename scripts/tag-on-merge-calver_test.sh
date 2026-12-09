#!/usr/bin/env bash
# tag-on-merge-calver_test.sh — a CalVer names ONE minute (opencharly/.github#456).
#
# It extracts the SHIPPED `planCalver` from the reusable workflow and runs THAT with a fixture
# lookup — never a fake API (the choice is pure; the workflow binds the real probe). Two merges in
# one minute must get distinct tags; a tag already pointing at the merge is reused (idempotent).
#
#   bash scripts/tag-on-merge-calver_test.sh [--source <workflow.yml>]
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_file="$root/.github/workflows/tag-on-merge.yml"
if [[ "${1:-}" == "--source" ]]; then source_file="${2:?--source needs a file}"; fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sed -n '/async function planCalver/,/^            }$/p' "$source_file" > "$tmp/fn.js"
[[ -s "$tmp/fn.js" ]] || { echo "FAIL: could not extract planCalver from $source_file" >&2; exit 1; }
grep -q 'function planCalver' "$tmp/fn.js" || { echo "FAIL: extraction is empty" >&2; exit 1; }

cat "$tmp/fn.js" > "$tmp/harness.js"
cat >> "$tmp/harness.js" <<'JS'
const base = new Date('2026-12-09T09:34:37Z');
const taken = new Set();
const lookup = async (t) => (taken.has(t) ? 'other' : 'free');
const check = (c, m) => { if (!c) { console.error('FAIL: ' + m); process.exit(1); } };
(async () => {
  const first = await planCalver(base, lookup, false, 'r');
  check(first && first.free, 'the first merge takes the base minute free');
  taken.add(first.tag);
  const second = await planCalver(base, lookup, false, 'r');
  check(second && second.tag !== first.tag, `two merges in one minute must not share a name (${first.tag} vs ${second && second.tag})`);
  const ours = await planCalver(base, async () => 'ours', false, 'r');
  check(ours && ours.tag === first.tag && ours.free === false, 'a tag pointing at this merge is the idempotent reuse');
  const gm = await planCalver(base, lookup, true, 'r');
  check(gm && /^v0\.\d{7}\.\d+$/.test(gm.tag), 'a Go-module repo keeps the module form');
  console.log(`PASS: ${first.tag} then ${second.tag}; idempotent reuse; module form ${gm.tag}`);
})();
JS
node "$tmp/harness.js"
