#!/usr/bin/env bash
# Tests for IPv6 as a second way in (vpn-ipv6), in a throwaway container with a made-up server:
#   tests/server/test_ipv6.sh            (needs docker)
# The server's addresses (ip), what listens (ss), the services (systemctl), DuckDNS, Cloudflare and the address
# checks are stand-ins: nothing is asked of the internet but Debian's packages.
#   tests/server/test_ipv6.sh --real     (needs docker, GitHub and www.microsoft.com)
# For real: install.sh with Nyr's OpenVPN and WireGuard, and Reality, on a server with an IPv6 address on a Docker
# network (2001:db8:77::/64); a client there reaches a web server only the server reaches, through each VPN over
# IPv6 (and still over IPv4), a paused device doesn't, and off leaves OpenVPN's settings as they were. The address
# check is a web server on the client that says where a request came from. Everything is called vpnsync-ipv6r-*.
set -euo pipefail
if [[ "${1:-}" == --real ]]; then
	set +e
	cd "$(dirname "$0")/../.." || exit 1
	T=vpnsync-ipv6r S4=172.30.77.2 S6=2001:db8:77::2 C6=2001:db8:77::3 WEB=11.22.33.4
	fails=0
	ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); return 1; fi; }
	s() { docker exec -i $T-srv bash -c "$1"; }
	c() { docker exec -i $T-cli bash -c "$1"; }
	wipe() { docker rm -f $T-srv $T-cli $T-web >/dev/null 2>&1; docker network rm $T-a $T-b >/dev/null 2>&1; }
	tmp=$(mktemp -d)
	trap 'wipe; docker rmi -f $T-img >/dev/null 2>&1; rm -rf "$tmp"' EXIT
	wipe
	printf 'FROM debian:12\nENV DEBIAN_FRONTEND=noninteractive\nRUN apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl curl procps qrencode ca-certificates unzip tzdata openvpn wireguard-tools expect >/dev/null 2>&1\nCMD ["/sbin/init"]\n' \
		| docker build -q -t $T-img - >/dev/null || { echo "FAIL no image"; exit 1; }
	docker network create --ipv6 --subnet 2001:db8:77::/64 --subnet 172.30.77.0/24 $T-a >/dev/null || { echo "FAIL Docker made no network with IPv6"; exit 1; }
	docker network create --internal --subnet 11.22.33.0/24 $T-b >/dev/null          # (an address that isn't private: Reality blocks those)
	docker run -d --name $T-srv --privileged --cgroupns private --network $T-a --ip $S4 --ip6 $S6 --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" $T-img >/dev/null
	docker run -d --name $T-cli --privileged --network $T-a --ip 172.30.77.3 --ip6 $C6 $T-img sleep 100000 >/dev/null
	docker run -d --name $T-web --network $T-b --ip $WEB $T-img bash -c 'mkdir /w; echo hello > /w/hi; exec python3 -m http.server -d /w 8000' >/dev/null
	for _ in $(seq 30); do s 'systemctl is-system-running 2>/dev/null | grep -qE "running|degraded"' && break; sleep 1; done
	# the address check: where a request came from
	c 'cat > /echo.py <<"P"
import http.server as h, socket
class H(h.BaseHTTPRequestHandler):
    def do_GET(s): s.send_response(200); s.end_headers(); s.wfile.write(s.client_address[0].encode())
class S(h.HTTPServer): address_family = socket.AF_INET6
S(("::", 8080), H).serve_forever()
P'
	docker exec -d $T-cli python3 /echo.py
	wg=0; s 'ip link add vpnsync-t type wireguard 2>/dev/null && ip link del vpnsync-t' && wg=1
	# (nobody outside is asked for its IPv4 address)
	printf '#!/bin/bash\ncase "$*" in *checkip*|*api.ipify*|*no-ip*) echo %s ;; *) exec /usr/bin/curl "$@" ;; esac\n' $S4 > "$tmp/curl"
	docker cp -q "$tmp/curl" $T-srv:/usr/local/bin/curl
	s "chmod 755 /usr/local/bin/curl; rm -f /run/nologin; mkdir -p /dev/net; [[ -c /dev/net/tun ]] || mknod /dev/net/tun c 10 200
		cd /repo/server && bash install.sh --public-ip $S4 --openvpn-proto udp --openvpn-port 1194 --wireguard-port 51820 --client phone $([[ $wg == 1 ]] || echo --no-wireguard)" > "$tmp/setup" 2>&1
	ok "installed" "$(tail -1 "$tmp/setup")" SETUP_OK || tail -20 "$tmp/setup"
	docker network connect $T-b $T-srv          # (after: Nyr's installer would ask which IPv4 address)
	# (Nyr's rules send a device's traffic out as the server's public address, which the web server has no way back to)
	s 'iptables -t nat -I POSTROUTING -d 11.22.33.0/24 -j MASQUERADE'
	s 'vpn-reality install --port 8443' > "$tmp/o" 2>&1; ok "Reality installed" "$?" 0 || cat "$tmp/o"
	s 'cp /etc/openvpn/server/server.conf /root/server.conf.before'
	v6() { s ". /usr/local/lib/vpn-sync/common.sh; listens_over $1 $2 6 && echo yes || echo no"; }
	ok "before: OpenVPN on IPv4 only" "$(v6 udp 1194)" no

	s "VPN_IPV6_CHECK=http://[$C6]:8080/ vpn-ipv6 on" > "$tmp/o" 2>&1
	ok "on" "$?,$(tail -1 "$tmp/o" | cut -f1-3)" "0,IPV6	on	$S6" || cat "$tmp/o"
	ok "  OpenVPN, Xray$([[ $wg == 1 ]] && echo ", WireGuard") listen on IPv6" "$(v6 udp 1194) $(v6 tcp 8443)$([[ $wg == 1 ]] && echo " $(v6 udp 51820)")" "yes yes$([[ $wg == 1 ]] && echo " yes")"
	ok "  the firewall lets them in over IPv6" "$(s 'ip6tables -S INPUT' | grep -c 'dport 1194 -j ACCEPT')" 1
	# the profile's IPv6 address only (its IPv4 one first, below)
	s 'cat /root/vpn-setup/phone.ovpn' > "$tmp/phone.ovpn"
	awk '/^# vpn-sync: IPv6$/ {six = 1; next} /^remote / && !six {next} {print} six && /^remote / {six = 0}' "$tmp/phone.ovpn" > "$tmp/six.ovpn"
	ok "  the profile has it" "$(grep -c "^remote $S6 1194" "$tmp/six.ovpn")" 1
	through() { c "curl -s -m 8 http://$WEB:8000/hi"; }
	ovpn() { # ovpn PROFILE: connected through it
		c 'pkill openvpn; sleep 1; rm -f /o.log'; docker cp -q "$1" $T-cli:/p.ovpn
		c 'openvpn --config /p.ovpn --daemon --log /o.log'
		for _ in $(seq 30); do c 'grep -q "Initialization Sequence Completed" /o.log' && return 0; sleep 1; done; c 'tail -5 /o.log'; return 1
	}
	ovpn "$tmp/six.ovpn"; ok "OpenVPN over IPv6" "$?,$(through),$(c 'grep -q "link remote: \[AF_INET6\]'$S6'" /o.log && echo 6')" "0,hello,6"
	# (a device that connects for the first time has its VPN address in OpenVPN's list, which is written once a minute)
	for _ in $(seq 75); do s 'grep -q "^CLIENT_LIST,phone," /run/openvpn-server/status-server.log 2>/dev/null' && break; sleep 1; done
	s 'vpn-usage pause phone' >/dev/null 2>&1; sleep 1
	ok "  a paused device stays paused" "$(through)" ""
	s 'vpn-usage resume phone' >/dev/null 2>&1; sleep 1; ok "  and resumed, it goes on" "$(through)" hello
	ovpn "$tmp/phone.ovpn"; ok "  over IPv4 still (the first address)" "$?,$(through),$(c 'grep -q "link remote: \[AF_INET\]'$S4'" /o.log && echo 4')" "0,hello,4"
	c 'pkill openvpn'
	if [[ $wg == 1 ]]; then
		# (without DNS: wg-quick would want resolvconf)
		s 'cat /root/vpn-setup/phone.conf' | sed "/^DNS/d; s/^Endpoint = .*:/Endpoint = [$S6]:/" > "$tmp/wg0.conf"
		docker cp -q "$tmp/wg0.conf" $T-cli:/etc/wireguard/wg0.conf; c 'wg-quick up wg0' >/dev/null 2>&1
		ok "WireGuard over IPv6" "$(through)" hello
		s 'vpn-usage pause phone' >/dev/null 2>&1; sleep 1; ok "  paused" "$(through)" ""; s 'vpn-usage resume phone' >/dev/null 2>&1
		c 'wg-quick down wg0' >/dev/null 2>&1
	fi
	docker cp -q $T-srv:/usr/local/bin/xray "$tmp/xray" && docker cp -q "$tmp/xray" $T-cli:/usr/local/bin/xray
	s 'cat /root/vpn-setup/reality/phone.txt' | python3 -c '
