#!/usr/bin/env python3
"""One-time setup pages: what's on them, and how long each one works (vpn-sub and subserve use this).

  subinvite.py render OUT NAME SERVER SECONDS|keep [--info HASH] [--auto MODE] [KIND LABEL FILE]... < subscription address
        writes a device's page. KIND: wireguard, openvpn, amneziawg (a profile) or link (LABEL names
        it). The address may be empty. "keep": as long as OUT itself still works. 66: nothing to show.
        HASH: its subscription token's, for what it has left. MODE (subauto.py: away, always, mobile):
        a page for connecting automatically instead, with the Wi-Fi networks to trust after the address,
        a line each; "keep" keeps them
  subinvite.py page < token
        the secret of the device's own page (/u/), from its address's token
  subinvite.py list PAGES OPENED
        <hash> <name> <expires epoch> <first opened epoch | 0> of each page that still works
  subinvite.py userinfo INFO TOKENS [USAGE [SERVER]] < vpn-usage report
        for each device with an address, INFO/<sha256 of its token>.json: what it has left (its
        subscription's subscription-userinfo header and its setup page, with a limit or a last day), and
        for its own page what it used each day and hour, its last session, its pause and its hours (from
        vpn-usage's folder USAGE); the others' go. Each file has its own device's numbers and nothing else
  subinvite.py notice FILE show | set [DAYS] | clear | contact ADDRESS | nocontact    (set: the text on stdin)
        what the owner tells everyone, and where to reach them: on every device's page and setup page

A page is one file, PAGES/<sha256 of its token>.json: the two texts (the button, and what it opens) in
both languages, the profiles to download, and when it was made. The token isn't in it: the pages'
links are relative ("?file=wireguard"). What the device has left is filled in when the page is served,
from INFO (the page names its file). Names, links and addresses are escaped, and no link is ever
made from them, but for the one into Hiddify, made from a subscription address only when it's one of
ours (https://HOST:PORT/s/TOKEN).
"""
import base64, hashlib, html, json, os, re, subprocess, sys, time, urllib.parse
sys.path.append(os.path.dirname(os.path.abspath(__file__)))          # (-I leaves it out)
import subauto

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
PAUSES = ("manual", "overage", "daily", "monthly", "expired", "places", "devices", "hours")          # (devices: places, for its person's devices together)
RULE = re.compile(r"([1-7])(?:-([1-7]))? ([0-9]{2}):([0-9]{2})-([0-9]{2}):([0-9]{2})")          # as vpn-usage keeps them
RULES = re.compile(r"[1-7](?:-[1-7])? [0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2}(?:;[1-7](?:-[1-7])? [0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2}){0,6}")
KIND = re.compile(r"[a-z][a-z0-9-]{1,23}")          # wg, ovpn, reality or an add-on's id


def userinfo(info, tokens, report, folder=None, server=""):
    """INFO/<hash>.json for each device with an address: what it has left (with a limit or a last day), and
    for its page what it used each day and hour, when it last used the VPN and why it's paused (from the
    usage folder's files, when it's given). The others' go. A report that isn't whole (no USAGEAT first)
    changes nothing: 65."""
    rows = [line.rstrip("\n").split("\t") for line in report]
    if not rows or rows[0][0] != "USAGEAT":
        return 65
    try:
        at, today = int(rows[0][1]), rows[0][2]
        if not DAY.fullmatch(today): raise ValueError
    except (IndexError, ValueError):
        return 65
    usage, limit, last, person, plast, paused, spec, label = {}, {}, {}, {}, {}, {}, {}, {}
    for r in rows[1:]:
        try:
            if r[0] == "USAGE" and len(r) >= 6: usage[r[1]] = [int(x) for x in r[2:6]]
            elif r[0] == "LIMIT": limit[r[1]] = (int(r[2]), int(r[3]))
            elif r[0] == "EXPIRY" and DAY.fullmatch(r[2]): last[r[1]] = r[2]
            elif r[0] == "PERSON": person[r[1]] = r[2]
            elif r[0] == "PEXPIRY" and DAY.fullmatch(r[2]): plast[r[1]] = r[2]
            elif r[0] == "PAUSED" and r[2] in PAUSES: paused[r[1]] = "devices" if r[2] == "places" and r[4:5] and r[4] else r[2]
            elif r[0] == "HOURS" and RULES.fullmatch(r[2]): spec[r[1]] = r[2]
            elif r[0] == "LABEL" and r[2].strip(): label[r[1]] = r[2].strip()[:40]
        except (IndexError, ValueError):
            continue

    def left(n):
        td, tu, md, mu = usage.get(n, (0, 0, 0, 0))
        daily, monthly = limit.get(n, (0, 0))
        days = [d for d in (last.get(n), plast.get(person.get(n))) if d]
        ways = [(monthly - md - mu, 0, "month", mu, md, monthly)] if monthly > 0 else []
        if daily > 0: ways.append((daily - td - tu, 1, "day", tu, td, daily))
        if not ways and not days: return {}
        _, _, period, up, down, total = min(ways) if ways else (0, 0, "month", mu, md, 0)
        r = {"upload": up, "download": down, "period": period}
        if total: r["total"] = total
        if days:
            r["day"] = min(days)
            y, m, d = map(int, r["day"].split("-"))
            r["expire"] = int(time.mktime((y, m, d + 1, 0, 0, 0, 0, 0, -1)))          # when that day is over, in TZ
        return r

    names = {}          # the hash of its address's token, and u- and its page's: the same file under each
    try:
        with open(tokens) as f:
            for line in f:
                n, _, t = line.rstrip("\n").partition("\t")
                if n and t:
                    names[hashlib.sha256(t.encode()).hexdigest()] = n
                    names["u-" + hashlib.sha256(page_token(t).encode()).hexdigest()] = n
    except FileNotFoundError:          # no device has an address yet
        pass
    days, hours, seen = history(folder, today, set(names.values()))
    y, m, d = map(int, today.split("-"))
    off = lambda t: time.localtime(t).tm_gmtoff          # each time with its own offset: a clock change may lie between
    want, made = {}, {}
    for h, n in names.items():
        if n in made:
            want[h] = made[n]; continue
        td, tu, md, mu = usage.get(n, (0, 0, 0, 0))
        r = left(n)
        r.update({"v": 3, "name": label.get(n, n), "server": server[:40], "date": today, "at": at, "off": off(at),
                  "used": [td, tu, md, mu], "days": days.get(n, [[0, 0]] * 30), "hours": hours.get(n, [[0, 0]] * 24)})
        if n in seen: r["seen"] = seen[n] + [off(seen[n][1]), off(seen[n][2])]
        if n in spec: r["spec"] = spec[n]
        if n in paused:
            why = paused[n]
            until = int(time.mktime((y, m, d + 1, 0, 0, 0, 0, 0, -1)) if why == "daily" else
                        time.mktime((y, m + 1, 1, 0, 0, 0, 0, 0, -1)) if why in ("monthly", "overage") else
                        next_start(spec.get(n, ""), at) if why == "hours" else 0)
            r["paused"] = [why, until, off(until) if until else 0]
        want[h] = made[n] = json.dumps(r, sort_keys=True)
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


