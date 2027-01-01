#!/usr/bin/env bash
# What an APK of the phone's or the TV's app may bring along, and an error for anything else:
#   - its native libraries are only those named below, for arm64-v8a, armeabi-v7a and x86_64, and our VPN's two
#     (libvpnsync-tunnel.so, androidtunnel/; libvpnsync-openvpn.so, androidopenvpn/) are there for each of the three.
#     WireGuard's library for Android would bring its command-line tools, which are GPL (libwg.so is wg, libwg-quick.so
#     is wg-quick), and its own tunnel (libwg-go.so), which can't be in one process with ours: the build files leave
#     all three out;
#   - its manifest has one VPN service, ours. Android starts an Always-on VPN by the service's action, and
#     WireGuard's library brings a service with that action too.
# CI's multiplatform job runs this, and the release's before the APKs go up. Needs unzip, and aapt2 from the Android
# SDK's build-tools (found in ANDROID_HOME, or named in AAPT2).
#   apk-libs.sh <file.apk>...
set -euo pipefail
[ $# -gt 0 ] || { echo "apk-libs: no APK given" >&2; exit 1; }

abis="arm64-v8a armeabi-v7a x86_64"
ours="libvpnsync-tunnel.so libvpnsync-openvpn.so"
allowed="$ours libandroidx.graphics.path.so"          # (the last is Compose's)
service=local.vpnsync.link.TunnelService

aapt2=${AAPT2:-}
if [ -z "$aapt2" ]; then
	for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
		[ -n "$sdk" ] || continue
		newest=$(printf '%s\n' "$sdk"/build-tools/*/aapt2 | sort -V | tail -n 1)
		if [ -x "$newest" ]; then aapt2=$newest; break; fi
	done
fi
[ -n "$aapt2" ] || { echo "apk-libs: no aapt2: set ANDROID_HOME to the Android SDK, or AAPT2" >&2; exit 1; }

# The services with the VPN's action, by name, a line each, out of "aapt2 dump xmltree": an element is a line "E: name",
# what is in it is indented further, and android:name is the attribute 0x01010003.
vpn_services() {
	awk '
		function done_with() { if (vpn) print (name == "" ? "(no name)" : name); inside = 0; vpn = 0; name = "" }
		function value(line) { sub(/^[^"]*"/, "", line); sub(/".*$/, "", line); return line }
		{ at = match($0, /[^ ]/) }
		$1 == "E:" {
			if (inside && at <= depth) done_with()
			element = $2
			if (element == "service") { inside = 1; depth = at; own = 1 } else own = 0
			next
		}
		$1 == "A:" && /\(0x01010003\)=/ && inside {
			if (own) name = value($0)
			else if (element == "action" && value($0) == "android.net.VpnService") vpn = 1
		}
		END { if (inside) done_with() }
	'
}

bad=0
wrong() { echo "::error::$apk $1"; bad=1; }
for apk in "$@"; do
	echo "$apk"
	names=$(unzip -Z1 "$apk")
	# (everything under lib/, and anything that is a library wherever it is)
	libs=$(grep -E '^lib/.*[^/]$|\.so$' <<< "$names" || true)
	while IFS= read -r path; do
		[ -n "$path" ] || continue
		echo "  $path"
		file=${path##*/}
		abi=${path#lib/}; abi=${abi%/*}
		case "$file" in
			libwg.so | libwg-quick.so) wrong "has WireGuard's GPL tools in it ($path): leave them out in its build.gradle.kts, packaging" ;;
			libwg-go.so) wrong "has WireGuard's own tunnel in it ($path), which can't be beside ours: leave it out in its build.gradle.kts, packaging" ;;
			*)
				if [[ "$path" != "lib/$abi/$file" || " $abis " != *" $abi "* || " $allowed " != *" $file "* ]]; then
					wrong "has $path, which isn't on the list in .github/apk-libs.sh"
				fi ;;
		esac
	done <<< "$libs"
	for abi in $abis; do
		for lib in $ours; do
			grep -qxF "lib/$abi/$lib" <<< "$names" || wrong "has no lib/$abi/$lib: the app would never connect there"
		done
	done

	tree=$("$aapt2" dump xmltree --file AndroidManifest.xml "$apk")
	found=$(vpn_services <<< "$tree")
	echo "  VPN service: ${found//$'\n'/, }"
	[ "$found" = "$service" ] || wrong "has to have exactly one service with the action android.net.VpnService, $service: it has [${found//$'\n'/, }]"
done
exit $bad
