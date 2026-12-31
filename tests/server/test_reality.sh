#!/usr/bin/env bash
# Reality, Hysteria2, Shadowsocks and TUIC for real: a server with systemd and the newest Xray and sing-box, a
# client with the links it makes, and a web server only the server reaches. What's counted and reported (on the
# sing-box add-ons, to the byte, with the counter's memory), another port and site, XHTTP, settings of an earlier
# version, port hopping. And the Android apps' own library (androidtunnel/cmd/try, tests/server/xray_try.sh) connects
# with each device's Reality, Hysteria2 and Shadowsocks link.
#   tests/server/test_reality.sh [debian] [debian13] [alma] [alma10] [fedora]     (all of them; needs docker, GitHub and
# www.microsoft.com; alma and fedora have firewalld)
# Everything it makes is called vpnsync-reality-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
T=vpnsync-reality
[[ $# -gt 0 ]] || set -- debian debian13 alma alma10 fedora
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
tmp=$(mktemp -d)
wipe() { docker rm -f $T-srv $T-cli $T-cli2 $T-web $T-try $T-build >/dev/null 2>&1; docker network rm $T-a $T-b $T-c >/dev/null 2>&1; }
trap 'wipe; docker rmi -f $T-img-debian $T-img-debian13 $T-img-alma $T-img-alma10 $T-img-fedora >/dev/null 2>&1; rm -rf "$tmp"' EXIT
s() { docker exec -i $T-srv bash -c "$1"; }
c() { docker exec -i $T-cli bash -c "$1"; }
# shellcheck source=tests/server/xray_try.sh
. tests/server/xray_try.sh
golden
image() {
	case "$1" in
	debian|debian13) printf 'FROM debian:%s\nENV DEBIAN_FRONTEND=noninteractive\nRUN apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl curl procps qrencode ca-certificates unzip tzdata >/dev/null 2>&1\nCMD ["/sbin/init"]\n' "$([[ $1 == debian13 ]] && echo 13 || echo 12)" ;;
	alma|alma10|fedora) base=almalinux/9-init; [[ $1 == alma10 ]] && base=almalinux/10-init; [[ $1 != fedora ]] || base=fedora
		printf 'FROM %s\nRUN dnf install -y -q epel-release >/dev/null 2>&1; dnf install -y -q systemd iproute iptables-nft python3 openssl procps-ng qrencode firewalld tar unzip findutils diffutils >/dev/null\nCMD ["/sbin/init"]\n' "$base" ;;
	esac | docker build -q -t $T-img-$1 - >/dev/null
}
# the client: one program for one link, SOCKS on 1080 (Xray) or 1081 (sing-box)
cat > "$tmp/link.py" <<'P'
import base64, json, sys, urllib.parse as u
l = u.urlparse(sys.argv[1]); q = dict(u.parse_qsl(l.query))
if l.scheme == "vless":
    user = {"id": l.username, "encryption": "none"}
    if q.get("flow"): user["flow"] = q["flow"]
    st = {"network": "xhttp" if q["type"] == "xhttp" else "tcp", "security": "reality",
          "realitySettings": {"serverName": q["sni"], "fingerprint": q["fp"], "publicKey": q["pbk"], "shortId": q["sid"]}}
    if q["type"] == "xhttp": st["xhttpSettings"] = {"path": q["path"]}
    print(json.dumps({"log": {"loglevel": "warning"}, "inbounds": [{"listen": "127.0.0.1", "port": 1080, "protocol": "socks"}],
        "outbounds": [{"protocol": "vless", "settings": {"address": l.hostname, "port": l.port, **user}, "streamSettings": st}]}))
elif l.scheme == "ss":
    m, pw = base64.urlsafe_b64decode(l.username + "=" * (-len(l.username) % 4)).decode().split(":", 1)
    print(json.dumps({"inbounds": [{"type": "socks", "listen": "127.0.0.1", "listen_port": 1081}],
        "outbounds": [{"type": "shadowsocks", "server": l.hostname, "server_port": l.port, "method": m, "password": pw}]}))
elif l.scheme == "tuic":
    print(json.dumps({"inbounds": [{"type": "socks", "listen": "127.0.0.1", "listen_port": 1081}],
        "outbounds": [{"type": "tuic", "server": l.hostname, "server_port": l.port, "uuid": l.username, "password": u.unquote(l.password),
                       "congestion_control": q["congestion_control"], "udp_relay_mode": q["udp_relay_mode"],
                       "tls": {"enabled": True, "server_name": q["sni"], "insecure": True, "alpn": ["h3"]}}]}))
else:
    o = {"type": "hysteria2", "server": l.hostname, "password": u.unquote(l.username), "obfs": {"type": q["obfs"], "password": q["obfs-password"]},
         "tls": {"enabled": True, "server_name": q["sni"], "insecure": True, "alpn": ["h3"]}}
    if q.get("mport"): o["server_ports"] = [q["mport"].replace("-", ":")]          # (only through the range, then)
    else: o["server_port"] = l.port
    print(json.dumps({"inbounds": [{"type": "socks", "listen": "127.0.0.1", "listen_port": 1081}], "outbounds": [o]}))
