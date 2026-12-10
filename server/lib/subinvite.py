#!/usr/bin/env python3
"""One-time setup pages: what's on them, and how long each one works (vpn-sub and subserve use this).

  subinvite.py render OUT NAME SERVER SECONDS|keep [--info HASH] [KIND LABEL FILE]... < subscription address
        writes a device's page. KIND: wireguard, openvpn, amneziawg (a profile) or link (LABEL names
        it). The address may be empty. "keep": as long as OUT itself still works. 66: nothing to show.
        HASH: its subscription token's, for what it has left
  subinvite.py list PAGES OPENED
        <hash> <name> <expires epoch> <first opened epoch | 0> of each page that still works
  subinvite.py userinfo INFO TOKENS < vpn-usage report
        what each device has left, for its subscription's subscription-userinfo header and its page:
        INFO/<sha256 of its token>.json, for a device with a limit or a last day; the others' go.
        Each file has its own device's numbers and nothing else

A page is one file, PAGES/<sha256 of its token>.json: the two texts (the button, and what it opens) in
both languages, the profiles to download, and when it was made. The token isn't in it: the pages'
links are relative ("?file=wireguard"). What the device has left is filled in when the page is served,
from INFO (the page names its file). Names, links and addresses are escaped, and no link is ever
made from them, but for the one into Hiddify, made from a subscription address only when it's one of
ours (https://HOST:PORT/s/TOKEN).
"""
import base64, hashlib, html, json, os, re, subprocess, sys, time, urllib.parse

WINDOW = 15 * 60          # seconds a page stays after it was first opened
KINDS = ("wireguard", "openvpn", "amneziawg")
LANGS = ("en", "zh")
HASH = re.compile(r"[0-9a-f]{64}")


# ---- how long
# A time is (clock, seconds since boot, which boot). The clock can be set back, and time since boot can't:
# within one boot the longer of the two counts, after a reboot the clock does, and a time that's still to
# come is one that's over.
def now():
    try:
        with open("/proc/uptime") as f: up = int(float(f.read().split()[0]))
        with open("/proc/sys/kernel/random/boot_id") as f: boot = f.read().strip()
    except (OSError, ValueError, IndexError):
        up, boot = 0, "-"
    return [int(time.time()), up, boot]


def age(then, at=None):
    at = at or now()
    a = at[0] - then[0]
    if at[2] == then[2] != "-" and at[1] >= then[1]:          # (a container's uptime can start again within a boot)
        a = max(a, at[1] - then[1])
    return max(a, 0) if a >= -60 else float("inf")


# The first-opened mark is a symbolic link that leads nowhere; its target is the time. Making one either
# happens whole or not at all, and only for the first of two presses. Reading it never follows anything
# (the folder is the one place the unprivileged server can write, and root reads it too).
MARK = re.compile(r"([0-9]{1,12}),([0-9]{1,12}),([0-9a-f-]{1,40})")


def opened(path):
    """When it was first opened, or None. A mark that can't be read is one of long ago."""
    try:
        t = os.readlink(path)
    except FileNotFoundError:
        return None
    except OSError:
        return [0, 0, "-"]
    m = MARK.fullmatch(t)
    return [int(m.group(1)), int(m.group(2)), m.group(3)] if m else [0, 0, "-"]


def mark(path):
    """Opened now, unless it was already. Raises OSError when that can't be written down."""
    try:
        os.symlink("%d,%d,%s" % tuple(now()), path)
        d = os.open(os.path.dirname(path), os.O_RDONLY)
        try: os.fsync(d)          # also after a power cut
        finally: os.close(d)
    except FileExistsError:
        pass
    return opened(path)


def load(pages, h):
    """The page, when its time isn't over."""
    try:
        with open(os.path.join(pages, h + ".json"), encoding="utf-8") as f: p = json.load(f)
        return p if age(p["made"]) < p["seconds"] else None
    except (OSError, ValueError, KeyError, TypeError, IndexError):
        return None


def works(p, first):
    return bool(p) and (first is None or age(first) < WINDOW)


# ---- what a device has left: root writes it from vpn-usage's numbers, the file server reads it
# Its own limit counts (of the day or the month, whichever has less left), and its last day or its
# person's, whichever is earlier, as vpn-usage pauses it. A person's limit isn't in it: that would
# tell how much the person's other devices used.
DAY = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
FIELDS = ("upload", "download", "total", "expire")          # (upload: from the device)


