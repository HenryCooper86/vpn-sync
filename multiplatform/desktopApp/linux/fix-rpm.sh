#!/usr/bin/env bash
# fix-deb.sh's twin for the .rpm: jpackage's %post and %preun run xdg-desktop-menu, which fails where there is no
# menu folder (/etc/xdg/menus: servers, WSL, minimal installs). A failed %post only warns, but a failed %preun stops
# `rpm -e`: the app couldn't be removed. Here those commands may fail. The package is made again with rpmbuild from
# its own files, name, version, requirements and scripts (rpmrebuild would do the same, but Ubuntu has none), and
# replaces the old one. packageRpm's doLast; needs rpm (rpmbuild, rpm2cpio) and cpio.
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

guard() { sed -E '/[|][|] (true|:)[[:space:]]*$/! s/^([[:space:]]*xdg-(desktop-menu|mime|icon-resource)[[:space:]].*[^|\\])$/\1 || :/'; }
script() {     # a scriptlet's section, guarded, or nothing when the package has none
    local body
    body=$(q "%{$1}")
    [ "$body" = "(none)" ] || printf '%%%s\n%s\n\n' "$2" "$(guard <<< "$body")"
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
    script POSTIN post
    script PREUN preun
    script POSTUN postun
    echo '%files'
    echo '%defattr(-,root,root,-)'
    rpm -qpl "$rpm" | while IFS= read -r p; do
        if [ -d "$tmp/root$p" ] && [ ! -L "$tmp/root$p" ]; then echo "%dir \"$p\""; else echo "\"$p\""; fi
    done
} > "$tmp/app.spec"

rpmbuild -bb --quiet --define "_topdir $tmp/top" --define "_rpmdir $tmp/out" "$tmp/app.spec" > "$tmp/log" 2>&1 \
    || { cat "$tmp/log" "$tmp/app.spec" >&2; exit 1; }
new=$(find "$tmp/out" -name '*.rpm' | head -n 1)
[ -n "$new" ] || { cat "$tmp/log" >&2; echo "fix-rpm: rpmbuild made no package" >&2; exit 1; }
menu=$(rpm -qp --scripts "$new" | grep -E '^[[:space:]]*xdg-' || true)
if grep -vqE '[|][|] (true|:)[[:space:]]*$' <<< "$menu"; then
    echo "fix-rpm: a menu command in the scripts is still unguarded" >&2; rpm -qp --scripts "$new" >&2; exit 1
fi
[ "$(rpm -qpl "$new" | wc -l)" = "$(rpm -qpl "$rpm" | wc -l)" ] || { echo "fix-rpm: the new package hasn't the same files" >&2; exit 1; }
mv "$new" "$rpm"
echo "fix-rpm: the menu commands may fail"
