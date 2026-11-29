#!/usr/bin/env bash
# AdGuard Home as every VPN's DNS: blocks ads, trackers and malware for each connected device.
# DNS from the VPN subnets (WireGuard, OpenVPN and its second port, IKEv2) is redirected to it on
# the server, so no profile changes. Its web panel listens only on a VPN address.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
D=/opt/AdGuardHome
STATE="$ADDON_DIR/adguard"
NAT=/etc/systemd/system/vpnsync-adguard-dnat.service
SYS=/etc/sysctl.d/99-vpn-sync-adguard.conf

# the address it answers on: the WireGuard server address, else OpenVPN's
dns_ip() {
	local a
	a=$(awk -F'[ =,/]+' '/^Address/ { for (i=2; i<=NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit } }' "$WG_CONF" 2>/dev/null || true)
	[[ -n "$a" ]] || a=$(awk '$1=="server" { split($2, o, "."); print o[1]"."o[2]"."o[3]".1"; exit }' "$OVPN_SERVER_CONF" 2>/dev/null || true)
	echo "$a"
}
# every VPN client subnet
subnets() {
	awk -F'[ =,]+' '/^Address/ { for (i=2; i<=NF; i++) if ($i ~ /^[0-9.]+\/[0-9]+$/) { split($i, p, "/"); split(p[1], o, "."); print o[1]"."o[2]"."o[3]".0/"p[2] } }' "$WG_CONF" 2>/dev/null || true
	for f in "$OVPN_SERVER_CONF" "$OVPN_FALLBACK_CONF"; do awk '$1=="server" { print $2"/24" }' "$f" 2>/dev/null || true; done
	awk -F= '/rightaddresspool/ { split($2, r, "-"); gsub(/[ \t]/, "", r[1]); split(r[1], o, "."); print o[1]"."o[2]"."o[3]".0/24" }' "$IKEV2_CONF" 2>/dev/null || true
}

panel() { local p; p=$(cat "$STATE/web-port" 2>/dev/null || echo 80); [[ $p == 80 ]] && echo "http://$(dns_ip)" || echo "http://$(dns_ip):$p"; }

case "${1:-}" in
meta) printf 'NAME=AdGuard Home\nKIND=service\nPORTS=\nUNITS=AdGuardHome.service vpnsync-adguard-dnat.service\nLINKS=0\nDESC=%s\n' \
	"Blocks ads, trackers and malware for every device on the VPN, with no profile changes. Its panel opens only through the VPN." ;;
install)
	require_root
	ip=$(dns_ip); [[ -n "$ip" ]] || { echo "needs WireGuard or OpenVPN on this server" >&2; exit 1; }
	case "$(uname -m)" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) echo "unsupported CPU" >&2; exit 1 ;; esac
	tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
	tag=$(gh_download AdguardTeam/AdGuardHome "AdGuardHome_linux_$arch\.tar\.gz" "$tmp/agh.tgz")
	tar xzf "$tmp/agh.tgz" -C /opt
	echo "installed AdGuard Home $tag"
	# answer on a VPN address that may not exist yet at boot
	printf 'net.ipv4.ip_nonlocal_bind = 1\n' > "$SYS"; sysctl -q -p "$SYS"
	mkdir -p "$STATE"; chmod 700 "$STATE"
	"$D/AdGuardHome" -s install >/dev/null 2>&1
	for _ in $(seq 20); do curl -fs -m 2 http://127.0.0.1:3000/control/install/get_addresses >/dev/null && break; sleep 1; done
	pass=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)
	( umask 077; printf 'admin %s\n' "$pass" > "$STATE/login" )
	# the panel: port 80 on the VPN address when free (the setup page itself holds 3000 everywhere)
	web=80; ss -Hltn "sport = :80" | grep -q . && web=3001
	echo "$web" > "$STATE/web-port"
	curl -fsS -m 20 -H 'Content-Type: application/json' -X POST http://127.0.0.1:3000/control/install/configure \
		-d "{\"web\":{\"ip\":\"$ip\",\"port\":$web},\"dns\":{\"ip\":\"$ip\",\"port\":53},\"username\":\"admin\",\"password\":\"$pass\"}" >/dev/null \
		|| { "$D/AdGuardHome" -s uninstall >/dev/null 2>&1 || true; rm -rf "$D" "$STATE" "$SYS"; echo "AdGuard Home's setup failed" >&2; exit 1; }
	# send the VPNs' DNS to it
	{
		printf '[Unit]\nDescription=DNS from the VPNs to AdGuard Home (vpn-sync)\nAfter=network-online.target\nWants=network-online.target\n[Service]\nType=oneshot\nRemainAfterExit=yes\n'
		for s in $(subnets | sort -u); do for p in udp tcp; do
			printf 'ExecStart=/usr/sbin/iptables -w 5 -t nat -I PREROUTING -s %s -p %s --dport 53 -j DNAT --to-destination %s:53\n' "$s" "$p" "$ip"
			printf 'ExecStop=/usr/sbin/iptables -w 5 -t nat -D PREROUTING -s %s -p %s --dport 53 -j DNAT --to-destination %s:53\n' "$s" "$p" "$ip"
		done; done
		printf '[Install]\nWantedBy=multi-user.target\n'
	} > "$NAT"
	systemctl daemon-reload; systemctl enable --now vpnsync-adguard-dnat.service >/dev/null 2>&1
	systemctl restart AdGuardHome
	for _ in $(seq 10); do ss -Hlun "sport = :53" | grep -q "$ip" && break; sleep 1; done
	ss -Hlun "sport = :53" | grep -q "$ip" || echo "! AdGuard Home isn't answering on $ip:53 yet" >&2
	echo "AdGuard Home filters DNS for $(subnets | sort -u | paste -sd, - | sed 's/,/, /g'); panel $(panel) (through the VPN)" ;;
uninstall)
	require_root
	systemctl disable --now vpnsync-adguard-dnat.service >/dev/null 2>&1 || true
	rm -f "$NAT"; systemctl daemon-reload
	[[ -x "$D/AdGuardHome" ]] && "$D/AdGuardHome" -s uninstall >/dev/null 2>&1 || true
	rm -rf "$D" "$STATE" "$SYS"
	echo "AdGuard Home removed; the VPNs use their own DNS again" ;;
info)
	require_root
	ip=$(dns_ip)
	echo "PANEL=$(panel)"
	[[ -f "$STATE/login" ]] && read -r u p < "$STATE/login" && echo "USER=$u" && echo "PASSWORD=$p"
	echo "NOTE=Open the panel while connected to this server's VPN." ;;
users|profiles) ;;
esac
