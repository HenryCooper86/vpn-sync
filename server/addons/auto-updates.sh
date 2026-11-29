#!/usr/bin/env bash
# Automatic security updates (unattended-upgrades / dnf-automatic). No automatic reboots.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
unit() { command -v apt-get >/dev/null && echo apt-daily-upgrade.timer || echo dnf-automatic-install.timer; }
case "${1:-}" in
meta) printf 'NAME=Security updates\nKIND=service\nPORTS=\nUNITS=%s\nLINKS=0\nDESC=%s\n' "$(unit)" \
	"Installs security updates every day on its own. The server isn't rebooted; VPN Sync's Reboot does that when you choose." ;;
install)
	require_root
	mkdir -p "$ADDON_DIR/auto-updates"; chmod 700 "$ADDON_DIR/auto-updates"
	[[ -f /etc/apt/apt.conf.d/20auto-upgrades ]] && cp -p /etc/apt/apt.conf.d/20auto-upgrades "$ADDON_DIR/auto-updates/20auto-upgrades.before"
	systemctl is-enabled "$(unit)" >/dev/null 2>&1 && touch "$ADDON_DIR/auto-updates/timer-was-on"
	if command -v apt-get >/dev/null; then
		DEBIAN_FRONTEND=noninteractive apt-get install -y -qq unattended-upgrades >/dev/null
		printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades
		printf 'Unattended-Upgrade::Automatic-Reboot "false";\n' > /etc/apt/apt.conf.d/52vpn-sync-no-reboot
	else
		dnf install -y -q dnf-automatic >/dev/null
		sed -i 's/^upgrade_type.*/upgrade_type = security/; s/^apply_updates.*/apply_updates = yes/' /etc/dnf/automatic.conf
	fi
	systemctl enable --now "$(unit)" >/dev/null 2>&1
	echo "security updates install daily" ;;
uninstall)
	require_root
	# back to how it was before (Ubuntu usually has them on already)
	b="$ADDON_DIR/auto-updates"
	if command -v apt-get >/dev/null; then
		rm -f /etc/apt/apt.conf.d/52vpn-sync-no-reboot
		if [[ -f "$b/20auto-upgrades.before" ]]; then cp -p "$b/20auto-upgrades.before" /etc/apt/apt.conf.d/20auto-upgrades; else rm -f /etc/apt/apt.conf.d/20auto-upgrades; fi
	fi
	[[ -f "$b/timer-was-on" ]] || systemctl disable --now "$(unit)" >/dev/null 2>&1 || true
	rm -rf "$b"
	echo "automatic updates are back to how they were before" ;;
info) require_root; echo "LAST=$(ls -t /var/log/unattended-upgrades/*.log 2>/dev/null | head -1 | xargs -r stat -c %y 2>/dev/null | cut -d. -f1)" ;;
users|profiles) ;;
esac
