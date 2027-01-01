#!/usr/bin/env bash
# Builds what connects the Android apps' device, libvpnsync-tunnel.so, for each kind of processor:
#   androidtunnel/build.sh                 for all three: out/jniLibs/arm64-v8a, out/jniLibs/armeabi-v7a, out/jniLibs/x86_64
#   androidtunnel/build.sh ABI...          only for these
# The apps' build.gradle.kts take it from out/jniLibs. out/stamps/ABI says what each was made from, and which library that is, and
# the apps aren't built with one that was made from something else or is another (multiplatform/tunnel-built.gradle.kts). Needs Go, and Android's NDK in the version below:
#   sdkmanager "ndk;29.0.14206865"
set -euo pipefail
cd "$(dirname "$0")"
here=$PWD
NDK=29.0.14206865
API=26          # (the apps' minSdk)
all="arm64-v8a armeabi-v7a x86_64"
# shellcheck disable=SC2086
[ $# -gt 0 ] || set -- $all
for abi in "$@"; do
	case " $all " in *" $abi "*) ;; *) echo "usage: build.sh [$all]" >&2; exit 64 ;; esac
done

# (a runner has several, and ANDROID_NDK_ROOT may be another version's)
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
ndk=""
for d in "${ANDROID_NDK_ROOT:-}" "${ANDROID_NDK_HOME:-}" ${sdk:+"$sdk/ndk/$NDK"} "$HOME/Library/Android/sdk/ndk/$NDK" "$HOME/Android/Sdk/ndk/$NDK"; do
	if [ -n "$d" ] && grep -qsx "Pkg.Revision = $NDK" "$d/source.properties"; then ndk=$d; break; fi
done
[ -n "$ndk" ] || { echo "Android's NDK $NDK isn't here (ANDROID_HOME/ndk/$NDK, ANDROID_NDK_ROOT): sdkmanager \"ndk;$NDK\"" >&2; exit 1; }
bin=""
for d in "$ndk"/toolchains/llvm/prebuilt/*/bin; do [ ! -x "$d/clang" ] || bin=$d; done
[ -n "$bin" ] || { echo "the NDK in $ndk has no compiler for this computer" >&2; exit 1; }

# exactly the Go that go.mod names, whichever is installed: LICENSES.txt says which one is in it
command -v go >/dev/null 2>&1 || { echo "building the tunnel needs Go (https://go.dev)" >&2; exit 1; }
GOTOOLCHAIN=go$(awk '$1 == "go" { print $2 }' go.mod)
export GOTOOLCHAIN GOWORK=off GOFLAGS=-mod=readonly GOEXPERIMENT=
root=$(go env GOROOT)

# Go's clock stands still while the phone sleeps (CLOCK_MONOTONIC), and WireGuard's has to go on: a session is dead after
# 3 minutes, asleep or not. So the runtime is built with the clock that goes on, CLOCK_BOOTTIME, as WireGuard's and
# AmneziaWG's own apps do with a patch to a copy of the whole Go. Here copies of the files concerned take the place of
# Go's for this build only (go build -overlay); the installed Go stays as it is. For x86_64 it's one file more than they
# patch: time.Now has its own way to the clock there, and with only the other one changed the two would differ.
clock=$here/build/clock
rm -rf "${clock:?}"; mkdir -p "$clock"
changed() { # changed FILE LINES: the copy, in which that many lines have to be other ones
	local from="$root/src/runtime/$1" to="$clock/$1" n
	sed -E -e 's/^(#define CLOCK_)MONOTONIC([[:space:]]+)1$/\1BOOTTIME\27/' -e 's/^(	MOVW	\$CLOCK_)MONOTONIC, R0$/\1BOOTTIME, R0/' \
		-e 's/^(	MOVL	\$)1(, DI \/\/ CLOCK_)MONOTONIC$/\17\2BOOTTIME/' "$from" > "$to"
	n=$(diff "$from" "$to" | grep -c '^>' || true)
	if [ "$n" != "$2" ] || grep -q CLOCK_MONOTONIC "$to"; then odd "$1"; fi
	json="$json${json:+,}\"$from\":\"$to\""
}
odd() { echo "Go's runtime/$1 isn't as this script knows it: its clock can't be replaced" >&2; exit 1; }
json=""
changed sys_linux_arm64.s 2
changed sys_linux_arm.s 2
changed sys_linux_amd64.s 1
changed time_linux_amd64.s 2
# (another Go may ask for the time in another place too)
for f in "$root"/src/runtime/*linux*.s "$root"/src/runtime/*linux*.go "$root"/src/runtime/*android*; do
	case "$f" in *_386.s|*_loong64.s|*_mips*.s|*_ppc64x.s|*_riscv64.s|*_s390x.s|*_test.go) continue ;; esac
	[ -f "$clock/${f##*/}" ] || ! grep -q CLOCK_MONOTONIC "$f" || odd "${f##*/}"
done
printf '{"Replace":{%s}}\n' "$json" > "$here/build/overlay.json"

tunnel() { # tunnel MORE...: go build for $abi, as $arch and $cc have it, with MORE of its flags
	# (nothing of git's, of this computer's folders or of the time in it: the same source makes the same bytes)
	GOOS=android GOARCH=$arch GOARM=7 GOARM64=v8.0 GOAMD64=v1 CGO_ENABLED=1 CC="$bin/$cc$API-clang" \
		CGO_CFLAGS="-O2 -Wall -Wextra -Werror" CGO_CPPFLAGS="" CGO_LDFLAGS="-Wl,-soname,libvpnsync-tunnel.so" \
		go build -overlay "$here/build/overlay.json" -buildmode=c-shared -trimpath -buildvcs=false \
		-ldflags "-s -w -buildid= -extldflags=-Wl,-z,max-page-size=16384" -o "$here/build/$abi.so" "$@" .
}

# What a library is made from, as one number: every .go and .c file that isn't a test's, go.mod, go.sum and this script,
# which between them also say which Go and which NDK. The apps' build works it out the same way, so the two have to be
# changed together: the files by their paths in byte order, a line "SHA-256, two spaces, path" each, and the SHA-256 of that.
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d ' ' -f 1; }
stamp=$(find . \( -path ./out -o -path ./build \) -prune -o -type f \
	\( -name '*.go' -o -name '*.c' -o -name go.mod -o -name go.sum -o -name build.sh \) ! -name '*_test.go' ! -path '*/testdata/*' -print |
	sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r f; do echo "$(sha < "$f")  $f"; done | sha)
