#!/usr/bin/env bash
# Reality and Hysteria2 for real: a server with systemd and the newest Xray and sing-box, a client with the links
# it makes, and a web server only the server reaches. What's counted and reported, another port and site, XHTTP,
# settings of an earlier version, port hopping.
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
wipe() { docker rm -f $T-srv $T-cli $T-web >/dev/null 2>&1; docker network rm $T-a $T-b >/dev/null 2>&1; }
trap 'wipe; docker rmi -f $T-img-debian $T-img-debian13 $T-img-alma $T-img-alma10 $T-img-fedora >/dev/null 2>&1; rm -rf "$tmp"' EXIT
s() { docker exec -i $T-srv bash -c "$1"; }
c() { docker exec -i $T-cli bash -c "$1"; }
image() {
	case "$1" in
	debian|debian13) printf 'FROM debian:%s\nENV DEBIAN_FRONTEND=noninteractive\nRUN apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl curl procps qrencode ca-certificates unzip tzdata >/dev/null 2>&1\nCMD ["/sbin/init"]\n' "$([[ $1 == debian13 ]] && echo 13 || echo 12)" ;;
	alma|alma10|fedora) base=almalinux/9-init; [[ $1 == alma10 ]] && base=almalinux/10-init; [[ $1 != fedora ]] || base=fedora
		printf 'FROM %s\nRUN dnf install -y -q epel-release >/dev/null 2>&1; dnf install -y -q systemd iproute iptables-nft python3 openssl procps-ng qrencode firewalld tar unzip findutils diffutils >/dev/null\nCMD ["/sbin/init"]\n' "$base" ;;
	esac | docker build -q -t $T-img-$1 - >/dev/null
}
# the client: one program for one link, SOCKS on 1080 (Xray) or 1081 (sing-box)
cat > "$tmp/link.py" <<'P'
import json, sys, urllib.parse as u
l = u.urlparse(sys.argv[1]); q = dict(u.parse_qsl(l.query))
if l.scheme == "vless":
    user = {"id": l.username, "encryption": "none"}
    if q.get("flow"): user["flow"] = q["flow"]
    st = {"network": "xhttp" if q["type"] == "xhttp" else "tcp", "security": "reality",
          "realitySettings": {"serverName": q["sni"], "fingerprint": q["fp"], "publicKey": q["pbk"], "shortId": q["sid"]}}
    if q["type"] == "xhttp": st["xhttpSettings"] = {"path": q["path"]}
    print(json.dumps({"log": {"loglevel": "warning"}, "inbounds": [{"listen": "127.0.0.1", "port": 1080, "protocol": "socks"}],
        "outbounds": [{"protocol": "vless", "settings": {"vnext": [{"address": l.hostname, "port": l.port, "users": [user]}]}, "streamSettings": st}]}))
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

run() {
	local os=$1 a b l n
	echo "== $os"; image "$os" || { echo "FAIL no image"; fails=$((fails + 1)); return; }
	wipe
	docker network create $T-a >/dev/null; docker network create --internal --subnet 11.22.33.0/24 $T-b >/dev/null          # (an address that isn't private: those are blocked)
	docker run -d --name $T-srv --privileged --cgroupns private --network $T-a --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" $T-img-$os >/dev/null
	docker network connect $T-b $T-srv
	image debian; docker run -d --name $T-cli --network $T-a $T-img-debian sleep 100000 >/dev/null
	docker run -d --name $T-web --network $T-b $T-img-debian bash -c 'mkdir /w; cd /w; for n in 100 5000000 60000000; do head -c $n /dev/zero > $n; done; exec python3 -m http.server' >/dev/null
	WEB=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-b\").IPAddress}}" $T-web); IP=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-a\").IPAddress}}" $T-srv)
	for _ in $(seq 60); do s 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && break; sleep 1; done
	[[ $os == debian* ]] || s 'systemctl enable -q --now firewalld'
	s "install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons
		install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
		echo $IP > /var/lib/vpn-sync/endpoint; printf '[Interface]\nAddress = 10.66.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
		i=2; for n in phone tablet; do printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P%s\nAllowedIPs = 10.66.0.%s/32\n# END_PEER %s\n' \$n \$n \$i \$n >> /etc/wireguard/wg0.conf; printf '[Peer]\nEndpoint = $IP:51820\n' > /root/vpn-setup/\$n.conf; i=\$((i+1)); done; touch /root/vpn-setup/wireguard-install.sh"
	s 'vpn-reality install' > "$tmp/o" 2>&1 || { cat "$tmp/o"; ok "installs" no yes; return; }
	docker cp -q $T-srv:/usr/local/bin/xray "$tmp/xray"; docker cp -q "$tmp/xray" $T-cli:/usr/local/bin/xray

	# ---- counted
	ok "its socket is Xray's alone" "$(s 'stat -c "%a %U" /run/vpnsync-xray /run/vpnsync-xray/api.sock | paste -sd,')" "700 nobody,600 nobody"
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
c["inbounds"]=c["inbounds"][:1]; c["routing"]["rules"]=c["routing"]["rules"][1:]; json.dump(c, open(p, "w"))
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
	s 'vpn-addon hop hysteria2 off' >/dev/null 2>&1; ok "off: the links as before" "$?,$(hlink)" "0,$l"
	ok "and the range is shut" "$(get "$(hopping "$l")" 100 '-m 5'),$(s 'iptables-save -t nat 2>/dev/null | grep -c 20000; firewall-cmd --list-forward-ports 2>/dev/null | grep -c 20000' | awk '{ n+=$1 } END { print n+0 }')" 0,0
	s 'vpn-addon hop hysteria2 on 20000-20199; vpn-addon uninstall hysteria2' >/dev/null 2>&1
	ok "uninstalled with it on: nothing left" "$(s 'ls /etc/systemd/system | grep -c hysteria2; ls -d /etc/vpn-sync/addons/hysteria2 2>/dev/null | wc -l; iptables-save -t nat 2>/dev/null | grep -c 20000; firewall-cmd --permanent --list-forward-ports 2>/dev/null | grep -c 20000' | awk '{ n+=$1 } END { print n+0 }')" 0
	s 'vpn-reality xhttp on; vpn-reality uninstall' >/dev/null 2>&1; ok "and Reality" "$(s 'ls /usr/local/etc/xray /root/vpn-setup/addons /root/vpn-setup/reality 2>/dev/null | grep -vE ":$|^$"; ls /etc/systemd/system | grep xray'),$(fw 8448)" ",0"
}
for os in "$@"; do run "$os"; done
if [[ $fails -eq 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