def page_token(token):
    """The secret of the device's own page, from its address's: it opens the page, but not the VPN."""
    return base64.urlsafe_b64encode(hashlib.sha256(b"vpn-sync device page\n" + token.encode()).digest()).decode().rstrip("=")


def history(folder, today, names):
    """From vpn-usage's files: each device's last 30 days and today's hours, as [down, up], oldest first, and
    [kind, since, last] of its latest session."""
    days, hours, seen = {}, {}, {}
    if not folder: return days, hours, seen

    def rows(name, width):
        try:
            with open(os.path.join(folder, name), encoding="utf-8", errors="replace") as f:
                for line in f:
                    r = line.rstrip("\n").split("\t")
                    if len(r) >= width and r[0] in names: yield r
        except OSError:
            return

    y, m, d = map(int, today.split("-"))
    for i in range(30):
        day = time.strftime("%Y-%m-%d", time.localtime(time.mktime((y, m, d - 29 + i, 12, 0, 0, 0, 0, -1))))
        for r in rows("day-%s.tsv" % day, 3):
            try: days.setdefault(r[0], [[0, 0] for _ in range(30)])[i] = [int(r[1]), int(r[2])]
            except ValueError: pass
    for r in rows("dhour-%s.tsv" % today, 4):
        try:
            if 0 <= int(r[1]) < 24: hours.setdefault(r[0], [[0, 0] for _ in range(24)])[int(r[1])] = [int(r[2]), int(r[3])]
        except ValueError: pass
    for r in rows("seen.tsv", 4):
        try:
            if KIND.fullmatch(r[1]): seen[r[0]] = [r[1], int(r[2]), int(r[3])]
        except ValueError: pass
    return days, hours, seen


def next_start(spec, at):
    """When the next of these hours begins after at (0: none): "1-5 16:00-21:30;6-7 09:00-24:00", 1 = Monday."""
    lt, best = time.localtime(at), 0
    for rule in spec.split(";") if RULES.fullmatch(spec) else ():
        m = RULE.fullmatch(rule.strip())
        a, b, hh, mm = int(m.group(1)), int(m.group(2) or m.group(1)), int(m.group(3)), int(m.group(4))
        for k in range(8):
            t = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday + k, hh, mm, 0, 0, 0, -1))
            if t > at and a <= time.localtime(t).tm_wday + 1 <= b:
                best = min(best, t) if best else t
                break
    return int(best)


def record(info, h, page=False):
    """The whole file of the device whose token (page: whose page's secret) has this hash, or None."""
    if not info or not isinstance(h, str) or not HASH.fullmatch(h):
        return None
    try:
        with open(os.path.join(info, ("u-" if page else "") + h + ".json"), encoding="utf-8") as f: r = json.load(f)
        return r if isinstance(r, dict) else None
    except (OSError, ValueError):
        return None


def left(info, h):
    """What the device whose token has this hash has left, or None: only one with a limit or a last day."""
    r = record(info, h)
    try:
        out = {k: r[k] for k in FIELDS if k in r}
        if not {"upload", "download"} <= out.keys() or not all(type(v) is int and 0 <= v < 10 ** 18 for v in out.values()):
            return None
        if "total" not in out and "expire" not in out:
            return None
        out["period"] = "day" if r.get("period") == "day" else "month"
        if isinstance(r.get("day"), str) and DAY.fullmatch(r["day"]): out["day"] = r["day"]
        return out
    except (TypeError, AttributeError):
        return None


def header(r):
    """The subscription-userinfo header's value."""
    return "; ".join("%s=%d" % (k, r[k]) for k in FIELDS if k in r)


# ---- what the owner tells everyone (vpn-sub notice): BASE/notice.json, written by root, read when a page is served
NOTICE_MAX = 500
# What a notice's text mustn't have, each a first and a last character: the control characters but the line end, the
# ones that turn the direction of writing around, and the mark for bytes that weren't text.
NOT_TEXT = ((0x00, 0x09), (0x0b, 0x1f), (0x7f, 0x9f), (0x202a, 0x202e), (0x2066, 0x2069), (0xfffd, 0xfffd))
WEB = re.compile(r"https://[A-Za-z0-9.-]{1,253}(?::[0-9]{1,5})?(?:/[A-Za-z0-9._~/?#@!$&()*+,;=%:-]{0,300})?")
MAIL = re.compile(r"[A-Za-z0-9._+-]{1,64}@[A-Za-z0-9-]{1,63}(?:\.[A-Za-z0-9-]{1,63}){1,8}")


def told(path, at=None):
    """{"text", "at", "until"} (until 0: until it's taken away) and {"contact"}, each only when it's there and good."""
    try:
        with open(path, encoding="utf-8") as f: r = json.load(f)
    except (OSError, ValueError, TypeError):
        return {}
    if not isinstance(r, dict): return {}
    out, at = {}, time.time() if at is None else at
    when = lambda x: type(x) is int and 0 <= x < 2 ** 33
    if isinstance(r.get("text"), str) and 0 < len(r["text"]) <= NOTICE_MAX and when(r.get("at")) and when(r.get("until")) and not 0 < r["until"] <= at:
        out.update({k: r[k] for k in ("text", "at", "until")})
    c = r.get("contact")
    if isinstance(c, str) and (WEB.fullmatch(c) or MAIL.fullmatch(c)): out["contact"] = c
    return out