def userinfo(info, tokens, report):
    """INFO/<hash>.json for each device with a limit or a last day; the others' go. A report that
    isn't whole (no USAGEAT first) changes nothing: 65."""
    rows = [line.rstrip("\n").split("\t") for line in report]
    if not rows or rows[0][0] != "USAGEAT":
        return 65
    usage, limit, last, person, plast = {}, {}, {}, {}, {}
    for r in rows[1:]:
        try:
            if r[0] == "USAGE" and len(r) >= 6: usage[r[1]] = [int(x) for x in r[2:6]]
            elif r[0] == "LIMIT": limit[r[1]] = (int(r[2]), int(r[3]))
            elif r[0] == "EXPIRY" and DAY.fullmatch(r[2]): last[r[1]] = r[2]
            elif r[0] == "PERSON": person[r[1]] = r[2]
            elif r[0] == "PEXPIRY" and DAY.fullmatch(r[2]): plast[r[1]] = r[2]
        except (IndexError, ValueError):
            continue

    def left(n):
        td, tu, md, mu = usage.get(n, (0, 0, 0, 0))
        daily, monthly = limit.get(n, (0, 0))
        days = [d for d in (last.get(n), plast.get(person.get(n))) if d]
        ways = [(monthly - md - mu, 0, "month", mu, md, monthly)] if monthly > 0 else []
        if daily > 0: ways.append((daily - td - tu, 1, "day", tu, td, daily))
        if not ways and not days: return None
        _, _, period, up, down, total = min(ways) if ways else (0, 0, "month", mu, md, 0)
        r = {"upload": up, "download": down, "period": period}
        if total: r["total"] = total
        if days:
            r["day"] = min(days)
            y, m, d = map(int, r["day"].split("-"))
            r["expire"] = int(time.mktime((y, m, d + 1, 0, 0, 0, 0, 0, -1)))          # when that day is over, in TZ
        return r

    want = {}
    try:
        with open(tokens) as f:
            for line in f:
                n, _, t = line.rstrip("\n").partition("\t")
                r = left(n) if n and t else None
                if r: want[hashlib.sha256(t.encode()).hexdigest()] = json.dumps(r, sort_keys=True)
    except FileNotFoundError:          # no device has an address yet
        pass
    rc = 0
    for f in os.listdir(info):
        if f[-5:] != ".json" or f[:-5] not in want:
            try: os.unlink(os.path.join(info, f))
            except OSError: pass
    for h, text in want.items():
        path = os.path.join(info, h + ".json")
        try:
            with open(path, encoding="utf-8") as f:
                if f.read() == text: continue
        except OSError:
            pass
        tmp = os.path.join(info, ".new-%d-%s" % (os.getpid(), h))
        try:
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o640)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                os.fchmod(fd, 0o640)          # (its group is its folder's)
                f.write(text)
            os.replace(tmp, path)
        except OSError:          # (the folder went: subscriptions were turned off)
            rc = 1
    return rc


def left(info, h):
    """What the device whose token has this hash has left, or None."""
    if not info or not isinstance(h, str) or not HASH.fullmatch(h):
        return None
    try:
        with open(os.path.join(info, h + ".json"), encoding="utf-8") as f: r = json.load(f)
        out = {k: r[k] for k in FIELDS if k in r}
        if not {"upload", "download"} <= out.keys() or not all(type(v) is int and 0 <= v < 10 ** 18 for v in out.values()):
            return None
        out["period"] = "day" if r.get("period") == "day" else "month"
        if isinstance(r.get("day"), str) and DAY.fullmatch(r["day"]): out["day"] = r["day"]
        return out
    except (OSError, ValueError, TypeError, AttributeError):
        return None


def header(r):
    """The subscription-userinfo header's value."""
    return "; ".join("%s=%d" % (k, r[k]) for k in FIELDS if k in r)


