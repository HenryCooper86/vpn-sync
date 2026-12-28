#!/usr/bin/env bash
# Tests for what connects the Linux app's computer (multiplatform/desktopApp/linux/link/), in throwaway containers with systemd:
#   tests/server/test_link.sh [nm] [plain]          (needs docker; both when none is said)
# For real: the kernel's WireGuard, NetworkManager with systemd-resolved on Ubuntu 24.04 ("nm"), wg-quick with openresolv on
# Debian 12 ("plain"), nftables, polkit. A computer, its WireGuard server with a page that is only in the tunnel, and a page and
# a name server outside, on a network of their own with IPv4 and IPv6. A look at every packet that leaves the computer says
# whether the block holds; a restart of the container is a restart of the computer. A container has no Wi-Fi, and this kernel may
# have none to make up either: a stand-in for nmcli says that the cable is one and what it's called, in the form the real one
# (1.46) answers in, as seen once with a made-up NetworkManager service behind it (see wifi()). What is tried here is all but
# NetworkManager's own answer on a real Wi-Fi. Only the distributions' packages are
# downloaded, once: the images vpnsync-link-img-* stay when KEEP=1 (with the containers), and are made when they're missing.
# Everything is called vpnsync-link-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
[[ $# -gt 0 ]] || set -- nm plain
T=vpnsync-link L=/usr/lib/vpn-sync-link/vpn-sync-link D=/var/lib/vpn-sync-link
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); return 1; fi; }
wipe() { docker rm -f $T-pc $T-srv $T-out $T-look >/dev/null 2>&1; docker network rm $T-net >/dev/null 2>&1; }
tmp=$(mktemp -d)
trap '[[ -n "${KEEP:-}" ]] || { wipe; docker rmi -f $T-img-nm $T-img-plain >/dev/null 2>&1; }; rm -rf "$tmp"' EXIT
wipe
image() { # image NAME FROM PACKAGES…
	local n=$T-img-$1 from=$2; shift 2
	docker image inspect "$n" >/dev/null 2>&1 && return
	printf 'FROM %s\nENV DEBIAN_FRONTEND=noninteractive\nRUN apt-get update -qq && apt-get install -y -qq --no-install-recommends %s >/dev/null 2>&1\nCMD ["/sbin/init"]\n' "$from" "$*" \
		| docker build -q -t "$n" - >/dev/null || { echo "FAIL no image from $from"; exit 1; }
}
image plain debian:12 systemd systemd-sysv dbus iproute2 wireguard-tools nftables openresolv procps curl python3
image nm ubuntu:24.04 systemd systemd-sysv systemd-resolved libpam-systemd dbus iproute2 network-manager nftables polkitd pkexec curl

docker network create --ipv6 --subnet 2001:db8:88::/64 --subnet 172.30.88.0/24 $T-net >/dev/null || { echo "FAIL Docker made no network with IPv6"; exit 1; }
s() { docker exec -i $T-srv bash -c "$1"; }
c() { docker exec -i $T-pc bash -c "$1"; }

# ---- the server and the outside: a page and a name server each
cat > "$tmp/pages.py" <<'P'
# pages.py TEXT NAME=ADDRESS,… ADDRESS…: a page that says TEXT, and a name server, on each address
import http.server, socket, socketserver, sys, threading
text, names = sys.argv[1], dict(p.split("=") for p in sys.argv[2].split(","))
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s): s.send_response(200); s.end_headers(); s.wfile.write(text.encode())
    def log_message(s, *a): pass
class V6(http.server.ThreadingHTTPServer): address_family = socket.AF_INET6
class N(socketserver.BaseRequestHandler):
    def handle(s):
        q, sock = s.request; i, l = 12, []
        while q[i]: l.append(q[i + 1:i + 1 + q[i]].decode()); i += q[i] + 1
        kind = q[i + 2]; a = names.get(".".join(l).lower()); yes = a and kind == 1
        r = q[:2] + (b"\x85\x80" if a else b"\x85\x83") + b"\0\1" + (b"\0\1" if yes else b"\0\0") + b"\0\0\0\0" + q[12:i + 5]
        if yes: r += b"\xc0\x0c\0\1\0\1\0\0\0\1\0\4" + socket.inet_aton(a)
        sock.sendto(r, s.client_address)
class U6(socketserver.ThreadingUDPServer): address_family = socket.AF_INET6
for a in sys.argv[3:]:
    six = ":" in a
    threading.Thread(target=(V6 if six else http.server.ThreadingHTTPServer)((a, 80), H).serve_forever).start()
    threading.Thread(target=(U6 if six else socketserver.ThreadingUDPServer)((a, 53), N).serve_forever).start()
P
docker run -d --name $T-srv --privileged --sysctl net.ipv6.conf.all.disable_ipv6=0 --network $T-net --ip 172.30.88.2 --ip6 2001:db8:88::2 -v "$tmp/pages.py:/pages.py:ro" $T-img-plain sleep infinity >/dev/null
docker run -d --name $T-out --network $T-net --ip 172.30.88.3 --ip6 2001:db8:88::3 -v "$tmp/pages.py:/pages.py:ro" $T-img-plain \
	python3 /pages.py outside server.example=172.30.88.2,outside.example=172.30.88.3 172.30.88.3 2001:db8:88::3 >/dev/null
s 'ip link add wg0 type wireguard' 2>/dev/null || { echo "FAIL no WireGuard in this kernel"; exit 1; }
s 'umask 077; cd /root; for n in s c p; do wg genkey > $n.k; wg pubkey < $n.k > $n.p; done; wg genpsk > psk
	wg set wg0 private-key s.k listen-port 51820 peer "$(cat c.p)" preshared-key psk allowed-ips 10.66.0.2/32,fd66::2/128
	ip addr add 10.66.0.1/24 dev wg0; ip addr add fd66::1/64 dev wg0 nodad; ip link set wg0 up
	ip addr add 198.51.100.7/32 dev lo; ip addr add 2001:db8:99::7/128 dev lo nodad'
