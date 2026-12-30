# shellcheck shell=bash
# Shared settings for the vpn-sync server tools. Sourced, not executed.
# Layout is described by /etc/vpn-sync.conf (written by install.sh):
#   OVPN_DIR    folder holding openvpn-install.sh and the .ovpn client profiles
#   WG_DIR      folder holding wireguard-install.sh and the .conf client profiles
#   DNS_CHOICE  DNS menu answer used for new clients (3 = 1.1.1.1)
VPN_SYNC_CONF=${VPN_SYNC_CONF:-/etc/vpn-sync.conf}
# shellcheck disable=SC1090
[[ -f "$VPN_SYNC_CONF" ]] && . "$VPN_SYNC_CONF"
OVPN_DIR=${OVPN_DIR:-/root/vpn-setup}
WG_DIR=${WG_DIR:-/root/vpn-setup}
DNS_CHOICE=${DNS_CHOICE:-3}
LIB_DIR=${LIB_DIR:-/usr/local/lib/vpn-sync}
BACKUP_DIR=${BACKUP_DIR:-/root/vpn-sync-backups}
OVPN_SERVER_CONF=${OVPN_SERVER_CONF:-/etc/openvpn/server/server.conf}
# the second OpenVPN listener (vpn-openvpn-fallback): same certificates, another port
OVPN_FALLBACK_CONF=${OVPN_FALLBACK_CONF:-$(dirname "$OVPN_SERVER_CONF")/server-b.conf}
OVPN_TEMPLATE=${OVPN_TEMPLATE:-/etc/openvpn/server/client-common.txt}
OVPN_PKI=${OVPN_PKI:-/etc/openvpn/server/easy-rsa/pki}
WG_CONF=${WG_CONF:-/etc/wireguard/wg0.conf}
NAME_RE='^[A-Za-z0-9_-]{1,15}$'

# the version of these tools (nothing sorted or compared here: the apps know theirs); - when it isn't known
tools_version() {
	local v=""
	{ read -r v < "$LIB_DIR/VERSION"; } 2>/dev/null || true
	if [[ "$v" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]]; then echo "$v"; else echo -; fi
}

have_openvpn()   { [[ -f "$OVPN_SERVER_CONF" && -f "$OVPN_DIR/openvpn-install.sh" ]]; }
have_wireguard() { [[ -f "$WG_CONF" && -f "$WG_DIR/wireguard-install.sh" ]]; }

# has_line NAME TEXT: NAME is a whole line of TEXT, exactly. (No pipe into "grep -q": with pipefail, grep
# leaving before it has read everything looks like a failure, and only once there's a lot to read.)
has_line() { [[ -n "$1" && "$1" != *$'\n'* && $'\n'"$2"$'\n' == *$'\n'"$1"$'\n'* ]]; }
# the devices with a valid OpenVPN certificate (the first in the index is the server's own), and the WireGuard peers
ovpn_certs() { [[ -f "$OVPN_PKI/index.txt" ]] && awk -F'\t' 'NR>1 && $1=="V" { n=$NF; sub(/.*\/CN=/, "", n); print n }' "$OVPN_PKI/index.txt"; return 0; }
# public key <TAB> name <TAB> VPN addresses (10.7.0.2/32,fddd::2/128) of each device
wg_table()   { [[ -f "$WG_CONF" ]] && awk '/^# BEGIN_PEER /{n=$3; k=""} /^PublicKey/{k=$3} /^AllowedIPs/{if (n!="" && k!="") {a=$0; sub(/^AllowedIPs *= */,"",a); gsub(/ /,"",a); print k"\t"n"\t"a; n=""}}' "$WG_CONF"; return 0; }
wg_peers()   { [[ -f "$WG_CONF" ]] && awk '/^# BEGIN_PEER /{ print $3 }' "$WG_CONF"; return 0; }

