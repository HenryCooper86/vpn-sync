#!/usr/bin/env bash
# vpn-sync server newkey, against a real sshd in a throwaway container:
#   tests/server/test_newkey.sh [IMAGE]      (needs docker; debian:12 unless another is named)
# The command runs in the container too, with a scratch settings folder, and logs in to that sshd over 127.0.0.1.
# Nothing is downloaded but the system's packages; every key is made here and thrown away with the container.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
	cd "$(dirname "$0")/../.."
	exec docker run --rm -v "$PWD:/repo:ro" "${1:-debian:12}" bash -c \
		'(apt-get update && apt-get install -y openssh-server openssh-client python3 sudo) >/dev/null 2>&1 || { echo "no packages"; exit 1; }; bash /repo/tests/server/test_newkey.sh --inside'
fi
set +e
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
export VPN_SYNC_CONFIG_DIR=/root/scratch HOME=/root
C=$VPN_SYNC_CONFIG_DIR K=$VPN_SYNC_CONFIG_DIR/keys
vs() { OUT=$(/repo/vpn-sync "$@" </dev/null 2>&1); RC=$?; }
said() { grep -cF -- "$1" <<< "$OUT"; }

# ---- the servers: one sshd as it comes, and one that takes no Ed25519 key
ssh-keygen -A >/dev/null; mkdir -p /run/sshd
/usr/sbin/sshd -E /root/sshd.log -o LogLevel=VERBOSE
/usr/sbin/sshd -E /root/sshd2.log -p 2222 -o PidFile=/run/sshd2.pid -o PubkeyAcceptedAlgorithms=rsa-sha2-512,rsa-sha2-256
HOSTKEY=$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)
pub() { ssh-keygen -y -P '' -f "$1" | cut -d' ' -f1,2; }
user() { # user NAME: who logs in with a new RSA key of its own, in /root/NAME.pem
	useradd -m -s /bin/bash "$1"; usermod -p '*' "$1"; echo "$1 ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/$1"
	ssh-keygen -q -t rsa -b 2048 -m PEM -N '' -C "rsa-$1" -f "/root/$1.pem"
	install -d -m 700 -o "$1" -g "$1" "/home/$1/.ssh"; install -m 600 -o "$1" -g "$1" "/root/$1.pem.pub" "/home/$1/.ssh/authorized_keys"
}
add() { # add SERVER USER [OPTIONS]
	local n=$1 u=$2; shift 2
	vs server add "$n" --host 127.0.0.1 --user "$u" --key "/root/$u.pem" --hostkey-line "$HOSTKEY" "$@"
	[[ $RC == 0 ]] || { echo "FAIL $n wasn't added: $OUT"; exit 1; }
}
logs_in() { # logs_in KEYFILE USER [PORT]: with that key and no other
	ssh -F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -i "$1" -p "${3:-22}" "$2@127.0.0.1" true </dev/null >/dev/null 2>&1 && echo yes || echo no
}
kind() { case "$(head -1 "$1")" in *OPENSSH*) pub "$1" | cut -d' ' -f1 ;; *RSA*) echo rsa-pem ;; *"BEGIN PRIVATE"*) echo pkcs8 ;; *) echo other ;; esac; }
strays() { find "$C" -name '.new.*' -o -name '.key.*' | wc -l; }
AUTH() { echo "/home/$1/.ssh/authorized_keys"; }

