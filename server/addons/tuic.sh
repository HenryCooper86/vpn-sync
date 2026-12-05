#!/usr/bin/env bash
# TUIC v5 (sing-box): QUIC with BBR, low latency. An ID and password per device and a tuic:// link.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh; . /usr/local/lib/vpn-sync/singbox.sh
# shellcheck disable=SC2034  # (lib/singbox.sh reads it)
ID=tuic NAME="TUIC v5" PROTO=udp PORT=8445 SNI=www.bing.com
if [[ "${1:-}" == meta ]]; then
	printf 'NAME=%s\nKIND=vpn\nPORTS=udp %s\nUNITS=vpnsync-%s.service\nLINKS=1\nDESC=%s\n' "$NAME" "$PORT" "$ID" \
		"QUIC with BBR congestion control, low latency. A link per device for Shadowrocket, Streisand, V2Box or Hiddify."
	exit 0
fi
require_root
cfg() { python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(c["inbounds"][0]["listen_port"])' "$(sb_dir $ID)/config.json"; }
sb_ports() { echo "udp $(cfg)"; }
sb_config() {
	sb_cert "$ID" "$SNI"
	python3 - "$PORT" "$(sb_dir $ID)" <<'PY'
import json, sys
port, d = sys.argv[1:3]
print(json.dumps({"log": {"level": "warn"},
  "inbounds": [{"type": "tuic", "tag": "in", "listen": "::", "listen_port": int(port), "users": [], "congestion_control": "bbr",
    "tls": {"enabled": True, "alpn": ["h3"], "certificate_path": d + "/cert.pem", "key_path": d + "/key.pem"}}],
  "outbounds": [{"type": "direct"}]}, indent=2))
PY
}
# shellcheck disable=SC2034  # (lib/singbox.sh reads it)
SB_NEW_USER='{"name": n, "uuid": str(uuid.uuid4()), "password": secrets.token_urlsafe(18)}'
sb_link() {
	local pin; pin=$(sb_pin $ID)
	python3 -c 'import json,sys,urllib.parse as q; u=json.loads(sys.argv[2]); print("tuic://%s:%s@%s:%s?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=%s%s&allow_insecure=1#%s" % (u["uuid"], q.quote(u["password"], safe=""), sys.argv[1], sys.argv[3], sys.argv[4], sys.argv[5], q.quote(u["name"])))' "$1" "$2" "$(cfg)" "$SNI" "${pin:+&pinSHA256=$pin}"
}
sb_main "$@"
