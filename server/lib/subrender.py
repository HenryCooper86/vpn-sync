#!/usr/bin/env python3
"""Turns a device's links (vless, hysteria2, ss, tuic) into a subscription.

  subrender.py OUTDIR LABEL=FILE...    reads links from each FILE, one a line; LABEL names the server

Writes OUTDIR/links (base64 list, for apps that only take links) and OUTDIR/clash.yaml (the same
servers, the fastest one that answers picked automatically, and the routing: private and Chinese
destinations direct, everything else through the VPN). YAML is written as JSON, which YAML
includes, so no value can break out of its quotes.
"""
import base64, json, os, re, sys, urllib.parse as u


def node(link, label):
    l = u.urlparse(link)
    q = dict(u.parse_qsl(l.query))
    if l.scheme not in ("vless", "hysteria2", "ss", "tuic") or not l.hostname or not l.port or not l.username:
        raise ValueError("not a link this can use")
    base = {"server": l.hostname, "port": l.port, "udp": True}
    # the certificate a QUIC add-on is known by: Clash Meta then takes no other server for it, whatever
    # skip-cert-verify says; an app that doesn't know "fingerprint" goes on as before
    pin = {"fingerprint": q["pinSHA256"]} if re.fullmatch(r"[0-9a-f]{64}", q.get("pinSHA256", "")) else {}
    if l.scheme == "vless" and q.get("type") == "xhttp":
        # for the list of links only: a Clash app that doesn't know it would refuse the whole profile
        q["pbk"], q["sid"], q["sni"], q["path"]
        return {"name": f"{label} Reality XHTTP", "type": None}
    if l.scheme == "vless":
        flow = {"flow": q["flow"]} if q.get("flow") else {}
        return dict(base, name=f"{label} Reality", type="vless", uuid=l.username, network="tcp", tls=True,
                    servername=q["sni"], **flow, **{"client-fingerprint": q.get("fp", "chrome"),
                    "reality-opts": {"public-key": q["pbk"], "short-id": q["sid"]}})
    if l.scheme == "hysteria2":
        obfs = {"obfs": q["obfs"], "obfs-password": q["obfs-password"]} if q.get("obfs") else {}
        # (port hopping; an app that doesn't know it uses the port)
        hop = {"ports": q["mport"], "hop-interval": 30} if re.fullmatch(r"[0-9]{4,5}-[0-9]{4,5}", q.get("mport", "")) else {}
        return dict(base, name=f"{label} Hysteria2", type="hysteria2", password=u.unquote(l.username),
                    sni=q["sni"], alpn=["h3"], **obfs, **hop, **pin, **{"skip-cert-verify": q.get("insecure") == "1"})
    if l.scheme == "ss":
        pad = l.username + "=" * (-len(l.username) % 4)
        method, pw = base64.urlsafe_b64decode(pad).decode().split(":", 1)
        return dict(base, name=f"{label} Shadowsocks", type="ss", cipher=method, password=pw)
    return dict(base, name=f"{label} TUIC", type="tuic", uuid=l.username, password=u.unquote(l.password or ""),
                sni=q["sni"], alpn=["h3"], **{"congestion-controller": q.get("congestion_control", "bbr"),
                "udp-relay-mode": q.get("udp_relay_mode", "native"), "skip-cert-verify": q.get("allow_insecure") == "1"}, **pin)


def yaml(conf):
    """JSON, with what JSON allows as is but YAML doesn't written as escapes."""
    return re.sub("[\x7f-\x9f\u2028\u2029\ufeff]", lambda m: "\\u%04x" % ord(m.group()), json.dumps(conf, indent=1, ensure_ascii=False))


def rules_for(mode, direct_domains=()):
    base = ["GEOSITE,private,DIRECT", "GEOIP,private,DIRECT,no-resolve"]
    extra = [f"DOMAIN-SUFFIX,{d},DIRECT" for d in direct_domains if re.fullmatch(r"[a-z0-9.-]{1,120}", d)]
    if mode == "global":
        return base + extra + ["MATCH,VPN"]
    if mode == "streaming":
        return base + extra + [
            "GEOSITE,netflix,VPN", "GEOSITE,disney,VPN", "GEOSITE,youtube,VPN",
            "GEOSITE,openai,VPN", "GEOSITE,anthropic,VPN", "GEOSITE,google,VPN",
            "MATCH,DIRECT",
        ]
    return base + extra + ["GEOSITE,cn,DIRECT", "GEOIP,CN,DIRECT", "MATCH,VPN"]


def render(sources, mode="china-direct", direct_domains=()):
    links, nodes, names = [], [], set()
    for label, text in sources:
        for link in (x.strip() for x in text.splitlines()):
            if not link:
                continue
            try:
                n = node(link, label)
            except (KeyError, ValueError, TypeError) as e:      # one bad link doesn't take the rest down
                print("%s: left out a %s link (%s)" % (label, link.split(":")[0][:12], type(e).__name__), file=sys.stderr)
                continue
            if n["name"] in names:
                continue
            names.add(n["name"])
            if n["type"]:
                nodes.append(n)
            links.append(link.split("#")[0] + "#" + u.quote(n["name"]))
    if not nodes:
        raise SystemExit("no usable links")
    order = [n["name"] for n in nodes]
    conf = {
        "mode": "rule", "log-level": "warning", "ipv6": False,
        "dns": {"enable": True, "enhanced-mode": "fake-ip", "nameserver": ["https://1.1.1.1/dns-query", "https://8.8.8.8/dns-query"],
                "nameserver-policy": {"geosite:cn,private": ["223.5.5.5", "119.29.29.29"]},
                "proxy-server-nameserver": ["223.5.5.5"]},
        "proxies": nodes,
        "proxy-groups": [
            {"name": "VPN", "type": "select", "proxies": ["Fastest"] + order},
            {"name": "Fastest", "type": "url-test", "proxies": order, "interval": 300, "tolerance": 80,
             "url": "https://www.gstatic.com/generate_204"}],
        "rules": rules_for(mode, direct_domains),
    }
    return base64.b64encode(("\n".join(links) + "\n").encode()).decode(), yaml(conf)


def main():
    args = sys.argv[1:]
    mode, direct_file = "china-direct", None
    while len(args) >= 2 and args[0] in ("--mode", "--direct"):
        if args[0] == "--mode":
            mode = args[1]
        elif args[0] == "--direct":
            direct_file = args[1]
        args = args[2:]
    out = args[0]
    src = []
    for a in args[1:]:
        label, path = a.split("=", 1)
        if os.path.isfile(path):
            src.append((label, open(path, encoding="utf-8", errors="replace").read()))
    domains = []
    if direct_file and os.path.isfile(direct_file):
        domains = [x.strip().lower() for x in open(direct_file, encoding="utf-8", errors="replace") if x.strip() and not x.strip().startswith("#")]
    links, clash = render(src, mode=mode, direct_domains=domains)
    os.makedirs(out, exist_ok=True)
    for name, text in (("links", links), ("clash.yaml", clash)):
        tmp = os.path.join(out, "." + name)
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, 0o640); os.replace(tmp, os.path.join(out, name))


if __name__ == "__main__":
    main()