import json, sys, urllib.parse as u
l = u.urlparse(sys.stdin.read().strip()); q = dict(u.parse_qsl(l.query))
st = {"network": "tcp", "security": "reality", "realitySettings": {"serverName": q["sni"], "fingerprint": q["fp"], "publicKey": q["pbk"], "shortId": q["sid"]}}
print(json.dumps({"inbounds": [{"listen": "127.0.0.1", "port": 1080, "protocol": "socks"}], "outbounds": [{"protocol": "vless",
    "settings": {"vnext": [{"address": sys.argv[1], "port": l.port, "users": [{"id": l.username, "encryption": "none", "flow": q.get("flow", "")}]}]}, "streamSettings": st}]}))' "$S6" > "$tmp/x.json"
	docker cp -q "$tmp/x.json" $T-cli:/x.json; docker exec -d $T-cli /usr/local/bin/xray run -c /x.json; sleep 2
	ok "VLESS + Reality over IPv6" "$(c "curl -s -m 15 -x socks5h://127.0.0.1:1080 http://$WEB:8000/hi")" hello

	s 'vpn-ipv6 off' > "$tmp/o" 2>&1; ok "off" "$?,$(tail -1 "$tmp/o" | cut -f1-2)" "0,IPV6	off" || cat "$tmp/o"
	ok "  OpenVPN's settings as they were" "$(s 'cmp /etc/openvpn/server/server.conf /root/server.conf.before && echo same')" same
	ok "  on IPv4 only again" "$(v6 udp 1194),$(s 'ip6tables -S INPUT' | grep -c 'dport 1194 -j ACCEPT')" "no,0"
	ok "  and the profiles" "$(s 'grep -c "vpn-sync: IPv6" /root/vpn-setup/phone.ovpn')" 0
	echo; [[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
	exit
fi
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/../.."
	exec docker run --rm --name vpnsync-ipv6 -v "$PWD:/repo:ro" debian:12 bash -c \
		'(apt-get update && apt-get install -y python3 iproute2 openssl procps) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/server/test_ipv6.sh --inside'
fi
set +e
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
bin() { cat > "/usr/local/bin/$1"; chmod +x "/usr/local/bin/$1"; }
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons
cp /repo/server/lib/* /usr/local/lib/vpn-sync/; cp /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
L=/usr/local/lib/vpn-sync P=/root/vpn-setup O=/etc/openvpn/server PKI=/etc/openvpn/server/easy-rsa/pki A=/etc/vpn-sync/addons X=/usr/local/etc/xray
TOK=0123456789abcdef-TOKEN-fedcba9876543210
: > /run/calls; : > /run/updates; : > /run/fail
fw6rules() { grep -c "^filter INPUT\|^nat " /run/ip6rules; }          # (the rules this tool puts in)
# a reader of the tools' output that goes away (an SSH session that drops): at the call or request /run/killat names
bin dropreader <<'X'
#!/bin/bash
[ -s /run/killat ] && [ "$1" = "$(cat /run/killat)" ] || exit 0
while [ ! -s /run/reader ]; do sleep 0.1; done
kill "$(cat /run/reader)"; while kill -0 "$(cat /run/reader)" 2>/dev/null; do sleep 0.1; done
: > /run/killat
X
bin systemctl <<'X'
#!/bin/bash
echo "$*" >> /run/calls
case "$*" in *firewalld*|is-active*) exit 3 ;; esac
dropreader "$*"
for u in $(cat /run/fail); do [[ "$*" == "restart $u" ]] && exit 1; done
# the firewall's unit, as systemd runs it: its ExecStart lines, and when one fails (or it stops) its ExecStopPost lines;
# a unit that failed isn't stopped again by disable --now (/run/nopost: and its ExecStopPost lines didn't run either)
U=/etc/systemd/system/vpn-ipv6-iptables.service
stopposts() { while IFS= read -r l; do c=${l#*=}; c=${c#-}; $c; done < <(grep '^ExecStop' $U); }
case "$*" in
"enable --now vpn-ipv6-iptables.service")
	while IFS= read -r l; do c=${l#ExecStart=}; $c || { [ -e /run/nopost ] || stopposts >/dev/null 2>&1; echo failed > /run/unit-state; exit 1; }; done < <(grep '^ExecStart' $U)
	echo active > /run/unit-state ;;
"disable --now vpn-ipv6-iptables.service") [ "$(cat /run/unit-state 2>/dev/null)" = active ] && stopposts >/dev/null 2>&1; echo > /run/unit-state ;;
esac
exit 0
X
# this server's IPv6 addresses (/run/ip6, a line each; the first is the one it sends from) and none else
bin ip <<'X'
#!/bin/bash
case "$*" in
"-6 route get "*) a=$(head -n 1 /run/ip6 2>/dev/null); [ -n "$a" ] || { echo "RTNETLINK answers: Network is unreachable" >&2; exit 2; }
	echo "2001:4860:4860::8888 from :: via fe80::1 dev eth0 proto ra src $a metric 1024 pref medium" ;;
"-6 -o addr show scope global") n=0; while read -r a; do [ -n "$a" ] && echo "2: eth0    inet6 $a/64 scope global dynamic mngtmpaddr noprefixroute \\       valid_lft 86000sec preferred_lft 14000sec"; done < /run/ip6 ;;
*) for b in /usr/bin/ip /usr/sbin/ip /bin/ip /sbin/ip; do [ -x $b ] && exec $b "$@"; done ;;
esac
X
# what listens: OpenVPN where its settings say (one socket for both with "local ::"), WireGuard and the
# sing-box add-ons on both, Xray where its settings say ("0.0.0.0": IPv4 only here)
bin ss <<'X'
#!/bin/bash
p=$(sed -n 's/.*sport = :\([0-9]*\).*/\1/p' <<< "$*"); t=udp; [[ "$1" == *t* ]] && t=tcp
{
for f in /etc/openvpn/server/server.conf /etc/openvpn/server/server-b.conf; do
	[ -f $f ] || continue
	l=$(awk '$1=="local" {print $2}' $f); [ "$l" = :: ] && l='*'
	echo "$(awk '$1=="proto" {print substr($2, 1, 3)}' $f) ${l:-0.0.0.0}:$(awk '$1=="port" {print $2}' $f)"
done
echo "udp *:51820"; echo "udp *:8444"; echo "tcp 0.0.0.0:22"
python3 -c 'import json, sys
for i in json.load(open(sys.argv[1]))["inbounds"]:
    l = i.get("listen", "0.0.0.0"); print("tcp", ("*" if l == "::" else l) + ":" + str(i["port"]))' /usr/local/etc/xray/config.json
} | awk -v t=$t -v p=$p '$1 == t && $2 ~ (":" p "$") {print "LISTEN 0 1 " $2 " *:*"}'
X
bin qrencode <<'X'
#!/bin/bash
while [ $# -gt 0 ]; do [ "$1" = -o ] && cat > "$2"; shift; done
X
bin logger <<'X'
#!/bin/bash
echo "$*" >> /run/log
X
for c in journalctl wg; do echo '#!/bin/sh' | bin $c; done
# the IPv6 firewall's rules (/run/ip6rules, a line each); /run/ip6t-failnat: the nat table isn't there
bin ip6tables <<'X'
#!/bin/bash
a="$*"; a=${a#-w 5 }; t=filter
[[ $a == "-t nat "* ]] && { t=nat; a=${a#-t nat }; }
act=${a%% *}; key="$t ${a#* }"
case $act in
-I|-A) [ $t = nat ] && [ -e /run/ip6t-failnat ] && { echo "ip6tables: Table does not exist (do you need to insmod?)" >&2; exit 3; }; echo "$key" >> /run/ip6rules ;;
-D) grep -qxF "$key" /run/ip6rules 2>/dev/null || { echo "ip6tables: Bad rule" >&2; exit 1; }
	grep -vxF "$key" /run/ip6rules > /run/ip6rules.n; cat /run/ip6rules.n > /run/ip6rules ;;
esac
exit 0
X
# this server's resolver (/run/dns: "name address" lines)
bin getent <<'X'
#!/bin/bash
case "$1" in ahostsv4|ahostsv6) ;; *) exec /usr/bin/getent "$@" ;; esac
f=.; [ "$1" = ahostsv6 ] && f=:
awk -v n="$2" -v f="$f" '$1==n && index($2, f) {print $2 "       STREAM " n}' /run/dns | grep . || exit 2
X
# the address checks (/run/ip, /run/ip6pub: what the internet sees), DuckDNS and Cloudflare
bin curl <<'X'
#!/bin/bash
conf=""; method=GET data="" url="" six=0
while [ $# -gt 0 ]; do
	case "$1" in -K) [ "$2" = - ] && conf=$(cat); shift ;; -X) method=$2; shift ;; --data) data=$2; shift ;; -6) six=1 ;; -H|-m|-w|-o) shift ;; -*) ;; *) url=$1 ;; esac
	shift
