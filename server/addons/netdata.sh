#!/usr/bin/env bash
# Netdata: second-by-second charts of CPU, memory, disk, network and services, from the system's
# package. Its dashboard listens only on a VPN address. Uses about 100-200 MB of memory.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
C=/etc/netdata/netdata.conf
S="$ADDON_DIR/netdata"          # how it was before
case "${1:-}" in
meta) printf 'NAME=Netdata\nKIND=service\nPORTS=\nUNITS=netdata.service\nLINKS=0\nDESC=%s\n' \
	"Detailed live charts of CPU, memory, disk, network and services. The dashboard opens only through the VPN. Uses 100-200 MB of memory." ;;
install)
	require_root
	ip=$(vpn_ip); [[ -n "$ip" ]] || { echo "needs WireGuard or OpenVPN on this server" >&2; exit 1; }
	mkdir -p "$S"; chmod 700 "$S"
	if command -v netdata >/dev/null || systemctl cat netdata.service >/dev/null 2>&1; then touch "$S/was-installed"; fi
	[[ ! -f "$C" ]] || cp -p "$C" "$S/netdata.conf.before"
	nonlocal_on /etc/sysctl.d/99-vpn-sync-netdata.conf
	if [[ ! -f "$S/was-installed" ]]; then epel; pkg_install netdata; fi
	mkdir -p /etc/netdata
	[[ -f "$C" ]] || printf '[global]\n' > "$C"
	sed -i -E '/^[[:space:]]*bind (socket to IP|to)[[:space:]]*=/d' "$C"
	grep -q '^\[web\]' "$C" || printf '\n[web]\n' >> "$C"
	sed -i "/^\[web\]/a \    bind to = $ip" "$C"
	sed -i "/^\[global\]/a \    bind socket to IP = $ip" "$C"
	systemctl enable netdata >/dev/null 2>&1; systemctl restart netdata
	echo "Netdata runs; dashboard http://$ip:19999 (through the VPN)" ;;
uninstall)
	require_root
	if [[ -f "$S/was-installed" ]]; then
		if [[ -f "$S/netdata.conf.before" ]]; then cp -p "$S/netdata.conf.before" "$C"; else rm -f "$C"; fi
		systemctl restart netdata >/dev/null 2>&1 || true
		nonlocal_off /etc/sysctl.d/99-vpn-sync-netdata.conf
		echo "Netdata was there before: kept, with its own settings"
	else
		systemctl disable --now netdata >/dev/null 2>&1 || true
		if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq netdata netdata-core netdata-web netdata-plugins-bash >/dev/null 2>&1 || true
		else dnf remove -y -q netdata >/dev/null 2>&1 || true; fi
		nonlocal_off /etc/sysctl.d/99-vpn-sync-netdata.conf
		echo "Netdata removed"
	fi
	rm -rf "${ADDON_DIR:?}/netdata" ;;
info) echo "PANEL=http://$(vpn_ip):19999"; echo "NOTE=Open the dashboard while connected to this server's VPN." ;;
users|profiles) ;;
esac
