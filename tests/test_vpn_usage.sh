#!/usr/bin/env bash
# Tests for server/bin/vpn-usage, in a throwaway container with a made-up server:
#   tests/test_vpn_usage.sh            (needs docker)
# Inside the container it runs the tool itself with stand-ins for wg, logger and (where it matters) the clock,
# and real iptables. All of it once with mawk and once with gawk (where there's a mawk), on Debian, Ubuntu,
# AlmaLinux and Fedora.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/.."; rc=0
	for img in debian:12 debian:13 ubuntu:26.04 almalinux:10 fedora; do
		echo "======== $img"
		case $img in
		debian*|ubuntu*) get='apt-get update && apt-get install -y iptables iproute2 procps python3 tzdata gawk' ;;
		*) get='dnf install -y iptables-nft iproute procps-ng python3 tzdata gawk findutils' ;;
		esac
		docker run --rm --name "vpnsync-feat-usage-$$" --cap-add NET_ADMIN -v "$PWD:/repo:ro" "$img" bash -c \
			"($get) >/dev/null 2>&1 || { echo 'no packages'; exit 1; }; bash /repo/tests/test_vpn_usage.sh --inside" || rc=1
	done
	exit $rc
fi
if [[ -z "${2:-}" ]]; then
	rc=0
	for a in mawk gawk; do
		echo "---- $a"; command -v $a >/dev/null || { echo "skip $a"; continue; }
		mkdir -p /t-$a/bin; ln -s "$(command -v $a)" /t-$a/bin/awk; ln -sfn /t-$a /t
		bash "$0" --inside $a || rc=1
	done
	exit $rc
