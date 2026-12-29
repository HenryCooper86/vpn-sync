#!/usr/bin/env bash
# Tests for the server's bash tools, in a throwaway container with a made-up server:
#   tests/server/test_tools.sh            (needs docker)
# Inside the container the tools themselves run, with stand-ins for systemctl, curl, wg, the VPN
# installers and lego; nothing is downloaded but Debian's packages.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/../.."
	exec docker run --rm -v "$PWD:/repo:ro" debian:12 bash -c \
		'(apt-get update && apt-get install -y python3 iproute2 openssl procps) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/server/test_tools.sh --inside'
fi
set +e
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
bin() { cat > "/usr/local/bin/$1"; chmod +x "/usr/local/bin/$1"; }
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /run/openvpn-server
cp /repo/server/lib/* /usr/local/lib/vpn-sync/; cp /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
L=/usr/local/lib/vpn-sync P=/root/vpn-setup O=/etc/openvpn/server PKI=/etc/openvpn/server/easy-rsa/pki
install -d $PKI/issued
bin systemctl <<'X'
#!/bin/bash
echo "$*" >> /run/calls
case "$*" in *firewalld*|is-active*) exit 3 ;; "restart xray.service") [ ! -e /run/no-xray ] ;; esac
X
bin ss <<'X'
#!/bin/bash
[ -e /run/listening ] && echo "LISTEN 0 1 0.0.0.0:8443 0.0.0.0:*"
X
bin curl <<'X'
#!/bin/bash
case "$*" in *api.github*) echo '{"tag_name": "v1.2.3"}' ;; *checkip*) cat /run/ip ;; *) exit 22 ;; esac
X
bin sleep < <(echo '#!/bin/sh'; echo 'case "$1" in 0.*|3) exec /bin/sleep "$1" ;; esac')
bin qrencode <<'X'
#!/bin/bash
while [ $# -gt 0 ]; do [ "$1" = -o ] && touch "$2"; shift; done
X
for c in logger journalctl wg unzip; do echo '#!/bin/sh' | bin $c; done
echo 203.0.113.9 | tee /run/ip > /var/lib/vpn-sync/endpoint; touch $P/openvpn-install.sh $P/wireguard-install.sh
# what the installers' menus do, without the menus
cat > $L/nyr-addclient.exp <<'X'
#!/bin/bash
/bin/sleep 0.3
case "$1" in
	*openvpn*) printf 'V\t33\t\t09\tunknown\t/CN=%s\n' "$2" >> /etc/openvpn/server/easy-rsa/pki/index.txt; echo 'remote 203.0.113.9 1194' > "/root/vpn-setup/$2.ovpn" ;;
	*) n=$(grep -c AllowedIPs /etc/wireguard/wg0.conf); /bin/sleep 0.2
		printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P\nAllowedIPs = 10.7.0.%s/32\n# END_PEER %s\n' "$2" $((n + 2)) "$2" >> /etc/wireguard/wg0.conf
		printf '[Peer]\nEndpoint = 203.0.113.9:51820\n' > "/root/vpn-setup/$2.conf" ;;
esac
X
cat > $L/nyr-remove.exp <<'X'
#!/bin/bash
case "$1" in
	*openvpn*) n="$2" awk -F'\t' -v OFS='\t' '$NF == "/CN=" ENVIRON["n"] {$1="R"} {print}' /etc/openvpn/server/easy-rsa/pki/index.txt > /run/i; cat /run/i > /etc/openvpn/server/easy-rsa/pki/index.txt ;;
	*) sed -i "/^# BEGIN_PEER $2\$/,/^# END_PEER $2\$/d" /etc/wireguard/wg0.conf ;;
esac
X
chmod +x $L/*.exp
printf '# ENDPOINT 203.0.113.9\n[Interface]\nAddress = 10.7.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
printf 'port 1194\nproto udp\nserver 10.8.0.0 255.255.255.0\n' > $O/server.conf; printf 'remote 203.0.113.9 1194\n' > $O/client-common.txt
printf 'V\t33\t\t01\tunknown\t/CN=server\n' > $PKI/index.txt
cert() { awk -F'\t' -v n="/CN=$1" '$NF==n {print $1}' $PKI/index.txt | paste -sd ''; }

# ---- devices
vpn-add-client phone tablet tv axb >/dev/null; ok "adds devices" "$(vpn-export-profiles --list | wc -l)" 4
vpn-add-client one >/dev/null & vpn-add-client two >/dev/null & wait
ok "two at once get their own addresses" "$(grep AllowedIPs /etc/wireguard/wg0.conf | sort | uniq -d)" ""
( vpn-add-client same; echo $? ) > /run/a 2>/dev/null & ( vpn-add-client same; echo $? ) > /run/b 2>/dev/null & wait
ok "the same name twice: one wins" "$(tail -qn1 /run/a /run/b | sort | paste -sd,)" 0,65
( flock 9; /bin/sleep 3 ) 9>/run/vpn-sync.lock & /bin/sleep 0.3; VPNSYNC_LOCK=/run/vpn-sync.lock vpn-add-client late >/dev/null; ok "waits for another change" $? 0; wait
vpn-remove-client a.b 2>/dev/null; ok "a name isn't a pattern" "$?,$(cert axb)" "64,V"
printf 'V\t33\t\t08\tunknown\t/CN=a.b\n' >> $PKI/index.txt; vpn-remove-client a.b >/dev/null; ok "an odd name that exists goes, and only it" "$?,$(cert a.b),$(cert axb)" "0,R,V"
for i in $(seq 20000); do printf 'V\t33\t\t%s\tunknown\t/CN=d%s\n' "$i" "$i"; done >> $PKI/index.txt
vpn-remove-client tv >/dev/null; ok "revoked on a server with many certificates" "$(cert tv)" R
sed -i '/CN=d[0-9]/d' $PKI/index.txt
printf 'CLIENT_LIST,late,1.2.3.4:5,10.8.0.2,,1,2,x,1,UNDEF,0,0\nEND\n' > /run/openvpn-server/status-server.log
: > /run/calls; vpn-remove-client same >/dev/null; ok "nobody connected: no restart" "$(grep -c 'restart openvpn' /run/calls)" 0
vpn-remove-client late >/dev/null; ok "a connected device's session ends" "$(grep 'restart openvpn' /run/calls)" "restart openvpn-server@server.service"

# ---- the public IP
printf 'remote 192.0.2.50 1194\n' > $P/other.ovpn; printf '[Peer]\nEndpoint = 192.0.2.50:1\n' > $P/foreign.conf
sed -i 's/^Endpoint.*/Endpoint = [2001:db8::5]:51820/' $P/tablet.conf
echo "203.0.113.10 me.example" >> /etc/hosts; sed -i 's/203.0.113.9/me.example/' $P/tablet.ovpn
echo 203.0.113.10 > /run/ip; vpn-endpoint-sync >/dev/null; n=$(find /root/vpn-sync-backups -name 'endpoint-*' | wc -l); vpn-endpoint-sync >/dev/null
ok "a device's profile follows the IP" "$(cat $P/phone.ovpn)" "remote 203.0.113.10 1194"
ok "other servers' profiles don't" "$(grep -c 192.0.2.50 $P/other.ovpn $P/foreign.conf | cut -d: -f2 | paste -sd,)" 1,1
ok "nor a host name of this server" "$(cat $P/tablet.ovpn)" "remote me.example 1194"
ok "and nothing is left to do" "$(find /root/vpn-sync-backups -name 'endpoint-*' | wc -l)" "$n"
ok "other servers' profiles aren't devices" "$(vpn-export-profiles --list | grep -cE 'other|foreign')" 0
# a profile that can't be written: said on stderr, the status says so, the others are done; and what's written first is private
printf '#!/bin/bash\ncase "$*" in *mark=*) [[ "$(stat -L -c %%F /proc/$$/fd/1)" == regular* ]] && stat -L -c %%a /proc/$$/fd/1 >> /run/modes ;; esac\nexec /usr/bin/awk "$@"\n' | bin awk
: > /run/modes; echo 203.0.113.11 > /run/ip; mkdir $P/phone.ovpn.vpnsync-new
out=$(vpn-endpoint-sync 2>&1 >/dev/null); rc=$?
ok "a profile that can't be updated is said, and the status says so" "$rc,$(grep -c "phone.ovpn wasn't updated" <<< "$out"),$(grep -l 203.0.113.10 $P/*.ovpn $O/client-common.txt | paste -sd' ')" "1,1,$P/phone.ovpn"
ok "  the text of a profile is private while it's made" "$(sort -u /run/modes | paste -sd' ')" "600"
rmdir $P/phone.ovpn.vpnsync-new; rm -f /usr/local/bin/awk
echo 203.0.113.10 > /run/ip; vpn-endpoint-sync >/dev/null; ok "  and the next run does it" "$?,$(cat $P/phone.ovpn),$(ls $P/*.vpnsync-new 2>/dev/null | wc -l)" "0,remote 203.0.113.10 1194,0"

# ---- an Xray that isn't ours
mkdir -p /usr/local/etc/xray; X=/usr/local/etc/xray/config.json
echo '{"inbounds":[{"protocol":"vless","settings":{"clients":[]},"streamSettings":{"security":"reality"}}]}' > $X; cp $X /run/x; echo theirs > /etc/systemd/system/xray.service
vpn-reality install >/dev/null 2>&1; vpn-reality add phone; vpn-reality uninstall >/dev/null 2>&1
ok "someone else's Xray is left alone" "$(cmp $X /run/x && cat /etc/systemd/system/xray.service)" theirs
rm $X /etc/systemd/system/xray.service; vpn-reality install >/dev/null 2>&1; ok "a failed download leaves nothing" "$(find /usr/local/etc/xray -type f)" ""

# ---- Reality users
cp /run/x $X; printf 'port 8443\nsni a.example\npublic k\nshortid s\n' > /usr/local/etc/xray/vpn-sync-keys; touch /run/listening
vpn-reality add phone tablet; link=$(cat $P/reality/phone.txt); : > /run/calls
ok "suspend" "$(vpn-reality suspend phone)" "Reality: suspended phone"
ok "out of the config" "$(grep -c phone $X)" 0
vpn-reality suspend phone; vpn-reality suspend nobody-here; ok "again, or no such device: no restart" "$?,$(grep -c 'restart xray' /run/calls)" 0,1
ok "only root reads it" "$(stat -c %a /usr/local/etc/xray/vpn-sync-held)" 600
vpn-reality add phone 2>/dev/null; ok "add refuses a suspended name" $? 1
vpn-reality profiles; ok "its link stays" "$(cat $P/reality/phone.txt)" "$link"
vpn-reality unsuspend phone >/dev/null; ok "and back, the same" "$(grep -c "$(cut -d/ -f3 <<< "$link" | cut -d@ -f1)" $X),$(find /usr/local/etc/xray -name "*held" | wc -l)" 1,0
cp $X /run/x2; touch /run/no-xray; vpn-reality add laptop 2>/dev/null; ok "put back when Xray doesn't restart" "$?,$(cmp $X /run/x2 && echo same)" 1,same
vpn-remove-client phone > /run/o 2>/dev/null; ok "a device still on Reality is an error" "$?,$(grep -c REMOVED=phone /run/o)" 70,1; rm /run/no-xray
vpn-remove-client phone > /run/o 2>&1; ok "and can be removed again" "$?,$(grep -c '^Reality: removed phone' /run/o),$(grep -c phone $X)" 0,1,0
vpn-reality suspend tablet >/dev/null; vpn-reality remove tablet; ok "remove drops a suspended one" "$(find /usr/local/etc/xray -name "*held" | wc -l)" 0

