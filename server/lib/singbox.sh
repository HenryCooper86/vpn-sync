# shellcheck shell=bash
# sing-box, the engine behind the catalog's Hysteria2, Shadowsocks 2022 and TUIC add-ons. Sourced
# by their scripts (after common.sh). Each add-on runs its own sing-box (vpnsync-<id>.service,
# as nobody) with its config in /etc/vpn-sync/addons/<id>/config.json; one user per device. Suspended
# users are kept in /etc/vpn-sync/addons/<id>.held.
SB_BIN=/usr/local/bin/sing-box
SB_OURS="$ADDON_DIR/.sing-box"          # there when this installed the binary

sb_dir() { echo "$ADDON_DIR/${1:?}"; }
sb_held() { echo "$ADDON_DIR/${1:?}.held"; }

# sb_download DIR: SagerNet/sing-box's newest release (checked against GitHub's SHA-256) as DIR/sing-box.
# Prints the tag.
sb_download() {
	local arch tag f
	case "$(uname -m)" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) echo "unsupported CPU $(uname -m)" >&2; return 1 ;; esac
	tag=$(gh_download SagerNet/sing-box "sing-box-[0-9.]+-linux-$arch\.tar\.gz" "$1/sb.tgz") || return 1
	mkdir "$1/sb" && tar xzf "$1/sb.tgz" -C "$1/sb" && f=$(find "$1/sb" -type f -name sing-box -print -quit) && [[ -n "$f" ]] && mv "$f" "$1/sing-box" \
		|| { echo "couldn't unpack sing-box $tag" >&2; return 1; }
	echo "$tag"
}
sb_install() {
	[[ -x "$SB_BIN" ]] && return 0
	local tmp tag
	tmp=$(mktemp -d)
	tag=$(sb_download "$tmp") && install -m 755 "$tmp/sing-box" "$SB_BIN" || { rm -rf "$tmp"; return 1; }
	mkdir -p "$ADDON_DIR"; touch "$SB_OURS"
	upkeep_put $'UPDATE\tsing-box' || true          # (said about an earlier one)
	rm -rf "$tmp"
	echo "installed sing-box $tag"
}

# a binary from before SB_OURS was kept: it's ours when no package has it, an add-on of ours runs it, and it
# was written in the 15 minutes before that add-on was registered
sb_adopt() {
	local f id at bin
	[[ ! -f "$SB_OURS" && -x "$SB_BIN" ]] || return 0
	if command -v dpkg >/dev/null && dpkg -S "$SB_BIN" >/dev/null 2>&1; then return 0; fi
	if command -v rpm >/dev/null && rpm -qf "$SB_BIN" >/dev/null 2>&1; then return 0; fi
	bin=$(stat -c %Y "$SB_BIN")
	for f in "$ADDON_DIR"/*.conf; do
		id=${f##*/}; id=${id%.conf}
		[[ -f "$f" ]] && grep -qsF "ExecStart=$SB_BIN " "/etc/systemd/system/vpnsync-$id.service" || continue
		at=$(date -d "$(addon_get "$id" INSTALLED)" +%s 2>/dev/null) || continue
		if (( at >= bin && at - bin <= 900 )); then touch "$SB_OURS"; return 0; fi
	done
	return 0
}

# a self-signed certificate for the QUIC add-ons: no authority knows it, so their links say to skip that check
sb_cert() { # sb_cert ID SNI
	local d; d=$(sb_dir "$1")
	openssl ecparam -genkey -name prime256v1 -out "$d/key.pem" 2>/dev/null
	openssl req -new -x509 -days 3650 -key "$d/key.pem" -out "$d/cert.pem" -subj "/CN=$2" >/dev/null 2>&1
	chmod 640 "$d/key.pem" "$d/cert.pem"
}
# sb_pin ID: what that certificate is known by, the SHA-256 of the certificate itself. The links carry it, so an
# app that can hold a server to it (Hysteria's own, Clash Meta's fingerprint) takes no other server for this one;
# an app that can't goes on as before. Nothing when there's no certificate to read.
sb_pin() {
	local d; d=$(openssl x509 -in "$(sb_dir "$1")/cert.pem" -outform DER 2>/dev/null | sha256sum | cut -d' ' -f1)
	[[ "$d" == e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 ]] || echo "$d"          # (that one is of nothing)
}

sb_unit() { # sb_unit ID
	cat > "/etc/systemd/system/vpnsync-$1.service" <<EOF
[Unit]
Description=$1 (sing-box, set up by vpn-sync)
After=network-online.target
Wants=network-online.target
[Service]
User=nobody
Group=$(nobody_group)
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ExecStart=$SB_BIN run -c $(sb_dir "$1")/config.json
Restart=on-failure
LimitNOFILE=1000000
[Install]
WantedBy=multi-user.target
EOF
	systemctl daemon-reload
}

