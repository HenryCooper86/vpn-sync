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
	if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fail2ban >/dev/null
	else dnf install -y -q epel-release >/dev/null 2>&1 || true; dnf install -y -q fail2ban >/dev/null; fi
	cat > /etc/fail2ban/jail.d/vpn-sync.local <<'J'
[sshd]
enabled = true
maxretry = 6
findtime = 10m
bantime = 10m
J
	systemctl enable --now fail2ban >/dev/null 2>&1; systemctl restart fail2ban
	echo "fail2ban watches SSH" ;;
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