def tell(path, what, *a):
    """notice FILE ...: changes it, or shows it. 64: not something it takes."""
    r = told(path)
    if what == "set" and len(a) <= 1:
        text = "\n".join(line.strip() for line in sys.stdin.buffer.read(8192).decode("utf-8", "replace").replace("\t", " ").splitlines()).strip()
        days = a[0] if a else "0"
        if not text or len(text) > NOTICE_MAX or any(a <= ord(c) <= b for c in text for a, b in NOT_TEXT):
            print("a notice is 1 to %d characters of text" % NOTICE_MAX, file=sys.stderr)
            return 64
        if not re.fullmatch("[0-9]{1,3}", days) or int(days) > 365:
            print("a notice stays for 1 to 365 days (or until it's taken away)", file=sys.stderr)
            return 64
        t = int(time.time())
        r.update({"text": text, "at": t, "until": t + int(days) * 86400 if int(days) else 0})
    elif what == "clear" and not a:
        for k in ("text", "at", "until"): r.pop(k, None)
    elif what == "contact" and len(a) == 1:
        if not (WEB.fullmatch(a[0]) or MAIL.fullmatch(a[0])):
            print("the contact is an https:// address or an e-mail address", file=sys.stderr)
            return 64
        r["contact"] = a[0]
    elif what == "nocontact" and not a:
        r.pop("contact", None)
    elif what != "show" or a:
        return 64
    if what != "show":
        tmp = path + ".new"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o640)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            os.fchmod(fd, 0o640)
            json.dump(r, f)
        os.replace(tmp, path)
    if "text" in r: print("NOTICE", r["at"], r["until"], r["text"].replace("\\", "\\\\").replace("\n", "\\n"), sep="\t")
    if "contact" in r: print("CONTACT", r["contact"], sep="\t")
    return 0


def told_html(r, lang, off=None):
    """The notice as a box on a page ("": there's none)."""
    if "text" not in r: return ""
    i = LANGS.index(lang)
    lt = time.localtime(r["at"]) if off is None else time.gmtime(r["at"] + off)
    day = "%d月%d日" % (lt.tm_mon, lt.tm_mday) if i else "%d %s" % (lt.tm_mday, MONTHS[lt.tm_mon - 1])
    return '<div class="note told"><p>%s</p><p class="soft">%s</p></div>' % (esc(r["text"]).replace("\n", "<br>"), esc(T["told"][i] % day))


def contact_html(r, lang):
    """Where to reach the owner. It's a link made from one of two strict patterns, and escaped all the same."""
    c = r.get("contact")
    if not c: return ""
    web = c.startswith("https://")
    return '<p>%s <a href="%s"%s>%s</a></p>' % (esc(T["contact"][LANGS.index(lang)]), esc(c if web else "mailto:" + c),
                                                ' target="_blank" rel="noopener noreferrer"' if web else "", esc(c[8:].rstrip("/") if web else c))


def titles(name):
    """The headers that give a subscription its name in the app: without one, apps show the end of its address,
    which is the secret."""
    if not isinstance(name, str) or not name: return ()
    return (("profile-title", "base64:" + base64.b64encode(name.encode()).decode()),
            ("Content-Disposition", "attachment; filename*=UTF-8''" + urllib.parse.quote(name, safe="")))


