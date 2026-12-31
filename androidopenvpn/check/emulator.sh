#!/usr/bin/env bash
# Connects the built library to a real OpenVPN server, from an app of its own on Android's emulator:
#   ANDROID_SERIAL=emulator-5554 androidopenvpn/check/emulator.sh PHONE.ovpn [PART...]
# PHONE.ovpn is a profile of server/install.sh's with a UDP address and a TCP one (10.0.2.2 is this computer), and the server
# runs check/answer.py for 10.8.0.1 and 10.9.0.1. PART is one or more of the parts at the end; without, all of them but these:
#   network        turns the emulator's Wi-Fi and mobile data off and on
#   ipv6           IPV6_TO is an address beyond the VPN with something listening on port 8001, such as fec0::2 for this computer's ::1
#   speed          how long it takes to fetch 100 MB; directives: what becomes of a profile with one directive more
#   both           the Go library in the same process: TUNNEL_SO, WG_SETTINGS (a file) and WG_WEB (ADDRESS:PORT) say with what
# Needs JAVA_HOME, Android's SDK, python3 and openssl. It never touches another device than an emulator, takes its app off
# again at the end, and never shows anything of a profile.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
case "${ANDROID_SERIAL:-}" in emulator-*) ;; *) echo "ANDROID_SERIAL has to be an emulator's" >&2; exit 64 ;; esac
[ -r "${1:-}" ] || { echo "usage: ANDROID_SERIAL=emulator-5554 emulator.sh PHONE.ovpn [PART...]" >&2; exit 64; }
phone=$1; shift
sdk=${ANDROID_HOME:-$HOME/Library/Android/sdk} app=local.vpnsync.ovpncheck
udp=10.8.0.1 tcp=10.9.0.1 bad=0 said=0
adb() { "$sdk/platform-tools/adb" "$@" </dev/null; }

t=$(mktemp -d); chmod 700 "$t"
bye() { adb shell rm -f /data/local/tmp/vpnsync-load /data/local/tmp/vpnsync-load.sh >/dev/null 2>&1 || true
	[ -n "${KEEP:-}" ] || adb uninstall $app >/dev/null 2>&1 || true; rm -rf "$t"; }
