#!/usr/bin/env bash
# Pocket ID: people sign in to the owner's own apps with a passkey (it's an OpenID Connect provider). A passkey belongs
# to a domain name, so this needs dynamic DNS; and a browser wants a certificate it trusts, which is the subscriptions'
# when they are on for the same name, else one of its own, got the same way (common.sh, vpn-sub).
# In $STATE (root's only): conf (name, port, the admin's id, since when it's there and under this name), key (what its
# database is encrypted with), env (its settings, made from those), lego/ (its own certificate, while it needs one), loaded
# (the settings and unit it last started with), links (the sign-in links it gave, as hashes), refused (settings it didn't start
# with, as a hash); and while something new is tried: untried (it hasn't been up with that yet), restoring/ (the settings from
# before a restore).
# In $VAR: data/ (only Pocket ID's user reads it), tls/ (a copy of the certificate and key, for that user); and while
# something new is tried, the data from before it: data.old (a restore), data.before (an update). damaged-DATE/: data, key and
# conf of one that couldn't be copied as sound when a restore took its place; only the owner removes that, or uninstall.
# Besides what every add-on has:
#   run | started | ended    (its unit) Pocket ID itself, unless it has no user; what is noted once it's up; and when it ends
#                        by a fault, "failed" below is started, if there's something for it
#   may PORTS            (vpn-addon) 0 when it can be installed here; else why not
#   renew                (vpnsync-pocketid-renew.timer, vpn-sub, vpn-endpoint-sync, install.sh) the certificate when it's due,
#                        the name, the unit and settings as these tools write them, and what a restore or an update that was
#                        cut off left
#   failed               (vpnsync-pocketid-failed.service, when its unit fails) only that last one. (Not a renewal: a change of
#                        name that fails would start the next try by itself, again and again)
#   sub-on | sub-off     (vpn-sub) the subscriptions take over the certificate and TCP 80, or leave them
#   save DIR | restore DIR [keep]   (vpn-backup) what a backup has of it. save ends with 78 when what's here has no users or is
#                        damaged, for certain, else 1; restore with 70 when what was here couldn't be put back either. keep:
#                        there's no copy of what is here, so it goes to damaged-DATE/
#   settle               (vpn-update) what an update or a restore that was cut off left: finished, or taken back
#   freeze | thaw | drop     (vpn-update) a copy of its data from before an update; back to that; not needed any more
#   answers              0 when it answers over HTTPS, and could start again
#   waiting              since when its admin has had no passkey (epoch); nothing when there is one
set -euo pipefail
# counted DIR WHAT [COMMAND...]: 0 when the database in DIR has a user (WHAT: users) or an admin (admins), or has no damage by SQLite's
# own check (whole). 78 when it hasn't for certain, also as there is no database, or it's broken; 1 for all that may pass (a
# full disk, a lock, a fault of the disk, anything unknown). It says which. COMMAND: what python3 is run with
counted() {
	"${@:3}" python3 -I -c 'import os, sqlite3, sys
p, what = sys.argv[1:]
ask = {"users": "SELECT count(*) FROM users", "admins": "SELECT count(*) FROM users WHERE is_admin", "whole": "PRAGMA integrity_check(1)"}[what]
try: os.stat(p)
except (FileNotFoundError, NotADirectoryError): print("there is no database"); sys.exit(78)
except OSError as e: print("the database can\x27t be read: %s" % e.strerror); sys.exit(1)
try: n = sqlite3.connect("file:%s?mode=ro" % p, uri=True, timeout=10).execute(ask).fetchone()[0]
except sqlite3.Error as e:
    print("the database can\x27t be read: %s" % e)
    sys.exit(78 if any(t in str(e) for t in ("no such table", "not a database", "malformed")) else 1)
if what == "whole":
    if n != "ok": print("the database is damaged"); sys.exit(78)
elif not n: print("the database has no " + what[:-1]); sys.exit(78)' "$1/pocket-id.db" "$2"
}
# Every start of Pocket ID comes through here, as its own user (before anything below: the settings are in the environment, and
# a variable of this script would take the place of one). Whoever asks a Pocket ID without users first becomes its admin:
# so one that would listen on its public port isn't started without any, however its database was lost. 78: not to be
# tried again and again (the unit); 1, when that can't be told now: it's tried again. On its socket (set_up) only root and its own user reach it
if [[ "${1:-}" == run ]]; then
	if [[ -z "${UNIX_SOCKET:-}" ]]; then
		rc=0; why=$(counted "$DB_CONNECTION_STRING" users) || rc=$?
		if [[ $rc -ne 0 ]]; then
			echo "Pocket ID isn't started: ${why:-the database could not be read}. Without a user, whoever opened its address first would become its admin" >&2
			[[ $rc -eq 78 ]] || rc=1
			exit $rc
		fi
	fi
	exec /opt/pocket-id/pocket-id
fi
. /usr/local/lib/vpn-sync/common.sh
# (what is removed below is written out in full: never a path with something missing in it)
ID=pocketid PORT=8449
D=/opt/pocket-id BIN=/opt/pocket-id/pocket-id
STATE=/etc/vpn-sync/addons/pocketid
VAR=/var/lib/vpnsync-pocketid
U=vpnsync-pocketid
SYSD=/etc/systemd/system UNIT=vpnsync-pocketid.service RENEW=vpnsync-pocketid-renew FAILED=vpnsync-pocketid-failed.service
SOCK=$VAR/data/setup.sock
UNTRIED=$STATE/untried UNDO=$STATE/restoring