# ---- what's on it
STYLE = """
:root{color-scheme:light dark;--bg:#f4f5f2;--card:#fff;--ink:#1a211d;--soft:#57615b;--line:#dde1dc;--go:#0b6b4a;--on:#fff;--tint:#e6f1ec}
@media(prefers-color-scheme:dark){:root{--bg:#121614;--card:#1b211e;--ink:#e9eeea;--soft:#a0aca5;--line:#323b36;--go:#57c79b;--on:#06291c;--tint:#20332b}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.55 system-ui,-apple-system,"Segoe UI",Roboto,"PingFang SC","Microsoft YaHei","Noto Sans CJK SC",sans-serif;overflow-wrap:anywhere;-webkit-text-size-adjust:100%}
main{max-width:640px;margin:0 auto;padding:16px 16px 48px}
form{margin:0}
.lang{display:flex;gap:4px;justify-content:flex-end}
.lang a,.lang button,.lang b{font:inherit;font-size:15px;line-height:44px;padding:0 12px;border:0;background:none;color:var(--go);cursor:pointer;text-decoration:underline;text-underline-offset:3px}
.lang b{color:var(--soft);text-decoration:none;font-weight:400}
h1{font-size:28px;line-height:1.2;margin:12px 0 8px;letter-spacing:-.01em}
h2{font-size:21px;line-height:1.3;margin:0 0 4px}
p{margin:0 0 12px}
.soft{color:var(--soft)}
.note{background:var(--tint);border-radius:12px;padding:12px 16px;margin:16px 0}
.note p:last-child{margin:0}
nav{display:flex;flex-wrap:wrap;gap:8px;margin:16px 0}
nav a{line-height:44px;padding:0 16px;border:1px solid var(--line);border-radius:22px;background:var(--card);color:inherit;text-decoration:none}
section{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:20px 16px;margin:16px 0}
.go{display:block;width:100%;min-height:54px;margin:12px 0;padding:13px 16px;border:0;border-radius:12px;background:var(--go);color:var(--on);font:inherit;font-weight:600;line-height:28px;text-align:center;text-decoration:none;cursor:pointer}
.go.alt{background:var(--tint);color:var(--go)}
[hidden]{display:none!important}
figure{margin:16px 0;text-align:center}
figure img{width:260px;max-width:100%;height:auto;background:#fff;border:8px solid #fff;border-radius:12px;image-rendering:pixelated}
figcaption{color:var(--soft);font-size:15px;margin-top:6px}
progress{display:block;width:100%;height:10px;margin:8px 0 0;accent-color:var(--go)}
code{display:block;background:var(--bg);border:1px solid var(--line);border-radius:10px;padding:10px 12px;font:14px/1.5 ui-monospace,Menlo,Consolas,monospace;word-break:break-all;-webkit-user-select:all;user-select:all}
details{border-top:1px solid var(--line)}
details:last-child{border-bottom:1px solid var(--line)}
summary{cursor:pointer;padding:12px 2px;min-height:48px;font-weight:600}
ol{margin:0 0 16px;padding-left:24px}
li{margin:0 0 8px}
a{color:var(--go)}
.warn{background:#fff3cd;color:#664d03}@media(prefers-color-scheme:dark){.warn{background:#3a2f12;color:#f7d774}}
.tag{display:inline-block;margin-left:8px;padding:1px 8px;border-radius:99px;background:var(--tint);color:var(--go);font-size:13px;font-weight:600;vertical-align:middle}
.mine{border-left:3px solid var(--go);padding-left:10px}
:focus-visible{outline:3px solid var(--go);outline-offset:2px}
""".replace("\n", "")

# copy buttons + device-aware guide highlighting + in-app browser warning
SCRIPT = """
document.querySelectorAll('button[data-copy]').forEach(function(b){
b.hidden=false;
b.addEventListener('click',function(){
var t=document.getElementById(b.dataset.copy),was=b.textContent;
function ok(){b.textContent=b.dataset.done;setTimeout(function(){b.textContent=was},2000)}
function old(){var r=document.createRange(),s=getSelection();r.selectNodeContents(t);s.removeAllRanges();s.addRange(r);try{if(document.execCommand('copy'))ok()}catch(e){}}
if(navigator.clipboard)navigator.clipboard.writeText(t.textContent).then(ok,old);else old();
})});
(function(){
var u=navigator.userAgent||'',os='';
if(/AppleTV|GoogleTV|Android TV|SMART-TV|Tizen|Web0S|BRAVIA|\\bAFT/i.test(u))os='tv';
else if(/iPhone|iPad|iPod/i.test(u)||(/Macintosh/i.test(u)&&navigator.maxTouchPoints>1))os='ios';
else if(/Android/i.test(u))os='android';
else if(/Macintosh|Mac OS X/i.test(u))os='mac';
else if(/Windows/i.test(u))os='windows';
if(/MicroMessenger|WeChat|QQ\\/|DingTalk|Line\\/|FBAN|FBAV|Instagram|Telegram/i.test(u)){var w=document.getElementById('inapp');if(w)w.hidden=false;}
if(!os)return;
var m=document.querySelector('main'),tag=m&&m.dataset?m.dataset.this:'';
document.querySelectorAll('section').forEach(function(sec){
var first=sec.querySelector('details[data-os]'),d=sec.querySelector('details[data-os="'+os+'"]');
if(!d)return;
d.open=true;d.className='mine';
if(first&&first!==d)sec.insertBefore(d,first);
if(tag){var b=document.createElement('b');b.className='tag';b.textContent=tag;d.querySelector('summary').appendChild(b);}
});
})();
""".strip().replace("\n", "")

