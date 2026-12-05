#!/usr/bin/env bash
# Tests for server/bin/vpn-status in throwaway containers (needs docker): tests/test_vpn_status.sh
# Debian's awk is mawk, the RHEL family's and Fedora's is gawk, Ubuntu's mawk: what one prints the other may not.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/.."
	for img in debian:12 debian:13 ubuntu:22.04 ubuntu:26.04 almalinux:9 almalinux:10 rockylinux/rockylinux:9 rockylinux/rockylinux:10 fedora quay.io/centos/centos:stream9 quay.io/centos/centos:stream10; do
		echo "== $img"
		docker run --rm -v "$PWD:/repo:ro" "$img" bash /repo/tests/test_vpn_status.sh --inside
	done
	exit 0
fi
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
mkdir -p /run/openvpn-server /var/lib/vpn-sync /t/bin /usr/local/sbin
printf 'TIME,x,5\nCLIENT_LIST,a,udp4:1.2.3.4:55,10.8.0.2,,1,2,x,9\nCLIENT_LIST,b,[2001:db8::1]:77,10.8.0.3,,1,2,x,9\nCLIENT_LIST,c,5.6.7.8:99,10.8.0.4,,1,99999999999,x,9\nCLIENT_LIST,UNDEF,5.6.7.8:99,,,1,2,x,9\nEND\n' > /run/openvpn-server/status-server.log
printf '# BEGIN_PEER phone\n[Peer]\nPublicKey = PK\nAllowedIPs = 10.7.0.2/32\n# END_PEER phone\n' > /t/wg0.conf
printf 'PROBE1\n' > /var/lib/vpn-sync/probe-wg.pub; printf 'PROBE2\n' > /var/lib/vpn-sync/probe-wg-iphone.pub
printf '#!/bin/sh\nprintf "PRIV\\tPUB\\t1\\toff\\n"; for k in PROBE1 PK PROBE2; do printf "$k\\tPSK\\t[2001:db8::2]:5\\t10.7.0.2/32\\t7\\t99999999999\\t2\\t25\\n"; done\n' > /t/bin/wg; chmod +x /t/bin/wg
out=$(PATH=/t/bin:$PATH WG_CONF=/t/wg0.conf VPN_SYNC_LIB=/repo/server/lib bash /repo/server/bin/vpn-status) || { echo "FAIL it stopped"; exit 1; }
ok "ends" "$(tail -1 <<< "$out")" END
ok "OpenVPN addresses" "$(awk -F'\t' '$1=="OVPN" {print $3, $8}' <<< "$out" | paste -sd, -)" "1.2.3.4 55,2001:db8::1 77,5.6.7.8 99"
ok "large counters" "$(awk -F'\t' '$2=="c" {print $6}' <<< "$out")" 99999999999
ok "the apps' check peers aren't devices" "$(awk -F'\t' '$1=="WG" {print $2, $3, $5}' <<< "$out" | paste -sd, -)" "phone 2001:db8::2 99999999999"
ok "health is whole numbers" "$(awk -F'\t' '$1=="HEALTH"' <<< "$out" | cut -f2-6 | grep -cE '^[0-9]+(	[0-9]+){4}$')" 1
[[ $fails -eq 0 ]]
