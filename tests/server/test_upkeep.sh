#!/usr/bin/env bash
# Tests for vpn-update, vpn-ssh-port and vpn-rekey (needs docker):
#   tests/server/test_upkeep.sh            a made-up server, as in test_tools.sh: stand-ins for systemctl,
#                                          curl and the installers; only Debian's packages are downloaded
#   tests/server/test_upkeep.sh --ssh [OS]  vpn-ssh-port with real systemd and sshd (Debian 12 and 13, Ubuntu 24.04
#                                          and 26.04, AlmaLinux 9 and 10, Rocky 9, Fedora), a reboot included
#   tests/server/test_upkeep.sh --real     vpn-update with real Xray and sing-box releases, and vpn-rekey with
#                                          the real VPN installers (Debian 12, with systemd; needs GitHub)
set -euo pipefail
mode="${1:-}"
deb() { printf 'FROM %s\nRUN apt-get update && apt-get install -y systemd systemd-sysv dbus iproute2 procps openssl python3 iptables openssh-server openssh-client sshpass curl ca-certificates unzip qrencode expect fail2ban python3-systemd wireguard-tools openvpn vnstat kmod\nRUN systemctl disable fail2ban vnstat || true\nCMD ["/sbin/init"]\n' "$1"; }
rh() { printf 'FROM %s\nRUN dnf install -y systemd iproute procps-ng openssl python3 iptables-nft openssh-server openssh-clients unzip && (dnf install -y epel-release dnf-utils || true) && dnf install -y sshpass && systemctl enable sshd\nCMD ["/sbin/init"]\n' "$1"; }
start() { # start NAME IMAGE: with systemd, and wait until it's up
	docker rm -f "$1" >/dev/null 2>&1 || true
	docker run -d --privileged --cgroupns=private --name "$1" -v "$PWD:/repo:ro" "$2" >/dev/null; up "$1"
}
up() { for _ in $(seq 60); do case "$(docker exec "$1" systemctl is-system-running 2>/dev/null || true)" in running|degraded) return 0 ;; esac; sleep 1; done; echo "systemd isn't up in $1"; return 1; }
case "$mode" in
"")
	cd "$(dirname "$0")/../.."
	exec docker run --rm --name vpnsync-feat-s2-tools -v "$PWD:/repo:ro" debian:12 bash -c \
		'(apt-get update && apt-get install -y python3 iproute2 openssl procps zip unzip expect) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/server/test_upkeep.sh --inside' ;;
--ssh)
	cd "$(dirname "$0")/../.."; rc=0
	[[ $# -gt 1 ]] || set -- --ssh debian:12 debian:13 ubuntu:24.04 ubuntu:26.04 alma:9 alma:10 rocky:9 fedora:latest
	for os in "${@:2}"; do
		n=vpnsync-feat-s2-ssh-${os/:/-}; echo "== $os"
		case $os in
		alma:*) rh almalinux/${os#alma:}-init ;;
		rocky:*) rh rockylinux/rockylinux:${os#rocky:} ;;
		fedora:*) rh "$os" ;;
		*) deb "$os" ;;
		esac | docker build -q -t "$n" - >/dev/null
		start "$n" "$n"
		docker exec "$n" bash /repo/tests/server/test_upkeep.sh --ssh-inside || rc=1
		docker restart "$n" >/dev/null; up "$n"
		docker exec "$n" bash /repo/tests/server/test_upkeep.sh --ssh-rebooted || rc=1
		docker rm -f "$n" >/dev/null
	done
	exit $rc ;;
--real)
	cd "$(dirname "$0")/../.."; n=vpnsync-feat-s2-real; rc=0
	deb debian:12 | docker build -q -t "$n" - >/dev/null; start "$n" "$n"
	docker exec "$n" bash /repo/tests/server/test_upkeep.sh --real-inside || rc=1
	docker rm -f "$n" >/dev/null; exit $rc ;;
