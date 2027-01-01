#!/usr/bin/env bash
# Fetches what libvpnsync-openvpn.so is made from, each in one version and checked against its SHA-256:
#   androidopenvpn/fetch.sh [FOLDER]     (default: androidopenvpn/build; build.sh runs this when it has to)
# Needs curl, tar and patch. FOLDER/dl keeps the archives, FOLDER/src has them unpacked, with OpenVPN's own patches in asio, and patches/ in openvpn3.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d ' ' -f 1; }
stamp=$(cat "$here/fetch.sh" "$here"/patches/*.patch | sha)          # (build.sh: whether what is there is what this makes)
if [ "${1:-}" = --stamp ]; then echo "$stamp"; exit; fi
work=${1:-$here/build}
mkdir -p "$work/dl"; work=$(cd "$work" && pwd)

# (LICENSES.txt names these too, and check/notices.py compares)
OPENVPN3=268396ca6762d0fbc29f3a5fa619765c3a664fa1          # release/3.11.9
OPENSSL=3.5.10
ASIO=asio-1-24-0          # (what openvpn3's deps/lib-versions names, with the same SHA-256)

get() { # get FILE SHA256 URL
	local f=$work/dl/$1 is
	if [ ! -f "$f" ] || [ "$(sha < "$f")" != "$2" ]; then
		curl -fsSL --retry 3 -o "$f.part" "$3"
		is=$(sha < "$f.part")
		[ "$is" = "$2" ] || { echo "$1 isn't what it should be: $is" >&2; rm -f "$f.part"; exit 1; }
		mv "$f.part" "$f"
	fi
}
get openvpn3.tar.gz ecf34812eca6f5b87a955e0b545c5d195d77a9808dfc985f0856ee32b1b4ecf6 "https://github.com/OpenVPN/openvpn3/archive/$OPENVPN3.tar.gz"
get openssl.tar.gz 809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03 "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL/openssl-$OPENSSL.tar.gz"
get asio.tar.gz cbcaaba0f66722787b1a7c33afe1befb3a012b5af3ad7da7ff0f6b8c9b7a8a5b "https://github.com/chriskohlhoff/asio/archive/$ASIO.tar.gz"

rm -rf "$work/src.new"; mkdir -p "$work/src.new"
for n in openvpn3 openssl asio; do
	mkdir "$work/src.new/$n"
	tar -xzf "$work/dl/$n.tar.gz" -C "$work/src.new/$n" --strip-components 1
done
for p in "$work"/src.new/openvpn3/deps/asio/patches/*.patch; do
	patch -s -p1 -d "$work/src.new/asio" < "$p"
done
for p in "$here"/patches/*.patch; do patch -s -p1 -d "$work/src.new/openvpn3" < "$p"; done
echo "$stamp" > "$work/src.new/stamp"
rm -rf "$work/src"; mv "$work/src.new" "$work/src"
echo "fetched: $work/src"