done
[ -n "$url" ] || url=$(sed -n 's/^url = "\(.*\)"$/\1/p' <<< "$conf")
point() { grep -v "^$1 .*$3" /run/dns > /run/dns.new; [ -z "$2" ] || echo "$1 $2" >> /run/dns.new; cat /run/dns.new > /run/dns; }
case "$url" in
*checkip*) cat /run/ip ;;
https://api6.ipify.org|https://ipv6.icanhazip.com) [ $six = 1 ] && [ -s /run/ip6pub ] || exit 7; cat /run/ip6pub ;;
https://www.duckdns.org/update\?*)
	q=${url#*\?}; d=$(sed 's/.*domains=\([^&]*\).*/\1/' <<< "$q"); w=$(sed 's/^[^&]*&[^&]*&//' <<< "$q")
	echo "duck $d $w" >> /run/updates
	dropreader duck
	a=${w#ip=}; a=${a%%&*}
	case "$w" in ip=*\&ipv6=*) point "$d.duckdns.org" "$a" '\.'; point "$d.duckdns.org" "${w#*&ipv6=}" : ;; ip=*) point "$d.duckdns.org" "$a" '\.' ;; ipv6=*) point "$d.duckdns.org" "${w#ipv6=}" : ;; clear=true) point "$d.duckdns.org" "" . ;; esac
	echo OK ;;
