#!/bin/bash
# The Mac's tunnel, a system extension (apple/Tunnel, apple/Mac), for Apple silicon and Intel. app/build.sh runs this for builds
# with VPNSYNC_TUNNEL=1 and nothing else does: without that, the app has no trace of it.
#   app/build-tunnel.sh APP              builds it into APP/Contents/Library/SystemExtensions, not signed
#   app/build-tunnel.sh --sign APP ID    signs it, and then APP, with the identity ID (- : ad hoc)
# macOS only loads it when both have a provisioning profile with the Network Extensions capability, which needs a paid
# account: $VPNSYNC_APP_PROFILE and $VPNSYNC_TUNNEL_PROFILE (.provisionprofile files). With them, --sign puts them in and signs
# with the entitlements of apple/Mac; without them it signs with none, and the app works except for connecting this Mac.
set -euo pipefail
sign=0; id=""
if [ "${1:-}" = --sign ]; then sign=1; id="${3:-}"; shift; [ -n "$id" ] || { echo "--sign needs an identity" >&2; exit 64; }; fi
[ -d "${1:-}/Contents" ] || { echo "usage: build-tunnel.sh APP | --sign APP ID" >&2; exit 64; }
app=$(cd "$1" && pwd)
cd "$(dirname "$0")/.."
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1"; }
app_id=$(plist "$app/Contents/Info.plist" CFBundleIdentifier)
ext="$app/Contents/Library/SystemExtensions/$app_id.tunnel.systemextension"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-tunnel.XXXXXX"); trap 'rm -rf "$tmp"' EXIT

if [ $sign -eq 1 ]; then
	[ -d "$ext" ] || { echo "no tunnel in $app" >&2; exit 1; }
	if [ -z "${VPNSYNC_APP_PROFILE:-}" ] || [ -z "${VPNSYNC_TUNNEL_PROFILE:-}" ]; then
		codesign --force --sign "$id" --timestamp=none "$ext"
		codesign --force --sign "$id" --timestamp=none "$app"
		echo "note: signed without provisioning profiles (VPNSYNC_APP_PROFILE, VPNSYNC_TUNNEL_PROFILE): macOS won't load the tunnel"
		exit 0
	fi
	# (the team, and whose profile it is, are read from the profile itself)
	for one in App Tunnel; do
		to="$app"; want="$app_id"; from="$VPNSYNC_APP_PROFILE"
		if [ $one = Tunnel ]; then to="$ext"; want="$app_id.tunnel"; from="$VPNSYNC_TUNNEL_PROFILE"; fi
		security cms -D -i "$from" -o "$tmp/$one.plist" 2>/dev/null || { echo "not a provisioning profile: $from" >&2; exit 1; }
		team=$(plist "$tmp/$one.plist" TeamIdentifier:0)
		[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo "no team in $from" >&2; exit 1; }
		[ "$(plist "$tmp/$one.plist" Entitlements:com.apple.application-identifier)" = "$team.$want" ] || { echo "$from isn't for $want" >&2; exit 1; }
		sed -e "s/TEAM_ID/$team/g" -e "s/APP_ID/$app_id/g" "apple/Mac/$one.entitlements" > "$tmp/$one.entitlements"
		cp "$from" "$to/Contents/embedded.provisionprofile"
	done
	/usr/libexec/PlistBuddy -c "Set :NetworkExtension:NEMachServiceName $team.$app_id.tunnel" "$ext/Contents/Info.plist"
	codesign --force --sign "$id" --timestamp=none --options runtime --entitlements "$tmp/Tunnel.entitlements" "$ext"
	codesign --force --sign "$id" --timestamp=none --options runtime --entitlements "$tmp/App.entitlements" "$app"
	exit 0
fi

apple/WireGuardKit/build-go.sh macosx --out "$tmp"
K=apple/WireGuardKit/Sources
for arch in arm64 x86_64; do
	for f in key x25519; do xcrun --sdk macosx clang -O2 -target "$arch-apple-macos14.0" -c "$K/WireGuardKitC/$f.c" -o "$tmp/$f-$arch.o"; done
	xcrun --sdk macosx swiftc -swift-version 5 -O -target "$arch-apple-macos14.0" -module-name VPNSyncTunnel -import-objc-header apple/Tunnel/Bridging-Header.h \
		-o "$tmp/tunnel-$arch" apple/Mac/main.swift apple/Link/*.swift apple/Tunnel/*.swift $K/WireGuardKit/*.swift \
		"$tmp/key-$arch.o" "$tmp/x25519-$arch.o" -L "$tmp" -lwg-go -lresolv
done
rm -rf "$ext"
mkdir -p "$ext/Contents/MacOS" "$ext/Contents/Resources"
xcrun lipo -create "$tmp/tunnel-arm64" "$tmp/tunnel-x86_64" -output "$ext/Contents/MacOS/$app_id.tunnel"
sed "s/APP_ID/$app_id/g" apple/Mac/Info.plist > "$ext/Contents/Info.plist"
for k in CFBundleShortVersionString CFBundleVersion; do
	/usr/libexec/PlistBuddy -c "Set :$k $(plist "$app/Contents/Info.plist" $k)" "$ext/Contents/Info.plist"
done
# (a number of its own for every build, after the app's: macOS keeps the extension it has when the new one's number is the same,
# and a rebuilt one would never be installed. The app's own number stays as it is)
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(plist "$app/Contents/Info.plist" CFBundleVersion).$(date +%s)" "$ext/Contents/Info.plist"
plutil -lint -s "$ext/Contents/Info.plist"
xcrun xcstringstool compile apple/Mac/InfoPlist.xcstrings --output-directory "$ext/Contents/Resources"
cp apple/WireGuardKit/VPNSyncTunnel-LICENSES.txt "$ext/Contents/Resources/"
echo "built the tunnel: ${ext#"$app/"}"
