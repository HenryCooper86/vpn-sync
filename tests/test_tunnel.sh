#!/bin/bash
# What connects the Mac and the iPhone (apple/, only in builds with VPNSYNC_TUNNEL): the licences of what is compiled into it,
# and the tests of all that needs no signed extension. Nothing is installed, connected or put into the system's settings.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-tests.XXXXXX"); trap 'rm -rf "$out"' EXIT
(cd apple/WireGuardKit/Sources/WireGuardKitGo && go test .)
arch=$(uname -m)
apple/WireGuardKit/build-go.sh macosx --archs "$arch" --out "$out"
K=apple/WireGuardKit/Sources
for f in key x25519; do xcrun clang -O2 -target "$arch-apple-macos14.0" -c "$K/WireGuardKitC/$f.c" -o "$out/$f.o"; done
xcrun swiftc -swift-version 5 -parse-as-library -target "$arch-apple-macos14.0" -import-objc-header apple/Tunnel/Bridging-Header.h -o "$out/t" \
	tests/test_tunnel.swift apple/Link/*.swift apple/Engine/*.swift apple/Tunnel/*.swift $K/WireGuardKit/*.swift \
	"$out/key.o" "$out/x25519.o" -L "$out" -lwg-go -lresolv
"$out/t" | grep -vE '^ok'
