#!/bin/bash
# Signs "VPN Sync.app" with a Developer ID Application certificate (hardened runtime, secure timestamp), has Apple
# notarize it, staples the ticket and checks what Gatekeeper says. Needs a paid Apple Developer account: docs/apple-release.md.
# A Mac that downloads the app then opens it without the "can't be checked for malware" warning.
#   app/notarize.sh [--app PATH]        sign, notarize, staple, check (the app: app/build/VPN Sync.app, from build.sh --no-install)
#   app/notarize.sh --sign-only         sign and check the signature, then stop: no account needed, any signing identity
#                                       does (so it is how to try the signing here with an Apple Development one)
#   app/notarize.sh --profile NAME      use credentials kept with: xcrun notarytool store-credentials NAME
# The identity: $VPNSYNC_SIGN_ID, else the first "Developer ID Application" one ($VPNSYNC_KEYCHAIN says which keychain).
# The notary's login, when there is no --profile: an App Store Connect API key, from APPLE_API_KEY_PATH,
# APPLE_API_KEY_ID and APPLE_API_ISSUER_ID (that is how the release workflow gives it), else KEY_PATH, KEY_ID and
# ISSUER_ID in ~/.config/vpn-sync/apple/apple.conf (the file ios/store/upload.sh reads). Nothing of it is printed.
# No entitlements: the app is not sandboxed and the hardened runtime stops nothing it does (it starts /usr/bin/ssh,
# ssh-keygen, security and scutil as programs of their own, loads no plug-ins, and sends no Apple events).
set -euo pipefail
cd "$(dirname "$0")"
app="build/VPN Sync.app"; sign_only=0; profile="${VPNSYNC_NOTARY_PROFILE:-}"
while [ $# -gt 0 ]; do
	case "$1" in
		--app) [ -n "${2:-}" ] || { echo "--app needs the app's path" >&2; exit 64; }; app="$2"; shift ;;
		--sign-only) sign_only=1 ;;
		--profile) [ -n "${2:-}" ] || { echo "--profile needs a name" >&2; exit 64; }; profile="$2"; shift ;;
		*) echo "usage: notarize.sh [--app PATH] [--sign-only] [--profile NAME]" >&2; exit 64 ;;
	esac
	shift