P
use() { # use LINK: the client goes through it
	c 'pkill xray; pkill sing-box; sleep 0.5; true' >/dev/null 2>&1
	docker cp -q "$tmp/link.py" $T-cli:/link.py
	c "python3 /link.py '$1' > /c.json" || return 1
	if [[ "$1" == vless* ]]; then docker exec -d $T-cli /usr/local/bin/xray run -c /c.json; else docker exec -d $T-cli /usr/local/bin/sing-box run -c /c.json; fi
	sleep 2
}
get() { # get LINK BYTES [CURL OPTIONS]: how much came
	use "$1" || return
	c "curl -s -m 25 ${3:-} -x socks5h://127.0.0.1:$([[ "$1" == vless* ]] && echo 1080 || echo 1081) -o /dev/null -w '%{size_download}' http://$WEB:8000/$2" || true
}
used() { s 'vpn-usage report' | awk -F'\t' -v n="${1:-phone}" '$1=="USAGE" && $2==n { print $3 }'; }          # (to the device)
count() { s 'vpn-usage collect' >/dev/null 2>&1; used "${1:-phone}"; }
about() { awk -v a="${1:-0}" -v b="$2" 'BEGIN { print (a >= b && a < b * 1.1 + 200000) ? "yes" : "no: " a }'; }          # (with what's around it)
link() { s "cat /root/vpn-setup/reality/${1:-phone}.txt"; }
hlink() { s "cat /root/vpn-setup/addons/hysteria2/phone.txt"; }
hopping() { sed 's/&insecure=1/\&insecure=1\&mport=20000-20199/' <<< "$1"; }          # (the link with port hopping in it; not ${l/…/…}: bash 5.2 reads & there as "what matched")
pid() { s 'systemctl show -p MainPID --value xray'; }
fw() { s "iptables-save 2>/dev/null | grep -c -- '--dport $1 -j ACCEPT'; firewall-cmd --list-ports 2>/dev/null | tr ' ' '\n' | grep -cx '$1/tcp'" | awk '{ n+=$1 } END { print n+0 }'; }

# older SECONDS: time passes for what's kept of where devices were seen. Places at once takes 10 minutes of looks to be
# sure, and what a look sees has to be from now (vpn-report compares it with Xray's and sing-box's own times, so
# VPN_REPORT_NOW can't stand in): every time in places.json goes back by that much between two looks
older() {
	s "python3 - <<'P'
import json
p, n = '/var/lib/vpn-sync/report/places.json', $1
s = json.load(open(p))
s['last'] -= n; s['looks'] = [t - n for t in s['looks']]; s['began'] = {k: t - n for k, t in s['began'].items()}
for v in s['seen'].values():
    for x in v: x[0] -= n
for v in list(s['bytes'].values()): v[1] -= n
for v in s['noted'].values(): v[0] -= n
json.dump(s, open(p, 'w'))
P"
}
counted() { s 'cat /var/lib/vpn-sync/report/places.tsv' | awk -F'\t' '$1=="DEV" && $2=="phone" { print $3 }'; }
inuse() { s 'vpn-usage report' | awk -F'\t' '$1=="INUSE" && $2=="phone" { print $3; gsub(/,/, "\n", $4); print $4 }' | LC_ALL=C sort | paste -sd' ' -; }
paused() { s 'vpn-usage report' | awk -F'\t' '$1=="PAUSED" && $2=="phone" { print $3 }'; }
two() { printf '2\n%s\n%s\n' "$1" "$2" | LC_ALL=C sort | paste -sd' ' -; }          # (as inuse says two networks)
# up CLIENT SERVER_ADDRESS: both of the phone's links on it at once, started afresh; a request through each, and then a slow
# download through each, so that the connections are still there when the server looks
up() {
	local l h p
	l=$(link); h=$(hlink)
	docker cp -q "$tmp/link.py" $1:/link.py
	docker exec -i $1 bash -c "pkill curl; pkill xray; pkill sing-box; sleep 0.5; python3 /link.py '${l/@$IP:/@$2:}' > /c.json && python3 /link.py '${h/@$IP:/@$2:}' > /h.json"
	docker exec -d $1 /usr/local/bin/xray run -c /c.json; docker exec -d $1 /usr/local/bin/sing-box run -c /h.json
	sleep 2
	docker exec -i $1 bash -c "for p in 1080 1081; do curl -s -m 25 -x socks5h://127.0.0.1:\$p -o /dev/null -w '%{size_download} ' http://$WEB:8000/100; done"
	for p in 1080 1081; do docker exec -d $1 curl -s -m 60 --limit-rate 100k -x socks5h://127.0.0.1:$p -o /dev/null "http://$WEB:8000/60000000"; done
}
# look CLIENT...: they use it, and the server looks a moment later (the counter writes its file every 10 seconds)
look() {
	local x
	for x in "$@"; do
		[[ $x == $T-cli ]] && up $x $IP >> "$tmp/got" || up $x $IP2 >> "$tmp/got"
	done
	sleep 11
	s 'vpn-usage collect >/dev/null 2>&1; vpn-report collect'
}
began() { s "python3 -c 'import json; print(*sorted(json.load(open(\"/var/lib/vpn-sync/report/places.json\"))[\"began\"]), sep=\"\\n\")'" | grep '|phone|' | LC_ALL=C sort | paste -sd' ' -; }
# places at once, with the real Xray and sing-box: the address Xray gives for a connection just begun, and sing-box's
# "source" of one, are where the client is
places() {
	local i n1 n2
	docker network create --internal --subnet 11.55.66.0/24 $T-c >/dev/null; docker network connect $T-c $T-srv
	docker run -d --name $T-cli2 --network $T-c $T-img-debian sleep 100000 >/dev/null
	docker cp -q "$tmp/xray" $T-cli2:/usr/local/bin/xray; docker cp -q "$tmp/sb" $T-cli2:/usr/local/bin/sing-box
	IP2=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-c\").IPAddress}}" $T-srv)
	n1=${IP%.*}.0; n2=11.55.66.0
	rm -f "$tmp/got"; s 'rm -f /var/lib/vpn-sync/report/places.json /var/lib/vpn-sync/report/places.tsv'
	for i in 1 2 3 4 5 6; do [[ $i == 1 ]] || older 125; look $T-cli; done
	ok "one client: its network, from Xray's list and from sing-box's source" "$(began)" "reality|phone|$n1 sb-hysteria2|phone|$n1"
	ok "one place" "$(counted),$(inuse)" 1,
	s 'vpn-usage places phone 1 --action pause' >/dev/null 2>&1; ok "within a limit of 1" "$(paused)" ""
	s 'vpn-usage places phone none' >/dev/null 2>&1
	for i in 1 2 3 4 5 6; do older 125; look $T-cli $T-cli2; done
	ok "every request got through" "$(tr ' ' '\n' < "$tmp/got" | grep . | sort | uniq -c | awk '{ print $2 }')" 100
	ok "two clients: both networks, on each VPN" "$(began)" \
		"$(printf '%s\n' "reality|phone|$n1" "reality|phone|$n2" "sb-hysteria2|phone|$n1" "sb-hysteria2|phone|$n2" | LC_ALL=C sort | paste -sd' ' -)"
	ok "in use from two places" "$(counted),$(inuse)" "2,$(two $n1 $n2)"
	s 'vpn-usage places phone 1 --action pause' >/dev/null 2>&1; ok "over a limit of 1: paused" "$(paused)" places
	ok "and out" "$(get "$(link)" 100 '-m 4'),$(get "$(hlink)" 100 '-m 4')" 0,0
	s 'vpn-usage places phone none' >/dev/null 2>&1; ok "the limit gone: back" "$(paused),$(get "$(link)" 100),$(get "$(hlink)" 100)" ,100,100
	c 'pkill curl; pkill xray; pkill sing-box; true' >/dev/null 2>&1
	docker rm -f $T-cli2 >/dev/null; docker network disconnect $T-c $T-srv; docker network rm $T-c >/dev/null
}

