#!/bin/bash
# The handshake probes against real servers: a kernel WireGuard peer, OpenVPN (UDP and TCP, tls-crypt), a TLS
# server and an SSH banner, all in one Linux container (Docker or OrbStack; downloads the alpine image and,
# inside it, a few packages the first time). Needs Docker and a JDK for Gradle (JAVA_HOME).
#   multiplatform/scripts/probe-test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=vpnsync-probe-test
WORK="$(mktemp -d)"
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT
docker rm -f "$NAME" >/dev/null 2>&1 || true

# the host ports the container's are published on
WG=51899 OVPN_UDP=51194 OVPN_TCP=51195 TLS=51443 SSH=51022

docker run -d --name "$NAME" --cap-add NET_ADMIN --device /dev/net/tun \
    -p 127.0.0.1:$WG:51820/udp -p 127.0.0.1:$OVPN_UDP:1194/udp -p 127.0.0.1:$OVPN_TCP:1195/tcp \
    -p 127.0.0.1:$TLS:8443/tcp -p 127.0.0.1:$SSH:22/tcp \
    alpine:3.20 sh -c '
set -e
apk add --no-cache wireguard-tools iproute2 openvpn openssl netcat-openbsd >/dev/null
# WireGuard: the kernel answers an initiation from a peer it knows
wg genkey > /srv.key; wg pubkey < /srv.key > /srv.pub
wg genkey > /probe.key; wg pubkey < /probe.key > /probe.pub
ip link add wg0 type wireguard
wg set wg0 listen-port 51820 private-key /srv.key peer "$(cat /probe.pub)" allowed-ips 10.99.0.2/32
ip link set wg0 up
# OpenVPN with tls-crypt, over UDP and TCP
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout /k.pem -out /c.pem -subj /CN=probe -days 2 2>/dev/null
openvpn --genkey secret /tc.key
mkdir -p /dev/net; [ -e /dev/net/tun ] || mknod /dev/net/tun c 10 200
for p in udp:1194:10.98.0.0 tcp-server:1195:10.97.0.0; do
  proto=${p%%:*}; rest=${p#*:}; port=${rest%%:*}; net=${rest#*:}
  openvpn --dev tun$port --proto $proto --port $port --server $net 255.255.255.0 --ca /c.pem --cert /c.pem --key /k.pem \
      --dh none --tls-crypt /tc.key --verb 1 --daemon
done
# a TLS server and an SSH banner
openssl s_server -accept 8443 -cert /c.pem -key /k.pem -tls1_3 -quiet </dev/null >/dev/null 2>&1 &
(while true; do echo "SSH-2.0-probe-test" | nc -l -p 22 >/dev/null 2>&1; done) &
echo READY
sleep infinity' >/dev/null

echo "waiting for the container..."
for _ in $(seq 120); do
    docker logs "$NAME" 2>&1 | grep -q '^READY' && break
    [ "$(docker inspect -f '{{.State.Running}}' "$NAME")" = true ] || { docker logs "$NAME"; exit 1; }
    sleep 1
done
docker logs "$NAME" 2>&1 | grep -q '^READY' || { docker logs "$NAME"; echo "the container didn't come up"; exit 1; }
sleep 2

b64() { base64 | tr -d '\n'; }
{
    echo "TLSCRYPT $(docker exec "$NAME" cat /tc.key | b64)"
    echo "WG_SERVER $(docker exec "$NAME" cat /srv.pub)"
    echo "WG_PROBE $(docker exec "$NAME" cat /probe.key)"
    echo "REALITY_SNI www.example.com"
} > "$WORK/info.txt"
# the container's wg0 only knows the probe's public key; a decoy key for the negative test
docker exec "$NAME" sh -c 'wg genkey | wg pubkey' > "$WORK/decoy.pub"

export VPNSYNC_PROBE_TEST=1 VPNSYNC_PROBE_INFO="$WORK/info.txt" VPNSYNC_PROBE_DECOY="$WORK/decoy.pub"
export VPNSYNC_PROBE_PORTS="wg=$WG,ovpn_udp=$OVPN_UDP,ovpn_tcp=$OVPN_TCP,tls=$TLS,ssh=$SSH"
./gradlew --console=plain :shared:desktopTest --tests 'local.vpnsync.probe.LiveProbeTest' --rerun-tasks