done
# (a path typed relative is meant from where the command was typed)
case "$app" in /*) ;; *) app="$OLDPWD/$app" ;; esac
die() { echo "notarize.sh: $*" >&2; exit 1; }
[ -d "$app/Contents/MacOS" ] || die "no app at '$app': build it first: app/build.sh --no-install"

# the identity to sign with
kc=(); [ -z "${VPNSYNC_KEYCHAIN:-}" ] || kc=(--keychain "$VPNSYNC_KEYCHAIN")
sign_id="${VPNSYNC_SIGN_ID:-}"
if [ -z "$sign_id" ]; then
	pattern='"Developer ID Application:'
	[ $sign_only -eq 0 ] || pattern='"(Developer ID Application|Apple Development):'
	sign_id=$(security find-identity -v -p codesigning ${VPNSYNC_KEYCHAIN:+"$VPNSYNC_KEYCHAIN"} 2>/dev/null | awk -v p="$pattern" '$0 ~ p {print $2; exit}')
fi
[ -n "$sign_id" ] || die "no \"Developer ID Application\" certificate in the keychain. Make one at developer.apple.com (Certificates), or try the signing alone with --sign-only"

# the notary's login: chosen before anything is signed, so a missing one fails early
auth=()
if [ $sign_only -eq 0 ]; then
	if [ -n "$profile" ]; then
		auth=(--keychain-profile "$profile")
	else
		key="${APPLE_API_KEY_PATH:-}"; kid="${APPLE_API_KEY_ID:-}"; iss="${APPLE_API_ISSUER_ID:-}"
		conf="${VPNSYNC_APPLE_CONF:-$HOME/.config/vpn-sync/apple/apple.conf}"
		if [ -z "$key$kid$iss" ] && [ -f "$conf" ]; then
			# (read as text, never run)
			while IFS= read -r line || [ -n "$line" ]; do
				v="${line#*=}"; case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; esac
				case "$line" in KEY_PATH=*) key="${v/#\~/$HOME}" ;; KEY_ID=*) kid="$v" ;; ISSUER_ID=*) iss="$v" ;; esac
			done < "$conf"
		fi
		if [ -z "$key" ] || [ -z "$kid" ] || [ -z "$iss" ]; then
			die "no login for Apple's notary service: give --profile NAME, or the API key in $conf (docs/apple-release.md)"
		fi
		[ -f "$key" ] || die "the API key file isn't there"
		auth=(--key "$key" --key-id "$kid" --issuer "$iss")
	fi
fi

# (a build with VPNSYNC_TUNNEL=1 that was signed without provisioning profiles: Apple would take it, and macOS wouldn't load
# what connects the Mac. Said before anything is signed or sent)
for ext in "$app/Contents/Library/SystemExtensions/"*.systemextension; do
	[ -d "$ext" ] || continue
	[ ! -f "$app/Contents/embedded.provisionprofile" ] || [ ! -f "$ext/Contents/embedded.provisionprofile" ] || continue
	echo "warning: this app has the part that connects the Mac, but not both provisioning profiles: macOS won't load it" >&2
	[ $sign_only -eq 1 ] || die "not sent to Apple. Build it with VPNSYNC_APP_PROFILE and VPNSYNC_TUNNEL_PROFILE (docs/apple-release.md)"
done

# every program inside goes first (a signature covers what is inside, so the outer one is last), then the app
while IFS= read -r f; do
	kind=$(file -b "$f")
	case "$kind" in *Mach-O*)
		codesign --force --sign "$sign_id" ${kc[@]+"${kc[@]}"} --options runtime --timestamp "$f" ;;
	esac
done < <(find "$app/Contents" -type f ! -path "$app/Contents/MacOS/VPNSync" ! -path "$app/Contents/Library/SystemExtensions/*" )
# (a build with VPNSYNC_TUNNEL=1 has entitlements, its own and its system extension's: app/build.sh put them in, and they stay)
keep=()
for ext in "$app/Contents/Library/SystemExtensions/"*.systemextension; do
	[ -d "$ext" ] || continue
	keep=(--preserve-metadata=entitlements)
	codesign --force --sign "$sign_id" ${kc[@]+"${kc[@]}"} "${keep[@]}" --options runtime --timestamp "$ext"
done
codesign --force --sign "$sign_id" ${kc[@]+"${kc[@]}"} ${keep[@]+"${keep[@]}"} --options runtime --timestamp "$app"
codesign --verify --deep --strict --verbose=1 "$app"
details=$(codesign -dvv "$app" 2>&1)
case "$details" in *"flags=0x"*runtime*) ;; *) die "the signature has no hardened runtime" ;; esac
echo "signed with: $(printf '%s\n' "$details" | sed -n 's/^Authority=//p' | head -1), hardened runtime, secure timestamp"
if [ $sign_only -eq 1 ]; then echo "--sign-only: not sent to Apple, not stapled (an app signed like this isn't one macOS opens without a warning)"; exit 0; fi

# Apple's notary takes a zip (ditto, not zip: the signature is in the files' attributes)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
ditto -c -k --keepParent "$app" "$tmp/VPN Sync.zip"
echo "sending to Apple's notary service (usually a few minutes)..."
xcrun notarytool submit "$tmp/VPN Sync.zip" "${auth[@]}" --wait --timeout 60m --output-format json > "$tmp/result.json" \
	|| { cat "$tmp/result.json" 2>/dev/null | head -c 2000; die "the notary service didn't answer, or refused the login"; }
status=$(plutil -extract status raw -o - "$tmp/result.json")
id=$(plutil -extract id raw -o - "$tmp/result.json")
if [ "$status" != Accepted ]; then
	echo "Apple's answer: $status (submission $id). What it found:" >&2
	xcrun notarytool log "$id" "${auth[@]}" >&2 || true
	exit 1
fi
echo "accepted (submission $id)"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
# what Gatekeeper says to an app that was downloaded: "accepted, source=Notarized Developer ID"
spctl --assess --type execute --verbose=4 "$app" 2>&1 | tee "$tmp/spctl.txt"
grep -q "Notarized Developer ID" "$tmp/spctl.txt" || die "Gatekeeper doesn't call it Notarized Developer ID"
echo "notarized and stapled: $app"
