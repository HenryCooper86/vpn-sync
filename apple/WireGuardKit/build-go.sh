#!/bin/bash
# Builds WireGuardKit's Go part (Sources/WireGuardKitGo, with wireguard-go) into libwg-go.a, which the tunnel extensions link.
#   apple/WireGuardKit/build-go.sh                        for the Mac, the iPhone and the simulator: apple/build/<platform>/libwg-go.a
#   apple/WireGuardKit/build-go.sh PLATFORM [--out DIR]   for one (macosx, iphoneos, iphonesimulator): DIR/libwg-go.a
#   ... --archs "arm64 x86_64"                            only for these processors (else: all that the platform has)
# Needs Xcode and the version of Go that is in Sources/WireGuardKitGo/go.mod. Xcode's project and app/build.sh call it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
usage() { echo "usage: build-go.sh [macosx|iphoneos|iphonesimulator [--out DIR] [--archs \"arm64 x86_64\"]]" >&2; exit 64; }
platforms=(); out=""; archs=""
while [ $# -gt 0 ]; do
	case "$1" in
		macosx|iphoneos|iphonesimulator) platforms+=("$1") ;;
		--out) [ -n "${2:-}" ] || usage; out="$2"; shift ;;
		--archs) [ -n "${2:-}" ] || usage; archs="$2"; shift ;;
		*) usage ;;
	esac
	shift
done
if [ ${#platforms[@]} -eq 0 ]; then platforms=(macosx iphoneos iphonesimulator); [ -z "$out$archs" ] || usage; fi
[ -z "$out" ] || [ ${#platforms[@]} -eq 1 ] || usage
case "$out" in ""|/*) ;; *) out="$PWD/$out" ;; esac

# (Xcode's own steps don't have the folders of Homebrew and go.dev in their PATH)
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin"
command -v go >/dev/null 2>&1 || { echo "building the tunnel needs Go (https://go.dev)" >&2; exit 1; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/wg-go.XXXXXX"); trap 'rm -rf "$tmp"' EXIT

# Go's timers stand still while the device sleeps (mach_absolute_time), and WireGuard's have to go on: a session is dead
# after 3 minutes, asleep or not. So the runtime is built with the clock that goes on, mach_continuous_time, as upstream
# does with a patch to a copy of the whole Go. Here three files are replaced for this build only (go build -overlay).
rt="$(cd "$here/Sources/WireGuardKitGo" && go env GOROOT)/src/runtime"
json=""
for f in sys_darwin.go sys_darwin_amd64.s sys_darwin_arm64.s; do
	sed 's/mach_absolute_time/mach_continuous_time/g' "$rt/$f" > "$tmp/$f"
	# (another Go may do it another way: then this has to be looked at again)
	[ "$(diff "$rt/$f" "$tmp/$f" | grep -c '^>')" = 1 ] || { echo "Go's $f isn't as this script knows it: its clock can't be replaced" >&2; exit 1; }
	json="$json${json:+,}\"$rt/$f\":\"$tmp/$f\""
done
echo "{\"Replace\":{$json}}" > "$tmp/overlay.json"

for p in "${platforms[@]}"; do
	sim=""; all="arm64 x86_64"
	case "$p" in
		macosx) goos=darwin; os="macos${MACOSX_DEPLOYMENT_TARGET:-14.0}" ;;
		iphoneos) goos=ios; os="ios${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"; all=arm64 ;;
		iphonesimulator) goos=ios; os="ios${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"; sim=-simulator ;;
	esac
	sdk=$(xcrun --sdk "$p" --show-sdk-path)
	libs=()
	for arch in ${archs:-$all}; do
		case "$arch" in arm64) goarch=arm64 ;; x86_64) goarch=amd64 ;; *) usage ;; esac
		( cd "$here/Sources/WireGuardKitGo"
		  export GOOS=$goos GOARCH=$goarch CGO_ENABLED=1 SDKROOT="$sdk"
		  CC="$(xcrun --sdk "$p" --find clang) -target $arch-apple-$os$sim -isysroot $sdk" \
		  go build -overlay "$tmp/overlay.json" -trimpath -buildvcs=false -ldflags=-w -buildmode=c-archive -o "$tmp/$p-$arch.a" . )
		libs+=("$tmp/$p-$arch.a")
	done
	to="${out:-$here/../build/$p}"
	mkdir -p "$to"
	xcrun lipo -create "${libs[@]}" -output "$to/libwg-go.a"
	echo "built: $to/libwg-go.a ($(xcrun lipo -archs "$to/libwg-go.a"))"
done
