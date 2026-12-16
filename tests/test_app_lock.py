#!/usr/bin/env python3
"""The Mac app's lock (Settings → General → Lock VPN Sync), tried on a scratch copy of the app on made-up servers.

The copy and its demo home are tests/test_app_buttons.py's (bundle id local.vpn-sync.buttons, built in a temporary folder,
never installed; the installed app and its settings aren't touched). The system's question (Touch ID, the Mac's password)
is never raised: VPNSYNC_PREVIEW_UNLOCK stands in for it (yes, no as Cancel, fail, slow: yes after 4 seconds, nopassword:
this Mac's account has none; "yes,no": yes to the first question, no to the next). Each case starts the copy, has it press or do the steps (UITestHooks.swift: "lock", "sleep",
"switch", "reopen", "openfile", "minimise", "unminimise", "wait:N", "look", "picture:NAME"), and holds what it then says to the rules below. While
locked, none of the servers' or devices' names may be on screen, in what a screen reader can reach from the app, or in
what the windows put away still hold; the menus' commands are greyed out.

Windows of the copy open and close while this runs (a minute or so a case).

  tests/test_app_lock.py                     every case
  tests/test_app_lock.py sheet idle          the cases with one of these words in their names
  VPNSYNC_LOCK_PICTURES=DIR tests/test_app_lock.py      and keep the pictures of the windows there
"""
import os, re, signal, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_app_buttons as buttons

# what the demo servers are called and have: none of it may be readable while locked
NAMES = ["Tokyo", "Frankfurt", "Oregon", "alex-iphone", "living-room-tv", "work-laptop", "macbook-pro", "pixel-8", "kids-tablet", "office-pc",
         "dev-box", "198.51.100.", "81.2.69.", "216.160.83.", "devices online"]
ON = ["-lockApp", "<true/>"]
LAST = {}           # what else the last run saved


def start(binary, home, steps, args, env, pictures, wait=240):
    """Starts the copy on the demo home and has it do the steps: [[KIND, …] for each line it wrote], and what it saved."""
    buttons.sh("defaults", "delete", buttons.DOMAIN)
    e = dict(os.environ, HOME=home, VPNSYNC_HOME=home, VPNSYNC_PREVIEW="press", VPNSYNC_PREVIEW_PRESS=steps, VPNSYNC_PICTURES=pictures,
             VPNSYNC_PREVIEW_FILE=home + "/chosen.sh", VPNSYNC_PREVIEW_FOLDER=home + "/Chosen", **env)
    with open(home + "/app.err", "w") as err:
        p = subprocess.Popen([binary, "-selectedServer", "Tokyo", "-notify", "<false/>", "-limitAlerts", "<false/>", "-monitoring", "<true/>",
                              "-AppleLanguages", "(en)", *args], env=e, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=err, start_new_session=True)
        try:
            until = time.time() + wait
            while time.time() < until and p.poll() is None and "\nDONE\n" not in "\n" + open(home + "/app.err").read(): time.sleep(0.3)
        finally:
            try: os.killpg(p.pid, signal.SIGTERM)
            except ProcessLookupError: pass
            p.wait()
    saved = buttons.saved(buttons.DOMAIN, "lockApp")
    LAST["lockAfterMinutes"] = buttons.saved(buttons.DOMAIN, "lockAfterMinutes")
    buttons.sh("defaults", "delete", buttons.DOMAIN)
    return [l.split("\t") for l in open(home + "/app.err").read().split("\n")], saved


def looks(said):
    """Each "look": {LOCKED, WINDOWS [(what, visible, sheet, mini)], AXTEXT, AXALL, MENU {title: [items]}}."""
    out, cur = [], None
    for s in said:
        if s[0] == "LOCKED": cur = {"LOCKED": s[1] == "true", "MENU": {}}; out.append(cur)
        elif cur is not None and s[0] == "WINDOWS":
            cur["WINDOWS"] = [w for w in s[1:] if not w.startswith("NSStatusBarWindow")]
        elif cur is not None and s[0] in ("AXTEXT", "AXALL"): cur[s[0]] = s[1:]
        elif cur is not None and s[0] == "MENU": cur["MENU"][s[1]] = s[2:]
    return out


