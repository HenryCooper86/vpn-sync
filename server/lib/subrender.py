#!/usr/bin/env python3
"""Turns a device's links (vless, hysteria2, ss, tuic) into a subscription.

  subrender.py [--mode MODE] [--direct FILE] [--sites FILE] OUTDIR LABEL=FILE...
                                       reads links from each FILE, one a line; LABEL names the server. FILE of
                                       --sites: what one device chose (see choice), instead of the other two
  subrender.py sites [--mode MODE] [--direct FILE] [--sites FILE]      says what is chosen: SITES, SITE and SITEGROUP lines
  subrender.py choose MODE [ITEM...]   a file for --sites, checked, on standard output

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
        # (without support-x25519mlkem768 Clash Meta leaves that key share out of its browser's greeting, and Xray's Reality
        # doesn't know it for a device of its own: "REALITY authentication failed", whatever the cover site has)
        return dict(base, name=f"{label} Reality", type="vless", uuid=l.username, network="tcp", tls=True,
                    servername=q["sni"], **flow, **{"client-fingerprint": q.get("fp", "chrome"),
                    "reality-opts": {"public-key": q["pbk"], "short-id": q["sid"], "support-x25519mlkem768": True}})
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


# What a device can send one way or the other with one tap. By name in a list of our own, so that the answer to "where
# does a site go?" is the same in every app and no app's site database has to know a word (one it doesn't know would
# stop the whole profile). China is that and the apps' own database of Chinese sites and addresses.
GROUPS = {
    "cn": "cn 163.com 360.com alipay.com aliyun.com amap.com baidu.com bilibili.com bytedance.com ctrip.com dangdang.com dianping.com "
          "didiglobal.com douban.com douyin.com eastmoney.com gitee.com huawei.com iqiyi.com jd.com kuaishou.com meituan.com mi.com "
          "netease.com pinduoduo.com qq.com sina.com sohu.com suning.com taobao.com tencent.com tmall.com toutiao.com weibo.com "
          "weixin.com xiaohongshu.com xiaomi.com ximalaya.com youku.com zhihu.com",
    "streaming": "netflix.com netflix.net nflxext.com nflximg.com nflximg.net nflxso.net nflxvideo.net youtube.com youtu.be youtube-nocookie.com "
                 "youtubei.googleapis.com googlevideo.com ytimg.com ggpht.com disneyplus.com disney-plus.net dssott.com bamgrid.com "
                 "disneystreaming.com primevideo.com amazonvideo.com aiv-cdn.net pv-cdn.net hbomax.com max.com hbo.com hbomaxcdn.com "
                 "hulu.com hulustream.com huluim.com spotify.com scdn.co spotifycdn.com spotify.link tv.apple.com twitch.tv ttvnw.net "
                 "jtvnw.net dazn.com crunchyroll.com paramountplus.com peacocktv.com bbc.co.uk bbci.co.uk abema.tv viki.com vimeo.com vimeocdn.com",
    "ai": "openai.com chatgpt.com oaistatic.com oaiusercontent.com sora.com anthropic.com claude.ai claude.com claudeusercontent.com "
          "gemini.google.com aistudio.google.com generativelanguage.googleapis.com notebooklm.google.com deepmind.google perplexity.ai pplx.ai "
          "copilot.microsoft.com githubcopilot.com grok.com x.ai mistral.ai midjourney.com huggingface.co hf.co poe.com character.ai cursor.com",
    "social": "facebook.com facebook.net fbcdn.net fb.com fb.me messenger.com instagram.com cdninstagram.com threads.net threads.com whatsapp.com "
              "whatsapp.net wa.me x.com twitter.com twimg.com t.co telegram.org telegram.me t.me tdesktop.com telesco.pe reddit.com redd.it "
              "redditstatic.com redditmedia.com linkedin.com licdn.com pinterest.com pinimg.com snapchat.com sc-cdn.net tiktok.com tiktokv.com "
              "tiktokcdn.com discord.com discord.gg discordapp.com discordapp.net tumblr.com bsky.app bsky.social mastodon.social line.me",
}
SITE = re.compile(r"(?=.{4,120}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]")


def choice(text):
    """What a device chose: the first line is everything, but (these go direct) or only (only these use the VPN), then a
    group (@cn) or a site a line. None when it isn't one."""
    lines = [x.strip().lower() for x in text.splitlines() if x.strip()]
    if not lines or lines[0] not in ("everything", "but", "only"):
        return None
    items = []
    for x in lines[1:]:
        if (x[1:] in GROUPS if x[:1] == "@" else SITE.fullmatch(x)) and x not in items:
            items.append(x)
    return lines[0], items[:300]


