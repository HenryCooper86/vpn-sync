#!/usr/bin/env bash
# Whether jni/openvpn.cpp and openvpn3 have the same names for what can happen: androidopenvpn/check/codes.sh [FOLDER]
# (default: build/src/openvpn3, where fetch.sh puts it.) The core only says them as text, so a name that it no longer has would
# compile, and never come. Every event that ends the core has to have a code, and nothing else may; build.sh runs this.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
theirs=${1:-$here/build/src/openvpn3}/openvpn/client/clievent.hpp ours=$here/jni/openvpn.cpp
[ -r "$theirs" ] || { echo "openvpn3 isn't here: $theirs (androidopenvpn/fetch.sh)" >&2; exit 1; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
# (what is only in a comment counts for nothing, on either side; a string stays, also one with // or /* in it)
bare() { perl -0777 -pe 's{("(?:\\.|[^"\\\n])*"|\x27(?:\\.|[^\x27\\\n])*\x27)|//[^\n]*|/\*.*?\*/}{$1 // " "}gse'; }
quoted() { grep -oE '"[A-Z_0-9]+"' | tr -d '"' | LC_ALL=C sort; }
# (the list in event_name(), the ones that end it from its own comment on; what only comes with HAVE_JSON isn't in this build)
sed -n '/names\[\] = {/,/};/p' "$theirs" | sed '/#ifdef HAVE_JSON/,/#endif/d' > "$t/names"
bare < "$t/names" | quoted > "$t/all"
sed -n '/\/\/ fatal errors/,$p' "$t/names" | bare | quoted > "$t/fatal"
bare < "$ours" > "$t/ours"
sed -n '/^jint codeOf/,/^}/p' "$t/ours" | quoted > "$t/codes"
grep -oE 'e\.name == "[A-Z_0-9]+"' "$t/ours" | quoted | uniq > "$t/said"
bad=0
[ "$(wc -l < "$t/fatal")" -ge 20 ] && [ -s "$t/said" ] || { echo "FAIL openvpn3's list of events isn't where it was: $theirs"; bad=1; }
none() { # none WHAT NAMES
	if [ -z "$2" ]; then echo "ok   $1"; else echo "FAIL $1: $(echo "$2" | tr '\n' ' ')"; bad=1; fi
}
none "every event with a code is one that ends openvpn3's core" "$(LC_ALL=C comm -23 "$t/codes" "$t/fatal")"
none "every event that ends it has a code" "$(LC_ALL=C comm -13 "$t/codes" "$t/fatal")"
none "none has two" "$(uniq -d "$t/codes")"
none "the others that are looked for are there" "$(LC_ALL=C comm -23 "$t/said" "$t/all")"
exit $bad
