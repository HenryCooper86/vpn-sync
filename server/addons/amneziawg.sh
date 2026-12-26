#!/usr/bin/env bash
# AmneziaWG: WireGuard made hard to recognise, for networks that block it. A profile (.conf and QR code) per
# device, for the AmneziaWG and AmneziaVPN apps. It runs beside WireGuard, on an interface of its own.
#   meta | install [udp PORT] | uninstall | users add|remove|suspend|unsuspend NAME... | profiles | info
#   up, down          what its unit does: the interface, its address, forwarding and NAT
#   strong status | use NAME... | not NAME... | renew | again | off      the stronger disguise (below), for the devices that use it
#
# The engine is the kernel module when it's there, else amneziawg-go when that's in PATH (with awg), else the
# module from AmneziaWG's own package archive, built by DKMS (Ubuntu 22.04 and later).
#
# Settings are protocol version 1's: Jc Jmin Jmax S1 S2 H1-H4, each H a single number. Every client knows those.
# S3, S4 and ranges for H (version 2) and header protection, padding and random trailers (version 3) have to be
# the same on both sides, and a client that doesn't know one refuses the whole profile. I1-I5 and version 3's
# timings belong to one side only, so someone with a newer client can add them to a profile by hand.
#
# The stronger disguise is version 3.1: the packets' headers are encrypted (HeaderProtectionKey, which takes its nonce
# from the S1-S4 random bytes: 12 at least, and all alike since lengths vary) and every packet ends in a random number of
# bytes (RandomTrailers), so neither a number nor a length repeats. Amnezia says that versions 1 and 2 have been
# recognised and blocked since the summer of 2026. It's a second interface, awg1, with a port, a subnet and keys of its own, there only
# while a device uses it. Such a device's profile is for awg1; its place on awg0 stays, so the profile it has works
# until the new one is on it.
#
# No IPv6 inside: profiles send ::/0 into the tunnel, where it ends, so nothing leaks around it.
#
# /etc/vpn-sync/addons/amneziawg: config.json (keys, settings, users; only root reads it), awg0.conf (made from
# it for awg), engine, and what was there before packages were added. Suspended users: amneziawg.held.
# The stronger disguise has the same: config2.json, awg1.conf, amneziawg2.held.
# A backup has these files of both; the rest belongs to this machine.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
ID=amneziawg NAME=AmneziaWG PORT=51821 PORT2=51831 MTU=1280
D="$ADDON_DIR/$ID"
# side 1|2: which of the two interfaces everything below is about
side() {
	SIDE=$1
	if [[ $1 == 2 ]]; then IF=awg1 UNIT="vpnsync-${ID}2.service" HELD="$ADDON_DIR/${ID}2.held" CONF="$D/config2.json" FWD="$D/firewalld2" FW="${ID}2"
	else IF=awg0 UNIT="vpnsync-$ID.service" HELD="$ADDON_DIR/$ID.held" CONF="$D/config.json" FWD="$D/firewalld" FW="$ID"; fi
	WG="$D/$IF.conf"
}
side 1
strong_on() { [[ -f "$D/config2.json" ]]; }
if [[ "${1:-}" == meta ]]; then
	printf 'NAME=%s\nKIND=vpn\nPORTS=udp %s\nUNITS=%s\nLINKS=1\nDESC=%s\n' "$NAME" "$PORT" "$UNIT" \
		"WireGuard made hard to recognise, for networks that block it. A profile per device for the AmneziaWG or AmneziaVPN app. Ubuntu 22.04 or later."
	exit 0
fi
require_root
export LC_ALL=C          # (what apt says, and the order of sorted lists)

# ---- packages (the kernel module). Only Ubuntu's apt gets this far.
PPA=https://ppa.launchpadcontent.net/amnezia/ppa/ubuntu
APT_LIST=/etc/apt/sources.list.d/vpn-sync-amneziawg.list APT_KEY=/etc/apt/keyrings/vpn-sync-amneziawg.asc
APT_PIN=/etc/apt/preferences.d/vpn-sync-amneziawg
# the archive's key, 75C9DD72C799870E310542E24166F2C257290828
ppa_key() { cat <<'KEY'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mQINBGV0UhsBEAC33rMndHSN/k+u7gcZbh9/FjgYfGltQAtVe2QDxzn7UV+k/ChX
OrYRw6Izw/DrhaapkNCThK2jwJE64e0NjboLH7UrrmSJLXMfOlDFbyGJVRA+1sTB
lo7kKHY0xiZ1CHDzjKNV3czbesu80A9nuTZYyWHEn9ax6wsqKG3N8SvzQkUrIOVD
2wZjh0p273CCEGkBnax1ghAV3MF8OrsPU6FRJ+ZakzKbu54g68xoV+2813YECme0
JKsWfUUe/1uEJOXCvuACURSxnYr0sihJd8QI/jHSGlfeq72e5MflFEOrnu5xaDSJ
r2W5lvUetG7EGSxtNKd7Jm/KhUV04g7arA0qydRjRToW3QqyzG7VB2nXKz3AOBYN
earWAuBcTkfPvRVchxbjiYonKZA5tIlVrpawMZsdxKvYwl6LVnpBcccFWPhpudfy
4TpCqCxRoAanOCvSirI3/y7TcZMBw643SaxXi1ifGeg6eyMzrLtP3CeonKBHGzrt
1eeKGtEw/PFN4RmwpBePxi+uj0CoTD6zjCQa3c8EeB4Qz7tt6PnpibxdtZE8sBdd
51wSA/fPGi2tFph8IVAsws7oxcQxZYl8CyncKDLcoR4dxVHYdFEDDf1GjRjoQ3Ai
nD7fxD5qYzExe50DBVpuUbWcAiGICNxfvzQtUSRRtMoSHDcvzsy03KC6VwARAQAB
tB5MYXVuY2hwYWQgUFBBIGZvciBJdXJpaSBFZ29yb3aJAk4EEwEKADgWIQR1yd1y
x5mHDjEFQuJBZvLCVykIKAUCZXRSGwIbAwULCQgHAgYVCgkICwIEFgIDAQIeAQIX
gAAKCRBBZvLCVykIKBu5D/9akmHCHlUqm2RTTBeTMbLNGc0l6YugpPaCM6vz0O9k
BFP5PfRaNSRzyF7wHFHNY3JUHcor28my1fD8AE4+C3PwXz8tVYLh57UUsp4wjqHY
+MTl/1ngDViPGD3PRjB8ZlO+19yerfplZv1Jaw7FZZv2BZOAXb+ddqUG4EmlzOnC
EhcSDdFrzEBB3RGthjIb3QkKWKGbELDiMfogmsO9BE139Raiw23blagDrbnWsG4j
ReZeu3atjG6AW8eL7m+i7bKKshD2CYVMznI5cYGLMKo9w7sb33uylPj1Vx9O7joP
2GFf2rTpCY8wgzk7i1RqsipJ80u1/DY91Xdizv3f2BBe6UY7qHKoK00O11J0y8yU
is2Asycy33Wy51pf6rCFUBLQu+c1fEypHF6jqANmQwaH7pPBliy4gGWvrVggzV4m
xv7SnRiMi4PFyVwjKWm8dmuMxi/B9s++VG/ed+5aYgJYL58MohG3MUI/L58eitSC
DDcQ1iAnBmawnGMKPqzMgRFB3OU3wDwfh7LNVvQqWpQ4q7pr4Cq1CvZvGoggXWDo
1/vylPsRmiiuNetfsoVYmrkgtj1om07m5Xp1v4SyXJH11c3dc/xfMmn/4RlMWIpq
86IsOjpr3avsw3FVUNCgD5Wf5+rHG+7gNmM6Cm/F8MDfAnnRmsw4h6hgvcJNQT5D
ig==
=MT+d
-----END PGP PUBLIC KEY BLOCK-----
KEY
}