esac
set +e
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
done_() { if [[ $fails -eq 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi; exit 0; }
bin() { cat > "/usr/local/bin/$1"; chmod +x "/usr/local/bin/$1"; }
tools() {
	install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync/usage /root/vpn-setup /run/openvpn-server
	cp /repo/server/lib/* /usr/local/lib/vpn-sync/; cp /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
}

# ------------------------------------------------------------------ vpn-ssh-port, for real
if [[ $mode == --ssh* ]]; then
	SVC=sshd.service; [[ -e /etc/debian_version ]] && SVC=ssh.service
	S=/usr/local/sbin/vpn-ssh-port
	mark() { # everything of the server's own SSH
		(cd /etc/ssh && find . -type f -exec sha256sum {} + | sort); cat /etc/default/ssh /etc/sysconfig/sshd 2>/dev/null
		for u in $SVC ssh.socket sshd.socket; do systemctl show "$u" -p MainPID -p ActiveState -p SubState -p ActiveEnterTimestamp -p NRestarts -p FragmentPath -p DropInPaths -p UnitFileState; done
		systemctl cat $SVC ssh.socket 2>/dev/null; ss -Hltn 'sport = :22' | awk '{print $1, $4}' | sort
		ss -Hltnp 'sport = :22' | grep -oE 'pid=[0-9]+' | sort; cat /run/sshd.pid 2>/dev/null; ls -d /run/sshd 2>/dev/null
	}
	try() { # try PORT HOW [USER]: logs in with a key, a password or by keyboard-interactive
		local o=(-p "$1" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o LogLevel=ERROR -o NumberOfPasswordPrompts=1)
		case "$2" in
			key) ssh "${o[@]}" -o BatchMode=yes -i /root/k "${3:-root}@127.0.0.1" echo in 2>/dev/null ;;
			*) sshpass -p secret12 ssh "${o[@]}" -o PreferredAuthentications="$2" -o PubkeyAuthentication=no "${3:-root}@127.0.0.1" echo in 2>/dev/null ;;
		esac || echo no
	}
	methods() { ssh -v -p "$1" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PreferredAuthentications=none "${2:-root}@127.0.0.1" true 2>&1 | sed -n 's/.*Authentications that can continue: //p' | tr -d '\r' | head -1; }
	nothing() { echo "$(ls /etc/systemd/system | grep -c vpnsync-ssh),$(ls -d /etc/vpn-sync/ssh 2>/dev/null),$(ls /etc/systemd/system | grep -c ssh2),$(iptables -S INPUT | grep -c "${1:-8447}"),$(ss -Hltn "sport = :${1:-8447}" | wc -l)"; }
fi
if [[ $mode == --ssh-inside ]]; then
	tools; rm -f /run/nologin
	# as loose as a server gets: passwords for everyone, again in a Match block, in included files too
	mkdir -p /etc/ssh/sshd_config.d
	printf 'PermitRootLogin yes\nPasswordAuthentication yes\n' > /etc/ssh/sshd_config.d/01-test.conf
	printf 'Match User tester\n\t"PasswordAuthentication"\tyes\n\tKbdInteractiveAuthentication=yes\n' > /etc/ssh/sshd_config.d/99-match.conf
	printf 'Match User root\n  PasswordAuthentication yes\n  PermitRootLogin yes\nMatch User locked\n  ForceCommand echo forced\nMatch all\n' >> /etc/ssh/sshd_config
	useradd -m tester; useradd -m locked; for u in root tester locked; do echo "$u:secret12" | chpasswd; done
	ssh-keygen -q -t ed25519 -N '' -f /root/k; for h in /root /home/tester /home/locked; do install -d -m 700 $h/.ssh; cp /root/k.pub $h/.ssh/authorized_keys; chown -R --reference=$h $h/.ssh; chmod 600 $h/.ssh/authorized_keys; done
	ssh-keygen -A >/dev/null 2>&1
	if systemctl is-active -q ssh.socket; then systemctl restart ssh.socket; systemctl stop ssh.service; else systemctl restart $SVC; fi; sleep 1
	echo "     main: $(systemctl is-active $SVC) $(systemctl is-active ssh.socket 2>/dev/null); $(ssh -V 2>&1)"
	ok "the server's own SSH takes passwords here" "$(try 22 password),$(try 22 password tester)" in,in
	# (when it doesn't, nothing after this can pass: what ssh and sshd say about it)
	[[ "$(try 22 password)" == in ]] || { sshpass -p secret12 ssh -v -p 22 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o NumberOfPasswordPrompts=1 -o PreferredAuthentications=password -o PubkeyAuthentication=no root@127.0.0.1 true 2>&1 | tail -n 12
		journalctl -u "$SVC" -n 25 --no-pager 2>&1; sshd -T 2>&1 | grep -iE '^(usepam|passwordauthentication|permitrootlogin|kbdinteractiveauthentication) '
		# (an Ubuntu host's AppArmor profile for unix_chkpwd also holds inside a container, where it keeps PAM from /etc/shadow
		# as Red Hat's systems have it: the workflow takes it out. What the kernel refused shows here.)
		dmesg 2>/dev/null | grep -i 'apparmor.*DENIED' | tail -n 5; } | sed 's/^/     why not: /'
	sleep 1; a=$(mark)
	same() { ok "$1: the server's own SSH is as it was" "$([[ "$a" == "$(mark)" ]] && echo same || diff <(echo "$a") <(mark))" same; }

	ok "off at first" "$($S status)" "SSHPORT	off"
	ok "on" "$($S on | tail -1)" "SSHPORT	on	8447"; same on
	ok "keys only, in every Match block" "$(methods 8447),$(methods 8447 tester),$(methods 8447 locked),$(methods 8447 nobody-here)" "publickey,publickey,publickey,publickey"
	ok "root's key works" "$(try 8447 key)" in
	for u in root tester locked; do ok "$u's password doesn't" "$(try 8447 password $u),$(try 8447 keyboard-interactive $u)" no,no; done
	ok "its restrictions hold here too" "$(try 8447 key locked),$(try 22 key locked)" forced,forced
	ok "the same host key" "$(ssh-keyscan -p 8447 -t ed25519 127.0.0.1 2>/dev/null | awk '$2 == "ssh-ed25519" {print $3}')" "$(awk '{print $2}' /etc/ssh/ssh_host_ed25519_key.pub)"
	ok "the firewall lets it in, vpn-status says so" "$(iptables -S INPUT | grep -c 'dport 8447 -j ACCEPT'),$(vpn-status | grep -c '^PORT	ssh2	tcp	8447$')" 1,1
	ok "the port is taken" "$(. /usr/local/lib/vpn-sync/common.sh; port_owner tcp 8447)" "SSH's second port"
	ok "only root reads its settings" "$(stat -c %a /etc/vpn-sync/ssh),$(find /etc/vpn-sync/ssh -type f -perm /077 ! -name port | wc -l)" 700,0
	ok "on again changes nothing" "$(p=$(systemctl show -p MainPID --value vpnsync-ssh); $S on >/dev/null; [[ $p == "$(systemctl show -p MainPID --value vpnsync-ssh)" ]] && echo same)" same

	# ---- failing on the way
	python3 -m http.server 8555 >/dev/null 2>&1 & h=$!; sleep 1
	$S on 8555 >/dev/null 2>&1; ok "a port in use is refused" "$?,$($S status)" "65,SSHPORT	on	8447"; kill $h
	$S on 22 >/dev/null 2>&1; ok "and one below 1024" "$?" 64
	printf 'import sys\n' > /dev/null; mv /usr/bin/timeout /usr/bin/timeout.real; printf '#!/bin/sh\ncase "$*" in *dev/tcp*8556*) exit 1 ;; esac\nexec /usr/bin/timeout.real "$@"\n' > /usr/bin/timeout; chmod +x /usr/bin/timeout
	$S on 8556 >/dev/null 2>&1; ok "no banner on the new port: back on the one before" "$?,$($S status),$(try 8447 key),$(nothing 8556 | cut -d, -f4,5)" "70,SSHPORT	on	8447,in,0,0"; same "failed move"
	$S off >/dev/null; $S on 8556 >/dev/null 2>&1; ok "no banner: taken out" "$?,$(nothing 8556)" "70,0,,0,0,0"; same "failed on"
	mv /usr/bin/timeout.real /usr/bin/timeout
	( $S on 8557 >/dev/null 2>&1 & p=$!; sleep 0.4; kill -TERM $p; wait $p ); sleep 1; ok "stopped half way" "$(nothing 8557)" "0,,0,0,0"; same "killed on"
	$S on 8558 2>&1 | true; sleep 4; ok "with the caller gone it finishes" "$($S status)" "SSHPORT	on	8558"; $S off >/dev/null; same "caller gone"
	cp /etc/ssh/sshd_config /root/c; echo 'NoSuchWord yes' >> /etc/ssh/sshd_config; $S on >/dev/null 2>&1; ok "settings sshd can't read" "$?,$(nothing)" "70,0,,0,0,0"; cat /root/c > /etc/ssh/sshd_config; same "bad settings"
	$S on 2>/dev/null | tail -1 >/dev/null; printf 'ListenAddress 127.0.0.1:22\nListenAddress [::1]:22\n' > /etc/ssh/sshd_config.d/50-l.conf; sleep 3; $S refresh
	ok "never on the server's own port" "$(ss -Hltnp 'sport = :22' | grep -c "pid=$(systemctl show -p MainPID --value vpnsync-ssh),"),$(ss -Hltn 'sport = :8447' | awk '{print $4}' | sort | paste -sd,)" "0,127.0.0.1:8447,[::1]:8447"
	rm /etc/ssh/sshd_config.d/50-l.conf; sleep 3

	# ---- it follows the server's SSH
	echo 'AllowUsers root tester' > /etc/ssh/sshd_config.d/50-a.conf; sleep 4
	ok "who may log in changes here too" "$(try 8447 key locked),$(try 8447 key)" no,in
	echo 'NoSuchWord yes' > /etc/ssh/sshd_config.d/50-a.conf; sleep 4; ok "settings that are wrong aren't taken over" "$(try 8447 key),$(try 8447 password)" in,no
	rm /etc/ssh/sshd_config.d/50-a.conf; sleep 4; ok "and back" "$(try 8447 key locked)" forced
	b=$(readlink -f "$(command -v sshd)"); cp -p "$b" /root/sshd.new; mv /root/sshd.new "$b"; sleep 4
	ok "an updated sshd is picked up" "$(readlink "/proc/$(systemctl show -p MainPID --value vpnsync-ssh)/exe"),$(try 8447 key)" "$b,in"
	same "all that"

	# ---- one of them dies
	p=$(systemctl show -p MainPID --value vpnsync-ssh); kill -9 "$p"; sleep 1
	ok "a crash of the second doesn't matter" "$(try 22 key)" in; same crash
	for _ in $(seq 15); do [[ "$(try 8447 key)" == in ]] && break; sleep 1; done; ok "and it comes back" "$(try 8447 key)" in
	pkill -9 -f 'sshd.*8447' ; for _ in 1 2 3; do sleep 2; pkill -9 -f 'sshd.*8447'; done; ok "again and again" "$(try 22 key)" in; same "crash loop"
	for _ in $(seq 15); do [[ "$(try 8447 key)" == in ]] && break; sleep 1; done
	# (one by one: a unit that isn't there fails the whole stop on newer systemd)
	systemctl stop ssh.socket 2>/dev/null; systemctl stop $SVC 2>/dev/null
	pgrep -f 'sshd.*8447' >/dev/null || echo "gone"; sleep 2
	ok "with the server's own SSH stopped, the second still lets in" "$(try 8447 key),$(try 22 key)" in,no
	systemctl start ssh.socket 2>/dev/null; systemctl start $SVC 2>/dev/null; sleep 1; ok "which starts again beside it" "$(try 22 key),$(try 8447 key)" in,in; a=$(mark)

	# ---- a session through it outlives it
	ssh -p 8447 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i /root/k root@127.0.0.1 'vpn-ssh-port off; sleep 2; echo alive > /root/alive' >/dev/null 2>&1
	ok "off through itself" "$(cat /root/alive),$($S status),$(nothing)" "alive,SSHPORT	off,0,,0,0,0"; same off
	ok "the server's SSH works as before" "$(try 22 key),$(try 22 password)" in,in
	$S off >/dev/null; ok "off again" "$?" 0

	# ---- fail2ban, in either order
	if command -v fail2ban-client >/dev/null; then
		F=/usr/local/lib/vpn-sync/addons/fail2ban.sh; mkdir -p /etc/vpn-sync/addons
		bash $F install >/dev/null 2>&1; printf 'ID=fail2ban\nNAME="fail2ban"\n' > /etc/vpn-sync/addons/fail2ban.conf
		ports() { awk -F' = ' '$1=="port" {print $2}' /etc/fail2ban/jail.d/vpn-sync.local; fail2ban-client get sshd journalmatch 2>/dev/null | grep -c vpnsync-ssh; }
		ok "fail2ban alone" "$(ports | paste -sd' ')" "22 1"
		fail2ban-client set sshd banip 192.0.2.7 >/dev/null; $S on >/dev/null; ok "then the second port" "$(ports | paste -sd' ')" "22,8447 1"; sleep 2
		# (as iptables rules, or in a table of its own that comes before them all)
		ok "its ban is above what lets the port in" "$({ { [[ "$(nft list table inet f2b-table 2>/dev/null)" == *"priority filter - 1"*8447* ]] && echo f2b; } || iptables -S INPUT | grep -E 'f2b|dport 8447 -j ACCEPT'; } | head -1 | grep -c f2b)" 1
		$S off >/dev/null; ok "and without it" "$(ports | paste -sd' ')" "22 1"
		rm /etc/vpn-sync/addons/fail2ban.conf; bash $F uninstall >/dev/null 2>&1
		$S on >/dev/null; mkdir -p /etc/vpn-sync/addons; bash $F install >/dev/null 2>&1; ok "the other way round" "$(ports | paste -sd' ')" "22,8447 1"; printf 'ID=fail2ban\nNAME="fail2ban"\n' > /etc/vpn-sync/addons/fail2ban.conf
		fail2ban-client set sshd ignoreself false >/dev/null; fail2ban-client set sshd delignoreip 127.0.0.1/8 >/dev/null 2>&1
		for i in 1 2 3 4 5 6 7; do timeout 8 ssh -p 8447 -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "bad$i@127.0.0.1" true 2>/dev/null; done; sleep 3
		ok "failures on the second port count, and are banned on both" "$(fail2ban-client status sshd | grep -c '127.0.0.1'),$(try 8447 key),$(try 22 key)" 1,no,no
		fail2ban-client unban --all >/dev/null
	else $S on >/dev/null; fi
	done_
fi
if [[ $mode == --ssh-rebooted ]]; then
	rm -f /run/nologin; for _ in $(seq 20); do [[ "$(try 8447 key)" == in ]] && break; sleep 1; done
	ok "after a reboot both are there" "$(try 22 key),$(try 8447 key)" in,in
	ok "and passwords only where they were" "$(try 22 password),$(try 8447 password)" in,no
	ok "each on its own port" "$(ss -Hltnp 'sport = :22' | grep -c "pid=$(systemctl show -p MainPID --value vpnsync-ssh),"),$(ss -Hltn 'sport = :8447' | wc -l | tr -d ' ')" 0,2
	ok "the firewall too" "$(iptables -S INPUT | grep -c 'dport 8447 -j ACCEPT')" 1
	a=$(mark); $S off >/dev/null; ok "off leaves nothing" "$(nothing)" "0,,0,0,0"; ok "but the server's own SSH" "$([[ "$a" == "$(mark)" ]] && echo same),$(try 22 key)" same,in
	systemctl is-enabled fail2ban >/dev/null 2>&1 && { fail2ban-client status sshd >/dev/null 2>&1 && ok "fail2ban runs" "$(awk -F' = ' '$1=="port" {print $2}' /etc/fail2ban/jail.d/vpn-sync.local)" 22; }
	done_
fi

# ------------------------------------------------------------------ a made-up server
VER=$(cat /repo/server/lib/VERSION)
if [[ $mode == --inside ]]; then
	tools; P=/root/vpn-setup O=/etc/openvpn/server PKI=/etc/openvpn/server/easy-rsa/pki L=/usr/local/lib/vpn-sync
	case "$(uname -m)" in x86_64) XA=Xray-linux-64.zip SA=amd64 ;; *) XA=Xray-linux-arm64-v8a.zip SA=arm64 ;; esac
	mkdir -p /run/dl /run/rel /run/up $PKI/issued /etc/wireguard /usr/local/etc/xray /usr/local/share/xray /etc/vpn-sync/addons
	# what runs, and listens, is what the version says: 3.* crashes at once, 4.* starts and doesn't listen, 5.* dies a moment later
	bin systemctl <<'X'
#!/bin/bash
echo "$*" >> /run/calls
case "$1 ${*: -1}" in
	is-active*) case "$*" in *firewalld*) exit 3 ;; esac; s=$(cat /run/up/${*: -1} 2>/dev/null || echo inactive); case "$*" in *--quiet*) ;; *) echo "$s" ;; esac; [ "$s" = active ] ;;
	restart*) u=${*: -1}; rm -f /run/up/$u /run/up/$u.ports
		[ -e /run/hook ] && . /run/hook
		case "$u" in xray.service) b=/usr/local/bin/xray p=$(sed -n 's/^port //p' /usr/local/etc/xray/vpn-sync-keys) ;; vpnsync-hysteria2.service) b=/usr/local/bin/sing-box p=8444 ;; vpnsync-tuic.service) b=/usr/local/bin/sing-box p=8445 ;; *) exit 0 ;; esac
		v=$($b version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
		case "$v" in 3.*) echo failed > /run/up/$u; exit 1 ;; 4.*) echo active > /run/up/$u ;; 5.*) [ $u = vpnsync-hysteria2.service ] && echo $p > /run/up/$u.ports; echo active > /run/up/$u; [ $u = vpnsync-hysteria2.service ] || { echo $p > /run/up/$u.ports; (/bin/sleep 0.7; rm -f /run/up/$u.ports; echo activating > /run/up/$u) >/dev/null 2>&1 & } ;; "") echo failed > /run/up/$u; exit 1 ;; *) echo active > /run/up/$u; echo $p > /run/up/$u.ports ;; esac ;;
esac
X
	bin ss <<'X'
#!/bin/bash
for p in $(cat /run/up/*.ports 2>/dev/null); do case "$*" in *":$p") echo "LISTEN 0 1 0.0.0.0:$p 0.0.0.0:*" ;; esac; done
X
	bin curl <<'X'
#!/bin/bash
echo "curl $*" >> /run/calls
[ -e /run/offline ] && exit 6
for a in "$@"; do case "$a" in -o) next=1 ;; http*) u=$a ;; *) [ -n "$next" ] && o=$a; next= ;; esac; done
case "$u" in
https://github.com/XTLS/Xray-core/releases/latest) [ -e /run/latest ] || exit 22; printf 'https://github.com/XTLS/Xray-core/releases/tag/%s' "$(cat /run/latest)"; exit 0 ;;
https://github.com/SagerNet/sing-box/releases/latest) [ -e /run/latest-sb ] || exit 22; printf 'https://github.com/SagerNet/sing-box/releases/tag/%s' "$(cat /run/latest-sb)"; exit 0 ;;
https://github.com/SagerNet/sing-box/releases/expanded_assets/v6.2.0) cat /run/page; exit 0 ;;
https://github.com/*/releases/latest) exit 22 ;;
esac
case "$u" in *api.github*XTLS*) f=/run/rel/xray ;; *api.github*SagerNet*) f=/run/rel/sing-box ;; *github.com/XTLS*) f=/run/dl/${u##*/} ;; *checkip*|*ipify*|*no-ip*) f=/run/ip ;; *) exit 22 ;; esac
if [ -n "$o" ]; then cp $f "$o"; else cat $f; fi
X
	bin sleep < <(echo '#!/bin/sh'; echo 'case "$1" in 0.*) exec /bin/sleep "$1" ;; 1) exec /bin/sleep 0.2 ;; esac')
	bin qrencode <<'X'
#!/bin/bash
while [ $# -gt 0 ]; do [ "$1" = -o ] && touch "$2"; shift; done
X
	# (apt-get: what it's asked is noted in /run/apt; a package that was upgraded waits no more; /run/apt-busy: another
	# apt has the lock; /run/apt-broken: an upgrade fails half way)
	bin apt-get <<'X'
#!/bin/bash
echo "$*" >> /run/apt
case " $* " in
*" update "*) exit 0 ;;
*" install "*)
	[ ! -e /run/apt-busy ] || { echo "E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 7 (unattended-upgr)"; exit 100; }
	for a in "$@"; do case "$a" in -*|install) ;; *) [ -e /run/apt-broken ] && [ "$a" = tzdata ] && { echo "E: Sub-process /usr/bin/dpkg returned an error code (1)"; exit 100; }; echo "$a" >> /run/apt-done; echo "Setting up $a" ;; esac; done
	exit 0 ;;
