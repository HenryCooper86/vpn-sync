#!/usr/bin/env bash
# Tests for dynamic DNS (vpn-ddns), in a throwaway container with a made-up server:
#   tests/server/test_ddns.sh            (needs docker)
# DuckDNS, Cloudflare, the public resolvers and this server's resolver are stand-ins (curl, getent): nothing
# is asked of the internet but Debian's packages.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/../.."
	exec docker run --rm --name vpnsync-ddns -v "$PWD:/repo:ro" debian:12 bash -c \
		'(apt-get update && apt-get install -y python3 iproute2 openssl procps) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/server/test_ddns.sh --inside'
fi
set +e
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
bin() { cat > "/usr/local/bin/$1"; chmod +x "/usr/local/bin/$1"; }
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons
cp /repo/server/lib/* /usr/local/lib/vpn-sync/; cp /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
L=/usr/local/lib/vpn-sync P=/root/vpn-setup O=/etc/openvpn/server PKI=/etc/openvpn/server/easy-rsa/pki A=/etc/vpn-sync/addons
TOK=0123456789abcdef-TOKEN-fedcba9876543210 ZONE=0123456789abcdef0123456789abcdef REC=fedcba9876543210fedcba9876543210
echo "$TOK" > /run/token; : > /run/dns; echo ok > /run/mode
bin systemctl <<'X'
#!/bin/bash
echo "$*" >> /run/calls
case "$*" in *firewalld*|is-active*) exit 3 ;; esac
X
bin ss <<'X'
#!/bin/bash
echo "LISTEN 0 1 0.0.0.0:8443 0.0.0.0:*"
grep -q 'restart vpnsync-sub' /run/calls 2>/dev/null && echo "LISTEN 0 1 0.0.0.0:8446 0.0.0.0:*"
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
bin resolvectl <<'X'
#!/bin/bash
echo "resolvectl $*" >> /run/calls
[ "$1" != flush-caches ] || [ ! -e /run/flushable ] || : > /run/remembered
X
# this server's resolver: what the stand-in DNS says (never the real one). /run/asked: the names it was asked;
# /run/remembered: names it says nothing for, as after a "no such name" (resolvectl flush-caches empties that
# when /run/flushable is there); /run/dns-here: what it alone says
bin getent <<'X'
#!/bin/bash
[ "$1" = ahostsv4 ] || exec /usr/bin/getent "$@"
echo "$2" >> /run/asked
! grep -qx "$2" /run/remembered 2>/dev/null || exit 2
ip=$(awk -v n="$2" '$1==n {print $2}' /run/dns-here 2>/dev/null | tail -1)
[ -n "$ip" ] || ip=$(awk -v n="$2" '$1==n {print $2}' /run/dns | tail -1)
[ "$2" != me.example ] || ip=$(cat /run/ip)          # (someone's own name for this server, kept up to date by them)
[ -n "$ip" ] || exit 2
printf '%s       STREAM %s\n%s       DGRAM\n' "$ip" "$2" "$ip"
X
# the providers and the public resolvers. /run/mode: ok, refuse or down; /run/stuck: the DNS doesn't follow
bin curl <<'X'
#!/bin/bash
conf=""; method=GET data="" url=""
while [ $# -gt 0 ]; do
	case "$1" in -K) [ "$2" = - ] && conf=$(cat); shift ;; -X) method=$2; shift ;; --data) data=$2; shift ;; -H|-m|-w|-o) shift ;; -*) ;; *) url=$1 ;; esac
	shift
done
echo "$method $url $data" >> /run/curl-args
[ -n "$url" ] || url=$(sed -n 's/^url = "\(.*\)"$/\1/p' <<< "$conf")
mode=$(cat /run/mode)
point() { grep -v "^$1 " /run/dns > /run/dns.new; [ -e /run/stuck ] || echo "$1 $2" >> /run/dns.new; cat /run/dns.new > /run/dns; }
case "$url" in
*checkip*) cat /run/ip ;;
https://www.duckdns.org/update\?*)
	q=${url#*\?}; d=$(sed 's/.*domains=\([^&]*\).*/\1/' <<< "$q"); t=$(sed 's/.*token=\([^&]*\).*/\1/' <<< "$q"); ip=$(sed 's/.*ip=\([^&]*\).*/\1/' <<< "$q")
	w=$(sed 's/^[^&]*&[^&]*&//' <<< "$q")          # (what comes after the name and the token)
	case "$w" in clear=true|*\&ipv6=*) echo "duck $d $w" >> /run/updates ;; *) echo "duck $d $ip" >> /run/updates ;; esac
	[ "$mode" = down ] && { echo "curl: (6) Could not resolve host: www.duckdns.org" >&2; exit 6; }
	# (the next /run/duck-failip updates of the IPv4 address alone get no answer)
	if [ "$w" = "ip=$ip" ] && [ "$(cat /run/duck-failip 2>/dev/null || echo 0)" -gt 0 ]; then echo $(( $(cat /run/duck-failip) - 1 )) > /run/duck-failip; echo "curl: (6) no" >&2; exit 6; fi
	if [ "$mode" = refuse ] || [ "$t" != "$(cat /run/token)" ]; then echo KO
	elif [ "$w" = clear=true ]; then grep -v "^$d.duckdns.org " /run/dns > /run/dns.new; cat /run/dns.new > /run/dns; echo OK
	else point "$d.duckdns.org" "$ip"; echo OK; fi ;;
