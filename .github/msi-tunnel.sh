#!/usr/bin/env bash
# Whether what the .msi installs has what connects the computer, byte for byte as wintunnel/build.sh left it (Windows):
#   .github/msi-tunnel.sh FILE.msi FOLDER
set -euo pipefail
msi=$(cygpath -w "$1")
built=$2
tmp=$(mktemp -d)
# (unpacked, not installed)
powershell -NoProfile -Command "\$p = Start-Process msiexec -ArgumentList '/a','\"$msi\"','/qn','TARGETDIR=\"$(cygpath -w "$tmp")\"' -Wait -PassThru; exit \$p.ExitCode"
for arch in amd64 arm64; do
  for file in vpn-sync-tunnel.exe wireguard.dll wireguard-dll-LICENSE.txt vpn-sync-tunnel-LICENSES.txt; do
    there=$(find "$tmp" -path "*/resources/tunnel/$arch/$file" | head -n 1)
    [ -n "$there" ] || { echo "::error::the .msi doesn't carry tunnel/$arch/$file"; exit 1; }
    cmp "$there" "$built/$arch/$file" || { echo "::error::the .msi's tunnel/$arch/$file isn't the one that was built"; exit 1; }
    echo "in the .msi: ${there#"$tmp"/}"
  done
done
rm -rf "$tmp"