esac
w() { grep -qx "$1" /run/apt-done 2>/dev/null || printf '%s\n' "$2"; }
w libssl3 'Inst libssl3 [3.0.1] (3.0.2 Debian-Security:12/stable-security [arm64])'
printf 'Inst libapache2-mod-security2 [1] (2 Debian:12.9/stable [arm64])\n'
w tzdata 'Inst tzdata [1] (2 Ubuntu:24.04/noble-updates, Ubuntu:24.04/noble-security [all])'
w libssl3 'Conf libssl3 (3.0.2 Debian-Security:12/stable-security [arm64])'
X
	for c in logger journalctl; do echo '#!/bin/sh' | bin $c; done
	export VPNSYNC_SETTLE=0.9
	fake() { # fake xray|sing-box VERSION: a program that says so
		printf '#!/bin/bash\ncase "$1" in version) echo "%s %s x" ;; run|check) grep -q nogood-%s "${@: -1}" && { echo "unknown field" >&2; exit 23; }; exit 0 ;; esac\n' "$([[ $1 == xray ]] && echo Xray || echo "sing-box version")" "$2" "$2"; }
	release() { # release xray|sing-box VERSION: as GitHub has it
		local d; d=$(mktemp -d)
		fake "$1" "$2" > "$d/$1"; chmod 755 "$d/$1"
		if [[ $1 == xray ]]; then
			echo "geo $2" > "$d/geoip.dat"; echo "geo $2" > "$d/geosite.dat"
			rm -f /run/dl/$XA; (cd "$d" && zip -q /run/dl/$XA ./*); echo "SHA2-256= $(sha256sum < /run/dl/$XA | cut -d' ' -f1)" > /run/dl/$XA.dgst; echo "{\"tag_name\": \"v$2\"}" > /run/rel/xray
		else
			mkdir "$d/sb"; mv "$d/sing-box" "$d/sb/"; n=sing-box-$2-linux-$SA.tar.gz; tar czf "/run/dl/$n" -C "$d" sb
			echo "{\"tag_name\": \"v$2\", \"assets\": [{\"name\": \"$n\", \"browser_download_url\": \"file:///run/dl/$n\", \"digest\": \"sha256:$(sha256sum < "/run/dl/$n" | cut -d' ' -f1)\"}]}" > /run/rel/sing-box
		fi; }
	have() { fake "$1" "$2" | bin "$1"; }
	T=/run/tmp; ver() { "$1" version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+'; }
	left() { find /usr/local/bin /usr/local/share/xray /var/tmp -name '*vpnsync-*' -o -name 'vpn-update.*' | wc -l; }
	echo 203.0.113.9 | tee /run/ip > /var/lib/vpn-sync/endpoint

	# ---- vpn-update
	release xray 2.0.0; release sing-box 2.0.0
	ok "nothing of ours: nothing to say" "$(vpn-update check; vpn-update status | grep -c UPDATE)" 0
	ok "nor to update" "$(vpn-update apply all; vpn-update apply xray 2>/dev/null; echo $?)" "neither Xray nor sing-box was installed by VPN Sync here
66"
	echo '{"inbounds":[{"protocol":"vless","settings":{"clients":[]},"streamSettings":{"security":"reality"}}]}' > /usr/local/etc/xray/config.json
	printf 'port 8443\nsni a.example\npublic k\nshortid s\nversion v1.0.0\n' > /usr/local/etc/xray/vpn-sync-keys; chmod 600 /usr/local/etc/xray/vpn-sync-keys
	have xray 1.0.0; echo "geo 1.0.0" | tee /usr/local/share/xray/geoip.dat > /usr/local/share/xray/geosite.dat; systemctl restart xray.service
	rm -f /run/calls; ok "check" "$(vpn-update check)" "UPDATE	xray	Xray	1.0.0	2.0.0	1	urgent"
	: > /run/calls; vpn-update check >/dev/null; ok "GitHub is asked every 6 hours" "$(grep -c curl /run/calls)" 0; vpn-update check --now >/dev/null; ok "or when told to" "$(grep -c curl /run/calls)" 1
	: > /run/calls; ok "status needs no network" "$(vpn-update status | sed -E 's/^UPTIME.*/UPTIME/; s/^MEMORY\t[0-9]+\t[0-9]+$/MEMORY/' | paste -sd' '),$(grep -c curl /run/calls)" "REBOOT	0 SECURITY	2 UPTIME TOOLS	$VER MEMORY UPDATE	xray	Xray	1.0.0	2.0.0	1	urgent,0"
	V=/usr/local/lib/vpn-sync/VERSION; mv $V /run/v; ok "tools that don't know their version" "$(vpn-update status | grep TOOLS),$(vpn-status | grep UPKEEP | cut -f5)" "TOOLS	-,-"; echo 'x; y' > $V; ok "nor one that isn't" "$(vpn-update status | grep TOOLS)" "TOOLS	-"; mv /run/v $V
	ok "the live view has it" "$(vpn-status | grep UPKEEP)" "UPKEEP	0	2	1	$VER	1"; ok "asking nobody" "$(grep -c curl /run/calls)" 0
	# ---- the system's security updates, now
	touch /run/apt-busy; vpn-update security > $T 2>&1; ok "security updates, while the system installs packages itself" "$?,$(grep -c '^SECURED	0	2$' $T),$(grep -c 'try again in a few minutes' $T),$(left)" 75,1,1,0; rm /run/apt-busy
	touch /run/apt-broken; vpn-update security > $T 2>&1; ok "one that fails: said, with what was installed" "$?,$(grep -E '^(SECURED|REBOOT)' $T | paste -sd' '),$(grep -c 'dpkg returned an error' $T)" "70,SECURED	1	1 REBOOT	0,1"; rm /run/apt-broken
	ok "and the live view has what's left" "$(vpn-status | grep UPKEEP | cut -f3)" 1
	: > /run/apt; touch /run/reboot-required; ok "installed, and it says a restart is due" "$(vpn-update security | paste -sd'|')" "fetching the package lists|installing tzdata|SECURED	1	0|REBOOT	1"; rm /run/reboot-required
	ok "the lists first, then those packages and nothing else, without a question" "$(sed -E 's/-o [^ ]+ //g' /run/apt | paste -sd'|')" "-q update|-s dist-upgrade|-y -q install --only-upgrade tzdata|-s dist-upgrade|-s dist-upgrade"
	ok "nothing waits any more" "$(vpn-update security | paste -sd'|'),$(vpn-update status | grep SECURITY),$(left)" "fetching the package lists|SECURED	0	0|REBOOT	0,SECURITY	0,0"
	ok "nothing after it" "$(vpn-update security now 2>/dev/null; echo $?)" 64
	rm -f /run/apt-done; sed -i '/^LOCAL/d' /var/lib/vpn-sync/upkeep.tsv; vpn-update status >/dev/null
	touch /run/reboot-required; ok "a restart that's due" "$(vpn-status | grep UPKEEP),$(vpn-update status | head -1)" "UPKEEP	1	2	1	$VER	1,REBOOT	1"; rm /run/reboot-required
	touch /run/offline; vpn-update check --now > $T 2>/dev/null; ok "GitHub out of reach: what was known stays" "$?,$(cat $T)" "69,UPDATE	xray	Xray	1.0.0	2.0.0	1	urgent"
	vpn-update apply xray >/dev/null 2>&1; ok "and nothing is updated" "$?,$(ver xray),$(left)" 69,1.0.0,0; rm /run/offline
	# GitHub's API refuses an address that asked too often (a cloud's are shared): the release page says where "latest" leads
	mv /run/rel/xray /run/rel/xray.kept; echo v2.0.0 > /run/latest
	vpn-update check --now > $T 2>/dev/null; ok "the API refuses: the release page is asked" "$?,$(cat $T)" "0,UPDATE	xray	Xray	1.0.0	2.0.0	1	urgent"
	echo 'v2.0.0"; rm -rf /' > /run/latest; vpn-update check --now > $T 2>&1; ok "a name that is no version isn't taken" "$?,$(grep -c 'unexpected release name' $T)" 69,1
	rm /run/latest; vpn-update check --now >/dev/null 2>&1; ok "neither answers: as out of reach" $? 69; mv /run/rel/xray.kept /run/rel/xray
	sed -i 's/^LOCAL.*/LOCAL\t1\t1\t7/' /var/lib/vpn-sync/upkeep.tsv; ok "what was found before the last start doesn't count" "$(vpn-status | grep UPKEEP)" "UPKEEP	0	-	1	$VER	1"
	ok "updates" "$(vpn-update apply xray)" "UPDATED	xray	1.0.0	2.0.0"
	ok "with its files, and nothing left" "$(ver xray),$(cat /usr/local/share/xray/geoip.dat),$(left),$(stat -c %a /usr/local/bin/xray)" "2.0.0,geo 2.0.0,0,755"
	ok "said so everywhere" "$(grep version /usr/local/etc/xray/vpn-sync-keys),$(stat -c %a /usr/local/etc/xray/vpn-sync-keys),$(vpn-status | grep UPKEEP)" "version v2.0.0,600,UPKEEP	0	-	0	$VER	0"
	: > /run/calls; ok "the newest already" "$(vpn-update apply xray),$(grep -c restart /run/calls)" "CURRENT	xray	2.0.0,0"
	release xray 1.9.0; ok "never an older one" "$(vpn-update apply xray),$(vpn-update check --now | cut -f5,6)" "CURRENT	xray	2.0.0,1.9.0	0"
	release xray 2.10.0; ok "2.10 is newer than 2.9" "$(have xray 2.9.0; vpn-update check --now | cut -f6)" 1
	state() { ver xray; cat /usr/local/share/xray/*.dat; cat /run/up/xray.service /run/up/xray.service.ports; ver sing-box 2>/dev/null; cat /run/up/vpnsync-* 2>/dev/null; }
	back() { # back TEXT: the update fails and all is as it was
		local a r; a=$(state); vpn-update apply "${2:-xray}" > $T 2>&1; r=$?
		ok "$1" "$r,$([[ "$a" == "$(state)" ]] && echo same),$(left)" 70,same,0; [[ "$r" == 70 ]] || cat $T; }
	have xray 2.0.0; systemctl restart xray.service
	release xray 3.0.0; back "a new one that crashes is put back"; ok "and the old one runs" "$(grep -c 'Reality runs again' $T)" 1
	release xray 4.0.0; back "one that doesn't listen too"
	release xray 5.0.0; back "and one that dies a moment later"
	release xray 6.0.0; sed -i 's/"vless"/"vless", "x": "nogood-6.0.0"/' /usr/local/etc/xray/config.json; : > /run/calls; back "settings it doesn't take: nothing is touched"; ok "not even restarted" "$(grep -c restart /run/calls)" 0
	sed -i 's/, "x": "nogood-6.0.0"//' /usr/local/etc/xray/config.json
	release xray 7.0.0; printf 'junk' > /run/junk; (cd /run && cp junk xray && rm -f dl/$XA && zip -q dl/$XA xray); echo "SHA2-256= $(sha256sum < /run/dl/$XA | cut -d' ' -f1)" > /run/dl/$XA.dgst; back "a program that isn't one"
	release xray 7.0.0; echo "SHA2-256= 00" > /run/dl/$XA.dgst; a=$(state); vpn-update apply xray >/dev/null 2>&1; ok "a wrong checksum" "$?,$([[ "$a" == "$(state)" ]] && echo same),$(left)" 69,same,0
	release xray 7.0.0; echo 'case $u in xray*) kill -TERM $(cat /run/pid) 2>/dev/null; rm -f /run/pid ;; esac' > /run/hook; a=$(state)
	bash -c 'echo $$ > /run/pid; exec vpn-update apply xray' >/dev/null 2>&1; ok "stopped half way: put back" "$?,$([[ "$a" == "$(state)" ]] && echo same),$(left)" 130,same,0
	echo 'case $u in xray*) kill -HUP $(cat /run/pid); ;; esac' > /run/hook
	bash -c 'echo $$ > /run/pid; exec vpn-update apply xray' 2>&1 | true; /bin/sleep 3; rm /run/hook; ok "with the caller gone it finishes" "$(ver xray),$(left)" 7.0.0,0
	release xray 8.0.0; cp /usr/local/bin/xray /run/seven; ln /run/seven /usr/local/bin/xray.vpnsync-old 2>/dev/null || cp /run/seven /usr/local/bin/xray.vpnsync-old; have xray 3.3.3
	ok "one cut off by a power cut starts over" "$(vpn-update apply xray),$(left)" "UPDATED	xray	7.0.0	8.0.0,0"
	release xray 9.0.0; echo inactive > /run/up/xray.service; rm -f /run/up/*.ports; : > /run/calls
	ok "one that's stopped stays stopped" "$(vpn-update apply xray),$(grep -c restart /run/calls),$(cat /run/up/xray.service)" "UPDATED	xray	8.0.0	9.0.0,0,inactive"
	systemctl restart xray.service
	( flock 9; /bin/sleep 3 ) 9>/run/vpn-sync.lock & /bin/sleep 0.2; release xray 9.1.0; ok "waits for another change" "$(vpn-update apply xray | cut -f1)" UPDATED; wait
	# sing-box, with two add-ons
	have sing-box 1.0.0; touch /etc/vpn-sync/addons/.sing-box
	for i in hysteria2:8444 tuic:8445; do n=${i%:*}; mkdir -p /etc/vpn-sync/addons/$n; echo '{"inbounds":[{"users":[]}]}' > /etc/vpn-sync/addons/$n/config.json; printf 'ID=%s\nNAME="%s"\nPORTS="udp %s"\n' $n $n ${i#*:} > /etc/vpn-sync/addons/$n.conf; echo "ExecStart=/usr/local/bin/sing-box run -c x" > /etc/systemd/system/vpnsync-$n.service; systemctl restart vpnsync-$n.service; done
	ok "both are checked" "$(vpn-update check --now | cut -f2,4,5 | paste -sd' ')" "xray	9.1.0	9.1.0 sing-box	1.0.0	2.0.0"
	echo 'ExecStart=/usr/local/bin/lego' > /etc/systemd/system/vpnsync-sub.service; : > /run/calls
	ok "all" "$(vpn-update apply all | paste -sd' '),$(grep -c '^restart vpnsync' /run/calls)" "CURRENT	xray	9.1.0 UPDATED	sing-box	1.0.0	2.0.0,2"
	release sing-box 5.0.0; back "the second add-on doesn't come up: both are back" sing-box; ok "said which" "$(grep -c 'tuic doesn.t run with sing-box 5.0.0' $T),$(grep -c 'runs again' $T)" 1,2
	release sing-box 6.0.0; echo '{"x": "nogood-6.0.0"}' > /etc/vpn-sync/addons/tuic/config.json; back "settings of one it doesn't take" sing-box; echo '{}' > /etc/vpn-sync/addons/tuic/config.json
	echo failed > /run/up/vpnsync-tuic.service; rm -f /run/up/vpnsync-tuic.service.ports; ok "one that didn't run before doesn't stop it" "$(vpn-update apply sing-box 2>/dev/null | tail -1)" "UPDATED	sing-box	2.0.0	6.0.0"
	release xray 3.0.0; release sing-box 6.1.0; have xray 2.0.0; systemctl restart xray.service; vpn-update apply all > $T 2>/dev/null; ok "all: one that fails doesn't stop the other" "$?,$(cat $T)" "70,UPDATED	sing-box	6.0.0	6.1.0"
	rm -rf /etc/vpn-sync/addons/* /etc/vpn-sync/addons/.sing-box; ok "what's gone isn't counted" "$(vpn-status | grep UPKEEP | cut -f4),$(vpn-update check | grep -c sing)" 1,0
	vpn-update apply nothing 2>/dev/null; ok "usage" $? 64

	# ---- what's installed, by the same download
	vpn-reality uninstall >/dev/null 2>&1; rm -f /usr/local/etc/xray/*
	cat > /run/x25519 <<'X'
x25519) echo "PrivateKey: p"; echo "Password (PublicKey): q" ;;
X
	release xray 2.0.0; d=$(mktemp -d); fake xray 2.0.0 | sed 's/^case "$1" in/case "$1" in x25519) echo "PrivateKey: p"; echo "Password (PublicKey): q" ;;/' > $d/xray; chmod 755 $d/xray; rm /run/dl/$XA; (cd $d && zip -q /run/dl/$XA xray); echo "SHA2-256= $(sha256sum < /run/dl/$XA | cut -d' ' -f1)" > /run/dl/$XA.dgst
	rm -f /run/up/*; vpn-reality install > $T 2>&1; ok "Reality installs with it" "$?,$(ver xray),$(grep version /usr/local/etc/xray/vpn-sync-keys)" "0,2.0.0,version v2.0.0"; ok "on TCP 443, which is free" "$(grep '^port' /usr/local/etc/xray/vpn-sync-keys)" "port 443"
	. $L/common.sh; . $L/singbox.sh; rm -f /usr/local/bin/sing-box; ok "and sing-box" "$(sb_install),$(ver sing-box)" "installed sing-box v6.1.0,6.1.0"; rm -f /usr/local/bin/sing-box /etc/vpn-sync/addons/.sing-box
	# GitHub's API refuses: the release's page lists the files and the SHA-256 recorded for each
	echo v6.2.0 > /run/latest-sb
	printf '<a href="/SagerNet/sing-box/releases/download/v6.2.0/sing-box-6.2.0-linux-arm64.tar.gz" rel="nofollow">\n<clipboard-copy aria-label="Copy to clipboard digest for sing-box-6.2.0-linux-arm64.tar.gz" type="button" value="sha256:%064d">\n<a href="/SagerNet/sing-box/releases/download/v6.2.0/notes.txt">\n<a href="/other/one/releases/download/v6.2.0/not-ours.tar.gz">\n' 7 > /run/page
	ok "the release's page, read" "$(gh_release_page SagerNet/sing-box | python3 -c 'import json,sys; r=json.load(sys.stdin); print(r["tag_name"], *["%s|%s|%s" % (a["name"], a["digest"], a["browser_download_url"]) for a in r["assets"]])')" \
		"v6.2.0 sing-box-6.2.0-linux-arm64.tar.gz|sha256:$(printf %064d 7)|https://github.com/SagerNet/sing-box/releases/download/v6.2.0/sing-box-6.2.0-linux-arm64.tar.gz notes.txt|None|https://github.com/SagerNet/sing-box/releases/download/v6.2.0/notes.txt"
	echo 'v6.2.0/../x' > /run/latest-sb; ok "a name that is no version isn't followed" "$(gh_release_page SagerNet/sing-box; echo $?)" 1
	echo v6.2.0 > /run/latest-sb; echo '<p>nothing here</p>' > /run/page; ok "a page with no files is no answer" "$(gh_release_page SagerNet/sing-box; echo $?)" 1; rm -f /run/latest-sb /run/page

	# ---- vpn-rekey
	touch $P/openvpn-install.sh $P/wireguard-install.sh
	printf '# ENDPOINT 203.0.113.9\n[Interface]\nAddress = 10.7.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
	printf 'port 1194\nproto udp\nserver 10.8.0.0 255.255.255.0\n' > $O/server.conf; printf 'remote 203.0.113.9 1194\n' > $O/client-common.txt
	printf 'V\t33\t\t01\tunknown\t/CN=server\n' > $PKI/index.txt; echo '#!/bin/sh' | bin wg
	cat > $L/nyr-addclient.exp <<'X'
#!/bin/bash
case "$1" in *openvpn*) [ -e /run/no-add-ovpn ] && exit 2
	s=$RANDOM$RANDOM; printf 'V\t33\t\t%s\tunknown\t/CN=%s\n' $s "$2" >> /etc/openvpn/server/easy-rsa/pki/index.txt; printf 'remote 203.0.113.9 1194\n# %s\n' $s > "/root/vpn-setup/$2.ovpn" ;;
	*) [ -e /run/no-add-wg ] && exit 2
	n=$(grep -c AllowedIPs /etc/wireguard/wg0.conf); printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P%s\nAllowedIPs = 10.7.0.%s/32\n# END_PEER %s\n' "$2" $RANDOM$RANDOM $((n + 2)) "$2" >> /etc/wireguard/wg0.conf
	printf '[Peer]\nEndpoint = 203.0.113.9:51820\n# %s\n' $RANDOM > "/root/vpn-setup/$2.conf" ;;
esac
X
	cat > $L/nyr-remove.exp <<'X'
#!/bin/bash
[ -e /run/pid ] && { kill -HUP $(cat /run/pid); kill -TERM $(cat /run/pid); rm /run/pid; }
case "$1" in *openvpn*) [ -e /run/no-rm-ovpn ] && exit 2
	n="$2" awk -F'\t' -v OFS='\t' '$NF == "/CN=" ENVIRON["n"] {$1="R"} {print}' /etc/openvpn/server/easy-rsa/pki/index.txt > /run/i; cat /run/i > /etc/openvpn/server/easy-rsa/pki/index.txt ;;
	*) [ -e /run/no-rm-wg ] && exit 2
	sed -i "/^# BEGIN_PEER $2\$/,/^# END_PEER $2\$/d" /etc/wireguard/wg0.conf ;;
esac
X
	chmod +x $L/*.exp; vpn-add-client phone other >/dev/null; U=/var/lib/vpn-sync/usage
	vpn-usage limit phone --daily 1GB --action pause >/dev/null; vpn-usage expire phone 2099-01-01 >/dev/null; printf 'phone\t5\t6\n' >> $U/day-"$(date +%F)".tsv
	for f in people labels caps; do printf 'phone\tx\nother\ty\n' > $U/$f.tsv; done
	set_() { cat $U/{limits,expiry,paused,people,labels,caps}.tsv | sort; vpn-usage report | grep -E '^(USAGE|LIMIT|EXPIRY|PAUSED)	'; }
	cert() { awk -F'\t' -v n="/CN=$1" '$NF==n {print $1}' $PKI/index.txt | paste -sd ''; }
	key() { cat "$P/$1.ovpn" "$P/$1.conf" "$P/reality/$1.txt" 2>/dev/null | sha256sum; }
	others() { key other; grep -A3 'PEER other' /etc/wireguard/wg0.conf | head -4; cert other; }
	a=$(set_) k=$(key phone) w=$(grep -A2 'PEER phone' /etc/wireguard/wg0.conf | grep Pub) c=$(others) l=$(cat $P/reality/phone.txt)
	vpn-rekey phone > $T 2>&1; ok "rekey" "$?,$(tail -1 $T),$(grep -cE '^(REMOVED|ADDED)' $T)" "0,REKEYED=phone,0"
	ok "new keys everywhere" "$(cert phone),$([[ "$k" != "$(key phone)" ]] && echo new),$(grep -cF "$w" /etc/wireguard/wg0.conf),$([[ "$l" != "$(cat $P/reality/phone.txt)" ]] && echo new),$(grep -c "$(cut -d/ -f3 <<< "$l" | cut -d@ -f1)" /usr/local/etc/xray/config.json)" RV,new,0,new,0
	ok "its settings and usage stay" "$([[ "$a" == "$(set_)" ]] && echo same)" same
	ok "nobody else's keys change" "$([[ "$c" == "$(others)" ]] && echo same)" same
	# on the stronger disguise, and out through a second server: the first stays, the second is said
	mkdir -p /etc/vpn-sync/addons/amneziawg /etc/vpn-sync/relay; touch /etc/vpn-sync/addons/amneziawg/config2.json; mv /usr/local/sbin/vpn-addon /run/vpn-addon.x
	printf '#!/bin/sh\n[ "$1" = strong ] || exec bash /run/vpn-addon.x "$@"\necho "$*" >> /run/strong; printf "STRONG\\t51831\\nDEVICE\\tphone\\tstronger\\t0\\t0\\t0\\n"\n' > /usr/local/sbin/vpn-addon; chmod +x /usr/local/sbin/vpn-addon
	printf 'Frankfurt\t203.0.113.7\t51820\t51841\n' > /etc/vpn-sync/relay/out.tsv; printf 'phone\tFrankfurt\n' > /etc/vpn-sync/relay/first.tsv
	vpn-rekey phone > $T 2>&1; ok "new keys: the stronger disguise stays, and it still goes on to the other server" "$?,$(tail -1 /run/strong),$(vpn-relay status | grep ^FIRST | tr '\t' ' ')" "0,strong use phone,FIRST phone Frankfurt"
	mv /run/vpn-addon.x /usr/local/sbin/vpn-addon; rm -rf /etc/vpn-sync/addons/amneziawg /etc/vpn-sync/relay
	vpn-usage pause phone >/dev/null; l=$(cat $P/reality/phone.txt); vpn-rekey phone > $T 2>&1; ok "one that's paused" "$?,$(vpn-usage report | grep -c '^PAUSED	phone	manual')" 0,1
	ok "stays off Reality too" "$(grep -c '"phone"' /usr/local/etc/xray/config.json),$(grep -c '"email": "phone"' /usr/local/etc/xray/vpn-sync-held),$([[ "$l" != "$(cat $P/reality/phone.txt)" ]] && echo new)" 0,1,new
	vpn-usage resume phone >/dev/null; ok "until it's resumed" "$(grep -c '"phone"' /usr/local/etc/xray/config.json)" 1
	( flock 8; flock 9; /bin/sleep 2 ) 8>$U/.held.lock 9>$U/.lock & ok "doesn't hang on vpn-usage" "$(timeout 30 vpn-rekey phone 2>/dev/null | tail -1)" REKEYED=phone; wait
	a=$(set_)
	install -d /etc/vpn-sync/sub/peers/usa; echo 'vless://x' > /etc/vpn-sync/sub/peers/usa/phone.txt; vpn-rekey phone > $T 2>&1
	ok "it says which other servers' links its subscription lost" "$?,$(grep -c 'no longer has its links from usa. Its old keys still work there' $T)" 0,1; rm -rf /etc/vpn-sync/sub
	vpn-rekey nobody 2>/dev/null; ok "no such device" $? 66; vpn-rekey 'a.b' 2>/dev/null; ok "a bad name" $? 64
	k=$(key phone); mv /run/ip /run/ip2; echo x > /run/ip; vpn-rekey phone >/dev/null 2>&1; ok "no public IP: nothing is touched" "$?,$([[ "$k" == "$(key phone)" ]] && echo same)" 69,same; mv /run/ip2 /run/ip
	touch /run/no-rm-ovpn; vpn-rekey phone > $T 2>&1; ok "revoking fails: the old one works on" "$?,$([[ "$k" == "$(key phone)" ]] && echo same),$(grep -c 'old profile still works' $T)" 70,same,2; rm /run/no-rm-ovpn
	touch /run/no-rm-wg; vpn-rekey phone > $T 2>&1; ok "half of it is off: it says which" "$?,$(grep -c 'OpenVPN: its old profile no longer' $T),$(grep -c 'WireGuard: its old profile still' $T),$(grep -c REKEYED $T)" 70,1,1,0; rm /run/no-rm-wg
	vpn-rekey phone > $T 2>&1; ok "again: it goes on" "$(tail -1 $T)" REKEYED=phone
	touch /run/no-add-wg; vpn-rekey phone > $T 2>&1; ok "adding fails half way" "$?,$(grep -c 'OpenVPN: it has a new' $T),$(grep -c 'WireGuard: it has none' $T),$([[ "$a" == "$(set_)" ]] && echo same)" 70,1,1,same; rm /run/no-add-wg
	vpn-rekey phone > $T 2>&1; ok "again: it goes on" "$(tail -1 $T),$([[ "$a" == "$(set_)" ]] && echo same)" REKEYED=phone,same
	vpn-usage pause phone >/dev/null; a=$(set_); touch /run/no-add-ovpn; vpn-rekey phone > $T 2>&1; ok "adding fails at once: what to do" "$?,$(grep -c 'vpn-add-client phone' $T),$([[ "$a" == "$(set_)" ]] && echo same),$(cert phone | grep -c V)" 70,1,same,0; rm /run/no-add-ovpn
	vpn-usage collect; vpn-add-client phone >/dev/null; ok "added again it has its settings, and its pause" "$([[ "$a" == "$(set_)" ]] && echo same),$(grep -c '"phone"' /usr/local/etc/xray/config.json),$(grep -c '"email": "phone"' /usr/local/etc/xray/vpn-sync-held)" same,0,1
	vpn-usage resume phone >/dev/null; a=$(set_); ok "and comes back" "$(grep -c '"phone"' /usr/local/etc/xray/config.json)" 1
	k=$(key phone); bash -c 'echo $$ > /run/pid; exec vpn-rekey phone' 2>&1 | true; /bin/sleep 4; ok "with the caller gone it finishes" "$([[ "$k" != "$(key phone)" ]] && echo new),$(cert phone | tail -c2),$(grep -c 'PEER phone' /etc/wireguard/wg0.conf),$(ls /run/pid 2>/dev/null)" new,V,2,
	printf 'CLIENT_LIST,phone,1.2.3.4:5,10.8.0.2,,1,2,x,1,UNDEF,0,0\nEND\n' > /run/openvpn-server/status-server.log; : > /run/calls; vpn-rekey phone >/dev/null 2>&1; ok "its OpenVPN connection ends" "$(grep -c 'restart openvpn-server@server.service' /run/calls)" 1
	vpn-remove-client phone >/dev/null; ok "a plain removal still forgets" "$(vpn-usage report | grep -cE '^(LIMIT|EXPIRY|PAUSED)	phone')" 0
	vpn-remove-client --keep-settings 2>/dev/null; ok "usage" $? 64

	# ---- an add-on installed while a device is paused, and SSH's second port in the ports
	vpn-usage pause other >/dev/null; echo '{"inbounds":[{"users":[]}]}' > /run/s.json; link_users /run/s.json /run/s.held singbox '{"name": n, "password": "x"}' add other new >/dev/null
	ok "a paused device is added paused" "$(grep -c '"new"' /run/s.json),$(grep -c '"other"' /run/s.json),$(grep -c '"other"' /run/s.held)" 1,0,2
	mkdir -p /etc/vpn-sync/ssh; echo 8447 > /etc/vpn-sync/ssh/port; ok "the second SSH port" "$(vpn-status | grep ssh2),$(port_owner tcp 8447),$(vpn-ssh-port status)" "PORT	ssh2	tcp	8447,SSH's second port,SSHPORT	on	8447"
	rm -r /etc/vpn-sync/ssh; ok "or none" "$(vpn-status | grep -c ssh2),$(port_owner tcp 8447)" 0,
	mkdir -p /etc/vpn-sync/addons/hysteria2; echo 20000-20199 > /etc/vpn-sync/addons/hysteria2/hop
	ok "Hysteria2's hop range is taken" "$(port_owner udp 20100),$(port_owner udp 20200),$(port_owner tcp 20100)" "Hysteria2's port hopping,,"
	rm -r /etc/vpn-sync/addons/hysteria2
	done_
fi

# ------------------------------------------------------------------ real releases and installers
if [[ $mode == --real-inside ]]; then
	rm -f /run/nologin; mkdir -p /dev/net; [[ -c /dev/net/tun ]] || mknod /dev/net/tun c 10 200
	# (nobody outside is asked for this machine's address)
	bin curl <<'X'
#!/bin/bash
case "$*" in *checkip*|*ipify*|*no-ip*) echo 203.0.113.9 ;; *) exec /usr/bin/curl "$@" ;; esac
X
	( cd /repo/server && bash install.sh --public-ip 203.0.113.9 --openvpn-proto udp --openvpn-port 1194 --wireguard-port 51820 --client phone --reality ) > /run/setup 2>&1
	ok "install.sh" "$?,$(tail -1 /run/setup)" 0,SETUP_OK; [[ $fails -eq 0 ]] || tail -20 /run/setup
	ok "the daily look is on" "$(systemctl is-enabled vpn-upkeep.timer),$(systemctl is-active vpn-upkeep.timer)" enabled,active
	for _ in $(seq 60); do [[ "$(systemctl is-active vpn-upkeep.service)" == inactive ]] && break; sleep 1; done
	ok "and has looked" "$(grep -c '^UPDATE	xray	Xray	[0-9.]*	[0-9.]*	0' /var/lib/vpn-sync/upkeep.tsv)" 1
	echo "     $(vpn-update status | paste -sd' ')"; echo "     openvpn $(systemctl is-active openvpn-server@server), wireguard $(systemctl is-active wg-quick@wg0), xray $(systemctl is-active xray)"
	. /usr/local/lib/vpn-sync/common.sh

	# ---- vpn-update: an older Xray and sing-box, really updated
	new=$(gh_latest XTLS/Xray-core); case "$(uname -m)" in x86_64) XA=Xray-linux-64.zip SA=amd64 ;; *) XA=Xray-linux-arm64-v8a.zip SA=arm64 ;; esac
	w=$(mktemp -d); curl -fsSL -o $w/x.zip https://github.com/XTLS/Xray-core/releases/download/v25.3.6/$XA; unzip -q $w/x.zip -d $w/x
	systemctl stop xray; cp $w/x/xray /usr/local/bin/xray; cp $w/x/geo*.dat /usr/local/share/xray/; systemctl start xray; sleep 2
	ok "an older one runs" "$(xray version | awk 'NR==1 {print $2}'),$(ss -Hltn 'sport = :443' | wc -l)" 25.3.6,1
	ok "updates to the newest" "$(vpn-update apply xray)" "UPDATED	xray	25.3.6	${new#v}"
	ok "it runs and listens" "$(xray version | awk 'NR==1 {print $2}'),$(systemctl is-active xray),$(ss -Hltn 'sport = :443' | wc -l),$(find /usr/local /var/tmp -name '*vpnsync-*' -o -name 'vpn-update.*' | grep -vc systemd)" "${new#v},active,1,0"
	vpn-addon install hysteria2 >/dev/null 2>&1; vpn-addon install shadowsocks >/dev/null 2>&1; snew=$(gh_latest SagerNet/sing-box)
	curl -fsSL -o $w/s.tgz https://github.com/SagerNet/sing-box/releases/download/v1.12.0/sing-box-1.12.0-linux-$SA.tar.gz; tar xzf $w/s.tgz -C $w
	systemctl stop vpnsync-hysteria2 vpnsync-shadowsocks; cp $w/sing-box-*/sing-box /usr/local/bin/sing-box; systemctl start vpnsync-hysteria2 vpnsync-shadowsocks; sleep 2
	ok "sing-box too" "$(vpn-update apply all | paste -sd' ')" "CURRENT	xray	${new#v} UPDATED	sing-box	1.12.0	${snew#v}"
	ok "both add-ons listen" "$(ss -Hlun 'sport = :8444' | wc -l),$(ss -Hltn 'sport = :8388' | wc -l),$(systemctl is-active vpnsync-hysteria2 vpnsync-shadowsocks | paste -sd' ')" "1,1,active active"
	# a newest one that dies: with the real services
	cp /usr/local/bin/xray /run/good; cp /usr/local/bin/xray $w/keep
	mkdir $w/bad; printf '#!/bin/bash\ncase "$1" in version) echo "Xray 99.0.0 x" ;; run) [ "$2" = -test ] && exit 0; exit 1 ;; esac\n' > $w/bad/xray; chmod 755 $w/bad/xray
	cat > /usr/local/lib/vpn-sync/common.sh.add <<X
gh_latest() { echo v99.0.0; }
xray_download() { mkdir "\$1/x"; cp $w/bad/xray "\$1/x/xray"; echo v99.0.0; }
X
	cp /usr/local/lib/vpn-sync/common.sh /run/common.sh; cat /usr/local/lib/vpn-sync/common.sh.add >> /usr/local/lib/vpn-sync/common.sh
	vpn-update apply xray > /run/o 2>&1; ok "one that dies is put back" "$?,$(cmp /usr/local/bin/xray /run/good && echo same),$(systemctl is-active xray),$(ss -Hltn 'sport = :443' | wc -l),$(grep -c 'runs again' /run/o)" 70,same,active,1,1
	printf '#!/bin/bash\ncase "$1" in version) echo "Xray 99.0.0 x" ;; run) [ "$2" = -test ] && exit 0; exec sleep 1000 ;; esac\n' > $w/bad/xray
	vpn-update apply xray > /run/o 2>&1; ok "one that doesn't listen too" "$?,$(cmp /usr/local/bin/xray /run/good && echo same),$(ss -Hltn 'sport = :443' | wc -l),$(grep -c 'runs again' /run/o)" 70,same,1,1
	cp /run/common.sh /usr/local/lib/vpn-sync/common.sh

	# ---- vpn-rekey with the real installers
	P=$(. /etc/vpn-sync.conf; echo "$OVPN_DIR"); PKI=/etc/openvpn/server/easy-rsa/pki; U=/var/lib/vpn-sync/usage
	vpn-add-client other >/dev/null 2>&1; ok "two devices" "$(vpn-export-profiles --list | wc -l)" 2
	vpn-usage limit phone --daily 1GB --monthly 9GB --action pause >/dev/null; vpn-usage expire phone 2099-01-01 >/dev/null; printf 'phone\t5\t6\n' >> $U/day-"$(date +%F)".tsv; vpn-usage collect
	set_() { vpn-usage report | grep -E '^(USAGE|LIMIT|EXPIRY|PAUSED)	' | sort; }
	mkdir /run/old /run/new
	grab() { local d=$1; cp "$P/phone.ovpn" $d/o; cp "$P/phone.conf" $d/w; sed -n '/<cert>/,/<\/cert>/p' $d/o | sed '1d;$d' > $d/crt; sed -n '/<key>/,/<\/key>/p' $d/o | sed '1d;$d' > $d/key; awk '/^PrivateKey/ {print $3}' $d/w | wg pubkey > $d/pub; cat $P/reality/phone.txt > $d/r; cat $P/addons/hysteria2/phone.txt > $d/h; cat $P/addons/shadowsocks/phone.txt > $d/s; }
	takes() { openssl verify -crl_check -CAfile <(cat $PKI/ca.crt /etc/openvpn/server/crl.pem) $1/crt 2>&1 | grep -oE ': OK|certificate revoked' | head -1; }
	wgkeys() { { [[ -d /sys/class/net/wg0 ]] && wg show wg0 peers 2>/dev/null; } || true; }
	others() { sha256sum "$P"/other.* "$P/reality/other.txt" "$P"/addons/*/other.txt; sed -n '/BEGIN_PEER other/,/END_PEER other/p' /etc/wireguard/wg0.conf; }
	live=$([[ -n "$(wgkeys)" ]] && echo 1 || echo 0); echo "     WireGuard is running: $live"
	grab /run/old; a=$(set_); o=$(others); ok "the old certificate is good" "$(takes /run/old)" ": OK"
	vpn-rekey phone > /run/o 2>&1; ok "rekey" "$?,$(tail -1 /run/o)" 0,REKEYED=phone; cat /run/o | sed 's/^/     /'
	grab /run/new
	ok "its old certificate is refused, the new one good" "$(takes /run/old),$(takes /run/new)" "certificate revoked,: OK"
	ok "its old peer is gone, the new one there" "$(grep -cF "$(cat /run/old/pub)" /etc/wireguard/wg0.conf),$(grep -cF "$(cat /run/new/pub)" /etc/wireguard/wg0.conf)" 0,1
	[[ $live == 0 ]] || ok "in the running WireGuard too" "$(wgkeys | grep -cF "$(cat /run/old/pub)"),$(wgkeys | grep -cF "$(cat /run/new/pub)")" 0,1
	for f in r h s; do ok "a new link ($f)" "$(cmp -s /run/old/$f /run/new/$f && echo same || echo new)" new; done
	uid() { cut -d/ -f3 "$1/r" | cut -d@ -f1; }
	ok "only the new ID is on Reality" "$(grep -c "$(uid /run/old)" /usr/local/etc/xray/config.json),$(grep -c "$(uid /run/new)" /usr/local/etc/xray/config.json)" 0,1
	ok "its settings and usage stay" "$([[ "$a" == "$(set_)" ]] && echo same || diff <(echo "$a") <(set_))" same
	ok "nobody else's change" "$([[ "$o" == "$(others)" ]] && echo same)" same
	if [[ "$(systemctl is-active openvpn-server@server)" == active ]]; then
		# a real client with the old profile, then the new one
		at=$(awk '$1=="local" {print $2}' /etc/openvpn/server/server.conf)
		conn() { sed "s/^remote .*/remote ${at:-127.0.0.1} 1194/" $1/o > $1/c.ovpn; timeout 15 openvpn --config $1/c.ovpn --route-noexec --ifconfig-noexec --connect-retry-max 1 --dev tun9 2>&1 | grep -cE 'Initialization Sequence Completed'; }
		ok "OpenVPN refuses the old profile and takes the new one" "$(conn /run/old),$(conn /run/new)" 0,1
	fi
	vpn-usage pause phone >/dev/null; a=$(set_); cp -r /run/new /run/old2; vpn-rekey phone > /run/o 2>&1; rm -r /run/new; mkdir /run/new; grab /run/new
	ok "a paused one stays paused" "$(tail -1 /run/o),$([[ "$a" == "$(set_)" ]] && echo same),$(takes /run/old2),$(takes /run/new),$(grep -c '"phone"' /usr/local/etc/xray/config.json),$(grep -l '"phone"' /etc/vpn-sync/addons/*/config.json | wc -l)" "REKEYED=phone,same,certificate revoked,: OK,0,0"
	ip=$(awk '/^Address/ {print $3}' /run/new/w | cut -d/ -f1); ok "its new address is blocked" "$(iptables -S VPNSYNC-BLOCK | grep -c -- "-s $ip/32")" 1
	vpn-usage resume phone >/dev/null; ok "and comes back when resumed" "$(grep -c "$(uid /run/new)" /usr/local/etc/xray/config.json),$(grep -l '"phone"' /etc/vpn-sync/addons/*/config.json | wc -l)" 1,2

	# ---- failing
	a=$(set_); mv /usr/local/lib/vpn-sync/nyr-addclient.exp /run/add.exp; printf '#!/bin/sh\nexit 3\n' > /usr/local/lib/vpn-sync/nyr-addclient.exp; chmod +x /usr/local/lib/vpn-sync/nyr-addclient.exp
	vpn-rekey phone > /run/o 2>&1; ok "adding fails: it says so, its settings stay" "$?,$(grep -c 'vpn-add-client phone' /run/o),$([[ "$a" == "$(set_)" ]] && echo same),$(takes /run/new)" "70,1,same,certificate revoked"; sed 's/^/     /' /run/o
	mv /run/add.exp /usr/local/lib/vpn-sync/nyr-addclient.exp; vpn-add-client phone > /run/o 2>&1; ok "added again it has them" "$?,$(vpn-usage report | grep -cE '^(LIMIT|EXPIRY)	phone')" 0,2
	rm -r /run/new; mkdir /run/new; grab /run/new; mv $P/wireguard-install.sh /run/wgi; printf 'exit 3\n' > $P/wireguard-install.sh
	vpn-rekey phone > /run/o 2>&1; ok "WireGuard's installer fails: which half is off is said" "$?,$(grep -c 'OpenVPN: its old profile no longer works' /run/o),$(grep -c 'WireGuard: its old profile still works' /run/o),$(takes /run/new)" "70,1,1,certificate revoked"
	mv /run/wgi $P/wireguard-install.sh; vpn-rekey phone > /run/o 2>&1; ok "and again it goes on" "$(tail -1 /run/o),$([[ "$a" == "$(set_)" ]] && echo same)" REKEYED=phone,same
	( vpn-rekey phone 2>&1 & p=$!; sleep 2; kill -HUP $p; kill -TERM $p; wait $p ) | true; for _ in $(seq 60); do pgrep -f vpn-rekey >/dev/null || break; sleep 1; done
	rm -r /run/new; mkdir /run/new; grab /run/new; ok "cut off, it still finishes" "$(takes /run/new),$(grep -cF "$(cat /run/new/pub)" /etc/wireguard/wg0.conf),$(vpn-export-profiles --list | wc -l)" ": OK,1,2"
	done_
fi
