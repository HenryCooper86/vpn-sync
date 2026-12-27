#!/bin/bash
# Tests packaging/sign-release.sh with stand-ins for gh (which serves a local folder as the release) and apksigner, a throwaway key,
# a temporary list of trusted keys, and a real, ad hoc signed little app that is really unpacked and checked with ditto and codesign.
# Nothing of the real release or the real key is touched. Needs a Mac (codesign, ditto, swiftc) and jq. Runs in about a minute.
set -euo pipefail
cd "$(dirname "$0")/.."
t=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-signtest.XXXXXX")
trap 'rm -rf "$t"' EXIT
fails=0
fail() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }
ok() { echo "ok: $*"; }
ver=1.2.3
good_cert=ea4e673172a7487334fe493dbd06de43cb1e453ae8887709fadd64be274236cd

# --- the tool, a key, the list of keys
swiftc -O -o "$t/tool" packaging/release-signing.swift
export VPNSYNC_SIGNING_TOOL=$t/tool
export VPNSYNC_UPDATE_KEY=$t/key/key
mkdir -m 700 "$t/key"
pub=$("$t/tool" new-key "$VPNSYNC_UPDATE_KEY")
other=$("$t/tool" new-key "$t/other-key")
printf '# a list\n%s\n%s\n' "$other" "$pub" > "$t/keys.txt"
printf '# a list\n%s\n' "$other" > "$t/keys-without.txt"
export VPNSYNC_UPDATE_KEYS_FILE=$t/keys.txt

