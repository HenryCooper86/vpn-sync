#!/usr/bin/env bash
# Tests for reaching home through the VPN (vpn-home), in throwaway containers with systemd:
#   tests/server/test_home.sh [debian:12] [ubuntu:24.04] [almalinux:9] [fedora] …      (needs docker)
# For real: a server, a home computer that runs the command it's given, and something at home beside it (files, a
# printer's port, a name of its own over mDNS). Two devices call the server over WireGuard; one is in a café whose
# network has the same addresses as the home. Everything is called vpnsync-home-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
[[ $# -gt 0 ]] || set -- debian:12 ubuntu:24.04 almalinux:9 fedora
T=vpnsync-home-$$; tmp=$(mktemp -d)
wipe() {
	local i
	for i in $(docker ps -aq --filter "name=^$T-"); do docker rm -f "$i" >/dev/null 2>&1; done
	for i in $(docker network ls -q --filter "name=^$T-"); do docker network rm "$i" >/dev/null 2>&1; done
	for i in $(docker images -q "$T-*"); do docker rmi -f "$i" >/dev/null 2>&1; done
	rm -rf "${tmp:?}"
}
trap wipe EXIT
image() { # image NAME SYSTEM
	local get
	case $2 in
	debian*|ubuntu*) get='export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 procps wireguard-tools nftables unbound util-linux iputils-ping ca-certificates; systemctl disable unbound' ;;
	*) get='dnf install -y -q epel-release; dnf install -y -q systemd iproute iptables-nft python3 procps-ng wireguard-tools nftables unbound util-linux findutils iputils hostname' ;;
	esac
	mkdir "$tmp/$1"; printf 'FROM %s\nRUN (%s) >/dev/null 2>&1; command -v wg && command -v unbound && command -v nft\nCMD ["/sbin/init"]\n' "$2" "$get" > "$tmp/$1/Dockerfile"
	docker build -q -t "$1" "$tmp/$1" >/dev/null || { echo "FAIL no image for $2"; return 1; }
}
if command -v go >/dev/null 2>&1; then (cd homegate && CGO_ENABLED=0 GOOS=linux GOARCH=$(docker version -f '{{.Server.Arch}}') go build -o "$tmp/gate" .) || exit 1; chmod 755 "$tmp" "$tmp/gate"; fi
cat > "$tmp/nas.py" <<'P'
# files (445), a printer's port (9100), a web page that says who asks, and its name over mDNS
import http.server as h, socket, socketserver, struct, threading
class H(h.BaseHTTPRequestHandler):
    def do_GET(s): b = s.client_address[0].encode(); s.send_response(200); s.send_header("Content-Length", str(len(b))); s.end_headers(); s.wfile.write(b)
    def log_message(s, *a): pass
def plain(p):
    s = socket.socket(); s.setsockopt(1, 2, 1); s.bind(("", p)); s.listen(50)
    while True: s.accept()[0].close()
def mdns():
    s = socket.socket(2, 2); s.bind(("", 5353))
    while True:
        d, a = s.recvfrom(600); n = b"\x0bDiskStation\x05local\0"
        s.sendto(d[:2] + b"\x84\0\0\1\0\1\0\0\0\0" + d[12:] + b"\xc0\x0c\0\x0c\0\1\0\0\0\x0a" + struct.pack(">H", len(n)) + n, a)
