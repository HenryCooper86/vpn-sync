# Shared settings for the vpn-sync server tools. Sourced, not executed.
# Layout is described by /etc/vpn-sync.conf (written by install.sh):
#   OVPN_DIR    folder holding openvpn-install.sh and the .ovpn client profiles
#   WG_DIR      folder holding wireguard-install.sh and the .conf client profiles
#   IKEV2_DIR   folder holding the IKEv2 client profiles (.mobileconfig, .sswan, .p12)
#   DNS_CHOICE  DNS menu answer used for new clients (3 = 1.1.1.1)
VPN_SYNC_CONF=${VPN_SYNC_CONF:-/etc/vpn-sync.conf}
# shellcheck disable=SC1090
[[ -f "$VPN_SYNC_CONF" ]] && . "$VPN_SYNC_CONF"
OVPN_DIR=${OVPN_DIR:-/root/vpn-setup}
WG_DIR=${WG_DIR:-/root/vpn-setup}
IKEV2_DIR=${IKEV2_DIR:-/root/vpn-setup/ikev2}
DNS_CHOICE=${DNS_CHOICE:-3}
LIB_DIR=${LIB_DIR:-/usr/local/lib/vpn-sync}
BACKUP_DIR=${BACKUP_DIR:-/root/vpn-sync-backups}
OVPN_SERVER_CONF=${OVPN_SERVER_CONF:-/etc/openvpn/server/server.conf}
# the second OpenVPN listener (vpn-openvpn-fallback): same certificates, another port
OVPN_FALLBACK_CONF=${OVPN_FALLBACK_CONF:-$(dirname "$OVPN_SERVER_CONF")/server-b.conf}
OVPN_TEMPLATE=${OVPN_TEMPLATE:-/etc/openvpn/server/client-common.txt}
OVPN_PKI=${OVPN_PKI:-/etc/openvpn/server/easy-rsa/pki}
WG_CONF=${WG_CONF:-/etc/wireguard/wg0.conf}
# IPsec/IKEv2 from hwdsl2's setup-ipsec-vpn (Libreswan; certificates in the NSS database)
IKEV2_CONF=${IKEV2_CONF:-/etc/ipsec.d/ikev2.conf}
IKEV2_HELPER=${IKEV2_HELPER:-/opt/src/ikev2.sh}
IPSEC_DB=${IPSEC_DB:-sql:/etc/ipsec.d}
NAME_RE='^[A-Za-z0-9_-]{1,15}$'

have_openvpn()   { [[ -f "$OVPN_SERVER_CONF" && -f "$OVPN_DIR/openvpn-install.sh" ]]; }
have_wireguard() { [[ -f "$WG_CONF" && -f "$WG_DIR/wireguard-install.sh" ]]; }
have_ikev2()     { [[ -f "$IKEV2_CONF" && -f "$IKEV2_HELPER" ]]; }