docker exec -d $T-srv python3 /pages.py inside inside.example=198.51.100.7,server.example=172.30.88.2 10.66.0.1 fd66::1 198.51.100.7 2001:db8:99::7
PRIV=$(s 'cat /root/c.k') PUB=$(s 'cat /root/s.p') PSK=$(s 'cat /root/psk')
# profile [ENDPOINT] [ADDRESS] [MORE LINES FOR THE PEER]
profile() { printf '[Interface]\n# this computer\nAddress = %s\nDNS = 10.66.0.1\nPrivateKey = %s\n\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = %s\nPersistentKeepalive = 25\n' \
	"${2-10.66.0.2/24, fd66::2/64}" "$PRIV" "$PUB" "$PSK" "${1:-172.30.88.2:51820}"; }

# ---- a computer
start_pc() { # start_pc nm|plain
	docker rm -f $T-pc >/dev/null 2>&1
	docker run -d --name $T-pc --hostname pc --privileged --cgroupns private --sysctl net.ipv6.conf.all.disable_ipv6=0 --network $T-net --ip 172.30.88.4 --ip6 2001:db8:88::4 \
		--tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" $T-img-"$1" >/dev/null
	c 'useradd -m u; useradd -m other
		src=/repo/multiplatform/desktopApp/linux/link; install -D -m 755 -t /usr/lib/vpn-sync-link $src/vpn-sync-link
		install -m 644 -t /etc/systemd/system $src/*.service; mkdir -p /usr/share/polkit-1/actions; install -m 644 -t /usr/share/polkit-1/actions $src/*.policy
		install -D -m 755 -t '"$([[ $1 == nm ]] && echo /etc || echo /usr/lib)"'/NetworkManager/dispatcher.d $src/90-vpn-sync-link          # (as the app from the .tar.gz; as a package)
		# before anything of the network: away with what Docker put there for names, and with block=yes nothing may leave from then on
		cat > /etc/systemd/system/try-pre.service <<X
[Unit]
DefaultDependencies=no
Before=network-pre.target systemd-resolved.service vpn-sync-link-block.service nftables.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash /root/pre
[Install]
WantedBy=sysinit.target
X
		cat > /etc/systemd/system/try-early.service <<X
[Unit]
DefaultDependencies=no
After=network-pre.target
Wants=network-pre.target
[Service]
ExecStart=/bin/bash -c "while :; do curl -s -m 1 http://172.30.88.3/ && echo; sleep 0.1; done"
StandardOutput=file:/var/log/early
[Install]
WantedBy=sysinit.target
X
		systemctl mask getty@tty1.service console-getty.service 2>/dev/null
		# (a screen without virtual terminals, wherever this runs: the session below is then the one on it)
		echo "mount -t tmpfs none /sys/class/tty; umount /etc/resolv.conf; nft delete table ip nat; rm -f /var/log/early; true" > /root/pre'
	if [[ $1 == nm ]]; then
		# (Ubuntu leaves cables to netplan; on a desktop NetworkManager has them)
		c 'mkdir -p /etc/NetworkManager/conf.d; printf "[device-eth0]\nmatch-device=interface-name:eth0\nmanaged=1\n" > /etc/NetworkManager/conf.d/10-globally-managed-devices.conf
			echo "rm -f /etc/resolv.conf; ln -s ../run/systemd/resolve/stub-resolv.conf /etc/resolv.conf" >> /root/pre
			f=/etc/NetworkManager/system-connections/cable.nmconnection
			printf "[connection]\nid=cable\ntype=ethernet\ninterface-name=eth0\n[ipv4]\nmethod=manual\naddress1=172.30.88.4/24,172.30.88.1\ndns=172.30.88.3;\n[ipv6]\nmethod=manual\naddress1=2001:db8:88::4/64,2001:db8:88::1\n" > $f; chmod 600 $f'
	else c 'echo "printf \"nameserver 172.30.88.3\noptions timeout:1\n\" > /etc/resolv.conf" >> /root/pre'; fi
	c 'systemctl enable try-pre' >/dev/null 2>&1
	restart_pc
}
settle() { for _ in $(seq 60); do c 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && break; sleep 0.5; done; }
restart_pc() { docker restart -t 5 $T-pc >/dev/null; settle; for _ in $(seq 50); do [[ -n "$(c 'ip -6 addr show tentative')" ]] || break; sleep 0.1; done; }

page() { c "curl -s -m 2 http://$1/"; }                          # what a page says; nothing when it can't be reached
up() { docker exec -i $T-pc $L up "$@" > "$tmp/o" 2>&1; }         # up OPTIONS… < profile
said() { sed 's/^vpn-sync-link: //' "$tmp/o" | tail -n 1; }
# everything a connection changes: routes, rules, firewall, names, interfaces, and the files it keeps
state() { c 'for f in -4 -6; do ip $f rule; ip $f route show table all | sed "s/ expires [0-9]*sec//" | sort; done; nft list ruleset; ip -br link | cut -d" " -f1 | cut -d@ -f1; readlink /etc/resolv.conf; cat /etc/resolv.conf
	if command -v resolvectl >/dev/null; then resolvectl dns; resolvectl domain; nmcli -g NAME,DEVICE connection; fi
	find /etc/wireguard /run/NetworkManager/system-connections /etc/systemd/system/multi-user.target.wants ! -type d | sort; find /var/lib/vpn-sync-link /run/vpn-sync-link -type f ! -name lock' 2>/dev/null | sed 's/fe80::[0-9a-f:]*/fe80::x/'; }
same() { state > "$tmp/now"; cmp -s "$tmp/before" "$tmp/now" && echo same || diff "$tmp/before" "$tmp/now"; }

cat > "$tmp/look.py" <<'P'
# every packet that leaves by eth0 and isn't what the block lets out: the tunnel's own to its server, ARP, finding the router
import socket, struct
s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); s.bind(("eth0", 3)); print("ready", flush=True)
while True:
    try: p, a = s.recvfrom(65535)
    except OSError: continue          # (the cable went down)
    if a[2] != 4: continue          # (4: it goes out)
    kind, ip = struct.unpack("!H", p[12:14])[0], p[14:]
    if kind == 0x0806: continue
    if kind == 0x0800:
        h = (ip[0] & 15) * 4
        if ip[9] == 17 and ip[16:20] == bytes([172, 30, 88, 2]) and ip[h + 2:h + 4] == struct.pack("!H", 51820): continue
        print("left: protocol", ip[9], "to", socket.inet_ntoa(ip[16:20]), flush=True)
    elif kind == 0x86dd:
        n, d = ip[6], ip[40:]
        if n == 0: n, d = d[0], d[(d[1] + 1) * 8:]
        if n == 58 and d[0] in (131, 132, 133, 134, 135, 136, 143): continue
        print("left: protocol", n, "to", socket.inet_ntop(socket.AF_INET6, ip[24:40]), flush=True)
    else: print("left: kind", hex(kind), flush=True)