# the Android apps' own library, with every device's links as the server has them now
apps() {
	local d
	try_up $T-a $T-img-debian || { ok "a device with the apps' library starts" no yes; return; }
	for d in phone tablet; do
		ok "the apps' library: Reality, $d's link" "$(tryit "$(link $d)" $WEB:8000 | cut -d' ' -f1,2)" "ok answered"
		ok "the apps' library: Hysteria2, $d's link" "$(tryit "$(s "cat /root/vpn-setup/addons/hysteria2/$d.txt")" $WEB:8000 | cut -d' ' -f1,2)" "ok answered"
		ok "the apps' library: Shadowsocks, $d's link" "$(tryit "$(s "cat /root/vpn-setup/addons/shadowsocks/$d.txt")" $WEB:8000 | cut -d' ' -f1,2)" "ok answered"
	done
	s 'vpn-addon hop hysteria2 on 20000-20199' >/dev/null 2>&1
	ok "the apps' library: Hysteria2 through its range of ports" "$([[ "$(hlink)" == *mport=20000-20199* ]] && tryit "$(hlink)" $WEB:8000 | cut -d' ' -f1,2)" "ok answered"
	s 'vpn-addon hop hysteria2 off' >/dev/null 2>&1
	docker rm -f $T-try >/dev/null
}

