#!/usr/bin/env bash
# Tests for server/bin/vpn-usage, in a throwaway container with a made-up server:
#   tests/test_vpn_usage.sh            (needs docker)
# Inside the container it runs the tool itself with stand-ins for wg and logger, and real iptables.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/.."
	exec docker run --rm --cap-add NET_ADMIN -v "$PWD:/repo:ro" debian:12 bash -c \
		'(apt-get update && apt-get install -y iptables iproute2 procps python3 tzdata) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/test_vpn_usage.sh --inside'
fi
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
export VPN_SYNC_LIB=/repo/server/lib VPN_SYNC_CONF=/none WG_CONF=/t/wg0.conf OVPN_PKI=/t/pki PATH=/t/bin:$PATH
SINCE=$(($(date +%s) - 600)); U=/repo/server/bin/vpn-usage; D=/var/lib/vpn-sync/usage
mkdir -p /t/bin /t/pki /run/openvpn-server /etc/openvpn/server
printf '#!/bin/sh\n[ "$1" = show ] && cat /t/wgdump\n' > /t/bin/wg; printf '#!/bin/sh\necho "$*" >> /t/log\n' > /t/bin/logger; chmod +x /t/bin/*
printf '# BEGIN_PEER phone\n[Peer]\nPublicKey = PK\nAllowedIPs = 10.7.0.2/32, fddd::2/128\n# END_PEER phone\n' > $WG_CONF
printf 'V\t1\t\t00\tunknown\t/CN=server\nV\t1\t\t01\tunknown\t/CN=tv\n' > /t/pki/index.txt
printf 'tv,10.8.0.2,fddd:1::2\n' > /etc/openvpn/server/ipp.txt
wg() { printf 'PRIV\tPUB\t51820\toff\nPK\tPSK\t1.2.3.4:5\t10.7.0.2/32\t1\t%s\t%s\t25\n' "$1" "$2" > /t/wgdump; }
status() { printf 'TITLE,x\nCLIENT_LIST,tv,1.2.3.4:5,10.8.0.2,,%s,%s,x,%s,UNDEF,0,0\n%s' "$1" "$2" "$SINCE" "$3" > /run/openvpn-server/status-server.log; }
used() { $U report | awk -F'\t' -v n="$1" '$1=="USAGE" && $2==n {print $3+$4}'; }
paused() { awk -F'\t' -v n="$1" '$1==n {print $2}' $D/paused.tsv; }
fresh() { rm -rf $D; mkdir -p $D; : > /t/log; wg 0 0; status 0 0 $'END\n'; $U collect; }

fresh; wg 100 50; $U collect; ok "counts WireGuard" "$(used phone)" 150
wg 10 5; $U collect; ok "a smaller counter is a new session" "$(used phone)" 165
if ip link add wg0 type dummy 2>/dev/null || ip link add wg0 type veth peer name wg0p 2>/dev/null; then
	fresh; wg 1000 0; $U collect; ip link del wg0; ip link add wg0 type dummy 2>/dev/null || ip link add wg0 type veth peer name wg0p
	wg 5000 5000; $U collect; ok "a new interface's counters count in full" "$(used phone)" 11000; ip link del wg0
else echo "skip a new interface's counters (can't make one here)"; fi
# the status file caught half written keeps the session
fresh; status 1000 1000 $'END\n'; $U collect; a=$(used tv); status 5000 5000 ""; $U collect; status 6000 6000 $'END\n'; $U collect
ok "a half-written status file loses nothing" "$(used tv)" "$((a + 10000))"

fresh; $U limit phone --tz Asia/Tokyo --daily 1KB --action pause >/dev/null; ok "--tz first is kept" "$(cat $D/tz)" Asia/Tokyo
fresh; $U limit phone --daily 1000 --monthly 3000 --action pause >/dev/null; wg 4000 0; $U collect; ok "daily limit pauses" "$(paused phone)" daily
$U resume phone >/dev/null; $U collect; ok "then the monthly one" "$(paused phone)" monthly
$U resume phone >/dev/null; $U collect; $U collect; ok "resumed from both stays on" "$(paused phone)" ""

fresh; $U pause phone >/dev/null; ok "blocks IPv4" "$(iptables -S VPNSYNC-BLOCK | grep -c 10.7.0.2)" 2
ok "blocks IPv6" "$(ip6tables -S VPNSYNC-BLOCK 2>/dev/null | grep -c fddd::2)" "$(ip6tables -S FORWARD >/dev/null 2>&1 && echo 2 || echo 0)"
iptables -I FORWARD 1 -s 10.0.0.0/8 -j ACCEPT; $U collect; ok "the block stays first" "$(iptables -S FORWARD | sed -n 2p)" "-A FORWARD -j VPNSYNC-BLOCK"
ok "and only once" "$(iptables -S FORWARD | grep -c VPNSYNC-BLOCK)" 1
$U resume phone >/dev/null; ok "resume unblocks" "$(iptables -S VPNSYNC-BLOCK | grep -c DROP || true)" 0
$U pause tv >/dev/null; ok "an OpenVPN device by its kept address" "$(iptables -S VPNSYNC-BLOCK | grep -c 10.8.0.2)" 2
$U forget tv >/dev/null; ok "forget unblocks" "$(iptables -S VPNSYNC-BLOCK | grep -c DROP || true)" 0

# the last day a device has internet
day() { date -d "$1" +%F; }
fresh; $U expire phone "$(day today)" >/dev/null; ok "works through its last day" "$(paused phone)" ""
ok "reports it" "$($U report | grep EXPIRY)" "EXPIRY	phone	$(day today)"
$U expire phone "$(day yesterday)" >/dev/null; ok "paused after it" "$(paused phone)" expired
ok "and blocked" "$(iptables -S VPNSYNC-BLOCK | grep -c 10.7.0.2)" 2
$U collect; ok "stays expired" "$(paused phone)" expired; ok "said once" "$(grep -c 'paused: expired' /t/log)" 1
$U resume phone 2>/dev/null && r=0 || r=$?; ok "resume says to change the date" "$r$(paused phone)" 66expired
$U limit phone --daily 1GB >/dev/null; $U limit phone --clear >/dev/null; ok "a limit doesn't lift it" "$(paused phone)" expired
$U expire phone 30d >/dev/null; ok "a later date brings it back" "$(paused phone)$(awk '{print $2}' $D/expiry.tsv)" "$(day 'today + 30 days')"
$U expire phone "$(day yesterday)" >/dev/null; $U expire phone never >/dev/null; ok "so does never" "$(paused phone)$(cat $D/expiry.tsv)" ""
$U pause phone >/dev/null; $U expire phone "$(day yesterday)" >/dev/null; ok "a pause by hand stays one" "$(paused phone)" manual
$U expire phone never >/dev/null; $U collect; ok "and outlives the date" "$(paused phone)" manual
fresh; $U expire phone "$(day yesterday)" --tz UTC >/dev/null; $U forget phone; ok "forget drops the date" "$(cat $D/expiry.tsv $D/paused.tsv)" ""
for bad in 2026-13-01 2026-02-30 soon "" "-1d" "1; x"; do $U expire phone "$bad" >/dev/null 2>&1 && r=0 || r=$?; ok "refuses '$bad'" "$r" 64; done
$U expire nobody 3d >/dev/null 2>&1 && r=0 || r=$?; ok "refuses an unknown device" "$r" 66
wg 5000 0; fresh; $U limit phone --daily 1000 --action pause >/dev/null; wg 5000 0; $U collect; $U expire phone "$(day yesterday)" >/dev/null
ok "expiry outranks a limit" "$(paused phone)" expired

# Reality and the add-ons: the device is taken out and put back, once each
mkdir -p /usr/local/sbin /usr/local/etc/xray; echo '"reality"' > /t/xray.json; echo "port 1" > /usr/local/etc/xray/vpn-sync-keys; export XRAY_CONF=/t/xray.json
printf '#!/bin/sh\necho "reality $*" >> /t/held\n[ ! -e /t/broken ]\n' > /usr/local/sbin/vpn-reality; chmod +x /usr/local/sbin/vpn-reality
fresh; : > /t/held; $U pause phone >/dev/null; $U collect; $U collect; ok "taken out of Reality once" "$(cat /t/held)" "reality suspend phone"
: > /t/held; $U resume phone >/dev/null; $U collect; ok "put back once" "$(cat /t/held)" "reality unsuspend phone"
: > /t/held; touch /t/broken; $U pause phone >/dev/null 2>&1 && r=0 || r=$?; ok "a failure is reported" "$r" 70
rm /t/broken; $U collect; ok "and tried again" "$(wc -l < /t/held)" 2
ok "a held lock doesn't hang the timer" "$( (flock 8; timeout 20 $U collect && echo fine) 8>$D/.held.lock)" fine

# the timer and commands by hand at the same time
fresh; $U limit phone --daily 1GB --action pause >/dev/null; bad=0
for i in $(seq 1 25); do $U collect & a=$!; $U pause phone >/dev/null & b=$!; $U collect & c=$!; wait $a || bad=1; wait $b || bad=1; wait $c || bad=1
	[[ "$(paused phone)" == manual ]] || bad=1; $U resume phone >/dev/null || bad=1; [[ -z "$(paused phone)" ]] || bad=1; done
ok "collect and pause at the same time" "$bad" 0
ok "no temporary files left" "$(find $D -name '.tmp.*' -o -name '*.new' | wc -l)" 0
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