# ---- what's on it
STYLE = """
:root{color-scheme:light dark;--sky:#efedfb,#f4f3fb 55%,#eaeefa;--bg:#f4f3fb;--card:#fff;--ink:#16142d;--soft:#57536f;--line:#dcd9ec;--go:#5b4ee0;--on:#fff;--ac:#4f42cf;--tint:#e9e6fb}
@media(prefers-color-scheme:dark){:root{--sky:#2c245f,#1d1a44 55%,#142142;--bg:#1d1a44;--card:#2b2752;--ink:#f1effc;--soft:#b9b4d6;--line:#453f73;--ac:#b8b0ff;--tint:#3a3474}}
html{min-height:100%;background:linear-gradient(160deg,var(--sky)) var(--bg)}
*{box-sizing:border-box}
body{margin:0;color:var(--ink);font:17px/1.55 system-ui,-apple-system,"Segoe UI",Roboto,"PingFang SC","Microsoft YaHei","Noto Sans CJK SC",sans-serif;overflow-wrap:anywhere;-webkit-text-size-adjust:100%}
main{max-width:640px;margin:0 auto;padding:16px 16px 48px}
form{margin:0}
.lang{display:flex;gap:4px;justify-content:flex-end}
.lang a,.lang button,.lang b{font:inherit;font-size:15px;line-height:44px;padding:0 12px;border:0;background:none;color:var(--ac);cursor:pointer;text-decoration:underline;text-underline-offset:3px}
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
.go{display:block;width:100%;min-height:54px;margin:12px 0;padding:13px 16px;border:0;border-radius:27px;background:var(--go);color:var(--on);font:inherit;font-weight:600;line-height:28px;text-align:center;text-decoration:none;cursor:pointer}
.go.alt{background:var(--tint);color:var(--ac)}
.note .go.alt{background:var(--card)}
.step{display:grid;grid-template-columns:32px 1fr;column-gap:14px}
.step>b{width:32px;height:32px;border-radius:16px;background:var(--go);color:var(--on);font-size:16px;line-height:32px;text-align:center}
.step h2{font-size:19px;line-height:32px;margin:0}
.step p:last-child{margin:0}
.step .go{display:inline-block;width:auto;min-height:48px;margin:0;padding:10px 24px}
.step .go.alt{background:var(--card);border:1px solid var(--line);color:var(--ink)}
[hidden]{display:none!important}
figure{margin:16px 0;text-align:center}
figure img{width:260px;max-width:100%;height:auto;background:#fff;border:8px solid #fff;border-radius:12px;image-rendering:pixelated}
figcaption{color:var(--soft);font-size:15px;margin-top:6px}
progress{display:block;width:100%;height:10px;margin:8px 0 0;accent-color:var(--ac)}
code{display:block;background:var(--bg);border:1px solid var(--line);border-radius:10px;padding:10px 12px;font:14px/1.5 ui-monospace,Menlo,Consolas,monospace;word-break:break-all;-webkit-user-select:all;user-select:all}
details{border-top:1px solid var(--line)}
details:last-child{border-bottom:1px solid var(--line)}
summary{cursor:pointer;padding:12px 2px;min-height:48px;font-weight:600}
ol{margin:0 0 16px;padding-left:24px}
li{margin:0 0 8px}
a{color:var(--ac)}
.warn{background:#fff3cd;color:#664d03}@media(prefers-color-scheme:dark){.warn{background:#3a2f12;color:#f7d774}}
.tag{display:inline-block;margin-left:8px;padding:1px 8px;border-radius:99px;background:var(--tint);color:var(--ac);font-size:13px;font-weight:600;vertical-align:middle}
.told{border-left:4px solid var(--ac)}.told p{margin:0}.told .soft{font-size:14px;margin-top:4px}
.mine{border-left:3px solid var(--ac);padding-left:10px}
:focus-visible{outline:3px solid var(--ac);outline-offset:2px}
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
if(/iPad/i.test(u)||(os==='ios'&&!/iPhone|iPod/i.test(u)))document.querySelectorAll('.dev').forEach(function(x){x.textContent='iPad'});
var on=document.querySelectorAll('[data-on]');
if(on.length&&os){var want=document.querySelector('[data-on="'+os+'"]')?os:'none';on.forEach(function(x){x.hidden=x.dataset.on!==want});}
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
# its stronger disguise: older apps refuse it. Version 3.1 has HeaderProtectionKey; one with S3 only is from before that
AWG3 = (AWG[0], AWG[1], tuple(
    ((("Install “AmneziaVPN”, version 5.0.1.5 or later, or “AmneziaWG”, version 3.1 or later. Older versions, and the WireGuard app, can't use this profile.", "安装 AmneziaVPN 5.0.1.5 或更高版本，或 AmneziaWG 3.1 或更高版本。旧版本和 WireGuard 应用不能用这个配置文件。"),) + steps[1:])
    for steps in AWG[2][:4]) + ((("Android TV, Google TV: install “AmneziaVPN”, version 5.0.1.5 or later, and import the profile from a USB stick.", "Android TV、Google TV：安装 AmneziaVPN 5.0.1.5 或更高版本，从 U 盘导入配置文件。"),),))
AWG2 = (AWG[0], AWG[1], tuple(
    ((("Install “AmneziaVPN”, version 4.8.12.9 or later. Older versions, and the WireGuard app, can't use this profile.", "安装 AmneziaVPN 4.8.12.9 或更高版本。旧版本和 WireGuard 应用不能用这个配置文件。"),) + steps[1:])
    for steps in AWG[2][:4]) + ((("Android TV, Google TV: install “AmneziaVPN”, version 4.8.12.9 or later, and import the profile from a USB stick.", "Android TV、Google TV：安装 AmneziaVPN 4.8.12.9 或更高版本，从 U 盘导入配置文件。"),),))
# (Xray takes only a newer key exchange since 26.9.8, which sing-box knows since 1.14.5: with an older app Reality is silent)
NEWEST = ("If you have it already, update it: older versions can't connect to Reality.", "如果已经安装，请先更新：旧版本连不上 Reality。")
SUB = ("Subscription", ("The one to use in mainland China. The app fetches changes by itself.", "在中国大陆请用这个。应用会自动更新。"), (
    ((("Install Shadowrocket (paid), or Streisand or V2Box (free), from the App Store.", "在 App Store 安装 Shadowrocket（付费），或者 Streisand、V2Box（免费）。"), NEWEST, REGION,
      ("Press “Copy the address” above.", "点上面的“复制地址”。"),
      ("Shadowrocket: +, Type: Subscribe, and paste the address into URL. Streisand and V2Box: +, then import from the clipboard.", "Shadowrocket：点 +，类型选 Subscribe，把地址粘贴到 URL。Streisand 和 V2Box：点 +，从剪贴板导入。"),
      ("Pick a server and connect.", "选一个服务器，连接。"))),
    ((("Install Hiddify (hiddify.com, or the Play Store) or V2Box.", "安装 Hiddify（hiddify.com 或 Play 商店）或 V2Box。"), NEWEST,
      ("Press “Copy the address” above.", "点上面的“复制地址”。"),
      ("In the app: +, then add from the clipboard. Connect.", "在应用里点 +，从剪贴板添加，然后连接。"))),
    ((("Install Hiddify (hiddify.com), or Streisand or V2Box from the Mac App Store.", "安装 Hiddify（hiddify.com），或者在 Mac App Store 安装 Streisand、V2Box。"), NEWEST,
      ("Press “Copy the address” above.", "点上面的“复制地址”。"),
      ("In the app: +, then add from the clipboard. Connect.", "在应用里点 +，从剪贴板添加，然后连接。"))),
    ((("Install Hiddify (hiddify.com).", "安装 Hiddify（hiddify.com）。"), NEWEST,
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
    "mine": ("This device's own page shows what it has used and has left, at any time. Keep it: this setup page is gone soon.",
             "这台设备自己的页面随时显示用了多少、还剩多少。请收藏它：这个设置页面很快就会失效。"),
    "openmine": ("Open this device's page", "打开这台设备的页面"),
    "told": ("From the owner, %s", "管理者的通知，%s"),
    "contact": ("Questions? Ask:", "有问题请联系："),
}
# the page for connecting automatically: {dev} is iPhone or iPad
A = {
    "title": ("Set up this %s", "设置这台 %s"),
    "lead": ("Three steps, then the VPN looks after itself. %s", "三步完成，之后 VPN 会自动开关。%s"),
    "away": ("It turns off at %s.", "连上 %s 时自动关闭。"),
    "always": ("It stays on, on every network.", "在所有网络上都保持开启。"),
    "mobile": ("It turns on with mobile data and leaves Wi-Fi alone.", "用移动数据时自动开启，Wi-Fi 时不开启。"),
    "and": (" and ", " 和 "),
    "get": ("Get WireGuard", "安装 WireGuard"),
    "free": ("It's free in the App Store. Already have it? Go on.", "在 App Store 免费下载。已经装了？直接下一步。"),
    "freeplay": ("It's free in the Play Store. Already have it? Go on.", "在 Play 商店免费下载。已经装了？直接下一步。"),
    "store": ("Open App Store", "打开 App Store"),
    "play": ("Open Play Store", "打开 Play 商店"),
    "file": ("Download your profile", "下载配置文件"),
    "allow": ("Tap Allow when the %s asks.", "%s 询问时点“允许”。"),
    "macfile": ("Allow the download if the browser asks.", "如果浏览器询问，请允许下载。"),
    "down": ("Download Profile", "下载配置文件"),
    "settings": ("Allow it in Settings", "在“设置”里允许"),
    "ios": ("Open Settings and tap <b>Profile Downloaded</b> near the top, then <b>Install</b>. Then open WireGuard once, so that it takes the profile in.",
            "打开“设置”，点靠近顶部的<b>已下载描述文件</b>，再点<b>安装</b>。然后打开一次 WireGuard，让它读取配置。"),
    "mac": ("Open the downloaded file, then System Settings. Search there for <b>Profiles</b>, double-click this one and click <b>Install</b>. Then open WireGuard once, so that it takes the profile in.",
            "打开下载的文件，再打开“系统设置”，搜索<b>描述文件</b>，双击这一个，点<b>安装</b>。然后打开一次 WireGuard，让它读取配置。"),
    "nomac": ("This link is for mobile data only, which a Mac doesn't have. Open it on the iPhone or iPad.", "这个链接只在使用移动数据时生效，Mac 没有移动数据。请在 iPhone 或 iPad 上打开。"),
    "import": ("Then, in WireGuard: +, Import from file or archive, and pick the file in Downloads.", "然后打开 WireGuard：点 +，选“从文件或压缩包导入”，在“下载”文件夹里选这个文件。"),
    "keepon": ("Keep it on", "保持开启"),
    "android": ("Open Settings and search for <b>VPN</b>. Press the gear next to WireGuard and turn on <b>Always-on VPN</b>. Android can't tell one Wi-Fi from another here, so the VPN stays on everywhere.",
                "打开“设置”，搜索 <b>VPN</b>。点 WireGuard 旁边的齿轮，打开<b>始终开启的 VPN</b>。安卓在这里无法区分不同的 Wi-Fi，所以 VPN 会一直开着。"),
    "else": ("This page sets up an iPhone, an iPad, a Mac or an Android phone. Open it on one of those: it still works for 15 minutes.", "这个页面用来设置 iPhone、iPad、Mac 或安卓手机。请在这些设备上打开：15 分钟内还可以打开。"),
    "once": ("This page works once and closes 15 minutes after you open it. It holds your keys, so don't pass it on.", "这个页面只能用一次，打开 15 分钟后关闭。里面有你的密钥，请不要转给别人。"),
}
STORES = {"ios": "https://apps.apple.com/app/wireguard/id1441195209", "mac": "https://apps.apple.com/app/wireguard/id1451685025",
          "android": "https://play.google.com/store/apps/details?id=com.wireguard.android"}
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

    def mine(self, address):
        """The link to the device's own page (/u/ and its own secret), for an address of ours."""
        if not OURS.fullmatch(address): return ""
        own = address[:-46] + "/u/" + page_token(address[-43:])
        return '<div class="note"><p>%s</p><a class="go alt" href="%s">%s</a></div>' % (esc(self.t("mine")), esc(own), esc(self.t("openmine")))

    def open(self, name, server, files, address, links):
        cards = []          # id, what it's called, what's in it
        if address:
            cards.append(("sub", self.t("sub"), SUB[1], self.copy("a0", address[0], self.t("copy")) + self.tap(address[0], server)
                          + self.qr(address[1], "Shadowrocket, Hiddify") + self.steps(SUB[2])))
        for kind, (title, why, guide), app in (("wireguard", WG, "WireGuard"), ("openvpn", OVPN, ""), ("amneziawg", AWG, "AmneziaWG")):
            if kind not in files: continue
            if kind == "amneziawg":
                profile = base64.b64decode(files[kind][1])
                if b"\nHeaderProtectionKey = " in profile: guide, app = AWG3[2], "AmneziaVPN"
                elif b"\nS3 = " in profile: guide, app = AWG2[2], "AmneziaVPN"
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
                          % (self.langs(True), esc(self.t("h1") % name), esc(self.t("server") % server), LEFT + (self.mine(address[0]) if address else ""), esc(self.t("gone")), esc(self.t("keep")), esc(self.t("inapp")),
                             '<nav aria-label="%s">%s</nav>' % (esc(self.t("jump")), nav) if len(cards) > 1 else "", body, esc(self.t("inapp"))), True)

    def auto(self, mode, wifi, files):
        """The page for connecting automatically: three steps, for whichever device it's opened on (the script picks;
        without one it's the iPhone's, with a link to the Mac's profile)."""
        a = lambda k: A[k][self.i]
        dev = '<span class="dev">iPhone</span>'
        names = [esc(w) for w in wifi]
        where = names[0] if len(names) == 1 else ("、" if self.i else ", ").join(names[:-1]) + a("and") + names[-1] if names else ""
        lead = a("lead") % (a(mode) % where if mode == "away" else a(mode))

        def step(n, title, why, button=""):
            return '<section class="step"><b>%d</b><div><h2>%s</h2><p class="soft">%s</p>%s</div></section>' % (n, esc(title), why, button)

        def go(href, label, alt=False):
            return '<p><a class="go%s" href="%s"%s>%s</a></p>' % (" alt" if alt else "", href, ' target="_blank" rel="noopener noreferrer"' if alt else "", esc(label))

        def part(on, title, body, shown=False):
            return '<div data-on="%s"%s><h1>%s</h1>%s</div>' % (on, "" if shown else " hidden", title, body)

        head = '<p class="soft">%s</p>' % lead
        r = part("ios", a("title") % dev, head + step(1, a("get"), "%s %s" % (esc(a("free")), esc(REGION[1]) if self.i else ""), go(STORES["ios"], a("store"), True))
                 + step(2, a("file"), a("allow") % dev, go("?file=iphone", a("down"))) + step(3, a("settings"), a("ios")), True)
        r += part("mac", a("title") % "Mac", (head + step(1, a("get"), "%s %s" % (esc(a("free")), esc(REGION[1]) if self.i else ""), go(STORES["mac"], a("store"), True))
                  + step(2, a("file"), esc(a("macfile")), go("?file=mac", a("down"))) + step(3, a("settings"), a("mac"))) if "mac" in files else '<div class="note"><p>%s</p></div>' % esc(a("nomac")))
        r += part("android", a("title") % ("手机" if self.i else "phone"), '<p class="soft">%s</p>' % (a("lead") % a("always")) + step(1, a("get"), esc(a("freeplay")), go(STORES["android"], a("play"), True))
                  + step(2, a("file"), esc(a("import")), go("?file=wireguard", a("down"))) + step(3, a("keepon"), a("android")))
        r += part("none", esc(self.t("title")), '<div class="note"><p>%s</p></div>' % esc(a("else")))
        if "mac" in files: r += '<noscript><p><a href="?file=mac">Mac: %s</a></p></noscript>' % esc(a("down"))
        return self.whole('%s%s<div class="note warn" id="inapp" hidden><p>%s</p></div>%s<p class="soft">%s</p>'
                          % (self.langs(True), LEFT, esc(self.t("inapp")), r, esc(a("once"))), True)


