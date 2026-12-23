#!/usr/bin/env bash
# config-corpus_test.sh — the `config` check proves that a committed corpus is the generator's.
#
# It extracts the SHIPPED step from config.yml and runs THAT in a git tree against a stub `charly`
# that writes one corpus. A tree that holds that corpus passes. A changed file, a missing file, a
# file the generator removes, and a generator that fails each fail the step; so does a hand edit
# beside a drift gate of the repository's own that says yes.
#
# Usage: bash scripts/config-corpus_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib-org.sh disable=SC1091
source "$ROOT/scripts/lib-org.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

extract_step_run "$ROOT/.github/workflows/config.yml" '^      - name: The committed corpus is what charly generates' "$WORK/step.sh"
[ -s "$WORK/step.sh" ] || { echo "  FAIL  config.yml has no corpus step to extract" >&2; exit 1; }

mkdir -p "$WORK/stub"
cat >"$WORK/stub/charly" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "$1 $2 $3 $5" = "marketplace generate --root --out" ] || { echo "charly stub: unexpected call: $*" >&2; exit 2; }
[ -z "${STUB_FAILS:-}" ] || exit 1
echo generated >"$6/DISPATCHER.md"
mkdir -p "$6/skills"
echo generated >"$6/skills/a.md"
rm -f "$6/skills/retired.md"
EOF
chmod +x "$WORK/stub/charly"

fails=0
# run_case <name> <want: pass|fail> <shell that edits the tree before the commit> [env…]
run_case() {
  local name="$1" want="$2" edit="$3" dir="$WORK/tree-$1" got=pass
  shift 3
  mkdir -p "$dir/skills"
  echo generated >"$dir/DISPATCHER.md"
  echo generated >"$dir/skills/a.md"
  (cd "$dir" && eval "$edit" && git init -q && git add -A \
    && git -c user.name=t -c user.email=t@invalid commit -qm t)
  (cd "$dir" && env "$@" PATH="$WORK/stub:$PATH" bash "$WORK/step.sh") >"$WORK/$name.log" 2>&1 || got=fail
  if [ "$got" = "$want" ]; then
    echo "  PASS  $name"
  else
    echo "  FAIL  $name: want $want, got $got"; sed 's/^/        /' "$WORK/$name.log"; fails=$((fails + 1))
  fi
}

run_case clean pass :
run_case edited fail 'echo by-hand >>DISPATCHER.md'
run_case missing fail 'rm skills/a.md'
run_case retired fail 'echo old >skills/retired.md'
run_case own-gate-off fail 'echo by-hand >>DISPATCHER.md; mkdir scripts; echo "exit 0" >scripts/drift-gate.sh'
run_case generator-fails fail : STUB_FAILS=1

[ "$fails" = 0 ] || { echo "config-corpus_test: $fails finding(s)"; exit 1; }
echo "config-corpus_test: OK"
