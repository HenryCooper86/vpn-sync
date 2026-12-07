#!/usr/bin/env python3
"""Tests for the local web dashboard (vpn-sync web): python3 tests/test_webpanel.py
It runs against a stand-in for the command line, which answers server list and online and writes down the rest."""
import http.client, json, os, re, socket, subprocess, sys, tempfile, time, unittest

LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "lib")
sys.dont_write_bytecode = True

CLI = r'''#!%s
import json, os, sys
a = sys.argv[1:]
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "calls"), "a") as f: f.write(json.dumps(a) + "\n")
if a == ["server", "list", "--json"]:
    print(json.dumps({"servers": [{"name": "tokyo", "host": "vpn.example.com", "last_ip": "203.0.113.9", "user": "ubuntu", "jump": None, "provider": None, "provider_id": None},
                                  {"name": "home", "host": "home.example.net", "last_ip": None, "user": None, "jump": None, "provider": None, "provider_id": None},
                                  {"name": "osaka", "host": "192.0.2.4", "last_ip": None, "user": None, "jump": None, "provider": None, "provider_id": None}]}, indent=2))
elif a == ["online", "--json"]:
    print(json.dumps({"online": 3, "paused": 1, "servers": [{"name": "tokyo", "online": 3, "paused": 1}, {"name": "home", "error": "can not be reached"}]}, indent=2))
else:
    print("ran " + " ".join(a))
'''