https://api.cloudflare.com/client/v4/*)
	[ "$mode" = down ] && exit 7
	if [ "$(sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p' <<< "$conf")" != "$(cat /run/token)" ]; then
		printf '{"success":false,"errors":[{"code":9109,"message":"Invalid access token"}]}\n403'; exit 0
	fi
	p=${url#https://api.cloudflare.com/client/v4}
	case "$method $p" in
	"GET /zones?name=example.com") printf '{"success":true,"result":[{"id":"0123456789abcdef0123456789abcdef"}]}\n200' ;;
	"GET /zones?name="*) printf '{"success":true,"result":[]}\n200' ;;
	"GET /zones/0123456789abcdef0123456789abcdef/dns_records?type=A&name="*)
		if [ -e /run/cf-record ]; then printf '{"success":true,"result":[{"id":"fedcba9876543210fedcba9876543210"}]}\n200'; else printf '{"success":true,"result":[]}\n200'; fi ;;
	"POST /zones/0123456789abcdef0123456789abcdef/dns_records"|"PUT /zones/0123456789abcdef0123456789abcdef/dns_records/fedcba9876543210fedcba9876543210")
		echo "cf $method $data" >> /run/updates
		[ "$mode" = refuse ] && { printf '{"success":false,"errors":[{"code":81057,"message":"An A record with that host already exists."}]}\n400'; exit 0; }
		touch /run/cf-record
		point "$(sed 's/.*"name":"\([^"]*\)".*/\1/' <<< "$data")" "$(sed 's/.*"content":"\([^"]*\)".*/\1/' <<< "$data")"
		printf '{"success":true,"result":{"id":"fedcba9876543210fedcba9876543210"}}\n200' ;;
	*) printf '{"success":false,"errors":[{"code":7003,"message":"No route for that URI"}]}\n404' ;;
	esac ;;
https://cloudflare-dns.com/dns-query\?*|https://dns.google/resolve\?*)
	# (one answer for each address the name has)
	n=$(sed 's/.*name=\([^&]*\).*/\1/' <<< "$url"); a=$(awk -v n="$n" '$1==n {printf "%s{\"name\":\"%s.\",\"type\":1,\"TTL\":60,\"data\":\"%s\"}", s, n, $2; s=","}' /run/dns)
	if [ -n "$a" ]; then printf '{"Status":0,"Answer":[%s]}\n' "$a"; else echo '{"Status":3}'; fi ;;
*) exit 22 ;;
esac
X

# ---- a server with every kind of profile and link, all on 203.0.113.9
echo 203.0.113.9 | tee /run/ip > /var/lib/vpn-sync/endpoint; touch $P/openvpn-install.sh $P/wireguard-install.sh
install -d $PKI; printf 'V\t33\t\t00\tunknown\t/CN=server\n' > $PKI/index.txt; printf 'port 1194\nproto udp\nserver 10.8.0.0 255.255.255.0\n' > $O/server.conf; printf 'dev tun\nremote 203.0.113.9 1194\n' > $O/client-common.txt
printf '# ENDPOINT 203.0.113.9\n[Interface]\nAddress = 10.7.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
for n in phone tv; do
	printf 'V\t33\t\t01\tunknown\t/CN=%s\n' $n >> $PKI/index.txt; printf 'client\nremote 203.0.113.9 1194\n' > $P/$n.ovpn
	printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P\nAllowedIPs = 10.7.0.2/32\n# END_PEER %s\n' $n $n >> /etc/wireguard/wg0.conf
	printf '[Interface]\nAddress = 10.7.0.2/24\n[Peer]\nEndpoint = 203.0.113.9:51820\n' > $P/$n.conf
