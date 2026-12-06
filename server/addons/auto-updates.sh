#!/usr/bin/env bash
# Automatic security updates (unattended-upgrades, or dnf's own). No automatic reboots.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
CONF=/etc/dnf/automatic.conf
unit() {
	if command -v apt-get >/dev/null; then echo apt-daily-upgrade.timer
	elif command -v dnf5 >/dev/null; then echo dnf5-automatic.timer          # Fedora
	else echo dnf-automatic-install.timer; fi
}
case "${1:-}" in
meta) printf 'NAME=Security updates\nKIND=service\nPORTS=\nUNITS=%s\nLINKS=0\nDESC=%s\n' "$(unit)" \
	"Installs security updates every day on its own. The server isn't rebooted; VPN Sync's Reboot does that when you choose." ;;
install)
	require_root
	mkdir -p "$ADDON_DIR/auto-updates"; chmod 700 "$ADDON_DIR/auto-updates"
	for f in /etc/apt/apt.conf.d/20auto-upgrades "$CONF"; do [[ ! -f "$f" ]] || cp -p "$f" "$ADDON_DIR/auto-updates/${f##*/}.before"; done
	systemctl is-enabled "$(unit)" >/dev/null 2>&1 && touch "$ADDON_DIR/auto-updates/timer-was-on"
	if command -v apt-get >/dev/null; then
		pkg_install unattended-upgrades
		printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades
		printf 'Unattended-Upgrade::Automatic-Reboot "false";\n' > /etc/apt/apt.conf.d/52vpn-sync-no-reboot
	elif command -v dnf5 >/dev/null; then
		pkg_install dnf5-plugin-automatic
		# dnf5's defaults are elsewhere; this file holds only what differs
		grep -qs '^\[commands\]' "$CONF" || printf '[commands]\n' >> "$CONF"
		sed -i -E '/^(upgrade_type|apply_updates|reboot)[[:space:]]*=/d; /^\[commands\]/a upgrade_type = security\napply_updates = yes\nreboot = never' "$CONF"
	else
		pkg_install dnf-automatic
		# (the package brings the file)
		[[ -f "$ADDON_DIR/auto-updates/automatic.conf.before" ]] || cp -p "$CONF" "$ADDON_DIR/auto-updates/automatic.conf.before"
		sed -i -E 's/^upgrade_type.*/upgrade_type = security/; s/^apply_updates.*/apply_updates = yes/; /^reboot[[:space:]]*=/d' "$CONF"
		grep -qs '^\[commands\]' "$CONF" && sed -i '/^\[commands\]/a reboot = never' "$CONF" || true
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
	elif [[ -f "$b/automatic.conf.before" ]]; then cp -p "$b/automatic.conf.before" "$CONF"
	elif command -v dnf5 >/dev/null; then rm -f "$CONF"; fi
	[[ -f "$b/timer-was-on" ]] || systemctl disable --now "$(unit)" >/dev/null 2>&1 || true
	rm -rf "$b"
	echo "automatic updates are back to how they were before" ;;
info)
	require_root
	last=$(ls -t /var/log/unattended-upgrades/*.log 2>/dev/null | head -1 | xargs -r stat -c %y 2>/dev/null | cut -d. -f1 || true)
	if [[ -z "$last" ]] && ! command -v apt-get >/dev/null; then
		last=$(systemctl show -p LastTriggerUSec --value "$(unit)" 2>/dev/null || true)
		[[ "$last" == "n/a" ]] && last=""
	fi
	echo "LAST=$last" ;;
users|profiles) ;;
esac