https://api.cloudflare.com/client/v4/*)
	p=${url#https://api.cloudflare.com/client/v4}
	case "$method $p" in
	"GET /zones?name=example.com") printf '{"success":true,"result":[{"id":"0123456789abcdef0123456789abcdef"}]}\n200' ;;
	"GET /zones?name="*) printf '{"success":true,"result":[]}\n200' ;;
	"GET /zones/0123456789abcdef0123456789abcdef/dns_records?type="*)
		ty=$(sed 's/.*type=\([A-Z]*\).*/\1/' <<< "$p")
		if [ -e /run/cf-$ty ]; then printf '{"success":true,"result":[{"id":"%s"}]}\n200' "$(cat /run/cf-$ty)"; else printf '{"success":true,"result":[]}\n200'; fi ;;
	"POST /zones/0123456789abcdef0123456789abcdef/dns_records"|"PUT /zones/0123456789abcdef0123456789abcdef/dns_records/"*)
		ty=$(sed 's/.*"type":"\([A-Z]*\)".*/\1/' <<< "$data"); id=$([ $ty = A ] && echo fedcba9876543210fedcba9876543210 || echo abcdef0123456789abcdef0123456789)
		echo "cf $method $data" >> /run/updates; echo $id > /run/cf-$ty
		point "$(sed 's/.*"name":"\([^"]*\)".*/\1/' <<< "$data")" "$(sed 's/.*"content":"\([^"]*\)".*/\1/' <<< "$data")" "$([ $ty = A ] && echo '\.' || echo :)"
		printf '{"success":true,"result":{"id":"%s"}}\n200' $id ;;
	"DELETE /zones/0123456789abcdef0123456789abcdef/dns_records/abcdef0123456789abcdef0123456789")
		echo "cf DELETE AAAA" >> /run/updates; rm -f /run/cf-AAAA; point vpn.example.com "" :
		printf '{"success":true,"result":{"id":"abcdef0123456789abcdef0123456789"}}\n200' ;;
	*) printf '{"success":false,"errors":[{"code":7003,"message":"No route for that URI"}]}\n404' ;;
	esac ;;
https://cloudflare-dns.com/dns-query\?*|https://dns.google/resolve\?*)
	n=$(sed 's/.*name=\([^&]*\).*/\1/' <<< "$url"); ip=$(awk -v n="$n" '$1==n && $2 !~ /:/ {print $2}' /run/dns)
	if [ -n "$ip" ]; then printf '{"Status":0,"Answer":[{"name":"%s.","type":1,"TTL":60,"data":"%s"}]}\n' "$n" "$ip"; else echo '{"Status":3}'; fi ;;
*) exit 22 ;;
esac
X

# ---- a server as Nyr's installers leave it, with a second OpenVPN port, Reality with XHTTP, Hysteria2 with
# port hopping; on 203.0.113.9, and IPv6 not on
echo 203.0.113.9 | tee /run/ip > /var/lib/vpn-sync/endpoint; : > /run/ip6; : > /run/ip6pub; : > /run/dns
touch $P/openvpn-install.sh $P/wireguard-install.sh
install -d $PKI; printf 'V\t33\t\t00\tunknown\t/CN=server\n' > $PKI/index.txt
printf 'local 10.0.0.5\nport 1194\nproto udp\ndev tun\nserver 10.8.0.0 255.255.255.0\nserver-ipv6 fddd:1194:1194:1194::/64\nexplicit-exit-notify\n' > $O/server.conf
printf 'local 10.0.0.5\nport 443\nproto tcp\ndev tun\nserver 10.9.0.0 255.255.255.0\n' > $O/server-b.conf
printf 'client\ndev tun\nproto udp\nremote 203.0.113.9 1194\n# vpn-sync: second port\nremote 203.0.113.9 443 tcp\nserver-poll-timeout 10\nresolv-retry infinite\n' > $O/client-common.txt
printf '# ENDPOINT 203.0.113.9\n[Interface]\nAddress = 10.7.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
for n in phone tv; do
	printf 'V\t33\t\t01\tunknown\t/CN=%s\n' $n >> $PKI/index.txt; cp $O/client-common.txt $P/$n.ovpn; echo "<ca>$n</ca>" >> $P/$n.ovpn
	printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P\nAllowedIPs = 10.7.0.2/32\n# END_PEER %s\n' $n $n >> /etc/wireguard/wg0.conf
	printf '[Interface]\nAddress = 10.7.0.2/24\n[Peer]\nEndpoint = 203.0.113.9:51820\n' > $P/$n.conf
done
cat > $L/nyr-addclient.exp <<'X'
#!/bin/bash
case "$1" in
	*openvpn*) printf 'V\t33\t\t09\tunknown\t/CN=%s\n' "$2" >> /etc/openvpn/server/easy-rsa/pki/index.txt; cat /etc/openvpn/server/client-common.txt > "/root/vpn-setup/$2.ovpn" ;;
	*) printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P\nAllowedIPs = 10.7.0.9/32\n# END_PEER %s\n' "$2" "$2" >> /etc/wireguard/wg0.conf
		printf '[Peer]\nEndpoint = %s:51820\n' "$(sed -n 's/^# ENDPOINT //p' /etc/wireguard/wg0.conf)" > "/root/vpn-setup/$2.conf" ;;
esac
X
chmod +x $L/nyr-addclient.exp
mkdir -p $X
python3 -c 'import json; json.dump({"inbounds": [
  {"tag": "reality", "listen": "0.0.0.0", "port": 8443, "protocol": "vless", "settings": {"clients": [{"email": "phone", "id": "i1"}, {"email": "tv", "id": "i2"}]}, "streamSettings": {"security": "reality"}},
  {"tag": "reality-xhttp", "listen": "0.0.0.0", "port": 2053, "protocol": "vless", "settings": {"clients": []}, "streamSettings": {"security": "reality"}}]}, open("/usr/local/etc/xray/config.json", "w"), indent=2)'
