#!/usr/bin/env bash
# jpackage's .deb runs xdg-desktop-menu, xdg-mime and xdg-icon-resource in its install and removal scripts, under
# `set -e`: on a system without a menu folder (/etc/xdg/menus: servers, WSL, minimal installs) they fail, and so
# does the install, leaving the package half set up (and then its removal fails the same way). The menu entry is
# a nicety: here those commands may fail without stopping the rest.
# And it puts in what connects this computer (link/: the helper that runs as root, who may run it, its two services, what
# NetworkManager tells it),
# recommends what that needs, and has the removal of the package take down the connection and forget it (an upgrade
# leaves it). Rewrites the .deb in place (packageDeb's doLast).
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

link=$(cd "$(dirname "$0")" && pwd)/link
(umask 022; mkdir -p "$tmp/p/usr/lib/vpn-sync-link" "$tmp/p/usr/share/polkit-1/actions" "$tmp/p/usr/lib/systemd/system" "$tmp/p/usr/lib/NetworkManager/dispatcher.d")
install -m 755 "$link/vpn-sync-link" "$tmp/p/usr/lib/vpn-sync-link/"
install -m 755 "$link/90-vpn-sync-link" "$tmp/p/usr/lib/NetworkManager/dispatcher.d/"
install -m 644 "$link/local.vpnsync.link.policy" "$tmp/p/usr/share/polkit-1/actions/"
install -m 644 "$link/vpn-sync-link.service" "$link/vpn-sync-link-block.service" "$tmp/p/usr/lib/systemd/system/"

# recommended, not required: the app manages servers without them, and NetworkManager does without wg-quick
want='wireguard-tools, nftables, pkexec | policykit-1'
if grep -q '^Recommends:' "$tmp/p/DEBIAN/control"; then sed -i "s/^Recommends:.*/&, $want/" "$tmp/p/DEBIAN/control"
else sed -i "/^Description:/i Recommends: $want" "$tmp/p/DEBIAN/control"; fi

# add <script> (stdin): put before what the script does already, which may end early
add() {
    local f="$tmp/p/DEBIAN/$1" body
    body=$(cat)
    [ -f "$f" ] || printf '#!/bin/sh\nset -e\n' > "$f"
    { head -n 1 "$f"; printf '%s\n' "$body"; tail -n +2 "$f"; } > "$f.new"
    mv "$f.new" "$f"
    chmod 755 "$f"
}
add postinst <<'S'
if [ "$1" = configure ]; then
    # (the app had installed it itself, from the .tar.gz: it's the package's now)
    if [ -e /usr/lib/vpn-sync-link/from-archive ]; then
        rm -f /usr/lib/vpn-sync-link/from-archive /etc/systemd/system/vpn-sync-link.service /etc/systemd/system/vpn-sync-link-block.service \
            /etc/NetworkManager/dispatcher.d/90-vpn-sync-link
        if [ -d /run/systemd/system ]; then
            systemctl daemon-reload || true
            for u in vpn-sync-link.service vpn-sync-link-block.service; do
                if systemctl is-enabled "$u" > /dev/null 2>&1; then systemctl reenable "$u" || true; fi
            done
        fi
    fi
    if [ -d /run/systemd/system ]; then systemctl daemon-reload || true; fi
fi
S
add prerm <<'S'
# only when the package goes: an upgrade leaves the connection, its profile and "connect when this computer starts"
if [ "$1" = remove ] && [ -x /usr/lib/vpn-sync-link/vpn-sync-link ]; then
    /usr/lib/vpn-sync-link/vpn-sync-link remove || echo "vpn-sync: the connection couldn't be taken down" >&2
fi
S
add postrm <<'S'
if [ "$1" = remove ] && [ -d /run/systemd/system ]; then systemctl daemon-reload || true; fi
S
dpkg-deb --root-owner-group -Zxz -b "$tmp/p" "$deb" > /dev/null
