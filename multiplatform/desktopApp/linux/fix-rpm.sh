#!/usr/bin/env bash
# fix-deb.sh's twin for the .rpm: jpackage's %post and %preun run xdg-desktop-menu, which fails where there is no
# menu folder (/etc/xdg/menus: servers, WSL, minimal installs). A failed %post only warns, but a failed %preun stops
# `rpm -e`: the app couldn't be removed. Here those commands may fail. The package is made again with rpmbuild from
# its own files, name, version, requirements and scripts (rpmrebuild would do the same, but Ubuntu has none), and
# replaces the old one. As fix-deb.sh it also puts in what connects this computer (link/), and has a removal (not an
# upgrade) take the connection down and forget it. packageRpm's doLast; needs rpm (rpmbuild, rpm2cpio) and cpio.
#   fix-rpm.sh <file.rpm>
set -euo pipefail
rpm=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
for c in rpm rpmbuild rpm2cpio cpio; do
    command -v "$c" > /dev/null || { echo "fix-rpm: $c is needed for the .rpm" >&2; exit 1; }
done
q() { rpm -qp --qf "$1" "$rpm"; }
grep -q xdg- <<< "$(rpm -qp --scripts "$rpm")" || { echo "fix-rpm: no menu commands in the scripts; jpackage's scripts changed?" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/root" "$tmp/top" "$tmp/out"
(cd "$tmp/root" && rpm2cpio "$rpm" | cpio -idm --quiet)

link=$(cd "$(dirname "$0")" && pwd)/link
(umask 022; mkdir -p "$tmp/root/usr/lib/vpn-sync-link" "$tmp/root/usr/share/polkit-1/actions" "$tmp/root/usr/share/polkit-1/rules.d" "$tmp/root/usr/lib/systemd/system" "$tmp/root/usr/lib/NetworkManager/dispatcher.d")
install -m 755 "$link/vpn-sync-link" "$tmp/root/usr/lib/vpn-sync-link/"
install -m 755 "$link/90-vpn-sync-link" "$tmp/root/usr/lib/NetworkManager/dispatcher.d/"
install -m 644 "$link/local.vpnsync.link.policy" "$tmp/root/usr/share/polkit-1/actions/"
install -m 644 "$link/50-local.vpnsync.link.rules" "$tmp/root/usr/share/polkit-1/rules.d/"
install -m 644 "$link/vpn-sync-link.service" "$link/vpn-sync-link-block.service" "$tmp/root/usr/lib/systemd/system/"
added=(/usr/lib/vpn-sync-link/vpn-sync-link /usr/share/polkit-1/actions/local.vpnsync.link.policy
    /usr/share/polkit-1/rules.d/50-local.vpnsync.link.rules
    /usr/lib/systemd/system/vpn-sync-link.service /usr/lib/systemd/system/vpn-sync-link-block.service
    /usr/lib/NetworkManager/dispatcher.d/90-vpn-sync-link)

# (rpm's scripts get the number of copies left: 0 when the package goes, 1 or more when it's upgraded)
post='# (the app had installed it itself, from the .tar.gz: it'\''s the package'\''s now)
if [ -e /usr/lib/vpn-sync-link/from-archive ]; then
    rm -f /usr/lib/vpn-sync-link/from-archive /etc/systemd/system/vpn-sync-link.service /etc/systemd/system/vpn-sync-link-block.service \
        /etc/NetworkManager/dispatcher.d/90-vpn-sync-link
    if [ -d /run/systemd/system ]; then
        systemctl daemon-reload || :
        for u in vpn-sync-link.service vpn-sync-link-block.service; do
            if systemctl is-enabled "$u" > /dev/null 2>&1; then systemctl reenable "$u" || :; fi
        done
    fi
fi
if [ -d /run/systemd/system ]; then systemctl daemon-reload || :; fi'
preun='if [ "$1" = 0 ]; then
    if [ -x /usr/lib/vpn-sync-link/vpn-sync-link ]; then
        /usr/lib/vpn-sync-link/vpn-sync-link remove || echo "vpn-sync: the connection couldn'\''t be taken down" >&2
    fi
    # (whatever came of that: nothing would be left to lift the block with)
    if command -v nft > /dev/null 2>&1; then nft delete table inet vpn_sync_link 2> /dev/null || :; fi
    rm -f /run/systemd/system/nftables.service.d/90-vpn-sync-link.conf
