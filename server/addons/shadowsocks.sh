#!/usr/bin/env bash
# Shadowsocks 2022 (sing-box, 2022-blake3-aes-128-gcm): a key per device and an ss:// link.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh; . /usr/local/lib/vpn-sync/singbox.sh
# shellcheck disable=SC2034  # (lib/singbox.sh reads it)
ID=shadowsocks NAME="Shadowsocks 2022" PROTO=tcp PORT=8388
METHOD=2022-blake3-aes-128-gcm
if [[ "${1:-}" == meta ]]; then
	printf 'NAME=%s\nKIND=vpn\nPORTS=tcp %s udp %s\nUNITS=vpnsync-%s.service\nLINKS=1\nDESC=%s\n' "$NAME" "$PORT" "$PORT" "$ID" \
		"Light and widely supported; the 2022 edition resists replay and probing. A link per device for Shadowrocket, Streisand, V2Box or Outline-style apps."
	exit 0
fi
require_root
cfg() { python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(c["inbounds"][0]["listen_port"], c["inbounds"][0]["password"])' "$(sb_dir $ID)/config.json"; }
sb_ports() { local p; p=$(cfg | cut -d' ' -f1); echo "tcp $p udp $p"; }
sb_config() {
	python3 - "$PORT" "$METHOD" "$(openssl rand -base64 16)" <<'PY'
import json, sys
port, method, psk = sys.argv[1:4]
print(json.dumps({"log": {"level": "warn"},
  "inbounds": [{"type": "shadowsocks", "tag": "in", "listen": "::", "listen_port": int(port), "method": method, "password": psk, "users": []}],
  "outbounds": [{"type": "direct"}]}, indent=2))
PY
}
# shellcheck disable=SC2034  # (lib/singbox.sh reads it)
SB_NEW_USER='{"name": n, "password": base64.b64encode(secrets.token_bytes(16)).decode()}'
sb_link() {
	read -r port psk < <(cfg)
	python3 -c 'import json,sys,base64,urllib.parse as q; u=json.loads(sys.argv[2]); ui=base64.urlsafe_b64encode(("%s:%s:%s" % (sys.argv[4], sys.argv[5], u["password"])).encode()).decode().rstrip("="); print("ss://%s@%s:%s#%s" % (ui, sys.argv[1], sys.argv[3], q.quote(u["name"])))' "$1" "$2" "$port" "$METHOD" "$psk"
}
sb_main "$@"