# ---- the device's own page: what it used and has left, at any time (GET /u/TOKEN; subserve.py)
# It's made when it's asked for, from the device's file, and has no script: it loads again every minute.
CHART = """
.state{display:flex;gap:12px;align-items:center;background:var(--card);border:1px solid var(--line);border-radius:16px;padding:14px 16px;margin:16px 0}
.state p{margin:0}.dot{flex:none;width:12px;height:12px;border-radius:6px;border:2px solid var(--soft)}.on .dot{background:var(--ac);border-color:var(--ac)}
.tiles{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin:16px 0}
.tiles div{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:12px 16px}
.tiles span{display:block;color:var(--soft);font-size:15px}.tiles b{font-size:26px;font-weight:600;font-variant-numeric:tabular-nums}
.chart{display:grid;grid-template-columns:4.5em 1fr;column-gap:8px;margin:16px 0 8px}
.ys{position:relative;height:140px;font-size:12px;color:var(--soft)}.ys span{position:absolute;right:0;transform:translateY(50%);white-space:nowrap}
.plot{height:140px;display:flex;align-items:flex-end;gap:2px;border-bottom:1px solid var(--soft);background:linear-gradient(var(--line),var(--line)) 0 0/100% 1px no-repeat,linear-gradient(var(--line),var(--line)) 0 50%/100% 1px no-repeat}
.plot i{flex:1;height:100%;display:flex;align-items:flex-end;justify-content:center;min-width:0}
.plot b{display:block;width:100%;max-width:24px;background:var(--ac);border-radius:4px 4px 0 0}
.xs{grid-column:2;display:flex;gap:2px;font-size:12px;color:var(--soft);margin-top:4px;height:18px}
.xs span{flex:1;width:0;display:flex;justify-content:center;white-space:nowrap}.xs span:first-child{justify-content:flex-start}.xs span:last-child{justify-content:flex-end}
table{width:100%;border-collapse:collapse;font-size:15px;font-variant-numeric:tabular-nums}th,td{text-align:right;padding:6px 4px;border-bottom:1px solid var(--line)}th:first-child,td:first-child{text-align:left}th{color:var(--soft);font-weight:400}
""".replace("\n", "")
STATUS_HEADERS = (("Cache-Control", "no-store"), ("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"),
                  ("Referrer-Policy", "no-referrer"), ("X-Robots-Tag", "noindex, nofollow"), ("X-Content-Type-Options", "nosniff"), ("X-Frame-Options", "DENY"))
