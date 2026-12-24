#!/bin/bash
# vpnsync-home: keeps this computer connected to a VPN Sync server, so that what its owner shares of this home can be
# reached through the VPN. Made by the server's vpn-home.   sudo vpnsync-home status | remove
set -u
IF=vpnsync-home SERVER=@SERVER@
lan() { # this home's network, as address/bits
	local d; d=$(ip -4 route show default | awk '{ for (i=1; i<NF; i++) if ($i=="dev" && $(i+1)!="vpnsync-home") { print $(i+1); exit } }')
	[ -n "$d" ] && ip -4 -o addr show dev "$d" scope global | awk '{ print $4; exit }'
}
open_up() {
	sysctl -qw net.ipv4.ip_forward=1
	# (Docker closes FORWARD: iptables, where it's there, is asked first)
	if command -v iptables >/dev/null; then
		iptables -w 5 -I FORWARD -i $IF -j ACCEPT; iptables -w 5 -I FORWARD -o $IF -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
		iptables -w 5 -t nat -I POSTROUTING -s $SERVER ! -o $IF -j MASQUERADE
	else
		nft -f - <<< "table ip vpnsync_home { chain out { type nat hook postrouting priority 90; policy accept; ip saddr $SERVER oifname != \"$IF\" masquerade; }; }"
	fi
}
close_up() {
	if command -v iptables >/dev/null; then
		iptables -w 5 -D FORWARD -i $IF -j ACCEPT; iptables -w 5 -D FORWARD -o $IF -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
		iptables -w 5 -t nat -D POSTROUTING -s $SERVER ! -o $IF -j MASQUERADE
	fi 2>/dev/null
	if command -v nft >/dev/null; then nft delete table ip vpnsync_home 2>/dev/null; fi
	return 0
}
case "${1:-}" in
up) close_up; open_up ;;
down) close_up ;;
tell) # every minute: where this is, and the connection again when it's gone (the server's address may be another one)
	at=$(wg show $IF latest-handshakes 2>/dev/null | awk '{ print $2; exit }')
	if [ -z "$at" ] || { [ "$at" -lt $(($(date +%s) - 300)) ] && [ "$(($(cut -d. -f1 /proc/uptime) / 60 % 5))" = 0 ]; }; then systemctl restart wg-quick@$IF.service; sleep 2; fi
	l=$(lan); [ -z "$l" ] || { printf 'HOME1 %s %s\n' "$l" "$(uname -n | cut -d. -f1)" > /dev/udp/$SERVER/5186; } 2>/dev/null ;;
status) wg show $IF; echo "home network: $(lan)" ;;
remove)
	systemctl disable --now vpnsync-home.timer wg-quick@$IF.service >/dev/null 2>&1
	rm -f /etc/wireguard/vpnsync-home.conf /etc/systemd/system/vpnsync-home.service /etc/systemd/system/vpnsync-home.timer /usr/local/sbin/vpnsync-home
	systemctl daemon-reload; echo "This computer is no longer connected to the VPN server." ;;
*) # set up
	[ "$(id -u)" = 0 ] || { echo "Run this with sudo." >&2; exit 1; }
	[ -d /run/systemd/system ] || { echo "This needs a Linux with systemd, such as Raspberry Pi OS, Debian, Ubuntu or Fedora." >&2; exit 1; }
	if ! command -v wg-quick >/dev/null; then
		echo "Installing WireGuard…"
		if command -v apt-get >/dev/null; then export DEBIAN_FRONTEND=noninteractive; apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq wireguard-tools nftables >/dev/null 2>&1
		elif command -v dnf >/dev/null; then dnf install -y -q wireguard-tools nftables >/dev/null 2>&1 || { dnf install -y -q epel-release; dnf install -y -q wireguard-tools nftables; } >/dev/null 2>&1
		elif command -v pacman >/dev/null; then pacman -Sy --noconfirm wireguard-tools nftables >/dev/null 2>&1
		elif command -v zypper >/dev/null; then zypper -nq install wireguard-tools nftables >/dev/null 2>&1; fi
		command -v wg-quick >/dev/null || { echo "Couldn't install WireGuard. Install the package wireguard-tools, then run this again." >&2; exit 1; }
	fi
	command -v iptables >/dev/null || command -v nft >/dev/null || { echo "Install the package nftables, then run this again." >&2; exit 1; }
	umask 077; mkdir -p /etc/wireguard /usr/local/sbin
	cat > /etc/wireguard/vpnsync-home.conf <<'CONF_END'
@CONF@
PostUp = /usr/local/sbin/vpnsync-home up
PostDown = /usr/local/sbin/vpnsync-home down
@PEER@
CONF_END
	umask 022
	cat > /usr/local/sbin/vpnsync-home <<'SELF_END'
@SELF@
SELF_END
	chmod 755 /usr/local/sbin/vpnsync-home
	printf '[Unit]\nDescription=VPN Sync: home stays connected\nAfter=network-online.target\n[Service]\nType=oneshot\nExecStart=/usr/local/sbin/vpnsync-home tell\n' > /etc/systemd/system/vpnsync-home.service
	printf '[Unit]\nDescription=VPN Sync: home stays connected\n[Timer]\nOnBootSec=20s\nOnUnitActiveSec=60s\n[Install]\nWantedBy=timers.target\n' > /etc/systemd/system/vpnsync-home.timer
	systemctl daemon-reload
	systemctl enable wg-quick@$IF.service >/dev/null 2>&1; systemctl restart wg-quick@$IF.service || { echo "WireGuard didn't start: journalctl -u wg-quick@$IF" >&2; exit 1; }
	systemctl enable --now vpnsync-home.timer >/dev/null 2>&1; /usr/local/sbin/vpnsync-home tell
	for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(wg show $IF latest-handshakes | awk '{ print $2; exit }')" = 0 ] || { echo "Connected. Go on in VPN Sync."; exit 0; }; sleep 1; done
	echo "Set up, but the server hasn't answered yet. It keeps trying by itself." ;;
esac
