#!/usr/bin/env bash
# Pocket ID: people sign in to the owner's own apps with a passkey (it's an OpenID Connect provider). A passkey belongs
# to a domain name, so this needs dynamic DNS; and a browser wants a certificate it trusts, which is the subscriptions'
# when they are on for the same name, else one of its own, got the same way (common.sh, vpn-sub).
# In $STATE (root's only): conf (name, port, the admin's id, since when it's there and under this name), key (what its
# database is encrypted with), env (its settings, made from those), lego/ (its own certificate, while it needs one).
# In $VAR: data/ (only Pocket ID's user reads it), tls/ (a copy of the certificate and key, for that user).
# Besides what every add-on has:
#   renew                (vpnsync-pocketid-renew.timer, vpn-sub, vpn-endpoint-sync) the certificate when it's due, and the name
#   sub-on | sub-off     (vpn-sub) the subscriptions take over the certificate and TCP 80, or leave them
#   save DIR | restore DIR   (vpn-backup) what a backup has of it
#   freeze | thaw | drop     (vpn-update) a copy of its data from before an update; back to that; not needed any more
#   answers              0 when it answers over HTTPS
#   waiting              since when its admin has had no passkey (epoch); nothing when there is one
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
# (what is removed below is written out in full: never a path with something missing in it)
ID=pocketid PORT=8449
D=/opt/pocket-id BIN=/opt/pocket-id/pocket-id
STATE=/etc/vpn-sync/addons/pocketid
VAR=/var/lib/vpnsync-pocketid
U=vpnsync-pocketid
SYSD=/etc/systemd/system UNIT=vpnsync-pocketid.service RENEW=vpnsync-pocketid-renew
SOCK=$VAR/data/setup.sock