KINDS_SHOWN = {"wg": "WireGuard", "ovpn": "OpenVPN", "reality": "Reality", "amneziawg": "AmneziaWG", "hysteria2": "Hysteria2", "shadowsocks": "Shadowsocks", "tuic": "TUIC"}
WEEKDAYS = (("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"), ("周一", "周二", "周三", "周四", "周五", "周六", "周日"))
S = {
    "title": ("VPN usage", "VPN 用量"),
    "server": ("Server: %s. Only what this device used on this server is here.", "服务器：%s。这里只有这台设备在这台服务器上的用量。"),
    "on": ("In use over %s since %s", "正在通过 %s 使用，%s起"),
    "off": ("Last used the VPN %s", "上次使用 VPN：%s"),
    "never": ("Not used on this server yet", "还没有在这台服务器上用过"),
    "today": ("today at %s", "今天 %s"),
    "yesterday": ("yesterday at %s", "昨天 %s"),
    "tomorrow": ("tomorrow at %s", "明天 %s"),
    "stale": ("These numbers are from %s: the server hasn't brought them up to date since.", "这些数字是%s的：服务器之后没有再更新。"),
    "on_day": ("on %s at %s", "%s %s"),
    "manual": ("Paused by the owner.", "已被管理者暂停。"),
    "overage": ("Paused until the next month.", "暂停到下个月。"),
    "daily": ("Paused: today's data limit is used up. It has internet again at midnight.", "已暂停：今天的流量额度用完了，午夜恢复。"),
    "monthly": ("Paused: this month's data limit is used up. It has internet again on %s.", "已暂停：本月的流量额度用完了，%s恢复。"),
    "hours": ("Paused: it's outside its internet hours. Internet again %s.", "已暂停：现在不在上网时段内，%s恢复。"),
    "outside": ("Paused: it's outside its internet hours.", "已暂停：现在不在上网时段内。"),
    "places": ("Paused: this VPN is in use from too many places. Turn it off where you don't need it; it comes back by itself, after an hour at the earliest.",
               "已暂停：这个 VPN 同时在太多地方使用。请在不需要的地方关掉它；最早一小时后会自动恢复。"),
    "devices": ("Paused: too many of your devices are in use at once. Turn the VPN off on one of them; it comes back by itself, after an hour at the earliest.",
                "已暂停：你同时使用的设备太多。请在其中一台上关掉 VPN；最早一小时后会自动恢复。"),
    "expired": ("Paused: its last day is over.", "已暂停：最后一天已经过去。"),
    "again_day": ("The limit starts again at midnight.", "额度在午夜重新开始。"),
    "again_month": ("The limit starts again on %s.", "额度在%s重新开始。"),
    "tile_today": ("Today", "今天"),
    "tile_month": ("This month", "本月"),
    "days": ("Data used each day, last 30 days", "最近 30 天每天的用量"),
    "hourly": ("Today, by hour", "今天每小时的用量"),
    "hourly_on": ("%s, by hour", "%s每小时的用量"),
    "none": ("Nothing used in this time.", "这段时间没有用量。"),
    "chartname": ("%s. Most: %s on %s.", "%s。最多：%s，%s。"),
    "numbers": ("The numbers", "具体数字"),
    "day": ("Day", "日期"),
    "hour": ("Hour", "时间"),
    "down": ("Down", "下载"),
    "up": ("Up", "上传"),
    "total": ("Total", "合计"),
    "spec": ("Internet hours", "上网时段"),
    "everyday": ("Every day", "每天"),
    "foot": ("Times are %s. The page updates every minute.", "时间为 %s。页面每分钟更新。"),
    "secret": ("Keep this page's address to yourself: it shows this device's use. It doesn't open the VPN.", "请不要把这个页面的地址转给别人：上面有这台设备的用量。它不能用来连接 VPN。"),
}


def good(r):
    """The file as the page needs it, or None when anything in it isn't what userinfo writes."""
    num = lambda x: type(x) is int and 0 <= x < 10 ** 18
    when = lambda x: type(x) is int and 0 <= x < 2 ** 33          # (a time gmtime can always take)
    zone = lambda x: type(x) is int and -86400 < x < 86400
    pairs = lambda x, n: isinstance(x, list) and len(x) == n and all(isinstance(p, list) and len(p) == 2 and all(num(v) for v in p) for p in x)
    try:
        if not (r.get("v") == 3 and isinstance(r["name"], str) and isinstance(r["server"], str) and date(r["date"])
                and when(r["at"]) and zone(r["off"]) and isinstance(r["used"], list) and len(r["used"]) == 4 and all(num(v) for v in r["used"])
                and pairs(r["days"], 30) and pairs(r["hours"], 24)):
            return None
        if ("total" in r or "expire" in r) and not (all(num(r[k]) for k in ("upload", "download")) and all(num(r[k]) for k in ("total", "expire") if k in r)
                                                    and r.get("period") in ("day", "month") and ("day" not in r or date(r["day"]))):
            return None
        s = r.get("seen")
        if s is not None and not (isinstance(s, list) and len(s) == 5 and isinstance(s[0], str) and KIND.fullmatch(s[0])
                                  and when(s[1]) and when(s[2]) and zone(s[3]) and zone(s[4])):
            return None
        p = r.get("paused")
        if p is not None and not (isinstance(p, list) and len(p) == 3 and p[0] in PAUSES and when(p[1]) and zone(p[2])):
            return None
        if "spec" in r and not (isinstance(r["spec"], str) and RULES.fullmatch(r["spec"])):
            return None
        return r
    except (KeyError, TypeError, AttributeError):
        return None