done
# a host name of this server's own, that someone put in a profile: it stays, as it always did
sed -i 's/203.0.113.9/me.example/' $P/tv.ovpn
# new devices get what the templates have, as the installers do
cat > $L/nyr-addclient.exp <<'X'
#!/bin/bash
case "$1" in
	*openvpn*) printf 'V\t33\t\t09\tunknown\t/CN=%s\n' "$2" >> /etc/openvpn/server/easy-rsa/pki/index.txt; grep '^remote' /etc/openvpn/server/client-common.txt > "/root/vpn-setup/$2.ovpn" ;;
	*) printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P\nAllowedIPs = 10.7.0.9/32\n# END_PEER %s\n' "$2" "$2" >> /etc/wireguard/wg0.conf
		printf '[Peer]\nEndpoint = %s:51820\n' "$(sed -n 's/^# ENDPOINT //p' /etc/wireguard/wg0.conf)" > "/root/vpn-setup/$2.conf" ;;
esac
X
chmod +x $L/nyr-addclient.exp
mkdir -p /usr/local/etc/xray
echo '{"inbounds":[{"protocol":"vless","settings":{"clients":[{"email":"phone","id":"id-phone"},{"email":"tv","id":"id-tv"}]},"streamSettings":{"security":"reality"}}]}' > /usr/local/etc/xray/config.json
printf 'port 8443\nsni a.example\npublic k\nshortid s\nxhttp 2053\npath /p\n' > /usr/local/etc/xray/vpn-sync-keys
for id in hysteria2 shadowsocks tuic; do
	mkdir -p $A/$id; printf 'ID=%s\nNAME="%s"\nKIND=vpn\nSOURCE=catalog\nUNITS=""\nPORTS=""\nLINKS=1\n' $id $id > $A/$id.conf
done
echo '{"inbounds":[{"listen_port":8444,"obfs":{"password":"o"},"users":[{"name":"phone","password":"p"},{"name":"tv","password":"q"}]}]}' > $A/hysteria2/config.json
echo '{"inbounds":[{"listen_port":8388,"password":"k","users":[{"name":"phone","password":"p"},{"name":"tv","password":"q"}]}]}' > $A/shadowsocks/config.json
echo '{"inbounds":[{"listen_port":8445,"users":[{"name":"phone","uuid":"u1","password":"p"},{"name":"tv","uuid":"u2","password":"q"}]}]}' > $A/tuic/config.json
mkdir -p $A/amneziawg; printf 'ID=amneziawg\nNAME="AmneziaWG"\nKIND=vpn\nSOURCE=catalog\nUNITS=""\nPORTS=""\nLINKS=1\n' > $A/amneziawg.conf
echo '{"port":51821,"subnet":"10.66.0.0/24","private":"x","public":"P","settings":{"Jc":4},"users":[{"name":"phone","ip":"10.66.0.2","private":"a","psk":"b"},{"name":"tv","ip":"10.66.0.3","private":"c","psk":"d"}]}' > $A/amneziawg/config.json
vpn-reality profiles >/dev/null; vpn-addon profiles >/dev/null; vpn-endpoint-sync >/dev/null
R=$P/addons
FILES=($O/client-common.txt /etc/wireguard/wg0.conf $P/phone.ovpn $P/phone.conf $P/reality/phone.txt $R/reality-xhttp/phone.txt $R/hysteria2/phone.txt $R/shadowsocks/phone.txt $R/tuic/phone.txt $R/amneziawg/phone.conf)
# the address in each kind of profile and link, a line each
addr() {
	sed -nE 's/^remote ([^ ]+) .*/\1/p; s/^# ENDPOINT (.*)/\1/p; s/^Endpoint = ([^:]+):.*/\1/p; s#^[a-z0-9]+://[^@]*@([^:/]+):.*#\1#p' "${FILES[@]}" | sort | uniq -c | awk '{print $2 "x" $1}' | paste -sd' '
}
state() { cat "${FILES[@]}" $P/*.ovpn $P/*.conf $P/*.png $P/reality/* $R/*/* 2>/dev/null | md5sum; ls /etc/vpn-sync/ddns.conf 2>/dev/null; }
ok "to begin with, the IP everywhere" "$(addr)" "203.0.113.9x10"
ok "the kinds are all there" "$(ls $P/reality/phone.txt $R/*/phone.txt $R/*/phone.conf | wc -l)" 6
before=$(state)

