#!/usr/bin/env bash
# Tests for vpn-usage's speed caps, with real WireGuard, OpenVPN and tc, in a throwaway container; and for
# what vpn-backup carries of vpn-usage's:
#   tests/server/test_usage.sh [IMAGE]           (needs docker; IMAGE: debian:12, or another Debian or Ubuntu)
# The devices are in network namespaces of their own (so the container is privileged) and measure how fast
# they get and send data with iperf3.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/../.."
	exec docker run --rm --privileged --name "vpnsync-feat-usage-tc-$$" -v "$PWD:/repo:ro" "${1:-debian:12}" bash -c \
		'(apt-get update && apt-get install -y --no-install-recommends python3 iproute2 openssl procps iptables iputils-ping wireguard-tools openvpn iperf3 tzdata) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/server/test_usage.sh --inside'
fi
set +e
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
# near NAME KBIT LOW HIGH: a measured speed within bounds
near() { if (( $2 >= $3 && $2 <= $4 )); then echo "ok   $1 ($2 kbit/s)"; else echo "FAIL $1: $2 kbit/s isn't within $3-$4"; fails=$((fails + 1)); fi; }
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /run/openvpn-server /etc/openvpn/server/easy-rsa/pki /t
cp /repo/server/lib/* /usr/local/lib/vpn-sync/; cp /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
for c in logger journalctl systemctl; do printf '#!/bin/sh\n' > /usr/local/bin/$c; chmod +x /usr/local/bin/$c; done
O=/etc/openvpn/server D=/var/lib/vpn-sync/usage
ip -br link | grep -q '^wg0' && { echo "there's a wg0 here already"; exit 1; }

# ---- two WireGuard devices and an OpenVPN one, each in a network namespace on its own cable
umask 077
wg genkey | tee /t/srv | wg pubkey > /t/srv.pub
k=1
for n in phone laptop tv; do
	k=$((k + 1))
	ip netns add $n; ip link add v$k type veth peer name eth0 netns $n
	ip addr add 192.0.2.$((k * 4 + 1))/30 dev v$k; ip link set v$k up
	ip -n $n addr add 192.0.2.$((k * 4 + 2))/30 dev eth0; ip -n $n link set eth0 up; ip -n $n link set lo up
done
cat > /etc/wireguard/wg0.conf <<X
[Interface]
Address = 10.7.0.1/24, fddd:2c4:2c4:2c4::1/64
ListenPort = 51820
X
wg0() {
	ip link add wg0 type wireguard; wg set wg0 listen-port 51820 private-key /t/srv
	wg set wg0 peer "$(cat /t/phone.pub)" allowed-ips 10.7.0.2/32,fddd:2c4:2c4:2c4::2/128
	wg set wg0 peer "$(cat /t/laptop.pub)" allowed-ips 10.7.0.3/32,fddd:2c4:2c4:2c4::3/128
	ip addr add 10.7.0.1/24 dev wg0; ip -6 addr add fddd:2c4:2c4:2c4::1/64 dev wg0 nodad; ip link set wg0 mtu 1420 up
}
k=1
for n in phone laptop; do
	k=$((k + 1))
	wg genkey | tee /t/$n | wg pubkey > /t/$n.pub
	printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = %s\nAllowedIPs = 10.7.0.%s/32, fddd:2c4:2c4:2c4::%s/128\n# END_PEER %s\n' $n "$(cat /t/$n.pub)" $k $k $n >> /etc/wireguard/wg0.conf
	ip -n $n link add wg0 type wireguard
	ip netns exec $n wg set wg0 private-key /t/$n peer "$(cat /t/srv.pub)" endpoint 192.0.2.$((k * 4 + 1)):51820 allowed-ips 0.0.0.0/0,::/0 persistent-keepalive 5
	ip -n $n addr add 10.7.0.$k/24 dev wg0; ip -n $n -6 addr add fddd:2c4:2c4:2c4::$k/64 dev wg0 nodad; ip -n $n link set wg0 mtu 1420 up
done
wg0
# OpenVPN, as its installer sets it up
cd /t || exit 1
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 5 -keyout ca.key -out ca.crt -subj /CN=ca 2>/dev/null
cert() { openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$1.key" -out "$1.csr" -subj "/CN=$1" 2>/dev/null; openssl x509 -req -in "$1.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 5 -out "$1.crt" 2>/dev/null; }
cert server; cert tv; cert other
printf 'V\t33\t\t01\tunknown\t/CN=server\nV\t33\t\t02\tunknown\t/CN=tv\nV\t33\t\t03\tunknown\t/CN=other\n' > $O/easy-rsa/pki/index.txt
mkdir -p /dev/net; [[ -e /dev/net/tun ]] || mknod /dev/net/tun c 10 200
cat > $O/server.conf <<X
port 1194
proto udp
dev tun
ca /t/ca.crt
cert /t/server.crt
key /t/server.key
dh none
topology subnet
server 10.8.0.0 255.255.255.0
ifconfig-pool-persist ipp.txt 1
keepalive 2 20
X
ovpn_up() { ( cd $O && openvpn --config server.conf --status /run/openvpn-server/status-server.log 1 --status-version 2 --daemon --writepid /t/ovpn.pid --log-append /t/ovpn.log ); }
ovpn_client() { ip netns exec tv openvpn --client --dev tun --proto udp --remote 192.0.2.17 1194 --ca ca.crt --cert "$1.crt" --key "$1.key" --nobind --connect-retry 1 --daemon --writepid /t/client.pid --log-append /t/client.log; }
connected() { for _ in $(seq 60); do grep -q "^CLIENT_LIST,$1," /run/openvpn-server/status-server.log 2>/dev/null && ip netns exec tv ping -c1 -W1 10.8.0.1 >/dev/null 2>&1 && return 0; sleep 0.5; done; echo "FAIL $1 didn't connect"; tail -n 3 /t/ovpn.log /t/client.log; fails=$((fails + 1)); }
ovpn_up; ovpn_client tv; connected tv
iperf3 -s -D >/dev/null 2>&1; iperf3 -s -p 5202 -D >/dev/null 2>&1; sleep 1
# speed NAMESPACE down|up ADDRESS: kbit/s, over 4 seconds after one that doesn't count (a burst is let through). iperf3's server
# takes one at a time and turns the next away while it's still at the end of a slow one: that is asked again, not a speed of 0
speed() {
	local o=() out i; [[ $2 != down ]] || o=(-R)
	for i in 1 2 3 4 5 6; do
		out=$(timeout 60 ip netns exec "$1" iperf3 -c "$3" -p "${4:-5201}" -t "${5:-4}" -O 2 -J "${o[@]}" 2>/dev/null) || true
		[[ "$out" == *"server is busy"* ]] || break
		sleep 3
	done
	python3 -c 'import json, sys
try: print(int(json.load(sys.stdin)["end"]["sum_received"]["bits_per_second"] / 1000))
except Exception: print(0)' <<< "$out"
}
qdiscs() { tc qdisc show | grep -E ' (5653:|ingress|clsact)' | grep -vE 'parent 5653' | awk '{print $2, $5}' | sort | paste -sd,; }
U=/usr/local/sbin/vpn-usage
tun=$(ip -o -4 addr show | awk '$4 ~ /^10\.8\.0\.1\// {print $2}')
before=$(tc qdisc show | sed 's/refcnt.*//' | sort)
$U collect; ok "no caps: nothing on any interface" "$(qdiscs)" ""
free=$(speed phone down 10.7.0.1); near "uncapped, WireGuard" "$free" 100000 99999999

