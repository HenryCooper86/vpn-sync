#!/usr/bin/env bash
# install.sh — set up a server for vpn-sync. Run as root from the unpacked bundle.
#
# - Installs the vpn-sync tools (and expect, qrencode, python3, vnstat; curl when it's missing).
# - A server with little memory (less than 1.2 GB) and no swap gets a 1 GB swap file first, so 512 MB is enough.
# - OpenVPN / WireGuard already installed (Nyr or compatible): keeps them as they are
#   and only records where their client profiles live.
# - Not installed: installs them with Nyr's road-warrior scripts using the options below.
# - VLESS + Reality (--reality [--reality-port N], default TCP 443, or 8443 when that's taken): Xray, checked against its
#   release's SHA-256; every existing device gets a vless:// link. Never without --reality.
#
# Usage: install.sh [--public-ip IP] [--openvpn-proto tcp|udp] [--openvpn-port N]
#                   [--wireguard-port N] [--dns N] [--client NAME]
#                   [--no-openvpn] [--no-wireguard] [--reality [--reality-port N]]
#   OpenVPN is on TCP 443 unless it's told otherwise. With --reality it's on UDP 1194: Reality needs TCP 443 more
#   (Xray warns that on another port it gets the server's IP address blocked).
#   --dns: Nyr menu number: 1 system, 2 Google, 3 1.1.1.1 (default), 4 OpenDNS, 5 Quad9,
#          6 Gcore, 7 AdGuard
# Prints "SETUP_OK" as its last line on success.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

# Nyr's installers run as root, so each is one commit that was read and tried here, and is checked against its
# SHA-256 before it runs: what a server gets is what the tests ran, whatever the branch says by then. A newer one
# comes with a newer VPN Sync (tests/server/test_pins.sh says when there is one).
OVPN_URL=https://raw.githubusercontent.com/Nyr/openvpn-install/7ff931a00c37a6806bd1fa8cb61bf3369d963e94/openvpn-install.sh
OVPN_SHA256=f0eec20caf429de62fde379d0fd13a8721708cee6a14cdce69b86b1a49e509f7
WG_URL=https://raw.githubusercontent.com/Nyr/wireguard-install/775238b7f71bdb4f447179452e46eb4208a20b20/wireguard-install.sh
WG_SHA256=14b5096b31df1750ec29660f49b50ee6490dc22521ce83222a11a6853e132b51

public_ip="" ovpn_proto="" ovpn_port="" wg_port=443 dns=3 dns_set=0 client=client want_ovpn=1 want_wg=1 want_reality=0 reality_port=""
while [[ $# -gt 0 ]]; do
	case "$1" in
		--public-ip) [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 64; }; public_ip="$2"; shift ;;
		--openvpn-proto) [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 64; }; ovpn_proto="$2"; shift ;;
		--openvpn-port) [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 64; }; ovpn_port="$2"; shift ;;
		--wireguard-port) [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 64; }; wg_port="$2"; shift ;;
		--dns) [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 64; }; dns="$2"; dns_set=1; shift ;;
		--client) [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 64; }; client="$2"; shift ;;
		--no-openvpn) want_ovpn=0 ;;
		--no-wireguard) want_wg=0 ;;
		--reality) want_reality=1 ;;
		--reality-port) [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 64; }; reality_port="$2"; shift ;;
		-h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
		*) echo "unknown option: $1" >&2; exit 64 ;;
	esac
	shift
done