run() {
	local os=$1 a b l n
	echo "== $os"; image "$os" || { echo "FAIL no image"; fails=$((fails + 1)); return; }
	rm -f "$tmp"/lost-*
	wipe
	docker network create $T-a >/dev/null; docker network create --internal --subnet 11.22.33.0/24 $T-b >/dev/null          # (an address that isn't private: those are blocked)
	docker run -d --name $T-srv --privileged --cgroupns private --network $T-a --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" $T-img-$os >/dev/null
	docker network connect $T-b $T-srv
	image debian; docker run -d --name $T-cli --network $T-a $T-img-debian sleep 100000 >/dev/null
	docker run -d --name $T-web --network $T-b $T-img-debian bash -c 'mkdir /w; cd /w; for n in 100 5000000 60000000 90000000; do head -c $n /dev/zero > $n; done; exec python3 -m http.server' >/dev/null
	WEB=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-b\").IPAddress}}" $T-web); IP=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-a\").IPAddress}}" $T-srv)
	for _ in $(seq 60); do s 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && break; sleep 1; done
	[[ $os == debian* ]] || s 'systemctl enable -q --now firewalld'
	s "install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons
		install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
		echo $IP > /var/lib/vpn-sync/endpoint; printf '[Interface]\nAddress = 10.66.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
		i=2; for n in phone tablet; do printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P%s\nAllowedIPs = 10.66.0.%s/32\n# END_PEER %s\n' \$n \$n \$i \$n >> /etc/wireguard/wg0.conf; printf '[Peer]\nEndpoint = $IP:51820\n' > /root/vpn-setup/\$n.conf; i=\$((i+1)); done; touch /root/vpn-setup/wireguard-install.sh"
	s 'vpn-reality install --port 8443' > "$tmp/o" 2>&1 || { cat "$tmp/o"; ok "installs" no yes; return; }
	docker cp -q $T-srv:/usr/local/bin/xray "$tmp/xray"; docker cp -q "$tmp/xray" $T-cli:/usr/local/bin/xray

	# ---- counted
	ok "its socket is Xray's alone" "$(s 'stat -c "%a %U" /run/vpnsync-xray /run/vpnsync-xray/api.sock | paste -sd, -')" "700 nobody,600 nobody"
	ok "and no port" "$(s 'ss -Hltnp | grep -c xray')" 1
	ok "nothing isn't counted" "$(s 'vpn-usage report | grep -c UNCOUNTED')" 0
	count >/dev/null
	ok "through Reality" "$(get "$(link)" 5000000)" 5000000; ok "its data is counted" "$(about "$(count)" 5000000)" yes; a=$(used)
	ok "once" "$(count)" "$a"
	ok "not another's" "$(used tablet)" ""
	use "$(link)"; docker exec -d $T-cli curl -s -m 60 --limit-rate 3M -x socks5h://127.0.0.1:1080 -o /dev/null "http://$WEB:8000/60000000"; sleep 10
	n=$(count); ok "while it's still coming" "$([[ ${n:-0} -gt $((a + 10000000)) ]] && echo yes || echo "no: $a $n")" yes
	s 'vpn-report collect'; ok "in the report, with its network" "$(s 'vpn-report show' | awk -F'\t' '$1=="SEG" && $2=="phone" { print $3, $6, $7 }')" "reality open ${IP%.*}.0"
	c 'pkill xray' ; n=$(count); s 'systemctl restart xray'; sleep 2
	get "$(link)" 5000000 >/dev/null; ok "counted in full after a restart" "$(about "$(( $(count) - n ))" 5000000)" yes
	s 'vpn-report collect'; c 'pkill xray'; sleep 4; s 'VPN_REPORT_NOW=$(( $(date +%s) + 400 )) vpn-report collect'
	ok "idle isn't a drop" "$(s 'VPN_REPORT_NOW=$(( $(date +%s) + 400 )) vpn-report show' | awk -F'\t' '$1=="DEV" && $2=="phone" { printf "%s drops %s interruptions ", $3, $6, $7 } $1=="SEG" && $2=="phone" { r=$6 } END { print r }')" "good drops 0 interruptions idle"
	ok "and too little to say it works" "$(s 'vpn-report networks' | awk -F'\t' '$1=="NET" { print $3, $8 }')" "reality few"
	s 'vpn-usage limit phone --daily 1MB --action pause' >/dev/null 2>&1
	ok "over its limit, it's out" "$(s "awk '{print \$2}' /var/lib/vpn-sync/usage/paused.tsv"),$(get "$(link)" 100 '-m 4')" daily,0
	s 'vpn-usage limit phone --clear' >/dev/null 2>&1; ok "and back" "$(get "$(link)" 100)" 100

	# ---- another port
	l=$(link); s 'python3 -m http.server 9100 >/dev/null 2>&1 & sleep 1; vpn-reality set --port 9100' >/dev/null 2>&1; ok "a port in use is refused" "$?,$(link)" "1,$l"
	s 'vpn-reality set --port 0' >/dev/null 2>&1; ok "nor one that isn't a port" "$?" 1
	s 'vpn-set-port reality 9443' > "$tmp/o" 2>&1; ok "moves" "$?,$(grep -E '^PORT_' "$tmp/o" | cut -f1,4 | tr '\t' ' ' | paste -sd, -)" "0,PORT_OLD 8443,PORT_NEW 9443"
	ok "the same IDs, the new port" "$(link)" "${l/:8443/:9443}"
	ok "the firewall and the live view follow" "$(fw 9443),$(fw 8443),$(s 'vpn-status' | awk -F'\t' '$1=="PORT" && $2=="reality" { print $4 }')" 1,0,9443
	ok "the new link works, the old doesn't" "$(get "$(link)" 100),$(get "$l" 100 '-m 4')" 100,0
	s 'cp /usr/local/bin/xray /usr/local/bin/x0; printf "#!/bin/sh\ncase \"\$*\" in *-test*) exit 0 ;; esac\ngrep -q 9555 /usr/local/etc/xray/config.json && exit 1\nexec /usr/local/bin/x0 \"\$@\"\n" > /usr/local/bin/xray.f; chmod +x /usr/local/bin/xray.f; mv /usr/local/bin/xray.f /usr/local/bin/xray; vpn-reality set --port 9555' >/dev/null 2>&1
	ok "put back when Xray doesn't start" "$?,$(fw 9443),$(fw 9555),$(get "$(link)" 100)" 1,1,0,100; s 'mv /usr/local/bin/x0 /usr/local/bin/xray; systemctl restart xray'
	s 'cat > /usr/local/bin/awk <<"P"