# pkg_run TRIES COMMAND...: waits for whoever else is installing (unattended-upgrades), and leaves the services
# that run alone (needrestart would restart VPNs and SSH under the people using them)
pkg_run() {
	local i log rc=1 tries="$1"; shift; log=$(mktemp)
	for ((i = 0; i < tries; i++)); do
		DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 "$@" </dev/null >"$log" 2>&1 9>&- && { rc=0; break; }
		grep -qE 'Could not get lock|Unable to (acquire|lock)|lock (is|was) locked' "$log" || { rc=1; break; }
		rc=75; sleep 5
	done
	case $rc in
		0) ;;
		75) echo "this server is installing updates; try again in a few minutes" >&2 ;;
		*) grep -E '^(E:|dpkg:|Error)' "$log" | tail -n 4 >&2 || tail -n 4 "$log" >&2 ;;
	esac
	rm -f "$log"; return $rc
}
apt_run() { pkg_run 18 apt-get -q -y -o DPkg::Lock::Timeout=5 -o APT::Keep-Downloaded-Packages=false -o Dpkg::Options::=--force-confold "$@"; }
dpkg_run() { pkg_run 60 dpkg --force-confold "$@"; }          # (a dpkg whose apt was stopped still finishes what it's at)
candidate() { [[ "$(apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ { print $2; exit }')" =~ ^[0-9] ]]; }
installed() { dpkg-query -W -f '${db:Status-Abbrev} ${Package}\n' "$@" 2>/dev/null | awk '$1 !~ /^.[nc]/ { print $2 }' | sort -u; }          # (half-installed ones too)
have_module() { [[ -d /sys/module/amneziawg ]] || modinfo amneziawg >/dev/null 2>&1; }

# what would be there for nothing: said before anything is changed
refuse() { echo "$*" >&2; exit 1; }
check_system() {
	local k os="" v="" code="" f lists
	k=$(uname -r)
	if [[ -f /etc/os-release ]]; then read -r os v code < <(. /etc/os-release; echo "${ID:-} ${VERSION_ID:-0} ${VERSION_CODENAME:-}"); fi
	[[ "$os" == ubuntu && "$v" =~ ^([0-9]+)\. && ${BASH_REMATCH[1]} -ge 22 ]] \
		|| refuse "AmneziaWG needs Ubuntu 22.04 or later, or amneziawg-go and awg already installed"
	if command -v systemd-detect-virt >/dev/null && systemd-detect-virt -cq; then refuse "this server is a container, which can't load kernel modules; AmneziaWG needs amneziawg-go and awg installed here"; fi
	f=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
	if [[ -f "$f" && "$(od -An -t u1 -j 4 -N 1 "$f" | tr -d ' ')" == 1 ]] || grep -qs Y /sys/module/module/parameters/sig_enforce \
		|| grep -qsE '\[(integrity|confidentiality)\]' /sys/kernel/security/lockdown; then
		refuse "Secure Boot is on: this server's kernel refuses a module that's built here"
	fi
	[[ $(awk '/^(MemTotal|SwapTotal):/ { n += $2 } END { print int(n / 1000) }' /proc/meminfo) -ge 900 ]] \
		|| refuse "building the kernel module needs 900 MB of memory (with swap); this server has less. The Swap file add-on adds 1 GB"
	for f in /usr /var; do
		[[ $(df -Pk "$f" | awk 'NR==2 { print int($4 / 1000) }') -ge 1000 ]] || refuse "the packages need 1 GB of free disk space"
	done
	# old lists point at packages that are gone
	apt_run update || exit 1
	if [[ ! -e "/lib/modules/$k/build" ]] && ! candidate "linux-headers-$k"; then
		refuse "Ubuntu has no headers for the running kernel ($k), so the module can't be built. If a newer kernel is installed, restart the server and try again"
	fi
	if ! candidate amneziawg-dkms; then
		lists=$(curl -fsSL -m 20 "$PPA/dists/$code/InRelease") || refuse "AmneziaWG's package archive can't be reached, or has nothing for Ubuntu $v"
		[[ "$lists" == *"Origin: LP-PPA-amnezia"* ]] || refuse "that isn't AmneziaWG's package archive ($PPA)"
	fi
}

