#!/usr/bin/env bash
# fix-deb.sh's twin for the .rpm: jpackage's %post and %preun run xdg-desktop-menu, which fails where there is no
# menu folder (/etc/xdg/menus: servers, WSL, minimal installs). A failed %post only warns, but a failed %preun stops
# `rpm -e`: the app couldn't be removed. Here those commands may fail. Rewrites the .rpm in place with rpmrebuild
# (packageRpm's doLast; `apt-get install rpmrebuild` on Debian and Ubuntu).
#   fix-rpm.sh <file.rpm>
set -euo pipefail
rpm=$1
command -v rpmrebuild > /dev/null || { echo "fix-rpm: rpmrebuild is needed for the .rpm (apt-get install rpmrebuild)" >&2; exit 1; }
grep -q xdg- <<< "$(rpm -qp --scripts "$rpm")" || { echo "fix-rpm: no menu commands in the scripts; jpackage's scripts changed?" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/guard" <<'GUARD'
#!/bin/sh
exec sed -E '/[|][|] (true|:)[[:space:]]*$/! s/^([[:space:]]*xdg-(desktop-menu|mime|icon-resource)[[:space:]].*[^|\\])$/\1 || :/'
GUARD
chmod +x "$tmp/guard"
rpmrebuild --package --notest-install --directory="$tmp/out" --change-spec-whole="$tmp/guard" "$rpm" > "$tmp/log" 2>&1 \
    || { cat "$tmp/log" >&2; exit 1; }
new=$(find "$tmp/out" -name '*.rpm' | head -n 1)
[ -n "$new" ] || { cat "$tmp/log" >&2; echo "fix-rpm: rpmrebuild made no package" >&2; exit 1; }
menu=$(rpm -qp --scripts "$new" | grep -E '^[[:space:]]*xdg-' || true)
if grep -vqE '[|][|] (true|:)[[:space:]]*$' <<< "$menu"; then
    echo "fix-rpm: a menu command in the scripts is still unguarded" >&2; rpm -qp --scripts "$new" >&2; exit 1
fi
mv "$new" "$rpm"
echo "fix-rpm: the menu commands may fail"
