#!/usr/bin/env bash
# Hysteria2 (sing-box): QUIC with salamander obfuscation; fast on lossy, long links. A password
# and a hysteria2:// link per device (Shadowrocket, Streisand, V2Box, Hiddify, the Hysteria app).
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh; . /usr/local/lib/vpn-sync/singbox.sh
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
SB_NEW_USER='{"name": n, "password": secrets.token_urlsafe(18)}'
sb_link() { # IP USER_JSON
	read -r port obfs < <(cfg)
	python3 -c 'import json,sys,urllib.parse as q; u=json.loads(sys.argv[2]); print("hysteria2://%s@%s:%s/?obfs=salamander&obfs-password=%s&sni=%s&insecure=1#%s" % (q.quote(u["password"], safe=""), sys.argv[1], sys.argv[3], sys.argv[4], sys.argv[5], q.quote(u["name"])))' "$1" "$2" "$port" "$obfs" "$SNI"
}
sb_main "$@"
