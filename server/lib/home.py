"""What vpn-home needs worked out: its firewall, its names, and what there is at home.
  home.py range                        a /24 for home's things that nothing on this server uses
  home.py free RANGE                   exit 0 when nothing on this server uses that one (a backup's)
  home.py lan CIDR                     the network, as it's written, or exit 1 when it isn't a home's
  home.py rules RANGE < "name<TAB>address" of each device that's let in and of each that isn't ("+" or "-" first)
                                       the nftables table, as text
  home.py unbound RANGE UPSTREAM...    the settings of the resolver that knows the .home names
  home.py scan LAN IFACE               FOUND <address> <kind> <name|-> of what answers there
  home.py listen ADDRESS PORT FILE     keeps what the home computer says about itself: <epoch> <network> <its name>
DEVICES in the environment is the file of what was found: address, kind, name, label, number, on|off."""
import errno, ipaddress, os, re, secrets, select, socket, struct, subprocess, sys, time

TABLE, MARK = "vpnsync_home", "0x5648"
NAME = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?")
PRIVATE = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
# what a port that answers says about the thing behind it, the most telling first
PORTS = [(9100, "printer"), (631, "printer"), (554, "camera"), (8554, "camera"), (8123, "smart"), (32400, "media"), (8096, "media"),
         (5000, "files"), (445, "files"), (548, "files"), (2049, "files"), (3389, "computer"), (5900, "computer"), (22, "computer"),
         (80, "web"), (443, "web"), (8080, "web")]


def lan(text):
    """A home's network: private, and small enough to look through."""
    try: n = ipaddress.ip_network(text.strip(), strict=False)
    except ValueError: return None
    return n if n.version == 4 and 22 <= n.prefixlen <= 29 and any(n.network_address in p for p in PRIVATE) else None


def used():
    out = []
    for args in (["ip", "-4", "-o", "addr", "show"], ["ip", "-4", "route", "show", "table", "all"]):
        try: t = subprocess.run(args, stdout=subprocess.PIPE, universal_newlines=True, timeout=10).stdout
        except (OSError, subprocess.SubprocessError): continue
        for m in re.finditer(r"\b(\d+\.\d+\.\d+\.\d+(?:/\d+)?)", t):
            try: n = ipaddress.ip_network(m.group(1), strict=False)
            except ValueError: continue
            if n.prefixlen: out.append(n)
    return out


def free_range():
    have = used()
    for i in range(80, 112):
        n = ipaddress.ip_network("10.%d.77.0/24" % i)
        if not any(n.overlaps(h) for h in have): return str(n)
    return ""


def devices():
    """What was found: (address, kind, name, label, number, on)."""
    out = []
    try:
        with open(os.environ.get("DEVICES") or os.devnull, encoding="utf-8", errors="replace") as f: lines = f.read().splitlines()
    except OSError: return out
    for line in lines:
        f = line.split("\t")
        if len(f) != 6 or not f[4].isdigit() or not 10 <= int(f[4]) <= 250 or not NAME.fullmatch(f[2]): continue
        try: a = ipaddress.IPv4Address(f[0])
        except ValueError: continue
        out.append((str(a), f[1], f[2], f[3], int(f[4]), f[5] == "on"))
    return out


