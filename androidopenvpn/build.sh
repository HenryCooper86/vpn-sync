#!/usr/bin/env bash
# Builds what connects the Android apps' device to an OpenVPN server, libvpnsync-openvpn.so, for each kind of processor:
#   androidopenvpn/build.sh                 for all three: out/jniLibs/arm64-v8a, out/jniLibs/armeabi-v7a, out/jniLibs/x86_64
#   androidopenvpn/build.sh ABI...          only for these
#   androidopenvpn/build.sh --work FOLDER   (first) downloads, unpacks and builds in FOLDER, not in androidopenvpn/build
#   androidopenvpn/build.sh --log           (after that) for trying it only: the core's messages, which quote the profile, go to
#                                           logcat. It goes to FOLDER/log/ABI, never to where the apps take it from
#   androidopenvpn/build.sh --stamp         builds nothing: says what out/stamps/ABI begins with when it was made from what is here now
# out/stamps/ABI says what each was made from, and which library that is. Needs curl, patch, perl and make, and of Android's SDK the versions below:
#   sdkmanager "ndk;29.0.14206865" "cmake;3.31.5"
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
NDK=29.0.14206865
CMAKE=3.31.5
API=26          # (the apps' minSdk)
all="arm64-v8a armeabi-v7a x86_64"
work=$here/build log=OFF

sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d ' ' -f 1; }
# What a library is made from, as one number: CMakeLists.txt, build.sh, fetch.sh (which names the versions of the rest) and
# what is in jni/ and patches/. Whoever checks it works it out the same way: the files by their paths in byte order, a line
# "SHA-256, two spaces, path" each, and the SHA-256 of that.
stamp=$(cd "$here" && find CMakeLists.txt build.sh fetch.sh jni patches -type f ! -name '.*' -print | LC_ALL=C sort |
	while IFS= read -r f; do echo "$(sha < "$f")  $f"; done | sha)

if [ "${1:-}" = --stamp ]; then echo "$stamp"; exit; fi

if [ "${1:-}" = --work ]; then
	[ -n "${2:-}" ] || { echo "--work needs a folder" >&2; exit 64; }
	mkdir -p "$2"; work=$(cd "$2" && pwd); shift 2
fi
if [ "${1:-}" = --log ]; then log=ON; shift; fi
# shellcheck disable=SC2086
[ $# -gt 0 ] || set -- $all
for abi in "$@"; do
	case " $all " in *" $abi "*) ;; *) echo "usage: build.sh [--work FOLDER] [--log] [$all]" >&2; exit 64 ;; esac
done

# (a runner has several, and ANDROID_NDK_ROOT may be another version's)
ndk="" cmake=""
for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
	[ -n "$sdk" ] || continue
	if [ -z "$ndk" ] && grep -qsx "Pkg.Revision = $NDK" "$sdk/ndk/$NDK/source.properties"; then ndk=$sdk/ndk/$NDK; fi
	if [ -z "$cmake" ] && [ -x "$sdk/cmake/$CMAKE/bin/cmake" ]; then cmake=$sdk/cmake/$CMAKE/bin; fi
done
for d in "${ANDROID_NDK_ROOT:-}" "${ANDROID_NDK_HOME:-}"; do
	if [ -z "$ndk" ] && [ -n "$d" ] && grep -qsx "Pkg.Revision = $NDK" "$d/source.properties"; then ndk=$d; fi
