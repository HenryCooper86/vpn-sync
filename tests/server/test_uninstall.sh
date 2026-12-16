#!/usr/bin/env bash
# Tests for vpn-uninstall, in a throwaway container with a made-up server that has everything on:
#   tests/server/test_uninstall.sh            (needs docker)
# Inside the container the tools themselves run, with stand-ins for systemctl, curl, wg, iptables, tc, lego
# and the VPN installers; nothing is downloaded but Debian's packages.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/../.."
	exec docker run --rm --name "vpnsync-feat-uninstall-$$" -v "$PWD:/repo:ro" debian:12 bash -c \
		'(apt-get update && apt-get install -y python3 iproute2 openssl procps) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/server/test_uninstall.sh --inside'
fi
set +e
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
bin() { cat > "/usr/local/bin/$1"; chmod +x "/usr/local/bin/$1"; }
install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /run/openvpn-server
L=/usr/local/lib/vpn-sync P=/root/vpn-setup O=/etc/openvpn/server PKI=/etc/openvpn/server/easy-rsa/pki A=/etc/vpn-sync/addons S=/usr/local/sbin
X=/usr/local/etc/xray/config.json
install -d $PKI/issued
tools() { cp /repo/server/lib/* $L/; cp /repo/server/addons/*.sh $L/addons/; install -m 755 /repo/server/bin/* $S/; install -m 644 /repo/server/systemd/*.service /repo/server/systemd/*.timer /etc/systemd/system/; }
tools
bin systemctl <<'X'
#!/bin/bash
echo "$*" >> /run/calls
case "$*" in *firewalld*|is-active*) exit 3 ;; esac
X
bin ss <<'X'
#!/bin/bash
[ -e /run/listening ] && echo "LISTEN 0 1 0.0.0.0:8443 0.0.0.0:*"
grep -q 'restart vpnsync-sub' /run/calls 2>/dev/null && case "$*" in *8446*) echo "LISTEN 0 1 0.0.0.0:8446 0.0.0.0:*" ;; esac
exit 0
X
bin curl <<'X'
#!/bin/bash
case "$*" in *api.github*) echo '{"tag_name": "v1.2.3"}' ;; *checkip*) cat /run/ip ;; *) exit 22 ;; esac
X
bin lego <<'X'
#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in --path) p=$2 ;; --domains) d=$2 ;; esac; shift; done
mkdir -p "$p/certificates"; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 6 -keyout "$p/certificates/$d.key" -out "$p/certificates/$d.crt" -subj /CN=x 2>/dev/null
X
bin sleep < <(echo '#!/bin/sh'; echo 'case "$1" in 0.*|3) exec /bin/sleep "$1" ;; esac')
bin qrencode <<'X'
#!/bin/bash
while [ $# -gt 0 ]; do [ "$1" = -o ] && touch "$2"; shift; done
X
for c in logger journalctl unzip ip; do echo '#!/bin/sh' | bin $c; done
bin wg <<'X'
#!/bin/bash
case "$1" in genkey) head -c9 /dev/urandom | base64 ;; pubkey) echo "pub$(cat)" ;; show) echo SRV ;; set) echo "wg $*" >> /run/wgcalls ;; esac
X
# the firewall: one chain of ours, and the jump to it
bin iptables <<'X'
#!/bin/bash
echo "$*" >> /run/ipt
case "$*" in
	*"-S FORWARD"*) echo "-P FORWARD ACCEPT"; [ -e /run/ipt-jump ] && echo "-A FORWARD -j VPNSYNC-BLOCK" ;;
	*"-I FORWARD 1 -j VPNSYNC-BLOCK"*) touch /run/ipt-jump ;;
	*"-D FORWARD -j VPNSYNC-BLOCK"*) [ -e /run/ipt-jump ] && rm /run/ipt-jump || exit 1 ;;
	*"-F VPNSYNC-BLOCK"*|*"-X VPNSYNC-BLOCK"*) [ -e /run/ipt-chain ] && { [[ "$*" != *-X* ]] || rm /run/ipt-chain; } || exit 1 ;;
esac
exit 0
X
bin iptables-restore <<'X'
#!/bin/bash
cat > /run/ipt-restore; touch /run/ipt-chain
X
# traffic control: a speed cap on eth0 until it's deleted
bin tc <<'X'
#!/bin/bash
echo "$*" >> /run/tc
case "$*" in
	"qdisc show") [ ! -e /run/tc-cap ] || echo "qdisc htb 5653: dev eth0 root refcnt 2 r2q 10 default 0" ;;
	"qdisc show dev eth0") [ ! -e /run/tc-cap ] || echo "qdisc htb 5653: root refcnt 2 r2q 10 default 0" ;;
	"qdisc del dev eth0 root") rm -f /run/tc-cap ;;
esac
exit 0
X
echo 203.0.113.9 | tee /run/ip > /var/lib/vpn-sync/endpoint; touch $P/openvpn-install.sh $P/wireguard-install.sh
cat > $L/nyr-addclient.exp <<'X'
#!/bin/bash
case "$1" in
	*openvpn*) printf 'V\t33\t\t09\tunknown\t/CN=%s\n' "$2" >> /etc/openvpn/server/easy-rsa/pki/index.txt; echo 'remote 203.0.113.9 1194' > "/root/vpn-setup/$2.ovpn" ;;
	*) n=$(grep -c AllowedIPs /etc/wireguard/wg0.conf)
		printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P%s\nAllowedIPs = 10.7.0.%s/32\n# END_PEER %s\n' "$2" "$n" $((n + 2)) "$2" >> /etc/wireguard/wg0.conf
		printf '[Peer]\nEndpoint = 203.0.113.9:51820\n' > "/root/vpn-setup/$2.conf" ;;
esac
X
chmod +x $L/*.exp
printf '# ENDPOINT 203.0.113.9\n[Interface]\nAddress = 10.7.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
printf 'port 1194\nproto udp\nserver 10.8.0.0 255.255.255.0\n' > $O/server.conf; printf 'remote 203.0.113.9 1194\n' > $O/client-common.txt
printf 'V\t33\t\t01\tunknown\t/CN=server\n' > $PKI/index.txt

# a server with everything on
turn_on() {
	vpn-add-client phone tablet kept >/dev/null
	mkdir -p /usr/local/etc/xray
	echo '{"inbounds":[{"protocol":"vless","settings":{"clients":[]},"streamSettings":{"security":"reality"}}]}' > $X
	printf 'port 8443\nsni a.example\npublic k\nshortid s\n' > /usr/local/etc/xray/vpn-sync-keys; echo '[Unit]' > /etc/systemd/system/xray.service
	touch /run/listening; vpn-reality add phone kept >/dev/null
	# add-ons: a sing-box one, and one whose service starts a script of ours
	mkdir -p $A/tuic; echo '{}' > $A/tuic/config.json; touch $A/.sing-box; echo x > /usr/local/bin/sing-box; chmod +x /usr/local/bin/sing-box
	printf 'ID=tuic\nNAME="TUIC v5"\nKIND=vpn\nSOURCE=catalog\nUNITS="vpnsync-tuic.service"\nPORTS="udp 8445"\nLINKS=0\n' > $A/tuic.conf
	echo 'ExecStart=/usr/local/bin/sing-box run -c /etc/vpn-sync/addons/tuic/config.json' > /etc/systemd/system/vpnsync-tuic.service
	mkdir -p $A/amneziawg; echo '{}' > $A/amneziawg/config.json
	printf 'ID=amneziawg\nNAME="AmneziaWG"\nKIND=vpn\nSOURCE=catalog\nUNITS="vpnsync-amneziawg.service"\nPORTS="udp 51821"\nLINKS=0\n' > $A/amneziawg.conf
	printf '[Service]\nExecStart=/bin/bash /usr/local/lib/vpn-sync/addons/amneziawg.sh up\n' > /etc/systemd/system/vpnsync-amneziawg.service
	counter
	# limits, a pause (taken out of Reality too), a speed cap, an alert
	vpn-usage limit tablet --daily 1GB --action pause >/dev/null; vpn-usage expire tablet 2099-01-01 >/dev/null
	vpn-usage pause kept >/dev/null; vpn-usage collect >/dev/null 2>&1
	printf 'kept\t5000\t0\n' > /var/lib/vpn-sync/usage/caps.tsv
	printf 'T\t1\nI\teth0\t%s\n' "$(cat /sys/class/net/eth0/ifindex)" > /run/vpn-sync-caps; touch /run/tc-cap
	echo '{"kind":"webhook"}' > /etc/vpn-sync/notify.json
	# subscriptions, the second SSH port, and WireGuard's check peers
	: > /run/calls; vpn-sub enable lab --accept-tos >/dev/null 2>&1
	mkdir -p /etc/vpn-sync/ssh; echo 8447 > /etc/vpn-sync/ssh/port; touch /etc/systemd/system/vpnsync-ssh.service /etc/systemd/system/vpnsync-ssh-watch.path /etc/systemd/system/vpnsync-ssh-watch.service /etc/systemd/system/vpn-ssh2-iptables.service
	cp /etc/wireguard/wg0.conf /run/wg0.now
	vpn-probe-info >/dev/null; vpn-probe-info iphone >/dev/null
	printf 'ID=x\n' > /etc/vpn-sync.conf
	# vpn-audit --harden's key-only SSH (and where an earlier one put it)
	mkdir -p /etc/sysctl.d; echo 'net.mptcp.enabled = 0' > /etc/sysctl.d/60-vpnsync-mptcp.conf
	mkdir -p /etc/ssh/sshd_config.d; echo 'PasswordAuthentication no' | tee /etc/ssh/sshd_config.d/00-vpnsync-hardening.conf > /etc/ssh/sshd_config.d/99-vpnsync-hardening.conf
}
# each device's data on the sing-box add-ons counted
counter() { touch $A/.count; printf '[Service]\nExecStart=/usr/bin/python3 -I /usr/local/lib/vpn-sync/sbcount.py\n' > /etc/systemd/system/vpnsync-count.service; }
# what a VPN's own files look like, for before and after
vpns() { find $O /root/vpn-setup /usr/local/etc/xray/vpn-sync-keys $A/tuic $A/amneziawg $A/tuic.conf $A/amneziawg.conf /etc/systemd/system/xray.service /etc/systemd/system/vpnsync-tuic.service /etc/systemd/system/vpnsync-amneziawg.service -type f ! -name '*-qr.png' -exec sha256sum {} + 2>/dev/null | sort; }
# what of VPN Sync's is left
left() {
	local t u
	for t in /repo/server/bin/*; do t=${t##*/}; [ -e $S/$t ] && echo "tool $t"; done
	for u in /repo/server/systemd/*; do u=${u##*/}; [ -e /etc/systemd/system/$u ] && echo "unit $u"; done
	ls /etc/systemd/system | grep -E '^vpnsync-(sub|ssh)|^vpn-(sub|ssh2)-iptables'
	for t in /var/lib/vpn-sync /var/lib/vpn-sync-sub /etc/vpn-sync/sub /etc/vpn-sync/ssh /etc/vpn-sync/notify.json /etc/vpn-sync.conf /run/vpn-sync-caps; do [ -e $t ] && echo "$t"; done
	grep -ci probe /etc/wireguard/wg0.conf | grep -v '^0$'; [ -e /etc/wireguard/wg0.conf.vpnsync-probe.bak ] && echo bak
	[ -e /etc/systemd/system/vpnsync-count.service ] && echo counter; [ -e $A/.count ] && echo counting
	ls /etc/ssh/sshd_config.d /etc/sysctl.d 2>/dev/null | grep vpnsync
	[ -e /run/ipt-chain ] && echo chain; [ -e /run/ipt-jump ] && echo jump; [ -e /run/tc-cap ] && echo cap
	return 0
}