def rules(net):
    net = ipaddress.ip_network(net)
    yes, no = set(), set()
    for line in sys.stdin:
        f = line.rstrip("\n").split("\t")
        if len(f) != 3: continue
        try: a = ipaddress.IPv4Address(f[2])
        except ValueError: continue
        (yes if f[0] == "+" else no).add(a)
    # (an address that one who isn't let in has had as well opens nothing)
    let = [str(a) for a in sorted(yes - no)]
    on = [(str(net[n]), a) for a, _, _, _, n, shared in devices() if shared]
    me = str(net[1])
    t = ["table inet %s" % TABLE, "delete table inet %s" % TABLE, "table inet %s {" % TABLE]
    if let: t.append("  set let { type ipv4_addr; elements = { %s }; }" % ", ".join(let))
    if on:
        t.append("  set there { type ipv4_addr; elements = { %s }; }" % ", ".join(v for v, _ in on))
        t.append("  map home { type ipv4_addr : ipv4_addr; elements = { %s }; }" % ", ".join("%s : %s" % p for p in on))
    chain = lambda name, hook, body: ["  chain %s {" % name, "    type %s; policy accept;" % hook] + ["    " + b for b in body] + ["  }"]
    if let and on:
        # (marked before its address becomes the one at home: that may be a network this server is in as well)
        t += chain("marked", "filter hook prerouting priority -150", ["ip saddr @let ip daddr @there meta mark set %s" % MARK])
        t += chain("inward", "nat hook prerouting priority -110", ["ip saddr @let udp dport 53 dnat ip to %s:5354" % me, "ip saddr @let tcp dport 53 dnat ip to %s:5354" % me,
                                                             "ip saddr @let dnat ip to ip daddr map @home"])
    t += chain("forward", "filter hook forward priority -6",
               ['iifname "wghome" ct state established,related accept', 'iifname "wghome" drop',
                'oifname "wghome" meta mark != %s drop' % MARK, 'oifname "wghome" tcp flags syn tcp option maxseg size set rt mtu'])
    # home answers; it doesn't call this server, but to say where it is
    t += chain("input", "filter hook input priority -6",
               ['iifname "wghome" ct state established,related accept', 'iifname "wghome" ip daddr %s udp dport 5186 accept' % me, 'iifname "wghome" drop',
                # (what else is on this address is for nobody: only the names are, and those for who's let in)
                *(["ip saddr @let ip daddr %s udp dport 5354 accept" % me, "ip saddr @let ip daddr %s tcp dport 5354 accept" % me] if let else []),
                "ip daddr %s drop" % me])
    # the VPNs that are programs call from this server itself, for anybody: only the look around (opened) goes there from here
    t += chain("away", "filter hook output priority -6", ['oifname "wghome" meta mark != %s drop' % MARK])
    # (before the VPN installers' own rule, which would send it with the server's public address)
    t += chain("outward", "nat hook postrouting priority 90", ['oifname "wghome" masquerade'])
    return "\n".join(t + ["}"]) + "\n"


def unbound(net, up):
    net = ipaddress.ip_network(net)
    lines = ["# written by vpn-home; changes here are lost", "server:"]
    opt = lambda k, v: lines.append("  %s: %s" % (k, v))
    opt("interface", "%s@5354" % net[1])
    for k, v in (("access-control", "0.0.0.0/0 allow"), ("ip-freebind", "yes"), ("do-ip6", "no"), ("do-daemonize", "no"), ("pidfile", '""'), ("chroot", '""'),
                 ("directory", '"/etc/unbound"'), ("username", '"unbound"'), ("use-syslog", "no"), ("logfile", '""'), ("verbosity", "0"),
                 ("log-queries", "no"), ("log-replies", "no"), ("module-config", '"iterator"'), ("num-threads", "1"), ("msg-cache-size", "4m"),
                 ("rrset-cache-size", "8m"), ("prefetch", "yes"), ("qname-minimisation", "no"), ("hide-identity", "yes"), ("hide-version", "yes"),
                 ("do-not-query-localhost", "no"), ("local-zone", '"home." static')): opt(k, v)
    for _, _, name, _, n, on in devices():
        if on: opt("local-data", '"%s.home. 60 IN A %s"' % (name, net[n]))
    lines += ["remote-control:", "  control-enable: no", "forward-zone:", '  name: "."', "  forward-first: no"]
    lines += ["  forward-addr: %s" % ipaddress.ip_address(a) for a in up]
    return "\n".join(lines) + "\n"


# ---- looking around at home
def opened(iface, kind=socket.SOCK_STREAM):
    s = socket.socket(socket.AF_INET, kind); s.setblocking(False)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, iface.encode() + b"\0")
    s.setsockopt(socket.SOL_SOCKET, 36, int(MARK, 16))          # (SO_MARK: what the rules let out from here)
    return s


def knock(iface, todo, wait):
    """Which of these (address, port) let someone in, and which addresses answered at all."""
    yes, alive, todo, busy = set(), set(), list(todo)[::-1], {}
    poll = select.poll()
    while todo or busy:
        while todo and len(busy) < 400:
            a, p = todo.pop()
            try: s = opened(iface)
            except OSError:
                if not busy: raise          # (not too many at once: there's no way home any more)
                todo.append((a, p)); break
            e = s.connect_ex((a, p))
            if e not in (0, errno.EINPROGRESS): s.close(); continue
            busy[s.fileno()] = (s, a, p, time.monotonic() + wait); poll.register(s, select.POLLOUT)
        for fd, _ in poll.poll(50):
            s, a, p, _ = busy.pop(fd); poll.unregister(fd)
            e = s.getsockopt(socket.SOL_SOCKET, socket.SO_ERROR); s.close()
            if e == 0: yes.add((a, p)); alive.add(a)
            elif e == errno.ECONNREFUSED: alive.add(a)
        now = time.monotonic()
        for fd in [fd for fd, b in busy.items() if b[3] < now]:
            poll.unregister(fd); busy.pop(fd)[0].close()
    return yes, alive


