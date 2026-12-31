#!/usr/bin/env bash
# Looks at what build.sh made: androidopenvpn/check/library.sh [--work FOLDER] [ABI...]     (without, all three; no device needed)
# Each library has to give away JNI_OnLoad and nothing else, need nothing but Android's own libc, libm and libdl, load on
# devices with 16 KB pages, have no folder of this computer in it, and be made from what is here now. And it has to have what
# makes a mistake in C harder to use: its tables read-only once it's loaded, no stack that can be run, a guard on each
# stack frame that needs one, and the C library's own checks of lengths. OpenSSL is told that apart, so its two archives are
# looked at too, where build.sh left them (FOLDER, or androidopenvpn/build; not when only the libraries are here).
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$here/build
if [ "${1:-}" = --work ]; then work=${2:?--work needs a folder}; shift 2; fi
[ $# -gt 0 ] || set -- arm64-v8a armeabi-v7a x86_64
ndk=$(sed -n 's/^NDK=//p' "$here/build.sh") bin=""
for d in "${ANDROID_HOME:-/none}/ndk/$ndk" "$HOME/Library/Android/sdk/ndk/$ndk" "$HOME/Android/Sdk/ndk/$ndk" "${ANDROID_NDK_ROOT:-/none}"; do
	for b in "$d"/toolchains/llvm/prebuilt/*/bin; do [ -n "$bin" ] || [ ! -x "$b/llvm-readelf" ] || bin=$b; done
done
[ -n "$bin" ] || { echo "Android's NDK $ndk isn't here" >&2; exit 1; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d ' ' -f 1; }
stamp=$("$here/build.sh" --stamp)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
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
	is "tables read-only once it's loaded" "$("$bin/llvm-readelf" -lW "$so" | grep -c '^  GNU_RELRO') $("$bin/llvm-readelf" -dW "$so" | grep -c 'BIND_NOW')" "1 1"
	is "no stack that can be run" "$("$bin/llvm-readelf" -lW "$so" | awk '$1 == "GNU_STACK" { print $(NF - 1) }')" RW
	is "guards its stack" "$("$bin/llvm-nm" -Du --format=just-symbols "$so" | grep -c '^__stack_chk_fail' || true)" 1
	is "checks lengths" "$("$bin/llvm-nm" -Du --format=just-symbols "$so" | grep -qE '^__(memcpy|strlen|vsnprintf|strcpy|memset|read)_chk' && echo yes)" yes
	for a in crypto ssl; do
		if [ ! -f "$work/ssl/$abi/lib/lib$a.a" ]; then echo "--   $abi: OpenSSL's lib$a.a isn't here ($work): not looked at"; continue; fi
		"$bin/llvm-nm" -u --format=just-symbols "$work/ssl/$abi/lib/lib$a.a" > "$t/$a" 2>/dev/null
		is "OpenSSL's lib$a.a guards its stack and checks lengths" "$(grep -q '^__stack_chk_fail$' "$t/$a" && echo yes) $(grep -qE '^__[a-z]+_chk$' "$t/$a" && echo yes)" "yes yes"
	done
	is "made from what is here" "$(sed -n 1p "$here/out/stamps/$abi" 2>/dev/null)" "$stamp"
	is "the one that the stamp is for" "$(sed -n 2p "$here/out/stamps/$abi" 2>/dev/null)" "$(sha < "$so")"
	echo "     $abi: $(wc -c < "$so" | tr -d ' ') bytes, $(sha < "$so")"
done
exit $bad