#!/bin/sh
case "$*" in *k=port*) echo "awk: No space left on device" >&2; exit 2 ;; esac
exec /usr/bin/awk "$@"
P
chmod +x /usr/local/bin/awk; PATH=/usr/local/bin:$PATH vpn-reality set --port 9666; r=$?; rm /usr/local/bin/awk; exit $r' >/dev/null 2>&1; ok "stopped half way: as it was" "$([[ $? -ne 0 ]] && echo failed),$(fw 9443),$(fw 9666),$(get "$(link)" 100),$(s 'ls -d /tmp/tmp.* 2>/dev/null | wc -l')" failed,1,0,100,0
	# ---- another site
	l=$(link); s 'vpn-reality set --sni no-such-host.example.com' >/dev/null 2>&1; ok "a site that doesn't answer is refused" "$?,$(link)" "1,$l"
	s 'vpn-reality set --sni www.apple.com' >/dev/null 2>&1; ok "another site" "$?,$(link)" "0,${l/www.microsoft.com/www.apple.com}"; ok "works" "$(get "$(link)" 100)" 100
	a=$(pid); s 'vpn-reality set --sni www.apple.com --port 9443' >/dev/null 2>&1; ok "as it is: no restart" "$?,$(pid)" "0,$a"

	# ---- XHTTP
	s 'vpn-reality xhttp on' > "$tmp/o" 2>&1; ok "XHTTP on" "$?,$(tail -1 "$tmp/o" | cut -f2-)" "0,on	9443	www.apple.com	8448"
	xl() { s 'cat /root/vpn-setup/addons/reality-xhttp/phone.txt' 2>/dev/null; }
	n=$(count); ok "through it" "$(get "$(xl)" 5000000)" 5000000; ok "counted too" "$(about "$(( $(count) - n ))" 5000000)" yes
	ok "the first way still works" "$(get "$(link)" 100)" 100; ok "its port everywhere" "$(fw 8448),$(fw 9443),$(s 'vpn-status' | awk -F'\t' '$1=="PORT" && $2=="reality" { print $4 }' | paste -sd, -)" 1,1,9443,8448
	ok "exported" "$(s 'vpn-export-profiles --device phone | tar tf - | grep -c reality-xhttp/phone')" 2
	s 'vpn-reality suspend phone' >/dev/null; ok "suspended: out of both" "$(get "$(xl)" 100 '-m 4'),$(get "$(link)" 100 '-m 4')" 0,0
	s 'vpn-reality unsuspend phone' >/dev/null; ok "and back in both" "$(get "$(xl)" 100),$(get "$(link)" 100)" 100,100
	s 'vpn-reality add newone' >/dev/null 2>&1; ok "a new device is in both" "$(s 'grep -c newone /usr/local/etc/xray/config.json; ls /root/vpn-setup/addons/reality-xhttp | grep -c newone' | paste -sd, -)" 2,2
	s 'vpn-reality remove newone' >/dev/null 2>&1; ok "and gone from both" "$(s 'grep -c newone /usr/local/etc/xray/config.json; ls /root/vpn-setup/addons/reality-xhttp | grep -c newone' | paste -sd, -)" 0,0
	l=$(link); s 'vpn-reality set --port 9444' >/dev/null 2>&1; ok "another port leaves it alone" "$(fw 8448),$(fw 9444),$(get "$(xl)" 100)" 1,1,100
	s 'vpn-reality xhttp off' >/dev/null 2>&1; ok "off leaves nothing of it" "$?,$(fw 8448),$(s 'grep -c xhttp /usr/local/etc/xray/config.json /usr/local/etc/xray/vpn-sync-keys | cut -d: -f2 | paste -sd, -; ls /root/vpn-setup/addons 2>/dev/null' | paste -sd' ' -)" "0,0,0,0"
	ok "the first way still works" "$(get "$(link)" 100)" 100

	# ---- settings of an earlier version
	s 'python3 - <<P
