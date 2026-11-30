#!/usr/bin/env bash
# TCP BBR: Google's congestion control; usually faster over long distances for TCP VPNs.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
F=/etc/sysctl.d/99-vpn-sync-bbr.conf
case "${1:-}" in
meta) printf 'NAME=TCP BBR\nKIND=service\nPORTS=\nUNITS=\nLINKS=0\nDESC=%s\n' \
	"A faster TCP congestion control for long, lossy links: helps OpenVPN over TCP and Reality. Takes effect at once." ;;
install)
	require_root
	# how it was, to put back on uninstall (often BBR is on already)
	mkdir -p "$ADDON_DIR/bbr"
	printf '%s %s\n' "$(sysctl -n net.ipv4.tcp_congestion_control)" "$(sysctl -n net.core.default_qdisc)" > "$ADDON_DIR/bbr/before"
	modprobe tcp_bbr 2>/dev/null || true
	printf 'net.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = bbr\n' > "$F"
	# (vpn-addon runs uninstall when this fails, which puts both settings back)
	sysctl -q -p "$F" && [[ "$(sysctl -n net.ipv4.tcp_congestion_control)" == bbr ]] || { echo "this kernel doesn't offer BBR" >&2; exit 1; }
	echo "TCP uses BBR now" ;;
uninstall)
	require_root
	rm -f "$F"
	cc=cubic qd=fq_codel
	[[ ! -s "$ADDON_DIR/bbr/before" ]] || read -r cc qd < "$ADDON_DIR/bbr/before"
	sysctl -q -w net.ipv4.tcp_congestion_control="$cc" || true
	sysctl -q -w net.core.default_qdisc="$qd" || true
	rm -rf "$ADDON_DIR/bbr"
	echo "TCP uses $cc again, as before" ;;
info) echo "CONGESTION=$(sysctl -n net.ipv4.tcp_congestion_control)" ;;
users|profiles) ;;
esac