# ---- an RSA key, the way Lightsail's default key comes
user anna; add box anna
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOthersOthersOthersOthersOthersOthersOthersO someone\n' >> "$(AUTH anna)"
cp "$(AUTH anna)" /root/auth.before; cp "$C/box.conf" /root/conf.before; cp "$C/known_hosts" /root/known.before; cp "$K/box.pem" /root/key.before
vs probe-info box            # (leaves a shared connection open, as any command does)
ok "a connection to it is shared" "$(find /tmp/vpnsync-0 -type s | wc -l)" 1
vs server newkey box
ok "a server with an RSA key gets a new one" "$RC,$(said 'made a new Ed25519 key for box'),$(said 'still opens the server'),$(said 'share it again')" 0,1,1,1
ok "  stored as an Ed25519 key in OpenSSH's format, for this user only" "$(kind "$K/box.pem"),$(stat -c %a "$K/box.pem")" ssh-ed25519,600
ok "  it logs in" "$(logs_in "$K/box.pem" anna)" yes
ok "  and so does the one before, which is kept" "$(logs_in "$K/box.pem.old" anna),$(cmp "$K/box.pem.old" /root/key.before && echo same),$(stat -c %a "$K/box.pem.old")" yes,same,600
ok "  one line added, the others as they were" "$(head -n 2 "$(AUTH anna)" | cmp - /root/auth.before && echo same),$(wc -l < "$(AUTH anna)"),$(tail -n 1 "$(AUTH anna)")" "same,3,$(pub "$K/box.pem") vpnsync-box"
ok "  the file and folder stay private" "$(stat -c %a:%U "/home/anna/.ssh" "$(AUTH anna)" | paste -sd,)" 700:anna,600:anna
ok "  nothing else in the settings changed" "$(cmp "$C/box.conf" /root/conf.before && cmp "$C/known_hosts" /root/known.before && echo same),$(strays)" same,0
ok "  the shared connection is closed to new commands" "$(find /tmp/vpnsync-0 -type s | wc -l)" 0
: > /root/sshd.log; vs server probe box
ok "  and the next command logs in with the new key" "$RC,$(grep -c 'Accepted publickey for anna.*ED25519' /root/sshd.log),$(grep -c 'Accepted publickey for anna.*RSA' /root/sshd.log)" 0,1,0

# ---- running it again
cp "$(AUTH anna)" /root/auth.before; cp "$K/box.pem" /root/key.before
vs server newkey box
ok "a second run has nothing to do" "$RC,$(said 'already an Ed25519 key'),$(cmp "$(AUTH anna)" /root/auth.before && cmp "$K/box.pem" /root/key.before && echo same),$(kind "$K/box.pem.old")" 0,1,same,rsa-pem

# ---- rename and remove take the kept key along
vs server rename box site
ok "rename moves both keys" "$RC,$(ls "$K" | paste -sd,),$(grep '^SSH_KEY' "$C/site.conf")" "0,site.pem,site.pem.old,SSH_KEY=\"$K/site.pem\""
vs server probe site; ok "  and it still logs in" "$RC" 0
vs server remove site
ok "remove leaves no key behind" "$RC,$(ls -A "$K" | wc -l),$(ls -A "$C" | grep -c '\.conf')" 0,0,0

# ---- authorized_keys without a newline at its end; SSH_KEY pointing somewhere of its own; a PKCS#8 key
user bert; add box bert
printf '%s' "$(cat "$(AUTH bert)")" > "$(AUTH bert)"
ssh-keygen -q -p -m PKCS8 -P '' -N '' -f /root/bert.pem >/dev/null; cp /root/bert.pem /root/mine.pem; chmod 600 /root/mine.pem
sed -i "s|^SSH_KEY=.*|SSH_KEY=\"/root/mine.pem\"|" "$C/box.conf"; cp "$C/box.conf" /root/conf.before; rm "$K/box.pem"
vs server newkey box
ok "no newline at the end: the line goes on its own" "$RC,$(wc -l < "$(AUTH bert)"),$(logs_in /root/bert.pem bert),$(logs_in "$K/box.pem" bert)" 0,2,yes,yes
ok "  a key kept elsewhere stays there, with a copy kept" "$(cmp /root/mine.pem /root/bert.pem && echo same),$(cmp "$K/box.pem.old" /root/bert.pem && echo same),$(kind "$K/box.pem.old")" same,same,pkcs8
ok "  and only SSH_KEY changes in the settings" "$(diff /root/conf.before "$C/box.conf" | grep '^[<>]' | paste -sd'|')" "< SSH_KEY=\"/root/mine.pem\"|> SSH_KEY=\"$K/box.pem\""
vs server remove box

