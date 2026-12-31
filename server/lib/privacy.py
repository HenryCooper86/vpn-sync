"""What vpn-privacy puts in the firewall and in its DNS resolver's settings.
  privacy.py rules KEY=VALUE...    the nftables table, as text (each device's addresses on stdin when same=on: vpn-usage addresses)
  privacy.py unbound PROVIDER IP   the resolver's settings
  privacy.py ip6                   the server's IPv6 address inside its VPNs, or nothing
  privacy.py ask IP [FROM...]      asks the resolver there for a name: exit 0 when it answers with an address (each of
                                   these addresses of the server's own, when they're given)
The files it reads are named in the environment: WG_CONF, AWG_CONF, AWG_CONF2, OVPN_CONF, OVPN_CONF2, PEOPLE."""
import ipaddress, os, re, secrets, socket, struct, subprocess, sys

TABLE = "vpnsync_privacy"
# Where providers answer questions about the server itself, some of them with keys: AWS, Lightsail, Google, Azure, Oracle,
# DigitalOcean, Vultr, Hetzner, Tencent and Huawei on 169.254.0.0/16; Alibaba and Azure on one address of their own
CLOUD = {4: ["169.254.0.0/16", "100.100.100.200/32", "168.63.129.16/32"],
         6: ["fd00:ec2::/32", "fd20:ce::254/128", "fd00:c1::a9fe:a9fe/128", "fd00:42::42/128"]}
PROVIDERS = {"quad9": ("dns.quad9.net", ["9.9.9.9", "149.112.112.112"]),
             "cloudflare": ("cloudflare-dns.com", ["1.1.1.1", "1.0.0.1"]),
             "mullvad": ("dns.mullvad.net", ["194.242.2.2"]),
             "alidns": ("dns.alidns.com", ["223.5.5.5", "223.6.6.6"])}


def read(key):
    try:
        with open(os.environ.get(key) or os.devnull, encoding="utf-8", errors="replace") as f: return f.read()
    except OSError: return ""


def interfaces():
    """The server's own address in each VPN, with that VPN's subnet."""
    out = []
    for key in ("WG_CONF", "AWG_CONF", "AWG_CONF2"):
        for m in re.finditer(r"(?mi)^[\s#]*Address\s*=\s*(.+)$", read(key)):
            for word in re.split(r"[,\s]+", m.group(1).strip()):
                try: i = ipaddress.ip_interface(word)
                except ValueError: continue
                if i.network.num_addresses > 1: out.append(i)
    for key in ("OVPN_CONF", "OVPN_CONF2"):
        t = read(key)
        for m in re.finditer(r"(?m)^\s*server\s+([0-9.]+)\s+([0-9.]+)", t):
            try: n = ipaddress.ip_network("%s/%s" % m.groups(), strict=False)
            except ValueError: continue
            out.append(ipaddress.ip_interface("%s/%d" % (n[1], n.prefixlen)))
        for m in re.finditer(r"(?m)^\s*server-ipv6\s+(\S+)", t):
            try: n = ipaddress.ip_network(m.group(1), strict=False)
            except ValueError: continue
            out.append(ipaddress.ip_interface("%s/%d" % (n[1], n.prefixlen)))
    return out


def subnets(version):
    return [str(n) for n in ipaddress.collapse_addresses({i.network for i in interfaces() if i.version == version})]