CSP = ("default-src 'none'; img-src data:; style-src 'unsafe-inline'; form-action 'self'; script-src 'sha256-%s'; base-uri 'none'; frame-ancestors 'none'"
       % base64.b64encode(hashlib.sha256(SCRIPT.encode()).digest()).decode())
HEADERS = (("Cache-Control", "no-store"), ("Content-Security-Policy", CSP), ("Referrer-Policy", "no-referrer"),
           ("X-Robots-Tag", "noindex, nofollow"), ("X-Content-Type-Options", "nosniff"), ("X-Frame-Options", "DENY"))

OS_KEYS = ("ios", "android", "mac", "windows", "tv")
PLATFORMS = (("iPhone, iPad", "iPhone、iPad"), ("Android", "安卓"), ("Mac", "Mac"), ("Windows", "Windows"), ("TV", "电视"))
REGION = ("It isn't in the App Store of mainland China: sign in there with an Apple ID of another region.",
          "中国大陆区 App Store 里没有：请在 App Store 登录其他地区的 Apple ID。")
WG = ("WireGuard", ("Fast and simple. The first to try outside mainland China.", "速度快，最简单。在中国大陆以外优先用它。"), (
    ((("Install “WireGuard” from the App Store.", "在 App Store 安装 WireGuard。"), REGION,
      ("Press “Download the profile” above, then Download.", "点上面的“下载配置文件”，再点“下载”。"),
      ("In WireGuard: +, Create from file or archive, and pick the file in Downloads.", "打开 WireGuard：点 +，选“导入配置或压缩包”，在“下载”文件夹里选这个文件。"),
      ("Allow the VPN configuration, then turn the switch on.", "允许添加 VPN 配置，然后打开开关。"))),
    ((("Install “WireGuard” from the Play Store, or from wireguard.com/install.", "在 Play 商店安装 WireGuard，或者从 wireguard.com/install 下载。"),
      ("Press “Download the profile” above.", "点上面的“下载配置文件”。"),
      ("In WireGuard: +, Import from file or archive, and pick the file in Downloads.", "打开 WireGuard：点 +，选“从文件或压缩包导入”，在“下载”文件夹里选这个文件。"),
      ("Turn the switch on and allow the VPN.", "打开开关，允许 VPN 连接。"))),
    ((("Install “WireGuard” from the Mac App Store.", "在 Mac App Store 安装 WireGuard。"), REGION,
      ("Press “Download the profile” above.", "点上面的“下载配置文件”。"),
      ("In WireGuard: Import tunnel(s) from file, pick the file, then Activate.", "打开 WireGuard：点“从文件导入隧道”，选这个文件，然后点“启用”。"))),
    ((("Install WireGuard from wireguard.com/install.", "从 wireguard.com/install 安装 WireGuard。"),
      ("Press “Download the profile” above.", "点上面的“下载配置文件”。"),
      ("In WireGuard: Import tunnel(s) from file, pick the file, then Activate.", "打开 WireGuard：点“从文件导入隧道”，选这个文件，然后点“连接”。"))),
    ((("Android TV, Google TV: install “WireGuard” from the Play Store.", "Android TV、Google TV：在 Play 商店安装 WireGuard。"),
      ("Put the downloaded profile on a USB stick, plug it into the TV, and in WireGuard press + and pick it.", "把下载的配置文件放到 U 盘，插到电视上，在 WireGuard 里点 + 选择它。"),
      ("Apple TV and other TVs: use the subscription address below if there is one.", "Apple TV 和其他电视：如果下面有订阅地址，请用订阅地址。"))),
))
OVPN = ("OpenVPN", ("For networks where WireGuard doesn't connect.", "WireGuard 连不上的网络用它。"), (
    ((("Install “OpenVPN Connect” from the App Store.", "在 App Store 安装 OpenVPN Connect。"), REGION,
      ("Press “Download the profile” above, then Download.", "点上面的“下载配置文件”，再点“下载”。"),
      ("In OpenVPN Connect: Upload File, Browse, and pick the file in Downloads. Press Connect.", "打开 OpenVPN Connect：Upload File，Browse，在“下载”文件夹里选这个文件，然后点 Connect。"))),
    ((("Install “OpenVPN Connect” from the Play Store, or from openvpn.net/client.", "在 Play 商店安装 OpenVPN Connect，或者从 openvpn.net/client 下载。"),
      ("Press “Download the profile” above.", "点上面的“下载配置文件”。"),
      ("In OpenVPN Connect: Upload File, Browse, and pick the file in Downloads. Press Connect.", "打开 OpenVPN Connect：Upload File，Browse，在“下载”文件夹里选这个文件，然后点 Connect。"))),
    ((("Install OpenVPN Connect from openvpn.net/client.", "从 openvpn.net/client 安装 OpenVPN Connect。"),
      ("Press “Download the profile” above, and drag the file onto OpenVPN Connect. Press Connect.", "点上面的“下载配置文件”，把文件拖到 OpenVPN Connect 里，然后点 Connect。"))),
    ((("Install OpenVPN Connect from openvpn.net/client.", "从 openvpn.net/client 安装 OpenVPN Connect。"),
      ("Press “Download the profile” above, and drag the file onto OpenVPN Connect. Press Connect.", "点上面的“下载配置文件”，把文件拖到 OpenVPN Connect 里，然后点 Connect。"))),
    ((("Android TV, Google TV: install “OpenVPN for Android” from the Play Store.", "Android TV、Google TV：在 Play 商店安装 OpenVPN for Android。"),
      ("Put the downloaded profile on a USB stick, plug it into the TV, and import it in the app.", "把下载的配置文件放到 U 盘，插到电视上，在应用里导入。"))),
))
AWG = ("AmneziaWG", ("WireGuard made hard to recognise, for networks that block it.", "更难被识别的 WireGuard，用在屏蔽它的网络里。"), tuple(
    ((("Install “AmneziaWG” (or “AmneziaVPN”). The WireGuard app can't use this profile.", "安装 AmneziaWG（或 AmneziaVPN）。WireGuard 应用不能用这个配置文件。"),)
     + ((REGION,) if apple else ())
     + (("Press “Download the profile” above, and import the file in the app. Turn it on.", "点上面的“下载配置文件”，在应用里导入它，然后打开开关。"),))
    for apple in (True, False, True, False)) + (
    ((("Android TV, Google TV: install “AmneziaWG”, and import the profile from a USB stick.", "Android TV、Google TV：安装 AmneziaWG，从 U 盘导入配置文件。"),)),))