get() { sed -n "s/^$1=//p" "$STATE/conf" 2>/dev/null || true; }
put() { # put KEY VALUE [KEY VALUE...]: all of them in one step
	local c; c=$(cat "$STATE/conf" 2>/dev/null || true)
	while [[ $# -ge 2 ]]; do c="$(grep -v "^$1=" <<< "$c" || true)"$'\n'"$1=$2"; shift 2; done
	( umask 077; grep . <<< "$c" > "$STATE/conf.new" ) && mv "$STATE/conf.new" "$STATE/conf"
}
same_or_put() { # same_or_put FILE MODE < TEXT: in one step, never half of it. 1 when it was the same already
	local new; new=$(cat)
	[[ -n "$new" ]] || return 1
	[[ "$new" != "$(cat "$1" 2>/dev/null)" ]] || return 1
	( umask 077; printf '%s\n' "$new" > "$1.new" ) && chmod "$2" "$1.new" && mv "$1.new" "$1"
}
url() { local p; p=$(get port); [[ "$p" != 443 ]] || p=""; echo "https://$(get name)${p:+:$p}"; }
fail() { echo "Pocket ID: $*" >&2; logger -t vpn-sync -p user.err -- "Pocket ID: $*" 2>/dev/null || true; }
# what has to be open: its own port, and TCP 80 for Let's Encrypt's checks unless the subscriptions have that
ports() { if sub_on && [[ "${1:-}" != alone ]]; then echo "tcp $(get port)"; else echo "tcp $(get port) tcp 80"; fi; }
listed() { # listed "PORTS": the server's firewall, the lists and the provider's firewall go by these
	fw_close "$ID"; fw_open "$ID" "$1" || echo "! couldn't open $1 in this server's firewall" >&2
	[[ ! -f "$ADDON_DIR/$ID.conf" ]] || sed -i "s/^PORTS=.*/PORTS=\"$1\"/" "$ADDON_DIR/$ID.conf"
}

# ---- its settings and its unit
env_text() { # env_text [setup]: setup is without a port, on a socket in its own folder, which only root and it can reach
	printf 'APP_URL=%s\nENCRYPTION_KEY=%s\n' "$(url)" "$(cat "$STATE/key")"
	printf 'DB_CONNECTION_STRING=%s\nUPLOAD_PATH=%s\nCACHE_PATH=%s\n' "$VAR/data" "$VAR/data/uploads" "$VAR/data/cache"
	# nothing leaves the server by itself: no statistics, no look for a newer version (vpn-update does that), no lists
	# of authenticators or icons, no database of places
	printf 'ANALYTICS_DISABLED=true\nVERSION_CHECK_DISABLED=true\nFIDO_MDS_URL=disabled\nFIDO_CMDS_URL=disabled\nICON_LIBRARY_URL=disabled\nMAXMIND_LICENSE_KEY=\n'
	# only the admin adds people, and they need no e-mail address (it sends none)
	printf 'ALLOW_USER_SIGNUPS=disabled\nREQUIRE_USER_EMAIL=false\n'
	if [[ "${1:-}" == setup ]]; then printf 'UNIX_SOCKET=%s\nSTATIC_API_KEY=%s\n' "$SOCK" "$SETUP_KEY"
	# (no HOST: every address, over IPv4 and IPv6)
	else printf 'HOST=\nPORT=%s\nTLS_CERT_FILE=%s\nTLS_KEY_FILE=%s\n' "$(get port)" "$VAR/tls/cert.pem" "$VAR/tls/key.pem"; fi
}
write_env() { ( umask 077; env_text "$@" > "$STATE/env.new" ) && mv "$STATE/env.new" "$STATE/env"; }
named_env() { ( umask 077; sed "s|^APP_URL=.*|APP_URL=$(url)|" "$STATE/env" > "$STATE/env.new" ) && mv "$STATE/env.new" "$STATE/env"; }          # only the name anew
unit_text() {
	local cap=""; (( $(get port) >= 1024 )) || cap=CAP_NET_BIND_SERVICE
	# (each of these is known to systemd 249 and 252; one that isn't, on an older system, is passed over)
	cat <<EOF
[Unit]
Description=Pocket ID, sign-in with passkeys (set up by vpn-sync)
After=network-online.target
Wants=network-online.target
# (at once, so that what a restore or an update that was cut off left is settled, and it runs again. This is when it isn't
# tried again; while it is, before systemd 254, only ExecStopPost below comes to it)
OnFailure=$FAILED
[Service]
# (it says when it's ready: after a crash it waits 90 seconds first, to be sure that it's the only one)
Type=notify
User=$U
EnvironmentFile=$STATE/env
WorkingDirectory=$VAR/data
ExecStart=/bin/bash $LIB_DIR/addons/pocketid.sh run
# (as root)
ExecStartPost=-+/bin/bash $LIB_DIR/addons/pocketid.sh started
ExecStopPost=-+/bin/bash $LIB_DIR/addons/pocketid.sh ended
SyslogIdentifier=pocket-id
Restart=on-failure
RestartSec=5
# (it has no user, or its data isn't there: trying again changes nothing)
RestartPreventExitStatus=78 200 226
TimeoutStartSec=300
UMask=0077
MemoryMax=384M
NoNewPrivileges=true
CapabilityBoundingSet=$cap
AmbientCapabilities=$cap
ProtectSystem=strict
ReadWritePaths=$VAR/data
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectKernelLogs=true
ProtectControlGroups=true
ProtectClock=true
ProtectHostname=true
ProtectProc=invisible
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
RestrictNamespaces=true
RestrictRealtime=true
RestrictSUIDSGID=true
RemoveIPC=true
LockPersonality=true
MemoryDenyWriteExecute=true
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallErrorNumber=EPERM
[Install]
WantedBy=multi-user.target
EOF
}
write_units() { # write_units [others]: others: not its own. 1 when they were like this already
	local rc=1
	[[ "${1:-}" == others ]] || ! unit_text | same_or_put "$SYSD/$UNIT" 644 || rc=0
	! printf '[Unit]\nDescription=The certificate and name of Pocket ID (vpn-sync)\nWants=network-online.target\nAfter=network-online.target\n[Service]\nType=oneshot\nTimeoutStartSec=1800\nExecStart=/bin/bash %s/addons/pocketid.sh renew\n' "$LIB_DIR" | same_or_put "$SYSD/$RENEW.service" 644 || rc=0
	! printf '[Unit]\nDescription=The certificate and name of Pocket ID (vpn-sync)\n[Timer]\nOnCalendar=*-*-* 03/6:00:00\nRandomizedDelaySec=45m\nPersistent=true\n[Install]\nWantedBy=timers.target\n' | same_or_put "$SYSD/$RENEW.timer" 644 || rc=0
	! printf '[Unit]\nDescription=What was cut off while Pocket ID was changed (vpn-sync)\n[Service]\nType=oneshot\nTimeoutStartSec=1800\nExecStart=/bin/bash %s/addons/pocketid.sh failed\n' "$LIB_DIR" | same_or_put "$SYSD/$FAILED" 644 || rc=0
	[[ $rc -ne 0 ]] || systemctl daemon-reload
	return $rc
}
running() { systemctl is-active --quiet "$UNIT"; }
stopped() { [[ "$(systemctl is-active "$UNIT" 2>/dev/null || true)" == inactive ]]; }          # (by someone: one that can't run has failed)
starting() { [[ "$(systemctl show -p SubState --value "$UNIT" 2>/dev/null)" == start* ]]; }          # (that can be a long change of its database)
loaded() { cat "$STATE/env" "$SYSD/$UNIT" 2>/dev/null | sha256sum | cut -d' ' -f1; }          # what it is started with
retried() { local n; n=$(systemctl show -p NRestarts --value "$UNIT" 2>/dev/null || true); (( ${n:-0} > 0 )); }          # (it failed, and systemd is at it again: not a first start)
restart() { systemctl reset-failed "$UNIT" 2>/dev/null || true; timeout 330 systemctl restart "$UNIT" 7>&- 8>&- 9>&-; }
answers() { # (its certificate is for the name, and this asks at the server itself)
	local _
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		[[ "$(curl -sk -m 5 -o /dev/null -w '%{http_code}' "https://127.0.0.1:$(get port)/healthz" 2>/dev/null)" == 204 ]] && return 0
		sleep 1
	done
	return 1
}
# its own commands, as its own user (as root they would leave files in its folder that it can't write to). The settings
# go through the environment, not on the command line, where everyone on the server could read them. IN and IN_KEY: with
# the data in that folder and the key in that file, not its own
as_it() (
	umask 077; set -a; . "$STATE/env"
	# shellcheck disable=SC2034  # (set -a hands them to the program)
	[[ -z "${IN:-}" ]] || { DB_CONNECTION_STRING=$IN UPLOAD_PATH=$IN/uploads CACHE_PATH=$IN/cache ENCRYPTION_KEY=$(cat "$IN_KEY"); }
	set +a; cd "$DB_CONNECTION_STRING"; exec runuser -u "$U" -- "$BIN" "$@" 7>&- 8>&- 9>&-
)
has() ( cd /; counted "$1" "$2" runuser -u "$U" -- )          # has DIR users|admins, asked as its own user (see counted)
data_dir() { install -d -m 700 -o "$U" -g "$U" "$VAR/data"; }

# ---- the certificate
subs_have() { sub_on && [[ "$(sub_get ip)" == "$1" && -s "$(cert_of "$SUB_DIR" "$1")" ]]; }      # the subscriptions have one for that name
get_cert() { # get_cert NAME: there is one for it, and not about to end (the subscriptions renew theirs themselves). 75: another renewal
	local c left
	! subs_have "$1" || return 0
	c=$(cert_of "$STATE" "$1")
	# (one the subscriptions had for it, before they took another name)
	if [[ ! -s "$c" && -s "$(cert_of "$SUB_DIR" "$1")" ]]; then cp -a "$SUB_DIR/lego" "$STATE/"; fi
	left=$(( $(cert_ends "$c") - $(date +%s) ))
	(( left < $(cert_due "$1") )) || return 0
	lego_get "$STATE" || { echo "couldn't get lego" >&2; return 1; }
	lego_run "$STATE" "$1" && [[ -s "$c" ]]
}
# put_cert NAME: that certificate and its key where Pocket ID reads them. It looks at them again by itself when they
# change, so nobody notices. Not a pair that is half written: a renewal of the subscriptions' is under way
put_cert() {
	local c k n
	if subs_have "$1"; then c=$(cert_of "$SUB_DIR" "$1"); else c=$(cert_of "$STATE" "$1"); fi
	k=${c%.crt}.key
	[[ -s "$c" && -s "$k" ]] || return 1
	install -d -m 750 -g "$U" "$VAR/tls"
	if ! cmp -s "$c" "$VAR/tls/cert.pem" || ! cmp -s "$k" "$VAR/tls/key.pem"; then
		install -m 640 -g "$U" "$c" "$VAR/tls/.cert"; install -m 640 -g "$U" "$k" "$VAR/tls/.key"
		n=$(openssl x509 -pubkey -noout -in "$VAR/tls/.cert" 2>/dev/null) || n=""
		if [[ -z "$n" || "$n" != "$(openssl pkey -pubout -in "$VAR/tls/.key" 2>/dev/null)" ]]; then
			rm -f /var/lib/vpnsync-pocketid/tls/.cert /var/lib/vpnsync-pocketid/tls/.key; return 1
		fi
		mv "$VAR/tls/.key" "$VAR/tls/key.pem"; mv "$VAR/tls/.cert" "$VAR/tls/cert.pem"
	fi
	# one certificate and one renewal: its own isn't needed while the subscriptions have it
	if subs_have "$1"; then rm -rf /etc/vpn-sync/addons/pocketid/lego; fi
}

# ---- its settings, as these tools write them
# settings_back UNIT ENV: as they were, but never a unit that would start it without a user
settings_back() {
	same_or_put "$STATE/env" 600 <<< "$2" || true
	if [[ "$1" == *"/pocketid.sh run"* ]]; then same_or_put "$SYSD/$UNIT" 644 <<< "$1" || true; systemctl daemon-reload; fi
}
# Written anew when they differ (these tools are newer, or a change of name was cut off), and Pocket ID is started again when
# it runs with others. One that was stopped stays stopped. When it doesn't come up with them it gets back what it had, and
# isn't tried with the same ones again (each try stops one that works) until they or its program are others, or a week is
# over: it may have been something that passed. (By any name: a change of it is no reason to try them again)
settings_again() {
	local u e want new=0
	want=$( { unit_text; env_text | grep -v '^APP_URL='; stat -c '%s %Y' "$BIN"; } | sha256sum | cut -d' ' -f1)
	if [[ "$want" == "$(cat "$STATE/refused" 2>/dev/null)" && -n "$(find "$STATE/refused" -mtime -7)" ]]; then
		write_units others || true
		echo "Pocket ID: its new settings are left out until $(date -d "@$(( $(stat -c %Y "$STATE/refused") + 7 * 86400 ))" +%F), as it didn't start with them; it runs with the ones from before"
		# (a change of name that was cut off is finished with those)
		if ! grep -qxF "APP_URL=$(url)" "$STATE/env"; then named_env; if running; then restart && answers || return 1; fi; fi
		return 0
	fi
	u=$(cat "$SYSD/$UNIT" 2>/dev/null || true) e=$(cat "$STATE/env")
	write_units || true
	env_text | same_or_put "$STATE/env" 600 || true
	[[ "$u" == "$(cat "$SYSD/$UNIT")" && "$e" == "$(cat "$STATE/env")" ]] || new=1
	! stopped || return 0
	# (one that doesn't run: maybe with these, once)
	if ! running; then [[ $new -eq 0 ]] || restart || true; return 0; fi
	[[ $new -eq 1 || "$(loaded)" != "$(cat "$STATE/loaded" 2>/dev/null)" ]] || return 0
	if restart && answers; then rm -f "$STATE/refused"; return 0; fi
	settings_back "$u" "$e"
	# (it runs with those: so it was the new ones)
	if restart && answers; then ( umask 077; echo "$want" > "$STATE/refused" ); fi
	fail "it didn't start with its new settings; it has the ones from before"; return 1
}

# ---- what a restore or an update leaves when it is cut off (killed, or the power goes)
# Both keep the data from before, and $UNTRIED says that Pocket ID hasn't been up yet with what took its place: its unit
# takes that away as soon as it is (started). While it's there, nothing was written that isn't in the old data too: back to
# that. Once it's gone, the old data is only old, and goes, also when the new version stops working later: what people did
# since is only in the new. In $UNTRIED: 1, or 0 when Pocket ID was stopped before; and "stopping" while a tool is about to
# stop it. Every step here can be done again, and one that fails ends it, before anything is removed (by || return, as
# set -e is off in a function whose failure is looked at)
leftovers() { [[ -d "$UNDO" || -d "$VAR/data.old" || -d "$VAR/data.before" || -e "$BIN.vpnsync-old" ]]; }
on_disk() { sync -f "$VAR" "$STATE" 2>/dev/null || sync; }          # (before a step that counts on what was written)
# hold 1|0: Pocket ID is stopped for a change. Whether it ran is noted first, so that it's started again (settle) also when
# this is cut off as soon as it's stopped
hold() { echo "$1 stopping" > "$UNTRIED" && on_disk && touch "$UNTRIED" && systemctl stop "$UNIT" && echo "$1" > "$UNTRIED" && on_disk; }
# ran: it has to run again after what $UNTRIED is about: it ran before, and nobody stopped it since. (An empty one: the disk
# was full)
ran() {
	local mark since when=InactiveEnterTimestamp more=0
	stopped || return 0
	[[ -e "$UNTRIED" ]] || return 1
	mark=$(cat "$UNTRIED"); [[ "$mark" != 0* ]] || return 1
	# (a stop that began right then was the tool's own)
	[[ "$mark" != *stopping ]] || { when=ActiveExitTimestamp; more=2; }
	since=$(systemctl show -p $when --value "$UNIT" 2>/dev/null || true)
	[[ -z "$since" ]] || (( $(date -d "$since" +%s) <= $(stat -c %Y "$UNTRIED") + more ))
}
forget_undo() {
	local k
	if [[ -d "$UNDO" ]]; then rm -rf /etc/vpn-sync/addons/pocketid/restored; mv "$UNDO" "$STATE/restored" || return 1; fi
	# (there's no copy of that data: it's kept, with its key. Not when it went back)
	k=$(cat "$STATE/restored/keep" 2>/dev/null || true)
	if [[ -n "$k" && -d "$VAR/data.old" ]]; then
		install -d -m 700 "$k" && cp -p "$STATE/restored/key" "$STATE/restored/conf" "$k/" && mv "$VAR/data.old" "$k/data" || return 1
	fi
	rm -rf /etc/vpn-sync/addons/pocketid/restored /var/lib/vpnsync-pocketid/data.old
}
# old_data data.old|data.before: Pocket ID is stopped, and has that data again. It may have been up with the new (and not have
# answered): from here on it's on its way back all the same, also when this is cut off. The new data goes in one step, so
# that Pocket ID never starts with half of it
old_data() {
	local was
	was=$(cut -c1 "$UNTRIED" 2>/dev/null || true)
	if [[ -z "$was" ]]; then was=1; [[ -e "$UNTRIED" || -d "$VAR/$1" ]] || ! stopped || was=0; fi
	hold "$was" || systemctl stop "$UNIT" 2>/dev/null || true          # (a full disk can't keep it from going back)
	[[ -d "$VAR/$1" ]] || return 0
	if [[ -d "$VAR/data" ]]; then rm -rf /var/lib/vpnsync-pocketid/data.import.undone; mv "$VAR/data" "$VAR/data.import.undone" || return 1; fi
	mv "$VAR/$1" "$VAR/data" || return 1
	on_disk; rm -rf /var/lib/vpnsync-pocketid/data.import.undone
}
undo_restore() { # (links to the old files, not copies: a full disk can't stop it)
	local f
	old_data data.old || return 1
	for f in key conf env; do
		[[ "$UNDO/$f" -ef "$STATE/$f" ]] || { ln -f "$UNDO/$f" "$STATE/$f.new" && mv -f "$STATE/$f.new" "$STATE/$f"; } || return 1
	done
	forget_undo
}
thaw() { old_data data.before; }
settle() { # settle [gently]: gently leaves one alone that is starting right now
	settled "$@" || { fail "what was cut off isn't settled yet: a step of that failed. Nothing was removed ($VAR), and it's tried again"; return 1; }
}
settled() {
	local again=0 d
	# never without data: first what there is of it goes back, before anything is removed (cut off between two names)
	if [[ ! -d "$VAR/data" ]]; then
		for d in data.old data.before data.import.undone; do
			[[ -d "$VAR/$d" ]] || continue
			mv "$VAR/$d" "$VAR/data" || return 1
			on_disk; break
		done
	fi
	[[ ! -d "$VAR/data" ]] || rm -rf /var/lib/vpnsync-pocketid/data.new /var/lib/vpnsync-pocketid/data.import.*
	rm -rf /etc/vpn-sync/addons/pocketid/restoring.new
	rm -f "$STATE/key.new" "$STATE/conf.new" "$STATE/env.new"
	if ! leftovers; then
		# (cut off as soon as it was stopped)
		if stopped && ran; then again=1; fi
		rm -f "$UNTRIED"; [[ $again -eq 0 ]] || restart || true
		return 0
	fi
	if [[ "${1:-}" == gently && -e "$UNTRIED" ]] && starting; then return 0; fi
	! running || rm -f "$UNTRIED"
	# (stopped by someone since then, or before: it isn't started again, also when this is cut off too)
	if ran; then again=1; elif [[ -e "$UNTRIED" ]]; then echo 0 > "$UNTRIED" || true; fi
	if [[ -d "$UNDO" ]] && [[ -e "$UNTRIED" || ! -d "$VAR/data.old" || ! -d "$VAR/data" ]]; then
		undo_restore || return 1
		logger -t vpn-sync "Pocket ID: a restore was cut off; it has the data from before again" 2>/dev/null || true
	elif [[ -e "$BIN.vpnsync-old" && -e "$UNTRIED" && ! "$BIN" -ef "$BIN.vpnsync-old" ]]; then
		thaw && mv -f "$BIN.vpnsync-old" "$BIN" || return 1
		logger -t vpn-sync "Pocket ID: an update was cut off; it has the version and data from before again" 2>/dev/null || true
	elif running; then again=0; fi
	forget_undo || return 1
	rm -f /opt/pocket-id/pocket-id.vpnsync-old; rm -rf /var/lib/vpnsync-pocketid/data.before
	rm -f "$UNTRIED"
	[[ $again -eq 0 ]] || restart || true
}

# ---- its admin
# admin_is: the admin's user name <TAB> how many passkeys they have for this name (one made for a name it had before
# doesn't work any more). Nothing when the owner has deleted that user, or made it an ordinary one
admin_is() {
	( cd /; runuser -u "$U" -- python3 -I -c 'import sqlite3, sys
c = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True, timeout=10)
r = c.execute("SELECT username, (SELECT count(*) FROM webauthn_credentials w WHERE w.user_id = u.id AND w.created_at >= ?) FROM users u WHERE id = ? AND is_admin AND NOT disabled", (int(sys.argv[3] or 0), sys.argv[2])).fetchone()
if r: print("%s\t%d" % r)' "$VAR/data/pocket-id.db" "$(get admin)" "$(get renamed)" ) 2>/dev/null || true
}
# end_links: the sign-in links it gave (their hashes are in $STATE/links, with when each was made) stop working, used or not.
# Pocket ID keeps each as a row by its hash, which it looks up when one is opened and deletes when its hour is over; its own
# command writes them there too while it runs. (Nobody else's: the admin can make links on Pocket ID's pages)
end_links() {
	local h; h=$(awk -v t="$(( $(date +%s) - 3660 ))" '$1 > t && length($2) == 64 { print $2 }' "$STATE/links" 2>/dev/null || true)
	# shellcheck disable=SC2086
	[[ -z "$h" ]] || ( cd /; runuser -u "$U" -- python3 -I -c 'import sqlite3, sys
c = sqlite3.connect("file:%s?mode=rw" % sys.argv[1], uri=True, timeout=10)
with c: c.executemany("DELETE FROM francis_actor_state WHERE actor_type = ? AND actor_id = ?", [("OneTimeAccessToken", h) for h in sys.argv[2:]])' "$VAR/data/francis.db" $h ) 2>/dev/null || return 0
	rm -f "$STATE/links"
}
new_link() { # new_link ADMIN: a one-time sign-in link; the ones before it end
	local l
	exec 5>> "$STATE/.links.lock"; flock -w 20 5 || true
	l=$(as_it one-time-access-token "$1" 2>/dev/null 5>&- | grep -oE 'https://[^ ]+/lc/[A-Za-z0-9]+' | tail -n 1) && [[ -n "$l" ]] || { exec 5>&-; return 1; }
	end_links
	( umask 077; echo "$(date +%s) $(printf %s "${l##*/}" | sha256sum | cut -d' ' -f1)" >> "$STATE/links" )
	exec 5>&-; echo "$l"
}
api() { # api METHOD PATH [JSON]: asked of the one that's being set up; prints the answer, then its code. AS_ADMIN=1: with the key
	printf '%s' "${AS_ADMIN:+header = \"X-API-Key: $SETUP_KEY\"}" | curl -sS -m 30 -K - --unix-socket "$SOCK" -X "$1" \
		-H 'Content-Type: application/json' ${3:+--data-raw "$3"} -w '\n%{http_code}\n' "http://localhost$2"
}
# The first person to open a new Pocket ID's address becomes its admin. So it starts without an address: on a socket that
# only root and its own user reach, with a key for its admin API. The admin is made there, and only when a stranger is
# refused what they would need does it get its port, without that key.
set_up() {
	local out
	SETUP_KEY=$(openssl rand -hex 32)
	write_env setup; write_units || true
	restart || { journalctl -u "$UNIT" -n 5 --no-pager >&2 || true; echo "Pocket ID didn't start" >&2; return 1; }
	out=$(AS_ADMIN=1 api POST /api/admin/users '{"username":"admin","firstName":"Admin","displayName":"Admin","isAdmin":true}') || return 1
	[[ "${out##*$'\n'}" == 201 ]] || { echo "Pocket ID didn't make its admin: $out" >&2; return 1; }
	put admin "$(python3 -I -c 'import json, sys, uuid; print(uuid.UUID(json.loads(sys.stdin.readline())["id"]))' <<< "$out")"
	out="$(api GET /api/signup/setup)"$'\n'"$(api POST /api/signup/setup '{"username":"stranger","firstName":"Stranger"}')" || return 1
	[[ "$(grep -cE '^4[0-9]{2}$' <<< "$out")" == 2 ]] || { echo "Pocket ID still lets anyone become its admin; it isn't opened" >&2; return 1; }
	systemctl stop "$UNIT"; rm -f /var/lib/vpnsync-pocketid/data/setup.sock; unset SETUP_KEY
	write_env
}

may() { # may PORT: it can be installed here; else why not
	[[ -n "$(ddns_name)" ]] || { echo "Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one" >&2; return 1; }
	[[ "$1" != 80 ]] || { echo "TCP 80 is for the certificate's checks; choose another port for Pocket ID" >&2; return 1; }
	# (with the subscriptions on they have been accepted)
	sub_on || [[ "${VPNSYNC_ACCEPT_TOS:-}" == 1 ]] || { echo "$LEGO_TERMS" >&2; return 1; }
	if ! sub_on && addon_on adguard && [[ "$(cat "$ADDON_DIR/adguard/web-port" 2>/dev/null)" == 80 ]]; then
		echo "AdGuard Home's panel has TCP 80, which the certificate checks need: remove AdGuard Home and install it again after this (its panel then uses 3001)" >&2; return 1
	fi
}

take_out() {
	systemctl disable --now "$RENEW.timer" "$UNIT" >/dev/null 2>&1 || true
	systemctl stop "$RENEW.service" "$FAILED" >/dev/null 2>&1 || true
	rm -f /etc/systemd/system/vpnsync-pocketid.service /etc/systemd/system/vpnsync-pocketid-failed.service /etc/systemd/system/vpnsync-pocketid-renew.service /etc/systemd/system/vpnsync-pocketid-renew.timer /var/lib/systemd/timers/stamp-vpnsync-pocketid-renew.timer
	systemctl daemon-reload
	systemctl reset-failed "$UNIT" "$RENEW.service" "$FAILED" >/dev/null 2>&1 || true
	fw_close "$ID"
	# (lego goes with the last one that needs it, when it was put here for one of them)
	if [[ -f "$STATE/lego-ours" ]]; then if sub_on; then touch "$SUB_DIR/lego-ours"; else rm -f /usr/local/bin/lego; fi; fi
	rm -rf /opt/pocket-id /var/lib/vpnsync-pocketid /etc/vpn-sync/addons/pocketid
	userdel "$U" >/dev/null 2>&1 || true
}

case "${1:-}" in
meta) # (with the subscriptions on, TCP 80 is theirs already)
	printf 'NAME=Pocket ID\nKIND=service\nPORTS=tcp %s%s\nUNITS=%s\nLINKS=0\nDESC=%s\n' "$PORT" "$(sub_on || echo " tcp 80")" "$UNIT" \
		"Sign in to your own apps with a passkey instead of a password (OpenID Connect). Needs dynamic DNS, and TCP 80 for its certificate. Uses about 70 MB of memory." ;;
may) # (the ports as vpn-addon has them: tcp 8449 tcp 80)
	require_root
	# shellcheck disable=SC2086
	set -- $2; may "${2:-$PORT}" ;;
started) # (as root, each time it's up)
	loaded > "$STATE/loaded" || true
	rm -f "$UNTRIED"; on_disk ;;
ended) # (as root, each time it ends, also as it was starting: with an older systemd, OnFailure doesn't come while it's tried again)
	[[ "${SERVICE_RESULT:-success}" == success ]] || ! leftovers || systemctl start --no-block "$FAILED" 2>/dev/null || true ;;
install)
	require_root
	port="${3:-$PORT}"; name=$(ddns_name)
	may "$port" || exit 1
	case "$(uname -m)" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) echo "unsupported CPU" >&2; exit 1 ;; esac
	[[ ! -d "$STATE" ]] || take_out          # (what an install that was cut off left)
	[[ ! -e "$D" ]] || { echo "there's a Pocket ID in $D already; leaving it alone" >&2; exit 1; }
	# from here on, a failure is undone by uninstall (vpn-addon runs it)
	mkdir -p "$STATE"; chmod 700 "$STATE"
	put name "$name"; put port "$port"; put made "$(date +%s)"
	install -d -m 755 "$D"
	tag=$(gh_download pocket-id/pocket-id "pocket-id_linux_$arch" "$BIN"); chmod 755 "$BIN"
	! command -v restorecon >/dev/null || restorecon -R "$D" 2>/dev/null || true
	echo "installed Pocket ID $tag"
	id "$U" >/dev/null 2>&1 || useradd --system --no-create-home --home-dir / --shell /usr/sbin/nologin "$U"
	install -d -m 750 -g "$U" "$VAR"; data_dir
	# (its own port stays closed until it has its admin)
	sub_on || fw_open "$ID" "tcp 80" || echo "! couldn't open TCP 80 in this server's firewall" >&2
	rc=0; get_cert "$name" || rc=$?
	[[ $rc -ne 75 ]] || exit 1          # (the reason is said: another renewal)
	[[ $rc -eq 0 ]] && put_cert "$name" || { echo "Let's Encrypt didn't give a certificate for $name (is TCP 80 open?)" >&2; exit 1; }
	( umask 077; openssl rand -base64 32 > "$STATE/key" )
	set_up
	restart && answers || { journalctl -u "$UNIT" -n 5 --no-pager >&2 || true; echo "Pocket ID didn't start" >&2; exit 1; }
	systemctl enable "$UNIT" >/dev/null 2>&1; systemctl enable --now "$RENEW.timer" >/dev/null 2>&1
	listed "$(ports)"
	echo "Pocket ID is on $(url). Its admin has no passkey yet: open the one-time sign-in link it gives (vpn-addon info $ID) and add one"
	echo "PORTS=$(ports)" ;;
uninstall)
	require_root
	take_out
	echo "Pocket ID removed, with its users and the apps they signed in to" ;;