# Client profile lists (skip backups and server configs)
ovpn_profiles() { local f; for f in "$OVPN_DIR"/*.ovpn; do [[ -f "$f" ]] && grep -q '^remote ' "$f" && echo "$f"; done; }
wg_profiles()   { local f; for f in "$WG_DIR"/*.conf; do [[ -f "$f" ]] && grep -q '^\[Peer\]' "$f" && grep -q '^Endpoint' "$f" && echo "$f"; done; }
# VLESS + Reality (vpn-reality): Xray's config and one vless:// link per device
XRAY_CONF=${XRAY_CONF:-/usr/local/etc/xray/config.json}
REALITY_DIR=${REALITY_DIR:-$OVPN_DIR/reality}
have_reality() { [[ -f "$XRAY_CONF" ]] && grep -q '"reality"' "$XRAY_CONF"; }
reality_profiles() { local f; for f in "$REALITY_DIR"/*.txt; do [[ -s "$f" ]] && echo "$f"; done; }
ikev2_profiles() { local f; for f in "$IKEV2_DIR"/*.mobileconfig; do [[ -s "$f" ]] && echo "$f"; done; }

# ---- IKEv2 clients (hwdsl2's ikev2.sh helper)

# ikev2_has_client NAME: a client certificate with that name is in the IPsec database
ikev2_has_client() { certutil -L -d "$IPSEC_DB" -n "$1" >/dev/null 2>&1; }

# ikev2_helper ARGS...: run the helper so it writes client files to /root, not to the home
# of the user who ran sudo (it uses SUDO_USER's home when that is set)
ikev2_helper() { env -u SUDO_USER HOME=/root bash "$IKEV2_HELPER" "$@"; }

# ikev2_collect NAME: move NAME's exported files from /root into IKEV2_DIR (0600)
ikev2_collect() {
	local n="$1" ext
	install -d -m 700 "$IKEV2_DIR"
	for ext in mobileconfig sswan p12; do
		if [[ -f "/root/$n.$ext" ]]; then mv -f "/root/$n.$ext" "$IKEV2_DIR/$n.$ext"; chmod 600 "$IKEV2_DIR/$n.$ext"; fi
	done
	rm -f "/root/$n-README.txt"
	[[ -s "$IKEV2_DIR/$n.mobileconfig" ]]
}

# ikev2_sas: one line per connected IKEv2 tunnel (tab separated):
#   <name> <real ip> <vpn ip> <bytes rx> <bytes tx> <added epoch> <all vpn ips, comma separated>
#   <the device's own port|->
# (a device can lease an IPv4 and an IPv6 address; pausing blocks both)
# from "ipsec trafficstatus" lines like
#   #3: "ikev2-cp"[1] 203.0.113.5, type=ESP, add_time=1700000000, inBytes=10, outBytes=20,
#       maxBytes=2^63B, id='CN=phone, O=IKEv2 VPN', lease=192.168.43.10/32,fddd:500:500:500::1000/128
# (rx = from the device, tx = to it, as for OpenVPN and WireGuard). The device's port comes from
# "ipsec showstates" (#2: "ikev2-cp"[1] 203.0.113.5:4500 established IKE SA; …), by connection instance.
ikev2_sas() {
	have_ikev2 && command -v ipsec >/dev/null || return 0
	# both fail while IKEv2 is stopped: that's no tunnels, not an error
	{ { ipsec showstates 2>/dev/null || true; } | sed 's/^/STATE /'; ipsec trafficstatus 2>/dev/null || true; } | awk -v q="'" '
		function val(key,  r) { r = key "=[^, " q "]+"; if (match($0, r)) return substr($0, RSTART + length(key) + 1, RLENGTH - length(key) - 1); return "" }
		function inst(  r) { if (match($0, /"ikev2-cp"\[[0-9]+\]/)) return substr($0, RSTART, RLENGTH); return "" }
		/^STATE / { k = inst(); if (k != "" && !(k in port) && match($0, /\] [^ ]+:[0-9]+ /)) {
				a = substr($0, RSTART, RLENGTH - 1); sub(/.*:/, "", a); port[k] = a }
			next }
		/ikev2-cp/ {
			name = val("CN"); if (name == "") next
			ip = ""; if (match($0, /\][ ]+[0-9A-Fa-f.:]+,/)) { ip = substr($0, RSTART + 1, RLENGTH - 2); gsub(/ /, "", ip) }
			all = ""; lease = ""
			if (match($0, /lease=[0-9A-Fa-f.:\/,]+/)) {
				k = split(substr($0, RSTART + 6, RLENGTH - 6), L, ",")
				for (i = 1; i <= k; i++) { a = L[i]; sub(/\/.*/, "", a); if (a == "") continue
					all = all (all == "" ? "" : ",") a; if (lease == "" && a ~ /\./) lease = a }
				if (lease == "") lease = L[1]; sub(/\/.*/, "", lease)
			}
			k = inst(); p = (k in port) ? port[k] : "-"
			printf "%s\t%s\t%s\t%.0f\t%.0f\t%.0f\t%s\t%s\n", name, (ip == "" ? "-" : ip), (lease == "" ? "-" : lease), val("inBytes"), val("outBytes"), val("add_time"), (all == "" ? "-" : all), p
		}'
}

ensure_backup_dir() { mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"; }
require_root() { [[ $EUID -eq 0 ]] || { echo "must run as root" >&2; exit 77; }; }

# ---- add-ons (vpn-addon): extra VPNs and services from the catalog or a custom script
# /etc/vpn-sync/addons/<id>.conf holds ID NAME KIND (vpn|service) SOURCE (catalog|custom)
# UNITS (systemd units) PORTS ("udp 8444 tcp 8388") LINKS (1: a link per device in LINKS_DIR/<id>)
ADDON_DIR=${ADDON_DIR:-/etc/vpn-sync/addons}
ADDON_LIB=${ADDON_LIB:-$LIB_DIR/addons}
CUSTOM_LIB=${CUSTOM_LIB:-$LIB_DIR/custom}
LINKS_DIR=${LINKS_DIR:-$OVPN_DIR/addons}
ADDON_ID_RE='^[a-z][a-z0-9-]{1,23}$'

addon_ids() { local f; for f in "$ADDON_DIR"/*.conf; do [[ -f "$f" ]] && basename "$f" .conf; done; }
addon_get() { # addon_get ID KEY
	[[ -f "$ADDON_DIR/$1.conf" ]] || return 1
	awk -F= -v k="$2" '$1==k { sub(/^[^=]*=/, ""); gsub(/^"|"$/, ""); print; exit }' "$ADDON_DIR/$1.conf"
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
	  wg_profiles | sed 's#.*/##; s#\.conf$##'
	  ikev2_profiles | sed 's#.*/##; s#\.mobileconfig$##'; } | sort -u | grep -E "$NAME_RE" || true
}