SUB = ("Subscription", ("The one to use in mainland China. The app fetches changes by itself.", "在中国大陆请用这个。应用会自动更新。"), (
    ((("Install Shadowrocket (paid), or Streisand or V2Box (free), from the App Store.", "在 App Store 安装 Shadowrocket（付费），或者 Streisand、V2Box（免费）。"), REGION,
      ("Press “Copy the address” above.", "点上面的“复制地址”。"),
      ("Shadowrocket: +, Type: Subscribe, and paste the address into URL. Streisand and V2Box: +, then import from the clipboard.", "Shadowrocket：点 +，类型选 Subscribe，把地址粘贴到 URL。Streisand 和 V2Box：点 +，从剪贴板导入。"),
      ("Pick a server and connect.", "选一个服务器，连接。"))),
    ((("Install Hiddify (hiddify.com, or the Play Store) or V2Box.", "安装 Hiddify（hiddify.com 或 Play 商店）或 V2Box。"),
      ("Press “Copy the address” above.", "点上面的“复制地址”。"),
      ("In the app: +, then add from the clipboard. Connect.", "在应用里点 +，从剪贴板添加，然后连接。"))),
    ((("Install Hiddify (hiddify.com), or Streisand or V2Box from the Mac App Store.", "安装 Hiddify（hiddify.com），或者在 Mac App Store 安装 Streisand、V2Box。"),
      ("Press “Copy the address” above.", "点上面的“复制地址”。"),
      ("In the app: +, then add from the clipboard. Connect.", "在应用里点 +，从剪贴板添加，然后连接。"))),
    ((("Install Hiddify (hiddify.com).", "安装 Hiddify（hiddify.com）。"),
      ("Press “Copy the address” above.", "点上面的“复制地址”。"),
      ("In Hiddify: New profile, then Add from clipboard. Connect.", "在 Hiddify 里：新建配置，从剪贴板添加，然后连接。"))),
    ((("Apple TV: install Shadowrocket. Android TV, Google TV: install Hiddify.", "Apple TV：安装 Shadowrocket。Android TV、Google TV：安装 Hiddify。"),
      ("Add the address there: scan the QR code, or enter it with the TV's remote app on a phone.", "在电视上添加地址：扫描二维码，或者用手机上的电视遥控应用输入。"))),
))
T = {
    "title": ("VPN setup", "VPN 设置"),
    "ask": ("This page sets up the VPN on one device. Open it on that device if you can.", "这个页面用来在一台设备上设置 VPN。最好就在那台设备上打开。"),
    "once": ("It opens once. After you press the button it can be opened for 15 more minutes, then it's gone.", "它只能打开一次。按下按钮后 15 分钟内还可以再打开，之后就失效了。"),
    "open": ("Open the setup page", "打开设置页面"),
    "h1": ("VPN for %s", "%s 的 VPN"),
    "server": ("Server: %s", "服务器：%s"),
    "keep": ("The codes and files here work like a password for the VPN. Don't pass them on.", "这里的二维码和文件相当于 VPN 的密码，请不要转给别人。"),
    "gone": ("This page is gone 15 minutes after it was first opened. Set up one of these now; you don't need them all.", "这个页面在第一次打开 15 分钟后失效。请现在就设置，选一种就够了。"),
    "inapp": ("A download doesn't start? Open this page in Safari or Chrome instead of inside a chat app.", "下载没有反应？请不要在聊天应用里打开，改用 Safari 或 Chrome。"),
    "jump": ("Ways to connect", "连接方式"),
    "down": ("Download the profile", "下载配置文件"),
    "scan": ("This page is on another screen? Scan this in the app (%s).", "页面开在别的屏幕上？用应用（%s）扫描。"),
    "copy": ("Copy the address", "复制地址"),
    "tap": ("Add it to Hiddify", "添加到 Hiddify"),
    "tapwhy": ("Hiddify is on this device? This adds the address to it in one go.", "这台设备上装了 Hiddify？点这里直接把地址添加进去。"),
    "copylink": ("Copy the link", "复制链接"),
    "done": ("Copied", "已复制"),
    "links": ("Single links", "单个链接"),
    "linkwhy": ("For an app that takes links but no subscription address: copy one, then import from the clipboard.", "有的应用只能用链接，不能用订阅地址：复制一个，再从剪贴板导入。"),
    "linkapp": ("Shadowrocket, Streisand, V2Box and Hiddify can use them.", "Shadowrocket、Streisand、V2Box、Hiddify 都能用。"),
    "qr": ("QR code", "二维码"),
    "sub": ("Subscription", "订阅地址"),
    "this": ("This device", "当前设备"),
    "leftmonth": ("%s of %s left this month", "本月还剩 %s（共 %s）"),
    "leftday": ("%s of %s left today", "今天还剩 %s（共 %s）"),
    "lastday": ("last day %s", "最后一天是%s"),
    "lastonly": ("Last day: %s", "最后一天：%s"),
    "used": ("Used", "已用"),
}
MONTHS = ("January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December")
LEFT = "<!--left-->"          # where what the device has left goes, when the page is served
# a subscription address of ours, and only that, goes into the link that opens Hiddify
OURS = re.compile(r"https://(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\]):[0-9]{1,5}/s/[A-Za-z0-9_-]{43}")
SITES = re.compile(r"\b(wireguard\.com/install|openvpn\.net/client|hiddify\.com)\b")
esc = html.escape


