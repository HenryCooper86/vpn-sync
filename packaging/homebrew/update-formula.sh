#!/bin/bash
# Puts a release's address and checksum into the Homebrew formula (the file is rewritten in place).
#   packaging/homebrew/update-formula.sh v1.5.1 [FORMULA]
# The tarball is the one GitHub makes for the tag, so the tag has to exist.
set -euo pipefail
tag="${1:-}"
[[ "$tag" =~ ^v[0-9]+(\.[0-9]+){1,3}$ ]] || { echo "usage: update-formula.sh vX.Y.Z [FORMULA]" >&2; exit 64; }
formula="${2:-$(dirname "$0")/vpn-sync.rb}"
[ -f "$formula" ] || { echo "no formula at $formula" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
url="https://github.com/HenryCooper86/vpn-sync/archive/refs/tags/$tag.tar.gz"
curl -fsSL --retry 3 -o "$tmp/src.tar.gz" "$url" || { echo "couldn't download $url" >&2; exit 1; }
sum=$(shasum -a 256 "$tmp/src.tar.gz" | cut -d' ' -f1)
# (to a new file and moved over the old: sed -i differs between macOS and Linux)
sed -e "s|^  url \".*\"|  url \"$url\"|" -e "s|^  sha256 \".*\"|  sha256 \"$sum\"|" "$formula" > "$tmp/new.rb"
grep -q "$url" "$tmp/new.rb" && grep -q "$sum" "$tmp/new.rb" || { echo "the formula has no url and sha256 lines to change" >&2; exit 1; }
cat "$tmp/new.rb" > "$formula"
echo "$formula: $tag, sha256 $sum"
