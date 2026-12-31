#!/usr/bin/env bash
# Sourced by the tests with real servers (test_reality.sh, test_certs.sh): connects with the Android apps' own library
# (androidtunnel/cmd/try) from a link as the server wrote it. Needs the caller's $T, $tmp and ok().
# TRY_BIN=FILE: cmd/try built already; else it's built with the go here, or in a golang container.
# The links hold keys: neither they nor what's made of them is printed.
# shellcheck disable=SC2154  # ($T and $tmp are the caller's)

# xray_json LINK [ADDRESS]: Xray's settings for one of the server's links, as the apps make them (link/XrayConfig.kt)
xray_json() {
	python3 - "$@" <<'P'
import base64, json, sys, urllib.parse as u
l = u.urlsplit(sys.argv[1].strip()); q = dict(u.parse_qsl(l.query))
server = {"address": sys.argv[2] if sys.argv[2:] else l.hostname, "port": l.port}
if l.scheme == "vless":
    out = {"protocol": "vless", "settings": {**server, "id": l.username, "encryption": "none", "flow": q["flow"]},
        "streamSettings": {"network": "tcp", "security": "reality",
            "realitySettings": {"serverName": q["sni"], "fingerprint": q["fp"], "publicKey": q["pbk"], "shortId": q["sid"]}}}
elif l.scheme == "ss":
    method, password = base64.urlsafe_b64decode(l.username + "=" * (-len(l.username) % 4)).decode().split(":", 1)
    out = {"protocol": "shadowsocks", "settings": {**server, "method": method, "password": password}}
else:
    stream = {"network": "hysteria", "security": "tls",
        "tlsSettings": {"serverName": q["sni"], "alpn": ["h3"], "pinnedPeerCertSha256": q["pinSHA256"]},
        "hysteriaSettings": {"version": 2, "auth": u.unquote(l.username)}}
    udp = []
    if "obfs" in q: udp.append({"type": "salamander", "settings": {"password": q["obfs-password"]}})
    if "mport" in q: udp.append({"type": "udphop", "settings": {"mode": "intervalLocal,intervalRemote", "remotePorts": q["mport"], "interval": "30"}})
    if udp: stream["finalmask"] = {"udp": udp}
    out = {"protocol": "hysteria", "settings": {**server, "version": 2}, "streamSettings": stream}
print(json.dumps({"log": {"loglevel": "none", "access": "none"}, "stats": {},
    "policy": {"system": {"statsInboundUplink": True, "statsInboundDownlink": True}},
    "inbounds": [{"tag": "tun", "protocol": "tun", "settings": {"name": "tun0", "mtu": 1500}}],
    "outbounds": [{"tag": "proxy", **out}]}))
P
}

# the conversion above must not drift from the apps': from the golden links it makes the golden settings
golden() {
	local f n=0 bad=""
	for f in androidtunnel/testdata/xray/*.link; do
		n=$((n + 1))
		xray_json "$(cat "$f")" "$(cat "${f%.link}.address")" \
			| python3 -c 'import json,sys; sys.exit(json.load(sys.stdin) != json.load(open(sys.argv[1])))' "${f%.link}.json" || bad+=" $(basename "${f%.link}")"
	done
	ok "the links become the settings the apps make of them ($n golden files)" "$([[ $n -ge 5 ]] && echo "${bad:-same}" || echo "only $n")" same
}

trybin() {
	[[ -z "${TRY_BIN:-}" ]] || return 0
	local arch; arch=$(docker version -f '{{.Server.Arch}}')
	if command -v go >/dev/null; then
		(cd androidtunnel && GOOS=linux GOARCH="$arch" CGO_ENABLED=0 go build -trimpath -o "$tmp/try" ./cmd/try)
	else
		docker run --rm --name "$T-build" -v "$PWD/androidtunnel:/src:ro" -v "$tmp:/out" -w /src -e CGO_ENABLED=0 -e GOTOOLCHAIN=auto \
			golang:1.25-bookworm go build -buildvcs=false -trimpath -o /out/try ./cmd/try
	fi && TRY_BIN="$tmp/try"
}

# try_up NETWORK IMAGE: a second device, with a tun, for the apps' library (the image needs ip)
try_up() {
	trybin || { ok "cmd/try is built" no yes; return 1; }
	docker run -d --name "$T-try" --cap-add NET_ADMIN --device /dev/net/tun --network "$1" "$2" sleep 100000 >/dev/null \
		&& docker cp -q "$TRY_BIN" "$T-try:/usr/local/bin/vpnsync-try"
}

# tryit LINK ADDRESS:PORT [SECONDS]: what cmd/try says, connecting with the link and asking a web server beyond the server
tryit() {
	( umask 077; xray_json "$1" > "$tmp/try.json" ) || { echo "failed to make the settings"; return; }
	docker cp -q "$tmp/try.json" "$T-try:/try.json"
	docker exec "$T-try" /usr/local/bin/vpnsync-try -timeout "${3:-30}s" -probe "$2" /try.json 2>&1
}