def png(data):
    """A QR code as an image for the page, when it fits in one."""
    try:
        p = subprocess.run(["qrencode", "-t", "PNG", "-s", "6", "-m", "3", "-o", "-"], input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20)
    except (OSError, subprocess.SubprocessError):
        return ""
    return base64.b64encode(p.stdout).decode() if p.returncode == 0 and p.stdout[:4] == b"\x89PNG" else ""


def size(b):
    """As vpn-usage says it: 1.5 GB."""
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if b < 1024 or unit == "TB": break
        b /= 1024
    if unit == "B": return "%d B" % b
    t = "%.1f" % b
    return "%s %s" % (t[:-2] if t.endswith(".0") else t, unit)


def left_html(r, lang):
    """What the device has left, as a line and a bar on its page."""
    i = LANGS.index(lang)
    if not r: return ""
    parts, bar = [], ""
    if r.get("total"):
        used = r["upload"] + r["download"]
        parts.append(T["leftday" if r["period"] == "day" else "leftmonth"][i] % (size(max(r["total"] - used, 0)), size(r["total"])))
        bar = '<progress max="1000" value="%d" aria-label="%s"></progress>' % (min(used * 1000 // r["total"], 1000), esc(T["used"][i]))
    if r.get("day"):
        y, m, d = map(int, r["day"].split("-"))
        year = y != time.localtime().tm_year
        if i: day = ("%d年" % y if year else "") + "%d月%d日" % (m, d)
        else: day = "%d %s" % (d, MONTHS[m - 1]) + (" %d" % y if year else "")
        parts.append(T["lastday" if parts else "lastonly"][i] % day)
    return '<div class="note"><p>%s</p>%s</div>' % (esc(("，" if i else ", ").join(parts)), bar) if parts else ""


class Page:
    def __init__(self, lang):
        self.i = LANGS.index(lang)
        self.lang = lang

    def t(self, key): return T[key][self.i]

    def site(self, text):          # our own texts only
        return SITES.sub(lambda m: '<a href="https://%s%s" target="_blank" rel="noopener noreferrer">%s</a>'
                         % ("www." if m.group(1).startswith("wire") else "", m.group(1), m.group(1)), esc(text))

    def whole(self, body, script=False):
        return ('<!doctype html><html lang="%s"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
                '<meta name="format-detection" content="telephone=no"><title>%s</title><style>%s</style></head><body><main data-this="%s">%s</main>%s</body></html>\n'
                % (("en", "zh-Hans")[self.i], esc(self.t("title")), STYLE, esc(self.t("this")), body, "<script>%s</script>" % SCRIPT if script else ""))

    def langs(self, again):
        """The language switch: on the open page it opens the page again."""
        r = ""
        for code, name in zip(LANGS, ("English", "简体中文")):
            if code == self.lang: r += "<b>%s</b>" % name
            elif again: r += '<form method="post" action="?lang=%s"><button>%s</button></form>' % (code, name)
            else: r += '<a href="?lang=%s">%s</a>' % (code, name)
        return '<div class="lang">%s</div>' % r

    def ask(self):
        return self.whole('%s<h1>%s</h1><p>%s</p><p class="soft">%s</p><form method="post" action="?lang=%s"><button class="go">%s</button></form>'
                          % (self.langs(False), esc(self.t("title")), esc(self.t("ask")), esc(self.t("once")), self.lang, esc(self.t("open"))))

    def qr(self, image, apps):
        return image and ('<figure><img src="data:image/png;base64,%s" alt="%s"><figcaption>%s</figcaption></figure>'
                          % (image, esc(self.t("qr")), esc(self.t("scan") % apps)))

    def copy(self, ident, text, label):
        return ('<code id="%s" translate="no">%s</code><button class="go" type="button" hidden data-copy="%s" data-done="%s">%s</button>'
                % (ident, esc(text), ident, esc(self.t("done")), esc(label)))

    def steps(self, guide):
        return "".join(
            '<details data-os="%s"><summary>%s</summary><ol>%s</ol></details>' % (os_id, esc(p[self.i]), "".join("<li>%s</li>" % self.site(s[self.i]) for s in steps))
            for os_id, p, steps in zip(OS_KEYS, PLATFORMS, guide))

    def tap(self, address, server):
        """The button that hands the address to Hiddify (hiddify://import/ADDRESS#NAME), for one of ours."""
        if not OURS.fullmatch(address): return ""
        return ('<a class="go alt" href="%s">%s</a><p class="soft">%s</p>'
                % (esc("hiddify://import/%s#%s" % (address, urllib.parse.quote(server, safe=""))), esc(self.t("tap")), esc(self.t("tapwhy"))))

    def open(self, name, server, files, address, links):
        cards = []          # id, what it's called, what's in it
        if address:
            cards.append(("sub", self.t("sub"), SUB[1], self.copy("a0", address[0], self.t("copy")) + self.tap(address[0], server)
                          + self.qr(address[1], "Shadowrocket, Hiddify") + self.steps(SUB[2])))
        for kind, (title, why, guide), app in (("wireguard", WG, "WireGuard"), ("openvpn", OVPN, ""), ("amneziawg", AWG, "AmneziaWG")):
            if kind not in files: continue
            cards.append((kind, title, why, '<a class="go" href="?file=%s" download>%s</a>' % (kind, esc(self.t("down"))) + self.qr(files[kind][2], app) + self.steps(guide)))
        # the fast one first, as its text says
        cards.sort(key=lambda c: ["wireguard", "sub", "amneziawg", "openvpn"].index(c[0]))
        if links:
            body = "".join("<details%s><summary>%s</summary>%s%s</details>" % (" open" if not cards and len(links) == 1 else "", esc(label), self.copy("l%d" % n, text, self.t("copylink")), self.qr(image, "Shadowrocket, V2Box"))
                           for n, (label, text, image) in enumerate(links))
            cards.append(("links", self.t("links"), T["linkwhy"] if address else T["linkapp"], body))
        nav = "".join('<a href="#%s">%s</a>' % (c[0], esc(c[1])) for c in cards)
        body = "".join('<section id="%s"><h2>%s</h2><p class="soft">%s</p>%s</section>' % (c[0], esc(c[1]), esc(c[2][self.i]), c[3]) for c in cards)
        return self.whole('%s<h1>%s</h1><p class="soft">%s</p>%s<div class="note"><p>%s</p><p>%s</p></div><div class="note warn" id="inapp" hidden><p>%s</p></div>%s%s<p class="soft">%s</p>'
                          % (self.langs(True), esc(self.t("h1") % name), esc(self.t("server") % server), LEFT, esc(self.t("gone")), esc(self.t("keep")), esc(self.t("inapp")),
                             '<nav aria-label="%s">%s</nav>' % (esc(self.t("jump")), nav) if len(cards) > 1 else "", body, esc(self.t("inapp"))), True)


def render(out, name, server, life, items, address, info=None):
    files, links = {}, []
    for kind, label, path in items:
        with open(path, "rb") as f: data = f.read(200000)
        if kind in KINDS:
            # (a profile's whole text as a code: the .ovpn is too long for one)
            files[kind] = [name + (".ovpn" if kind == "openvpn" else ".conf"), base64.b64encode(data).decode(), "" if kind == "openvpn" else png(data)]
        else:
            for text in (x.strip() for x in data.decode("utf-8", "replace").splitlines()):
                if text: links.append((label, text, png(text.encode())))
    if not files and not links and not address:
        return 66
    if life == "keep":
        with open(out, encoding="utf-8") as f: old = json.load(f)
        made, seconds = old["made"], old["seconds"]
    else:
        made, seconds = now(), int(life)
    address = (address, png(address.encode())) if address else None
    page = {"name": name, "made": made, "seconds": seconds, "files": {k: v[:2] for k, v in files.items()}, "info": info if info and HASH.fullmatch(info) else None,
            "ask": {l: Page(l).ask() for l in LANGS}, "page": {l: Page(l).open(name, server, files, address, links) for l in LANGS}}
    tmp = os.path.join(os.path.dirname(out), ".new-" + os.path.basename(out))
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o640)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            os.fchmod(fd, 0o640)          # (its group is its folder's)
            json.dump(page, f)
        os.replace(tmp, out)
    except BaseException:
        if os.path.exists(tmp): os.unlink(tmp)
        raise
    return 0


def main(a):
    info = a[6] if a[:1] == ["render"] and a[5:6] == ["--info"] and len(a) >= 7 else None
    if info: a = a[:5] + a[7:]
    if a[:1] == ["render"] and len(a) >= 5 and len(a) % 3 == 2:
        items = [a[i:i + 3] for i in range(5, len(a), 3)]
        return render(a[1], a[2], a[3], a[4], items, sys.stdin.read().strip(), info)
    if a[:1] == ["userinfo"] and len(a) == 3:
        return userinfo(a[1], a[2], sys.stdin)
    if a[:1] == ["list"] and len(a) == 3:
        rows = []
        for f in os.listdir(a[1]):
            h = f[:-5]
            p = load(a[1], h) if f.endswith(".json") and HASH.fullmatch(h) else None
            first = opened(os.path.join(a[2], h))
            if works(p, first):
                rows.append((p["name"], h, p["made"][0] + p["seconds"], first[0] if first else 0))
        for name, h, end, first in sorted(rows):
            print(h, name, end, first, sep="\t")
        return 0
    print(__doc__, file=sys.stderr)
    return 64


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
