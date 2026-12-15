#!/bin/bash
# Takes the App Store pictures from the simulator, on the app's made-up demo servers (no real server is touched):
# iPhone 6.9" (iPhone 17 Pro Max, 1320x2868) and iPad 13" (iPad Pro 13-inch (M5), 2064x2752), in English and Chinese,
# with the clock at 9:41 and full battery and signal.
#   ios/store/screenshots.sh OUTDIR                       all of them
#   ios/store/screenshots.sh OUTDIR --iphone | --ipad     one kind of device
#   ios/store/screenshots.sh OUTDIR --lang en|zh-Hans     one language
# The pictures land in OUTDIR/<iphone-6.9|ipad-13>/<en-US|zh-Hans>/NN-name.png, each folder ready to drag into
# App Store Connect. The demo's hooks are in Debug builds only, so this builds Debug for the simulator (into
# OUTDIR/derived). It runs the simulators only: no phone and no Apple account are used.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
[ $# -ge 1 ] && [ "${1#-}" = "$1" ] || { echo "usage: screenshots.sh OUTDIR [--iphone|--ipad] [--lang en|zh-Hans]" >&2; exit 64; }
out="$1"; shift
want_phone=1; want_pad=1; langs="en zh-Hans"
while [ $# -gt 0 ]; do
	case "$1" in
		--iphone) want_pad=0 ;;
		--ipad) want_phone=0 ;;
		--lang) case "${2:-}" in en|zh-Hans) langs="$2"; shift ;; *) echo "--lang is en or zh-Hans" >&2; exit 64 ;; esac ;;
		*) echo "usage: screenshots.sh OUTDIR [--iphone|--ipad] [--lang en|zh-Hans]" >&2; exit 64 ;;
	esac
	shift
done
mkdir -p "$out"; out=$(cd "$out" && pwd)
die() { echo "screenshots.sh: $*" >&2; exit 1; }

# the newest simulator of a model's name
udid_of() {
	xcrun simctl list devices available -j | python3 -I -c '
import json, sys
name = sys.argv[1]
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version = tuple(int(x) for x in runtime.rsplit("iOS-", 1)[-1].split("-")) if "iOS-" in runtime else None
    if version:
        found += [(version, d["udid"]) for d in devices if d["name"] == name]
print(sorted(found)[-1][1] if found else "")' "$1"
}

echo "building the demo app for the simulator..."
xcodebuild -project "$repo/ios/VPNSyncPhone.xcodeproj" -scheme VPNSyncPhone -configuration Debug \
	-sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath "$out/derived" \
	VPNSYNC_APP_ICON=AppIcon CODE_SIGNING_ALLOWED=NO -quiet build
app=$(ls -d "$out"/derived/Build/Products/Debug-iphonesimulator/*.app | head -n 1)
[ -d "$app" ] || die "the build left no app"
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")

# name, launch arguments (the app's DEBUG hooks: -demo, -fullScreenSheets, -screen, -tab, -device, -open)
screens=(
	"01-servers|"
	"02-server|-screen Tokyo"
	"03-traffic|-screen Tokyo -tab traffic"
	"04-device|-screen Tokyo -device macbook-pro"
	"05-people|-screen Tokyo -open people"
	"06-networks|-screen Tokyo -open networks"
)

shoot() {      # kind folder model width height
	local kind="$1" folder="$2" model="$3" w="$4" h="$5" udid
	udid=$(udid_of "$model"); [ -n "$udid" ] || die "no '$model' simulator here (Xcode -> Settings -> Components has the runtimes)"
	# (booted here and shut down at the end only if it was off before)
	local was; was=$(xcrun simctl list devices | grep "$udid" | grep -c Booted || true)
	xcrun simctl boot "$udid" 2>/dev/null || true
	xcrun simctl bootstatus "$udid" -b >/dev/null
	xcrun simctl ui "$udid" appearance light
	xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
		--cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
	xcrun simctl uninstall "$udid" "$bundle" 2>/dev/null || true
	xcrun simctl install "$udid" "$app"
	local lang
	for lang in $langs; do
		local store=en-US locale=en_US
		if [ "$lang" = zh-Hans ]; then store=zh-Hans; locale=zh_CN; fi
		mkdir -p "$out/$folder/$store"
		local s name args
		for s in "${screens[@]}"; do
			name="${s%%|*}"; args="${s#*|}"
			xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
			# ($args is split on purpose: it is a few words)
			# shellcheck disable=SC2086
			xcrun simctl launch "$udid" "$bundle" -demo YES -fullScreenSheets YES $args \
				-AppleLanguages "($lang)" -AppleLocale "$locale" >/dev/null
			sleep 9      # the demo's sheets and device pages open after 2.5 s; the charts need a moment
			xcrun simctl io "$udid" screenshot --type=png "$out/$folder/$store/$name.png" >/dev/null 2>&1
			# (the store takes no transparency, and the simulator's pictures have an alpha channel: through JPEG and back drops it)
			local pic="$out/$folder/$store/$name.png"
			sips -s format jpeg -s formatOptions 100 "$pic" --out "$pic.jpg" >/dev/null && sips -s format png "$pic.jpg" --out "$pic" >/dev/null && rm -f "$pic.jpg"
			local got; got="$(sips -g pixelWidth -g pixelHeight "$out/$folder/$store/$name.png" | awk '/pixel/ {printf "%s ", $2}')"
			[ "$got" = "$w $h " ] || echo "warning: $folder/$store/$name.png is ${got% } (the store wants $w $h)" >&2
		done
		echo "$kind $store: $(ls "$out/$folder/$store" | wc -l | tr -d ' ') pictures in $out/$folder/$store"
	done
	xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
	xcrun simctl status_bar "$udid" clear
	[ "$was" -gt 0 ] || xcrun simctl shutdown "$udid"
}

[ $want_phone -eq 0 ] || shoot iPhone iphone-6.9 "iPhone 17 Pro Max" 1320 2868
[ $want_pad -eq 0 ] || shoot iPad ipad-13 "iPad Pro 13-inch (M5)" 2064 2752
