#!/usr/bin/env bash
# The Pocket ID add-on, for real: it downloads the real program (two releases, checked against their SHA-256) and runs it
# in a container with systemd, with a second container as a stranger on the same network. Who becomes its admin, the
# one-time link, what leaves the server, its certificate, updates and failed ones, backup and restore, the name, removal;
# and restores, updates and changes of name that are cut off at each of their steps.
#   tests/server/test_pocketid.sh [24.04 | debian:12]      (needs docker, and the network: each release is downloaded once,
#                                                           checked, and handed to the other installs by a web server here)
# VPNSYNC_POCKETID_CACHE=FOLDER keeps the releases there for the next run (which then asks for no newer one).
# Stand-ins: Let's Encrypt (lego: a certificate of a made-up authority), DuckDNS and the public resolvers (curl, getent),
# WireGuard, which a restore wants running, and the passkey itself, which only a browser can make: a row in Pocket ID's
# database takes its place. Everything it makes is called vpnsync-pocketid-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
T=vpnsync-pocketid
[[ $# -gt 0 ]] || set -- 24.04
OLDER=3.4.0          # the release before the one the add-on was made with
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
tmp=$(mktemp -d); cache=${VPNSYNC_POCKETID_CACHE:-$tmp/cache}; mkdir -p "$cache"
wipe() { docker rm -f $T-srv $T-stranger >/dev/null 2>&1; docker network rm $T-a >/dev/null 2>&1; }
trap 'wipe; docker rmi -f $T-img >/dev/null 2>&1; rm -rf "$tmp"' EXIT
s() { docker exec -i $T-srv bash -c "$1"; }
x() { docker exec -i $T-stranger bash -c "$1"; }
boot() { for _ in $(seq 60); do s 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && break; sleep 1; done; s 'mount --make-rshared /'; }          # (as on a server; systemd hands a unit its certificate through a mount)

image() { # image BASE: with systemd and what a VPN Sync server has
	local f="$tmp/img"; rm -rf "$f"; mkdir "$f"
	cat > "$f/Dockerfile" <<D
FROM $1
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl curl procps qrencode ca-certificates tar >/dev/null 2>&1
CMD ["/sbin/init"]
D
	docker build -q -t $T-img "$f" >/dev/null || { echo "FAIL no image for $1"; fails=$((fails + 1)); return 1; }
}

NAME=home-lab.duckdns.org OTHER=other-lab.duckdns.org P=8449 A=/etc/vpn-sync/addons V=/var/lib/vpnsync-pocketid
start() { # a server with WireGuard's devices (WireGuard itself isn't running), without dynamic DNS
	docker rm -f $T-srv >/dev/null 2>&1
	docker network inspect $T-a >/dev/null 2>&1 || docker network create $T-a >/dev/null
	docker run -d --name $T-srv --privileged --cgroupns private --network $T-a --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" -v "$cache:/cache" $T-img >/dev/null
	IP=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-a\").IPAddress}}" $T-srv)
	boot
	s "install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons
		install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
		echo $IP | tee /run/ip > /var/lib/vpn-sync/endpoint; : > /run/dns; : > /run/lego-calls; touch /root/vpn-setup/wireguard-install.sh
		printf '# ENDPOINT $IP\n[Interface]\nAddress = 10.66.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
		printf '# BEGIN_PEER phone\n[Peer]\nPublicKey = P\nAllowedIPs = 10.66.0.2/32\n# END_PEER phone\n' >> /etc/wireguard/wg0.conf; printf '[Interface]\nAddress = 10.66.0.2/24\n[Peer]\nEndpoint = $IP:51820\n' > /root/vpn-setup/phone.conf; chmod 600 /etc/wireguard/wg0.conf /root/vpn-setup/phone.conf
		openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 99 -keyout /root/ca.key -out /root/ca.pem -subj '/CN=made up' 2>/dev/null"
	s 'cat > /etc/systemd/system/wg-quick@.service' <<'U'
[Service]
ExecStart=/usr/bin/python3 -c "import socket, time; s = socket.socket(2, 2); s.bind(('', 51820)); time.sleep(1e9)"
U
	# Let's Encrypt: good for /run/days days; nothing while /run/no-lego is there. It needs TCP 80, for 8 seconds with /run/slow-lego
	s 'cat > /usr/local/bin/lego; chmod +x /usr/local/bin/lego' <<'U'
#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in --path) p=$2 ;; --domains) d=$2 ;; esac; shift; done
echo "$p $d" >> /run/lego-calls
[ ! -e /run/no-lego ] || exit 1
[ ! -e /run/slow-lego ] || python3 -c "import socket, time; s = socket.create_server(('', 80)); time.sleep(8)" || exit 1
mkdir -p "$p/certificates" "$p/accounts"; c="$p/certificates/$d" t=DNS; [[ "$d" =~ [a-z] ]] || t=IP
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$c.key" -subj /CN=x -out /run/lego.csr 2>/dev/null
openssl x509 -req -in /run/lego.csr -CA /root/ca.pem -CAkey /root/ca.key -CAcreateserial -days "$(cat /run/days 2>/dev/null || echo 90)" -extfile <(echo "subjectAltName=$t:$d") -out "$c.crt" 2>/dev/null
U
	# DuckDNS, the public resolvers and this server's own; which release of Pocket ID is the newest (/run/release); a set-up page
	# that's still open (/run/setup-open); all else is asked for real
	s 'cat > /usr/local/bin/getent; chmod +x /usr/local/bin/getent' <<'U'
#!/bin/bash
[ "$1" = ahostsv4 ] || exec /usr/bin/getent "$@"
ip=$(awk -v n="$2" '$1==n {print $2}' /run/dns | tail -1); [ -n "$ip" ] || exit 2
printf '%s       STREAM %s\n' "$ip" "$2"
U
	s 'cat > /usr/local/bin/curl; chmod +x /usr/local/bin/curl' <<'U'
#!/bin/bash
conf="" out="" url="" a=("$@")
while [ $# -gt 0 ]; do case "$1" in -K) conf=$(cat; echo .); conf=${conf%.}; K=1; shift ;; -o) out=$2; shift ;; http*://*) url=$1 ;; esac; shift; done
case "$url$conf" in
*https://www.duckdns.org/update*)
	d=$(sed 's/.*domains=\([^&]*\).*/\1/;q' <<< "$conf"); ip=$(sed 's/.*ip=\([^&"]*\).*/\1/;q' <<< "$conf")
	echo "$d.duckdns.org $ip" >> /run/dns; echo OK; exit ;;
*checkip.amazonaws.com*|*ipify*|*icanhazip*) cat /run/ip; exit ;;
https://cloudflare-dns.com/*|https://dns.google/*)
	n=$(sed 's/.*name=\([^&]*\).*/\1/' <<< "$url"); ip=$(awk -v n="$n" '$1==n {print $2}' /run/dns | tail -1)
	printf '{"Status":0,"Answer":[{"name":"%s.","type":1,"TTL":60,"data":"%s"}]}\n' "$n" "$ip"; exit ;;
http://localhost/api/signup/setup) if [ -e /run/setup-open ]; then printf '{}\n200\n'; exit; fi ;;
*/repos/pocket-id/pocket-id/releases/latest) if [ -s /run/release ]; then if [ -n "$out" ]; then cp /run/release "$out"; else cat /run/release; fi; exit; fi ;;
esac
if [ -n "${K:-}" ]; then printf '%s' "$conf" | /usr/bin/curl "${a[@]}"; else exec /usr/bin/curl "${a[@]}"; fi
U
	# release VERSION: that one is the newest. newest: what GitHub says (after "release keep", which keeps the program that's
	# installed: that one). broken: a made-up 9.9.9 that changes the database and doesn't start. next VERSION: a made-up
	# 9.9.8, which is that one by another name
	s 'cat > /root/release; chmod +x /root/release' <<'U'
#!/bin/bash
a=arm64; [ "$(uname -m)" != x86_64 ] || a=amd64; f=pocket-id_linux_$a d=/srv/r/${1:?}
mkdir -p "$d"
case "$1" in
keep) v=$(/opt/pocket-id/pocket-id version); v=${v#pocket-id }; cp /opt/pocket-id/pocket-id "/cache/$f-$v" && echo "$v" > /cache/newest; exit ;;
newest) : > /run/release; [ -s /cache/newest ] || exit 0; v=$(cat /cache/newest); ln -sf "/cache/$f-$v" "$d/$f" ;;
broken) printf '#!/bin/bash\n[ "$1" != version ] || { echo "pocket-id 9.9.9"; exit; }\nfor f in /var/lib/vpnsync-pocketid/data/pocket-id.db*; do echo broken > $f; done\nexit 1\n' > "$d/$f"; v=9.9.9 ;;
next) printf '#!/bin/bash\n[ "$1" != version ] || { echo "pocket-id 9.9.8"; exit; }\nexec %s "$@"\n' "/cache/$f-$2" > "$d/$f"; v=9.9.8 ;;
*)	v=$1 u=https://github.com/pocket-id/pocket-id/releases/download/v$1
	if [ ! -s "/cache/$f-$v" ]; then
		sum=$(/usr/bin/curl -fsSL "$u/checksums.txt" | awk -v f=$f '{ sub(/.*\//, "", $2); if ($2 == f) print $1 }')
		/usr/bin/curl -fsSL -o /cache/new "$u/$f" && [ "$(sha256sum < /cache/new | cut -d' ' -f1)" = "$sum" ] || exit 1
		chmod 755 /cache/new; mv /cache/new "/cache/$f-$v"
	fi
	ln -sf "/cache/$f-$v" "$d/$f" ;;
esac
systemctl is-active -q files || { systemd-run -q --unit=files python3 -m http.server 8099 --bind 127.0.0.1 --directory /srv/r; sleep 1; }
printf '{"tag_name":"v%s","assets":[{"name":"%s","digest":"sha256:%s","browser_download_url":"http://127.0.0.1:8099/%s/%s"}]}' "$v" $f "$(sha256sum < "$d/$f" | cut -d' ' -f1)" "$1" $f > /run/release
U
	# cut N PROGRAM...: the program and what it runs are killed before the Nth of their commands that changes something (as listed
	# in /run/cuts), as when the power goes. AT=PATTERN: before the first that looks like that
	s 'cat > /root/cut; chmod +x /root/cut' <<'U'
#!/bin/bash
# (not exec: as this shell's child setsid never has to fork, so what is killed is the program itself and the status is 137
# wherever this runs; a setsid that forked would say 9)
export CUT=$1; shift; : > /run/cuts; BASH_ENV=/root/cut.env setsid -w "$@"; exit $?
U
	s 'cat > /root/cut.env' <<'U'
