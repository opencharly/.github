#!/usr/bin/env bash
# config-install_test.sh — what the `config` check installs before it validates a repository.
#
# WHAT IT ASSERTS. The step needs one asset of a release, the binary: a release that carries
# nothing else installs, and the job's PATH gets the directory that holds it. A binary that does
# not match its published digest, and a release without a digest, fail the step.
#
# HOW IT RUNS. It extracts the SHIPPED step from config.yml and runs THAT against a stubbed `gh`,
# so a change of the step is a change of what is judged here.
#
# Usage: bash scripts/config-install_test.sh
# exit 0 clean · 1 a finding
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib-org.sh disable=SC1091
source "$ROOT/scripts/lib-org.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

extract_step_run "$ROOT/.github/workflows/config.yml" '^      - name: Install the charly release' "$WORK/step.sh"
[ -s "$WORK/step.sh" ] || { echo "  FAIL  config.yml has no install step to extract" >&2; exit 1; }

printf '#!/bin/sh\necho fixture\n' >"$WORK/asset"
DIGEST="sha256:$(sha256sum "$WORK/asset" | cut -d' ' -f1)"

# The stub answers the calls the step makes of gh, for a release whose one asset is the binary.
mkdir -p "$WORK/stub"
cat >"$WORK/stub/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
option() { # <name> <args…>: the value that follows the option
  local name="$1"; shift
  while [ $# -gt 0 ]; do [ "$1" != "$name" ] || { printf '%s' "$2"; return; }; shift; done
}
case "$1 $2" in
  "release view") echo v2026.001.0000 ;;
  "release download")
    [ "$(option --pattern "$@")" = charly-linux-amd64 ] || { echo "no assets match the file pattern" >&2; exit 1; }
    out="$(option --output "$@")"
    cp "$FIXTURE_ASSET" "${out:-$(option --dir "$@")/charly-linux-amd64}" ;;
  "api repos/opencharly/charly/releases/tags/v2026.001.0000")
    jq -r "$(option --jq "$@")" <<<"{\"assets\":[{\"name\":\"charly-linux-amd64\",\"digest\":\"$FIXTURE_DIGEST\"}]}" ;;
  *) echo "gh stub: unexpected call: $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$WORK/stub/gh"

fails=0
# run_case <name> <digest the release publishes> <want: installed|refused>
run_case() {
  local name="$1" digest="$2" want="$3" dir="$WORK/$1" rc=0 got=refused
  mkdir -p "$dir"
  : >"$dir/path"
  : >"$dir/env"
  env -u CHARLY_VERSION PATH="$WORK/stub:$PATH" RUNNER_TEMP="$dir" GITHUB_PATH="$dir/path" GITHUB_ENV="$dir/env" \
    FIXTURE_ASSET="$WORK/asset" FIXTURE_DIGEST="$digest" bash "$WORK/step.sh" >"$dir/log" 2>&1 || rc=$?
  if [ "$rc" = 0 ] && [ "$(PATH="$(cat "$dir/path"):$PATH" charly 2>/dev/null)" = fixture ]; then got=installed; fi
  if [ "$got" = "$want" ] && { [ "$want" = installed ] || [ "$rc" != 0 ]; }; then
    echo "  PASS  $name: $got (rc=$rc)"
  else
    echo "  FAIL  $name: want $want, got $got (rc=$rc)" >&2
    sed 's/^/        /' "$dir/log" >&2
    fails=$((fails + 1))
  fi
}

run_case binary-only "$DIGEST" installed
run_case digest-mismatch "sha256:$(printf '%064d' 0)" refused
run_case no-digest "" refused

[ "$fails" = 0 ] || { echo "config-install: $fails finding(s)" >&2; exit 1; }
echo "config-install: OK"