printf 'port 8443\nsni a.example\npublic k\nshortid s\nxhttp 2053\npath /p\n' > $X/vpn-sync-keys
mkdir -p $A/hysteria2; printf 'ID=hysteria2\nNAME="Hysteria2"\nKIND=vpn\nSOURCE=catalog\nUNITS=""\nPORTS="udp 8444"\nLINKS=1\n' > $A/hysteria2.conf
echo 20000-20099 > $A/hysteria2/hop
echo '{"inbounds":[{"listen":"::","listen_port":8444,"obfs":{"password":"o"},"users":[{"name":"phone","password":"p"},{"name":"tv","password":"q"}]}]}' > $A/hysteria2/config.json
vpn-reality profiles >/dev/null 2>&1; vpn-addon profiles >/dev/null 2>&1; vpn-endpoint-sync >/dev/null
R=$P/addons
state() { cat $O/server.conf $O/server-b.conf $O/client-common.txt $X/config.json $P/*.ovpn $P/*.conf $P/reality/* $R/*/* /etc/wireguard/wg0.conf 2>/dev/null | md5sum; ls /etc/vpn-sync/ipv6.conf /etc/systemd/system/vpn-ipv6-iptables.service 2>/dev/null; }
before=$(state); conf0=$(cat $O/server.conf); confb0=$(cat $O/server-b.conf); xray0=$(cat $X/config.json); phone0=$(cat $P/phone.ovpn)
ok "to begin with: off, and no IPv6 here" "$(vpn-ipv6 status)" "IPV6	off	-	-	-"
ok "  vpn-status says so" "$(vpn-status | grep '^IPV6')" "IPV6	off	-	-	-"

# ---- what can't be done changes nothing
vpn-ipv6 on > /run/out 2>&1; ok "no IPv6 address" "$?,$(cat /run/out)" "69,vpn-ipv6: this server has no public IPv6 address; nothing was changed"
echo fe80::1 > /run/ip6; vpn-ipv6 on >/dev/null 2>&1; ok "  a link-local one isn't one" "$?" 69
echo fd00::9 > /run/ip6; vpn-ipv6 on >/dev/null 2>&1; ok "  nor a private one" "$?" 69
printf '2001:db8:1::9\n2001:db8:1::a\n' > /run/ip6
ok "  off, it says which it could use" "$(vpn-ipv6 status)" "IPV6	off	-	2001:db8:1::9	-"
vpn-ipv6 on > /run/out 2>&1; ok "one that reaches nothing" "$?,$(cat /run/out)" "69,vpn-ipv6: this server has the IPv6 address 2001:db8:1::9 but reaches nothing over IPv6; nothing was changed"
echo 2001:db8:ffff::1 > /run/ip6pub; vpn-ipv6 on > /run/out 2>&1
ok "one the internet sees as another (translated)" "$?,$(grep -c "the internet sees this server's IPv6 address as 2001:db8:ffff::1, which isn't one of its own" /run/out)" "69,1"
ok "  nothing changed" "$(state)" "$before"
vpn-ipv6 sideways >/dev/null 2>&1; ok "usage" $? 64

# ---- half way: anything that fails puts everything back
echo 2001:DB8:1:0::9 > /run/ip6pub; echo xray.service > /run/fail; : > /run/calls
vpn-ipv6 on > /run/out 2>&1
ok "Xray doesn't start: it all goes back" "$?,$(grep -c 'stopped half way; everything goes back as it was' /run/out)" "1,1"
ok "  every file as it was" "$(state)" "$before"
ok "  OpenVPN started again as it was" "$(grep -c 'restart openvpn-server@server.service' /run/calls),$(grep -c 'restart openvpn-server@server-b.service' /run/calls)" "2,2"
: > /run/fail

# ---- a firewall rule that won't load (no nat table for IPv6): the rules before it don't stay
: > /run/ip6rules; : > /run/unit-state; touch /run/ip6t-failnat
vpn-ipv6 on > /run/out 2>&1
ok "a rule fails: it all goes back, and no rule stays" "$?,$(grep -c 'stopped half way' /run/out),$(state),$(fw6rules)" "1,1,$before,0"
touch /run/nopost; vpn-ipv6 on > /run/out 2>&1
ok "  and when the unit's own cleaning doesn't run" "$?,$(state),$(fw6rules)" "1,$before,0"
rm -f /run/nopost /run/ip6t-failnat

# ---- the SSH session drops half way (the reader of the output goes): the server ends whole, not half done
dropped() { # dropped KEY COMMAND...: the output goes to a reader that goes away at the call or request KEY
	local key=$1; shift
	rm -f /run/reader; echo "$key" > /run/killat
	"$@" 2>&1 | bash -c 'echo $$ > /run/reader; exec cat > /dev/null'
	return "${PIPESTATUS[0]}"
}
dropped "restart openvpn-server@server.service" vpn-ipv6 on
ok "on, and the session drops after OpenVPN restarted: it all goes back" "$?,$(state),$(fw6rules)" "1,$before,0"
vpn-ipv6 on 2>&1 | head -c 0; sleep 1
ok "  and when the reader is gone from the start" "$(state)" "$before"
dropped "restart xray.service" vpn-ipv6 on
ok "  after Xray restarted" "$?,$(state)" "1,$before"

