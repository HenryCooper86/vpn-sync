#!/usr/bin/env bash
# fail2ban: bans addresses that keep failing SSH logins (keys only here, so it's noise reduction).
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
case "${1:-}" in
meta) printf 'NAME=fail2ban\nKIND=service\nPORTS=\nUNITS=fail2ban.service\nLINKS=0\nDESC=%s\n' \
	"Bans addresses that keep failing SSH logins for 10 minutes. VPN Sync's own connections use keys and aren't affected." ;;
install)
	require_root
	mkdir -p "$ADDON_DIR/fail2ban"; chmod 700 "$ADDON_DIR/fail2ban"
	command -v fail2ban-client >/dev/null && touch "$ADDON_DIR/fail2ban/was-installed"
	epel
	pkg_install fail2ban
	# it reads the journal: Debian 12 and later have no auth.log
	if command -v apt-get >/dev/null; then pkg_install python3-systemd; else pkg_install fail2ban-systemd; fi
	ports=$(sshd -T 2>/dev/null | awk '$1=="port" {p = p (p ? "," : "") $2} END {print p ? p : "ssh"}')
	cat > /etc/fail2ban/jail.d/vpn-sync.local <<J
[sshd]
enabled = true
backend = systemd
journalmatch = _SYSTEMD_UNIT=ssh.service + _SYSTEMD_UNIT=sshd.service + _COMM=sshd + _COMM=sshd-session
port = $ports
maxretry = 6
findtime = 10m
bantime = 10m
J
	systemctl enable fail2ban >/dev/null 2>&1 || true
	systemctl restart fail2ban || true
	ok=0
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		if systemctl is-active --quiet fail2ban && fail2ban-client status sshd >/dev/null 2>&1; then ok=1; break; fi
		sleep 1
	done
	[[ $ok -eq 1 ]] || { journalctl -u fail2ban -n 5 --no-pager >&2 || true; echo "fail2ban didn't start" >&2; exit 1; }
	echo "fail2ban watches SSH (port $ports)" ;;
uninstall)
	require_root
	rm -f /etc/fail2ban/jail.d/vpn-sync.local
	if [[ -f "$ADDON_DIR/fail2ban/was-installed" ]]; then
		systemctl restart fail2ban >/dev/null 2>&1 || true; echo "fail2ban was there before: kept, without VPN Sync's settings"
	else
		systemctl disable --now fail2ban >/dev/null 2>&1 || true
		if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq fail2ban >/dev/null || true; else dnf remove -y -q fail2ban >/dev/null || true; fi
		echo "fail2ban removed"
	fi
	rm -rf "$ADDON_DIR/fail2ban" ;;
info) require_root; echo "BANNED=$(fail2ban-client status sshd 2>/dev/null | awk -F: '/Currently banned/ {gsub(/[ \t]/, "", $2); print $2}')" ;;
users|profiles) ;;
esac
