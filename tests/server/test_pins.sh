#!/usr/bin/env bash
# The VPN installers that server/install.sh downloads and runs as root: one commit each, checked before it runs.
#   tests/server/test_pins.sh              install.sh's own fetch, with a stand-in for curl (needs docker; nothing
#                                          is downloaded)
#   tests/server/test_pins.sh --upstream   what the pinned addresses really hold has the pinned checksums, and
#                                          whether Nyr has a newer commit by now (needs GitHub). A newer one is
#                                          said, not failed: read it, run test_upkeep.sh --real with it, then
#                                          change the address and the checksum together. The same for the driver
#                                          the Windows app connects with (wintunnel/fetch-dll.sh), and for the VPN
#                                          code in the Android apps (androidtunnel/go.mod; needs Go's module proxy),
#                                          and the sources of their OpenVPN library (androidopenvpn/fetch.sh)
set -euo pipefail
cd "$(dirname "$0")/../.."
pin() { sed -n "s/^$1=//p" server/install.sh; }
if [[ "${1:-}" == --upstream ]]; then
	rc=0
	for v in OVPN WG; do
		url=$(pin ${v}_URL); want=$(pin ${v}_SHA256)
		[[ "$url" =~ ^https://raw\.githubusercontent\.com/(Nyr/[a-z-]+)/([0-9a-f]{40})/([a-z-]+\.sh)$ ]] || { echo "FAIL ${v}_URL isn't a commit's file: $url"; rc=1; continue; }
		repo=${BASH_REMATCH[1]} at=${BASH_REMATCH[2]} file=${BASH_REMATCH[3]}
		have=$(curl -fsSL -m 60 "$url" | sha256sum | cut -d' ' -f1)
		if [[ "$have" == "$want" ]]; then echo "ok   $file at ${at:0:7} has the pinned checksum"; else echo "FAIL $file at ${at:0:7}: expected [$want] got [$have]"; rc=1; fi
		# (what the branch holds now, by its contents: a commit there that leaves the file alone is nothing new)
		now=$(curl -fsSL -m 60 "https://raw.githubusercontent.com/$repo/master/$file" | sha256sum | cut -d' ' -f1)
		if [[ "$now" == "$want" ]]; then echo "ok   $file is Nyr's newest"
		else echo "::warning file=server/install.sh::$repo has a newer $file than the pinned ${at:0:7}: https://github.com/$repo/compare/$at...master"; fi
	done
	# WireGuard's driver for Windows: the checksum is also in what WireGuard builds its own app with
	nt() { sed -n "s/^NT_$1=//p" wintunnel/fetch-dll.sh; }
	url=$(nt URL); want=$(nt SHA256); file=${url##*/}
	have=$(curl -fsSL -m 120 "$url" | sha256sum | cut -d' ' -f1)
	if [[ "$have" == "$want" ]]; then echo "ok   $file has the pinned checksum"; else echo "FAIL $file: expected [$want] got [$have]"; rc=1; fi
	theirs=$(curl -fsSL -m 60 https://raw.githubusercontent.com/WireGuard/wireguard-windows/v1.1.1/build.bat | sed -n "s|.*$url \([0-9a-f]*\) .*|\1|p")
	if [[ "$theirs" == "$want" ]]; then echo "ok   and it's the one WireGuard's own app is built with"; else echo "FAIL WireGuard's app is built with [$theirs], not [$want]"; rc=1; fi
	newest=$(curl -fsSL -m 60 https://download.wireguard.com/wireguard-nt/ | grep -o 'href="wireguard-nt-[0-9.]*zip"' | cut -d'"' -f2 | sort -V | tail -n 1)
	if [[ "$newest" == "$file" ]]; then echo "ok   $file is the newest"; else echo "::warning file=wintunnel/fetch-dll.sh::there is a newer driver than the pinned $file: $newest"; fi
	# the VPN code in the Android apps, as Go's proxy knows it (go.sum holds the checksums of what is pinned). WireGuard's
	# has had no new release tag since 2020, so what counts there is its branch; AmneziaWG's, the newest release
	for m in golang.zx2c4.com/wireguard:@v/master.info github.com/amnezia-vpn/amneziawg-go/v3:@latest; do
		module=${m%:*}
		have=$(awk -v m="$module" '$1 == m { print $2 }' androidtunnel/go.mod)
		now=$(curl -fsSL -m 60 "https://proxy.golang.org/$module/${m#*:}" | sed -n 's/.*"Version":"\([^"]*\)".*/\1/p')
		if [[ -z "$have" || -z "$now" ]]; then echo "FAIL $module: pinned [$have], newest [$now]"; rc=1
		elif [[ "$now" == "$have" ]]; then echo "ok   $module $have is the newest"
		else echo "::warning file=androidtunnel/go.mod::there is a newer $module than the pinned $have: $now"; fi
	done
	# (a new major version has another name: the ask above would never see it)
	if curl -fsSL -m 60 -o /dev/null https://proxy.golang.org/github.com/amnezia-vpn/amneziawg-go/v4/@latest 2> /dev/null; then
		echo "::warning file=androidtunnel/go.mod::there is a github.com/amnezia-vpn/amneziawg-go/v4 by now"
	fi
	# the sources of the Android apps' OpenVPN library: fetch.sh itself downloads them, checks each and puts the patches
	# on. (CI keeps the built library for as long as fetch.sh is the same, so this is where a changed download shows.)
	# Then whether openvpn3, or OpenSSL of the same x.y, has a newer release; Asio follows what openvpn3 names
	t=$(mktemp -d)
	if androidopenvpn/fetch.sh "$t"; then echo "ok   the OpenVPN library's sources have the pinned checksums, and the patches go on"; else echo "FAIL androidopenvpn/fetch.sh"; rc=1; fi
	rm -rf "$t"
	of() { sed -n "s/^$1=\([^ ]*\).*/\1/p" androidopenvpn/fetch.sh; }
	ssl=$(of OPENSSL)
	for p in "OpenVPN/openvpn3 release/ $(sed -n 's|^OPENVPN3=.*# release/||p' androidopenvpn/fetch.sh)" "openssl/openssl openssl- $ssl ${ssl%.*}."; do
		read -r repo prefix have line <<< "$p"
		now=$(git ls-remote --tags --refs "https://github.com/$repo" "refs/tags/$prefix${line:-}*" | sed "s|.*refs/tags/$prefix||" | grep -xE '[0-9.]+' | sort -V | tail -n 1 || true)
		if [[ -z "$have" || -z "$now" ]]; then echo "FAIL $repo: pinned [$have], newest [$now]"; rc=1
		elif [[ "$now" == "$have" ]]; then echo "ok   $repo $have is the newest${line:+ of ${line%.}}"
		else echo "::warning file=androidopenvpn/fetch.sh::there is a newer $repo than the pinned $have: $now"; fi
	done
	exit $rc
fi
if [[ "${1:-}" != --inside ]]; then
	exec docker run --rm -v "$PWD:/repo:ro" debian:12 bash /repo/tests/server/test_pins.sh --inside
fi
set +e
cd /repo; fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
for v in OVPN WG; do
	ok "$v: a commit, not a branch" "$([[ "$(pin ${v}_URL)" =~ ^https://raw\.githubusercontent\.com/Nyr/[a-z-]+/[0-9a-f]{40}/[a-z-]+\.sh$ ]] && echo yes)" yes
	ok "$v: with a checksum" "$([[ "$(pin ${v}_SHA256)" =~ ^[0-9a-f]{64}$ ]] && echo yes)" yes
done
ok "every download names its checksum" "$(grep -c 'fetch "\$[A-Z]*_URL" "\$[A-Z]*_SHA256" ' server/install.sh),$(grep -c 'fetch "' server/install.sh)" 4,4
# install.sh's fetch as it is written, with a curl that hands over /run/served
eval "$(awk '/^fetch\(\) \{/,/^\}/' server/install.sh)"
curl() { local o=""; while [[ $# -gt 0 ]]; do [[ $1 != -o ]] || o=$2; shift; done; [[ -f /run/served ]] && cat /run/served > "$o"; }
d=/root/vpn-setup; mkdir -p $d; echo 'echo the installer' > /run/served; sum=$(sha256sum /run/served | cut -d' ' -f1)
fetch https://example.com/x "$sum" $d/openvpn-install.sh 2> /run/e
ok "the one that was checked is kept, for root to run" "$?,$(cat $d/openvpn-install.sh),$(stat -c %a $d/openvpn-install.sh)" "0,echo the installer,700"
echo 'echo something else' > /run/served
fetch https://example.com/x "$sum" $d/openvpn-install.sh 2> /run/e
ok "another one is refused" "$?,$(grep -c "isn't the one that was checked" /run/e)" 1,1
ok "and the one from before stays" "$(cat $d/openvpn-install.sh),$(ls $d | wc -l)" "echo the installer,1"
fetch https://example.com/x "$sum" $d/wireguard-install.sh 2> /run/e
ok "with none before, none is left" "$?,$(ls $d | wc -l)" 1,1
rm /run/served
fetch https://example.com/x "$sum" $d/wireguard-install.sh 2> /run/e
ok "a download that fails leaves nothing" "$?,$(grep -c "couldn't download" /run/e),$(ls $d | wc -l)" 1,1,1
if [[ $fails -eq 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