P

# ---- the cases
hostile() { # hostile NAME WHY < profile: refused for that, and nothing changed
	up; ok "$1: refused" "$?,$(cat "$tmp/o")" "10,vpn-sync-link: this profile can't be used: $2"
	ok "  and nothing is left of it" "$(same)" same
}
connects() {
	ok "the computer is as it should be: names, the page outside, nothing of the tunnel" "$(page outside.example),$(page 10.66.0.1),$(page 198.51.100.7)" outside,, || exit 1
	state > "$tmp/before"
	profile server.example:51820 | up; ok "up, by the server's name" "$?,$(said)" "0,UP	$1" || cat "$tmp/o"
	ok "  pages through the tunnel: by address, by name, over IPv6" "$(page 10.66.0.1),$(page inside.example),$(page '[2001:db8:99::7]')" inside,inside,inside
	c 'runuser -u u -- cat /sys/class/net/vpnsync/statistics/rx_bytes /sys/class/net/vpnsync/statistics/tx_bytes' > "$tmp/n1"
	page 10.66.0.1 >/dev/null
	c 'runuser -u u -- cat /sys/class/net/vpnsync/statistics/rx_bytes /sys/class/net/vpnsync/statistics/tx_bytes' > "$tmp/n2"
	ok "  its numbers go up, and anyone can read them" "$(paste "$tmp/n1" "$tmp/n2" | awk '$1 > 0 && $2 > $1 {n++} END {print n}')" 2
	ok "  and what else the app asks" "$(c 'runuser -u u -- cat /run/vpn-sync-link/status' | sed 's/^since=[0-9]*$/since/' | tr '\n' ' ')" "backend=$1 block=no start=no peer=$PUB since "
	ok "  the key is in no file that anyone but root can read" "$(c "grep -rlF '$PRIV' /etc /run /var /tmp 2>/dev/null | xargs stat -c '%U %a' | sort -u; runuser -u u -- ls $D 2>&1 | grep -c denied; stat -c %a $D /run/vpn-sync-link/work | sort -u")" "root 600
1
700"
	ok "  nor in what a program was started with, or the journal" "$(c "journalctl -q --no-pager | grep -cF '$PRIV'")" 0
	profile nowhere.example:51820 | up; ok "a server's name that isn't found" "$?,$(said)" "11,the server's name wasn't found"
	profile "" "10.66.0.2/33" | up; ok "a profile that is refused" "$?" 10
	ok "  what was up still is" "$(page inside.example),$(c 'cat /run/vpn-sync-link/status' | head -n 1)" "inside,backend=$1"
	profile 172.30.88.2:51820 10.66.0.2/24 | up; ok "in its place, one with an IPv4 address only" "$?,$(page inside.example)" 0,inside
	ok "  IPv6 doesn't go past it" "$(c 'ip -6 route get 2001:4860:4860::8888' | grep -o 'dev [a-z0-9]*')" "dev vpnsync"
	c "$L down" > "$tmp/o" 2>&1; ok "down" "$?,$(said)" 0,DOWN
	ok "  routes, rules, firewall, names and files as before" "$(same)" same
	c "$L down" > "$tmp/o" 2>&1; ok "  and once more, with nothing up" "$?,$(said),$(same)" 0,DOWN,same
}
refuses() {
	local good unused="it has a setting that isn't used here" place="Endpoint isn't an address and a port"
	good=$(profile)
	with() { awk -v l="$1" '{print} /^DNS/ {print l}' <<< "$good"; }          # one more line in [Interface]
	is() { K=$1 V=$2 awk '$1 == ENVIRON["K"] {print ENVIRON["K"] " = " ENVIRON["V"]; next} {print}' <<< "$good"; }          # another value
	with 'PostUp = touch /owned' | hostile "PostUp" "$unused"
	with 'pReDoWn=touch /owned' | hostile "PreDown, written oddly" "$unused"
	with 'Table = main' | hostile "Table" "$unused"
	with 'SaveConfig = true' | hostile "SaveConfig" "$unused"
	with 'FwMark = 0' | hostile "a mark of its own" "$unused"
	{ echo "$good"; printf '[Interface]\nPostUp = touch /owned\n'; } | hostile "a second [Interface]" "it has two [Interface] parts"
	{ echo "$good"; printf '[Script]\nRun = touch /owned\n'; } | hostile "a part nobody knows" "it has a part that isn't [Interface] or [Peer]"
	{ echo 'PostUp = touch /owned'; echo "$good"; } | hostile "a setting before any part" "it isn't a WireGuard profile"
	is PrivateKey "$PRIV"$'\n[Interface]\nPostUp = touch /owned' | hostile "a key with a line's end and a second part in it" "it has two [Interface] parts"
	is PrivateKey "$PRIV"$'\nPostUp = touch /owned' | hostile "a key with a line's end and a program in it" "$unused"
	is PrivateKey "${PRIV%=}" | hostile "a key that is too short" "PrivateKey isn't a key"
	is PublicKey '$(touch /owned)' | hostile "a key that is a command" "PublicKey isn't a key"
	profile '$(touch${IFS}/owned):51820' | hostile "Endpoint: a command" "$place"
	profile 'server.example;touch /owned:51820' | hostile "Endpoint: a command after a name" "$place"
	profile '-oProxy:51820' | hostile "Endpoint: an option" "$place"
	profile '0x7f.1:51820' | hostile "Endpoint: a number that isn't an address" "$place"
	profile '127.0.0.1:51820' | hostile "Endpoint: this computer" "Endpoint isn't a server's address"
	profile '172.30.88.2:99999' | hostile "Endpoint: no such port" "Endpoint has no port"
	profile "" '10.66.0.2/24, fd66:::2/64' | hostile "Address: garbage" "Address isn't an address"
	is AllowedIPs '0.0.0.0/0, `touch /owned`, *' | hostile "AllowedIPs: garbage" "AllowedIPs isn't an address"
	is AllowedIPs '0.0.0.0/0,' | hostile "AllowedIPs: an end that is missing" "AllowedIPs isn't an address"
	is DNS '10.66.0.1; touch /owned' | hostile "DNS: a command" "DNS isn't an address"
	with 'MTU = 99999999999999999999' | hostile "MTU: a number out of this world" "MTU isn't a number from 1280 to 9000"
	{ echo "$good"; head -c 1000000 /dev/zero | tr '\0' a; } | hostile "a line of 1 MB" "it's too long"
	{ echo "$good"; printf '# '; head -c 5000 /dev/zero | tr '\0' a; echo; } | hostile "a comment that is too long" "a line is too long"
	is DNS 10.66.0.1@ | tr '@' '\0' | hostile "a NUL byte" "it has control characters in it"
	is DNS 10.66.0.1@ | tr '@' '\r' | hostile "a control character" "it has control characters in it"
	{ echo "$good"; for i in 1 2 3 4 5 6 7 8; do printf '[Peer]\nPublicKey = %s\nAllowedIPs = 10.9.%s.0/24\n' "$PUB" $i; done; } | hostile "nine servers" "it has too many [Peer] parts"
	hostile "nothing at all" "it has no PrivateKey" < /dev/null
	ok "none of them ran anything" "$(c 'ls /owned /root/owned 2>/dev/null')" ""
	docker exec $T-pc $L up --postup > "$tmp/o" 2>&1; ok "an option nobody knows" "$?" 2
}
# IPv6's many ways to write an address, read by the helper's own functions
addresses() {
	c "eval \"\$(sed -n '/^FULL=/,/^cidr()/p' $L | sed '\$d')\"
		for a in :: ::1 1:: fd66::2 2001:DB8::1:0:0:1 1:2:3:4:5:6:7:8 1::3:4:5:6:7:8 ::2:3:4:5:6:7:8 1:2:3:4:5:6:7::; do ip6 \$a && echo \$FULL; done
		for a in : ::: 1:2 1::2::3 12345:: 1:2:3:4:5:6:7:8:9 1:2:3:4:5:6:7:8:: :1:2:3:4:5:6:7 1:2:3:4:5:6:7: fe80::1%eth0 ::1.2.3.4 g::; do ip6 \$a && echo \"wrong: \$a\"; done" > "$tmp/o" 2>&1
	ok "IPv6 addresses are read right" "$(cat "$tmp/o")" "0000:0000:0000:0000:0000:0000:0000:0000
0000:0000:0000:0000:0000:0000:0000:0001
0001:0000:0000:0000:0000:0000:0000:0000
fd66:0000:0000:0000:0000:0000:0000:0002
2001:0db8:0000:0000:0001:0000:0000:0001
0001:0002:0003:0004:0005:0006:0007:0008
0001:0000:0003:0004:0005:0006:0007:0008
0000:0002:0003:0004:0005:0006:0007:0008
0001:0002:0003:0004:0005:0006:0007:0000"
}
halfway() {
	# ended in the middle, at one moment after another
	local t n=0
	for t in 0.005 0.01 0.02 0.03 0.04 0.05 0.06 0.08 0.1 0.15; do
		profile > "$tmp/p"; docker cp -q "$tmp/p" $T-pc:/root/p
		c "timeout -s KILL $t $L up --block --start < /root/p; $L down; rm -f /root/p /run/vpn-sync-link/work/*" >/dev/null 2>&1
		[[ "$(same)" == same ]] && n=$((n + 1)) || same
	done
	ok "killed in the middle of up, at ten moments: down leaves nothing" "$n" 10
	# two at once
	profile > "$tmp/p"; docker cp -q "$tmp/p" $T-pc:/root/p
	c "$L up < /root/p & a=\$!; $L up --block < /root/p & b=\$!; wait \$a; x=\$?; wait \$b; echo \$x,\$?" > "$tmp/o" 2>/dev/null
	ok "two at once: one after the other, and it works" "$(tail -n 1 "$tmp/o"),$(page 10.66.0.1),$(c 'ip rule show table 4979 | wc -l; ls /sys/class/net | grep -c vpnsync' | tr '\n' ,)" "0,0,inside,1,1,"
	c "$L up < /root/p & $L down & wait" >/dev/null 2>&1
	c "$L down; rm /root/p" >/dev/null 2>&1; ok "up and down at once, then down: nothing left" "$(same)" same
	# no network at all
	c 'ip link set eth0 down'; profile | up; ok "without a network: up, and waits for one" "$?,$(said)" "0,UP	$1" || cat "$tmp/o"
	c "timeout 10 $L down" > "$tmp/o" 2>&1; ok "  down works without one too" "$?,$(c 'ls -d /sys/class/net/vpnsync 2>/dev/null; ip rule show table 4979')" 0,
	restart_pc; state > "$tmp/before"
}