# ---- a Reality device can't reach sing-box's API ports by any name: "geoip:private" only judges an address
printf '#!/bin/sh\nexit 0\n' > /usr/local/bin/xray; chmod +x /usr/local/bin/xray; printf 'Description=Xray (VLESS + Reality, set up by vpn-sync)\n' > /etc/systemd/system/xray.service
blocked() { python3 -c 'import json; r = json.load(open("/usr/local/etc/xray/config.json"))["routing"]["rules"]; print(r.index({"type": "field", "port": "29810-29899", "outboundTag": "block"}) if {"type": "field", "port": "29810-29899", "outboundTag": "block"} in r else -1, r[0]["outboundTag"], "block" in [o.get("tag") for o in json.load(open("/usr/local/etc/xray/config.json")).get("outbounds", [])])'; }
out=$(vpn-reality repair 2>&1)
ok "a config of an earlier version gets the rule (after the socket's own), and the outbound it names" "$(blocked),$(grep -c "API port refused" <<< "$out")" "1 vpnsync-api True,1"
out=$(vpn-reality repair 2>&1); ok "  and the next time nothing changes" "$(blocked),$(grep -c "API port refused" <<< "$out")" "1 vpnsync-api True,0"
rm -f /usr/local/bin/xray /etc/systemd/system/xray.service

# ---- sing-box users
. $L/common.sh; echo '{"inbounds":[{"type":"shadowsocks","users":[]}]}' > /run/s.json; G='{"name": n, "password": secrets.token_hex(4)}'
u() { link_users /run/s.json /run/s.held singbox "$G" "$@"; }
u add a b >/dev/null; cp /run/s.json /run/s0; u suspend a b >/dev/null; ok "never without any user" "$(grep -c '"name": "(nobody)"' /run/s.json)" 1
ok "suspending again changes nothing" "$(u suspend a b)" ""; ok "still listed" "$(u list | wc -l)" 2
u unsuspend a b >/dev/null; ok "the same users again" "$(cmp /run/s.json /run/s0 && echo same)" same