import json; p="/usr/local/etc/xray/config.json"; c=json.load(open(p))
for k in ("stats", "api", "policy"): c.pop(k)
c["inbounds"]=c["inbounds"][:1]; c["routing"]["rules"]=c["routing"]["rules"][2:]; json.dump(c, open(p, "w"))
P
sed -i "/RuntimeDirectory/d; /SPLICE/d" /etc/systemd/system/xray.service; systemctl daemon-reload; systemctl restart xray'
	ok "an earlier version's isn't counted, and says so" "$(s 'vpn-usage report | grep UNCOUNTED')" "UNCOUNTED	reality"
	l=$(link); s 'vpn-reality repair' >/dev/null 2>&1; ok "repaired" "$?,$(link),$(s 'vpn-usage report | grep -c UNCOUNTED')" "0,$l,0"
	count >/dev/null; n=$(used); ok "works" "$(get "$(link)" 5000000)" 5000000; ok "counted" "$(about "$(( $(count) - n ))" 5000000)" yes
	a=$(pid); s 'vpn-reality repair'; ok "again changes nothing" "$(pid)" "$a"
	s 'systemctl stop xray; sed -i /SPLICE/d /etc/systemd/system/xray.service; vpn-reality repair' >/dev/null 2>&1; ok "a stopped one stays stopped" "$(s 'systemctl is-active xray')" inactive; s 'systemctl start xray'

	# ---- Hysteria2's port hopping
	s 'vpn-addon install hysteria2' > "$tmp/o" 2>&1 || { tail -3 "$tmp/o"; ok "Hysteria2 installs" no yes; return; }
	docker cp -q $T-srv:/usr/local/bin/sing-box "$tmp/sb"; docker cp -q "$tmp/sb" $T-cli:/usr/local/bin/sing-box
	ok "through Hysteria2" "$(get "$(hlink)" 100)" 100; ok "which isn't counted, and says so" "$(s 'vpn-usage report | grep UNCOUNTED')" "UNCOUNTED	hysteria2"

	# ---- each device's data on the sing-box add-ons, counted (vpn-addon count): to the byte, as curl saw it
	s 'vpn-addon install shadowsocks && vpn-addon install tuic' > "$tmp/o" 2>&1 || { tail -3 "$tmp/o"; ok "Shadowsocks and TUIC install" no yes; return; }
	ok "off: as before" "$(s 'vpn-usage report | grep UNCOUNTED | cut -f2 | paste -sd,; ls /etc/systemd/system | grep -c vpnsync-count; grep -l vpnsync-api /etc/vpn-sync/addons/*/config.json | wc -l' | paste -sd' ' -)" \
		"hysteria2,shadowsocks,tuic 0 0"
	s 'vpn-addon count on' > "$tmp/o" 2>&1; ok "counting on" "$?,$(s 'vpn-usage report | grep -c UNCOUNTED; systemctl is-active vpnsync-count' | paste -sd, -)" "0,0,active"
	ok "sing-box's API only on the loopback" "$(s "ss -Hltn | awk '\$4 ~ /:298[0-9][0-9]\$/ { print \$4 }' | sort | paste -sd, -")" "127.0.0.1:29810,127.0.0.1:29811,127.0.0.1:29812"
	secret=$(s 'python3 -c "import json; print(json.load(open(\"/etc/vpn-sync/addons/tuic/config.json\"))[\"services\"][0][\"secret\"])"')
	ok "with a secret: without it, no answer" "$(s "cd /usr/local/lib/vpn-sync && python3 -c 'import sbcount, sys