missing() {               # what this computer hasn't got
	c 'mv /usr/sbin/nft /usr/sbin/nft.away'
	profile | up --block; ok "the block without nft: refused, not left out" "$?,$(said)" "12,this computer can't block the internet without the VPN: nft is missing, or doesn't work"
	c 'mv /usr/sbin/nft.away /usr/sbin/nft'
	ok "  and nothing is left of it" "$(same)" same
	c 'sysctl -qw net.ipv6.conf.default.disable_ipv6=1'
	profile | up; ok "IPv6 switched off: up with IPv4" "$?,$(page inside.example)" 0,inside || cat "$tmp/o"
	c "$L down; sysctl -qw net.ipv6.conf.default.disable_ipv6=0" >/dev/null; ok "  and down" "$(same)" same
	[[ $1 == wg-quick ]] || return
	c 'mv /usr/sbin/sysctl /usr/sbin/sysctl.away'          # (wg-quick calls it last, and takes back what it did)
	profile | up --block; ok "wg-quick fails on the way" "$?,$(said | cut -c1-24)" "14,the tunnel didn't come u"
	c 'mv /usr/sbin/sysctl.away /usr/sbin/sysctl'; ok "  nothing is left, the block neither" "$(same),$(page outside.example)" same,outside
	c "printf '[Interface]\n' > /etc/wireguard/vpnsync.conf"
	profile | up; ok "somebody else's /etc/wireguard/vpnsync.conf stays" "$?,$(c 'cat /etc/wireguard/vpnsync.conf; rm /etc/wireguard/vpnsync.conf')" "14,[Interface]"
}