get() { sed -n "s/^$1=//p" "$STATE/conf" 2>/dev/null || true; }
put() { # put KEY VALUE
	( umask 077; { grep -v "^$1=" "$STATE/conf" 2>/dev/null || true; echo "$1=$2"; } > "$STATE/conf.new" ); mv "$STATE/conf.new" "$STATE/conf"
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
write_env() { # write_env [setup]: setup is without a port, on a socket in its own folder, which only root and it can reach
	(
		umask 077
		{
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
		} > "$STATE/env.new"
	)
	mv "$STATE/env.new" "$STATE/env"
}
write_units() {
	local cap=""; (( $(get port) >= 1024 )) || cap=CAP_NET_BIND_SERVICE
	# (each of these is known to systemd 249 and 252; one that isn't, on an older system, is passed over)
	cat > "$SYSD/$UNIT" <<EOF
[Unit]
Description=Pocket ID, sign-in with passkeys (set up by vpn-sync)
After=network-online.target
Wants=network-online.target
[Service]
# (it says when it's ready: after a crash it waits 90 seconds first, to be sure that it's the only one)
Type=notify
User=$U
EnvironmentFile=$STATE/env
WorkingDirectory=$VAR/data
ExecStart=$BIN
Restart=on-failure
RestartSec=5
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
	printf '[Unit]\nDescription=The certificate and name of Pocket ID (vpn-sync)\nWants=network-online.target\nAfter=network-online.target\n[Service]\nType=oneshot\nTimeoutStartSec=1800\nExecStart=/bin/bash %s/addons/pocketid.sh renew\n' "$LIB_DIR" > "$SYSD/$RENEW.service"
	printf '[Unit]\nDescription=The certificate and name of Pocket ID (vpn-sync)\n[Timer]\nOnCalendar=*-*-* 03/6:00:00\nRandomizedDelaySec=45m\nPersistent=true\n[Install]\nWantedBy=timers.target\n' > "$SYSD/$RENEW.timer"
	systemctl daemon-reload
}
running() { systemctl is-active --quiet "$UNIT"; }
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
# go through the environment, not on the command line, where everyone on the server could read them
as_it() ( umask 077; set -a; . "$STATE/env"; set +a; cd "$VAR/data"; exec runuser -u "$U" -- "$BIN" "$@" 7>&- 8>&- 9>&- )
data_dir() { install -d -m 700 -o "$U" -g "$U" "$VAR/data"; }

# ---- the certificate
subs_have() { sub_on && [[ "$(sub_get ip)" == "$1" && -s "$(cert_of "$SUB_DIR" "$1")" ]]; }      # the subscriptions have one for that name
get_cert() { # get_cert NAME: there is one for it, and not about to end (the subscriptions renew theirs themselves)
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

# ---- its admin
# admin_is: the admin's user name <TAB> how many passkeys they have for this name (one made for a name it had before
# doesn't work any more). Nothing when the owner has deleted that user, or made it an ordinary one
admin_is() {
	( cd /; runuser -u "$U" -- python3 -I -c 'import sqlite3, sys
c = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True, timeout=10)
r = c.execute("SELECT username, (SELECT count(*) FROM webauthn_credentials w WHERE w.user_id = u.id AND w.created_at >= ?) FROM users u WHERE id = ? AND is_admin AND NOT disabled", (int(sys.argv[3] or 0), sys.argv[2])).fetchone()
if r: print("%s\t%d" % r)' "$VAR/data/pocket-id.db" "$(get admin)" "$(get renamed)" ) 2>/dev/null || true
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
	write_env setup; write_units
	restart || { journalctl -u "$UNIT" -n 5 --no-pager >&2 || true; echo "Pocket ID didn't start" >&2; return 1; }
	out=$(AS_ADMIN=1 api POST /api/admin/users '{"username":"admin","firstName":"Admin","displayName":"Admin","isAdmin":true}') || return 1
	[[ "${out##*$'\n'}" == 201 ]] || { echo "Pocket ID didn't make its admin: $out" >&2; return 1; }
	put admin "$(python3 -I -c 'import json, sys, uuid; print(uuid.UUID(json.loads(sys.stdin.readline())["id"]))' <<< "$out")"
	out="$(api GET /api/signup/setup)"$'\n'"$(api POST /api/signup/setup '{"username":"stranger","firstName":"Stranger"}')" || return 1
	[[ "$(grep -cE '^4[0-9]{2}$' <<< "$out")" == 2 ]] || { echo "Pocket ID still lets anyone become its admin; it isn't opened" >&2; return 1; }
	systemctl stop "$UNIT"; rm -f /var/lib/vpnsync-pocketid/data/setup.sock; unset SETUP_KEY
	write_env
}

take_out() {
	systemctl disable --now "$RENEW.timer" "$UNIT" >/dev/null 2>&1 || true
	systemctl stop "$RENEW.service" >/dev/null 2>&1 || true
	rm -f /etc/systemd/system/vpnsync-pocketid.service /etc/systemd/system/vpnsync-pocketid-renew.service /etc/systemd/system/vpnsync-pocketid-renew.timer /var/lib/systemd/timers/stamp-vpnsync-pocketid-renew.timer
	systemctl daemon-reload
	systemctl reset-failed "$UNIT" "$RENEW.service" >/dev/null 2>&1 || true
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
install)
	require_root
	port="${3:-$PORT}"; name=$(ddns_name)
	[[ -n "$name" ]] || { echo "Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one" >&2; exit 1; }
	[[ "$port" != 80 ]] || { echo "TCP 80 is for the certificate's checks; choose another port for Pocket ID" >&2; exit 1; }
	# (with the subscriptions on they have been accepted)
	sub_on || [[ "${VPNSYNC_ACCEPT_TOS:-}" == 1 ]] || { echo "$LEGO_TERMS" >&2; exit 1; }
	if ! sub_on && addon_on adguard && [[ "$(cat "$ADDON_DIR/adguard/web-port" 2>/dev/null)" == 80 ]]; then
		echo "AdGuard Home's panel has TCP 80, which the certificate checks need: remove AdGuard Home and install it again after this (its panel then uses 3001)" >&2; exit 1
	fi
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
	get_cert "$name" && put_cert "$name" || { echo "Let's Encrypt didn't give a certificate for $name (is TCP 80 open?)" >&2; exit 1; }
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
	if [[ -n "${admin:-}" && "$keys" == 0 ]] && link=$(as_it one-time-access-token "$admin" 2>/dev/null | grep -oE 'https://[^ ]+/lc/[A-Za-z0-9]+' | tail -n 1) && [[ -n "$link" ]]; then
		echo "SIGNIN=$link"
		echo "NOTE=Open the sign-in link and add a passkey within 10 minutes. It signs you in as $admin, works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown."
	elif [[ -z "$now" ]]; then echo "NOTE=Dynamic DNS is off. Pocket ID and its passkeys work only while $name still leads to this server: turn dynamic DNS on again with that name."
	elif [[ "$now" != "$name" ]]; then echo "NOTE=Pocket ID moves to $now once there is a certificate for it. The passkeys made for $name stop working then."
	fi ;;
renew)
	require_root
	addon_on "$ID" || exit 0
	# the certificate first, outside the tools' lock, as vpn-sub does: Let's Encrypt can take minutes
	exec 8>> "$STATE/.renew.lock"; flock -w 600 8 || { echo "another renewal is under way" >&2; exit 75; }
	rc=0 old=$(get name) name=$(ddns_name)
	# (dynamic DNS off: it keeps the name it has, which its passkeys belong to, for as long as that leads here)
	[[ -n "$name" ]] || name=$old
	if ! get_cert "$name" 8>&-; then
		if [[ "$name" == "$old" ]]; then fail "the certificate wasn't renewed; it ends $(date -d "@$(cert_ends "$VAR/tls/cert.pem")" '+%F %H:%M')"
		else fail "no certificate for its new name $name yet (is TCP 80 open?)"; fi
		rc=1
	fi
	exec 8>&-
	take_lock 600
	addon_on "$ID" || { rm -rf /etc/vpn-sync/addons/pocketid; exit 0; }          # (removed meanwhile: what lego wrote since goes too)
	if [[ "$name" == "$old" ]]; then put_cert "$name" || rc=1; exit $rc; fi
	# the old name stays until there's a certificate for the new one, so this is tried again (every 15 minutes, by vpn-endpoint-sync)
	[[ $rc -eq 0 && "$(ddns_name)" == "$name" ]] || exit 1
	rm -rf /var/lib/vpnsync-pocketid/tls.old
	cp -a "$VAR/tls" "$VAR/tls.old"; cp -p "$STATE/conf" "$STATE/conf.old"
	was=1; running || was=0
	if put_cert "$name" && put name "$name" && put renamed "$(date +%s)" && write_env && { [[ $was -eq 0 ]] || { restart && answers; }; }; then
		logger -t vpn-sync "Pocket ID is on $(url) now; the passkeys made for $old don't work there" 2>/dev/null || true
		echo "Pocket ID is on $(url) now; the passkeys made for $old don't work there"
	else
		rm -rf /var/lib/vpnsync-pocketid/tls; mv "$VAR/tls.old" "$VAR/tls"; mv "$STATE/conf.old" "$STATE/conf"; write_env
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
save) # its own export (it can be made while it runs), and what that is encrypted with
	require_root
	d="$2/addons/$ID"; mkdir -p "$d"; log=$(mktemp)
	if ! ( umask 077; as_it export -p - > "$d/export.zip" 2> "$log" ) || [[ ! -s "$d/export.zip" ]]; then tail -n 2 "$log" >&2; rm -f "${log:?}"; exit 1; fi
	rm -f "${log:?}"
	install -m 600 "$STATE/key" "$STATE/conf" "$d/" ;;