# ---- what fails changes nothing
on() { vpn-ddns set "$@" < /run/token-given > /run/out 2>&1; }
echo "$TOK" > /run/token-given
echo down > /run/mode; on duckdns tokyo; ok "network down" "$?,$(grep -c 'no answer from DuckDNS; nothing was changed' /run/out)" 69,1
ok "  nothing changed" "$(state)" "$before"
echo ok > /run/mode; echo wrong-token-0123456789abcdef > /run/token-given; on duckdns tokyo
ok "wrong token" "$?,$(grep -c 'DuckDNS refused' /run/out)" 65,1; echo "$TOK" > /run/token-given
echo refuse > /run/mode; on duckdns tokyo; ok "refused" "$?,$(state)" "65,$before"; echo ok > /run/mode
touch /run/stuck; : > /run/asked; VPN_DDNS_WAIT=2 on duckdns tokyo
ok "a name that doesn't lead here yet" "$?,$(grep -c "tokyo.duckdns.org doesn't lead to 203.0.113.9 yet (public resolvers say nothing); nothing was changed: try again in a few minutes" /run/out)" 70,1
# (asked before the record is there, it would remember "no such name" for longer than the wait)
ok "  this server's resolver isn't asked before a public one has the name" "$(grep -c '^tokyo.duckdns.org$' /run/asked)" 0
ok "  nothing changed" "$(state)" "$before"; rm /run/stuck
echo "tokyo.duckdns.org 198.51.100.1" >> /run/dns
echo "$TOK" | vpn-ddns set duckdns 'to kyo' 2>/dev/null; ok "not a name" $? 64
echo "$TOK" | vpn-ddns set cloudflare 203.0.113.9 2>/dev/null; ok "an IP isn't a host name" $? 64
vpn-ddns set duckdns tokyo < /dev/null 2>/dev/null; ok "no token" $? 64
echo "$TOK" | vpn-ddns set noip tokyo 2>/dev/null; ok "no such provider" $? 64
ok "  nothing changed" "$(state),$(vpn-ddns status)" "$before,DDNS	off"

# ---- on: every profile and link, the templates and the setup pages get the name
on duckdns Tokyo.DuckDNS.org; ok "on" "$?,$(grep -c 'dynamic DNS is on: profiles and links use tokyo.duckdns.org' /run/out)" 0,1
ok "  says what devices need" "$(grep -c 'devices keep working with the profiles they have until the IP changes: each needs its new profile once' /run/out)" 1
ok "  every kind has the name" "$(addr)" "tokyo.duckdns.orgx10"
ok "  a host name of its own stays" "$(cat $P/tv.ovpn)" "client
remote me.example 1194"
ok "  the provider was given the IP" "$(tail -1 /run/updates)" "duck tokyo 203.0.113.9"
ok "  the settings are root's only" "$(stat -c %a /etc/vpn-sync/ddns.conf)" 600
ok "  the token is in no argument" "$(grep -c "$TOK" /run/curl-args)" 0
ok "  nor in what it says, or the log" "$(cat /run/out /run/log | grep -c "$TOK")" 0
ok "  WireGuard's QR codes are new" "$(grep -c tokyo.duckdns.org $P/phone-wireguard-qr.png)" 1
s=$(vpn-ddns status); ok "status" "$(cut -f1-6,8 <<< "$s" | tr '\t' ' '),$(( $(date +%s) - $(cut -f7 <<< "$s") < 60 ))" "DDNS on duckdns tokyo.duckdns.org 203.0.113.9 203.0.113.9 -,1"
ok "  without the token" "$(grep -c "$TOK" <<< "$s")" 0
out=$(vpn-endpoint-sync); ok "then nothing more to do" "$(grep -v '^dynamic' <<< "$out" | paste -sd' ')" "up to date: all configs use tokyo.duckdns.org HOST=tokyo.duckdns.org ENDPOINT=203.0.113.9"
mkdir -p /run/away; mv $A/*.conf /usr/local/etc/xray/vpn-sync-keys /run/away/
vpn-add-client laptop >/dev/null 2>&1; ok "a new device has the name" "$(sed -n 's/^remote //p' $P/laptop.ovpn),$(sed -n 's/^Endpoint = //p' $P/laptop.conf)" "tokyo.duckdns.org 1194,tokyo.duckdns.org:51820"
ok "  and so has its export" "$(vpn-export-profiles --device laptop | tar xO OpenVPN/laptop.ovpn)" "remote tokyo.duckdns.org 1194"
mv /run/away/vpn-sync-keys /usr/local/etc/xray/; mv /run/away/*.conf $A/
on duckdns tokyo; ok "on again: the same" "$?,$(addr)" "0,tokyo.duckdns.orgx10"

# ---- the IP changes: the name follows, the profiles don't change
on=$(state); : > /run/updates
echo 203.0.113.20 > /run/ip; out=$(vpn-endpoint-sync 2>&1)
ok "new IP: the name follows" "$(cat /run/updates),$(awk '$1=="tokyo.duckdns.org" {print $2}' /run/dns)" "duck tokyo 203.0.113.20,203.0.113.20"
ok "  and says so" "$(grep -c 'dynamic DNS: tokyo.duckdns.org now leads to 203.0.113.20' <<< "$out")" 1
ok "  profiles stay as they are" "$(state)" "$on"
ok "  the IP is known" "$(cat /var/lib/vpn-sync/endpoint),$(tail -2 <<< "$out" | paste -sd' ')" "203.0.113.20,HOST=tokyo.duckdns.org ENDPOINT=203.0.113.20"
: > /run/updates; vpn-endpoint-sync >/dev/null; ok "  once" "$(wc -l < /run/updates)" 0
sed -i "s/^at=.*/at=$(( $(date +%s) - 90000 ))/" /var/lib/vpn-sync/ddns.state; vpn-endpoint-sync >/dev/null; ok "  and again a day later" "$(cat /run/updates)" "duck tokyo 203.0.113.20"