# the packages, with a note of what was there before: $D/before until they're in, then $D/added
packages() {
	local k code want=() p
	k=$(uname -r)
	find /var/lib/shim-signed -type f 2>/dev/null | sort > "$D/mok-before"
	installed > "$D/before.new"; mv "$D/before.new" "$D/before"
	if ! grep -rqs 'amnezia/ppa' /etc/apt/sources.list /etc/apt/sources.list.d; then
		code=$(. /etc/os-release; echo "$VERSION_CODENAME")
		mkdir -p "${APT_KEY%/*}"; chmod 755 "${APT_KEY%/*}"
		ppa_key > "$APT_KEY"; echo "deb [signed-by=$APT_KEY] $PPA $code main" > "$APT_LIST"
		# nothing but AmneziaWG from there, ever
		printf 'Package: *\nPin: release o=LP-PPA-amnezia\nPin-Priority: -1\n\nPackage: amneziawg*\nPin: release o=LP-PPA-amnezia\nPin-Priority: 500\n' > "$APT_PIN"
		chmod 644 "$APT_KEY" "$APT_LIST" "$APT_PIN"
		apt_run update -o Dir::Etc::sourcelist="$APT_LIST" -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 || return 1
	fi
	candidate amneziawg-dkms && candidate amneziawg-tools || { echo "AmneziaWG's package archive doesn't have its packages" >&2; return 1; }
	have_module || { want+=(amneziawg-dkms); [[ -e "/lib/modules/$k/build" ]] || want+=("linux-headers-$k"); }
	command -v awg >/dev/null || want+=(amneziawg-tools)
	# the headers of kernels to come, so the module is built for those too
	for p in $(installed 'linux-image-*' | grep -vE '^linux-image-(unsigned-)?[0-9]'); do
		p=${p/image/headers}
		[[ -z "$(installed "$p")" ]] && candidate "$p" && want+=("$p")
	done
	echo "installing ${want[*]} (this takes a few minutes)"
	printf '%s\n' "${want[@]}" > "$D/wanted"
	apt_run install --no-install-recommends "${want[@]}" || return 1
	# goes when its kernel does
	case " ${want[*]} " in *" linux-headers-$k "*) apt-mark auto "linux-headers-$k" >/dev/null 2>&1 || true ;; esac
	comm -13 "$D/before" <(installed) > "$D/added.new"; mv "$D/added.new" "$D/added"
	if ! modprobe amneziawg 2>"$D/err" || ! command -v awg >/dev/null; then
		cat "$D/err" >&2; dkms status amneziawg 2>/dev/null >&2 || true
		for p in /var/lib/dkms/amneziawg/*/build/make.log; do [[ ! -f "$p" ]] || grep -iE 'error' "$p" | head -n 3 >&2 || true; done
		echo "the AmneziaWG module didn't build for this server's kernel ($k)" >&2; return 1
	fi
	rm -f "$D/err"
	[[ -n "$(installed 'linux-headers-*' | grep -vE '^linux-headers-[0-9]')" ]] \
		|| echo "! after a kernel update, AmneziaWG needs that kernel's headers (linux-headers-…)" >&2
}

# "apt-get -s ..." would take out: these packages
would_remove() { apt-get -s "$@" 2>/dev/null | awk '/^(Remv|Purg) / { sub(/:.*/, "", $2); print $2 }' | sort -u; }
# takes out what was added and isn't needed by anything that came since. What was there before stays, and so
# does what someone chose to install since (apt-mark manual).
packages_gone() {
	local p mine out i since
	if [[ -f "$D/before" ]]; then
		# an install that failed or was cut off: what's half done is finished, but the module isn't built for nothing
		if [[ ! -f "$D/added" || -n "$(dpkg --audit 2>/dev/null)" ]]; then
			has_line amneziawg-dkms "$(cat "$D/before")" || dpkg_run --force-remove-reinstreq --purge amneziawg-dkms >/dev/null 2>&1 || true
			dpkg_run --configure -a >/dev/null 2>&1 || true
		fi
		[[ -f "$D/added" ]] || comm -13 "$D/before" <(installed) > "$D/added"
		# kernel headers that came since, for newer kernels, are ours as well
		since=$(comm -13 "$D/before" <(installed))
		mine=$( { cat "$D/added"; grep -E '^linux-.*headers-' <<< "$since" || true; } | sort -u)
		for p in $(comm -12 <(echo "$mine") <(installed) | grep -E "^(amneziawg.*|linux-.*headers-.*)$" || true); do
			[[ -n "$(installed "$p")" ]] || continue
			out=$(would_remove purge "$p")
			[[ -n "$out" && -z "$(comm -23 <(echo "$out") <(echo "$mine"))" ]] || { echo "$p stays: something else needs it" >&2; continue; }
			apt_run purge "$p" || return 1
		done
		# what they needed. (When nothing else was installed since, nothing else can be wanting it.)
		i=true; [[ -n "$(comm -23 <(echo "$since") <(echo "$mine"))" ]] || i=false
		for _ in 1 2 3 4 5; do
			out=$(would_remove autoremove -o APT::AutoRemove::RecommendsImportant=$i -o APT::AutoRemove::SuggestsImportant=false)
			out=$(comm -12 <(echo "$out") <(echo "$mine") | paste -sd' ')
			[[ -n "$out" ]] || break
			# shellcheck disable=SC2086
			[[ -z "$(comm -23 <(would_remove purge $out) <(echo "$mine"))" ]] && apt_run purge $out || break
		done
		# (DKMS leaves its folders, and the signing key it had Ubuntu make)
		if has_line dkms "$mine" && ! command -v dkms >/dev/null; then
			rm -rf /var/lib/dkms
			find /var/lib/shim-signed -type f 2>/dev/null | sort | comm -23 - "$D/mok-before" | xargs -r rm -f
			rmdir /var/lib/shim-signed/mok /var/lib/shim-signed 2>/dev/null || true
		fi
	fi
	if [[ -f "$APT_LIST" ]]; then
		rm -f "$APT_LIST" /var/lib/apt/lists/ppa.launchpadcontent.net_amnezia_ppa_*
	fi
	rm -f "$APT_KEY" "$APT_PIN"
}

