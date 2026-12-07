#!/usr/bin/env bash
# jpackage's .deb runs xdg-desktop-menu, xdg-mime and xdg-icon-resource in its install and removal scripts, under
# `set -e`: on a system without a menu folder (/etc/xdg/menus: servers, WSL, minimal installs) they fail, and so
# does the install, leaving the package half set up (and then its removal fails the same way). The menu entry is
# a nicety: here those commands may fail without stopping the rest. Rewrites the .deb in place (packageDeb's doLast).
#   fix-deb.sh <file.deb>
set -euo pipefail
deb=$1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
dpkg-deb -R "$deb" "$tmp/p"
changed=0
for s in postinst prerm postrm; do
    f="$tmp/p/DEBIAN/$s"
    [ -f "$f" ] || continue
    before=$(cat "$f")
    sed -i -E '/[|][|] true[[:space:]]*$/! s/^([[:space:]]*xdg-(desktop-menu|mime|icon-resource)[[:space:]].*[^|\\])$/\1 || true/' "$f"
    [ "$before" = "$(cat "$f")" ] || { changed=1; echo "fix-deb: $s: the menu commands may fail"; }
done
[ $changed = 1 ] || { echo "fix-deb: no menu commands found in the scripts; jpackage's scripts changed?" >&2; exit 1; }
dpkg-deb --root-owner-group -Zxz -b "$tmp/p" "$deb" > /dev/null
