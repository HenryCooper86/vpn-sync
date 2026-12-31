#!/usr/bin/env bash
# The certificate Hysteria2 and TUIC are known by, for real: a server with systemd and the newest sing-box, and
# as the apps Clash Meta (mihomo) with the profile a subscription would hand it, and Hysteria's own program with
# the link as it is. Each gets through to a web server only the server reaches; when the server shows another
# certificate, neither goes on, though an app that skips the check would. And Clash Meta, sing-box and Xray through
# Reality, with the newest Xray. Xray as an app (v2rayNG and others are built on it) holds Hysteria2's server to the
# link's certificate the same way, and no longer starts when told only to skip the check. The Android apps' own library
# (androidtunnel/cmd/try, tests/server/xray_try.sh) connects with the Hysteria2 and Reality links too, and to no other
# certificate.
#   tests/server/test_certs.sh     (needs docker, GitHub and www.microsoft.com)
# Everything it makes is called vpnsync-certs-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
T=vpnsync-certs
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
tmp=$(mktemp -d)
wipe() { docker rm -f $T-srv $T-cli $T-web $T-try $T-build >/dev/null 2>&1; docker network rm $T-a $T-b >/dev/null 2>&1; }
trap 'wipe; docker rmi -f $T-img >/dev/null 2>&1; rm -rf "$tmp"' EXIT
s() { docker exec -i $T-srv bash -c "$1"; }
c() { docker exec -i $T-cli bash -c "$1"; }
# shellcheck source=tests/server/xray_try.sh
. tests/server/xray_try.sh
golden
printf 'FROM debian:12\nENV DEBIAN_FRONTEND=noninteractive\nRUN apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl curl procps qrencode ca-certificates unzip tzdata >/dev/null 2>&1\nCMD ["/sbin/init"]\n' \
	| docker build -q -t $T-img - >/dev/null || { echo "FAIL no image"; exit 1; }
wipe
docker network create $T-a >/dev/null; docker network create --internal --subnet 11.22.44.0/24 $T-b >/dev/null          # (an address that isn't private: those are blocked)
docker run -d --name $T-srv --privileged --cgroupns private --network $T-a --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" $T-img >/dev/null
docker network connect $T-b $T-srv
docker run -d --name $T-cli --network $T-a $T-img sleep 100000 >/dev/null
docker run -d --name $T-web --network $T-b $T-img bash -c 'mkdir /w; cd /w; head -c 100 /dev/zero > 100; exec python3 -m http.server' >/dev/null
WEB=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-b\").IPAddress}}" $T-web); IP=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-a\").IPAddress}}" $T-srv)
for _ in $(seq 60); do s 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && break; sleep 1; done
s "install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons
	install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
	echo $IP > /var/lib/vpn-sync/endpoint; printf '[Interface]\nAddress = 10.66.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
	printf '# BEGIN_PEER phone\n[Peer]\nPublicKey = Pphone\nAllowedIPs = 10.66.0.2/32\n# END_PEER phone\n' >> /etc/wireguard/wg0.conf; printf '[Peer]\nEndpoint = $IP:51820\n' > /root/vpn-setup/phone.conf; touch /root/vpn-setup/wireguard-install.sh"
for id in hysteria2 tuic; do s "vpn-addon install $id" > "$tmp/o" 2>&1 || { tail -3 "$tmp/o"; ok "$id installs" no yes; exit 1; }; done