restore) # over the one that's here, which comes back when it doesn't answer with that
	require_root
	src="$2"; [[ -s "$src/export.zip" && -s "$src/key" && -s "$src/conf" ]] || { echo "the backup lacks part of it" >&2; exit 1; }
	val() { sed -n "s/^$1=//p" "$src/conf"; }
	[[ "$(cat "$src/key")" =~ ^[A-Za-z0-9+/=]{16,100}$ && "$(val admin)" =~ ^[0-9a-f-]{36}$ && "$(val name)" =~ $HOST_RE ]] || { echo "the backup's settings for it can't be read" >&2; exit 1; }
	rm -rf /var/lib/vpnsync-pocketid/data.old
	systemctl stop "$UNIT"; mv "$VAR/data" "$VAR/data.old"; cp -p "$STATE/conf" "$STATE/conf.old"; cp -p "$STATE/key" "$STATE/key.old"
	back() {
		trap '' INT TERM HUP PIPE; trap - EXIT; set +e
		systemctl stop "$UNIT"; rm -rf /var/lib/vpnsync-pocketid/data
		mv "$VAR/data.old" "$VAR/data"; mv "$STATE/conf.old" "$STATE/conf"; mv "$STATE/key.old" "$STATE/key"; write_env
		restart || echo "! Pocket ID doesn't run as it was either: journalctl -u $UNIT" >&2
		exit 1
	}
	trap back EXIT; trap 'exit 130' INT TERM HUP PIPE
	data_dir; install -m 600 "$src/key" "$STATE/key"
	for k in admin made renamed; do n=$(val $k); [[ -z "$n" || ( $k != admin && ! "$n" =~ ^[0-9]+$ ) ]] || put $k "$n"; done
	[[ "$(val name)" == "$(get name)" ]] || put renamed "$(date +%s)"
	write_env
	out=$(as_it import -y -p - < "$src/export.zip" 2>&1) || { tail -n 2 <<< "$out" >&2; exit 1; }
	restart && answers || { journalctl -u "$UNIT" -n 5 --no-pager >&2 || true; exit 1; }
	trap - EXIT; trap '' INT TERM HUP PIPE
	rm -rf /var/lib/vpnsync-pocketid/data.old /etc/vpn-sync/addons/pocketid/conf.old /etc/vpn-sync/addons/pocketid/key.old
	[[ "$(val name)" == "$(get name)" ]] || echo "its passkeys were made for $(val name) and don't work on $(get name): everyone needs a new one" ;;
