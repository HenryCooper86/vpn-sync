#!/bin/bash
# Signs a release for the apps' Update button (docs/updates.md), after checking what is on it. Run it on the maintainer's Mac
# once the release workflow is done. It needs the gh command (logged in), jq, codesign, and the Android SDK's apksigner and aapt2
# (with Java: $JAVA_HOME's, or Android Studio's when there is no other).
#   packaging/sign-release.sh vX.Y.Z           check the release, sign its SHA256SUMS, upload SHA256SUMS.sig, check that again
#   packaging/sign-release.sh --check vX.Y.Z   every check, and nothing is signed or uploaded
#   packaging/sign-release.sh --new-key        makes the key in ~/.config/vpn-sync/update-signing/key (the folder only you can enter)
#                                              and prints its public half; it never writes over a key
#   packaging/sign-release.sh --public         prints the public half of the key
# The key: $VPNSYNC_UPDATE_KEY, else ~/.config/vpn-sync/update-signing/key. It is signed with only if its public half is in
# packaging/update-keys.txt. The private half is never printed. (For the tests only: VPNSYNC_UPDATE_KEYS_FILE is another list
# of public keys, VPNSYNC_SIGNING_TOOL a built release-signing.swift.)
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd)
repo=HenryCooper86/vpn-sync
keyfile=${VPNSYNC_UPDATE_KEY:-$HOME/.config/vpn-sync/update-signing/key}
keys_list=${VPNSYNC_UPDATE_KEYS_FILE:-$here/update-keys.txt}
# the certificate of the APKs' release key (SHA-256)
apk_cert=ea4e673172a7487334fe493dbd06de43cb1e453ae8887709fadd64be274236cd

usage() { echo "usage: sign-release.sh [--check] vX.Y.Z | --new-key | --public" >&2; exit 64; }
die() { echo "sign-release.sh: $*" >&2; exit 1; }
say() { echo "$*"; }