# ---- settings and users
# awg_state new PORT | add|remove|suspend|unsuspend NAME... | profiles IP DNS DIR [NAME...]
# The users are in config.json, or (suspended) in the held file; one that's paused (paused_names) is added
# suspended. Prints "changed" when awg0.conf did; profiles
# prints the names it wrote a profile for.
awg_state() {
	# (on the second interface also who is suspended on the first)
	VPNSYNC_PAUSED="$([[ "$1" != add ]] || { paused_names; [[ $SIDE == 1 ]] || held_names; })" VPNSYNC_SIDE=$SIDE python3 - "$CONF" "$HELD" "$WG" "$MTU" "$@" <<'PY'
import ipaddress, json, os, re, secrets, subprocess, sys, time
strong = os.environ["VPNSYNC_SIDE"] == "2"
conf, held_path, wg, mtu, op = sys.argv[1:6]
args = list(sys.argv[6:])
os.umask(0o077)
def run(*a, **k): return subprocess.run(a, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True, **k).stdout
def key(): return run("awg", "genkey", check=True).strip()
def public(k): return run("awg", "pubkey", input=k + "\n", check=True).strip()
def save(path, text):
    with open(path + ".new", "w") as f: f.write(text)
    os.replace(path + ".new", path)
def rand(a, b): return a + secrets.randbelow(b - a + 1)

# the first free /24: free of this server's addresses and routes, and of its VPNs that aren't running
def subnet():
    taken = []
    text = run("ip", "-4", "route", "show", "table", "all") + run("ip", "-o", "-4", "addr", "show")
    for f in ("WG_CONF", "OVPN_SERVER_CONF", "OVPN_FALLBACK_CONF"):
        try: text += "\n" + open(os.environ[f], errors="replace").read()
        except OSError: pass
    text = re.sub(r"(?m)^server (\S+) (255\.\S+)", lambda m: "%s/%d" % (m.group(1), sum(bin(int(x)).count("1") for x in m.group(2).split("."))), text)
    for m in re.findall(r"(?<![\d.])(\d+\.\d+\.\d+\.\d+(?:/\d+)?)", text):
        try: n = ipaddress.ip_network(m, strict=False)
        except ValueError: continue
        if n.prefixlen: taken.append(n)
    bases = ["10.66.%d.0/24" % i for i in range(256)] + ["172.29.%d.0/24" % i for i in range(256)] + ["192.168.%d.0/24" % i for i in range(66, 256)]
    # a restore asks for the backup's, so that the devices keep their addresses (vpn-backup)
    want = os.environ.get("VPNSYNC_AWG_SUBNET", "")
    for base in ([want] if want in bases else []) + bases:
        n = ipaddress.ip_network(base)
        if not any(n.overlaps(t) for t in taken): return base
    sys.exit("no free /24 for AmneziaWG's devices")

def settings():
    p = {"Jc": rand(4, 8), "Jmin": rand(40, 70), "Jmax": rand(80, 200), "S1": rand(15, 150)}
    # the first two messages mustn't come out the same length
    while True:
        p["S2"] = rand(15, 150)
        if p["S1"] + 56 != p["S2"]: break
    if strong:
        # (S4 is on every packet: a little is enough, and full-size packets still fit. H stays WireGuard's own: it's encrypted)
        p.update(dict.fromkeys(("S1", "S2", "S3", "S4"), rand(12, 32)), H1=1, H2=2, H3=3, H4=4, HeaderProtectionKey=key(), RandomTrailers="on")
        return p
    h = set()
    while len(h) < 4: h.add(rand(5, 2147483647))
    for i, v in enumerate(sorted(h, key=lambda _: secrets.randbelow(1 << 30))): p["H%d" % (i + 1)] = v
    return p

if op == "new":
    k = key()
    c = {"port": int(args[0]), "subnet": subnet(), "private": k, "public": public(k), "settings": settings(), "users": []}
    held = {}
else:
    c = json.load(open(conf))
    held = json.load(open(held_path)) if os.path.exists(held_path) else {}
net = ipaddress.ip_network(c["subnet"])
settings_text = "".join("%s = %s\n" % kv for kv in c["settings"].items())

if op == "profiles":
    ip, dns, d = args[:3]; names = set(args[3:])
    for u in c["users"] + list(held.values()):
        if names and u["name"] not in names: continue
        save(os.path.join(d, u["name"] + ".conf"),
             "[Interface]\nAddress = %s/32\nDNS = %s\nPrivateKey = %s\nMTU = %s\n%s\n" % (u["ip"], dns, u["private"], mtu, settings_text)
             + "[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = %s:%d\nPersistentKeepalive = 25\n"
             % (c["public"], u["psk"], ip, c["port"]))
        print(u["name"])
    sys.exit()

names = list(dict.fromkeys(args)) if op != "new" else []
if op == "renew":          # (new settings, the same keys and addresses; everyone's profile is to be sent again)
    c["settings"] = settings(); settings_text = "".join("%s = %s\n" % kv for kv in c["settings"].items())
    for u in c["users"] + list(held.values()): u["since"] = int(time.time())
was, held_was = list(c["users"]), dict(held)
users = list(was)
have = {u["name"] for u in users}
if op == "add":
    bad = [n for n in names if n in held]
    if bad: sys.exit(", ".join(bad) + ": suspended, so it has a user already (unsuspend it)")
    used = {u["ip"] for u in users + list(held.values())}
    free = (str(h) for i, h in enumerate(net.hosts()) if i and str(h) not in used)
    paused = os.environ.get("VPNSYNC_PAUSED", "").split()
    for n in names:
        if n in have: continue
        a = next(free, None)
        if not a: sys.exit("%s has no address left for %s" % (net, n))
        k = key()
        u = {"name": n, "private": k, "public": public(k), "psk": run("awg", "genpsk", check=True).strip(), "ip": a}
        if strong: u["since"] = int(time.time())
        if n in paused: held[n] = u
        else: users.append(u)
elif op == "remove":
    users = [u for u in users if u["name"] not in names]
    for n in names: held.pop(n, None)
elif op == "suspend":
    held.update({u["name"]: u for u in users if u["name"] in names})
    users = [u for u in users if u["name"] not in names]
elif op == "unsuspend":
    for n in names:
        u = held.pop(n, None)
        if u and n not in have: users.append(u)
c["users"] = users
def save_conf():
    if op not in ("new", "renew") and users == was: return
    save(conf, json.dumps(c, indent=2))
    # what awg reads; the address is for "up"
    save(wg, "# Address = %s/24\n[Interface]\nPrivateKey = %s\nListenPort = %d\n%s" % (next(net.hosts()), c["private"], c["port"], settings_text)
         + "".join("\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s/32\n" % (u["public"], u["psk"], u["ip"]) for u in users))
def save_held():
    if held == held_was and (op != "renew" or not held): return
    if not held: return os.unlink(held_path)
    save(held_path, json.dumps(held, indent=2))
# in this order a user is never in neither
for s in ([save_held, save_conf] if op == "suspend" else [save_conf, save_held]): s()
if users != was or op == "renew": print("changed")
PY
}
awg_port() { awk -F' = ' '$1=="ListenPort" { print $2; exit }' "$WG"; }
awg_subnet() { awk -F' = ' '$1=="# Address" { sub(/\.[0-9]+\/24$/, ".0/24", $2); print $2; exit }' "$WG"; }