for f, a in ((plain, (445,)), (mdns, ())): threading.Thread(target=f, args=a, daemon=True).start()
class S(socketserver.ThreadingMixIn, h.HTTPServer): daemon_threads = True
S(("", 80), H).serve_forever()
P
cat > "$tmp/server.sh" <<'P'
# the server: its tools, WireGuard with two devices, and the networks those are in
set -u; umask 077
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync/usage /root/vpn-setup /etc/wireguard /etc/vpn-sync /t
install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/bin/* /usr/local/sbin/
cd /t || exit 1; for n in s a b; do wg genkey > $n.k; wg pubkey < $n.k > $n.p; done
ip link add wg0 type wireguard; ip addr add 10.7.0.1/24 dev wg0; wg set wg0 private-key s.k listen-port 51820 peer "$(cat a.p)" allowed-ips 10.7.0.2/32 peer "$(cat b.p)" allowed-ips 10.7.0.3/32; ip link set wg0 up
i=2; for n in a b; do
	ip netns add $n; ip link add v$n type veth peer name e0 netns $n; ip link set v$n up; ip -n $n link set e0 up; ip -n $n link set lo up
	ip addr add 172.31.$i.1/24 dev v$n; ip -n $n addr add 172.31.$i.2/24 dev e0
	ip link add w$n type wireguard; ip link set w$n netns $n; ip -n $n addr add 10.7.0.$i/24 dev w$n
	ip netns exec $n wg set w$n private-key $n.k peer "$(cat s.p)" allowed-ips 0.0.0.0/0 endpoint 172.31.$i.1:51820 persistent-keepalive 1
	ip -n $n link set w$n mtu 1420 up; ip -n $n route add default dev w$n; i=$((i+1))
done
ip -n a link add cafe type dummy; ip -n a addr add "$1.77/24" dev cafe; ip -n a link set cafe up          # (the café: the same addresses as at home)
sysctl -qw net.ipv4.ip_forward=1; iptables -P FORWARD DROP
iptables -t nat -A POSTROUTING -s 10.7.0.0/24 ! -d 10.7.0.0/24 -j SNAT --to "$(ip -4 -o addr show eth0 | awk '{ split($4, a, "/"); print a[1]; exit }')"
iptables -I FORWARD -s 10.7.0.0/24 -j ACCEPT; iptables -I FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
{ printf '[Interface]\nAddress = 10.7.0.1/24\nListenPort = 51820\n'; i=2; for n in anna-phone ben-phone; do printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = %s\nAllowedIPs = 10.7.0.%s/32\n# END_PEER %s\n' $n "$(cat $([ $i = 2 ] && echo a || echo b).p)" $i $n; i=$((i+1)); done; } > /etc/wireguard/wg0.conf
touch /root/vpn-setup/wireguard-install.sh; for n in anna-phone ben-phone; do printf '[Interface]\n[Peer]\nEndpoint = 172.31.2.1:51820\n' > /root/vpn-setup/$n.conf; done; printf 'name=vpn.test\n' > /etc/vpn-sync/ddns.conf
printf 'anna-phone\tAnna\nben-phone\tBen\n' > /var/lib/vpn-sync/usage/people.tsv
cat > get.py <<'Q'
import socket, struct, sys, urllib.request as u
if sys.argv[1] == "web":
    try: print(u.build_opener(u.ProxyHandler({})).open(sys.argv[2], timeout=1.5).read().decode())
    except Exception: print("blocked")
else:
    s = socket.socket(2, 2); s.settimeout(3)
    s.sendto(b"\1\2\1\0\0\1\0\0\0\0\0\0" + b"".join(bytes([len(p)]) + p.encode() for p in sys.argv[2].split(".")) + b"\0\0\1\0\1", ("1.1.1.1", 53))
    try: r = s.recv(512); print(socket.inet_ntoa(r[-4:]) if struct.unpack(">H", r[6:8])[0] else "none")
    except OSError: print("nothing")
Q
P
one() {
	local os=$1 n=$T-${1//[^a-z0-9]/-} net fails=0 r code nas me v i
	ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
	image "$n" "$os" || return 1
	# (another run of this may have the first ones)
	for i in $(seq "$2" 4 240); do net=192.168.$i; ! docker network create --subnet "$net.0/24" "$n-net" >/dev/null 2>&1 || break; net=""; done
	[[ -n "$net" ]] || { echo "FAIL no network"; return 1; }
	for i in "$n-s 250" "$n-h 5"; do
		# shellcheck disable=SC2086
		set -- $i; docker run -d --name "$1" --hostname "$([[ $2 == 5 ]] && echo raspberry-pi || echo server)" --network "$n-net" --ip "$net.$2" --add-host "vpn.test:$net.250" --privileged --cgroupns private --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" -v "$tmp:/w:ro" "$n" >/dev/null || return 1
	done
	docker run -d --name "$n-n" --network "$n-net" --ip "$net.20" -v "$tmp:/w:ro" "$n" python3 /w/nas.py >/dev/null || return 1
	s() { docker exec "$n-s" timeout 90 bash -c "$1"; }; h() { docker exec "$n-h" timeout 90 bash -c "$1"; }          # (one that hangs is a failure, not a wait)
	for i in "$n-s" "$n-h"; do for _ in $(seq 40); do [[ "$(docker exec "$i" systemctl is-system-running 2>/dev/null)" =~ running|degraded ]] && break; sleep 1; done; done
	docker exec "$n-s" bash /w/server.sh "$net" || { echo "FAIL the server wasn't made"; return 1; }
	web() { s "cd /t; ip netns exec $1 python3 get.py web http://$2/"; }; name() { s "cd /t; ip netns exec $1 python3 get.py name $2"; }
	# (a tunnel that's new on the server has to wait for home to call: that's after home's next word, once a minute, and 15 seconds more)
	back() { local b=$SECONDS; while v=$(web a "$nas"); [[ "$v" == blocked && $((SECONDS - b)) -lt 150 ]]; do sleep 1; done; }
	st() { s "vpn-home status" | grep "^$1	" | cut -f"$2" | paste -sd, -; }

	ok "nothing at first" "$(s 'vpn-home status; vpn-home sync; ls /etc/vpn-sync/home 2>/dev/null')" "HOME	off	-	-	-	0	-"
	ok "a network that isn't a home's is refused" "$(s 'vpn-home setup mac --lan 8.8.8.0/24 >/dev/null 2>&1; echo $?; ls /etc/vpn-sync/home 2>/dev/null')" 64
	s 'vpn-home setup linux' > "$tmp/$n.out" 2>&1; r=$?; ok "set up" "$r,$(st HOME 2,3)" "0,waiting	linux"; [[ $r == 0 ]] || cat "$tmp/$n.out"
	code=$(grep '^echo ' "$tmp/$n.out"); code=${code% | sudo bash}
	ok "the command is one line that can be pasted" "$(( ${#code} < 4000 ))" 1
	h "$code | bash" > "$tmp/$n.home" 2>&1; r=$?; ok "the home computer runs it" "$r,$(tail -1 "$tmp/$n.home")" "0,Connected. Go on in VPN Sync."; [[ $r == 0 ]] || cat "$tmp/$n.home"
	ok "  only root can read its key" "$(h 'stat -c %a /etc/wireguard/vpnsync-home.conf; grep -c "$(sed -n "s/^PrivateKey = //p" /etc/wireguard/vpnsync-home.conf)" /usr/local/sbin/vpnsync-home')" "600"$'\n'0
	s 'vpn-home sync' 2>&1; ok "it's connected, and says its name and network" "$(st HOME 2,4,5 | tr '\t' ' ' | cut -d, -f1)" "on raspberry-pi $net.0/24"
	ok "what's at home was found, with its own name, and isn't shared" "$(s 'vpn-home status' | awk -F'\t' -v a="$net.20" '$1=="HOMEDEV" && $2==a { print $3, $4, $5, $7 }')" "files nas diskstation off"
	nas=$(s 'vpn-home status' | awk -F'\t' -v a="$net.20" '$1=="HOMEDEV" && $2==a { print $6 }')
	ok "nobody reaches it yet" "$(web a "$nas") $(web b "$nas") $(name a nas.home)" "blocked blocked none"
	s "vpn-home share $net.20 on" >/dev/null 2>&1; ok "shared, but nobody was named" "$(web a "$nas") $(web b "$nas")" "blocked blocked"
	s 'vpn-home who @Anna' >/dev/null 2>&1; ok "Anna reaches it, though the café has the same addresses; by way of home" "$(web a "$nas")" "$net.5"
	ok "  by name" "$(name a nas.home)" "$nas"
	ok "  and Ben doesn't, nor learns the name" "$(web b "$nas"),$(name b nas.home)" "blocked,none"
	ok "other names still work" "$([[ "$(name a example.com)" =~ ^[0-9]+\. ]] && echo yes)" yes
	ok "what isn't shared can't be reached, by any address" "$(web a "${nas%.*}.2") $(web a "${nas%.*}.99")" "blocked blocked"
	me=$(h "timeout 3 bash -c 'exec 3<>/dev/tcp/${nas%.*}.1/22' 2>&1 | grep -ciE 'refused|route' ; timeout 3 bash -c 'exec 3<>/dev/tcp/10.7.0.2/80' >/dev/null 2>&1; echo \$?"); ok "home can't call the server or a device" "$(tail -1 <<< "$me" | grep -c '^0$')" 0
	s "vpn-home share $net.20 on family" >/dev/null 2>&1; ok "another name" "$(name a family.home),$(name a nas.home)" "$nas,none"
	ok "names are checked" "$(s "vpn-home share $net.20 on 'a b' >/dev/null 2>&1; echo \$?; vpn-home share 1.2.3.4 on >/dev/null 2>&1; echo \$?; vpn-home who @Nobody >/dev/null 2>&1; echo \$?" | paste -sd, -)" "64,66,66"
	s 'vpn-privacy apart on; vpn-privacy internals on' >/dev/null 2>&1; ok "it works with devices kept apart" "$(web a "$nas"),$(web b "$nas")" "$net.5,blocked"
	s 'vpn-usage pause anna-phone' >/dev/null 2>&1; ok "a paused device doesn't reach it" "$(web a "$nas")" blocked; s 'vpn-usage resume anna-phone' >/dev/null 2>&1
	s 'vpn-usage person anna-phone none; vpn-home sync' >/dev/null 2>&1; ok "it follows who devices belong to" "$(web a "$nas")" blocked; s 'vpn-home who anna-phone' >/dev/null 2>&1; ok "  or one device is named" "$(web a "$nas")" "$net.5"
	# everything gone from memory, as after a restart: back by itself
	s 'systemctl stop vpnsync-home-dns vpnsync-home-hear vpnsync-home; ip link del wghome; nft delete table inet vpnsync_home; ip rule del fwmark 0x5648; ip rule del oif wghome; systemctl start vpnsync-home vpnsync-home-dns vpnsync-home-hear' >/dev/null 2>&1
	back; ok "the server started again" "$v,$(name a family.home),$(st HOME 2)" "$net.5,$nas,on"
	h 'systemctl restart wg-quick@vpnsync-home' >/dev/null 2>&1; for _ in $(seq 10); do v=$(web a "$nas"); [[ "$v" == blocked ]] || break; done; ok "the home computer started again" "$v" "$net.5"
	s 'vpn-usage person ben-phone Zoe; vpn-home who anna-phone @Zoe; vpn-usage person ben-phone none; vpn-home who anna-phone @Zoe' >/dev/null 2>&1; r=$?; ok "a person without a device keeps nobody from being changed" "$r,$(st HOMEWHO 2)" "0,anna-phone"
	# what runs on the server for anybody (the VPNs that are programs) doesn't get there, nor asks for the names; the rules come before the tunnel
	r=$(s 'ip -4 -o addr show wghome | grep -oE "10\.[0-9.]+" | head -1'); h 'nohup python3 -m http.server 8088 >/dev/null 2>&1 &' >/dev/null 2>&1; sleep 1
	ok "the server's own programs don't reach the home computer" "$(s "setpriv --reuid 65534 --regid 65534 --clear-groups python3 -c \"import socket; socket.create_connection(('${r%.*}.2', 8088), 3)\" 2>/dev/null && echo in || echo out; python3 -c \"import socket; socket.create_connection(('${r%.*}.2', 8088), 3)\" 2>/dev/null && echo in || echo out" | paste -sd, -)" "out,out"
	ok "one who isn't let in doesn't learn the names there either" "$(s "ip netns exec b python3 -c \"
import socket; k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); k.settimeout(2); k.sendto(b'\\0\\1\\1\\0\\0\\1\\0\\0\\0\\0\\0\\0\\6family\\4home\\0\\0\\1\\0\\1', ('$r', 5354))
try: k.recv(500); print('told')
except OSError: print('nothing')\" 2>&1")" nothing
	s 'cp /usr/sbin/nft /t/nft.real; systemctl stop vpnsync-home; ip link del wghome; nft delete table inet vpnsync_home; printf "#!/bin/sh\nexit 1\n" > /usr/local/sbin/nft; chmod 755 /usr/local/sbin/nft; PATH=/usr/local/sbin:$PATH vpn-home up' >/dev/null 2>&1
	ok "without its rules there's no tunnel" "$(s 'ip link show wghome 2>/dev/null | wc -l')" 0
	s 'rm /usr/local/sbin/nft; systemctl restart vpnsync-home; vpn-home sync' >/dev/null 2>&1
	back; ok "  and with them it's back" "$v" "$net.5"
	ok "looking around ends when the way home is gone" "$(s 'timeout 20 python3 -I /usr/local/lib/vpn-sync/home.py scan 192.168.77.0/24 nosuch0 >/dev/null 2>&1; echo $?')" 1
	# AdGuard Home that stops answering isn't asked for ever
	ok "a resolver here that stopped answering is given up" "$(s 'echo yes > /etc/vpn-sync/home/asked; touch -d "10 minutes ago" /etc/vpn-sync/home/asked; sed -n "/^agh_answers()/,/^}/p" /usr/local/sbin/vpn-home > /t/agh; D=/etc/vpn-sync/home LIB_DIR=/usr/local/lib/vpn-sync bash -c "set -euo pipefail; . /t/agh; if agh_answers 192.0.2.1; then echo still; else echo given up; fi"; cat /etc/vpn-sync/home/asked; rm /etc/vpn-sync/home/asked' | paste -sd, -)" "given up,no"
	s "vpn-home share $net.20 off" >/dev/null 2>&1; ok "not shared any more" "$(web a "$nas"),$(name a family.home)" "blocked,none"
	# a backup has home's keys: put back on a server without them, home goes on by itself
	ok "a backup of the server has them" "$(s 'vpn-backup create 2>/dev/null | tar tz | grep -c "^home/conf$"')" 1
	s "vpn-home share $net.20 on; mkdir -p /t/b; vpn-home save /t/b; vpn-home off; vpn-home restore /t/b/home" >/dev/null 2>&1; r=$?; h 'systemctl restart wg-quick@vpnsync-home' >/dev/null 2>&1
	for _ in $(seq 10); do v=$(web a "$nas"); [[ "$v" == blocked ]] || break; done; ok "from a backup, home goes on by itself" "$r,$v" "0,$net.5"
	s 'vpn-home forget anna-phone' >/dev/null 2>&1; ok "a removed device's name lets nobody in" "$(web a "$nas"),$(st HOMEWHO 2)" "blocked,"
	h 'vpnsync-home remove' >/dev/null 2>&1; ok "the home computer is as it was" "$(h 'ls /etc/wireguard /usr/local/sbin /etc/systemd/system/vpnsync* 2>/dev/null | grep -c vpnsync; ip link show vpnsync-home 2>/dev/null | wc -l; { iptables -S; iptables -t nat -S; } | grep -c vpnsync')" "0"$'\n'0$'\n'0
	# a Mac as the one at home: its program (homegate/), run by a user who isn't root
	if [[ -x "$tmp/gate" ]]; then
		s "vpn-home setup mac --lan $net.0/24" 2>/dev/null | grep -v '^HOME' | docker exec -i "$n-h" sh -c 'cat > /tmp/mac.home; chmod 644 /tmp/mac.home'
		docker exec -d "$n-h" setpriv --reuid 65534 --regid 65534 --clear-groups sh -c "exec /w/gate run /tmp/mac.home $net.0/24 2>/tmp/gate.log"
		for _ in $(seq 20); do s 'vpn-home sync'; [[ "$(st HOME 2)" != on || "$(st HOME 4)" == - ]] || break; sleep 1; done; ok "a Mac connects home, with nothing installed there" "$(st HOME 2,3,4,5 | tr '\t' ' ')" "on mac raspberry-pi $net.0/24"
		s 'vpn-home scan' >/dev/null 2>&1; nas=$(s 'vpn-home status' | awk -F'\t' -v a="$net.20" '$1=="HOMEDEV" && $2==a { print $6 }')
		ok "  what's at home is found through it, with its own name" "$(s 'vpn-home status' | awk -F'\t' -v a="$net.20" '$1=="HOMEDEV" && $2==a { print $3, $5 }')" "files diskstation"
		s "vpn-home share $net.20 on nas; vpn-home who anna-phone" >/dev/null 2>&1; ok "  who may reaches it, and nobody else" "$(web a "$nas"),$(name a nas.home),$(web b "$nas")" "$net.5,$nas,blocked"
		[[ $fails -eq 0 ]] || h 'cat /tmp/gate.log'
		h 'pkill gate'
	else echo "skip a Mac as the one at home (needs go)"; fi
	s 'vpn-home off' >/dev/null 2>&1; ok "off: nothing of it is left" "$(s 'vpn-home status; ls -d /etc/vpn-sync/home /etc/systemd/system/vpnsync-home* /etc/unbound/vpnsync-home.conf /etc/systemd/system/vpn-home-iptables.service 2>/dev/null; ip rule show | grep -c 5648; ip link show wghome 2>/dev/null; nft list tables | grep -c vpnsync_home')" "HOME	off	-	-	-	0	-"$'\n'0$'\n'0
	if [[ $fails -gt 0 ]]; then s 'journalctl -n 25 --no-pager -u "vpnsync-home*"'; echo "$fails failed"; return 1; fi
	echo "all passed"
}
pids=(); i=0; rc=0
for os in "$@"; do i=$((i + 1)); one "$os" $((200 + i)) > "$tmp/out-$i" 2>&1 & pids+=($!); done
for p in "${pids[@]}"; do wait "$p" || rc=1; done
i=0; for os in "$@"; do i=$((i + 1)); echo "======== $os"; cat "$tmp/out-$i"; done
exit $rc