class Panel(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.cli = os.path.join(cls.tmp.name, "vpn-sync")
        with open(cls.cli, "w") as f: f.write(CLI % sys.executable)
        os.chmod(cls.cli, 0o755)
        s = socket.socket(); s.bind(("127.0.0.1", 0)); cls.port = s.getsockname()[1]; s.close()
        cls.p = subprocess.Popen([sys.executable, "-I", os.path.join(LIB, "webpanel.py"), cls.cli, str(cls.port)], stdout=subprocess.PIPE, text=True)
        cls.first = cls.p.stdout.readline()
        m = re.search(r"http://127\.0\.0\.1:%d/\?token=([A-Za-z0-9_-]+) " % cls.port, cls.first)
        cls.token = m.group(1) if m else None
        for _ in range(100):
            try: socket.create_connection(("127.0.0.1", cls.port), 1).close(); break
            except OSError: time.sleep(0.1)

    @classmethod
    def tearDownClass(cls):
        cls.p.terminate(); cls.p.wait(); cls.p.stdout.close(); cls.tmp.cleanup()

    def setUp(self):
        self.assertIsNotNone(self.token, self.first)
        p = os.path.join(self.tmp.name, "calls")
        if os.path.exists(p): os.remove(p)

    def calls(self):
        p = os.path.join(self.tmp.name, "calls")
        if not os.path.exists(p): return []
        with open(p) as f: return [json.loads(l) for l in f]

    def ask(self, method, path, host=None, token=None, body=None):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        h = {"Host": host or "127.0.0.1:%d" % self.port}
        if token: h["X-VPNSync-Token"] = token
        data = None
        if body is not None:
            data = body if isinstance(body, bytes) else json.dumps(body).encode()
            h["Content-Type"] = "application/json"
        c.request(method, path, body=data, headers=h)
        r = c.getresponse(); out = r.status, r.read().decode("utf-8", "replace"); c.close()
        return out

    def test_the_address_it_prints_has_a_token(self):
        self.assertTrue(self.first.startswith("VPN Sync local web dashboard: http://127.0.0.1:%d/?token=" % self.port), self.first)
        self.assertGreaterEqual(len(self.token), 40)

    def test_the_page_needs_the_token(self):
        self.assertEqual(self.ask("GET", "/")[0], 403)
        self.assertEqual(self.ask("GET", "/?token=" + "x" * len(self.token))[0], 403)
        rc, page = self.ask("GET", "/?token=" + self.token); self.assertEqual(rc, 200)
        self.assertIn('const TOKEN = "%s"' % self.token, page)
        self.assertEqual(self.ask("GET", "/", token=self.token)[0], 200)

    def test_another_host_is_refused_even_with_the_token(self):
        """DNS rebinding: a page of another site, under its own name, at this address"""
        for host in ("evil.example:%d" % self.port, "evil.example", "127.0.0.1", "localhost:1", "127.0.0.1.nip.io:%d" % self.port):
            self.assertEqual(self.ask("GET", "/?token=" + self.token, host=host)[0], 403, host)
            self.assertEqual(self.ask("GET", "/api/servers", host=host, token=self.token)[0], 403, host)
            self.assertEqual(self.ask("POST", "/api/run", host=host, token=self.token, body={"cmd": "doctor"})[0], 403, host)
        self.assertEqual(self.ask("GET", "/api/servers", host="localhost:%d" % self.port, token=self.token)[0], 200)
        self.assertEqual(sorted(self.calls()), [["online", "--json"], ["server", "list", "--json"]])

    def test_the_servers_need_the_token(self):
        rc, out = self.ask("GET", "/api/servers"); self.assertEqual(rc, 403); self.assertNotIn("tokyo", out)
        self.assertEqual(self.calls(), [])
        rc, out = self.ask("GET", "/api/servers", token=self.token); self.assertEqual(rc, 200, out)
        self.assertEqual(json.loads(out), {"servers": [{"name": "tokyo", "address": "203.0.113.9", "online": "3 online, 1 paused"},
                                                       {"name": "home", "address": "home.example.net", "online": "can't be reached"},
                                                       {"name": "osaka", "address": "192.0.2.4", "online": "status pending"}]})

    def test_running_needs_the_token(self):
        for token in (None, "nope"):
            self.assertEqual(self.ask("POST", "/api/run", token=token, body={"cmd": "doctor"})[0], 403)
        self.assertEqual(self.calls(), [])
        rc, out = self.ask("POST", "/api/run", token=self.token, body={"cmd": "doctor"}); self.assertEqual(rc, 200, out)
        self.assertEqual(json.loads(out), {"code": 0, "output": "ran doctor\n"})

    def test_only_its_servers_and_its_actions(self):
        for body in ({"cmd": "sync", "server": "-rf"}, {"cmd": "sync", "server": "--remove"}, {"cmd": "sync", "server": "nowhere"}, {"cmd": "sync", "server": ""},
                     {"cmd": "sync"}, {"cmd": "usage", "server": "tokyo extra"}, {"cmd": "audit", "server": ["tokyo"]}, {"cmd": "audit", "server": "server"}):
            rc, out = self.ask("POST", "/api/run", token=self.token, body=body); self.assertEqual(rc, 400, body); self.assertIn("unknown server", out)
        for body in ({"cmd": "server", "server": "tokyo"}, {"cmd": "uninstall"}, {"cmd": "audit --harden", "server": "tokyo"}, {}, {"cmd": None}):
            rc, out = self.ask("POST", "/api/run", token=self.token, body=body); self.assertEqual(rc, 400, body); self.assertIn("unknown command", out)
        for body in (b"[1]", b"not json", b"\xff"):
            self.assertEqual(self.ask("POST", "/api/run", token=self.token, body=body)[0], 400, body)
        self.assertFalse([c for c in self.calls() if c != ["server", "list", "--json"]], self.calls())
        for cmd, words in (("sync", ["tokyo"]), ("usage", ["usage", "tokyo"]), ("audit", ["audit", "tokyo"])):
            rc, out = self.ask("POST", "/api/run", token=self.token, body={"cmd": cmd, "server": "tokyo"}); self.assertEqual(rc, 200, out)
            self.assertEqual(json.loads(out)["output"], "ran %s\n" % " ".join(words)); self.assertEqual(self.calls()[-1], words)


if __name__ == "__main__":
    unittest.main()