fi'
postun='if [ "$1" = 0 ] && [ -d /run/systemd/system ]; then systemctl daemon-reload || :; fi'

guard() { sed -E '/[|][|] (true|:)[[:space:]]*$/! s/^([[:space:]]*xdg-(desktop-menu|mime|icon-resource)[[:space:]].*[^|\\])$/\1 || :/'; }
script() {     # a scriptlet's section: ours ($3) and then the package's, guarded; nothing when there's neither
    local body
    body=$(q "%{$1}")
    if [ "$body" = "(none)" ]; then body=""; else body=$(guard <<< "$body"); fi
    [ -z "${3:-}$body" ] || printf '%%%s\n%s\n%s\n\n' "$2" "${3:-}" "$body"
}

{
    echo "Name: $(q '%{NAME}')"
    echo "Version: $(q '%{VERSION}')"
    echo "Release: $(q '%{RELEASE}')"
    echo "Summary: $(q '%{SUMMARY}')"
    echo "License: $(q '%{LICENSE}')"
    [ "$(q '%{GROUP}')" = "(none)" ] || echo "Group: $(q '%{GROUP}')"
    [ "$(q '%{URL}')" = "(none)" ] || echo "URL: $(q '%{URL}')"
    [ "$(q '%{VENDOR}')" = "(none)" ] || echo "Vendor: $(q '%{VENDOR}')"
    echo "BuildArch: $(q '%{ARCH}')"
    echo "AutoReqProv: no"
    rpm -qp --requires "$rpm" | grep -vE '^(rpmlib\(|/bin/sh$)' | sed 's/^/Requires: /' || true
    rpm -qp --provides "$rpm" | sed 's/^/Provides: /' || true
    # recommended, not required: the app manages servers without them, and NetworkManager does without wg-quick
    printf 'Recommends: %s\n' wireguard-tools polkit
    # required: without nft the block could be put on no more, and what is worse, not be lifted when nft goes before the app does
    printf '%s: nftables\n' Requires 'Requires(preun)'
    # (the files as they are: no stripping, no build-id links, no byte-compiling)
    echo '%global __os_install_post %{nil}'
    echo '%global _build_id_links none'
    echo '%global debug_package %{nil}'
    echo '%global _binary_payload w9.xzdio'
    echo
    echo '%description'
    q '%{DESCRIPTION}'; echo; echo
    echo '%install'
    echo "cp -a '$tmp/root/.' %{buildroot}/"
    echo
    script PREIN pre
    script POSTIN post "$post"
    script PREUN preun "$preun"
    script POSTUN postun "$postun"
    echo '%files'
    echo '%defattr(-,root,root,-)'
    rpm -qpl "$rpm" | while IFS= read -r p; do
        if [ -d "$tmp/root$p" ] && [ ! -L "$tmp/root$p" ]; then echo "%dir \"$p\""; else echo "\"$p\""; fi
    done
    echo '%dir "/usr/lib/vpn-sync-link"'
    printf '"%s"\n' "${added[@]}"
} > "$tmp/app.spec"

rpmbuild -bb --quiet --define "_topdir $tmp/top" --define "_rpmdir $tmp/out" "$tmp/app.spec" > "$tmp/log" 2>&1 \
    || { cat "$tmp/log" "$tmp/app.spec" >&2; exit 1; }
new=$(find "$tmp/out" -name '*.rpm' | head -n 1)
[ -n "$new" ] || { cat "$tmp/log" >&2; echo "fix-rpm: rpmbuild made no package" >&2; exit 1; }
menu=$(rpm -qp --scripts "$new" | grep -E '^[[:space:]]*xdg-' || true)
if grep -vqE '[|][|] (true|:)[[:space:]]*$' <<< "$menu"; then
    echo "fix-rpm: a menu command in the scripts is still unguarded" >&2; rpm -qp --scripts "$new" >&2; exit 1
fi
[ "$(rpm -qpl "$new" | wc -l)" = "$(($(rpm -qpl "$rpm" | wc -l) + ${#added[@]} + 1))" ] || { echo "fix-rpm: the new package hasn't the same files and the connection's" >&2; exit 1; }
mv "$new" "$rpm"
echo "fix-rpm: the menu commands may fail"
