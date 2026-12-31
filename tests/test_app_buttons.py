#!/usr/bin/env python3
"""The Mac app's own buttons, menus and sheets, pressed one after another on made-up servers, and what each one runs.

For every line of tests/app-buttons.txt a scratch copy of the app is started on a demo home (demo/main.swift: no
server, no Keychain, nothing of yours), the controls named on the line are pressed as a click presses them, and then:

  - the app must have handed vpn-sync exactly the command line on that line (the demo home's vpn-sync writes down what
    it is asked), saved exactly that choice, or copied, opened or shown in Finder exactly that (the copy writes down what
    would have left it, and nothing leaves: not to the clipboard, not to Finder or another app, no question from macOS);
  - the menus (vpn-sync tui --plan) must have an entry that runs the same command line (or the one the line gives after
    "menus:", where the app asks for a thing in two steps that the command line does in one);
  - for a choice it keeps that vpn-sync prefs or vpn-sync backups set keeps too, the real vpn-sync, given the command on
    the line, must keep the same value (in a demo home of its own; nothing of it reaches a server).

What the copy's window shows of a command it ran is compared, to the letter, with what that command printed.

That the command itself takes each of these lines is tests/test_cli.py (Taken), which reads the same file.

Windows of the scratch copy open and close while this runs (about ten seconds a line), so it isn't one of the quiet
tests: run it when what the app's controls do has changed. The copy has a bundle id of its own (local.vpn-sync.buttons),
is built in a temporary folder and is never installed; the installed app and its settings aren't touched. Nothing
here reaches the clipboard or another app.

  tests/test_app_buttons.py                  every line
  tests/test_app_buttons.py Label Cap        the lines with one of these words in them
  tests/test_app_buttons.py --show 'Add Device'      press these and print what is there and what ran
"""
import datetime, glob, hashlib, json, os, re, signal, subprocess, sys, tempfile, time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOMAIN, CLI_DOMAIN = "local.vpn-sync.buttons", "local.vpn-sync.buttons-cli"
SEP = "\x1f"
QUIET = re.compile(r"^(VPNSYNC_\w+=\w+%s)*(watch|aws%s(allowance|state)|version%s--latest%s--json)%s" % (SEP, SEP, SEP, SEP, SEP))     # what the app asks all the time by itself


def sh(*cmd, **kw):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **kw)


def build(work):
    """The demo stand-in and a scratch copy of the app."""
    # (in a folder named Applications, as the Update button is there only for a copy in one: Updater.swift)
    demo, app = work + "/vpn-sync-demo", work + "/Applications/VPN Sync.app"
    if os.path.exists(app + "/Contents/MacOS/VPNSync") and os.path.exists(demo): return demo, app + "/Contents/MacOS/VPNSync"
    r = sh("xcrun", "swiftc", "-swift-version", "5", "-O", "-o", demo, "demo/main.swift",
           *("shared/" + f for f in sorted(os.listdir(REPO + "/shared")) if f.endswith(".swift")), cwd=REPO)
    if r.returncode: sys.exit("the demo stand-in doesn't build:\n" + r.stdout)
    os.makedirs(app + "/Contents/MacOS"); os.makedirs(app + "/Contents/Resources/lucide")
    plist = open(REPO + "/app/Info.plist").read()
    assert plist.count("<string>local.vpn-sync</string>") == 1
    open(app + "/Contents/Info.plist", "w").write(plist.replace("<string>local.vpn-sync</string>", "<string>%s</string>" % DOMAIN))
    sh("xcrun", "xcstringstool", "compile", "shared/Localizable.xcstrings", "--output-directory", app + "/Contents/Resources", cwd=REPO)
    for f in os.listdir(REPO + "/app/lucide"):
        if f.endswith(".svg"): open(app + "/Contents/Resources/lucide/" + f, "wb").write(open(REPO + "/app/lucide/" + f, "rb").read())
    src = ["app/" + f for f in sorted(os.listdir(REPO + "/app")) if f.endswith(".swift") and f != "make-icon.swift"]
    src += ["shared/" + f for f in sorted(os.listdir(REPO + "/shared")) if f.endswith(".swift")]
    r = sh("xcrun", "swiftc", "-swift-version", "5", "-Onone", "-parse-as-library", "-DUI_TEST_HOOKS", "-target", "arm64-apple-macos14.0",
           "-o", app + "/Contents/MacOS/VPNSync", *src, cwd=REPO)
    if r.returncode: sys.exit("the app doesn't build:\n" + r.stdout)
    return demo, app + "/Contents/MacOS/VPNSync"