turn_on
ok "the server has all of it on" "$(left | wc -l | awk '$1 > 25 {print "yes"}'),$(grep -c kept $X),$(grep -c 'PublicKey' /etc/wireguard/wg0.conf)" "yes,0,5"
before=$(vpns); b2=$(find /var/lib/vpn-sync /etc/vpn-sync $S $L -type f | sort | xargs sha256sum | sha256sum)
cp -a $L /run/lib0; cp $S/vpn-uninstall /run/vpn-uninstall0

# ---- --dry-run
vpn-uninstall --dry-run > /run/dry; ok "a dry run" "$?" 0
ok "says what goes" "$(grep -cE 'paused devices are un-paused: kept|speed caps are lifted: kept|every subscription address stops working|second port \(TCP 8447\)|WireGuard.s peer for reachability checks \(2|alert settings|counter of each device.s data on the sing-box add-ons, and their API|key-only setting from the security audit' /run/dry)" 7
ok "and what stays" "$(grep -cE 'OpenVPN, as it is|WireGuard, as it is|running as they are, but no longer managed: VLESS \+ Reality, AmneziaWG, TUIC v5|needed by what stays.*amneziawg.sh|backups' /run/dry)" "$(grep -c backups /run/dry | awk '{print 4 + $1}')"
ok "with --with-addons it says which" "$(vpn-uninstall --dry-run --with-addons | grep -c 'with their own uninstall: VLESS + Reality, AmneziaWG, TUIC v5')" 1
ok "changes nothing" "$(find /var/lib/vpn-sync /etc/vpn-sync $S $L -type f | sort | xargs sha256sum | sha256sum)" "$b2"
vpn-uninstall --nonsense >/dev/null 2>&1; ok "an unknown option" $? 64

