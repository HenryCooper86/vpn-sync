#!/bin/bash
# Archives the iPhone app for the App Store and uploads it to App Store Connect (TestFlight first; the same build
# goes to the App Store when you submit it there). Needs a paid Apple Developer account: docs/apple-release.md.
#   ios/store/upload.sh --check          check the settings and archive; nothing is uploaded
#   ios/store/upload.sh                  archive and upload
#   ios/store/upload.sh --build N        with build number N (else CURRENT_PROJECT_VERSION from the project)
#   ios/store/upload.sh --out DIR        where the archive goes (default ios/build/store)
# The settings are in ~/.config/vpn-sync/apple/apple.conf, one NAME=value per line (the folder is 700, the files 600):
#   TEAM_ID=...      your team's ID (developer.apple.com, Membership details)
#   BUNDLE_ID=...    the app's ID on the store, such as net.bionicloud.vpnsync
#   KEY_ID=...       the App Store Connect API key's ID
#   ISSUER_ID=...    the issuer ID shown above the keys list
#   KEY_PATH=...     the key file, AuthKey_<KEY_ID>.p8
# None of these is ever printed. The store build uses the public app icon, never ios/Local.xcconfig's.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
conf="${VPNSYNC_APPLE_CONF:-$HOME/.config/vpn-sync/apple/apple.conf}"

check=0; build=""; out="$repo/ios/build/store"
while [ $# -gt 0 ]; do
	case "$1" in
		--check) check=1 ;;
		--build) [ -n "${2:-}" ] || { echo "--build needs a number" >&2; exit 64; }; build="$2"; shift ;;
		--out) [ -n "${2:-}" ] || { echo "--out needs a folder" >&2; exit 64; }; out="$2"; shift ;;
		*) echo "usage: upload.sh [--check] [--build N] [--out DIR]" >&2; exit 64 ;;
	esac
	shift
done
case "$build" in ""|*[!0-9]*) [ -z "$build" ] || { echo "--build is a whole number, such as 30" >&2; exit 64; } ;; esac
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac

die() { echo "upload.sh: $*" >&2; exit 1; }
mode_of() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }

# the settings: read as text, never run, and never printed
[ -f "$conf" ] || die "no settings yet (expected $conf). docs/apple-release.md says what goes in it."
dir=$(dirname "$conf")
[ "$(mode_of "$dir")" = 700 ] || die "$dir must be private: chmod 700 '$dir'"
[ "$(mode_of "$conf")" = 600 ] || die "$conf must be private: chmod 600 '$conf'"
TEAM_ID=""; BUNDLE_ID=""; KEY_ID=""; ISSUER_ID=""; KEY_PATH=""
while IFS= read -r line || [ -n "$line" ]; do
	case "$line" in ""|"#"*) continue ;; esac
	k="${line%%=*}"; v="${line#*=}"
	[ "$k" != "$line" ] || die "$conf: a line without ="
	# (a value may be quoted; nothing in it is ever run)
	case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; \'*\') v="${v#\'}"; v="${v%\'}" ;; esac
	case "$k" in
		TEAM_ID) TEAM_ID="$v" ;; BUNDLE_ID) BUNDLE_ID="$v" ;; KEY_ID) KEY_ID="$v" ;;
		ISSUER_ID) ISSUER_ID="$v" ;; KEY_PATH) KEY_PATH="$v" ;;
		*) ;;     # (the same file serves app/notarize.sh: other names are ignored)
	esac
done < "$conf"
for k in TEAM_ID BUNDLE_ID KEY_ID ISSUER_ID KEY_PATH; do
	[ -n "${!k}" ] || die "$k is missing from $conf"
done
[[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || die "TEAM_ID in $conf should be 10 letters and digits"
[[ "$BUNDLE_ID" =~ ^[A-Za-z0-9.-]+\.[A-Za-z0-9.-]+$ ]] || die "BUNDLE_ID in $conf isn't a bundle ID (letters, digits, dots and dashes)"
[[ "$ISSUER_ID" =~ ^[0-9a-fA-F-]{36}$ ]] || die "ISSUER_ID in $conf should look like 69a6de70-03db-47e3-e053-5b8c7c11a4d1"
[[ "$KEY_ID" =~ ^[A-Z0-9]{10}$ ]] || die "KEY_ID in $conf should be 10 letters and digits"
KEY_PATH="${KEY_PATH/#\~/$HOME}"
[ -f "$KEY_PATH" ] || die "KEY_PATH in $conf: no such file"
[ "$(mode_of "$KEY_PATH")" = 600 ] || die "the API key file must be private: chmod 600 on it"
grep -q "BEGIN PRIVATE KEY" "$KEY_PATH" || die "KEY_PATH in $conf isn't an App Store Connect key (.p8)"
[ "$BUNDLE_ID" != local.vpnsync.phone ] || die "BUNDLE_ID is the one for the free personal team; the store needs an ID your team can register (net.bionicloud.vpnsync, say)"
xcode-select -p >/dev/null 2>&1 || die "needs Xcode 26 or later"
[ "$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null | cut -d. -f1)" -ge 26 ] 2>/dev/null || die "needs Xcode 26 or later (its iOS SDK)"
echo "settings ok: bundle ID $BUNDLE_ID"

auth=(-allowProvisioningUpdates -authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER_ID")
# what the store build says for itself, over anything in ios/Local.xcconfig (a command-line setting wins)
settings=(DEVELOPMENT_TEAM="$TEAM_ID" VPNSYNC_BUNDLE_ID="$BUNDLE_ID" VPNSYNC_APP_ICON=AppIcon)
if [ -n "$build" ]; then settings+=(CURRENT_PROJECT_VERSION="$build"); fi
proj="$repo/ios/VPNSyncPhone.xcodeproj"
number=${build:-$(xcodebuild -project "$proj" -scheme VPNSyncPhone -configuration Release -showBuildSettings 2>/dev/null | awk '$1 == "CURRENT_PROJECT_VERSION" {print $3; exit}')}
version=$(xcodebuild -project "$proj" -scheme VPNSyncPhone -configuration Release -showBuildSettings 2>/dev/null | awk '$1 == "MARKETING_VERSION" {print $3; exit}')
echo "version $version, build $number (App Store Connect takes each build number once per version)"

mkdir -p "$out"; chmod 700 "$out"
archive="$out/VPNSyncPhone.xcarchive"
rm -rf "$archive" "$out/export"
echo "archiving (Release)..."
xcodebuild -project "$proj" -scheme VPNSyncPhone -configuration Release -destination 'generic/platform=iOS' \
	-archivePath "$archive" -derivedDataPath "$out/derived" "${auth[@]}" "${settings[@]}" -quiet archive

# the export options: a file of ours in a private temporary folder (it holds the team ID)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
dest=upload
[ $check -eq 0 ] || dest="export"
cat > "$tmp/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>$dest</string>
	<key>teamID</key><string>$TEAM_ID</string>
	<key>signingStyle</key><string>automatic</string>
	<key>uploadSymbols</key><true/>
	<key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST
if [ $check -eq 1 ]; then
	echo "exporting the .ipa (signing it, to see that signing works; nothing is uploaded)..."
	xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/export" -exportOptionsPlist "$tmp/export.plist" "${auth[@]}"
	echo "check passed. The archive is in $out; run again without --check to upload it."
	exit 0
fi
echo "uploading to App Store Connect..."
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/export" -exportOptionsPlist "$tmp/export.plist" "${auth[@]}"
echo "uploaded: build $number of $version. It shows in App Store Connect, under TestFlight, after Apple has processed it (a few minutes to an hour)."
