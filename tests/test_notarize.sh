#!/bin/bash
# app/notarize.sh with stand-ins for codesign, Apple's notary and Gatekeeper: which commands it runs, for the app people get
# and for one with what connects the Mac (VPNSYNC_TUNNEL). Nothing is signed or sent.
#   tests/test_notarize.sh
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-tests.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/codesign" <<'S'
#!/bin/bash
echo "codesign $*" >> "$LOG"
case "$*" in *-dvv*) echo "CodeDirectory v=20500 flags=0x10000(runtime)"; echo "Authority=Made up" ;; esac
S
cat > "$tmp/bin/xcrun" <<'S'
#!/bin/bash
echo "xcrun $1 $2" >> "$LOG"
case "$2" in submit) echo '{"status":"Accepted","id":"1"}' ;; esac
S
cat > "$tmp/bin/spctl" <<'S'
#!/bin/bash
echo "spctl" >> "$LOG"; echo "source=Notarized Developer ID"
S
chmod +x "$tmp/bin/"*
app="$tmp/VPN Sync.app"; ext="$app/Contents/Library/SystemExtensions/local.vpn-sync.tunnel.systemextension"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers"
cp /usr/bin/true "$app/Contents/MacOS/VPNSync"; cp /usr/bin/true "$app/Contents/Helpers/vpn-sync-home"
failed=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got"; echo "$2"; echo "expected"; echo "$3"; failed=1; fi; }
# run ARGS: what it ran is in $ran, what it said in $said, how it ended in $rc
run() {
	: > "$tmp/log"; rc=0
	said=$(env -u VPNSYNC_KEYCHAIN LOG="$tmp/log" PATH="$tmp/bin:$PATH" VPNSYNC_SIGN_ID=ME app/notarize.sh --app "$app" "$@" 2>&1) || rc=$?
	ran=$(sed "s|$tmp/||g" "$tmp/log")
}
sign="codesign --force --sign ME --options runtime --timestamp VPN Sync.app"
signed="$sign/Contents/Helpers/vpn-sync-home
$sign
codesign --verify --deep --strict --verbose=1 VPN Sync.app
codesign -dvv VPN Sync.app"
sent="xcrun notarytool submit
xcrun stapler staple
xcrun stapler validate
spctl"

run --profile made-up
check "the app people get: signed, sent, stapled" "$ran" "$signed
$sent"
check "and that is all" "$rc $(grep -c warning <<< "$said" || true)" "0 0"
run --sign-only
check "only signed" "$ran" "$signed"

mkdir -p "$ext/Contents/MacOS"; cp /usr/bin/true "$ext/Contents/MacOS/local.vpn-sync.tunnel"
run --profile made-up
check "with the tunnel and no provisioning profiles: not sent" "$rc $(grep -c 'xcrun' <<< "$ran" || true)" "1 0"
check "and why" "$(grep -c 'provisioning profile' <<< "$said" || true)" "1"
run --sign-only
check "trying the signing goes on, with a warning" "$rc $(grep -c 'warning:.*provisioning profile' <<< "$said" || true)" "0 1"
touch "$app/Contents/embedded.provisionprofile"
run --profile made-up
check "with the app's only: not sent either" "$rc $(grep -c 'xcrun' <<< "$ran" || true)" "1 0"
touch "$ext/Contents/embedded.provisionprofile"
run --profile made-up
check "with both: sent" "$rc $(grep 'xcrun\|spctl' <<< "$ran") $(grep -c warning <<< "$said" || true)" "0 $sent 0"
check "their entitlements stay" "$(grep -c -- '--preserve-metadata=entitlements' <<< "$ran")" "2"
[ $failed -eq 0 ] || exit 1
echo "all passed"