# ---- on
: > /run/calls; vpn-ipv6 on > /run/out 2>&1
ok "on" "$?,$(tail -1 /run/out)" "0,IPV6	on	2001:db8:1::9	2001:db8:1::9	-"
ok "  the address as the checks say it, shortened" "$(grep -c 'public IPv6 address is 2001:db8:1::9$' /run/out)" 1
ok "  says what devices need" "$(grep -c 'OpenVPN profiles have it as a second address, after the IPv4 one: each device needs its new OpenVPN profile once. WireGuard and the links stay on IPv4' /run/out)" 1
ok "  OpenVPN on both, its address kept above" "$(head -2 $O/server.conf | paste -sd'|')" "# vpn-sync IPv6, was: local 10.0.0.5|local ::"
ok "  replies from the address written to (UDP)" "$(tail -2 $O/server.conf | paste -sd'|')" "# vpn-sync IPv6: multihome|multihome"
ok "  not over TCP" "$(grep -c multihome $O/server-b.conf),$(sed -n 2p $O/server-b.conf)" "0,local ::"
ok "  both listen on both" "$(grep -c 'OpenVPN listens on IPv6 too' /run/out)" 2
ok "  Xray too" "$(python3 -c 'import json; print(" ".join(i["listen"] for i in json.load(open("/usr/local/etc/xray/config.json"))["inbounds"]))'),$(grep -c 'restart xray.service' /run/calls)" ":: ::,1"
ok "  the settings" "$(sed -n 's/^address=//p' /etc/vpn-sync/ipv6.conf),$(sed -n 's/^xray=//p' /etc/vpn-sync/ipv6.conf)" "2001:db8:1::9,1"
U=/etc/systemd/system/vpn-ipv6-iptables.service
ok "  the firewall: each VPN port over IPv6" "$(grep -o 'ExecStart=.*' $U | sed 's#^ExecStart=/usr/local/bin/ip6tables -w 5 ##' | paste -sd'|')" \
	"-I INPUT -p udp -m comment --comment vpn-sync --dport 1194 -j ACCEPT|-I INPUT -p tcp -m comment --comment vpn-sync --dport 443 -j ACCEPT|-I INPUT -p udp -m comment --comment vpn-sync --dport 51820 -j ACCEPT|-I INPUT -p tcp -m comment --comment vpn-sync --dport 8443 -j ACCEPT|-I INPUT -p tcp -m comment --comment vpn-sync --dport 2053 -j ACCEPT|-I INPUT -p udp -m comment --comment vpn-sync --dport 8444 -j ACCEPT|-t nat -A PREROUTING -p udp -m comment --comment vpn-sync --dport 20000:20099 -m addrtype --dst-type LOCAL -j REDIRECT --to-ports 8444"
ok "  and loaded at boot" "$(grep -c 'enable --now vpn-ipv6-iptables.service' /run/calls)" 1
# a pause blocks what goes through the tunnel (FORWARD, by the device's address inside it), whichever way it came
ok "  nothing that lets through what a pause blocks" "$(grep -c 'FORWARD\|VPNSYNC' $U)" 0
ok "  OpenVPN profiles: the IPv6 address after the others" "$(sed -n '/^remote/,/^resolv/p' $P/phone.ovpn | paste -sd'|')" \
	"remote 203.0.113.9 1194|# vpn-sync: second port|remote 203.0.113.9 443 tcp|server-poll-timeout 10|# vpn-sync: IPv6|remote 2001:db8:1::9 1194|server-poll-timeout 10|resolv-retry infinite"
ok "  and the template" "$(grep -A1 '^# vpn-sync: IPv6' $O/client-common.txt | tail -1)" "remote 2001:db8:1::9 1194"
ok "  WireGuard and the links stay on IPv4" "$(cat $P/*.conf $P/reality/* $R/*/* | grep -c '2001:db8'),$(grep -c 203.0.113.9 $P/phone.conf)" "0,1"
ok "status" "$(vpn-ipv6 status)" "IPV6	on	2001:db8:1::9	2001:db8:1::9	-"
ok "  vpn-status" "$(vpn-status | grep '^IPV6')" "IPV6	on	2001:db8:1::9	2001:db8:1::9	-"
out=$(vpn-endpoint-sync --dry-run); ok "nothing more to do" "$(paste -sd'|' <<< "$out")" "up to date: all configs use 203.0.113.9 (and OpenVPN profiles 2001:db8:1::9 after it)|IPV6=2001:db8:1::9|ENDPOINT=203.0.113.9"
on=$(state); vpn-ipv6 on > /run/out 2>&1; ok "on again: the same" "$?,$(head -1 /run/out),$(state)" "0,IPv6 is on already,$on"
mkdir -p /run/away; mv $A/*.conf $X/vpn-sync-keys /run/away/; cp -p /etc/wireguard/wg0.conf $PKI/index.txt /run/away/
vpn-add-client laptop >/dev/null 2>&1; ok "a new device has it" "$(grep -A1 '^# vpn-sync: IPv6' $P/laptop.ovpn | tail -1),$(grep -c 2001 $P/laptop.conf)" "remote 2001:db8:1::9 1194,0"
mv /run/away/vpn-sync-keys $X/; mv /run/away/wg0.conf /etc/wireguard/; mv /run/away/index.txt $PKI/; mv /run/away/*.conf $A/; rm -f $P/laptop*

# ---- "multihome" goes with UDP: a change of protocol takes it away, and back
. $L/common.sh; cp $O/server.conf /run/s.conf
sed -i 's/^proto udp/proto tcp/' /run/s.conf; ovpn_mh /run/s.conf; ok "TCP: no multihome" "$(grep -c multihome /run/s.conf)" 0
sed -i 's/^proto tcp/proto udp/' /run/s.conf; ovpn_mh /run/s.conf; ok "  UDP again: it's back" "$(cmp -s /run/s.conf $O/server.conf && echo same)" same

# ---- with firewalld, the second port's NAT goes to the address the first listener had: "local" says "::" now
printf '#!/bin/bash\necho "$*" >> /run/fwcmd\n' | bin firewall-cmd
eval "$(sed -n '/^fwd_rules()/,/^}/p; /^main_v4()/,/^}/p; /^snat_of()/p; /^subnet4()/p; /^subnet6()/p' /usr/local/sbin/vpn-openvpn-fallback)"
MAIN=$O/server.conf; : > /run/fwcmd; fwd_rules add 10.9.0.0/24
ok "firewalld, IPv6 on: NAT to the IPv4 address in the marker" "$?,$(grep -c -- 'SNAT --to 10.0.0.5' /run/fwcmd),$(grep -c -- '--to ::' /run/fwcmd)" "0,2,0"
rm -f /usr/local/bin/firewall-cmd

# ---- OpenVPN's settings after a restore by tools that kept the marker and not what it means
printf '# vpn-sync IPv6, was: local 10.0.0.5\nlocal 10.0.0.5\nport 1194\nproto udp\n# vpn-sync IPv6: multihome\nmultihome\n' > /run/old.conf
ovpn_v6 on /run/old.conf
ok "a marker over \"local A\": it listens on both, with one marker" "$?,$(head -2 /run/old.conf | paste -sd'|'),$(grep -c 'vpn-sync IPv6, was' /run/old.conf),$(grep -c '^local' /run/old.conf),$(grep -c '^multihome' /run/old.conf)" "0,# vpn-sync IPv6, was: local 10.0.0.5|local ::,1,1,1"
ovpn_v6 off /run/old.conf; ok "  and off puts it back" "$(paste -sd'|' /run/old.conf)" "local 10.0.0.5|port 1194|proto udp"
printf 'port 1194\nproto udp\n' > /run/old.conf; ovpn_v6 on /run/old.conf; ok "no local line at all" "$(head -2 /run/old.conf | paste -sd'|')" "# vpn-sync IPv6, was: (none)|local ::"
# "multihome" lost in a restore (the protocol of the backup was another): again puts it back
cp $O/server.conf /run/s.conf; sed -i '/multihome/d' $O/server.conf; : > /run/calls; vpn-ipv6 again
ok "again: UDP with \"local ::\" has multihome again, and OpenVPN restarted" "$(cmp -s /run/s.conf $O/server.conf && echo same),$(grep -c 'restart openvpn-server@server.service' /run/calls)" "same,1"
: > /run/calls; vpn-ipv6 again; ok "  once" "$(grep -c 'restart openvpn' /run/calls)" 0

# ---- a port moves: its IPv6 rule moves with it
sed -i 's/^ListenPort = .*/ListenPort = 51830/' /etc/wireguard/wg0.conf; vpn-ipv6 again
ok "a VPN's new port" "$(grep -c 'dport 51830 ' $U),$(grep -c 'dport 51820 ' $U)" "2,0"
sed -i 's/^ListenPort = .*/ListenPort = 51820/' /etc/wireguard/wg0.conf; vpn-ipv6 again