case "${0##*/}" in
pocketid.sh|vpn-update|bash)          # (bash 5.1 has the script's name only after this)
	CUTS='^(systemctl (stop|start|restart)|timeout|mv|rm|ln|cp|touch|install|data_dir|put|write_env|echo "?\$(1|was|tried)"?) '
	cut_here() {
		case "${0##*/}" in pocketid.sh|vpn-update) ;; *) return 0 ;; esac
		if [[ -n "${AT:-}" ]]; then [[ ! "$1" =~ $AT ]] || kill -9 0; return 0; fi
		[[ "$1 " =~ $CUTS ]] || return 0
		echo "$1" >> /run/cuts; (( $(wc -l < /run/cuts) < CUT )) || kill -9 0
	}
	set -T; trap 'cut_here "$BASH_COMMAND"' DEBUG ;;
esac
U
	# what the tests ask of it. web PATH [CURL OPTIONS]: as a browser would, by its name and with its certificate checked
	s 'cat > /root/f' <<'U'
A=/etc/vpn-sync/addons V=/var/lib/vpnsync-pocketid
name() { sed -n 's/^name=//p' $A/pocketid/conf; }
web() { local p=$1; shift; /usr/bin/curl -s -m 20 --cacert /root/ca.pem --resolve "$(name):${PORT:-8449}:127.0.0.1" -H 'Content-Type: application/json' "$@" "https://$(name):${PORT:-8449}$p"; }
code() { web "$@" -o /dev/null -w '%{http_code}'; }
info() { vpn-addon info pocketid | sed -n "s/^$1=//p"; }
signin() { local l; l=${1:-$(info SIGNIN)}; web /api/one-time-access-token -c /root/jar -d "{\"token\":\"${l##*/}\"}" "${@:2}"; }
key() { python3 -I -c 'import json, sys
d = json.load(sys.stdin)
for k in sys.argv[1:]: d = d[int(k)] if isinstance(d, list) else d.get(k)
print(d)' "$@" 2>/dev/null; }
db() { runuser -u vpnsync-pocketid -- python3 -I -c 'import sqlite3, sys
c = sqlite3.connect("/var/lib/vpnsync-pocketid/data/pocket-id.db", timeout=20)
print(",".join(str(v) for r in c.execute(sys.argv[1]).fetchall() for v in r)); c.commit()' "$1"; }
# (a stand-in for a passkey: only a browser with an authenticator can make a real one)
passkey() { db "INSERT INTO webauthn_credentials (id, created_at, name, credential_id, public_key, attestation_type, transport, user_id) SELECT lower(hex(randomblob(16))), $(date +%s), 'stand-in', randomblob(16), randomblob(16), 'none', '[]', id FROM users WHERE username = 'admin'"; }
served() { openssl s_client -connect 127.0.0.1:8449 -servername "$(name)" </dev/null 2>/dev/null | openssl x509 -noout -fingerprint; }
pid() { systemctl show -p MainPID --value vpnsync-pocketid; }
mem() { awk '/^VmRSS/ { printf "%d MB", $2 / 1024 }' /proc/$(pid)/status; }
busy() { systemctl is-active vpnsync-pocketid-renew.service vpnsync-pocketid-failed.service | grep -q activating; }
settled() { local _; for _ in $(seq 60); do busy || { sleep 1; busy || return 0; }; sleep 1; done; }
tool() { bash /usr/local/lib/vpn-sync/addons/pocketid.sh "$@"; }
state() { systemctl is-active vpnsync-pocketid; }
# (its own failure starts what puts right what was cut off)
calm() { sleep 1; settled; for _ in $(seq 40); do case "$(state)" in active|failed|inactive) break ;; esac; sleep 1; done; }
# up: once it answers (the server just started, or something is being settled)
up() { local _; for _ in $(seq 100); do [ "$(code /healthz)" != 204 ] || { echo up; return; }; sleep 1; done; echo down; }
ada() { if [ $# -gt 0 ]; then db "UPDATE users SET first_name = '$1' WHERE username = 'ada'" >/dev/null; else db "SELECT first_name FROM users WHERE username = 'ada' AND EXISTS (SELECT 1 FROM users WHERE is_admin)"; fi; }
left() { find / -xdev \( -path /proc -o -path /repo \) -prune -o -iname '*pocket*' -print 2>/dev/null | grep -vE '^(/usr/local/lib/vpn-sync/addons/pocketid.sh$|/usr/share/mime/|/srv/r/)'; getent passwd vpnsync-pocketid; iptables -S | grep -E 'dport (8449|80) '; ls /etc/vpn-sync/addons; }
U
}
f() { s ". /root/f; $1"; }
# someone on the network who asks for the set-up page all the time. knocked: how often they were let in
knock() { x "rm -f /tmp/stop /tmp/seen; cat > /tmp/try; bash /tmp/try > /dev/null 2>&1 &" <<U
while [ ! -e /tmp/stop ]; do for u in https http; do
	echo "\$u \$(curl -sk -m 2 -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"username":"evil","firstName":"Evil","email":"evil@example.org"}' \$u://$IP:$P/api/signup/setup)" >> /tmp/seen
done; done
U
}
knocked() { x 'touch /tmp/stop; sleep 3; [ $(wc -l < /tmp/seen) -gt 20 ] || echo "too few"; grep -vcE " (000|4[0-9][0-9]|503)$" /tmp/seen'; }
ddns() { s "echo 0123456789abcdef-TOKEN-fedcba9876543210 | vpn-ddns set duckdns $1" > "$tmp/ddns" 2>&1; }

# a stand-in for mv, which can't put a restore's old data back
bad_mv() { s 'cat > /usr/local/bin/mv; chmod +x /usr/local/bin/mv' <<'U'
#!/bin/bash
case "$*" in *data.old*/data) exit 1 ;; esac
exec /usr/bin/mv "$@"
U
}
# (from where Pocket ID is about to be stopped)
first_cut() { s 'grep -nE "stopping|^systemctl stop" /root/cuts | head -n 1 | cut -d: -f1'; }
# an update is cut off at each of its steps, from when it stops Pocket ID. The server starts again; someone uses it, it's
# stopped, and the next update is done: what they did has to be there
cut_updates() {
	local n first last bad="" got
	s "/root/release next $OLDER; cp /opt/pocket-id/pocket-id /root/older; /root/cut 9999 vpn-update apply pocketid; cp /run/cuts /root/cuts" > "$tmp/o" 2>&1
	first=$(first_cut); last=$(s 'wc -l < /root/cuts')
	for n in $(seq "${first:-1}" "$last"); do
		s 'systemctl stop vpnsync-pocketid; cp /root/older /opt/pocket-id/new; mv /opt/pocket-id/new /opt/pocket-id/pocket-id; systemctl start vpnsync-pocketid'; f "ada Before$n"
		s "/root/cut $n vpn-update apply pocketid" >/dev/null 2>&1; got=$?
		s 'systemctl start vpnsync-pocketid' >/dev/null 2>&1; f calm
		got+=",$(f 'code /healthz'),$(f ada)"; [[ "$got" == "137,204,Before$n" ]] || bad+=" $n:$got"
		f "sleep 2; ada After$n"; s 'systemctl stop vpnsync-pocketid; vpn-update apply pocketid' >/dev/null 2>&1; got="$?,$(f state)"
		s 'systemctl start vpnsync-pocketid' >/dev/null 2>&1
		got+=",$(f 'code /healthz'),$(f ada),$(s '/opt/pocket-id/pocket-id version')"; [[ "$got" == "0,inactive,204,After$n,pocket-id 9.9.8" ]] || bad+=" $n:$got"
	done
	ok "an update cut off at each of its $(( last - first + 1 )) steps: nothing is lost, then or by the next one" "$bad" ""
	s 'rm -rf /var/tmp/vpn-update.*'          # (the downloads of those; the system clears that folder by age)
	s 'systemctl stop vpnsync-pocketid; mv /root/older /opt/pocket-id/pocket-id; systemctl start vpnsync-pocketid'; f 'ada Ada'
}
# a restore is cut off at each of its steps, from when it stops the one that's here; the server starts again, and the restore
# is tried again and fails (that settles it, when the start hasn't). Pocket ID has to have its data (what was here, or the backup's once it was up with that), and
# whoever knocks all the while must never find the set-up page
cut_restores() {
	local n first last bad="" got had="" r="bash /usr/local/lib/vpn-sync/addons/pocketid.sh restore"
	s 'mkdir -p /root/b /root/bad; tar xzf /root/b.tgz -C /root/b; tar xzf /root/bad.tgz -C /root/bad' 2>/dev/null
	s "/root/cut 9999 $r /root/b/addons/pocketid; cp /run/cuts /root/cuts" > "$tmp/o" 2>&1
	first=$(first_cut); last=$(s 'wc -l < /root/cuts')
	knock
	for n in $(seq "${first:-1}" "$last"); do
		f 'ada Here'; s "/root/cut $n $r /root/b/addons/pocketid" >/dev/null 2>&1; got=$?
		s 'systemctl start vpnsync-pocketid' >/dev/null 2>&1; f calm
		s "$r /root/bad/addons/pocketid" >/dev/null 2>&1; got+=",$?,$(f 'code /healthz'),$(f ada)"
		case "$got" in 137,1,204,Here) had+=h ;; 137,1,204,Ada) had+=b ;; *) bad+=" $n:$got" ;; esac
		# (it was lost: another one for the next step)
		[[ "$got" == *,204,Here || "$got" == *,204,Ada ]] || s "$r /root/b/addons/pocketid" >/dev/null 2>&1
	done
	ok "a restore cut off at each of its $(( last - first + 1 )) steps, and one after it that fails: its data is there" "$bad" ""
	ok "  what was here until the backup's was up, then that" "$(sed -E 's/^h+b+$/yes/' <<< "$had")" yes
	ok "  and nobody was let in to the set-up page" "$(knocked)" 0
	ok "  nothing is left of it" "$(s "ls $V $A/pocketid | paste -sd' '")" "$A/pocketid: conf env key lego loaded  $V: data tls"
	# the same with the server going off for real, between the old data and the new
	f 'ada Here'; s "cp -a /run/ip /run/dns /root/; AT='^mv ..new. ' /root/cut 0 $r /root/b/addons/pocketid" >/dev/null 2>&1; got=$?
	docker kill $T-srv >/dev/null; docker start $T-srv >/dev/null; boot; s 'cp -a /root/ip /root/dns /run/; : > /run/lego-calls; /root/release newest'; f 'calm; calm'
	ok "the server goes off between the old data and the new: when it's on again, so is Pocket ID, as it was" "$got,$(f 'code /healthz'),$(f ada),$(s "ls $V | paste -sd' '")" "137,204,Here,data tls"
	# a backup from another server has another key: Pocket ID can't start with the old key and the new data. Nothing is done
	# after it's cut off but what the server does when it's on again
	s 'mkdir -p /root/o; tar xzf /root/other.tgz -C /root/o' 2>/dev/null; bad="" had=""
	s "/root/cut 9999 $r /root/o/addons/pocketid; cp /run/cuts /root/cuts; $r /root/b/addons/pocketid" > "$tmp/o" 2>&1
	ok "(a backup from another server has another key)" "$(s "cmp -s /root/b/addons/pocketid/key /root/o/addons/pocketid/key; echo \$?"),$(f 'up; ada' | paste -sd, -)" 1,up,Ada
	first=$(first_cut); last=$(s 'wc -l < /root/cuts')
	for n in $(seq "${first:-1}" "$last"); do
		f 'ada Here'; s "/root/cut $n $r /root/o/addons/pocketid" >/dev/null 2>&1; got=$?
		s 'systemctl start --no-block vpnsync-pocketid' >/dev/null 2>&1
		got+=",$(f 'sleep 1; up; ada' | paste -sd, -)"
		case "$got" in 137,up,Here) had+=h ;; 137,up,Other) had+=b ;; *) bad+=" $n:$got" ;; esac
		[[ "$got" == *,up,Here ]] || s "$r /root/b/addons/pocketid" >/dev/null 2>&1
	done
	ok "one with another key cut off at each of its $(( last - first + 1 )) steps: it's soon up, by itself" "$bad" ""
	ok "  with what was here until the backup's was up, then that" "$(sed -E 's/^h+b+$/yes/' <<< "$had")" yes
	s "$r /root/b/addons/pocketid" >/dev/null 2>&1; f 'ada Here'
	s "cp -a /run/ip /run/dns /root/; AT='^write_env' /root/cut 0 $r /root/o/addons/pocketid" >/dev/null 2>&1; got=$?,$(s "ls -d $V/data.old | wc -l")
	docker kill $T-srv >/dev/null; docker start $T-srv >/dev/null; boot; s 'cp -a /root/ip /root/dns /run/; : > /run/lego-calls; /root/release newest'
	ok "the server goes off with the new data and the old key: when it's on again, Pocket ID soon is, as it was" "$got,$(f 'up; ada' | paste -sd, -),$(s "ls $V | paste -sd' '")" "137,1,up,Here,data tls"

	# killed as soon as it's stopped, before anything else: it runs again without a restart of the server
	for n in "restore /root/b/addons/pocketid" freeze; do
		s "AT='^echo .{1,2}(was|tried|1).? >' /root/cut 0 bash /usr/local/lib/vpn-sync/addons/pocketid.sh $n" >/dev/null 2>&1; got="$?,$(f state)"
		s 'systemctl start vpnsync-pocketid-renew' >/dev/null 2>&1; ok "${n%% *} is killed when it has just stopped it: the next renewal starts it" "$got,$(f state),$(s 'systemctl start vpnsync-pocketid'; f 'up; ada' | paste -sd, -),$(s "ls $V | paste -sd' '")" "137,inactive,active,up,Here,data tls"
	done

	# what is there goes back before anything is removed: cut off between the two names of the data, with the program not changed yet
	s "cp -a $V/data /root/kept-data"
	for n in "" "ln /opt/pocket-id/pocket-id /opt/pocket-id/pocket-id.vpnsync-old;"; do
		s "systemctl stop vpnsync-pocketid; cd $V; mv data data.import.undone; cp -a data.import.undone data.before; $n echo 1 > $A/pocketid/untried"
		f 'tool settle' >/dev/null 2>&1; ok "its data has only its two other names${n:+ (and the program a second one)}: it has it again, and runs" "$(s "ls $V /opt/pocket-id | paste -sd' '"),$(f state)" "/opt/pocket-id: pocket-id  $V: data tls,active"
		s "[ -d $V/data ] || cp -a /root/kept-data $V/data; systemctl start vpnsync-pocketid" 2>/dev/null
	done
	# a step of settling that fails (a stand-in for mv): what comes after it doesn't remove what isn't back yet
	s "AT='^mv ..new. ' /root/cut 0 $r /root/b/addons/pocketid" >/dev/null 2>&1
	bad_mv
	s 'vpn-backup create > /dev/null' > "$tmp/o" 2>&1; got=$?,$(s "ls -d $V/data.old $A/pocketid/restoring 2>/dev/null | wc -l"),$(grep -c "^Pocket ID: what was cut off isn't settled yet: a step of that failed\. Nothing was removed" "$tmp/o")
	n=$(s 'wc -l < /run/lego-calls'); s "c=$A/pocketid/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; bash /usr/local/lib/vpn-sync/addons/pocketid.sh renew" >/dev/null 2>&1
	ok "while a step of settling fails, its certificate is renewed all the same, and nothing else" "$?,$(( $(s 'wc -l < /run/lego-calls') - n )),$(s "cmp $A/pocketid/lego/certificates/$NAME.crt $V/tls/cert.pem && ls -d $V/data.old | wc -l"),$(f state)" 1,1,1,inactive
	s "rm /usr/local/bin/mv; systemctl start vpnsync-pocketid-renew" >/dev/null 2>&1; ok "a step of settling fails: nothing is removed, and the next time it's settled" "$got,$(f state),$(f ada),$(s "ls $V | paste -sd' '")" "0,2,1,active,Here,data tls"
	# the same as a restore fails (the key isn't its data's) and takes itself back
	s "[ -d $V/data ] || cp -a /root/kept-data $V/data; systemctl start vpnsync-pocketid; mkdir /root/k; cp /root/b/addons/pocketid/conf /root/k; openssl rand -base64 32 > /root/k/key; tar -C /root/kept-data -czf /root/k/files.tar.gz ." 2>/dev/null
	bad_mv
	s "$r /root/k" > "$tmp/o" 2>&1; got=$?,$(tail -n 1 "$tmp/o"),$(f settled; s "ls -d $V/data.old | wc -l")
	s "rm /usr/local/bin/mv; systemctl start vpnsync-pocketid-renew" >/dev/null 2>&1; ok "a restore fails, and so does a step of its way back: it says so, and the next time it's back" "$got,$(f state),$(f ada),$(s "ls $V | paste -sd' '")" "70,what was here isn't back yet either, as a step of that failed. Its data is in $V, and that is tried again,1,active,Here,data tls"
	s "[ -d $V/data ] || cp -a /root/kept-data $V/data; systemctl start vpnsync-pocketid; mkdir /root/m; cd /root/m; tar xzf /root/b.tgz; rm addons/pocketid/*; cp /root/k/* addons/pocketid/; tar czf /root/k.tgz manifest \$(ls | grep -v manifest)" 2>/dev/null
	bad_mv; s "vpn-backup restore --ip $IP < /root/k.tgz" > "$tmp/o" 2>&1
	ok "  through vpn-backup: it doesn't say that it's here as it was" "$?,$(grep "Pocket ID wasn't restored" "$tmp/o"),$(grep -c '^RESTORED=' "$tmp/o")" "0,! Pocket ID wasn't restored: what was here isn't back yet either, as a step of that failed. Its data is in $V, and that is tried again,1"
	f settled; s "rm /usr/local/bin/mv; systemctl start vpnsync-pocketid-renew" >/dev/null 2>&1; ok "  and then it's back" "$(f state),$(f ada),$(s "ls $V | paste -sd' '")" "active,Here,data tls"
	s "[ -d $V/data ] || cp -a /root/kept-data $V/data; rm -r /root/kept-data /root/k /root/k.tgz /root/m; systemctl start vpnsync-pocketid" 2>/dev/null
	f 'ada Ada'; s 'rm -r /root/b /root/bad /root/o'
}