info)
	require_root
	echo "PANEL=$(url)"
	now=$(ddns_name) name=$(get name)
	if ! running; then echo "NOTE=Pocket ID isn't running."; exit 0; fi
	IFS=$'\t' read -r admin keys < <(admin_is) || true
	[[ "${keys:-0}" == 0 ]] || end_links
	if [[ -n "${admin:-}" && "$keys" == 0 ]] && link=$(new_link "$admin"); then
		echo "SIGNIN=$link"
		echo "NOTE=Open the sign-in link and add a passkey within 10 minutes. It signs you in as $admin, works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown."
	elif [[ -z "$now" ]]; then echo "NOTE=Dynamic DNS is off. Pocket ID and its passkeys work only while $name still leads to this server: turn dynamic DNS on again with that name."
	elif [[ "$now" != "$name" ]]; then echo "NOTE=Pocket ID moves to $now once there is a certificate for it. The passkeys made for $name stop working then."
	fi ;;
renew)
	require_root
	addon_on "$ID" || exit 0
	# (when that fails, its certificate is still renewed; nothing else is changed, or started, on what isn't settled)
	unsettled=0; if leftovers || [[ -e "$UNTRIED" ]]; then take_lock 600; settle gently || unsettled=1; drop_lock; fi
	# the certificate first, outside the tools' lock, as vpn-sub does: Let's Encrypt can take minutes
	exec 8>> "$STATE/.renew.lock"; flock -w 600 8 || { echo "another renewal is under way" >&2; exit 75; }
	rc=0 old=$(get name) name=$(ddns_name)
	# (dynamic DNS off: it keeps the name it has, which its passkeys belong to, for as long as that leads here)
	[[ -n "$name" ]] || name=$old
	get_cert "$name" 8>&- || rc=$?
	if [[ $rc -ne 0 ]]; then
		why=""; [[ $rc -ne 75 ]] || why="another renewal is under way"
		if [[ "$name" == "$old" ]]; then fail "the certificate wasn't renewed${why:+ ($why)}; it ends $(date -d "@$(cert_ends "$VAR/tls/cert.pem")" '+%F %H:%M')"
		else fail "no certificate for its new name $name yet (${why:-is TCP 80 open?})"; fi
		rc=1
	fi
	exec 8>&-
	take_lock 600
	addon_on "$ID" || { rm -rf /etc/vpn-sync/addons/pocketid; exit 0; }          # (removed meanwhile: what lego wrote since goes too)
	rm -rf /var/lib/vpnsync-pocketid/tls.old /etc/vpn-sync/addons/pocketid/conf.old          # (of a change of name that was cut off)
	if [[ "$name" == "$old" ]]; then put_cert "$name" || rc=1; fi
	[[ $unsettled -eq 0 ]] || exit 1
	# (one that's starting may be changing its database: not in the middle of that)
	! starting || exit $rc
	if [[ "$name" == "$old" ]]; then settings_again || rc=1; exit $rc; fi
	# the old name stays until there's a certificate for the new one, so this is tried again (every 15 minutes, by vpn-endpoint-sync)
	if [[ $rc -ne 0 || "$(ddns_name)" != "$name" ]]; then settings_again || true; exit 1; fi
	# (new settings first, by themselves: when it doesn't start with those, that is no reason to stay on the old name. Then
	# only the name is changed)
	settings_again || true
	cp -a "$VAR/tls" "$VAR/tls.old"; cp -p "$STATE/conf" "$STATE/conf.old"
	was=1; running || was=0
	if put_cert "$name" && put name "$name" renamed "$(date +%s)" && named_env && { [[ $was -eq 0 ]] || { restart && answers; }; }; then
		logger -t vpn-sync "Pocket ID is on $(url) now; the passkeys made for $old don't work there" 2>/dev/null || true
		echo "Pocket ID is on $(url) now; the passkeys made for $old don't work there"
	else
		rm -rf /var/lib/vpnsync-pocketid/tls; mv "$VAR/tls.old" "$VAR/tls"; mv "$STATE/conf.old" "$STATE/conf"; named_env
		[[ $was -eq 0 ]] || restart || true
		fail "it didn't start on its new name $name; it's on $old as before"; rc=1
	fi
	rm -rf /var/lib/vpnsync-pocketid/tls.old /etc/vpn-sync/addons/pocketid/conf.old
	exit $rc ;;