# ---- off: everything as it was before
: > /run/calls; vpn-ipv6 off > /run/out 2>&1
ok "off" "$?,$(tail -1 /run/out)" "0,IPV6	off	-	2001:db8:1::9	-"
ok "  OpenVPN's settings as they were, to the byte" "$(cat $O/server.conf)|$(cat $O/server-b.conf)" "$conf0|$confb0"
ok "  Xray's" "$(cat $X/config.json)" "$xray0"
ok "  the profiles'" "$(cat $P/phone.ovpn)" "$phone0"
ok "  the firewall's" "$(ls $U /etc/vpn-sync/ipv6.conf 2>/dev/null),$(grep -c 'disable --now vpn-ipv6-iptables.service' /run/calls)" ",1"
ok "  everything" "$(state)" "$before"
vpn-ipv6 off > /run/out 2>&1; ok "off again" "$?,$(head -1 /run/out)" "0,IPv6 is off"
# an off that was cut off after it took its settings away: the next one finishes it
vpn-ipv6 on >/dev/null 2>&1; rm -f /etc/vpn-sync/ipv6.conf
ok "  cut off half way, what's left shows" "$(vpn-ipv6 status | cut -f2),$(grep -c 'vpn-sync IPv6' $O/server.conf)" "off,2"
vpn-ipv6 off > /run/out 2>&1
ok "off after one that was cut off: cleans up, and says so" "$?,$(grep -c "IPv6 is off, but turning it off was cut short: taking back what's left" /run/out),$(state),$(fw6rules)" "0,1,$before,0"
vpn-ipv6 off > /run/out 2>&1; ok "  then it's off" "$?,$(head -1 /run/out)" "0,IPv6 is off"
# the rules go when the unit's file is already gone
vpn-ipv6 on >/dev/null 2>&1; rm -f $U /etc/vpn-sync/ipv6.conf; vpn-ipv6 off >/dev/null 2>&1
ok "off with the unit's file gone: its rules are deleted" "$(fw6rules),$(state)" "0,$before"
vpn-ipv6 on >/dev/null 2>&1; rm -f $U; vpn-ipv6 off >/dev/null 2>&1
ok "  also when IPv6's settings are there" "$(fw6rules),$(state)" "0,$before"
# a rule of the owner's own just like one of these (a web server on 443 over IPv6, say) stays, whatever is taken out
echo "filter INPUT -p tcp --dport 443 -j ACCEPT" >> /run/ip6rules
vpn-ipv6 on >/dev/null 2>&1; vpn-ipv6 off >/dev/null 2>&1; vpn-ipv6 on >/dev/null 2>&1; rm -f $U; vpn-ipv6 off >/dev/null 2>&1
ok "the owner's own rule for the same port stays" "$(cat /run/ip6rules),$(state)" "filter INPUT -p tcp --dport 443 -j ACCEPT,$before"
: > /run/ip6rules

# ---- the addresses change (a stopped and started instance): both are followed
vpn-ipv6 on >/dev/null 2>&1
printf '2001:db8:2::9\n' > /run/ip6
ok "a new IPv6 address: status says so" "$(vpn-ipv6 status | cut -f2,5)" "on	the server has 2001:db8:2::9 now, not 2001:db8:1::9"
echo 2001:db8:2::9 > /run/ip6pub; echo 203.0.113.20 > /run/ip; : > /run/log; out=$(vpn-endpoint-sync 2>&1)
ok "  followed" "$(grep -c 'public IPv6 address is 2001:db8:2::9 now (was 2001:db8:1::9)' <<< "$out"),$(tail -2 <<< "$out" | paste -sd' ')" "1,IPV6=2001:db8:2::9 ENDPOINT=203.0.113.20"
ok "  and logged" "$(grep -c 'IPv6 address changed: 2001:db8:1::9 -> 2001:db8:2::9' /run/log)" 1
ok "  the profiles have both new ones" "$(grep '^remote' $P/phone.ovpn | paste -sd'|')" "remote 203.0.113.20 1194|remote 203.0.113.20 443 tcp|remote 2001:db8:2::9 1194"
ok "  status" "$(vpn-ipv6 status)" "IPV6	on	2001:db8:2::9	2001:db8:2::9	-"
: > /run/ip6; ok "no IPv6 any more" "$(vpn-ipv6 status | cut -f2,5)" "on	the server has no IPv6 address now"
printf '2001:db8:2::9\n' > /run/ip6

