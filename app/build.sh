#!/bin/bash
# Builds "VPN Sync.app" and installs it to /Applications (~/Applications where that can't be written to).
set -euo pipefail
cd "$(dirname "$0")"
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
APP="build/VPN Sync.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/AppIcon.iconset

# every app source except the icon script (a new file needs no edit here)
SRC=()
for f in *.swift; do [ "$f" = make-icon.swift ] || SRC+=("$f"); done
swiftc -swift-version 5 -O -parse-as-library -target arm64-apple-macos14.0 \
	-o "$APP/Contents/MacOS/VPNSync" "${SRC[@]}" ../shared/*.swift
cp Info.plist "$APP/Contents/Info.plist"
# translations: one catalog for both apps (shared/Localizable.xcstrings) -> zh-Hans.lproj etc.
if xcrun --find xcstringstool >/dev/null 2>&1; then
	xcrun xcstringstool compile ../shared/Localizable.xcstrings --output-directory "$APP/Contents/Resources"
else
	echo "warning: xcstringstool not found (it comes with Xcode); building without translations"
fi
mkdir -p "$APP/Contents/Resources/lucide"
cp lucide/*.svg "$APP/Contents/Resources/lucide/"

swift make-icon.swift build/icon-1024.png
for s in 16 32 128 256 512; do
	sips -z $s $s build/icon-1024.png --out "build/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
	sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "build/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" build/AppIcon.iconset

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
	codesign --force --sign "$SIGN_ID" --timestamp=none "$APP"
	echo "signed with: $(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
else
	codesign --force --sign - "$APP"
	echo "warning: no signing certificate found; signed ad hoc (macOS will re-ask permissions after each rebuild)"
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