def demo_home(demo, home):
    """A demo home whose vpn-sync writes down what it is asked, then answers as the demo does."""
    r = sh(demo, "setup", home)
    if r.returncode: sys.exit("no demo home:\n" + r.stdout)
    os.rename(home + "/.local/bin/vpn-sync", home + "/.local/bin/vpn-sync-demo")
    with open(home + "/.local/bin/vpn-sync", "w") as f:
        # (with what the app's settings put in its environment in place of an option, written before it as a person would type it)
        f.write("#!/bin/bash\nenv=''\nfor v in VPNSYNC_NO_APPS VPNSYNC_NO_SNAPSHOT; do [ -z \"${!v:-}\" ] || env=\"$env$v=${!v}\"$'\\x1f'; done\n"
                "all=$( IFS=$'\\x1f'; printf '%%s%%s' \"$env\" \"$*\" ); printf '%%s\\n' \"$all\" >> '%s/asked.log'\n"
                # (and what it printed is kept, to compare with what the app's window shows of it; what goes on until it is stopped is left alone)
                "[ \"${1:-}\" != watch ] || exec '%s/.local/bin/vpn-sync-demo' \"$@\"\n"
                "'%s/.local/bin/vpn-sync-demo' \"$@\" 2>&1 | tee '%s/printed/'\"$(printf '%%s' \"$all\" | /sbin/md5 -q)\".$$\nexit \"${PIPESTATUS[0]}\"\n" % (home, home, home, home))
    os.makedirs(home + "/printed")
    # (the demo borrows this Mac's table of countries when there is one: not here, so the copy is the same on any Mac)
    if os.path.islink(home + "/.config/vpn-sync/geo"): os.remove(home + "/.config/vpn-sync/geo")
    os.chmod(home + "/.local/bin/vpn-sync", 0o755)
    # (a key of the kind the iPhone export takes, where the demo servers say theirs is)
    os.makedirs(home + "/.config/vpn-sync/keys", exist_ok=True)
    if sh("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "demo", "-f", home + "/.config/vpn-sync/keys/demo.pem").returncode: sys.exit("no key for the demo home")
    # (what a file panel of the copy answers with: a file, or a folder)
    with open(home + "/chosen.sh", "w") as f: f.write("#!/bin/sh\necho hello\n")
    os.makedirs(home + "/Chosen")


def rsa_key(home, server):
    """That server's key becomes an RSA one of its own, which the export sheet offers to put a new key beside."""
    cfg = home + "/.config/vpn-sync"; key = "%s/keys/%s.pem" % (cfg, server)
    if sh("ssh-keygen", "-q", "-t", "rsa", "-b", "2048", "-m", "PEM", "-N", "", "-C", "demo", "-f", key).returncode: sys.exit("no RSA key for the demo home")
    with open(cfg + "/%s.conf" % server, encoding="utf-8") as f: conf = f.read()
    with open(cfg + "/%s.conf" % server, "w", encoding="utf-8") as f: f.write(re.sub(r"(?m)^SSH_KEY=.*$", lambda _: "SSH_KEY=" + key, conf))


def set_up(home, steps):
    """What a line's steps ask of the demo home before they are pressed; returns the steps to press."""
    steps = steps.split(";")
    while steps and steps[0].startswith("rsakey:"): rsa_key(home, steps.pop(0)[7:])
    return ";".join(steps)


def press(binary, home, steps, wait=300, expected=()):
    """Starts the copy, has it press the steps, and returns (what it wrote about that, the command lines it ran)."""
    sh("defaults", "delete", DOMAIN)
    env = dict(os.environ, HOME=home, VPNSYNC_HOME=home, VPNSYNC_PREVIEW="press", VPNSYNC_PREVIEW_PRESS=steps,
               VPNSYNC_PREVIEW_FILE=home + "/chosen.sh", VPNSYNC_PREVIEW_FOLDER=home + "/Chosen")
    err = open(home + "/app.err", "w")
    p = subprocess.Popen([binary, "-selectedServer", "Tokyo", "-notify", "<false/>", "-limitAlerts", "<false/>", "-monitoring", "<true/>", "-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"],
                         env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=err, start_new_session=True)
    try:
        until = time.time() + wait
        while time.time() < until and p.poll() is None and "\nDONE\n" not in "\n" + open(home + "/app.err").read(): time.sleep(0.3)
        left = p.poll()        # (None unless it left by itself: Quit)
        # (one that stopped answering part-way is asked where it is: what its main thread is in, for the lines of a failure)
        where = None
        if left is None and "\nDONE\n" not in "\n" + open(home + "/app.err").read():
            try:
                graph = subprocess.run(["/usr/bin/sample", str(p.pid), "2", "-mayDie"], capture_output=True, text=True, timeout=60).stdout
                # (the main thread's calls, each line with how many of the samples were in it: the path most of them were in is followed down)
                main = graph[graph.find("Call graph:"):].split("\n")[1:]
                main = main[:next((i for i, l in enumerate(main) if i and re.match(r"^ +\d+ Thread_", l)), len(main))]
                path, depth = [], -1
                for l in main:
                    at = re.match(r"^([ +!:|]*)(\d+) +(.*?)(?: +\(in [^)]*\).*)?$", l)
                    if not at: continue
                    d, n, name = len(at.group(1)), int(at.group(2)), at.group(3)
                    if d > depth: path.append((d, n, name)); depth = d          # (the first child is the one most samples were in)
                    else: break
                names = [x[2] for x in path]
                # (the kinds of layout it is inside, outermost first, and the innermost calls: SwiftUI's own calls between them are left out)
                kinds = [k for l in names for k in re.findall(r"in conformance (\w+)|(StackLayout)\.UnmanagedImplementation\.placeChildren\(|(SizeFitting)LayoutComputer\.Engine\.sizeThatFits|(prioritize)\(|(Lazy\w+|ScrollView\w*|Toolbar\w*|GeometryReader\w*)", l) for k in k if k]
                short = []
                for k in kinds:
                    if short and short[-1][0] == k: short[-1][1] += 1
                    else: short.append([k, 1])
                where = "%d calls deep, in %d of %d samples at the end: %s; innermost: %s" % (len(path), path[-1][1] if path else 0, path[0][1] if path else 0,
                    " > ".join(k if n == 1 else "%s x%d" % (k, n) for k, n in short)[:5000], " < ".join(names[-14:])[:2500])
            except Exception as e: where = "(not found: %r)" % (e,)
        # (what the last press started may still be on its way: a command after the one before it has ended)
        until = time.time() + 180
        while left is None and time.time() < until and not expected_all(home, expected): time.sleep(0.5)
        time.sleep(1.5)
        time.sleep(0.5)
    finally:
        try: os.killpg(p.pid, signal.SIGTERM)
        except ProcessLookupError: pass
        p.wait(); err.close()
    said = [l.split("\t") for l in open(home + "/app.err").read().split("\n") if re.match(r"(CONTROLS|ITEMS|PRESSED|CHOSEN|TYPED|NOCONTROL|NOITEM|NOFIELD|NOMENU|COPIED|OPENED|SHOWN|SHARED|CHOSE|ASKED|UPDATING|LOG|STUCK|TRACE|DONE)(\t|$)", l)]
    asked = open(home + "/asked.log").read().split("\n")[:-1] if os.path.exists(home + "/asked.log") else []
    if left is not None: said.append(["LEFT", str(left)])
    if where: said.append(["STUCK", where])
    return said, asked


def expected_all(home, expected):
    asked = open(home + "/asked.log").read().split("\n")[:-1] if os.path.exists(home + "/asked.log") else []
    return all(any(len(a.split(SEP)) == len(want) and all(w in ("*", x) for w, x in zip(want, a.split(SEP))) for a in asked) for want in expected)


def quits(binary, home):
    """The copy, started and then asked to quit by the real vpn-sync app quit: (how it ended, what the command said before, at it, and after)."""
    env = dict(os.environ, HOME=home, VPNSYNC_HOME=home, VPNSYNC_PREVIEW="press", VPNSYNC_PREVIEW_PRESS="")
    # (the command's own way to the app's program is this copy, whose bundle id is its own: the installed app is not what it asks)
    cli = dict(os.environ, HOME=home, VPNSYNC_HOME=home, VPNSYNC_APP_DOMAIN=CLI_DOMAIN, VPNSYNC_LANG="en", VPN_SYNC_APP=os.path.dirname(os.path.dirname(os.path.dirname(binary))))
    ask = lambda *words: sh("/bin/bash", REPO + "/vpn-sync", "app", *words, env=cli).stdout.strip()
    with open(home + "/quit.err", "w") as err:
        p = subprocess.Popen([binary, "-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=err, start_new_session=True)
        try:
            until = time.time() + 60
            while time.time() < until and p.poll() is None and "DONE\n" not in open(home + "/quit.err").read(): time.sleep(0.3)
            said = [ask(), ask("quit")]
            try: left = p.wait(timeout=15)
            except subprocess.TimeoutExpired: left = None
            said.append(ask())
        finally:
            try: os.killpg(p.pid, signal.SIGTERM)
            except ProcessLookupError: pass
            p.wait()
    return left, said


def shown(said):
    """What the app's window showed of the commands it ran: {the command line as it writes it: what follows it there}."""
    log = "".join(s[1] for s in said if s[0] == "LOG" and len(s) > 1)
    log = re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), log)
    parts = re.split(r"(?m)^\$ (vpn-sync [^\n]*)\n", log)
    return {parts[i]: parts[i + 1] for i in range(1, len(parts) - 1, 2)}


def saved(domain, key):
    r = subprocess.run(["defaults", "read", domain, key], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return re.sub(r"\s+", " ", r.stdout.strip()) if r.returncode == 0 else None


def plan(servers):
    """The menus' entries as patterns: (where, the command as the menus print it, what matches a command line of it)."""
    empty = tempfile.mkdtemp(prefix="vpn-sync-plan-")
    r = subprocess.run(["/bin/bash", REPO + "/vpn-sync", "tui", "--plan"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
                       env=dict(os.environ, HOME=empty, VPNSYNC_LANG="en"))
    one, out = "[^%s]+" % SEP, []
    for line in r.stdout.split("\n"):
        if "\t" not in line: continue
        where, cmd = line.split("\t", 1); rx = ""
        for t in re.findall(r"\[[^\]]*\]|<[^>]*>|\S+", cmd)[1:]:
            if t.startswith("[--"):
                o = t[1:-1].split(" ", 1); rx += "(?:%s%s%s)?" % (SEP, re.escape(o[0]), SEP + one if len(o) > 1 else "")
            elif t.startswith("["): rx += "(?:%s%s)?" % (SEP, one)
            elif t == "SERVER": rx += SEP + "(?:%s)" % "|".join(map(re.escape, servers))
            elif t == "DEVICE" or t.startswith("<"): rx += SEP + one
            elif "|" in t: rx += SEP + "(?:%s)" % "|".join(map(re.escape, t.split("|")))
            else: rx += SEP + re.escape(t)
        out.append((where, cmd, re.compile("^" + rx + "$")))
    return out


DOES = {"copies": "COPIED", "opens": "OPENED", "shows": "SHOWN", "shares": "SHARED", "asks": "ASKED", "leaves": "LEFT", "updates": "UPDATING"}        # what a line says the app does, and how the app says it did
HARMLESS = ("prefs", "backups set", "aws policy", "iphone --no-key")       # (the app's own program, when vpn-sync iphone asks it, is this copy: recorded too)      # what of the real vpn-sync is run here, on a demo home: nothing that reaches a server


def in30():
    """The day in 30 days, as the app's 30 days button gives it."""
    return (datetime.date.today() + datetime.timedelta(days=30)).isoformat()


def lines(words, day=None):
    """(line number, the steps, [the commands the app must run], KEY=VALUE it must save or None, KEY=JSON its backups plan must have or None,
    [(COPIED…, text)], the menus' command or None, [files it must make], [controls that must be there at the end])"""
    out, day = [], day or in30()
    for n, l in enumerate(open(REPO + "/tests/app-buttons.txt").read().split("\n"), 1):
        if not l.strip() or l.startswith("#"): continue
        f = l.replace("{+30d}", day).split("\t")
        cmd = [c for c in f[1:] if re.match(r"(VPNSYNC_\w+=\S+ )*vpn-sync( |$)", c)]; saves = [c[6:] for c in f[1:] if c.startswith("saves ")]
        plans = [c[6:] for c in f[1:] if c.startswith("plans ")]; same = [c[7:] for c in f[1:] if c.startswith("menus: vpn-sync")]
        makes = [c[6:] for c in f[1:] if c.startswith("makes ")]; sees = [c[5:] for c in f[1:] if c.startswith("sees ")]; only = [c for c in f[1:] if c.startswith("only the app: ")]
        does = [(DOES[c.split(" ", 1)[0]], c.split(" ", 1)[1]) for c in f[1:] if c.split(" ", 1)[0] in DOES and " " in c]
        real = bool(same) and same[0][9:].startswith(HARMLESS)
        if (len(cmd) + len(saves) + len(plans) + len(same) + len(does) + len(makes) + len(sees) + len(only) != len(f) - 1 or max(len(saves), len(plans), len(same), len(only)) > 1
                or not (cmd or saves or plans or does or makes or sees) or bool(cmd or same) == bool(only) or ((plans or makes or ("COPIED", "=menus") in does) and not real)):
            sys.exit("tests/app-buttons.txt line %d isn't one of the forms its first lines describe" % n)
        if not words or any(w.lower() in l.lower() for w in words): out.append((n, f[0], cmd, saves[0] if saves else None, plans[0] if plans else None, does, same[0] if same else None, makes, sees))
    return out


def planned(home, key):
    """That key of the home's backups plan, as JSON text (paths as /var has them)."""
    try: return json.dumps(json.load(open(home + "/.config/vpn-sync/backups.json")).get(key), ensure_ascii=False, sort_keys=True).replace("/private/var/", "/var/")
    except (OSError, ValueError): return None


def words_of(cmd):
    """'VPNSYNC_NO_APPS=1 vpn-sync label Tokyo tv "Living room"' as its words, without the vpn-sync."""
    w = [a or b for a, b in re.findall(r'"([^"]*)"|(\S+)', cmd)]
    return w[:w.index("vpn-sync")] + w[w.index("vpn-sync") + 1:]


def forget():
    """What the copy and the command kept under the two names of this test goes."""
    for d in (DOMAIN, CLI_DOMAIN):
        sh("defaults", "delete", d)
        f = os.path.expanduser("~/Library/Preferences/%s.plist" % d)
        if os.path.exists(f): os.remove(f)


def main():
    try: return run(sys.argv[1:])
    finally: forget()


def run(args):
    with tempfile.TemporaryDirectory(prefix="vpn-sync-buttons-") as work:
        # (VPNSYNC_BUTTONS_BUILD=DIR: the copy is built there once and used again, while trying things with --show)
        built = os.environ.get("VPNSYNC_BUTTONS_BUILD", work)
        os.makedirs(built, exist_ok=True); demo, binary = build(built)
        if args[:1] == ["--show"]:
            home = work + "/home"; demo_home(demo, home)
            said, asked = press(binary, home, set_up(home, args[1] if len(args) > 1 else ""))
            lists = [set(c for c in s[1:] if not re.match(r"(Show QR|Menu after|Pin |This month|\S+ running since)", c)) for s in said if s[0] == "CONTROLS"]
            for s in said:
                if s[0] == "ITEMS": print("the menu: " + " | ".join(s[1:]))
                elif s[0] not in ("CONTROLS", "LOG"): print(" ".join(s))
            if lists and len(args) < 3: print("there at the start:\n  " + "\n  ".join(sorted(lists[0])))
            if lists: print("new at the end: " + " | ".join(sorted(lists[-1] - lists[0])))
            print("ran:\n  " + "\n  ".join("vpn-sync " + a.replace(SEP, " ") for a in asked if not QUIET.match(a + SEP)))
            print("saved: " + re.sub(r"\s+", " ", sh("defaults", "read", DOMAIN).stdout))
            if os.path.exists(home + "/.config/vpn-sync/backups.json"): print("the backups plan: " + re.sub(r"\s+", " ", open(home + "/.config/vpn-sync/backups.json").read()))
            sh("defaults", "delete", DOMAIN)
            return 0
        in30_then = in30(); todo, bad, entries, compared = lines(args, in30_then), 0, None, 0
        # (VPNSYNC_BUTTONS_PART=2/4: the second of four parts of the lines, every fourth one, for running the parts side by side)
        part = os.environ.get("VPNSYNC_BUTTONS_PART", "")
        if part: todo = todo[int(part.split("/")[0]) - 1::int(part.split("/")[1])]
        for i, (n, steps, cmds, saves, plans, does, same, makes, sees) in enumerate(todo):
            home = "%s/home-%d" % (work, i); demo_home(demo, home)
            home = os.path.realpath(home).replace("/private/var/", "/var/")
            here = lambda t: t.replace("{home}", home).replace("{file}", home + "/chosen.sh").replace("{folder}", home + "/Chosen")
            if entries is None: entries = plan(sorted(f[:-5] for f in os.listdir(home + "/.config/vpn-sync") if f.endswith(".conf")))
            pressed = set_up(home, steps)
            said, asked = press(binary, home, pressed, expected=[words_of(here(c)) for c in cmds])
            leaves = any(mark == "LEFT" for mark, _ in does)
            twice = steps and not leaves and (["DONE"] not in said or not any(s[0] in ("PRESSED", "CHOSEN", "TYPED") for s in said))
            if twice:
                # (nothing of its window was there to press at all, as happens once in a long while when the copy starts, or it ran out of
                # time, as it does on a slow Mac nobody sits at: once more, from the start, and the line says so)
                home = "%s/home-%d-again" % (work, i); demo_home(demo, home); home = os.path.realpath(home).replace("/private/var/", "/var/")
                set_up(home, steps)
                said, asked = press(binary, home, pressed, expected=[words_of(here(c)) for c in cmds])
            wrong, menu = [], []
            missed = [" ".join(s) for s in said if s[0].startswith("NO")]
            if missed:
                wrong.append("not there to press: " + "; ".join(missed))
                wrong += ["the window: " + "; ".join(" ".join(x[1:]) for x in said if x[0] == "TRACE")[-600:]] if any(x[0] == "TRACE" for x in said) else []
                wrong.append("it did: " + "; ".join(" ".join(s)[:300] for s in said if s[0] in ("PRESSED", "CHOSEN", "TYPED", "ITEMS")))
                at = [i for i, s in enumerate(said) if s[0].startswith("NO")][0]
                wrong.append("there then: " + " | ".join(([s for s in said[:at + 1] if s[0] == "CONTROLS"] or [[""]])[-1][1:])[:6000])
            if ["DONE"] not in said and not leaves:
                wrong.append("the app didn't get through the steps")
                wrong += ["its main thread was in: " + x[1] for x in said if x[0] == "STUCK" and len(x) > 1]
                wrong += ["and: " + "; ".join(" ".join(x[1:]) for x in said if x[0] == "TRACE")[-1500:]] if any(x[0] == "TRACE" for x in said) else []
                wrong.append("it did: " + "; ".join(" ".join(s)[:300] for s in said if s[0] in ("PRESSED", "CHOSEN", "TYPED", "ITEMS")))
            # what its window shows of a command is what the command printed, to the letter
            for line, text in shown(said).items():
                # (each time it ran it: one of them is what follows this line in the window; one still running at the end has its start there)
                kept = [open(f).read() for f in glob.glob("%s/printed/%s.*" % (home, hashlib.md5(SEP.join(line.split(" ")[1:]).encode()).hexdigest()))]
                if line.split(" ")[1:2] == ["watch"] or not kept: continue
                if any(k in text for k in kept): compared += 1
                elif not any(k.startswith(text) for k in kept): wrong.append("its window shows something else than %s printed" % line)
            for c in [same] if same else cmds:
                found = [w for w, _, rx in entries if rx.match(SEP + SEP.join(words_of(here(c))))]
                if found: menu.append(found[0])
                else: wrong.append("no entry of the menus runs " + c)
            for c in cmds:
                # (a * in the line is any one word: the name of a temporary file; the day in 30 days was read when the lines were, and is
                # a day later if midnight came since)
                want, later = words_of(here(c)), {in30()} - {in30_then}
                if not any(len(a.split(SEP)) == len(want) and all(w in ("*", x) or (w == in30_then and x in later) for w, x in zip(want, a.split(SEP))) for a in asked):
                    wrong.append("the app didn't run %s; it ran: %s" % (c, ", ".join("vpn-sync " + a.replace(SEP, " ") for a in asked if not QUIET.match(a + SEP)) or "nothing"))
            # the real command, where the line has it keep or print the same thing: on a demo home of its own
            ran = None
            if same and same[9:].startswith(HARMLESS):
                other = home + "-cli"; demo_home(demo, other); sh("defaults", "delete", CLI_DOMAIN)
                # (vpn-sync iphone has the app make the file: this copy of it, on that demo home)
                ran = sh("/bin/bash", REPO + "/vpn-sync", *words_of(here(same)), env=dict(os.environ, HOME=other, VPNSYNC_HOME=other, VPNSYNC_APP_DOMAIN=CLI_DOMAIN, VPNSYNC_LANG="en", VPNSYNC_PREVIEW="press",
                                                                                      VPN_SYNC_APP=os.path.dirname(os.path.dirname(os.path.dirname(binary)))))
            if same == "vpn-sync app quit":
                other = home + "-cli"; demo_home(demo, other); left, heard = quits(binary, other)
                if left != 0 or heard != ["The Mac app is running.", "The Mac app has quit.", "The Mac app isn't running (vpn-sync app open)."]:
                    wrong.append("asked by vpn-sync app quit, the copy ended with %s, and the command said: %s" % (left, " / ".join(heard)))
            for mark, text in does:
                did = [[s[0], "\t".join(s[1:]).replace("/private/var/", "/var/")] for s in said]
                if text == "=menus": text = ran.stdout.strip().replace("\n", "\\n")
                # (the app's own program, asked by the command, says what it would have sent out in the same words)
                if mark == "SHARED" and ran is not None and "SHARED\t" + here(text).replace(home, home + "-cli") not in ran.stdout.replace("/private/var/", "/var/"):
                    wrong.append("the command instead: " + ran.stdout.strip()[-200:])
                if text == "*" and any(m == mark for m, _ in did): continue       # (whatever it is: a passphrase made up then)
                if [mark, here(text)] not in did: wrong.append("the app instead: " + ("; ".join(" ".join(s) for s in did if s[0] in DOES.values()) or "nothing of the kind"))
            if saves is not None:
                key, value = saves.split("=", 1)
                if saved(DOMAIN, key) != value: wrong.append("the app saved %s = %s" % (key, saved(DOMAIN, key)))
                if ran is not None and saved(CLI_DOMAIN, key) != value: wrong.append("the command saved %s = %s (%s)" % (key, saved(CLI_DOMAIN, key), ran.stdout.strip()[:120]))
            for path in makes:
                if not os.path.exists(here(path)): wrong.append("the app didn't make " + path)
                if not os.path.exists(here(path).replace(home, home + "-cli")): wrong.append("the command didn't make %s (%s)" % (path, ran.stdout.strip()[:160]))
            there = [c for s in said if s[0] == "CONTROLS" for c in s[1:]] if not sees else [s for s in said if s[0] == "CONTROLS"][-1][1:]
            for name in sees:
                if not any(c.startswith(name + " [") or c == name for c in there): wrong.append("not there at the end: " + name)
            if plans is not None:
                key, value = plans.split("=", 1); value = json.dumps(json.loads(here(value)), ensure_ascii=False, sort_keys=True)
                if planned(home, key) != value: wrong.append("the app's plan has %s = %s" % (key, planned(home, key)))
                if planned(home + "-cli", key) != value: wrong.append("the command's plan has %s = %s (%s)" % (key, planned(home + "-cli", key), ran.stdout.strip()[:120]))
            sh("defaults", "delete", CLI_DOMAIN)
            sh("defaults", "delete", DOMAIN)
            if wrong: bad += 1
            # (how a menu was opened, where a press didn't open it: for reading a run on another Mac)
            how = ["how: " + " ".join(s[2:])[:260] for s in said if s[0] == "PRESSED" and len(s) > 2]
            # (and a field that wasn't simply typed in once: its text box came late, the text didn't stay, or it went into its accessibility value)
            how += ["how: %s %s" % (s[1], s[3][:220]) for s in said if s[0] == "TYPED" and len(s) > 3 and s[3] != "typed 1 time"]
            if how and not wrong: menu = menu + how
            if twice and not wrong: menu = menu + ["how: at the second try"]
            print("%s line %d: %s\n     %s%s" % ("FAIL" if wrong else "ok  ", n, steps, "\n     ".join(c for c in open(REPO + "/tests/app-buttons.txt").read().split("\n")[n - 1].split("\t")[1:]),
                                                 "".join("\n     " + w for w in wrong) if wrong else "".join("\n     " + (m if m.startswith("how: ") else "menus: " + m) for m in menu)), flush=True)
        print("%d of %d lines failed" % (bad, len(todo)) if bad else "all passed (%d lines; what the window shows compared with what the command printed %d times)" % (len(todo), compared))
        return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
