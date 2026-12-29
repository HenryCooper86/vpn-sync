#!/usr/bin/env bash
# The Pocket ID add-on, for real: it downloads the real program (two releases, checked against their SHA-256) and runs it
# in a container with systemd, with a second container as a stranger on the same network. Who becomes its admin, the
# one-time link, what leaves the server, its certificate, updates and failed ones, backup and restore, the name, removal.
#   tests/server/test_pocketid.sh [24.04 | debian:12]      (needs docker, and the network: Pocket ID is downloaded four times)
# Stand-ins: Let's Encrypt (lego: a certificate of a made-up authority), DuckDNS and the public resolvers (curl, getent),
# WireGuard, which a restore wants running, and the passkey itself, which only a browser can make: a row in Pocket ID's
# database takes its place. Everything it makes is called vpnsync-pocketid-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
T=vpnsync-pocketid
[[ $# -gt 0 ]] || set -- 24.04
OLDER=3.4.0          # the release before the one the add-on was made with
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
tmp=$(mktemp -d)
wipe() { docker rm -f $T-srv $T-stranger >/dev/null 2>&1; docker network rm $T-a >/dev/null 2>&1; }
trap 'wipe; docker rmi -f $T-img >/dev/null 2>&1; rm -rf "$tmp"' EXIT
s() { docker exec -i $T-srv bash -c "$1"; }
x() { docker exec -i $T-stranger bash -c "$1"; }
boot() { for _ in $(seq 60); do s 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && break; sleep 1; done; s 'mount --make-rshared /'; }          # (as on a server; systemd hands a unit its certificate through a mount)

image() { # image BASE: with systemd and what a VPN Sync server has
	local f="$tmp/img"; rm -rf "$f"; mkdir "$f"
	cat > "$f/Dockerfile" <<D
FROM $1
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl curl procps qrencode ca-certificates tar >/dev/null 2>&1
CMD ["/sbin/init"]
D
	docker build -q -t $T-img "$f" >/dev/null || { echo "FAIL no image for $1"; fails=$((fails + 1)); return 1; }
}

NAME=home-lab.duckdns.org OTHER=other-lab.duckdns.org P=8449 A=/etc/vpn-sync/addons V=/var/lib/vpnsync-pocketid
start() { # a server with WireGuard's devices (WireGuard itself isn't running), without dynamic DNS
	docker rm -f $T-srv >/dev/null 2>&1
	docker network inspect $T-a >/dev/null 2>&1 || docker network create $T-a >/dev/null
	docker run -d --name $T-srv --privileged --cgroupns private --network $T-a --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" $T-img >/dev/null
	IP=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-a\").IPAddress}}" $T-srv)
	boot
	s "install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons
		install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
		echo $IP | tee /run/ip > /var/lib/vpn-sync/endpoint; : > /run/dns; : > /run/lego-calls; touch /root/vpn-setup/wireguard-install.sh
		printf '# ENDPOINT $IP\n[Interface]\nAddress = 10.66.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
		printf '# BEGIN_PEER phone\n[Peer]\nPublicKey = P\nAllowedIPs = 10.66.0.2/32\n# END_PEER phone\n' >> /etc/wireguard/wg0.conf; printf '[Interface]\nAddress = 10.66.0.2/24\n[Peer]\nEndpoint = $IP:51820\n' > /root/vpn-setup/phone.conf; chmod 600 /etc/wireguard/wg0.conf /root/vpn-setup/phone.conf
		openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 99 -keyout /root/ca.key -out /root/ca.pem -subj '/CN=made up' 2>/dev/null"
	s 'cat > /etc/systemd/system/wg-quick@.service' <<'U'
[Service]
ExecStart=/usr/bin/python3 -c "import socket, time; s = socket.socket(2, 2); s.bind(('', 51820)); time.sleep(1e9)"
U
	# Let's Encrypt: good for /run/days days; nothing while /run/no-lego is there
	s 'cat > /usr/local/bin/lego; chmod +x /usr/local/bin/lego' <<'U'
#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in --path) p=$2 ;; --domains) d=$2 ;; esac; shift; done
echo "$p $d" >> /run/lego-calls
[ ! -e /run/no-lego ] || exit 1
mkdir -p "$p/certificates" "$p/accounts"; c="$p/certificates/$d" t=DNS; [[ "$d" =~ [a-z] ]] || t=IP
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$c.key" -subj /CN=x -out /run/lego.csr 2>/dev/null
openssl x509 -req -in /run/lego.csr -CA /root/ca.pem -CAkey /root/ca.key -CAcreateserial -days "$(cat /run/days 2>/dev/null || echo 90)" -extfile <(echo "subjectAltName=$t:$d") -out "$c.crt" 2>/dev/null
U
	# DuckDNS, the public resolvers and this server's own; which release of Pocket ID is the newest (/run/release); all else
	# is asked for real
	s 'cat > /usr/local/bin/getent; chmod +x /usr/local/bin/getent' <<'U'
#!/bin/bash
[ "$1" = ahostsv4 ] || exec /usr/bin/getent "$@"
ip=$(awk -v n="$2" '$1==n {print $2}' /run/dns | tail -1); [ -n "$ip" ] || exit 2
printf '%s       STREAM %s\n' "$ip" "$2"
U
	s 'cat > /usr/local/bin/curl; chmod +x /usr/local/bin/curl' <<'U'
#!/bin/bash
conf="" out="" url="" a=("$@")
while [ $# -gt 0 ]; do case "$1" in -K) conf=$(cat; echo .); conf=${conf%.}; K=1; shift ;; -o) out=$2; shift ;; http*://*) url=$1 ;; esac; shift; done
case "$url$conf" in
*https://www.duckdns.org/update*)
	d=$(sed 's/.*domains=\([^&]*\).*/\1/;q' <<< "$conf"); ip=$(sed 's/.*ip=\([^&"]*\).*/\1/;q' <<< "$conf")
	echo "$d.duckdns.org $ip" >> /run/dns; echo OK; exit ;;
*checkip.amazonaws.com*|*ipify*|*icanhazip*) cat /run/ip; exit ;;
https://cloudflare-dns.com/*|https://dns.google/*)
	n=$(sed 's/.*name=\([^&]*\).*/\1/' <<< "$url"); ip=$(awk -v n="$n" '$1==n {print $2}' /run/dns | tail -1)
	printf '{"Status":0,"Answer":[{"name":"%s.","type":1,"TTL":60,"data":"%s"}]}\n' "$n" "$ip"; exit ;;
*/repos/pocket-id/pocket-id/releases/latest) if [ -s /run/release ]; then if [ -n "$out" ]; then cp /run/release "$out"; else cat /run/release; fi; exit; fi ;;
esac
if [ -n "${K:-}" ]; then printf '%s' "$conf" | /usr/bin/curl "${a[@]}"; else exec /usr/bin/curl "${a[@]}"; fi
U
	# release VERSION: that one is the newest. broken: a made-up 9.9.9 that changes the database and doesn't start
	s 'cat > /root/release; chmod +x /root/release' <<'U'
#!/bin/bash
a=arm64; [ "$(uname -m)" != x86_64 ] || a=amd64; f=pocket-id_linux_$a
case "$1" in
newest) : > /run/release; exit ;;
broken)
	mkdir -p /srv/r; printf '#!/bin/bash\n[ "$1" != version ] || { echo "pocket-id 9.9.9"; exit; }\nfor f in /var/lib/vpnsync-pocketid/data/pocket-id.db*; do echo broken > $f; done\nexit 1\n' > /srv/r/$f
	systemctl is-active -q files || systemd-run -q --unit=files python3 -m http.server 8099 --bind 127.0.0.1 --directory /srv/r; sleep 1
	v=9.9.9 u=http://127.0.0.1:8099/$f sum=$(sha256sum < /srv/r/$f | cut -d' ' -f1) ;;