# ---- WireGuard
$U cap phone --down 8 --up 4 >/t/o; ok "sets a cap" "$?,$(cat /t/o)" "0,speed cap for phone: 8 Mbit/s down, 4 Mbit/s up (WireGuard and OpenVPN)"
ok "reported" "$($U report | grep CAP)" "CAP	phone	8000	4000"
near "down, IPv4" "$(speed phone down 10.7.0.1)" 6000 8500
near "up, IPv4" "$(speed phone up 10.7.0.1)" 3000 4600
near "down, IPv6" "$(speed phone down fddd:2c4:2c4:2c4::1)" 6000 8500
near "up, IPv6" "$(speed phone up fddd:2c4:2c4:2c4::1)" 2500 4600
speed phone down fddd:2c4:2c4:2c4::1 5202 > /t/a & b=$(speed phone down 10.7.0.1); wait; near "IPv4 and IPv6 down share it" "$((b + $(cat /t/a)))" 6000 9500
speed phone up fddd:2c4:2c4:2c4::1 5202 > /t/a & b=$(speed phone up 10.7.0.1); wait; near "and up" "$((b + $(cat /t/a)))" 2500 5200
near "another device isn't slowed" "$(speed laptop down 10.7.0.1)" 100000 99999999
near "nor its upload" "$(speed laptop up 10.7.0.1)" 100000 99999999
speed laptop down 10.7.0.1 5202 >/t/a & b=$(speed phone down 10.7.0.1); wait; near "capped while the other one is busy" "$b" 5000 8500
ms() { ip netns exec phone ping -c 5 -i 0.3 -q 10.7.0.1 | awk -F/ '/^rtt|^round/ {print int($5)}'; }
( speed phone down 10.7.0.1 >/dev/null ) & sleep 2; d=$(ms); wait; near "no long queue behind it (ms, not kbit)" "${d:-9999}" 0 200
h=$(tc qdisc show dev wg0; tc class show dev wg0 | grep htb; tc filter show dev wg0 ingress | grep -v 'Sent\|rate' )
cp -p /run/vpn-sync-caps /t/caps1; $U collect; $U collect; ok "nothing changed: nothing is rebuilt" "$(cmp /run/vpn-sync-caps /t/caps1 && echo same),$([[ "$h" == "$(tc qdisc show dev wg0; tc class show dev wg0 | grep htb; tc filter show dev wg0 ingress | grep -v 'Sent\|rate')" ]] && echo same)" same,same
mkdir /t/bin; printf '#!/bin/sh\necho "$*" >> /t/tc\nexec /sbin/tc "$@"\n' > /t/bin/tc; chmod +x /t/bin/tc; PATH=/t/bin:$PATH $U collect; ok "at the price of one look" "$(cat /t/tc)" "qdisc show"
$U cap phone --up 0 >/dev/null; ok "an option left out keeps its value" "$($U report | grep CAP)" "CAP	phone	8000	0"; ok "no policer left" "$(qdiscs)" "htb wg0"
near "upload is free again" "$(speed phone up 10.7.0.1)" 100000 99999999
$U cap phone --down 1.5 --up 20 >/dev/null; near "another speed at once, down" "$(speed phone down 10.7.0.1)" 1000 1700; near "and up" "$(speed phone up 10.7.0.1)" 12000 22000
$U cap phone --down 0.1 --up 0.1 >/dev/null; near "the slowest" "$(speed phone down 10.7.0.1 5201 15)" 30 130; near "up" "$(speed phone up 10.7.0.1 5201 15)" 50 160
$U cap phone --down 60 --up 60 >/dev/null; near "a fast one" "$(speed phone down 10.7.0.1)" 48000 64000; near "up" "$(speed phone up 10.7.0.1)" 45000 66000
$U cap laptop --down 5 >/dev/null; near "a second device" "$(speed laptop down 10.7.0.1)" 3500 5400; near "the first one as before" "$(speed phone down 10.7.0.1)" 48000 64000
$U cap laptop --clear >/dev/null; near "cleared" "$(speed laptop down 10.7.0.1)" 100000 99999999
# through the server, not only to it
ip netns add net; ip link add vn type veth peer name eth0 netns net; ip addr add 198.51.100.1/24 dev vn; ip link set vn up; ip -n net addr add 198.51.100.2/24 dev eth0; ip -n net link set eth0 up; ip -n net route add default via 198.51.100.1
sysctl -qw net.ipv4.ip_forward=1; ip -n phone route add 198.51.100.0/24 dev wg0; ip netns exec net iperf3 -s -D >/dev/null 2>&1; sleep 1
$U cap phone --down 8 --up 8 >/dev/null; near "forwarded, down" "$(speed phone down 198.51.100.2)" 6000 8500; near "forwarded, up" "$(speed phone up 198.51.100.2)" 5000 9000
$U pause phone >/dev/null; ok "a pause still blocks" "$(speed phone down 198.51.100.2)" 0; $U resume phone >/dev/null
# the interface made again
ip link del wg0; $U collect; ok "no interface: nothing to do" "$?,$(qdiscs)" "0,"; wg0; $U collect; ok "back with the interface" "$(qdiscs)" "htb wg0,ingress wg0"; sleep 6
near "and it works" "$(speed phone down 10.7.0.1)" 6000 8500
ip link del wg0; wg0; $U collect; ok "also when that went unseen" "$(qdiscs)" "htb wg0,ingress wg0"
tc qdisc del dev wg0 root; $U collect; ok "taken away by someone: put back" "$(qdiscs)" "htb wg0,ingress wg0"
tc qdisc del dev wg0 ingress; $U collect; ok "the ingress too" "$(qdiscs)" "htb wg0,ingress wg0"
rm /run/vpn-sync-caps; $U collect; ok "its notes lost: made again, not taken for someone else's" "$?,$(qdiscs)" "0,htb wg0,ingress wg0"
rm /run/vpn-sync-caps; : > $D/caps.tsv; touch /run/vpn-sync-caps; $U collect; $U cap phone --down 8 --up 8 >/dev/null; $U cap phone --clear >/dev/null; sleep 1
ok "cleared: nothing of ours anywhere" "$(qdiscs),$(ls /run/vpn-sync-caps 2>/dev/null),$(tc actions list action police 2>/dev/null | grep -c 'police 0x')" ",,0"
ok "the interfaces as before" "$(tc qdisc show | sed 's/refcnt.*//' | grep -v ' vn ' | sort | diff - <(echo "$before") | head -3)" ""