# the running interface gets the users as they are in awg0.conf; a stopped one reads them when it starts
awg_apply() {
	ip link show dev "$IF" >/dev/null 2>&1 || return 0
	awg syncconf "$IF" "$WG" || return 1
	[[ "$(awg show "$IF" peers | sort)" == "$(awk -F' = ' '$1=="PublicKey" { print $2 }' "$WG" | sort)" ]]
}
# change_peers OP NAME...: and everything is put back when the interface doesn't take it
change_peers() (
	trap '' INT TERM HUP PIPE          # (nobody is left half suspended)
	bk=$(mktemp -d) || exit 1; rc=0
	for f in "$CONF" "$WG" "$HELD"; do [[ ! -f "$f" ]] || cp -p "$f" "$bk/" || { rm -rf "${bk:?}"; echo "couldn't keep a copy of AmneziaWG's settings (is the disk full?); nothing was changed" >&2; exit 1; }; done
	if ! out=$(awg_state "$@"); then rc=1
	elif [[ "$out" == changed ]] && ! awg_apply; then
		for f in "$CONF" "$WG" "$HELD"; do if [[ -f "$bk/${f##*/}" ]]; then cp -p "$bk/${f##*/}" "$f"; else rm -f "$f"; fi; done
		awg_apply || true
		echo "AmneziaWG didn't take the change; its users are as they were" >&2; rc=1
	fi
	rm -rf "${bk:?}"; exit $rc
)