# ---- subscriptions
bin lego <<'X'
#!/bin/bash
[ -e /run/no-lego ] && exit 1
while [ $# -gt 0 ]; do case "$1" in --path) p=$2 ;; --domains) d=$2 ;; esac; shift; done
mkdir -p "$p/certificates"; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 6 -keyout "$p/certificates/$d.key" -out "$p/certificates/$d.crt" -subj /CN=x 2>/dev/null
X
rm /run/listening; vpn-reality uninstall >/dev/null; mkdir -p $P/reality
v() { echo "vless://$1@203.0.113.10:8443?flow=f&sni=a&pbk=k&sid=s#x" > "$P/reality/$1.txt"; }
v one; v two
bin ss <<'X'
#!/bin/bash
grep -q 'restart vpnsync-sub' /run/calls && case "$*" in *8446*) echo "LISTEN 0 1 0.0.0.0:8446 0.0.0.0:*" ;; esac
X
: > /run/calls; vpn-sub enable lab --accept-tos >/dev/null; t=$(vpn-sub link one); t=${t##*/}
served() { ls "/var/lib/vpn-sync-sub/www/$(printf %s "$1" | sha256sum | cut -d' ' -f1)" 2>/dev/null | wc -l; }
ok "a device's files are served" "$(served "$t")" 2
rm $P/reality/one.txt; vpn-remove-client one >/dev/null; ok "a removed device's address is dead" "$(served "$t")" 0
vpn-add-client bare >/dev/null; vpn-sub link bare >/dev/null 2>&1; ok "a device without links has no address" $? 66; vpn-sub rotate bare >/dev/null 2>&1; ok "nor a new one" $? 66; vpn-remove-client bare >/dev/null
vpn-add-client one >/dev/null; v one; ok "and stays dead" "$([[ "$(vpn-sub link one)" == *"$t" ]] && echo same || echo new)" new
# (read by name and to the end, as the file server does: a listing can miss a file for the moment it's replaced)
t=$(vpn-sub link two); t=${t##*/}; d="/var/lib/vpn-sync-sub/www/$(printf %s "$t" | sha256sum | cut -d' ' -f1)"; miss=0
( for _ in 1 2 3 4 5 6; do vpn-sub render & done; wait ) & p=$!
while kill -0 $p 2>/dev/null; do [[ "$(base64 -d "$d/links" 2>/dev/null)" == vless://* ]] && grep -q 'MATCH,VPN' "$d/clash.yaml" 2>/dev/null || miss=1; done
ok "always something to serve" $miss 0
echo 203.0.113.11 > /var/lib/vpn-sync/endpoint; touch /run/no-lego; vpn-sub renew >/dev/null 2>&1; ok "a new IP without a certificate fails" "$?,$(vpn-sub status | cut -f4)" 1,203.0.113.10
rm /run/no-lego; vpn-sub renew; ok "and is tried again" "$?,$(vpn-sub status | cut -f4),$(grep -c 203.0.113.11.crt /etc/systemd/system/vpnsync-sub.service)" 0,203.0.113.11,1
vpn-sub disable >/dev/null; ok "a lego that was there stays" "$(ls /usr/local/bin/lego)" /usr/local/bin/lego

# ---- ports, add-on ids, the probes' peers
mkdir -p /etc/vpn-sync/addons; printf 'ID=tuic\nNAME="TUIC v5"\nPORTS="udp 8445"\nUNITS="x.service"\n' > /etc/vpn-sync/addons/tuic.conf
ok "a stopped add-on keeps its port" "$(vpn-set-port wireguard 8445 2>&1 | grep -c 'used by TUIC v5')" 1
ok "an add-on's status" "$(vpn-service tuic status | cut -f1,2)" "SERVICE	tuic"
for id in openvpn wireguard reality all ssh bbr; do echo true | vpn-addon custom $id --name X --kind service >/dev/null 2>&1 && ok "reserved id $id" taken refused; done
vpn-addon uninstall ../addons/tuic 2>/dev/null; ok "an id isn't a path" "$?,$(ls /etc/vpn-sync/addons)" 1,tuic.conf

# ---- the swap file: stand-ins for swapon and swapoff, and files of its own for /proc/swaps and fstab
export VPNSYNC_SWAPS=/run/swaps VPNSYNC_FSTAB=/run/fstab VPNSYNC_SWAPFILE=/run/swapfile VPNSYNC_SWAP_MB=8
bin swapon <<'X'
#!/bin/bash
[ ! -e /run/no-swapon ] || exit 1
printf '%s file %s 512 -2\n' "$1" "$(( $(stat -c %s "$1") / 1024 ))" >> /run/swaps
X
bin swapoff <<'X'
#!/bin/bash
[ ! -e /run/no-swapoff ] || exit 1
grep -v "^$1 " /run/swaps > /run/swaps.new; cat /run/swaps.new > /run/swaps
X
swaps() { printf 'Filename Type Size Used Priority\n%s' "${1:-}" > /run/swaps; }
A=/etc/vpn-sync/addons
swaps; printf 'LABEL=root / ext4 defaults 0 1' > /run/fstab          # (no newline at its end)
ok "the swap file is in the catalog" "$(vpn-addon catalog | awk -F'\t' '$2=="swap" {print $3, $4, $6}')" "service 0 Swap file"
vpn-addon install swap >/dev/null 2>&1; ok "swap: installed" "$?,$(stat -c '%a %s' /run/swapfile),$(awk 'NR>1 {print $1}' /run/swaps)" "0,600 8388608,/run/swapfile"
ok "a line of its own in fstab, the others as they were" "$(paste -sd'|' /run/fstab)" "LABEL=root / ext4 defaults 0 1|/run/swapfile none swap sw 0 0"
ok "it's listed, with its size and what's used" "$(vpn-addon list | awk -F'\t' '$2=="swap" {print $3, $4, $5}'),$(vpn-addon info swap | paste -sd' ')" "service none catalog,SWAP_SIZE=8388608 SWAP_USED=524288"
vpn-addon install swap >/dev/null 2>&1; ok "twice is once" "$?,$(grep -c swapfile /run/fstab)" 0,1
# an install that was cut off after the swap went on: the next one keeps that swap, and finishes
rm $A/swap.conf; sed -i '/swapfile/d' /run/fstab; touch /run/no-swapoff; i=$(stat -c %i /run/swapfile)
VPNSYNC_SWAP_MB=99999999 vpn-addon install swap >/dev/null 2>&1; ok "after one that was cut off, whatever room the disk has now" "$?,$([[ $(stat -c %i /run/swapfile) == "$i" ]] && echo kept),$(grep -c swapfile /run/fstab),$(awk 'NR>1' /run/swaps | wc -l)" 0,kept,1,1
rm /run/no-swapoff
touch /run/no-swapoff; vpn-addon uninstall swap >/dev/null 2>&1; ok "no memory to do without it: it stays" "$?,$(ls $A/swap.conf),$(grep -c swapfile /run/fstab),$(ls /run/swapfile)" "1,$A/swap.conf,1,/run/swapfile"
rm /run/no-swapoff; printf 'MemTotal: 421000 kB\nMemAvailable: 60000 kB\n' > /run/meminfo
out=$(VPNSYNC_MEMINFO=/run/meminfo vpn-addon uninstall swap 2>&1); ok "what's in it wouldn't fit in memory: it isn't turned off" "$?,$(grep -c "enough free memory" <<< "$out"),$(awk 'NR>1' /run/swaps | wc -l),$(ls $A/swap.conf)" "1,1,1,$A/swap.conf"
vpn-addon uninstall swap >/dev/null 2>&1; ok "swap: removed" "$?,$(ls /run/swapfile $A/swap.conf $A/swap 2>/dev/null | wc -l),$(awk 'NR>1' /run/swaps | wc -l),$(paste -sd'|' /run/fstab)" "0,0,0,LABEL=root / ext4 defaults 0 1"
swaps '/swap.img file 1048576 0 -2
'; before=$(cat /run/fstab); out=$(vpn-addon install swap 2>&1); rc=$?; ok "a server with swap of its own: nothing is added" "$rc,$(grep -c 'has swap already (/swap.img)' <<< "$out"),$(ls /run/swapfile $A/swap.conf 2>/dev/null | wc -l),$([[ "$(cat /run/fstab)" == "$before" ]] && echo same)" "1,1,0,same"
swaps; touch /run/no-swapon; out=$(vpn-addon install swap 2>&1); rc=$?; ok "where a swap file can't be used: all of it goes again" "$rc,$(grep -c "can't use a swap file" <<< "$out"),$(ls /run/swapfile $A/swap.conf $A/swap 2>/dev/null | wc -l),$([[ "$(cat /run/fstab)" == "$before" ]] && echo same)" "1,1,0,same"
rm /run/no-swapon; out=$(VPNSYNC_SWAP_MB=99999999 vpn-addon install swap 2>&1); rc=$?; ok "too little disk: refused" "$rc,$(grep -c 'of free disk' <<< "$out"),$(ls /run/swapfile $A/swap.conf 2>/dev/null | wc -l)" "1,1,0"
# the real swapon, which a container isn't allowed to use
mv "$(command -v swapon)" /run/swapon.standin; out=$(vpn-addon install swap 2>&1); rc=$?; ok "the real swapon, refused here: all of it goes again" "$rc,$(grep -c "can't use a swap file" <<< "$out"),$(ls /run/swapfile $A/swap.conf $A/swap 2>/dev/null | wc -l),$(awk 'NR>1' /proc/swaps | grep -c /run/swapfile)" "1,1,0,0"
mv /run/swapon.standin "$(dirname "$(command -v swapoff)")/swapon"
printf 'MemTotal:  421000 kB\nSwapTotal:  0 kB\n' > /run/meminfo; ok "the server says how much memory and swap it has" "$(VPNSYNC_MEMINFO=/run/meminfo vpn-update status | grep '^MEMORY')" "MEMORY	431104000	0"
# install.sh's own look at the memory, as it is written
eval "say() { echo \"==> \$*\"; }; $(awk '/^small_server_swap\(\) \{/,/^\}/' /repo/server/install.sh)"
auto() { printf 'MemTotal: %s kB\nSwapTotal: %s kB\n' "$1" "$2" > /run/meminfo; out=$(VPNSYNC_MEMINFO=/run/meminfo small_server_swap 2>&1); rc=$?; }
gone() { vpn-addon uninstall swap >/dev/null 2>&1; rm -f /var/lib/vpn-sync/no-swap; }
rm -f /var/lib/vpn-sync/no-swap; auto 480000 0; ok "setup on a 512 MB server adds the swap file" "$rc,$(grep -c '^RESULT_SWAP=added$' <<< "$out"),$(ls $A/swap.conf),$(awk 'NR>1 {print $1}' /run/swaps)" "0,1,$A/swap.conf,/run/swapfile"
vpn-addon uninstall swap >/dev/null 2>&1; auto 480000 0; ok "one its owner removed isn't added again" "$rc,$out,$(ls $A/swap.conf 2>/dev/null)" "0,,"
vpn-addon install swap >/dev/null 2>&1; ok "added again by hand, that's forgotten" "$?,$(ls /var/lib/vpn-sync/no-swap 2>/dev/null)" "0,"
gone; auto 980000 0; ok "1 GB: added too" "$rc,$(grep -c '^RESULT_SWAP=added$' <<< "$out")" 0,1
gone; auto 2000000 0; ok "2 GB: not needed" "$rc,$out,$(ls $A/swap.conf 2>/dev/null)" "0,,"
auto 480000 524288; ok "swap there already: left alone" "$rc,$out,$(ls $A/swap.conf 2>/dev/null)" "0,,"
touch /run/no-swapon; auto 480000 0; ok "where it can't be, setup goes on and says why" "$rc,$(grep -c "^! no swap file: this server can't use a swap file.*Going on without it" <<< "$out"),$(ls $A/swap.conf /run/swapfile /var/lib/vpn-sync/no-swap 2>/dev/null | wc -l)" 0,1,0; rm /run/no-swapon
unset VPNSYNC_SWAPS VPNSYNC_FSTAB VPNSYNC_SWAPFILE VPNSYNC_SWAP_MB
echo '#!/bin/sh' | bin ip; bin wg <<'X'
#!/bin/bash
case "$1" in genkey) head -c9 /dev/urandom | base64 ;; pubkey) echo "pub$(cat)" ;; show) echo SRV ;; esac
X
a=$(vpn-probe-info); b=$(vpn-probe-info iphone); ok "one probe peer per app, made once" "$(vpn-probe-info mac | diff - <(echo "$a") && vpn-probe-info iphone | diff - <(echo "$b") && grep -c 'pub' /etc/wireguard/wg0.conf)" 2
ok "with its own key and address" "$([[ "$a" != "$b" ]] && grep -cE '10.7.0.25[34]/32' /etc/wireguard/wg0.conf)" 2
vpn-probe-info x 2>/dev/null; ok "no other app" $? 64

# ---- backup and restore
touch /run/listening; vpn-endpoint-sync --ip 203.0.113.9 >/dev/null; echo '#!/bin/sh' | bin wg
bin ss <<'X'
#!/bin/bash
[ -e /run/listening ] && echo "LISTEN 0 1 0.0.0.0:1194 0.0.0.0:*"
X
printf 'local 10.0.0.4\nport 1194\nproto udp\nserver 10.8.0.0 255.255.255.0\nuser nobody\ngroup nogroup\n' > $O/server.conf
rm -f $P/*-qr.png; vpn-add-client kept >/dev/null; vpn-usage limit kept --daily 1GB --action pause >/dev/null; vpn-usage expire kept 2099-01-01 >/dev/null
mkdir -p /etc/vpn-sync/addons/hysteria2; printf 'ID=hysteria2\nNAME="Hysteria2"\nKIND=vpn\nSOURCE=catalog\nUNITS=""\nPORTS="udp 8444"\nLINKS=0\n' > /etc/vpn-sync/addons/hysteria2.conf; echo '{}' > /etc/vpn-sync/addons/hysteria2/config.json; echo 20000-20199 > /etc/vpn-sync/addons/hysteria2/hop
vpn-backup create > /run/h.tgz; ok "Hysteria2's range is in a backup" "$?,$(tar xzOf /run/h.tgz addons/hysteria2/hop)" 0,20000-20199; rm -r /etc/vpn-sync/addons/hysteria2 /etc/vpn-sync/addons/hysteria2.conf
vpn-backup create > /run/b.tgz; ok "makes a backup" "$?,$(tar tzf /run/b.tgz | head -1)" 0,manifest
ok "what's not in it is listed" "$(tar xzOf /run/b.tgz manifest | grep left-out)" "left-out TUIC v5"
before=$(sha256sum < $P/kept.conf)
vpn-add-client extra >/dev/null; vpn-usage limit kept --clear >/dev/null; rm $P/kept.ovpn; printf 'kept\t5\t6\n' > /var/lib/vpn-sync/usage/day-2020-01-01.tsv
vpn-backup restore --ip 203.0.113.50 < /run/b.tgz > /run/r 2>&1; ok "restores it" "$?,$(grep -c '^RESTORED=' /run/r)" 0,1
ok "a device made since is gone" "$(cert extra),$(grep -c 'PEER extra' /etc/wireguard/wg0.conf),$(ls $P | grep -c '^extra')" ",0,0"
ok "the devices in it are back, with the new address" "$(cert kept),$(cat $P/kept.ovpn),$(sed s/203.0.113.50/203.0.113.9/ $P/kept.conf | sha256sum)" "V,remote 203.0.113.50 1194,$before"
ok "and their limits and dates" "$(vpn-usage report | grep -cE '^(LIMIT	kept	1073741824|EXPIRY	kept	2099)')" 2
ok "a day counted since stays" "$(cat /var/lib/vpn-sync/usage/day-2020-01-01.tsv)" "kept	5	6"
ok "only root reads what was there before" "$(stat -c %a /root/vpn-sync-backups/before-restore-*.tar.gz)" 600
state() { find $O /etc/wireguard $P /var/lib/vpn-sync/usage /usr/local/etc/xray -type f ! -name last.tsv ! -name lastrun ! -name 'day-*' ! -name .lock -exec sha256sum {} + 2>/dev/null | sort; }
vpn-add-client mine >/dev/null; a=$(state); rm /run/listening; vpn-backup restore --ip 203.0.113.51 < /run/b.tgz > /run/r 2>&1; rc=$?; touch /run/listening
ok "put back when a VPN doesn't start" "$rc,$(grep -c 'as it was before' /run/r),$([[ "$a" == "$(state)" ]] && echo same)" 1,1,same
ok "nothing left behind" "$(ls -A /root/vpn-sync-backups | grep -c '^\.')" 0
mkdir /run/m; tar xzf /run/b.tgz -C /run/m; sed -i 's/^local.*/local 10.9.9.9/; s/^group.*/group nobody/' /run/m/openvpn/server.conf
tar czf /run/m.tgz -C /run/m manifest $(ls /run/m | grep -v manifest); vpn-backup restore --ip 203.0.113.9 < /run/m.tgz >/dev/null 2>&1
ok "the machine's own lines stay" "$(grep -E '^(local|group)' $O/server.conf | paste -sd,)" "local 10.0.0.4,group nogroup"
a=$(state); sed -i 's/^wireguard 51820/wireguard 51821/' /run/m/manifest; tar czf /run/m.tgz -C /run/m manifest wireguard openvpn; vpn-backup restore < /run/m.tgz >/dev/null 2>&1; ok "other ports are refused" "$?,$([[ "$a" == "$(state)" ]] && echo same)" 1,same
head -c 1000 /run/b.tgz > /run/t.tgz; ok "a cut file is refused" "$(vpn-backup restore < /run/t.tgz 2>&1 | tail -1)" "vpn-backup: can't read that backup"
python3 - <<'X'
import io, tarfile
for i, (n, kind) in enumerate([("../../etc/evil", b"0"), ("openvpn/../../../etc/evil", b"0"), ("/etc/evil", b"0"), ("openvpn/ca.crt", b"2"), ("openvpn/ca.crt", b"1"), ("systemd/evil.service", b"0")]):
    with tarfile.open("/run/h%d.tgz" % i, "w:gz") as t:
        m = tarfile.TarInfo("manifest"); m.size = 9; t.addfile(m, io.BytesIO(b"format 1\n"))
        e = tarfile.TarInfo(n); e.type = kind; e.linkname = "/etc/shadow"; t.addfile(e)
X
for i in 0 1 2 3 4 5; do vpn-backup restore < /run/h$i.tgz >/dev/null 2>&1 && ok "hostile file $i" taken refused; done; ok "nothing escaped, all as it was" "$(ls /etc/evil 2>/dev/null)$([[ "$a" == "$(state)" ]] && echo same)" same
echo '203.0.113.60 vpn.example.test' >> /etc/hosts; sed -i 's/^remote .*/remote vpn.example.test 1194/' $P/kept.ovpn
echo 203.0.113.60 > /var/lib/vpn-sync/moved-from; vpn-endpoint-sync --ip 203.0.113.61 >/dev/null; vpn-endpoint-sync --ip 203.0.113.61 >/dev/null; ok "a name that still leads to the old server stays" "$(cat $P/kept.ovpn)" "remote vpn.example.test 1194"
touch -d '8 days ago' /var/lib/vpn-sync/moved-from; vpn-endpoint-sync --ip 203.0.113.61 >/dev/null; ok "for a week" "$(cat $P/kept.ovpn)" "remote 203.0.113.61 1194"

# ---- backups from before AmneziaWG, AdGuard Home and the alerts were in them: format 1, which still restores
rm -rf /run/m; mkdir /run/m; tar xzf /run/b.tgz -C /run/m; printf 'left-out alerts\nleft-out AmneziaWG\n' >> /run/m/manifest
tar czf /run/m.tgz -C /run/m manifest $(ls /run/m | grep -v manifest)
ok "a backup without them is format 1" "$(head -1 /run/m/manifest)" "format 1"
vpn-backup restore --ip 203.0.113.9 < /run/m.tgz > /run/r 2>&1; ok "an older one restores, and names what wasn't in it" "$?,$(grep -cE '^! not in the backup, set up again: (alerts|AmneziaWG|TUIC v5)$' /run/r)" 0,3
a=$(state); sed -i 's/^format 1/format 3/' /run/m/manifest; tar czf /run/m.tgz -C /run/m manifest $(ls /run/m | grep -v manifest)
ok "a newer format is refused before anything changes" "$(vpn-backup restore < /run/m.tgz 2>&1 | tail -1),$([[ "$a" == "$(state)" ]] && echo same)" "vpn-backup: this backup needs newer server tools,same"

# ---- AmneziaWG, AdGuard Home and the alerts (made up: what a backup takes of them, and where it puts it back)
W=$A/amneziawg G=/opt/AdGuardHome
bin ip <<'X'
#!/bin/sh
case "$*" in *awg0*) exit 1 ;; esac
X
# (AdGuard Home answers on the VPN address unless /run/no-dns; AmneziaWG's port is taken only by AmneziaWG)
bin ss <<'X'
#!/bin/bash
case "$*" in *51821*) [ -e /etc/vpn-sync/addons/amneziawg.conf ] || exit 0 ;; esac
[ -e /run/listening ] && echo "LISTEN 0 1 0.0.0.0:1194 0.0.0.0:*" && { [ -e /run/no-dns ] || echo "UNCONN 0 0 10.7.0.1:53 0.0.0.0:*"; }
X
mkdir -p $W $G $A/adguard; chmod 700 $W $A/adguard
printf 'ID=amneziawg\nNAME="AmneziaWG"\nKIND=vpn\nSOURCE=catalog\nUNITS="vpnsync-amneziawg.service"\nPORTS="udp 51821"\nLINKS=1\n' > $A/amneziawg.conf
awgconf() { echo "{\"port\": 51821, \"subnet\": \"10.66.1.0/24\", \"private\": \"$1\", \"public\": \"SP\", \"settings\": {\"Jc\": 4}, \"users\": [{\"name\": \"kept\", \"private\": \"K\", \"public\": \"KP\", \"psk\": \"S\", \"ip\": \"10.66.1.2\"}]}" > $W/config.json
	printf '# Address = 10.66.1.1/24\n[Interface]\nPrivateKey = %s\nListenPort = 51821\n' "$1" > $W/awg0.conf; chmod 600 $W/config.json $W/awg0.conf; }
