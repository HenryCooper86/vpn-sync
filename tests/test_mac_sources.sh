#!/bin/bash
# The Mac app's sources compile, with nothing in them that only the newest Xcode takes
# (tests/OlderXcode.swift). Nothing is built or installed.
#   tests/test_mac_sources.sh
#   DEVELOPER_DIR=/Applications/Xcode_26.0.app tests/test_mac_sources.sh      with that Xcode
#   VPNSYNC_TUNNEL=1 tests/test_mac_sources.sh      as app/build.sh compiles them with what connects this Mac
set -euo pipefail
cd "$(dirname "$0")/../app"
SRC=()
for f in *.swift; do [ "$f" = make-icon.swift ] || SRC+=("$f"); done
if [ "${VPNSYNC_TUNNEL:-}" = 1 ]; then SRC+=(-DVPNSYNC_TUNNEL ../apple/Link/*.swift ../apple/Engine/*.swift); fi
rc=0
out=$(xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 -typecheck \
	"${SRC[@]}" ../shared/*.swift ../tests/OlderXcode.swift 2>&1) || rc=$?
if [ $rc -ne 0 ] || grep -q 'older Xcode' <<< "$out"; then
	echo "$out"; echo "FAIL the Mac app's sources ($(xcrun swiftc --version 2>&1 | head -n 1))"; exit 1
fi
# a Picker that is a menu has its text in a colour that can be read on Dark (menuInk: Theme.swift)
python3 - *.swift <<'PY'
import re, sys
bad = []
for f in sys.argv[1:]:
    lines = open(f, encoding="utf-8").read().split("\n")
    for i, l in enumerate(lines):
        if not re.search(r"(?<![A-Za-z.])Picker\(", l): continue
        # (up to the next one: its own modifiers are in there)
        end = next((j for j in range(i + 1, len(lines)) if re.search(r"(?<![A-Za-z.])Picker\(", lines[j])), len(lines))
        if not re.search(r"\.menuInk\(\)|\.pickerStyle\(\.(segmented|radioGroup)\)", "\n".join(lines[i:end])): bad.append("%s:%d" % (f, i + 1))
if bad: sys.exit("FAIL a menu without .menuInk(), too dark to read on Dark: " + ", ".join(bad))
# and so has a borderless button that is an icon (iconInk), unless it is given a colour of its own
bad = []
for f in sys.argv[1:]:
    lines = open(f, encoding="utf-8").read().split("\n")
    for i, l in enumerate(lines):
        if ".buttonStyle(.borderless)" not in l or "{ icon(" in l: continue      # (UpkeepViews: its icon is orange or red)
        if not re.search(r"\.iconInk\(\)|\.foregroundStyle\(", "\n".join([l[l.index(".buttonStyle(.borderless)"):]] + lines[i + 1:i + 2])): bad.append("%s:%d" % (f, i + 1))
if bad: sys.exit("FAIL an icon button without .iconInk(), too dark to see on Dark: " + ", ".join(bad))
PY
echo "all passed"
