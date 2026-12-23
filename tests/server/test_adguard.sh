#!/usr/bin/env bash
# AdGuard Home with a backup and a restore, for real: the add-on downloads the real program (checked against its
# SHA-256) and runs it in a container with systemd. Settings are changed through AdGuard Home's own API, go into
# a backup, and come back on a fresh server.
#   tests/server/test_adguard.sh [24.04]      (needs docker, and the network: AdGuard Home is downloaded twice)
# (test_tools.sh tests the same backup and restore with a stand-in for AdGuard Home.) WireGuard, which a restore
# wants running, is a stand-in that holds its port; the VPN address is a dummy interface. The filter list and the
# upstream DNS server are small ones in the container itself.
# Everything it makes is called vpnsync-feat-agh-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
T=vpnsync-feat-agh
[[ $# -gt 0 ]] || set -- 24.04
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
tmp=$(mktemp -d)
wipe() { docker rm -f $T-srv >/dev/null 2>&1; docker network rm $T-a >/dev/null 2>&1; }
trap 'wipe; docker rmi -f $T-img >/dev/null 2>&1; rm -rf "$tmp"' EXIT
s() { docker exec -i $T-srv bash -c "$1"; }
boot() { for _ in $(seq 60); do s 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && return; sleep 1; done; }

image() { # image BASE: with systemd and what a VPN Sync server has
	local f="$tmp/img"; rm -rf "$f"; mkdir "$f"
	cat > "$f/Dockerfile" <<D
FROM ubuntu:$1
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl curl procps qrencode iputils-ping ca-certificates tar bind9-dnsutils >/dev/null 2>&1
CMD ["/sbin/init"]
D
	docker build -q -t $T-img "$f" >/dev/null || { echo "FAIL no image for $1"; fails=$((fails + 1)); return 1; }
}

# a server with WireGuard's devices (WireGuard itself isn't running), its address on a dummy interface, a filter
# list to download and an upstream DNS server that answers 192.0.2.77 to everything
start() {
	wipe
	docker network create $T-a >/dev/null
	docker run -d --name $T-srv --privileged --cgroupns private --network $T-a --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" $T-img >/dev/null
	IP=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-a\").IPAddress}}" $T-srv)
	boot
	s "install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons /srv/f
		install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
		echo $IP > /var/lib/vpn-sync/endpoint
		printf '[Interface]\nAddress = 10.66.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
		i=2; for n in phone tablet; do printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P\nAllowedIPs = 10.66.0.%s/32\n# END_PEER %s\n' \$n \$i \$n >> /etc/wireguard/wg0.conf; printf '[Peer]\nEndpoint = $IP:51820\n' > /root/vpn-setup/\$n.conf; i=\$((i+1)); done
		ip link add vpn0 type dummy; ip addr add 10.66.0.1/24 dev vpn0; ip link set vpn0 up
		sysctl -q -w net.ipv4.ip_forward=0
		printf '||blocked.test^\n' > /srv/f/list.txt"
	s 'cat > /etc/systemd/system/wg-quick@.service' <<'U'
[Service]
ExecStart=/usr/bin/python3 -c "import socket, time; s = socket.socket(2, 2); s.bind(('', 51820)); time.sleep(1e9)"
U
	s 'cat > /etc/systemd/system/filters.service' <<'U'
[Service]
ExecStart=/usr/bin/python3 -m http.server 8099 --bind 127.0.0.1 --directory /srv/f
U
	s 'cat > /etc/systemd/system/updns.service' <<'U'
[Service]
ExecStart=/usr/bin/python3 /root/updns.py
U
	s 'cat > /root/updns.py' <<'U'
import socket, struct
s = socket.socket(2, 2); s.bind(("127.0.0.1", 5353))
while True:
    d, a = s.recvfrom(512)
    i = 12
    while d[i]: i += d[i] + 1
    q = d[12:i + 5]; t = struct.unpack(">H", d[i + 1:i + 3])[0]
    r = d[:2] + b"\x81\x80" + d[4:6] + (b"\x00\x01" if t == 1 else b"\x00\x00") + b"\x00\x00\x00\x00" + q
    if t == 1: r += b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04\xc0\x00\x02\x4d"
    s.sendto(r, a)
U
	# api METHOD PATH, with the JSON on stdin: AdGuard Home's own API, with the add-on's login
	s 'cat > /root/api; chmod +x /root/api' <<'U'
#!/bin/bash
read -r u p < /etc/vpn-sync/addons/adguard/login
body=${3:-}
curl -fsS -m 30 -u "$u:${AGH_PASS:-$p}" -X "$1" -H 'Content-Type: application/json' "http://10.66.0.1:$(cat /etc/vpn-sync/addons/adguard/web-port)$2" ${body:+-d "$body"}
U
	s 'systemctl daemon-reload; systemctl start filters updns'
}
api() { docker exec $T-srv /root/api "$1" "$2" "${3:-}" < /dev/null; }
# dig NAME: what AdGuard Home answers on the VPN address (a few tries: it may be starting)
dig() { local r _; for _ in $(seq 12); do r=$(s "dig +short +time=3 +tries=1 @10.66.0.1 $1 A" 2>/dev/null | paste -sd, -); [[ -n "$r" ]] && break; sleep 2; done; echo "$r"; }
restore() { s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; }
A=/etc/vpn-sync/addons/adguard G=/opt/AdGuardHome
# state: what the restored settings are, in a line
state() {
	echo "$(api GET /control/rewrite/list | grep -c '"domain":"home.test"') $(api GET /control/filtering/status | grep -c '"url":"http://127.0.0.1:8099/list.txt"') $(api GET /control/dns_info | grep -c '"upstream_dns":\["127.0.0.1:5353"\]') $(api GET /control/clients | grep -c '"name":"laptop"')"
}

adguard() {
	local k k2 n pass port
	echo "== AdGuard Home on Ubuntu $1"
	image "$1" || return
	start

	# ---- installed
	s 'vpn-addon install adguard' > "$tmp/o" 2>&1; ok "installs (the real download)" "$?,$(grep -c '^INSTALLED=adguard' "$tmp/o")" 0,1; grep -q '^INSTALLED=adguard' "$tmp/o" || tail -n 8 "$tmp/o"
	ok "its service runs, and the VPNs' DNS goes to it" "$(s 'systemctl is-active AdGuardHome vpnsync-adguard-dnat' | paste -sd, -)" active,active
	ok "it answers on the VPN address, and only there" "$(dig example.com | grep -cE '^[0-9.,]+$'),$(s 'ss -Hlun "sport = :53"' | awk '{print $4}' | grep -v '^127.0' | paste -sd, -)" 1,10.66.0.1:53
	port=$(s "cat $A/web-port"); k=$(s "cat $A/login")
	ok "its panel, with the add-on's login" "$(api GET /control/status | grep -c '"running":true'),$(s "AGH_PASS=wrong /root/api GET /control/status 2>&1 | grep -c 401")" 1,1
	ok "(the panel's port, and what the add-on reports)" "$port,$(s 'vpn-addon info adguard' | grep -c "^PANEL=http://10.66.0.1")" 80,1

	ok "no limit of questions a second: Reality and the add-ons all ask from the server itself" "$(s 'grep -c "^  ratelimit: 0$" /opt/AdGuardHome/AdGuardHome.yaml'),$(s "cat $A/names")" 1,10.66.0.1
	ok "  and it has their names" "$(s 'nft list chain inet vpnsync_privacy dns_own' | grep -c 'dnat ip to 10.66.0.1:53')" 2
	api POST /control/dns_config '{"ratelimit":30}' >/dev/null; s 'vpn-privacy sync'; ok "  a limit its owner sets stays, and they don't get them" "$(s 'grep -c "^  ratelimit: 30$" /opt/AdGuardHome/AdGuardHome.yaml'),$(s 'nft list chain inet vpnsync_privacy dns_own 2>/dev/null' | grep -c dnat)" 1,0
	api POST /control/dns_config '{"ratelimit":0}' >/dev/null

	# ---- settings, through its own API
	api POST /control/filtering/add_url '{"name":"mine","url":"http://127.0.0.1:8099/list.txt","whitelist":false}' >/dev/null
	api POST /control/rewrite/add '{"domain":"home.test","answer":"192.0.2.55"}' >/dev/null
	api POST /control/filtering/set_rules '{"rules":["||custom.test^"]}' >/dev/null
	api POST /control/dns_config '{"upstream_dns":["127.0.0.1:5353"],"blocking_mode":"custom_ip","blocking_ipv4":"192.0.2.99","blocking_ipv6":"::1"}' >/dev/null
	api POST /control/clients/add '{"name":"laptop","ids":["10.66.0.9"],"use_global_settings":true,"filtering_enabled":true,"tags":[],"upstreams":[]}' >/dev/null
	ok "set" "$(state)" "1 1 1 1"
	ok "a rewrite, an upstream, a list and a rule at work" "$(dig home.test),$(dig up.test),$(dig blocked.test),$(dig custom.test)" 192.0.2.55,192.0.2.77,192.0.2.99,192.0.2.99
	# ---- the backup
	s 'vpn-backup create > /root/b.tgz'; docker cp -q $T-srv:/root/b.tgz "$tmp/b.tgz"
	ok "it's in the backup" "$(tar xzOf "$tmp/b.tgz" manifest | grep -E '^(format|addon adguard) ' | paste -sd, -)" "format 2,addon adguard 0 10.66.0.1"
	ok "its settings, login and port, and not its statistics and query log" "$(tar tzf "$tmp/b.tgz" | grep '^addons/adguard/.' | sort | paste -sd, -)" "addons/adguard/AdGuardHome.yaml,addons/adguard/login,addons/adguard/web-port"
	ok "the settings are in it" "$(tar xzOf "$tmp/b.tgz" addons/adguard/AdGuardHome.yaml | grep -cE 'home.test|127.0.0.1:5353|8099/list.txt|\|\|custom.test|laptop')" 5
	ok "the login is in it" "$(tar xzOf "$tmp/b.tgz" addons/adguard/login)" "$k"
	ok "only root reads what's secret (here)" "$(s "stat -c %a $A $A/login $A/web-port $G/AdGuardHome.yaml | paste -sd, -")" 700,600,600,600

	# ---- a fresh server: the restore installs AdGuard Home
	start; docker cp -q "$tmp/b.tgz" $T-srv:/root/b.tgz
	restore; ok "a fresh server: restored" "$?,$(grep -c '^RESTORED=' "$tmp/o"),$(grep -c '^AdGuard Home: restored$' "$tmp/o")" 0,1,1
	ok "(it's AdGuard Home, running)" "$(s 'systemctl is-active AdGuardHome vpnsync-adguard-dnat' | paste -sd, -)" active,active
	ok "the same login, in the same place" "$(s "cat $A/login"),$(api GET /control/status | grep -c '"running":true'),$(s "AGH_PASS=wrong /root/api GET /control/status 2>&1 | grep -c 401")" "$k,1,1"
	ok "the same settings" "$(state)" "1 1 1 1"
	ok "  and no limit of questions a second" "$(s 'vpn-privacy sync; grep -c "^  ratelimit: 0$" /opt/AdGuardHome/AdGuardHome.yaml')" 1
	ok "and it answers: the rewrite, the upstream, the custom rule" "$(dig home.test),$(dig up.test),$(dig custom.test)" 192.0.2.55,192.0.2.77,192.0.2.99
	ok "only root reads what's secret (restored)" "$(s "stat -c %a $A $A/login $A/web-port $G/AdGuardHome.yaml | paste -sd, -")" 700,600,600,600
	# (the lists' contents aren't in a backup: AdGuard Home downloads them again. How soon it does is its own matter and not checked,
	# only said, so that a run shows it)
	k2=no; for n in $(seq 0 5 90); do [[ $(s 'dig +short +time=2 +tries=1 @10.66.0.1 blocked.test A' 2>/dev/null) == 192.0.2.99 ]] && { k2=$n; break; }; sleep 5; done
	echo "     (the restored list blocks again: $([[ $k2 == no ]] && echo "not within 90 s" || echo "after about $k2 s"))"

	# ---- over a server that has AdGuard Home with settings of its own
	api POST /control/rewrite/delete '{"domain":"home.test","answer":"192.0.2.55"}' >/dev/null; api POST /control/rewrite/add '{"domain":"other.test","answer":"192.0.2.66"}' >/dev/null
	ok "(other settings here)" "$(dig home.test),$(dig other.test)" 192.0.2.77,192.0.2.66
	restore; ok "over AdGuard Home with its own settings: restored" "$?,$(grep -c '^AdGuard Home: restored$' "$tmp/o")" 0,1
	ok "the backup's settings are back, the others gone" "$(state),$(dig home.test),$(dig other.test)" "1 1 1 1,192.0.2.55,192.0.2.77"
	restore; ok "again, over itself" "$?,$(grep -c '^AdGuard Home: restored$' "$tmp/o"),$(state),$(dig home.test)" 0,1,"1 1 1 1",192.0.2.55
	ok "(login and files)" "$(s "cat $A/login"),$(s "stat -c %a $A/login $A/web-port $G/AdGuardHome.yaml | paste -sd, -")" "$k,600,600,600"

	# ---- settings it refuses: it keeps its own, and the restore says so
	mkdir "$tmp/m"; COPYFILE_DISABLE=1 tar xzf "$tmp/b.tgz" -C "$tmp/m"; printf 'dns: [\n' > "$tmp/m/addons/adguard/AdGuardHome.yaml"
	( cd "$tmp/m" && COPYFILE_DISABLE=1 tar czf ../bad.tgz manifest $(ls | grep -v manifest) ); docker cp -q "$tmp/bad.tgz" $T-srv:/root/bad.tgz
	api POST /control/rewrite/add '{"domain":"mine.test","answer":"192.0.2.88"}' >/dev/null; k=$(s "cat $G/AdGuardHome.yaml $A/login $A/web-port | sha256sum")
	s "vpn-backup restore --ip $IP < /root/bad.tgz" > "$tmp/o" 2>&1; ok "settings it refuses: the restore says so" "$?,$(grep -c "^! AdGuard Home didn't answer with the backup's settings; it keeps the ones it had here" "$tmp/o")" 0,1; grep -q "^! AdGuard Home didn.t answer" "$tmp/o" || tail -n 8 "$tmp/o"
	ok "it runs with its own, and answers" "$(s 'systemctl is-active AdGuardHome'),$(dig mine.test),$(dig home.test),$(dig example.com | grep -cE '^[0-9.,]+$')" "active,192.0.2.88,192.0.2.55,1"
	ok "its files are as they were" "$(s "cat $G/AdGuardHome.yaml $A/login $A/web-port | sha256sum")" "$k"
	ok "(and the same login works)" "$(api GET /control/status | grep -c '"running":true')" 1
}

for t in "$@"; do adguard "$t"; done
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