# --- stand-ins
mkdir "$t/bin" "$t/sdk" "$t/sdk/build-tools" "$t/sdk/build-tools/9.0.0" "$t/sdk/build-tools/10.0.0"
cat > "$t/bin/gh" <<'GH'
#!/bin/bash
# serves the folder $FAKE_GH_DIR as a release; logs every call; refuses what the script has no reason to do
echo "gh $*" >> "$FAKE_GH_LOG"
case "$1 $2" in
"release view")
	for f in "$FAKE_GH_DIR"/*; do
		[ -f "$f" ] || continue
		n=$(basename "$f"); d=sha256:$(shasum -a 256 "$f" | cut -d' ' -f1)
		if [ "$n" = "${FAKE_DIGEST_FOR:-}" ]; then d=$FAKE_DIGEST_VALUE; fi
		printf '%s\t%s\t%s\n' "$n" "$(stat -f %z "$f")" "$d"
	done | jq -R -s '{assets: [split("\n")[:-1][] | split("\t") | {name: .[0], size: (.[1] | tonumber), digest: .[2]}]}' ;;
"release download")
	dir=""; pats=()
	shift 3
	while [ $# -gt 0 ]; do
		case "$1" in --dir) dir=$2; shift ;; --pattern) pats+=("$2"); shift ;; --repo) shift ;; esac
		shift
	done
	for f in "$FAKE_GH_DIR"/*; do
		[ -f "$f" ] || continue
		n=$(basename "$f"); use=0
		[ ${#pats[@]} -eq 0 ] && use=1
		for p in "${pats[@]}"; do case "$n" in $p) use=1 ;; esac; done
		[ $use = 1 ] && cp "$f" "$dir/$n"
	done
	exit 0 ;;
"release upload")
	for a in "${@:4}"; do [ -f "$a" ] && cp "$a" "$FAKE_GH_DIR/$(basename "$a")"; done
	exit 0 ;;
*) echo "gh: not allowed here: $*" >&2; echo "BAD" >> "$FAKE_GH_LOG"; exit 99 ;;
esac
GH
for v in 9.0.0 10.0.0; do
	cat > "$t/sdk/build-tools/$v/apksigner" <<'AS'
#!/bin/bash
# only the newest build-tools folder (10.0.0, which sorts above 9.0.0 as a version) is the right one
case "$0" in */10.0.0/*) ;; *) echo "wrong apksigner" >&2; exit 98 ;; esac
[ -z "${FAKE_APK_FAIL:-}" ] || { echo "DOES NOT VERIFY" >&2; exit 1; }
# (a Java program, as the real one is)
[ -z "${FAKE_APK_JAVA:-}" ] || java -version > /dev/null 2>&1 || { echo "Unable to locate a Java Runtime" >&2; exit 1; }
c=${FAKE_APK_CERT:-ea4e673172a7487334fe493dbd06de43cb1e453ae8887709fadd64be274236cd}
if [ -n "${FAKE_APK_OLD:-}" ]; then
	# what older build-tools wrote
	echo "Signer #1 certificate DN: CN=Test"
	echo "Signer #1 certificate SHA-256 digest: $c"
	[ -z "${FAKE_APK_TWO:-}" ] || echo "Signer #2 certificate SHA-256 digest: $c"
elif [ -n "${FAKE_APK_TWO:-}" ]; then
	echo "V2 Signer #1: certificate SHA-256 digest: $c"; echo "V2 Signer #2: certificate SHA-256 digest: $c"
else
	# what build-tools 37 writes for the release APK (a line per scheme, the same signer)
	echo "V2 Signer: certificate DN: CN=Test"; echo "V2 Signer: certificate SHA-256 digest: $c"
	echo "V2 Signer: certificate SHA-1 digest: 0123"; echo "V3 Signer: certificate SHA-256 digest: $c"
fi
exit 0
AS
	cat > "$t/sdk/build-tools/$v/aapt2" <<'AA'
#!/bin/bash
# what an APK here says it is: its file's own "id version"
read -r id v < "$3"
echo "package: name='$id' versionCode='10203' versionName='$v' platformBuildVersionName='17'"; echo "sdkVersion:'26'"
AA
	chmod +x "$t/sdk/build-tools/$v/apksigner" "$t/sdk/build-tools/$v/aapt2"
done
chmod +x "$t/bin/gh"
export ANDROID_HOME=$t/sdk
export PATH=$t/bin:$PATH
export FAKE_GH_LOG=$t/gh.log
export FAKE_GH_DIR=$t/rel

# --- a little app, signed ad hoc, and the files of a release
# make_app DIR BUNDLE_ID VERSION: makes DIR/VPN Sync.app
make_app() {
	local a="$1/VPN Sync.app"
	mkdir -p "$a/Contents/MacOS"
	printf '#!/bin/sh\nexit 0\n' > "$a/Contents/MacOS/vpn-sync"; chmod +x "$a/Contents/MacOS/vpn-sync"
	cat > "$a/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleShortVersionString</key><string>$3</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleExecutable</key><string>vpn-sync</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PL
	codesign --force --sign - "$a" 2> /dev/null
}
sums() { (cd "$1" && shasum -a 256 VPN-Sync-* > SHA256SUMS); }
# release_dir DIR [BUNDLE_ID [VERSION]]: the files a release has here (the Mac zip with a real app in it), and their SHA256SUMS
release_dir() {
	local d=$1 w f n; w=$(mktemp -d "$t/app.XXXXXX")
	mkdir -p "$d"
	make_app "$w" "${2:-local.vpn-sync}" "${3:-$ver}"
	ditto -c -k --keepParent "$w/VPN Sync.app" "$d/VPN-Sync-$ver.zip"
	for f in dmg windows-x64.msi linux-x64.deb linux-x64.rpm linux-x64.tar.gz; do
		case $f in dmg) n=VPN-Sync-$ver.$f ;; *) n=VPN-Sync-$ver-$f ;; esac
		echo "content of $n" > "$d/$n"
	done
	echo "local.vpnsync.android $ver" > "$d/VPN-Sync-$ver.apk"; echo "local.vpnsync.tv $ver" > "$d/VPN-Sync-$ver-android-tv.apk"
	sums "$d"
}
release_dir "$t/base"

fresh() { rm -rf "${t:?}/rel"; cp -R "$t/base" "$t/rel"; : > "$FAKE_GH_LOG"; }
empty_rel() { rm -rf "${t:?}/rel"; mkdir "$t/rel"; }

# run NAME EXPECTED_EXIT PATTERN ARGS...: runs the script on the release folder, and looks at its exit code and what it said
run() {
	local name=$1 want=$2 pat=$3; shift 3
	local rc=0
	packaging/sign-release.sh "$@" > "$t/out" 2>&1 || rc=$?
	if [ "$rc" != "$want" ]; then fail "$name: exit $rc, wanted $want"; sed 's/^/    /' "$t/out" >&2; return 0; fi
	if ! grep -qE -- "$pat" "$t/out"; then fail "$name: no '$pat' in the output"; sed 's/^/    /' "$t/out" >&2; return 0; fi
	if grep -qF -- "$(cat "$VPNSYNC_UPDATE_KEY")" "$t/out"; then fail "$name: the private key was printed"; fi
	ok "$name"
}
uploaded() { grep -q '^gh release upload' "$FAKE_GH_LOG"; }
no_upload() { if uploaded; then fail "$1: something was uploaded"; fi; if grep -q BAD "$FAKE_GH_LOG"; then fail "$1: gh was asked for something else"; fi; }

# --- all good
fresh
echo "an old signature" > "$FAKE_GH_DIR/SHA256SUMS.sig"
run "all good" 0 "Signed v$ver" v$ver
uploaded || fail "all good: no upload"
"$t/tool" verify "$pub" "$FAKE_GH_DIR/SHA256SUMS" "$FAKE_GH_DIR/SHA256SUMS.sig" || fail "all good: the signature on the release isn't good"
grep -q 'release upload v1.2.3 .*SHA256SUMS.sig --clobber --repo HenryCooper86/vpn-sync' "$FAKE_GH_LOG" || fail "all good: the upload call"
[ "$(grep -c '^gh release upload' "$FAKE_GH_LOG")" = 1 ] || fail "all good: not exactly one upload"
cmp -s "$FAKE_GH_DIR/SHA256SUMS" "$t/base/SHA256SUMS" || fail "all good: SHA256SUMS changed"
grep -q 'the pair verifies' "$t/out" || fail "all good: the second check isn't said"

# --- --check
fresh
run "--check" 0 "Nothing was signed or uploaded" --check v$ver
no_upload "--check"
[ ! -e "$FAKE_GH_DIR/SHA256SUMS.sig" ] || fail "--check: a signature appeared"

# --- what is wrong with the release
fresh; echo more >> "$FAKE_GH_DIR/VPN-Sync-$ver-windows-x64.msi"
run "a tampered file" 1 "isn't what SHA256SUMS says|FAILED" v$ver; no_upload "tampered"

fresh; FAKE_DIGEST_FOR=VPN-Sync-$ver.dmg FAKE_DIGEST_VALUE=sha256:$(printf '0%.0s' $(seq 64)) \
	run "a digest that differs" 1 "GitHub's digest of VPN-Sync-$ver.dmg" v$ver; no_upload "digest"

fresh; rm "$FAKE_GH_DIR/VPN-Sync-$ver-linux-x64.rpm"
run "a missing asset" 1 "lists VPN-Sync-$ver-linux-x64.rpm, which isn't on the release" v$ver; no_upload "missing"

fresh; echo extra > "$FAKE_GH_DIR/VPN-Sync-$ver-linux-arm64.deb"
run "an extra asset" 1 "VPN-Sync-$ver-linux-arm64.deb is on the release but isn't in SHA256SUMS" v$ver; no_upload "extra"

fresh; first=$(head -n 1 "$FAKE_GH_DIR/SHA256SUMS"); echo "$first" >> "$FAKE_GH_DIR/SHA256SUMS"
run "a duplicate line" 1 "a file twice" v$ver; no_upload "duplicate"

fresh; printf 'not a line\n' >> "$FAKE_GH_DIR/SHA256SUMS"
run "a line that isn't one" 1 "a line that isn't" v$ver; no_upload "malformed"

fresh; mv "$FAKE_GH_DIR/VPN-Sync-$ver-linux-x64.deb" "$FAKE_GH_DIR/VPN-Sync-1.2.2-linux-x64.deb"; sums "$FAKE_GH_DIR"
run "a wrong version in a name" 1 "doesn't carry the version $ver" v$ver; no_upload "version"

fresh; mv "$FAKE_GH_DIR/VPN-Sync-$ver.dmg" "$FAKE_GH_DIR/VPN-Sync-1.2.30.dmg"; sums "$FAKE_GH_DIR"
run "1.2.30 isn't 1.2.3" 1 "doesn't carry the version" v$ver; no_upload "1.2.30"

fresh; rm "$FAKE_GH_DIR/SHA256SUMS"
run "no SHA256SUMS" 1 "no SHA256SUMS" v$ver; no_upload "no sums"

empty_rel; release_dir "$FAKE_GH_DIR" local.other; : > "$FAKE_GH_LOG"
run "a zip with the wrong bundle ID" 1 "bundle ID isn't local.vpn-sync" v$ver; no_upload "bundle id"

empty_rel; release_dir "$FAKE_GH_DIR" local.vpn-sync 1.2.2; : > "$FAKE_GH_LOG"
run "a zip with the wrong app version" 1 "version isn't $ver" v$ver; no_upload "app version"

empty_rel; release_dir "$FAKE_GH_DIR"; : > "$FAKE_GH_LOG"
w=$(mktemp -d "$t/app.XXXXXX"); make_app "$w" local.vpn-sync $ver; echo '# changed' >> "$w/VPN Sync.app/Contents/MacOS/vpn-sync"
rm "$FAKE_GH_DIR/VPN-Sync-$ver.zip"; ditto -c -k --keepParent "$w/VPN Sync.app" "$FAKE_GH_DIR/VPN-Sync-$ver.zip"; sums "$FAKE_GH_DIR"
run "a broken codesign" 1 "signature isn't whole" v$ver; no_upload "codesign"

empty_rel; release_dir "$FAKE_GH_DIR"; : > "$FAKE_GH_LOG"
w=$(mktemp -d "$t/app.XXXXXX"); mkdir "$w/x"; make_app "$w" local.vpn-sync $ver; make_app "$w/x" local.vpn-sync $ver
rm "$FAKE_GH_DIR/VPN-Sync-$ver.zip"; ditto -c -k "$w" "$FAKE_GH_DIR/VPN-Sync-$ver.zip"; sums "$FAKE_GH_DIR"
run "two apps in the zip" 1 "exactly one app" v$ver; no_upload "two apps"

fresh; FAKE_APK_CERT=$(printf 'a%.0s' $(seq 64)) run "a wrong APK certificate" 1 "isn't signed with the release key" v$ver; no_upload "apk cert"
fresh; FAKE_APK_FAIL=1 run "an APK that doesn't verify" 1 "APK's signature isn't good" v$ver; no_upload "apk fail"
fresh; FAKE_APK_TWO=1 FAKE_APK_CERT=$good_cert run "an APK with two signers" 1 "exactly one signer" v$ver; no_upload "apk two"
fresh; FAKE_APK_OLD=1 FAKE_APK_TWO=1 FAKE_APK_CERT=$good_cert run "two signers, as older apksigner says it" 1 "exactly one signer" v$ver; no_upload "apk two old"
fresh; FAKE_APK_OLD=1 run "one signer, as older apksigner says it" 0 "signed with the release key" --check v$ver
fresh; rm "$FAKE_GH_DIR/VPN-Sync-$ver-android-tv.apk"; sums "$FAKE_GH_DIR"; run "no TV app" 1 "no VPN-Sync-$ver-android-tv.apk on the release" v$ver; no_upload "no tv"
fresh; cp "$FAKE_GH_DIR/VPN-Sync-$ver.apk" "$FAKE_GH_DIR/VPN-Sync-$ver-android-tv.apk"; sums "$FAKE_GH_DIR"; run "the phone's app as the TV's" 1 "the TV's APK isn't local.vpnsync.tv" v$ver; no_upload "tv mix-up"
fresh; echo "local.vpnsync.tv 1.2.2" > "$FAKE_GH_DIR/VPN-Sync-$ver-android-tv.apk"; sums "$FAKE_GH_DIR"; run "an older TV app" 1 "version $ver" v$ver; no_upload "tv version"
# Java: the Mac's java stub, which only says there is none, first on the PATH; a JDK in $JAVA_HOME
mkdir -p "$t/stub" "$t/jdk/bin"
printf '#!/bin/sh\necho "Unable to locate a Java Runtime." >&2\nexit 1\n' > "$t/stub/java"
printf '#!/bin/sh\nexit 0\n' > "$t/jdk/bin/java"; chmod +x "$t/stub/java" "$t/jdk/bin/java"
fresh; PATH=$t/stub:$PATH JAVA_HOME=$t/jdk FAKE_APK_JAVA=1 run "only the java stub on the PATH, a JDK in JAVA_HOME" 0 "signed with the release key" --check v$ver

# --- the key
fresh; VPNSYNC_UPDATE_KEYS_FILE=$t/keys-without.txt run "a key that isn't in update-keys.txt" 1 "public half isn't in" v$ver; no_upload "key not listed"
fresh; chmod 644 "$VPNSYNC_UPDATE_KEY"
run "a key others can read" 1 "others can read" v$ver; no_upload "key readable"
[ ! -s "$FAKE_GH_LOG" ] || fail "a key others can read: gh was called before the key was checked"
chmod 600 "$VPNSYNC_UPDATE_KEY"

# --- the tag, and the other modes
for bad in 1.2.3 v1.2 v1.2.3.4 'v1.2.3;true' 'v1.2.3/../x' 'v1.2.3 ' v-1.2.3 vx.y.z 'v1.2.3
v1.2.3'; do
	fresh; run "the tag '$bad'" 64 "isn't a release tag" "$bad"; [ ! -s "$FAKE_GH_LOG" ] || fail "tag '$bad': gh was called"
done
fresh; run "no arguments" 64 "usage"
fresh; run "--check without a tag" 64 "usage" --check
fresh; run "a second argument" 64 "usage" v$ver extra
fresh; run "--public" 0 '^[A-Za-z0-9+/]{43}=$' --public
[ "$(cat "$t/out")" = "$pub" ] || fail "--public: not the key's public half"

rm -rf "${t:?}/newkey"
VPNSYNC_UPDATE_KEY=$t/newkey/dir/key run "--new-key" 0 "Keep a copy" --new-key
[ "$(stat -f %Lp "$t/newkey/dir")" = 700 ] || fail "--new-key: the folder isn't 700"
[ "$(stat -f %Lp "$t/newkey/dir/key")" = 600 ] || fail "--new-key: the key isn't 600"
grep -qF "$("$t/tool" public "$t/newkey/dir/key")" "$t/out" || fail "--new-key: its public half wasn't printed"
before=$(cat "$t/newkey/dir/key")
VPNSYNC_UPDATE_KEY=$t/newkey/dir/key run "--new-key again" 1 "can't make" --new-key
[ "$before" = "$(cat "$t/newkey/dir/key")" ] || fail "--new-key wrote over a key"

if [ "$fails" -gt 0 ]; then echo "$fails failed" >&2; exit 1; fi
echo "all passed"