look() { docker exec -i $T-look true 2>/dev/null; docker logs $T-look 2>&1 | grep -v ready | sort | uniq -c; }
look_from_now() {
	docker rm -f $T-look >/dev/null 2>&1
	docker run -d --name $T-look --network container:$T-pc --cap-add NET_RAW -v "$tmp/look.py:/look.py:ro" $T-img-plain python3 -u /look.py >/dev/null
	for _ in $(seq 50); do docker logs $T-look 2>&1 | grep -q ready && break; sleep 0.1; done
}
# everything a program could try to get out with, past the VPN
try_out() {
	c 'curl -s -m 2 http://172.30.88.3/; curl -s -m 2 "http://[2001:db8:88::3]/"; curl -s -m 2 http://172.30.88.2/
		for a in 172.30.88.3/53 172.30.88.2/9 8.8.8.8/53 2001:4860:4860::8888/53; do (echo x > /dev/udp/$a) 2>/dev/null; done
		curl -s -m 2 --interface eth0 http://198.51.100.7/; curl -s -m 2 --interface eth0 http://8.8.8.8/; runuser -u u -- curl -s -m 2 http://172.30.88.3/'
}
block() {
	look_from_now; try_out >/dev/null; [[ -n "$(look)" ]]; ok "without the block, a look at what leaves shows it" "$?" 0
	# a connection from before, that goes on being used
	c 'exec 5<>/dev/tcp/172.30.88.3/80; touch /tmp/open; while [ ! -e /tmp/go ]; do sleep 0.1; done; for i in 1 2 3 4 5; do printf "GET / HTTP/1.0\r\n" >&5; sleep 0.2; done' >/dev/null 2>&1 &
	for _ in $(seq 50); do c 'test -e /tmp/open' && break; sleep 0.1; done
	profile server.example:51820 | up --block; ok "up with the block" "$?,$(said),$(page inside.example),$(c 'grep -c block=yes /run/vpn-sync-link/status')" "0,UP	$1,inside,1" || cat "$tmp/o"
	look_from_now; c 'touch /tmp/go'
	ok "  the page outside can't be reached, over IPv4 or IPv6, by root or a person" "$(try_out)" ""
	ok "  and a program hears so at once" "$(c 'a=$(date +%s%N); curl -s -m 5 http://172.30.88.3/; echo $(( ($(date +%s%N) - a) / 1000000 < 500 ))')" 1
	profile server.example:51820 | up --block; ok "  connected again with it on" "$?,$(page inside.example)" 0,inside
	# (NetworkManager puts it up again by itself: so without it here)
	[[ $1 == wg-quick ]] || c 'nmcli connection modify uuid 5b0c1f0e-6d0b-4c53-9a57-1f6b7f1d9e60 connection.autoconnect no'
	c 'ip link delete vpnsync'; [[ $1 == wg-quick ]] || sleep 1
	ok "the tunnel deleted by something else: still nothing" "$(try_out),$(page 198.51.100.7)" ,
	profile server.example:51820 | up --block; ok "  up again, by a name that can't be asked for now: its last address" "$?,$(page inside.example)" 0,inside || cat "$tmp/o"
	s 'ip link set wg0 down'
	ok "the server stops: still nothing" "$(try_out),$(page 198.51.100.7)" ,
	profile nowhere.example:51820 | up --block; ok "  another server that isn't found: the block stays" "$?,$(try_out)" 11,
	wait
	ok "no packet left this computer in all that time but the tunnel's own" "$(look)" ""
	c "timeout 20 $L down" > "$tmp/o" 2>&1; ok "down, with the server gone: the page outside is there again" "$?,$(page outside.example),$(same)" 0,outside,same
	s 'ip link set wg0 up; ip -6 addr replace fd66::1/64 dev wg0 nodad'
	docker rm -f $T-look >/dev/null 2>&1
	profile | up --block; profile | up; ok "up without the block takes away the one from before" "$?,$(page 172.30.88.3)" 0,outside
	c "$L down; rm -f /tmp/go /tmp/open" >/dev/null; ok "  and down" "$(same)" same
}
# a container or a virtual machine on this computer: a network of its own behind it, as Docker's and libvirt's
containers() {
	c 'ip netns add box; ip link add vbox type veth peer name e0 netns box; ip addr add 172.31.5.1/24 dev vbox; ip link set vbox up
		ip -n box addr add 172.31.5.2/24 dev e0; ip -n box link set e0 up; ip -n box route add default via 172.31.5.1; sysctl -qw net.ipv4.ip_forward=1
		nft add table ip box; nft "add chain ip box post { type nat hook postrouting priority 100; }"; nft add rule ip box post ip saddr 172.31.5.0/24 oifname != vbox masquerade'
	box() { c "ip netns exec box curl -s -m 2 http://$1/"; }
	profile | up --block
	ok "a container uses the VPN while it's up" "$(box 198.51.100.7)" inside
	[[ $1 == wg-quick ]] || c 'nmcli connection modify uuid 5b0c1f0e-6d0b-4c53-9a57-1f6b7f1d9e60 connection.autoconnect no'
	c 'ip link delete vpnsync'; sleep 1
	ok "  but the block isn't for it: it gets out ('It doesn't cover containers and virtual machines')" "$(box 172.30.88.3),$(page 172.30.88.3)" outside,
	c "$L down; ip netns delete box; nft delete table ip box; sysctl -qw net.ipv4.ip_forward=0" >/dev/null
	for _ in $(seq 20); do c 'test -e /sys/class/net/vbox' || break; sleep 0.1; done
	ok "  and down" "$(same)" same
}
# Networking stops and comes back, in each way there is: the tunnel is there again by itself, the block never goes meanwhile, and
# after Disconnect nothing comes back. (`Sleep` is what NetworkManager does when the computer is put to sleep: not the sleep itself)
comes_back() {
	local way ways=() b
	if [[ $1 == nm ]]; then ways=("nmcli networking off|nmcli networking on" "systemctl restart NetworkManager|true"
		"nmcli networking off; systemctl restart NetworkManager|nmcli networking on" "asleep true|asleep false" "nmcli connection down cable|nmcli connection up cable")
	else
		# (networkd only takes an interface over where it needn't wait for udev, which isn't here: with a /sys that can't be written)
		c 'mount -o remount,ro /sys; printf "[Match]\nName=eth0\n[Network]\nAddress=172.30.88.4/24\nGateway=172.30.88.1\nAddress=2001:db8:88::4/64\nGateway=2001:db8:88::1\nIPv6AcceptRA=no\n" > /etc/systemd/network/eth0.network
			systemctl start systemd-networkd; for i in $(seq 50); do networkctl list eth0 2>/dev/null | grep -q configured && break; sleep 0.1; done'
		ways=("networkctl reconfigure eth0|true" "systemctl restart systemd-networkd|true" "systemctl stop systemd-networkd|systemctl start systemd-networkd; networkctl reconfigure eth0")
	fi
	ways+=("ip link set eth0 down|ip link set eth0 up")
	asleep='asleep() { busctl call -q org.freedesktop.NetworkManager /org/freedesktop/NetworkManager org.freedesktop.NetworkManager Sleep b $1; }'
	for b in '' --block; do
		profile server.example:51820 | up $b; ok "up${b:+ with the block}, and then:" "$?" 0; [[ -z $b ]] || look_from_now
		for way in "${ways[@]}"; do
			c "$asleep; ${way%|*}" >/dev/null 2>&1; sleep 1; if [[ -n $b ]]; then ok "  ${way%|*}: nothing gets out" "$(try_out)" ""; fi
			c "$asleep; ${way#*|}" >/dev/null 2>&1; sleep 1; way=${way%|true}; ok "  ${way/|/, then }: connected again by itself" "$(until_up),$(page 198.51.100.7)" inside,inside || c 'ip rule; nmcli connection'
		done
		if [[ -n $b ]]; then ok "  and no packet left outside the VPN in all that time" "$(look)" ""; docker rm -f $T-look >/dev/null 2>&1; fi
	done
	[[ $1 != nm ]] || c 'nmcli networking off'
	c "$L down" >/dev/null; for way in "${ways[@]}"; do c "$asleep; ${way%|*}; ${way#*|}" >/dev/null 2>&1; done; sleep 4
	ok "after Disconnect: none of that brings it back" "$(c 'ls /sys/class/net | grep -c vpnsync'),$(page 10.66.0.1),$(page 172.30.88.3)" 0,,outside
	restart_pc; state > "$tmp/before"
}
until_up() { for _ in $(seq 60); do [[ "$(page 10.66.0.1)" == inside ]] && break; sleep 0.5; done; page inside.example; }
start_up() {
	c 'systemctl enable try-early' >/dev/null 2>&1; state > "$tmp/before"
	profile server.example:51820 | up --block --start; ok "to connect when this computer starts, with the block" "$?,$(c 'systemctl is-enabled vpn-sync-link vpn-sync-link-block' | tr '\n' ,)" 0,enabled,enabled,
	restart_pc
	ok "  after a restart: connected, nobody signed in" "$(until_up)" inside || c 'journalctl -b --no-pager -u "vpn-sync-link*"; cat /run/vpn-sync-link/status'
	ok "  and from before there was a network, nothing went past it" "$(c 'systemctl is-active try-early; sort -u /var/log/early'),$(page 172.30.88.3)" active,
	c "$L start off" > "$tmp/o" 2>&1; ok "  not any more: said without connecting again" "$?,$(said),$(page inside.example),$(c 'systemctl is-enabled vpn-sync-link; grep start= /run/vpn-sync-link/status')" "0,START	off,inside,disabled
start=no"
	restart_pc; ok "  after a restart: not connected, and no block" "$(page 10.66.0.1),$(page 172.30.88.3)" ,outside
	c "$L down" >/dev/null
	profile server.example:51820 | up; c "$L start on" > "$tmp/o" 2>&1; ok "without the block, switched on later" "$?,$(said)" "0,START	on"
	docker pause $T-out >/dev/null; restart_pc; sleep 3
	ok "  after a restart, while no name can be looked up: not yet" "$(page 10.66.0.1)" ""
	docker unpause $T-out >/dev/null; ok "  and as soon as it can" "$(until_up),$(page 172.30.88.3)" inside,outside
	c "$L down" >/dev/null; ok "disconnected" "$(same)" same
	restart_pc; ok "  it stays so after a restart" "$(page 10.66.0.1),$(page 172.30.88.3)" ,outside
	c "$L start on" > "$tmp/o" 2>&1; ok "  nothing to start with" "$?,$(said)" "14,nothing is connected"
	c 'systemctl disable --now try-early' >/dev/null 2>&1
}
hex() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }
# wifi NAME-IN-HEX: from now on the cable is a Wi-Fi of that name ('': one whose name isn't known); wifi: it's a cable again
wifi() {
	if [[ $# -eq 0 ]]; then c 'rm -f /etc/try-wifi'; return; fi
	c "printf '%s' '$1' | tr a-f A-F > /etc/try-wifi
		[ -e /usr/bin/nmcli.real ] || { mv /usr/bin/nmcli /usr/bin/nmcli.real; cat > /usr/bin/nmcli; chmod 755 /usr/bin/nmcli; }" <<'X'
#!/bin/sh
w=/etc/try-wifi
[ -e $w ] || exec /usr/bin/nmcli.real "$@"
case "$*" in
'-t -f DEVICE,TYPE device') /usr/bin/nmcli.real "$@" | sed 's/^eth0:.*/eth0:wifi/' ;;
'-t -f ACTIVE,DEVICE,SSID-HEX device wifi list --rescan no') printf 'no:eth0:%s\nyes:wlan9:%s\nyes:eth0:%s\nno:eth0:636166C3A9\n' 6F74686572 6F74686572 "$(cat $w)" ;;
*) exec /usr/bin/nmcli.real "$@" ;;
esac
X
}
HOME_=$(hex home)
trust() { local o=(); while [[ ${1:-} == --* ]]; do o+=("$1"); shift; done; { [[ $# -eq 0 ]] || printf '%s\n' "$@"; profile server.example:51820; } | docker exec -i $T-pc $L trust on ${o[@]+"${o[@]}"} > "$tmp/o" 2>&1; }          # trust [OPTIONS…] NAMES-IN-HEX…
network() { c "$L network" > "$tmp/o" 2>&1; }
how() { c '[ -e /sys/class/net/vpnsync ] && echo up || echo down'; }          # the tunnel
again() { c 'nmcli connection down cable; nmcli connection up cable' >/dev/null 2>&1; }          # the network goes and comes, for NetworkManager too
until_how() { for _ in $(seq 60); do [[ "$(how)" == "$1" ]] && break; sleep 0.5; done; sleep 1; how; }
here() { c "runuser -u u -- $L here" 2>&1 | tr '\t\n' '= '; }
no_wifi() {               # without NetworkManager
	c "$L here" > "$tmp/o" 2>&1; ok "no NetworkManager: said to the app" "$?,$(said)" "13,NetworkManager isn't here"
	trust "$HOME_"; network; ok "  and nothing connects by itself" "$?,$(how)" 0,down
	profile | up; ok "  Connect and Disconnect as ever" "$?,$(page 10.66.0.1),$(c "$L down")" 0,inside,DOWN
	c "$L trust off" >/dev/null; ok "  trust off: nothing left" "$(same)" same
}
trusted() {
	local n names=() odd
	ok "which network it is, asked by anyone: a cable" "$(here)" "NET=other VPN=no AWAY=no "
	c 'nmcli -t -f ACTIVE,DEVICE,SSID-HEX device wifi list --rescan no'; ok "  the real nmcli knows what it's asked about a Wi-Fi" "$?" 0
	wifi "$HOME_"; ok "  a Wi-Fi" "$(here)" "NET=wifi:$HOME_ VPN=no AWAY=no "
	wifi ''; ok "  one whose name isn't known" "$(here)" "NET=wifi: VPN=no AWAY=no "
	# names as nobody should have them, and one of every byte there is but NUL, 32 at a time
	for odd in $'a\nb' $'\nhome' '$(touch /owned)' '`touch /owned`' "'; touch /owned; '" '"$(touch /owned)"' '-e' '--block' '*' '[a-z]*' '../../etc' 'a b  c' '%s%n' '\x68' $'\r' 'café' '家' '[Interface]'; do names+=("$(hex "$odd")"); done
	for n in 0 1 2 3 4 5 6 7; do names+=("$(for ((i = n * 32; i < n * 32 + 32; i++)); do printf %02x $i; done)"); done
	trust "${names[@]}"; ok "names with anything in them are kept as they are" "$?,$(said),$(c "cat $D/trusted; stat -c %a $D/trusted")" "0,TRUST	on,$(printf '%s\n' "${names[@]}")
600"
	odd=0; for n in "${names[@]}"; do profile | up; wifi "$n"; network; [[ "$?,$(how)" == 0,down ]] && odd=$((odd + 1)) || echo "not known again: $n"; done
	ok "  each is known again, and disconnects" "$odd" ${#names[@]}
	odd=0; for n in "$HOME_" "$(hex HOME)" "$(hex a)" "$(hex b)" "${names[0]}20" "$(hex 'abc')" '' "$(hex h)"; do
		wifi "$n"; network; [[ "$?,$(how)" == 0,up ]] && odd=$((odd + 1)) || echo "not away: $n"; c "$L down" >/dev/null; done
	ok "  no other is taken for one of them: it connects" "$odd" 8
	ok "  none of them ran anything" "$(c 'ls /owned /root/owned 2>/dev/null')" ""
	for odd in 'My Home' '$(touch /owned)' "${HOME_}0" "$(printf %066d 0)" "wifi:$HOME_"; do trust "$odd"; ok "  not in hex, or too long: refused" "$?" 10; done
	trust $(for n in $(seq 257); do printf '%04x ' "$n"; done); ok "  257 of them: refused" "$?,$(said)" "10,too many Wi-Fi names"
	ok "  and what was there still is" "$(c "wc -l < $D/trusted")" ${#names[@]}

	c "$L trust off" >/dev/null; wifi; ok "trust off: nothing left" "$(same)" same
	trust "$HOME_"; network; ok "on a cable: connected, with what the app gave it" "$?,$(page inside.example),$(here)" "0,inside,NET=other VPN=no AWAY=yes "
	wifi "$HOME_"; network; ok "on the trusted Wi-Fi: disconnected" "$?,$(how),$(page outside.example),$(c 'ls /run/vpn-sync-link/status' 2>&1 | grep -c 'No such')" 0,down,outside,1
	profile server.example:51820 | up; network; ok "  Connect there stands" "$?,$(page inside.example)" 0,inside
	wifi "$(hex cafe)"; network; ok "  on another Wi-Fi it stays connected" "$?,$(page inside.example)" 0,inside
	c "$L down" >/dev/null; network; ok "  Disconnect there stands" "$?,$(how)" 0,down
	c 'ip link set eth0 down'; network; ok "  without a network nothing happens" "$?,$(how),$(here)" "0,down,NET= VPN=no AWAY=yes "
	c 'ip link set eth0 up; nmcli connection up cable' >/dev/null; sleep 1; network; ok "  and back on the same one it still stands" "$?,$(how)" 0,down
	wifi ''; network; ok "  until the network is another" "$?,$(page inside.example)" 0,inside

	# the block isn't lifted because a trusted Wi-Fi came
	profile server.example:51820 | up --block; wifi "$HOME_"; look_from_now; network
	ok "with the block, on the trusted Wi-Fi: still connected, and blocked" "$?,$(page inside.example),$(try_out)" 0,inside,
	c "ip link delete vpnsync; rm -f /run/vpn-sync-link/work/acted"; network; ok "  the tunnel gone there: it's put up again" "$?,$(page inside.example)" 0,inside
	ok "  no packet left outside the VPN" "$(look)" ""; docker rm -f $T-look >/dev/null 2>&1
	c "$L down" >/dev/null; network; ok "  Disconnect lifts it, and stands" "$?,$(how),$(page outside.example)" 0,down,outside

	# a cable beside the trusted Wi-Fi, with the first route out; and another VPN
	trust "$HOME_"; c 'ip link add cab0 type veth peer name cab1; ip addr add 172.31.6.1/24 dev cab0; ip link set cab0 up; ip link set cab1 up; ip route add default via 172.31.6.2 metric 10'
	ok "a cable beside the trusted Wi-Fi, used first: that is the network" "$(here)" "NET=other VPN=no AWAY=yes "
	c 'ip route delete default via 172.31.6.2; ip route add default via 172.31.6.2 metric 30000'; ok "  used after it: the Wi-Fi is" "$(here)" "NET=wifi:$HOME_ VPN=no AWAY=yes "
	c 'ip link delete cab0; ip link add wgx type wireguard; ip addr add 10.9.9.2/32 dev wgx; ip link set wgx up; ip route add 0.0.0.0/1 dev wgx; rm -f /run/vpn-sync-link/work/acted'
	wifi "$(hex cafe)"; network; ok "another VPN is up: it isn't pushed out" "$?,$(how),$(here)" "0,down,NET=wifi:$(hex cafe) VPN=yes AWAY=yes "
	c 'ip link delete wgx'

	# NetworkManager says it by itself
	wifi "$HOME_"; again; sleep 2; trust "$HOME_"
	wifi "$(hex cafe)"; again; ok "NetworkManager tells it of another network: connected" "$(until_how up),$(page inside.example)" up,inside || c 'journalctl -b --no-pager | tail -n 30'
	wifi "$HOME_"; again; ok "  of the trusted one: disconnected" "$(until_how down),$(page outside.example)" down,outside
	docker pause $T-out >/dev/null; wifi "$(hex hotel)"; again; sleep 9; ok "  a name that can't be looked up there: not yet" "$(how)" down
	docker unpause $T-out >/dev/null; ok "  and as soon as it can" "$(until_how up)" up
	c "env 'DHCP4_DOMAIN_NAME=\$(touch /owned)' 'BASH_FUNC_timeout%%=() { touch /owned; }' BASH_ENV=/tmp/x ENV=/tmp/x 'CONNECTION_ID=; touch /owned' PATH=/tmp:/usr/bin:/bin /etc/NetworkManager/dispatcher.d/90-vpn-sync-link '\$(touch /owned)' up"
	sleep 2; ok "  what comes with that is no command" "$?,$(c 'ls /owned')" 0,

	# with the computer's start
	c "$L down" >/dev/null; wifi "$(hex train)"; restart_pc; ok "after a restart, on a Wi-Fi that isn't trusted: connected, nobody signed in" "$(until_up),$(here)" "inside,NET=wifi:$(hex train) VPN=no AWAY=yes "
	profile server.example:51820 | up --start; wifi "$HOME_"; restart_pc; sleep 6; ok "  on the trusted one: not, though it's to connect at the start" "$(how),$(page outside.example)" down,outside
	profile server.example:51820 | up --start --block; restart_pc; ok "  with the block: connected there too" "$(until_up),$(page 172.30.88.3)" inside,
	c "$L trust off; $L down" >/dev/null; again; sleep 3; ok "trust off, and disconnected: nothing connects any more" "$(how)" down
	restart_pc; ok "  nor after a restart, and nothing is left" "$(how),$(same)" down,same
	wifi
}
removed() {
	local left=$'/usr/lib/NetworkManager/dispatcher.d/90-vpn-sync-link\n/usr/lib/vpn-sync-link\n/usr/lib/vpn-sync-link/vpn-sync-link\n/usr/share/polkit-1/actions/local.vpnsync.link.policy\n'
	# (the app installs it itself from the .tar.gz, and says so: then `remove` takes it away too)
	if [[ $1 == nm ]]; then trust "$HOME_"; c 'touch /usr/lib/vpn-sync-link/from-archive'; left=''; fi
	profile | up --block --start
	c "$L remove" > "$tmp/o" 2>&1; ok "remove" "$?,$(said)" 0,REMOVED || cat "$tmp/o"
	ok "  nothing is left: files, services, the block, the tunnel, its connection" "$(c 'find / -xdev \( -path /proc -o -path /sys -o -path /repo \) -prune -o \( -name "*vpn-sync*" -o -name "*vpnsync*" \) -print | sort; find /run /tmp -name "*vpn*sync*"; systemctl list-unit-files --no-legend "vpn-sync*"
		nft list ruleset; ip rule show table 4979; ls /sys/class/net; command -v nmcli >/dev/null && nmcli -g NAME connection | grep -vx lo')" "${left}eth0
lo$([[ $1 == nm ]] && printf '\ncable')"
}
who_may() {               # polkit's own answer, for a person at this computer's screen and for the others
	c 'printf "auth required pam_permit.so\naccount required pam_permit.so\nsession required pam_systemd.so\n" > /etc/pam.d/try'
	# at [-E NAME=VALUE…] -- WHAT: in a new session of u's (from a shell: pkexec wants to know who asks)
	at() { local e=(); while [[ $1 != -- ]]; do e+=("$1"); shift; done; shift; docker exec -i $T-pc systemd-run -q --wait --pipe -p PAMName=try -p User=u ${e[@]+"${e[@]}"} bash -c '"$@"; exit $?' - "$@"; }
	screen() { at -E XDG_SEAT=seat0 -E XDG_SESSION_TYPE=x11 -E XDG_SESSION_CLASS=user -- "$@"; }
	profile | screen pkexec $L up > "$tmp/o" 2>&1; ok "at the screen: up without a question" "$?,$(said),$(page inside.example)" "0,UP	nm,inside" || cat "$tmp/o"
	at -- pkexec $L down < /dev/null > "$tmp/o" 2>&1; ok "  in another session (as over SSH): only with an administrator's password" "$?,$(page inside.example)" 127,inside
	docker exec $T-pc runuser -u other -- pkexec $L down < /dev/null > "$tmp/o" 2>&1; ok "  without a session: the same" "$?,$(page inside.example)" 127,inside
	screen pkexec /bin/bash $L down < /dev/null > "$tmp/o" 2>&1; ok "  at the screen, another program: not by this rule" "$?" 127
	screen pkexec $L down < /dev/null > "$tmp/o" 2>&1; ok "  down" "$?,$(said),$(same)" 0,DOWN,same
}

for kind in "$@"; do
	case $kind in nm) backend=nm ;; plain) backend=wg-quick ;; *) echo "nm or plain, not $kind"; exit 1 ;; esac
	echo "======== $kind"
	start_pc "$kind"
	connects $backend
	addresses
	refuses
	halfway $backend
	missing $backend
	block $backend
	containers $backend
	comes_back $backend
	[[ $kind != nm ]] || who_may
	start_up
	if [[ $kind == nm ]]; then trusted; else no_wifi; fi
	removed $backend
done
echo; [[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