*)	v=$1 u=https://github.com/pocket-id/pocket-id/releases/download/v$1; sum=$(/usr/bin/curl -fsSL "$u/checksums.txt" | awk -v f=$f '{ sub(/.*\//, "", $2); if ($2 == f) print $1 }'); u=$u/$f ;;
esac
[ -n "$sum" ] || exit 1
printf '{"tag_name":"v%s","assets":[{"name":"%s","digest":"sha256:%s","browser_download_url":"%s"}]}' $v $f "$sum" "$u" > /run/release
U
	# what the tests ask of it. web PATH [CURL OPTIONS]: as a browser would, by its name and with its certificate checked
	s 'cat > /root/f' <<'U'
A=/etc/vpn-sync/addons V=/var/lib/vpnsync-pocketid
name() { sed -n 's/^name=//p' $A/pocketid/conf; }
web() { local p=$1; shift; /usr/bin/curl -s -m 20 --cacert /root/ca.pem --resolve "$(name):${PORT:-8449}:127.0.0.1" -H 'Content-Type: application/json' "$@" "https://$(name):${PORT:-8449}$p"; }
code() { web "$@" -o /dev/null -w '%{http_code}'; }
info() { vpn-addon info pocketid | sed -n "s/^$1=//p"; }
signin() { local l; l=${1:-$(info SIGNIN)}; web /api/one-time-access-token -c /root/jar -d "{\"token\":\"${l##*/}\"}" "${@:2}"; }
key() { python3 -I -c 'import json, sys
d = json.load(sys.stdin)
for k in sys.argv[1:]: d = d[int(k)] if isinstance(d, list) else d.get(k)
print(d)' "$@" 2>/dev/null; }
db() { runuser -u vpnsync-pocketid -- python3 -I -c 'import sqlite3, sys
c = sqlite3.connect("/var/lib/vpnsync-pocketid/data/pocket-id.db", timeout=20)
print(",".join(str(v) for r in c.execute(sys.argv[1]).fetchall() for v in r)); c.commit()' "$1"; }
# (a stand-in for a passkey: only a browser with an authenticator can make a real one)
passkey() { db "INSERT INTO webauthn_credentials (id, created_at, name, credential_id, public_key, attestation_type, transport, user_id) SELECT lower(hex(randomblob(16))), $(date +%s), 'stand-in', randomblob(16), randomblob(16), 'none', '[]', id FROM users WHERE username = 'admin'"; }
served() { openssl s_client -connect 127.0.0.1:8449 -servername "$(name)" </dev/null 2>/dev/null | openssl x509 -noout -fingerprint; }
pid() { systemctl show -p MainPID --value vpnsync-pocketid; }
mem() { awk '/^VmRSS/ { printf "%d MB", $2 / 1024 }' /proc/$(pid)/status; }
settled() { local _; for _ in $(seq 60); do [ "$(systemctl is-active vpnsync-pocketid-renew.service)" = activating ] || { sleep 1; [ "$(systemctl is-active vpnsync-pocketid-renew.service)" = activating ] || return 0; }; sleep 1; done; }
left() { find / -xdev \( -path /proc -o -path /repo \) -prune -o -iname '*pocket*' -print 2>/dev/null | grep -vE '^(/usr/local/lib/vpn-sync/addons/pocketid.sh$|/usr/share/mime/|/srv/r/)'; getent passwd vpnsync-pocketid; iptables -S | grep -E 'dport (8449|80) '; ls /etc/vpn-sync/addons; }
U
}
f() { s ". /root/f; $1"; }
ddns() { s "echo 0123456789abcdef-TOKEN-fedcba9876543210 | vpn-ddns set duckdns $1" > "$tmp/ddns" 2>&1; }

pocketid() {
	local rc link k n was
	echo "== Pocket ID on $1"
	image "$1" || return
	wipe; start

	# ---- what it wants first
	ok "it's in the catalog, with the port of its certificate's checks" "$(s 'vpn-addon catalog' | awk -F'\t' '$2=="pocketid" {print $3, $4, $5, $6}')" "service 0 tcp 8449 tcp 80 Pocket ID"
	s 'vpn-addon install pocketid --accept-tos' > "$tmp/o" 2>&1; ok "without dynamic DNS: refused, in a sentence" "$?,$(grep -c "^Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one$" "$tmp/o")" 1,1
	ddns home-lab; ok "(dynamic DNS is on)" "$?,$(s 'vpn-ddns status' | cut -f2,4)" "0,on	$NAME"
	s 'vpn-addon install pocketid' > "$tmp/o" 2>&1; ok "without Let's Encrypt's terms: refused" "$?,$(grep -c 'needs --accept-tos: read https://letsencrypt.org/repository/ first' "$tmp/o"),$(s 'wc -l < /run/lego-calls')" 1,1,0
	s 'vpn-addon install pocketid --accept-tos --port 80' > "$tmp/o" 2>&1; ok "on TCP 80: refused" "$?,$(grep -c "TCP 80 is for the certificate's checks" "$tmp/o")" 1,1
	s 'touch /run/no-lego; vpn-addon install pocketid --accept-tos; rc=$?; rm /run/no-lego; exit $rc' > "$tmp/o" 2>&1
	ok "without a certificate: not installed, and nothing is left" "$?,$(grep -c "Let's Encrypt didn't give a certificate for $NAME" "$tmp/o"),$(f left)" 1,1,

	# ---- an older one first: updates
	s "/root/release $OLDER && vpn-addon install pocketid --accept-tos" > "$tmp/o" 2>&1; ok "the release before: installed" "$?,$(s '/opt/pocket-id/pocket-id version')" "0,pocket-id $OLDER"; grep -q '^INSTALLED=pocketid' "$tmp/o" || tail -n 8 "$tmp/o"
	f 'signin >/dev/null; web /api/admin/users -b /root/jar -d "{\"username\":\"ada\",\"firstName\":\"Ada\"}" >/dev/null'; ok "(its admin adds someone)" "$(f 'db "SELECT username FROM users ORDER BY username"')" ada,admin
	s '/root/release broken; vpn-update apply pocketid' > "$tmp/o" 2>&1; ok "a newer one that breaks the database and doesn't start: not updated" "$?,$(grep -c 'putting Pocket ID .* back' "$tmp/o"),$(grep -c 'Pocket ID runs again, as before' "$tmp/o")" 70,1,1
	ok "  the old one runs, with its data" "$(s '/opt/pocket-id/pocket-id version'),$(f 'code /healthz'),$(f 'db "SELECT username FROM users ORDER BY username"'),$(s "ls $V /opt/pocket-id | paste -sd' '")" "pocket-id $OLDER,204,ada,admin,/opt/pocket-id: pocket-id  $V: data tls"
	s '/root/release newest; vpn-update check --now' > "$tmp/o" 2>&1; ok "the newest is found" "$(grep '^UPDATE	pocketid' "$tmp/o" | cut -f3,4,6),$(s 'vpn-status' | awk -F'\t' '$1=="UPKEEP" {print $4}')" "Pocket ID	$OLDER	1,1"
	# (as a power cut in the middle of one leaves it: the new program in place, the database half changed)
	s "bash /usr/local/lib/vpn-sync/addons/pocketid.sh freeze; cd /opt/pocket-id; ln pocket-id pocket-id.vpnsync-old; printf '#!/bin/bash\nexit 1\n' > new; chmod 755 new; mv new pocket-id; for f in $V/data/pocket-id.db*; do echo broken > \$f; done; systemctl start vpnsync-pocketid 2>/dev/null"
	s 'vpn-update apply all' > "$tmp/o" 2>&1; ok "and applied, also after one that was cut off half way" "$?,$(grep '^UPDATED' "$tmp/o" | cut -f2,3),$(f 'code /healthz')" "0,pocketid	$OLDER,204"
	n=$(s '/opt/pocket-id/pocket-id version'); echo "     (from $OLDER to ${n#pocket-id })"
	ok "  with its data, and without the copy from before" "$(f 'db "SELECT username FROM users ORDER BY username"'),$(s "ls $V /opt/pocket-id | paste -sd' '")" "ada,admin,/opt/pocket-id: pocket-id  $V: data tls"
	s 'vpn-update apply pocketid' > "$tmp/o" 2>&1; ok "  again: it's current" "$?,$(cut -f1,2 "$tmp/o")" "0,CURRENT	pocketid"
	s 'vpn-addon uninstall pocketid' > "$tmp/o" 2>&1; ok "removed: nothing is left" "$?,$(f left)" 0,

	# ---- the newest, with strangers at the door all the while: one on the network, one on the server
	docker run -d --name $T-stranger --network $T-a $T-img sleep 3600 >/dev/null
	x "cat > /tmp/try; bash /tmp/try > /dev/null 2>&1 &" <<U
while [ ! -e /tmp/stop ]; do for u in https http; do
	echo "\$u \$(curl -sk -m 2 -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"username":"evil","firstName":"Evil","email":"evil@example.org"}' \$u://$IP:$P/api/signup/setup)" >> /tmp/seen
done; done
U
	s 'cat > /root/try; systemd-run -q --unit=try -p User=nobody bash /root/try 2>/dev/null || true; chmod 755 /root; systemctl restart try 2>/dev/null || systemd-run -q --unit=try2 -p User=nobody bash -c "$(cat /root/try)"' <<'U'
while :; do
	for o in "https://127.0.0.1:8449" "--unix-socket /var/lib/vpnsync-pocketid/data/setup.sock http://x"; do          # (split into words)
		echo "TRY $(/usr/bin/curl -sk -m 2 -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"username":"evil","firstName":"Evil"}' $o/api/signup/setup)"
	done
done
U
	s 'vpn-addon install pocketid --accept-tos' > "$tmp/o" 2>&1; ok "the newest: installed (the real download)" "$?,$(grep -c '^INSTALLED=pocketid' "$tmp/o")" 0,1; grep -q '^INSTALLED=pocketid' "$tmp/o" || tail -n 8 "$tmp/o"
	sleep 3; x 'touch /tmp/stop'; s 'systemctl stop try try2 2>/dev/null; journalctl -o cat -u try -u try2 | grep "^TRY" > /root/seen'
	ok "the stranger on the network knocked, before and after, and was always refused" "$(x 'grep -c " 000$" /tmp/seen' | awk '{print ($1 > 20)}'),$(x 'grep -cE " 4[0-9][0-9]$" /tmp/seen' | awk '{print ($1 > 0)}'),$(x 'grep -vcE " (000|4[0-9][0-9]|503)$" /tmp/seen')" 1,1,0
	ok "the one on the server too, who also tried its socket" "$(s 'grep -c 000 /root/seen' | awk '{print ($1 > 20)}'),$(s 'grep -vcE "TRY (000|4[0-9][0-9]|503)$" /root/seen')" 1,0
	ok "right after: nobody can set it up, or sign up" "$(f 'code /api/signup/setup'),$(f "code /api/signup/setup -d '{\"username\":\"evil\",\"firstName\":\"Evil\"}'"),$(f "code /api/signup -d '{\"username\":\"evil\",\"firstName\":\"Evil\"}'" | cut -c1)" 404,409,4
	ok "it has one user, its admin" "$(f 'db "SELECT username, is_admin FROM users"')" admin,1
	ok "the key it was set up with is gone" "$(s "grep -c -E 'STATIC_API_KEY|UNIX_SOCKET' $A/pocketid/env; ls $V/data | grep -c sock" | paste -sd, -)" 0,0

	# ---- how it runs
	ok "it runs as its own user, at every start" "$(s 'systemctl is-active vpnsync-pocketid; systemctl is-enabled vpnsync-pocketid; systemctl is-enabled vpnsync-pocketid-renew.timer; ps -o user:20= -p $(systemctl show -p MainPID --value vpnsync-pocketid)' | paste -sd, -)" active,enabled,enabled,vpnsync-pocketid
	ok "who can't sign in to the server" "$(s 'getent passwd vpnsync-pocketid' | cut -d: -f6,7)" /:/usr/sbin/nologin
	ok "HTTPS by its name, with the certificate; apps find it there" "$(f 'code /healthz'),$(f 'web /.well-known/openid-configuration' | f 'key issuer')" "204,https://$NAME:$P"
	ok "the firewall has its port, and the one of the checks" "$(s "iptables -S INPUT | grep -oE 'dport [0-9]+' | sort -u | paste -sd, -"),$(s 'vpn-status' | awk -F'\t' '$1=="PORT" && $2=="pocketid" {print $3 $4}' | paste -sd, -)" "dport 80,dport 8449,tcp8449,tcp80"
	ok "keys and settings are root's only" "$(s "stat -c '%a %U:%G' $A/pocketid $A/pocketid/env $A/pocketid/key $A/pocketid/conf | sort -u | paste -sd, -")" "600 root:root,700 root:root"
	ok "its data is its own, the certificate is only read" "$(s "stat -c '%a %U:%G' $V $V/data $V/data/pocket-id.db $V/tls $V/tls/key.pem | paste -sd, -")" "750 root:vpnsync-pocketid,700 vpnsync-pocketid:vpnsync-pocketid,600 vpnsync-pocketid:vpnsync-pocketid,750 root:vpnsync-pocketid,640 root:vpnsync-pocketid"
	ok "nobody else reads them, and its program is root's" "$(s "runuser -u nobody -- cat $V/data/pocket-id.db $V/tls/key.pem $A/pocketid/env 2>/dev/null | wc -c; stat -c '%a %U' /opt/pocket-id/pocket-id" | paste -sd, -)" "0,755 root"
	k=$(s "cat $A/pocketid/key"); ok "its key is on no command line and in no log" "$(s 'ps axww -o args; journalctl --no-pager' | grep -cF "$k")" 0
	n=$(s 'systemd-analyze security vpnsync-pocketid --no-pager 2>/dev/null | tail -n 1' | grep -oE '[0-9]+\.[0-9]+'); ok "its sandbox ($n of 10 exposed, by systemd's count)" "$(awk -v n="${n:-10}" 'BEGIN { print (n < 2.5) }')" 1
	echo "     (memory after start: $(f mem))"

	# ---- what leaves the server
	ok "its switches" "$(s "grep -cxE 'ANALYTICS_DISABLED=true|VERSION_CHECK_DISABLED=true|FIDO_MDS_URL=disabled|FIDO_CMDS_URL=disabled|ICON_LIBRARY_URL=disabled|MAXMIND_LICENSE_KEY=|ALLOW_USER_SIGNUPS=disabled|REQUIRE_USER_EMAIL=false' $A/pocketid/env")" 8
	s 'for p in "-p udp --dport 53" "! -o lo"; do iptables -I OUTPUT -m owner --uid-owner vpnsync-pocketid $p -m conntrack --ctstate NEW; done; systemctl restart vpnsync-pocketid'; f 'for i in 1 2 3; do code /healthz >/dev/null; code / >/dev/null; code /api/application-configuration >/dev/null; done'
	out() { s "iptables -nvxL OUTPUT | awk '/owner UID/ { n += \$1 } END { print n + 0 }'"; }
	sleep 60; ok "a minute after a start it has asked no name and called nobody" "$(out)" 0
	s "runuser -u vpnsync-pocketid -- /usr/bin/curl -s -m 2 http://192.0.2.1/ >/dev/null"; ok "  (one that does is counted)" "$(( $(out) > 0 ))" 1
	s 'iptables -F OUTPUT'

	# ---- the one-time link
	s 'vpn-addon info pocketid' > "$tmp/o"; link=$(sed -n 's/^SIGNIN=//p' "$tmp/o")
	ok "its panel, and a one-time link for its admin" "$(grep '^PANEL=' "$tmp/o"),$(grep -cE "^SIGNIN=https://$NAME:$P/lc/[A-Za-z0-9]{12}$" "$tmp/o"),$(grep -c '^NOTE=Open the sign-in link and add a passkey' "$tmp/o")" "PANEL=https://$NAME:$P,1,1"
	ok "  another one each time" "$([[ -n "$link" && "$(f 'info SIGNIN')" != "$link" ]] && echo yes)" yes
	ok "the link signs in, as the admin" "$(f "signin '$link'" | f 'key isAdmin'),$(f 'web /api/users/me -b /root/jar' | f 'key username'),$(f 'code /api/admin/users -b /root/jar')" True,admin,200
	ok "  once" "$(f "signin '$link' -c /dev/null -o /dev/null -w '%{http_code}'" | cut -c1),$(f 'code /api/admin/users')" 4,401
	ok "the admin can add a passkey then" "$(f 'code /api/webauthn/register/start -b /root/jar')" 200
	f 'web /api/admin/users -b /root/jar -d "{\"username\":\"ada\",\"firstName\":\"Ada\"}" >/dev/null; web /api/admin/clients -b /root/jar -d "{\"name\":\"Wiki\",\"callbackURLs\":[\"https://wiki.example.org/cb\"]}" >/dev/null'
	ok "(someone and an app are added)" "$(f 'db "SELECT username FROM users ORDER BY username"'),$(f 'db "SELECT name FROM clients"')" ada,admin,Wiki
	echo "     (memory after sign-ins: $(f mem))"
	audit() { s 'vpn-audit' | awk -F'\t' '$3=="pocketid" {print $2}'; }
	ok "the audit: no passkey yet is fine for a day, not longer" "$(audit),$(s "sed -i 's/^made=.*/made=1700000000/' $A/pocketid/conf"; audit)" ok,warn
	ok "  its files are as they should be" "$(s 'vpn-audit' | awk -F'\t' '$3=="file_perms" {print $2}')" ok
	f passkey; ok "with a passkey: no link any more, and nothing to say" "$(s 'vpn-addon info pocketid' | paste -sd, -),$(audit)" "PANEL=https://$NAME:$P,ok"
	s 'vpn-addon service pocketid stop' >/dev/null; ok "stopped: it says so, and so does the audit" "$(s 'vpn-addon info pocketid' | tail -n 1),$(audit)" "NOTE=Pocket ID isn't running.,warn"; s 'vpn-addon service pocketid start' >/dev/null

	# ---- the certificate
	was=$(f 'pid; served' | paste -sd' ' -); n=$(s 'wc -l < /run/lego-calls'); s 'systemctl start vpnsync-pocketid-renew'
	ok "the certificate isn't due: left alone" "$(s 'wc -l < /run/lego-calls'),$(f 'pid; served' | paste -sd' ' -)" "$n,$was"
	s "echo 90 > /run/days; c=$A/pocketid/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; systemctl start vpnsync-pocketid-renew"; sleep 3
	ok "due: a new one, served by the same process" "$(f pid),$([[ "$(f 'pid; served' | paste -sd' ' -)" != "$was" ]] && echo new),$(f 'code /healthz')" "${was%% *},new,204"
	s "touch /run/no-lego; c=$A/pocketid/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; bash /usr/local/lib/vpn-sync/addons/pocketid.sh renew" > "$tmp/o" 2>&1; ok "Let's Encrypt doesn't answer: it says so, and is tried again" "$?,$(grep -c "the certificate wasn't renewed; it ends 20" "$tmp/o"),$(s "rm /run/no-lego; systemctl start vpnsync-pocketid-renew; echo \$?")" 1,1,0

	# ---- with the subscriptions: one certificate
	n=$(s 'wc -l < /run/lego-calls'); s 'vpn-sub enable lab --accept-tos' > "$tmp/o" 2>&1; ok "subscriptions go on beside it" "$?,$(s 'vpn-sub status' | cut -f2,4)" "0,on	$NAME"; f settled
	ok "  they have the certificate now, and TCP 80" "$(s "ls -d $A/pocketid/lego 2>/dev/null; cmp /etc/vpn-sync/sub/lego/certificates/$NAME.crt $V/tls/cert.pem && echo same; sed -n 's/^PORTS=//p' $A/pocketid.conf" | paste -sd, -),$(f 'code /healthz')" 'same,"tcp 8449",204'
	s "c=/etc/vpn-sync/sub/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; vpn-sub renew" >/dev/null 2>&1; f settled; sleep 3
	ok "  renewed by them: Pocket ID serves the new one" "$(f 'code /healthz'),$(f served)" "204,$(s "openssl x509 -noout -fingerprint -in /etc/vpn-sync/sub/lego/certificates/$NAME.crt")"
	s 'touch /etc/vpn-sync/sub/lego-ours; vpn-sub disable' > "$tmp/o" 2>&1; n=$(s 'wc -l < /run/lego-calls'); s 'systemctl start vpnsync-pocketid-renew'
	ok "they go off again: it keeps the certificate, lego and TCP 80" "$(s "ls /usr/local/bin/lego $A/pocketid/lego-ours | wc -l; sed -n 's/^PORTS=//p' $A/pocketid.conf; iptables -S INPUT | grep -cE 'dport (80|8449) '" | paste -sd, -),$(( $(s 'wc -l < /run/lego-calls') - n )),$(f 'code /healthz')" '2,"tcp 8449 tcp 80",2,0,204'

	# ---- a backup, and a fresh server
	s 'vpn-backup create > /root/b.tgz'; ok "a backup" "$?" 0; docker cp -q $T-srv:/root/b.tgz "$tmp/b.tgz"
	ok "it's in it: its export, key and name, and not its certificate" "$(tar xzOf "$tmp/b.tgz" manifest | grep -E '^(format|addon) ' | paste -sd, -),$(tar tzf "$tmp/b.tgz" | grep '^addons/pocketid/.' | sort | paste -sd, -)" "format 2,addon pocketid 8449 $NAME,addons/pocketid/conf,addons/pocketid/export.zip,addons/pocketid/key"
	start; docker cp -q "$tmp/b.tgz" $T-srv:/root/b.tgz
	s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; ok "a fresh server: restored, once it has the name" "$?,$(grep -c '^RESTORED=' "$tmp/o"),$(grep "Pocket ID: restored" "$tmp/o"),$(s 'vpn-ddns status' | cut -f4)" "0,1,Pocket ID: restored, on $NAME,$NAME"; grep -q 'Pocket ID: restored' "$tmp/o" || tail -n 12 "$tmp/o"
	ok "the users, the app and the passkey are back" "$(f 'db "SELECT username FROM users ORDER BY username"'),$(f 'db "SELECT name FROM clients"'),$(f 'db "SELECT name FROM webauthn_credentials"'),$(s "cat $A/pocketid/key")" "ada,admin,Wiki,stand-in,$k"
	ok "  it answers, still closed to strangers, and needs no new passkey" "$(f 'code /healthz'),$(f "code /api/signup/setup -d '{\"username\":\"evil\",\"firstName\":\"Evil\"}'"),$(s 'vpn-addon info pocketid' | paste -sd, -)" "204,409,PANEL=https://$NAME:$P"
	f 'db "DELETE FROM clients"' >/dev/null; s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; ok "over one that's here: the backup's" "$?,$(grep -c '^Pocket ID: restored' "$tmp/o"),$(f 'db "SELECT name FROM clients"')" 0,1,Wiki
	mkdir "$tmp/m"; COPYFILE_DISABLE=1 tar xzf "$tmp/b.tgz" -C "$tmp/m"; echo broken > "$tmp/m/addons/pocketid/export.zip"
	( cd "$tmp/m" && COPYFILE_DISABLE=1 tar czf ../bad.tgz manifest $(ls | grep -v manifest) ); docker cp -q "$tmp/bad.tgz" $T-srv:/root/bad.tgz
	s "vpn-backup restore --ip $IP < /root/bad.tgz" > "$tmp/o" 2>&1; ok "one that can't be read: it says so, and stays as it was" "$?,$(grep -c "^! Pocket ID wasn't restored: .*It's here as it was" "$tmp/o"),$(f 'code /healthz'),$(f 'db "SELECT name FROM clients"'),$(s "ls $V | paste -sd' '")" "0,1,204,Wiki,data tls"

	# ---- another name
	ddns other-lab; ok "another name: it says what that does to passkeys" "$?,$(grep -c "^Pocket ID moves to $OTHER once there is a certificate for it (a few minutes): passkeys made for $NAME stop working then" "$tmp/ddns")" 0,1
	for _ in $(seq 30); do [[ "$(f name)" == "$OTHER" ]] && break; sleep 1; done; f settled
	ok "  it's there, with a certificate for it, and its data" "$(f 'code /healthz'),$(f 'web /.well-known/openid-configuration' | f 'key issuer'),$(f 'db "SELECT name FROM clients"')" "204,https://$OTHER:$P,Wiki"
	ok "  and a one-time link again, as the passkey was for the old name" "$(s 'vpn-addon info pocketid' | grep -cE "^SIGNIN=https://$OTHER:$P/lc/")" 1
	f 'signin >/dev/null'; ok "  which works" "$(f 'web /api/users/me -b /root/jar' | f 'key username')" admin
	s 'vpn-ddns off' > "$tmp/o" 2>&1; ok "dynamic DNS off: it says so, and Pocket ID stays on the name it has" "$?,$(grep -c "^Pocket ID stays on $OTHER: it and its passkeys stop working when that name no longer leads here" "$tmp/o"),$(f 'code /healthz')" 0,1,204
	f passkey; ok "  so does its info" "$(s 'vpn-addon info pocketid' | tail -n 1)" "NOTE=Dynamic DNS is off. Pocket ID and its passkeys work only while $OTHER still leads to this server: turn dynamic DNS on again with that name."

	# ---- out again
	ddns other-lab; s 'vpn-sub enable lab --accept-tos' >/dev/null 2>&1; f settled
	s "touch $A/pocketid/lego-ours; vpn-addon uninstall pocketid" > "$tmp/o" 2>&1; ok "removed with the subscriptions on: nothing is left but what's theirs" "$?,$(f left | grep -v 'dport 80 '),$(s "ls /usr/local/bin/lego /etc/vpn-sync/sub/lego-ours /etc/vpn-sync/sub/lego/certificates/$OTHER.crt | wc -l; systemctl is-active vpnsync-sub; iptables -S INPUT | grep -c 'dport 80 '" | paste -sd, -)" 0,,3,active,1
	s 'vpn-addon install pocketid' > "$tmp/o" 2>&1; ok "installed again beside them: the terms were accepted, and it has their certificate" "$?,$(s "ls -d $A/pocketid/lego 2>/dev/null; sed -n 's/^PORTS=//p' $A/pocketid.conf" | paste -sd, -),$(f 'code /healthz')" '0,"tcp 8449",204'
	s 'vpn-uninstall' > "$tmp/o" 2>&1; ok "VPN Sync is taken off: Pocket ID runs on, and renews by itself" "$?,$(f 'code /healthz'),$(s "ls /usr/local/sbin/ | grep -c vpn-; systemctl start vpnsync-pocketid-renew; echo \$?; ls -d $A/pocketid/lego" | paste -sd, -)" "0,204,0,0,$A/pocketid/lego"
	s 'install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/; vpn-uninstall --with-addons' > "$tmp/o" 2>&1
	ok "with its add-ons: nothing is left" "$?,$(f left 2>/dev/null),$(s 'ls -d /etc/vpn-sync /usr/local/lib/vpn-sync 2>/dev/null' | wc -l | tr -d ' ')" 0,,0
}

for t in "$@"; do [[ "$t" == *:* ]] || t=ubuntu:$t; pocketid "$t"; done
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