dns_servers() {          # DNS_CHOICE, the VPN installers' menu
	local s=""
	case "$DNS_CHOICE" in
		1) s=$(cat /run/systemd/resolve/resolv.conf /etc/resolv.conf 2>/dev/null | awk '$1=="nameserver" && $2 ~ /^[0-9.]+$/ && $2 !~ /^(127|169\.254)\./ && !s[$2]++ { print $2 }' | head -n 2 | paste -sd, | sed 's/,/, /') ;;
		2) s="8.8.8.8, 8.8.4.4" ;; 4) s="208.67.222.222, 208.67.220.220" ;; 5) s="9.9.9.9, 149.112.112.112" ;;
		6) s="95.85.95.85, 2.56.220.2" ;; 7) s="94.140.14.14, 94.140.15.15" ;;
	esac
	echo "${s:-1.1.1.1, 1.0.0.1}"
}
# the names that use the stronger disguise, suspended ones too
strong_names() {
	strong_on || return 0
	python3 -I -c 'import json, os, sys
print("\n".join(sorted({u["name"] for u in json.load(open(sys.argv[1]))["users"]} | set(json.load(open(sys.argv[2])) if os.path.exists(sys.argv[2]) else {}))))' "$D/config2.json" "$ADDON_DIR/${ID}2.held"
}
# write_profiles [NAME...]: .conf and QR code; without names, all of them, and those of gone users go
write_profiles() (
	umask 077
	d="$LINKS_DIR/$ID"; ip=$(profile_host)
	[[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || "$ip" =~ $HOST_RE ]] || { echo "couldn't tell this server's public address" >&2; exit 1; }
	mkdir -p "$d"; chmod 700 "$LINKS_DIR" "$d"
	names=$(awg_state profiles "$ip" "$(dns_servers)" "$d" "$@") || exit 1
	# (a device with the stronger one: that one's, over the other)
	if strong_on; then side 2; awg_state profiles "$ip" "$(dns_servers)" "$d" "$@" >/dev/null || exit 1; side 1; fi
	while IFS= read -r n; do
		[[ -n "$n" ]] || continue
		if command -v qrencode >/dev/null; then qrencode -t PNG -s 6 -o "$d/$n-qr.png" < "$d/$n.conf" || exit 1; fi
	done <<< "$names"
	[[ $# -eq 0 ]] || exit 0
	for f in "$d"/*.conf; do
		n=${f##*/}; n=${n%.conf}
		[[ -f "$f" ]] && ! has_line "$n" "$names" && drop_profile "$n"
	done
	exit 0
)
drop_profile() { rm -f "${LINKS_DIR:?}/$ID/${1:?}.conf" "${LINKS_DIR:?}/$ID/${1:?}-qr.png"; }

# ---- the unit
write_unit() {
	local me=/usr/local/lib/vpn-sync/addons/amneziawg.sh
	{
		printf '[Unit]\nDescription=AmneziaWG (set up by vpn-sync)\nAfter=network-online.target firewalld.service dkms.service\nWants=network-online.target\n[Service]\n'
		if [[ "$(cat "$D/engine")" == go ]]; then
			printf 'Environment=LOG_LEVEL=error\nExecStart=%s -f %s\nExecStartPost=/bin/bash %s up %s\nRestart=on-failure\nRestartSec=2\n' "$(command -v amneziawg-go)" "$IF" "$me" "$SIDE"
		else
			printf 'Type=oneshot\nRemainAfterExit=yes\nExecStart=/bin/bash %s up %s\n' "$me" "$SIDE"
		fi
		# (also when starting it failed)
		printf 'ExecStopPost=/bin/bash %s down %s\n[Install]\nWantedBy=multi-user.target\n' "$me" "$SIDE"
	} > "/etc/systemd/system/$UNIT"
	systemctl daemon-reload
}

# each rule after its table and chain
nat_rules() {
	local net; net=$(awg_subnet)
	echo "nat POSTROUTING -s $net ! -o $IF -j MASQUERADE"
	echo "filter FORWARD -i $IF -s $net -j ACCEPT"
	echo "filter FORWARD -o $IF -d $net -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
}
# firewalld: its own rules and (for when it reloads) its stored ones
fwd_rules() { # fwd_rules add|remove
	local net w; net=$(awg_subnet)
	for w in "" --permanent; do
		# shellcheck disable=SC2086
		if [[ $1 == add ]]; then
			firewall-cmd -q $w --zone=trusted --query-source="$net" || firewall-cmd -q $w --zone=trusted --add-source="$net" || return 1
			firewall-cmd -q $w --direct --query-rule ipv4 nat POSTROUTING 0 -s "$net" ! -o "$IF" -j MASQUERADE \
				|| firewall-cmd -q $w --direct --add-rule ipv4 nat POSTROUTING 0 -s "$net" ! -o "$IF" -j MASQUERADE || return 1
		else
			firewall-cmd -q $w --zone=trusted --remove-source="$net" 2>/dev/null || true
			firewall-cmd -q $w --direct --remove-rule ipv4 nat POSTROUTING 0 -s "$net" ! -o "$IF" -j MASQUERADE 2>/dev/null || true
		fi
	done
}
nat_on() {
	local t r
	if firewalld_on; then touch "$FWD"; fwd_rules add; return; fi
	while read -r t r; do
		# shellcheck disable=SC2086
		iptables -w 5 -t "$t" -C $r 2>/dev/null || iptables -w 5 -t "$t" -I $r || return 1
	done < <(nat_rules)
}
nat_off() {
	local t r
	[[ -f "$WG" ]] || return 0
	# (firewalld first: it wouldn't forget a rule that iptables has taken out already)
	if [[ -f "$FWD" ]] && firewalld_on; then fwd_rules remove; rm -f "$FWD"; fi
	if command -v iptables >/dev/null; then
		while read -r t r; do
			# shellcheck disable=SC2086
			while iptables -w 5 -t "$t" -D $r 2>/dev/null; do :; done
		done < <(nat_rules)
	fi
}

awg_up() {
	local i
	if [[ "$(cat "$D/engine")" == go ]]; then
		# the interface is amneziawg-go's; wait for it and its socket
		for ((i = 0; i < 50; i++)); do awg show "$IF" >/dev/null 2>&1 && ip link show dev "$IF" >/dev/null 2>&1 && break; sleep 0.2; done
	else
		modprobe amneziawg 2>/dev/null || { [[ -d /sys/module/amneziawg ]] || { echo "the AmneziaWG module isn't there for this kernel ($(uname -r)); are its headers installed (linux-headers-$(uname -r))?" >&2; return 1; }; }
		! ip link show dev "$IF" >/dev/null 2>&1 || ip link del dev "$IF"
		ip link add dev "$IF" type amneziawg
	fi
	awg setconf "$IF" "$WG"
	ip -4 addr replace "$(awk -F' = ' '$1=="# Address" { print $2; exit }' "$WG")" dev "$IF"
	ip link set dev "$IF" mtu "$MTU" up
	if [[ "$(sysctl -n net.ipv4.ip_forward)" != 1 ]]; then touch "$D/forward-on"; sysctl -q -w net.ipv4.ip_forward=1; fi
	nat_on
}
awg_down() {
	nat_off
	ip link del dev "$IF" 2>/dev/null || true
}
awg_start() {
	systemctl enable "$UNIT" >/dev/null 2>&1
	systemctl reset-failed "$UNIT" 2>/dev/null || true
	systemctl restart "$UNIT" && wait_listening udp "$(awg_port)" && awg_apply && return 0
	journalctl -u "$UNIT" -n 8 --no-pager -o cat >&2 || true
	echo "AmneziaWG isn't listening on UDP $(awg_port)" >&2; return 1
}

# this side's unit, interface and rules
side_gone() {
	local f=0
	systemctl disable --now "$UNIT" >/dev/null 2>&1 || true
	rm -f "/etc/systemd/system/$UNIT"; systemctl daemon-reload || true
	systemctl reset-failed "$UNIT" 2>/dev/null || true
	fw_close "$FW"
	if [[ -f "$D/engine" ]]; then          # (an awg0 that was here before isn't ours)
		[[ ! -f "$FWD" ]] || firewalld_on || f=1
		awg_down
		# firewalld was stopped in the meantime: out of its files
		if [[ $f == 1 && -f "$WG" ]] && command -v firewall-offline-cmd >/dev/null; then
			firewall-offline-cmd -q --zone=trusted --remove-source="$(awg_subnet)" >/dev/null 2>&1 || true
			firewall-offline-cmd -q --direct --remove-rule ipv4 nat POSTROUTING 0 -s "$(awg_subnet)" ! -o "$IF" -j MASQUERADE >/dev/null 2>&1 || true
			rm -f "$FWD"
		fi
	fi
}
# the stronger disguise goes, for everyone
strong_gone() {
	side 2
	if [[ -f "$CONF" || -f "/etc/systemd/system/$UNIT" ]]; then side_gone; fi
	rm -f "${CONF:?}" "${WG:?}" "${HELD:?}"
	side 1
}
# everything of it, as far as it got; what's left can be taken out by running it again
remove_all() {
	strong_gone; side_gone
	# forwarding was off before this, and nothing else here needs it
	if [[ -f "$D/forward-on" ]] && ! have_openvpn && ! have_wireguard && ! ip link show dev docker0 >/dev/null 2>&1 \
		&& ! grep -rqsE '^[[:space:]]*net\.ipv4\.ip_forward[[:space:]]*=[[:space:]]*1' /etc/sysctl.conf /etc/sysctl.d /usr/lib/sysctl.d /run/sysctl.d; then
		sysctl -q -w net.ipv4.ip_forward=0 || true
	fi
	if [[ -f "$D/before" ]]; then
		! grep -qsx amneziawg-dkms "$D/wanted" || modprobe -r amneziawg 2>/dev/null || true
		packages_gone || { echo "its packages are still there; try again in a few minutes" >&2; return 1; }
	fi
	rm -f "$HELD"
	rm -rf "${D:?}"
}

# ---- the stronger disguise
# a UDP port nobody has, from PORT2 on
free_port() {
	local p=$PORT2
	while [[ -n "$(port_owner udp "$p")" ]] || listening udp "$p"; do p=$((p + 1)); [[ $p -lt 51900 ]] || return 1; done
	echo "$p"
}
strong_start() { # its unit, from the files there are
	side 2; write_unit
	awg_start || return 1
	fw_open "$FW" "udp $(awg_port)" || echo "! couldn't open UDP $(awg_port) in this server's firewall" >&2
}
strong_use() (
	side 2; new=0 before=$(strong_names)
	for n in "$@"; do
		python3 -I -c 'import json, os, sys
sys.exit(sys.argv[1] not in {u["name"] for u in json.load(open(sys.argv[2]))["users"]} | set(json.load(open(sys.argv[3])) if os.path.exists(sys.argv[3]) else {}))' \
			"$n" "$D/config.json" "$ADDON_DIR/$ID.held" || { echo "AmneziaWG has no device '$n'" >&2; exit 1; }
	done
	want=(); for n in "$@"; do has_line "$n" "$before" || want+=("$n"); done
	[[ ${#want[@]} -gt 0 ]] || exit 0
	undo() { trap '' INT TERM HUP PIPE; trap - EXIT; set +e; if [[ $new == 1 ]]; then strong_gone; else side 2; change_peers remove "${want[@]}"; side 1; fi >/dev/null 2>&1; side 1; write_profiles "${want[@]}" >/dev/null 2>&1; }
	trap undo EXIT; trap 'exit 130' INT TERM HUP PIPE
	if ! strong_on; then
		! ip link show dev "$IF" >/dev/null 2>&1 || { echo "there's an interface $IF already, which VPN Sync didn't make; leaving it alone" >&2; exit 1; }
		port=$(free_port) || { echo "no free UDP port for it" >&2; exit 1; }
		new=1; export WG_CONF OVPN_SERVER_CONF OVPN_FALLBACK_CONF; awg_state new "$port" >/dev/null || exit 1
		strong_start || { echo "this server's AmneziaWG doesn't take the stronger disguise; it may be too old (its packages, or amneziawg-go and awg, need an update)" >&2; exit 1; }
	fi
	change_peers add "${want[@]}" || exit 1
	side 1; write_profiles "${want[@]}" || exit 1
	trap - EXIT INT TERM HUP PIPE
)
# made before version 3.1 was: its settings don't have what that has
strong_old() { strong_on && ! grep -q '"HeaderProtectionKey"' "$D/config2.json"; }
# strong_renew: version 3.1's settings for one of version 2. Its devices are out until they have their new profile;
# the standard one goes on working for them meanwhile. When it doesn't start with them, all is put back
strong_renew() (
	strong_old || exit 0
	# (without a whole copy nothing is touched: on a full disk the keys would be put back from half of one)
	side 2; bk=$(mktemp -d) || exit 1
	for f in "$CONF" "$WG" "$HELD" "$D/seen"; do [[ ! -f "$f" ]] || cp -p "$f" "$bk/" || { rm -rf "${bk:?}"; echo "couldn't keep a copy of the disguise's settings (is the disk full?); nothing was changed" >&2; exit 1; }; done
	undo() { trap '' INT TERM HUP PIPE; trap - EXIT; set +e; for f in "$CONF" "$WG" "$HELD" "$D/seen"; do [[ ! -f "$bk/${f##*/}" ]] || cmp -s "$bk/${f##*/}" "$f" || { cp -p "$bk/${f##*/}" "$f.new" && mv "$f.new" "$f"; }; done
		side 2; awg_start >/dev/null 2>&1; side 1; write_profiles >/dev/null 2>&1; rm -rf "${bk:?}"; }
	trap undo EXIT; trap 'exit 130' INT TERM HUP PIPE
	awg_state renew >/dev/null || exit 1
	awg_start >/dev/null 2>&1 || { echo "this server's AmneziaWG is too old for version 3.1 (its packages, or amneziawg-go and awg, need an update); the disguise is as it was" >&2; exit 1; }
	# (when they were last there was with the settings that are gone)
	[[ ! -f "$D/seen" ]] || { grep -v '^2	' "$D/seen" > "$D/seen.new" || true; mv "$D/seen.new" "$D/seen"; }
	side 1; write_profiles || exit 1
	trap - EXIT INT TERM HUP PIPE; rm -rf "${bk:?}"
)
strong_not() {
	side 2; strong_on || return 0
	change_peers remove "$@" || return 1
	[[ -n "$(strong_names)" ]] || strong_gone          # (nobody uses it any more)
	side 1; write_profiles "$@"
}

case "${1:-}" in
install)
	[[ $# -ge 3 ]] && PORT="$3"
	valid_port "$PORT" || refuse "bad port: $PORT"
	! ip link show dev "$IF" >/dev/null 2>&1 || refuse "there's an interface $IF already, which VPN Sync didn't make; leaving it alone"
	firewalld_on || command -v iptables >/dev/null || refuse "AmneziaWG needs iptables or firewalld"
	engine=kernel added=0
	if command -v awg >/dev/null && have_module; then :
	elif command -v awg >/dev/null && command -v amneziawg-go >/dev/null; then
		engine=go
		[[ -c /dev/net/tun ]] || modprobe tun 2>/dev/null || true
		[[ -c /dev/net/tun ]] || refuse "amneziawg-go needs /dev/net/tun"
	else check_system; added=1; fi
	# from here on a failure, or a signal, is undone
	undo() { trap '' INT TERM HUP PIPE; trap - EXIT; set +e; ( set +e; remove_all ) >/dev/null 2>"$undo_err" || cat "$undo_err" >&2; rm -f "$undo_err"; }
	undo_err=$(mktemp)
	trap undo EXIT; trap 'exit 130' INT TERM HUP PIPE
	mkdir -p "$ADDON_DIR"; mkdir -p "$D"; chmod 700 "$D"
	if [[ $added == 1 ]]; then packages || exit 1; fi
	echo $engine > "$D/engine"
	export WG_CONF OVPN_SERVER_CONF OVPN_FALLBACK_CONF
	awg_state new "$PORT"
	write_unit
	awg_start || exit 1
	fw_open "$ID" "udp $PORT" || echo "! couldn't open UDP $PORT in this server's firewall" >&2
	echo "AmneziaWG listens on UDP $PORT ($( [[ $engine == go ]] && echo amneziawg-go || echo "kernel module"), $(awg_subnet))"
	echo "PORTS=udp $PORT"
	trap - EXIT INT TERM HUP PIPE; rm -f "$undo_err"
	;;
uninstall) remove_all || exit 1; echo "AmneziaWG removed" ;;
users)
	op="${2:-}"; shift 2 || true
	[[ "$op" =~ ^(add|remove|suspend|unsuspend)$ && $# -gt 0 ]] || { echo "usage: $0 users add|remove|suspend|unsuspend NAME..." >&2; exit 64; }
	change_peers "$op" "$@" || exit 1
	if strong_on && [[ "$op" != add ]]; then
		side 2; change_peers "$op" "$@" || exit 1
		if [[ "$op" == remove && -z "$(strong_names)" ]]; then strong_gone; fi; side 1
	fi
	case "$op" in
		add) write_profiles "$@" ;;
		remove) for n in "$@"; do drop_profile "$n"; done ;;
	esac
	;;
profiles) write_profiles ;;
strong)
	op="${2:-status}"; shift 2 || true
	case "$op" in
		status)
			awg_seen || true
			python3 -I - "$D" "$ADDON_DIR/$ID" <<'P'