def shown(look, ident):
    """Whether the window of that identifier (main, lock, Settings, panel-preview) is on screen."""
    return any(("id=" + ident) in w and "visible=true" in w for w in look["WINDOWS"])


def names(texts):
    return sorted(set(n for n in NAMES for t in texts if n in t))


def locked_right(look, where, extra_ok=()):
    """What every look while locked must be: the lock only."""
    bad = []
    if not look["LOCKED"]: bad.append("%s: not locked" % where)
    if names(look.get("AXTEXT", [])): bad.append("%s: a screen reader reaches %s" % (where, names(look["AXTEXT"])))
    if names(look.get("AXALL", [])): bad.append("%s: the windows put away still hold %s" % (where, names(look["AXALL"])))
    on = [w for w in look["WINDOWS"] if "visible=true" in w and not any(("id=" + i) in w for i in ("lock",) + tuple(extra_ok))]
    if on: bad.append("%s: on screen besides the lock: %s" % (where, on))
    tools = look["MENU"].get("Tools", [])
    if not tools or not all(i.endswith(" (off)") for i in tools): bad.append("%s: the Tools menu isn't greyed out: %s" % (where, tools))
    return bad


def controls(said):
    """Each list of controls the copy wrote."""
    return [s[1:] for s in said if s[0] == "CONTROLS"]


def asked(said):
    return sum(1 for s in said if s[0] == "ASKED" and s[1:] == ["unlock"])


def case_starts_locked(run):
    said, _ = run("look;picture:locked;panel;look;picture:locked-panel", ON)
    lk, bad = looks(said), []
    if len(lk) != 2: return ["the copy didn't look twice"]
    bad += locked_right(lk[0], "at start")
    bad += locked_right(lk[1], "with the menu bar panel open", ("panel-preview",))
    if not shown(lk[1], "panel-preview"): bad.append("the menu bar panel didn't open (with the lock in it)")
    if "Lock VPN Sync Now (off)" not in lk[0]["MENU"].get("VPN Sync", []): bad.append("Lock VPN Sync Now isn't greyed out: %s" % lk[0]["MENU"].get("VPN Sync"))
    for c in controls(said):
        if sorted(set(x.split(" [")[0] for x in c) - {"this button also has an action to zoom the window"}) != ["Unlock"]: bad.append("controls there while locked: %s" % c)
    return bad


def case_cancel_fail_and_twice(run):
    bad = []
    said, _ = run("Unlock;Unlock;look", ON, {"VPNSYNC_PREVIEW_UNLOCK": "no"})
    lk = looks(said)
    if asked(said) != 2 or not lk or not lk[-1]["LOCKED"]: bad.append("cancelled twice: asked %d times, locked %s" % (asked(said), lk and lk[-1]["LOCKED"]))
    if lk: bad += locked_right(lk[-1], "after Cancel")
    said, _ = run("Unlock;look;picture:failed", ON, {"VPNSYNC_PREVIEW_UNLOCK": "fail"})
    lk = looks(said)
    if not lk or not lk[-1]["LOCKED"]: bad.append("a failed question unlocked it")
    elif not any("Not unlocked" in t for t in lk[-1].get("AXTEXT", [])): bad.append("a failed question didn't say so")
    if lk: bad += locked_right(lk[-1], "after a failed question")
    # (the second press comes while the question is up: the button is greyed out, and only once it has answered is it pressed, unlocked by then)
    said, _ = run("Unlock;Unlock;look", ON, {"VPNSYNC_PREVIEW_UNLOCK": "slow"})
    lk = looks(said)
    if asked(said) != 1: bad.append("Unlock pressed while the question was up asked again: %d questions" % asked(said))
    if not lk or lk[-1]["LOCKED"]: bad.append("the slow yes didn't unlock")
    # (the Mac sleeps while the question is up: its yes, after that, doesn't count)
    said, _ = run("Unlock;sleep;wait:3;look", ON, {"VPNSYNC_PREVIEW_UNLOCK": "slow"})
    lk = looks(said)
    if not lk or not lk[-1]["LOCKED"]: bad.append("a yes to a question asked before the Mac slept unlocked it")
    elif lk: bad += locked_right(lk[-1], "after a yes from before the sleep")
    return bad


