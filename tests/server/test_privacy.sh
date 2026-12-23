#!/usr/bin/env bash
# Tests for the privacy switches (vpn-privacy), in throwaway containers with systemd:
#   tests/server/test_privacy.sh [debian:12] [ubuntu:24.04] [almalinux:9] [fedora] …      (needs docker)
# For real: WireGuard's tunnels between network namespaces, the firewall with the rules Nyr's installer adds, Unbound from
# the system's packages, systemd's journal. OpenVPN's and Reality's traffic is made up: packets from OpenVPN's subnet, and
# a program that runs as nobody. The provider's address, the DNS provider (its address, with a certificate of the test's
# own) and the outside are a namespace too: nothing is asked of the internet but the systems' packages.
# Everything is called vpnsync-priv-* and removed again.
set -uo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/../.." || exit 1
	[[ $# -gt 0 ]] || set -- debian:12 ubuntu:24.04 almalinux:9 fedora
	T=vpnsync-priv-$$; tmp=$(mktemp -d); rc=0
	wipe() { local i; for i in $(docker ps -aq --filter "name=^$T-"); do docker rm -f "$i" >/dev/null 2>&1; done; for i in $(docker images -q "$T-*"); do docker rmi -f "$i" >/dev/null 2>&1; done; rm -rf "$tmp"; }
	trap wipe EXIT
	one() {
		local n=$T-${1//[^a-z0-9]/-} get
		case $1 in
		debian*|ubuntu*) get='export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl ca-certificates procps wireguard-tools util-linux rsyslog iputils-ping' ;;
		*) get='dnf install -y -q systemd iproute iptables-nft python3 openssl ca-certificates procps-ng wireguard-tools util-linux findutils rsyslog iputils' ;;
		esac
		mkdir "$tmp/$n"; printf 'FROM %s\nRUN (%s) >/dev/null 2>&1\nCMD ["/sbin/init"]\n' "$1" "$get" > "$tmp/$n/Dockerfile"
		docker build -q -t "$n" "$tmp/$n" >/dev/null || { echo "FAIL no image for $1"; return 1; }
		docker run -d --name "$n" --privileged --cgroupns private --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" "$n" >/dev/null || return 1
		for _ in $(seq 40); do docker exec "$n" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 1; done
		docker exec "$n" bash /repo/tests/server/test_privacy.sh --inside
	}
	pids=(); for i in "$@"; do one "$i" > "$tmp/out-${i//[^a-z0-9]/-}" 2>&1 & pids+=($!); done
	for i in "${pids[@]}"; do wait "$i" || rc=1; done
	for i in "$@"; do echo "======== $i"; cat "$tmp/out-${i//[^a-z0-9]/-}"; done
	exit $rc
fi

fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync/usage /root/vpn-setup /etc/wireguard /etc/openvpn/server
install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
umask 077; mkdir -p /t; cd /t || exit 1
ip link add wgtry type wireguard 2>/dev/null || { echo "FAIL no WireGuard in this kernel"; exit 1; }
ip link del wgtry

# ---- a server, two WireGuard devices, two on OpenVPN's subnet, and the outside
for n in s a b; do wg genkey > $n.k; wg pubkey < $n.k > $n.p; done
for n in a b c d up; do
	ip netns add $n; ip link add v$n type veth peer name e0 netns $n; ip link set v$n up; ip -n $n link set e0 up; ip -n $n link set lo up
done
ip addr add 172.31.1.1/24 dev va; ip -n a addr add 172.31.1.2/24 dev e0
ip addr add 172.31.2.1/24 dev vb; ip -n b addr add 172.31.2.2/24 dev e0
ip addr add 172.31.3.1/24 dev vup; ip -n up addr add 172.31.3.2/24 dev e0
i=2; for n in c d; do ip -n $n addr add 10.8.0.$i/32 dev e0; ip -n $n route add 10.8.0.1 dev e0; ip -n $n route add default via 10.8.0.1; ip route add 10.8.0.$i dev v$n; i=$((i+1)); done
ip addr add 10.8.0.1/32 dev lo
ip route add blackhole 194.242.2.2          # (Mullvad's: one that can't be reached)
for a in 169.254.169.254 100.100.100.200 9.9.9.9 149.112.112.112 1.1.1.1 1.0.0.1; do ip -n up addr add $a/32 dev lo; ip route add $a via 172.31.3.2; done
six=0; if sysctl -qw net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0 2>/dev/null; then six=1; fi
ip link add wg0 type wireguard; ip addr add 10.7.0.1/24 dev wg0; [[ $six == 0 ]] || ip addr add fddd:2c4:2c4:2c4::1/64 dev wg0
wg set wg0 private-key s.k listen-port 51820 peer "$(cat a.p)" allowed-ips 10.7.0.2/32,fddd:2c4:2c4:2c4::2/128 peer "$(cat b.p)" allowed-ips 10.7.0.3/32,fddd:2c4:2c4:2c4::3/128; ip link set wg0 up
i=2; for n in a b; do
	ip link add w$n type wireguard; ip link set w$n netns $n; ip -n $n addr add 10.7.0.$i/24 dev w$n
	ip netns exec $n wg set w$n private-key $n.k peer "$(cat s.p)" allowed-ips 0.0.0.0/0,::/0 endpoint 172.31.$((i-1)).1:51820 persistent-keepalive 1
	ip -n $n link set w$n up; ip -n $n route add default dev w$n
	if [[ $six == 1 ]]; then ip netns exec $n sysctl -qw net.ipv6.conf.all.disable_ipv6=0; ip -n $n addr add fddd:2c4:2c4:2c4::$i/64 dev w$n nodad; fi
	i=$((i+1))
done
sysctl -qw net.ipv4.ip_forward=1; [[ $six == 0 ]] || sysctl -qw net.ipv6.conf.all.forwarding=1
# what the installers add, on a server whose FORWARD is closed otherwise
iptables -P FORWARD DROP; ip6tables -P FORWARD DROP 2>/dev/null
for n in 10.7.0.0/24 10.8.0.0/24; do iptables -t nat -A POSTROUTING -s $n ! -d $n -j SNAT --to 172.31.3.1; iptables -I FORWARD -s $n -j ACCEPT; done
iptables -I FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
if [[ $six == 1 ]]; then ip6tables -I FORWARD -s fddd:2c4:2c4:2c4::/64 -j ACCEPT; ip6tables -I FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT; fi
cat > web.py <<'P'
import http.server as h, socket, sys
class H(h.BaseHTTPRequestHandler):
    def do_GET(s): s.send_response(200); s.end_headers(); s.wfile.write(b"open")
    def log_message(s, *a): pass
class S(h.ThreadingHTTPServer):
    address_family = socket.AF_INET6 if socket.has_ipv6 and sys.argv[1] == "1" else socket.AF_INET
    def server_bind(s): s.socket.bind(("::" if s.address_family == socket.AF_INET6 else "", 80)); s.server_name, s.server_port = "x", 80
S(("", 80), H).serve_forever()
P
for n in a b c d; do ip netns exec $n python3 web.py $([[ $n == [ab] ]] && echo $six || echo 0) >/dev/null 2>&1 & done
ip netns exec up python3 web.py 0 >/dev/null 2>&1 &
# the DNS provider: over TLS on 853, and in the clear on 53, each with an answer of its own
openssl req -x509 -newkey rsa:2048 -nodes -days 9 -keyout ca.key -out ca.crt -subj /CN=test >/dev/null 2>&1
printf 'subjectAltName=DNS:dns.quad9.net,DNS:cloudflare-dns.com\n' > san
openssl req -newkey rsa:2048 -nodes -keyout dot.key -out dot.csr -subj /CN=dns.quad9.net >/dev/null 2>&1; openssl x509 -req -in dot.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 9 -extfile san -out dot.crt >/dev/null 2>&1
B=/etc/ssl/certs/ca-certificates.crt; [[ -f $B ]] || B=/etc/pki/tls/certs/ca-bundle.crt; cat ca.crt >> "$(readlink -f $B)"
cat > dns.py <<'P'
import os, socket, ssl, struct, threading
def answer(d, last):
    i = 12
    while d[i]: i += d[i] + 1
    q = d[12:i + 5]
    return d[:2] + b"\x81\x80\0\1\0\1\0\0\0\0" + q + b"\xc0\x0c\0\1\0\1\0\0\0\x05\0\4\xc0\0\2" + bytes([last]) if d[i + 1:i + 3] == b"\0\1" else d[:2] + b"\x81\x80\0\1\0\0\0\0\0\0" + q
def clear():
    s = socket.socket(2, 2); s.setsockopt(0, 8, 1); s.bind(("", 53))      # (IP_PKTINFO: it answers from the address that was asked)
    while True:
        d, anc, _, a = s.recvmsg(512, 64)
        open("/t/clear", "a").write("%s\n" % a[0]); s.sendmsg([answer(d, 53)], [(0, 8, struct.pack("i4s4s", 0, anc[0][2][8:12], b"\0" * 4))], 0, a)
def one(c):
    try:
        c = ctx.wrap_socket(c, server_side=True)
        while True:
            h = c.recv(2)
            if len(h) < 2: return
            d = b""
            while len(d) < struct.unpack(">H", h)[0]: d += c.recv(4096)
            if os.path.exists("/t/dot-down"): return
            r = answer(d, 85); c.sendall(struct.pack(">H", len(r)) + r)
    except OSError: pass
threading.Thread(target=clear, daemon=True).start()
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain("/t/dot.crt", "/t/dot.key")
s = socket.socket(); s.setsockopt(1, 2, 1); s.bind(("", 853)); s.listen(20)
while True: threading.Thread(target=one, args=(s.accept()[0],), daemon=True).start()
P
ip netns exec up python3 dns.py >/dev/null 2>dns.err &
cat > look.py <<'P'
import socket, struct, sys, urllib.request as u
if sys.argv[1] == "web":
    try: print(u.build_opener(u.ProxyHandler({})).open(sys.argv[2], timeout=0.8).read().decode())
    except Exception: print("blocked")
elif sys.argv[1] == "keep":          # (one connection, asked on again and again: what came in the last second is in the file)
    import os, time
    s = socket.socket(2, 2); s.settimeout(0.5); s.connect((sys.argv[2], 53))
    while True:
        try: s.send(b"\1\2\1\0\0\1\0\0\0\0\0\0\4kept\7example\3org\0\0\1\0\1"); r = {85: "encrypted", 53: "clear"}.get(s.recv(512)[-1], "?")
        except OSError: r = "nothing"
        with open(sys.argv[3] + ".new", "w") as f: f.write(r)
        os.replace(sys.argv[3] + ".new", sys.argv[3]); time.sleep(0.3)          # (whole at any moment it's read)
else:
    s = socket.socket(10 if ":" in sys.argv[2] else 2, 2); s.settimeout(4)
    try:
        s.sendto(b"\1\2\1\0\0\1\0\0\0\0\0\0" + b"".join(bytes([len(p)]) + p.encode() for p in sys.argv[3].split(".")) + b"\0\0\1\0\1", (sys.argv[2], 53)); r = s.recv(512)
        print({85: "encrypted", 53: "clear", 99: "adguard"}.get(r[-1], "?"))
    except OSError: print("nothing")
P
chmod 755 /t; chmod 644 look.py
web() { ip netns exec "$1" python3 look.py web "$2"; }
own() { setpriv --reuid nobody --regid "$(id -g nobody)" --clear-groups python3 /t/look.py "$@"; }      # (as Reality and the sing-box add-ons)
name() { ip netns exec "$1" python3 look.py dns "$2" "$3"; }
sleep 2
{ printf '[Interface]\nAddress = 10.7.0.1/24, fddd:2c4:2c4:2c4::1/64\nListenPort = 51820\n'
	i=2; for n in anna-phone ben-phone; do printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = %s\nAllowedIPs = 10.7.0.%s/32, fddd:2c4:2c4:2c4::%s/128\n# END_PEER %s\n' $n "$(cat $([[ $i == 2 ]] && echo a || echo b).p)" $i $i $n; i=$((i+1)); done; } > /etc/wireguard/wg0.conf
printf 'port 1194\nproto udp\nserver 10.8.0.0 255.255.255.0\n' > /etc/openvpn/server/server.conf
printf 'anna-mac,10.8.0.2,\nben-mac,10.8.0.3,\n' > /etc/openvpn/server/ipp.txt
install -d /etc/openvpn/server/easy-rsa/pki; printf 'V\t330101000000Z\t\t00\tunknown\t/CN=server\nV\t330101000000Z\t\t01\tunknown\t/CN=anna-mac\nV\t330101000000Z\t\t02\tunknown\t/CN=ben-mac\n' > /etc/openvpn/server/easy-rsa/pki/index.txt
P="vpn-privacy"
lines() { $P status | cut -f2-5 | tr '\t' ' ' | paste -sd';' -; }
devices() { echo "$(web a http://10.7.0.3/) $(web a http://10.8.0.2/) $(web c http://10.8.0.3/)"; }        # (WireGuard to WireGuard, to OpenVPN, within OpenVPN)
cloud() { echo "$(web a http://169.254.169.254/) $(web c http://169.254.169.254/) $(own web http://169.254.169.254/) $(web a http://100.100.100.200/)"; }

# ---- nothing on: as servers were
ok "off at first" "$(lines)" "apart off same -;dns off quad9 -;logs off 1 -;internals off - -"
ok "devices reach each other" "$(devices) $(own web http://10.7.0.3/)" "open open open open"
ok "and the provider's address" "$(cloud)" "open open open open"
ok "names go out in the clear" "$(name a 1.1.1.1 before.example.org)" clear
$P sync; ok "sync does nothing then" "$?,$(ls /etc/vpn-sync/privacy* 2>/dev/null)" "0,"

# ---- devices apart
$P apart on --same-person off > o 2>&1; ok "apart" "$?,$(head -1 o)" "0,PRIVACY	apart	on	all	-" || cat o
ok "no device reaches another" "$(devices)" "blocked blocked blocked"
ok "nor through Reality or the add-ons" "$(own web http://10.7.0.3/)" blocked
[[ $six == 0 ]] || ok "nor over IPv6" "$(web a 'http://[fddd:2c4:2c4:2c4::3]/')" blocked
ok "the internet and the server itself still work" "$(web a http://172.31.3.2/) $(web c http://172.31.3.2/) $(own web http://172.31.3.2/) $(ip netns exec a ping -c1 -W2 10.7.0.1 | grep -c ' 0% packet loss')" "open open open 1"
iptables -I FORWARD -j ACCEPT; ok "whatever else the firewall lets through" "$(devices)" "blocked blocked blocked"; iptables -D FORWARD -j ACCEPT
vpn-usage person anna-phone Anna >/dev/null; vpn-usage person anna-mac Anna >/dev/null; vpn-usage person ben-phone Ben >/dev/null
$P apart on --same-person on >/dev/null 2>&1; ok "one person's devices reach each other, no one else's" "$(devices)" "blocked open blocked"
[[ $six == 0 ]] || ok "(over IPv6 neither)" "$(web a 'http://[fddd:2c4:2c4:2c4::3]/')" blocked
vpn-usage person ben-phone Anna >/dev/null; ok "it follows who they belong to at once" "$(devices)" "open open blocked"
vpn-usage person ben-phone none >/dev/null; ok "and back" "$(devices)" "blocked open blocked"
vpn-usage pause anna-mac >/dev/null 2>&1; ok "a paused device stays paused" "$(devices)" "blocked blocked blocked"; vpn-usage resume anna-mac >/dev/null 2>&1

# ---- the provider's own address
$P internals on >/dev/null 2>&1; ok "the provider's address is blocked for every VPN" "$?,$(cloud)" "0,blocked blocked blocked blocked"
ok "but not for the server" "$(python3 look.py web http://169.254.169.254/)" open
ok "names can still be looked up there" "$(name a 169.254.169.254 x.example.org)" clear

# ---- encrypted DNS
systemctl is-active -q systemd-resolved && had=1 || had=0
mkdir -m 777 kept; setpriv --reuid nobody --regid "$(id -g nobody)" --clear-groups python3 look.py keep 1.1.1.1 kept/own & k1=$!
ip netns exec c python3 look.py keep 1.1.1.1 kept/c & k2=$!; sleep 1; ok "two connections that ask all the time" "$(cat kept/own kept/c)" "clearclear"
: > clear; $P dns quad9 > o 2>&1; r=$?; ok "encrypted DNS" "$r,$(sed -n 2p o)" "0,PRIVACY	dns	on	quad9	-"; [[ $r == 0 ]] || { cat o; journalctl -u vpnsync-dns -n 15 --no-pager; }
ok "WireGuard's and OpenVPN's names, whatever their profile says" "$(name a 1.1.1.1 one.example.org) $(name a 8.8.8.8 two.example.org) $(name c 1.0.0.1 three.example.org)" "encrypted encrypted encrypted"
ok "Reality's and the add-ons' too" "$(own dns 1.1.1.1 four.example.org)" encrypted
sleep 1; : > clear; sleep 1.5; ok "a connection from before doesn't go on past it" "$(cat kept/own) $(cat kept/c)" "nothing nothing"; kill $k1 $k2
ok "nothing goes out in the clear" "$(wc -l < clear)" 0
ip link set wg0 down; ip addr flush dev wg0; ok "WireGuard stopped: the other VPNs' names are still looked up" "$(name c 1.1.1.1 w1.example.org) $(own dns 1.1.1.1 w2.example.org)" "encrypted encrypted"
ip addr add 10.7.0.1/24 dev wg0; [[ $six == 0 ]] || ip addr add fddd:2c4:2c4:2c4::1/64 dev wg0 nodad; ip link set wg0 up
for _ in $(seq 30); do [[ "$(name a 1.1.1.1 w3.example.org) $(web b http://10.7.0.1:9/ >/dev/null; ip netns exec b ping -c1 -W1 10.7.0.1 >/dev/null 2>&1 && echo up)" != "encrypted up" ]] || break; done          # (its devices shake hands again first)
ok "  and WireGuard's own, once it's back" "$(name a 1.1.1.1 w3.example.org)" encrypted
u=$(command -v unbound); mv "$u" /t/unbound; systemctl stop vpnsync-dns; nft delete table inet vpnsync_privacy; $P sync >/dev/null 2>&1; r=$?
ok "a resolver that can't be put up doesn't hold back the rules" "$r,$(devices),$(name a 1.1.1.1 w4.example.org),$(wc -l < clear)" "1,blocked open blocked,nothing,0"
$P internals off >/dev/null 2>&1; ok "  nor another switch" "$?,$(lines)" "0,apart on same -;dns on quad9 the resolver isn't running;logs off 1 -;internals off - -"; $P internals on >/dev/null 2>&1
mv /t/unbound "$u"; systemctl reset-failed vpnsync-dns 2>/dev/null; $P sync; ok "  and it's back when it can" "$?,$(sleep 1; name a 1.1.1.1 w5.example.org)" "0,encrypted"
if [[ $six == 1 ]]; then
	ip addr add 2001:db8:9::1/64 dev vup nodad; ip route add 2001:db8:53::/64 via 2001:db8:9::2 2>/dev/null || ip route add 2001:db8:53::/64 dev vup
	cp /etc/resolv.conf rc.was; echo "nameserver 2001:db8:53::1" > /etc/resolv.conf; $P sync; sleep 1; ok "a server whose own DNS servers are all IPv6: a program's names are led too" "$(own dns 2001:db8:53::1 w6.example.org),$(name a 1.1.1.1 w7.example.org)" encrypted,encrypted
	cat rc.was > /etc/resolv.conf; $P sync; sleep 1; ok "  and only then" "$(ss -Hlun 'sport = :53' | grep -c '\[::1\]:53'),$(name a 1.1.1.1 w8.example.org)" 0,encrypted
fi
# a sing-box add-on: its DNS server is named in its settings (this sing-box is made up: it takes whatever it's given)
mkdir -p /etc/vpn-sync/addons/hysteria2; echo '{"inbounds": [{"type": "hysteria2", "listen_port": 8444}], "outbounds": [{"type": "direct"}]}' > /etc/vpn-sync/addons/hysteria2/config.json; cp /etc/vpn-sync/addons/hysteria2/config.json sb.was
printf '#!/bin/sh\n[ ! -e /t/sb-old ]\n' > /usr/local/bin/sing-box; chmod 755 /usr/local/bin/sing-box
sb() { python3 -c 'import json; c = json.load(open("/etc/vpn-sync/addons/hysteria2/config.json")); print(*[s["server"] for s in c.get("dns", {}).get("servers", [])], c.get("route", {}).get("default_domain_resolver"))'; }
touch sb-old; $P sync; ok "a sing-box that's too old for it is left as it is" "$?,$(sb)" "0,None"; rm sb-old /run/vpn-sync-sing-box-dns.*
$P sync; ok "a sing-box add-on asks the resolver by its address" "$?,$(sb)" "0,10.7.0.1 vpnsync-dns"
# one that doesn't start with it goes on as it was, and is tried again after an hour; with it gone, nothing names the address any more
printf '[Service]\nExecStart=/bin/sleep 1000\n' > /etc/systemd/system/vpnsync-hysteria2.service; systemctl daemon-reload; systemctl start vpnsync-hysteria2
cp sb.was /etc/vpn-sync/addons/hysteria2/config.json; $P sync 2>/dev/null; m=/run/vpn-sync-sing-box-dns.hysteria2; ok "an add-on that doesn't come up with it: as it was" "$(sb),$(cat $m)" "None,later 10.7.0.1"
n=$(systemctl show -p MainPID vpnsync-hysteria2); $P sync; ok "  not again every minute" "$(systemctl show -p MainPID vpnsync-hysteria2)" "$n"
systemctl stop vpnsync-hysteria2; touch -d '2 hours ago' /etc/vpn-sync/addons/hysteria2/config.json /usr/local/bin/sing-box; touch -d '61 minutes ago' $m; $P sync; ok "  but after an hour" "$(sb)" "10.7.0.1 vpnsync-dns"
systemctl start vpnsync-hysteria2; $P dns off >/dev/null 2>&1; ok "  off: its settings don't name the address, even when it doesn't come up" "$(sb)" None; systemctl stop vpnsync-hysteria2; rm /etc/systemd/system/vpnsync-hysteria2.service $m; systemctl daemon-reload; $P dns quad9 >/dev/null 2>&1; ok "  and on again" "$(sb)" "10.7.0.1 vpnsync-dns"
ok "the package's own resolver is off, and the server's DNS as it was" "$(systemctl is-active unbound),$(systemctl is-enabled unbound 2>/dev/null),$(systemctl is-active -q systemd-resolved && echo 1 || echo 0)" "inactive,disabled,$had"
ok "it isn't open to others" "$(name b 172.31.3.1 x.example.org),$(ss -Hlun 'sport = :53' | awk '{print $4}' | grep -c '^\(0.0.0.0\|\*\|\[::\]\):53')" "encrypted,0"
$P dns cloudflare >/dev/null 2>&1; ok "another provider" "$?,$(name a 1.1.1.1 five.example.org),$(grep -c '@853#cloudflare-dns.com' /etc/unbound/vpnsync.conf)" "0,encrypted,2"
touch dot-down; $P dns quad9 > o 2>&1; r=$?; rm dot-down; ok "one that doesn't answer is taken back" "$r,$(cut -c1-60 o),$(grep -c cloudflare /etc/unbound/vpnsync.conf)" "1,vpn-privacy: Quad9 doesn't answer this server over TLS (port,2"
ok "  and names still work" "$(name a 1.1.1.1 six.example.org)" encrypted
$P dns mullvad > o 2>&1; ok "nor one that can't be reached" "$?,$(lines | cut -d';' -f2)" "1,dns on cloudflare -"
systemctl kill -s KILL vpnsync-dns; sleep 4; ok "it comes back by itself" "$(name a 1.1.1.1 seven.example.org)" encrypted
# AdGuard Home takes it over, and gives it back
cat > agh.py <<'P'
import socket
s = socket.socket(2, 2); s.setsockopt(0, 15, 1); s.bind(("10.7.0.1", 53))
while True:
    d, a = s.recvfrom(512); s.sendto(d[:2] + b"\x81\x80\0\1\0\1\0\0\0\0" + d[12:] + b"\xc0\x0c\0\1\0\1\0\0\0\x05\0\4\xc0\0\2c", a)
P
printf '[Service]\nExecStart=/usr/bin/env python3 /t/agh.py\nRestart=always\nRestartSec=20\n' > /etc/systemd/system/AdGuardHome.service; printf '[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=/bin/true\n' > /etc/systemd/system/vpnsync-adguard-dnat.service; systemctl daemon-reload
mkdir -p /etc/vpn-sync/addons/adguard /opt/AdGuardHome /usr/local/etc/xray; printf 'dns:\n  ratelimit: 20\n  bind_hosts:\n    - 10.7.0.1\n  upstream_dns:\n    - https://dns10.quad9.net/dns-query\n  bootstrap_dns:\n    - 9.9.9.10\n' > /opt/AdGuardHome/AdGuardHome.yaml
$P sync; ok "AdGuard Home has the port, and isn't said to be on while it doesn't run" "$(ss -Hlun 'sport = :53' | grep -c 10.7.0.1),$(lines | cut -d';' -f2)" "0,dns off adguard AdGuard Home isn't running"
systemctl start AdGuardHome vpnsync-adguard-dnat; sleep 1; $P sync; ok "  with its limit of questions a second it isn't given the programs' names, and that's said" "$(lines | cut -d';' -f2),$(own dns 1.1.1.1 g0.example.org)" "dns on adguard AdGuard Home doesn't take the names of Reality and the add-ons,clear"
sed -i 's/ratelimit: 20/ratelimit: 0/' /opt/AdGuardHome/AdGuardHome.yaml; $P sync; ok "  it runs: every VPN's names are led to it" "$(lines | cut -d';' -f2),$(name a 1.1.1.1 g1.example.org) $(name c 1.1.1.1 g2.example.org) $(own dns 1.1.1.1 g3.example.org),$(sb)" "dns on adguard -,adguard adguard adguard,10.7.0.1 vpnsync-dns"
$P dns off > o 2>&1; ok "  and its panel decides" "$?,$(grep -c 'set in its panel' o)" "1,1"
sed -i 's|https://.*|1.1.1.1|' /opt/AdGuardHome/AdGuardHome.yaml; ok "  in the clear, when that's what it does" "$(lines | cut -d';' -f2)" "dns off adguard -"
n=$(stat -c %Y /etc/vpn-sync/addons/hysteria2/config.json); systemctl kill -s KILL AdGuardHome; sleep 1; $P sync; ok "  starting again after a crash: nothing goes back and forth" "$(systemctl is-active AdGuardHome),$(stat -c %Y /etc/vpn-sync/addons/hysteria2/config.json),$(sb)" "activating,$n,10.7.0.1 vpnsync-dns"
systemctl stop AdGuardHome; ok "  only its own unit stopped" "$(lines | cut -d';' -f2)" "dns off adguard AdGuard Home has stopped"
systemctl stop AdGuardHome vpnsync-adguard-dnat; $P sync; ok "  stopped: names aren't led to nowhere" "$(name c 1.1.1.1 g4.example.org),$(sb)" "clear,None"
rm -r /etc/vpn-sync/addons/adguard /opt/AdGuardHome /etc/systemd/system/{AdGuardHome,vpnsync-adguard-dnat}.service; systemctl daemon-reload; $P sync; sleep 1; ok "  and after it, ours again" "$(name a 1.1.1.1 eight.example.org)" encrypted

# ---- logs
f=/var/log/messages; [[ -d /etc/apt ]] && f=/var/log/syslog
printf 'Dec 23 10:00:00 host openvpn[1]: 203.0.113.7 old-line\nDec 23 10:00:01 host cron[2]: other-line\n' >> $f; printf '2026-12-22T10:00:00+00:00 host xray[1]: old-line\n2026-12-22T10:00:00+00:00 host cron[2]: other-line\n' | gzip > $f.2.gz
printf '2026-12-22T10:00:00+00:00 host systemd[1]: openvpn-server@server.service: exited\n' >> $f
{ echo 'Dec 22 10:00:00 host openvpn[1]: old-line'; yes 'Dec 22 10:00:01 host sshd[2]: a login, which stays' | head -60000; } > /var/log/messages.1; big=$(wc -c < /var/log/messages.1)
( ulimit -f 1500; $P logs 3 >/dev/null 2>logs.err ); r=$?; ok "a file there's no room for is left whole" "$(wc -c < /var/log/messages.1),$(grep -c 'some of the VPNs' logs.err),$(ls -A /var/log | grep -c '^.vpn-sync')" "$big,1,0"; rm /var/log/messages.1
ok "  systemd's own lines stay" "$(grep -c 'openvpn-server@server.service: exited' $f)" 1
ok "the VPNs' lines from before are out of the text files, also the packed ones" "$(grep -c old-line $f),$(grep -c other-line $f),$(zcat $f.2.gz | paste -sd,)" "0,1,2026-12-22T10:00:00+00:00 host cron[2]: other-line"
(exit $r); ok "logs for 3 days" "$?,$(systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -c '^MaxRetentionSec=3day'),$(systemctl is-active systemd-journald)" "0,1,active"
systemctl start rsyslog 2>/dev/null; systemctl restart rsyslog; sleep 1; logger -t openvpn hidden-line; logger -t other shown-line
for _ in $(seq 60); do ! grep -q shown-line $f || break; sleep 1; done; sleep 1
ok "  the VPNs' lines aren't in the text files, the rest is" "$(grep -c hidden-line $f),$(grep -c shown-line $f),$(journalctl -t openvpn -o cat | grep -c hidden-line)" "0,1,1"
for d in 0 31 x -1; do $P logs $d >/dev/null 2>&1; echo $?; done > o; ok "  not 0 or 31 days" "$(paste -sd, o)" "64,64,64,64"

# ---- the next start, a new firewall, and all of it off
nft delete table inet vpnsync_privacy; ok "rules that went are said" "$(lines | grep -c "aren't in the firewall")" 1
$P sync; ok "  and put back by the next count" "$(devices),$(name a 1.1.1.1 nine.example.org)" "blocked open blocked,encrypted"
nft delete table inet vpnsync_privacy; systemctl restart vpnsync-privacy; ok "the unit has them at a start" "$(devices),$(systemctl is-enabled vpnsync-privacy vpnsync-dns | paste -sd,)" "blocked open blocked,enabled,enabled"
a=$(nft list table inet vpnsync_privacy | cksum); s=$(systemctl show -p ActiveEnterTimestampMonotonic vpnsync-dns); $P sync; ok "sync changes nothing when nothing did" "$(nft list table inet vpnsync_privacy | cksum),$(systemctl show -p ActiveEnterTimestampMonotonic vpnsync-dns)" "$a,$s"
ok "as one line, for a backup" "$($P settings)" "apart=on same=on dns=cloudflare logs=3 internals=on"
$P set apart=off bad=1 >/dev/null 2>&1; ok "a setting that isn't one changes nothing" "$?,$(devices)" "64,blocked open blocked"
# an address one person's device has had, now in use by a guest who is nobody's
ok "someone else's device at a kept address isn't let through" "$(printf 'x\tanna-phone\t10.7.0.2\nx\tanna-mac\t10.8.0.2\nx\tguest-1\t10.8.0.2\n' | WG_CONF=/etc/wireguard/wg0.conf PEOPLE=/var/lib/vpn-sync/usage/people.tsv python3 -I /usr/local/lib/vpn-sync/privacy.py rules apart=on same=on | grep -c same4)" 0
# a backup has them in it
vpn-backup create > b.tgz 2>b.err; ok "a backup says what was on" "$(tar xzOf b.tgz manifest 2>/dev/null | grep '^privacy')" "privacy apart=on same=on dns=cloudflare logs=3 internals=on"
$P off; ok "off" "$?,$(lines)" "0,apart off same -;dns off quad9 -;logs off 1 -;internals off - -"
ok "  nothing of it is left" "$(ls -d /etc/vpn-sync/privacy* /etc/unbound/vpnsync.conf /etc/systemd/journald.conf.d/*vpn-sync* /etc/rsyslog.d/*vpn-sync* /etc/systemd/system/vpnsync-{dns,privacy}* /etc/systemd/system/vpn-dns* /etc/vpn-sync/firewall/dns* 2>/dev/null | wc -l),$(nft list tables | grep -c vpnsync_privacy),$(iptables -S INPUT | grep -c 'dport 53')" "0,0,0"
ok "  and it's all as before" "$(devices) $(cloud) $(name a 1.1.1.1 ten.example.org)" "open open open open open open open clear"
ok "  so is the add-on, and the address on lo" "$(sb),$(ip -o addr show dev lo label lo:vpnsync | wc -l)" "None,0"
# what a restore and vpn-uninstall do with them
# shellcheck disable=SC2046
$P set $(tar xzOf b.tgz manifest | sed -n 's/^privacy //p') >/dev/null 2>&1; ok "as in the backup again" "$?,$(devices),$(name a 1.1.1.1 b1.example.org)" "0,blocked open blocked,encrypted"
rm -rf /etc/vpn-sync/addons/hysteria2; vpn-uninstall > u 2>&1; ok "vpn-uninstall turns them off" "$(grep -c 'the privacy switches are off' u),$(devices),$(name a 1.1.1.1 b2.example.org),$(ls -d /etc/vpn-sync/privacy* /etc/systemd/system/vpnsync-{dns,privacy}* 2>/dev/null)" "1,open open open,clear,"
echo "$fails failed"; exit $((fails > 0))
