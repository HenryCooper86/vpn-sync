#!/usr/bin/env bash
# The AmneziaWG add-on, for real: a server and a client container with systemd and amneziawg-go (a container
# can't load the kernel module), a tunnel between them, and a third container that's only reachable through it.
#   tests/server/test_amneziawg.sh [22.04] [24.04] [alma] [dkms-22.04] [dkms-24.04] [move-24.04]     (all of them; needs docker)
# "dkms" installs the real packages and builds the real module for Ubuntu's kernel (uname, modprobe and
# "ip link add" are stand-ins, for a kernel the container doesn't run); alma has firewalld. "move" makes a
# backup and restores it on a fresh server, one that can't take AmneziaWG first.
# AWG_BIN=DIR: amneziawg-go and awg for Linux, static; without it they're built in a golang container.
# Everything it makes is called vpnsync-feat-s5-* and removed again.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
T=vpnsync-feat-s5
[[ $# -gt 0 ]] || set -- 22.04 24.04 alma dkms-22.04 dkms-24.04 move-24.04
fails=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
tmp=$(mktemp -d)
wipe() { docker rm -f $T-srv $T-cli $T-web >/dev/null 2>&1; docker network rm $T-a $T-b >/dev/null 2>&1; }
trap 'wipe; docker rmi -f $T-img >/dev/null 2>&1; rm -rf "$tmp"' EXIT
if [[ -z "${AWG_BIN:-}" ]]; then
	AWG_BIN="$tmp/bin"; mkdir "$AWG_BIN"
	docker run --rm --name $T-build -v "$AWG_BIN:/out" golang:1.25-bookworm bash -c 'set -e
		git clone -q --depth 1 -b v3.1.20260828 https://github.com/amnezia-vpn/amneziawg-go /a && cd /a && CGO_ENABLED=0 go build -trimpath -o /out/amneziawg-go .
		git clone -q --depth 1 -b v3.1.20260812 https://github.com/amnezia-vpn/amneziawg-tools /b && cd /b/src && make -s LDFLAGS=-static WITH_WGQUICK=no >/dev/null && cp wg /out/awg' \
		>/dev/null 2>&1 || { echo "couldn't build amneziawg-go"; exit 1; }
fi
s() { docker exec -i $T-srv bash -c "$1"; }
c() { docker exec -i $T-cli bash -c "$1"; }
boot() { for _ in $(seq 60); do s 'systemctl is-system-running 2>/dev/null' | grep -qE 'running|degraded' && return; sleep 1; done; }
# reach [SECONDS]: 1 when the far container answers the client
reach() { for _ in $(seq "${1:-12}"); do c "ping -c1 -W1 $WEB" >/dev/null 2>&1 && { echo 1; return; }; done; echo 0; }
# what the server is, to see that nothing is left
snap() {
	s 'find /etc /usr/local /root /lib/systemd /usr/src /lib/modules /var/lib/dkms /var/lib/apt/lists/ppa* -type f ! -path "/etc/firewalld/*" ! -path "/etc/ld.so.cache" ! -path "/etc/hosts" ! -path "*/apt/lists/partial/*" ! -path "/lib/modules/*/modules.*" ! -path "/etc/mtab" ! -path "*/.cache/*" ! -name "*.pyc" ! -name ".awg*" -print0 2>/dev/null | sort -z | xargs -0 sha256sum
	dpkg-query -W -f "\${db:Status-Abbrev} \${Package}\n" 2>/dev/null || rpm -qa | sort
	iptables-save 2>/dev/null | grep "^-A" | grep -v DOCKER; firewall-cmd --permanent --list-all-zones 2>/dev/null; firewall-cmd --direct --get-all-rules 2>/dev/null; firewall-cmd --permanent --direct --get-all-rules 2>/dev/null; firewall-cmd --list-all-zones 2>/dev/null
	ip -o link | cut -d: -f2 | cut -d@ -f1; sysctl -n net.ipv4.ip_forward; systemctl list-unit-files --no-legend 2>/dev/null | grep -i vpn'
}
same() { if diff <(echo "$1") <(echo "$2") > "$tmp/diff"; then echo same; else head -n 12 "$tmp/diff"; fi; }

image() { # image BASE: with systemd and what a VPN Sync server has
	local f="$tmp/img"; rm -rf "$f"; mkdir "$f"
	sed -n '/^-----BEGIN/,/^-----END/p' server/addons/amneziawg.sh > "$f/key.asc"
	case "$1" in
	alma) cat > "$f/Dockerfile" <<'D'
FROM almalinux/9-init
RUN dnf install -y -q epel-release >/dev/null 2>&1; dnf install -y -q iproute iptables-nft python3 openssl procps-ng qrencode iputils firewalld kmod tar diffutils findutils >/dev/null
CMD ["/sbin/init"]
D
	;;
	*) cat > "$f/Dockerfile" <<D
FROM ubuntu:$1
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables python3 openssl curl procps qrencode iputils-ping ca-certificates kmod >/dev/null 2>&1
CMD ["/sbin/init"]
D
	# awg from the archive, as someone might have it already; or (plain) what DKMS needs, downloaded but not installed
	if [[ "${2:-}" == plain ]]; then echo 'RUN rm -f /etc/apt/apt.conf.d/docker-clean; mkdir -p /opt/debs/partial && apt-get install -y -qq -d --no-install-recommends -o Dir::Cache::archives=/opt/debs dkms linux-headers-generic make bc >/dev/null' >> "$f/Dockerfile"
	else cat >> "$f/Dockerfile" <<D
COPY key.asc /etc/apt/keyrings/theirs.asc
RUN . /etc/os-release && echo "deb [signed-by=/etc/apt/keyrings/theirs.asc] https://ppa.launchpadcontent.net/amnezia/ppa/ubuntu \$VERSION_CODENAME main" > /etc/apt/sources.list.d/theirs.list && apt-get update -qq && apt-get install -y -qq --no-install-recommends amneziawg-tools >/dev/null 2>&1
D
	fi ;;
	esac
	docker build -q -t $T-img "$f" >/dev/null || { echo "FAIL no image for $1"; fails=$((fails + 1)); return 1; }
}
start() { # the containers; $WEB is only reachable through the server
	wipe
	docker network create $T-a >/dev/null; docker network create --internal $T-b >/dev/null
	local n
	for n in srv cli; do docker run -d --name $T-$n --privileged --cgroupns private --network $T-a --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" $T-img >/dev/null; done
	docker network connect $T-b $T-srv
	docker run -d --name $T-web --network $T-b $T-img sleep 100000 >/dev/null
	docker cp -q "$AWG_BIN/amneziawg-go" $T-cli:/usr/local/bin/; [[ $1 == *.* ]] || docker cp -q "$AWG_BIN/awg" $T-cli:/usr/local/bin/
	WEB=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-b\").IPAddress}}" $T-web)
	IP=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$T-a\").IPAddress}}" $T-srv)
	boot
	# a server with devices of WireGuard's (which isn't running), one of them paused elsewhere
	s "install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync /root/vpn-setup /etc/wireguard /etc/vpn-sync/addons
		install -m 644 /repo/server/lib/* /usr/local/lib/vpn-sync/; install -m 755 /repo/server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 /repo/server/bin/* /usr/local/sbin/
		echo $IP > /var/lib/vpn-sync/endpoint; 
		printf '[Interface]\nAddress = 10.66.0.1/24\nListenPort = 51820\n' > /etc/wireguard/wg0.conf
		i=2; for n in phone tablet paused; do printf '# BEGIN_PEER %s\n[Peer]\nPublicKey = P\nAllowedIPs = 10.66.0.%s/32\n# END_PEER %s\n' \$n \$i \$n >> /etc/wireguard/wg0.conf; printf '[Peer]\nEndpoint = $IP:51820\n' > /root/vpn-setup/\$n.conf; i=\$((i+1)); done
		echo '{\"paused\": {}}' > /etc/vpn-sync/addons/other.held; sysctl -q -w net.ipv4.ip_forward=0"
}
# tunnel NAME: the client with that device's profile as it is (but its DNS: there's no resolvconf); only what's for the far side goes through it
tunnel() {
	c 'pkill amneziawg-go; sleep 0.3; ip link del t0 2>/dev/null; rm -f /var/run/amneziawg/t0.sock'
	s "cat /root/vpn-setup/addons/amneziawg/$1.conf" | c 'mkdir -p /k; umask 077; cat > /k/p.conf; grep -vE "^(Address|DNS|MTU)" /k/p.conf > /k/t0.conf; amneziawg-go t0 >/dev/null 2>&1; sleep 0.5; awg setconf t0 /k/t0.conf && ip addr add "$(sed -n "s/^Address = //p" /k/p.conf)" dev t0 && ip link set t0 mtu "$(sed -n "s/^MTU = //p" /k/p.conf)" up'
	c "ip route replace blackhole $WEB metric 1000; ip route replace $WEB dev t0"          # (through it or not at all)
}
L=/root/vpn-setup/addons/amneziawg A=/etc/vpn-sync/addons

e2e() {
	local d=$1 a b k
	echo "== $d"
	image "$d" || return
	start "$d"
	[[ $d != alma ]] || { docker cp -q "$AWG_BIN/awg" $T-srv:/usr/local/bin/; s 'systemctl enable -q --now firewalld'; }
	ok "refused without amneziawg-go" "$(s 'vpn-addon install amneziawg 2>&1 >/dev/null | grep -cE "needs Ubuntu|is a container"')" 1
	ok "and nothing is there" "$(s "ls -A $A")" other.held
	docker cp -q "$AWG_BIN/amneziawg-go" $T-srv:/usr/local/bin/
	a=$(snap)
	s 'ip link add awg0 type dummy'; s 'vpn-addon install amneziawg >/dev/null 2>&1'; ok "someone else's awg0 is left alone" "$?,$(s 'ip link show awg0 | grep -c awg0')" 1,1; s 'ip link del awg0'
	ok "a port in use is refused" "$(s 'python3 -c "import socket,time; x=socket.socket(2,2); x.bind((\"\",51821)); time.sleep(4)" & sleep 1; vpn-addon install amneziawg 2>&1 | grep -c "already in use"')" 1
	sleep 4

	# ---- what goes wrong on the way
	s 'mv /usr/local/bin/amneziawg-go /usr/local/bin/.awg; printf "#!/bin/sh\nexit 1\n" > /usr/local/bin/amneziawg-go; chmod +x /usr/local/bin/amneziawg-go; vpn-addon install amneziawg >/dev/null 2>&1'; k=$?; s 'mv /usr/local/bin/.awg /usr/local/bin/amneziawg-go'
	ok "an engine that doesn't start: nothing left" "$k,$(same "$a" "$(snap)")" 1,same
	s 'mv /usr/bin/qrencode /usr/bin/.awgq; printf "#!/bin/sh\nexit 1\n" > /usr/bin/qrencode; chmod +x /usr/bin/qrencode; vpn-addon install amneziawg >/dev/null 2>&1'; k=$?; s 'mv /usr/bin/.awgq /usr/bin/qrencode'
	ok "its profiles fail: nothing left" "$k,$(same "$a" "$(snap)")" 1,same
	s 'vpn-addon install amneziawg >/dev/null 2>&1 & p=$!; for _ in $(seq 100); do ip link show awg0 >/dev/null 2>&1 && break; sleep 0.05; done; kill -TERM $p; wait $p'; k=$?
	ok "stopped half way: nothing left" "$k,$(same "$a" "$(snap)")" 130,same
	s 'vpn-addon install amneziawg 2>&1 | true'
	s 'for _ in $(seq 40); do flock -n /run/vpn-sync.lock true && break; sleep 0.5; done'
	ok "a caller that's gone: nothing left" "$(same "$a" "$(snap)")" same
	s 'setsid vpn-addon install amneziawg >/dev/null 2>&1 & p=$!; for _ in $(seq 100); do ip link show awg0 >/dev/null 2>&1 && break; sleep 0.05; done; kill -9 -$p; sleep 0.5'
	ok "killed (power lost): something is left" "$(s "ls -d $A/amneziawg")" $A/amneziawg

	# ---- installed
	s 'vpn-addon install amneziawg' > "$tmp/o" 2>&1; ok "installs, over what's left" "$?,$(grep -c '^INSTALLED=amneziawg' "$tmp/o")" 0,1
	ok "a subnet that's free" "$(s 'vpn-addon info amneziawg | sed -n s/SUBNET=//p')" 10.66.1.0/24
	ok "and its port in the list" "$(s 'vpn-addon list' | cut -f2-5,7)" "$(printf 'amneziawg\tvpn\tactive\tcatalog\tudp 51821')"
	ok "only root reads it" "$(s "stat -c %a $A/amneziawg $A/amneziawg/config.json $A/amneziawg/awg0.conf $L $L/phone.conf $L/phone-qr.png | paste -sd, -")" 700,600,600,700,600,600
	ok "paused elsewhere: paused here, held as 600" "$(s "stat -c %a $A/amneziawg.held; awg show awg0 peers | wc -l; ls $L/paused.conf" | paste -sd, -)" 600,2,$L/paused.conf
	ok "settings within their limits" "$(s "python3 - $A/amneziawg/config.json" <<'P'
import json, sys
s = json.load(open(sys.argv[1]))["settings"]; h = [s["H%d" % i] for i in (1, 2, 3, 4)]
print(4 <= s["Jc"] <= 8 and 40 <= s["Jmin"] <= 70 and 80 <= s["Jmax"] <= 200 and 15 <= s["S1"] <= 150 and 15 <= s["S2"] <= 150 and s["S1"] + 56 != s["S2"] and len(set(h)) == 4 and min(h) > 4 and max(h) < 2**31 and len(s) == 9)
P
)" True
	ok "no secrets in a process list" "$(s "sed -n 's/^PrivateKey = //p' $A/amneziawg/awg0.conf > /run/k; cat /proc/[0-9]*/cmdline 2>/dev/null | tr '\0' ' ' | grep -acF -f /run/k")" 0
	tunnel phone; ok "a tunnel, and through it" "$(reach),$(c 'awg show t0 latest-handshakes | awk "{print (\$2 > 0)}"')" 1,1
	# counted, and in the report
	s 'vpn-usage collect; vpn-report collect' >/dev/null 2>&1; c "ping -c20 -i0.05 -s1000 -q $WEB >/dev/null"; s 'vpn-usage collect; vpn-report collect' >/dev/null 2>&1
	used() { s 'vpn-usage report' | awk -F'\t' '$1=="USAGE" && $2=="phone" { print ($3 > 20000 && $4 > 20000 && $3 + $4 < 60000) }'; }
	ok "its data is counted" "$(used),$(s 'vpn-usage report' | grep -c '^UNCOUNTED')" 1,0
	ok "once" "$(s 'vpn-usage collect' >/dev/null 2>&1; used)" 1
	ok "its connection is in the report" "$(s 'vpn-report show' | awk -F'\t' '$1=="SEG" && $2=="phone" { print $3, $6 }'),$(s 'vpn-report networks' | awk -F'\t' '$1=="NET" { print $3 }')" "amneziawg open,amneziawg"
	s 'systemctl restart vpnsync-amneziawg'; tunnel phone; reach >/dev/null; c "ping -c20 -i0.05 -s1000 -q $WEB >/dev/null"
	s 'vpn-usage collect' >/dev/null 2>&1; ok "a new interface's counters count in full" "$(s 'vpn-usage report' | awk -F'\t' '$1=="USAGE" && $2=="phone" { print ($3 > 40000) }')" 1
	ok "and to the server itself" "$(c 'ip route replace 10.66.1.0/24 dev t0; ping -c1 -W2 10.66.1.1 >/dev/null && echo 1')" 1
	ok "full-size packets" "$(c "ping -c2 -W2 -M do -s 1252 $WEB >/dev/null && echo 1")" 1
	[[ $d != alma ]] || { s 'firewall-cmd -q --reload'; ok "firewalld reloaded" "$(reach)" 1; }
	[[ $d == alma ]] || {
		# the profile as a whole, with their own awg-quick
		c "ip route del blackhole $WEB"; c 'pkill amneziawg-go; sleep 0.3; grep -v ^DNS /k/p.conf > /k/q0.conf; awg-quick up /k/q0.conf >/k/log 2>&1'; ok "awg-quick takes the profile" "$?,$(c "ip route get $WEB" | grep -c 'dev q0'),$(reach)" 0,1,1
		c 'awg-quick down /k/q0.conf >/dev/null 2>&1; rm -f /k/q0.conf'; }

	# ---- suspended and back
	tunnel phone; ok "(connected)" "$(reach)" 1; k=$(s "cat $L/phone.conf")
	ok "suspend says so" "$(s 'vpn-addon users suspend phone')" "AmneziaWG: suspended phone"
	ok "a connected device is out at once" "$(reach 4)" 0; tunnel phone; ok "and doesn't get in again" "$(reach 4)" 0
	ok "suspended again, or nobody: nothing to do" "$(s 'vpn-addon users suspend phone nobody; echo $?')" 0
	ok "add refuses a suspended name" "$(s 'bash /usr/local/lib/vpn-sync/addons/amneziawg.sh users add phone 2>/dev/null; echo $?')" 1
	ok "held, its profile stays" "$(s "python3 -c 'import json; print(*sorted(json.load(open(\"$A/amneziawg.held\"))))'; stat -c %a $A/amneziawg.held; cat $L/phone.conf" | paste -sd' ' -)" "paused phone 600 $(paste -sd' ' - <<< "$k")"
	s 'vpn-addon users add fresh'; ok "its address isn't given away" "$(s "cat $L/fresh.conf" | grep -c "^Address = $(sed -n 's/^Address = //p' <<< "$k")")" 0
	ok "unsuspend" "$(s 'vpn-addon users unsuspend phone')" "AmneziaWG: unsuspended phone"; s 'vpn-addon profiles'
	ok "the same keys and address" "$([[ "$(s "cat $L/phone.conf")" == "$k" ]] && echo same)" same; tunnel phone; ok "and it's in" "$(reach)" 1

	s "mkdir -p /var/lib/vpn-sync/usage; printf 'kid\tmanual\t1\n' > /var/lib/vpn-sync/usage/paused.tsv; vpn-addon users add kid; cat $L/kid.conf" > "$tmp/o"; k=$(sed -n 's/^PrivateKey = //p' "$tmp/o")
	ok "one that's paused already starts suspended" "$(s "grep -cF '$k' $A/amneziawg.held $A/amneziawg/config.json | cut -d: -f2 | paste -sd, -")" 1,0
	s 'vpn-addon users unsuspend kid >/dev/null; vpn-addon users remove kid; rm -r /var/lib/vpn-sync/usage'; k=$(s "cat $L/phone.conf")

	# ---- the others aren't disturbed
	b=$(c 'awg show t0 latest-handshakes'); s 'vpn-addon users add more; vpn-addon users remove more'
	ok "a device added and removed: no one's session is" "$(reach 2),$([[ "$(c 'awg show t0 latest-handshakes')" == "$b" ]] && echo same)" 1,same
	s 'mv "$(command -v awg)" /usr/bin/.awgx; printf "#!/bin/sh\n[ \"\$1\" = syncconf ] && exit 1\nexec /usr/bin/.awgx \"\$@\"\n" > /usr/bin/awg; chmod +x /usr/bin/awg'
	b=$(s "cat $A/amneziawg/* $A/amneziawg.held | sha256sum"); s 'vpn-addon users suspend phone >/dev/null 2>&1'; k=$?
	ok "put back when it isn't taken" "$k,$([[ "$(s "cat $A/amneziawg/* $A/amneziawg.held | sha256sum")" == "$b" ]] && echo same),$(reach 2)" 1,same,1
	if [[ $d == alma ]]; then s 'rm /usr/bin/awg; mv /usr/bin/.awgx /usr/local/bin/awg'; else s 'mv /usr/bin/.awgx /usr/bin/awg'; fi

	# ---- restarts
	s 'systemctl restart vpnsync-amneziawg'; tunnel phone; ok "after a restart of the unit" "$(reach)" 1
	s 'pkill -9 amneziawg-go'; sleep 5; tunnel phone; ok "after its engine was killed" "$(s 'systemctl is-active vpnsync-amneziawg'),$(reach)" active,1
	s 'vpn-addon service amneziawg stop >/dev/null'
	ok "stopped: no interface, no rules" "$(s 'ip -o link | grep -c awg0; iptables-save | grep -c 10.66.1; firewall-cmd --direct --get-all-rules 2>/dev/null | grep -c 10.66.1' | paste -sd, -)" 0,0,0
	s 'vpn-addon users suspend phone >/dev/null; vpn-addon service amneziawg start >/dev/null'; ok "suspended while stopped" "$(s 'vpn-addon list | cut -f4'),$(tunnel phone; reach 4)" active,0
	s 'vpn-addon users unsuspend phone >/dev/null'; tunnel phone; ok "(back)" "$(reach)" 1
	docker restart -t 20 $T-srv >/dev/null; boot
	s 'for _ in $(seq 20); do systemctl is-active -q vpnsync-amneziawg && exit; sleep 1; done'; tunnel phone; ok "after the server restarts" "$(s 'vpn-addon list | cut -f4'),$(reach)" active,1

	# ---- profiles
	ok "its files are exported" "$(s 'vpn-export-profiles --device phone | tar t' | grep amneziawg/. | sort | paste -sd, -)" Links/amneziawg/phone-qr.png,Links/amneziawg/phone.conf
	ok "all of them too" "$(s 'vpn-export-profiles | tar tz' | grep -c 'Links/amneziawg/.*conf')" 4
	b=$(s 'vpn-export-profiles --hashes' | grep -E '^FILE.phone.amneziawg.[0-9a-f]{16}$')
	ok "with a fingerprint" "$(wc -l <<< "$b" | tr -d ' '),$(cut -f3 <<< "$b")" 1,amneziawg
	s 'sleep 1; vpn-endpoint-sync --ip 203.0.113.77 >/dev/null'
	ok "a new IP: profiles and QR codes follow" "$(s "grep -c 'Endpoint = 203.0.113.77:51821' $L/*.conf | cut -d: -f2 | paste -sd, -; [[ $L/phone-qr.png -nt /root/vpn-setup/phone.conf ]] || true; qrencode -t PNG -s 6 -o - < $L/phone.conf | cmp - $L/phone-qr.png && echo qr" | paste -sd' ' -)" "1,1,1,1 qr"
	ok "and then there's nothing to do" "$(s 'vpn-endpoint-sync --ip 203.0.113.77 | head -1')" "up to date: all configs use 203.0.113.77"
	ok "another fingerprint" "$([[ "$(s 'vpn-export-profiles --hashes' | grep -E '^FILE.phone.amneziawg')" != "$b" ]] && echo new)" new
	s "vpn-endpoint-sync --ip $IP >/dev/null"
	s "echo x > $L/gone.conf; vpn-addon profiles"; ok "a gone device's profile goes" "$(s "ls $L/gone.conf 2>/dev/null")" ""

	# ---- removed
	k=$(s "cat $L/phone.conf"); s 'vpn-addon users remove phone paused'; ok "removed, its files too" "$(s "ls $L | paste -sd, -; ls $A/amneziawg.held 2>/dev/null")" "fresh-qr.png,fresh.conf,tablet-qr.png,tablet.conf"
	sleep 1; ok "and it's out" "$(reach 4)" 0
	s 'vpn-addon users add phone'; ok "added again: new keys" "$([[ "$(s "grep ^PrivateKey $L/phone.conf")" != "$(grep ^PrivateKey <<< "$k")" ]] && echo new)" new
	s 'vpn-addon users add $(seq -f d%g 252) >/dev/null 2>&1'; ok "no addresses left: refused, as it was" "$?,$(s "awg show awg0 peers | wc -l")" 1,3
	s 'sysctl -q -w net.ipv4.ip_forward=1; systemctl restart vpnsync-amneziawg'
	ok "uninstalled" "$(s 'vpn-addon uninstall amneziawg | tail -1')" REMOVED=amneziawg
	s 'rm -rf /root/vpn-sync-backups; sysctl -q -w net.ipv4.ip_forward=0'; rm -f "$tmp/x"
	ok "nothing is left" "$(same "$(grep -v "vpn-setup/[a-z]*-wireguard-qr.png" <<< "$a")" "$(snap | grep -v "vpn-setup/[a-z]*-wireguard-qr.png")")" same
	[[ $d == alma ]] || ok "awg, which was there, stays" "$(s 'dpkg-query -W -f "\${Status}" amneziawg-tools')" "install ok installed"
}

# the packages and the module. (What runs is amneziawg-go, under the name of the module.)
dkms() {
	local d=$1 a k
	echo "== DKMS on Ubuntu $d"
	image "$d" plain || return
	start dkms
	s 'mkdir -p /opt/x; cat > /usr/local/bin/ip; chmod +x /usr/local/bin/ip' <<'X'
#!/bin/bash
[[ "$*" == "link add dev awg0 type amneziawg" ]] && exec /opt/x/engine awg0 >/dev/null 2>&1
exec /usr/sbin/ip "$@"
X
	docker cp -q "$AWG_BIN/amneziawg-go" $T-srv:/opt/x/engine
	s 'apt-get update -qq; k=$(apt-cache depends linux-headers-generic | sed -n "s/.*Depends: linux-headers-//p" | head -1); echo "$k" > /opt/x/k
		mkdir -p /lib/modules
		mkdir -p /opt/p/DEBIAN; chmod 755 /opt/p /opt/p/DEBIAN; printf "Package: linux-image-generic\nVersion: 9999\nArchitecture: all\nMaintainer: x\nDescription: x\n" > /opt/p/DEBIAN/control; dpkg-deb -b /opt/p /opt/p.deb >/dev/null; dpkg -i /opt/p.deb >/dev/null 2>&1; rm -r /opt/p /opt/p.deb
		printf "#!/bin/bash\n[[ \"\$1\" == -r ]] && exec cat /opt/x/k\nexec /usr/bin/uname \"\$@\"\n" > /usr/local/bin/uname
		printf "#!/bin/bash\n[[ \"\$1\" == amneziawg ]] || exit 0\n[[ -n \"\$(find /lib/modules/\$(cat /opt/x/k) -name \"amneziawg.ko*\" 2>/dev/null)\" ]]\n" > /usr/local/bin/modprobe
		printf "#!/bin/bash\n[[ -n \"\$(find /lib/modules/\$(cat /opt/x/k) -name \"amneziawg.ko*\" 2>/dev/null)\" ]]\n" > /usr/local/bin/modinfo
		printf "#!/bin/bash\nexit 1\n" > /usr/local/bin/systemd-detect-virt; chmod +x /usr/local/bin/*; find /lib/modules -mindepth 1 -delete'
	a=$(snap)
	debs() { s 'cp /opt/debs/*.deb /var/cache/apt/archives/'; }
	refused() { s 'vpn-addon install amneziawg 2>&1'| grep -c "$1" | tr -d '\n'; echo -n ,; same "$a" "$(snap)"; }
	s 'echo 9.9.9-nope > /opt/x/k2; mv /opt/x/k /opt/x/k0; mv /opt/x/k2 /opt/x/k'; ok "no headers for the running kernel: refused" "$(refused 'no headers for the running kernel (9.9.9-nope)')" 1,same; s 'mv /opt/x/k0 /opt/x/k'
	s 'printf "MemTotal: 500000 kB\nSwapTotal: 300000 kB\n" > /tmp/m; mount --bind /tmp/m /proc/meminfo'; ok "too little memory: refused" "$(refused '900 MB of memory')" 1,same; s 'umount /proc/meminfo'
	s 'mkdir -p /tmp/e; printf "\6\0\0\0\1" > /tmp/e/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c; mount -t tmpfs x /sys/firmware; mkdir -p /sys/firmware/efi/efivars; cp /tmp/e/* /sys/firmware/efi/efivars/'; ok "Secure Boot: refused" "$(refused 'Secure Boot is on')" 1,same; s 'umount /sys/firmware'
	s 'sed -i "s/ID=ubuntu/ID=debian/" /usr/lib/os-release'; ok "another system: refused" "$(s 'vpn-addon install amneziawg 2>&1' | grep -c 'needs Ubuntu 22.04')" 1; s 'sed -i "s/ID=debian/ID=ubuntu/" /usr/lib/os-release'
	s 'mv /usr/local/bin/systemd-detect-virt /opt/x/'; ok "a container: refused" "$(s 'vpn-addon install amneziawg 2>&1' | grep -c 'is a container')" 1; s 'mv /opt/x/systemd-detect-virt /usr/local/bin/'
	s 'cp /etc/hosts /tmp/h; echo 127.0.0.1 ppa.launchpadcontent.net >> /etc/hosts'; k=$(s 'vpn-addon install amneziawg 2>&1' | grep -c 'archive can.t be reached'); s 'cat /tmp/h > /etc/hosts'; ok "no archive: refused" "$k,$(same "$a" "$(snap)")" 1,same
	debs; # the lists' lock is held, as by unattended-upgrades, for a while
	s 'printf "import fcntl,time\nf=open(\"/var/lib/apt/lists/lock\",\"w\"); fcntl.lockf(f,fcntl.LOCK_EX); g=open(\"/var/lib/dpkg/lock-frontend\",\"w\"); fcntl.lockf(g,fcntl.LOCK_EX); time.sleep(20)\n" > /tmp/l.py; nohup python3 /tmp/l.py >/dev/null 2>&1 &'
	# a module that doesn't load
	s 'mv /usr/local/bin/modprobe /opt/x/; printf "#!/bin/sh\necho broken >&2; exit 1\n" > /usr/local/bin/modprobe; chmod +x /usr/local/bin/modprobe; date +%s > /tmp/t; vpn-addon install amneziawg > /tmp/o 2>&1; echo $? $(( $(date +%s) - $(cat /tmp/t) ))' > "$tmp/o"; s 'mv /opt/x/modprobe /usr/local/bin/'
	ok "waits for other installs (20 s)" "$([[ $(cut -d' ' -f2 "$tmp/o") -ge 15 ]] && echo waited)" waited
	ok "a module that doesn't load: nothing left" "$(cut -d' ' -f1 "$tmp/o"),$(s 'grep -c "module didn.t build" /tmp/o'),$(same "$a" "$(snap)")" 1,1,same
	debs; # stopped in the middle of apt
	s 'setsid vpn-addon install amneziawg >/dev/null 2>&1 & p=$!; for _ in $(seq 1200); do grep -qs "status unpacked" /var/log/dpkg.log && pgrep -x dpkg >/dev/null && break; sleep 0.1; done; sleep 2; kill -TERM -$p; wait $p'; s 'for _ in $(seq 300); do flock -n /run/vpn-sync.lock true && break; sleep 1; done'
	ok "stopped in the middle of apt: nothing left" "$(same "$a" "$(snap)")" same
	debs; s 'vpn-addon install amneziawg > /tmp/o 2>&1'; k=$?; ok "installs" "$k,$(s 'grep -c ^INSTALLED /tmp/o')" 0,1; [[ $k == 0 ]] || s 'tail -5 /tmp/o'
	ok "the module is built" "$(s 'find /lib/modules/$(cat /opt/x/k) -name "amneziawg.ko*" | wc -l; dkms status amneziawg | grep -c installed' | paste -sd, -)" 1,1
	ok "and will be for later kernels" "$(s 'dpkg-query -W -f "\${Status}" linux-headers-generic; echo; apt-mark showauto | grep -c "^linux-headers-$(cat /opt/x/k)$"' | paste -sd, -)" "install ok installed,1"
	ok "only AmneziaWG comes from its archive" "$(s 'apt-cache policy | grep -cE "^ +-1 https://ppa.launchpadcontent"')" 1
	tunnel phone; ok "a tunnel, and through it" "$(reach),$(s 'vpn-addon info amneziawg | sed -n s/ENGINE=//p')" "1,kernel module"
	s 'systemctl restart vpnsync-amneziawg'; tunnel phone; ok "after a restart" "$(reach)" 1
	# someone else's things since: theirs stay
	debs; s 'DEBIAN_FRONTEND=noninteractive apt-get install -y -qq make bc >/dev/null 2>&1'
	ok "uninstalled" "$(s 'vpn-addon uninstall amneziawg 2>&1 | tail -1')" REMOVED=amneziawg
	ok "what was installed since stays" "$(s 'dpkg-query -W -f "\${Status}," make bc')" "install ok installed,install ok installed,"
	s 'DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq make bc >/dev/null 2>&1'
	ok "nothing else is left" "$(same "$a" "$(snap)")" same
}

# ---- a backup, a fresh server and a restore: AmneziaWG's devices keep their keys, settings and addresses.
# (WireGuard, which a restore wants running, is a stand-in that holds its port)
wgq() { s 'cat > /etc/systemd/system/wg-quick@.service; systemctl daemon-reload' <<'U'
[Service]
ExecStart=/usr/bin/python3 -c "import socket, time; s = socket.socket(2, 2); s.bind(('', 51820)); time.sleep(1e9)"
U
}
restore() { s "vpn-backup restore --ip $IP < /root/b.tgz" > "$tmp/o" 2>&1; }
subnet() { s 'vpn-addon info amneziawg | sed -n s/SUBNET=//p'; }
move() {
	local k
	echo "== backup and restore on Ubuntu $1"
	image "$1" || return
	start "$1"; wgq; docker cp -q "$AWG_BIN/amneziawg-go" $T-srv:/usr/local/bin/
	# (not in the first free subnet, which a new server would give it)
	s 'ip route add blackhole 10.66.1.0/24; vpn-addon install amneziawg >/dev/null 2>&1'; ok "(installed)" "$(subnet)" 10.66.2.0/24
	tunnel phone; ok "(connected)" "$(reach)" 1; k=$(s "grep -v ^Endpoint $L/phone.conf")
	s 'vpn-backup create > /root/b.tgz'; docker cp -q $T-srv:/root/b.tgz "$tmp/b.tgz"
	ok "it's in the backup" "$(tar xzOf "$tmp/b.tgz" manifest | grep -E '^(format|addon amneziawg) ' | paste -sd, -)" "format 2,addon amneziawg 51821 10.66.2.0/24"
	# a fresh server, without amneziawg-go first: it can't take AmneziaWG (a container), and gets all the rest
	start "$1"; wgq; docker cp -q "$tmp/b.tgz" $T-srv:/root/b.tgz
	restore; ok "a server that can't take it: restored without it, and says why" \
		"$?,$(grep -c '^RESTORED=' "$tmp/o"),$(grep -c "^! AmneziaWG wasn't restored: it couldn't be installed here (this server is a container" "$tmp/o"),$(s "ls $A")" "0,1,1,other.held"
	docker cp -q "$AWG_BIN/amneziawg-go" $T-srv:/usr/local/bin/
	restore; ok "one that can: restored" "$?,$(grep -c '^AmneziaWG: restored$' "$tmp/o")" 0,1; [[ $(grep -c '^RESTORED=' "$tmp/o") == 1 ]] || tail -5 "$tmp/o"
	ok "in the backup's subnet" "$(subnet)" 10.66.2.0/24
	ok "the same keys, settings and address" "$([[ "$(s "grep -v ^Endpoint $L/phone.conf")" == "$k" ]] && echo same)" same
	ok "only root reads them" "$(s "stat -c %a $A/amneziawg $A/amneziawg/config.json $A/amneziawg/awg0.conf $L/phone.conf | paste -sd, -")" 700,600,600,600
	tunnel phone; ok "and the device is in" "$(reach)" 1
	restore; ok "again, over itself" "$?,$(grep -c '^AmneziaWG: restored$' "$tmp/o")" 0,1; tunnel phone; ok "(in)" "$(reach)" 1
	# a VPN that doesn't start: AmneziaWG, which the restore installed, goes again with everything else
	s 'vpn-addon uninstall amneziawg >/dev/null 2>&1; systemctl stop wg-quick@wg0; printf "[Service]\nExecStart=/bin/false\n" > /etc/systemd/system/wg-quick@.service; systemctl daemon-reload'
	restore; ok "a VPN that doesn't start: AmneziaWG goes again too" "$?,$(grep -c 'as it was before' "$tmp/o"),$(s "ls $A/amneziawg.conf 2>/dev/null")" 1,1,
	wgq; s 'ip route add blackhole 10.66.2.0/24'
	restore; ok "its subnet taken here: restored without it" "$?,$(grep -c "^! AmneziaWG wasn't restored: its devices' subnet (10.66.2.0/24) is in use on this server" "$tmp/o"),$(s "ls $A/amneziawg.conf 2>/dev/null")" 0,1,
}

for t in "$@"; do
	case "$t" in dkms-*) dkms "${t#dkms-}" ;; move-*) move "${t#move-}" ;; *) e2e "$t" ;; esac
done
[[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