# ---- with dynamic DNS: the name gets an IPv6 record, and the profiles have the name only
printf 'provider=duckdns\nname=tokyo.duckdns.org\ntoken=%s\nzone=\n' "$TOK" > /etc/vpn-sync/ddns.conf; chmod 600 /etc/vpn-sync/ddns.conf
echo tokyo.duckdns.org >> /etc/vpn-sync/ddns-names; echo "tokyo.duckdns.org 203.0.113.20" >> /run/dns
vpn-ddns update --ip 203.0.113.20 >/dev/null 2>&1; vpn-endpoint-sync >/dev/null 2>&1
ok "the name gets the IPv6 address too (and the IPv4 one in the same request)" "$(grep -c 'duck tokyo ip=203.0.113.20&ipv6=2001:db8:2::9' /run/updates),$(awk '$1=="tokyo.duckdns.org" {print $2}' /run/dns | sort | paste -sd' ')" "1,2001:db8:2::9 203.0.113.20"
ok "  the profiles have the name, and no IPv6 address" "$(grep '^remote' $P/phone.ovpn | paste -sd'|'),$(grep -c 'vpn-sync: IPv6' $P/phone.ovpn $O/client-common.txt | paste -sd' ')" \
	"remote tokyo.duckdns.org 1194|remote tokyo.duckdns.org 443 tcp,$P/phone.ovpn:0 $O/client-common.txt:0"
ok "  status: the name leads to it" "$(vpn-ipv6 status | cut -f5)" "-"
: > /run/updates; vpn-endpoint-sync >/dev/null 2>&1; ok "  once" "$(wc -l < /run/updates)" 0
on=$(state); : > /run/updates; vpn-ipv6 off > /run/out 2>&1
ok "off: the IPv6 record goes, the IPv4 one stays" "$?,$(cut -d' ' -f3 /run/updates | paste -sd' '),$(awk '$1=="tokyo.duckdns.org" {print $2}' /run/dns)" "0,clear=true ip=203.0.113.20,203.0.113.20"
ok "  the profiles as they were" "$(grep '^remote' $P/phone.ovpn | paste -sd'|')" "remote tokyo.duckdns.org 1194|remote tokyo.duckdns.org 443 tcp"
: > /run/updates; vpn-ipv6 on > /run/out 2>&1
ok "on with dynamic DNS" "$?,$(cat /run/updates),$(grep -c 'tokyo.duckdns.org leads to it and to the IPv4 address; the profiles stay as they are' /run/out)" "0,duck tokyo ip=203.0.113.20&ipv6=2001:db8:2::9,1"
echo "tokyo.duckdns.org 2001:db8:9::9" >> /run/dns; sed -i '/tokyo.duckdns.org 2001:db8:2::9/d' /run/dns
ok "  a name that leads elsewhere over IPv6" "$(vpn-ipv6 status | cut -f5)" "tokyo.duckdns.org doesn't lead to 2001:db8:2::9 over IPv6 yet"
on=$(state)
dropped duck vpn-ipv6 off
ok "off with dynamic DNS, the session drops after the name was changed: back to on" "$?,$(state),$(vpn-ipv6 status | cut -f2)" "1,$on,on"
ok "  and the name has its IPv6 address again" "$(grep -c '^tokyo.duckdns.org 2001:db8:2::9$' /run/dns)" 1
vpn-ipv6 off >/dev/null 2>&1

# ---- Cloudflare: an AAAA record next to the A record, deleted when IPv6 goes off
printf 'provider=cloudflare\nname=vpn.example.com\ntoken=%s\nzone=0123456789abcdef0123456789abcdef\n' "$TOK" > /etc/vpn-sync/ddns.conf
: > /run/updates; vpn-ipv6 on >/dev/null 2>&1
ok "Cloudflare: an AAAA record" "$?,$(cat /run/updates)" '0,cf POST {"type":"AAAA","name":"vpn.example.com","content":"2001:db8:2::9","ttl":60,"proxied":false}'
: > /run/updates; vpn-ipv6 off >/dev/null 2>&1; ok "  deleted when it's off" "$?,$(cat /run/updates)" "0,cf DELETE AAAA"
# a provider that refuses: IPv6 stays off, as it was
printf 'provider=cloudflare\nname=vpn.nowhere.org\ntoken=%s\nzone=\n' "$TOK" > /etc/vpn-sync/ddns.conf; vpn-endpoint-sync >/dev/null 2>&1
on=$(state); vpn-ipv6 on > /run/out 2>&1
ok "  refused: everything as it was" "$?,$(grep -c "dynamic DNS's name didn't get the IPv6 address" /run/out),$(state)" "65,1,$on"
rm -f /etc/vpn-sync/ddns.conf; vpn-endpoint-sync >/dev/null 2>&1

# ---- a backup says it was on; a server it goes to keeps its own listening
vpn-ipv6 on >/dev/null 2>&1
. $L/common.sh; eval "$(sed -n '/^merge_conf()/,/^}/p' /usr/local/sbin/vpn-backup)"
printf 'local 10.0.0.7\nport 1194\nproto udp\ndev tun\nserver 10.8.0.0 255.255.255.0\n' > /run/here.conf
merge_conf $O/server.conf /run/here.conf > /run/merged.conf
ok "restored elsewhere: OpenVPN listens as the server it goes to does" "$(grep -c 'vpn-sync IPv6\|multihome\|local ::' /run/merged.conf),$(head -1 /run/merged.conf)" "0,local 10.0.0.7"
merge_conf /run/here.conf $O/server.conf > /run/merged.conf
ok "  and here, as it does here" "$(head -2 /run/merged.conf | paste -sd'|'),$(tail -1 /run/merged.conf)" "# vpn-sync IPv6, was: local 10.0.0.5|local ::,multihome"
cp /run/merged.conf /run/m2.conf; ovpn_v6 off /run/m2.conf; ok "  which off takes back" "$(grep -c 'vpn-sync IPv6\|multihome\|local ::' /run/m2.conf),$(head -1 /run/m2.conf)" "0,local 10.0.0.5"

# ---- uninstall says what stays
ok "uninstall: IPv6 listening stays, and says so" "$(vpn-uninstall --dry-run 2>&1 | grep -c 'IPv6: the VPNs keep listening on it')" 1

echo; [[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
