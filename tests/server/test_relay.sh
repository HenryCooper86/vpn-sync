#!/usr/bin/env bash
# Tests for two servers in a row (vpn-relay), in throwaway containers with systemd:
#   tests/server/test_relay.sh [debian:12] [ubuntu:24.04] [almalinux:9] [almalinux:9+firewalld] …      (needs docker)
# For real: two servers and a device that calls the first over WireGuard and comes out of the second, which sees nothing
# but the first. (Nyr's installer is stood in for: what it does for a new device, without its questions.) Everything is
# called vpnsync-relay-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
[[ $# -gt 0 ]] || set -- debian:12 ubuntu:24.04 almalinux:9 almalinux:9+firewalld
T=vpnsync-relay-$$; tmp=$(mktemp -d)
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
	debian*|ubuntu*) get='export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 procps wireguard-tools qrencode conntrack curl util-linux ca-certificates' ;;
	*) get='dnf install -y -q epel-release; dnf install -y -q systemd iproute iptables-nft python3 procps-ng wireguard-tools qrencode conntrack-tools firewalld util-linux findutils hostname; systemctl disable firewalld' ;;
	esac
	mkdir "$tmp/$1"; printf 'FROM %s\nRUN (%s) >/dev/null 2>&1; command -v wg && command -v conntrack && command -v qrencode\nCMD ["/sbin/init"]\n' "$2" "$get" > "$tmp/$1/Dockerfile"
	docker build -q -t "$1" "$tmp/$1" >/dev/null || { echo "FAIL no image for $2"; return 1; }
}
cat > "$tmp/server.sh" <<'P'
# a server: its tools, WireGuard with Nyr's marks, and a stand-in for what its installer does for a new device
set -u; umask 077; me=$1 net=$2
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync/usage /root/vpn-setup /etc/wireguard /etc/vpn-sync
install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/bin/* /usr/local/sbin/
wg genkey > /etc/wireguard/s.k; printf '[Interface]\nAddress = %s.1/24\nPrivateKey = %s\nListenPort = 51820\n' "$net" "$(cat /etc/wireguard/s.k)" > /etc/wireguard/wg0.conf
printf '#!/bin/bash\n' > /root/vpn-setup/wireguard-install.sh; echo "$me" > /var/lib/vpn-sync/endpoint
cat > /usr/local/lib/vpn-sync/nyr-addclient.exp <<Q
#!/bin/bash
umask 077; n=\$(( \$(grep -c '^# BEGIN_PEER' /etc/wireguard/wg0.conf) + 2 )); k=\$(wg genkey); p=\$(wg pubkey <<< "\$k")
printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = %s\nAllowedIPs = $net.%s/32\n# END_PEER %s\n' "\$2" "\$p" \$n "\$2" >> /etc/wireguard/wg0.conf
wg set wg0 peer "\$p" allowed-ips $net.\$n/32
printf '[Interface]\nAddress = $net.%s/24\nPrivateKey = %s\n\n[Peer]\nPublicKey = %s\nAllowedIPs = 0.0.0.0/0\nEndpoint = $me:51820\nPersistentKeepalive = 25\n' \$n "\$k" "\$(wg show wg0 public-key)" > /root/vpn-setup/\$2.conf
Q
cat > /usr/local/lib/vpn-sync/STANDIN <<'Q'
#!/bin/bash
p=$(awk -v n="$2" '$0=="# BEGIN_PEER " n { on=1 } on && /^PublicKey/ { print $3; exit }' /etc/wireguard/wg0.conf)
sed -i "/^# BEGIN_PEER $2\$/,/^# END_PEER $2\$/d" /etc/wireguard/wg0.conf; wg set wg0 peer "$p" remove; rm -f "/root/vpn-setup/$2.conf"
Q
mv /usr/local/lib/vpn-sync/STANDIN /usr/local/lib/vpn-sync/nyr-remove.exp
printf '#!/bin/sh\n' > /usr/local/bin/expect          # (the stand-ins need none)
chmod 755 /usr/local/lib/vpn-sync/nyr-*.exp /usr/local/bin/expect
sed -i "s/^new_ip=.*//; s/new_ip=\$(detect_ip) ||.*/new_ip=$me/" /usr/local/sbin/vpn-endpoint-sync          # (its address, without asking the internet)
systemctl enable --now wg-quick@wg0 >/dev/null 2>&1
sysctl -qw net.ipv4.ip_forward=1; iptables -P FORWARD DROP
iptables -t nat -A POSTROUTING -s $net.0/24 ! -d $net.0/24 -j SNAT --to "$me"; iptables -I FORWARD -s $net.0/24 -j ACCEPT; iptables -I FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
P
cat > "$tmp/web.py" <<'P'
import http.server as h
class H(h.BaseHTTPRequestHandler):
    def do_GET(s): b = s.client_address[0].encode(); s.send_response(200); s.send_header("Content-Length", str(len(b))); s.end_headers(); s.wfile.write(b)
    def log_message(s, *a): pass
