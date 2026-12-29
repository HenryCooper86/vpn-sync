#!/usr/bin/env bash
# Gets WireGuard's signed driver, wireguard.dll, and its licence:
#   wintunnel/fetch-dll.sh amd64|arm64 FOLDER
# It isn't in the repository: its licence allows passing it on only unmodified, beside a program that uses it by its published
# interface. One version, checked before anything is taken from it: the checksum is the one WireGuard's own app is built with
# (NT_URL in https://git.zx2c4.com/wireguard-windows/tree/build.bat?h=v1.1.1; tests/server/test_pins.sh --upstream compares
# them). A newer one: change the address and the checksum here, and those of the files in dll.go, together.
set -euo pipefail
NT_URL=https://download.wireguard.com/wireguard-nt/wireguard-nt-1.1.zip
NT_SHA256=dceb30a9bc4be48cce0f74160fc88a585a2c2627366e8f846fc6658f9038dace
cd "$(dirname "$0")"
arch=${1:-} out=${2:-}
[[ $arch == amd64 || $arch == arm64 ]] && [[ -n $out ]] || { echo "usage: fetch-dll.sh amd64|arm64 FOLDER" >&2; exit 2; }
sum() { if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -c1-64; }
is() { [[ "$(sum "$1")" == "$2" ]] || { echo "$1 isn't the one that was checked: expected $2, got $(sum "$1")" >&2; exit 1; }; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 -m 300 -o "$tmp/nt.zip" "$NT_URL"
is "$tmp/nt.zip" "$NT_SHA256"
files=("wireguard-nt/bin/$arch/wireguard.dll" wireguard-nt/LICENSE.txt)
if command -v unzip > /dev/null; then unzip -q "$tmp/nt.zip" "${files[@]}" -d "$tmp"
else (cd "$tmp" && "${SYSTEMROOT:-}/System32/tar.exe" -xf nt.zip "${files[@]}"); fi # (Windows' own reads zip; Git's bash there has no unzip)
# (what the program itself compares with, before it installs or loads it)
is "$tmp/wireguard-nt/bin/$arch/wireguard.dll" "$(sed -n "s/.*dllSHA256$arch *= *\"\([0-9a-f]*\)\".*/\1/p" dll.go)"
cmp "$tmp/wireguard-nt/LICENSE.txt" wireguard-dll-LICENSE.txt || { echo "the driver's licence is another one now" >&2; exit 1; }
mkdir -p "$out"
cp "$tmp/wireguard-nt/bin/$arch/wireguard.dll" "$out/wireguard.dll"
cp "$tmp/wireguard-nt/LICENSE.txt" "$out/wireguard-dll-LICENSE.txt"
echo "wireguard.dll $arch, from ${NT_URL##*/}"