awgconf SERVERKEY; echo kernel > $W/engine
printf 'ID=adguard\nNAME="AdGuard Home"\nKIND=service\nSOURCE=catalog\nUNITS="AdGuardHome.service vpnsync-adguard-dnat.service"\nPORTS=""\nLINKS=0\n' > $A/adguard.conf
agh() { printf 'http:\n  address: 10.7.0.1:80\nfilters: %s\n' "$1" > $G/AdGuardHome.yaml; ( umask 077; echo "admin $1" > $A/adguard/login ); echo 80 > $A/adguard/web-port; }
agh mine; printf 'ID=netdata\nNAME="Netdata"\nKIND=service\nSOURCE=catalog\nUNITS="netdata.service"\nPORTS=""\nLINKS=0\n' > $A/netdata.conf
echo '{"kind": "ntfy", "url": "https://ntfy.example/topic", "token": "tk_secret", "label": "tokyo", "lang": "en"}' | vpn-notify set >/dev/null
vpn-backup create > /run/n.tgz
ok "a backup with them is format 2, and says what they are" "$?,$(tar xzOf /run/n.tgz manifest | grep -E '^(format|addon (amneziawg|adguard|netdata)|alerts) ' | paste -sd,)" "0,format 2,addon adguard 0 10.7.0.1,addon amneziawg 51821 10.66.1.0/24,addon netdata 0,alerts ntfy"
ok "their settings, and nothing of this machine's" "$(tar tzf /run/n.tgz | grep -E '^(addons/(amneziawg|adguard)|alerts)/.' | sort | paste -sd,)" \
	"addons/adguard/AdGuardHome.yaml,addons/adguard/login,addons/adguard/web-port,addons/amneziawg/awg0.conf,addons/amneziawg/config.json,alerts/notify.json"