def ip6():
    """(only one that's on an interface: a VPN whose IPv6 the system turned off has none)"""
    try: here = subprocess.run(["ip", "-6", "-o", "addr", "show"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError): return ""
    have = {w.split("/")[0] for w in here.split()}
    return next((str(i.ip) for i in interfaces() if i.version == 6 and str(i.ip) in have), "")


def pairs(lines):
    """Each two addresses of one person's devices, both ways round."""
    person = {}
    for line in read("PEOPLE").splitlines():
        name, tab, who = line.partition("\t")
        if tab and who: person[name] = who
    have, seen = {4: {}, 6: {}}, {}
    for line in lines:
        f = line.rstrip("\n").split("\t")
        if len(f) < 3: continue
        try: a = ipaddress.ip_address(f[2])
        except ValueError: continue
        # (a device that belongs to nobody, as a guest's does, is someone of its own)
        seen.setdefault(a, set()).add(("person", person[f[1]]) if f[1] in person else ("device", f[1]))
        if f[1] in person: have[a.version].setdefault(person[f[1]], set()).add(a)
    # an address that more than one of them has had (kept for one, in use by another) opens nothing
    return {v: [(a, b) for addrs in people.values() for a in sorted(addrs) for b in sorted(addrs)
                if a != b and len(seen[a]) == 1 and len(seen[b]) == 1] for v, people in have.items()}


def rules(want):
    on = lambda k: want.get(k) == "on"
    nobody = want.get("nobody", "65534")
    nets = {v: subnets(v) for v in (4, 6)}
    allowed = pairs(sys.stdin) if on("apart") and on("same") else {4: [], 6: []}
    fam = {4: "ip", 6: "ip6"}
    sets, forward, output, pre, out, post = [], [], [], [], [], []
    for v in (4, 6):
        f = fam[v]; kind = "ipv%d_addr" % v
        if on("internals"): sets.append("set cloud%d { type %s; flags interval; elements = { %s }; }" % (v, kind, ", ".join(CLOUD[v])))
        if nets[v]: sets.append("set vpn%d { type %s; flags interval; elements = { %s }; }" % (v, kind, ", ".join(nets[v])))
        to = "%s daddr" % f
        # what the VPNs that are programs here (Reality, Hysteria2, Shadowsocks, TUIC) open for a device leaves the server
        # as the user nobody; answers to a device that called one of them aren't new
        prog = 'meta skuid %s oifname != "lo" %s' % (nobody, to)
        # (the server itself isn't one of them, and what's led to the resolver below still has its old way out here)
        mine = sorted({str(i.ip) for i in interfaces() if i.version == v})
        if mine and (on("apart") or on("internals")): output.append("meta skuid %s %s { %s } accept" % (nobody, to, ", ".join(mine)))
        if nets[v] and on("apart"):
            if allowed[v]:
                sets.append("set same%d { type %s . %s; elements = { %s }; }" % (v, kind, kind, ", ".join("%s . %s" % p for p in allowed[v])))
                forward.append("%s saddr . %s daddr @same%d accept" % (f, f, v))
            forward.append("%s saddr @vpn%d %s @vpn%d drop" % (f, v, to, v))
            output.append("%s @vpn%d ct state new drop" % (prog, v))
        if on("internals"):
            # (names may be looked up there: some servers' own DNS is on such an address, and their VPN's is that one)
            for src, chain, tail in ([("%s saddr @vpn%d %s" % (f, v, to), forward, "drop")] if nets[v] else []) + [(prog, output, "drop")]:
                for p in ("udp", "tcp"): chain.append("%s @cloud%d %s dport 53 accept" % (src, v, p))
                chain.append("%s @cloud%d %s" % (src, v, tail))
        ip = want.get("dns%d" % v, "")
        if on("dns"):
            there = "dnat %s to %s" % (f, "[%s]:53" % ip if v == 6 else "%s:53" % ip)
            for p in ("udp", "tcp"):
                if ip:
                    if nets[v]: pre.append("%s saddr @vpn%d %s dport 53 %s" % (f, v, p, there))
                    out.append("meta skuid %s meta nfproto ipv%d %s dport 53 %s" % (nobody, v, p, there))
                elif v == 6 and on("own6") and own6():
                    out.append("meta skuid %s meta nfproto ipv6 %s dport 53 dnat ip6 to [::1]:53" % (nobody, p))
                # what still goes past the resolver isn't let out: a question on a connection from before (only a new one is
                # led), or over IPv6 where nothing here answers that (a device asks over IPv4 then)
                if nets[v]: forward.insert(0, "%s saddr @vpn%d %s dport 53 drop" % (f, v, p))
    if on("dns"): post = ['meta skuid %s oifname != "lo" %s dport 53 drop' % (nobody, p) for p in ("udp", "tcp")]
    t = ["table inet %s" % TABLE, "delete table inet %s" % TABLE]
    if not (forward or output or pre): return "\n".join(t) + "\n"
    chain = lambda name, hook, body: ["  chain %s {" % name, "    type %s; policy accept;" % hook] + ["    " + b for b in body] + ["  }"]
    t += ["table inet %s {" % TABLE] + ["  " + s for s in sets]
    if forward: t += chain("forward", "filter hook forward priority -5", forward)
    if output: t += chain("output", "filter hook output priority -5", output)
    if pre: t += chain("dns", "nat hook prerouting priority -105", pre)
    if out: t += chain("dns_own", "nat hook output priority -105", out)
    if post: t += chain("dns_out", "filter hook postrouting priority 90", post)
    return "\n".join(t + ["}"]) + "\n"


def own6():
    """Whether the server's own DNS servers are all IPv6 ones: what its programs ask is led to the resolver on ::1 then.
    (Not when one of them is on ::1 itself, or there is no ::1)"""
    try:
        with open("/etc/resolv.conf", encoding="utf-8", errors="replace") as f: them = re.findall(r"(?m)^\s*nameserver\s+([^\s%]+)", f.read())
        lo = subprocess.run(["ip", "-6", "-o", "addr", "show", "dev", "lo"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError): return False
    return bool(them) and all(":" in a for a in them) and "::1" not in them and " ::1/128" in lo


def unbound(provider, ip):
    name, addrs = PROVIDERS[provider]
    six, here6 = ip6(), own6()
    bundle = next((p for p in ("/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt",
                               "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem") if os.path.exists(p)), "/etc/ssl/cert.pem")
    # who may ask: the VPNs' devices, and this server itself (the VPNs that are programs ask from its own addresses)
    try: own = subprocess.run(["ip", "-o", "addr", "show"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError): own = ""
    ask = set(subnets(4) + subnets(6) + ["127.0.0.0/8", "::1/128"])
    for m in re.finditer(r"\binet6? ([0-9a-fA-F.:]+)", own):
        try: a = ipaddress.ip_address(m.group(1))
        except ValueError: continue
        if not a.is_link_local: ask.add("%s/%d" % (a, a.max_prefixlen))
    lines = ["# written by vpn-privacy; changes here are lost", "server:"]
    opt = lambda k, v: lines.append("  %s: %s" % (k, v))
    for a in [ip] + ([six] if six else []) + (["::1"] if here6 else []): opt("interface", a)
    opt("ip-freebind", "yes")               # (its address is the VPN's, which may come up later)
    opt("do-ip6", "yes" if six or here6 else "no")
    for n in sorted(ask): opt("access-control", n + " allow")
    for k, v in (("do-daemonize", "no"), ("pidfile", '""'), ("chroot", '""'), ("directory", '"/etc/unbound"'), ("username", '"unbound"'),
                 ("use-syslog", "no"), ("logfile", '""'), ("verbosity", "0"), ("log-queries", "no"), ("log-replies", "no"),
                 ("module-config", '"iterator"'), ("num-threads", "1"), ("msg-cache-size", "8m"), ("rrset-cache-size", "16m"),
                 ("prefetch", "yes"), ("serve-expired", "yes"), ("serve-expired-ttl", "3600"), ("qname-minimisation", "no"),
                 ("hide-identity", "yes"), ("hide-version", "yes"), ("tls-cert-bundle", '"%s"' % bundle)): opt(k, v)
    # (names that only mean something at home aren't sent out; the rest goes to the provider, over TLS, and nowhere else)
    lines += ["remote-control:", "  control-enable: no", "forward-zone:", '  name: "."', "  forward-tls-upstream: yes", "  forward-first: no"]
    lines += ["  forward-addr: %s@853#%s" % (a, name) for a in addrs]
    return "\n".join(lines) + "\n"


def ask(ip, src=None):
    """(a few names, so that one that's gone or blocked says nothing about the resolver)"""
    for name in ("example.com", "www.wikipedia.org", "www.apple.com"):
        n = secrets.randbits(16)
        q = struct.pack(">HHHHHH", n, 0x0100, 1, 0, 0, 0) + b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\0\0\1\0\1"
        with socket.socket(socket.AF_INET6 if ":" in ip else socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.settimeout(3)
            try:
                if src: s.bind((src, 0))
                s.sendto(q, (ip, 53)); r = s.recv(4096)
            except OSError: continue
        if len(r) > 12 and r[:2] == q[:2] and r[3] & 15 == 0 and struct.unpack(">H", r[6:8])[0] > 0: return True
    return False


if __name__ == "__main__":
    what, args = (sys.argv[1:2] or [""])[0], sys.argv[2:]
    if what == "rules": sys.stdout.write(rules(dict(a.split("=", 1) for a in args)))
    elif what == "unbound": sys.stdout.write(unbound(*args))
    elif what == "ip6": print(ip6())
    elif what == "ask": sys.exit(0 if all(ask(args[0], a) for a in args[1:] or [None] if a or not args[1:]) else 1)
    else: sys.exit(__doc__)