# ---- no authorized_keys yet, where sshd reads another file
user carl; add box carl
mkdir -p /etc/keys; cp /root/carl.pem.pub /etc/keys/carl; rm -rf /home/carl/.ssh; cp "$K/box.pem" /root/key.before; cp "$C/box.conf" /root/conf.before
/usr/sbin/sshd -E /root/sshd3.log -p 2223 -o PidFile=/run/sshd3.pid -o 'AuthorizedKeysFile=/etc/keys/%u'
sed -i 's/^SSH_PORT=.*/SSH_PORT=2223/' "$C/box.conf"; cp "$C/box.conf" /root/conf.before
vs server newkey box
ok "a server that doesn't read that file keeps its key" "$RC,$(said "the new key didn't log in")" 1,1
ok "  the folder and file that were made are private, and without the line" "$(stat -c %a:%U /home/carl/.ssh "$(AUTH carl)" | paste -sd,),$(wc -c < "$(AUTH carl)")" 700:carl,600:carl,0
ok "  this computer as it was" "$(cmp "$K/box.pem" /root/key.before && cmp "$C/box.conf" /root/conf.before && echo same),$(ls "$K"),$(strays)" same,box.pem,0
vs server remove box

# ---- a server that takes no Ed25519 key
user dora; add box dora --port 2222
printf '%s\n' "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOthersOthersOthersOthersOthersOthersOthersO someone" >> "$(AUTH dora)"
cp "$(AUTH dora)" /root/auth.before; cp "$K/box.pem" /root/key.before; cp "$C/box.conf" /root/conf.before
vs server newkey box
ok "a new key that can't log in is taken off again" "$RC,$(said "the new key didn't log in"),$(cmp "$(AUTH dora)" /root/auth.before && echo same),$(stat -c %a:%U "$(AUTH dora)")" 1,1,same,600:dora
ok "  and nothing here changed" "$(cmp "$K/box.pem" /root/key.before && cmp "$C/box.conf" /root/conf.before && echo same),$(ls "$K"),$(strays),$(ls -A /home/dora/.ssh)" same,box.pem,0,authorized_keys
vs server remove box

# ---- an authorized_keys that can't be written
user emma; add box emma
chown root:root "$(AUTH emma)"; chmod 644 "$(AUTH emma)"
cp "$(AUTH emma)" /root/auth.before; cp "$K/box.pem" /root/key.before; cp "$C/box.conf" /root/conf.before
vs server newkey box
ok "a file that can't be written is said" "$RC,$(said "couldn't add the new key"),$(tail -n 1 <<< "$OUT" | grep -c "couldn't add the new key")" 1,1,1
ok "  and everything is as it was" "$(cmp "$(AUTH emma)" /root/auth.before && cmp "$K/box.pem" /root/key.before && cmp "$C/box.conf" /root/conf.before && echo same),$(ls "$K"),$(strays)" same,box.pem,0
vs server remove box

# ---- the present key has to log in first
user fred; add box fred
: > "$(AUTH fred)"; cp "$K/box.pem" /root/key.before
vs server newkey box
ok "with a key that doesn't log in, nothing is done" "$RC,$(said "couldn't log in to box with the key it has"),$(wc -c < "$(AUTH fred)"),$(cmp "$K/box.pem" /root/key.before && echo same)" 1,1,0,same
vs server remove box

# ---- through a jump server
user gina; user hans; add hop gina; add inner hans --jump hop --private-ip 127.0.0.1
sed -i '/^HOST=/s/=.*/=/' "$C/inner.conf"; rm -f "$C/inner.last-ip"
cp "$(AUTH gina)" /root/auth.before
vs server newkey inner
ok "through a jump server too" "$RC,$(said 'trying 127.0.0.1 via hop'),$(kind "$K/inner.pem"),$(logs_in "$K/inner.pem" hans)" 0,1,ssh-ed25519,yes
ok "  the jump server is left as it was" "$(cmp "$(AUTH gina)" /root/auth.before && echo same),$(kind "$K/hop.pem")" same,rsa-pem

echo; [[ $fails == 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
