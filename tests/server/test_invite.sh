#!/usr/bin/env bash
# Tests for the one-time setup pages (vpn-sub invite), in a throwaway container with a made-up server:
#   tests/server/test_invite.sh            (needs docker)
# The tools and the file server are the real ones, the latter as its own user; stand-ins for systemctl,
# lego and the VPN installers. Nothing is downloaded but Debian's packages.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/../.."
	exec docker run --rm --name "vpnsync-feat-s4-invite-$$" -v "$PWD:/repo:ro" debian:12 bash -c \
		'(apt-get update && apt-get install -y python3 iproute2 openssl procps curl qrencode zbar-tools) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/server/test_invite.sh --inside'
fi
set +e
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
bin() { cat > "/usr/local/bin/$1"; chmod +x "/usr/local/bin/$1"; }
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup/reality /etc/wireguard /run/openvpn-server
cp /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/bin/* /usr/local/sbin/
L=/usr/local/lib/vpn-sync P=/root/vpn-setup O=/etc/openvpn/server PKI=/etc/openvpn/server/easy-rsa/pki
W=/var/lib/vpn-sync-sub U=/etc/systemd/system/vpnsync-sub.service
install -d $PKI/issued
# starts the file server the way its unit says: as its user, with its certificate in its own folder
bin systemctl <<'X'
#!/bin/bash
echo "$*" >> /run/calls
case "$*" in
	*"restart vpnsync-sub")
		[ ! -e /run/no-start ] || ! grep -q ReadWritePaths /etc/systemd/system/vpnsync-sub.service || exit 1
		pkill -f lib/vpn-sync/subserve.py; for i in 1 2 3 4 5 6 7 8 9; do pgrep -f lib/vpn-sync/subserve.py >/dev/null || break; /bin/sleep 0.2; done
		u=/etc/systemd/system/vpnsync-sub.service; rm -rf /run/cred; mkdir -m 755 /run/cred
		for k in cert key; do cat "$(sed -n "s/^LoadCredential=$k://p" $u)" > /run/cred/$k; chown vpnsync-sub /run/cred/$k; chmod 400 /run/cred/$k; done
		CREDENTIALS_DIRECTORY=/run/cred setsid setpriv --reuid=vpnsync-sub --regid=vpnsync-sub --clear-groups $(sed -n 's/^ExecStart=//p' $u) >> /run/journal 2>&1 < /dev/null 9>&- & ;;
	*"disable --now vpnsync-sub"*) pkill -f lib/vpn-sync/subserve.py ;;
	"is-active --quiet vpnsync-sub") pgrep -f lib/vpn-sync/subserve.py >/dev/null ;;
	is-active*|*firewalld*) exit 3 ;;
esac
X
bin lego <<'X'
#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in --path) p=$2 ;; --domains) d=$2 ;; esac; shift; done
mkdir -p "$p/certificates"; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 6 -keyout "$p/certificates/$d.key" -out "$p/certificates/$d.crt" -subj /CN=x 2>/dev/null
X
# every program the tools start, with its arguments
for c in python3 qrencode; do printf '#!/bin/sh\necho "$0 $*" >> /run/argv\nexec /usr/bin/%s "$@"\n' $c | bin $c; done
for c in logger journalctl wg iptables; do echo '#!/bin/sh' | bin $c; done
echo 203.0.113.9 > /var/lib/vpn-sync/endpoint; touch $P/openvpn-install.sh $P/wireguard-install.sh
cat > $L/nyr-remove.exp <<'X'
#!/bin/bash
case "$1" in
	*openvpn*) n="$2" awk -F'\t' -v OFS='\t' '$NF == "/CN=" ENVIRON["n"] {$1="R"} {print}' /etc/openvpn/server/easy-rsa/pki/index.txt > /run/i; cat /run/i > /etc/openvpn/server/easy-rsa/pki/index.txt ;;
	*) sed -i "/^# BEGIN_PEER $2\$/,/^# END_PEER $2\$/d" /etc/wireguard/wg0.conf ;;
esac
X
chmod +x $L/*.exp
printf '# ENDPOINT 203.0.113.9\n[Interface]\nAddress = 10.7.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
printf 'port 1194\nproto udp\nserver 10.8.0.0 255.255.255.0\n' > $O/server.conf
printf 'V\t33\t\t01\tunknown\t/CN=server\n' > $PKI/index.txt
wg_dev() { printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P\nAllowedIPs = 10.7.0.2/32\n# END_PEER %s\n' "$1" "$1" >> /etc/wireguard/wg0.conf; printf '[Interface]\nPrivateKey = wgkey-%s\n[Peer]\nEndpoint = 203.0.113.9:51820\n' "$1" > $P/$1.conf; chmod 600 $P/$1.conf; }
ov_dev() { printf 'V\t33\t\t09\tunknown\t/CN=%s\n' "$1" >> $PKI/index.txt; printf 'remote 203.0.113.9 1194\novkey-%s\n' "$1" > $P/$1.ovpn; chmod 600 $P/$1.ovpn; }
vless() { echo "vless://$1@203.0.113.9:8443?flow=f&sni=a&pbk=k&sid=s#$1" > $P/reality/$1.txt; }
for d in full gone; do wg_dev $d; ov_dev $d; vless $d; done; wg_dev plain; ov_dev other
web() { curl -sk -m 20 "$@"; }
code() { web -o /dev/null -w '%{http_code}' "$@"; }
at() { echo "https://127.0.0.1:8446/${1#https://*/}"; }
hash() { printf %s "${1##*/}" | sha256sum | cut -d' ' -f1; }
restarts() { grep -c 'restart vpnsync-sub' /run/calls; }

