#!/usr/bin/env bash
# The VPN installers that server/install.sh downloads and runs as root: one commit each, checked before it runs.
#   tests/server/test_pins.sh              install.sh's own fetch, with a stand-in for curl (needs docker; nothing
#                                          is downloaded)
#   tests/server/test_pins.sh --upstream   what the pinned addresses really hold has the pinned checksums, and
#                                          whether Nyr has a newer commit by now (needs GitHub). A newer one is
#                                          said, not failed: read it, run test_upkeep.sh --real with it, then
#                                          change the address and the checksum together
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