# ---- the real thing
: > /run/calls; vpn-uninstall > /run/out 2>&1; rc=$?
ok "uninstalls" "$rc,$(tail -1 /run/out)" "0,VPN Sync is off this server. OpenVPN, WireGuard, Reality and the add-ons run as before."
ok "nothing of VPN Sync's is left" "$(left | paste -sd,)" ""
ok "the VPNs' own files are untouched" "$([[ "$(vpns)" == "$before" ]] && echo same)" same
ok "WireGuard's file is as it was without the check peers" "$(cmp /etc/wireguard/wg0.conf /run/wg0.now && echo same)" same
ok "the peers are taken off the running interface" "$(grep -c 'peer pub.* remove' /run/wgcalls)" 2
ok "a paused device is back on Reality" "$(grep -c '"kept"' $X),$(ls /usr/local/etc/xray | grep -c held)" "1,0"
ok "the speed cap is lifted" "$(grep -c 'qdisc del dev eth0 root' /run/tc)" 1
ok "the services keep running: nothing of theirs was stopped" "$(grep -cE '(stop|disable|restart).*(openvpn|wg-quick|vpnsync-tuic|vpnsync-amneziawg)|(stop|disable).*xray' /run/calls | tr -d '\n')" 0
ok "(Xray restarts once, for the device that comes back)" "$(grep -c 'restart xray' /run/calls)" 1
ok "what stays of the library is what a service runs" "$(find $L -type f | sort | paste -sd,)" "$L/addons/amneziawg.sh,$L/common.sh"
ok "the add-ons are still registered" "$(ls $A | paste -sd,)" "amneziawg,amneziawg.conf,tuic,tuic.conf"
ok "the timers are stopped" "$(grep -c 'disable --now vpn-usage.timer' /run/calls)" 1
ok "the counter is turned off as vpn-addon does it" "$(grep -c 'disable --now vpnsync-count.service' /run/calls),$(grep -c "the add-ons' data counter is gone, and sing-box's API with it" /run/out)" 1,1
ok "its firewall rules are closed" "$(ls /etc/systemd/system | grep -c iptables)" 0