trap bye EXIT
"$here/app.sh" "${LIBRARY:-$here/../out/jniLibs/arm64-v8a/libvpnsync-openvpn.so}" "$t/check.apk" "${TUNNEL_SO:-}" >"$t/app.log" 2>&1 || { cat "$t/app.log" >&2; exit 1; }
python3 -I "$here/profiles.py" "$phone" "$t/profiles"
[ -z "${WG_SETTINGS:-}" ] || cp "$WG_SETTINGS" "$t/profiles/wg.settings"
adb uninstall $app >/dev/null 2>&1 || true
adb install -t "$t/check.apk" >/dev/null
adb shell appops set $app ACTIVATE_VPN allow
( cd "$t/profiles" && COPYFILE_DISABLE=1 tar cf "$t/profiles.tar" ./* )
"$sdk/platform-tools/adb" shell "run-as $app sh -c 'mkdir -p files && tar xf - -C files'" < "$t/profiles.tar"

# act SECONDS WHAT ...: has the app do it, and shows what it says
act() {
	local max=$1 what=$2 out=""; shift 2
	adb logcat -c 2>/dev/null || true
	adb shell am start -W -n $app/.Start --es "do" "$what" "$@" >/dev/null 2>&1
	for _ in $(seq $((max * 4))); do
		sleep 0.25; out=$(adb logcat -d -v raw -s ovpncheck:I 2>/dev/null || true)
		case "$out" in *"DONE $what"*) break ;; esac
	done
	case "$out" in *"DONE $what"*) ;; *) out="$out
BAD $what: still at it after $max s" ;; esac
	out=$(printf '%s\n' "$out" | grep -vE '^(---|DONE)' || true)
	printf '%s\n' "$out"
	said=$((said + $(printf '%s\n' "$out" | grep -c '^ok' || true))); bad=$((bad + $(printf '%s\n' "$out" | grep -c '^BAD' || true)))
}
with() { local p=$1; shift; act "$@" --es profile "$p.ovpn"; }
load() { # load ADDRESS|off
	adb shell rm -f /data/local/tmp/vpnsync-load; sleep 1
	[ "$1" = off ] && return
	adb push "$here/load.sh" /data/local/tmp/vpnsync-load.sh >/dev/null 2>&1
	adb shell touch /data/local/tmp/vpnsync-load
	adb shell "sh /data/local/tmp/vpnsync-load.sh $1" >/dev/null 2>&1 &
}

rounds() { # up, something fetched, down: thirty times each; no file and no thread is left
	with udp 300 loop --es web $udp:8000 --ei n "${N:-30}"
	with tcp 300 loop --es web $tcp:8000 --ei n "${N:-30}"
}
stopping() { # stop() at every moment, from every thread, and a callback that throws
	with udp 100 early; with tcp 100 early
	with udp 150 inside --es ends ca-udp.ovpn; with udp 100 throws; with udp 60 numbers
}
busy() { # while everything else on the device sends and fetches as much as it can
	load $udp; with udp 300 busy --ei n "${N:-200}"
	load $tcp; with tcp 300 busy --ei n "${N:-200}"
	load off
}
ends() { # what doesn't lead anywhere: a code when the core ends by itself, else it tries until it's stopped (0)
	for k in udp tcp; do
		with ca-$k 40 ends --ei code -10 --ei ms 20000
		for p in tlscrypt cert dead; do with $p-$k 40 ends --ei code 0 --ei ms 15000; done
	done
	for p in garbage no-cert bad-cert file-ca file-cert file-key file-tls-crypt x-auth-user-pass x-auth-user-pass-file; do with $p 10 ends --ei code -2 --ei ms 5000; done
	with name 40 ends --ei code 0 --ei ms 15000
}
again() { # reconnect() with everything as it was
	with udp 30 up; act 30 reconnect; act 30 get --es web $udp:8000; act 10 down
	with tcp 30 up; act 30 reconnect; act 30 get --es web $tcp:8000; act 10 down
}
network() { # the way there goes, and another one comes
	local k a gone ms
	for k in udp tcp; do
		# (over UDP nobody notices that the way there is gone; a TCP connection is ended by Android, and the core tries again after 5 s)
		if [ $k = udp ]; then a=$udp gone=true ms=4000; else a=$tcp gone=false ms=12000; fi
		adb shell svc wifi enable; adb shell svc data enable; sleep 8
		with $k 30 up; act 20 get --es web $a:8000
		for _ in 1 2 3; do
			adb shell svc wifi disable; sleep 4; act 20 get --es web $a:8000 --ez dead $gone --ei ms $ms; act 40 reconnect; act 20 get --es web $a:8000
			adb shell svc wifi enable; sleep 10; act 40 reconnect; act 20 get --es web $a:8000
		done
		# nowhere to go for a while: it tries by itself, and reconnect() when there's a network again is quicker than its next try
		adb shell svc wifi disable; adb shell svc data disable; sleep 3; act 20 reconnect --ei ms 5000 --ez dead true; sleep 10
		adb shell svc wifi enable; adb shell svc data enable; sleep 10; act 40 reconnect; act 20 get --es web $a:8000
		act 10 down
	done
}
directives() { # (ONLY: those that begin so) one directive more each: how it goes, for README.md's table; nothing here is right or wrong
	local p
	for p in "$t"/profiles/x-${ONLY:-}*.ovpn; do
		p=$(basename "$p" .ovpn); printf '%s: ' "${p#x-}"; with "$p" 20 what --ei ms 6000
	done
}
ipv6() { with udp 60 ipv6 --es to "$IPV6_TO"; } # a server without IPv6: none of it may go past the VPN
both() { with udp 300 both --es web $udp:8000 --es settings wg.settings --es web2 "$WG_WEB" --ei n "${N:-10}"; }

speed() { with udp 200 speed --es web $udp:8000; with tcp 200 speed --es web $tcp:8000; } # 100 MB, five times; and the processor's time
[ $# -gt 0 ] || set -- rounds stopping again ends busy
for part in "$@"; do
	case "$part" in rounds|stopping|again|ends|busy|network|directives|ipv6|both|speed) echo "== $part"; $part ;; *) echo "no part $part" >&2; exit 64 ;; esac
done
echo "== $said as they should be, $bad not"
[ "$bad" = 0 ]
