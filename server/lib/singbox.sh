# sing-box, the engine behind the catalog's Hysteria2, Shadowsocks 2022 and TUIC add-ons. Sourced
# by their scripts (after common.sh). Each add-on runs its own sing-box (vpnsync-<id>.service,
# as nobody) with its config in /etc/vpn-sync/addons/<id>/config.json; one user per device.
SB_BIN=/usr/local/bin/sing-box

sb_dir() { echo "$ADDON_DIR/$1"; }

# the binary, from SagerNet/sing-box's newest release (checked against GitHub's SHA-256)
sb_install() {
	[[ -x "$SB_BIN" ]] && return 0
	local arch tmp tag
	case "$(uname -m)" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) echo "unsupported CPU $(uname -m)" >&2; return 1 ;; esac
	tmp=$(mktemp -d)
	tag=$(gh_download SagerNet/sing-box "sing-box-[0-9.]+-linux-$arch\.tar\.gz" "$tmp/sb.tgz") || { rm -rf "$tmp"; return 1; }
	tar xzf "$tmp/sb.tgz" -C "$tmp"
	install -m 755 "$(find "$tmp" -type f -name sing-box | head -1)" "$SB_BIN"
	rm -rf "$tmp"
	echo "installed sing-box $tag"
}

# a self-signed certificate for the QUIC add-ons (clients skip the check and pin nothing else)
sb_cert() { # sb_cert ID SNI
	local d; d=$(sb_dir "$1")
	openssl ecparam -genkey -name prime256v1 -out "$d/key.pem" 2>/dev/null
	openssl req -new -x509 -days 3650 -key "$d/key.pem" -out "$d/cert.pem" -subj "/CN=$2" >/dev/null 2>&1
	chmod 640 "$d/key.pem" "$d/cert.pem"
}

sb_unit() { # sb_unit ID
	cat > "/etc/systemd/system/vpnsync-$1.service" <<EOF
[Unit]
Description=$1 (sing-box, set up by vpn-sync)
After=network-online.target
Wants=network-online.target
[Service]
User=nobody
Group=nogroup
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=$SB_BIN run -c $(sb_dir "$1")/config.json
Restart=on-failure
LimitNOFILE=1000000
[Install]
WantedBy=multi-user.target
EOF
	systemctl daemon-reload
}

# files readable by the service (nobody, group nogroup) and nobody else
sb_perms() { local d; d=$(sb_dir "$1"); chgrp -R nogroup "$d" 2>/dev/null || chgrp -R nobody "$d"; chmod 750 "$d"; chmod 640 "$d"/*; }

sb_restart() { # sb_restart ID PROTO PORT
	"$SB_BIN" check -c "$(sb_dir "$1")/config.json" || { echo "sing-box says the config is wrong" >&2; return 1; }
	systemctl enable "vpnsync-$1.service" >/dev/null 2>&1
	systemctl restart "vpnsync-$1.service"
	local f; [[ $2 == tcp ]] && f=-Hltn || f=-Hlun
	for _ in 1 2 3 4 5 6 7 8; do ss $f "sport = :$3" | grep -q . && return 0; sleep 1; done
	journalctl -u "vpnsync-$1" -n 5 --no-pager >&2 || true
	echo "$1 isn't listening on ${2^^} $3" >&2; return 1
}

sb_remove() { # sb_remove ID
	systemctl disable --now "vpnsync-$1.service" >/dev/null 2>&1 || true
	rm -f "/etc/systemd/system/vpnsync-$1.service"; systemctl daemon-reload
	rm -rf "$(sb_dir "$1")"
	# the binary goes with the last sing-box add-on
	ls /etc/systemd/system/vpnsync-*.service >/dev/null 2>&1 || rm -f "$SB_BIN"
}

# sb_users ID add|remove|list NAME...: edits the inbound's users. New users get credentials from
# the add-on's sb_new_user (python expression for one user, with n = the name).
sb_users() {
	local id="$1" op="$2"; shift 2
	python3 - "$(sb_dir "$id")/config.json" "$op" "${SB_NEW_USER:-}" "$@" <<'PY'
import json, os, sys, uuid, base64, secrets
path, op, gen, names = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
c = json.load(open(path)); inb = c["inbounds"][0]; users = inb.setdefault("users", [])
have = {u["name"] for u in users}
if op == "add":
    for n in names:
        if n not in have: users.append(eval(gen, {"uuid": uuid, "base64": base64, "secrets": secrets, "n": n}))
elif op == "remove":
    inb["users"] = [u for u in users if u["name"] not in names]
elif op == "list":
    for u in users: print(json.dumps(u))
    sys.exit()
st = os.stat(path); tmp = path + ".new"
with open(tmp, "w") as f: json.dump(c, f, indent=2)
os.chmod(tmp, 0o640); os.chown(tmp, st.st_uid, st.st_gid); os.replace(tmp, path)
PY
}

# sb_links ID [NAME...]: writes each user's link with sb_link (a function of the add-on: prints
# the link for one user JSON on stdin); without names, all of them, and drops links of gone users
sb_links() {
	local id="$1"; shift
	local ip; ip=$(public_ipv4)
	local u n
	while IFS= read -r u; do
		n=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["name"])' "$u")
		[[ $# -eq 0 ]] || printf '%s\n' "$@" | grep -qx "$n" || continue
		link_write "$id" "$n" "$(sb_link "$ip" "$u")"
	done < <(sb_users "$id" list)
	local f
	for f in "$LINKS_DIR/$id"/*.txt; do
		[[ -f "$f" ]] || continue
		n=$(basename "$f" .txt)
		sb_users "$id" list | grep -q "\"name\": \"$n\"" || rm -f "$f" "$LINKS_DIR/$id/$n-qr.png"
	done
}

# the common actions, for an add-on script that defines ID, NAME, PROTO, PORT, sb_config and sb_link
sb_main() {
	local action="${1:-}"; shift || true
	case "$action" in
		install)
			[[ $# -ge 2 ]] && PORT="$2"
			sb_install
			mkdir -p "$(sb_dir "$ID")"
			sb_config > "$(sb_dir "$ID")/config.json"
			sb_perms "$ID"; sb_unit "$ID"
			if ! sb_restart "$ID" "$PROTO" "$PORT"; then sb_remove "$ID"; return 1; fi
			echo "$NAME listens on ${PROTO^^} $PORT"
			echo "PORTS=$(sb_ports)"
			;;
		uninstall) sb_remove "$ID"; echo "$NAME removed" ;;
		users)
			local op="$1"; shift
			sb_users "$ID" "$op" "$@"; sb_perms "$ID"
			systemctl restart "vpnsync-$ID.service"
			if [[ $op == add ]]; then sb_links "$ID" "$@"; else for n in "$@"; do rm -f "$LINKS_DIR/$ID/$n.txt" "$LINKS_DIR/$ID/$n-qr.png"; done; fi
			;;
		profiles) sb_links "$ID" ;;
		info) echo "PORTS=$(sb_ports)" ;;
		*) echo "usage: $0 meta | install [proto port] | uninstall | users add|remove NAME... | profiles | info" >&2; return 64 ;;
	esac
}