pocketid() {
	local rc link k n was
	echo "== Pocket ID on $1"
	image "$1" || return
	wipe; start

	# ---- what it wants first
	ok "it's in the catalog, with the port of its certificate's checks" "$(s 'vpn-addon catalog' | awk -F'\t' '$2=="pocketid" {print $3, $4, $5, $6}')" "service 0 tcp 8449 tcp 80 Pocket ID"
	s 'vpn-addon install pocketid --accept-tos' > "$tmp/o" 2>&1; ok "without dynamic DNS: refused, in a sentence" "$?,$(grep -c "^Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one$" "$tmp/o")" 1,1
	ddns home-lab; ok "(dynamic DNS is on)" "$?,$(s 'vpn-ddns status' | cut -f2,4)" "0,on	$NAME"
	s 'vpn-addon install pocketid' > "$tmp/o" 2>&1; ok "without Let's Encrypt's terms: refused" "$?,$(grep -c 'needs --accept-tos: read https://letsencrypt.org/repository/ first' "$tmp/o"),$(s 'wc -l < /run/lego-calls')" 1,1,0
	s 'vpn-addon install pocketid --accept-tos --port 80' > "$tmp/o" 2>&1; ok "on TCP 80: refused" "$?,$(grep -c "TCP 80 is for the certificate's checks" "$tmp/o")" 1,1
	s "mkdir $A/adguard; echo 80 > $A/adguard/web-port; printf 'ID=adguard\nNAME=\"AdGuard Home\"\nPORTS=\"\"\n' > $A/adguard.conf; systemd-run -q --unit=panel python3 -m http.server 80; sleep 1; vpn-addon install pocketid --accept-tos" > "$tmp/o" 2>&1
	ok "beside AdGuard Home's panel on TCP 80: refused, and it says what to do" "$?,$(paste -sd'|' "$tmp/o")" "1,AdGuard Home's panel has TCP 80, which the certificate checks need: remove AdGuard Home and install it again after this (its panel then uses 3001)|vpn-addon: Pocket ID didn't install"
	s 'systemctl stop panel; rm -r /etc/vpn-sync/addons/adguard /etc/vpn-sync/addons/adguard.conf'
	s 'touch /run/no-lego; vpn-addon install pocketid --accept-tos; rc=$?; rm /run/no-lego; exit $rc' > "$tmp/o" 2>&1
	ok "without a certificate: not installed, and nothing is left" "$?,$(grep -c "Let's Encrypt didn't give a certificate for $NAME" "$tmp/o"),$(f left)" 1,1,

	s 'systemd-run -q --unit=held flock /run/vpn-sync-lego.lock sleep 900; sleep 1; LEGO_WAIT=2 vpn-addon install pocketid --accept-tos' > "$tmp/o" 2>&1
	ok "another renewal has TCP 80 all the time: that's the reason it gives, and nothing is left" "$?,$(grep -c '^another renewal is under way; try again in a few minutes$' "$tmp/o"),$(grep -c 'is TCP 80 open' "$tmp/o"),$(f left)" 1,1,0,
	s '( LEGO_WAIT=8 vpn-sub enable lab --accept-tos; echo "$?" ) > /tmp/sub 2>&1 & sleep 4; flock -n /run/vpn-sync.lock true; echo $?; wait' > "$tmp/o" 2>&1
	ok "  subscriptions wait for it too, and hold up no other change meanwhile" "$(cat "$tmp/o"),$(s 'paste -sd, /tmp/sub')" "0,another renewal is under way; try again in a few minutes,75"; s 'systemctl stop held'

	# ---- an older one first: updates
	s "/root/release $OLDER && vpn-addon install pocketid --accept-tos" > "$tmp/o" 2>&1; ok "the release before: installed" "$?,$(s '/opt/pocket-id/pocket-id version')" "0,pocket-id $OLDER"; grep -q '^INSTALLED=pocketid' "$tmp/o" || tail -n 8 "$tmp/o"
	f 'signin >/dev/null; web /api/admin/users -b /root/jar -d "{\"username\":\"ada\",\"firstName\":\"Ada\"}" >/dev/null'; ok "(its admin adds someone)" "$(f 'db "SELECT username FROM users ORDER BY username"')" ada,admin
	s '/root/release broken; vpn-update apply pocketid' > "$tmp/o" 2>&1; ok "a newer one that breaks the database and doesn't start: not updated" "$?,$(grep -c 'putting Pocket ID .* back' "$tmp/o"),$(grep -c 'Pocket ID runs again, as before' "$tmp/o")" 70,1,1
	ok "  the old one runs, with its data" "$(s '/opt/pocket-id/pocket-id version'),$(f 'code /healthz'),$(f 'db "SELECT username FROM users ORDER BY username"'),$(s "ls $V /opt/pocket-id | paste -sd' '")" "pocket-id $OLDER,204,ada,admin,/opt/pocket-id: pocket-id  $V: data tls"
	s 'vpn-addon service pocketid stop >/dev/null; vpn-update apply pocketid' > "$tmp/o" 2>&1; ok "the same while it's stopped: not updated either, and it stays stopped" "$?,$(f state),$(s '/opt/pocket-id/pocket-id version'),$(s "ls $V /opt/pocket-id | paste -sd' '")" "70,inactive,pocket-id $OLDER,/opt/pocket-id: pocket-id  $V: data tls"
	s 'vpn-addon service pocketid start' >/dev/null; ok "  with its data" "$(f 'code /healthz'),$(f 'db "SELECT username FROM users ORDER BY username"')" 204,ada,admin
	cut_updates
	s '/root/release newest; vpn-update check --now' > "$tmp/o" 2>&1; ok "the newest is found" "$(grep '^UPDATE	pocketid' "$tmp/o" | cut -f3,4,6),$(s 'vpn-status' | awk -F'\t' '$1=="UPKEEP" {print $4}')" "Pocket ID	$OLDER	1,1"
	# (as a power cut in the middle of one leaves it: the new program in place, the database half changed)
	s "bash /usr/local/lib/vpn-sync/addons/pocketid.sh freeze; cd /opt/pocket-id; ln pocket-id pocket-id.vpnsync-old; printf '#!/bin/bash\nexit 1\n' > new; chmod 755 new; mv new pocket-id; for f in $V/data/pocket-id.db*; do echo broken > \$f; done; systemctl start vpnsync-pocketid 2>/dev/null"
	s 'vpn-update apply all' > "$tmp/o" 2>&1; ok "and applied, also after one that was cut off half way" "$?,$(grep '^UPDATED' "$tmp/o" | cut -f2,3),$(f 'code /healthz')" "0,pocketid	$OLDER,204"
	n=$(s '/opt/pocket-id/pocket-id version'); echo "     (from $OLDER to ${n#pocket-id })"
	ok "  with its data, and without the copy from before" "$(f 'db "SELECT username FROM users ORDER BY username"'),$(s "ls $V /opt/pocket-id | paste -sd' '")" "ada,admin,/opt/pocket-id: pocket-id  $V: data tls"
	s 'vpn-update apply pocketid' > "$tmp/o" 2>&1; ok "  again: it's current" "$?,$(cut -f1,2 "$tmp/o")" "0,CURRENT	pocketid"
	s '/root/release keep'
	# (as one leaves it that was cut off after the new one was up; it has run since, and was stopped)
	s "bash /usr/local/lib/vpn-sync/addons/pocketid.sh freeze; cp /cache/*-$OLDER /opt/pocket-id/pocket-id.vpnsync-old; systemctl start vpnsync-pocketid"; f 'ada Later'; s 'systemctl stop vpnsync-pocketid; vpn-update apply pocketid' > "$tmp/o" 2>&1
	ok "an update while it's stopped, long after one that was cut off: what was done since is still there" "$?,$(f state),$(f ada),$(s '/opt/pocket-id/pocket-id version'),$(s "ls $V /opt/pocket-id | paste -sd' '")" "0,inactive,Later,$n,/opt/pocket-id: pocket-id  $V: data tls"
	s 'vpn-addon uninstall pocketid' > "$tmp/o" 2>&1; ok "removed: nothing is left" "$?,$(f left)" 0,
	s "/root/release $OLDER; touch /run/setup-open; vpn-addon install pocketid --accept-tos; rc=\$?; rm /run/setup-open; exit \$rc" > "$tmp/o" 2>&1; ok "one whose set-up page would still be open isn't opened, and nothing is left" "$?,$(grep -c "^Pocket ID still lets anyone become its admin; it isn't opened" "$tmp/o"),$(f left)" 1,1,
	s "vpn-addon install pocketid --accept-tos" > "$tmp/o" 2>&1; f 'signin >/dev/null; web /api/admin/users -b /root/jar -d "{\"username\":\"ada\",\"firstName\":\"Ada\"}" >/dev/null'
	s '/root/release newest; mkdir /etc/systemd/system/vpnsync-pocketid.service.d; printf "[Service]\nExecStartPre=/bin/false\n" > /etc/systemd/system/vpnsync-pocketid.service.d/t.conf; systemctl daemon-reload; systemctl restart vpnsync-pocketid; vpn-update apply pocketid' > "$tmp/o" 2>&1
	ok "one that can't start, and can't with the newer one either: not updated" "$?,$(s '/opt/pocket-id/pocket-id version')" "70,pocket-id $OLDER"
	s 'rm -r /etc/systemd/system/vpnsync-pocketid.service.d; systemctl daemon-reload; systemctl stop vpnsync-pocketid; systemctl reset-failed vpnsync-pocketid 2>/dev/null; vpn-update apply pocketid' > "$tmp/o" 2>&1
	ok "an update of one that's stopped: tried, and stopped again" "$?,$(grep '^UPDATED' "$tmp/o" | cut -f2,3),$(f state),$(s '/opt/pocket-id/pocket-id version'),$(s "ls $V /opt/pocket-id | paste -sd' '")" "0,pocketid	$OLDER,inactive,$n,/opt/pocket-id: pocket-id  $V: data tls"
	s 'systemctl start vpnsync-pocketid'; ok "  with its data" "$(f 'code /healthz'),$(f ada)" 204,Ada
	f 'ada Other'; s 'vpn-backup create > /root/other.tgz' 2>/dev/null; docker cp -q $T-srv:/root/other.tgz "$tmp/other.tgz"          # (for later: one with another key)
	s 'vpn-addon uninstall pocketid' >/dev/null 2>&1

	# ---- the newest, with strangers at the door all the while: one on the network, one on the server
	docker run -d --name $T-stranger --network $T-a $T-img sleep 3600 >/dev/null
	knock
	s 'cat > /root/try; systemd-run -q --unit=try -p User=nobody bash /root/try 2>/dev/null || true; chmod 755 /root; systemctl restart try 2>/dev/null || systemd-run -q --unit=try2 -p User=nobody bash -c "$(cat /root/try)"' <<'U'
while :; do
	for o in "https://127.0.0.1:8449" "--unix-socket /var/lib/vpnsync-pocketid/data/setup.sock http://x"; do          # (split into words)
		echo "TRY $(/usr/bin/curl -sk -m 2 -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"username":"evil","firstName":"Evil"}' $o/api/signup/setup)"
	done
done
U
	s 'vpn-addon install pocketid --accept-tos' > "$tmp/o" 2>&1; ok "the newest: installed" "$?,$(grep -c '^INSTALLED=pocketid' "$tmp/o")" 0,1; grep -q '^INSTALLED=pocketid' "$tmp/o" || tail -n 8 "$tmp/o"
	sleep 3; x 'touch /tmp/stop'; s 'systemctl stop try try2 2>/dev/null; journalctl -o cat -u try -u try2 | grep "^TRY" > /root/seen'
	ok "the stranger on the network knocked, before and after, and was always refused" "$(x 'grep -c " 000$" /tmp/seen' | awk '{print ($1 > 20)}'),$(x 'grep -cE " 4[0-9][0-9]$" /tmp/seen' | awk '{print ($1 > 0)}'),$(x 'grep -vcE " (000|4[0-9][0-9]|503)$" /tmp/seen')" 1,1,0
	ok "the one on the server too, who also tried its socket" "$(s 'grep -c 000 /root/seen' | awk '{print ($1 > 20)}'),$(s 'grep -vcE "TRY (000|4[0-9][0-9]|503)$" /root/seen')" 1,0
	ok "right after: nobody can set it up, or sign up" "$(f 'code /api/signup/setup'),$(f "code /api/signup/setup -d '{\"username\":\"evil\",\"firstName\":\"Evil\"}'"),$(f "code /api/signup -d '{\"username\":\"evil\",\"firstName\":\"Evil\"}'" | cut -c1)" 404,409,4
	ok "it has one user, its admin" "$(f 'db "SELECT username, is_admin FROM users"')" admin,1
	ok "the key it was set up with is gone" "$(s "grep -c -E 'STATIC_API_KEY|UNIX_SOCKET' $A/pocketid/env; ls $V/data | grep -c sock" | paste -sd, -)" 0,0

	# ---- how it runs
	ok "it runs as its own user, at every start" "$(s 'systemctl is-active vpnsync-pocketid; systemctl is-enabled vpnsync-pocketid; systemctl is-enabled vpnsync-pocketid-renew.timer; ps -o user:20= -p $(systemctl show -p MainPID --value vpnsync-pocketid)' | paste -sd, -)" active,enabled,enabled,vpnsync-pocketid
	ok "who can't sign in to the server" "$(s 'getent passwd vpnsync-pocketid' | cut -d: -f6,7)" /:/usr/sbin/nologin
	ok "HTTPS by its name, with the certificate; apps find it there" "$(f 'code /healthz'),$(f 'web /.well-known/openid-configuration' | f 'key issuer')" "204,https://$NAME:$P"
	ok "the firewall has its port, and the one of the checks" "$(s "iptables -S INPUT | grep -oE 'dport [0-9]+' | sort -u | paste -sd, -"),$(s 'vpn-status' | awk -F'\t' '$1=="PORT" && $2=="pocketid" {print $3 $4}' | paste -sd, -)" "dport 80,dport 8449,tcp8449,tcp80"
	ok "keys and settings are root's only" "$(s "stat -c '%a %U:%G' $A/pocketid $A/pocketid/env $A/pocketid/key $A/pocketid/conf | sort -u | paste -sd, -")" "600 root:root,700 root:root"
	ok "its data is its own, the certificate is only read" "$(s "stat -c '%a %U:%G' $V $V/data $V/data/pocket-id.db $V/tls $V/tls/key.pem | paste -sd, -")" "750 root:vpnsync-pocketid,700 vpnsync-pocketid:vpnsync-pocketid,600 vpnsync-pocketid:vpnsync-pocketid,750 root:vpnsync-pocketid,640 root:vpnsync-pocketid"
	ok "nobody else reads them, and its program is root's" "$(s "runuser -u nobody -- cat $V/data/pocket-id.db $V/tls/key.pem $A/pocketid/env 2>/dev/null | wc -c; stat -c '%a %U' /opt/pocket-id/pocket-id" | paste -sd, -)" "0,755 root"
	k=$(s "cat $A/pocketid/key"); ok "its key is on no command line and in no log" "$(s 'ps axww -o args; journalctl --no-pager' | grep -cF "$k")" 0
	n=$(s 'systemd-analyze security vpnsync-pocketid --no-pager 2>/dev/null | tail -n 1' | grep -oE '[0-9]+\.[0-9]+'); ok "its sandbox ($n of 10 exposed, by systemd's count)" "$(awk -v n="${n:-10}" 'BEGIN { print (n < 2.5) }')" 1
	echo "     (memory after start: $(f mem))"

	# ---- what leaves the server
	ok "its switches" "$(s "grep -cxE 'ANALYTICS_DISABLED=true|VERSION_CHECK_DISABLED=true|FIDO_MDS_URL=disabled|FIDO_CMDS_URL=disabled|ICON_LIBRARY_URL=disabled|MAXMIND_LICENSE_KEY=|ALLOW_USER_SIGNUPS=disabled|REQUIRE_USER_EMAIL=false' $A/pocketid/env")" 8
	s 'for p in "-p udp --dport 53" "! -o lo"; do iptables -I OUTPUT -m owner --uid-owner vpnsync-pocketid $p -m conntrack --ctstate NEW; done; systemctl restart vpnsync-pocketid'; f 'for i in 1 2 3; do code /healthz >/dev/null; code / >/dev/null; code /api/application-configuration >/dev/null; done'
	out() { s "iptables -nvxL OUTPUT | awk '/owner UID/ { n += \$1 } END { print n + 0 }'"; }
	sleep 60; ok "a minute after a start it has asked no name and called nobody" "$(out)" 0
	s "runuser -u vpnsync-pocketid -- /usr/bin/curl -s -m 2 http://192.0.2.1/ >/dev/null"; ok "  (one that does is counted)" "$(( $(out) > 0 ))" 1
	s 'iptables -F OUTPUT'

	# ---- the one-time link
	s 'vpn-addon info pocketid' > "$tmp/o"; was=$(sed -n 's/^SIGNIN=//p' "$tmp/o")
	ok "its panel, and a one-time link for its admin" "$(grep '^PANEL=' "$tmp/o"),$(grep -cE "^SIGNIN=https://$NAME:$P/lc/[A-Za-z0-9]{12}$" "$tmp/o"),$(grep -c '^NOTE=Open the sign-in link and add a passkey' "$tmp/o")" "PANEL=https://$NAME:$P,1,1"
	link=$(f 'info SIGNIN'); ok "  another one each time, and the one before ends" "$([[ -n "$link" && "$was" != "$link" ]] && echo yes),$(f "signin '$was' -c /dev/null -o /dev/null -w '%{http_code}'" | cut -c1)" yes,4
	ok "the link signs in, as the admin" "$(f "signin '$link'" | f 'key isAdmin'),$(f 'web /api/users/me -b /root/jar' | f 'key username'),$(f 'code /api/admin/users -b /root/jar')" True,admin,200
	ok "  once" "$(f "signin '$link' -c /dev/null -o /dev/null -w '%{http_code}'" | cut -c1),$(f 'code /api/admin/users')" 4,401
	ok "the admin can add a passkey then" "$(f 'code /api/webauthn/register/start -b /root/jar')" 200
	f 'web /api/admin/users -b /root/jar -d "{\"username\":\"ada\",\"firstName\":\"Ada\"}" >/dev/null; web /api/admin/clients -b /root/jar -d "{\"name\":\"Wiki\",\"callbackURLs\":[\"https://wiki.example.org/cb\"]}" >/dev/null'
	ok "(someone and an app are added)" "$(f 'db "SELECT username FROM users ORDER BY username"'),$(f 'db "SELECT name FROM clients"')" ada,admin,Wiki
	echo "     (memory after sign-ins: $(f mem))"
	audit() { s 'vpn-audit' | awk -F'\t' '$3=="pocketid" {print $2}'; }
	ok "the audit: no passkey yet is fine for a day, not longer" "$(audit),$(s "sed -i 's/^made=.*/made=1700000000/' $A/pocketid/conf"; audit)" ok,warn
	ok "  its files are as they should be" "$(s 'vpn-audit' | awk -F'\t' '$3=="file_perms" {print $2}')" ok
	for n in 'tool waiting' 'vpn-addon info pocketid'; do
		link=$(f 'info SIGNIN'); f "passkey; $n" >/dev/null
		ok "a link isn't used, and there's a passkey: ${n#* } ends it" "$(f "signin '$link' -c /dev/null -o /dev/null -w '%{http_code}'" | cut -c1)" 4
		f 'db "DELETE FROM webauthn_credentials"' >/dev/null
	done
	link=$(f 'info SIGNIN'); was=$(f '( set -a; . $A/pocketid/env; cd $V/data; runuser -u vpnsync-pocketid -- /opt/pocket-id/pocket-id one-time-access-token ada ) 2>/dev/null' | grep -o 'https://[^ ]*')
	f passkey; ok "with a passkey: no link any more, and nothing to say" "$(s 'vpn-addon info pocketid' | paste -sd, -),$(audit)" "PANEL=https://$NAME:$P,ok"
	s 'vpn-addon service pocketid stop' >/dev/null; ok "stopped: it says so, and so does the audit" "$(s 'vpn-addon info pocketid' | tail -n 1),$(audit)" "NOTE=Pocket ID isn't running.,warn"; s 'vpn-addon service pocketid start' >/dev/null
	ok "  the last link has ended, unused; the one the admin made for someone works" "$(f "signin '$link' -c /dev/null -o /dev/null -w '%{http_code}'" | cut -c1),$(f "signin '$was' -c /dev/null" | f 'key username')" 4,ada

	# ---- never open without an admin, however its data was lost
	knock
	s 'systemctl stop vpnsync-pocketid; mv /var/lib/vpnsync-pocketid/data /var/lib/vpnsync-pocketid/kept; install -d -m 700 -o vpnsync-pocketid -g vpnsync-pocketid /var/lib/vpnsync-pocketid/data; vpn-addon service pocketid start' > "$tmp/o" 2>&1; ok "its database is gone: it doesn't start, and says why" "$(( $? > 0 )),$(f 'calm; state'),$(s 'journalctl -o cat -u vpnsync-pocketid' | grep -c "^Pocket ID isn't started: there is no database\. Without a user, whoever opened its address first would become its admin")" 1,failed,1
	s 'systemctl stop vpnsync-pocketid; rm -rf /var/lib/vpnsync-pocketid/data; systemctl start vpnsync-pocketid' >/dev/null 2>&1; ok "  nor without the folder" "$(f 'calm; state')" failed
	s 'cat > /tmp/empty; systemctl stop vpnsync-pocketid; cp -a /var/lib/vpnsync-pocketid/kept /var/lib/vpnsync-pocketid/data; runuser -u vpnsync-pocketid -- python3 -I - /var/lib/vpnsync-pocketid/data/pocket-id.db < /tmp/empty; systemctl start vpnsync-pocketid' >/dev/null 2>&1 <<'U'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.execute("PRAGMA foreign_keys = OFF"); c.execute("DELETE FROM users"); c.commit()
U
	ok "  nor with a database that has no user" "$(f 'calm; state'),$(s 'journalctl -o cat -u vpnsync-pocketid' | grep -c "^Pocket ID isn't started: the database has no user\.")" failed,1
	# (what passes is tried again: its folder is full, so that SQLite can't make the file it reads the database with)
	s 'systemctl stop vpnsync-pocketid; systemctl reset-failed vpnsync-pocketid; cd /var/lib/vpnsync-pocketid; rm -rf data; mkdir data; mount -t tmpfs -o size=40m tmpfs data; cp -a kept/. data/; chown --reference=kept data; chmod 700 data; rm -f data/*-shm; dd if=/dev/zero of=data/full bs=4k 2>/dev/null; systemctl start vpnsync-pocketid' >/dev/null 2>&1
	ok "  its disk is full: it isn't started then, and says why" "$(f 'sleep 12; state'),$(( $(s 'journalctl -o cat -u vpnsync-pocketid' | grep -c "^Pocket ID isn't started: the database can't be read: .*Without a user, whoever") > 1 ))" activating,1
	s 'rm /var/lib/vpnsync-pocketid/data/full'; ok "  and is up by itself when there's room again" "$(f up)" up
	s 'systemctl stop vpnsync-pocketid; umount /var/lib/vpnsync-pocketid/data; systemctl start vpnsync-pocketid' >/dev/null 2>&1
	s 'systemctl restart vpnsync-pocketid' >/dev/null 2>&1; sleep 7; ok "  and the stranger was never let in" "$(knocked)" 0
	s 'systemctl stop vpnsync-pocketid; rm -rf /var/lib/vpnsync-pocketid/data; mv /var/lib/vpnsync-pocketid/kept /var/lib/vpnsync-pocketid/data; systemctl start vpnsync-pocketid'; ok "  (its data is back)" "$(f 'code /healthz'),$(f 'db "SELECT name FROM clients"')" 204,Wiki

	# ---- its unit and settings, after an update of the server tools (install.sh asks for this)
	old_unit() { s "u=/etc/systemd/system/vpnsync-pocketid.service; sed -i -e 's|^ExecStart=.*|ExecStart=/opt/pocket-id/pocket-id|' -e '/^ExecStartPost/d' -e '/^MemoryMax/d' \$u; sed -i /^ANALYTICS/d $A/pocketid/env; systemctl daemon-reload"; }
	new_unit() { s "grep -cE '^(ExecStart=.*pocketid.sh run|ExecStartPost=.*|MemoryMax=.*)\$' /etc/systemd/system/vpnsync-pocketid.service; grep -c ^ANALYTICS $A/pocketid/env" | paste -sd, -; }
	again() { s '. /usr/local/lib/vpn-sync/common.sh; pocketid_again'; f 'sleep 1; settled'; }
	old_unit; s 'systemctl restart vpnsync-pocketid'; was=$(f pid); again; ok "other ones by these tools: written, and it's started with them" "$(new_unit),$([[ "$(f pid)" != "$was" ]] && echo restarted),$(f 'code /healthz')" 3,1,restarted,204
	was=$(f pid); again; ok "  the same: it's left alone" "$(f pid)" "$was"
	s 'systemctl stop vpnsync-pocketid'; old_unit; again; ok "  one that was stopped stays so" "$(new_unit),$(f state)" 3,1,inactive
	s "sed -i /^ANALYTICS/d $A/pocketid/env; systemctl start vpnsync-pocketid; mkdir /etc/systemd/system/vpnsync-pocketid.service.d; cat > /etc/systemd/system/vpnsync-pocketid.service.d/t.conf; systemctl daemon-reload" <<U
[Service]
ExecStartPre=+/bin/sh -c "! grep ^ANALYTICS $A/pocketid/env"
U
	f 'tool renew' > "$tmp/o" 2>&1; ok "new settings it doesn't start with: it runs with the ones it had, and says so" "$?,$(grep -c "^Pocket ID: it didn't start with its new settings; it has the ones from before" "$tmp/o"),$(new_unit),$(f up)" 1,1,3,0,up
	was=$(f pid); f 'tool renew; tool renew' > "$tmp/o" 2>&1; ok "  the next renewals leave it alone, and say so" "$?,$(cat "$tmp/o"),$(f pid)" "0,$(for _ in 1 2; do echo "Pocket ID: its new settings are left out until $(s 'date -d "7 days" +%F'), as it didn't start with them; it runs with the ones from before"; done),$was"
	s "touch -d '8 days ago' $A/pocketid/refused"; f 'tool renew' > "$tmp/o" 2>&1; ok "  after a week they're tried again" "$?,$(grep -c "^Pocket ID: it didn't start with its new settings" "$tmp/o"),$([[ "$(f pid)" != "$was" ]] && echo tried),$(new_unit),$(f up)" 1,1,tried,3,0,up
	s 'rm -r /etc/systemd/system/vpnsync-pocketid.service.d; systemctl daemon-reload; touch /opt/pocket-id/pocket-id'; again; ok "  another version of it is tried with them" "$(new_unit),$(f up),$(s "ls $A/pocketid | grep -c refused")" 3,1,up,0

	# ---- the certificate
	was=$(f 'pid; served' | paste -sd' ' -); n=$(s 'wc -l < /run/lego-calls'); s 'systemctl start vpnsync-pocketid-renew'
	ok "the certificate isn't due: left alone" "$(s 'wc -l < /run/lego-calls'),$(f 'pid; served' | paste -sd' ' -)" "$n,$was"
	s "echo 90 > /run/days; c=$A/pocketid/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; systemctl start vpnsync-pocketid-renew"; sleep 3
	ok "due: a new one, served by the same process" "$(f pid),$([[ "$(f 'pid; served' | paste -sd' ' -)" != "$was" ]] && echo new),$(f 'code /healthz')" "${was%% *},new,204"
	s "touch /run/no-lego; c=$A/pocketid/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; bash /usr/local/lib/vpn-sync/addons/pocketid.sh renew" > "$tmp/o" 2>&1; ok "Let's Encrypt doesn't answer: it says so, and is tried again" "$?,$(grep -c "the certificate wasn't renewed; it ends 20" "$tmp/o"),$(s "rm /run/no-lego; systemctl reset-failed vpnsync-pocketid-renew 2>/dev/null; systemctl start vpnsync-pocketid-renew; echo \$?")" 1,1,0

	s "c=$A/pocketid/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; systemd-run -q --unit=held flock /run/vpn-sync-lego.lock sleep 900; sleep 1; LEGO_WAIT=1 bash /usr/local/lib/vpn-sync/addons/pocketid.sh renew" > "$tmp/o" 2>&1; ok "another renewal is under way: it says so" "$?,$(grep -c "the certificate wasn't renewed (another renewal is under way); it ends 20" "$tmp/o"),$(s "systemctl stop held; systemctl start vpnsync-pocketid-renew; echo \$?")" 1,1,0

	# ---- with the subscriptions: one certificate
	s "touch /run/slow-lego; c=$A/pocketid/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; systemctl reset-failed vpnsync-pocketid-renew 2>/dev/null; systemctl start --no-block vpnsync-pocketid-renew; sleep 3"
	was=$(s 'ss -Hltn "sport = :80" | wc -l')
	n=$(s 'wc -l < /run/lego-calls'); s 'vpn-sub enable lab --accept-tos' > "$tmp/o" 2>&1; ok "subscriptions go on beside it, also while its certificate is being renewed" "$?,$was,$(s 'vpn-sub status' | cut -f2,4)" "0,1,on	$NAME"; f settled; s 'rm /run/slow-lego'
	ok "  they have the certificate now, and TCP 80" "$(s "ls -d $A/pocketid/lego 2>/dev/null; cmp /etc/vpn-sync/sub/lego/certificates/$NAME.crt $V/tls/cert.pem && echo same; sed -n 's/^PORTS=//p' $A/pocketid.conf" | paste -sd, -),$(f 'code /healthz')" 'same,"tcp 8449",204'
	s "c=/etc/vpn-sync/sub/lego/certificates/$NAME; openssl req -x509 -key \$c.key -days 9 -subj /CN=x -out \$c.crt 2>/dev/null; vpn-sub renew" >/dev/null 2>&1; f settled; sleep 3
	ok "  renewed by them: Pocket ID serves the new one" "$(f 'code /healthz'),$(f served)" "204,$(s "openssl x509 -noout -fingerprint -in /etc/vpn-sync/sub/lego/certificates/$NAME.crt")"
	s 'touch /etc/vpn-sync/sub/lego-ours; vpn-sub disable' > "$tmp/o" 2>&1; n=$(s 'wc -l < /run/lego-calls'); s 'systemctl start vpnsync-pocketid-renew'
	ok "they go off again: it keeps the certificate, lego and TCP 80" "$(s "ls /usr/local/bin/lego $A/pocketid/lego-ours | wc -l; sed -n 's/^PORTS=//p' $A/pocketid.conf; iptables -S INPUT | grep -cE 'dport (80|8449) '" | paste -sd, -),$(( $(s 'wc -l < /run/lego-calls') - n )),$(f 'code /healthz')" '2,"tcp 8449 tcp 80",2,0,204'

	# ---- a backup, and a fresh server
	s 'vpn-backup create > /root/b.tgz'; ok "a backup" "$?" 0; docker cp -q $T-srv:/root/b.tgz "$tmp/b.tgz"
	ok "it's in it: its export, key and name, and not its certificate" "$(tar xzOf "$tmp/b.tgz" manifest | grep -E '^(format|addon) ' | paste -sd, -),$(tar tzf "$tmp/b.tgz" | grep '^addons/pocketid/.' | sort | paste -sd, -)" "format 2,addon pocketid 8449 $NAME,addons/pocketid/conf,addons/pocketid/export.zip,addons/pocketid/key"
	start; docker cp -q "$tmp/b.tgz" $T-srv:/root/b.tgz; docker cp -q "$tmp/other.tgz" $T-srv:/root/other.tgz
	s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; ok "a fresh server: restored, once it has the name" "$?,$(grep -c '^RESTORED=' "$tmp/o"),$(grep "Pocket ID: restored" "$tmp/o"),$(s 'vpn-ddns status' | cut -f4)" "0,1,Pocket ID: restored, on $NAME,$NAME"; grep -q 'Pocket ID: restored' "$tmp/o" || tail -n 12 "$tmp/o"
	ok "the users, the app and the passkey are back" "$(f 'db "SELECT username FROM users ORDER BY username"'),$(f 'db "SELECT name FROM clients"'),$(f 'db "SELECT name FROM webauthn_credentials"'),$(s "cat $A/pocketid/key")" "ada,admin,Wiki,stand-in,$k"
	ok "  it answers, still closed to strangers, and needs no new passkey" "$(f 'code /healthz'),$(f "code /api/signup/setup -d '{\"username\":\"evil\",\"firstName\":\"Evil\"}'"),$(s 'vpn-addon info pocketid' | paste -sd, -)" "204,409,PANEL=https://$NAME:$P"
	# (this server's went to another name and back meanwhile: that says nothing about the passkeys in the backup)
	s "echo renamed=$(( $(date +%s) + 5 )) >> $A/pocketid/conf"
	f 'db "DELETE FROM clients"' >/dev/null; s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; ok "over one that's here: the backup's" "$?,$(grep -c '^Pocket ID: restored' "$tmp/o"),$(f 'db "SELECT name FROM clients"')" 0,1,Wiki
	ok "  its passkeys count" "$(s 'vpn-addon info pocketid' | paste -sd, -)" "PANEL=https://$NAME:$P"
	mkdir "$tmp/m"; COPYFILE_DISABLE=1 tar xzf "$tmp/b.tgz" -C "$tmp/m"; echo broken > "$tmp/m/addons/pocketid/export.zip"
	( cd "$tmp/m" && COPYFILE_DISABLE=1 tar czf ../bad.tgz manifest $(ls | grep -v manifest) ); docker cp -q "$tmp/bad.tgz" $T-srv:/root/bad.tgz
	s "vpn-backup restore --ip $IP < /root/bad.tgz" > "$tmp/o" 2>&1; ok "one that can't be read: it says so, and stays as it was" "$?,$(grep -c "^! Pocket ID wasn't restored: .*It's here as it was" "$tmp/o"),$(f 'code /healthz'),$(f 'db "SELECT name FROM clients"'),$(s "ls $V | paste -sd' '")" "0,1,204,Wiki,data tls"

	# backups made of its files, as a stranger's could be: one without an admin, and one that reaches out of its folder
	s 'mkdir -p /root/n/d; cd /root/n; systemctl stop vpnsync-pocketid; cp -a /var/lib/vpnsync-pocketid/data/. d/; systemctl start vpnsync-pocketid; cp /etc/vpn-sync/addons/pocketid/key /etc/vpn-sync/addons/pocketid/conf .; cat > make; python3 -I make' <<'U'
import io, os, sqlite3, tarfile
def pack(name, more=()):
    with tarfile.open(name, "w:gz") as t:
        t.add("d", ".", filter=lambda m: None if m.name.endswith(".sock") else m)
        for n, kind, to in more:
            m = tarfile.TarInfo(n); m.type = kind; m.linkname = to; b = b"" if to else b"evil"; m.size = len(b); t.addfile(m, io.BytesIO(b))
up = "../" * 8
pack("out.tar.gz", [(up + "tmp/evil1", tarfile.REGTYPE, ""), ("uploads/" + up + "tmp/evil2", tarfile.REGTYPE, ""), ("/tmp/evil3", tarfile.REGTYPE, ""),
                    ("link", tarfile.SYMTYPE, "/tmp"), ("link/evil4", tarfile.REGTYPE, ""), ("hard", tarfile.LNKTYPE, "/etc/passwd"), ("pipe", tarfile.FIFOTYPE, "")])
c = sqlite3.connect("d/pocket-id.db"); c.execute("UPDATE users SET is_admin = 0"); c.commit(); c.close()
pack("none.tar.gz")
U
	was=$(f pid); s 'mkdir /root/n/none /root/n/out; cd /root/n; for n in none out; do cp key conf $n/; mv $n.tar.gz $n/files.tar.gz; done; bash /usr/local/lib/vpn-sync/addons/pocketid.sh restore /root/n/none' > "$tmp/o" 2>&1
	ok "one whose database has no admin: refused before anything is changed" "$?,$(cat "$tmp/o"),$(f pid),$(f 'code /healthz'),$(f 'db "SELECT count(*) FROM users WHERE is_admin"'),$(s "ls $V | paste -sd' '")" "1,the backup's database has no admin,$was,204,1,data tls"
	s 'bash /usr/local/lib/vpn-sync/addons/pocketid.sh restore /root/n/out' > "$tmp/o" 2>&1
	ok "one with files outside its folder, and links: only its own files are taken" "$?,$(s "ls -d /tmp/evil* 2>/dev/null | wc -l; find $V/data ! -type f ! -type d ! -name '*.sock' | wc -l; ls $V/data | grep -cE '^(hard|pipe)$'" | paste -sd, -),$(f 'code /healthz'),$(f 'db "SELECT name FROM clients"')" 0,0,0,0,204,Wiki
	s 'rm -r /root/n; rm -f /tmp/evil*'

	cut_restores

	# ---- one that runs and can't be copied isn't replaced: what was done there since would be gone
	s 'cd /opt/pocket-id; mv pocket-id real; cat > pocket-id; chmod 755 pocket-id; systemctl restart vpnsync-pocketid' <<'U'
#!/bin/bash
[ "$1" != export ] || { echo "no room" >&2; exit 1; }
exec /opt/pocket-id/real "$@"
U
	f 'ada Since'; was=$(f pid); s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1
	ok "it runs, and can't be copied: a restore leaves it alone, and says why" "$?,$(grep -c "^! Pocket ID wasn't restored: the one that's here couldn't be copied first, and what's in it would be lost\. It's here as it was; restore this backup again later, or stop Pocket ID first, so that its files can be copied$" "$tmp/o"),$(grep -c '^RESTORED=' "$tmp/o"),$(f ada),$(f pid)" "0,1,1,Since,$was"
	s "systemctl stop vpnsync-pocketid; vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; ok "  stopped first, it's restored" "$?,$(grep "Pocket ID: restored" "$tmp/o"),$(f 'up; ada' | paste -sd, -)" "0,Pocket ID: restored, on $NAME,up,Ada"
	# one that takes long each time before it fails, because of its data
	s 'cat > /opt/pocket-id/pocket-id; cd /var/lib/vpnsync-pocketid/data; touch faulty; systemctl restart --no-block vpnsync-pocketid; for _ in $(seq 60); do [ "$(systemctl show -p SubState,NRestarts vpnsync-pocketid | sort | paste -sd, -)" = NRestarts=1,SubState=start ] && break; sleep 0.5; done; sleep 1' <<'U'
#!/bin/bash
if [ -e faulty ] && [ "$1" != version ]; then
	if [ $# -eq 0 ]; then [ ! -e slow ] || sleep 200; touch slow; fi
	exit 1
fi
exec /opt/pocket-id/real "$@"
U
	n=$(s 'systemctl show -p SubState --value vpnsync-pocketid'); s "rm -f /root/vpn-sync-backups/before-restore-*; vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1
	ok "one that fails again and again, and takes long each time: its files are copied, and a restore puts it right" "$n,$?,$(grep "Pocket ID: restored" "$tmp/o"),$(f 'up; ada' | paste -sd, -),$(s 'tar tzf /root/vpn-sync-backups/before-restore-*.tar.gz | grep -c pocketid/files.tar.gz')" "start,0,Pocket ID: restored, on $NAME,up,Ada,1"
	s 'cd /opt/pocket-id; mv real pocket-id; systemctl restart vpnsync-pocketid'; f 'ada Ada'

	# ---- one that's broken doesn't stop a backup, or a restore
	s "f=/opt/pocket-id/pocket-id; mv \$f /root/kept; printf '#!/bin/bash\nexit 1\n' > \$f; chmod 755 \$f; systemctl restart vpnsync-pocketid; vpn-backup create > /root/c.tgz" > "$tmp/o" 2>&1; ok "its program is broken: the backup has its files" "$?,$(s 'tar tzf /root/c.tgz | grep "^addons/pocketid/." | sort | paste -sd, -')" 0,addons/pocketid/conf,addons/pocketid/files.tar.gz,addons/pocketid/key
	ok "  and says so" "$(grep -c "^! Pocket ID isn't running and couldn't export its data (journalctl -u vpnsync-pocketid): the backup has its files as they are$" "$tmp/o")" 1
	# (it's held while they are copied; here that takes a while)
	s 'cat > /usr/local/bin/tar; chmod +x /usr/local/bin/tar' <<'U'
#!/bin/bash
case "$*" in *--exclude=./cache*) touch /tmp/copying; sleep 6 ;; esac
exec /usr/bin/tar "$@"
U
	s 'vpn-backup create > /root/d.tgz & for _ in $(seq 60); do [ -e /tmp/copying ] && break; sleep 0.5; done; systemctl is-active vpnsync-pocketid; pkill -TERM -f "[p]ocketid.sh save"; wait; sleep 1; systemctl is-active vpnsync-pocketid | grep -c inactive' 2>/dev/null > "$tmp/o"
	ok "  the backup is stopped while it copies them: what it held isn't left stopped" "$(paste -sd, "$tmp/o")" inactive,0
	s 'rm -f /usr/local/bin/tar /root/d.tgz /tmp/copying; systemctl reset-failed vpnsync-pocketid; systemctl restart vpnsync-pocketid; mkdir /root/s; AT="tar -C" /root/cut 0 bash /usr/local/lib/vpn-sync/addons/pocketid.sh save /root/s' >/dev/null 2>&1; got="$?,$(f state)"
	s 'systemctl start vpnsync-pocketid-renew; rm -r /root/s' >/dev/null 2>&1; ok "  nor when it's killed: the next renewal starts it" "$got,$(f state | grep -c inactive)" 137,inactive,0
	# (a page in its database that counting its users doesn't touch)
	s 'systemctl stop vpnsync-pocketid; cp -a /var/lib/vpnsync-pocketid/data /root/kept-data; cat > /tmp/damage; runuser -u vpnsync-pocketid -- python3 -I /tmp/damage; vpn-backup create > /root/d.tgz' > "$tmp/o" 2>&1 <<'U'
import sqlite3
p = "/var/lib/vpnsync-pocketid/data/pocket-id.db"
c = sqlite3.connect(p); c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
size = c.execute("PRAGMA page_size").fetchone()[0]; page = c.execute("SELECT rootpage FROM sqlite_master WHERE type = 'table' AND name = 'clients'").fetchone()[0]; c.close()
with open(p, "r+b") as f: f.seek((page - 1) * size); f.write(b"damaged " * (size // 8))
U
	ok "its database is damaged, and its users can still be counted: it isn't passed off as sound" "$?,$(f 'db "SELECT count(*) FROM users"'),$(grep -cE "^the database (is damaged|can't be read: .*malformed)$" "$tmp/o"),$(grep -c "^! not in the backup: Pocket ID, because its data can't be read" "$tmp/o"),$(s 'tar xzOf /root/d.tgz manifest | grep -i pocket; tar tzf /root/d.tgz | grep -c pocket' | paste -sd, -)" "0,2,1,1,left-out Pocket ID,0"
	# (what is in it may still be of use: there's no copy of it, so a restore keeps it)
	kept() { s "cd $V; for d in damaged-*; do stat -c '%a %U' \$d; cmp \$d/key /root/kept-key && grep -c ^admin= \$d/conf; cmp \$d/data/pocket-id.db /root/damaged/pocket-id.db && echo same; done" 2>/dev/null | paste -sd, -; }
	s "mv /root/kept /opt/pocket-id/pocket-id; cp -a $V/data /root/damaged; cp $A/pocketid/key /root/kept-key; vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1
	ok "  a restore replaces it, and keeps it with its key" "$?,$(grep -c "^Pocket ID: restored" "$tmp/o"),$(grep -cE "^! Pocket ID: the one that was here couldn't be copied, as its database is damaged or has no users\. It's kept in $V/damaged-[0-9]{8}-[0-9]{6}, with its key, until you delete that or remove Pocket ID$" "$tmp/o"),$(f up),$(kept)" "0,1,1,up,700 root,1,same"
	s "systemctl stop vpnsync-pocketid; rm -rf $V/damaged-* $V/data; cp -a /root/damaged $V/data; mkdir /root/b; tar xzf /root/b.tgz -C /root/b; AT='^forget_undo' /root/cut 0 bash /usr/local/lib/vpn-sync/addons/pocketid.sh restore /root/b/addons/pocketid keep" >/dev/null 2>&1; got=$?
	s 'systemctl start vpnsync-pocketid-renew' >/dev/null 2>&1; ok "  also when that is cut off once the backup's is up" "$got,$(f up),$(kept),$(s "ls $V | grep -c old")" "137,up,700 root,1,same,0"
	s "systemctl stop vpnsync-pocketid; rm -rf $V/data $V/damaged-* /root/b /root/damaged /root/kept-key /root/d.tgz /tmp/damage; mv /root/kept-data $V/data"
	s "systemctl restart vpnsync-pocketid"; f 'db "DELETE FROM clients"' >/dev/null
	s "vpn-backup restore --ip $IP < /root/c.tgz" > "$tmp/o" 2>&1; ok "  which can be restored" "$?,$(grep "Pocket ID: restored" "$tmp/o"),$(f 'code /healthz'),$(f 'db "SELECT name FROM clients"'),$(f 'db "SELECT name FROM webauthn_credentials"')" "0,Pocket ID: restored, on $NAME,204,Wiki,stand-in"
	s "systemctl stop vpnsync-pocketid; for f in $V/data/pocket-id.db*; do echo broken > \$f; done; vpn-backup create > /root/c.tgz" > "$tmp/o" 2>&1; ok "its database is broken: the backup goes on without it, and says so" "$?,$(grep -c "^! not in the backup: Pocket ID, because its data can't be read" "$tmp/o"),$(s 'tar xzOf /root/c.tgz manifest | grep -i pocket; tar tzf /root/c.tgz | grep -c pocket' | paste -sd, -)" "0,1,left-out Pocket ID,0"
	s "vpn-backup restore --ip $IP < /root/c.tgz" > "$tmp/o" 2>&1; ok "  a restore of that one too" "$?,$(grep -c '^! not in the backup, set up again: Pocket ID' "$tmp/o"),$(grep -c '^RESTORED=' "$tmp/o")" 0,1,1
	s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; ok "  and a backup that has it puts it right" "$?,$(grep "Pocket ID: restored" "$tmp/o"),$(f 'code /healthz'),$(f 'db "SELECT name FROM clients"'),$(s "cat $V/damaged-*/data/pocket-id.db; rm -r $V/damaged-*")" "0,Pocket ID: restored, on $NAME,204,Wiki,broken"

	s 'systemctl stop vpnsync-pocketid; rm -rf /var/lib/vpnsync-pocketid/data'; s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; ok "  also when all its data is gone" "$?,$(grep "Pocket ID: restored" "$tmp/o"),$(f 'code /healthz'),$(f 'db "SELECT name FROM clients"'),$(s "ls $V | paste -sd' '")" "0,Pocket ID: restored, on $NAME,204,Wiki,data tls"

	# ---- another name
	s 'touch /run/no-lego'; ddns other-lab; f 'sleep 1; settled'
	s 'rm /run/no-lego; mkdir /etc/systemd/system/vpnsync-pocketid.service.d; cat > /etc/systemd/system/vpnsync-pocketid.service.d/t.conf; systemctl daemon-reload' <<U
[Service]
ExecStartPre=+/bin/sh -c "! grep $OTHER $A/pocketid/env"
U
	f 'tool renew' > "$tmp/o" 2>&1; ok "it can't start on another name: it's on the one it had, as before" "$?,$(grep -c "it didn't start on its new name $OTHER; it's on $NAME as before" "$tmp/o"),$(f name),$(f 'code /healthz'),$(s "sed -n 's/^APP_URL=//p' $A/pocketid/env; ls $V $A/pocketid | grep -c old" | paste -sd, -)" "1,1,$NAME,204,https://$NAME:$P,0"
	ok "  and it isn't tried again at once" "$(f 'sleep 3; calm; state; name; journalctl -o cat -t vpn-sync | grep -c "start on its new name"' | paste -sd, -)" "active,$NAME,1"
	s 'rm -r /etc/systemd/system/vpnsync-pocketid.service.d; systemctl daemon-reload'
	s 'AT="^(write|named)_env" /root/cut 0 bash /usr/local/lib/vpn-sync/addons/pocketid.sh renew' >/dev/null 2>&1; ok "(a change of name is cut off: the settings have the old one)" "$?,$(f name),$(s "sed -n 's/^APP_URL=//p' $A/pocketid/env")" "137,$OTHER,https://$NAME:$P"
	f 'systemctl start vpnsync-pocketid-renew'; ok "  the next renewal finishes it" "$(s "sed -n 's/^APP_URL=//p' $A/pocketid/env"),$(f 'code /healthz'),$(f 'web /.well-known/openid-configuration' | f 'key issuer'),$(s 'vpn-addon info pocketid' | grep -cE "^SIGNIN=https://$OTHER:$P/lc/")" "https://$OTHER:$P,204,https://$OTHER:$P,1"
	ddns home-lab; for _ in $(seq 30); do [[ "$(f name)" == "$NAME" ]] && break; sleep 1; done; f settled
	# (new settings it doesn't start with, and a change of name)
	s "sed -i /^ANALYTICS/d $A/pocketid/env; systemctl restart vpnsync-pocketid; mkdir /etc/systemd/system/vpnsync-pocketid.service.d; cat > /etc/systemd/system/vpnsync-pocketid.service.d/t.conf; systemctl daemon-reload" <<U
[Service]
ExecStartPre=+/bin/sh -c "! grep ^ANALYTICS $A/pocketid/env"
U
	ddns other-lab; f 'sleep 1; settled'; ok "new settings it doesn't start with don't keep it on its old name" "$(f name),$(f up),$(new_unit),$(s "sed -n 's/^APP_URL=//p' $A/pocketid/env")" "$OTHER,up,3,0,https://$OTHER:$P"
	s "sed -i 's/$OTHER/$NAME/' $A/pocketid/env; systemctl restart vpnsync-pocketid"; f 'tool renew' >/dev/null 2>&1; ok "  nor when the change of name was cut off" "$?,$(f up),$(new_unit),$(s "sed -n 's/^APP_URL=//p' $A/pocketid/env")" "0,up,3,0,https://$OTHER:$P"
	s "rm -r /etc/systemd/system/vpnsync-pocketid.service.d $A/pocketid/refused; systemctl daemon-reload"
	ddns home-lab; for _ in $(seq 30); do [[ "$(f name)" == "$NAME" ]] && break; sleep 1; done; f settled
	ddns other-lab; ok "another name: it says what that does to passkeys" "$?,$(grep -c "^Pocket ID moves to $OTHER once there is a certificate for it (a few minutes): passkeys made for $NAME stop working then" "$tmp/ddns")" 0,1
	for _ in $(seq 30); do [[ "$(f name)" == "$OTHER" ]] && break; sleep 1; done; f settled
	ok "  it's there, with a certificate for it, and its data" "$(f 'code /healthz'),$(f 'web /.well-known/openid-configuration' | f 'key issuer'),$(f 'db "SELECT name FROM clients"')" "204,https://$OTHER:$P,Wiki"
	ok "  and a one-time link again, as the passkey was for the old name" "$(s 'vpn-addon info pocketid' | grep -cE "^SIGNIN=https://$OTHER:$P/lc/")" 1
	f 'signin >/dev/null'; ok "  which works" "$(f 'web /api/users/me -b /root/jar' | f 'key username')" admin
	s 'vpn-ddns off' > "$tmp/o" 2>&1; ok "dynamic DNS off: it says so, and Pocket ID stays on the name it has" "$?,$(grep -c "^Pocket ID stays on $OTHER: it and its passkeys stop working when that name no longer leads here" "$tmp/o"),$(f 'code /healthz')" 0,1,204
	f passkey; ok "  so does its info" "$(s 'vpn-addon info pocketid' | tail -n 1)" "NOTE=Dynamic DNS is off. Pocket ID and its passkeys work only while $OTHER still leads to this server: turn dynamic DNS on again with that name."

	# ---- out again
	ddns other-lab; s 'vpn-sub enable lab --accept-tos' >/dev/null 2>&1; f settled
	s "touch $A/pocketid/lego-ours; vpn-addon uninstall pocketid" > "$tmp/o" 2>&1; ok "removed with the subscriptions on: nothing is left but what's theirs" "$?,$(f left | grep -v 'dport 80 '),$(s "ls /usr/local/bin/lego /etc/vpn-sync/sub/lego-ours /etc/vpn-sync/sub/lego/certificates/$OTHER.crt | wc -l; systemctl is-active vpnsync-sub; iptables -S INPUT | grep -c 'dport 80 '" | paste -sd, -)" 0,,3,active,1
	s 'vpn-addon install pocketid' > "$tmp/o" 2>&1; ok "installed again beside them: the terms were accepted, and it has their certificate" "$?,$(s "ls -d $A/pocketid/lego 2>/dev/null; sed -n 's/^PORTS=//p' $A/pocketid.conf" | paste -sd, -),$(f 'code /healthz')" '0,"tcp 8449",204'
	s 'vpn-uninstall' > "$tmp/o" 2>&1; ok "VPN Sync is taken off: Pocket ID runs on, and renews by itself" "$?,$(f 'code /healthz'),$(s "ls /usr/local/sbin/ | grep -c vpn-; systemctl start vpnsync-pocketid-renew; echo \$?; ls -d $A/pocketid/lego" | paste -sd, -)" "0,204,0,0,$A/pocketid/lego"
	was=$(f pid); s 'systemctl restart vpnsync-pocketid' >/dev/null 2>&1; ok "  and starts again without the tools" "$?,$([[ "$(f pid)" != "$was" ]] && echo another),$(f up)" 0,another,up
	s 'install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/; vpn-uninstall --with-addons' > "$tmp/o" 2>&1
	ok "with its add-ons: nothing is left" "$?,$(f left 2>/dev/null),$(s 'ls -d /etc/vpn-sync /usr/local/lib/vpn-sync 2>/dev/null' | wc -l | tr -d ' ')" 0,,0
}

for t in "$@"; do [[ "$t" == *:* ]] || t=ubuntu:$t; pocketid "$t"; done
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
