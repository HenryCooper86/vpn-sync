#!/usr/bin/env python3
"""Turns a device's links (vless, hysteria2, ss, tuic) into a subscription.

  subrender.py OUTDIR LABEL=FILE...    reads links from each FILE, one a line; LABEL names the server

Writes OUTDIR/links (base64 list, for apps that only take links) and OUTDIR/clash.yaml (the same
servers, the fastest one that answers picked automatically, and the routing: private and Chinese
destinations direct, everything else through the VPN). YAML is written as JSON, which YAML
includes, so no value can break out of its quotes.
"""
import base64, json, os, sys, urllib.parse as u


def node(link, label):
    l = u.urlparse(link)
    q = dict(u.parse_qsl(l.query))
    if l.scheme not in ("vless", "hysteria2", "ss", "tuic") or not l.hostname or not l.port:
        raise ValueError("not a link this can use")
    base = {"server": l.hostname, "port": l.port, "udp": True}
    if l.scheme == "vless":
        return dict(base, name=f"{label} Reality", type="vless", uuid=l.username, network="tcp", tls=True,
                    flow=q["flow"], servername=q["sni"], **{"client-fingerprint": q.get("fp", "chrome"),
                    "reality-opts": {"public-key": q["pbk"], "short-id": q["sid"]}})
    if l.scheme == "hysteria2":
        return dict(base, name=f"{label} Hysteria2", type="hysteria2", password=u.unquote(l.username),
                    obfs=q["obfs"], sni=q["sni"], alpn=["h3"], **{"obfs-password": q["obfs-password"],
                    "skip-cert-verify": q.get("insecure") == "1"})
    if l.scheme == "ss":
        pad = l.username + "=" * (-len(l.username) % 4)
        method, pw = base64.urlsafe_b64decode(pad).decode().split(":", 1)
        return dict(base, name=f"{label} Shadowsocks", type="ss", cipher=method, password=pw)
    return dict(base, name=f"{label} TUIC", type="tuic", uuid=l.username, password=u.unquote(l.password or ""),
                sni=q["sni"], alpn=["h3"], **{"congestion-controller": q.get("congestion_control", "bbr"),
                "udp-relay-mode": q.get("udp_relay_mode", "native"), "skip-cert-verify": q.get("allow_insecure") == "1"})


def render(sources):
    links, nodes, names = [], [], set()
    for label, text in sources:
        for link in (x.strip() for x in text.splitlines()):
            if not link:
                continue
            try:
                n = node(link, label)
            except (KeyError, ValueError, TypeError):
                continue                       # one bad link doesn't take the rest down
            if n["name"] in names:
                continue
            names.add(n["name"]); nodes.append(n)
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
        "rules": ["GEOSITE,private,DIRECT", "GEOIP,private,DIRECT,no-resolve", "GEOSITE,cn,DIRECT", "GEOIP,CN,DIRECT", "MATCH,VPN"],
    }
    return base64.b64encode(("\n".join(links) + "\n").encode()).decode(), json.dumps(conf, indent=1, ensure_ascii=False)


def main():
    out = sys.argv[1]
    src = []
    for a in sys.argv[2:]:
        label, path = a.split("=", 1)
        if os.path.isfile(path):
            src.append((label, open(path, encoding="utf-8").read()))
    links, clash = render(src)
    os.makedirs(out, exist_ok=True)
    for name, text in (("links", links), ("clash.yaml", clash)):
        tmp = os.path.join(out, "." + name)
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, 0o640); os.replace(tmp, os.path.join(out, name))


if __name__ == "__main__":
    main()