sub-on)
	require_root
	# the certificate there is goes along, so that Let's Encrypt isn't asked for another
	if [[ ! -d "$SUB_DIR/lego" && -s "$(cert_of "$STATE" "$(sub_get ip)")" ]]; then cp -a "$STATE/lego" "$SUB_DIR/"; fi
	listed "$(ports)" ;;
sub-off)
	require_root
	name=$(get name)
	if [[ -s "$(cert_of "$SUB_DIR" "$name")" ]]; then rm -rf /etc/vpn-sync/addons/pocketid/lego; cp -a "$SUB_DIR/lego" "$STATE/"; fi
	[[ ! -f "$SUB_DIR/lego-ours" ]] || mv "$SUB_DIR/lego-ours" "$STATE/"
	listed "$(ports alone)" ;;
save) # its own export (it can be made while it runs), and what that is encrypted with. When it can't make one and doesn't run
	# either: its files, as nothing writes to them then
	require_root
	settle gently || true
	d="$2/addons/$ID"; mkdir -p "$d"; log=$(mktemp); again=0
	# (one that's held while its files are copied runs again, also when this is stopped; and if it's killed, from settle)
	saved() { rm -f "${log:?}"; [[ $again -eq 0 ]] || { systemctl reset-failed "$UNIT" 2>/dev/null || true; systemctl start --no-block "$UNIT" || true; rm -f "$UNTRIED"; }; }
	trap saved EXIT; trap 'exit 130' INT TERM HUP PIPE
	# sound users|whole: what is here is fine by that; else it says why, and this ends
	sound() { local rc=0 why; why=$(has "$VAR/data" "$1") || rc=$?; [[ $rc -eq 0 ]] || { echo "${why:-the database could not be read}" >&2; [[ $rc -eq 78 ]] || rc=1; exit $rc; }; }
	# (first of all, there's someone in it: an export makes a new, empty database where there is none)
	sound users
	if ! ( umask 077; as_it export -p - > "$d/export.zip" 2> "$log" ) || [[ ! -s "$d/export.zip" ]]; then
		tail -n 2 "$log" >&2; rm -f "${d:?}/export.zip"
		# (a first start may be changing its database. One that failed before is held, however long each try takes: when it's
		# a good one after all, this only makes it start once more)
		! running && ! leftovers && { ! starting || retried; } || exit 1
		if ! stopped; then again=1; hold 1; fi
		# (damage may be why it can't. These are the very files that are copied: nothing writes to them now)
		sound whole
		( umask 077; cd /; runuser -u "$U" -- tar -C "$VAR/data" --exclude=./cache --exclude='*.sock' -czf - . > "$d/files.tar.gz" ) || exit 1
	fi
	install -m 600 "$STATE/key" "$STATE/conf" "$d/" ;;
