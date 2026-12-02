#!/usr/bin/env bash
# setup-go-cache_test.sh — every actions/setup-go step in this repo's workflows states
# its cache decision explicitly, and the decision is one of the two this org allows
# (opencharly/.github#324):
#
#   cache: false                                          — the step gains nothing from a
#                                                           cache on any runner;
#   cache: ${{ runner.environment == 'github-hosted' }}   — a cache only where the runner
#                                                           starts empty.
#
# WHY. setup-go's DEFAULT is a cache that tars GOMODCACHE + GOCACHE in its post step and
# untars them on the next run. On the persistent self-hosted runners those directories
# already survive between jobs, so each save snapshotted a runner's whole accumulated
# cache (2.4-2.8 GB per entry under one shared key) and each restore wrote it back over
# the live copy until the disk ran out. A setup-go step with no `cache:` line silently
# takes that default, so the absence itself is the defect this test refuses.
#
# Offline: it reads the shipped workflow text only. A self-test first proves the
# checker rejects a step without a decision and a step with any other value.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$(mktemp -d)"
trap 'rm -rf "$STATE"' EXIT

check() {
  python3 - "$@" <<'PY'
import re, sys
from pathlib import Path

ALLOWED = {"false", "${{ runner.environment == 'github-hosted' }}"}
bad = 0
for path in sys.argv[1:]:
    lines = Path(path).read_text().splitlines()
    for i, line in enumerate(lines):
        m = re.match(r"^(\s*)(?:-\s+)?uses:\s*actions/setup-go@", line)
        if not m:
            continue
        # The step's own keys sit at the indent of `uses:` (after an optional "- ").
        step_indent = len(line) - len(line.lstrip(" -"))
        cache = None
        for nxt in lines[i + 1:]:
            if not nxt.strip() or nxt.lstrip().startswith("#"):
                continue
            ind = len(nxt) - len(nxt.lstrip())
            if ind < step_indent or (ind == step_indent and nxt.lstrip().startswith("- ")):
                break  # the next step, or the end of this job's steps
            cm = re.match(r"^\s*cache:\s*(.*?)\s*$", nxt)
            if cm:
                cache = cm.group(1)
        where = f"{path}:{i + 1}"
        if cache is None:
            print(f"FAIL {where}: actions/setup-go has no explicit `cache:` (the default caches a persistent runner's whole Go cache)")
            bad += 1
        elif cache not in ALLOWED:
            print(f"FAIL {where}: actions/setup-go `cache: {cache}` is neither `false` nor the github-hosted expression")
            bad += 1
        else:
            print(f"ok   {where}: cache: {cache}")
sys.exit(1 if bad else 0)
PY
}

# Self-test: the checker must reject a missing decision and a foreign value, and
# accept both allowed forms.
cat >"$STATE/missing.yml" <<'YAML'
jobs:
  a:
    steps:
      - uses: actions/setup-go@0000000000000000000000000000000000000000
        with:
          go-version: '1.26.4'
      - name: next
        run: true
YAML
cat >"$STATE/foreign.yml" <<'YAML'
jobs:
  a:
    steps:
      - name: Set up Go
        uses: actions/setup-go@0000000000000000000000000000000000000000
        with:
          go-version: '1.26.4'
          cache: true
YAML
cat >"$STATE/allowed.yml" <<'YAML'
jobs:
  a:
    steps:
      - uses: actions/setup-go@0000000000000000000000000000000000000000
        with:
          go-version: '1.26.4'
          # a comment between keys is skipped
          cache: false
      - name: Set up Go
        uses: actions/setup-go@0000000000000000000000000000000000000000
        with:
          go-version: '1.26.4'
          cache: ${{ runner.environment == 'github-hosted' }}
YAML
for f in missing foreign; do
  if check "$STATE/$f.yml" >"$STATE/$f.out"; then
    echo "SELF-TEST FAIL: the checker accepted $f.yml"; cat "$STATE/$f.out"; exit 1
  fi
done
check "$STATE/allowed.yml" >"$STATE/allowed.out" || { echo "SELF-TEST FAIL: the checker rejected allowed.yml"; cat "$STATE/allowed.out"; exit 1; }
echo "self-test ok: missing and foreign rejected, both allowed forms accepted"

# The shipped workflows.
mapfile -t workflows < <(grep -l 'actions/setup-go@' "$root"/.github/workflows/*.yml)
if [ "${#workflows[@]}" -eq 0 ]; then
  echo "FAIL: no workflow uses actions/setup-go — the test has nothing to judge"; exit 1
fi
check "${workflows[@]}"
echo "setup-go-cache_test: PASS"