# the server's public IPv4 (as vpn-endpoint-sync last saw it)
public_ipv4() {
	local ip; ip=$(cat /var/lib/vpn-sync/endpoint 2>/dev/null || true)
	[[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || ip=$(/usr/local/sbin/vpn-endpoint-sync --print-ip | sed -n 's/^ENDPOINT=//p')
	echo "$ip"
}

# gh_download REPO ASSET_REGEX OUT: the newest release's asset whose name matches, checked
# against the SHA-256 GitHub records for it (or a checksum file in the release). Prints the tag.
gh_download() {
	local repo="$1" re="$2" out="$3" rel
	rel=$(mktemp)
	curl -fsSL -m 20 -o "$rel" "https://api.github.com/repos/$repo/releases/latest" || { rm -f "$rel"; echo "couldn't ask GitHub about $repo" >&2; return 1; }
	python3 - "$re" "$out" "$rel" <<'PY' || { rm -f "$rel"; return 1; }
import json, re, sys, hashlib, urllib.request
pat, out, rel = sys.argv[1], sys.argv[2], json.load(open(sys.argv[3]))
assets = rel.get("assets", [])
a = next((x for x in assets if re.fullmatch(pat, x["name"])), None)
if not a: sys.exit("no release asset matching " + pat)
def get(url):
    with urllib.request.urlopen(url, timeout=180) as r: return r.read()
data = get(a["browser_download_url"])
have = hashlib.sha256(data).hexdigest()
want = (a.get("digest") or "").removeprefix("sha256:")
if not want:
    for c in assets:
        n = c["name"].lower()
        if n in (a["name"].lower() + ".sha256", a["name"].lower() + ".sha256sum", a["name"].lower() + ".dgst") \
           or "sha256" in n or "checksum" in n:
            text = get(c["browser_download_url"]).decode("utf-8", "replace")
            for line in text.splitlines():
                if a["name"] in line or len(text.split()) <= 2:
                    m = re.search(r"\b[0-9a-fA-F]{64}\b", line)
                    if m: want = m.group(0).lower(); break
        if want: break
if not want: sys.exit("GitHub has no checksum for " + a["name"] + "; not installing it")
if want != have: sys.exit("checksum mismatch for " + a["name"])
open(out, "wb").write(data)
print(rel["tag_name"])
PY
	rm -f "$rel"
}

# links for one device: link_write ID NAME URL (writes LINKS_DIR/ID/NAME.txt and a QR code)
link_write() {
	local d="$LINKS_DIR/$1"
	mkdir -p "$d"; chmod 700 "$LINKS_DIR" "$d"
	printf '%s\n' "$3" > "$d/$2.txt"; chmod 600 "$d/$2.txt"
	if command -v qrencode >/dev/null; then qrencode -t PNG -s 8 -o "$d/$2-qr.png" < "$d/$2.txt" && chmod 600 "$d/$2-qr.png"; fi
}
link_files() { local f; for f in "$LINKS_DIR"/*/*.txt; do [[ -s "$f" ]] && echo "$f"; done; }

# nonlocal_on FILE / nonlocal_off FILE: let a service bind a VPN address that isn't up yet at boot.
# The value from before the first add-on is kept, and put back when the last one using it goes.
nonlocal_on() {
	mkdir -p "$ADDON_DIR"
	[[ -f "$ADDON_DIR/.nonlocal-before" ]] || sysctl -n net.ipv4.ip_nonlocal_bind > "$ADDON_DIR/.nonlocal-before"
	printf 'net.ipv4.ip_nonlocal_bind = 1\n' > "$1"; sysctl -q -p "$1"
}
nonlocal_off() {
	rm -f "$1"
	ls /etc/sysctl.d/99-vpn-sync-adguard.conf /etc/sysctl.d/99-vpn-sync-netdata.conf >/dev/null 2>&1 && return 0
	compgen -G '/etc/sysctl.d/99-vpn-sync-*' | grep -qE 'adguard|netdata' && return 0
	local v; v=$(cat "$ADDON_DIR/.nonlocal-before" 2>/dev/null || echo 0)
	sysctl -q -w net.ipv4.ip_nonlocal_bind="$v" || true
	rm -f "$ADDON_DIR/.nonlocal-before"
}