def chosen(mode, direct_domains):
    """The same for a device that chose nothing: what goes for the whole server."""
    direct = [d for d in direct_domains if SITE.fullmatch(d)]
    if mode == "global":
        return ("but", direct) if direct else ("everything", [])
    if mode == "streaming":
        return "only", ["@streaming", "@ai"]
    return "but", ["@cn"] + direct


def rules_of(mode, items):
    """The rules of one device's choice. Private addresses never go through the VPN."""
    base = ["GEOSITE,private,DIRECT", "GEOIP,private,DIRECT,no-resolve"]
    if mode == "everything":
        return base + ["MATCH,VPN"]
    way, rest = ("DIRECT", "VPN") if mode == "but" else ("VPN", "DIRECT")
    # (the device's own sites first, then the groups; China's addresses last, as those have to be looked up)
    names = [x for x in items if x[0] != "@"] + [d for g in GROUPS if "@" + g in items for d in GROUPS[g].split()]
    out = [f"DOMAIN-SUFFIX,{d},{way}" for d in dict.fromkeys(names)]
    if "@cn" in items:
        out += [f"GEOSITE,cn,{way}", f"GEOIP,CN,{way}"]
    return base + out + [f"MATCH,{rest}"]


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


def render(sources, mode="china-direct", direct_domains=(), sites=None):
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
        "rules": rules_of(*sites) if sites else rules_for(mode, direct_domains),
    }
    if sites:
        # what goes direct is looked up where this device's other apps look it up, not at a resolver abroad
        conf["dns"]["direct-nameserver"] = ["system"]
    return base64.b64encode(("\n".join(links) + "\n").encode()).decode(), yaml(conf)


def main():
    args = sys.argv[1:]
    if args[:1] == ["choose"]:
        want = list(dict.fromkeys(x.lower() for x in args[2:]))
        got = choice("\n".join([args[1]] + want)) if len(args) > 1 else None
        bad = [x for x in want if not got or x not in got[1]]
        if not got or bad or (got[0] == "everything") == bool(want):
            raise SystemExit("not a site or a group: " + bad[0] if got and bad else "choose: everything, or but/only and at least one site or group")
        print("\n".join([got[0]] + got[1]))
        return
    say = args[:1] == ["sites"]
    args = args[1:] if say else args
    mode, direct_file, sites = "china-direct", None, None
    while len(args) >= 2 and args[0] in ("--mode", "--direct", "--sites"):
        if args[0] == "--mode":
            mode = args[1]
        elif args[0] == "--direct":
            direct_file = args[1]
        elif os.path.isfile(args[1]):
            sites = choice(open(args[1], encoding="utf-8", errors="replace").read())
        args = args[2:]
    out = args[0] if args else ""
    src = []
    for a in args[1:]:
        label, path = a.split("=", 1)
        if os.path.isfile(path):
            src.append((label, open(path, encoding="utf-8", errors="replace").read()))
    domains = []
    if direct_file and os.path.isfile(direct_file):
        domains = [x.strip().lower() for x in open(direct_file, encoding="utf-8", errors="replace") if x.strip() and not x.strip().startswith("#")]
    if say:
        how, items = sites or chosen(mode, domains)
        print("SITES\t%s\t%s" % (how, "device" if sites else "server"))
        for x in items:
            print("SITE\t" + x)
        for g in GROUPS:
            print("SITEGROUP\t%s\t%s" % (g, GROUPS[g]))
        return
    links, clash = render(src, mode=mode, direct_domains=domains, sites=sites)
    os.makedirs(out, exist_ok=True)
    for name, text in (("links", links), ("clash.yaml", clash)):
        tmp = os.path.join(out, "." + name)
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, 0o640); os.replace(tmp, os.path.join(out, name))


if __name__ == "__main__":
    main()
