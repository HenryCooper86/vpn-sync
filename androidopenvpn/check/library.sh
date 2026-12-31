#!/usr/bin/env bash
# Looks at what build.sh made: androidopenvpn/check/library.sh [ABI...]     (without, all three; no device needed)
# Each library has to give away JNI_OnLoad and nothing else, need nothing but Android's own libc, libm and libdl, load on
# devices with 16 KB pages, have no folder of this computer in it, and be made from what is here now.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
[ $# -gt 0 ] || set -- arm64-v8a armeabi-v7a x86_64
ndk=$(sed -n 's/^NDK=//p' "$here/build.sh") bin=""
for d in "${ANDROID_HOME:-/none}/ndk/$ndk" "$HOME/Library/Android/sdk/ndk/$ndk" "$HOME/Android/Sdk/ndk/$ndk" "${ANDROID_NDK_ROOT:-/none}"; do
	for b in "$d"/toolchains/llvm/prebuilt/*/bin; do [ -n "$bin" ] || [ ! -x "$b/llvm-readelf" ] || bin=$b; done
done
[ -n "$bin" ] || { echo "Android's NDK $ndk isn't here" >&2; exit 1; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d ' ' -f 1; }
stamp=$("$here/build.sh" --stamp)
bad=0
is() { # is WHAT HAS SHOULD
	if [ "$2" = "$3" ]; then echo "ok   $abi: $1"; else echo "FAIL $abi: $1: '$2', not '$3'"; bad=1; fi
}
for abi in "$@"; do
	so=$here/out/jniLibs/$abi/libvpnsync-openvpn.so
	[ -f "$so" ] || { echo "FAIL $abi: no library"; bad=1; continue; }
	is "gives away" "$("$bin/llvm-nm" -D --defined-only --format=just-symbols "$so" | tr '\n' ' ')" "JNI_OnLoad "
	is "needs" "$("$bin/llvm-readelf" -d "$so" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | sort | tr '\n' ' ')" "libc.so libdl.so libm.so "
	is "pages" "$("$bin/llvm-readelf" -lW "$so" | awk '$1 == "LOAD" && $NF != "0x4000"' | wc -l | tr -d ' ')" 0
	is "is stripped" "$("$bin/llvm-readelf" -SW "$so" | grep -cE '\.(symtab|debug)' || true)" 0
	is "names no folder" "$(LC_ALL=C grep -acE '/(Users|home|private|tmp|var|opt)/[A-Za-z0-9_.-]+/' "$so" || true)" 0
	is "made from what is here" "$(cat "$here/out/stamps/$abi" 2>/dev/null)" "$stamp"
	echo "     $abi: $(wc -c < "$so" | tr -d ' ') bytes, $(sha < "$so")"
done
exit $bad
