#!/usr/bin/env bash
# Builds libvpnsync-openvpn.so, what connects the Android apps' device to an OpenVPN server, for one kind of processor:
#   androidopenvpn/build.sh ABI [FOLDER]     ABI: arm64-v8a, armeabi-v7a, x86_64; FOLDER as in fetch.sh, which has to have run
# FOLDER/out/ABI/libvpnsync-openvpn.so. OpenSSL is only built when FOLDER/ssl/ABI isn't there or was made another way.
# Needs perl, make, and of Android's SDK: ndk;29.0.14206865 and cmake;3.31.5
set -euo pipefail
cd "$(dirname "$0")"
here=$PWD
NDK=29.0.14206865
API=26          # (the apps' minSdk)
abi=${1:-}
case "$abi" in
	arm64-v8a) ssl=android-arm64 ;;
	armeabi-v7a) ssl=android-arm ;;
	x86_64) ssl=android-x86_64 ;;
	*) echo "usage: build.sh arm64-v8a|armeabi-v7a|x86_64 [FOLDER]" >&2; exit 64 ;;
esac
work=$(cd "${2:-$here/build}" && pwd)
[ -d "$work/src/openvpn3" ] || { echo "nothing in $work/src: fetch.sh first" >&2; exit 1; }

sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}
ndk=$sdk/ndk/$NDK
grep -qsx "Pkg.Revision = $NDK" "$ndk/source.properties" || { echo "Android's NDK $NDK isn't in $sdk" >&2; exit 1; }
bin=""
for d in "$ndk"/toolchains/llvm/prebuilt/*/bin; do [ ! -x "$d/clang" ] || bin=$d; done
cmake=$sdk/cmake/3.31.5/bin
[ -x "$cmake/cmake" ] || { echo "cmake;3.31.5 isn't in $sdk" >&2; exit 1; }
jobs=$(getconf _NPROCESSORS_ONLN)

# Nothing of the time or of this computer's folders goes in: OpenSSL writes down when it was built and its flags, and
# takes __FILE__ as it was called. So: a fixed time, relative paths, and no flag with a folder in it.
export SOURCE_DATE_EPOCH=1700000000 LC_ALL=C TZ=UTC

# ---- OpenSSL: libcrypto.a and libssl.a, without what an OpenVPN client doesn't use
options="no-shared no-tests no-apps no-docs no-engine no-dso no-module no-legacy no-autoload-config no-ui-console
no-quic no-dtls no-ssl3 no-tls1 no-tls1_1 no-comp no-zlib no-async no-srp no-srtp no-psk no-ct no-ts no-cmp no-cms no-nextprotoneg no-sctp
no-ml-dsa no-slh-dsa no-aria no-bf no-camellia no-cast no-gost no-idea no-md4 no-mdc2 no-rc2 no-rc4 no-rc5 no-rmd160 no-seed
no-sm2 no-sm3 no-sm4 no-whirlpool no-siphash no-siv no-ec2m no-static-engine no-afalgeng no-padlockeng no-capieng no-http no-integrity-only-ciphers"
to=$work/ssl/$abi
stamp="$(cksum < "$here/build.sh") $options"
if [ "$(cat "$to/stamp" 2>/dev/null)" != "$stamp" ]; then
	rm -rf "$to" "$work/ssl-build-$abi"; mkdir -p "$to" "$work/ssl-build-$abi"
	(
		cd "$work/ssl-build-$abi"
		export ANDROID_NDK_ROOT=$ndk PATH=$bin:$PATH
		# shellcheck disable=SC2086
		perl ../src/openssl/Configure $ssl $options -D__ANDROID_API__=$API -O2 -fPIC -fvisibility=hidden -ffunction-sections -fdata-sections \
			--prefix=/vpnsync --openssldir=/vpnsync/ssl --libdir=lib > configure.log 2>&1 || { tail -n 20 configure.log >&2; exit 1; }
		make -j "$jobs" build_libs > make.log 2>&1 || { tail -n 30 make.log >&2; exit 1; }
	)
	mkdir -p "$to/lib"; cp "$work/ssl-build-$abi"/lib*.a "$to/lib/"
	cp -R "$work/src/openssl/include" "$to/include"; cp -R "$work/ssl-build-$abi/include/." "$to/include/"
	echo "$stamp" > "$to/stamp"
fi

# ---- openvpn3 and the way in from Java
b=$work/build-$abi
rm -rf "$b"
"$cmake/cmake" -G Ninja -S "$here" -B "$b" -DCMAKE_MAKE_PROGRAM="$cmake/ninja" -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" \
	-DANDROID_ABI="$abi" -DANDROID_PLATFORM=android-$API -DANDROID_STL=c++_static -DCMAKE_BUILD_TYPE=Release \
	-DSOURCES="$work/src" -DOPENSSL="$to" ${OVPN_CMAKE:-} > "$b.log" 2>&1 || { tail -n 30 "$b.log" >&2; exit 1; }
"$cmake/cmake" --build "$b" >> "$b.log" 2>&1 || { grep -E 'error|undefined' "$b.log" | head -n 40 >&2; exit 1; }
mkdir -p "$work/out/$abi"
"$bin/llvm-strip" --strip-all -o "$work/out/$abi/libvpnsync-openvpn.so" "$b/libvpnsync-openvpn.so"
echo "built: $work/out/$abi/libvpnsync-openvpn.so ($(wc -c < "$work/out/$abi/libvpnsync-openvpn.so" | tr -d ' ') bytes)"
