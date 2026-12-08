#!/bin/bash
# The .vpnsync file both ways (macOS): one sealed by the Android/desktop app's Kotlin (ServerBundleTest.sealsForSwift)
# opens in the Apple apps' Swift (shared/ServerBundle.swift) with every field as it was. The other way round is the
# Kotlin test opensWhatSwiftSealed, on a file tests/bundle_interop.swift sealed (`bundle_interop seal FILE` makes a
# new one).
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-interop.XXXXXX")
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -parse-as-library -o "$out/bundle_interop" tests/bundle_interop.swift shared/*.swift 2>&1 | grep -E 'error' || true
[ -x "$out/bundle_interop" ] || { echo "the Swift side didn't build"; exit 1; }
if [ -z "${JAVA_HOME:-}" ] && [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
(cd multiplatform && VPNSYNC_BUNDLE_OUT="$out/kotlin.vpnsync" ./gradlew --console=plain --quiet --no-configuration-cache \
    :shared:desktopTest --tests 'local.vpnsync.ssh.ServerBundleTest' --rerun)
[ -s "$out/kotlin.vpnsync" ] || { echo "the Kotlin test wrote no file"; exit 1; }
"$out/bundle_interop" open "$out/kotlin.vpnsync" 2026-12-07T10:25:25Z
echo "ok: a file sealed in Kotlin opens in Swift; ServerBundleTest opened the one Swift sealed"
