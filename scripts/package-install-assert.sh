#!/usr/bin/env bash
# package-install-assert.sh — the assertions EVERY charly package install must satisfy,
# run INSIDE the distro container after that distro's package manager installed the package.
#
# The package managers differ (apt, dnf, pacman) and stay in the calling workflow; the
# behavioural contract is this one script, so a regression in the package or its plugin
# layout fails in every distro the same way.
set -eo pipefail

# charly ships the charly-mcp systemd units and no packaged config: /etc/charly/charly.yml
# is not part of the package, so its presence is a regression.
test -f /usr/lib/systemd/system/charly-mcp.service && test -f /usr/lib/systemd/user/charly-mcp.service \
  || { echo "packaged charly-mcp units missing"; exit 1; }
test ! -e /etc/charly/charly.yml \
  || { echo "/etc/charly/charly.yml is not part of the package and must not be present"; exit 1; }

# Non-autostarting: install never enables the unit. With systemd present, is-enabled must be
# disabled (an empty answer means no manager); without it, the unit file itself must carry
# WantedBy and no enable marker may exist.
if command -v systemctl >/dev/null 2>&1; then
  state=$(systemctl is-enabled charly-mcp 2>/dev/null || true)
  case "$state" in
    ""|disabled) ;;
    *) echo "charly-mcp unexpectedly enabled: $state"; exit 1 ;;
  esac
else
  grep -q '^WantedBy=' /usr/lib/systemd/system/charly-mcp.service \
    || { echo "system unit lacks WantedBy="; exit 1; }
fi
test ! -e /etc/systemd/system/multi-user.target.wants/charly-mcp.service \
  || { echo "unexpected enable marker present"; exit 1; }

# The MCP server starts on demand: no systemd in the container, so it runs in the
# foreground and must stay up until the timeout kills it.
serve=0
(cd /tmp && timeout 5 charly mcp serve --listen 127.0.0.1:18765 >/dev/null 2>&1) || serve=$?
test "$serve" -eq 124 \
  || { echo "charly mcp serve exited $serve (expected 124 = ran until timeout)"; exit 1; }

# The default variant's welded set, asserted explicitly: each plugin-<word> is a symlink to the
# charly-lib shared host with its .providers manifest, and the host SERVES it (go-plugin handshake).
test -x /usr/lib/charly/plugins/charly-lib || { echo "charly-lib shared host missing"; exit 1; }
ls -l /usr/lib/charly/plugins
for _w in plugin-secrets plugin-feature plugin-vm plugin-doctor plugin-clean plugin-settings plugin-candy plugin-mcp plugin-review plugin-pipeline; do
  test -L "/usr/lib/charly/plugins/$_w" || { echo "$_w: plugin-<word> symlink missing"; exit 1; }
  test "$(readlink "/usr/lib/charly/plugins/$_w")" = "charly-lib" || { echo "$_w: not a symlink to charly-lib"; exit 1; }
  test -f "/usr/lib/charly/plugins/$_w.providers" || { echo "$_w.providers missing"; exit 1; }
  _fifo=/tmp/_hs.$$; mkfifo "$_fifo"
  CHARLY_PLUGIN=charly-plugin-v1 "/usr/lib/charly/plugins/$_w" >"$_fifo" 2>/dev/null &
  _p=$!
  IFS= read -r -t 3 _h < "$_fifo" || _h=
  kill "$_p" 2>/dev/null; rm -f "$_fifo"
  case "$_h" in *grpc*) ;; *) echo "$_w: shared host did not serve (got $_h)"; exit 1 ;; esac
done

# charly DISCOVERS the welded command words from the .providers manifests at startup.
grep -q "secrets" < <(charly --help 2>&1) \
  || { echo "charly did not discover the welded command words"; exit 1; }
echo "shared-host serves all 10 welded plugins + charly discovers them"
