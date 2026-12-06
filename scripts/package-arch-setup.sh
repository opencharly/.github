#!/usr/bin/env bash
# package-arch-setup.sh — the pacman trust and repository setup every charly archlinux
# install-test needs: the release key trusted locally and the file:// repository configured.
# It runs INSIDE the archlinux container; the package name, the install command and the
# assertions stay in the calling step.
set -eo pipefail

pacman-key --init
pacman-key --populate
pacman-key --add /ws/charly.gpg
KEYID=$(gpg --show-keys --with-colons /ws/charly.gpg 2>/dev/null | awk -F: '/^pub:/ {print $5; exit}')
pacman-key --lsign-key "$KEYID"
printf '[charly]\nServer = file:///ws/repo/amd64\nSigLevel = Required\n' >> /etc/pacman.conf
pacman -Sy
