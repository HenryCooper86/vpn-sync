#!/usr/bin/env python3
"""Tests for server/bin/vpn-notify: python3 tests/test_vpn_notify.py (a local service, nothing is sent out)"""
import contextlib, http.server, importlib.machinery, importlib.util, io, json, os, subprocess, sys, tempfile, threading, time, unittest

TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "bin", "vpn-notify")
sys.dont_write_bytecode = True


def module():
    l = importlib.machinery.SourceFileLoader("vpn_notify", TOOL)
    m = importlib.util.module_from_spec(importlib.util.spec_from_loader("vpn_notify", l)); l.exec_module(m)
    return m


class Service(http.server.BaseHTTPRequestHandler):
    got, answer = [], 200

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
        os.environ.update(VPN_NOTIFY_CONF=d + "/notify.json", VPN_NOTIFY_STATE=d + "/state.json", VPN_NOTIFY_USAGE=d + "/usage", ADDON_DIR=d + "/addons",
                          SYSTEMCTL=d + "/systemctl", VPN_REPORT_BOOT_ID=d + "/boot", VPN_REPORT_ENDPOINT=d + "/endpoint", VPN_NOTIFY_MEMINFO=d + "/mem", SUB_DIR=d + "/sub")
        self.srv = http.server.HTTPServer(("127.0.0.1", 0), Service); threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        Service.got.clear(); Service.answer = 200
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

    def test_quiet_when_nothing_happens(self):
        self.put("usage/paused.tsv", "tv\tdaily\t2026-01-01\n")
        self.assertEqual(self.check(), []); self.assertEqual(self.check(), [])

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
        os.unlink(self.d + "/sub/conf"); self.assertNotIn("Subscriptions", self.m.units())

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


if __name__ == "__main__":
    unittest.main()
