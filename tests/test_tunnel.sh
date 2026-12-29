#!/bin/bash
# What connects the Mac and the iPhone (apple/, only in builds with VPNSYNC_TUNNEL): the licences of what is compiled into it,
# and the tests of all that needs no signed extension, the model of this Mac or iPhone as a device (tests/test_thisdevice.swift) too. Nothing is installed, connected or put into the system's settings.
#   tests/test_tunnel.sh [APP]      also looks into a "VPN Sync.app" built with it
set -euo pipefail
app="${1:-}"; case "$app" in ""|/*) ;; *) app="$PWD/$app" ;; esac
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-tests.XXXXXX"); trap 'rm -rf "$out"' EXIT
(cd apple/WireGuardKit/Sources/WireGuardKitGo && go test .)
arch=$(uname -m)
apple/WireGuardKit/build-go.sh macosx --archs "$arch" --out "$out"
K=apple/WireGuardKit/Sources
for f in key x25519; do xcrun clang -O2 -target "$arch-apple-macos14.0" -c "$K/WireGuardKitC/$f.c" -o "$out/$f.o"; done
# the rules the server writes into another device's profile, for test_thisdevice.swift to compare this device's with
VPNSYNC_RULES=$(python3 -I -c '
import json, sys
sys.path.insert(0, "server/lib")
import subauto
print(json.dumps([{"kind": k, "mode": m, "wifi": w, "rules": subauto.rules(m, w, other)} for k, (_, other) in subauto.APPS.items()
                  for m in subauto.MODES if not (k == "mac" and m == "mobile") for w in (["Home"], ["Home", "Office-5G"])]))')
export VPNSYNC_RULES
xcrun swiftc -swift-version 5 -parse-as-library -target "$arch-apple-macos14.0" -import-objc-header apple/Tunnel/Bridging-Header.h -o "$out/t" \
	tests/test_tunnel.swift tests/test_thisdevice.swift shared/AutoConnect.swift shared/DeviceKinds.swift shared/Formatting.swift apple/Link/*.swift apple/Engine/*.swift apple/Tunnel/*.swift $K/WireGuardKit/*.swift \
	"$out/key.o" "$out/x25519.o" -L "$out" -lwg-go -lresolv
"$out/t" ${app:+"$app"} | grep -vE '^ok'