def case_sheet_open_when_it_locks(run):
    said, _ = run("Unlock;Show QR code for alex-iphone;look;lock;look;picture:sheet-locked;Unlock;look", ON)
    lk, bad = looks(said), []
    if len(lk) != 3: return ["the copy didn't look three times"]
    if lk[0]["LOCKED"] or not any("sheet=true" in w and "visible=true" in w for w in lk[0]["WINDOWS"]): bad.append("the QR code's sheet wasn't open: %s" % lk[0]["WINDOWS"])
    bad += locked_right(lk[1], "with the QR code's sheet open when it locked")
    if lk[2]["LOCKED"] or not any("sheet=true" in w and "visible=true" in w for w in lk[2]["WINDOWS"]): bad.append("the sheet isn't back after Unlock: %s" % lk[2]["WINDOWS"])
    return bad


def case_settings_reopen_and_a_file(run):
    said, _ = run("Unlock;Settings;lock;look;bar:VPN Sync > Settings…;look;reopen;look;openfile;look;picture:after-reopen", ON)
    lk, bad = looks(said), []
    if len(lk) != 4: return ["the copy didn't look four times"]
    for l, where in zip(lk, ("with Settings open when it locked", "after ⌘, while locked", "after the Dock's icon was clicked", "after a file was opened with it")):
        bad += locked_right(l, where)
    if not shown(lk[2], "lock"): bad.append("the Dock's icon didn't bring the lock up")
    said, _ = run("Unlock;look", ON)
    return bad


def case_minimised(run):
    # (a minimised window can't leave the Dock without coming on screen: it stays, with the lock as its picture there, and
    # opened from the Dock it is put away like any other)
    said, _ = run("Unlock;minimise;wait:2;look;lock;look;unminimise;wait:2;look;Unlock;look;minimise;wait:2;lock;panel;Unlock;look", ON)
    lk, bad = looks(said), []
    if len(lk) != 5: return ["the copy didn't look five times"]
    mini = lambda l: [w for w in l["WINDOWS"] if "id=main" in w and "mini=true" in w]
    if not mini(lk[0]): return ["the window wasn't minimised: %s" % lk[0]["WINDOWS"]]
    bad += locked_right(lk[1], "with the window minimised")
    if not all("dock=lock" in w for w in mini(lk[1]) or ["none"]): bad.append("the Dock shows the minimised window, not the lock: %s" % lk[1]["WINDOWS"])
    bad += locked_right(lk[2], "with the window opened from the Dock")
    if not shown(lk[2], "lock"): bad.append("opened from the Dock, no lock where it was: %s" % lk[2]["WINDOWS"])
    if lk[3]["LOCKED"] or not shown(lk[3], "main"): bad.append("the window isn't back after Unlock: %s" % lk[3]["WINDOWS"])
    if lk[4]["LOCKED"] or not mini(lk[4]) or any("dock=lock" in w for w in mini(lk[4])): bad.append("locked and unlocked while minimised: %s" % lk[4]["WINDOWS"])
    return bad


def case_idle_sleep_and_another_user(run):
    said, _ = run("Unlock;wait:14;look;Unlock;sleep;look;Unlock;switch;look;Unlock;look", ON, {"VPNSYNC_PREVIEW_IDLE": "6"})
    lk, bad = looks(said), []
    if len(lk) != 4: return ["the copy didn't look four times"]
    for l, where in zip(lk, ("after 6 seconds without use", "after the Mac went to sleep", "after another user was switched to")): bad += locked_right(l, where)
    if lk[3]["LOCKED"]: bad.append("Unlock didn't unlock at the end")
    return bad


def case_settings(run):
    bad = []
    said, saved = run("look;Settings;General;picture:settings-off;Lock after;Lock VPN Sync;look;picture:settings-on;Lock after;choose:5 minutes", [])
    lk = looks(said)
    if not lk or lk[0]["LOCKED"]: bad.append("locked although it's off by default")
    if asked(said): bad.append("turning it on asked")
    if saved != "1": bad.append("turning it on saved lockApp = %s" % saved)
    if not any(s[:3] == ["NOCONTROL", "Lock after", "there, greyed out"] for s in said): bad.append("Lock after isn't greyed out while it's off")
    if LAST.get("lockAfterMinutes") != "5": bad.append("Lock after → 5 minutes saved %s" % LAST.get("lockAfterMinutes"))
    said, saved = run("Unlock;Settings;General;Lock VPN Sync;look", ON)
    if asked(said) != 2: bad.append("turning it off didn't ask (%d questions, with the unlock)" % asked(said))
    if saved != "0": bad.append("turning it off with a yes saved lockApp = %s" % saved)
    said, saved = run("Unlock;Settings;General;Lock VPN Sync;look", ON, {"VPNSYNC_PREVIEW_UNLOCK": "yes,no"})
    # (it was on from the command line's -lockApp, which isn't saved: Cancel saves nothing, and a 0 would be off)
    if asked(said) != 2 or saved == "0" or not (looks(said) or [{}])[-1].get("LOCKED") is False:
        bad.append("turning it off with Cancel: %d questions, lockApp = %s" % (asked(said), saved))
    return bad