for k in (\"wrong\", sys.argv[1]):
    try: print(\"answered\" if sbcount.Stream(29812, k).started() > 0 else \"no\")
    except Exception: print(\"refused\")' '$secret'" | paste -sd, -)" refused,answered
	ok "that only root and sing-box read" "${#secret},$(s 'stat -c "%a %U" /etc/vpn-sync/addons/tuic/config.json')" "32,640 root"
	ok "and that's never shown" "$(s 'vpn-addon count status; vpn-addon info tuic; vpn-addon count on; journalctl -u vpnsync-count --no-pager' 2>&1 | grep -cF -e "$secret")" 0
	slink() { s "cat /root/vpn-setup/addons/$1/phone.txt"; }
	both() { s 'vpn-usage collect' >/dev/null 2>&1; s 'vpn-usage report' | awk -F'\t' '$1=="USAGE" && $2=="phone" { print $3 + 0, $4 + 0 }'; }          # (to the device, from it)
	since() { awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, " "); split(b, y, " "); print x[1] - y[1], x[2] - y[2] }'; }
	moved() { use "$1" || return; c "curl -s -m 90 ${3:-} -x socks5h://127.0.0.1:1081 -o /dev/null -w '%{size_download} %{size_header} %{size_request}' http://$WEB:8000/$2" | awk '{ print $1 + $2, $3 }'; }
	use "$(slink tuic)"; ok "a device can't reach the API through the VPN" "$(c "curl -s -m 5 -x socks5h://127.0.0.1:1081 -o /dev/null -w '%{http_code}' http://127.0.0.1:29812/; curl -s -m 5 -x socks5h://127.0.0.1:1081 -o /dev/null -w '%{http_code}' http://localhost:29810/")" 000000
	use "$(link)"; ok "nor a Reality device, by a name for the loopback" "$(c "curl -s -m 5 -x socks5h://127.0.0.1:1080 -o /dev/null -w '%{http_code}' http://localhost:29810/")" 000
	for id in hysteria2 shadowsocks tuic; do
		a=$(both); m=$(moved "$(slink $id)" 5000000); sleep 15
		ok "$id: what went through is counted, to the byte" "$(since "$(both)" "$a")" "$m"
	done
	many() { # many ID N: N short connections through it, 50 at a time: "to from N" as curl saw them
		use "$(slink "$1")" || return
		c "for i in \$(seq $2); do curl -s -m 30 -x socks5h://127.0.0.1:1081 -o /dev/null -w '%{size_download} %{size_header} %{size_request}\n' http://$WEB:8000/100 & [ \$((i % 50)) -ne 0 ] || wait; done; wait" \
			| awk '$1 > 0 { d += $1 + $2; u += $3; n++ } END { print d, u, n }'
	}
	# (what went to the device, to the byte, and each connection once. From it, sing-box now and then says a connection
	# ended before it has added up the request that connection carried: on GitHub's runners, 4 to 23 of 3000, and up to 6 of 500 over QUIC. Never
	# more than was sent, and at most 3 in 100 short)
	# short "TO FROM" "TO FROM N" N ADDON: (what it couldn't count, sing-box's last bytes, goes to $tmp/lost-ADDON: count status
	# says the same of it below)
	short() {
		awk -v g="$1" -v w="$2" -v n="$3" -v f="$tmp/lost-$4" 'BEGIN { split(g, x, " "); split(w, y, " ")
			print (x[1] == y[1] && y[3] == n && x[2] <= y[2] && x[2] >= y[2] * 0.97) ? "yes" : "no: counted " g ", sent " w; if (x[2] != y[2]) { print "     (" y[2] - x[2] " bytes from the device not counted)" > "/dev/stderr"; print y[2] - x[2] > f } }'
	}
	a=$(both); m=$(many shadowsocks 3000); sleep 15; ok "3000 short connections, each counted once" "$(short "$(since "$(both)" "$a")" "$m" 3000 shadowsocks)" yes
	a=$(both); m=$(many tuic 500); sleep 15; ok "and 500 over QUIC" "$(short "$(since "$(both)" "$a")" "$m" 500 tuic)" yes
	mem=$(s 'grep -E "^Vm(HWM|RSS)" /proc/$(systemctl show -p MainPID --value vpnsync-count)/status | awk "{ print \$2 }" | paste -sd" "')
	echo "     the counter's memory, its peak and now: $mem kB; sing-box's: $(s 'for u in hysteria2 shadowsocks tuic; do grep VmRSS /proc/$(systemctl show -p MainPID --value vpnsync-$u)/status | awk "{ print \$2 }"; done | paste -sd" "') kB"
	ok "the counter stays small" "$(awk -v m="$mem" 'BEGIN { split(m, x, " "); print (x[1] > 0 && x[1] < 40000) ? "yes" : "no: " m }')" yes
	# one that stays connected: counted while it goes on, and through the counter starting again, killed or not.
	# (Connected is for sing-box: it has the last 10 to 16 MB from the web server long before the device does, and its
	# connection ends then. With 60 MB that was in the 2 seconds the killed counter is away, and a sing-box that tidies its
	# memory right then forgets the connection and what it carried: nobody can count that, and the counter says it's lost)
	use "$(slink tuic)"; a=$(both)
	docker exec -d $T-cli bash -c "curl -s -m 120 --limit-rate 2M -x socks5h://127.0.0.1:1081 -o /dev/null -w '%{size_download} %{size_header} %{size_request}' http://$WEB:8000/90000000 > /long; touch /long.done"
	sleep 14; ok "a device that stays connected is counted as it goes" "$(since "$(both)" "$a" | awk '{ print ($1 > 10000000) ? "yes" : "no: " $0 }')" yes
	s 'systemctl restart vpnsync-count'; sleep 6
	ok "still connected when the killed counter is back" "$(s 'f=/var/lib/vpn-sync/usage/sb-tuic.json; touch /tmp/killed; kill -9 $(systemctl show -p MainPID --value vpnsync-count)
		for _ in $(seq 40); do [ $f -nt /tmp/killed ] && break; sleep 0.5; done; [ $f -nt /tmp/killed ] || echo "not back"
		python3 -c "import json, sys; s = json.load(open(sys.argv[1])); print(\"yes\" if any(d > 10000000 for u, n, d in s[\"open\"].values()) else \"no\")" $f')" yes
	for _ in $(seq 40); do c 'test -e /long.done' && break; sleep 2; done; sleep 15
	was=$fails; ok "and in full, through the counter's restarts" "$(since "$(both)" "$a")" "$(c 'cat /long' | awk '{ print $1 + $2, $3 }')"
	# (what the counter and its file say of it, so that a failure on GitHub explains itself)
	[[ $fails -eq $was ]] || s 'date; journalctl -u vpnsync-count -u vpnsync-tuic --since "-90s" -o short-precise --no-pager | tail -40
		python3 -c "import json, sys; s = json.load(open(sys.argv[1])); s[\"done\"] = s[\"done\"][-5:]; print(json.dumps(s))" /var/lib/vpn-sync/usage/sb-tuic.json' | sed 's/^/     /'
	ok "which came back by itself" "$(s 'systemctl is-active vpnsync-count')" active
	a=$(both); s 'systemctl restart vpnsync-hysteria2'; sleep 2; m=$(moved "$(slink hysteria2)" 5000000); sleep 15
	ok "sing-box started again: counted from there, nothing twice" "$(since "$(both)" "$a")" "$m"
	# (what it says it missed is as far as sing-box's own total shows it: that total has the last bytes noted above on one
	# run and not on another, so anything from none of them to all of them)
	ok "nothing lost so far, but at most the last bytes noted above" "$(s 'vpn-addon count status' | awk -F'\t' -v d="$tmp" '$1=="COUNTED" {
		l = 0; f = d "/lost-" $2; if ((getline v < f) > 0) l = v + 0
		print $2, $3, ($5 >= 0 && $5 <= l) ? "within" : "missed " $5 " of " l, $6 }' | paste -sd, -)" "hysteria2 yes within 0,shadowsocks yes within 0,tuic yes within 0"
	s 'vpn-addon uninstall tuic' >/dev/null 2>&1; ok "an add-on removed: the rest is still counted" "$(s 'systemctl is-active vpnsync-count; vpn-addon count status | grep -c COUNTED' | paste -sd, -)" active,2
	s 'vpn-addon install tuic' >/dev/null 2>&1; ok "one added is counted" "$(s 'vpn-usage report | grep -c UNCOUNTED; vpn-addon count status | grep -c "^COUNTED	tuic	yes"' | paste -sd, -)" 0,1
	a=$(both); m=$(moved "$(slink tuic)" 5000000); sleep 15; ok "from its start" "$(since "$(both)" "$a")" "$m"
	s 'vpn-backup create > /root/b.tgz'; ok "a backup says counting is on, without the API in it" "$(s 'tar xzOf /root/b.tgz manifest | grep -c "^count on$"; tar xzOf /root/b.tgz addons/tuic/config.json | grep -c vpnsync-api' | paste -sd, -)" 1,0
	l=$(hlink)
	for bad in 100-200 20000-20001 20000-29999 8400-8500 51800-51900 x; do s "vpn-addon hop hysteria2 on $bad" >/dev/null 2>&1; ok "refuses $bad" "$?" 1; done
	ok "and nothing changed" "$(hlink)" "$l"
	s 'vpn-addon hop hysteria2 on 20000-20199' > "$tmp/o" 2>&1; ok "hopping on" "$?,$(tail -1 "$tmp/o")" "0,HOP	hysteria2	20000-20199"
	ok "in the links" "$(hlink)" "$(hopping "$l")"
	ok "through the range" "$(get "$(hlink)" 5000000)" 5000000; ok "and the port itself" "$(get "$l" 100)" 100
	ok "the live view has it" "$(s 'vpn-status | grep PORTRANGE')" "PORTRANGE	hysteria2	udp	20000	20199"
	s 'python3 - <<P &