# ---- again: quiet, and nothing changes
b3=$(find / -xdev \( -path /proc -o -path /run -o -path /sys \) -prune -o -type f -newer /run/out -print 2>/dev/null | wc -l)
VPN_SYNC_LIB=/run/lib0 /run/vpn-uninstall0 > /run/again 2>&1; ok "a second run" "$?,$(cat /run/again)" "0,Nothing of VPN Sync is left on this server."
ok "changes nothing" "$([[ "$(vpns)" == "$before" ]] && echo same),$(left | wc -l)" "same,0"

# ---- the VPNs go too, when asked
rm -rf $L $A /run/calls /run/ipt* /run/wgcalls /etc/systemd/system/vpnsync-amneziawg.service; install -d $L/addons; tools; echo 8443 > /dev/null
install -d /var/lib/vpn-sync; echo 203.0.113.9 > /var/lib/vpn-sync/endpoint
mkdir -p $A/tuic; echo '{}' > $A/tuic/config.json; touch $A/.sing-box
printf 'ID=tuic\nNAME="TUIC v5"\nKIND=vpn\nSOURCE=catalog\nUNITS="vpnsync-tuic.service"\nPORTS="udp 8445"\nLINKS=0\n' > $A/tuic.conf
printf 'ID=bbr\nNAME="BBR"\nKIND=service\nSOURCE=catalog\nUNITS=""\nPORTS=""\nLINKS=0\n' > $A/bbr.conf; counter
cp $L/addons/bbr.sh /run/bbr.sh; printf '#!/bin/bash\n[ "$1" = meta ] && exit 0\necho "bbr: no" >&2; exit 1\n' > $L/addons/bbr.sh
[ -e /etc/vpn-sync/firewall ] || true
vpn-uninstall --with-addons > /run/out 2>&1; rc=$?
ok "an add-on that won't go: the rest is done, and it says so" "$rc,$(grep -c 'BBR is removed didn.t work' /run/out),$(ls $A | paste -sd,)" "70,1,bbr.conf"
ok "Reality is gone" "$(ls $X /usr/local/etc/xray/vpn-sync-keys /etc/systemd/system/xray.service 2>/dev/null | wc -l)" 0
ok "so is TUIC, with its binary, and the counter" "$(ls /usr/local/bin/sing-box /etc/systemd/system/vpnsync-tuic.service /etc/systemd/system/vpnsync-count.service $A/.count 2>/dev/null | wc -l)" 0
ok "OpenVPN and WireGuard are not" "$(ls $O/server.conf /etc/wireguard/wg0.conf $P/phone.ovpn $P/phone.conf 2>/dev/null | wc -l)" 4
ok "the tool stays to be run again" "$(ls $S | grep -c '^vpn-uninstall$')" 1
cp /run/bbr.sh $L/addons/bbr.sh; vpn-uninstall --with-addons > /run/out 2>&1; rc=$?
ok "and run again, it finishes" "$rc,$(left | wc -l),$(find $L /etc/vpn-sync 2>/dev/null | paste -sd,)" "0,0,"
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
