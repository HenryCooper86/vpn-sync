#!/usr/bin/env bash
# What the Windows app carries to connect its computer, for Intel and for ARM: the service's program and WireGuard's
# driver with its licence, and the licences of what is in the program, in out/amd64 and out/arm64 (or under the folder given):
#   wintunnel/build.sh [FOLDER]
# desktopApp/build.gradle.kts takes them from out/; no Windows package is made without them.
set -euo pipefail
cd "$(dirname "$0")"
out=${1:-out}
for arch in amd64 arm64; do
  # (nothing of git's in the program: the app takes another one's bytes for another version, and asks to install it again)
  GOOS=windows GOARCH=$arch CGO_ENABLED=0 go build -trimpath -buildvcs=false -ldflags "-s -w" -o "$out/$arch/vpn-sync-tunnel.exe" .
  ./fetch-dll.sh $arch "$out/$arch"
  cp vpn-sync-tunnel-LICENSES.txt "$out/$arch/"
done