fi
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
export VPN_SYNC_LIB=/repo/server/lib VPN_SYNC_CONF=/none WG_CONF=/t/wg0.conf OVPN_PKI=/t/pki PATH=/t/bin:$PATH
# in a time zone where it's just past noon: no midnight, and no new hour, can fall between two counts
m=$(($(date +%s) / 60 % 1440 - 720)); TZ=$(printf 'NOON%s%02d:%02d' "$([[ $m -lt 0 ]] && echo - || echo +)" $((${m#-} / 60)) $((${m#-} % 60))); export TZ
ok "it's noon" "$(date +%H)" 12
SINCE=$(($(date +%s) - 600)); U=/repo/server/bin/vpn-usage; D=/var/lib/vpn-sync/usage
exits() { local a=0 b=0; $U report >/dev/null 2>&1 || a=$?; $U show >/dev/null 2>&1 || b=$?; echo "report $a, show $b"; }          # (their exit statuses)
mkdir -p /t/bin /t/pki /run/openvpn-server /etc/openvpn/server
printf '#!/bin/sh\n[ "$1" = show ] && cat /t/wgdump\n' > /t/bin/wg; printf '#!/bin/sh\necho "$*" >> /t/log\n' > /t/bin/logger; chmod +x /t/bin/*
printf '# BEGIN_PEER phone\n[Peer]\nPublicKey = PK\nAllowedIPs = 10.7.0.2/32, fddd::2/128\n# END_PEER phone\n' > $WG_CONF
printf 'V\t1\t\t00\tunknown\t/CN=server\nV\t1\t\t01\tunknown\t/CN=tv\n' > /t/pki/index.txt
printf 'tv,10.8.0.2,fddd:1::2\n' > /etc/openvpn/server/ipp.txt
wg() { printf 'PRIV\tPUB\t51820\toff\nPK\tPSK\t1.2.3.4:5\t10.7.0.2/32\t1\t%s\t%s\t25\n' "$1" "$2" > /t/wgdump; }
status() { printf 'TITLE,x\nCLIENT_LIST,tv,1.2.3.4:5,10.8.0.2,,%s,%s,x,%s,UNDEF,0,0\n%s' "$1" "$2" "$SINCE" "$3" > /run/openvpn-server/status-server.log; }
used() { $U report | awk -F'\t' -v n="$1" '$1=="USAGE" && $2==n {print $3+$4}'; }
paused() { awk -F'\t' -v n="$1" '$1""==n"" {print $2}' $D/paused.tsv; }
fresh() { rm -rf $D; mkdir -p $D; : > /t/log; wg 0 0; status 0 0 $'END\n'; $U collect; }

fresh; wg 100 50; $U collect; ok "counts WireGuard" "$(used phone)" 150
wg 10 5; $U collect; ok "a smaller counter is a new session" "$(used phone)" 165
if ip link add wg0 type dummy 2>/dev/null || ip link add wg0 type veth peer name wg0p 2>/dev/null; then
	fresh; wg 1000 0; $U collect; ip link del wg0; ip link add wg0 type dummy 2>/dev/null || ip link add wg0 type veth peer name wg0p
	wg 5000 5000; $U collect; ok "a new interface's counters count in full" "$(used phone)" 11000; ip link del wg0
else echo "skip a new interface's counters (can't make one here)"; fi
# each device's own hours of today, and when it last used the VPN and over which (its page)
fresh; wg 100 50; $U collect; ok "its hour of today" "$(cat $D/dhour-$(date +%F).tsv)" "phone	$(date +%H)	50	100"
ok "when it last used it, over which" "$(cut -f1,2 $D/seen.tsv),$(( $(date +%s) - $(cut -f4 $D/seen.tsv) < 60 ))" "phone	wg,1"
s=$(cut -f3 $D/seen.tsv); wg 200 100; $U collect; ok "the same session a minute on" "$(cut -f3 $D/seen.tsv)" "$s"
ok "and the hour adds up" "$(cut -f3,4 $D/dhour-$(date +%F).tsv)" "100	200"
printf 'phone\twg\t1000\t1000\n' > $D/seen.tsv; wg 300 150; $U collect; ok "a new session after a quiet while" "$(( $(cut -f3 $D/seen.tsv) > 1000 ))" 1
status 500 500 $'END\n'; $U collect; ok "OpenVPN too" "$(grep -c '^tv	ovpn	' $D/seen.tsv)" 1
# history: every day kept, all devices or only some
printf 'phone\t10\t1\ntv\t5\t2\n' > $D/day-2001-02-03.tsv; printf '007\t1\t1\n7\t2\t2\n' > $D/day-2001-02-04.tsv; : > $D/day-2001-03-01.tsv
h=$($U history)
ok "history: its first line" "$(head -1 <<< "$h" | cut -f1,3)" "HISTORYAT	$(date +%F)"
ok "history: the days, oldest first, with one nothing was used on" "$(grep ^DAY <<< "$h" | head -3 | tr '\n' ' ')" "DAY	2001-02-03	15	3 DAY	2001-02-04	3	3 DAY	2001-03-01	0	0 "
ok "history: each device's months" "$(grep '^MONTH	2001' <<< "$h" | sort | tr '\n' ' ')" "MONTH	2001-02	007	1	1 MONTH	2001-02	7	2	2 MONTH	2001-02	phone	10	1 MONTH	2001-02	tv	5	2 "
ok "history: of one device" "$($U history tv | grep '	2001-' | tr '\n' ' ')" "DAY	2001-02-03	5	2 DAY	2001-02-04	0	0 DAY	2001-03-01	0	0 MONTH	2001-02	tv	5	2 "
ok "history: 7 is not 007, and two together" "$($U history 7 tv | grep '2001-02-0' | tr '\n' ' ')" "DAY	2001-02-03	5	2 DAY	2001-02-04	2	2 "
ok "history: a name that can't be" "$($U history 'a b' 2>&1; echo $?)" "invalid device name
64"
rm -f $D/day-2001-*
$U forget phone >/dev/null; ok "forget drops it" "$(cut -f1 $D/seen.tsv)" tv
ok "and what it used: a new one of that name starts with nothing" "$(grep -c '^phone' $D/day-$(date +%F).tsv $D/dhour-$(date +%F).tsv | cut -d: -f2 | paste -sd,),$(grep -c '^tv' $D/day-$(date +%F).tsv)" "0,0,1"
# OpenVPN writes its file on its own clock: a session that began between that and the last count is new
ostatus() { # WRITTEN [SINCE RX TX]
	{ printf 'TITLE,x\nTIME,x,%s\n' "$1"; [ $# -eq 1 ] || printf 'CLIENT_LIST,tv,1.2.3.4:5,10.8.0.2,,%s,%s,x,%s,UNDEF,0,0\n' "$3" "$4" "$2"; printf 'END\n'; } > /run/openvpn-server/status-server.log; }
t=$(date +%s); rm -rf $D; mkdir -p $D; wg 0 0; ostatus $((t - 50)); $U collect; ostatus $((t + 10)) $((t - 30)) 700 300; $U collect
ok "a session that began before the last count, after OpenVPN's last file" "$(used tv)" 1000
ostatus $((t + 70)) $((t - 30)) 900 300; $U collect; ok "only what's new after that" "$(used tv)" 1200
$U collect; ok "nothing new, nothing counted" "$(used tv)" 1200
ostatus $((t + 130)) $((t - 600)) 5000 5000; $U collect; ok "one older than the last file isn't new" "$(used tv)" 1200
rm $D/ovpn-read $D/last*; ostatus $((t + 190)) $((t - 600)) 5000 5000; $U collect; ok "nor is anything at the first count" "$(used tv)" 1200
# the status file caught half written keeps the session
fresh; status 1000 1000 $'END\n'; $U collect; a=$(used tv); status 5000 5000 ""; $U collect; status 6000 6000 $'END\n'; $U collect
ok "a half-written status file loses nothing" "$(used tv)" "$((a + 10000))"

fresh; $U limit phone --tz Asia/Tokyo --daily 1KB --action pause >/dev/null; ok "--tz first is kept" "$(cat $D/tz)" Asia/Tokyo
# a zone by the name this system has for it: newer ones leave the old names out, older ones don't know the new ones
fresh; $U limit phone --daily 5GB --tz Asia/Calcutta >/dev/null; ok "India's old name" "$(grep -cxE 'Asia/(Calcutta|Kolkata)' $D/tz),$(TZ=$(cat $D/tz) date +%z)" 1,+0530
mkdir -p /t/zones/Europe; touch /t/zones/Europe/Kiev; VPNSYNC_ZONES=/t/zones $U limit phone --daily 5GB --tz Europe/Kyiv >/dev/null; ok "a new name on an old system" "$(cat $D/tz)" Europe/Kiev
fresh; out=$($U limit phone --daily 5GB --tz Mars/Base 2>&1); ok "one nobody knows is said" "$(grep -c "doesn't know the time zone 'Mars/Base'" <<< "$out"),$(ls $D | grep -c '^tz$')" 1,0
mkdir -p /t/zones/Asia; touch /t/zones/Asia/Kolkata; echo Asia/Calcutta > $D/tz; VPNSYNC_ZONES=/t/zones $U collect; ok "one that a backup brought from another system" "$(cat $D/tz)" Asia/Kolkata
# a full disk (nothing can be written to a file): what's there stays
same() { [[ "$(cat "$1")" == "$(cat "$2")" ]] && echo same; }
full() { (trap "" XFSZ; ulimit -f 0; "$@") >/dev/null 2>&1 || true; }
fresh; wg 100 50; $U collect; $U limit phone --daily 5GB >/dev/null; $U label phone "Mum's" >/dev/null; for f in last limits labels; do cp $D/$f.tsv /t/$f.was; done; cp $D/day-$(date +%F).tsv /t/day.was
wg 300 150; full $U collect; full $U label phone other; full $U limit phone --daily 1GB
ok "a full disk leaves every file" "$(for f in last limits labels; do same $D/$f.tsv /t/$f.was; done | paste -sd,),$(same $D/day-$(date +%F).tsv /t/day.was)" same,same,same,same
$U collect; ok "and with room again the data of that time is counted" "$(used phone)" 450
# paused, and another device is connected with the address it had
fresh; $U pause tv >/dev/null; printf 'tv,10.8.0.2,\n' > /etc/openvpn/server/ipp.txt
printf 'CLIENT_LIST,laptop,1.2.3.4:5,10.8.0.2,,0,0,x,%s,UNDEF,0,0\nEND\n' "$SINCE" > /run/openvpn-server/status-server.log
$U collect; ok "an address that's another device's now isn't blocked" "$(iptables -S VPNSYNC-BLOCK | grep -c 10.8.0.2)" 0
status 0 0 $'END\n'; iptables -F VPNSYNC-BLOCK; $U enforce; ok "blocked as the server starts" "$?,$(iptables -S VPNSYNC-BLOCK | grep -c 10.8.0.2)" 0,2
printf 'tv,10.8.0.2,fddd:1::2\n' > /etc/openvpn/server/ipp.txt; $U resume tv >/dev/null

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

# several at once are one change; one that fails half way is known to be out somewhere
fresh; : > /t/held; : > /run/vpn-sync-held.sum; $U person phone Ann >/dev/null; $U person tv Ann >/dev/null; $U person-pause Ann >/dev/null; $U collect
ok "devices paused together are one change" "$(cat /t/held)" "reality suspend phone tv"
: > /t/held; $U person-resume Ann >/dev/null; ok "and one to put them back" "$(cat /t/held)" "reality unsuspend phone tv"
: > /t/held; touch /t/broken; $U pause phone >/dev/null 2>&1 || true; rm /t/broken; $U resume phone >/dev/null; $U collect
ok "resumed before it was out everywhere: put back" "$(tail -n1 /t/held)" "reality unsuspend phone"; ok "and done with" "$(cat $D/held.tsv)" ""
$U pause phone >/dev/null; : > /t/held; mkdir -p /etc/vpn-sync/addons; echo '{}' > /etc/vpn-sync/addons/x.held; $U collect
ok "when those lists change, paused devices are taken out again" "$(cat /t/held)" "reality suspend phone"
: > /t/held; $U collect; ok "once" "$(cat /t/held)" ""; rm /etc/vpn-sync/addons/x.held; $U resume phone >/dev/null
$U pause phone >/dev/null; printf 'phone\t?\n' > $D/held.tsv; : > /t/held; $U resume phone >/dev/null; ok "an uncertain one is put back" "$(cat /t/held)" "reality unsuspend phone"
( flock 9; sleep 2 ) 9>/run/vpn-sync.lock & sleep 0.3; $U pause phone >/dev/null; ok "waits for another change to the server" "$(tail -n1 /t/held)" "reality suspend phone"; wait; $U resume phone >/dev/null
rm /usr/local/etc/xray/vpn-sync-keys

# ---- Reality and AmneziaWG are counted
echo "port 1" > /usr/local/etc/xray/vpn-sync-keys; echo '"reality" "vpnsync-api-in"' > /t/xray.json; export XRAY_BIN=/t/bin/xray ADDON_DIR=/t/addons
printf '#!/bin/sh\n[ ! -e /t/xray-fails ] && cat /t/xstats\n' > /t/bin/xray; printf '#!/bin/sh\n[ "$1" = show ] && cat /t/inv\n[ "$1" = is-failed ] && [ ! -e /t/counter-failed ] && exit 1\nexit 0\n' > /t/bin/systemctl
printf '#!/bin/sh\n[ ! -e /t/awg-fails ] && cat /t/awgdump\n' > /t/bin/awg; chmod +x /t/bin/*
xs() { printf '{"stat":[{"name":"user>>>phone>>>traffic>>>uplink","value":%s},{"name":"user>>>phone>>>traffic>>>downlink","value":%s},{"name":"inbound>>>x>>>traffic>>>uplink","value":9}]}' "$1" "$2" > /t/xstats; }
echo one > /t/inv; echo '{}' > /t/xstats; fresh; wg 0 0; $U collect
xs 100 50; $U collect; ok "a first byte on Reality counts" "$(used phone)" 150
xs 300 100; $U collect; $U collect; ok "and what follows, once" "$(used phone)" 400
touch /t/xray-fails; $U collect; rm /t/xray-fails; xs 400 100; $U collect; ok "one look that failed loses nothing and counts nothing twice" "$(used phone)" 500
echo broken > /t/xstats; $U collect; xs 400 200; $U collect; ok "nor does an answer that isn't one" "$(used phone)" 600
echo two > /t/inv; xs 1000 1000; $U collect; ok "Xray started again: all of it is new" "$(used phone)" 2600
$U limit phone --daily 2600 --action pause >/dev/null; ok "and it counts towards a limit" "$(paused phone)" daily; $U limit phone --clear >/dev/null
ok "all counted" "$($U report | grep -c UNCOUNTED)" 0
ok "  and both end well" "$(exits)" "report 0, show 0"
echo '"reality"' > /t/xray.json; ok "one that doesn't count says so" "$($U report | grep UNCOUNTED)" "UNCOUNTED	reality"
ok "  and still ends well, in the table too" "$(exits)" "report 0, show 0"
mkdir -p $ADDON_DIR/amneziawg; for a in "tuic vpn" "fail2ban service" "amneziawg vpn"; do printf 'ID=%s\nNAME="x"\nKIND=%s\n' $a > $ADDON_DIR/${a% *}.conf; done
ok "and so does an add-on VPN, but AmneziaWG" "$($U report | grep UNCOUNTED | cut -f2 | paste -sd,)" reality,tuic; ok "in the table too" "$($U show | grep counted | paste -sd/)" "(not counted: reality)/(counted when counting is switched on: tuic; vpn-addon count on)"
rm /usr/local/etc/xray/vpn-sync-keys $ADDON_DIR/tuic.conf $ADDON_DIR/fail2ban.conf
if ip link add awg0 type dummy 2>/dev/null || ip link add awg0 type veth peer name awg0p 2>/dev/null; then
	echo '{"users":[{"name":"phone","public":"APK"}]}' > $ADDON_DIR/amneziawg/config.json
	adump() { printf 'PRIV\tPUB\t51821\t4\t40\t80\t20\t30\t0\t0\t1\t2\t3\t4\toff\nAPK\tPSK\t1.2.3.4:5\t10.66.0.2/32\t1\t%s\t%s\t25\nOTHER\tPSK\t(none)\t10.66.0.3/32\t0\t77\t77\toff\n' "$1" "$2" > /t/awgdump; }
	fresh; adump 1000 1000; $U collect; ok "AmneziaWG: what was there before isn't new" "$(used phone)" ""
	adump 1100 1050; $U collect; ok "what comes is" "$(used phone)" 150
	touch /t/awg-fails; $U collect; rm /t/awg-fails; adump 1200 1050; $U collect; ok "a failed look loses nothing" "$(used phone)" 250
	ip link del awg0; $U collect; ip link add awg0 type dummy 2>/dev/null || ip link add awg0 type veth peer name awg0p 2>/dev/null
	adump 2000 2000; $U collect; ok "a new interface counts in full" "$(used phone)" 4250; ip link del awg0
else echo "skip AmneziaWG (can't make an interface here)"; fi
# the sing-box add-ons: what vpnsync-count adds up, in sb-<id>.json
sbs() { printf '{"mark": "%s", "since": 1, "users": {%s}, "open": {}}' "$1" "$2" > $D/sb-hysteria2.json; }
printf 'ID=hysteria2\nNAME="Hysteria2"\nKIND=vpn\n' > $ADDON_DIR/hysteria2.conf; mkdir -p $ADDON_DIR/hysteria2; echo '{"inbounds": [{}]}' > $ADDON_DIR/hysteria2/config.json
ok "sing-box: not counted while counting is off, and says so" "$($U report | grep UNCOUNTED)" "UNCOUNTED	hysteria2"
ok "  and with only sing-box add-ons uncounted" "$(exits)" "report 0, show 0"
touch $ADDON_DIR/.count; ok "nor on, while its sing-box hasn't the API" "$($U report | grep UNCOUNTED)" "UNCOUNTED	hysteria2"
echo '{"inbounds": [{}], "services": [{"type": "api", "tag": "vpnsync-api"}]}' > $ADDON_DIR/hysteria2/config.json
ok "counted with both" "$($U report | grep -c UNCOUNTED)" 0
touch /t/counter-failed; ok "not while the counter has given up" "$($U report | grep UNCOUNTED)" "UNCOUNTED	hysteria2"; rm /t/counter-failed
fresh; sbs m1 '"phone": [100, 1000]'; $U collect; ok "its totals begin at nothing: all of them count" "$(used phone)" 1100
sbs m1 '"phone": [150, 1100]'; $U collect; $U collect; ok "and what follows, once" "$(used phone)" 1250
echo '{"mark": "m1", "us' > $D/sb-hysteria2.json; $U collect; sbs m1 '"phone": [200, 1100], "tv": [1, 1]'; $U collect
ok "a file that can't be read loses nothing" "$(used phone),$(used tv)" 1300,2
sbs m2 '"phone": [5, 5]'; $U collect; ok "begun again: all of it is new" "$(used phone)" 1310
sbs m2 '"phone": [15, 5], "a\tb": [9, 9]'; $U collect; ok "a name that isn't one is left out" "$(used phone),$($U report | grep -c 'a	b')" 1320,0
rm $ADDON_DIR/.count; sbs m2 '"phone": [20, 10]'; $U collect
ok "turned off: its last numbers count" "$(used phone),$(ls $D | grep -c sb-)" 1330,1
sbs m2 '"phone": [21, 10]'; $U collect; ok "and what the counter writes as it stops" "$(used phone)" 1331
touch -d '3 minutes ago' $D/sb-hysteria2.json; $U collect
ok "then its files go" "$(used phone),$(ls $D | grep -c sb-),$(cat $D/marks.tsv $D/last.tsv | grep -c hysteria2)" 1331,0,0
ok "and it says so" "$($U report | grep UNCOUNTED)" "UNCOUNTED	hysteria2"
touch $ADDON_DIR/.count; sbs m3 '"phone": [1, 1]'; touch -d '3 minutes ago' $D/sb-hysteria2.json; rm $ADDON_DIR/hysteria2.conf; $U collect
ok "the add-on removed: the same" "$(used phone),$(ls $D | grep -c sb-)" 1333,0
rm -rf $ADDON_DIR /t/bin/systemctl /t/bin/xray /t/bin/awg; unset ADDON_DIR; echo '"reality"' > /t/xray.json

# ---- people
who() { awk -F'\t' -v n="$1" '$1""==n"" {print $2 "/" $4}' $D/paused.tsv; }
use() { wg "$1" 0; status "$2" 0 $'END\n'; $U collect; }
rc() { "$@" >/dev/null 2>/t/err && echo 0 || echo $?; }
wg 0 0; fresh; $U person phone "Ann Lee" >/dev/null; $U person tv "Ann Lee" >/dev/null
$U person-limit "Ann Lee" --daily 1000 --action pause >/dev/null
use 600 0; ok "under the limit together" "$(who phone)$(who tv)" ""
use 600 600; ok "the devices' sum reaches it: all paused" "$(who phone),$(who tv)" "daily/Ann Lee,daily/Ann Lee"
ok "reported" "$($U report | grep -E '^(P[A-Z]+|LABEL|CAP|HOURS)	' | sort | paste -sd'|')" "PAUSED	phone	daily	$(day today)	Ann Lee|PAUSED	tv	daily	$(day today)	Ann Lee|PERSON	phone	Ann Lee|PERSON	tv	Ann Lee|PLIMIT	Ann Lee	1000	0	pause"
ok "logged so that the report knows it" "$(grep -cE '^-t vpn-usage -- (phone|tv) paused: daily' /t/log)" 2
a=$(stat -c %i $D/paused.tsv); $U collect; $U collect; ok "nothing new: nothing written or said" "$(stat -c %i $D/paused.tsv),$(grep -c 'paused: daily' /t/log)" "$a,2"
$U person-limit "Ann Lee" --daily 2000 >/dev/null; ok "a higher limit lifts them" "$(who phone)$(who tv)" ""
$U person-limit "Ann Lee" --daily 1000 >/dev/null; ok "a lower one pauses them" "$(who phone),$(who tv)" "daily/Ann Lee,daily/Ann Lee"
$U person-limit "Ann Lee" --action alert >/dev/null; ok "alerts only: lifted" "$(who phone)$(who tv)" ""
$U person-limit "Ann Lee" --action pause >/dev/null; $U person-limit "Ann Lee" --clear >/dev/null; ok "cleared: lifted" "$(who phone)$(who tv)$(cat $D/plimits.tsv)" ""
$U person-limit "Ann Lee" --daily 1000 --action pause >/dev/null; $U person tv none >/dev/null; ok "a device that leaves is lifted, and so are the rest when it's less" "$(who phone)$(who tv)" ""
$U person tv "Ann Lee" >/dev/null; $U person tv Bob >/dev/null; ok "also when it goes to someone else" "$(who tv)" ""
$U person tv "Ann Lee" >/dev/null; ok "and joining counts at once" "$(who phone),$(who tv)" "daily/Ann Lee,daily/Ann Lee"
$U resume tv >/dev/null; $U collect; ok "one device resumed: only that one" "$(who phone),$(who tv)" "daily/Ann Lee,"
$U person-resume "Ann Lee" >/dev/null; $U collect; ok "the person resumed" "$(who phone)$(who tv),$(grep -c '^@Ann Lee	' $D/allow.tsv)" ",1"
$U limit phone --daily 500 --action pause >/dev/null; ok "a device's own limit still holds then" "$(who phone)" "daily/"
$U person-resume "Ann Lee" >/dev/null; ok "and isn't lifted with the person" "$(who phone)" "daily/"
$U limit phone --clear >/dev/null; ok "cleared, it's back" "$(who phone)" ""
wg 0 0; fresh; $U person phone Ann >/dev/null; $U person tv Ann >/dev/null; $U limit phone --daily 100 --action pause >/dev/null; $U person-limit Ann --daily 1000 --monthly 1500 --action pause >/dev/null
use 200 0; use 200 2000; ok "its own limit first; one line each" "$(who phone),$(who tv),$(wc -l < $D/paused.tsv)" "daily/,daily/Ann,2"
$U limit phone --clear >/dev/null; ok "then the person's" "$(who phone)" "daily/Ann"
$U person-resume Ann >/dev/null; ok "then their monthly one" "$(who phone),$(who tv)" "monthly/Ann,monthly/Ann"
$U person-resume Ann >/dev/null; $U collect; ok "resumed from both" "$(who phone)$(who tv)" ""
$U forget phone >/dev/null; ok "a person keeps the limit with a device left" "$(cut -f1 $D/plimits.tsv)" Ann
$U person-expire Ann 30d >/dev/null; $U label tv TV >/dev/null; $U hours tv "1-7 00:00-24:00" >/dev/null; $U cap tv --down 5 >/dev/null 2>&1 || true
$U forget tv >/dev/null; $U collect; ok "and loses everything with the last one" "$(cat $D/{people,plimits,pexpiry,labels,caps,hours,paused,allow}.tsv)" ""
ok "unknown then" "$(rc $U person-limit Ann --daily 1GB)" 66
# by hand
wg 0 0; fresh; $U person phone Ann >/dev/null; $U person tv Ann >/dev/null; $U pause tv >/dev/null; $U person-pause Ann >/dev/null; ok "a person paused by hand" "$(who phone),$(who tv)" "manual/Ann,manual/"
ok "blocked" "$(iptables -S VPNSYNC-BLOCK | grep -c DROP)" 4
$U person-resume Ann >/dev/null; ok "resumed, but for the one paused itself" "$(who phone),$(who tv)" ",manual/"
$U person-pause Ann >/dev/null; $U pause phone >/dev/null; ok "pausing it again makes it its own" "$(who phone)" "manual/"
$U resume phone >/dev/null; $U person-pause Ann >/dev/null; $U person phone none >/dev/null; ok "a pause with a person ends when it leaves" "$(who phone)" ""
$U resume tv >/dev/null; $U person phone Ann >/dev/null; $U person-pause Ann >/dev/null; $U expire phone "$(day yesterday)" >/dev/null; $U person-expire Ann "$(day yesterday)" >/dev/null
ok "by hand before a last day" "$(who phone),$(who tv)" "manual/Ann,manual/Ann"; ok "person-resume says the day is over" "$(rc $U person-resume Ann)" 66
# last days
wg 0 0; fresh; $U person phone Ann >/dev/null; $U person tv Ann >/dev/null; $U person-expire Ann "$(day yesterday)" >/dev/null
ok "a person's last day" "$(who phone),$(who tv)" "expired/Ann,expired/Ann"; ok "reported" "$($U report | grep PEXPIRY)" "PEXPIRY	Ann	$(day yesterday)"
$U expire phone 30d >/dev/null; ok "the earlier one counts" "$(who phone)" "expired/Ann"
$U expire phone "$(day '2 days ago')" >/dev/null; ok "also the device's" "$(who phone)" "expired/"
$U expire phone never >/dev/null; ok "resume says whose" "$(rc $U resume tv),$(grep -c 'of Ann' /t/err)" "66,1"
$U person-expire Ann 3d >/dev/null; ok "a later one brings them back" "$(who phone)$(who tv)" ""
$U person-expire Ann "$(day yesterday)" >/dev/null; $U person tv none >/dev/null; ok "and so does leaving" "$(who phone),$(who tv)" "expired/Ann,"
$U person-expire Ann never >/dev/null; ok "and never" "$(who phone)$(cat $D/pexpiry.tsv)" ""
# names are text
wg 0 0; fresh; odd='O\tB.* "x" $(id) %s & 李雷 🙂'
$U person phone "  $odd " >/dev/null; $U person-limit "$odd" --daily 1000 --action pause >/dev/null; use 5000 0
ok "any characters in a person's name" "$($U report | grep '^PAUSED' | cut -f5)" "$odd"; ok "in the report as typed" "$($U report | grep '^PERSON' | cut -f3)" "$odd"
ok "another one that a pattern would match isn't it" "$(rc $U person-limit 'O\tBxx "x" $(id) %s & 李雷 🙂' --daily 1)" 66
$U person-resume "$odd" >/dev/null; $U collect; ok "resumes" "$(who phone)" ""; $U show > /t/show; ok "shown" "$(grep -cF "$odd:" /t/show)" 1
$U label phone "$odd" >/dev/null; ok "a label too" "$($U report | grep '^LABEL' | cut -f3)" "$odd"; $U label phone --clear >/dev/null; ok "cleared" "$(cat $D/labels.tsv)" ""
long=$(printf '李%.0s' $(seq 40)); ok "40 characters, whatever the bytes" "$(rc env LC_ALL=C $U label phone "$long"),$(rc $U label phone "${long}x")" 0,64
$U label phone "$(printf 'Ame\xcc\x81lie')" >/dev/null; ok "one spelling of an accent" "$($U report | grep '^LABEL' | cut -f3)" "$(printf 'Am\xc3\xa9lie')"
for bad in "" " " $'a\tb' $'a\nb' $'a\x1bb' "-x" "@x" $'a\xc2\x85b' $'a\xe2\x80\xa8b' $'\xff' $'a\xe2\x80\xaeb'; do ok "refuses the name $(printf %q "$bad")" "$(rc $U label phone "$bad"),$(rc $U person phone "$bad")" 64,64; done
ok "nor two words without quotes" "$(rc $U label phone two words)" 64; ok "nor an unknown device" "$(rc $U label nobody x),$(rc $U person nobody x),$(rc $U hours nobody always),$(rc $U cap nobody --down 1)" 66,66,66,66
$U person phone none >/dev/null; ok "none is nobody" "$(cat $D/people.tsv)" ""
printf '# BEGIN_PEER 7\n[Peer]\nPublicKey = P7\nAllowedIPs = 10.7.0.7/32\n# BEGIN_PEER 007\n[Peer]\nPublicKey = P007\nAllowedIPs = 10.7.0.8/32\n# BEGIN_PEER 1e1\n[Peer]\nPublicKey = P10\nAllowedIPs = 10.7.0.9/32\n' >> $WG_CONF
for n in 7 007 1e1; do $U person $n $n >/dev/null; done; $U person-limit 7 --daily 1GB >/dev/null; $U pause 7 >/dev/null
ok "7, 007 and 10 aren't the same" "$(wc -l < $D/people.tsv),$(cut -f1 $D/plimits.tsv),$(iptables -S VPNSYNC-BLOCK | grep -c DROP),$($U show 007 | wc -l)" "3,7,2,2"
$U forget 7 >/dev/null; ok "forgotten alone" "$(cut -f1 $D/people.tsv | paste -sd,),$(cat $D/plimits.tsv)" "007,1e1,"

# ---- places at once: the settings (vpn-report counts; its file is made up here)
R=/var/lib/vpn-sync/report/places.tsv; mkdir -p "${R%/*}"; rm -f $R
sighted() { { printf 'AT\t%s\n' "$(date +%s)"; for x in "$@"; do printf '%s\n' "$x" | tr ' ' '\t'; done; } > $R; }          # sighted "DEV phone 3 a,b,c 3" ...
only() { $U report | grep -E '^(PLACES|PPLACES|INUSE)	' | paste -sd'|'; }
wg 0 0; status 0 0 $'END\n'; fresh; ok "no limit on places" "$($U places phone),$(only)" "places at once for phone: no limit,"
$U places phone 2 >/dev/null; ok "alerts unless said" "$(only)" "PLACES	phone	2	alert"
ok "with a pause" "$($U places phone 3 --action pause),$(only)" "places at once for phone: at most 3, pauses,PLACES	phone	3	pause"
ok "another number without saying: it goes on pausing" "$($U places phone 20),$(only)" "places at once for phone: at most 20, pauses,PLACES	phone	20	pause"
$U places phone 20 --action alert >/dev/null; $U places phone 19 >/dev/null; ok "  or telling" "$(only)" "PLACES	phone	19	alert"; $U places phone 20 --action pause >/dev/null; $U places phone none >/dev/null; $U places phone 20 >/dev/null; ok "  and one that was removed is new: it alerts" "$(only)" "PLACES	phone	20	alert"
for bad in 0 21 -1 02 1.5 x "" " " "2 3" --clear; do ok "refuses '$bad' places" "$(rc $U places phone "$bad"),$(only)" "64,PLACES	phone	20	alert"; done
ok "and words it doesn't know" "$(rc $U places phone 2 --action stop),$(rc $U places phone 2 --action),$(rc $U places phone 2 pause),$(rc $U places phone 2 --action pause x),$(rc $U places phone none x)" 64,64,64,64,64
ok "nor devices that aren't here" "$(rc $U places nobody 2),$(rc $U places 'a b' 2),$(rc $U places)" 66,64,64
sighted "DEV phone 3 192.0.2.0,198.51.100.0,2001:db8:1:: 3" "DEV tv 1 - 1" "PERSON Ann 4 4"
ok "in use from now" "$($U places phone),$(only)" "places at once for phone: at most 20, alerts only; in use from 3 places now (192.0.2.0,198.51.100.0,2001:db8:1::),PLACES	phone	20	alert|INUSE	phone	3	192.0.2.0,198.51.100.0,2001:db8:1::"
ok "in the table" "$($U show phone | grep -c 'in use from 3 places, at most 20 places at once$')" 1
$U places phone none >/dev/null; ok "none; what it's in use from is said without a limit too" "$(only)" "INUSE	phone	3	192.0.2.0,198.51.100.0,2001:db8:1::"
sed -i "s/^AT.*/AT	$(($(date +%s) - 181))/" $R; ok "a count from over 3 minutes ago says nothing" "$(only),$(exits)" ",report 0, show 0"
rm $R; ok "nor does none" "$(only),$(exits)" ",report 0, show 0"
$U person phone Ann >/dev/null; $U person-places Ann 4 --action pause >/dev/null; ok "a person's devices" "$(only)" "PPLACES	Ann	4	pause"
ok "in the table too" "$($U show | grep -c '^Ann: .*; at most 4 devices at once (pauses); phone$')" 1
$U person-places Ann 5 >/dev/null; ok "another number: it goes on pausing" "$(only)" "PPLACES	Ann	5	pause"; $U person-places Ann 5 --action alert >/dev/null; ok "until it's said" "$(only)" "PPLACES	Ann	5	alert"
$U person-places Ann none >/dev/null; $U person-places Ann 5 >/dev/null; ok "a new one alerts" "$(only)" "PPLACES	Ann	5	alert"
ok "what it can't take" "$(rc $U person-places Bob 2),$(rc $U person-places Ann 21),$(rc $U person-places Ann),$(rc $U person-places Ann none --action pause)" 66,64,64,64
$U person-places Ann none >/dev/null; ok "none" "$(only)" ""
$U places phone 2 >/dev/null; $U person-places Ann 2 >/dev/null; $U forget phone >/dev/null; ok "forget drops both" "$(only)$(cat $D/places.tsv $D/pplaces.tsv)" ""

# ---- hours, at made-up times
cat > /t/bin/date <<'X'
#!/bin/sh
for a in "$@"; do [ "$a" = -d ] && exec /bin/date "$@"; done
[ -s /t/now ] && exec /bin/date -d "@$(cat /t/now)" "$@"
exec /bin/date "$@"
X
chmod +x /t/bin/date
at() { TZ=${zone:-UTC} /bin/date -d "$1" +%s > /t/now; $U collect; }
inside() { at "$1"; [[ -z "$(paused phone)" ]] && echo in || paused phone; }
wg 0 0; echo 0 > /t/now; fresh; zone=UTC; echo UTC > $D/tz; at "2026-03-02 12:00"          # a Monday
$U hours phone "1-5 16:00-21:30; 6-7 9:00-24:00" >/dev/null; ok "kept in one form" "$($U report | grep HOURS)" "HOURS	phone	1-5 16:00-21:30;6-7 09:00-24:00"
ok "outside them" "$(paused phone)" hours; ok "blocked" "$(iptables -S VPNSYNC-BLOCK | grep -c 10.7.0.2)" 2; ok "logged" "$(grep -c 'phone paused: hours' /t/log)" 1
ok "to the minute" "$(inside '2026-03-02 15:59'),$(inside '2026-03-02 16:00'),$(inside '2026-03-02 21:29'),$(inside '2026-03-02 21:30')" "hours,in,in,hours"
ok "the weekend, up to 24:00" "$(inside '2026-03-07 08:59'),$(inside '2026-03-07 23:59'),$(inside '2026-03-08 00:00'),$(inside '2026-03-08 23:59'),$(inside '2026-03-09 00:00')" "hours,in,hours,in,hours"
$U hours phone "5 22:00-02:00;7 23:00-00:30" >/dev/null
ok "past midnight" "$(inside '2026-03-06 01:00'),$(inside '2026-03-06 21:59'),$(inside '2026-03-06 23:00'),$(inside '2026-03-07 01:59'),$(inside '2026-03-07 02:00'),$(inside '2026-03-07 22:30')" "hours,hours,in,in,hours,hours"
ok "Sunday into Monday" "$(inside '2026-03-08 23:30'),$(inside '2026-03-09 00:29'),$(inside '2026-03-09 00:30'),$(inside '2026-03-08 00:10')" "in,in,hours,hours"
$U hours phone "3 08:00-08:00" >/dev/null; ok "the same start and end is a day" "$(inside '2026-03-04 07:59'),$(inside '2026-03-04 08:00'),$(inside '2026-03-05 07:59'),$(inside '2026-03-05 08:00')" "hours,in,in,hours"
$U hours phone "6-1 00:00-24:00" >/dev/null; ok "over the week's end" "$(cut -f2 $D/hours.tsv),$(inside '2026-03-06 12:00'),$(inside '2026-03-09 12:00')" "6-7 00:00-24:00;1 00:00-24:00,hours,in"
for bad in "" "1" "8 10:00-11:00" "0 10:00-11:00" "1 24:00-25:00" "1 10:00-24:01" "1 10:60-11:00" "1 10:00" "1-5 10:00-11:00,6 1:00-2:00" "x" ";" "1 1:00-2:00;1 1:00-2:00;1 1:00-2:00;1 1:00-2:00;1 1:00-2:00;1 1:00-2:00;1 1:00-2:00;1 1:00-2:00"; do ok "refuses hours '$bad'" "$(rc $U hours phone "$bad")" 64; done
# time zones and clock changes: New York goes from 02:00 to 03:00 on 8 March 2026 (a Sunday), and back on 1 November
zone=America/New_York; at "2026-03-08 01:30"; $U hours phone "7 01:00-03:30" --tz America/New_York >/dev/null; ok "in the owner's time zone" "$(cat $D/tz),$(paused phone)" "America/New_York,"
ok "over a skipped hour" "$(inside '2026-03-08 00:59'),$(inside '2026-03-08 01:59'),$(inside '2026-03-08 03:29'),$(inside '2026-03-08 03:30')" "hours,in,in,hours"
ok "over an hour that comes twice" "$(inside '2026-11-01 01:30 EDT'),$(inside '2026-11-01 01:30 EST'),$(inside '2026-11-01 03:30 EST')" "in,in,hours"
$U hours phone "7 02:30-04:00" >/dev/null; at "2026-03-07 20:00"; $U resume phone >/dev/null; ok "resumed until hours that begin in a skipped hour" "$(paused phone),$(( $(awk '$2=="hours" {print $3}' $D/allow.tsv) - $(TZ=$zone /bin/date -d '2026-03-08 03:00' +%s) ))" ",1800"
echo UTC > $D/tz; zone=UTC
# resume
$U hours phone "1-5 16:00-18:00" >/dev/null; at "2026-03-06 20:00"; ok "Friday evening" "$(paused phone)" hours
$U resume phone >/dev/null; ok "resumed until Monday's" "$(paused phone),$(/bin/date -u -d "@$(awk '$2=="hours" {print $3}' $D/allow.tsv)" +%F_%R)" ",2026-03-09_16:00"
ok "over the weekend" "$(inside '2026-03-07 12:00'),$(inside '2026-03-09 15:59'),$(inside '2026-03-09 16:30'),$(inside '2026-03-09 18:00')" "in,in,in,hours"
$U resume phone >/dev/null; ok "also when the server was off during them" "$(inside '2026-03-10 18:30')" hours
$U resume phone >/dev/null; $U hours phone "1-5 16:00-18:30" >/dev/null; ok "other hours end it" "$(paused phone)$(cat $D/allow.tsv)" hours
$U resume phone >/dev/null; $U hours phone always >/dev/null; ok "always" "$(paused phone)$(cat $D/hours.tsv $D/allow.tsv)" ""
# what comes first
$U hours phone "1-5 16:00-18:00" >/dev/null; ok "outside" "$(paused phone)" hours
$U limit phone --daily 1000 --action pause >/dev/null; wg 5000 0; $U collect; ok "a limit before hours" "$(paused phone)" daily
$U expire phone 2026-03-01 >/dev/null; ok "a last day before a limit" "$(paused phone)" expired; $U pause phone >/dev/null; ok "by hand before all" "$(paused phone),$(wc -l < $D/paused.tsv)" manual,1
$U resume phone >/dev/null 2>&1 || true; ok "(expired: not resumed)" "$(paused phone)" manual; $U expire phone never >/dev/null
ok "resumed by hand, the limit is next" "$($U resume phone | tail -n1)" "phone is paused now: daily limit reached"
ok "then the hours" "$($U resume phone | tail -n1),$(paused phone)" "phone is paused now: it's outside its hours,hours"
$U resume phone >/dev/null; ok "then nothing" "$(paused phone)" ""
$U hours phone always >/dev/null; at "2026-03-10 23:59"; wg 15000 0; at "2026-03-11 00:00"; ok "midnight: traffic since is the new day's" "$(paused phone)" daily
at "2026-03-12 00:01"; ok "over at the next one" "$(paused phone)" ""; ok "said once" "$(grep -c 'phone has internet again: a new day' /t/log)" 1
# ---- places at once: pausing and lifting. look TIME ROW...: a minute with that count of vpn-report's
look() { TZ=${zone:-UTC} /bin/date -d "$1" +%s > /t/now; sighted "${@:2}"; $U collect; }
three="DEV phone 3 192.0.2.0,198.51.100.0,203.0.113.0"          # (and how many of them on WireGuard, AmneziaWG and OpenVPN)
held() { awk -F'\t' -v n="$1" '$1""==n"" && $3 > 0 { print $3 "/" $4 "/" $5 }' $D/places-held.tsv; }
again() { : > /t/now; wg 0 0; status 0 0 $'END\n'; echo 0 > /t/now; fresh; echo UTC > $D/tz; rm -f $R; TZ=UTC /bin/date -d "${1:-2026-03-02 12:00}" +%s > /t/now; }
again; $U places phone 2 >/dev/null; look "2026-03-02 12:00" "$three 3"; ok "a limit that only tells: not paused" "$(paused phone)$(cat $D/places-held.tsv)" ""
ok "  but known to be over, since when" "$(cat $D/places-over.tsv)" "phone	3	2	alert	$(cat /t/now)"
a=$(cat $D/places-over.tsv); look "2026-03-02 12:01" "$three 3"; ok "  since then" "$(cat $D/places-over.tsv)" "$a"
look "2026-03-02 12:02" "DEV phone 2 192.0.2.0,198.51.100.0 2"; ok "  and no more" "$(cat $D/places-over.tsv)" ""
again; $U places phone 2 --action pause >/dev/null; look "2026-03-02 12:00" "$three 3"; ok "one that pauses" "$(paused phone),$($U report | grep PAUSED)" "places,PAUSED	phone	places	2026-03-02"
ok "blocked" "$(iptables -S VPNSYNC-BLOCK | grep -c 10.7.0.2)" 2; ok "logged for the report" "$(grep -c -- '-- phone paused: places (3 at once, 2 allowed)$' /t/log)" 1
ok "in the table" "$($U show phone | grep -c 'paused, in use from too many places')" 1
look "2026-03-02 12:01" "$three 3"; $U collect; ok "said once" "$(grep -c 'paused: places' /t/log),$(held phone)" 1,3/2/1
look "2026-03-02 12:59" "DEV phone 1 - 1"; ok "an hour at the earliest" "$(paused phone)" places
look "2026-03-02 13:00" "DEV phone 1 - 1"; ok "then it's back by itself" "$(paused phone),$(iptables -S VPNSYNC-BLOCK | grep -c 10.7.0.2),$(grep -c 'phone has internet again: ' /t/log)" ",0,1"
look "2026-03-02 14:00" "$three 3"; ok "the second pause of a day" "$(paused phone),$(held phone)" places,3/2/2
look "2026-03-02 15:30" "DEV phone 1 - 1"; ok "lasts" "$(paused phone)" places; look "2026-03-02 23:59" "DEV phone 1 - 1"; ok "until midnight" "$(paused phone)" places
look "2026-03-03 00:00" "DEV phone 1 - 1"; ok "and then it's back" "$(paused phone)$(cat $D/places-held.tsv)" ""
look "2026-03-03 09:00" "$three 3"; ok "a new day: the first again" "$(held phone)" 3/2/1; look "2026-03-03 10:00" "DEV phone 1 - 1"; ok "for an hour" "$(paused phone)" ""
look "2026-03-03 23:40" "$three 3"; look "2026-03-04 00:00" "DEV phone 1 - 1"; ok "a second one just before midnight is an hour too" "$(paused phone)" places; look "2026-03-04 00:40" "DEV phone 1 - 1"; ok "(over)" "$(paused phone)" ""
# WireGuard and OpenVPN stay connected while they're paused: while it's still in too many places there, it stays paused
again; $U places phone 2 --action pause >/dev/null; look "2026-03-02 12:00" "$three 3"; look "2026-03-02 13:00" "$three 3"; ok "still in use from 3 places after an hour: it stays" "$(paused phone)" places
look "2026-03-02 13:30" "DEV phone 2 192.0.2.0,198.51.100.0 2"; ok "within the limit again: back" "$(paused phone)" ""
again; $U places phone 2 --action pause >/dev/null; look "2026-03-02 12:00" "$three 0"; look "2026-03-02 13:00" "$three 0"; ok "Reality and the add-ons take it out: there only the time counts" "$(paused phone)" ""
# without a count, or with an old one, nothing is paused, and lifting goes by the time alone
again; $U places phone 2 --action pause >/dev/null; sighted "$three 3"; at "2026-03-02 12:03:01"; ok "a count from over 3 minutes ago pauses nothing" "$(paused phone)$(cat $D/places-over.tsv)" ""
rm $R; $U collect; ok "nor does a missing one" "$(paused phone)" ""; echo garbage > $R; $U collect; ok "nor one that isn't one" "$(paused phone)" ""
look "2026-03-02 12:10" "$three 3"; at "2026-03-02 13:09"; ok "paused, and no count since" "$(paused phone)" places; at "2026-03-02 13:10"; ok "lifted by the time alone, whatever the old count says" "$(paused phone)" ""
look "2026-03-05 12:00" "$three 3"; at "2026-03-01 12:00"; ok "a clock that was put back days doesn't pause it for days" "$(paused phone)" ""
# at once when the limit allows it
again; $U places phone 1 --action pause >/dev/null; look "2026-03-02 12:00" "$three 3"; $U places phone 2 --action pause >/dev/null; ok "a higher limit that's still too low" "$(paused phone)" places
$U places phone 3 --action pause >/dev/null; ok "raised to the count: back at once" "$(paused phone)" ""
$U places phone 2 --action pause >/dev/null; ok "and a lower one takes effect at once, the first of the day again" "$(paused phone),$(held phone)" places,3/2/1; $U places phone 1 >/dev/null; ok "another number that's too low, nothing said of the action: still paused" "$(paused phone)" places; $U places phone 2 --action alert >/dev/null; ok "only telling: back" "$(paused phone)" ""
$U places phone 2 --action pause >/dev/null; $U places phone none >/dev/null; ok "no limit: back" "$(paused phone)" ""
again; $U places phone 2 --action pause >/dev/null; look "2026-03-02 12:00" "$three 3"; look "2026-03-02 12:05" "DEV phone 4 a,b,c,d 4"; $U places phone 3 --action pause >/dev/null; ok "in use from more since: raised to what it was isn't enough" "$(paused phone),$(held phone)" places,4/3/1
# resumed by hand
# the count of the day's pauses starts again when the owner sets, changes or removes the limit, and only then
for change in "4 --action pause" "none" "2 --action alert" "2 --action pause"; do
	again; $U places phone 2 --action pause >/dev/null; look "2026-03-02 12:00" "$three 3"; look "2026-03-02 13:00" "DEV phone 1 - 1"
	$U places phone $change >/dev/null; $U places phone 2 --action pause >/dev/null; look "2026-03-02 13:05" "$three 3"; ok "changed to $change and back: the first again" "$(held phone)" 3/2/1
	look "2026-03-02 14:05" "DEV phone 1 - 1"; ok "  for an hour, not until midnight" "$(paused phone)" ""
done
look "2026-03-02 14:10" "$three 3"; ok "then, with nothing changed, the second" "$(held phone)" 3/2/2; look "2026-03-02 15:30" "DEV phone 1 - 1"; ok "  until midnight" "$(paused phone)" places
$U places phone 3 --action pause >/dev/null; ok "raised over a running second one: back" "$(paused phone)$(held phone)" ""
again; $U places phone 2 --action pause >/dev/null; look "2026-03-02 12:00" "$three 3"; look "2026-03-02 13:00" "DEV phone 1 - 1"; look "2026-03-02 13:05" "$three 3"; $U places phone 1 --action pause >/dev/null; look "2026-03-02 13:10" "$three 3"
ok "a running pause goes on as it was, counted as the first" "$(paused phone),$(held phone)" places,3/1/1
again; $U places tv 2 --action pause >/dev/null; $U places phone 2 --action pause >/dev/null; look "2026-03-02 12:00" "$three 3" "DEV tv 3 a,b,c 3"; look "2026-03-02 13:00" "DEV phone 1 - 1" "DEV tv 1 - 1"; $U places phone 3 --action pause >/dev/null; $U places phone 2 --action pause >/dev/null
look "2026-03-02 13:05" "$three 3" "DEV tv 3 a,b,c 3"; ok "only for the one that was changed" "$(held phone),$(held tv)" 3/2/1,3/2/2
again; $U person phone Ann >/dev/null; $U person-places Ann 2 --action pause >/dev/null; look "2026-03-02 12:00" "PERSON Ann 3 3"; look "2026-03-02 13:00" "PERSON Ann 1 1"; $U person-places Ann 3 --action pause >/dev/null; $U person-places Ann 2 --action pause >/dev/null
look "2026-03-02 13:05" "PERSON Ann 3 3"; ok "a person's too" "$(held @Ann)" 3/2/1; look "2026-03-02 14:05" "PERSON Ann 1 1"; look "2026-03-02 14:10" "PERSON Ann 3 3"; ok "  and the next is the second" "$(held @Ann)" 3/2/2
again; $U places phone 2 --action pause >/dev/null; look "2026-03-02 12:00" "$three 3"; ok "resumed by hand" "$($U resume phone),$(paused phone)" "resumed phone,"
ok "allowed until midnight" "$(cat $D/allow.tsv)" "phone	places	$(TZ=UTC /bin/date -d '2026-03-03 00:00' +%s)"; ok "said" "$(grep -c 'phone resumed by hand; not paused for its places again today' /t/log)" 1
look "2026-03-02 23:59" "$three 3"; ok "left alone for the day" "$(paused phone),$(cut -f1,4 $D/places-over.tsv)" ",phone	pause"
look "2026-03-03 00:00" "$three 3"; ok "not after it" "$(paused phone),$(cat $D/allow.tsv),$(held phone)" "places,,3/2/1"
# with the other reasons
again; $U places phone 2 --action pause >/dev/null; $U hours phone "1-5 16:00-18:00" >/dev/null; look "2026-03-02 16:30" "$three 3"; $U collect; ok "too many places, inside its hours" "$(paused phone)" places
look "2026-03-02 17:40" "$three 0"; ok "back" "$(paused phone)" ""; look "2026-03-02 17:59" "$three 3"; look "2026-03-02 18:01" "$three 3"; ok "outside its hours it's paused for those, not for places" "$(paused phone),$($U report | grep '^PAUSED' | cut -f3)" hours,hours
look "2026-03-02 18:30" "$three 3"; ok "  still, though its pause for places goes on" "$(paused phone),$(held phone)" hours,3/2/2; ok "  resumed: the pause for places is next" "$($U resume phone | tail -n1),$(paused phone)" "phone is paused now: in use from too many places,places"; $U resume phone >/dev/null; ok "  then nothing" "$(paused phone)" ""
again; $U places phone 2 --action pause >/dev/null; $U hours phone "1-5 16:00-18:00" >/dev/null; look "2026-03-02 15:00" "$three 3"; look "2026-03-02 15:59" "$three 3"; ok "none begins outside its hours" "$(paused phone),$(held phone)" hours,
look "2026-03-02 16:00" "$three 3"; look "2026-03-02 16:01" "$three 3"; ok "one does when they begin and it's still in use from too many" "$(paused phone),$(held phone)" places,3/2/1
look "2026-03-02 17:30" "DEV phone 1 - 1"; ok "back" "$(paused phone)" ""; look "2026-03-02 17:59" "$three 3"; look "2026-03-02 18:01" "$three 3"
$U limit phone --daily 1000 --action pause >/dev/null; wg 5000 0; look "2026-03-02 18:02" "$three 3"; ok "a data limit before places" "$(paused phone)" daily; ok "resumed from that one: the next is said" "$($U resume phone | tail -n1)" "phone is paused now: it's outside its hours"
ok "then its places" "$($U resume phone | tail -n1)" "phone is paused now: in use from too many places"
again; $U places phone 2 --action pause >/dev/null; $U pause phone >/dev/null; look "2026-03-02 12:00" "$three 3"; ok "one that's paused already isn't paused twice" "$(paused phone),$(held phone),$(cut -f1 $D/places-over.tsv)" "manual,,phone"
# a person's devices
again; $U person phone Ann >/dev/null; $U person tv Ann >/dev/null; $U person-places Ann 2 --action pause >/dev/null; : > /t/log
look "2026-03-02 12:00" "DEV phone 2 a,b 2" "DEV tv 1 - 1" "PERSON Ann 3 3"; ok "a person with too many in use: all are paused" "$(who phone),$(who tv),$(held @Ann)" "places/Ann,places/Ann,3/2/1"
ok "in the table" "$($U show phone | grep -c 'paused, too many devices in use at once (with Ann)')" 1
ok "logged" "$(grep -cE -- '-- (phone|tv) paused: places \(3 at once by the devices of Ann, 2 allowed\)$' /t/log),$(cut -f1-4 $D/places-over.tsv)" "2,@Ann	3	2	pause"
look "2026-03-02 13:00" "PERSON Ann 0 3"; ok "stays while 3 are still on" "$(who phone)" places/Ann; look "2026-03-02 13:05" "PERSON Ann 2 2"; ok "one turned off: back" "$(who phone)$(who tv)" ""
look "2026-03-02 14:00" "PERSON Ann 3 3"; $U resume tv >/dev/null; ok "one of them resumed" "$(who phone),$(who tv)" "places/Ann,"; look "2026-03-02 14:01" "PERSON Ann 3 3"; ok "  it's left alone" "$(who phone),$(who tv)" "places/Ann,"
$U limit phone --daily 1 --action pause >/dev/null; wg 500 0; $U collect; ok "said when the next reason is that one" "$($U resume phone | tail -n1)" "phone is paused now: too many devices of Ann are in use at once"; $U limit phone --clear >/dev/null
$U person-resume Ann >/dev/null; look "2026-03-02 14:02" "PERSON Ann 3 3"; ok "the person resumed" "$(who phone)$(who tv),$(grep -c '^@Ann	places	' $D/allow.tsv)" ",1"
look "2026-03-03 00:00" "PERSON Ann 3 3"; ok "until midnight" "$(who phone),$(who tv)" places/Ann,places/Ann; $U person tv none >/dev/null; ok "a device that leaves is back" "$(who phone),$(who tv)" "places/Ann,"
$U person-places Ann 3 --action pause >/dev/null; ok "a higher limit" "$(who phone)" ""
look "2026-03-03 01:00" "DEV phone 2 a,b 2" "PERSON Ann 4 4"; $U places phone 1 --action pause >/dev/null; ok "its own limit is the reason before the person's" "$(who phone)" places/; $U resume phone >/dev/null; ok "resumed: from both" "$(who phone)" ""
$U person-places Ann 1 --action pause >/dev/null; $U forget phone >/dev/null; $U collect; ok "forget drops all of it, and of a person without devices" "$(cat $D/{places,pplaces,places-held,places-over,paused,allow}.tsv)" ""
again; $U person phone "$odd" >/dev/null; $U person-places "$odd" 1 --action pause >/dev/null; TZ=UTC /bin/date -d "2026-03-02 12:00" +%s > /t/now; printf 'AT\t%s\nPERSON\t%s\t2\t2\n' "$(cat /t/now)" "$odd" > $R; $U collect; ok "any characters in the person's name" "$($U report | grep '^PAUSED' | cut -f5)" "$odd"
again; for n in 7 007; do $U places $n 2 --action pause >/dev/null; done; look "2026-03-02 12:00" "DEV 007 3 a,b,c 3"; ok "7 isn't 007" "$(paused 7),$(paused 007)" ",places"
# one that another rule pauses anyway keeps that rule's reason while its person has too many in use
for why in "pause phone" "pause phone --until-next-month" "expire phone 2026-03-01" "hours phone 1-5\ 16:00-18:00" "limit phone --daily 100 --action pause" "limit phone --monthly 100 --action pause"; do
	again; $U person phone Ann >/dev/null; $U person tv Ann >/dev/null; $U person-places Ann 2 --action pause >/dev/null; eval "$U $why" >/dev/null; wg 500 0; $U collect; was=$(who phone)
	look "2026-03-02 12:10" "PERSON Ann 3 3"; look "2026-03-02 12:11" "PERSON Ann 3 3"; ok "Ann has too many in use, and '$why'" "$(who phone),$(who tv),$([[ -n "$was" ]] && echo set)" "$was,places/Ann,set"
	again; $U person phone Ann >/dev/null; $U person tv Ann >/dev/null; $U person-places Ann 2 --action pause >/dev/null; look "2026-03-02 12:10" "PERSON Ann 3 3"; a=$(who phone); eval "$U $why" >/dev/null; wg 500 0; look "2026-03-02 12:11" "PERSON Ann 3 3"
	ok "  set while she's paused" "$a,$(who phone)" "places/Ann,$was"
done
# the same with vpn-report's own count (four devices on WireGuard): one outside its hours that stays connected can't keep the others paused
cp $WG_CONF /t/wg0.was; : > $WG_CONF; k=1; for n in set a b c; do k=$((k + 1)); printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = K%s\nAllowedIPs = 10.7.0.%s/32\n# END_PEER %s\n' $n $n $k $n >> $WG_CONF; done
printf '#!/bin/sh\nexit 0\n' > /t/none; chmod +x /t/none; rx=1000
minutes() { # minutes FROM COUNT NAME...: as the timer does it, with these connected
	local t i n; t=$(TZ=UTC /bin/date -d "$1" +%s); i=$2; shift 2
	while (( i-- > 0 )); do
		rx=$((rx + 100)); echo "$t" > /t/now; printf 'PRIV\tPUB\t51820\toff\n' > /t/wgdump
		for n in "$@"; do printf 'K%s\tPSK\t203.0.113.7:%s\t10.7.0.9/32\t%s\t%s\t1\t25\n' $n 4000 $t $rx >> /t/wgdump; done
		$U collect; VPN_REPORT_NOW=$t WG=/t/bin/wg JOURNALCTL=/t/none SYSTEMCTL=/t/none VPN_REPORT_USAGE_LAST=/none XRAY_CONF=/none ADDON_DIR=/none python3 /repo/server/bin/vpn-report collect; t=$((t + 60))
	done
}
again; rm -rf "${R%/*}"; for n in set a b c; do $U person $n Ann >/dev/null; done; $U person-places Ann 2 --action pause >/dev/null; $U hours set "1-5 16:00-18:00" >/dev/null
minutes "2026-03-02 12:00" 14 set a b c; ok "three in use, and one outside its hours" "$(who a),$(who b),$(who c),$(who set),$(held @Ann)" "places/Ann,places/Ann,places/Ann,hours/,3/2/1"
minutes "2026-03-02 13:00" 15 set a b; ok "one turned off: the others are back, whatever the one outside its hours does" "$(who a)$(who b)$(who c),$(who set)" ",hours/"
minutes "2026-03-02 15:46" 14 set a b c; ok "too many again, before its hours" "$(who a),$(who set)" places/Ann,hours/; minutes "2026-03-02 16:00" 2 set a b c; ok "its hours begin while she still has too many: now it's paused with them" "$(who a),$(who set)" places/Ann,places/Ann
cp /t/wg0.was $WG_CONF; rm -rf "${R%/*}"; mkdir -p "${R%/*}"
# a full disk: nothing is paused; and with room again it is
again; $U places phone 2 --action pause >/dev/null; TZ=UTC /bin/date -d "2026-03-02 12:00" +%s > /t/now; sighted "$three 3"; cp $D/places.tsv /t/places.was; full $U collect; full $U places phone 5
ok "a full disk pauses nothing and keeps the settings" "$(paused phone)$(cat $D/places-held.tsv),$(same $D/places.tsv /t/places.was)" ",same"; $U collect; ok "with room again it does" "$(paused phone)" places
full $U collect; ok "and one that's paused stays so" "$(paused phone),$(held phone)" places,3/2/1
# until the next month (the apps' guard against going over): it has internet again by itself on the 1st
$U limit phone --clear >/dev/null; at "2026-03-20 12:00"; : > /t/log
$U pause phone --until-next-month >/dev/null; ok "paused until the next month" "$(paused phone),$($U report | grep PAUSED)" "overage,PAUSED	phone	overage	2026-03-20"
ok "blocked" "$(iptables -S VPNSYNC-BLOCK | grep -c 10.7.0.2)" 2; ok "shown" "$($U show phone | grep -c 'paused until the next month')" 1
at "2026-03-31 23:59"; ok "all of that month" "$(paused phone)" overage
at "2026-04-01 00:00"; ok "not in the next" "$(paused phone),$(iptables -S VPNSYNC-BLOCK | grep -c 10.7.0.2)" ",0"
ok "said once" "$(grep -c 'phone has internet again: a new month started' /t/log)" 1; $U collect; ok "(once)" "$(grep -c 'has internet again' /t/log)" 1
$U pause phone --until-next-month >/dev/null; $U resume phone >/dev/null; ok "a resume lifts it too" "$(paused phone)" ""
$U pause phone >/dev/null; ok "a pause by hand stays one" "$($U pause phone --until-next-month),$(paused phone)" "phone stays paused by hand,manual"; $U resume phone >/dev/null
ok "no other option" "$(rc $U pause phone --until-tomorrow),$(rc $U pause phone --until-next-month x),$(paused phone)" "64,64,"
zone=America/New_York; echo $zone > $D/tz; at "2026-04-30 20:00"; $U pause phone --until-next-month >/dev/null
at "2026-04-30 23:59"; ok "the 1st in the owner's time zone (UTC's is earlier)" "$(paused phone)" overage
at "2026-05-01 00:01"; ok "and then over" "$(paused phone)" ""
# east of UTC the owner's month begins first, while the provider still counts the old one
zone=Asia/Tokyo; echo $zone > $D/tz; at "2026-05-20 12:00"; $U pause phone --until-next-month >/dev/null
at "2026-06-01 08:59"; ok "until the provider's month begins too (UTC)" "$(paused phone)" overage
at "2026-06-01 09:00"; ok "and then over, in the east" "$(paused phone)" ""
at "2026-07-01 03:00"; $U pause phone --until-next-month >/dev/null; ok "paused on the 1st, with the old month still on at the provider" "$(paused phone)" overage
at "2026-07-01 09:00"; ok "isn't paused for all of the new one" "$(paused phone)" ""
zone=America/New_York; echo $zone > $D/tz
echo UTC > $D/tz; zone=UTC
# ---- the overage guard, on a made-up interface
export VPNSYNC_GUARD_IFACE=wan0 VPNSYNC_NET_DIR=/t/net VPNSYNC_BOOT_ID=/t/boot; mkdir -p /t/net/wan0/statistics; echo b1 > /t/boot
wire() { echo "$1" > /t/net/wan0/statistics/rx_bytes; echo "$2" > /t/net/wan0/statistics/tx_bytes; }
guard() { $U guard status | cut -f"${1:-2-}" | tr '\t' ' '; }
both() { echo "$(paused phone),$(paused tv)"; }
wg 0 0; status 0 0 $'END\n'; echo 0 > /t/now; at "2026-03-20 12:00"; fresh; echo UTC > $D/tz; : > /t/log
ok "off" "$(guard),$(rc $U guard used 5 2026-03)" "off,66"
wire 500 500; $U guard on --allowance 1000 --counts both --used 100 >/dev/null; ok "on, from the provider's number" "$(guard)" "on 1000 both 100 2026-03 $(cat /t/now) 0 -"
wire 600 700; $U collect; ok "counts in and out" "$(guard 5),$(both)" "400,,"
wire 800 1049; $U collect; ok "not yet at 94%" "$(guard 5),$(both)" "949,,"
$U hours phone "1 00:00-00:01" >/dev/null; $U collect; ok "(phone is outside its hours)" "$(paused phone)" hours
wire 800 1050; $U collect; ok "at 95% all are paused, also one that's outside its hours" "$(guard 5),$(both),$(guard 8)" "950,overage,overage,5"          # (with 7, 007 and 1e1)
ok "said once" "$(grep -c 'the overage guard paused 5 devices' /t/log)" 1
$U hours phone always >/dev/null; $U resume phone >/dev/null; wire 900 1500; $U collect; ok "one that's resumed by hand stays so" "$(both),$(guard 8)" ",overage,4"
echo b2 > /t/boot; wire 10 20; $U collect; ok "the server restarted: its counters begin again" "$(guard 5)" 1530
at "2026-04-01 00:00"; ok "a new month: from nothing, and all have internet" "$(guard 5-6),$(both),$(guard 8)" "0 2026-04,,,0"
wire 30 40; at "2026-04-01 00:30"; $U guard used 1530 2026-04 >/dev/null; ok "the old month's number, just after midnight, isn't taken" "$(guard 5),$(both)" "40,,"
$U guard used 990 2026-03 >/dev/null; ok "nor another month's" "$(guard 5)" 40
at "2026-04-02 12:00"; $U guard on --allowance 1000 --counts out --keep tv >/dev/null; wire 5030 50; $U collect; ok "only what's sent, and one that's kept" "$(guard 4-5),$(guard 9)" "out 50,tv"
$U pause phone >/dev/null; $U guard used 950 2026-04 >/dev/null; ok "the provider's number counts at once, with the last hour's 10; by hand stays, kept isn't paused" "$(both),$(guard 5)" "manual,,960"
$U guard on --allowance 1000 --counts out >/dev/null; ok "no longer kept" "$(both)" "manual,overage"
$U resume phone >/dev/null; $U collect; ok "resumed from a pause by hand, with the guard at its limit: it stays so too" "$(both)" ",overage"
at "2026-04-02 13:30"; $U guard used 960 2026-04 >/dev/null; ok "what was counted longer ago, the provider has" "$(guard 5)" 960
rm -r /t/net/wan0; $U collect; ok "no such interface: what was counted stays" "$(guard 5),$?" 960,0
mkdir -p /t/net/wan0/statistics; wire 5030 70; $U collect; ok "and it goes on from there" "$(guard 5)" 980
$U guard off >/dev/null; ok "off again: nothing of it is left" "$(guard),$(ls $D | grep -c guard)" "off,0"
# paused until the next month before the guard was there (by an app, or by hand): a resume holds
$U resume tv >/dev/null; $U guard off >/dev/null; for n in phone tv; do $U pause $n --until-next-month >/dev/null; done
$U guard on --allowance 1000 --counts both --used 990 >/dev/null; $U resume tv >/dev/null; $U collect; $U collect; ok "paused before the guard came, and resumed: it stays so" "$(both)" "overage,"
$U guard off >/dev/null; $U resume phone >/dev/null; for n in phone tv; do $U pause $n --until-next-month >/dev/null; done; $U resume phone >/dev/null
$U guard on --allowance 1000 --counts both --used 990 >/dev/null; ok "resumed before the guard came: it isn't paused" "$(both)" ",overage"; $U guard off >/dev/null; $U resume tv >/dev/null
# west of UTC the provider's month begins while the owner's still has hours to go
echo America/New_York > $D/tz; zone=America/New_York; at "2026-04-30 23:30"; $U guard on --allowance 1000 --counts both --used 990 >/dev/null; ok "in May's first hours at the provider" "$(both)" "overage,overage"
at "2026-05-01 00:01"; ok "the owner's midnight doesn't end it" "$(both)" "overage,overage"; $U guard off >/dev/null; for n in phone tv; do $U resume $n >/dev/null; done
echo UTC > $D/tz; zone=UTC; at "2026-04-02 14:00"
ok "what it can't use" "$(rc $U guard on --allowance 0 --counts out),$(rc $U guard on --allowance 5GB),$(rc $U guard on --allowance 5GB --counts in),$(rc $U guard on --allowance 5GB --counts out --keep 'a b'),$(rc $U guard used x 2026-04),$(rc $U guard)" "64,64,64,64,64,64"
unset VPNSYNC_GUARD_IFACE VPNSYNC_NET_DIR VPNSYNC_BOOT_ID
rm /t/now

# an older version's files, and one without any of this
wg 0 0; fresh; for f in people plimits pexpiry labels caps hours places pplaces; do rm "${D:?}/$f.tsv"; done; printf 'tv\n' > $D/held.tsv; printf 'phone\tmanual\t2026-01-01\n' > $D/paused.tsv; $U collect
ok "an older version's pause stays" "$(cat $D/paused.tsv),$($U report | grep PAUSED)" "phone	manual	2026-01-01,PAUSED	phone	manual	2026-01-01"; ok "no other lines" "$($U report | grep -cE '^(PERSON|PLIMIT|PEXPIRY|LABEL|CAP|HOURS)')" 0
ok "only root reads what's kept" "$(find $D -name '*.tsv' ! -name 'day-*' ! -name last.tsv ! -perm 600 | wc -l)" 0

# the timer and commands by hand at the same time
fresh; $U limit phone --daily 1GB --action pause >/dev/null; bad=0
for i in $(seq 1 25); do $U collect & a=$!; $U pause phone >/dev/null & b=$!; $U collect & c=$!; wait $a || bad=1; wait $b || bad=1; wait $c || bad=1
	[[ "$(paused phone)" == manual ]] || bad=1; $U resume phone >/dev/null || bad=1; [[ -z "$(paused phone)" ]] || bad=1; done
ok "collect and pause at the same time" "$bad" 0
fresh; $U places phone 2 --action pause >/dev/null; sighted "$three 3"; for i in $(seq 1 8); do $U collect & done; wait
ok "too many places, seen by several at once: one pause" "$(paused phone),$(held phone),$(grep -c 'paused: places' /t/log)" "places,3/2/1,1"
ok "no temporary files left" "$(find $D -name '.tmp.*' -o -name '*.new' | wc -l)" 0

# guest passes: guest-cleanup removes only the devices marked as one, once their last day is long enough ago,
# and doesn't wait for a lock it holds itself (vpn-remove-client calls vpn-usage forget)
cp $WG_CONF /t/wg0.before; i=10
for n in guest-old visitor visitor2 visitor3; do printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = K%s\nAllowedIPs = 10.7.0.%s/32\n# END_PEER %s\n' $n $n $i $n >> $WG_CONF; i=$((i + 1)); done
mkdir -p /usr/local/sbin; printf '#!/bin/sh\necho "$1" >> /t/removed\nexec %s forget "$1"\n' "$U" > /usr/local/sbin/vpn-remove-client; chmod +x /usr/local/sbin/vpn-remove-client
fresh; : > /t/removed; $U expire guest-old "$(day '10 days ago')" >/dev/null; $U expire visitor "$(day '10 days ago')" >/dev/null; $U expire visitor2 "$(day '2 days ago')" >/dev/null
for n in visitor visitor2 visitor3; do $U guest $n >/dev/null; done; $U guest visitor >/dev/null
ok "the guest passes, since when" "$(cat $D/guests.tsv | paste -sd,),$(stat -c %a $D/guests.tsv)" "visitor	$(day today),visitor2	$(day today),visitor3	$(day today),600"
ok "only a device" "$(rc $U guest nobody),$(rc $U guest visitor --what),$(rc $U guest)" "66,64,64"
$U collect; ok "off: none goes" "$(cat /t/removed)" ""
$U guest-cleanup 3 >/dev/null; s=$SECONDS; $U collect
ok "the old one marked as a guest pass goes; one named like one, a recent one and one without a last day stay" "$(cat /t/removed)" visitor
ok "without waiting for its own lock" "$(( SECONDS - s < 30 ))" 1
ok "forget takes it off the list" "$(cut -f1 $D/guests.tsv | paste -sd,)" "visitor2,visitor3"
ok "said so" "$(grep -c 'auto-removed expired guest pass visitor ' /t/log)" 1
$U guest visitor2 --clear >/dev/null; $U guest gone --clear >/dev/null; ok "--clear" "$(cut -f1 $D/guests.tsv | paste -sd,)" visitor3
$U expire visitor3 "$(day '10 days ago')" >/dev/null; $U collect; ok "a last day later on counts" "$(paste -sd, /t/removed),$(cat $D/guests.tsv)" "visitor,visitor3,"
cp /t/wg0.before $WG_CONF; rm /usr/local/sbin/vpn-remove-client
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