say() { echo "==> $*"; }
die() { echo "!! $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "must run as root"
# (a port without a protocol is TCP, as it always was; only when neither was said does Reality decide)
if [[ -z "$ovpn_proto" ]]; then
	ovpn_proto=tcp
	[[ $want_reality -eq 0 || -n "$ovpn_port" || ( -n "$reality_port" && "$reality_port" != 443 ) ]] || ovpn_proto=udp
fi
[[ "$ovpn_proto" == tcp || "$ovpn_proto" == udp ]] || die "--openvpn-proto must be tcp or udp"
if [[ -z "$ovpn_port" ]]; then
	[[ "$ovpn_proto" == udp ]] && ovpn_port=1194 || ovpn_port=443
fi
for p in "$ovpn_port" "$wg_port" ${reality_port:+"$reality_port"}; do [[ "$p" =~ ^[0-9]+$ && $p -ge 1 && $p -le 65535 ]] || die "bad port: $p"; done
[[ "$dns" =~ ^[1-7]$ ]] || die "--dns must be 1-7"
[[ "$client" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}$ ]] || die "--client: use 1-15 letters, digits, _ or - (not starting with -)"
# (a port for Reality that another program has is said before anything is installed, not after the VPNs are)
if [[ $want_reality -eq 1 && -n "$reality_port" && ! -f /usr/local/etc/xray/vpn-sync-keys ]] && command -v ss >/dev/null; then
	who=$(ss -Hltnp "sport = :$reality_port" 2>/dev/null | sed -n 's/.*(("\([^"]*\)".*/\1/p' | sort -u | head -n 1)
	[[ -z "$who" || "$who" == openvpn ]] || die "TCP $reality_port is used by $who: stop it, or choose another port for Reality"
fi

# ---- 1. tools (they need no packages to be put here)
say "Installing vpn-sync tools"
install -d -m 755 /usr/local/lib/vpn-sync
install -m 644 "$here/lib/common.sh" "$here/lib/singbox.sh" "$here"/lib/sub*.py "$here/lib/sbcount.py" "$here/lib/privacy.py" "$here/lib/home.py" "$here/lib/homebox.sh" "$here/lib/zones" /usr/local/lib/vpn-sync/
install -d -m 755 /usr/local/lib/vpn-sync/addons
install -m 755 "$here"/addons/*.sh /usr/local/lib/vpn-sync/addons/
install -m 755 "$here"/lib/*.exp /usr/local/lib/vpn-sync/
install -m 755 "$here"/bin/* /usr/local/sbin/
install -m 644 "$here"/systemd/vpn-endpoint-sync.service "$here"/systemd/vpn-endpoint-sync.timer \
	"$here"/systemd/vpn-usage.service "$here"/systemd/vpn-usage.timer "$here"/systemd/vpn-hold.service \
	"$here"/systemd/vpn-upkeep.service "$here"/systemd/vpn-upkeep.timer /etc/systemd/system/

# ---- 2. memory: a small server gets a swap file before anything heavy (the packages, the VPN installers) runs
# Only where there is no swap, and not again where its owner took it out (swap.sh keeps a note of that). Setup goes on
# without it where it can't be: a small disk, or a container.
small_server_swap() {
	local mem swap out
	read -r mem swap < <(awk '/^MemTotal:/ { m = $2 } /^SwapTotal:/ { s = $2 } END { printf "%d %d\n", m / 1000, s }' "${VPNSYNC_MEMINFO:-/proc/meminfo}" 2>/dev/null) || return 0
	# (the same limit as the apps' "little memory and no swap": 1200 MB)
	[[ "$mem" -gt 0 && "$mem" -lt 1200 && "$swap" -eq 0 && ! -e /var/lib/vpn-sync/no-swap && ! -e /etc/vpn-sync/addons/swap.conf ]] || return 0
	say "$mem MB of memory and no swap: adding a 1 GB swap file"
	if out=$(/usr/local/sbin/vpn-addon install swap 2>&1); then echo "RESULT_SWAP=added"
	else echo "! no swap file: $(grep -v '^vpn-addon: ' <<< "$out" | tail -n 1). Going on without it"; fi
}
small_server_swap

# ---- 3. packages
say "Installing helper packages (expect, qrencode, python3, vnstat)"
need=(expect python3)
# the RHEL family's curl-minimal does the job, and can't be installed next to curl
command -v curl >/dev/null || need+=(curl)
if command -v apt-get >/dev/null; then
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq
	apt-get install -y -qq "${need[@]}" qrencode vnstat >/dev/null
elif command -v dnf >/dev/null; then
	dnf install -y -q "${need[@]}" >/dev/null
	# qrencode and vnstat are in EPEL on the RHEL family; Fedora has them itself
	[[ -f /etc/fedora-release ]] || dnf install -y -q epel-release >/dev/null 2>&1 || true
	dnf install -y -q qrencode >/dev/null
	dnf install -y -q vnstat >/dev/null 2>&1 || true
else
	die "unsupported system: need apt-get or dnf (Ubuntu, Debian, AlmaLinux, Rocky, CentOS, Fedora)"
fi

# ---- 4. existing layout, if any
OVPN_DIR="" WG_DIR="" DNS_CHOICE="$dns"
# shellcheck disable=SC1091
[[ -f /etc/vpn-sync.conf ]] && . /etc/vpn-sync.conf
[[ $dns_set -eq 1 ]] && DNS_CHOICE="$dns"
find_script() { # find_script <file>: folder holding a Nyr script, if any
	local d f
	for d in /root/vpn-setup /root/openvpn-setup /root/wireguard-setup /root; do
		[[ -f "$d/$1" ]] && { echo "$d"; return 0; }
	done
	f=$(find /root /home /opt -maxdepth 3 -type f -name "$1" 2>/dev/null | head -n 1)
	[[ -n "$f" ]] && dirname "$f"
	return 0
}
fetch() { # fetch URL SHA256 FILE: FILE is only ever what the checksum says (one that's there stays until then)
	local tmp have
	tmp=$(mktemp "$3.XXXXXX") || return 1
	if ! curl -fsSL -m 60 -o "$tmp" "$1"; then rm -f "$tmp"; echo "!! couldn't download $1" >&2; return 1; fi
	have=$(sha256sum "$tmp" | cut -d' ' -f1)
	if [[ "$have" != "$2" ]]; then
		rm -f "$tmp"; echo "!! ${3##*/} isn't the one that was checked (SHA-256 $have, not $2); not running it" >&2; return 1
	fi
	chmod 700 "$tmp" && mv -f "$tmp" "$3"
}

