#!/bin/bash
# The SSH layer (local.vpnsync.ssh) against real OpenSSH servers: two small sshd containers (Alpine, keys only) on a
# private Docker network, "jump" reachable from here and "target" only through it, then SSHIntegrationTest and the
# store's StoreIntegrationTest with their addresses and keys, then the containers go. Needs Docker (OrbStack: `orbctl start`).
set -euo pipefail
cd "$(dirname "$0")/.."

image=vpnsync-sshj-test
net=vpnsync-sshj-net-$$
jump=vpnsync-sshj-jump-$$
target=vpnsync-sshj-target-$$
work=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-ssh-test.XXXXXX")
cleanup() {
    docker rm -f "$jump" "$target" >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

docker info >/dev/null 2>&1 || { echo "Docker isn't running (OrbStack: orbctl start)"; exit 1; }

# the image: Alpine's OpenSSH, keys only, forwarding allowed (for the jump), a user "tester"
if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" - >/dev/null <<'EOF'
FROM alpine:3.20
RUN apk add --no-cache openssh-server \
 && adduser -D -s /bin/sh tester && sed -i 's/^tester:!/tester:*/' /etc/shadow \
 && mkdir -p /home/tester/.ssh && chown tester /home/tester/.ssh && chmod 700 /home/tester/.ssh \
 && printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPubkeyAuthentication yes\nAllowTcpForwarding yes\nLogLevel VERBOSE\n' > /etc/ssh/sshd_config.d/test.conf
CMD ["sh", "-c", "ssh-keygen -A >/dev/null && cp /keys/authorized_keys /home/tester/.ssh/ && chown tester /home/tester/.ssh/authorized_keys && chmod 600 /home/tester/.ssh/authorized_keys && exec /usr/sbin/sshd -D -e"]
EOF
fi

# the client's keys: one of each kind it takes
for t in ed25519 ecdsa rsa; do ssh-keygen -q -t $t -N "" -C "vpnsync-test" -f "$work/id_$t"; done
cat "$work"/id_*.pub > "$work/authorized_keys"
chmod 644 "$work/authorized_keys"

docker network create --internal=false "$net" >/dev/null
docker run -d --name "$jump" --network "$net" -p 127.0.0.1::22 -v "$work:/keys:ro" "$image" >/dev/null
docker run -d --name "$target" --network "$net" -v "$work:/keys:ro" "$image" >/dev/null

port=$(docker port "$jump" 22/tcp | head -1 | sed 's/.*://')
target_ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$net\").IPAddress}}" "$target")
hostkey() { # container type
    for _ in $(seq 1 50); do
        docker exec "$1" cat "/etc/ssh/ssh_host_$2_key.pub" 2>/dev/null | awk '{print $1" "$2}' && return 0
        sleep 0.2
    done
    echo "no $2 host key in $1" >&2; return 1
}
jump_ed=$(hostkey "$jump" ed25519)
for _ in $(seq 1 50); do ssh-keyscan -p "$port" 127.0.0.1 >/dev/null 2>&1 && break; sleep 0.2; done

if [ -z "${JAVA_HOME:-}" ] && [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
export VPNSYNC_SSH_TEST=1
export VPNSYNC_SSH_HOST=127.0.0.1
export VPNSYNC_SSH_PORT=$port
export VPNSYNC_SSH_USER=tester
export VPNSYNC_SSH_KEY=$work/id_ed25519
export VPNSYNC_SSH_KEY_ECDSA=$work/id_ecdsa
export VPNSYNC_SSH_KEY_RSA=$work/id_rsa
export VPNSYNC_SSH_HOSTKEY=$jump_ed
export VPNSYNC_SSH_HOSTKEY_ECDSA=$(hostkey "$jump" ecdsa)
export VPNSYNC_SSH_HOSTKEY_RSA=$(hostkey "$jump" rsa)
export VPNSYNC_SSH_HOSTKEY_FP=$(echo "$jump_ed" | ssh-keygen -lf - | awk '{print $2}')
export VPNSYNC_SSH_TARGET_IP=$target_ip
export VPNSYNC_SSH_TARGET_HOSTKEY=$(hostkey "$target" ed25519)
export VPNSYNC_SSH_JUMP_CONTAINER=$jump
export VPNSYNC_SSH_TARGET_CONTAINER=$target

echo "jump 127.0.0.1:$port, target $target_ip (through the jump only)"
(cd "$PWD" && ./gradlew --console=plain --no-configuration-cache :shared:desktopTest --tests 'local.vpnsync.ssh.SSHIntegrationTest' \
    --tests 'local.vpnsync.store.StoreIntegrationTest' --rerun "$@")
for t in ssh.SSHIntegrationTest store.StoreIntegrationTest; do
    results=shared/build/test-results/desktopTest/TEST-local.vpnsync.$t.xml
    [ -f "$results" ] && echo "$t: $(grep -o 'tests="[0-9]*" skipped="[0-9]*" failures="[0-9]*" errors="[0-9]*"' "$results" | head -1)"
done
