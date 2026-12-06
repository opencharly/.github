#!/usr/bin/env bash
# package-gpg-import.sh — sourced (not executed) by each assembly step's container shell: it puts
# the release key's GNUPGHOME in place so the following gpg commands sign with it.
export GNUPGHOME=/gnupg
mkdir -p "$GNUPGHOME" && chmod 700 "$GNUPGHOME"
gpg --batch --import /ws/key.gpg
