#!/usr/bin/env bash
# Hysteria2 (sing-box): QUIC with salamander obfuscation; fast on lossy, long links. A password
# and a hysteria2:// link per device (Shadowrocket, Streisand, V2Box, Hiddify, the Hysteria app).
#   hop on FROM-TO | off | again     port hopping: a range of UDP ports is led to Hysteria2's own, and the links
#                                    name it, so an app can change ports when a network slows one down. The range
#                                    is in <folder>/hop; again: as that says (after a restore)
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh; . /usr/local/lib/vpn-sync/singbox.sh
# shellcheck disable=SC2034  # (lib/singbox.sh reads it)
ID=hysteria2 NAME="Hysteria2" PROTO=udp PORT=8444 SNI=www.bing.com
if [[ "${1:-}" == meta ]]; then
	printf 'NAME=%s\nKIND=vpn\nPORTS=udp %s\nUNITS=vpnsync-%s.service\nLINKS=1\nDESC=%s\n' "$NAME" "$PORT" "$ID" \
		"QUIC with obfuscation, fast on long or lossy connections. A link per device for Shadowrocket, Streisand, V2Box or Hiddify."
	exit 0
fi
require_root
cfg() { python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(c["inbounds"][0]["listen_port"], c["inbounds"][0]["obfs"]["password"])' "$(sb_dir $ID)/config.json"; }
sb_ports() { echo "udp $(cfg | cut -d' ' -f1)"; }
sb_config() {
	sb_cert "$ID" "$SNI"
	python3 - "$PORT" "$(sb_dir $ID)" "$(openssl rand -hex 12)" <<'PY'
import json, sys
port, d, obfs = sys.argv[1:4]
print(json.dumps({"log": {"level": "warn"},
  "inbounds": [{"type": "hysteria2", "tag": "in", "listen": "::", "listen_port": int(port), "users": [],
    "obfs": {"type": "salamander", "password": obfs}, "ignore_client_bandwidth": False,
    "tls": {"enabled": True, "alpn": ["h3"], "certificate_path": d + "/cert.pem", "key_path": d + "/key.pem"}}],
  "outbounds": [{"type": "direct"}]}, indent=2))
PY
}
HOP_UNIT=vpnsync-hysteria2-hop.service
hop_rule() { echo "PREROUTING -p udp --dport ${1/-/:} -m addrtype --dst-type LOCAL -j REDIRECT --to-ports $2"; }
hop_off() {
	local r; r=$(cat "$(sb_dir $ID)/hop-firewalld" 2>/dev/null || true)
	if [[ -f "/etc/systemd/system/$HOP_UNIT" ]]; then
		systemctl disable --now "$HOP_UNIT" >/dev/null 2>&1 || true
		rm -f "/etc/systemd/system/$HOP_UNIT"; systemctl daemon-reload
	fi
	if [[ -n "$r" ]]; then
		if firewalld_on; then
			firewall-cmd -q --remove-forward-port="$r" 2>/dev/null || true
			firewall-cmd -q --permanent --remove-forward-port="$r" 2>/dev/null || true
		elif command -v firewall-offline-cmd >/dev/null; then firewall-offline-cmd -q --remove-forward-port="$r" >/dev/null 2>&1 || true
		fi
	fi
	rm -f "$(sb_dir $ID)/hop" "$(sb_dir $ID)/hop-firewalld"
}
hop_on() { # hop_on FROM-TO
	local d port ipt r; d=$(sb_dir $ID); port=$(cfg | cut -d' ' -f1)
	if firewalld_on; then
		r="port=$1:proto=udp:toport=$port"
		firewall-cmd -q --permanent --add-forward-port="$r" && firewall-cmd -q --add-forward-port="$r" || return 1
		echo "$r" > "$d/hop-firewalld"
	else
		ipt=$(command -v iptables) || { echo "port hopping needs iptables or firewalld" >&2; return 1; }
		r=$(hop_rule "$1" "$port")
		printf '[Unit]\nDescription=Hysteria2 port hopping (vpn-sync)\nAfter=network-online.target\nWants=network-online.target\n[Service]\nType=oneshot\nExecStart=%s -w 5 -t nat -A %s\nExecStop=%s -w 5 -t nat -D %s\nRemainAfterExit=yes\n[Install]\nWantedBy=multi-user.target\n' \
			"$ipt" "$r" "$ipt" "$r" > "/etc/systemd/system/$HOP_UNIT"
		systemctl daemon-reload
		systemctl enable --now "$HOP_UNIT" >/dev/null 2>&1 || return 1
	fi
	echo "$1" > "$d/hop"; sb_perms $ID
}
hop_fits() { # hop_fits FROM-TO: says why not
	local a=${1%-*} b=${1#*-} p u owner
	[[ "$1" =~ ^[0-9]{4,5}-[0-9]{4,5}$ ]] && (( a >= 1024 && b <= 65535 && b - a >= 9 && b - a < 1000 )) || { echo "a range of 10 to 1000 ports from 1024 up, like 20000-20199" >&2; return 1; }
	# what's set up here, running or not, and what else listens
	for p in $(ss -Hlun 2>/dev/null | awk '{ n=$4; sub(/.*:/, "", n); print n }' | sort -un) $(wg_port 2>/dev/null || true); do
		(( p < a || p > b )) || { echo "UDP $p is in use on this server" >&2; return 1; }
	done
	for u in "$OVPN_SERVER_CONF" "$OVPN_FALLBACK_CONF"; do
		[[ -f "$u" && "$(ovpn_proto "$u")" == udp ]] || continue
		p=$(ovpn_port "$u"); (( p < a || p > b )) || { echo "UDP $p is OpenVPN's" >&2; return 1; }
	done
	for u in $(addon_ids); do
		# shellcheck disable=SC2046
		set -- $(addon_get "$u" PORTS)
		while [[ $# -ge 2 ]]; do
			[[ $1 != udp ]] || (( $2 < a || $2 > b )) || { owner=$(addon_get "$u" NAME); echo "UDP $2 is ${owner}'s" >&2; return 1; }
			shift 2
		done
	done
	return 0
}
# shellcheck disable=SC2034  # (lib/singbox.sh reads it)
SB_NEW_USER='{"name": n, "password": secrets.token_urlsafe(18)}'
sb_link() { # IP USER_JSON
	local hop pin; hop=$(addon_hop $ID); pin=$(sb_pin $ID)
	read -r port obfs < <(cfg)
	python3 -c 'import json,sys,urllib.parse as q; u=json.loads(sys.argv[2]); print("hysteria2://%s@%s:%s/?obfs=salamander&obfs-password=%s&sni=%s%s&insecure=1%s#%s" % (q.quote(u["password"], safe=""), sys.argv[1], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[7], sys.argv[6], q.quote(u["name"])))' "$1" "$2" "$port" "$obfs" "$SNI" "${hop:+&mport=$hop}" "${pin:+&pinSHA256=$pin}"
}
case "${1:-}" in
hop)
	was=$(addon_hop $ID)
	case "${2:-}" in
		on)
			[[ "${3:-}" != "$was" ]] || exit 0
			hop_fits "${3:-}" || exit 1
			hop_off
			if ! hop_on "$3"; then
				hop_off; [[ -z "$was" ]] || hop_on "$was" || true
				echo "port hopping wasn't turned on" >&2; exit 1
			fi ;;
		off) hop_off ;;
		again) hop_off; [[ -z "$was" ]] || { hop_fits "$was" && hop_on "$was"; } || { hop_off; exit 1; } ;;
		*) echo "usage: $0 hop on FROM-TO | off | again" >&2; exit 64 ;;
	esac
	exit 0 ;;
uninstall) hop_off ;;
esac
sb_main "$@"