# ---- someone else's
tc qdisc add dev wg0 root handle 1: htb default 1
$U cap phone --down 8 2>/t/e; ok "someone else's root qdisc: refused" "$?,$(grep -c "isn't VPN Sync's (htb 1:)" /t/e),$(cat $D/caps.tsv)" 70,1,
ok "and left as it is" "$(tc qdisc show dev wg0 | grep -c 'htb 1: root')$(qdiscs)" 1
$U cap phone --up 8 >/dev/null 2>/t/e; ok "what it isn't in the way of works" "$?,$(qdiscs)" "0,ingress wg0"
printf 'phone\t8000\t8000\n' > $D/caps.tsv; $U collect 2>/t/e; ok "the count says so" "$?,$(grep -c "isn't VPN Sync's" /t/e)" 70,1; $U collect 2>/t/e; ok "once an hour" "$?,$(cat /t/e)" 0,
tc qdisc del dev wg0 root; printf 'phone\t8000\t8001\n' > $D/caps.tsv; $U collect; ok "gone: the cap is on" "$?,$(qdiscs)" "0,htb wg0,ingress wg0"
$U cap phone --clear >/dev/null; tc qdisc add dev wg0 handle ffff: ingress; $U cap phone --up 8 2>/t/e; ok "someone else's ingress: refused" "$?,$(qdiscs),$(cat $D/caps.tsv)" "70,ingress wg0,"
tc filter add dev wg0 parent ffff: protocol ip pref 10 u32 match ip src 10.7.0.3/32 action ok; $U cap phone --up 8 2>/t/e; ok "with filters in it too" "$?,$(tc filter show dev wg0 ingress | grep -c 'pref 10 .*flowid\|pref 10 .*terminal')" 70,1
tc qdisc del dev wg0 ingress; tc qdisc add dev wg0 clsact; $U cap phone --up 8 2>/t/e; ok "or a clsact" "$?,$(qdiscs)" "70,clsact wg0"; tc qdisc del dev wg0 clsact
$U cap phone --down 8 --up 8 >/dev/null; tc filter add dev wg0 parent ffff: protocol ip pref 10 u32 match ip src 10.7.0.3/32 action ok; $U cap phone --clear >/dev/null
ok "a filter someone added to our ingress stays, ours goes" "$(tc filter show dev wg0 ingress | grep -o 'pref [0-9]*' | sort -u)" "pref 10"; tc qdisc del dev wg0 ingress
# a kernel or a tc without it
printf '#!/bin/sh\ncase "$*" in -batch*) cat >/dev/null; echo "Error: Specified qdisc kind is unknown." >&2; exit 1 ;; esac\nexec /sbin/tc "$@"\n' > /t/bin/tc
PATH=/t/bin:$PATH $U cap phone --down 8 2>/t/e; ok "a kernel without it: refused" "$?,$(grep -c "kernel can't limit" /t/e),$(cat $D/caps.tsv),$(qdiscs)" "70,1,,"
printf 'phone\t8000\t0\n' > $D/caps.tsv; $U limit phone --daily 1 --action pause >/dev/null; PATH=/t/bin:$PATH $U collect 2>/dev/null; ok "limits still work then" "$?,$(cut -f2 $D/paused.tsv)" 70,daily; $U limit phone --clear >/dev/null; $U cap phone --clear >/dev/null
printf '#!/bin/sh\nif [ "$1" = -batch ]; then head -n 4 > /t/half; exec /sbin/tc -batch /t/half; fi\nexec /sbin/tc "$@"\n' > /t/bin/tc          # (cut short)
( PATH=/t/bin:$PATH $U cap phone --down 8 --up 8 >/dev/null ); $U collect; $U cap phone --clear >/dev/null; ok "cut short: cleaned up" "$(qdiscs)" ""
for bad in "--down" "--down x" "--down 0.05" "--down 10001" "--down -1" "--down 1e3" "--speed 5" "" "--clear x"; do
	# shellcheck disable=SC2086
	$U cap phone $bad >/dev/null 2>&1; ok "refuses '$bad'" $? 64; done