freeze) # (a newer version changes the database as it starts, and there's no way back but the copy. Stopped, so that it's whole)
	require_root
	rm -rf /var/lib/vpnsync-pocketid/data.before /var/lib/vpnsync-pocketid/data.new
	need=$(du -sk "$VAR/data" | cut -f1) have=$(df -Pk "$VAR" | awk 'NR==2 { print $4 }')
	(( have > need * 2 + 20480 )) || { echo "there's too little free disk for a copy of Pocket ID's data" >&2; exit 1; }
	was=0; ! running || was=1
	systemctl stop "$UNIT"
	if ! cp -a "$VAR/data" "$VAR/data.new" || ! mv "$VAR/data.new" "$VAR/data.before"; then
		rm -rf /var/lib/vpnsync-pocketid/data.new; [[ $was -eq 0 ]] || restart || true; exit 1
	fi ;;
thaw)
	require_root
	systemctl stop "$UNIT" || true
	if [[ -d "$VAR/data.before" ]]; then rm -rf /var/lib/vpnsync-pocketid/data; mv "$VAR/data.before" "$VAR/data"; fi ;;
drop) rm -rf /var/lib/vpnsync-pocketid/data.before ;;
answers) answers ;;
waiting)
	IFS=$'\t' read -r admin keys < <(admin_is) || true
	if [[ -n "${admin:-}" && "$keys" == 0 ]]; then r=$(get renamed) m=$(get made); echo "$(( ${r:-0} > ${m:-0} ? ${r:-0} : ${m:-0} ))"; fi ;;
users|profiles) ;;
esac
