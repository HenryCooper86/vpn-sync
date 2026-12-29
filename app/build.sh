#!/bin/bash
# Builds "VPN Sync.app" (for Apple silicon and Intel) and installs it to /Applications (~/Applications where that can't be written to).
#   app/build.sh                        build and install
#   app/build.sh --no-install [--out DIR] [--ui-test-hooks]   build only: "VPN Sync.app" is left in DIR (app/build)
#   VPNSYNC_TUNNEL=1 app/build.sh ...   with what connects this Mac by itself (app/build-tunnel.sh; needs Go, and a paid Apple account to run)
set -euo pipefail
cd "$(dirname "$0")"
install=1; out=""; ui_hooks="${VPNSYNC_UI_TEST_HOOKS:-0}"
while [ $# -gt 0 ]; do
	case "$1" in
		--no-install) install=0 ;;
		--out) [ -n "${2:-}" ] || { echo "--out needs a folder" >&2; exit 64; }; out="$2"; shift ;;
		--ui-test-hooks) ui_hooks=1 ;;
		*) echo "usage: build.sh [--no-install [--out DIR]] [--ui-test-hooks]" >&2; exit 64 ;;
	esac
	shift
done
if [ -n "$out" ] && [ $install -eq 1 ]; then echo "usage: build.sh [--no-install [--out DIR]]" >&2; exit 64; fi
# (a folder typed as a relative path is meant from where the command was typed, not from app/)
case "$out" in ""|/*) ;; *) out="$OLDPWD/$out" ;; esac
# what the build needs, said before it starts (asked of xcode-select first: without the tools, swiftc only opens
# a window that offers them)
sdk=""
if xcode-select -p >/dev/null 2>&1; then sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true); fi
case "${sdk%%.*}" in
	""|*[!0-9]*) echo "building the app needs Xcode 26 or later, or its Command Line Tools: xcode-select --install" >&2
	             echo "(the vpn-sync command works without the app: ./install-mac.sh --no-app)" >&2; exit 1 ;;
esac
if [ "${sdk%%.*}" -lt 26 ]; then
	echo "building the app needs Xcode 26 or later, or its Command Line Tools; the ones here build for macOS $sdk. Update them in Software Update or the App Store." >&2
	echo "(the vpn-sync command works without the app: ./install-mac.sh --no-app)" >&2; exit 1
fi
APP="build/VPN Sync.app"; helper=""
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build

# every app source except the icon script (a new file needs no edit here)
SRC=()
for f in *.swift; do [ "$f" = make-icon.swift ] || SRC+=("$f"); done
# one build for each kind of Mac, joined into one program
SWIFTC_FLAGS=()
[ "$ui_hooks" = 1 ] && SWIFTC_FLAGS+=(-DUI_TEST_HOOKS)
tunnel=0
if [ "${VPNSYNC_TUNNEL:-}" = 1 ]; then tunnel=1; SWIFTC_FLAGS+=(-DVPNSYNC_TUNNEL); SRC+=(../apple/Link/*.swift ../apple/Engine/*.swift); fi
for arch in arm64 x86_64; do
	swiftc -swift-version 5 -O -parse-as-library -target "$arch-apple-macos14.0" \
		${SWIFTC_FLAGS[@]+"${SWIFTC_FLAGS[@]}"} \
		-o "build/VPNSync-$arch" "${SRC[@]}" ../shared/*.swift
done
lipo -create build/VPNSync-arm64 build/VPNSync-x86_64 -output "$APP/Contents/MacOS/VPNSync"
rm build/VPNSync-arm64 build/VPNSync-x86_64
cp Info.plist "$APP/Contents/Info.plist"
# "Use This Mac" (Reach Home): the program that calls the server from home, in Go
if command -v go >/dev/null 2>&1; then
	mkdir -p "$APP/Contents/Helpers"
	for arch in arm64 amd64; do
		( cd ../homegate && CGO_ENABLED=0 GOOS=darwin GOARCH=$arch go build -trimpath -ldflags "-s -w" -o "$OLDPWD/build/home-$arch" . )
	done
	lipo -create build/home-arm64 build/home-amd64 -output "$APP/Contents/Helpers/vpn-sync-home"
	rm build/home-arm64 build/home-amd64
	helper="$APP/Contents/Helpers/vpn-sync-home"
else
	echo "warning: go not found (https://go.dev); building without Use This Mac in Reach Home"
fi
# translations: one catalog for both apps (shared/Localizable.xcstrings) -> zh-Hans.lproj etc.
if xcrun --find xcstringstool >/dev/null 2>&1; then
	xcrun xcstringstool compile ../shared/Localizable.xcstrings --output-directory "$APP/Contents/Resources"
else
	echo "warning: xcstringstool not found (it comes with Xcode); building without translations"
fi
mkdir -p "$APP/Contents/Resources/lucide"
cp lucide/*.svg "$APP/Contents/Resources/lucide/"
# the command and the server bundle it uploads, so that a downloaded app has everything (it puts them in
# ~/.local when there is no command there: SelfInstall.swift)
cp ../vpn-sync "$APP/Contents/Resources/vpn-sync"
cp -R ../server "$APP/Contents/Resources/server"

# The icon in layers (app/make-icon.swift --layers), so macOS 26's Dark, Clear and Tinted styles keep the person in
# front of the glass: the app's own (the iPhone's, kept in git), or one from your picture, app/logo.local.png. actool
# makes Assets.car (CFBundleIconName; with flat pictures for macOS 14 and 15) and AppIcon.icns.
ICON=../ios/VPNSyncPhone/AppIcon.icon
if [ -f logo.local.png ]; then
	swift make-icon.swift --layers build/AppIcon.icon
	ICON=build/AppIcon.icon
fi
xcrun actool "$ICON" --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
	--app-icon AppIcon --output-partial-info-plist build/icon-info.plist >/dev/null

[ $tunnel -eq 0 ] || ./build-tunnel.sh "$APP"

# Sign with a stable identity so macOS remembers permissions (Desktop access, notifications)
# across rebuilds. Uses $VPNSYNC_SIGN_ID if set, else the first "Apple Development" or
# "Developer ID Application" certificate in the keychain, else ad hoc (permissions are then
# asked again after every rebuild).
SIGN_ID="${VPNSYNC_SIGN_ID:-}"
if [ -z "$SIGN_ID" ]; then
	SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null \
		| awk '/"(Apple Development|Developer ID Application):/ {print $2; exit}')
fi
if [ -n "$SIGN_ID" ]; then
	[ -z "$helper" ] || codesign --force --sign "$SIGN_ID" --timestamp=none --identifier local.vpn-sync.home "$helper"
	if [ $tunnel -eq 1 ]; then ./build-tunnel.sh --sign "$APP" "$SIGN_ID"; else codesign --force --sign "$SIGN_ID" --timestamp=none "$APP"; fi
	echo "signed with: $(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
else
	[ -z "$helper" ] || codesign --force --sign - --identifier local.vpn-sync.home "$helper"
	if [ $tunnel -eq 1 ]; then ./build-tunnel.sh --sign "$APP" -; else codesign --force --sign - "$APP"; fi
	echo "warning: no signing certificate found; signed ad hoc (macOS will re-ask permissions after each rebuild)"
fi
if [ $install -eq 0 ]; then
	if [ -z "$out" ]; then echo "built: $PWD/$APP"; exit 0; fi
	mkdir -p "$out"
	rm -rf "$out/VPN Sync.app"
	ditto "$APP" "$out/VPN Sync.app"
	rm -rf "$APP"
	echo "built: $out/VPN Sync.app"
	exit 0
fi
DEST=/Applications
[ -w "$DEST" ] || DEST="$HOME/Applications"
mkdir -p "$DEST"
rm -rf "$DEST/VPN Sync.app"
ditto "$APP" "$DEST/VPN Sync.app"
echo "installed: $DEST/VPN Sync.app"
# one copy on this Mac: not the one just built, nor the one where it was installed until 1.2.1
rm -rf "$APP"
if [ "$DEST" = /Applications ] && [ -d "$HOME/Applications/VPN Sync.app" ]; then
	rm -rf "$HOME/Applications/VPN Sync.app"
	echo "removed the older one: $HOME/Applications/VPN Sync.app"
fi
# a copy that's open keeps running the old one
if pgrep -f "VPN Sync.app/Contents/MacOS/VPNSync" >/dev/null; then echo "VPN Sync is open: quit and reopen it to use the new one"; fi