if [[ -z "$public_ip" ]]; then
	public_ip=$(curl -4 -fsS -m 10 https://checkip.amazonaws.com | tr -d '[:space:]') || die "could not detect the public IP; pass --public-ip"
fi

# (nobody has a device here yet)
fresh=0 new=/var/lib/vpn-sync/new-server
if [[ ! -f /etc/openvpn/server/server.conf && ! -f /etc/wireguard/wg0.conf ]]; then install -d /var/lib/vpn-sync; touch "$new"; fi
[[ ! -f "$new" ]] || fresh=1          # (also when a first run stopped half way, and this is the next)

# ---- 5. OpenVPN
if [[ -f /etc/openvpn/server/server.conf ]]; then
	[[ -n "$OVPN_DIR" && -f "$OVPN_DIR/openvpn-install.sh" ]] || OVPN_DIR=$(find_script openvpn-install.sh)
	if [[ -z "$OVPN_DIR" ]]; then
		OVPN_DIR=/root/vpn-setup; install -d -m 700 "$OVPN_DIR"
		fetch "$OVPN_URL" "$OVPN_SHA256" "$OVPN_DIR/openvpn-install.sh"
	fi
	say "OpenVPN already installed ($(grep -E '^(proto|port) ' /etc/openvpn/server/server.conf | awk '{print $2}' | paste -sd ' ' -)); keeping it. Profiles: $OVPN_DIR"
	echo "RESULT_OPENVPN=existing"
elif [[ $want_ovpn -eq 1 ]]; then
	OVPN_DIR=/root/vpn-setup; install -d -m 700 "$OVPN_DIR"
	say "Installing OpenVPN ($ovpn_proto $ovpn_port) with Nyr's openvpn-install"
	fetch "$OVPN_URL" "$OVPN_SHA256" "$OVPN_DIR/openvpn-install.sh"
	proto_choice=1; [[ "$ovpn_proto" == tcp ]] && proto_choice=2
	/usr/local/lib/vpn-sync/nyr-answer.exp "$OVPN_DIR/openvpn-install.sh" "$public_ip" "$proto_choice" "$ovpn_port" "$dns" "$client" \
		> "$OVPN_DIR/openvpn-install.log" 2>&1 || die "OpenVPN installer failed; see $OVPN_DIR/openvpn-install.log"
	[[ -f /etc/openvpn/server/server.conf ]] || die "OpenVPN installer finished but no server config; see $OVPN_DIR/openvpn-install.log"
	say "OpenVPN installed"
	echo "RESULT_OPENVPN=installed"
else
	echo "RESULT_OPENVPN=skipped"
fi

# ---- 6. WireGuard
if [[ -f /etc/wireguard/wg0.conf ]]; then
	[[ -n "$WG_DIR" && -f "$WG_DIR/wireguard-install.sh" ]] || WG_DIR=$(find_script wireguard-install.sh)
	if [[ -z "$WG_DIR" ]]; then
		WG_DIR=/root/vpn-setup; install -d -m 700 "$WG_DIR"
		fetch "$WG_URL" "$WG_SHA256" "$WG_DIR/wireguard-install.sh"
	fi
	say "WireGuard already installed (port $(awk -F'[ =]+' '/^[[:space:]]*ListenPort[[:space:]]*=/{print $2; exit}' /etc/wireguard/wg0.conf)); keeping it. Profiles: $WG_DIR"
	echo "RESULT_WIREGUARD=existing"
elif [[ $want_wg -eq 1 ]]; then
	if [[ -f /etc/openvpn/server/server.conf ]] && grep -qE '^proto udp' /etc/openvpn/server/server.conf \
		&& grep -qx "port $wg_port" /etc/openvpn/server/server.conf; then
		die "OpenVPN already uses UDP port $wg_port; pick another WireGuard port"
	fi
	WG_DIR=/root/vpn-setup; install -d -m 700 "$WG_DIR"
	say "Installing WireGuard (udp $wg_port) with Nyr's wireguard-install"
	fetch "$WG_URL" "$WG_SHA256" "$WG_DIR/wireguard-install.sh"
	/usr/local/lib/vpn-sync/nyr-answer.exp "$WG_DIR/wireguard-install.sh" "$public_ip" 1 "$wg_port" "$dns" "$client" \
		> "$WG_DIR/wireguard-install.log" 2>&1 || die "WireGuard installer failed; see $WG_DIR/wireguard-install.log"
	[[ -f /etc/wireguard/wg0.conf ]] || die "WireGuard installer finished but no wg0.conf; see $WG_DIR/wireguard-install.log"
	say "WireGuard installed"
	echo "RESULT_WIREGUARD=installed"
else
	echo "RESULT_WIREGUARD=skipped"
fi

[[ -n "$OVPN_DIR$WG_DIR" ]] || die "neither OpenVPN nor WireGuard is installed"
OVPN_DIR=${OVPN_DIR:-/root/vpn-setup}
WG_DIR=${WG_DIR:-/root/vpn-setup}

# ---- 7. config, permissions, timer
cat > /etc/vpn-sync.conf.new <<EOF
# written by vpn-sync install.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ)
OVPN_DIR=$(printf %q "$OVPN_DIR")
WG_DIR=$(printf %q "$WG_DIR")
DNS_CHOICE=$DNS_CHOICE
EOF
chmod 644 /etc/vpn-sync.conf.new; mv /etc/vpn-sync.conf.new /etc/vpn-sync.conf          # (never half of it, whatever happens)
for d in "$OVPN_DIR" "$WG_DIR"; do
	# (not a folder that has others' things in it: an installer found in /opt or someone's home)
	[[ "$d" =~ ^/(opt|home|home/[^/]+|srv|usr/local)?$ ]] || chmod 700 "$d"
	find "$d" -maxdepth 1 -type f \( -name '*.ovpn' -o -name '*.conf' -o -name '*.png' -o -name '*.log' \) -exec chmod 600 {} +
done

systemctl daemon-reload
systemctl enable --now vpn-endpoint-sync.timer >/dev/null 2>&1
# per-device usage, limits and pauses (counts every minute)
systemctl enable --now vpn-usage.timer >/dev/null 2>&1
systemctl enable vpn-hold.service >/dev/null 2>&1
# newer versions of Xray and sing-box, and security updates (looks once a day, changes nothing)
systemctl enable --now vpn-upkeep.timer >/dev/null 2>&1
# traffic totals per day/month for the Traffic view (keeps counting while the app is closed)
systemctl enable --now vnstat >/dev/null 2>&1 || true
/usr/local/sbin/vpn-endpoint-sync
# ---- 8. VLESS + Reality (after the endpoint is known: the links carry the IP)
# shellcheck source=lib/common.sh
. /usr/local/lib/vpn-sync/common.sh
warn_ikev2
# shellcheck source=lib/singbox.sh
. /usr/local/lib/vpn-sync/singbox.sh
sb_adopt
if have_reality; then
	/usr/local/sbin/vpn-reality repair || true
	/usr/local/sbin/vpn-reality profiles >/dev/null 2>&1 || true
	echo "RESULT_REALITY=existing"
elif [[ $want_reality -eq 1 ]]; then
	say "Installing VLESS + Reality (Xray)${reality_port:+ on TCP $reality_port}"
	/usr/local/sbin/vpn-reality install ${reality_port:+--port "$reality_port"} || die "VLESS + Reality install failed"
	echo "RESULT_REALITY=installed"
else
	echo "RESULT_REALITY=skipped"
fi
if [[ -f /etc/openvpn/server/server.conf ]]; then /usr/local/sbin/vpn-openvpn-fallback repair || true; fi
# a new server starts with its devices kept apart (but for one person's) and the provider's own address blocked; one that
# has devices already stays as it is until its owner turns that on
if [[ -f /etc/vpn-sync/privacy.conf ]]; then /usr/local/sbin/vpn-privacy sync || true
elif [[ $fresh -eq 1 ]]; then
	if out=$(/usr/local/sbin/vpn-privacy set apart=on same=on internals=on 2>&1); then echo "RESULT_PRIVACY=on"
	else echo "! devices aren't kept apart: ${out##*$'\n'}"; fi
fi
# what's shared of a home: the rules and names as these tools make them
[[ ! -f /etc/vpn-sync/home/conf ]] || /usr/local/sbin/vpn-home sync || true
[[ ! -d /etc/vpn-sync/relay ]] || /usr/local/sbin/vpn-relay sync || true
rm -f "$new"
# counting the sing-box add-ons' data, where it's on: the unit as these tools write it, and the counter's new code
[[ ! -f "$COUNT_ON" ]] || /usr/local/sbin/vpn-addon count again >/dev/null || true
# the add-ons' links as these tools write them now: one written by older tools gets what it lacked (a Hysteria2 link
# the server's certificate, which the Android apps' own connection asks for). Only the files: nothing restarts, no key changes
[[ ! -d /etc/vpn-sync/addons ]] || /usr/local/sbin/vpn-addon profiles >/dev/null 2>&1 \
	|| echo "! the add-ons' links weren't written again. Run this update once more, or: sudo vpn-addon profiles"
# subscriptions, where they're on: the files and the file server as these tools make them, now, not at the next
# renewal (up to 6 hours away). It renews the certificate only when that's due
if [[ -f /etc/systemd/system/vpnsync-sub-renew.timer ]]; then systemctl start --no-block vpnsync-sub-renew.service >/dev/null 2>&1 || true; fi
pocketid_again          # (and Pocket ID's certificate and name, and its unit and settings as these tools write them)
# last: a run that stopped on the way still counts as the tools from before
install -m 644 "$here/lib/VERSION" /usr/local/lib/vpn-sync/VERSION
systemctl start --no-block vpn-upkeep.service >/dev/null 2>&1 || true
echo "SETUP_OK"