import json, os, sys
d, held = sys.argv[1:3]
def read(p):
    try: return json.load(open(p))
    except (OSError, ValueError): return {}
def users(conf, held): return {u["name"]: u for u in read(conf).get("users", []) + list(read(held).values())}
one, two, seen = users(d + "/config.json", held + ".held"), users(d + "/config2.json", held + "2.held"), {}
try:
    for l in open(d + "/seen"):
        side, name, at = l.rstrip("\n").split("\t"); seen[side, name] = at
except (OSError, ValueError): pass
c2 = read(d + "/config2.json")
# (a third field, "old": made with version 2's settings, "strong renew" gives it 3.1's)
print("STRONG\t%s%s" % (c2.get("port") or "off", "\told" if c2 and "HeaderProtectionKey" not in c2.get("settings", {}) else ""))
for n in sorted(one):
    print("DEVICE\t%s\t%s\t%s\t%s\t%s" % (n, "stronger" if n in two else "standard", seen.get(("1", n), 0), seen.get(("2", n), 0), two.get(n, {}).get("since", 0)))
P
			;;
		use|not) [[ $# -gt 0 ]] || exit 64; "strong_$op" "$@" || exit 1 ;;
		renew) strong_renew || exit 1 ;;
		# after a restore: from its files, or without it when it can't be here
		again)
			strong_on || exit 0
			net=$(side 2; awg_subnet); strong_start >/dev/null 2>&1 || { strong_gone; write_profiles; echo "the stronger disguise ($net) couldn't be started here; its devices are on the standard one again" >&2; exit 1; }
			side 1; write_profiles ;;
		off) strong_gone; write_profiles ;;
		*) exit 64 ;;
	esac
	;;
info)
	echo "PORTS=udp $(awg_port)$(! strong_on || { side 2; echo " udp $(awg_port)"; })"
	echo "ENGINE=$( [[ "$(cat "$D/engine")" == go ]] && echo amneziawg-go || echo "kernel module")"
	echo "SUBNET=$(awg_subnet)"
	;;
up) side "${2:-1}"; awg_up ;;
down) side "${2:-1}"; awg_down ;;
*) echo "usage: $0 meta | install [udp PORT] | uninstall | users add|remove|suspend|unsuspend NAME... | profiles | info | strong status|use|not|renew|again|off" >&2; exit 64 ;;
esac