vpn-sub invite full > /run/o 2>&1; ok "needs subscriptions" "$?,$(grep -c 'turn them on first' /run/o)" 1,1
ok "and says so without any" "$(vpn-sub invites; echo $?)" 0
vpn-sub enable lab --accept-tos > /run/o 2>&1; ok "turned on" $? 0
for a in "" "nobody" "a.b" "../x" "full --hours" "full --hours 0" "full --hours 169" "full --hours 1.5" "full --hours 08" "full --hours -1" "full --day 1"; do
	# shellcheck disable=SC2086
	vpn-sub invite $a >/dev/null 2>&1; [[ $? -eq 1 ]] || ok "refuses [$a]" accepted refused
done
ok "nothing was made of those" "$(ls -A $W/pages | wc -l),$(vpn-sub invites)" "0,"

# ---- one page
: > /run/argv
u=$(vpn-sub invite full | tail -1); ok "its address" "$([[ "$u" =~ ^https://203\.0\.113\.9:8446/p/[A-Za-z0-9_-]{43}$ ]] && echo yes)" yes
ok "a day by default" "$(vpn-sub invites | awk -F'\t' -v now="$(date +%s)" '{print $1, $2, int(($3 - now + 5) / 3600), $4}')" "INVITE full 24 0"
ok "only root and the file server read it" "$(stat -c '%a %U %G' $W/pages "$W/pages/$(hash "$u").json" $W/opened | paste -sd,)" "2750 root vpnsync-sub,640 root vpnsync-sub,700 vpnsync-sub vpnsync-sub"
ok "its token is in no file" "$(grep -rlF -e "${u##*/}" /etc /var/lib /var/log /root /run /tmp 2>/dev/null)" ""
sub=$(vpn-sub link full)
# which sites use the VPN, for each device
rules() { web -A clash-verge "$(at "$sub")" | python3 -c 'import json, sys; r = json.load(sys.stdin)["rules"]; print(r[2], r[-1])'; }
was=$(rules); ok "sites: as for the whole server at first" "$(vpn-sub sites full | grep -v SITEGROUP | paste -sd' ')" "SITES	but	server SITE	@cn"
vpn-sub sites full only @ai x.com > /run/o 2>&1; ok "  its own choice" "$?,$(grep -v SITEGROUP /run/o | paste -sd' '),$(rules)" "0,SITES	only	device SITE	@ai SITE	x.com,DOMAIN-SUFFIX,x.com,VPN MATCH,DIRECT"
for a in "full only nope" "full but" "full everything x.com" "full maybe" "full only x.com;id"; do vpn-sub sites $a >/dev/null 2>&1; ok "  refuses [$a]" "$?,$(rules)" "64,DOMAIN-SUFFIX,x.com,VPN MATCH,DIRECT"; done
vpn-sub sites nobody >/dev/null 2>&1; ok "  and a device that isn't there" "$?" 66
ok "  only root reads it" "$(stat -c %a /etc/vpn-sync/sub/sites /etc/vpn-sync/sub/sites/full | paste -sd,)" 700,600
vpn-sub sites full server > /run/o; ok "  as the server has it again" "$(head -1 /run/o),$(ls /etc/vpn-sync/sub/sites),$(rules)" "SITES	but	server,,$was"
ok "no secret was an argument of anything" "$(grep -cE -e "${u##*/}|${sub##*/}|wgkey|ovkey|vless://" /run/argv),$(grep -q subinvite.py /run/argv && grep -q 'bin/qrencode' /run/argv && echo some)" "0,some"
A=$(at "$u")
for _ in 1 2 3; do code "$A" >/dev/null; done; ok "looking at it" "$(code "$A"),$(web "$A" | grep -c 'method="post"'),$(ls -A $W/opened | wc -l)" 200,1,0
ok "no file before" "$(code "$A?file=wireguard")" 404
web -X POST "$A" > /run/page; ok "opened" "$(grep -c 'VPN for full' /run/page),$(vpn-sub invites | cut -f4 | grep -c '^1[0-9]\{9\}$')" 1,1
ok "opened in Chinese" "$(web -X POST -H 'Accept-Language: zh-CN' "$A" | grep -c 'full 的 VPN')" 1
for f in wireguard:conf openvpn:ovpn; do ok "${f%:*} is the profile" "$(web "$A?file=${f%:*}" | cmp - $P/full.${f#*:} && echo same)" same; done
python3 - <<'X'
import re, base64
for i, x in enumerate(re.findall("base64,([^\"]+)", open("/run/page").read())): open("/run/qr%d.png" % i, "wb").write(base64.b64decode(x))
X
for i in 0 1 2; do zbarimg -q --nodbus --raw /run/qr$i.png; done > /run/codes
ok "its codes are the profile, the address and the link" "$(sed '/^$/d' /run/codes)" "$(cat $P/full.conf; echo "$sub"; cat $P/reality/full.txt)"
ok "the address on it works" "$(code "$(at "$sub")")" 200
# what the device has left: in its address's answers and on its page, from what vpn-usage keeps
left() { web -D - -o /dev/null "$(at "$sub")" | tr -d '\r' | grep -i '^subscription-userinfo' | sed 's/expire=[0-9]*/expire=E/'; }
vpn-usage limit full --monthly 5GB --action pause >/dev/null 2>&1; vpn-usage expire full 2099-12-31 >/dev/null 2>&1
ok "its address says what it has left" "$(left)" "subscription-userinfo: upload=0; download=0; total=5368709120; expire=E"
ok "and so does its page" "$(web -X POST "$A" | grep -c '5 GB of 5 GB left this month, last day 31 December 2099')" 1
ok "only root writes that" "$(stat -c '%a %U %G' $W/info "$W/info/$(hash "$sub").json" | paste -sd,)" "2750 root vpnsync-sub,640 root vpnsync-sub"
vpn-usage limit full --clear >/dev/null 2>&1; vpn-usage expire full never >/dev/null 2>&1
ok "nothing in its answers without a limit or a last day" "$(left)" ""
# its own page, with a secret of its own: named in its answers, linked from the setup page
page=$(vpn-sub page full); own=$(at "$page")
ok "its own page" "$(code "$own"),$(web "$own" | grep -c 'Data used each day, last 30 days')" 200,1
ok "its secret isn't the address's" "$([[ "${page##*/}" != "${sub##*/}" && ${#page} == ${#sub} ]] && echo different),$(code "$(at "${sub/\/s\//\/u\/}")")" different,404
ok "its answers name it" "$(web -D - -o /dev/null -H 'Host: vpn.example:8446' "$(at "$sub")" | tr -d '\r' | grep -i '^profile-web-page-url')" "profile-web-page-url: https://vpn.example:8446/u/${page##*/}"
ok "the setup page links to it" "$(web -X POST "$A" | grep -c "href=\"$page\"")" 1
ok "an unknown one is nothing" "$(code "https://127.0.0.1:8446/u/$(printf 'Z%.0s' {1..43})")" 404
printf 'The server moves on Sunday' | vpn-sub notice set --days 3 > /run/o 2>&1; ok "a notice for everyone" "$?,$(web "$own" | grep -c 'The server moves on Sunday'),$(web -X POST "$A" | grep -c 'The server moves on Sunday')" 0,1,1
vpn-sub contact https://t.me/alex > /run/o 2>&1; ok "and a contact" "$(cut -f1,4 /run/o | paste -sd,),$(web "$own" | grep -c 'href="https://t.me/alex"')" "NOTICE	The server moves on Sunday,CONTACT,1"
ok "only root writes it" "$(stat -c '%a %U %G' $W/notice.json)" "640 root vpnsync-sub"
vpn-sub notice clear >/dev/null 2>&1; ok "taken away again" "$(vpn-sub notice),$(web "$own" | grep -c Sunday)" "CONTACT	https://t.me/alex,0"
vpn-sub contact clear >/dev/null 2>&1; vpn-sub contact javascript:x >/dev/null 2>&1; ok "a contact that can't be is refused" "$?,$(vpn-sub notice)" 64,
printf x | vpn-sub notice set --days 0 >/dev/null 2>&1; ok "and so are no days" "$?,$(vpn-sub notice)" 1,
ok "the app is told its name, not its secret" "$(web -D - -o /dev/null "$(at "$sub")" | tr -d '\r' | grep -i '^profile-title')" "profile-title: base64:$(printf lab | base64)"
systemctl restart vpnsync-sub; sleep 1; ok "a restart remembers" "$(code -X POST "$A"),$(stat -c %U "$W/opened/$(hash "$u")")" 200,vpnsync-sub
ok "the file server can write nowhere else" "$(setpriv --reuid=vpnsync-sub --regid=vpnsync-sub --clear-groups sh -c "touch $W/x $W/pages/x $W/www/x $W/info/x /etc/vpn-sync/sub/x $P/x; cat $P/full.conf /etc/vpn-sync/sub/tokens.tsv" 2>/dev/null; ls $W/x $W/pages/x $W/info/x 2>/dev/null)" ""

# ---- a page for connecting automatically
printf 'Home\nOffice 5G\n' | vpn-sub invite full --auto away > /run/o; ok "an automatic one" "$?" 0; a=$(at "$(tail -1 /run/o)")
ok "its page" "$(web -X POST "$a" | grep -c 'turns off at Home and Office 5G')" 1
web "$a?file=iphone" > /run/p; python3 -I - /run/p $P/full.conf > /run/o <<'X'
import plistlib, sys
v = plistlib.load(open(sys.argv[1], "rb"))["PayloadContent"][0]
print(v["VendorConfig"]["WgQuickConfig"] == open(sys.argv[2]).read(), v["VPN"]["OnDemandRules"][0]["SSIDMatch"], v["UserDefinedName"])
X
ok "its profile" "$(cat /run/o)" "True ['Home', 'Office 5G'] lab"
vpn-sub render; ok "it stays one when devices change" "$(web "$a?file=iphone" | cmp - /run/p && echo same)" same
for m in "away" "sometimes" ""; do vpn-sub invite full --auto $m < /dev/null >/dev/null 2>&1; ok "refuses --auto [$m]" "$?,$(code "$a")" 1,200; done
head -c 60 /dev/zero | tr '\0' a | vpn-sub invite full --auto away >/dev/null 2>&1; ok "and a name that's too long" "$?,$(code "$a")" 64,200
printf '[Interface]\n' > /run/x; mv $P/full.conf /run/full.conf; vpn-sub invite full --auto always > /run/o 2>&1; ok "it needs WireGuard" "$?,$(grep -c 'only WireGuard' /run/o)" 66,1; mv /run/full.conf $P/full.conf
ok "no Wi-Fi name was an argument" "$(grep -c 'Office 5G' /run/argv)" 0

# ---- one per device, and the ways it ends
u2=$(vpn-sub invite full --hours 2 | tail -1); A2=$(at "$u2"); ok "a new one replaces it" "$(code "$A"),$(code "$A2"),$(vpn-sub invites | wc -l),$(ls -A $W/opened | wc -l)" 404,200,1,0
ok "and it isn't opened yet" "$(vpn-sub invites | awk -F'\t' -v now="$(date +%s)" '{print int(($3 - now + 5) / 3600), $4}')" "2 0"
vpn-sub invite plain >/dev/null; vpn-sub invite full >/dev/null & vpn-sub invite full >/dev/null & wait; ok "two at once leave one" "$(vpn-sub invites | cut -f2 | paste -sd,),$(ls -A $W/pages | wc -l)" "full,plain,2"
u=$(vpn-sub invite full | tail -1); A=$(at "$u")
vpn-sub invite full 2>/dev/null | true; sleep 0.5; ok "a caller that's gone: the one before stays" "$(code "$A"),$(ls -A $W/pages | wc -l)" 200,2
mv $L/subinvite.py /run/; printf 'import sys\nif sys.argv[1] == "render" and sys.argv[5] != "keep": open(sys.argv[2], "w").close(); sys.exit(1)\nexec(open("/run/subinvite.py").read())\n' > $L/subinvite.py
vpn-sub invite full >/dev/null 2>&1; ok "one that fails leaves nothing, and the one before" "$?,$(ls -A $W/pages | wc -l),$(code "$A")" 1,2,200; mv /run/subinvite.py $L/
old=$(vpn-sub link full); code -X POST "$A" >/dev/null; vpn-sub rotate full >/dev/null; ok "a new subscription address is on it" "$(web -X POST "$A" | grep -cF "$(vpn-sub link full)"),$(web -X POST "$A" | grep -cF "$old"),$(vpn-sub invites | grep -c '^INVITE	full	.*	1')" 1,0,1
sed -i 's/:51820/:51821/' $P/full.conf; vpn-sub render; ok "and what's in the profiles now" "$(web "$A?file=wireguard" | cmp - $P/full.conf && echo same)" same
mark=$W/opened/$(hash "$u"); setpriv --reuid=vpnsync-sub --regid=vpnsync-sub --clear-groups ln -sfn "$(( $(date +%s) - 901 )),0,-" "$mark"
ok "15 minutes later" "$(code "$A"),$(code -X POST "$A"),$(code "$A?file=wireguard"),$(web "$A"),$(vpn-sub invites | grep -c full)" "404,404,404,not found,0"
vpn-sub render; ok "and its keys are gone from the disk" "$(ls $W/pages/"$(hash "$u")".json "$mark" 2>/dev/null; grep -rl wgkey-full $W)" ""
u=$(vpn-sub invite full | tail -1); A=$(at "$u"); python3 - "$W/pages/$(hash "$u").json" <<'X'
import json, sys
p = json.load(open(sys.argv[1])); p["made"] = [p["made"][0] - 86401, 0, "-"]; json.dump(p, open(sys.argv[1], "w"))
X
ok "past its hours" "$(code "$A"),$(code -X POST "$A"),$(vpn-sub invites | grep -c full)" 404,404,0; vpn-sub renew; ok "and gone" "$(ls $W/pages | wc -l)" 1
u=$(vpn-sub invite full | tail -1); ok "taken back" "$(vpn-sub uninvite full),$(code "$(at "$u")"),$(vpn-sub uninvite full)" "full's setup page is gone,404,full has no setup page"
vpn-sub uninvite 'a b' >/dev/null 2>&1; ok "uninvite checks the name" $? 1
u=$(vpn-sub invite gone | tail -1); A=$(at "$u"); code -X POST "$A" >/dev/null; vpn-remove-client gone >/dev/null 2>&1; ok "a removed device's page is dead" "$(code "$A"),$(code -X POST "$A"),$(grep -rl wgkey-gone $W)" "404,404,"
wg_dev gone; ok "also when there's one by that name again" "$(vpn-sub render; code "$A")" 404
u=$(vpn-sub invite gone | tail -1); vpn-sub forget gone; ok "forgotten while its profiles are still there (new keys)" "$(code "$(at "$u")")" 404
# what a file server gone bad could put in its folder
u=$(vpn-sub invite full | tail -1); ln -s /etc/shadow $W/opened/x; mkdir -p $W/opened/y/z; mkfifo $W/opened/fifo; ln -sfn "x,$(head -c 3000 /dev/zero | tr '\0' 9)" "$W/opened/$(hash "$u")"
timeout 20 vpn-sub invites > /run/o; ok "odd marks: shut, and no harm" "$?,$(grep -c full /run/o),$(timeout 20 vpn-sub render; echo $?),$(ls -A $W/opened | wc -l),$(stat -c %s /etc/shadow | grep -c '^[1-9]')" 0,0,0,0,1

# ---- devices with less, and more
A=$(at "$(vpn-sub invite plain | tail -1)"); web -X POST "$A" > /run/page; ok "WireGuard only" "$(grep -c '?file=wireguard' /run/page),$(grep -c 'id="sub"\|?file=openvpn\|id="links"' /run/page)" 1,0
A=$(at "$(vpn-sub invite other | tail -1)"); web -X POST "$A" > /run/page; ok "OpenVPN only" "$(grep -c '?file=openvpn' /run/page),$(grep -c 'id="sub"\|?file=wireguard\|id="links"' /run/page)" 1,0
mkdir -p $P/addons/amneziawg $P/addons/odd; echo awgkey > $P/addons/amneziawg/plain.conf; echo 'x://"><script>alert(1)</script>' > $P/addons/odd/plain.txt
A=$(at "$(vpn-sub invite plain | tail -1)"); web -X POST "$A" > /run/page; ok "AmneziaWG" "$(web "$A?file=amneziawg"),$(web -D - -o /dev/null "$A?file=amneziawg" | grep -c 'filename="plain.conf"')" awgkey,1
ok "an odd link is text" "$(grep -c '&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;' /run/page),$(grep -o '<script>' /run/page | wc -l)" 1,1
echo > $P/reality/empty.txt; n=$(ls -A $W/pages | wc -l); vpn-sub invite empty >/dev/null 2>&1; ok "a device with nothing to show" "$?,$(ls -A $W/pages | wc -l)" "66,$n"
: > /run/calls; vpn-sub render; vpn-sub renew; vpn-sub invite full >/dev/null; ok "nothing new: no restart" "$(restarts)" 0

# ---- a server from before there were setup pages
was() { python3 - $U <<'X'
import sys
t = open(sys.argv[1]).read()
open(sys.argv[1], "w").write("".join(l for l in t.replace(" 8446 /var/lib/vpn-sync-sub\n", " 8446\n").splitlines(True) if not l.startswith("ReadWritePaths")))
X
	rm -rf $W/pages $W/opened; systemctl restart vpnsync-sub; sleep 1; sha256sum < /etc/vpn-sync/sub/lego/certificates/203.0.113.9.crt | cut -d' ' -f1 > /etc/vpn-sync/sub/loaded; : > /run/calls; }
new=$(cat $U); was; S=$(at "$(vpn-sub link full)")
ok "its unit serves subscriptions, and no pages" "$(code "$S"),$(code "https://127.0.0.1:8446/p/$(printf 'A%.0s' {1..43})")" 200,404
vpn-sub render; ok "adding devices doesn't restart it" "$(restarts),$(code "$S")" 0,200
vpn-sub renew; vpn-sub renew; ok "renew brings it up to date, once" "$(restarts),$([[ "$(cat $U)" == "$new" ]] && echo same),$(code "$S")" 1,same,200
was; A=$(at "$(vpn-sub invite full | tail -1)"); ok "so does the first page" "$(restarts),$([[ "$(cat $U)" == "$new" ]] && echo same),$(code -X POST "$A"),$(code "$S")" 1,same,200,200
was; o=$(cat $U); touch /run/no-start; vpn-sub invite full > /run/o 2>&1; ok "when the new unit doesn't start, the one before is back" "$?,$([[ "$(cat $U)" == "$o" ]] && echo same),$(sleep 1; code "$S"),$(ls -A $W/pages | wc -l)" 1,same,200,0
rm /run/no-start; vpn-sub renew; ok "and it's tried again" "$?,$([[ "$(cat $U)" == "$new" ]] && echo same)" 0,same
rm -rf $W/opened; : > /run/calls; A=$(at "$(vpn-sub invite full | tail -1)"); ok "its folder is made again, and the file server has it" "$(code -X POST "$A"),$(restarts)" 200,1
ok "no token was logged" "$(grep -c '/p/' /run/journal)" 0
vpn-sub disable >/dev/null; ok "off: nothing left" "$(ls -d $W $U /etc/vpn-sync/sub 2>/dev/null; pgrep -fc lib/vpn-sync/subserve.py)" 0
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