# ---- the provider fails: tried again, said once, profiles keep the name
echo down > /run/mode; echo 203.0.113.21 > /run/ip; : > /run/log; out=$(vpn-endpoint-sync 2>&1)
ok "a failed update" "$?,$(grep -c '! dynamic DNS: tokyo.duckdns.org couldn.t be pointed at 203.0.113.21: no answer from DuckDNS' <<< "$out")" 0,1
ok "  is logged" "$(grep -c 'user.err dynamic DNS: tokyo.duckdns.org couldn.t be pointed at 203.0.113.21' /run/log)" 1
ok "  and kept for the alert" "$(sed -n 's/^error=//p' /var/lib/vpn-sync/ddns.state)" "no answer from DuckDNS"
ok "  profiles keep the name" "$(addr)" "tokyo.duckdns.orgx10"
ok "  status says what's wrong" "$(vpn-ddns status | cut -f6,8 | tr '\t' ' ')" "203.0.113.20 no answer from DuckDNS"
: > /run/updates; vpn-endpoint-sync >/dev/null 2>&1; ok "  tried again" "$(cat /run/updates)" "duck tokyo 203.0.113.21"
echo ok > /run/mode; vpn-endpoint-sync >/dev/null 2>&1
ok "  and when it works" "$(awk '$1=="tokyo.duckdns.org" {print $2}' /run/dns),$(sed -n 's/^error=//p' /var/lib/vpn-sync/ddns.state)" "203.0.113.21,"

# ---- IPv6: the IPv4 address goes in the same request (DuckDNS takes a missing one from where the request came from)
printf 'address=2001:db8:2::9\n' > /etc/vpn-sync/ipv6.conf; : > /run/updates
vpn-ddns ipv6 > /run/out 2>&1
ok "IPv6 on: one request with both addresses" "$?,$(cat /run/updates)" "0,duck tokyo ip=203.0.113.21&ipv6=2001:db8:2::9"
ok "  the IPv4 record is as it was" "$(awk '$1=="tokyo.duckdns.org" {print $2}' /run/dns)" 203.0.113.21
rm -f /etc/vpn-sync/ipv6.conf; : > /run/updates
vpn-ddns ipv6 > /run/out 2>&1
ok "IPv6 off: both cleared, the IPv4 address given again" "$?,$(paste -sd'|' /run/updates),$(awk '$1=="tokyo.duckdns.org" {print $2}' /run/dns)" "0,duck tokyo clear=true|duck tokyo 203.0.113.21,203.0.113.21"
echo 1 > /run/duck-failip; : > /run/updates; vpn-ddns ipv6 > /run/out 2>&1
ok "  the IPv4 address's update fails once: tried again" "$?,$(grep -c 'duck tokyo 203.0.113.21' /run/updates),$(awk '$1=="tokyo.duckdns.org" {print $2}' /run/dns)" "0,2,203.0.113.21"
echo 2 > /run/duck-failip; : > /run/updates; vpn-ddns ipv6 > /run/out 2>&1
ok "  and fails twice: loud, and says what it means" "$?,$(grep -c 'tokyo.duckdns.org has no address at all until the next update (within 15 minutes)' /run/out),$(awk '$1=="tokyo.duckdns.org" {print $2}' /run/dns)" "69,1,"
echo 0 > /run/duck-failip; echo "tokyo.duckdns.org 203.0.113.21" >> /run/dns

# ---- half way: anything that fails puts every file back
echo '{' > $A/tuic/config.json.x; mv $A/tuic/config.json /run/tuic.json; mv $A/tuic/config.json.x $A/tuic/config.json
on=$(state); vpn-ddns off > /run/out 2>&1
ok "fails half way" "$?,$(grep -c 'every profile and link goes back as it was' /run/out),$(grep -c '  they are' /run/out)" 1,1,1
ok "  everything as it was" "$(state),$(addr)" "$on,tokyo.duckdns.orgx10"
ok "  still on" "$(vpn-ddns status | cut -f2,4 | tr '\t' ' ')" "on tokyo.duckdns.org"
mv /run/tuic.json $A/tuic/config.json