# sb_api ID on|off: sing-box's API in the add-on's config or not (sb_api_edit), as this sing-box checks it. Prints
# "changed" when it was. Fails, and leaves it as it was, with a sing-box that doesn't have the API (before 1.14)
sb_api() {
	local c r; c="$(sb_dir "$1")/config.json"
	r=$(sb_api_edit "$c" "$2" "$c.new") || { rm -f "$c.new"; return 1; }
	[[ "$r" != same ]] || return 0
	if ! "$SB_BIN" check -c "$c.new" >/dev/null 2>&1; then rm -f "$c.new"; return 1; fi
	mv -f "$c.new" "$c"
	echo changed
}

# sb_dns ID IP|off: the DNS server the add-on asks (vpn-privacy's resolver, or AdGuard Home), or the system's own again. One
# that's running starts again with it. A sing-box from before 1.12 doesn't take it and needs none: it asks as other programs do
SB_NO_DNS=/run/vpn-sync-sing-box-dns          # .ID: that add-on's sing-box was asked and doesn't take what is in there
sb_dns() {
	local c port no="$SB_NO_DNS.$1"; c="$(sb_dir "$1")/config.json"
	if [[ "$2" == off ]]; then grep -q '"vpnsync-dns"' "$c" || return 0
	elif grep -q '"vpnsync-dns"' "$c" && grep -qF "\"server\": \"$2\"" "$c"; then return 0
	fi
	# (one that didn't start again with it is tried again after an hour)
	if [[ "$2" != off && ( "$(cat "$no" 2>/dev/null)" == "$2" || ( "$(cat "$no" 2>/dev/null)" == "later $2" && -n "$(find "$no" -mmin -60)" ) ) && ! "$SB_BIN" -nt "$no" && ! "$c" -nt "$no" ]]; then return 0; fi
	python3 -I - "$c" "$2" <<'PY' || { rm -f "$c.new"; return 1; }
import json, os, sys
path, ip = sys.argv[1:3]
c = json.load(open(path)); r = c.get("route") or {}
c.pop("dns", None); r.pop("default_domain_resolver", None)
if ip != "off":
    c["dns"] = {"servers": [{"type": "udp", "tag": "vpnsync-dns", "server": ip}]}
    r["default_domain_resolver"] = "vpnsync-dns"
if r: c["route"] = r
else: c.pop("route", None)
st = os.stat(path)
fd = os.open(path + ".new", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.fchown(fd, st.st_uid, st.st_gid); os.fchmod(fd, st.st_mode & 0o777)
with os.fdopen(fd, "w") as f: json.dump(c, f, indent=2)
PY
	if ! "$SB_BIN" check -c "$c.new" >/dev/null 2>&1; then rm -f "$c.new"; echo "$2" > "$no"; return 0; fi
	cp -p "$c" "$c.was"; mv -f "$c.new" "$c"
	if systemctl is-active -q "vpnsync-$1.service"; then
		port=$(python3 -I -c 'import json, sys; i = json.load(open(sys.argv[1]))["inbounds"][0]; print("tcp" if i["type"] == "shadowsocks" else "udp", i["listen_port"])' "$c")
		if ! sb_restart "$1" "${port% *}" "${port#* }" >/dev/null; then
			# (the address goes away, so what doesn't name it is right in any case; systemd goes on starting it)
			if [[ "$2" == off ]]; then rm -f "$c.was"; return 1; fi
			mv -f "$c.was" "$c"; sb_restart "$1" "${port% *}" "${port#* }" >/dev/null || true; echo "later $2" > "$no"; return 1          # (not again every minute)
		fi
	fi
	rm -f "$c.was"
}

# files readable by the service (nobody and its group) and nobody else
sb_perms() { local d; d=$(sb_dir "$1"); chgrp -R "$(nobody_group)" "$d"; chmod 750 "$d"; chmod 640 "$d"/*; }

sb_again() { # sb_again ID PROTO PORT: the same for one that runs or failed. One that was stopped stays so, and reads it when it starts
	[[ "$(systemctl is-active "vpnsync-$1.service" 2>/dev/null)" != inactive ]] || { "$SB_BIN" check -c "$(sb_dir "$1")/config.json"; return; }
	sb_restart "$@"
}
sb_restart() { # sb_restart ID PROTO PORT
	"$SB_BIN" check -c "$(sb_dir "$1")/config.json" || { echo "sing-box says the config is wrong" >&2; return 1; }
	systemctl enable "vpnsync-$1.service" >/dev/null 2>&1
	systemctl reset-failed "vpnsync-$1.service" 2>/dev/null || true      # several restarts in a row aren't a crash loop
	systemctl restart "vpnsync-$1.service" && wait_listening "$2" "$3" && return 0
	journalctl -u "vpnsync-$1" -n 5 --no-pager >&2 || true
	echo "$1 isn't listening on ${2^^} $3" >&2; return 1
}

sb_remove() { # sb_remove ID
	systemctl disable --now "vpnsync-$1.service" >/dev/null 2>&1 || true
	fw_close "$1"
	rm -f "/etc/systemd/system/vpnsync-${1:?}.service" "$(sb_held "$1")"; systemctl daemon-reload
	rm -rf "${ADDON_DIR:?}/${1:?}"
	# the binary goes with the last sing-box add-on
	if [[ -f "$SB_OURS" ]] && ! grep -qsF "ExecStart=$SB_BIN " /etc/systemd/system/vpnsync-*.service; then rm -f "$SB_BIN" "$SB_OURS"; fi
}

# sb_users ID add|remove|suspend|unsuspend|list NAME...: the inbound's users (link_users). New users get
# credentials from the add-on's SB_NEW_USER.
sb_users() { local id="$1" op="$2"; shift 2; link_users "$(sb_dir "$id")/config.json" "$(sb_held "$id")" singbox "${SB_NEW_USER:-}" "$op" "$@"; }

# sb_links ID [NAME...]: writes each user's link with sb_link (a function of the add-on: prints
# the link for one user JSON on stdin); without names, all of them, and drops links of gone users
sb_links() {
	local id="$1"; shift
	local ip; ip=$(profile_host)
	local u n f all have=""
	all=$(sb_users "$id" list) || return 1
	while IFS= read -r u; do
		[[ -n "$u" ]] || continue
		n=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["name"])' "$u")
		have+="$n"$'\n'
		[[ $# -eq 0 || " $* " == *" $n "* ]] || continue
		link_write "$id" "$n" "$(sb_link "$ip" "$u")"
	done <<< "$all"
	for f in "$LINKS_DIR/$id"/*.txt; do
		[[ -f "$f" ]] || continue
		n=$(basename "$f" .txt)
		has_line "$n" "$have" || sb_drop "$id" "$n"
	done
}
sb_drop() { rm -f "${LINKS_DIR:?}/${1:?}/${2:?}.txt" "${LINKS_DIR:?}/${1:?}/${2:?}-qr.png"; }

# the common actions, for an add-on script that defines ID, NAME, PROTO, PORT, sb_config and sb_link
sb_main() {
	local action="${1:-}"; shift || true
	case "$action" in
		install)
			[[ $# -ge 2 ]] && PORT="$2"
			sb_install
			mkdir -p "$(sb_dir "$ID")"; chmod 700 "$(sb_dir "$ID")"
			( umask 077; sb_config > "$(sb_dir "$ID")/config.json" )
			sb_users "$ID" remove >/dev/null          # (no devices yet, and nobody let in)
			if [[ -f "$COUNT_ON" ]]; then sb_api "$ID" on >/dev/null || echo "! its data isn't counted: this sing-box is older than 1.14" >&2; fi
			sb_perms "$ID"; sb_unit "$ID"
			if ! sb_restart "$ID" "$PROTO" "$PORT"; then sb_remove "$ID"; return 1; fi
			fw_open "$ID" "$(sb_ports)" || echo "! couldn't open $(sb_ports) in this server's firewall" >&2
			[[ ! -f /etc/vpn-sync/privacy.nft || ! -x /usr/local/sbin/vpn-privacy ]] || /usr/local/sbin/vpn-privacy sync || true      # (which DNS server it asks)
			echo "$NAME listens on ${PROTO^^} $PORT"
			echo "PORTS=$(sb_ports)"
			;;
		uninstall) sb_remove "$ID"; echo "$NAME removed" ;;
		users)
			local op="$1" n port; shift
			port=$(sb_ports)          # "udp 8444", or "tcp 8388 udp 8388"
			change_users "sb_again $ID ${port%% *} ${port##* }" "$(sb_dir "$ID")/config.json" "$(sb_held "$ID")" singbox "$SB_NEW_USER" "$op" "$@" || return 1
			case "$op" in
				add) sb_links "$ID" "$@" ;;
				remove) for n in "$@"; do sb_drop "$ID" "$n"; done ;;
			esac
			;;
		profiles) sb_links "$ID" ;;
		info) echo "PORTS=$(sb_ports)" ;;
		count)
			# sing-box's API on or off (vpn-addon count). One that's running starts again with it, and goes back as it
			# was when it doesn't; a stopped one stays stopped
			local c r port; c="$(sb_dir "$ID")/config.json"
			[[ "${1:-}" =~ ^(on|off)$ && -f "$c" ]] || { echo "usage: $0 count on|off" >&2; return 64; }
			cp -p "$c" "$c.was"
			if ! r=$(sb_api "$ID" "$1"); then
				rm -f "$c.was"; echo "$NAME can't count each device's data: its sing-box is older than 1.14" >&2; return 1
			fi
			if [[ "$r" == changed ]] && systemctl is-active -q "vpnsync-$ID.service"; then
				port=$(sb_ports)
				if ! sb_restart "$ID" "${port%% *}" "${port##* }"; then
					mv -f "$c.was" "$c"; sb_restart "$ID" "${port%% *}" "${port##* }" || true
					echo "$NAME is as it was" >&2; return 1
				fi
			fi
			rm -f "$c.was"
			;;
		*) echo "usage: $0 meta | install [proto port] | uninstall | users add|remove|suspend|unsuspend NAME... | profiles | info | count on|off" >&2; return 64 ;;
	esac
}