# ---- the apps: the newest of each, from their releases
# (GitHub's API refuses a runner's address when too much was asked from it: then the release's page, as the tools do)
docker cp -q server/lib/common.sh $T-cli:/common.sh
c 'set -e; . /common.sh; case "$(uname -m)" in x86_64) a=amd64 ;; aarch64) a=arm64 ;; esac
asset() { { curl -fsSL -m 30 "https://api.github.com/repos/$1/releases/latest" 2>/dev/null || gh_release_page "$1"; } | python3 -c "import json,re,sys; print(next(x[\"browser_download_url\"] for x in json.load(sys.stdin)[\"assets\"] if re.fullmatch(sys.argv[1], x[\"name\"])))" "$2"; }
curl -fsSL -m 900 -o /m.gz "$(asset MetaCubeX/mihomo "mihomo-linux-$a-v[0-9.]+\.gz")"; gunzip /m.gz; install -m 755 /m /usr/local/bin/mihomo
curl -fsSL -m 900 -o /usr/local/bin/hysteria "$(asset apernet/hysteria "hysteria-linux-$a")"; chmod 755 /usr/local/bin/hysteria' > "$tmp/o" 2>&1 \
	|| { tail -3 "$tmp/o"; ok "the apps are downloaded" no yes; exit 1; }
link() { s "cat /root/vpn-setup/$([[ $1 == reality ]] || echo addons/)$1/phone.txt"; }
pin() { s "openssl x509 -in /etc/vpn-sync/addons/$1/cert.pem -outform DER | sha256sum | cut -d' ' -f1"; }
# clash ID [unpinned|older]: Clash Meta goes through the add-on's server as subrender.py writes it for a subscription (its SOCKS on 1082)
clash() {
	c 'pkill mihomo; pkill hysteria; sleep 0.5; true' >/dev/null 2>&1
	s "printf '%s\n' '$(link "$1")' > /tmp/l; rm -rf /tmp/o; python3 /usr/local/lib/vpn-sync/subrender.py /tmp/o T=/tmp/l && cat /tmp/o/clash.yaml" > "$tmp/clash.json" || return 1
	python3 - "$tmp/clash.json" "${2:-}" > "$tmp/m.yaml" <<'P'
import json, sys
n = json.load(open(sys.argv[1]))["proxies"][0]
if sys.argv[2] == "unpinned": del n["fingerprint"]
if sys.argv[2] == "older": del n["reality-opts"]["support-x25519mlkem768"]
print(json.dumps({"mixed-port": 1082, "mode": "rule", "log-level": "warning", "ipv6": False, "proxies": [n], "rules": ["MATCH," + n["name"]]}))
P
	docker cp -q "$tmp/m.yaml" $T-cli:/m.yaml; c 'mkdir -p /md'; docker exec -d $T-cli /usr/local/bin/mihomo -d /md -f /m.yaml; sleep 3
}
# own LINK: Hysteria's own program with the link itself (its SOCKS on 1083)
own() {
	c 'pkill mihomo; pkill hysteria; sleep 0.5; true' >/dev/null 2>&1
	c "printf 'server: \"%s\"\nsocks5:\n  listen: 127.0.0.1:1083\n' '$1' > /h.yaml"; docker exec -d $T-cli /usr/local/bin/hysteria client -c /h.yaml; sleep 3
}
got() { c "curl -s -m ${2:-15} -x socks5h://127.0.0.1:$1 -o /dev/null -w '%{size_download}' http://$WEB:8000/100" || true; }
# another certificate for the same name, as someone in between would show
other() { s "cd /etc/vpn-sync/addons/$1 && cp cert.pem /tmp/$1.cert && cp key.pem /tmp/$1.key && openssl ecparam -genkey -name prime256v1 -out key.pem 2>/dev/null && openssl req -new -x509 -days 30 -key key.pem -out cert.pem -subj /CN=www.bing.com 2>/dev/null && systemctl restart vpnsync-$1 && sleep 2"; }
back() { s "cd /etc/vpn-sync/addons/$1 && cat /tmp/$1.cert > cert.pem && cat /tmp/$1.key > key.pem && systemctl restart vpnsync-$1 && sleep 2"; }