h.HTTPServer(("", 80), H).serve_forever()
P
bad=0
run() { # run SYSTEM
	local img ip_a ip_b ip_c ip_w x s=$T-${1//[^a-z0-9]/}
	img=$s-img; image "$img" "$1" || { bad=1; return; }
	ok() { if [[ "$2" == "$3" ]]; then echo "ok   $sys: $1"; else echo "FAIL $sys: $1"; echo "     got: $2"; echo "     not: $3"; bad=1; fi; }
	local sys=$1
	docker network create "$s" >/dev/null || { bad=1; return; }
	for x in a b c w d; do docker run -d --privileged --name "$s-$x" --hostname "$x" --network "$s" -v "$PWD:/repo:ro" -v "$tmp:/w:ro" "$img" >/dev/null; done
	at() { docker exec "$s-$1" bash -c "$2" 2>&1; }
	ip() { docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$s-$1"; }
	ip_a=$(ip a) ip_b=$(ip b) ip_c=$(ip c) ip_w=$(ip w)
	for x in a b c w d; do for _ in 1 2 3 4 5 6 7 8 9 10; do [[ "$(at $x 'systemctl is-system-running')" =~ running|degraded ]] && break; sleep 1; done; done
	at a "bash /w/server.sh $ip_a 10.7.1"; at b "bash /w/server.sh $ip_b 10.7.2"; at c "bash /w/server.sh $ip_c 10.7.3"
	[[ -z "${FIREWALLD:-}" ]] || at a 'systemctl start firewalld'
	docker exec -d "$s-w" python3 /w/web.py
	at a 'vpn-add-client phone' >/dev/null; at b 'vpn-add-client laptop' >/dev/null
	dial() { # dial PROFILE-SERVER NAME: the device takes the profile it has there now; prints the address the website sees
		docker exec "$s-$1" cat "/root/vpn-setup/$2.conf" | docker exec -i "$s-d" bash -c 'umask 077; cat > /etc/wireguard/w.conf; wg-quick down w >/dev/null 2>&1; sed -i "s#0.0.0.0/0#'"$ip_w"'/32#" /etc/wireguard/w.conf; wg-quick up w >/dev/null 2>&1; curl -s -m 8 http://'"$ip_w"'/ || echo nothing'
	}
	again() { at d "curl -s -m 8 http://$ip_w/ || echo nothing"; }
	# (the fixture's own rules for its devices are plain iptables, which firewalld goes over)
	[[ -n "${FIREWALLD:-}" ]] || ok "a device of the first server comes out there" "$(dial a phone)" "$ip_a"
	ok "where the second one is" "$(at b 'vpn-relay where')" "WHERE	$ip_b	51820"
	ok "the first one passes it on" "$(at a "vpn-relay pass phone Frankfurt $ip_b 51820")" "PASS	51841	$ip_a
RELAY	51841	$ip_b	51820	Frankfurt
FIRST	phone	Frankfurt"
	ok "the port is in the server's list, for the provider's firewall" "$(at a 'vpn-status | grep relay')" "PORT	relay	udp	51841"
	ok "the second one makes the device" "$(at b "vpn-relay via phone Tokyo $ip_a 51841")" "SECOND	phone	Tokyo	$ip_a	51841	1	0"
	ok "it comes out of the second" "$(dial b phone)" "$ip_b"
	ok "which sees the first one, not the device" "$(at b "wg show wg0 endpoints | grep -v none | cut -f2 | cut -d: -f1 | sort -u")" "$ip_a"
	ok "and says when it was there" "$(at b 'vpn-relay status' | awk -F'\t' -v now="$(date +%s)" '{ print ($7 > now - 100) }')" 1
	ok "its profile calls the first" "$(at b 'grep ^Endpoint /root/vpn-setup/phone.conf')" "Endpoint = $ip_a:51841"
	at b 'vpn-endpoint-sync' >/dev/null
	ok "also after the server looked at its own address" "$(at b 'cat /root/vpn-setup/{phone,laptop}.conf | grep ^Endpoint' | paste -sd' ' -)" "Endpoint = $ip_a:51841 Endpoint = $ip_b:51820"
	ok "a second device on the same way" "$(at a "vpn-relay pass tv Frankfurt $ip_b 51820" | head -n 1)" "PASS	51841	$ip_a"
	ok "one that's there already keeps what it has" "$(at b "vpn-relay via laptop Tokyo $ip_a 51841" | grep laptop)" "SECOND	laptop	Tokyo	$ip_a	51841	0	0"
	ok "a third server has a port of its own" "$(at a "vpn-relay pass tv Osaka $ip_c 51820" | head -n 1)" "PASS	51842	$ip_a"
	ok "nobody goes to a server without a device" "$(at a 'vpn-relay unpass tv' | paste -sd'|' -)" "RELAY	51841	$ip_b	51820	Frankfurt|FIRST	phone	Frankfurt"
	ok "new keys: still through both" "$(at b 'vpn-rekey phone' | tail -n 1),$(at b 'grep ^Endpoint /root/vpn-setup/phone.conf'),$(dial b phone)" "REKEYED=phone,Endpoint = $ip_a:51841,$ip_b"
	at b 'vpn-set-port wireguard 51900' >/dev/null
	ok "the second one's port changed: nothing gets there" "$(again),$(at b 'grep ^Endpoint /root/vpn-setup/phone.conf')" "nothing,Endpoint = $ip_a:51841"
	ok "until the first one knows, with the device's profile as it is" "$(at a "vpn-relay pass phone Frankfurt $ip_b 51900" | head -n 1),$(sleep 6; again)" "PASS	51841	$ip_a,$ip_b"
	at a 'iptables -t nat -F PREROUTING; iptables -F FORWARD; vpn-relay sync' >/dev/null
	[[ -n "${FIREWALLD:-}" ]] || ok "rules that something took away come back" "$(at a 'conntrack -F' >/dev/null; sleep 1; again)" "$ip_b"
	# the first one starts again
	docker restart -t 5 "$s-a" >/dev/null; ip_was=$ip_a; for _ in 1 2 3 4 5 6 7 8 9 10; do at a 'systemctl is-active vpnsync-relay' | grep -qx active && break; sleep 1; done
	ok "after a restart it goes on" "$([[ "$(ip a)" == "$ip_was" ]] && dial b phone)" "$ip_b"
	ok "a backup has it" "$(at a 'vpn-backup create | tar tz | grep relay | sort | paste -sd" "'),$(at b 'vpn-backup create | tar tz | grep relay | paste -sd" "')" "relay/ relay/first.tsv relay/out.tsv,relay/ relay/second.tsv"
	at a "vpn-relay pass tv Frankfurt $ip_b 51900" >/dev/null; ok "the second server by a new name: the same port, for both devices" "$(at a "vpn-relay pass phone Main $ip_b 51900" | grep -E '^(PASS|RELAY|FIRST)' | tr '\t' ' ' | paste -sd, -)" "PASS 51841 $ip_a,RELAY 51841 $ip_b 51900 Main,FIRST phone Main,FIRST tv Main"
	at a "vpn-relay pass phone Frankfurt $ip_b 51900; vpn-relay unpass tv" >/dev/null
	at b 'mkdir /tmp/k; vpn-relay save /tmp/k; vpn-relay off; vpn-relay restore /tmp/k/relay' >/dev/null
	ok "saved, off and put back" "$(at b 'vpn-relay status | cut -f2-5 | paste -sd" "; grep ^Endpoint /root/vpn-setup/phone.conf')" "laptop	Tokyo	$ip_a	51841 phone	Tokyo	$ip_a	51841
Endpoint = $ip_a:51841"
	ok "not to itself" "$(at a "vpn-relay pass phone Tokyo $ip_a 51820"; echo $?)" "vpn-relay: that's this server itself; the second one has to be another
65"
	for x in "pass phone 'a b' $ip_b 51820" "pass phone Frankfurt '\$(id)' 51820" "pass phone Frankfurt $ip_b 0" "pass 'x;y' Frankfurt $ip_b 51820" "via phone Tokyo $ip_a" "unvia"; do
		at a "vpn-relay $x" >/dev/null; ok "refused: $x" "$(docker exec "$s-a" bash -c "vpn-relay $x" >/dev/null 2>&1; echo $?)" 64
	done
	ok "what was there is as it was" "$(at a 'vpn-relay status | paste -sd"|"')" "RELAY	51841	$ip_b	51900	Frankfurt|FIRST	phone	Frankfurt"
	ok "off: the device made for it goes, the other is direct again" "$(at b 'vpn-relay unvia phone laptop; ls /root/vpn-setup/*.conf; grep ^Endpoint /root/vpn-setup/laptop.conf')" "HERE	laptop
/root/vpn-setup/laptop.conf
Endpoint = $ip_b:51900"
	ok "and nothing is passed on any more" "$(at a "vpn-relay unpass phone; systemctl is-active vpnsync-relay; vpn-status | grep -c relay; iptables-save | grep -c $ip_b" | paste -sd, -)" "inactive,0,0"
	at a "vpn-add-client late >/dev/null; vpn-relay pass late Frankfurt $ip_b 51900 >/dev/null; vpn-remove-client late 2>&1 | true; sleep 1" >/dev/null 2>&1
	ok "nobody there to hear it: it still goes through to the end" "$(at a 'vpn-relay status; ls /root/vpn-setup/late.conf 2>/dev/null; vpn-relay settled late')" "LEFT	late	Frankfurt	$ip_b"
	ok "a removed device goes from the list; where it may still get in is kept" "$(at a "vpn-relay pass phone Frankfurt $ip_b 51900 >/dev/null; vpn-remove-client phone >/dev/null; vpn-relay status")" "LEFT	phone	Frankfurt	$ip_b"
	ok "also when it's removed again, and in a backup" "$(at a 'vpn-remove-client phone >/dev/null 2>&1; vpn-relay forget phone; vpn-relay status | grep -c ^LEFT; vpn-backup create | tar tz | grep -c relay/left.tsv' | paste -sd, -)" 1,1
	ok "a new one of that name doesn't go there beside the old one, but elsewhere it may" "$(at a "vpn-relay pass phone Frankfurt $ip_b 51900 >/dev/null 2>&1; echo \$?; vpn-relay status | cut -f1 | paste -sd, -" | paste -sd: -)" 65:LEFT
	ok "until it's settled" "$(at a 'vpn-relay settled tv; vpn-relay status | grep -c ^LEFT; vpn-relay settled phone; vpn-relay status')" 1
	at a "vpn-relay pass tv Frankfurt $ip_b 51900; vpn-relay off" >/dev/null
	ok "all off: nothing left" "$(at a "ls -d /etc/vpn-sync/relay /etc/systemd/system/*relay* 2>/dev/null | wc -l; iptables-save | grep -c $ip_b" | paste -sd, -)" "0,0"
	for x in a b c w d; do docker rm -f "$s-$x" >/dev/null 2>&1; done; docker network rm "$s" >/dev/null 2>&1
}
for i in "$@"; do
	FIREWALLD=""; [[ "$i" != *+firewalld ]] || FIREWALLD=1
	run "${i%+firewalld}"
done
[[ $bad -eq 0 ]] && echo "all passed" || { echo "some failed"; exit 1; }