restore) # over the one that's here, which comes back when it doesn't answer with that
	require_root
	src="$2"; [[ ( -s "$src/export.zip" || -s "$src/files.tar.gz" ) && -s "$src/key" && -s "$src/conf" ]] || { echo "the backup lacks part of it" >&2; exit 1; }
	val() { sed -n "s/^$1=//p" "$src/conf"; }
	[[ "$(cat "$src/key")" =~ ^[A-Za-z0-9+/=]{16,100}$ && "$(val admin)" =~ ^[0-9a-f-]{36}$ && "$(val name)" =~ $HOST_RE ]] || { echo "the backup's settings for it can't be read" >&2; exit 1; }
	settle
	[[ -d "$VAR/data" ]] || data_dir          # (its data was lost: that's what this is for)
	# into a folder of its own, while the one that's here runs on: it takes that one's place when there's an admin in it
	new=$(mktemp -d "$VAR/data.import.XXXXXX"); chown "$U:$U" "$new"
	trap 'rm -rf /var/lib/vpnsync-pocketid/data.import.*' EXIT; trap 'exit 130' INT TERM HUP PIPE
	if [[ -s "$src/export.zip" ]]; then out=$(IN="$new" IN_KEY="$src/key" as_it import -y -p - < "$src/export.zip" 2>&1) || { tail -n 2 <<< "$out" >&2; exit 1; }
	else
		# (plain files only, each in that folder)
		out=$(cd /; umask 077; runuser -u "$U" -- python3 -I -c 'import os, sys, tarfile
with tarfile.open(fileobj=sys.stdin.buffer, mode="r|gz") as t:
    for m in t:
        p = os.path.normpath(m.name)
        if p == "." or p.startswith(("/", "..")) or not (m.isfile() or m.isdir()): continue
        q = os.path.join(sys.argv[1], p)
        if m.isdir(): os.makedirs(q, exist_ok=True); continue
        os.makedirs(os.path.dirname(q), exist_ok=True)
        with open(q, "wb") as f, t.extractfile(m) as r:
            while True:
                b = r.read(1 << 20)
                if not b: break
                f.write(b)' "$new" < "$src/files.tar.gz" 2>&1) || { tail -n 1 <<< "$out" >&2; exit 1; }
	fi
	out=$(has "$new" admins) || { echo "$out" | sed "s/^the database/the backup's database/" >&2; exit 1; }
	was=1; ! stopped || was=0
	# the way back first (see settle): from here on it's there at every moment
	install -d -m 700 "$UNDO.new"; for f in key conf env; do ln "$STATE/$f" "$UNDO.new/"; done
	keep=""; [[ "${3:-}" != keep || ! -s "$VAR/data/pocket-id.db" ]] || keep=$VAR/damaged-$(date +%Y%m%d-%H%M%S)
	[[ -z "$keep" ]] || echo "$keep" > "$UNDO.new/keep"
	on_disk; mv "$UNDO.new" "$UNDO"
	back() {
		local rc=1; trap '' INT TERM HUP PIPE; trap - EXIT; set +e
		if undo_restore; then
			rm -f "$UNTRIED"; rm -rf /var/lib/vpnsync-pocketid/data.import.*
			[[ $was -eq 0 ]] || restart || echo "! Pocket ID doesn't run as it was either: journalctl -u $UNIT" >&2
		else
			# (not started with what is there now: it would pass for the one to keep)
			rc=70; echo "what was here isn't back yet either, as a step of that failed. Its data is in $VAR, and that is tried again" >&2
			systemctl start --no-block "$FAILED" 2>/dev/null
		fi
		exit $rc
	}
	trap back EXIT
	hold $was
	mv "$VAR/data" "$VAR/data.old"; mv "$new" "$VAR/data"
	install -m 600 "$src/key" "$STATE/key.new"; mv "$STATE/key.new" "$STATE/key"
	# (since when it has its name: as the backup says, or it never had another)
	n=$(val made); [[ "$n" =~ ^[0-9]+$ ]] || n=$(get made)
	since=$(val renamed); [[ "$since" =~ ^[0-9]+$ ]] || since=""
	[[ "$(val name)" == "$(get name)" ]] || since=$(date +%s)
	put admin "$(val admin)" made "$n" renamed "$since"
	write_env; on_disk
	restart && answers || { journalctl -u "$UNIT" -n 5 --no-pager >&2 || true; exit 1; }
	trap - EXIT; trap '' INT TERM HUP PIPE
	forget_undo || true; rm -f "$UNTRIED" "$STATE/links"
	[[ -z "$keep" ]] || echo "the one that was here couldn't be copied, as its database is damaged or has no users. It's kept in $keep, with its key, until you delete that or remove Pocket ID"
	[[ "$(val name)" == "$(get name)" ]] || echo "its passkeys were made for $(val name) and don't work on $(get name): everyone needs a new one" ;;
settle)
	require_root
	settle "${2:-}" ;;
