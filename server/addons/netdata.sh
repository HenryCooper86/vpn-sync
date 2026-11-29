#!/usr/bin/env bash
# Netdata: second-by-second charts of CPU, memory, disk, network and services, from the system's
# package. Its dashboard listens only on a VPN address. Uses about 100-200 MB of memory.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
C=/etc/netdata/netdata.conf
vpn_ip() {
	local a
	a=$(awk -F'[ =,/]+' '/^Address/ { for (i=2; i<=NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit } }' "$WG_CONF" 2>/dev/null || true)
	[[ -n "$a" ]] || a=$(awk '$1=="server" { split($2, o, "."); print o[1]"."o[2]"."o[3]".1"; exit }' "$OVPN_SERVER_CONF" 2>/dev/null || true)
	echo "$a"
}
case "${1:-}" in
meta) printf 'NAME=Netdata\nKIND=service\nPORTS=\nUNITS=netdata.service\nLINKS=0\nDESC=%s\n' \
	"Detailed live charts of CPU, memory, disk, network and services. The dashboard opens only through the VPN. Uses 100-200 MB of memory." ;;
install)
	require_root
	ip=$(vpn_ip); [[ -n "$ip" ]] || { echo "needs WireGuard or OpenVPN on this server" >&2; exit 1; }
	printf 'net.ipv4.ip_nonlocal_bind = 1\n' > /etc/sysctl.d/99-vpn-sync-netdata.conf; sysctl -q -p /etc/sysctl.d/99-vpn-sync-netdata.conf
	if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get install -y -qq netdata >/dev/null
	else dnf install -y -q epel-release >/dev/null 2>&1 || true; dnf install -y -q netdata >/dev/null; fi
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
	systemctl disable --now netdata >/dev/null 2>&1 || true
	if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq netdata netdata-core netdata-web netdata-plugins-bash >/dev/null 2>&1 || true
	else dnf remove -y -q netdata >/dev/null 2>&1 || true; fi
	rm -f /etc/sysctl.d/99-vpn-sync-netdata.conf
	echo "Netdata removed" ;;
info) echo "PANEL=http://$(vpn_ip):19999"; echo "NOTE=Open the dashboard while connected to this server's VPN." ;;
users|profiles) ;;
esac