before=$(cat $W/config.json $W/awg0.conf $G/AdGuardHome.yaml $A/adguard/login | sha256sum)
awgconf OTHERKEY; agh theirs; vpn-notify off >/dev/null; : > /run/calls
vpn-backup restore --ip 203.0.113.9 --label osaka < /run/n.tgz > /run/r 2>&1
ok "they're restored" "$?,$(grep -cE '^(AmneziaWG: restored|AdGuard Home: restored|alerts go to ntfy)$' /run/r)" 0,3
ok "the same keys and settings" "$([[ "$(cat $W/config.json $W/awg0.conf $G/AdGuardHome.yaml $A/adguard/login | sha256sum)" == "$before" ]] && echo same),$(grep -c 'restart vpnsync-amneziawg' /run/calls)" same,1
ok "only root reads them" "$(stat -c %a $W/config.json $W/awg0.conf $A/adguard/login /etc/vpn-sync/notify.json | paste -sd,)" 600,600,600,600
ok "the alerts, under this server's name and with their token" "$(vpn-notify status | cut -f2-4),$(grep -c tk_secret /etc/vpn-sync/notify.json)" "on	ntfy	osaka,1"
ok "AmneziaWG's profile, with the new address" "$(grep -c 'Endpoint = 203.0.113.9:51821' $P/addons/amneziawg/kept.conf)" 1
agh here; a=$(cat $G/AdGuardHome.yaml $A/adguard/login | sha256sum); touch /run/no-dns; : > /run/calls
vpn-backup restore --ip 203.0.113.9 < /run/n.tgz > /run/r 2>&1; rc=$?; rm /run/no-dns
ok "AdGuard Home that doesn't answer with them keeps its own" "$rc,$(grep -c "AdGuard Home didn't answer with the backup's settings" /run/r),$([[ "$a" == "$(cat $G/AdGuardHome.yaml $A/adguard/login | sha256sum)" ]] && echo same)" 0,1,same
ok "and still answers" "$(grep -c 'start AdGuardHome' /run/calls)" 2
rm -rf /run/m; mkdir /run/m; tar xzf /run/n.tgz -C /run/m; sed -i 's/^addon adguard 0 .*/addon adguard 0 10.9.9.1/' /run/m/manifest; tar czf /run/m.tgz -C /run/m manifest $(ls /run/m | grep -v manifest)
vpn-backup restore --ip 203.0.113.9 < /run/m.tgz > /run/r 2>&1; ok "nor are settings for another VPN address used" "$?,$(grep -c "settings weren't restored: they're for the VPN address 10.9.9.1, and it's 10.7.0.1 here" /run/r),$([[ "$a" == "$(cat $G/AdGuardHome.yaml $A/adguard/login | sha256sum)" ]] && echo same)" 0,1,same
# AmneziaWG here in another subnet: refused before anything changes. A server that can't take it: all the rest
a=$(state); sed -i 's/10.66.1.1/10.66.5.1/' $W/awg0.conf
ok "AmneziaWG here in another subnet: refused" "$(vpn-backup restore < /run/n.tgz 2>&1 | tail -1),$([[ "$a" == "$(state)" ]] && echo same)" "vpn-backup: AmneziaWG's devices are in 10.66.5.0/24 here and in 10.66.1.0/24 in the backup; uninstall it here first,same"
rm -r $W $A/amneziawg.conf $P/addons/amneziawg; vpn-add-client since >/dev/null
vpn-backup restore --ip 203.0.113.9 < /run/n.tgz > /run/r 2>&1
ok "a server that can't take AmneziaWG: the rest is restored, and it says why" "$?,$(grep -c '^RESTORED=' /run/r),$(grep -c "^! AmneziaWG wasn't restored: it couldn't be installed here (AmneziaWG needs" /run/r),$(grep -c 'PEER since' /etc/wireguard/wg0.conf),$(ls -d $W $A/amneziawg.conf 2>/dev/null)" "0,1,1,0,"
rm -rf $G $A/adguard $A/adguard.conf; vpn-notify off >/dev/null; rm /etc/vpn-sync/notify.json
vpn-backup create > /run/n.tgz; ok "Netdata, installed again: format 2 as well" "$(tar xzOf /run/n.tgz manifest | grep -E '^(format|addon) ' | paste -sd,)" "format 2,addon netdata 0"
rm $A/netdata.conf

# ---- the servers watched, the heartbeat and dynamic DNS in a backup (vpn-ddns is a stand-in here: test_ddns.sh has the real one)
echo '{"kind": "ntfy", "url": "https://ntfy.example/topic", "token": "tk_secret", "label": "tokyo", "lang": "en"}' | vpn-notify set >/dev/null
vpn-notify watch home 127.0.0.1 9 >/dev/null; vpn-notify watch osaka 127.0.0.1 9 >/dev/null
echo '{"url": "https://127.0.0.1:9/beat-secret"}' | vpn-notify heartbeat set >/dev/null
( umask 077; printf 'provider=duckdns\nname=mytokyo.duckdns.org\ntoken=0123456789abcdef-TOKEN\nzone=\n' > /etc/vpn-sync/ddns.conf )
f=$(ls $P/*.conf | grep -v foreign | head -1); sed -i 's/^Endpoint = [^:]*:/Endpoint = mytokyo.duckdns.org:/' "$f"
vpn-backup create > /run/n.tgz
ok "a backup says what it watches, that there's a heartbeat, and the dynamic DNS name" "$?,$(tar xzOf /run/n.tgz manifest | grep -E '^(format|alerts|watch|heartbeat|ddns)( |$)' | paste -sd,)" "0,format 2,alerts ntfy,watch home,osaka,heartbeat,ddns duckdns mytokyo.duckdns.org"
ok "with their settings" "$(tar tzf /run/n.tgz | grep -E '^(alerts|ddns)/.' | sort | paste -sd,)" "alerts/heartbeat.json,alerts/notify.json,alerts/watch.tsv,ddns/conf"
# another server: none of it there, and the name leads to it at once
vpn-notify off >/dev/null; vpn-notify heartbeat off >/dev/null; rm -f /etc/vpn-sync/ddns.conf /var/lib/vpn-sync/ddns-names; : > /run/ddns-calls
mv /usr/local/sbin/vpn-ddns /run/vpn-ddns.real
cat > /usr/local/sbin/vpn-ddns <<'X'
#!/bin/bash
echo "$* <$(cat)>" >> /run/ddns-calls
[ ! -e /run/ddns-fails ] || { echo "waiting for the name"; echo "vpn-ddns: mytokyo.duckdns.org doesn't lead to 203.0.113.9 yet; nothing was changed: try again in a few minutes" >&2; exit 70; }
echo "dynamic DNS is on: profiles and links use mytokyo.duckdns.org"
X
chmod +x /usr/local/sbin/vpn-ddns
vpn-backup restore --ip 203.0.113.9 --label osaka < /run/n.tgz > /run/r 2>&1
ok "restored: the name is pointed at this server, with the token on stdin" "$?,$(cat /run/ddns-calls),$(grep -c '^dynamic DNS: mytokyo.duckdns.org leads here, and the profiles have it' /run/r)" "0,set duckdns mytokyo.duckdns.org <0123456789abcdef-TOKEN>,1"
ok "the token is in no output" "$(grep -c TOKEN /run/r)" 0
ok "it watches the others again, not itself" "$(vpn-notify status | awk -F'\t' '$1=="WATCH" {print $2}' | paste -sd,)" home
ok "and the heartbeat goes on, its address kept to itself" "$(vpn-notify status | awk -F'\t' '$1=="HEARTBEAT" {print $2}'),$(grep -c beat-secret /etc/vpn-sync/heartbeat.json),$(stat -c %a /etc/vpn-sync/heartbeat.json),$(grep -c beat-secret /run/r)" "127.0.0.1,1,600,0"
# the name can't be moved: the profiles get this server's IP, not a name that leads to the old one
touch /run/ddns-fails; : > /run/ddns-calls; vpn-notify off >/dev/null
vpn-backup restore --ip 203.0.113.9 --label osaka < /run/n.tgz > /run/r 2>&1; rc=$?; rm /run/ddns-fails
ok "a name that can't be moved: the rest is restored, and it says why" "$rc,$(grep -c '^RESTORED=' /run/r),$(grep -c "^! dynamic DNS wasn't set up again: mytokyo.duckdns.org doesn't lead to 203.0.113.9 yet; nothing was changed: try again in a few minutes. The profiles have this server's IP" /run/r)" 0,1,1
ok "the profiles have the IP then" "$(grep -c 'Endpoint = 203.0.113.9:' "$f"),$(grep -rl mytokyo $P | wc -l)" 1,0
mv /run/vpn-ddns.real /usr/local/sbin/vpn-ddns; vpn-notify off >/dev/null; vpn-notify heartbeat off >/dev/null; rm -f /etc/vpn-sync/notify.json /etc/vpn-sync/heartbeat.json /var/lib/vpn-sync/ddns-names

# ---- restore: what can go wrong on the way
# a cp that stops half way (a full disk) when its target matches
bin cp <<'X'
#!/bin/bash
for t in "$@"; do :; done
if [ -s /run/cp-fails ] && [[ "$t" == $(cat /run/cp-fails) ]]; then mkdir -p "$t" 2>/dev/null; echo half > "$t/half" 2>/dev/null; echo "cp: No space left on device" >&2; exit 1; fi
exec /bin/cp "$@"
X
echo key > $O/ca.key; mkdir -p $O/ccd; chmod 755 $O/ccd; echo x > $O/ccd/kept; printf '# caf\xe9\n' >> $O/server.conf
vpn-backup create > /run/c.tgz; vpn-add-client since >/dev/null
a=$(state); echo '*/.restore-*/1' > /run/cp-fails; vpn-backup restore --ip 203.0.113.9 < /run/c.tgz > /run/r 2>&1; ok "no room for the copies: nothing is touched" "$?,$([[ "$a" == "$(state)" ]] && echo same)" 1,same
echo '*/.restore-*/1' > /run/cp-fails; touch /run/never; echo '*.vpnsync-old' > /run/cp-fails; rm /run/listening; vpn-backup restore --ip 203.0.113.9 < /run/c.tgz > /run/r 2>&1; touch /run/listening; : > /run/cp-fails
ok "no room to put back: it says so and keeps the copies" "$(grep -c 'not everything is as it was' /run/r),$(grep -c 'as it was before' /run/r),$(cat /root/vpn-sync-backups/.restore-*/1/ca.key)" 1,0,key
k=$(ls -d /root/vpn-sync-backups/.restore-*); rm -rf $O; /bin/cp -a "$k/1" $O; for f in "$k"/*.path; do n=${f%.path}; [[ -e "$n.had" && "$(cat "$f")" != $O ]] && { rm -rf "$(cat "$f")"; /bin/cp -a "$n" "$(cat "$f")"; }; done; rm -r "$k"
ok "and they're whole" "$([[ "$a" == "$(state)" ]] && echo same)" same
mkdir $O.vpnsync-new; echo stale > $O.vpnsync-new/ca.key
vpn-backup restore --ip 203.0.113.9 < /run/c.tgz > /run/r 2>&1; ok "what an earlier one left isn't used" "$?,$(cat $O/ca.key),$(ls -d $O.vpnsync-new $O/openvpn 2>/dev/null)" "0,key,"
ok "a folder OpenVPN reads keeps its mode" "$(stat -c %a $O/ccd)" 755
ok "any bytes in server.conf" "$(grep -c $'caf\xe9' $O/server.conf)" 1
touch "$O/server.conf~" "$O/a b"; vpn-backup create 2>/run/e > /run/d.tgz; ok "a stray file is left out and named" "$?,$(grep -c 'because of its name' /run/e),$(tar tzf /run/d.tgz | grep -c '~')" 0,2,0; rm "$O/server.conf~" "$O/a b"
for f in /root/vpn-sync-backups/before-restore-*.tar.gz; do :; done; vpn-backup restore --ip 203.0.113.9 < "$f" >/dev/null 2>&1; ok "the copy it made can be restored" $? 0
vpn-backup create > /run/c.tgz; vpn-remove-client kept >/dev/null; echo 'remote 192.0.2.9 1194' > $P/kept.ovpn; vpn-backup restore --ip 203.0.113.9 < /run/c.tgz >/dev/null 2>&1
ok "another server's profile by the same name is kept" "$(cat /root/vpn-sync-backups/replaced-*/kept.ovpn | grep -c 192.0.2.9)" 1
# Reality is here and wasn't in the backup: who is paused there follows the restored pauses
vpn-add-client pad >/dev/null; vpn-usage pause kept >/dev/null; vpn-backup create > /run/c.tgz; vpn-usage resume kept >/dev/null
# limits of places at once
ok "without them a backup is still format 1" "$(tar xzOf /run/c.tgz manifest | head -1)" "format 1"
vpn-usage places pad 2 --action pause >/dev/null; vpn-backup create > /run/pl.tgz; ok "a limit of places at once: format 2" "$(tar xzOf /run/pl.tgz manifest | head -1),$(tar tzf /run/pl.tgz | grep -c 'usage/places.tsv$')" "format 2,1"
vpn-usage person pad Ann >/dev/null; vpn-usage person-places Ann 3 >/dev/null; vpn-usage places pad none >/dev/null; vpn-backup create > /run/pp.tgz; ok "a person's alone too" "$(tar xzOf /run/pp.tgz manifest | head -1),$(tar tzf /run/pp.tgz | grep -c 'usage/places')" "format 2,0"
vpn-usage places pad 2 --action pause >/dev/null; vpn-backup create > /run/pl.tgz; vpn-usage places pad none >/dev/null; vpn-usage person-places Ann none >/dev/null
printf 'pad\t99999999999\t3\t2\t1\tx\n' > /var/lib/vpn-sync/usage/places-held.tsv; vpn-backup create > /run/ph.tgz; rm -f /var/lib/vpn-sync/usage/places-held.tsv; ok "who is paused for it now isn't in a backup" "$(tar tzf /run/ph.tgz | grep -c places)" 0
vpn-backup restore --ip 203.0.113.9 < /run/pl.tgz >/dev/null 2>&1; ok "both are back after a restore" "$?,$(vpn-usage report | grep -E '^P?PLACES' | tr '\t\n' ' +')" "0,PLACES pad 2 pause+PPLACES Ann 3 alert+"
vpn-usage places pad none >/dev/null; vpn-usage person-places Ann none >/dev/null; vpn-usage person pad none >/dev/null
vpn-backup create > /run/pn.tgz; ok "and without one again, format 1" "$(tar xzOf /run/pn.tgz manifest | head -1)" "format 1"; vpn-usage resume kept >/dev/null
vpn-usage guest pad >/dev/null; vpn-usage guest-cleanup 7 >/dev/null; vpn-backup create > /run/g.tgz; vpn-usage guest pad --clear >/dev/null; vpn-usage guest-cleanup off >/dev/null
ok "guest passes are in a backup: format 2" "$(tar xzOf /run/g.tgz manifest | head -1)" "format 2"
vpn-backup restore --ip 203.0.113.9 < /run/g.tgz >/dev/null 2>&1; ok "and back after a restore, with their cleanup" "$?,$(cut -f1 /var/lib/vpn-sync/usage/guests.tsv),$(vpn-usage guest-cleanup status)" "0,pad,on 7"
# a backup by older tools doesn't say who is a guest: the server's own marks stay
mkdir /run/old; tar xzf /run/g.tgz -C /run/old; rm -f /run/old/usage/guests.tsv /run/old/usage/guest-cleanup; sed -i '/^guests /d; s/^format 2/format 1/' /run/old/manifest
printf 'gone\t1\n' >> /var/lib/vpn-sync/usage/guests.tsv; tar czf /run/o.tgz -C /run/old manifest $(ls /run/old | grep -v '^manifest$')
vpn-backup restore --ip 203.0.113.9 < /run/o.tgz >/dev/null 2>&1; ok "a backup that doesn't know guests leaves them, of the devices in it" "$?,$(cut -f1 /var/lib/vpn-sync/usage/guests.tsv | paste -sd+ -),$(vpn-usage guest-cleanup status)" "0,pad,on 7"
vpn-usage guest pad --clear >/dev/null; vpn-usage guest-cleanup off >/dev/null
vpn-backup create > /run/n.tgz; vpn-usage guest pad >/dev/null; vpn-usage guest-cleanup 7 >/dev/null; vpn-backup restore --ip 203.0.113.9 < /run/n.tgz >/dev/null 2>&1
ok "one that knows there are none takes them off" "$?,$(cut -f1 /var/lib/vpn-sync/usage/guests.tsv 2>/dev/null),$(vpn-usage guest-cleanup status)" "0,,off"
/bin/cp /run/x $X; printf 'port 1194\nsni a.example\npublic k\nshortid s\n' > /usr/local/etc/xray/vpn-sync-keys; vpn-reality add kept pad; vpn-usage pause pad >/dev/null
vpn-backup restore --ip 203.0.113.9 < /run/c.tgz >/dev/null 2>&1; ok "paused on Reality, as restored" "$?,$(grep -c '"kept"' $X),$(grep -c '"pad"' $X),$(grep -c kept /usr/local/etc/xray/vpn-sync-held)" 0,0,1,2
# one that this installed goes again when the rest fails
mkdir /run/sbin; for t in /usr/local/sbin/*; do ln -s "$t" /run/sbin/; done; rm /run/sbin/vpn-reality; vpn-reality uninstall >/dev/null
ok "taking Reality out leaves a mark for the report" "$(( $(grep -c '	reality$' /var/lib/vpn-sync/report/changed.tsv) >= 1 )),$(stat -c %a /var/lib/vpn-sync/report/changed.tsv)" "1,600"
cat > /run/sbin/vpn-reality <<'X'
#!/bin/bash
echo "$1" >> /run/reality-calls
X
chmod +x /run/sbin/vpn-reality; rm -rf /run/m; mkdir /run/m; tar xzf /run/c.tgz -C /run/m; echo 'reality 8443 a.example' >> /run/m/manifest; mkdir /run/m/reality; echo x > /run/m/reality/keys; tar czf /run/m.tgz -C /run/m manifest $(ls /run/m | grep -v manifest)
rm /run/listening; VPNSYNC_SBIN=/run/sbin vpn-backup restore --ip 203.0.113.9 < /run/m.tgz > /run/r 2>&1; touch /run/listening; ok "what it installed goes again" "$(paste -sd, /run/reality-calls)" install,uninstall

# ---- vpn-reality sites: a stand-in openssl answers differently for each name
mkdir -p /run/fakebin
cat > /run/fakebin/openssl <<'X'
#!/bin/bash
# $2 is the host (-connect HOST:443); what it says is what OpenSSL 3.0 prints
[[ "$1" == s_client && "$2" == -help ]] && { echo " -verify_hostname val"; exit 0; }
h=${3%:443}
case "$h" in
	c*.example.com)
		mkdir -p /run/act; touch /run/act/$$; ls /run/act | wc -l | awk '{ getline m < "/run/peak"; if ($1 > m) print $1 > "/run/peak" }' 2>/dev/null
		/bin/sleep 1; rm -f /run/act/$$ ;;
esac
case "$h" in
	slow.example.com) exec /bin/sleep 30 ;;
	down.example.com) echo "connect:errno=111"; exit 1 ;;
esac
echo "CONNECTED(00000003)"
[[ $h == b.example.com ]] && printf 'session ticket \000\000 bytes\n'     # (some sites' answers hold null bytes)
case "$h" in
	old.example.com) echo "New, TLSv1.2"; echo "no" ; exit 0 ;;
esac
echo "Server Temp Key: $([[ $h == p256.example.com ]] && echo "ECDH, prime256v1, 256 bits" || echo "X25519, 253 bits")"
[[ $h == mlkem.example.com ]] && echo "Negotiated TLS1.3 group: X25519MLKEM768"
echo "New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384"
[[ $h == nofast.example.com ]] || echo "ALPN protocol: h2"
echo "Verify return code: $([[ $h == badcert.example.com ]] && echo "62 (Hostname mismatch)" || echo "0 (ok)")"
X
chmod +x /run/fakebin/openssl
printf 'port 8443\nsni now.example.com\npublic k\nshortid s\n' > /usr/local/etc/xray/vpn-sync-keys; echo '"reality"' > /usr/local/etc/xray/config.json
t0=$SECONDS; out=$(PATH=/run/fakebin:$PATH vpn-reality sites b.example.com slow.example.com old.example.com nofast.example.com badcert.example.com p256.example.com mlkem.example.com down.example.com a.example.com now.example.com 2>&1); rc=$?
ok "sites: all at once, the slow one cut off, nothing changed" "$rc,$(( SECONDS - t0 < 15 )),$(cat /usr/local/etc/xray/vpn-sync-keys | grep -c 'sni now.example.com')" "0,1,1"
ok "sites: the current one is named first" "$(head -n 1 <<< "$out")" "CURRENT	now.example.com"
ok "sites: the good ones" "$(awk -F'\t' '$3 == "ok" {print $2}' <<< "$out" | sort | paste -sd, -)" "a.example.com,b.example.com,mlkem.example.com,now.example.com"
ok "sites: the others by name, with why" "$(awk -F'\t' '$3 == "no" {print $2 ":" $5}' <<< "$out" | paste -sd, -)" "badcert.example.com:cert,down.example.com:noanswer,nofast.example.com:h2,old.example.com:tls13,p256.example.com:x25519,slow.example.com:noanswer"
ok "sites: a null byte in an answer goes by without a warning" "$(grep -c 'null byte' <<< "$out")" 0
ok "sites: no time for one that didn't answer" "$(grep -P '^SITE\t(down|slow)\.' <<< "$out" | cut -f4 | paste -sd,)" "-,-"
ok "sites: the good ones are above the others" "$(grep '^SITE' <<< "$out" | cut -f3 | uniq | paste -sd,)" "ok,no"
echo 0 > /run/peak; t0=$SECONDS; PATH=/run/fakebin:$PATH vpn-reality sites c1.example.com c2.example.com c3.example.com c4.example.com c5.example.com c6.example.com c7.example.com c8.example.com c9.example.com c10.example.com c11.example.com c12.example.com c13.example.com c14.example.com c15.example.com c16.example.com >/dev/null 2>&1
ok "sites: no more than 8 at once, and still quick" "$(( $(cat /run/peak) <= 8 )),$(( $(cat /run/peak) >= 6 )),$(( SECONDS - t0 < 10 ))" "1,1,1"
out=$(PATH=/run/fakebin:$PATH vpn-reality sites www.apple.com gateway.icloud.com a.example.com 2>&1)
ok "sites: Apple's are never good ones" "$(awk -F'\t' '$1 == "SITE" {print $2 ":" $3 ":" $5}' <<< "$out" | sort -t: -k2,2r -k1,1 | paste -sd, -)" "a.example.com:ok:-,now.example.com:ok:-,gateway.icloud.com:no:apple,www.apple.com:no:apple"
ok "sites: nor among the ones it tries by itself" "$(PATH=/run/fakebin:$PATH vpn-reality sites 2>&1 | grep -ciE 'apple|icloud')" 0
many=$(for i in $(seq 31); do printf 'h%s.example.com ' $i; done); out=$(vpn-reality sites $many 2>&1); ok "sites: more than 30 are refused" "$?,$(grep -c 'at most 30' <<< "$out")" "1,1"
out=$(vpn-reality sites 'not a host' 2>&1); ok "sites: a bad name is refused" "$?" 1
rm -f /usr/local/etc/xray/vpn-sync-keys /usr/local/etc/xray/config.json; rm -rf /run/fakebin

# ---- moving a port: put back whatever stops it
bin sed <<'X'
#!/bin/bash
[ -e /run/sed-fails ] && [[ "$*" == *kept.ovpn* ]] && exit 4
exec /bin/sed "$@"
X
a=$(state); touch /run/sed-fails; vpn-set-port openvpn 2222 >/dev/null 2>&1; ok "a failure half way" "$?,$([[ "$a" == "$(state)" ]] && echo same)" 4,same; rm /run/sed-fails
rm /run/listening; vpn-set-port openvpn 2222 2>&1 | head -1 >/dev/null; touch /run/listening; ok "with the caller gone" "$([[ "$a" == "$(state)" ]] && echo same)" same
vpn-set-port openvpn 2222 >/dev/null 2>&1; ok "and it works" "$?,$(grep -c '^port 2222' $O/server.conf)" 0,1
# WireGuard's: the QR code that's exported is the one made again, and the stray one older versions left goes
mine=$(sed -n 's/^# BEGIN_PEER //p' /etc/wireguard/wg0.conf | while read -r n; do [[ ! -f $P/$n.conf ]] || echo "$n"; done)
for n in $mine; do rm -f "$P/$n-wireguard-qr.png"; touch "$P/$n-qr.png"; done
cp /usr/local/bin/ss /run/ss.was; bin ss < <(echo '#!/bin/sh'; echo 'case "$*" in *51999*) grep -q "ListenPort = 51999" /etc/wireguard/wg0.conf && echo "UNCONN 0 0 0.0.0.0:51999 0.0.0.0:*" ;; esac; exit 0')
vpn-set-port wireguard 51999 >/dev/null 2>&1; ok "WireGuard's QR codes follow its port" "$?,$(for n in $mine; do [[ -f $P/$n-wireguard-qr.png && ! -e $P/$n-qr.png ]] && echo ok; done | sort | uniq -c | xargs)" "0,$(wc -w <<< "$mine") ok"; cp /run/ss.was /usr/local/bin/ss
# OpenVPN's second port taken out of a profile while the disk is full: the profile stays whole
( set +e; MARK="# vpn-sync: second port"; eval "$(grep '^MARK=' /usr/local/sbin/vpn-openvpn-fallback)"; eval "$(sed -n '/^put_back()/p; /^del_remote()/,/^}/p' /usr/local/sbin/vpn-openvpn-fallback)"
printf 'remote 203.0.113.9 1194\n%s\nremote 203.0.113.9 443 tcp\nserver-poll-timeout 10\nkey\n' "$MARK" > /run/x.ovpn; chmod 640 /run/x.ovpn; cp /run/x.ovpn /run/x.was
(trap '' XFSZ; ulimit -f 0; del_remote /run/x.ovpn) 2>/dev/null; echo "$?,$(cmp -s /run/x.ovpn /run/x.was && echo same)"; rm -f /run/x.ovpn.vpnsync-new; del_remote /run/x.ovpn; echo "$?,$(paste -sd' ' /run/x.ovpn),$(stat -c %a /run/x.ovpn)" ) > /run/x.out
ok "a full disk leaves a profile whole" "$(paste -sd';' /run/x.out)" "2,same;0,remote 203.0.113.9 1194 key,640"
# the disguise renewed while the disk is full: its keys stay (nothing is put back from half a copy)
( set +eu; mkdir -p /run/awg /run/awgtmp; cd /run; D=/run/awg ADDON_DIR=/run/awg ID=amneziawg; { echo '{"private": "THE KEY", "settings": {"S3": 24}}'; head -c 60000 /dev/zero | tr '\0' ' '; } > $D/config2.json; echo keys > $D/awg1.conf; cp $D/config2.json /run/c.was
side() { CONF=$D/config2.json WG=$D/awg1.conf HELD=$D/held; }; strong_on() { true; }; awg_state() { return 1; }; awg_start() { true; }; write_profiles() { true; }
eval "$(sed -n '/^strong_old()/p; /^strong_renew()/,/^)/p' $L/addons/amneziawg.sh)"
export TMPDIR=/run/awgtmp; (trap '' XFSZ; ulimit -f 8; strong_renew) >/dev/null 2>&1; echo "$?,$([[ "$(cat $D/config2.json)" == "$(cat /run/c.was)" ]] && echo same),$(ls /run/awgtmp | wc -l)" ) > /run/x.out
ok "a full disk leaves the disguise's keys" "$(cat /run/x.out)" "1,same,0"
# a stopped Xray or add-on stays stopped when a device changes; one that failed is started again
( set +eu; eval "$(sed -n '/^again()/p' /usr/local/sbin/vpn-reality; sed -n '/^sb_again()/,/^}/p' $L/singbox.sh)"; restart() { echo -n started; }; sb_restart() { echo -n started; }; sb_dir() { echo /run; }; SB_BIN=true
for s in inactive active failed; do eval "systemctl() { echo $s; }"; echo "$s:$(again):$(sb_again tuic udp 1)"; done ) > /run/x.out
ok "a stopped VPN stays stopped" "$(paste -sd' ' /run/x.out)" "inactive:: active:started:started failed:started:started"
# a second name that differs only in its capitals would overwrite the first one's files on a Mac
out=$(vpn-add-client Tablet 2>&1); ok "names that differ only in capitals" "$?,$(ls $P | grep -c Tablet)" 65,0
# ---- a sing-box from before its mark was kept
adopt() { ( set +u; . $L/common.sh; . $L/singbox.sh; sb_adopt; [[ -f "$SB_OURS" ]] && echo ours || echo theirs ); }
D=/etc/vpn-sync/addons; mkdir -p $D; rm -f $D/.sing-box; echo x > /usr/local/bin/sing-box; chmod +x /usr/local/bin/sing-box; echo 'ExecStart=/usr/local/bin/sing-box run -c x' > /etc/systemd/system/vpnsync-hysteria2.service
conf() { printf 'ID=hysteria2\nNAME="Hysteria2"\nKIND=vpn\nSOURCE=catalog\nUNITS="vpnsync-hysteria2.service"\nPORTS="udp 8444"\nLINKS=0\nINSTALLED=%s\n' "$(date -u -d "$1" +%Y-%m-%dT%H:%M:%SZ)" > $D/hysteria2.conf; }
conf '+1 day'; ok "one that was there long before isn't taken" "$(adopt)" theirs
conf '-1 day'; ok "nor one that's newer" "$(adopt)" theirs
conf '+1 minute'; rm /etc/systemd/system/vpnsync-hysteria2.service; ok "nor one we don't run" "$(adopt)" theirs
echo 'ExecStart=/usr/local/bin/sing-box run -c x' > /etc/systemd/system/vpnsync-hysteria2.service; ok "ours is" "$(adopt)" ours

# ---- counting each device's data on the sing-box add-ons (sing-box's API, and the counter's unit)
rm -rf ${D:?}/* $D/.count /etc/systemd/system/vpnsync-*.service; : > /run/calls
bin systemctl <<'X'
#!/bin/bash
echo "$*" >> /run/calls
case "$*" in
	"is-active -q vpnsync-count.service") [ -e /run/counter-runs ] ;;
	"is-active vpnsync-count.service") [ -e /run/counter-runs ] && echo active || { echo failed; exit 3; } ;;
	"show -p MemoryCurrent --value vpnsync-count.service") echo 19000000 ;;
	*firewalld*|is-active*|is-failed*) exit 3 ;;
esac
X
bin sing-box <<'X'
#!/bin/bash
[ "$1" = check ] && [ -e /run/old-sb ] && grep -q vpnsync-api "$3" && { echo "unknown service type: api" >&2; exit 1; }
exit 0
X
bin ss <<'X'
#!/bin/bash
[ -e /run/busy ] && echo "LISTEN 0 4096 127.0.0.1:29810 0.0.0.0:*"
[ -e /run/listening ] && echo "LISTEN 0 1 0.0.0.0:1194 0.0.0.0:*"
exit 0
X
for a in "hysteria2 Hysteria2 udp 8444" "shadowsocks Shadowsocks tcp 8388"; do
	set -- $a; mkdir -p $D/$1; printf 'ID=%s\nNAME="%s"\nKIND=vpn\nSOURCE=catalog\nUNITS="vpnsync-%s.service"\nPORTS="%s %s"\nLINKS=1\n' $1 $2 $1 $3 $4 > $D/$1.conf
	python3 -c 'import json, sys; json.dump({"inbounds": [{"type": sys.argv[1], "listen_port": int(sys.argv[2]), "users": [{"name": "phone"}]}], "outbounds": [{"type": "direct"}],
	"route": {"rules": [{"ip_cidr": ["10.0.0.0/8"], "action": "reject"}]}}, open(sys.argv[3], "w"), indent=2)' $1 $4 $D/$1/config.json          # (as the tools write it)
	chgrp nogroup $D/$1/config.json; chmod 640 $D/$1/config.json
done
sums() { sha256sum $D/*/config.json | cut -c1-64 | paste -sd,; }
api() { python3 -c 'import json, sys
c = json.load(open(sys.argv[1])); s = [x for x in c.get("services", []) if x.get("tag") == "vpnsync-api"]
print("%s:%s %s" % (s[0]["listen"], s[0]["listen_port"], c["route"]["rules"][0]) if s else "none")' "$D/$1/config.json"; }
was=$(sums)
ok "off: nothing of it" "$(vpn-addon count status | paste -sd' ')" "COUNT	off COUNTER	none	0 COUNTED	hysteria2	no	0	0	0 COUNTED	shadowsocks	no	0	0	0"
ok "and each add-on says so" "$(vpn-addon info hysteria2 | grep COUNT)" "COUNT=off"
touch /run/old-sb; vpn-addon count on >/dev/null 2>/run/e; ok "a sing-box without the API: refused, nothing changed" "$?,$(sums),$(ls $D/.count /etc/systemd/system/vpnsync-count.service 2>/dev/null)" "1,$was,"
ok "and it says why" "$(grep -c 'older than 1.14' /run/e),$(grep -c 'newer sing-box' /run/e)" 1,1; rm /run/old-sb
vpn-addon count on >/dev/null 2>&1; ok "a counter that doesn't start: all as it was" "$?,$(sums),$(ls $D/.count /etc/systemd/system/vpnsync-count.service 2>/dev/null)" "1,$was,"
touch /run/counter-runs /run/busy; : > /run/calls; vpn-addon count on > /run/o 2>&1
ok "on" "$?,$(tail -1 /run/o)" "0,each device's data on the sing-box add-ons is counted"
ok "each sing-box with the API on the loopback, on a port that's free, refused to devices" "$(api hysteria2);$(api shadowsocks)" \
	"127.0.0.1:29811 {'port_range': ['29810:29899'], 'action': 'reject'};127.0.0.1:29812 {'port_range': ['29810:29899'], 'action': 'reject'}"
ok "their own rules stay, and who reads them" "$(grep -c 10.0.0.0/8 $D/*/config.json | cut -d: -f2 | paste -sd,),$(stat -c '%a %G' $D/*/config.json | sort -u)" "1,1,640 nogroup"
ok "a secret of its own each" "$(grep -ho '"secret": "[^"]*"' $D/*/config.json | sort -u | wc -l)" 2
ok "the counter as a unit that holds back" "$(grep -cE '^(ExecStart=.* -I /usr/local/lib/vpn-sync/sbcount.py|MemoryMax=64M|Restart=on-failure|NoNewPrivileges=true|ProtectSystem=strict|ReadWritePaths=/var/lib/vpn-sync/usage)$' /etc/systemd/system/vpnsync-count.service)" 6
ok "started and kept on" "$(grep -cE '^(enable -q|restart) vpnsync-count.service$' /run/calls)" 2
secret=$(grep -ho '"secret": "[^"]*"' $D/hysteria2/config.json | cut -d'"' -f4)
vpn-addon count status > /run/o; vpn-addon info hysteria2 >> /run/o
ok "status, and never the secret" "$(head -2 /run/o | paste -sd' '),$(grep -c "COUNTED	hysteria2	yes" /run/o),$(grep -cF -e "$secret" /run/o),$(grep COUNT= /run/o)" "COUNT	on COUNTER	active	19000000,1,0,COUNT=on"
ok "vpn-usage counts them" "$(vpn-usage report | grep -cE 'UNCOUNTED	(hysteria2|shadowsocks)')" 0
on=$(sums); vpn-addon count on >/dev/null 2>&1; ok "on again changes nothing" "$?,$(sums)" "0,$on"
vpn-addon count again >/dev/null 2>&1; ok "nor does again" "$?,$(sums),$(grep -c '^restart vpnsync-count' /run/calls)" "0,$on,3"
vpn-backup create > /run/k.tgz 2>/dev/null; ok "a backup says it's on" "$(tar xzOf /run/k.tgz manifest | grep -c '^count on$')" 1
ok "without the API in it" "$(tar xzOf /run/k.tgz addons/hysteria2/config.json | grep -c -e vpnsync-api -e 2981),$(tar xzOf /run/k.tgz addons/hysteria2/config.json | grep -c 10.0.0.0/8)" 0,1
cp $D/hysteria2/config.json /run/hy.json; echo '{ not json' > $D/hysteria2/config.json
vpn-backup create > /run/k2.tgz 2>/run/e; rc=$?
ok "a settings file that can't be read fails the backup, naming the add-on" "$rc,$(grep -c "^vpn-backup: Hysteria2's settings .* can't be read, so the backup would lack them" /run/e)" "1,1"
cp /run/hy.json $D/hysteria2/config.json
: > /run/calls; vpn-addon count off >/dev/null; ok "off: all of it goes" "$?,$(ls $D/.count /etc/systemd/system/vpnsync-count.service 2>/dev/null),$(api hysteria2),$(api shadowsocks),$(grep -c 'disable --now vpnsync-count' /run/calls)" "0,,none,none,1"
ok "and the add-ons are as they were" "$(sums)" "$was"
ok "and say they're not counted" "$(vpn-usage report | grep -cE 'UNCOUNTED	(hysteria2|shadowsocks)')" 2
vpn-addon count on >/dev/null 2>&1; CU=/etc/systemd/system/vpnsync-count.service
ok "the counter's unit: only the loopback, nothing it doesn't need" "$(grep -E '^(IPAddress|Restrict|Protect|Lock|SystemCall)' $CU | grep -E 'IPAddressDeny=any|IPAddressAllow=localhost|RestrictAddressFamilies=AF_INET AF_UNIX$|RestrictNamespaces=true|ProtectKernelModules=true|ProtectKernelLogs=true|LockPersonality=true|SystemCallArchitectures=native' | wc -l)" 8
grep -v -e IPAddress -e RestrictNamespaces -e LockPersonality -e SystemCallArch -e ProtectKernelModules -e ProtectKernelLogs $CU | sed 's/AF_INET AF_UNIX/AF_INET AF_INET6 AF_UNIX/' > /run/old.unit; cp /run/old.unit $CU
: > /run/calls; vpn-addon count again >/dev/null 2>&1
ok "a unit of an earlier text is written anew by again, and the counter starts once" "$?,$(grep -c '^IPAddressDeny=any' $CU),$(grep -c AF_INET6 $CU),$(grep -c '^restart vpnsync-count' /run/calls)" "0,1,0,1"
rm $D/shadowsocks.conf; : > /run/calls; vpn-addon count again >/dev/null 2>&1
ok "an add-on gone: the counter looks again" "$?,$(grep -c '^restart vpnsync-count' /run/calls)" 0,1
rm $D/hysteria2.conf; vpn-addon count again >/dev/null 2>&1; ok "the last one gone: no counter, counting stays on" "$?,$(grep -c 'disable --now vpnsync-count' /run/calls),$(ls $D/.count)" "0,1,$D/.count"
vpn-addon count off >/dev/null; vpn-addon count again >/dev/null 2>&1; ok "off, again leaves it off" "$?,$(ls $D/.count /etc/systemd/system/vpnsync-count.service 2>/dev/null)" "0,"
vpn-addon count maybe >/dev/null 2>&1; ok "no other word" $? 1
vpn-backup create > /run/b2.tgz 2>/dev/null          # (one of the server as it is now: its ports have moved since the first)
rm -rf /run/m; mkdir /run/m; tar xzf /run/b2.tgz -C /run/m; echo 'count on' >> /run/m/manifest; tar czf /run/m.tgz -C /run/m manifest $(ls /run/m | grep -v manifest)
touch /run/listening; vpn-backup restore --ip 203.0.113.9 < /run/m.tgz > /run/r 2>&1; ok "a restore turns counting on, as it was" "$?,$(ls $D/.count)" "0,$D/.count"; [[ -f $D/.count ]] || cat /run/r
rm -f /run/counter-runs /run/busy
# ---- the security audit: only the files with secrets are tightened, never a folder sing-box (as nobody) goes through
chmod 755 /etc/vpn-sync /var/lib/vpn-sync $D; mkdir -p $D/tuic; echo '{}' > $D/tuic/config.json; echo k > $D/tuic/key.pem
chgrp -R nogroup $D/tuic; chmod 750 $D/tuic; chmod 640 $D/tuic/*
vpn-audit --harden >/dev/null
ok "--harden leaves the folders as they are" "$(stat -c %a /etc/vpn-sync /var/lib/vpn-sync $D $D/tuic | paste -sd,)" "755,755,755,750"
ok "and what sing-box reads by its group" "$(stat -c '%a %G' $D/tuic/config.json $D/tuic/key.pem | paste -sd,)" "640 nogroup,640 nogroup"
ok "the layout the tools make passes" "$(vpn-audit | awk -F'\t' '$3=="file_perms" {print $2}')" ok
chmod 644 /etc/wireguard/wg0.conf; chmod 644 $D/tuic/config.json
ok "a secret others can read fails" "$(vpn-audit | awk -F'\t' '$3=="file_perms" {print $2 ": " $4}')" "fail: Others can read secrets: /etc/wireguard/wg0.conf (644) $D/tuic/config.json (644)"
vpn-audit --harden >/dev/null; ok "--harden takes their access away, and keeps the group's" "$(stat -c %a /etc/wireguard/wg0.conf $D/tuic/config.json | paste -sd,)" "600,640"
chmod 777 /etc/vpn-sync; ok "a folder anyone can write in fails, and stays" "$(vpn-audit --harden | awk -F'\t' '$3=="file_perms" {print $2}'),$(stat -c %a /etc/vpn-sync)" "fail,777"
chmod 755 /etc/vpn-sync
# sshd: the first value it reads counts, and sshd_config.d's files are where sshd_config includes them
bin sshd <<'X'
#!/bin/bash
case "$1" in
	-t) ! grep -qs NoSuchWord /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf ;;
	-T) awk '/^Include/ { system("cat /etc/ssh/sshd_config.d/*.conf 2>/dev/null"); next } { print }' /etc/ssh/sshd_config |
		awk 'tolower($1)=="passwordauthentication" && v=="" { v=tolower($2) } END { print "passwordauthentication " (v=="" ? "yes" : v) }' ;;
esac
X
mkdir -p /etc/ssh/sshd_config.d /root/.ssh; echo 'Include /etc/ssh/sshd_config.d/*.conf' > /etc/ssh/sshd_config
echo 'PasswordAuthentication yes' > /etc/ssh/sshd_config.d/50-cloud-init.conf; echo 'PasswordAuthentication no' > /etc/ssh/sshd_config.d/99-vpnsync-hardening.conf
ok "password login on (cloud-init's file comes before the one of an earlier audit)" "$(vpn-audit | awk -F'\t' '$3=="ssh_password" {print $2}')" warn
cp /usr/local/bin/sshd /run/sshd.was; printf '#!/bin/sh\necho "PasswordAuthentication yes"; echo "PermitRootLogin yes"\n' | bin sshd
audit() { vpn-audit | awk -F'\t' '$3=="ssh_password" || $3=="ssh_root" {print $2}' | paste -sd,; }
ok "an sshd that writes its settings with capitals" "$(audit)" "warn,warn"
printf '#!/bin/sh\necho "passwordauthentication no"; echo "permitrootlogin yes"\n' | bin sshd; ok "root with a key only, as passwords are off" "$(audit)" "ok,ok"
printf '#!/bin/sh\necho "passwordauthentication no"; echo "permitrootlogin yes"; echo "kbdinteractiveauthentication yes"\n' | bin sshd; ok "but keyboard-interactive asks for a password too" "$(audit)" "ok,warn"
bin sshd < /run/sshd.was
rm -f /root/.ssh/authorized_keys; vpn-audit --harden >/dev/null; ok "no key: left alone" "$(ls /etc/ssh/sshd_config.d | paste -sd,)" "50-cloud-init.conf,99-vpnsync-hardening.conf"
echo 'ssh-ed25519 AAAAC3 me' > /root/.ssh/authorized_keys
: > /run/calls; vpn-audit --harden > /run/audit
ok "key-only, in a file read before cloud-init's" "$(ls /etc/ssh/sshd_config.d | paste -sd,),$(awk -F'\t' '$3=="ssh_password" || $3=="ssh_harden" {print $3 " " $2}' /run/audit | paste -sd,),$(grep -c '^reload ssh' /run/calls)" "00-vpnsync-hardening.conf,50-cloud-init.conf,ssh_password ok,1"
printf 'PasswordAuthentication yes\nInclude /etc/ssh/sshd_config.d/*.conf\n' > /etc/ssh/sshd_config
ok "one read before it: said so" "$(vpn-audit --harden | awk -F'\t' '$3=="ssh_password" || $3=="ssh_harden" {print $3 " " $2}' | paste -sd,)" "ssh_harden warn,ssh_password warn"
echo 'Include /etc/ssh/sshd_config.d/*.conf' > /etc/ssh/sshd_config; rm /etc/ssh/sshd_config.d/00-*; echo 'NoSuchWord yes' > /etc/ssh/sshd_config.d/10-x.conf
ok "settings sshd won't take: none of ours" "$(vpn-audit --harden | awk -F'\t' '$3=="ssh_harden" {print $2}'),$(ls /etc/ssh/sshd_config.d | grep -c vpnsync)" "warn,0"
rm -f /etc/ssh/sshd_config.d/10-x.conf /usr/local/bin/sshd
# Reality's port and site, and the kernel's MPTCP
cp -a /usr/local/etc/xray /run/xray.was; X=/usr/local/etc/xray; echo '"reality"' > $X/config.json; export VPNSYNC_MPTCP_SYSCTL=/run/mptcp; echo 1 > /run/mptcp; mv /usr/local/bin/ss /run/ss.was
xver() { printf '#!/bin/sh\necho "Xray %s (Xray)"\n' "$1" | bin xray; }
look() { vpn-audit | awk -F'\t' '$3 ~ /^(reality_|mptcp)/ {print $3 " " $2}' | paste -sd,; }
printf 'port 8443\nsni www.icloud.com\npublic k\nshortid s\n' > $X/vpn-sync-keys; xver 26.10.21
ok "Reality on 8443, like Apple, with an Xray that listens with MPTCP" "$(look)" "reality_port warn,reality_site warn,mptcp fail"
printf 'port 443\nsni www.microsoft.com\npublic k\nshortid s\n' > $X/vpn-sync-keys; xver 26.10.31; ok "as it should be, but for the kernel" "$(look)" "reality_port ok,reality_site ok,mptcp warn"
echo '#!/bin/sh' | bin sysctl; mkdir -p /etc/sysctl.d; vpn-audit --harden >/dev/null; printf '#!/bin/sh\necho 0 > /run/mptcp\n' | bin sysctl; echo 1 > /run/mptcp
vpn-audit --harden >/dev/null; ok "--harden turns MPTCP off, now and from then on" "$(look | cut -d, -f3),$(grep -c '^net.mptcp.enabled = 0' /etc/sysctl.d/60-vpnsync-mptcp.conf)" "mptcp ok,1"
xver 26.10.21; ok "an old Xray is no danger then" "$(look | cut -d, -f3)" "mptcp ok"
# (a socket from before keeps MPTCP until its program is started again)
cat > /run/listens <<'E'
LISTEN 0 4096 *:443 *:* users:(("xray",pid=71,fd=3))
LISTEN 0 4096 *:99 *:* users:(("other",pid=72,fd=3))
E
printf '#!/bin/sh\ncase "$1" in -HMlnp) cat /run/listens ;; *) exec /usr/bin/ss "$@" ;; esac\n' | bin ss; mkdir -p /run/p/71 /run/p/72; echo '0::/system.slice/xray.service' > /run/p/71/cgroup; echo '0::/system.slice/other.service' > /run/p/72/cgroup
ok "what still listens with it is said" "$(vpn-audit | grep -P '\tmptcp\t' | cut -f2,4 | cut -d: -f1)" "fail	MPTCP is off in the kernel, but what was started before still listens with it (other, xray; CVE-2026-98432)"
mv /usr/local/bin/systemctl /run/systemctl.was; printf '#!/bin/sh\necho "$*" >> /run/asked\nsed -i /xray/d /run/listens\n' | bin systemctl; : > /run/asked
VPNSYNC_PROC=/run/p vpn-audit --harden > /run/o; ok "--harden starts ours again, and nothing else" "$(grep -c 'restart xray.service' /run/asked),$(grep -c other /run/asked),$(grep -c 'with it (other;' /run/o)" "1,0,1"
mv /run/ss.was /usr/local/bin/ss; rm -rf /run/listens /run/p /run/asked /run/o; mv /run/systemctl.was /usr/local/bin/systemctl
urgency() { ( set +u; . $L/common.sh; urgent "$1" "$2" && echo urgent || echo no ); }
ok "which versions can't wait" "$(urgency xray 26.10.21),$(urgency xray 26.10.31),$(urgency xray 26.11.9),$(urgency xray 25.12.8),$(urgency xray ''),$(urgency xray -),$(urgency sing-box 1.0.0)" "urgent,no,no,urgent,no,no,no"
rm -rf $X /etc/sysctl.d/60-vpnsync-mptcp.conf /usr/local/bin/sysctl /usr/local/bin/xray /run/mptcp; mv /run/xray.was $X; unset VPNSYNC_MPTCP_SYSCTL
# the installer's ports: Reality takes TCP 443, and OpenVPN leaves it to it unless it's told otherwise
ports() { bash -c "$(sed '/^# ---- 1\. tools/,$d' /repo/server/install.sh)"$'\n''echo "$ovpn_proto $ovpn_port,${reality_port:--}"' install "$@" 2>&1 | tail -1; }
ok "without Reality OpenVPN is on TCP 443, as ever" "$(ports)" "tcp 443,-"
ok "with it, on UDP 1194" "$(ports --reality)" "udp 1194,-"
ok "what's said counts" "$(ports --reality --openvpn-proto tcp),$(ports --reality --openvpn-port 993),$(ports --reality --reality-port 8443),$(ports --openvpn-proto udp)" "tcp 443,-,tcp 993,-,tcp 443,8443,udp 1194,-"
# automatic updates: what apt says, not whether its file is there
echo '#!/bin/sh' | bin unattended-upgrade
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "0";\n' > /etc/apt/apt.conf.d/20auto-upgrades
ok "automatic updates set to 0 are off" "$(vpn-audit | awk -F'\t' '$3=="auto_updates" {print $2}')" warn
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades
ok "set to 1, on" "$(vpn-audit | awk -F'\t' '$3=="auto_updates" {print $2}')" ok
rm -f /etc/apt/apt.conf.d/20auto-upgrades /usr/local/bin/unattended-upgrade

# ---- ufw: only the rules VPN Sync added (its comment) are deleted, never someone's own for the same port. The stand-in
# keeps rules as ufw does: one for IPv4 and one for IPv6, all IPv4 ones first, and an allow that is there takes the new comment
bin ufw <<'X'
#!/usr/bin/env python3
import json, os, sys
a, f = sys.argv[1:], "/run/ufw.json"
rules = json.load(open(f)) if os.path.exists(f) else []
listed = lambda: [r for r in rules if not r["v6"]] + [r for r in rules if r["v6"]]
open("/run/ufw.calls", "a").write(" ".join(a) + "\n")
if a == ["status"]: print("Status: active")
elif a == ["status", "numbered"]:
    print("Status: active\n\n     To                         Action      From\n     --                         ------      ----")
    for i, r in enumerate(listed(), 1):
        to, fr = r["to"] + (" (v6)" if r["v6"] else ""), "Anywhere" + (" (v6)" if r["v6"] else "")
        print(("[%2d] %-26s ALLOW IN    %-26s" % (i, to, fr)) + (" # " + r["c"] if r["c"] else ""))
elif a[0] == "allow":
    c = a[a.index("comment") + 1] if "comment" in a else ""
    same = [r for r in rules if r["to"] == a[1]]
    for r in same: r["c"] = c
    if not same: rules += [{"to": a[1], "v6": False, "c": c}, {"to": a[1], "v6": True, "c": c}]
elif a[:2] == ["--force", "delete"]: gone = listed()[int(a[2]) - 1]; rules = [r for r in rules if r is not gone]
elif a[:2] == ["delete", "allow"]: rules = [r for r in rules if r["to"] != a[2]]
json.dump(rules, open(f, "w"))
X
rm -f /run/ufw.json /run/ufw.calls; ufw allow 22/tcp; ufw allow 8443/tcp; ufw allow 51820/udp comment mine
fw() { ( . /usr/local/lib/vpn-sync/common.sh; "$@" ); }
listed() { ufw status numbered | sed -n 's/^\[ *[0-9]*\] //p' | awk '{ c=""; i=index($0, " # "); if (i) c=substr($0, i+3); print $1 ($2=="(v6)" ? "6" : "") (c != "" ? "=" c : "") }' | paste -sd' ' -; }
fw fw_open uftest "tcp 8443 udp 8444 tcp 9000"
ok "ufw: someone's own rule for a port is left as it is" "$(listed)" "22/tcp 8443/tcp 51820/udp=mine 8444/udp=vpn-sync:uftest 9000/tcp=vpn-sync:uftest 22/tcp6 8443/tcp6 51820/udp6=mine 8444/udp6=vpn-sync:uftest 9000/tcp6=vpn-sync:uftest"
ok "and isn't taken as one VPN Sync opened" "$(cat /etc/vpn-sync/firewall/uftest | paste -sd,)" "udp 8444,tcp 9000"
fw fw_open uftest "tcp 8443 udp 8444 tcp 9000"; ok "opened again: nothing new" "$(grep -c '^allow' /run/ufw.calls)" 5
echo 'tcp 8443' >> /etc/vpn-sync/firewall/uftest; echo 'udp 51820' >> /etc/vpn-sync/firewall/uftest
fw fw_close uftest; ok "closed: only the rules with its comment go, and no ufw delete allow" "$(listed),$(grep -c '^delete allow' /run/ufw.calls)" "22/tcp 8443/tcp 51820/udp=mine 22/tcp6 8443/tcp6 51820/udp6=mine,0"
ok "the record goes" "$(ls /etc/vpn-sync/firewall/uftest 2>/dev/null)" ""
rm -f /usr/local/bin/ufw /run/ufw.json

[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