failed)
	require_root
	addon_on "$ID" && leftovers || exit 0
	take_lock 600; settle gently ;;
freeze) # (a newer version changes the database as it starts, and there's no way back but the copy. Stopped, so that it's whole)
	require_root
	[[ -d "$VAR/data" ]] || { echo "Pocket ID's data isn't there" >&2; exit 1; }
	rm -rf /var/lib/vpnsync-pocketid/data.before /var/lib/vpnsync-pocketid/data.new
	need=$(du -sk "$VAR/data" | cut -f1) have=$(df -Pk "$VAR" | awk 'NR==2 { print $4 }')
	(( have > need * 2 + 20480 )) || { echo "there's too little free disk for a copy of Pocket ID's data" >&2; exit 1; }
	was=0; ! running || was=1
	tried=1; ! stopped || tried=0
	if ! hold $tried || ! cp -a "$VAR/data" "$VAR/data.new" || ! on_disk || ! mv "$VAR/data.new" "$VAR/data.before" || ! on_disk; then
		rm -rf /var/lib/vpnsync-pocketid/data.new; [[ $was -eq 0 ]] || restart || true; exit 1
	fi ;;
thaw)
	require_root
	thaw ;;
drop) rm -rf /var/lib/vpnsync-pocketid/data.before; rm -f "$UNTRIED" ;;
answers) # (one that couldn't start again, as its database has another form now, isn't one to keep)
	answers && has "$VAR/data" users >/dev/null ;;
waiting)
	IFS=$'\t' read -r admin keys < <(admin_is) || true
	[[ "${keys:-0}" == 0 ]] || end_links
	if [[ -n "${admin:-}" && "$keys" == 0 ]]; then r=$(get renamed) m=$(get made); echo "$(( ${r:-0} > ${m:-0} ? ${r:-0} : ${m:-0} ))"; fi ;;
users|profiles) ;;
esac