def question(name, kind=12):
    return struct.pack(">HHHHHH", secrets.randbits(16), 0x0100, 1, 0, 0, 0) + b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\0" + struct.pack(">HH", kind, 1)


def label(d, at, deep=0):
    out = []
    while deep < 10 and at < len(d):
        n = d[at]
        if n == 0: return out, at + 1
        if n >= 192:
            if at + 1 >= len(d): break
            return out + label(d, (n & 63) << 8 | d[at + 1], deep + 1)[0], at + 2
        out.append(d[at + 1:at + 1 + n].decode("utf-8", "replace")); at += 1 + n
    return out, len(d)


def pointer(d):
    """The name in an answer to a PTR question."""
    try:
        q, n = struct.unpack(">HH", d[4:8]); at = 12
        for _ in range(q): at = label(d, at)[1] + 4
        for _ in range(n):
            at = label(d, at)[1]; kind, _, _, size = struct.unpack(">HHIH", d[at:at + 10]); at += 10
            if kind == 12: return label(d, at)[0]
            at += size
    except (struct.error, IndexError): pass
    return []


def names(iface, hosts, router):
    """What they call themselves (mDNS), or what the router calls them."""
    out = {}
    for ask in ("self", "router"):
        want = [h for h in hosts if h not in out]
        if not want: break
        socks = {}
        for h in want:
            try:
                s = opened(iface, socket.SOCK_DGRAM)
                s.sendto(question(".".join(reversed(h.split("."))) + ".in-addr.arpa"), (h, 5353) if ask == "self" else (router, 53)); socks[s] = h
            except OSError: continue
        end = time.monotonic() + 1.5
        while socks and time.monotonic() < end:
            for s in select.select(list(socks), [], [], 0.2)[0]:
                h = socks.pop(s)
                try: p = pointer(s.recv(1500))
                except OSError: p = []
                s.close()
                # (only a name that can be shown and typed)
                n = re.sub(r"[^a-z0-9-]+", "-", (p[0] if p else "").lower()).strip("-")[:32].strip("-")
                if n and NAME.fullmatch(n): out[h] = n
        for s in socks: s.close()
    return out


def scan(net, iface):
    hosts = [str(h) for h in net.hosts()]
    first = [p for p, _ in PORTS if p in (80, 443, 22, 445, 9100, 554)]
    yes, alive = knock(iface, [(h, p) for p in first for h in hosts], 0.8)
    more, _ = knock(iface, [(h, p) for p, _ in PORTS if p not in first for h in sorted(alive)], 1.0)
    yes |= more
    called = names(iface, sorted(alive), str(net[1]))
    for h in sorted(alive, key=ipaddress.ip_address):
        kind = next((k for p, k in PORTS if (h, p) in yes), None)
        if kind == "web" and h == str(net[1]): kind = "router"
        if kind: print("FOUND\t%s\t%s\t%s" % (h, kind, called.get(h, "-")))


def listen(address, port, path):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.setsockopt(socket.SOL_IP, 15, 1); s.bind((address, int(port)))
    was = ""
    while True:
        d = s.recvfrom(300)[0].decode("utf-8", "replace").strip().split(" ")
        if len(d) != 3 or d[0] != "HOME1" or not lan(d[1]): continue
        host = re.sub(r"[^A-Za-z0-9-]", "", d[2])[:32] or "home"
        if (d[1], host) == was and os.path.exists(path): continue          # (taken away by a new setup: said again)
        with open(path + ".new", "w") as f: f.write("%d %s %s\n" % (time.time(), lan(d[1]), host))
        os.replace(path + ".new", path); was = (d[1], host)


if __name__ == "__main__":
    what, args = (sys.argv[1:2] or [""])[0], sys.argv[2:]
    if what == "range": print(free_range())
    elif what == "free":
        n = ipaddress.ip_network(args[0])
        sys.exit(any(n.overlaps(h) for h in used()))
    elif what == "lan":
        n = lan(args[0])
        if not n: sys.exit(1)
        print(n)
    elif what == "rules": sys.stdout.write(rules(args[0]))
    elif what == "unbound": sys.stdout.write(unbound(args[0], args[1:]))
    elif what == "scan": scan(lan(args[0]), args[1])
    elif what == "listen": listen(*args)
    else: sys.exit(__doc__)