for id in hysteria2 tuic; do
	p=$(pin $id)
	ok "$id: the link names the certificate" "$(link $id | grep -o 'pinSHA256=[0-9a-f]*')" "pinSHA256=$p"
	ok "$id: and still says to skip the check, for apps that can't hold it to that" "$(link $id | grep -cE '&(allow_)?insecure=1')" 1
	clash $id; ok "$id: the profile names it too" "$(python3 -c 'import json,sys; n=json.load(open(sys.argv[1]))["proxies"][0]; print(n["fingerprint"], n["skip-cert-verify"])' "$tmp/clash.json")" "$p True"
	ok "$id: Clash Meta gets through" "$(got 1082)" 100
	other $id
	clash $id; ok "$id: not to a server with another certificate" "$(got 1082 6)" 0
	clash $id unpinned; ok "$id: where an app that skips the check does go" "$(got 1082)" 100
	back $id
	clash $id; ok "$id: and with its own again, through" "$(got 1082)" 100
done
l=$(link hysteria2)
own "$l"; ok "Hysteria's own program gets through with the link" "$(got 1083)" 100
other hysteria2
own "$l"; ok "not to a server with another certificate" "$(got 1083 6)" 0
own "$(sed -E 's/&pinSHA256=[0-9a-f]+//' <<< "$l")"; ok "where the link without the pin does go" "$(got 1083)" 100
# what the server shows now is what new links name: a certificate that was replaced on purpose is followed
s 'vpn-addon profiles' >/dev/null 2>&1; n=$(link hysteria2)
ok "links written again name the certificate there is" "$([[ "$n" != "$l" ]] && grep -o 'pinSHA256=[0-9a-f]*' <<< "$n")" "pinSHA256=$(pin hysteria2)"
own "$n"; ok "and get through" "$(got 1083)" 100
# a link from older tools has no certificate in it; an update of the tools writes the links again (the installer's own line)
s "sed -i -E 's/&pinSHA256=[0-9a-f]+//' /root/vpn-setup/addons/hysteria2/phone.txt"; again=$(grep -m1 'vpn-addon profiles' server/install.sh)
ok "an update gives an older link its certificate" "$(link hysteria2 | grep -c pinSHA256),${again:+found},$(s "$again"; link hysteria2 | grep -o 'pinSHA256=[0-9a-f]*')" "0,found,pinSHA256=$(pin hysteria2)"
s 'rm /etc/vpn-sync/addons/tuic/cert.pem; vpn-addon profiles' >/dev/null 2>&1
ok "no certificate to read: a link without one, not a wrong one" "$(link tuic | grep -c pinSHA256),$(link tuic | grep -c 'allow_insecure=1')" 0,1
# ---- Reality: Clash Meta says it knows the newer key exchange, or Xray takes it for a stranger
s 'vpn-reality install --port 8443' > "$tmp/o" 2>&1 || { tail -3 "$tmp/o"; ok "Reality installs" no yes; }
clash reality; ok "Reality: Clash Meta gets through" "$(got 1082)" 100
# and sing-box itself, which is inside Hiddify, Streisand and others, with what the link says
docker cp -q "$T-srv:$(s 'readlink -f "$(command -v sing-box)"')" "$tmp/sing-box" && docker cp -q "$tmp/sing-box" $T-cli:/usr/local/bin/sing-box
python3 - "$(link reality)" > "$tmp/sb.json" <<'P'
import json, sys, urllib.parse as u
l = u.urlsplit(sys.argv[1].split()[0]); q = dict(u.parse_qsl(l.query))
print(json.dumps({"inbounds": [{"type": "mixed", "listen": "127.0.0.1", "listen_port": 1084}], "outbounds": [{"type": "vless", "server": l.hostname, "server_port": l.port, "uuid": l.username, "flow": q.get("flow", ""),
    "tls": {"enabled": True, "server_name": q["sni"], "utls": {"enabled": True, "fingerprint": q["fp"]}, "reality": {"enabled": True, "public_key": q["pbk"], "short_id": q["sid"]}}}]}))