mkdir -p "$here/out/stamps"

for abi in "$@"; do
	case "$abi" in
		arm64-v8a) arch=arm64 cc=aarch64-linux-android copies=sys_linux_arm64.s ;;
		armeabi-v7a) arch=arm cc=armv7a-linux-androideabi copies=sys_linux_arm.s ;;
		x86_64) arch=amd64 cc=x86_64-linux-android copies="sys_linux_amd64.s time_linux_amd64.s" ;;
	esac
	to=$here/out/jniLibs/$abi
	mkdir -p "$to"
	# Go says nothing when a path in the overlay matches none of its files: it would build with the clock that stands
	# still. So it's asked first what it is going to do (-n: nothing is built; -a: all of it is said), and there each copy
	# for this processor has to be what gets assembled.
	plan=$here/build/$abi.plan
	tunnel -a -n 2>&1 | tr -d '"' > "$plan" || { tail -n 20 "$plan" >&2; exit 1; }
	for f in $copies; do
		grep -qF -- "/${f%.s}.o $clock/$f" "$plan" || { echo "Go doesn't build with the copy of runtime/$f: the clock would be the one that stands still while the phone sleeps" >&2; exit 1; }
	done
	tunnel
	rm -f "$here/out/stamps/$abi"          # (never beside a library that it doesn't belong to)
	mv "$here/build/$abi.so" "$to/libvpnsync-tunnel.so"          # (never half a one; and without the header that comes with it)
	printf '%s\n%s\n' "$stamp" "$(sha < "$to/libvpnsync-tunnel.so")" > "$here/out/stamps/$abi"
	echo "built: $to/libvpnsync-tunnel.so ($(wc -c < "$to/libvpnsync-tunnel.so" | tr -d ' ') bytes)"
done
