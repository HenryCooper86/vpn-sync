#!/usr/bin/env bash
# AdGuard Home as every VPN's DNS: blocks ads, trackers and malware for each connected device.
# DNS from the VPN subnets (WireGuard, OpenVPN and its second port) is redirected to it on
# the server, so no profile changes. Its web panel listens only on a VPN address.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
D=/opt/AdGuardHome
STATE="$ADDON_DIR/adguard"
NAT=/etc/systemd/system/vpnsync-adguard-dnat.service
SYS=/etc/sysctl.d/99-vpn-sync-adguard.conf

# every VPN client subnet (WireGuard, AmneziaWG, OpenVPN and its second port)
subnets() {
	python3 -I -c 'import ipaddress, re, sys
for p in sys.argv[1:3]:
    try: t = open(p).read()
    except OSError: continue
    for m in re.finditer(r"(?m)^\s*Address\s*=\s*(.+)$", t):
        for tok in re.split(r"[,\s]+", m.group(1).strip()):
            if "/" in tok and ":" not in tok:
                try: print(ipaddress.IPv4Interface(tok).network)
                except ValueError: pass
for p in sys.argv[3:]:
    try: t = open(p).read()
    except OSError: continue
    for m in re.finditer(r"(?m)^\s*server\s+([0-9.]+)\s+([0-9.]+)", t):
        try: print(ipaddress.IPv4Network((m.group(1), m.group(2)), strict=False))
        except ValueError: pass
' "$WG_CONF" "$ADDON_DIR/amneziawg/awg0.conf" "$ADDON_DIR/amneziawg/awg1.conf" "$OVPN_SERVER_CONF" "$OVPN_FALLBACK_CONF" 2>/dev/null || true
}

panel() { local p; p=$(cat "$STATE/web-port" 2>/dev/null || echo 80); [[ $p == 80 ]] && echo "http://$(vpn_ip)" || echo "http://$(vpn_ip):$p"; }

privacy_sync() { [[ ! -x /usr/local/sbin/vpn-privacy ]] || /usr/local/sbin/vpn-privacy sync || true; }
# the service that sends the VPNs' DNS to it
write_dnat() {
	local s p ip ipt; ip=$(vpn_ip)
	ipt=$(command -v iptables || echo /usr/sbin/iptables)
	{
		printf '[Unit]\nDescription=DNS from the VPNs to AdGuard Home (vpn-sync)\nAfter=network-online.target\nWants=network-online.target\n[Service]\nType=oneshot\nRemainAfterExit=yes\n'
		for s in $(subnets | sort -u); do for p in udp tcp; do
			printf 'ExecStart=%s -w 5 -t nat -I PREROUTING -s %s -p %s --dport 53 -j DNAT --to-destination %s:53\n' "$ipt" "$s" "$p" "$ip"
			printf 'ExecStop=%s -w 5 -t nat -D PREROUTING -s %s -p %s --dport 53 -j DNAT --to-destination %s:53\n' "$ipt" "$s" "$p" "$ip"
		done; done
		printf '[Install]\nWantedBy=multi-user.target\n'
	} > "$NAT"
	systemctl daemon-reload; systemctl enable --now vpnsync-adguard-dnat.service >/dev/null 2>&1
}

case "${1:-}" in
meta) printf 'NAME=AdGuard Home\nKIND=service\nPORTS=\nUNITS=AdGuardHome.service vpnsync-adguard-dnat.service\nLINKS=0\nDESC=%s\n' \
	"Blocks ads, trackers and malware for every device on the VPN, with no profile changes. Its panel opens only through the VPN." ;;
install)
	require_root
	ip=$(vpn_ip); [[ -n "$ip" ]] || { echo "needs WireGuard or OpenVPN on this server" >&2; exit 1; }
	[[ ! -e "$D" ]] || { echo "there's an AdGuard Home in $D already; leaving it alone" >&2; exit 1; }
	case "$(uname -m)" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) echo "unsupported CPU" >&2; exit 1 ;; esac
	tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
	tag=$(gh_download AdguardTeam/AdGuardHome "AdGuardHome_linux_$arch\.tar\.gz" "$tmp/agh.tgz")
	# from here on, a failure is undone by uninstall (vpn-addon runs it)
	mkdir -p "$STATE"; chmod 700 "$STATE"
	tar xzf "$tmp/agh.tgz" -C /opt
	echo "installed AdGuard Home $tag"
	# (from here on it is the VPNs' DNS: vpn-privacy's own resolver leaves the port to it)
	privacy_sync
	# answer on a VPN address that may not exist yet at boot
	nonlocal_on "$SYS"
	"$D/AdGuardHome" -s install >/dev/null 2>&1
	for _ in $(seq 20); do curl -fs -m 2 http://127.0.0.1:3000/control/install/get_addresses >/dev/null && break; sleep 1; done
	pass=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)
	( umask 077; printf 'admin %s\n' "$pass" > "$STATE/login" )
	# the panel: port 80 on the VPN address when free (the setup page itself holds 3000 everywhere;
	# subscriptions and Pocket ID need 80 for their certificate, every few days)
	web=80; if sub_on || addon_on pocketid || listening tcp 80; then web=3001; fi
	echo "$web" > "$STATE/web-port"; chmod 600 "$STATE/web-port"
	printf '{"web":{"ip":"%s","port":%s},"dns":{"ip":"%s","port":53},"username":"admin","password":"%s"}' "$ip" "$web" "$ip" "$pass" \
		| curl -fsS -m 20 -H 'Content-Type: application/json' -X POST http://127.0.0.1:3000/control/install/configure -d @- >/dev/null \
		|| { echo "AdGuard Home's setup failed" >&2; exit 1; }
	write_dnat
	systemctl restart AdGuardHome
	for _ in $(seq 10); do listening udp 53 "$ip" && break; sleep 1; done
	listening udp 53 "$ip" || echo "! AdGuard Home isn't answering on $ip:53 yet" >&2
	privacy_sync          # (and the names of Reality and the sing-box add-ons are led to it as well)
	echo "AdGuard Home filters DNS for $(subnets | sort -u | paste -sd, - | sed 's/,/, /g'); panel $(panel) (through the VPN)" ;;
dnat)          # (vpn-openvpn-fallback: the subnets changed)
	require_root
	[[ -f "$NAT" ]] || exit 0
	systemctl stop vpnsync-adguard-dnat.service          # takes out the rules it has, before the file changes
	write_dnat ;;
uninstall)
	require_root
	systemctl disable --now vpnsync-adguard-dnat.service >/dev/null 2>&1 || true
	rm -f "$NAT"; systemctl daemon-reload
	[[ -x "$D/AdGuardHome" ]] && "$D/AdGuardHome" -s uninstall >/dev/null 2>&1 || true
	rm -rf "$D" "$STATE"; nonlocal_off "$SYS"
	privacy_sync
	echo "AdGuard Home removed; the VPNs use their own DNS again" ;;
info)
	require_root
	echo "PANEL=$(panel)"
	[[ -f "$STATE/login" ]] && read -r u p < "$STATE/login" && echo "USER=$u" && echo "PASSWORD=$p"
	echo "NOTE=Open the panel while connected to this server's VPN." ;;
users|profiles) ;;
esac