import socket; x=socket.socket(2,2); x.bind(("", 30005)); x.recvfrom(9)
P
sleep 1; vpn-addon hop hysteria2 on 30000-30020' >/dev/null 2>&1; ok "a range in use is refused, the one before stays" "$?,$(s 'vpn-addon info hysteria2 | grep HOP'),$(get "$(hlink)" 100)" "1,HOP=20000-20199,100"
	docker restart $T-srv >/dev/null; for _ in $(seq 60); do s 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && break; sleep 1; done
	for _ in $(seq 20); do s 'systemctl is-active -q vpnsync-hysteria2 xray' && break; sleep 1; done; sleep 2
	ok "after a restart of the server" "$(get "$(hlink)" 100),$(get "$(link)" 100)" 100,100
	ok "still counted after it" "$(s 'systemctl is-active vpnsync-count')" active
	sleep 12          # (the request just made is in the counter's file by then: it writes every 10 seconds)
	a=$(both); m=$(moved "$(hlink)" 5000000); sleep 15; ok "to the byte" "$(since "$(both)" "$a")" "$m"
	s 'vpn-addon hop hysteria2 off' >/dev/null 2>&1; ok "off: the links as before" "$?,$(hlink)" "0,$l"
	ok "and the range is shut" "$(get "$(hopping "$l")" 100 '-m 5'),$(s 'iptables-save -t nat 2>/dev/null | grep -c 20000; firewall-cmd --list-forward-ports 2>/dev/null | grep -c 20000' | awk '{ n+=$1 } END { print n+0 }')" 0,0
	s 'vpn-addon count off' >/dev/null 2>&1; ok "counting off: all of it goes" "$?,$(s 'ls /etc/systemd/system | grep -c vpnsync-count; grep -l vpnsync-api /etc/vpn-sync/addons/*/config.json | wc -l; ss -Hltn | grep -c ":298[0-9][0-9] "; pgrep -fc "[s]bcount\.py"; ls /etc/vpn-sync/addons/.count 2>/dev/null | wc -l' | paste -sd, -)" "0,0,0,0,0,0"
	ok "they work as before, and say they're not counted" "$(get "$(slink shadowsocks)" 100),$(s 'vpn-usage report | grep UNCOUNTED | cut -f2 | paste -sd, -')" "100,hysteria2,shadowsocks,tuic"
	apps          # (counting is off, so nothing measured here depends on these bytes)
	s 'vpn-addon count on; vpn-addon uninstall shadowsocks; vpn-addon uninstall tuic' >/dev/null 2>&1
	places
	s 'vpn-addon hop hysteria2 on 20000-20199; vpn-addon uninstall hysteria2' >/dev/null 2>&1
	ok "the last of them gone: no counter runs" "$(s 'systemctl is-active vpnsync-count; pgrep -fc "[s]bcount\.py"' | paste -sd, -)" "inactive,0"
	ok "uninstalled with it on: nothing left" "$(s 'ls /etc/systemd/system | grep -c hysteria2; ls -d /etc/vpn-sync/addons/hysteria2 2>/dev/null | wc -l; iptables-save -t nat 2>/dev/null | grep -c 20000; firewall-cmd --permanent --list-forward-ports 2>/dev/null | grep -c 20000' | awk '{ n+=$1 } END { print n+0 }')" 0
	s 'vpn-reality xhttp on; vpn-reality uninstall' >/dev/null 2>&1; ok "and Reality" "$(s 'ls /usr/local/etc/xray /root/vpn-setup/addons /root/vpn-setup/reality 2>/dev/null | grep -vE ":$|^$"; ls /etc/systemd/system | grep xray'),$(fw 8448)" ",0"
}
for os in "$@"; do run "$os"; done
if [[ $fails -eq 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