def date(text):
    """A real yyyy-mm-dd."""
    try:
        return isinstance(text, str) and bool(DAY.fullmatch(text)) and time.strptime(text, "%Y-%m-%d") is not None
    except ValueError:
        return False


class Status:
    def __init__(self, r, lang, at=None, said=None):
        self.r, self.i, self.lang, self.said = r, LANGS.index(lang), lang, said or {}
        self.at = int(time.time() if at is None else at)

    def t(self, key): return S[key][self.i]

    def local(self, t, off=None):
        """That time as a struct_time on the owner's clock (with the offset it had then, when it's known)."""
        return time.gmtime(t + (self.r["off"] if off is None else off))

    def day(self, t, off=None, year=False):
        """10 December, 12月10日"""
        lt = self.local(t, off)
        return ("%d年" % lt.tm_year if year and self.i else "") + "%d月%d日" % (lt.tm_mon, lt.tm_mday) if self.i else \
            "%d %s" % (lt.tm_mday, MONTHS[lt.tm_mon - 1]) + (" %d" % lt.tm_year if year else "")

    def short(self, date):
        """yyyy-mm-dd as 10 Dec, 12月10日"""
        y, m, d = map(int, date.split("-"))
        return "%d月%d日" % (m, d) if self.i else "%d %s" % (d, MONTHS[m - 1][:3])

    def days(self, t, off):
        """How many days on the owner's clock it is from that time to now."""
        return (self.at + self.r["off"]) // 86400 - (t + off) // 86400

    def when(self, t, off):
        """today at 08:10, yesterday at 22:40, on 3 December at 22:40; tomorrow at 09:00 (from the clock, not today's date)"""
        clock, days = time.strftime("%H:%M", self.local(t, off)), self.days(t, off)
        if days == 0: return self.t("today") % clock
        if days == 1: return self.t("yesterday") % clock
        if days == -1: return self.t("tomorrow") % clock
        return self.t("on_day") % (self.day(t, off), clock)

    def zone(self):
        o = self.r["off"]
        return "UTC" + ("" if not o else "%s%d" % ("+" if o > 0 else "-", abs(o) // 3600) + (":%02d" % (abs(o) % 3600 // 60) if o % 3600 else ""))

    def dates(self):
        """The 30 days of the file, oldest first."""
        y, m, d = map(int, self.r["date"].split("-"))
        import calendar
        base = calendar.timegm((y, m, d, 12, 0, 0))
        return [time.strftime("%Y-%m-%d", time.gmtime(base - (29 - i) * 86400)) for i in range(30)]

    def state(self):
        """In use (traffic in the last 3 minutes; a paused device's own tries don't count), or when it last was."""
        s = self.r.get("seen")
        if not s: return '<div class="state"><span class="dot"></span><p>%s</p></div>' % esc(self.t("never"))
        kind, since, last, soff, loff = KINDS_SHOWN.get(s[0], s[0]), s[1], s[2], s[3], s[4]
        if self.at - last <= 180 and not self.r.get("paused"):
            when = time.strftime("%H:%M", self.local(since, soff)) if self.days(since, soff) == 0 else self.when(since, soff)
            return '<div class="state on"><span class="dot"></span><p>%s</p></div>' % esc(self.t("on") % (kind, when))
        return '<div class="state"><span class="dot"></span><p>%s</p></div>' % esc(self.t("off") % self.when(last, loff))

    def stale(self):
        """Numbers the server hasn't brought up to date for a while say so."""
        if self.at - self.r["at"] <= 300: return ""
        return '<div class="note warn"><p>%s</p></div>' % esc(self.t("stale") % self.when(self.r["at"], self.r["off"]))

    def pause(self):
        p = self.r.get("paused")
        if not p: return ""
        why, until, off = p
        if why == "monthly": text = self.t(why) % self.day(until, off)
        elif why == "hours": text = self.t(why) % self.when(until, off) if until else self.t("outside")
        else: text = self.t(why)
        return '<div class="note warn"><p>%s</p></div>' % esc(text)

    def left(self):
        r = left_html({k: self.r[k] for k in ("upload", "download", "total", "period", "day") if k in self.r} if ("total" in self.r or "expire" in self.r) else None, self.lang)
        if not r or "total" not in self.r: return r
        if self.r.get("period") == "day": again = self.t("again_day")
        else:
            y, m, _ = map(int, self.r["date"].split("-"))
            again = self.t("again_month") % (("%d月1日" % (m % 12 + 1)) if self.i else "1 %s" % MONTHS[m % 12])
        return r.replace("</div>", '<p class="soft">%s</p></div>' % esc(again), 1)

    def tiles(self):
        td, tu, md, mu = self.r["used"]
        return '<div class="tiles"><div><span>%s</span><b>%s</b></div><div><span>%s</span><b>%s</b></div></div>' % (
            esc(self.t("tile_today")), esc(size(td + tu)), esc(self.t("tile_month")), esc(size(md + mu)))

    def chart(self, title, labels, values, ticks, column):
        """Columns from one baseline, one per value, with a tooltip each and the numbers in a table below."""
        totals = [d + u for d, u in values]
        top = nice(max(totals))
        if not top:
            return '<section><h2>%s</h2><p class="soft">%s</p></section>' % (esc(title), esc(self.t("none")))
        most = max(range(len(totals)), key=lambda k: totals[k])
        bars = "".join('<i title="%s"><b style="height:%.1f%%"></b></i>' % (esc("%s: %s" % (labels[k], size(v))), max(v * 100 / top, 1.5)) if v else
                       '<i title="%s"></i>' % esc("%s: 0 B" % labels[k]) for k, v in enumerate(totals))
        xs = "".join("<span>%s</span>" % (esc(labels[k]) if k in ticks else "") for k in range(len(totals)))
        rows = "".join("<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>" % (esc(labels[k]), size(values[k][0]), size(values[k][1]), size(totals[k]))
                       for k in reversed(range(len(totals))) if totals[k])
        name = self.t("chartname") % (title, size(totals[most]), labels[most])
        return ('<section><h2>%s</h2><div class="chart" role="img" aria-label="%s"><div class="ys" aria-hidden="true"><span style="bottom:100%%">%s</span><span style="bottom:50%%">%s</span>'
                '<span style="bottom:0">0</span></div><div class="plot">%s</div><div class="xs" aria-hidden="true">%s</div></div>'
                '<details><summary>%s</summary><table><tr><th>%s</th><th>%s</th><th>%s</th><th>%s</th></tr>%s</table></details></section>'
                % (esc(title), esc(name), esc(size(top)), esc(size(top // 2)), bars, xs, esc(self.t("numbers")), esc(self.t(column)),
                   esc(self.t("down")), esc(self.t("up")), esc(self.t("total")), rows))

    def hours(self):
        spec = self.r.get("spec")
        if not spec: return ""
        out = []
        for rule in spec.split(";"):
            m = RULE.fullmatch(rule)
            a, b = int(m.group(1)), int(m.group(2) or m.group(1))
            days = self.t("everyday") if (a, b) == (1, 7) else WEEKDAYS[self.i][a - 1] if a == b else ("%s至%s" if self.i else "%s–%s") % (WEEKDAYS[self.i][a - 1], WEEKDAYS[self.i][b - 1])
            out.append("<li>%s %s:%s–%s:%s</li>" % ((esc(days),) + m.group(3, 4, 5, 6)))
        return '<section><h2>%s</h2><ul>%s</ul></section>' % (esc(self.t("spec")), "".join(out))

    def page(self):
        dates, today = self.dates(), (self.at + self.r["off"]) // 86400 == calendar_day(self.r["date"])
        labels = [self.short(d) for d in dates]
        days = self.chart(self.t("days"), labels, self.r["days"], (0, 15, 29), "day")
        now_hour = self.local(self.at).tm_hour if today else 23
        hourly = self.chart(self.t("hourly") if today else self.t("hourly_on") % self.short(self.r["date"]),
                            ["%02d:00" % k for k in range(now_hour + 1)], self.r["hours"][:now_hour + 1],
                            {k for k in range(0, now_hour + 1, 6) if now_hour - k >= 3} | {now_hour}, "hour")
        langs = "".join("<b>%s</b>" % n if c == self.lang else '<a href="?lang=%s">%s</a>' % (c, n) for c, n in zip(LANGS, ("English", "简体中文")))
        body = ('<div class="lang">%s</div><h1>%s</h1><p class="soft">%s</p>%s%s%s%s%s%s%s<p class="soft">%s</p><p class="soft">%s</p>'
                % (langs, esc(self.r["name"]), esc(self.t("server") % self.r["server"]) if self.r["server"] else "", told_html(self.said, self.lang, self.r["off"]) + self.stale() + self.state(), self.pause(), self.left(), self.tiles(),
                   days, hourly, self.hours() + contact_html(self.said, self.lang), esc(self.t("foot") % self.zone()), esc(self.t("secret"))))
        return ('<!doctype html><html lang="%s"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
                '<meta name="format-detection" content="telephone=no"><meta http-equiv="refresh" content="60"><title>%s</title><style>%s%s</style></head><body><main>%s</main></body></html>\n'
                % (("en", "zh-Hans")[self.i], esc("%s · %s" % (self.r["name"], self.t("title"))), STYLE, CHART, body))


def calendar_day(date):
    import calendar
    y, m, d = map(int, date.split("-"))
    return calendar.timegm((y, m, d, 0, 0, 0)) // 86400


def nice(b):
    """The top of the scale: the smallest 1, 2 or 5 times a power of ten, in the unit size() would use, that b fits under."""
    if b <= 0: return 0
    unit = 1
    while b >= 1024 * unit and unit < 1024 ** 4: unit *= 1024
    v, step = b / unit, 1
    while True:
        for k in (1, 2, 5):
            if v <= k * step: return int(k * step * unit)
        step *= 10


def status(info, h, lang, at=None, said=None):
    """The device's own page, from the hash of its page's secret, or None (said: the owner's notice, told())."""
    r = good(record(info, h, page=True) or {})
    return Status(r, lang, at, said).page() if r else None


def render(out, name, server, life, items, address, info=None, auto=None, wifi=()):
    files, links, old = {}, [], None
    if life == "keep":
        with open(out, encoding="utf-8") as f: old = json.load(f)
        if old.get("auto"): auto, wifi = old["auto"]["mode"], old["auto"]["wifi"]
    if auto:
        if auto not in subauto.MODES or not subauto.wifi_ok(wifi) or (auto == "away") != bool(wifi):
            print("the Wi-Fi networks to trust: 1 to %d names of up to 32 bytes" % subauto.WIFI_MAX, file=sys.stderr)
            return 64
        items = [i for i in items if i[0] == "wireguard"]          # (nothing else can be told when to connect)
        address = ""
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
    if auto:
        conf = base64.b64decode(files["wireguard"][1]).decode("utf-8", "replace")
        for kind in subauto.APPS:
            p = subauto.profile(kind, name, server, conf, auto, wifi)
            if p: files[kind] = [name + ".mobileconfig", base64.b64encode(p).decode()]
    if old:
        made, seconds = old["made"], old["seconds"]
    else:
        made, seconds = now(), int(life)
    address = (address, png(address.encode())) if address else None
    page = {"name": name, "made": made, "seconds": seconds, "files": {k: v[:2] for k, v in files.items()}, "info": info if info and HASH.fullmatch(info) else None,
            "ask": {l: Page(l).ask() for l in LANGS}, "page": {l: Page(l).auto(auto, wifi, files) if auto else Page(l).open(name, server, files, address, links) for l in LANGS}}
    if auto: page["auto"] = {"mode": auto, "wifi": list(wifi)}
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
    auto = a[6] if a[:1] == ["render"] and a[5:6] == ["--auto"] and len(a) >= 7 else None
    if auto: a = a[:5] + a[7:]
    if a[:1] == ["render"] and len(a) >= 5 and len(a) % 3 == 2:
        items = [a[i:i + 3] for i in range(5, len(a), 3)]
        address, *wifi = sys.stdin.buffer.read(65536).decode("utf-8", "replace").split("\n")
        return render(a[1], a[2], a[3], a[4], items, address.strip(), info, auto, [w for w in wifi if w])
    if a == ["page"]:          # stdin: a token; stdout: its page's
        print(page_token(sys.stdin.read().strip()))
        return 0
    if a[:1] == ["notice"] and len(a) >= 3:
        return tell(*a[1:])
    if a[:1] == ["userinfo"] and 3 <= len(a) <= 5:
        return userinfo(a[1], a[2], sys.stdin, *a[3:])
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