P
docker cp -q "$tmp/sb.json" $T-cli:/sb.json; docker exec -d $T-cli sh -c 'sing-box run -c /sb.json > /sb.log 2>&1'; sleep 3
ok "Reality: sing-box gets through" "$(got 1084)" 100
# ---- Xray as the app, the server's own newest one: the link as v2rayNG reads it (pinSHA256 is pinnedPeerCertSha256,
# and nothing about skipping the check). It has no TUIC.
docker cp -q "$T-srv:$(s 'readlink -f "$(command -v xray)"')" "$tmp/xray" && docker cp -q "$tmp/xray" $T-cli:/usr/local/bin/xray
# xconf LINK [insecure]: Xray's configuration for the link (its SOCKS on 1085); insecure: one that only says to skip the check
xconf() {
	python3 - "$@" > "$tmp/x.json" <<'P'
import json, sys, urllib.parse as u
l = u.urlsplit(sys.argv[1].split()[0]); q = dict(u.parse_qsl(l.query))
if l.scheme == "hysteria2":
    tls = {"serverName": q["sni"], "alpn": ["h3"]}
    if sys.argv[2:] == ["insecure"]: tls["allowInsecure"] = True
    else: tls["pinnedPeerCertSha256"] = q["pinSHA256"]
    out = {"protocol": "hysteria", "settings": {"address": l.hostname, "port": l.port, "version": 2},
        "streamSettings": {"network": "hysteria", "security": "tls", "tlsSettings": tls,
            "hysteriaSettings": {"version": 2, "auth": u.unquote(l.username)},
            "finalmask": {"udp": [{"type": "salamander", "settings": {"password": q["obfs-password"]}}]}}}
else:
    out = {"protocol": "vless", "settings": {"address": l.hostname, "port": l.port, "id": l.username, "encryption": "none", "flow": q.get("flow", "")},
        "streamSettings": {"network": q["type"], "security": "reality", "realitySettings": {"serverName": q["sni"], "fingerprint": q["fp"], "publicKey": q["pbk"], "shortId": q["sid"]}}}
print(json.dumps({"inbounds": [{"listen": "127.0.0.1", "port": 1085, "protocol": "socks"}], "outbounds": [out]}))
P
	docker cp -q "$tmp/x.json" $T-cli:/x.json
}
xray() { c 'pkill -x xray; sleep 0.5; true' >/dev/null 2>&1; xconf "$1"; docker exec -d $T-cli sh -c 'xray run -c /x.json > /x.log 2>&1'; sleep 3; }
xray "$(link reality)"; ok "Reality: Xray gets through" "$(got 1085)" 100
l=$(link hysteria2)
xray "$l"; ok "hysteria2: Xray gets through with the link's certificate" "$(got 1085)" 100
other hysteria2
xray "$l"; ok "hysteria2: Xray not to a server with another certificate" "$(got 1085 6)" 0
back hysteria2
xconf "$l" insecure; r=$(c 'xray run -test -c /x.json 2>&1'); st=$?
ok "hysteria2: Xray refuses to start when told only to skip the check" "$([[ $st -ne 0 ]] && grep -o -m1 allowInsecure <<< "$r" | head -1)" allowInsecure
# ---- the Android apps' own library, with the links as the server wrote them
try_up $T-a $T-img || { ok "a device with the apps' library starts" no yes; exit 1; }
ok "the apps' library: Reality" "$(tryit "$(link reality)" $WEB:8000 | cut -d' ' -f1,2)" "ok answered"
ok "the apps' library: Hysteria2 with the link's certificate" "$(tryit "$l" $WEB:8000 | cut -d' ' -f1,2)" "ok answered"
other hysteria2
ok "the apps' library: not to a server with another certificate" "$(tryit "$l" $WEB:8000 10 | cut -d' ' -f1-3)" "failed timeout no-answer"
back hysteria2
ok "the apps' library: and with its own again, through" "$(tryit "$l" $WEB:8000 | cut -d' ' -f1,2)" "ok answered"
clash reality older; echo "     (as profiles were up to 1.18.0: $(got 1082 6) of 100 bytes)"          # (not a check: a later Clash Meta or Xray may do without)
if [[ $fails -eq 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