$U cap phone --down 10000 --up 0.1 >/dev/null; ok "the fastest and the slowest" "$?,$($U report | grep CAP)" "0,CAP	phone	10000000	100"
$U cap phone --down 0 --up 0 >/dev/null; ok "0 and 0 is none" "$?,$(cat $D/caps.tsv),$(qdiscs)" "0,,"

# ---- OpenVPN
$U cap tv --down 8 --up 8 >/dev/null; ok "on its interface only" "$(qdiscs)" "htb $tun,ingress $tun"
near "OpenVPN, down" "$(speed tv down 10.8.0.1)" 5500 8500; near "OpenVPN, up" "$(speed tv up 10.8.0.1)" 4500 9000
# another device gets its address: the cap follows the device
kill "$(cat /t/client.pid)"; sleep 1; a=$(awk -F, '$1=="tv" {print $2}' $O/ipp.txt)
kill "$(cat /t/ovpn.pid)"; sleep 2; printf 'other,%s,\n' "$a" > $O/ipp.txt; ovpn_up; ovpn_client other; connected other
$U collect; b=$(ip netns exec tv ip -o -4 addr show | awk '$4 ~ /^10\.8/ {sub(/\/.*/, "", $4); print $4}')
ok "someone else has that address now" "$a,$(qdiscs)" "$b,"
printf 'other,%s,\ntv,%s,\n' "$a" "$a" > $O/ipp.txt; $U collect; ok "also when it's kept for the device" "$(qdiscs)" ""
kill "$(cat /t/client.pid)"; sleep 1; ovpn_client tv; connected tv; $U collect
near "the device on a new address" "$(speed tv down 10.8.0.1)" 5500 8500
tun=$(ip -o -4 addr show | awk '$4 ~ /^10\.8\.0\.1\// {print $2}'); ok "which is the one tc has" "$(tc filter show dev "$tun" parent 5653: | grep -c 'match')" "$(awk -F, '$1=="tv"' $O/ipp.txt | wc -l)"
# a second listener on another tun
sed -e 's/^port .*/port 1195/; s/^server .*/server 10.9.0.0 255.255.255.0/; s/ipp.txt/ipp-b.txt/' $O/server.conf > $O/server-b.conf
( cd $O && openvpn --config server-b.conf --status /run/openvpn-server/status-server-b.log 1 --status-version 2 --daemon --writepid /t/ovpn-b.pid --log-append /t/ovpn-b.log ); sleep 2
printf 'tv,10.9.0.5,\n' > $O/ipp-b.txt; $U collect; ok "the second port has it too" "$(qdiscs | tr , '\n' | grep -c htb),$(tc filter show parent 5653: dev "$(ip -o -4 addr show | awk '$4 ~ /^10\.9\.0\.1\// {print $2}')" | grep -c 0a090005)" 2,1
$U pause tv >/dev/null; ok "a pause blocks its address there as well" "$(iptables -S VPNSYNC-BLOCK | grep -c 10.9.0.5)" 2; $U resume tv >/dev/null
kill "$(cat /t/ovpn-b.pid)"; sleep 1; $U collect; ok "gone with it" "$?,$(qdiscs | tr , '\n' | grep -c htb)" 0,1
$U forget tv; ok "a removed device's cap goes" "$(qdiscs),$(cat $D/caps.tsv)" ","