# ---- Cloudflare
echo bad-token-0123456789abcdefgh > /run/token-given; on cloudflare vpn.example.com
ok "Cloudflare: a wrong token" "$?,$(grep -c 'Cloudflare refused the token' /run/out),$(state)" "65,1,$on"
echo "$TOK" > /run/token-given; on cloudflare vpn.nowhere.org
ok "  a name in no zone of its account" "$?,$(grep -c 'Cloudflare has no zone for vpn.nowhere.org' /run/out),$(state)" "65,1,$on"
echo refuse > /run/mode; on cloudflare vpn.example.com
ok "  refused" "$?,$(grep -c 'Cloudflare refused the update: An A record with that host already exists.; nothing was changed' /run/out),$(state)" "65,1,$on"
echo down > /run/mode; on cloudflare vpn.example.com; ok "  down" "$?,$(state)" "69,$on"
echo ok > /run/mode; : > /run/updates; : > /run/curl-args; on cloudflare vpn.example.com
ok "  on, from another name" "$?,$(addr)" "0,vpn.example.comx10"
ok "  the record is made, not proxied, short-lived" "$(cat /run/updates)" 'cf POST {"type":"A","name":"vpn.example.com","content":"203.0.113.21","ttl":60,"proxied":false}'
ok "  the zone is found from the name" "$(grep -o 'zones?name=[a-z.]*' /run/curl-args | paste -sd' ')" "zones?name=vpn.example.com zones?name=example.com"
ok "  the token is in no argument" "$(cat /run/curl-args /run/out | grep -c "$TOK")" 0
: > /run/updates; echo 203.0.113.30 > /run/ip; vpn-endpoint-sync >/dev/null
ok "  a new IP changes the record" "$(cut -c1-6 /run/updates),$(awk '$1=="vpn.example.com" {print $2}' /run/dns),$(addr)" "cf PUT,203.0.113.30,vpn.example.comx10"