def case_no_password(run):
    said, saved = run("Settings;General;picture:no-password;Lock VPN Sync;look", [], {"VPNSYNC_PREVIEW_UNLOCK": "nopassword"})
    lk, bad = looks(said), []
    if saved == "1": bad.append("turned on without a password on the Mac's account")
    if not any(s[0] == "NOCONTROL" and s[1] == "Lock VPN Sync" and "greyed out" in "\t".join(s) for s in said): bad.append("Lock VPN Sync isn't greyed out")
    if not lk or not any("has no password" in t for t in lk[-1].get("AXTEXT", [])): bad.append("Settings doesn't say why")
    return bad


def case_quit_while_locked(run):
    # (macOS remembers which windows were open for the next launch, and while locked none is: the next launch has the lock
    # alone, and Unlock opens the window. The other cases have it forget, so that what one leaves doesn't change the next;
    # this one ends with the window open, as the copy's other tests expect it.)
    bad = []
    run("Unlock;wait:2", ON, keep=True)
    run("wait:2;look", ON, keep=True)
    said, _ = run("wait:3;look;Unlock;wait:1;look", ON, keep=True)
    lk = looks(said)
    if len(lk) != 2: return ["the copy didn't look twice"]
    bad += locked_right(lk[0], "opened again after quitting while locked")
    if not shown(lk[0], "lock"): bad.append("no lock on screen when it opened again: %s" % lk[0]["WINDOWS"])
    if lk[1]["LOCKED"] or not shown(lk[1], "main"): bad.append("no window after Unlock: %s" % lk[1]["WINDOWS"])
    said, _ = run("reopen;wait:2;look", [], keep=True)
    lk = looks(said)
    if not lk or not shown(lk[-1], "main"): bad.append("with the lock off, the Dock's icon didn't open the window: %s" % (lk and lk[-1]["WINDOWS"]))
    return bad


CASES = [case_starts_locked, case_cancel_fail_and_twice, case_sheet_open_when_it_locks, case_settings_reopen_and_a_file, case_minimised,
         case_idle_sleep_and_another_user, case_settings, case_no_password,
         case_quit_while_locked]


def main(args):
    todo = [c for c in CASES if not args or any(a.lower() in c.__name__ for a in args)]
    with tempfile.TemporaryDirectory(prefix="vpn-sync-lock-") as work:
        built = os.environ.get("VPNSYNC_BUTTONS_BUILD", work)
        os.makedirs(built, exist_ok=True); demo, binary = buttons.build(built)
        pictures = os.environ.get("VPNSYNC_LOCK_PICTURES") or work + "/pictures"
        os.makedirs(pictures, exist_ok=True)
        n, bad = [0], 0

        def run(steps, args, env=None, keep=False):
            n[0] += 1
            home = os.path.realpath("%s/home-%d" % (work, n[0])); buttons.demo_home(demo, home)
            return start(binary, home, steps, list(args) + ([] if keep else ["-ApplePersistenceIgnoreState", "YES"]), env or {}, pictures)

        try:
            for c in todo:
                wrong = c(run)
                bad += bool(wrong)
                print("%s %s%s" % ("FAIL" if wrong else "ok  ", c.__name__[5:].replace("_", " "), "".join("\n     " + w for w in wrong)), flush=True)
        finally:
            buttons.forget()
        if os.environ.get("VPNSYNC_LOCK_PICTURES"): print("pictures: " + pictures)
        print("%d of %d cases failed" % (bad, len(todo)) if bad else "all passed (%d cases)" % len(todo))
        return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
