#!/bin/bash
# The Mac app's sources compile, with nothing in them that only the newest Xcode takes
# (tests/OlderXcode.swift). Nothing is built or installed.
#   tests/test_mac_sources.sh
#   DEVELOPER_DIR=/Applications/Xcode_26.0.app tests/test_mac_sources.sh      with that Xcode
set -euo pipefail
cd "$(dirname "$0")/../app"
SRC=()
for f in *.swift; do [ "$f" = make-icon.swift ] || SRC+=("$f"); done
rc=0
out=$(xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 -typecheck \
	"${SRC[@]}" ../shared/*.swift ../tests/OlderXcode.swift 2>&1) || rc=$?
if [ $rc -ne 0 ] || grep -q 'older Xcode' <<< "$out"; then
	echo "$out"; echo "FAIL the Mac app's sources ($(xcrun swiftc --version 2>&1 | head -n 1))"; exit 1
fi
echo "all passed"