# ---- subscriptions: a certificate for the name, and the address has it
bin lego <<'X'
#!/bin/bash
echo "$*" >> /run/lego
while [ $# -gt 0 ]; do case "$1" in --path) p=$2 ;; --domains) d=$2 ;; esac; shift; done
mkdir -p "$p/certificates"; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 6 -keyout "$p/certificates/$d.key" -out "$p/certificates/$d.crt" -subj /CN=x 2>/dev/null
X
vpn-sub enable lab --accept-tos >/dev/null 2>&1; ok "subscriptions on the name" "$?,$(vpn-sub status | cut -f4),$(grep -c shortlived /run/lego)" "0,vpn.example.com,0"
ok "  its address" "$(vpn-sub link phone | cut -d/ -f1-3)" "https://vpn.example.com:8446"

# ---- off: the IP everywhere again
: > /run/calls; vpn-ddns off > /run/out 2>&1
ok "off" "$?,$(addr)" "0,203.0.113.30x10"
ok "  says so" "$(grep -c 'dynamic DNS is off: profiles and links use 203.0.113.30 again; vpn.example.com still leads to it until you change it' /run/out)" 1
ok "  the token is gone" "$(ls /etc/vpn-sync/ddns.conf /var/lib/vpn-sync/ddns.state 2>/dev/null),$(vpn-ddns status)" ",DDNS	off"
ok "  and the subscriptions move" "$(grep -c 'start --no-block vpnsync-sub-renew.service' /run/calls),$(grep -c 'subscription addresses become https://203.0.113.30:8446/' /run/out)" 1,1
: > /run/lego; vpn-sub renew >/dev/null 2>&1; ok "  to a certificate for the IP" "$(vpn-sub status | cut -f4),$(grep -c 'shortlived' /run/lego)" "203.0.113.30,1"
ok "  its address" "$(vpn-sub link phone | cut -d/ -f1-3)" "https://203.0.113.30:8446"
out=$(vpn-endpoint-sync); ok "  nothing more to do" "$(head -1 <<< "$out")" "up to date: all configs use 203.0.113.30"
ok "  the name of its own still stays" "$(sed -n 's/^remote //p' $P/tv.ovpn)" "me.example 1194"
vpn-ddns off >/dev/null; ok "off again" $? 0
# a name of this tool's that's left somewhere isn't kept, though it leads here
sed -i 's/^remote .*/remote tokyo.duckdns.org 1194/' $P/phone.ovpn; echo "tokyo.duckdns.org 203.0.113.30" >> /run/dns
vpn-endpoint-sync >/dev/null; ok "a name of its own from before goes" "$(sed -n 's/^remote //p' $P/phone.ovpn)" "203.0.113.30 1194"

# ---- a name of your own: no provider is asked, it has to lead here already, and later it is only looked up
: > /run/updates; : > /run/curl-args
VPN_DDNS_WAIT=2 vpn-ddns set own home.mine.example < /dev/null > /run/out 2>&1
ok "a name of your own that doesn't lead here" "$?,$(grep -c "home.mine.example doesn't lead to 203.0.113.30 yet (public resolvers say nothing); nothing was changed: give it an A record for 203.0.113.30 where you keep your DNS, and try again" /run/out)" 70,1
ok "  nothing changed" "$(vpn-ddns status),$(addr)" "DDNS	off,203.0.113.30x10"
echo "home.mine.example 203.0.113.30" >> /run/dns
vpn-ddns set own Home.Mine.Example < /dev/null > /run/out 2>&1
ok "on, without a token" "$?,$(addr)" "0,home.mine.examplex10"
ok "  says whose it is to move" "$(grep -c 'home.mine.example is yours to keep pointed at this server: nothing here moves it' /run/out)" 1
ok "  no provider was asked" "$(wc -l < /run/updates),$(grep -c -E 'duckdns|api.cloudflare' /run/curl-args)" "0,0"
ok "  status" "$(vpn-ddns status | cut -f1-6,8 | tr '\t' ' ')" "DDNS on own home.mine.example 203.0.113.30 203.0.113.30 -"
ok "  no token is kept" "$(sed -n 's/^token=//p' /etc/vpn-sync/ddns.conf),$(stat -c %a /etc/vpn-sync/ddns.conf)" ",600"
# the IP changes: the profiles keep the name, and it says what to change (in the log once)
on=$(state); : > /run/log; echo 203.0.113.40 > /run/ip; out=$(vpn-endpoint-sync 2>&1)
ok "new IP: said, and nothing is moved" "$(grep -c "! dynamic DNS: home.mine.example is a name of your own, and it leads to 203.0.113.30, not to this server's IP 203.0.113.40: change its record where you keep your DNS" <<< "$out"),$(wc -l < /run/updates)" "1,0"
ok "  profiles keep the name" "$(state),$(addr)" "$on,home.mine.examplex10"
ok "  kept for the alert" "$(sed -n 's/^error=//p' /var/lib/vpn-sync/ddns.state)" "it leads to 203.0.113.30, not to this server's IP 203.0.113.40"
vpn-endpoint-sync >/dev/null 2>&1; ok "  logged once" "$(grep -c 'user.err dynamic DNS: home.mine.example is a name of your own' /run/log)" 1
ok "  status says so" "$(vpn-ddns status | cut -f5,6,8 | tr '\t' ' ')" "203.0.113.40 203.0.113.30 it leads to 203.0.113.30, not to this server's IP 203.0.113.40"
sed -i 's/^home.mine.example .*/home.mine.example 203.0.113.40/' /run/dns; out=$(vpn-endpoint-sync 2>&1)
ok "  its owner moved it" "$(grep -c 'dynamic DNS: home.mine.example leads to 203.0.113.40' <<< "$out"),$(sed -n 's/^error=//p' /var/lib/vpn-sync/ddns.state)" "1,"
out=$(vpn-endpoint-sync 2>&1); ok "  then nothing to say" "$(grep -c 'dynamic DNS' <<< "$out")" 0
printf 'address=2001:db8:2::9\n' > /etc/vpn-sync/ipv6.conf; vpn-ddns ipv6 > /run/out 2>&1
ok "  IPv6 on: says which record to add" "$?,$(grep -c 'give it an AAAA record for 2001:db8:2::9 where you keep your DNS' /run/out),$(wc -l < /run/updates)" "0,1,0"
rm -f /etc/vpn-sync/ipv6.conf; vpn-ddns ipv6 > /run/out 2>&1
ok "  IPv6 off: says which to take away" "$?,$(grep -c 'take its AAAA record away where you keep your DNS' /run/out)" "0,1"
vpn-ddns off > /run/out 2>&1; ok "  off" "$?,$(addr),$(vpn-ddns status)" "0,203.0.113.40x10,DDNS	off"
vpn-ddns set own 203.0.113.40 < /dev/null 2>/dev/null; ok "  an IP isn't a name" $? 64

# ---- this server's resolver remembers that the name didn't exist: it is asked second, and passed over when it says nothing
echo "late.mine.example 203.0.113.40" >> /run/dns
echo late.mine.example > /run/remembered; touch /run/flushable; : > /run/calls
VPN_DDNS_WAIT=5 vpn-ddns set own late.mine.example < /dev/null > /run/out 2>&1
ok "remembered here: forgotten, and on" "$?,$(grep -c 'resolvectl flush-caches' /run/calls),$(grep -c 'going by the public ones' /run/out),$(addr)" "0,1,0,late.mine.examplex10"
vpn-ddns off > /dev/null 2>&1
rm /run/flushable; echo late.mine.example > /run/remembered; : > /run/calls
VPN_DDNS_WAIT=9 vpn-ddns set own late.mine.example < /dev/null > /run/out 2>&1
ok "remembered further away: the public ones are gone by" "$?,$(grep -c "this server's resolver doesn't have late.mine.example yet (it can remember for a while that a name didn't exist): going by the public ones, which say 203.0.113.40" /run/out),$(addr)" "0,1,late.mine.examplex10"
ok "  forgetting was tried once" "$(grep -c 'resolvectl flush-caches' /run/calls)" 1
ok "  status goes by them too" "$(vpn-ddns status | cut -f1-6,8 | tr '\t' ' ')" "DDNS on own late.mine.example 203.0.113.40 203.0.113.40 -"
out=$(vpn-endpoint-sync 2>&1); ok "  and so does the look every 15 minutes" "$?,$(grep -c 'dynamic DNS' <<< "$out")" "0,0"
vpn-ddns off > /dev/null 2>&1
# with a provider too: turned on, and the name isn't pushed again every 15 minutes while this server doesn't see it
echo "$TOK" > /run/token-given; echo tokyo.duckdns.org > /run/remembered
VPN_DDNS_WAIT=9 on duckdns tokyo
ok "DuckDNS, remembered further away" "$?,$(grep -c 'going by the public ones' /run/out),$(addr)" "0,1,tokyo.duckdns.orgx10"
: > /run/updates; vpn-endpoint-sync > /dev/null 2>&1; ok "  nothing is pushed again" "$(wc -l < /run/updates)" 0
vpn-ddns off > /dev/null 2>&1; : > /run/remembered
# another address from this server's resolver is never passed over
echo "late.mine.example 198.51.100.7" > /run/dns-here
VPN_DDNS_WAIT=2 vpn-ddns set own late.mine.example < /dev/null > /run/out 2>&1
ok "another address here: not on" "$?,$(grep -c "late.mine.example doesn't lead to 203.0.113.40 for this server yet (its resolver says 198.51.100.7, public ones 203.0.113.40); nothing was changed: try again in a few minutes" /run/out),$(vpn-ddns status)" "70,1,DDNS	off"
echo "late.mine.example 127.0.1.1" > /run/dns-here
VPN_DDNS_WAIT=2 vpn-ddns set own late.mine.example < /dev/null > /run/out 2>&1
ok "  in its hosts file: says so" "$?,$(grep -c "(its resolver says 127.0.1.1, public ones 203.0.113.40); nothing was changed: this server's /etc/hosts gives the name that address: take that line out, and try again" /run/out)" "70,1"
# IPv6 on, and gone by the public ones: this server can't tell whether the name has its IPv6 record
rm /run/dns-here; echo late.mine.example > /run/remembered; printf 'address=2001:db8:2::9\n' > /etc/vpn-sync/ipv6.conf
VPN_DDNS_WAIT=9 vpn-ddns set own late.mine.example < /dev/null > /run/out 2>&1
ok "  IPv6 on: doesn't claim the IPv6 record is missing" "$?,$(grep -c "late.mine.example needs an AAAA record for 2001:db8:2::9 too (this server can't see yet whether it has one)" /run/out),$(grep -c 'give late.mine.example an AAAA record' /run/out)" "0,1,0"
rm -f /etc/vpn-sync/ipv6.conf; vpn-ddns off > /dev/null 2>&1
# the wait ends while this server's resolver says nothing: gone by the public ones then, without a third look
echo late.mine.example > /run/remembered
VPN_DDNS_WAIT=0 vpn-ddns set own late.mine.example < /dev/null > /run/out 2>&1
ok "  the wait is over: gone by the public ones at once" "$?,$(grep -c 'going by the public ones' /run/out)" "0,1"
vpn-ddns off > /dev/null 2>&1
# two addresses in public, and nothing here: not gone by
echo "late.mine.example 198.51.100.8" >> /run/dns; echo late.mine.example > /run/remembered
VPN_DDNS_WAIT=3 vpn-ddns set own late.mine.example < /dev/null > /run/out 2>&1
ok "  more than this server's IP in public: not gone by" "$?,$(grep -c "for this server yet (its resolver says nothing, public ones 198.51.100.8,203.0.113.40); nothing was changed: try again in a few minutes" /run/out),$(vpn-ddns status)" "70,1,DDNS	off"
: > /run/remembered; sed -i '/^late.mine.example /d' /run/dns

# ---- the copies a switch keeps while it works: gone when it went well, and the token is in none that stays
ok "no copy with the token is left on the disk" "$(grep -rl "$TOK" /root/vpn-sync-backups 2>/dev/null | wc -l)" 0
echo "$TOK" > /run/token-given; n=$(ls -d /root/vpn-sync-backups/ddns-* 2>/dev/null | wc -l)
on duckdns tokyo; vpn-ddns off >/dev/null
ok "nor a copy of the profiles each time it's turned on or off" "$(ls -d /root/vpn-sync-backups/ddns-* 2>/dev/null | wc -l)" "$n"

echo; [[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
