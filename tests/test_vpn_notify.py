#!/usr/bin/env python3
"""Tests for server/bin/vpn-notify: python3 tests/test_vpn_notify.py (a local service, nothing is sent out)"""
import contextlib, http.server, importlib.machinery, importlib.util, io, json, os, socket, subprocess, sys, tempfile, threading, time, unittest

TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "bin", "vpn-notify")
sys.dont_write_bytecode = True


def module():
    l = importlib.machinery.SourceFileLoader("vpn_notify", TOOL)
    m = importlib.util.module_from_spec(importlib.util.spec_from_loader("vpn_notify", l)); l.exec_module(m)
    return m


class Service(http.server.BaseHTTPRequestHandler):
    got, answer, beats = [], 200, []

    def do_GET(self):
        Service.beats.append(self.path)
        if self.path == "/slow": time.sleep(3)
        self.send_response(200); self.end_headers()

    def do_POST(self):
        Service.got.append((self.path, dict(self.headers), self.rfile.read(int(self.headers["Content-Length"])).decode()))
        self.send_response(Service.answer)
        if Service.answer == 307: self.send_header("Location", "/elsewhere")
        self.end_headers()

    def log_message(self, *a): pass


class Notify(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); d = self.d = self.tmp.name
        os.makedirs(d + "/usage"); os.makedirs(d + "/addons")
        with open(d + "/systemctl", "w") as f: f.write('#!/bin/sh\ncat "%s/units"\n' % d)
        os.chmod(d + "/systemctl", 0o755)
        os.environ.update(VPN_NOTIFY_CONF=d + "/notify.json", VPN_NOTIFY_STATE=d + "/state.json", VPN_NOTIFY_SPARE=d + "/spare.json", VPN_NOTIFY_USAGE=d + "/usage", ADDON_DIR=d + "/addons",
                          SYSTEMCTL=d + "/systemctl", VPN_NOTIFY_HEARTBEAT=d + "/heartbeat.json", VPN_REPORT_BOOT_ID=d + "/boot", VPN_REPORT_ENDPOINT=d + "/endpoint", VPN_NOTIFY_MEMINFO=d + "/mem", SUB_DIR=d + "/sub")
        os.environ.update(DDNS_CONF=d + "/ddns.conf", DDNS_STATE=d + "/ddns.state", VPN_NOTIFY_REPORT=d + "/vpn-report", VPN_NOTIFY_MOVED_EVERY="0")
        self.began = int(time.time())
        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Service); threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        Service.got.clear(); Service.beats.clear(); Service.answer = 200
        self.url = "http://127.0.0.1:%d" % self.srv.server_port
        self.unit("active"); self.put("boot", "a"); self.put("endpoint", "203.0.113.1"); self.mem(50)
        self.m = module()
        self.m.percent = lambda p=self.m.percent: dict(p(), disk=10)
        self.put("notify.json", json.dumps({"kind": "webhook", "url": self.url + "/hook", "label": "Tokyo", "lang": "en"}))

    def tearDown(self):
        self.srv.shutdown(); self.srv.server_close(); self.tmp.cleanup()

    def put(self, n, t):
        with open(os.path.join(self.d, n), "w") as f: f.write(t)

    def unit(self, state, sub="running"):
        self.put("units", "Id=xray.service\nActiveState=%s\nSubState=%s\n\nId=wg-quick@wg0.service\nActiveState=active\nSubState=exited\n" % (state, sub))

    def mem(self, pct): self.put("mem", "MemTotal: 100 kB\nMemAvailable: %d kB\n" % (100 - pct))

    def check(self):
        Service.got.clear()
        self.assertEqual(self.m.main(["check"]), 0)
        return [json.loads(g[2])["message"] for g in Service.got]

    def test_a_full_disk_doesnt_stop_the_alerts(self):
        self.check(); real = self.m.save
        def full(path, d):
            if path == self.m.STATE: raise OSError(28, "No space left on device")
            real(path, d)
        self.m.save = full; self.unit("failed", "failed")
        self.assertEqual(sum(len(self.check()) for _ in range(4)), 1)                         # told, once
        # with room again: a change made before the next look isn't undone by it
        self.assertTrue(os.path.exists(self.m.SPARE)); self.m.save = real; self.m.probe = lambda *_: True
        self.assertEqual(self.m.main(["watch", "osaka", "203.0.113.2", "22"]), 0); self.assertFalse(os.path.exists(self.m.SPARE))
        self.assertEqual(self.check(), []); self.assertIn("osaka", self.m.load(self.m.STATE)["watch"]); self.m.main(["unwatch", "osaka"])
        self.unit("active"); self.assertEqual(sum(len(self.check()) for _ in range(3)), 1)

    def test_quiet_when_nothing_happens(self):
        self.put("usage/paused.tsv", "tv\tdaily\t2026-01-01\n")
        self.assertEqual(self.check(), []); self.assertEqual(self.check(), [])

    def usage(self, day, limits, plimits="", people="", **used):
        """vpn-usage's report, as the server's own would be: used is what each device had today and this month."""
        self.put("usage/limits.tsv", limits); self.put("usage/plimits.tsv", plimits)
        tab = lambda kind, t: "".join("%s\t%s\n" % (kind, l) for l in t.splitlines())
        self.put("report", "USAGEAT\t1\t%s\n" % day + "".join("USAGE\t%s\t%d\t0\t%d\t0\n" % (n, a, b) for n, (a, b) in used.items())
                 + tab("LIMIT", limits) + tab("PLIMIT", plimits) + tab("PERSON", people))
        self.put("vpn-usage", '#!/bin/sh\ncat "%s/report"\n' % self.d); os.chmod(self.d + "/vpn-usage", 0o755)
        self.m.VPN_USAGE = self.d + "/vpn-usage"

    def test_a_limit_that_only_alerts(self):
        """80% and 100%, once each a day, though no app is open and nothing is paused."""
        lim = "tv\t100\t0\talert\n"
        self.check()
        self.usage("2026-01-20", lim, tv=(79, 79)); self.assertEqual(self.check(), [])
        self.usage("2026-01-20", lim, tv=(84, 84)); self.assertEqual(self.check(), ["tv has used 84% of its daily limit."]); self.assertEqual(self.check(), [])
        self.usage("2026-01-20", lim, tv=(130, 130)); self.assertEqual(self.check(), ["tv reached its daily limit. It isn't paused: this limit only alerts."]); self.assertEqual(self.check(), [])
        self.usage("2026-01-21", lim, tv=(0, 130)); self.assertEqual(self.check(), [])
        self.usage("2026-01-21", lim, tv=(200, 330)); self.assertEqual(self.check(), ["tv reached its daily limit. It isn't paused: this limit only alerts."])        # (not 80% too)
        self.usage("2026-01-21", "tv\t230\t0\talert\n", tv=(200, 330)); self.assertEqual(self.check(), ["tv has used 86% of its daily limit."])        # (another limit)

    def test_a_limit_that_pauses(self):
        lim = "tv\t0\t100\tpause\n"
        self.check()
        self.usage("2026-01-20", lim, tv=(1, 80)); self.assertEqual(self.check(), ["tv has used 80% of its monthly limit."])
        self.usage("2026-01-20", lim, tv=(30, 110)); self.put("usage/paused.tsv", "tv\tmonthly\t2026-01-20\n")
        self.assertEqual(self.check(), ["tv reached its monthly limit and is paused until the 1st."]); self.assertEqual(self.check(), [])
        self.usage("2026-01-21", lim, tv=(0, 110)); self.assertEqual(self.check(), [])        # (another day of the same month)

    def test_a_persons_limit(self):
        self.check()
        self.usage("2026-01-20", "", "Alex\t100\t0\talert\n", "tv\tAlex\nphone\tAlex\nmac\tSam\n", tv=(50, 50), phone=(35, 35), mac=(500, 500))
        self.assertEqual(self.check(), ["Alex has used 85% of its daily limit."])

    def test_a_limit_from_before(self):
        """What was so when alerts were set up, or when the tools were updated, isn't news; a report that can't be read changes nothing."""
        self.usage("2026-01-20", "tv\t100\t0\talert\n", tv=(90, 90)); self.assertEqual(self.check(), [])
        with open(self.d + "/state.json") as f: s = json.load(f)
        del s["limits"]; self.put("state.json", json.dumps(s)); self.assertEqual(self.check(), [])
        self.put("report", ""); self.assertEqual(self.check(), [])
        self.usage("2026-01-20", "tv\t100\t0\talert\n", tv=(95, 95)); self.assertEqual(self.check(), [])

    def places(self, over, held=""):
        """What vpn-usage writes: who is over a limit of places now, and who is paused for it."""
        self.put("usage/places-over.tsv", over); self.put("usage/places-held.tsv", held)

    def later(self, hours=1):
        """A pause's end that's still to come, in vpn-usage's seconds. (The same each time it's asked: it tells a pause from the next.)"""
        return self.began + hours * 3600

    def another_day(self):
        """What was told today was told yesterday."""
        with open(self.d + "/state.json") as f: s = json.load(f)
        for w in ("places", "nights"): s[w] = {k: "2026-01-01" for k in s[w]}
        self.put("state.json", json.dumps(s))

    def test_a_pause_that_goes_on_after_midnight_isnt_news(self):
        """A device on WireGuard that stays connected: its pause goes on, and its time is over. Told once, in both languages."""
        self.check()
        for lang, hour, night, plain, ann in (
                ("en", "tv is in use from 3 places at once. Its limit is 2. It's paused for at least an hour.", "tv is in use from 3 places at once. Its limit is 2. It's paused until midnight at the earliest.",
                 "tv is in use from 3 places at once. Its limit is 2.", "Ann has 3 devices in use at once. The limit is 2. They're paused until midnight at the earliest."),
                ("zh-Hans", "tv 同时在 3 个地方使用，上限是 2 个。已暂停至少一小时。", "tv 同时在 3 个地方使用，上限是 2 个。已暂停，最早午夜恢复。",
                 "tv 同时在 3 个地方使用，上限是 2 个。", "Ann 有 3 台设备同时在使用，上限是 2 台。这些设备已暂停，最早午夜恢复。")):
            self.put("notify.json", json.dumps({"kind": "webhook", "url": self.url + "/hook", "label": "Tokyo", "lang": lang}))
            with open(self.d + "/state.json") as f: s = json.load(f)
            s["places"], s["nights"], s["pauses"] = {}, {}, {}; self.put("state.json", json.dumps(s))
            over, until = "tv\t3\t2\tpause\t1\n", self.later()
            row = lambda until, nth, who="tv": "%s\t%d\t3\t2\t%d\tx\n" % (who, until, nth)
            for nth, text in ((1, hour), (2, night)):
                self.places(over, row(until + nth, nth)); self.assertEqual(self.check(), [text])
                self.another_day(); self.assertEqual(self.check(), [], "it goes on, and its time isn't over yet")
            self.places("@Ann\t3\t2\tpause\t1\n", row(until, 2, "@Ann")); self.assertEqual(self.check(), [ann]); self.another_day(); self.assertEqual(self.check(), [])
            # a pause of the new day is news again
            self.places(over, row(until + 9, 1)); self.assertEqual(self.check(), [hour]); self.assertEqual(self.check(), [])
            # one whose time is over before it was told: nothing of how long
            for nth in (1, 2):
                self.another_day(); self.places(over, row(self.began - nth, nth)); self.assertEqual(self.check(), [plain]); self.assertEqual(self.check(), [])
                self.another_day(); self.assertEqual(self.check(), [])

    def test_too_many_places_at_once(self):
        self.check()
        self.places("tv\t3\t2\talert\t1\n"); self.assertEqual(self.check(), ["tv is in use from 3 places at once. Its limit is 2."])
        self.places("tv\t4\t2\talert\t1\n"); self.assertEqual(self.check(), [])
        self.places(""); self.assertEqual(self.check(), []); self.places("tv\t3\t2\talert\t9\n"); self.assertEqual(self.check(), [], "once a day")
        self.places("phone\t3\t2\tpause\t1\ntv\t3\t2\talert\t9\n", "phone\t%d\t3\t2\t1\t2026-01-20\n" % self.later())
        self.assertEqual(self.check(), ["phone is in use from 3 places at once. Its limit is 2. It's paused for at least an hour."])
        self.places("pad\t3\t1\tpause\t1\n", "pad\t%d\t3\t1\t2\t2026-01-20\n" % self.later())
        self.assertEqual(self.check(), ["pad is in use from 3 places at once. Its limit is 1. It's paused until midnight at the earliest."])
        self.places("mac\t3\t1\tpause\t1\n", "mac\t99\t0\t0\t1\t2026-01-20\n")          # (resumed by hand: over, and not paused)
        self.assertEqual(self.check(), ["mac is in use from 3 places at once. Its limit is 1."])

    def test_too_many_places_on_another_day(self):
        self.check(); self.places("tv\t3\t2\talert\t1\n"); self.assertEqual(len(self.check()), 1)
        with open(self.d + "/state.json") as f: s = json.load(f)
        self.assertEqual(s["places"], {"tv": time.strftime("%Y-%m-%d")}); s["places"]["tv"] = "2026-01-01"; self.put("state.json", json.dumps(s))
        self.assertEqual(self.check(), ["tv is in use from 3 places at once. Its limit is 2."]); self.assertEqual(self.check(), [])

    def test_the_pause_until_midnight_is_told_after_the_days_first_alert(self):
        self.check()
        for lang, texts in (("en", ("tv is in use from 3 places at once. Its limit is 2. It's paused for at least an hour.",
                                    "tv is in use from 3 places at once. Its limit is 2. It's paused until midnight at the earliest.",
                                    "Ann has 3 devices in use at once. The limit is 2.",
                                    "Ann has 3 devices in use at once. The limit is 2. They're paused until midnight at the earliest.")),
                            ("zh-Hans", ("tv 同时在 3 个地方使用，上限是 2 个。已暂停至少一小时。", "tv 同时在 3 个地方使用，上限是 2 个。已暂停，最早午夜恢复。",
                                         "Ann 有 3 台设备同时在使用，上限是 2 台。", "Ann 有 3 台设备同时在使用，上限是 2 台。这些设备已暂停，最早午夜恢复。"))):
            self.put("notify.json", json.dumps({"kind": "webhook", "url": self.url + "/hook", "label": "Tokyo", "lang": lang}))
            with open(self.d + "/state.json") as f: s = json.load(f)
            s["places"], s["nights"], s["pauses"] = {}, {}, {}; self.put("state.json", json.dumps(s))
            held = lambda nth: "tv\t%d\t3\t2\t%d\tx\n" % (self.later(nth), nth)
            self.places("tv\t3\t2\tpause\t1\n", held(1)); self.assertEqual(self.check(), [texts[0]])
            self.places(""); self.assertEqual(self.check(), [])
            self.places("tv\t3\t2\tpause\t2\n", held(2)); self.assertEqual(self.check(), [texts[1]]); self.assertEqual(self.check(), [])
            # (no third one: not for the same pause, nor for another, nor when it's over and only told)
            self.places(""); self.check(); self.places("tv\t3\t2\tpause\t3\n", held(3)); self.assertEqual(self.check(), [])
            self.places("tv\t3\t2\talert\t4\n"); self.assertEqual(self.check(), [])
            self.places("@Ann\t3\t2\talert\t1\n"); self.assertEqual(self.check(), [texts[2]])
            self.places("@Ann\t3\t2\tpause\t2\n", "@Ann\t%d\t3\t2\t2\tx\n" % self.later()); self.assertEqual(self.check(), [texts[3]]); self.assertEqual(self.check(), [])

    def test_a_first_pause_after_the_days_alert_isnt_told_again(self):
        self.check(); self.places("tv\t3\t2\talert\t1\n"); self.assertEqual(len(self.check()), 1)
        self.places("tv\t3\t2\tpause\t1\n", "tv\t%d\t3\t2\t1\tx\n" % self.later()); self.assertEqual(self.check(), [])

    def test_a_persons_devices_at_once(self):
        self.check()
        self.places("@Ann\t3\t2\talert\t1\n@@x\t4\t2\tpause\t1\n@Bo\t5\t2\tpause\t1\nAnn\t2\t1\talert\t1\n", "@@x\t%d\t4\t2\t1\tx\n@Bo\t%d\t5\t2\t2\tx\n" % (self.later(), self.later()))
        self.assertEqual(self.check(), ["@x has 4 devices in use at once. The limit is 2. They're paused for at least an hour.", "Ann has 3 devices in use at once. The limit is 2.",
                                        "Bo has 5 devices in use at once. The limit is 2. They're paused until midnight at the earliest.", "Ann is in use from 2 places at once. Its limit is 1."])

    def test_too_many_places_isnt_news_the_first_time(self):
        """Alerts just set up, or an update from tools that didn't look."""
        self.places("tv\t3\t2\talert\t1\n"); self.assertEqual(self.check(), []); self.assertEqual(self.check(), [])
        with open(self.d + "/state.json") as f: s = json.load(f)
        del s["places"]; self.put("state.json", json.dumps(s)); self.assertEqual(self.check(), []); self.assertEqual(self.check(), [])
        self.places("tv\t3\t2\talert\t1\npad\t3\t2\talert\t1\nodd\n\nx\ty\tz\n"); self.assertEqual(self.check(), ["pad is in use from 3 places at once. Its limit is 2."])

    def test_too_many_places_in_chinese(self):
        say = lambda k, *v: self.m.TEXT[k][1].format(*v)
        self.assertEqual(say("places", "tv", 3, 2), "tv 同时在 3 个地方使用，上限是 2 个。")
        self.assertEqual(say("placeshour", "tv", 3, 2), "tv 同时在 3 个地方使用，上限是 2 个。已暂停至少一小时。")
        self.assertEqual(say("placesnight", "tv", 3, 2), "tv 同时在 3 个地方使用，上限是 2 个。已暂停，最早午夜恢复。")
        self.assertEqual(say("devices", "Ann", 3, 2), "Ann 有 3 台设备同时在使用，上限是 2 台。")
        self.assertEqual(say("deviceshour", "Ann", 3, 2), "Ann 有 3 台设备同时在使用，上限是 2 台。这些设备已暂停至少一小时。")
        self.assertEqual(say("devicesnight", "Ann", 3, 2), "Ann 有 3 台设备同时在使用，上限是 2 台。这些设备已暂停，最早午夜恢复。")

    def test_the_overage_guard(self):
        self.check()
        self.put("usage/paused.tsv", "tv\toverage\t2026-01-20\nphone\toverage\t2026-01-20\nmac\toverage\t2026-01-20\n"); self.put("usage/guard-done.tsv", "tv\t2026-01\nphone\t2026-01\n")
        self.assertEqual(self.check(), ["The overage guard paused 2 device(s) until the next month: nearly all of the provider's data allowance is used."])        # (the Mac was paused by hand)
        self.assertEqual(self.check(), [])

    def test_a_version_that_cant_wait(self):
        self.m.UPKEEP = self.d + "/upkeep"; self.put("upkeep", "CHECKED\t1\nUPDATE\txray\tXray\t26.10.21\t26.11.9\t1\turgent\nUPDATE\tsing-box\tsing-box\t1.14.1\t1.14.9\t1\n")
        self.assertEqual(self.check(), ["Xray 26.10.21 has a security hole that can't wait. Update it in VPN Sync (Upkeep), and install the system's security updates."])
        self.assertEqual(self.check(), [])
        self.put("upkeep", "UPDATE\txray\tXray\t26.11.9\t26.11.9\t0\n"); self.assertEqual(self.check(), [])

    def test_a_failure_is_told_once_and_so_is_its_end(self):
        self.check(); self.unit("failed", "failed")
        self.assertEqual(self.check(), []); self.assertEqual(self.check(), ["Reality stopped working."]); self.assertEqual(self.check(), [])
        self.unit("active"); self.assertEqual(self.check(), ["Reality works again."])

    def test_a_vpn_stopped_by_hand_didnt_fail(self):
        self.check(); self.unit("inactive", "dead")
        self.assertEqual(self.check() + self.check(), [])

    def test_restart_and_new_address(self):
        self.check(); self.put("boot", "b"); self.put("endpoint", "203.0.113.9")
        self.assertEqual(self.check(), ["The server was restarted.", "The server has a new IP address: 203.0.113.9 (was 203.0.113.1). Devices need their new profiles."])

    def test_dynamic_dns(self):
        self.put("ddns.conf", "provider=duckdns\nname=tokyo.duckdns.org\ntoken=secret-token-0123456789\n"); self.check()
        self.put("endpoint", "203.0.113.9")
        self.assertEqual(self.check(), ["The server has a new IP address: 203.0.113.9 (was 203.0.113.1). Dynamic DNS is on: devices whose profiles have tokyo.duckdns.org follow by themselves."])
        self.put("ddns.state", "ip=203.0.113.1\nat=1\nerror=no answer from DuckDNS\nsince=2\n")
        self.assertEqual(self.check(), ["Dynamic DNS: tokyo.duckdns.org couldn't be moved to this server's IP (no answer from DuckDNS). It's tried again every 15 minutes."])
        self.assertEqual(self.check(), [])
        self.put("ddns.state", "ip=203.0.113.9\nat=3\nerror=\nsince=\n")
        self.assertEqual(self.check(), ["Dynamic DNS works again: tokyo.duckdns.org leads to this server."]); self.assertEqual(self.check(), [])
        self.put("ddns.state", "ip=203.0.113.9\nat=3\nerror=no answer from DuckDNS\nsince=4\n"); self.check()
        os.unlink(self.d + "/ddns.conf"); os.unlink(self.d + "/ddns.state")          # turned off meanwhile: nothing to say
        self.assertEqual(self.check(), [])
        self.put("notify.json", json.dumps({"kind": "webhook", "url": self.url + "/hook", "label": "Tokyo", "lang": "zh-Hans"}))
        self.put("ddns.conf", "name=tokyo.duckdns.org\n"); self.put("endpoint", "203.0.113.7")
        self.assertEqual(self.check(), ["服务器的 IP 地址已变为 203.0.113.7（原为 203.0.113.9）。动态 DNS 已开启：配置文件里是 tokyo.duckdns.org 的设备会自动跟上。"])
        self.put("ddns.state", "error=no answer from DuckDNS\n")
        self.assertEqual(self.check(), ["动态 DNS：未能把 tokyo.duckdns.org 指向这台服务器的 IP（no answer from DuckDNS），每 15 分钟重试一次。"])
        self.put("ddns.state", "error=\n"); self.assertEqual(self.check(), ["动态 DNS 已恢复：tokyo.duckdns.org 指向这台服务器。"])

    def test_a_name_of_your_own(self):
        # nothing moves it: a new IP says what to change, once, and not again as the name's own alert
        self.put("ddns.conf", "provider=own\nname=vpn.example.com\ntoken=\nzone=\n"); self.check()
        self.put("endpoint", "203.0.113.9")
        self.put("ddns.state", "ip=203.0.113.1\nat=1\nerror=it leads to 203.0.113.1, not to this server's IP 203.0.113.9\nsince=2\n")
        self.assertEqual(self.check(), ["The server has a new IP address: 203.0.113.9 (was 203.0.113.1). Profiles have vpn.example.com, a name of your own: point it at 203.0.113.9 where you keep your DNS, and devices connect again."])
        self.assertEqual(self.check(), [])
        self.put("ddns.state", "ip=203.0.113.9\nat=3\nerror=\nsince=\n")
        self.assertEqual(self.check(), ["Dynamic DNS works again: vpn.example.com leads to this server."]); self.assertEqual(self.check(), [])
        # its owner moved it before the server saw the new IP: nothing to do, and it says so
        self.put("endpoint", "203.0.113.10")
        self.assertEqual(self.check(), ["The server has a new IP address: 203.0.113.10 (was 203.0.113.9). Profiles have vpn.example.com, a name of your own, which leads to the new address already."])
        # the name's error is seen a moment before the new address: one alert, not two
        self.put("ddns.state", "error=it leads to 203.0.113.10, not to this server's IP 203.0.113.11\n")
        self.assertEqual(self.check(), ["Dynamic DNS: vpn.example.com is a name of your own, and it leads to 203.0.113.10, not to this server's IP 203.0.113.11. Change its record where you keep your DNS."])
        self.put("endpoint", "203.0.113.11"); self.assertEqual(self.check(), [])
        self.put("ddns.state", "error=\n"); self.assertEqual(self.check(), ["Dynamic DNS works again: vpn.example.com leads to this server."])
        self.put("endpoint", "203.0.113.9"); self.put("ddns.state", "ip=203.0.113.9\nat=3\nerror=\nsince=\n"); self.check()
        # the name was changed while the IP stayed
        self.put("ddns.state", "ip=203.0.113.9\nat=3\nerror=it leads to 198.51.100.4, not to this server's IP 203.0.113.9\nsince=4\n")
        self.assertEqual(self.check(), ["Dynamic DNS: vpn.example.com is a name of your own, and it leads to 198.51.100.4, not to this server's IP 203.0.113.9. Change its record where you keep your DNS."])
        self.assertEqual(self.check(), [])
        self.put("ddns.state", "error=\n"); self.check()
        self.put("notify.json", json.dumps({"kind": "webhook", "url": self.url + "/hook", "label": "Tokyo", "lang": "zh-Hans"}))
        self.put("endpoint", "203.0.113.7"); self.put("ddns.state", "error=it leads to 203.0.113.9, not to this server's IP 203.0.113.7\n")
        self.assertEqual(self.check(), ["服务器的 IP 地址已变为 203.0.113.7（原为 203.0.113.9）。配置文件里是你自己的域名 vpn.example.com：请在你管理 DNS 的地方把它指向 203.0.113.7，设备就能重新连接。"])
        self.put("ddns.state", "error=\n"); self.assertEqual(self.check(), ["动态 DNS 已恢复：vpn.example.com 指向这台服务器。"])
        self.put("ddns.state", "error=it leads to nothing, not to this server's IP 203.0.113.7\n")
        self.assertEqual(self.check(), ["动态 DNS：vpn.example.com 是你自己的域名，但 it leads to nothing, not to this server's IP 203.0.113.7。请在你管理 DNS 的地方修改它的记录。"])
        self.put("ddns.state", "error=\n"); self.check(); self.put("endpoint", "203.0.113.8")
        self.assertEqual(self.check(), ["服务器的 IP 地址已变为 203.0.113.8（原为 203.0.113.7）。配置文件里是你自己的域名 vpn.example.com，它已经指向新地址。"])

    def test_memory_once_until_it_recovers(self):
        self.check()
        out = []
        for p in (92, 93, 88, 95, 80, 91): self.mem(p); out += self.check()
        self.assertEqual(out, ["Memory is 92% full.", "Memory is 91% full."])

    def test_devices(self):
        self.check()
        day = lambda n: time.strftime("%Y-%m-%d", time.localtime(time.time() + n * 86400))
        self.put("usage/paused.tsv", "tv\texpired\tx\nkid\tmanual\tx\npad\tmonthly\tx\n"); self.put("usage/expiry.tsv", "guest\t%s\nlater\t%s\n" % (day(2), day(20)))
        self.assertEqual(self.check(), ["pad reached its monthly limit and is paused until the 1st.", "tv expired and is paused.", "guest has internet until %s." % day(2)])
        self.assertEqual(self.check(), [])

    def report(self, *issues):
        """vpn-report show, with these lines: ISSUE rows of (device, from, to)."""
        with open(self.d + "/vpn-report", "w") as f:
            f.write("#!/bin/sh\ncat <<'EOF'\nREPORT\t1\t1\t1\t1\n%sEND\nEOF\n" % "".join("ISSUE\t%s\twarn\tmoved\t%s\t%s\t2026-12-01\n" % i for i in issues))
        os.chmod(self.d + "/vpn-report", 0o755)

    def test_a_device_that_moved_is_told_once_a_week_for_each_vpn_it_left(self):
        self.report(); self.check()
        self.report(("phone", "wireguard", "reality"), ("tv", "openvpn", "wireguard"))
        self.assertEqual(self.check(), ["phone moved from WireGuard to Reality: WireGuard may be blocked where it is now.",
                                        "tv moved from OpenVPN to WireGuard: OpenVPN may be blocked where it is now."])
        self.assertEqual(self.check(), [])
        self.report(("phone", "wireguard", "openvpn"))                # the same VPN left: not again
        self.assertEqual(self.check(), [])
        self.report(("phone", "openvpn", "reality"))                  # another one left: told
        self.assertEqual(len(self.check()), 1)
        with open(self.d + "/state.json") as f: st = json.load(f)
        st["moved"]["phone|wireguard"] -= 8 * 86400
        with open(self.d + "/state.json", "w") as f: json.dump(st, f)
        self.report(("phone", "wireguard", "reality"))
        self.assertEqual(len(self.check()), 1)                        # a week on

    def test_moved_in_chinese_and_not_at_once_when_alerts_are_set_up_and_looked_for_every_half_hour(self):
        self.report(("phone", "wireguard", "reality"))
        with open(self.d + "/notify.json", "w") as f: json.dump({"kind": "webhook", "url": self.url + "/hook", "label": "Tokyo", "lang": "zh-Hans"}, f)
        self.assertEqual(self.check(), [])                            # what's so from the first look isn't news
        self.report(("tv", "openvpn", "reality"))
        self.assertEqual(self.check(), ["tv 已从 OpenVPN 换到 Reality：OpenVPN 在它现在所在的网络可能被屏蔽。"])
        os.environ["VPN_NOTIFY_MOVED_EVERY"] = "1800"; m = module()
        self.report(("pad", "openvpn", "reality")); Service.got.clear()
        self.assertEqual(m.main(["check"]), 0); self.assertEqual(Service.got, [])

    def test_moved_after_an_upgrade_tells_nothing_about_what_is_already_so(self):
        self.check()
        with open(self.d + "/state.json") as f: st = json.load(f)
        for k in ("moved", "movedlook"): st.pop(k, None)               # (state of a version that didn't look yet)
        with open(self.d + "/state.json", "w") as f: json.dump(st, f)
        self.report(("phone", "wireguard", "reality"))
        self.assertEqual(self.check(), [])
        self.report(("phone", "wireguard", "reality"), ("tv", "openvpn", "reality"))
        self.assertEqual(self.check(), ["tv moved from OpenVPN to Reality: OpenVPN may be blocked where it is now."])

    def test_a_first_look_without_an_answer_keeps_the_next_one_quiet(self):
        self.check()
        with open(self.d + "/state.json") as f: st = json.load(f)
        for k in ("moved", "movedlook"): st.pop(k, None)               # (an upgrade)
        with open(self.d + "/state.json", "w") as f: json.dump(st, f)
        with open(self.d + "/vpn-report", "w") as f: f.write("#!/bin/sh\nexit 1\n")      # (the report not there yet)
        os.chmod(self.d + "/vpn-report", 0o755)
        self.assertEqual(self.check(), [])
        self.report(("phone", "wireguard", "reality"))
        self.assertEqual(self.check(), [])                            # what's so when it first answers isn't news

    def test_moved_ignores_what_the_report_says_oddly_and_no_report(self):
        self.check()
        self.report(("x;id", "wireguard", "reality"), ("phone", "tuic", "reality"), ("phone", "wireguard", "wireguard; x"))
        self.assertEqual(self.check(), [])
        os.unlink(self.d + "/vpn-report"); self.assertEqual(self.check(), [])

    def test_subscriptions(self):
        self.check(); end = [None]
        real = self.m.cert_end; self.m.cert_end = lambda: end[0] and time.time() + end[0]
        hour, out = 3600, []
        for left in (None, 100 * hour, 37 * hour, 35 * hour, 20 * hour, -1, -hour, 150 * hour, 100 * hour):
            end[0] = left; out.append([m.split(" ends ")[0].split(".")[0] for m in self.check()])
        self.assertEqual(out, [[], [], [], ["The subscriptions' certificate"], [], ["The subscriptions' certificate has ended"], [], ["The subscriptions' certificate is renewed"], []])
        self.m.cert_end = real
        self.assertIsNone(self.m.cert_end())
        os.makedirs(self.d + "/sub/lego/certificates"); self.put("sub/conf", "label=x\nport=8446\nip=203.0.113.1\n")
        self.assertIsNone(self.m.cert_end())                    # none yet
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "6", "-keyout", "/dev/null", "-subj", "/CN=x",
                        "-out", self.d + "/sub/lego/certificates/203.0.113.1.crt"], check=True, stderr=subprocess.DEVNULL)
        self.assertAlmostEqual(self.m.cert_end(), time.time() + 6 * 86400, delta=120)
        self.assertIn("Subscriptions", self.m.units())
        self.assertNotIn("Data counter", self.m.units()); self.put("addons/.count", "")
        self.assertEqual(self.m.units()["Data counter"], ["vpnsync-count.service"])
        os.unlink(self.d + "/sub/conf"); self.assertNotIn("Subscriptions", self.m.units())
        # with dynamic DNS, the certificate is the name's
        self.put("sub/conf", "label=x\nport=8446\nip=tokyo.duckdns.org\n")
        os.rename(self.d + "/sub/lego/certificates/203.0.113.1.crt", self.d + "/sub/lego/certificates/tokyo.duckdns.org.crt")
        self.assertAlmostEqual(self.m.cert_end(), time.time() + 6 * 86400, delta=120)

    def test_what_cant_be_sent_waits_in_order(self):
        self.check(); Service.answer = 500; self.put("boot", "b"); self.check()
        self.put("endpoint", "203.0.113.9"); self.check(); Service.answer = 200
        self.assertEqual([m.split(" ")[1] for m in self.check()], ["server", "server"]); self.assertEqual(self.check(), [])

    def test_a_redirect_isnt_followed(self):
        Service.answer = 307; said = io.StringIO()
        with contextlib.redirect_stderr(said): self.assertEqual(self.m.main(["test"]), 70)
        self.assertEqual([g[0] for g in Service.got], ["/hook"]); self.assertIn("307", said.getvalue())

    def test_the_kinds(self):
        self.m.TELEGRAM = self.url
        c = {"label": "Tokyo", "lang": "zh-Hans"}
        self.assertIsNone(self.m.send(dict(c, kind="ntfy", url=self.url + "/topic", token="tk"), "test", "设备"))
        self.assertIsNone(self.m.send(dict(c, kind="telegram", token="12345:abc", chat="42"), "test", "hi"))
        n, t = Service.got
        self.assertEqual((n[0], n[2], n[1]["Title"], n[1]["Authorization"]), ("/topic", "设备", "VPN Sync: Tokyo", "Bearer tk"))
        self.assertEqual((t[0], json.loads(t[2])["chat_id"]), ("/bot12345:abc/sendMessage", "42"))

    def test_settings_are_checked(self):
        ok = {"kind": "webhook", "url": "https://example.com/x", "label": "Tokyo"}
        self.assertTrue(self.m.check_conf(ok)[0])
        for bad in (dict(ok, url="http://example.com"), dict(ok, url="https://a b/"), dict(ok, url="https://u:p@example.com/x"), dict(ok, label="a b"), dict(ok, kind="mail"), dict(ok, kind="ntfy", url="https://ntfy.sh/"),
                    dict(ok, kind="telegram", token="x", chat="1"), dict(ok, url=5), dict(ok, url="https://example.com/\r\nX: y")):
            self.assertIsNone(self.m.check_conf(bad)[0], bad)

    def test_command_line(self):
        run = lambda *a, stdin="": subprocess.run([sys.executable, TOOL, *a], input=stdin.encode(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        r = run("set", stdin=json.dumps({"kind": "webhook", "url": "https://example.com/secret", "label": "Tokyo"}))
        self.assertEqual(r.returncode, 0, r.stderr); self.assertEqual(os.stat(self.d + "/notify.json").st_mode & 0o777, 0o600)
        self.assertEqual(run("status").stdout, b"NOTIFY\ton\twebhook\tTokyo\t0\t-\n")
        for bad in ("", "[]", "null", '{"kind": "x"}'): self.assertEqual(run("set", stdin=bad).returncode, 64)
        self.assertEqual(run("off").returncode, 0); self.assertEqual(run("status").stdout, b"NOTIFY\toff\n")
        self.assertEqual(run("test").returncode, 66); self.assertEqual(run("check").returncode, 0); self.assertEqual(run("nope").returncode, 64)

    def tool(self, *a, stdin=""):
        out, err, was = io.StringIO(), io.StringIO(), sys.stdin
        sys.stdin = io.StringIO(stdin)
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err): rc = self.m.main(list(a))
        finally: sys.stdin = was
        return rc, out.getvalue(), err.getvalue()

    def state(self, **keep):
        with open(self.d + "/state.json") as f: s = json.load(f)
        if keep: s.update(keep); self.put("state.json", json.dumps(s))
        return s

    def watch(self, up, *names):
        self.m.probe = lambda a, p: up[0]
        for n in names: self.assertEqual(self.tool("watch", n, "203.0.113.5", "22")[0], 0)

    def test_a_server_that_stays_silent_is_told_on_the_third_check_and_again_when_it_answers(self):
        self.check(); up = [True]; self.watch(up, "Osaka"); self.assertEqual(self.check(), [])
        up[0] = False
        self.assertEqual([self.check(), self.check()], [[], []])
        self.assertEqual(self.check(), ["Osaka has stopped answering (3 checks in a row)."]); self.assertEqual(self.check() + self.check(), [])
        self.assertIn("WATCH\tOsaka\tdown\t5\t203.0.113.5\t22\n", self.tool("status")[1])
        up[0] = True; self.assertEqual(self.check(), ["Osaka answers again."]); self.assertEqual(self.check(), [])
        up[0] = False; self.assertEqual([self.check() for _ in range(3)], [[], [], ["Osaka has stopped answering (3 checks in a row)."]])

    def test_one_that_comes_and_goes_isnt_told(self):
        self.check(); up = [True]; self.watch(up, "Osaka")
        for answers in (False, False, True, False, False, True, False, True): up[0] = answers; self.assertEqual(self.check(), [])
        self.assertIn("WATCH\tOsaka\tup\t0\t", self.tool("status")[1])

    def test_each_server_is_told_by_its_name_in_the_chosen_language(self):
        self.put("notify.json", json.dumps({"kind": "webhook", "url": self.url + "/hook", "label": "Tokyo", "lang": "zh-Hans"}))
        self.check(); up = [False]; self.watch(up, "Osaka", "Oregon"); self.check(); self.check()
        self.assertEqual(self.check(), ["Oregon 已停止响应（连续 3 次检查无响应）。", "Osaka 已停止响应（连续 3 次检查无响应）。"])
        self.assertNotIn("203.0.113.5", "".join(g[2] for g in Service.got))

    def test_what_cant_be_sent_about_a_server_waits_in_the_queue(self):
        self.check(); up = [False]; self.watch(up, "Osaka"); self.check(); self.check()
        Service.answer = 500; self.check(); up[0] = True; self.check()
        Service.answer = 200
        self.assertEqual(self.check(), ["Osaka has stopped answering (3 checks in a row).", "Osaka answers again."])

    def test_watching_needs_alerts_and_ends_with_them(self):
        up = [True]; self.m.probe = lambda a, p: up[0]
        self.assertEqual(self.tool("watch", "Osaka", "203.0.113.5", "22")[0], 0); self.assertIn("watching Osaka\n", self.tool("watch", "Osaka", "203.0.113.6", "2222")[1])
        self.assertIn("WATCH\tOsaka\tup\t0\t203.0.113.6\t2222\n", self.tool("status")[1])         # (the address changes, the name stays one entry)
        for bad in (("Tokyo", "203.0.113.5", "22"), ("tokyo", "203.0.113.5", "22"), ("Os aka", "203.0.113.5", "22"), ("Osaka", "-x", "22"), ("Osaka", "a b", "22"), ("Osaka", "203.0.113.5", "0"), ("Osaka", "203.0.113.5", "65536"), ("Osaka", "203.0.113.5", "x")):
            self.assertEqual(self.tool("watch", *bad)[0], 64, bad)
        up[0] = False; rc, out, err = self.tool("watch", "Kyoto", "203.0.113.7", "22"); self.assertEqual(rc, 0); self.assertIn("doesn't answer from here right now", out)
        self.assertEqual(self.tool("unwatch", "Kyoto"), (0, "no longer watching Kyoto\n", "")); self.assertEqual(self.tool("unwatch", "Kyoto"), (0, "not watching Kyoto\n", ""))
        # a new address for alerts keeps what is watched; turning them off ends it, and says so
        self.assertEqual(self.tool("set", stdin=json.dumps({"kind": "webhook", "url": "https://example.com/x", "label": "Tokyo"}))[0], 0)
        self.assertIn("WATCH\tOsaka\t", self.tool("status")[1])
        self.assertEqual(self.tool("off"), (0, "alerts are off; no longer watching Osaka\n", "")); self.assertEqual(self.tool("status")[1], "NOTIFY\toff\n")
        self.assertEqual(self.tool("watch", "Osaka", "203.0.113.5", "22")[0], 66)
        self.assertEqual(self.tool("check"), (0, "", "")); self.assertEqual(Service.got, [])

    def test_the_answer_of_a_server_is_asked_for_over_tcp(self):
        l = socket.socket(); l.bind(("127.0.0.1", 0)); l.listen(1); port = l.getsockname()[1]
        self.assertTrue(self.m.probe("127.0.0.1", port)); l.close(); self.assertFalse(self.m.probe("127.0.0.1", port))
    def test_servers_that_dont_answer_hold_the_check_up_for_a_few_seconds_in_all(self):
        self.check(); self.m.WAIT = 2; self.watch([True], *"abcde"); self.m.probe = lambda a, p: time.sleep(6) or True
        t = time.time(); self.check(); self.assertLess(time.time() - t, 3.5)
        self.assertEqual(self.state()["watch"]["a"]["miss"], 1)               # (one that hasn't answered in time hasn't answered)
        self.m.probe = lambda a, p: time.sleep(1.2) or True; t = time.time(); self.check(); self.assertLess(time.time() - t, 2.8); self.assertEqual(self.state()["watch"]["e"]["miss"], 0)

    def beats(self, path="/beat"):
        self.put("heartbeat.json", json.dumps({"url": self.url + path}))

    def test_a_heartbeat_is_sent_every_five_minutes_not_every_minute(self):
        self.beats(); self.check(); self.assertEqual(Service.beats, ["/beat"])
        for _ in range(3): self.check()
        self.assertEqual(Service.beats, ["/beat"])
        self.state(beat={"ok": int(time.time()) - 290}); self.check(); self.assertEqual(Service.beats, ["/beat"])
        self.state(beat={"ok": int(time.time()) - 296}); self.check(); self.assertEqual(Service.beats, ["/beat", "/beat"])
        self.assertAlmostEqual(self.state()["beat"]["ok"], time.time(), delta=5)

    def test_a_heartbeat_needs_no_alerts_and_alerts_going_off_leave_it(self):
        self.put("notify.json", "{}"); self.beats(); self.assertEqual(self.tool("check"), (0, "", "")); self.assertEqual(Service.beats, ["/beat"])
        self.assertEqual(Service.got, []); self.assertEqual(self.tool("status")[1].split("\n")[0], "NOTIFY\toff")
        self.put("notify.json", json.dumps({"kind": "webhook", "url": self.url + "/hook", "label": "Tokyo"})); self.assertEqual(self.tool("off")[0], 0)
        self.assertIn("HEARTBEAT\t127.0.0.1\t", self.tool("status")[1]); self.assertNotIn("/beat", self.tool("status")[1])
        self.assertEqual(self.tool("heartbeat", "off"), (0, "heartbeat is off\n", "")); self.assertEqual(self.tool("status")[1], "NOTIFY\toff\n"); self.assertEqual(self.tool("check"), (0, "", ""))

    def test_a_heartbeat_that_doesnt_come_back_in_time_doesnt_hold_the_check_up(self):
        self.m.WAIT = 1; self.beats("/slow"); t = time.time(); self.check(); self.assertLess(time.time() - t, 2.5)
        self.assertEqual(self.state()["beat"]["error"], "no answer in 1 seconds"); self.assertIn("\tno answer in 1 seconds\n", self.tool("status")[1])
        self.put("heartbeat.json", json.dumps({"url": "https://127.0.0.1:9/secret"})); t = time.time(); self.check(); self.assertLess(time.time() - t, 2.5)
        self.assertEqual(self.state()["beat"]["error"][:18], "couldn't reach it "); self.assertNotIn("secret", self.tool("status")[1])
        self.beats(); self.check(); self.assertNotIn("error", self.state()["beat"]); self.assertEqual(Service.beats[-1], "/beat")      # (tried again the next minute)

    def test_a_heartbeat_is_set_over_stdin_and_only_its_host_is_shown(self):
        self.m.ping = lambda u: ""
        for bad in ("", "[]", "{}", '{"url": "http://example.com/x"}', '{"url": "https://u:p@example.com/x"}', '{"url": "https://a b/"}', '{"url": 5}', '{"url": "https://[abc/"}'): self.assertEqual(self.tool("heartbeat", "set", stdin=bad)[0], 64, bad)
        self.assertFalse(os.path.exists(self.d + "/heartbeat.json"))
        # (one that an older tool kept all the same: status says so, and goes on)
        self.put("heartbeat.json", json.dumps({"url": "https://[abc/"})); self.assertEqual(self.tool("status")[0], 0); self.assertIn("HEARTBEAT\t?\t", self.tool("status")[1]); os.remove(self.d + "/heartbeat.json")
        rc, out, err = self.tool("heartbeat", "set", stdin='{"url": "https://hc-ping.com/0a1b2c"}'); self.assertEqual((rc, out), (0, "heartbeat to hc-ping.com every 5 minutes\n"))
        self.assertEqual(os.stat(self.d + "/heartbeat.json").st_mode & 0o777, 0o600)
        self.assertEqual(self.tool("status")[1].split("\n")[1], "HEARTBEAT\thc-ping.com\t%d\t-" % self.state()["beat"]["ok"])
        self.assertNotIn("0a1b2c", self.tool("status")[1]); self.m.ping = lambda u: "the service answered 404"
        self.assertIn("couldn't be sent: the service answered 404", self.tool("heartbeat", "set", stdin='{"url": "https://hc-ping.com/0a1b2c"}')[1])
        self.assertNotIn("0a1b2c", self.tool("status")[1])
        for words in (("heartbeat",), ("heartbeat", "now"), ("watch", "a"), ("unwatch",), ("check", "x")): self.assertEqual(self.tool(*words)[0], 64, words)


if __name__ == "__main__":
    unittest.main()