# ---- the backup has all of it
sed -i 's/^\[Interface\]/# ENDPOINT 192.0.2.1\n[Interface]/' /etc/wireguard/wg0.conf
echo 203.0.113.9 > /var/lib/vpn-sync/endpoint; rm $O/server.conf $O/server-b.conf; printf '[Peer]\nEndpoint = 203.0.113.9:51820\n' | tee /root/vpn-setup/phone.conf > /root/vpn-setup/laptop.conf; touch /root/vpn-setup/wireguard-install.sh
$U person phone "Ann Lee" >/dev/null; $U person-limit "Ann Lee" --daily 5GB --action pause >/dev/null; $U person-expire "Ann Lee" 2099-01-02 >/dev/null; $U label phone "Ann's 手机" >/dev/null
$U cap phone --down 7 >/dev/null; $U hours laptop "1-7 00:00-24:00" >/dev/null; a=$($U report | grep -vE '^(USAGEAT|USAGE|HOUR)' | sort)
vpn-backup create > /t/b.tgz; ok "makes a backup" "$?,$(tar tzf /t/b.tgz | grep -cE 'usage/(people|plimits|pexpiry|labels|caps|hours).tsv')" 0,6
$U forget phone; $U forget laptop; $U label laptop x >/dev/null; ok "gone" "$($U report | grep -vE '^(USAGEAT|USAGE|HOUR)' | wc -l)" 1
printf '#!/bin/sh\necho "LISTEN 0 1 0.0.0.0:51820 0.0.0.0:*"\n' > /usr/local/bin/ss; chmod +x /usr/local/bin/ss
vpn-backup restore --ip 203.0.113.9 < /t/b.tgz > /t/r 2>&1; ok "restored, as it was" "$?,$([[ "$($U report | grep -vE '^(USAGEAT|USAGE|HOUR)' | sort)" == "$a" ]] && echo same)" 0,same
ok "and the cap is on" "$(qdiscs)" "htb wg0"
printf '#!/bin/sh\nexit 1\n' > /usr/local/bin/ss; $U label phone new >/dev/null; a=$(cat $D/{people,plimits,pexpiry,labels,caps,hours}.tsv); printf '#!/bin/sh\n' > /usr/local/bin/sleep; chmod +x /usr/local/bin/sleep
vpn-backup restore --ip 203.0.113.9 < /t/b.tgz > /t/r 2>&1; ok "put back when a VPN doesn't start" "$?,$([[ "$a" == "$(cat $D/{people,plimits,pexpiry,labels,caps,hours}.tsv)" ]] && echo same)" 1,same
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