mode=sign; tag=""
case "${1:-}" in
	--new-key) [ $# -eq 1 ] || usage; mode=new-key ;;
	--public) [ $# -eq 1 ] || usage; mode=public ;;
	--check) [ $# -eq 2 ] || usage; mode=check; tag=$2 ;;
	-*|"") usage ;;
	*) [ $# -eq 1 ] || usage; tag=$1 ;;
esac
if [ -n "$tag" ]; then
	[[ $tag =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]] || { echo "sign-release.sh: '$tag' isn't a release tag like v1.15.0" >&2; exit 64; }
	version=${BASH_REMATCH[1]}
fi

# a private folder, gone when this ends
tmp=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-sign.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
if [ -n "${VPNSYNC_SIGNING_TOOL:-}" ]; then
	tool=$VPNSYNC_SIGNING_TOOL
else
	tool=$tmp/release-signing
	swiftc -O -o "$tool" "$here/release-signing.swift" || die "couldn't build release-signing.swift"
fi

if [ "$mode" = new-key ]; then
	mkdir -p "$(dirname "$keyfile")"
	chmod 700 "$(dirname "$keyfile")"
	pub=$("$tool" new-key "$keyfile")
	say "Made the key: $keyfile (only you can read it)."
	say "Its public half: $pub"
	say
	say "Now:"
	say "  1. Keep a copy of the key file somewhere safe (not in the repository). Without it no installed app takes another update."
	say "  2. Add the public half to packaging/update-keys.txt, to shared/SignedRelease.swift and to the Kotlin app's model/SignedRelease.kt."
	exit 0
fi
if [ "$mode" = public ]; then "$tool" public "$keyfile"; exit 0; fi

# --- the key is one the apps trust
pub=$("$tool" public "$keyfile")
keys=$tmp/keys
grep -vE '^[[:space:]]*(#|$)' "$keys_list" | tr -d ' \t\r' > "$keys" || true
[ -s "$keys" ] || die "no public keys in $keys_list"
grep -qxF "$pub" "$keys" || die "the key's public half isn't in $keys_list, so no app would take what it signs"
say "ok: the key's public half is in the list of trusted keys"

# --- the release's files
list=$tmp/assets.tsv
gh release view "$tag" --repo "$repo" --json assets | jq -r '.assets[] | [.name, (.size | tostring), (.digest // "")] | @tsv' > "$list" \
	|| die "couldn't read the release $tag"
[ -s "$list" ] || die "the release $tag has no files"
if [ -n "$(cut -f1 "$list" | sort | uniq -d)" ]; then die "a file name is on the release twice"; fi
while IFS=$'\t' read -r name _; do
	[[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "a file on the release has a strange name"
done < "$list"
cut -f1 "$list" | grep -qxF SHA256SUMS || die "the release has no SHA256SUMS"
dl=$tmp/dl
mkdir "$dl"
gh release download "$tag" --repo "$repo" --dir "$dl" || die "couldn't download the release's files"
say "ok: downloaded all $(wc -l < "$list" | tr -d ' ') files"
while IFS=$'\t' read -r name size _; do
	[ -f "$dl/$name" ] || die "$name wasn't downloaded"
	[ "$(stat -f %z "$dl/$name")" = "$size" ] || die "$name isn't the size GitHub lists"
done < "$list"

# --- SHA256SUMS: well-formed, the same files as the release's, each with the version
sums=$dl/SHA256SUMS
pairs=$tmp/pairs
: > "$pairs"
while IFS= read -r line || [ -n "$line" ]; do
	[[ $line =~ ^([0-9a-f]{64})\ \ (VPN-Sync-[A-Za-z0-9._-]+)$ ]] || die "SHA256SUMS has a line that isn't 'sha256  VPN-Sync-name'"
	printf '%s %s\n' "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}" >> "$pairs"
done < "$sums"
[ -s "$pairs" ] || die "SHA256SUMS is empty"
if [ -n "$(cut -d' ' -f1 "$pairs" | sort | uniq -d)" ]; then die "SHA256SUMS has a file twice"; fi
cut -d' ' -f1 "$pairs" | sort > "$tmp/sums-names"
cut -f1 "$list" | grep '^VPN-Sync-' | sort > "$tmp/asset-names" || true
while IFS= read -r n; do grep -qxF "$n" "$tmp/asset-names" || die "SHA256SUMS lists $n, which isn't on the release"; done < "$tmp/sums-names"
while IFS= read -r n; do grep -qxF "$n" "$tmp/sums-names" || die "$n is on the release but isn't in SHA256SUMS"; done < "$tmp/asset-names"
while IFS= read -r n; do
	[[ $n == "VPN-Sync-$version."* || $n == "VPN-Sync-$version-"* ]] || die "$n doesn't carry the version $version"
done < "$tmp/sums-names"
say "ok: SHA256SUMS lists exactly the $(wc -l < "$tmp/sums-names" | tr -d ' ') VPN-Sync files of the release, each for version $version"
(cd "$dl" && shasum -a 256 -c SHA256SUMS > "$tmp/shasum.out" 2>&1) || { cat "$tmp/shasum.out" >&2; die "a file isn't what SHA256SUMS says"; }
say "ok: every file matches its line in SHA256SUMS"

# --- GitHub's own record of each file agrees
while IFS=' ' read -r name hex; do
	have=$(awk -F'\t' -v n="$name" '$1 == n { print $3 }' "$list")
	[ "$have" = "sha256:$hex" ] || die "GitHub's digest of $name isn't the one in SHA256SUMS"
done < "$pairs"
say "ok: GitHub's digest of each file is the one in SHA256SUMS"

# --- the Mac app
zip=$dl/VPN-Sync-$version.zip
[ -f "$zip" ] || die "no VPN-Sync-$version.zip on the release"
unz=$tmp/unz
mkdir "$unz"
ditto -x -k "$zip" "$unz" || die "couldn't unpack the Mac zip"
apps=$tmp/apps
find "$unz" -name '*.app' -prune -print > "$apps"
[ "$(wc -l < "$apps" | tr -d ' ')" = 1 ] || die "the Mac zip doesn't hold exactly one app"
app=$(cat "$apps")
[ "$(basename "$app")" = "VPN Sync.app" ] || die "the Mac zip's app isn't called VPN Sync.app"
codesign --verify --deep --strict "$app" 2> "$tmp/codesign.out" || { cat "$tmp/codesign.out" >&2; die "the Mac app's signature isn't whole"; }
plist=$app/Contents/Info.plist
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = local.vpn-sync ] || die "the Mac app's bundle ID isn't local.vpn-sync"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" = "$version" ] || die "the Mac app's version isn't $version"
say "ok: the Mac app is whole, local.vpn-sync, version $version"

# --- the Android apps
sdk=${ANDROID_HOME:-$HOME/Library/Android/sdk}
newest=""
for d in "$sdk"/build-tools/*/; do [ -d "$d" ] && printf '%s\n' "$(basename "$d")"; done | sort -V | tail -n 1 > "$tmp/newest" || true
newest=$(cat "$tmp/newest")
apksigner=$sdk/build-tools/$newest/apksigner
aapt2=$sdk/build-tools/$newest/aapt2
if [ -z "$newest" ] || [ ! -x "$apksigner" ] || [ ! -x "$aapt2" ]; then die "no apksigner and aapt2 under $sdk/build-tools"; fi
# (apksigner is a Java program, and the Mac's own java is only a stub until a JDK is installed: then $JAVA_HOME's,
# or the one Android Studio brings)
if ! java -version > /dev/null 2>&1; then
	for home in "${JAVA_HOME:-}" "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
		"$HOME/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do
		if [ -n "$home" ] && [ -x "$home/bin/java" ] && "$home/bin/java" -version > /dev/null 2>&1; then
			export JAVA_HOME="$home" PATH="$home/bin:$PATH"; break
		fi
	done
	java -version > /dev/null 2>&1 || say "sign-release.sh: no Java for apksigner: install Android Studio or a JDK, or set JAVA_HOME"
fi
check_apk() {
	local apk="$dl/$1" id="$2" what="$3"
	[ -f "$apk" ] || die "no $1 on the release"
	"$apksigner" verify --print-certs "$apk" > "$tmp/apk.out" 2>&1 || { cat "$tmp/apk.out" >&2; die "$what's signature isn't good"; }
	# (apksigner writes "V2 Signer: certificate SHA-256 digest: …", a line per signing scheme, or in older versions
	# "Signer #1 certificate SHA-256 digest: …"; as "<signer> <digest>", the scheme left out, one line each)
	grep -E '^(V[0-9.]+ )?Signer( #[0-9]+)?:? certificate SHA-256 digest: [0-9a-f]{64}$' "$tmp/apk.out" \
		| sed -E 's/^(V[0-9.]+ )?(Signer( #[0-9]+)?):? certificate SHA-256 digest: /\2 /' | sort -u > "$tmp/apk-signers" || true
	[ "$(awk '{ $NF = ""; print }' "$tmp/apk-signers" | sort -u | wc -l | tr -d ' ')" = 1 ] || die "$what doesn't have exactly one signer"
	awk '{ print $NF }' "$tmp/apk-signers" | sort -u > "$tmp/apk-certs"
	[ "$(wc -l < "$tmp/apk-certs" | tr -d ' ')" = 1 ] || die "$what doesn't have exactly one signer"
	[ "$(cat "$tmp/apk-certs")" = "$apk_cert" ] || die "$what isn't signed with the release key (certificate $(cat "$tmp/apk-certs"))"
	# (a mix-up of the two would put the phone's app on TVs)
	"$aapt2" dump badging "$apk" > "$tmp/apk.badging" 2>/dev/null || die "couldn't read $what"
	grep -q "^package: name='$id' .*versionName='$version'" "$tmp/apk.badging" || die "$what isn't $id, version $version"
	say "ok: $what is signed with the release key, $id, version $version"
}
check_apk "VPN-Sync-$version.apk" local.vpnsync.android "the APK"
# (from 1.20.0 on; releases before it are signed with the script of their own tag)
check_apk "VPN-Sync-$version-android-tv.apk" local.vpnsync.tv "the TV's APK"

if [ "$mode" = check ]; then
	say "Checked $tag: everything is as it should be. Nothing was signed or uploaded (--check)."
	exit 0
fi

# --- sign, upload, and look again at what is on the release
out=$tmp/out
mkdir "$out"
cp "$sums" "$out/SHA256SUMS"
"$tool" sign "$keyfile" "$out/SHA256SUMS" > "$out/SHA256SUMS.sig"
matched=0
n=0
while IFS= read -r k; do
	n=$((n + 1))
	if "$tool" verify "$k" "$out/SHA256SUMS" "$out/SHA256SUMS.sig" 2> /dev/null; then matched=$n; break; fi
done < "$keys"
[ "$matched" -gt 0 ] || die "the new signature isn't good for any trusted key; nothing was uploaded"
say "ok: signed SHA256SUMS; the signature is good for trusted key $matched"
gh release upload "$tag" "$out/SHA256SUMS.sig" --clobber --repo "$repo" || die "couldn't upload SHA256SUMS.sig"
say "uploaded SHA256SUMS.sig to $tag"
again=$tmp/again
mkdir "$again"
gh release download "$tag" --repo "$repo" --dir "$again" --pattern SHA256SUMS --pattern SHA256SUMS.sig || die "couldn't download the signature again"
cmp -s "$again/SHA256SUMS" "$out/SHA256SUMS" || die "SHA256SUMS on the release isn't the one that was signed"
good=0
while IFS= read -r k; do
	if "$tool" verify "$k" "$again/SHA256SUMS" "$again/SHA256SUMS.sig" 2> /dev/null; then good=1; break; fi
done < "$keys"
[ "$good" = 1 ] || die "the signature on the release isn't good"
say "ok: downloaded SHA256SUMS and SHA256SUMS.sig from the release again; the pair verifies"
say "Signed $tag. The apps can take this update now."