# Client profile lists: this server's devices only (not backups, server configs, or profiles of some
# other server kept in the same folder)
ovpn_profiles() {
	local f n certs; certs=$(ovpn_certs)
	for f in "$OVPN_DIR"/*.ovpn; do
		n=${f##*/}
		[[ -f "$f" ]] && grep -q '^remote ' "$f" || continue
		# (without an index there's nothing to compare with)
		[[ ! -f "$OVPN_PKI/index.txt" ]] || has_line "${n%.ovpn}" "$certs" || continue
		echo "$f"
	done
	return 0
}
wg_profiles() {
	local f n peers; peers=$(wg_peers)
	for f in "$WG_DIR"/*.conf; do
		n=${f##*/}
		[[ -f "$f" ]] && has_line "${n%.conf}" "$peers" && grep -q '^\[Peer\]' "$f" && grep -q '^Endpoint' "$f" && echo "$f"
	done
	return 0
}
# Two servers in a row (vpn-relay). On the second one, a line for each device that comes in through another server: the
# device, that server's name, its address and port, and whether the device was made here for it (1: it has only WireGuard
# here, as every other VPN would lead it here directly)
RELAY_SECOND=/etc/vpn-sync/relay/second.tsv
RELAY_OUT=/etc/vpn-sync/relay/out.tsv          # on the first one: the second server's name, address and port, and the port here
relay_end()  { [[ ! -s "$RELAY_SECOND" ]] || awk -F'\t' -v n="$1" '$1==n { print $3 ":" $4; exit }' "$RELAY_SECOND"; }     # what its profile calls
relay_only() { [[ -s "$RELAY_SECOND" ]] && [[ "$(awk -F'\t' -v n="$1" '$1==n { print $5; exit }' "$RELAY_SECOND")" == 1 ]]; }
relay_text() { awk -v e="$2" '/^Endpoint[ =]/ { print "Endpoint = " e; next } { print }' "$1"; }          # relay_text PROFILE HOST:PORT
relay_put() { # relay_put NAME [HOST:PORT]: its WireGuard profile, and the QR code, call that server (the one it comes in through)
	local f="$WG_DIR/$1.conf" e="${2:-$(relay_end "$1")}"
	[[ -n "$e" && -f "$f" ]] || return 0
	[[ "$(relay_text "$f" "$e")" != "$(cat "$f")" ]] || return 0
	( umask 077; relay_text "$f" "$e" > "$f.vpnsync-new" ) && cat "$f.vpnsync-new" > "$f" || { rm -f "$f.vpnsync-new"; return 1; }
	rm -f "$f.vpnsync-new"
	if command -v qrencode >/dev/null; then qrencode -t PNG -s 8 -o "${f%.conf}-wireguard-qr.png" < "$f" && chmod 600 "${f%.conf}-wireguard-qr.png"; fi
}
# VLESS + Reality (vpn-reality): Xray's config and one vless:// link per device. The keys file is
# what tells it from an Xray someone set up otherwise.
XRAY_CONF=${XRAY_CONF:-/usr/local/etc/xray/config.json}
REALITY_KEYS=${REALITY_KEYS:-/usr/local/etc/xray/vpn-sync-keys}     # private, public, shortid, sni, port (and xhttp, path)
REALITY_HELD=${REALITY_HELD:-/usr/local/etc/xray/vpn-sync-held}     # suspended users (vpn-reality suspend)
REALITY_DIR=${REALITY_DIR:-$OVPN_DIR/reality}
have_reality() { [[ -f "$XRAY_CONF" && -f "$REALITY_KEYS" ]] && grep -q '"reality"' "$XRAY_CONF"; }
reality_key() { awk -v k="$1" '$1==k {print $2; exit}' "$REALITY_KEYS"; }
reality_ports() { local x; x=$(reality_key xhttp); echo "tcp $(reality_key port)${x:+ tcp $x}"; }
# Xray's statistics: what each user sent and received since Xray started, and who's on it. On a socket only
# root and Xray's own user reach; no port, so nothing that goes through a VPN gets to it.
XRAY_API=${XRAY_API:-/run/vpnsync-xray/api.sock}
reality_counts() { have_reality && grep -q '"vpnsync-api-in"' "$XRAY_CONF"; }
xray_api() { timeout 15 "$XRAY_BIN" api "$1" --server="unix://$XRAY_API" "${@:2}" 2>/dev/null </dev/null; }
XRAY_BIN=${XRAY_BIN:-/usr/local/bin/xray}
XRAY_SHARE=${XRAY_SHARE:-/usr/local/share/xray}
reality_profiles() { local f; for f in "$REALITY_DIR"/*.txt; do [[ -s "$f" ]] && echo "$f"; done; return 0; }
# IKEv2 was supported until November 2026. A server that still runs it keeps it, unmanaged.
warn_ikev2() {
	[[ -f /etc/ipsec.d/ikev2.conf ]] || return 0
	echo "! this server still runs IKEv2 (IPsec), which VPN Sync no longer manages${1:+: $1 may still connect with it (sudo ikev2.sh --revokeclient $1)}" >&2
}

# report_mark VPN: the owner changed this VPN (its port, its cover site, or took it out or put it in). vpn-report
# doesn't read a device that stopped using it as having moved somewhere it is blocked, for the next two days.
report_mark() {
	local d="${VPN_REPORT_DIR:-/var/lib/vpn-sync/report}"
	( umask 077; mkdir -p "$d"; printf '%s\t%s\n' "$(date +%s)" "$1" >> "$d/changed.tsv" ) 2>/dev/null || true
}
ensure_backup_dir() { mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"; }
require_root() { [[ $EUID -eq 0 ]] || { echo "must run as root" >&2; exit 77; }; }
# the comment at the top of the tool, as its usage
show_usage() { awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; }

# ---- one change at a time
# take_lock [SECONDS TO WAIT]: the tools that change the server hold this lock; the tools they call
# in turn run under it (VPNSYNC_LOCKED). Exits 75 when another change is still under way.
# vpn-usage has its own lock and calls tools that take this one, so nothing may call vpn-usage while
# holding it: drop_lock first.
VPNSYNC_LOCK=${VPNSYNC_LOCK:-/run/vpn-sync.lock}
take_lock() {
	[[ -z "${VPNSYNC_LOCKED:-}" ]] || return 0
	exec 9> "$VPNSYNC_LOCK"
	flock -w "${1:-60}" 9 || { echo "another change to this server is under way; try again in a minute" >&2; exit 75; }
	export VPNSYNC_LOCKED=$$
}
outermost() { [[ "${VPNSYNC_LOCKED:-}" == "$$" ]]; }     # this process took the lock, not a tool that called it
drop_lock() {
	outermost || return 0
	flock -u 9; exec 9>&-; unset VPNSYNC_LOCKED
}
# vpn-usage puts its pause rules first in the firewall again, after others were added
usage_collect() { if [[ -x /usr/local/sbin/vpn-usage ]]; then /usr/local/sbin/vpn-usage collect >/dev/null 2>&1 9>&- || true; fi; }

# pkg_install NAME...: from the system's packages (none of their services keep the lock)
pkg_install() {
	if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" >/dev/null 9>&-
	else dnf install -y -q "$@" >/dev/null 9>&-; fi
}
# what vpn-usage has paused (a device added to a VPN while it's paused starts out suspended there)
paused_names() { cut -f1 /var/lib/vpn-sync/usage/paused.tsv 2>/dev/null | sort -u || true; }
# EPEL has what the RHEL family leaves out; Fedora has it all itself
epel() { if command -v dnf >/dev/null && [[ ! -f /etc/fedora-release ]]; then dnf install -y -q epel-release >/dev/null 2>&1 9>&- || true; fi; }
nobody_group() { if getent group nogroup >/dev/null; then echo nogroup; else echo nobody; fi; }
selinux_on() { local s; s=$(sestatus 2>/dev/null) || return 1; [[ "$s" == *"Current mode:"*enforcing* ]] && command -v semanage >/dev/null; }

# ---- ports
ovpn_port()  { local p; p=$(awk '$1=="port" {print $2; exit}' "$1"); echo "${p:-1194}"; }          # of a server config
ovpn_proto() { case "$(awk '$1=="proto" {print $2; exit}' "$1")" in tcp*) echo tcp ;; *) echo udp ;; esac; }
wg_port()    { awk -F'=' '/^[[:space:]]*ListenPort/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$WG_CONF"; }
valid_port() { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 )); }
listening() { # listening PROTO PORT [ADDRESS]
	local f=-Hlun s; [[ $1 == tcp ]] && f=-Hltn
	s=$(ss $f "sport = :$2" 2>/dev/null) || return 1
	[[ -n "$s" && ( -z "${3:-}" || "$s" == *[[:space:]]"${3:-}:$2"[[:space:]]* ) ]]
}
wait_listening() { for _ in 1 2 3 4 5 6 7 8 9 10; do listening "$1" "$2" && return 0; sleep 1; done; return 1; }
# listens_over PROTO PORT 4|6: something listens on that port over IPv4 (or IPv6). ss writes a socket for both
# (an IPv6 one that takes IPv4 too) as *:PORT, one for IPv6 only as [::]:PORT
listens_over() {
	local f=-Hlun; [[ $1 == tcp ]] && f=-Hltn
	ss $f "sport = :$2" 2>/dev/null | awk -v p="$2" -v v="$3" '
		{ a = $4; if (substr(a, length(a) - length(p)) != ":" p) next; a = substr(a, 1, length(a) - length(p) - 1); sub(/%.*/, "", a)
		  if (a == "*" || (v == 4 && a ~ /^[0-9.]+$/) || (v == 6 && a ~ /^\[[0-9a-fA-F:.]+\]$/)) f = 1 }
		END { exit !f }'
}
# SSH's second port (vpn-ssh-port); nothing when it's off
SSH2_DIR=${SSH2_DIR:-/etc/vpn-sync/ssh}
ssh2_port() { cat "$SSH2_DIR/port" 2>/dev/null || true; }
# SSH ports from sshd -T and Ubuntu 24.04+ ssh.socket ListenStream=
ssh_ports() {
	{
		sshd -T 2>/dev/null | awk 'tolower($1)=="port"{print $2}'
		if systemctl is-active --quiet ssh.socket 2>/dev/null; then
			systemctl cat ssh.socket 2>/dev/null | awk -F= '
				/^[[:space:]]*ListenStream[[:space:]]*=/ {
					v=$2; gsub(/[[:space:]]/, "", v)
					if (v == "") { delete p; next }
					sub(/.*:/, "", v)
					if (v ~ /^[0-9]+$/) p[v]=1
				}
				END { for (k in p) print k }'
		fi
	} | sort -un
}
# port_owner PROTO PORT: what on this server is set up to use it, running or not (nothing: free)
home_port() { awk -F= '$1=="port" { print $2; exit }' /etc/vpn-sync/home/conf 2>/dev/null || true; }          # what the home computer calls (vpn-home)
relay_ports() { [[ ! -s "$RELAY_OUT" ]] || cut -f4 "$RELAY_OUT"; }
port_owner() {
	local p="$1 $2" id h
	if [[ $1 == tcp ]] && ssh_ports | grep -qxF -- "$2"; then echo SSH
	elif [[ -f "$OVPN_SERVER_CONF" && "$(ovpn_proto "$OVPN_SERVER_CONF") $(ovpn_port "$OVPN_SERVER_CONF")" == "$p" ]]; then echo OpenVPN
	elif [[ -f "$OVPN_FALLBACK_CONF" && "$(ovpn_proto "$OVPN_FALLBACK_CONF") $(ovpn_port "$OVPN_FALLBACK_CONF")" == "$p" ]]; then echo "OpenVPN's second port"
	elif [[ -f "$WG_CONF" && "udp $(wg_port)" == "$p" ]]; then echo WireGuard
	elif [[ "$p" == "udp $(home_port)" ]]; then echo "Reach Home"
	elif [[ $1 == udp ]] && has_line "$2" "$(relay_ports)"; then echo "Two Servers"
	elif have_reality && [[ " $(reality_ports) " == *" $p "* ]]; then echo "VLESS + Reality"
	elif [[ "$p" == "tcp $(ssh2_port)" ]]; then echo "SSH's second port"
	elif sub_on && [[ "$p" == "tcp 80" || "$p" == "tcp $(sub_get port)" ]]; then echo subscriptions
	# the UDP ports Hysteria2's port hopping leads to its own: another VPN there wouldn't get its packets
	elif [[ $1 == udp && $2 =~ ^[0-9]+$ ]] && h=$(addon_hop hysteria2) && [[ -n "$h" ]] && (( $2 >= ${h%-*} && $2 <= ${h#*-} )); then echo "Hysteria2's port hopping"
	else
		for id in $(addon_ids); do
			[[ " $(addon_get "$id" PORTS) " == *" $p "* ]] && { addon_get "$id" NAME; return 0; }
		done
	fi
	return 0
}

# ---- the server's own firewall (the provider's is another one)
# fw_open ID "udp 8444 tcp 80": let the ports in, now and after a restart: in firewalld when that runs,
# else with a small service that adds iptables rules, like the VPN installers' own. fw_close ID undoes it
# (only what was closed before). "fw_close ID PORTS": ports opened in firewalld before this kept track.
FW_DIR=${FW_DIR:-/etc/vpn-sync/firewall}
fw_unit() { echo "/etc/systemd/system/vpn-${1:?}-iptables.service"; }
firewalld_on() { systemctl is-active --quiet firewalld.service 2>/dev/null; }
ufw_on() { command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; }
# ufw_rules PORT/PROTO: "number<TAB>comment" of each rule of ufw's that lets anyone in to it (IPv4 and IPv6). ufw
# takes a rule that is there already, whatever its comment, as the same one: rules are told apart by these.
ufw_rules() {
	ufw status numbered 2>/dev/null | awk -v spec="$1" '
		match($0, /^\[ *[0-9]+\]/) {
			n=substr($0, 2, RLENGTH-2); gsub(/ /, "", n); rest=substr($0, RLENGTH+1); c=""
			i=index(rest, " # "); if (i) { c=substr(rest, i+3); rest=substr(rest, 1, i-1); sub(/[ \t]+$/, "", c) }
			split(rest, f, " "); j=2; if (f[j]=="(v6)") j++
			if (f[1] != spec || f[j] != "ALLOW") next
			j++; if (f[j]=="IN") j++
			if (f[j]=="Anywhere") print n "\t" c
		}'
}
fw_open() {
	local id="$1" ipt rules="" u had
	u=$(fw_unit "$id")
	# shellcheck disable=SC2086
	set -- $2
	if firewalld_on; then
		mkdir -p "$FW_DIR"; touch "$FW_DIR/$id"
		while [[ $# -ge 2 ]]; do
			if ! firewall-cmd -q --permanent --query-port="$2/$1"; then
				firewall-cmd -q --permanent --add-port="$2/$1" || return 1
				echo "$1 $2" >> "$FW_DIR/$id"
			fi
			firewall-cmd -q --query-port="$2/$1" || firewall-cmd -q --add-port="$2/$1" || return 1
			shift 2
		done
	elif ufw_on; then
		mkdir -p "$FW_DIR"; touch "$FW_DIR/$id"
		while [[ $# -ge 2 ]]; do
			# a rule for the port that isn't this one's stays as it is, and isn't ours to close (ufw would only
			# give it our comment)
			had=$(ufw_rules "$2/$1")
			if [[ -z "$had" ]]; then ufw allow "$2/$1" comment "vpn-sync:$id" >/dev/null 2>&1 || return 1
			elif [[ -n "$(awk -F'\t' -v c="vpn-sync:$id" '$2 != c' <<< "$had")" ]]; then shift 2; continue; fi
			grep -qxF "$1 $2" "$FW_DIR/$id" 2>/dev/null || echo "$1 $2" >> "$FW_DIR/$id"
			shift 2
		done
	elif ipt=$(command -v iptables); then
		while [[ $# -ge 2 ]]; do
			rules+="ExecStart=$ipt -w 5 -I INPUT -p $1 --dport $2 -j ACCEPT"$'\n'"ExecStop=$ipt -w 5 -D INPUT -p $1 --dport $2 -j ACCEPT"$'\n'
			shift 2
		done
		if systemctl is-active --quiet "${u##*/}" 2>/dev/null; then
			systemctl stop "${u##*/}" >/dev/null 2>&1 || true
		fi
		# (fail2ban's own rules have to come out above these)
		printf '[Unit]\nAfter=network-online.target\nBefore=fail2ban.service\nWants=network-online.target\n[Service]\nType=oneshot\n%sRemainAfterExit=yes\n[Install]\nWantedBy=multi-user.target\n' "$rules" > "$u"
		systemctl daemon-reload
		systemctl enable --now "${u##*/}" >/dev/null 2>&1 || return 1
	elif command -v nft >/dev/null; then
		# (an accept in a table of its own: a drop in another table's input hook still drops, nftables goes
		# through every table. Only a server with nothing of the above has this, and nothing then drops)
		local nft_bin; nft_bin=$(command -v nft)
		mkdir -p "$FW_DIR"; : > "$FW_DIR/$id.nft"
		{
			printf 'table inet vpnsync_%s\ndelete table inet vpnsync_%s\ntable inet vpnsync_%s {\n  chain input {\n    type filter hook input priority -5; policy accept;\n' "$id" "$id" "$id"
			while [[ $# -ge 2 ]]; do
				printf '    %s dport %s accept\n' "$1" "$2"
				shift 2
			done
			printf '  }\n}\n'
		} > "$FW_DIR/$id.nft"
		if systemctl is-active --quiet "${u##*/}" 2>/dev/null; then
			systemctl stop "${u##*/}" >/dev/null 2>&1 || true
		fi
		printf '[Unit]\nAfter=network-online.target\nBefore=fail2ban.service\nWants=network-online.target\n[Service]\nType=oneshot\nExecStart=%s -f %s/%s.nft\nExecStop=-%s delete table inet vpnsync_%s\nRemainAfterExit=yes\n[Install]\nWantedBy=multi-user.target\n' "$nft_bin" "$FW_DIR" "$id" "$nft_bin" "$id" > "$u"
		systemctl daemon-reload
		systemctl enable --now "${u##*/}" >/dev/null 2>&1 || return 1
	fi
}
fw_close() {
	local id="$1" u proto port list="${2:-}"
	u=$(fw_unit "$id")
	if [[ -f "$u" ]]; then
		systemctl disable --now "${u##*/}" >/dev/null 2>&1 || true
		rm -f "${u:?}"; systemctl daemon-reload
	fi
	rm -f "${FW_DIR:?}/${id:?}.nft"
	[[ -f "$FW_DIR/$id" ]] && list=$(cat "$FW_DIR/$id")
	if [[ -n "$list" ]]; then
		# shellcheck disable=SC2086
		set -- $list
		if firewalld_on; then
			while [[ $# -ge 2 ]]; do
				proto="$1" port="$2"; shift 2
				firewall-cmd -q --remove-port="$port/$proto" 2>/dev/null || true
				firewall-cmd -q --permanent --remove-port="$port/$proto" 2>/dev/null || true
			done
		elif ufw_on; then
			# only the rules with this one's comment ("ufw delete allow" would take someone's own the same), from
			# the highest number down: a deletion renumbers the rules after it
			local nums=""
			while [[ $# -ge 2 ]]; do
				proto="$1" port="$2"; shift 2
				nums+="$(ufw_rules "$port/$proto" | awk -F'\t' -v c="vpn-sync:$id" '$2 == c { print $1 }')"$'\n'
			done
			for n in $(sort -rnu <<< "$nums"); do ufw --force delete "$n" >/dev/null 2>&1 || true; done
		elif command -v firewall-offline-cmd >/dev/null; then
			while [[ $# -ge 2 ]]; do
				proto="$1" port="$2"; shift 2
				firewall-offline-cmd -q --remove-port="$port/$proto" 2>/dev/null || true
			done
		fi
	fi
	rm -f "${FW_DIR:?}/${id:?}"
}

# ---- add-ons (vpn-addon): extra VPNs and services from the catalog or a custom script
# /etc/vpn-sync/addons/<id>.conf holds ID NAME KIND (vpn|service) SOURCE (catalog|custom)
# UNITS (systemd units) PORTS ("udp 8444 tcp 8388") LINKS (1: a link per device in LINKS_DIR/<id>)
ADDON_DIR=${ADDON_DIR:-/etc/vpn-sync/addons}
ADDON_LIB=${ADDON_LIB:-$LIB_DIR/addons}
CUSTOM_LIB=${CUSTOM_LIB:-$LIB_DIR/custom}
LINKS_DIR=${LINKS_DIR:-$OVPN_DIR/addons}
ADDON_ID_RE='^[a-z][a-z0-9-]{1,23}$'

addon_ids() { local f; for f in "$ADDON_DIR"/*.conf; do f=${f##*/}; f=${f%.conf}; addon_on "$f" && echo "$f"; done; return 0; }
addon_on() { [[ "$1" =~ $ADDON_ID_RE && -f "$ADDON_DIR/$1.conf" ]]; }     # an add-on that's installed (its id is safe in a path)
addon_get() { # addon_get ID KEY
	addon_on "$1" || return 1
	awk -F= -v k="$2" '$1==k { sub(/^[^=]*=/, ""); gsub(/^"|"$/, ""); print; exit }' "$ADDON_DIR/$1.conf"
}
# addon_hop ID: the range of UDP ports led to the add-on's own (Hysteria2's port hopping), "20000-20199"; nothing: none
addon_hop() { local h=""; { read -r h < "$ADDON_DIR/$1/hop"; } 2>/dev/null || true; [[ ! "$h" =~ ^[0-9]{4,5}-[0-9]{4,5}$ ]] || echo "$h"; }

# ---- each device's data on the sing-box add-ons (vpn-addon count): sing-box's API in their configs, and
# lib/sbcount.py as vpnsync-count.service adding up what it says, for vpn-usage
COUNT_ON=${COUNT_ON:-$ADDON_DIR/.count}         # there while counting is on
# shellcheck disable=SC2034  # (the tools read it)
COUNT_UNIT=vpnsync-count.service
# sb_counted ID: counting is on, and that add-on's sing-box has the API
sb_counted() { [[ -f "$COUNT_ON" ]] && addon_on "$1" && grep -qs '"vpnsync-api"' "$ADDON_DIR/$1/config.json"; }
# sb_api_edit CONFIG on|off OUT: CONFIG with sing-box's API (on: a new secret, a port of the loopback from 29810 that
# nothing else has) or without it (off), written to OUT with CONFIG's owner and mode. Prints "same" and writes
# nothing when it's that way already. Devices can't reach these ports through the VPN, on any address (a name can
# stand for the loopback too): their way to all of 29810-29899 is refused
SB_API_PORTS=29810:29899
sb_api_edit() {
	python3 -I - "$@" "$ADDON_DIR" "$SB_API_PORTS" "$(ss -Hltn 2>/dev/null | awk '{ n=$4; sub(/.*:/, "", n); print n }')" <<'PY'
import glob, json, os, secrets, sys
path, op, out, d, ports, busy = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6].split()
TAG, REFUSED = "vpnsync-api", {"port_range": [ports], "action": "reject"}
c = json.load(open(path))
ours = [s for s in c.get("services") or [] if isinstance(s, dict) and s.get("tag") == TAG]
if (op == "on") == bool(ours): print("same"); sys.exit()
c["services"] = [s for s in c.get("services") or [] if s not in ours]
r = c.get("route") or {}
r["rules"] = [x for x in r.get("rules") or [] if x != REFUSED]
if op == "on":
    for f in glob.glob(d + "/*/config.json"):
        try: busy += [str(s.get("listen_port")) for s in json.load(open(f)).get("services") or [] if isinstance(s, dict)]
        except (OSError, ValueError, AttributeError): pass
    # (below the ports the system hands out by itself, so that it's free when the service starts again)
    lo, hi = map(int, ports.split(":"))
    port = next((p for p in range(lo, hi + 1) if str(p) not in busy), None)
    if port is None: sys.exit("no free port for sing-box's API")
    c["services"].append({"type": "api", "tag": TAG, "listen": "127.0.0.1", "listen_port": port, "secret": secrets.token_urlsafe(24)})
    r["rules"].insert(0, REFUSED)
if not c["services"]: del c["services"]
if not r["rules"]: del r["rules"]
if r: c["route"] = r
else: c.pop("route", None)
st = os.stat(path)
fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.fchown(fd, st.st_uid, st.st_gid); os.fchmod(fd, st.st_mode & 0o777)
with os.fdopen(fd, "w") as f: json.dump(c, f, indent=2)
PY
}
addon_state() { # active | inactive | failed | none (no units)
	local u units; units=$(addon_get "$1" UNITS)
	[[ -n "$units" ]] || { echo none; return; }
	for u in $units; do
		case "$(systemctl is-active "$u" 2>/dev/null || true)" in
			active) ;;
			failed) echo failed; return ;;
			*) echo inactive; return ;;
		esac
	done
	echo active
}

# every device that has a profile for one of the main VPNs
all_devices() {
	{ ovpn_profiles | sed 's#.*/##; s#\.ovpn$##'
	  wg_profiles | sed 's#.*/##; s#\.conf$##'; } | sort -u | grep -E "$NAME_RE" || true
}

# the OpenVPN status files: the main listener's, and the second port's (vpn-openvpn-fallback)
ovpn_status_files() {
	local f
	for f in /run/openvpn-server/status-server.log /var/log/openvpn/openvpn-status.log /etc/openvpn/server/openvpn-status.log; do
		[[ -f "$f" ]] && { echo "$f"; break; }
	done
	[[ -f /run/openvpn-server/status-server-b.log ]] && echo /run/openvpn-server/status-server-b.log
	return 0
}

# the server's address inside its VPNs: WireGuard's, else OpenVPN's
vpn_ip() {
	local a
	a=$(awk -F'[ =,/]+' '/^Address/ { for (i=2; i<=NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit } }' "$WG_CONF" 2>/dev/null || true)
	[[ -n "$a" ]] || a=$(awk '$1=="server" { split($2, o, "."); print o[1]"."o[2]"."o[3]".1"; exit }' "$OVPN_SERVER_CONF" 2>/dev/null || true)
	echo "$a"
}

# subscriptions (vpn-sub)
SUB_DIR=${SUB_DIR:-/etc/vpn-sync/sub}
sub_on() { [[ -f "$SUB_DIR/conf" ]]; }
sub_get() { awk -F= -v k="$1" '$1==k { sub(/^[^=]*=/, ""); print; exit }' "$SUB_DIR/conf" 2>/dev/null || true; }
# what each device has left, used and last did, for its subscription and its pages (vpn-usage report on stdin,
# and its files of each day, hour and session; see subinvite.py userinfo). Only into the folder vpn-sub made,
# and without the lock: what a change at the same time leaves out of date is put right the next minute, by
# vpn-usage collect.
SUB_INFO=${SUB_INFO:-/var/lib/vpn-sync-sub/info}
sub_userinfo() {
	if [[ ! -d "$SUB_INFO" ]]; then cat > /dev/null; return 0; fi
	( # days end in the owner's time zone
		if [[ -s /var/lib/vpn-sync/usage/tz ]]; then TZ=$(cat /var/lib/vpn-sync/usage/tz); export TZ; fi
		python3 -I "$LIB_DIR/subinvite.py" userinfo "$SUB_INFO" "$SUB_DIR/tokens.tsv" /var/lib/vpn-sync/usage "$(sub_get label)"
	) || echo "! what the devices have left wasn't put in their subscriptions" >&2
}
# after links changed: the subscriptions again. The tool that was called first does it, once, at its end.
sub_refresh() { if outermost && sub_on; then /usr/local/sbin/vpn-sub render || echo "! the subscriptions weren't updated" >&2; fi; return 0; }

# ---- Let's Encrypt certificates, with lego: the subscriptions' (vpn-sub), and Pocket ID's (addons/pocketid.sh) while
# there are none for its name. Each keeps its own in a folder DIR: lego's files in DIR/lego, and DIR/lego-ours when the
# program was put on the server for it
LEGO=/usr/local/bin/lego
# shellcheck disable=SC2034  # (vpn-sub and the add-on say it)
LEGO_TERMS="needs --accept-tos: read https://letsencrypt.org/repository/ first"
lego_get() { # lego_get DIR: the program, when it isn't here
	local a t tag
	[[ ! -x "$LEGO" ]] || return 0
	case "$(uname -m)" in x86_64) a=amd64 ;; aarch64) a=arm64 ;; *) echo "unsupported CPU" >&2; return 1 ;; esac
	t=$(mktemp -d) || return 1
	tag=$(gh_download go-acme/lego "lego_v[0-9.]+_linux_$a\.tar\.gz" "$t/l.tgz") || { rm -rf "${t:?}"; return 1; }
	tar xzf "$t/l.tgz" -C "$t" lego || { rm -rf "${t:?}"; echo "couldn't unpack lego" >&2; return 1; }
	install -m 755 "$t/lego" "$LEGO" || { rm -rf "${t:?}"; return 1; }
	rm -rf "${t:?}"; touch "$1/lego-ours"; echo "installed lego $tag"
}
# lego_lock: one of them at a time, as each needs TCP 80 for the checks (the subscriptions can be for the IP while Pocket ID
# has a name). It waits three minutes at most: a check takes seconds, and the subscriptions' renewal may take five minutes
# in all. A lego that's left behind by a tool that was killed keeps it. Taken after the tools' lock, never before it. It says
# why when it can't be had, and lego_run then ends with 75: that isn't Let's Encrypt's answer
LEGO_LOCK=${LEGO_LOCK:-/run/vpn-sync-lego.lock} LEGO_WAIT=${LEGO_WAIT:-180} LEGO_LOCKED=""
# shellcheck disable=SC2120  # (vpn-sub says how long)
lego_lock() { # lego_lock [SECONDS TO WAIT]
	[[ -z "$LEGO_LOCKED" ]] || return 0
	exec 6>> "$LEGO_LOCK"
	flock -w "${1:-$LEGO_WAIT}" 6 || { exec 6>&-; echo "another renewal is under way; try again in a few minutes" >&2; return 75; }
	LEGO_LOCKED=1
}
lego_unlock() { exec 6>&-; LEGO_LOCKED=""; }
lego_run() ( # lego_run DIR ADDRESS: issue, or renew when due (lego 5: `run` does both); short-lived is the only profile for IPs
	p=(--profile shortlived --renew-days 3); [[ ! "$2" =~ $HOST_RE ]] || p=(--renew-days 30)
	lego_lock || exit
	"$LEGO" run --accept-tos --path "$1/lego" --domains "$2" --http "${p[@]}" \
		--server https://acme-v02.api.letsencrypt.org/directory
)
cert_of() { echo "$1/lego/certificates/$2.crt"; }          # cert_of DIR ADDRESS (its key: the same, with .key)
cert_ends() { # cert_ends FILE: when the certificate stops being good (0: there's none)
	local e; e=$(openssl x509 -enddate -noout -in "$1" 2>/dev/null) || { echo 0; return; }
	date -d "${e#*=}" +%s
}
cert_due() { if [[ "$1" =~ $HOST_RE ]]; then echo $((30 * 86400)); else echo $((3 * 86400)); fi; }      # cert_due ADDRESS: renewed this long before it ends

# ---- Pocket ID (addons/pocketid.sh): the name it is set up for, which its passkeys belong to
pocketid_name() { sed -n 's/^name=//p' "$ADDON_DIR/pocketid/conf" 2>/dev/null || true; }
# pocketid_again: it looks at its name and certificate again, in the background (after vpn-sub or dynamic DNS changed them)
pocketid_again() { if addon_on pocketid; then systemctl start --no-block vpnsync-pocketid-renew.service >/dev/null 2>&1 9>&- || true; fi; }

# the server's public IPv4 (as vpn-endpoint-sync last saw it), or the one given
public_ipv4() {
	[[ -z "${1:-}" ]] || { echo "$1"; return; }
	local ip; ip=$(cat /var/lib/vpn-sync/endpoint 2>/dev/null || true)
	[[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || ip=$(/usr/local/sbin/vpn-endpoint-sync --print-ip | sed -n 's/^ENDPOINT=//p')
	echo "$ip"
}

# dynamic DNS (vpn-ddns): a name that follows this server's IP. Its settings, with the token, are root's
# only; the names it ever put in profiles are never kept there as some other host name would be.
DDNS_CONF=${DDNS_CONF:-/etc/vpn-sync/ddns.conf}
DDNS_STATE=${DDNS_STATE:-/var/lib/vpn-sync/ddns.state}
DDNS_NAMES=${DDNS_NAMES:-/var/lib/vpn-sync/ddns-names}
HOST_RE='^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]$'
ddns_name() { local n; n=$(awk -F= '$1=="name" {print $2; exit}' "$DDNS_CONF" 2>/dev/null || true); [[ ! "$n" =~ $HOST_RE ]] || echo "$n"; }
# ddns_own: the name is one of its owner's own (vpn-ddns set own): nothing here moves it, they keep it pointed at
# this server where they keep their DNS, and this server only says when it leads elsewhere
ddns_own() { [[ -n "$(ddns_name)" && "$(awk -F= '$1=="provider" {print $2; exit}' "$DDNS_CONF" 2>/dev/null || true)" == own ]]; }
# profile_host [IP]: what goes into profiles and links as this server's address: the dynamic DNS name
# when that's on, else the IP (the one given, or the public IPv4). Every tool that writes one asks this.
profile_host() {
	local n; n=$(ddns_name)
	if [[ -n "$n" ]]; then echo "$n"; else public_ipv4 "${1:-}"; fi
}

# ---- IPv6 (vpn-ipv6): the server's public IPv6 address as a second way in, off until it's turned on. Its
# settings have the address in use (address=), and what was changed to listen on IPv6 (xray=1, firewall=1)
IPV6_CONF=${IPV6_CONF:-/etc/vpn-sync/ipv6.conf}
# shellcheck disable=SC2034  # (vpn-endpoint-sync reads it)
IPV6_MARK="# vpn-sync: IPv6"                    # in an OpenVPN profile, before its IPv6 "remote" line
IPV6_CHECK=${VPN_IPV6_CHECK:-https://api6.ipify.org https://ipv6.icanhazip.com}
ipv6_on() { [[ -f "$IPV6_CONF" ]]; }
ipv6_get() { awk -F= -v k="$1" '$1==k { sub(/^[^=]*=/, ""); print; exit }' "$IPV6_CONF" 2>/dev/null || true; }
# a global unicast IPv6 address (2000::/3), as ip writes it: lower case, shortened
is_ipv6() { [[ "$1" =~ ^[23][0-9a-f]{0,3}:[0-9a-f:]*$ && "$1" == *:*:* && ${#1} -le 39 ]]; }
ipv6_addr() { local a; a=$(ipv6_get address); ! is_ipv6 "$a" || echo "$a"; }
# the server's own global IPv6 addresses that last (not temporary ones, nor those going away or not usable yet),
# the one it sends from first; with "all", the temporary ones too
ipv6_local() {
	local first stable
	stable=$(ip -6 -o addr show scope global 2>/dev/null | awk -v all="${1:-}" '!/ deprecated| tentative| dadfailed/ && (all != "" || !/ temporary/) { sub(/\/.*/, "", $4); print tolower($4) }')
	first=$(ip -6 route get 2001:4860:4860::8888 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "src") print tolower($(i + 1)) }')
	has_line "$first" "$stable" || first=""
	{ [[ -z "$first" ]] || echo "$first"; printf '%s\n' "$stable"; } \
		| awk 'NF && !seen[$0]++' | while IFS= read -r a; do ! is_ipv6 "$a" || echo "$a"; done
}
# ipv6_now: the address in use when the server still has it, else the one it sends from; nothing when it has none
ipv6_now() {
	local l a; l=$(ipv6_local); a=$(ipv6_addr)
	if [[ -n "$a" ]] && has_line "$a" "$l"; then echo "$a"; else head -n 1 <<< "$l"; fi
}
# detect_ipv6: the server's public IPv6 address as the internet sees it, when that is one of its own (prints it);
# else why not, on stderr (69)
detect_ipv6() {
	local url a mine
	mine=$(ipv6_local)
	[[ -n "$mine" ]] || { echo "this server has no public IPv6 address" >&2; return 69; }
	for url in $IPV6_CHECK; do
		a=$(curl -6 -fsS -m 8 "$url" 2>/dev/null | tr -d '[:space:]') || a=""
		a=$(python3 -I -c 'import ipaddress, sys
try: print(ipaddress.IPv6Address(sys.argv[1]).compressed)
except ValueError: pass' "$a" 2>/dev/null) || a=""
		[[ -n "$a" ]] || continue
		if is_ipv6 "$a" && has_line "$a" "$mine"; then echo "$a"; return 0; fi
		# (a temporary address of its own, for privacy: one that lasts reaches it too)
		if is_ipv6 "$a" && has_line "$a" "$(ipv6_local all)"; then head -n 1 <<< "$mine"; return 0; fi
		echo "the internet sees this server's IPv6 address as $a, which isn't one of its own (it's translated on the way)" >&2; return 69
	done
	echo "this server has the IPv6 address $(head -n 1 <<< "$mine") but reaches nothing over IPv6" >&2; return 69
}
# ipv6_line [PROBLEM]: IPV6 on <address in use> <address now|-> <problem|-> | IPV6 off - <address it could use|-> -
# (vpn-status and vpn-ipv6 status; nothing is asked of the network)
ipv6_line() {
	local a now why="${1:-}"
	now=$(ipv6_now)
	if ! ipv6_on; then printf 'IPV6\toff\t-\t%s\t-\n' "${now:--}"; return; fi
	a=$(ipv6_addr)
	if [[ -z "$why" && -n "$a" && "$now" != "$a" ]]; then
		if [[ -n "$now" ]]; then why="the server has $now now, not $a"; else why="the server has no IPv6 address now"; fi
	fi
	printf 'IPV6\ton\t%s\t%s\t%s\n' "${a:--}" "${now:--}" "${why:--}"
}
# vpn_ports: PORT <vpn> <tcp|udp> <port> for each VPN (not SSH), and PORTRANGE <add-on> udp <from> <to>
vpn_ports() {
	local p f id
	for f in "$OVPN_SERVER_CONF" "$OVPN_FALLBACK_CONF"; do
		[[ -f "$f" ]] && printf 'PORT\topenvpn\t%s\t%s\n' "$(ovpn_proto "$f")" "$(ovpn_port "$f")"
	done
	if [[ -f "$WG_CONF" ]]; then
		p=$(wg_port)
		[[ -n "$p" ]] && printf 'PORT\twireguard\tudp\t%s\n' "$p"
	fi
	if have_reality 2>/dev/null; then
		for p in $(reality_key port) $(reality_key xhttp); do printf 'PORT\treality\ttcp\t%s\n' "$p"; done
	fi
	for id in $(addon_ids); do
		# shellcheck disable=SC2046
		set -- $(addon_get "$id" PORTS)
		while [[ $# -ge 2 ]]; do printf 'PORT\t%s\t%s\t%s\n' "$id" "$1" "$2"; shift 2; done
		p=$(addon_hop "$id"); [[ -z "$p" ]] || printf 'PORTRANGE\t%s\tudp\t%s\t%s\n' "$id" "${p%-*}" "${p#*-}"
	done
	return 0
}
# ipv6_again: the firewall's IPv6 rules follow the ports (a tool that changed one runs it)
ipv6_again() {
	if ipv6_on && [[ -x /usr/local/sbin/vpn-ipv6 ]]; then /usr/local/sbin/vpn-ipv6 again 9>&- || echo "! the firewall's IPv6 rules weren't updated" >&2; fi
	return 0
}

# OpenVPN on IPv6 too (vpn-ipv6): "local ::" takes the place of the address Nyr's installer gave it, which is kept in
# the line before it; over UDP "multihome" has replies sent from the address a device wrote to.
# ovpn_v6 on|off CONFIG: 0 changed, 1 failed, 2 nothing to do
OVPN_V6_WAS="# vpn-sync IPv6, was:"
OVPN_V6_MH="# vpn-sync IPv6: multihome"
ovpn_v6() {
	local f="$2" l was rc=2
	[[ -f "$f" ]] || return 2
	if [[ $1 == on ]]; then
		# whenever it doesn't listen on "::" yet, marker or not (a backup of a server with IPv6 on, restored by tools that
		# kept its marker and not its meaning, has "local A" below the marker): one marker line, the first one kept
		l=$(awk '$1=="local" {print $2; exit}' "$f")
		if [[ "$l" != "::" ]]; then
			was=$(grep -m1 "^$OVPN_V6_WAS" "$f" || true)
			awk -v was="$OVPN_V6_WAS" -v marker="$was" -v l="$l" '
				BEGIN { if (l == "") { print (marker != "" ? marker : was " (none)"); print "local ::" } }
				index($0, was) == 1 { next }
				l != "" && !done && $1 == "local" { print (marker != "" ? marker : was " " $0); print "local ::"; done = 1; next }
				{ print }' "$f" > "$f.vpnsync-new" && cat "$f.vpnsync-new" > "$f" || { rm -f "$f.vpnsync-new"; return 1; }
			rm -f "$f.vpnsync-new"; rc=0
		fi
	elif grep -q "^$OVPN_V6_WAS\|^$OVPN_V6_MH" "$f"; then
		awk -v was="$OVPN_V6_WAS" -v mh="$OVPN_V6_MH" '
			skip != "" { s = skip; skip = ""; if ($0 == s) next }
			index($0, was " ") == 1 { l = substr($0, length(was) + 2); if (l != "(none)") print l; skip = "local ::"; next }
			$0 == mh { skip = "multihome"; next }
			{ print }' "$f" > "$f.vpnsync-new" && cat "$f.vpnsync-new" > "$f" || { rm -f "$f.vpnsync-new"; return 1; }
		rm -f "$f.vpnsync-new"; rc=0
	fi
	ovpn_mh "$f" && rc=0
	[[ $rc -ne 1 ]] || return 1
	return $rc
}
# ovpn_mh CONFIG: "multihome" there when OpenVPN listens on IPv6 for VPN Sync over UDP, and not otherwise (vpn-set-port
# and vpn-openvpn-fallback run it after a change of protocol). 0 changed, 1 not
ovpn_mh() {
	local f="$1" want=0 has=0
	grep -q "^$OVPN_V6_WAS" "$f" && [[ "$(ovpn_proto "$f")" == udp ]] && want=1
	grep -qxF "$OVPN_V6_MH" "$f" && has=1
	[[ $want != "$has" ]] || return 1
	if [[ $want == 1 ]]; then
		grep -qx 'multihome' "$f" && return 1          # (one of its own)
		[[ -z "$(tail -c 1 "$f")" ]] || echo >> "$f"
		printf '%s\nmultihome\n' "$OVPN_V6_MH" >> "$f"
	else
		awk -v mh="$OVPN_V6_MH" '$0 == mh { skip = 1; next } skip { skip = 0; if ($0 == "multihome") next } { print }' "$f" > "$f.vpnsync-new" \
			&& cat "$f.vpnsync-new" > "$f"; rm -f "$f.vpnsync-new"
	fi
}

# gh_latest_page REPO: where the release page's "latest" leads (not checked: the caller does)
gh_latest_page() {
	curl -fsSI -m 20 -o /dev/null -w '%{redirect_url}' "https://github.com/$1/releases/latest" 2>/dev/null \
		| sed -n 's#^https://github\.com/[^/]*/[^/]*/releases/tag/##p'
}

# gh_release_page REPO: the newest release as its page lists it (the files' names, and the SHA-256 GitHub
# records for each), in the form the API gives. For when the API refuses.
gh_release_page() {
	local tag page
	tag=$(gh_latest_page "$1") && [[ "$tag" =~ ^v?[0-9]+(\.[0-9]+)+$ ]] || return 1
	page=$(curl -fsSL -m 30 "https://github.com/$1/releases/expanded_assets/$tag" 2>/dev/null) || return 1
	python3 -c '
import html, json, re, sys
repo, tag, page = sys.argv[1], sys.argv[2], sys.stdin.read()
assets = []
for name in dict.fromkeys(re.findall(r"href=\"/%s/releases/download/%s/([^\"/]+)\"" % (re.escape(repo), re.escape(tag)), page)):
    m = re.search(r"digest for %s\"[^>]*\bvalue=\"(sha256:[0-9a-f]{64})\"" % re.escape(name), page)
    assets.append({"name": html.unescape(name), "digest": m.group(1) if m else None,
                   "browser_download_url": "https://github.com/%s/releases/download/%s/%s" % (repo, tag, name)})
if not assets: sys.exit(1)
json.dump({"tag_name": tag, "assets": assets}, sys.stdout)' "$1" "$tag" <<< "$page"
}

# gh_latest REPO: the newest release's tag. GitHub's API answers one address only so many times an hour (and
# a cloud's addresses are shared), so when it refuses, the release page is asked where "latest" leads.
gh_latest() {
	local rel tag=""
	rel=$(curl -fsSL -m 20 "https://api.github.com/repos/$1/releases/latest" 2>/dev/null) \
		&& tag=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])' <<< "$rel" 2>/dev/null) || tag=""
	[[ -n "$tag" ]] || tag=$(gh_latest_page "$1") || tag=""
	[[ -n "$tag" ]] || { echo "couldn't ask GitHub about $1" >&2; return 1; }
	[[ "$tag" =~ ^v?[0-9]+(\.[0-9]+)+$ ]] || { echo "unexpected release name for $1: $tag" >&2; return 1; }
	echo "$tag"
}

# The versions below which Xray and sing-box have a hole that can't wait, as this version of the tools knows.
# Xray 26.10.31: it no longer listens with MPTCP, by which CVE-2026-98432 in the Linux kernel gives a stranger root
URGENT_XRAY=26.10.31 URGENT_SING_BOX=""
# urgent ID VERSION: the installed version is one of those
urgent() {
	local safe=""
	case "$1" in xray) safe=$URGENT_XRAY ;; sing-box) safe=$URGENT_SING_BOX ;; esac
	[[ -n "$safe" && "${2:-}" =~ ^[0-9] && "$2" != "$safe" ]] || return 1
	[[ "$(printf '%s\n%s\n' "${2//-/\~}" "$safe" | sort -V | head -n 1)" == "${2//-/\~}" ]]
}

# mptcp_open: this kernel takes MPTCP connections, which Go's programs (Xray before 26.10.31, sing-box) listen for by
# themselves. Nothing VPN Sync sets up needs it
MPTCP_SYSCTL=${VPNSYNC_MPTCP_SYSCTL:-/proc/sys/net/mptcp/enabled}
mptcp_open() { [[ "$(cat "$MPTCP_SYSCTL" 2>/dev/null)" == 1 ]]; }
# mptcp_listeners: "PID PROGRAM" of what listens with MPTCP now. Turning it off in the kernel changes no socket that's
# open already: the program has to be started again
mptcp_listeners() { # (no -t: that adds the ordinary TCP ones)
	ss -HMlnp 2>/dev/null | awk '{ p="-"; n="-"; if (match($0, /pid=[0-9]+/)) p=substr($0, RSTART+4, RLENGTH-4)
		if (match($0, /\(\("[^"]+"/)) n=substr($0, RSTART+3, RLENGTH-4); print p, n }' | sort -u
}
# mptcp_units: the services of VPN Sync's among them (xray, the add-ons), to start again
mptcp_units() {
	local p u
	while read -r p _; do
		if [[ "$p" == - ]]; then u=xray.service; else u=$(sed -n 's|.*/\([^/]*\.service\).*|\1|p' "${VPNSYNC_PROC:-/proc}/$p/cgroup" 2>/dev/null | head -n 1); fi
		case "$u" in xray.service|vpnsync-*.service|AdGuardHome.service) echo "$u" ;; esac
	done < <(mptcp_listeners) | sort -u
}

# xray_download DIR: Xray's newest release, checked against the release's SHA-256 and unpacked in DIR/x.
# Prints the tag.
xray_download() {
	local asset tag base want have
	case "$(uname -m)" in x86_64) asset=Xray-linux-64.zip ;; aarch64) asset=Xray-linux-arm64-v8a.zip ;; *) echo "unsupported CPU $(uname -m)" >&2; return 1 ;; esac
	command -v unzip >/dev/null || pkg_install unzip || { echo "couldn't install unzip" >&2; return 1; }
	tag=$(gh_latest XTLS/Xray-core) || return 1
	base="https://github.com/XTLS/Xray-core/releases/download/$tag"
	curl -fsSL -m 120 -o "$1/x.zip" "$base/$asset" || { echo "couldn't download Xray $tag" >&2; return 1; }
	curl -fsSL -m 30 -o "$1/x.dgst" "$base/$asset.dgst" || { echo "couldn't download Xray's checksum" >&2; return 1; }
	want=$(awk -F'= ' 'toupper($1) ~ /SHA2-256|SHA256/ {print tolower($2); exit}' "$1/x.dgst")
	have=$(sha256sum "$1/x.zip" | cut -d' ' -f1)
	[[ -n "$want" && "$want" == "$have" ]] || { echo "Xray $tag's checksum doesn't match" >&2; return 1; }
	unzip -q -o "$1/x.zip" -d "$1/x" || { echo "couldn't unpack Xray $tag" >&2; return 1; }
	echo "$tag"
}

# ---- upkeep (vpn-update): what it last found, kept for the live view. Tab separated lines:
#   CHECKED <epoch>   LOCAL <epoch> <reboot 0|1> <security n|->   UPDATE <id> <name> <installed|-> <latest|-> <0|1>
UPKEEP=${UPKEEP:-/var/lib/vpn-sync/upkeep.tsv}
# upkeep_put KEY [LINE]: the line that starts with KEY (its tabs included) becomes LINE, or goes
upkeep_put() (
	umask 077; mkdir -p "${UPKEEP%/*}"; exec 8> "$UPKEEP.lock"; flock -w 10 8 || exit 1
	touch "$UPKEEP"
	k="$1"$'\t' awk 'index($0, ENVIRON["k"]) != 1' "$UPKEEP" > "$UPKEEP.new"
	[[ -z "${2:-}" ]] || printf '%s\n' "$2" >> "$UPKEEP.new"
	mv -f "$UPKEEP.new" "$UPKEEP"
)
# a kernel of the running one's kind that's newer than it
kernel_newer() {
	local kind='s/^[0-9.-]*//; s/^rc[0-9]+[.-]*//; s/(el[0-9]+)_[0-9]+/\1/; s/fc[0-9]+/fc/' run f best=""
	run=$(uname -r)
	for f in /boot/vmlinuz-*; do
		f=${f#/boot/vmlinuz-}
		[[ "$(sed -E "$kind" <<< "$f")" == "$(sed -E "$kind" <<< "$run")" ]] && best+="$f"$'\n'
	done
	[[ -n "$best" ]] && best=$(sort -V <<< "$best$run" | tail -n 1) && [[ "$best" != "$run" ]]
}
reboot_needed() { # nothing slow: what the packages left, the kernels, and what vpn-update found since the server started
	[[ ! -e /run/reboot-required && ! -e /var/run/reboot-required ]] || return 0
	! kernel_newer || return 0
	local boot; boot=$(awk -v n="$(date +%s)" '{printf "%.0f\n", n - $1}' /proc/uptime)
	[[ "$(awk -F'\t' -v b="$boot" '$1=="LOCAL" && $2 > b {print $3}' "$UPKEEP" 2>/dev/null)" == 1 ]]
}
upkeep_line() { # UPKEEP <reboot> <security|-> <updates> <tools' version|-> <of the updates, urgent ones>, for vpn-status
	local r=0; ! reboot_needed || r=1
	[[ -f "$UPKEEP" ]] || { printf 'UPKEEP\t%s\t-\t0\t%s\t0\n' $r "$(tools_version)"; return; }
	# (a count from days ago says nothing; nor does a newer version of what's no longer here)
	awk -F'\t' -v r=$r -v tools="$(tools_version)" -v now="$(date +%s)" -v x="$(have_reality && echo 1)" -v s="$([[ -f "$ADDON_DIR/.sing-box" ]] && echo 1)" -v pid="$(addon_on pocketid && echo 1)" '
		$1=="LOCAL" && now - $2 < 2*86400 { sec=$4 }
		$1=="UPDATE" && $6==1 && (($2=="xray" && x) || ($2=="sing-box" && s) || ($2=="pocketid" && pid)) { n++; if ($7=="urgent") u++ }
		END { printf "UPKEEP\t%s\t%s\t%d\t%s\t%d\n", r, (sec == "" ? "-" : sec), n, tools, u }' "$UPKEEP"
}

# gh_download REPO ASSET_REGEX OUT: the newest release's asset whose name matches, checked
# against the SHA-256 GitHub records for it (or a checksum file in the release). Prints the tag.
# (The API refuses an address that asked too often, and a cloud's can be shared: then the release's page is read.)
gh_download() {
	local repo="$1" re="$2" out="$3" rel
	rel=$(mktemp)
	curl -fsSL -m 20 -o "$rel" "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null || gh_release_page "$repo" > "$rel" \
		|| { rm -f "$rel"; echo "couldn't ask GitHub about $repo" >&2; return 1; }
	python3 -I - "$re" "$out" "$rel" <<'PY' || { rm -f "$rel"; return 1; }
import json, os, re, sys, hashlib, urllib.request
pat, out, rel = sys.argv[1], sys.argv[2], json.load(open(sys.argv[3]))
assets = rel.get("assets", [])
a = next((x for x in assets if re.fullmatch(pat, x["name"])), None)
if not a: sys.exit("no release asset matching " + pat)
def get_small(url):
    with urllib.request.urlopen(url, timeout=60) as r: return r.read(1048576)
# Stream to a temporary file next to `out` while hashing so 512 MB servers don't buffer 40 MB in RAM
tmp = out + ".part"
h = hashlib.sha256()
try:
    with urllib.request.urlopen(a["browser_download_url"], timeout=180) as r, open(tmp, "wb") as f:
        while True:
            chunk = r.read(65536)
            if not chunk: break
            h.update(chunk); f.write(chunk)
    have = h.hexdigest()
    want = re.sub("^sha256:", "", a.get("digest") or "")
    if not want:
        for c in assets:
            n = c["name"].lower()
            if n in (a["name"].lower() + ".sha256", a["name"].lower() + ".sha256sum", a["name"].lower() + ".dgst") \
               or "sha256" in n or "checksum" in n:
                text = get_small(c["browser_download_url"]).decode("utf-8", "replace")
                for line in text.splitlines():
                    if a["name"] in line or len(text.split()) <= 2:
                        m = re.search(r"\b[0-9a-fA-F]{64}\b", line)
                        if m: want = m.group(0).lower(); break
            if want: break
    if not want: sys.exit("GitHub has no checksum for " + a["name"] + "; not installing it")
    if want != have: sys.exit("checksum mismatch for " + a["name"])
    os.replace(tmp, out)
finally:
    if os.path.exists(tmp):
        try: os.unlink(tmp)
        except OSError: pass
print(rel["tag_name"])
PY
	rm -f "$rel"
}

# links for one device: link_write ID NAME URL (writes LINKS_DIR/ID/NAME.txt and a QR code)
link_write() {
	local d="$LINKS_DIR/$1"
	mkdir -p "$d"; chmod 700 "$LINKS_DIR" "$d"
	save_link "$d/$2.txt" "$d/$2-qr.png" "$3"
}
save_link() ( # save_link FILE QR URL
	umask 077
	printf '%s\n' "$3" > "$1"; chmod 600 "$1"
	if command -v qrencode >/dev/null; then qrencode -t PNG -s 8 -o "$2" < "$1" && chmod 600 "$2"; fi
)
link_files() { local f; for f in "$LINKS_DIR"/*/*.txt; do [[ -s "$f" ]] && echo "$f"; done; return 0; }

# ---- the users of Xray and of the sing-box add-ons
# link_users CONFIG HELD xray|singbox NEW_USER OP NAME...: edits CONFIG, and prints "changed" when the
# service has to be restarted for it.
#   add, remove        NEW_USER: a python expression for one user, with n = the name. One that's paused
#                      (paused_names) starts out in HELD.
#   suspend, unsuspend takes the users out of CONFIG into HELD (only root reads it), and back as they were
#   list               one JSON user a line, the held ones too
# A sing-box config never has no users at all: Shadowsocks would then let in anyone with the server's
# key, which is in every link.
link_users() {
	VPNSYNC_PAUSED="$([[ "${5:-}" != add ]] || paused_names)" python3 - "$@" <<'PY'
import json, os, sys, uuid, base64, secrets
path, held_path, kind, gen, op, names = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], list(dict.fromkeys(sys.argv[6:]))
os.umask(0o077)
NOBODY = "(nobody)"
new = lambda n: eval(gen, {"uuid": uuid, "base64": base64, "secrets": secrets, "n": n})
c = json.load(open(path))
if kind == "xray":
    s, field, key = next(i for i in c["inbounds"] if i.get("protocol") == "vless")["settings"], "clients", "email"
else:
    s, field, key = c["inbounds"][0], "users", "name"
was = s.get(field) or []
users = [u for u in was if u[key] != NOBODY]
held = json.load(open(held_path)) if os.path.exists(held_path) else {}
held_was = dict(held)
have = {u[key] for u in users}
if op == "list":
    for u in users + [u for n, u in held.items() if n not in have]: print(json.dumps(u))
    sys.exit()
if op == "add":
    bad = [n for n in names if n in held]
    if bad: sys.exit(", ".join(bad) + ": suspended, so it has a user already (unsuspend it)")
    paused = os.environ.get("VPNSYNC_PAUSED", "").split()
    for n in names:
        if n in have: continue
        if n in paused: held[n] = new(n)
        else: users.append(new(n))
elif op == "remove":
    users = [u for u in users if u[key] not in names]
    for n in names: held.pop(n, None)
elif op == "suspend":
    held.update({u[key]: u for u in users if u[key] in names})
    users = [u for u in users if u[key] not in names]
elif op == "unsuspend":
    for n in names:
        u = held.pop(n, None)
        if u and n not in have: users.append(u)
if kind != "xray" and not users:
    users = was if was and was[0][key] == NOBODY else [new(NOBODY)]
s[field] = users
# Reality's second way in (XHTTP) has the same users, without the flow it can't do
if kind == "xray":
    for i in c["inbounds"]:
        if i.get("protocol") == "vless" and i["settings"] is not s:
            i["settings"][field] = [{k: v for k, v in u.items() if k != "flow"} for u in users]
def save_conf():
    if users == was: return
    st = os.stat(path)
    with open(path + ".new", "w") as f: json.dump(c, f, indent=2)
    os.chmod(path + ".new", 0o640); os.chown(path + ".new", st.st_uid, st.st_gid)   # the service reads it by group
    os.replace(path + ".new", path)
def save_held():
    if held == held_was: return
    if not held: return os.unlink(held_path)
    with open(held_path + ".new", "w") as f: json.dump(held, f, indent=2)
    os.replace(held_path + ".new", held_path)
# in this order a user is never in neither
for save in ([save_held, save_conf] if op == "suspend" else [save_conf, save_held]): save()
if users != was: print("changed")
PY
}
# change_users RESTART CONFIG HELD KIND NEW_USER OP NAME...: that, then RESTART (a command) when the service
# needs it; when that fails, everything is put back.
change_users() {
	local restart="$1" conf="$2" held="$3"; shift
	(
		trap '' INT TERM HUP PIPE
		local bk out rc=0
		# (without a whole copy nothing is changed: it's what is put back)
		bk=$(mktemp -d) || exit 1
		cp -p "$conf" "$bk/conf" && { [[ ! -f "$held" ]] || cp -p "$held" "$bk/held"; } || { rm -rf "${bk:?}"; echo "couldn't keep a copy of $conf (is the disk full?); nothing was changed" >&2; exit 1; }
		if ! out=$(link_users "$@"); then rc=1
		elif [[ "$out" == changed ]] && ! $restart; then
			cp -p "$bk/conf" "$conf"
			if [[ -f "$bk/held" ]]; then cp -p "$bk/held" "$held"; else rm -f "${held:?}"; fi
			$restart || true
			echo "its users are back as they were" >&2; rc=1
		fi
		rm -f "${bk:?}/conf" "${bk:?}/held"; rmdir "$bk"; exit $rc
	)
}
# AmneziaWG's peers: public key <TAB> name. awg_table 2: those of its stronger disguise
awg_table() {
	local f="$ADDON_DIR/amneziawg/config${1:-}.json"
	[[ ! -f "$f" ]] || python3 -I -c 'import json, sys
for u in json.load(open(sys.argv[1]))["users"]: print(u["public"] + "\t" + u["name"])' "$f"
}
# awg_seen: when each device was last there on either of AmneziaWG's interfaces, kept in its folder ("1|2 name epoch"),
# as an interface forgets it when it starts again. Who isn't on it any more is forgotten
awg_seen() {
	local d="$ADDON_DIR/amneziawg" f
	[[ -f "$d/config.json" ]] || return 0
	f=$(mktemp "$d/seen.XXXXXX") || return 1
	awk -F'\t' -v OFS='\t' 'f=="t" { nm[s, $1]=$2; is[s, $2]=1; next } f=="d" { if (NF>=8 && ((s, $1) in nm) && $5+0 > at[s, nm[s, $1]]+0) at[s, nm[s, $1]]=$5; next }
		NF==3 && (($1, $2) in is) && $3+0 > at[$1, $2]+0 { at[$1, $2]=$3 }
		END { for (k in at) { split(k, p, SUBSEP); print p[1], p[2], at[k] } }' \
		f=t s=1 <(awg_table) s=2 <(awg_table 2) f=d s=1 <(awg show awg0 dump 2>/dev/null) s=2 <(awg show awg1 dump 2>/dev/null) f=s <(cat "$d/seen" 2>/dev/null) > "$f" \
		&& mv "$f" "$d/seen" || { rm -f "${f:?}"; return 1; }
}
# packages that only some of the tools need, when they need them
pkg() { # pkg COMMAND PACKAGE
	command -v "$1" >/dev/null && return 0
	pkg_install "$2" 2>/dev/null && command -v "$1" >/dev/null && return 0
	if command -v apt-get >/dev/null; then apt-get update -qq >/dev/null 2>&1 9>&- || true; fi
	pkg_install "$2" && command -v "$1" >/dev/null
}
need_unbound() {
	command -v unbound >/dev/null && return 0
	# (the package starts a resolver of its own at once, which could take over this server's DNS: held back while it's
	# installed, and off after that. Ours has its own unit and settings)
	local rc=0
	systemctl mask unbound.service unbound-resolvconf.service >/dev/null 2>&1 || true
	pkg unbound unbound || rc=$?
	systemctl unmask unbound.service unbound-resolvconf.service >/dev/null 2>&1 || true
	systemctl disable unbound.service unbound-resolvconf.service >/dev/null 2>&1 || true
	return $rc
}
# every suspended device
held_names() {
	local f
	for f in "$REALITY_HELD" "$ADDON_DIR"/*.held; do
		[[ ! -s "$f" ]] || python3 -c 'import json, sys; print("\n".join(json.load(open(sys.argv[1]))))' "$f"
	done | sort -u
}

# nonlocal_on FILE / nonlocal_off FILE: let a service bind a VPN address that isn't up yet at boot.
# The value from before the first add-on is kept, and put back when the last one using it goes.
nonlocal_on() {
	mkdir -p "$ADDON_DIR"
	[[ -f "$ADDON_DIR/.nonlocal-before" ]] || sysctl -n net.ipv4.ip_nonlocal_bind > "$ADDON_DIR/.nonlocal-before"
	printf 'net.ipv4.ip_nonlocal_bind = 1\n' > "$1"; sysctl -q -p "$1"
}
nonlocal_off() {
	rm -f "$1"
	[[ -e /etc/sysctl.d/99-vpn-sync-adguard.conf || -e /etc/sysctl.d/99-vpn-sync-netdata.conf ]] && return 0
	local v; v=$(cat "$ADDON_DIR/.nonlocal-before" 2>/dev/null || echo 0)
	sysctl -q -w net.ipv4.ip_nonlocal_bind="$v" || true
	rm -f "$ADDON_DIR/.nonlocal-before"
}