done
[ -n "$ndk" ] || { echo "Android's NDK $NDK isn't here (ANDROID_HOME/ndk/$NDK, ANDROID_NDK_ROOT): sdkmanager \"ndk;$NDK\"" >&2; exit 1; }
[ -n "$cmake" ] || { echo "Android's CMake $CMAKE isn't here (ANDROID_HOME/cmake/$CMAKE): sdkmanager \"cmake;$CMAKE\"" >&2; exit 1; }
bin=""
for d in "$ndk"/toolchains/llvm/prebuilt/*/bin; do [ ! -x "$d/clang" ] || bin=$d; done
[ -n "$bin" ] || { echo "the NDK in $ndk has no compiler for this computer" >&2; exit 1; }
jobs=$(getconf _NPROCESSORS_ONLN)

[ "$(cat "$work/src/stamp" 2>/dev/null)" = "$("$here/fetch.sh" --stamp)" ] || "$here/fetch.sh" "$work"
"$here/check/codes.sh" "$work/src/openvpn3"

# Nothing of the time or of this computer's folders goes in: OpenSSL writes down when it was built and its flags, and
# takes __FILE__ as it was called. So: a fixed time, relative paths, and no flag with a folder in it.
export SOURCE_DATE_EPOCH=1700000000 LC_ALL=C TZ=UTC
unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS CC CXX AR RANLIB

# OpenSSL without what an OpenVPN client doesn't use
options="no-shared no-tests no-apps no-docs no-engine no-dso no-module no-legacy no-autoload-config no-ui-console
no-quic no-dtls no-ssl3 no-tls1 no-tls1_1 no-comp no-zlib no-async no-srp no-srtp no-psk no-ct no-ts no-cmp no-cms no-nextprotoneg no-sctp
no-ml-dsa no-slh-dsa no-aria no-bf no-camellia no-cast no-gost no-idea no-md4 no-mdc2 no-rc2 no-rc4 no-rc5 no-rmd160 no-seed
no-sm2 no-sm3 no-sm4 no-whirlpool no-siphash no-siv no-ec2m no-static-engine no-afalgeng no-padlockeng no-capieng no-http no-integrity-only-ciphers"
# (the last two are what the NDK's own CMake file gives the rest, which openvpn.cpp and openvpn3 are)
flags="-D__ANDROID_API__=$API -O2 -fPIC -fvisibility=hidden -ffunction-sections -fdata-sections -fstack-protector-strong -D_FORTIFY_SOURCE=2"

openssl() { # openssl TARGET: libcrypto.a and libssl.a for $abi in $ssl, unless they are there and were made the same way
	local made b=$work/ssl-build-$abi
	made="$(cat "$work/src/stamp") $NDK $1 $flags $options"
	[ "$(cat "$ssl/stamp" 2>/dev/null)" != "$made" ] || return 0
	rm -rf "$ssl" "$b"; mkdir -p "$ssl/lib" "$b"
	(
		cd "$b"
		export ANDROID_NDK_ROOT=$ndk PATH=$bin:$PATH
		# shellcheck disable=SC2086
		perl ../src/openssl/Configure "$1" $options $flags --prefix=/vpnsync --openssldir=/vpnsync/ssl --libdir=lib > configure.log 2>&1 ||
			{ tail -n 20 configure.log >&2; exit 1; }
		make -j "$jobs" build_libs > make.log 2>&1 || { tail -n 30 make.log >&2; exit 1; }
	)
	cp "$b"/lib*.a "$ssl/lib/"
	cp -R "$work/src/openssl/include" "$ssl/include"; cp -R "$b/include/." "$ssl/include/"
	echo "$made" > "$ssl/stamp"
}

for abi in "$@"; do
	ssl=$work/ssl/$abi
	case "$abi" in
		arm64-v8a) openssl android-arm64 ;;
		armeabi-v7a) openssl android-arm ;;
		x86_64) openssl android-x86_64 ;;
	esac
	b=$work/build-$abi to=$here/out/jniLibs/$abi
	if [ "$log" = ON ]; then b=$work/build-log-$abi to=$work/log/$abi; fi
	rm -rf "$b"
	"$cmake/cmake" -G Ninja -S "$here" -B "$b" -DCMAKE_MAKE_PROGRAM="$cmake/ninja" -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" \
		-DANDROID_ABI="$abi" -DANDROID_PLATFORM=android-$API -DANDROID_STL=c++_static -DCMAKE_BUILD_TYPE=Release \
		-DSOURCES="$work/src" -DOPENSSL="$ssl" -DOVPN_LOG=$log > "$b.log" 2>&1 || { tail -n 30 "$b.log" >&2; exit 1; }
	"$cmake/cmake" --build "$b" >> "$b.log" 2>&1 || { grep -E 'error|undefined' "$b.log" | head -n 40 >&2; exit 1; }
	"$bin/llvm-strip" --strip-all -o "$b/stripped.so" "$b/libvpnsync-openvpn.so"
	mkdir -p "$to"
	[ "$log" = ON ] || rm -f "$here/out/stamps/$abi"          # (never beside a library that it doesn't belong to)
	mv "$b/stripped.so" "$to/libvpnsync-openvpn.so"          # (never half a one)
	if [ "$log" = OFF ]; then
		mkdir -p "$here/out/stamps"
		printf '%s\n%s\n' "$stamp" "$(sha < "$to/libvpnsync-openvpn.so")" > "$here/out/stamps/$abi"
	fi
	echo "built: $to/libvpnsync-openvpn.so ($(wc -c < "$to/libvpnsync-openvpn.so" | tr -d ' ') bytes)"
done
