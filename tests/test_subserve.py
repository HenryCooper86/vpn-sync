#!/usr/bin/env python3
"""Tests for the subscription server and files: python3 tests/test_subserve.py"""
import base64, contextlib, hashlib, html, html.parser, json, os, plistlib, re, socket, ssl, subprocess, sys, tempfile, threading, time, unittest

LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "lib")
sys.dont_write_bytecode = True
sys.path.append(LIB)
import subinvite

TOKEN = "A" * 43
WG = "[Interface]\nAddress = 10.7.0.2/24\nDNS = 1.1.1.1\nPrivateKey = k3y=\n\n[Peer]\nPublicKey = s3rver=\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = 203.0.113.9:51820\n"


def client():
    """A browser's side, to a server with a certificate of its own making: TLS 1.2 or newer, as the server has it."""
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT); c.check_hostname = False; c.verify_mode = ssl.CERT_NONE
    c.options |= ssl.OP_NO_TLSv1 | ssl.OP_NO_TLSv1_1
    return c


class Scripts(html.parser.HTMLParser):
    """The text of each script a page has, as a browser finds them (however the tag is written)."""
    def __init__(self, page):
        super().__init__(); self.found, self.inside = [], False
        self.feed(page); self.close()

    def handle_starttag(self, tag, attrs):
        if tag == "script": self.inside = True; self.found.append("")

    def handle_endtag(self, tag):
        if tag == "script": self.inside = False

    def handle_data(self, data):
        if self.inside: self.found[-1] += data


def exchange(port, data, then=b""):
    """What the server answers to these bytes, whole."""
    c = client()
    out = b""
    with c.wrap_socket(socket.create_connection(("127.0.0.1", port), 30)) as s:
        try:
            s.sendall(data)
            if then: time.sleep(0.5); s.sendall(then)
        except OSError: pass
        while True:
            try: x = s.recv(65536)
            except OSError: break
            if not x: break
            out += x
    return out


def undated(raw): return re.sub(rb"Date: [^\r]*\r\n", b"", raw)


def start(d, *more):
    """A server on the certificate in d, with d/www."""
    s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
    log = open(os.path.join(d, "log"), "ab")
    p = subprocess.Popen([sys.executable, "-I", os.path.join(LIB, "subserve.py"), os.path.join(d, "www"), str(port)] + list(more),
                         env=dict(os.environ, CREDENTIALS_DIRECTORY=d), stdout=log, stderr=log)
    log.close()
    for _ in range(100):
        try: socket.create_connection(("127.0.0.1", port), 1).close(); break
        except OSError: time.sleep(0.1)
    return p, port


def certificate(d):
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", d + "/key", "-out", d + "/cert", "-days", "2", "-subj", "/CN=x"],
                   check=True, stderr=subprocess.DEVNULL)


class Serve(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        d = cls.tmp.name
        certificate(d)
        www = os.path.join(d, "www", hashlib.sha256(TOKEN.encode()).hexdigest())
        os.makedirs(www)
        for n in ("links", "clash.yaml"):
            with open(os.path.join(www, n), "w") as f: f.write(n)
        cls.p, cls.port = start(d)

    @classmethod
    def tearDownClass(cls):
        cls.p.kill(); cls.p.wait(); cls.tmp.cleanup()

    def tls(self):
        return client().wrap_socket(socket.create_connection(("127.0.0.1", self.port), 30))

    def get(self, path, agent="curl"):
        with self.tls() as s:
            s.sendall(("GET %s HTTP/1.1\r\nHost: x\r\nUser-Agent: %s\r\n\r\n" % (path, agent)).encode())
            data = b""
            while True:
                x = s.recv(4096)
                if not x: break
                data += x
        head, body = data.decode().split("\r\n\r\n", 1)
        return int(head.split()[1]), body

    def test_files(self):
        self.assertEqual(self.get("/s/" + TOKEN), (200, "links"))
        self.assertEqual(self.get("/s/" + TOKEN, "Stash/2"), (200, "clash.yaml"))
        self.assertEqual(self.get("/s/%s?format=clash" % TOKEN), (200, "clash.yaml"))
        for bad in ("/", "/s/", "/s/" + "B" * 43, "/s/../" + TOKEN, "/s/%s/../x" % TOKEN):
            self.assertEqual(self.get(bad)[0], 404, bad)

    def test_a_slow_client_is_cut_off(self):
        s = self.tls(); t = time.time()
        try:
            while time.time() - t < 45:
                s.sendall(b"G"); time.sleep(1)
        except OSError: pass
        finally: s.close()
        self.assertLess(time.time() - t, 30)

    def test_many_clients_dont_keep_others_out_for_long(self):
        held = []
        for _ in range(120):
            try: held.append(socket.create_connection(("127.0.0.1", self.port), 5))
            except OSError: pass             # past its limit it turns them away, which is the point
        self.assertGreater(len(held), 20)
        time.sleep(1)
        self.assertIsNone(self.p.poll())
        for h in held: h.close()
        time.sleep(1)
        self.assertEqual(self.get("/s/" + TOKEN)[0], 200)


    def test_answers_byte_for_byte(self):
        """As before there were setup pages (this server has none: an earlier version's unit)."""
        ask = lambda m, path: undated(exchange(self.port, ("%s %s HTTP/1.1\r\nHost: x\r\n\r\n" % (m, path)).encode()))
        head = b"HTTP/1.1 %s\r\nServer: srv \r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: %d\r\nCache-Control: no-store\r\nProfile-Update-Interval: 6\r\nConnection: close\r\n\r\n%s"
        self.assertEqual(ask("GET", "/s/" + TOKEN), head % (b"200 OK", 5, b"links"))
        for path in ("/", "/s/" + "B" * 43, "/p/" + TOKEN, "/p/"):
            self.assertEqual(ask("GET", path), head % (b"404 Not Found", 10, b"not found\n"), path)
        for m in ("POST", "PUT"):
            r = ask(m, "/s/" + TOKEN)
            self.assertTrue(r.startswith(b"HTTP/1.1 501 Unsupported method ('%s')\r\n" % m.encode()), r)
            # (a method the server knows nothing about gets the same)
            plain = lambda x, name: re.sub(rb"Content-Length: \d+", b"", x.replace(name, b""))
            self.assertEqual(plain(r, m.encode()), plain(ask("BREW", "/s/" + TOKEN), b"BREW"))
        self.assertIn(b" 404 ", ask("POST", "/p/" + TOKEN).split(b"\r\n")[0])


class Setup(unittest.TestCase):
    """One-time setup pages."""
    LINK = "vless://u@h:1?x=</code><script>alert(1)</script>&y='\"#n"

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(); cls.d = cls.tmp.name
        certificate(cls.d)
        for n in ("pages", "opened", "www"): os.mkdir(os.path.join(cls.d, n))
        for n, t in (("w", "[Interface]\nPrivateKey = secret\xff\n"), ("o", "remote x\n"), ("l", cls.LINK + "\n\nhy2://two\n")):
            with open(os.path.join(cls.d, n), "w", encoding="latin-1") as f: f.write(t)
        cls.p, cls.port = start(cls.d, cls.d)

    @classmethod
    def tearDownClass(cls):
        cls.p.kill(); cls.p.wait()
        with open(os.path.join(cls.d, "log")) as f: log = f.read()
        cls.tmp.cleanup()
        assert "/p/" not in log and "Traceback" not in log, log

    def setUp(self):
        self.token = base64.urlsafe_b64encode(os.urandom(32)).decode().rstrip("=")
        self.hash = hashlib.sha256(self.token.encode()).hexdigest()
        self.file = os.path.join(self.d, "pages", self.hash + ".json"); self.mark = os.path.join(self.d, "opened", self.hash)

    def make(self, seconds="3600", made=None, items=(("wireguard", "-", "w"), ("openvpn", "-", "o"), ("link", 'A "b" <c>', "l")), address="https://h:1/s/t", opened=None):
        items = [(k, l, os.path.join(self.d, f)) for k, l, f in items]
        rc = subinvite.render(self.file, "pad_7", "tokyo", seconds, items, address)
        if made:
            with open(self.file) as f: p = json.load(f)
            p["made"] = made
            with open(self.file, "w") as f: json.dump(p, f)
        if opened: os.symlink("%d,%d,%s" % tuple(opened), self.mark)
        return rc

    def raw(self, method="GET", query="", head="", body=b"", port=None, path=None):
        return exchange(port or self.port, ("%s %s%s HTTP/1.1\r\nHost: x\r\n%s\r\n" % (method, path or "/p/" + self.token, query, head)).encode() + body)

    def ask(self, *a, **k):
        head, body = self.raw(*a, **k).split(b"\r\n\r\n", 1)
        lines = head.decode().split("\r\n")
        return int(lines[0].split()[1]), dict(x.split(": ", 1) for x in lines[1:]), body.decode("utf-8", "surrogateescape")

    def gone(self, *a, **k): return undated(self.raw(*a, **k))

    def nothing(self): return undated(exchange(self.port, b"GET /nothing HTTP/1.1\r\nHost: x\r\n\r\n"))

    def test_looking_doesnt_use_it_up_and_pressing_does(self):
        self.make()
        for _ in range(3):
            code, h, body = self.ask()
            self.assertEqual(code, 200)
            for secret in ("secret", "pad_7", "tokyo", "vless", "/s/"): self.assertNotIn(secret, body)
            self.assertEqual(self.gone(query="?file=wireguard"), self.nothing())
        self.assertFalse(os.path.lexists(self.mark))
        code, h, body = self.ask("POST", head="Content-Length: 0\r\n")
        self.assertEqual(code, 200)
        self.assertIn("https://h:1/s/t", body); self.assertIn("?file=openvpn", body); self.assertNotIn(self.token, body)
        self.assertEqual(self.ask("POST")[0], 200); self.assertEqual(self.ask()[0], 200)
        os.unlink(self.mark); os.symlink("%d,0,-" % (time.time() - 901), self.mark)
        for a in (("GET",), ("POST",), ("GET", "?file=wireguard"), ("GET", "?lang=zh")): self.assertEqual(self.gone(*a), self.nothing())

    def test_files(self):
        self.make(); self.ask("POST")
        code, h, body = self.ask(query="?file=wireguard")
        self.assertEqual((code, body.encode("utf-8", "surrogateescape")), (200, b"[Interface]\nPrivateKey = secret\xff\n"))
        self.assertEqual((h["Content-Disposition"], h["Content-Type"], h["X-Content-Type-Options"]), ('attachment; filename="pad_7.conf"', "application/octet-stream", "nosniff"))
        self.assertEqual(self.ask(query="?file=openvpn")[1]["Content-Disposition"], 'attachment; filename="pad_7.ovpn"')
        for q in ("?file=amneziawg", "?file=../w", "?file=wireguard/"): self.assertNotIn(b"secret", self.raw(query=q), q)
        self.assertEqual(self.gone(query="?file=amneziawg"), self.nothing())
        self.assertEqual(self.gone("POST", "?file=wireguard"), self.nothing())
        # a name that isn't one of ours never reaches a header
        with open(self.file) as f: p = json.load(f)
        for bad in ('a"\r\nX: y.conf', "a.conf\n", "../a.conf", 5):
            p["files"]["wireguard"][0] = bad
            with open(self.file, "w") as f: json.dump(p, f)
            self.assertEqual(self.gone(query="?file=wireguard"), self.nothing())

    def test_one_answer_for_unknown_over_and_used(self):
        want = self.nothing()
        self.assertTrue(want.endswith(b"\r\n\r\nnot found\n"))
        self.assertEqual(self.gone(), want); self.assertEqual(self.gone("POST"), want)
        t = subinvite.now()
        for made, opened in (([t[0] - 3601] + t[1:], None), (t, [t[0] - 901, 0, "-"]), ([t[0] + 7200, 0, "-"], None), (t, [t[0] + 7200, 0, "-"])):
            self.setUp(); self.make(made=made, opened=opened)
            for m in ("GET", "POST"): self.assertEqual(self.gone(m), want)
            self.assertEqual(os.path.lexists(self.mark), bool(opened))
        self.setUp(); self.make(); os.symlink("rubbish", self.mark); self.assertEqual(self.gone(), want)
        self.setUp(); self.make(); os.mkdir(self.mark); self.assertEqual(self.gone("POST"), want)
        for broken in ("", "[]", "{}", '{"made": 5, "seconds": 9}', '"x"', "\x00"):
            self.setUp()
            with open(self.file, "w") as f: f.write(broken)
            for m in ("GET", "POST"): self.assertEqual(self.gone(m), want, broken)
        for path in ("/p/", "/p", "/p/" + self.token[:-1], "/p/" + self.token + "A", "/p/" + self.hash, "/p/../p/" + self.token, "/p/%s/" % self.token, "/p/%s.json" % self.hash, "/pages/%s.json" % self.hash):
            self.assertEqual(self.gone(path=path), want, path)

    def test_the_end_of_its_hours_is_the_end_of_the_window_too(self):
        t = subinvite.now(); self.make(made=[t[0] - 3597, 0, "-"]); self.assertEqual(self.ask("POST")[0], 200)
        time.sleep(4); self.assertEqual(self.gone("POST"), self.nothing())

    def test_two_at_once(self):
        self.make(); got = []
        ts = [threading.Thread(target=lambda: got.append(self.ask("POST")[0])) for _ in range(20)]
        for x in ts: x.start()
        for x in ts: x.join()
        self.assertEqual(got, [200] * 20)
        was = os.readlink(self.mark); time.sleep(1.1); self.ask("POST"); self.assertEqual(os.readlink(self.mark), was)     # the first one's time

    def test_a_restart_remembers(self):
        self.make(); self.ask("POST"); os.unlink(self.mark); os.symlink("%d,0,-" % (time.time() - 892), self.mark)
        p, port = start(self.d, self.d)
        try:
            self.assertEqual(self.ask("POST", port=port)[0], 200); time.sleep(9); self.assertEqual(self.gone("POST", port=port), self.nothing())
        finally: p.kill(); p.wait()

    def test_shut_when_it_cant_be_written_down(self):
        self.make(); other = os.path.join(self.d, "b"); os.makedirs(other, exist_ok=True)
        if not os.path.lexists(other + "/pages"): os.symlink(self.d + "/pages", other + "/pages")
        p, port = start(self.d, other)          # (no folder for the marks there)
        try:
            self.assertEqual(self.ask(port=port)[0], 200); self.assertEqual(self.gone("POST", port=port), self.nothing())
        finally: p.kill(); p.wait()

    def test_methods_and_bodies(self):
        self.make()
        for m in ("HEAD", "PUT", "DELETE", "OPTIONS", "PROPFIND", "post"):
            known = self.gone(m); self.assertIn(b" 501 ", known.split(b"\r\n")[0])
            self.assertEqual(known, self.gone(m, path="/p/" + "B" * 43))
        for head, body in (("Content-Length: 1025\r\n", b""), ("Content-Length: -1\r\n", b""), ("Content-Length: +0\r\n", b""), ("Content-Length: 99999999999999999999\r\n", b""),
                           ("Content-Length: 0\r\nContent-Length: 5\r\n", b"abcde"), ("Content-Length: 0, 0\r\n", b""), ("Content-Length: \r\n", b""), ("Content-Length: \u0661\r\n", b""),
                           ("Transfer-Encoding: chunked\r\n", b"0\r\n\r\n"), ("Content-Length: 0\r\nTransfer-Encoding: x\r\n", b"")):
            self.assertIn(self.gone("POST", head=head, body=body), (self.nothing(), b""), head)
            self.assertFalse(os.path.lexists(self.mark), head)
        # a body that never comes, and one that does in pieces
        t = time.time(); self.raw("POST", head="Content-Length: 10\r\n", body=b"abc"); self.assertLess(time.time() - t, 25); self.assertFalse(os.path.lexists(self.mark))
        r = exchange(self.port, ("POST /p/%s HTTP/1.1\r\nHost: x\r\nContent-Length: 1024\r\n\r\n" % self.token).encode() + b"a" * 24, b"b" * 1000)
        self.assertIn(b" 200 ", r.split(b"\r\n")[0])

    def test_headers(self):
        self.make()
        for m in ("GET", "POST"):
            code, h, body = self.ask(m)
            self.assertEqual((h["Cache-Control"], h["Referrer-Policy"], h["X-Robots-Tag"], h["X-Content-Type-Options"], h["X-Frame-Options"], h["Content-Type"], h["Connection"]),
                             ("no-store", "no-referrer", "noindex, nofollow", "nosniff", "DENY", "text/html; charset=utf-8", "close"))
            self.assertEqual(int(h["Content-Length"]), len(body.encode()))
            csp = dict(x.strip().split(" ", 1) for x in h["Content-Security-Policy"].split(";"))
            script = csp.pop("script-src")
            self.assertEqual(csp, {"default-src": "'none'", "img-src": "data:", "style-src": "'unsafe-inline'", "form-action": "'self'", "base-uri": "'none'", "frame-ancestors": "'none'"})
            found = Scripts(body).found
            self.assertEqual(found, [subinvite.SCRIPT] if m == "POST" else [])
            self.assertEqual(script, "'sha256-%s'" % base64.b64encode(hashlib.sha256(subinvite.SCRIPT.encode()).digest()).decode())

    def test_nothing_gets_out_of_its_place(self):
        self.make()
        for lang in ("en", "zh"):
            tags, texts = [], []
            class P(html.parser.HTMLParser):
                def handle_starttag(self, tag, attrs): tags.append((tag, dict(attrs)))
                def handle_data(self, data): texts.append(data)
            body = self.ask("POST", "?lang=" + lang)[2]
            P().feed(body)
            self.assertIn(self.LINK, texts); self.assertIn('A "b" <c>', texts)
            self.assertEqual([t for t, _ in tags].count("script"), 1)
            for t, a in tags:
                self.assertFalse([k for k in a if k.startswith("on")])
                self.assertIn(t, "html head meta title style body main div b form button h1 h2 p nav a section code details summary ol li figure img figcaption script".split())
                for k in ("src", "href", "action"):
                    if k in a: self.assertRegex(a[k], r"^(\?(lang|file)=[a-z]+|#[a-z]+|data:image/png;base64,[A-Za-z0-9+/=]+|https://(www\.wireguard\.com/install|openvpn\.net/client|hiddify\.com))$")
                if a.get("href", "").startswith("https:"): self.assertEqual(a["rel"], "noopener noreferrer")

    def test_into_hiddify(self):
        sub = "https://203.0.113.9:8446/s/" + "A_b-" * 10 + "xyz"
        for address in (sub, sub.replace("203.0.113.9", "vpn.example.net"), sub.replace("203.0.113.9", "[2001:db8::9]")):
            self.make(address=address)
            for lang in ("en", "zh"):
                links = re.findall(r'href="(hiddify://[^"]*)"', self.ask("POST", "?lang=" + lang)[2])
                self.assertEqual(links, ["hiddify://import/%s#tokyo" % address], address)
        # an address that isn't one of ours gets no link, only its text
        for bad in ("https://h:1/s/t", sub + "#x", sub + '"><b', "javascript:" + sub, sub.replace("https", "http"), sub + "/", "https://a b:1/s/" + "a" * 43):
            self.make(address=bad)
            self.assertNotIn("hiddify://", self.ask("POST")[2], bad)
        self.make(items=(("wireguard", "-", "w"),), address="")
        self.assertNotIn("hiddify://", self.ask("POST")[2])

    def test_language(self):
        self.make()
        zh = lambda **k: 'lang="zh-Hans"' in self.ask(**k)[2]
        for header, want in (("", False), ("zh-CN,zh;q=0.9,en;q=0.8", True), ("en-GB,en;q=0.9,zh;q=0.8", False), ("fr, zh-Hans;q=0.3", True), ("ZH", True), ("*", False),
                             ("en;q=0.1,zh;q=0", False), ("zhx", False), ("en;q=9,zh;q=0.5", True), ("," * 400 + "zh", True), ("a" * 600 + ",zh", False)):
            self.assertEqual(zh(head="Accept-Language: %s\r\n" % header), want, header)
        self.assertTrue(zh(query="?lang=zh")); self.assertFalse(zh(query="?lang=en", head="Accept-Language: zh\r\n"))
        self.assertTrue(zh(query="?fbclid=x&lang=zh&y")); self.assertEqual(self.ask(query="?from=singlemessage")[0], 200); self.assertEqual(self.ask(query="?lang=../x")[0], 200)

    def test_only_what_there_is(self):
        self.assertEqual(self.make(items=(), address=""), 66); self.assertFalse(os.path.exists(self.file))
        self.make(items=(("wireguard", "-", "w"),), address=""); body = self.ask("POST")[2]
        for x in ("?file=openvpn", "?file=amneziawg", 'id="sub"', 'id="links"', "<nav"): self.assertNotIn(x, body)
        self.make(items=(("amneziawg", "-", "w"),), address=""); page = self.ask("POST")[2]; self.assertIn("?file=amneziawg", page); self.assertIn("Install “AmneziaWG”", page); self.assertNotIn("4.8.12.9", page)
        self.assertEqual(self.ask(query="?file=amneziawg")[1]["Content-Disposition"], 'attachment; filename="pad_7.conf"')
        # the stronger disguise's profile: an older app refuses it, so the page names the one that knows it
        with open(self.d + "/strong.conf", "w") as f: f.write("[Interface]\nPrivateKey = x\nS1 = 20\nS3 = 33\nS4 = 9\n")
        self.make(items=(("amneziawg", "-", "strong.conf"),), address=""); page = self.ask("POST")[2]; self.assertIn("“AmneziaVPN”, version 4.8.12.9 or later", page); self.assertNotIn("Install “AmneziaWG”", page)
        with open(self.d + "/strong.conf", "a") as f: f.write("HeaderProtectionKey = x\nRandomTrailers = on\n")
        self.make(items=(("amneziawg", "-", "strong.conf"),), address=""); page = self.ask("POST")[2]; self.assertIn("“AmneziaVPN”, version 5.0.1.5 or later, or “AmneziaWG”, version 3.1", page); self.assertNotIn("4.8.12.9", page)

    def auto(self, mode="away", wifi=("Home", "Office-5G"), seconds="3600", items=(("wireguard", "-", "wg"), ("openvpn", "-", "o"), ("link", "x", "l"))):
        with open(self.d + "/wg", "w") as f: f.write(WG)
        return subinvite.render(self.file, "pad_7", "tokyo", seconds, [(k, l, os.path.join(self.d, f)) for k, l, f in items], "https://h:1/s/t", None, mode, list(wifi))

    def test_automatic(self):
        self.assertEqual(self.auto(), 0)
        body = self.ask("POST")[2]
        self.assertIn("It turns off at Home and Office-5G.", body); self.assertIn("连上 Home 和 Office-5G 时自动关闭", self.ask("POST", "?lang=zh")[2])
        for x in ("?file=openvpn", "/s/t", 'id="links"', "secret"): self.assertNotIn(x, body)
        got = {}
        for kind, app, other in (("iphone", "com.wireguard.ios", "Cellular"), ("mac", "com.wireguard.macos", "Ethernet")):
            code, h, text = self.ask(query="?file=" + kind)
            # (as an attachment it would only be saved: the system is to ask what to do with it)
            self.assertEqual((code, h["Content-Type"], h["Content-Disposition"]), (200, "application/x-apple-aspen-config", 'inline; filename="pad_7.mobileconfig"'))
            p = got[kind] = plistlib.loads(text.encode()); v = p["PayloadContent"][0]
            self.assertEqual((v["VPNSubType"], v["VendorConfig"], v["UserDefinedName"], v["VPN"]["RemoteAddress"], v["VPN"]["OnDemandEnabled"]), (app, {"WgQuickConfig": WG}, "tokyo", "203.0.113.9:51820", 1))
            self.assertEqual(v["VPN"]["OnDemandRules"], [{"Action": "Disconnect", "InterfaceTypeMatch": "WiFi", "SSIDMatch": ["Home", "Office-5G"]}, {"Action": "Connect", "InterfaceTypeMatch": "WiFi"}, {"Action": "Connect", "InterfaceTypeMatch": other}])
            self.assertEqual(len({p["PayloadUUID"], v["PayloadUUID"]}), 2)
        self.assertEqual(self.ask(query="?file=wireguard")[2], WG)          # (Android's)
        # made again when devices change: the same choices, and the same profile
        self.assertEqual(self.auto(None, (), "keep"), 0); self.assertEqual(plistlib.loads(self.ask(query="?file=iphone")[2].encode()), got["iphone"])
        # a later one takes its place: the same identifier, another profile
        self.auto("always", ()); q = plistlib.loads(self.ask(query="?file=iphone")[2].encode())
        self.assertEqual((q["PayloadIdentifier"], q["PayloadUUID"] == got["iphone"]["PayloadUUID"], q["PayloadContent"][0]["VPN"]["OnDemandRules"]), (got["iphone"]["PayloadIdentifier"], False, [{"Action": "Connect"}]))

    def test_automatic_on_mobile_data(self):
        self.auto("mobile", ()); body = self.ask("POST")[2]
        self.assertEqual(plistlib.loads(self.ask(query="?file=iphone")[2].encode())["PayloadContent"][0]["VPN"]["OnDemandRules"], [{"Action": "Connect", "InterfaceTypeMatch": "Cellular"}, {"Action": "Disconnect", "InterfaceTypeMatch": "WiFi"}])
        self.assertIn("which a Mac doesn", body); self.assertNotIn("?file=mac", body); self.assertEqual(self.gone(query="?file=mac"), self.nothing())

    def test_automatic_takes_any_name_and_no_nonsense(self):
        odd = ['<script>alert(1)</script>', "咖啡 & \"茶\""]
        self.assertEqual(self.auto(wifi=odd), 0); body = self.ask("POST")[2]
        self.assertNotIn(odd[0], body); self.assertIn(html.escape(odd[0]), body)
        self.assertEqual(plistlib.loads(self.ask(query="?file=iphone")[2].encode())["PayloadContent"][0]["VPN"]["OnDemandRules"][0]["SSIDMatch"], odd)
        with open(os.devnull, "w") as null, contextlib.redirect_stderr(null):
            for mode, wifi in (("away", ()), ("always", ("Home",)), ("sometimes", ()), ("away", ("a" * 33,)), ("away", ("a", "a")), ("away", ("a\tb",)), ("away", [str(i) for i in range(21)])):
                self.assertEqual(self.auto(mode, wifi), 64, (mode, wifi))
            self.assertEqual(self.auto(items=(("openvpn", "-", "o"),)), 66)

    def test_updating_keeps_its_time(self):
        t = subinvite.now(); self.make(made=[t[0] - 100, 5, "b"]); self.make(seconds="keep", address="https://h:1/s/new")
        with open(self.file) as f: p = json.load(f)
        self.assertEqual((p["made"], p["seconds"]), ([t[0] - 100, 5, "b"], 3600)); self.assertIn("/s/new", self.ask("POST")[2])
        self.assertEqual(os.stat(self.file).st_mode & 0o777, 0o640); self.assertEqual([x for x in os.listdir(self.d + "/pages") if x.startswith(".")], [])
        self.assertNotIn(self.token, json.dumps(p))

    def test_list(self):
        t = subinvite.now(); self.make(opened=[t[0] - 5, 0, "-"]); h = self.hash
        self.setUp(); self.make(made=[t[0] - 4000, 0, "-"]); over = self.hash
        out = subprocess.run([sys.executable, "-I", os.path.join(LIB, "subinvite.py"), "list", self.d + "/pages", self.d + "/opened"], stdout=subprocess.PIPE, check=True).stdout.decode()
        line = next(x for x in out.splitlines() if x.startswith(h)).split("\t")
        self.assertEqual((line[1], line[3]), ("pad_7", str(t[0] - 5))); self.assertAlmostEqual(int(line[2]), t[0] + 3600, delta=2); self.assertNotIn(over, out)


class Left(unittest.TestCase):
    """What a device has left: its subscription's subscription-userinfo header, and its setup page."""
    YEAR = time.localtime().tm_year
    GB = 1024 ** 3
    # name: (today down, today up, month down, month up); every number is one device's own
    USAGE = {"cap": (81000011, 81000012, 81000013, 81000014), "trial": (82000021, 82000022, 82000023, 82000024),
             "guest": (83000031, 83000032, 83000033, 83000034), "plain": (84000041, 84000042, 84000043, 84000044)}

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(); cls.d = d = cls.tmp.name
        certificate(d)
        for n in ("pages", "opened", "www", "info"): os.mkdir(os.path.join(d, n))
        cls.tokens = {n: base64.urlsafe_b64encode(os.urandom(32)).decode().rstrip("=") for n in cls.USAGE}
        cls.hashes = {n: hashlib.sha256(t.encode()).hexdigest() for n, t in cls.tokens.items()}
        with open(d + "/tokens.tsv", "w") as f:
            for n, t in cls.tokens.items(): f.write("%s\t%s\n" % (n, t))
        for n, h in cls.hashes.items():
            os.mkdir(os.path.join(d, "www", h))
            with open(os.path.join(d, "www", h, "links"), "w") as f: f.write("links of " + n)
        with open(d + "/w", "w") as f: f.write("[Interface]\n")
        y = cls.YEAR
        cls.report = ["USAGEAT\t1765000000\t%d-12-10" % y] + ["USAGE\t%s\t%d\t%d\t%d\t%d" % ((n,) + u) for n, u in cls.USAGE.items()] + [
            "LIMIT\tcap\t0\t%d\tpause" % (10 * cls.GB),
            "EXPIRY\ttrial\t%d-12-31" % y,
            "LIMIT\tguest\t0\t%d\tpause" % (5 * cls.GB), "EXPIRY\tguest\t%d-01-15" % (y + 1),
            "PERSON\tguest\tvisitors", "PEXPIRY\tvisitors\t%d-01-10" % (y + 1),          # the earlier day counts
            "PERSON\tplain\tfamily", "PLIMIT\tfamily\t0\t55555555\tpause",                   # a person's limit isn't the device's
            "LIMIT\tgone\t0\t77777777\tpause", "EXPIRY\tgone\t%d-12-01" % y]                 # a device without an address
        assert cls.userinfo(cls.report) == 0
        cls.p, cls.port = start(d, d)

    @classmethod
    def tearDownClass(cls):
        cls.p.kill(); cls.p.wait()
        with open(os.path.join(cls.d, "log")) as f: log = f.read()
        cls.tmp.cleanup()
        assert "Traceback" not in log, log

    @classmethod
    def userinfo(cls, report):
        # days end in the owner's time zone: here 9 hours ahead of UTC, all year
        return subprocess.run([sys.executable, "-I", os.path.join(LIB, "subinvite.py"), "userinfo", cls.d + "/info", cls.d + "/tokens.tsv"],
                              input="\n".join(report) + "\n", env=dict(os.environ, TZ="JST-9"), universal_newlines=True).returncode

    def end(self, *day):
        """When that day is over, 9 hours ahead of UTC."""
        import calendar
        return calendar.timegm(day + (0, 0, 0)) + 86400 - 9 * 3600

    def get(self, name):
        head = exchange(self.port, ("GET /s/%s HTTP/1.1\r\nHost: x\r\n\r\n" % self.tokens[name]).encode()).split(b"\r\n\r\n")[0].decode()
        return head, dict(x.split(": ", 1) for x in head.split("\r\n")[1:]).get("subscription-userinfo")

    def others(self, name):
        """Every number of the other devices', as text."""
        return [str(x) for n, u in self.USAGE.items() if n != name for x in u]

    def test_a_device_with_a_limit(self):
        head, info = self.get("cap")
        self.assertEqual(info, "upload=81000014; download=81000013; total=%d" % (10 * self.GB))
        for x in self.others("cap"): self.assertNotIn(x, head)

    def test_a_device_with_a_last_day(self):
        head, info = self.get("trial")
        self.assertEqual(info, "upload=82000024; download=82000023; expire=%d" % self.end(self.YEAR, 12, 31))
        for x in self.others("trial"): self.assertNotIn(x, head)

    def test_a_device_with_both(self):
        head, info = self.get("guest")
        self.assertEqual(info, "upload=83000034; download=83000033; total=%d; expire=%d" % (5 * self.GB, self.end(self.YEAR + 1, 1, 10)))
        for x in self.others("guest") + ["55555555", "77777777"]: self.assertNotIn(x, head)

    def test_a_device_with_neither(self):
        head, info = self.get("plain")
        self.assertIsNone(info); self.assertNotIn("userinfo", head.lower())
        for x in self.others("plain") + [str(u) for u in self.USAGE["plain"]]: self.assertNotIn(x, head)
        self.assertEqual(head.split("\r\n")[0], "HTTP/1.1 200 OK")

    def test_each_file_has_its_own_device_only(self):
        pages = {n: "u-" + hashlib.sha256(subinvite.page_token(t).encode()).hexdigest() for n, t in self.tokens.items()}          # (its page's: the same file)
        self.assertEqual(sorted(os.listdir(self.d + "/info")), sorted([self.hashes[n] + ".json" for n in self.USAGE] + [pages[n] + ".json" for n in self.USAGE]))          # (not "gone": no address)
        for n in self.USAGE:
            with open(os.path.join(self.d, "info", self.hashes[n] + ".json")) as f: text = f.read()
            self.assertLessEqual(set(json.loads(text)), {"upload", "download", "total", "expire", "period", "day", "v", "name", "server", "date", "at", "off", "used", "days", "hours"})
            for x in self.others(n) + list(self.tokens.values()) + [x for x in self.USAGE if x != n]: self.assertNotIn(x, text)
            self.assertEqual(os.stat(os.path.join(self.d, "info", self.hashes[n] + ".json")).st_mode & 0o777, 0o640)

    def page(self, name, lang="en", press=True):
        token = base64.urlsafe_b64encode(os.urandom(32)).decode().rstrip("=")
        subinvite.render(os.path.join(self.d, "pages", hashlib.sha256(token.encode()).hexdigest() + ".json"), name, "tokyo", "3600",
                         [("wireguard", "-", self.d + "/w")], "", self.hashes[name])
        r = exchange(self.port, ("%s /p/%s?lang=%s HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n" % ("POST" if press else "GET", token, lang)).encode())
        head, body = r.split(b"\r\n\r\n", 1)
        self.assertIn(b" 200 ", head.split(b"\r\n")[0])
        self.assertEqual(int(re.search(rb"Content-Length: (\d+)", head).group(1)), len(body))
        return body.decode()

    def test_the_setup_page_says_it_too(self):
        body, left = self.page("guest"), subinvite.size(5 * self.GB - 166000067)
        self.assertEqual(left, "4.8 GB")
        self.assertIn("<p>4.8 GB of 5 GB left this month, last day 10 January %d</p>" % (self.YEAR + 1), body)
        self.assertIn('<progress max="1000" value="30" aria-label="Used"></progress>', body)
        self.assertIn("<p>本月还剩 4.8 GB（共 5 GB），最后一天是%d年1月10日</p>" % (self.YEAR + 1), self.page("guest", "zh"))
        self.assertIn("<p>9.8 GB of 10 GB left this month</p>", self.page("cap"))
        body = self.page("trial")
        self.assertIn("<p>Last day: 31 December</p>", body); self.assertNotIn("<progress", body)
        self.assertIn("<p>最后一天：12月31日</p>", self.page("trial", "zh"))
        for body in (self.page("plain"), self.page("guest", press=False)):
            for x in ("left this month", "Last day", "<progress", subinvite.LEFT): self.assertNotIn(x, body)
        for n in self.USAGE:
            body = self.page(n)
            for x in [x for o in self.USAGE if o != n for x in (self.hashes[o], self.tokens[o]) + self.USAGE[o]]: self.assertNotIn(str(x), body)

    def test_the_numbers_follow_the_report(self):
        try:
            self.assertEqual(self.userinfo(["USAGE\tcap\t1\t1\t1\t1"]), 65)          # not whole: nothing changes
            self.assertIsNotNone(self.get("cap")[1])
            self.assertEqual(self.userinfo([x for x in self.report if not x.startswith("LIMIT\tcap")] + ["LIMIT\ttrial\t%d\t%d\talert" % (1000000, 10 * self.GB)]), 0)
            self.assertIsNone(self.get("cap")[1])
            with open(os.path.join(self.d, "info", self.hashes["cap"] + ".json")) as f: self.assertNotIn("total", json.load(f))
            # a day's limit with less left than the month's: today's numbers
            self.assertEqual(self.get("trial")[1], "upload=82000022; download=82000021; total=1000000; expire=%d" % self.end(self.YEAR, 12, 31))
            body = self.page("trial")
            self.assertIn("<p>0 B of 976.6 KB left today, last day 31 December</p>", body); self.assertIn('value="1000"', body)
        finally:
            self.assertEqual(self.userinfo(self.report), 0)

    def test_a_file_that_isnt_ours_is_nothing(self):
        path = os.path.join(self.d, "info", self.hashes["plain"] + ".json")
        try:
            for bad in ('{"upload": 1}', '{"upload": -1, "download": 2}', '{"upload": true, "download": 2}', '{"upload": "1\\r\\nX: y", "download": 2}', "[]", "x"):
                with open(path, "w") as f: f.write(bad)
                self.assertIsNone(self.get("plain")[1], bad); self.assertNotIn("<progress", self.page("plain"))
        finally:
            self.assertEqual(self.userinfo(self.report), 0)


class Devices(unittest.TestCase):
    """A server with three devices' addresses and pages, for the tests below."""
    MB = 1024 ** 2

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(); cls.d = d = cls.tmp.name
        certificate(d)
        for n in ("pages", "opened", "www", "info", "usage"): os.mkdir(os.path.join(d, n))
        cls.names = ("mine", "theirs", "idle")
        cls.tokens = {n: base64.urlsafe_b64encode(os.urandom(32)).decode().rstrip("=") for n in cls.names}
        with open(d + "/tokens.tsv", "w") as f:
            for n, t in cls.tokens.items(): f.write("%s\t%s\n" % (n, t))
        for n, t in cls.tokens.items():
            os.mkdir(os.path.join(d, "www", hashlib.sha256(t.encode()).hexdigest()))
            with open(os.path.join(d, "www", hashlib.sha256(t.encode()).hexdigest(), "links"), "w") as f: f.write("links")
        # a Friday, 9 hours ahead of UTC: 2026-12-11 10:30
        cls.at = 1796952600
        with open(d + "/usage/day-2026-12-11.tsv", "w") as f: f.write("mine\t%d\t%d\ntheirs\t777000001\t777000002\n" % (300 * cls.MB, 20 * cls.MB))
        with open(d + "/usage/day-2026-12-01.tsv", "w") as f: f.write("mine\t%d\t%d\n" % (900 * cls.MB, 50 * cls.MB))
        with open(d + "/usage/day-2026-11-01.tsv", "w") as f: f.write("mine\t555000001\t555000002\n")          # more than 30 days ago
        with open(d + "/usage/dhour-2026-12-11.tsv", "w") as f: f.write("mine\t09\t%d\t%d\ntheirs\t09\t777000003\t777000004\nmine\t99\t1\t1\n" % (100 * cls.MB, 5 * cls.MB))
        with open(d + "/usage/seen.tsv", "w") as f: f.write("mine\twg\t%d\t%d\ntheirs\treality\t1\t2\n" % (cls.at - 3600, cls.at - 30))
        cls.report = ["USAGEAT\t%d\t2026-12-11" % cls.at, "USAGE\tmine\t%d\t%d\t%d\t%d" % (300 * cls.MB, 20 * cls.MB, 1200 * cls.MB, 70 * cls.MB),
                      "USAGE\ttheirs\t777000001\t777000002\t777000005\t777000006", "LIMIT\tmine\t0\t%d\tpause" % (10 * 1024 * cls.MB),
                      "LABEL\tmine\tAlex <iPhone>", "HOURS\tmine\t1-5 16:00-21:30;6-7 09:00-24:00", "PAUSED\tmine\thours\t2026-12-11"]
        assert cls.userinfo(cls.report) == 0
        cls.p, cls.port = start(d, d)

    @classmethod
    def tearDownClass(cls):
        cls.p.kill(); cls.p.wait()
        with open(os.path.join(cls.d, "log")) as f: log = f.read()
        cls.tmp.cleanup()
        assert "Traceback" not in log, log

    @classmethod
    def userinfo(cls, report):
        return subprocess.run([sys.executable, "-I", os.path.join(LIB, "subinvite.py"), "userinfo", cls.d + "/info", cls.d + "/tokens.tsv", cls.d + "/usage", "tokyo"],
                              input="\n".join(report) + "\n", env=dict(os.environ, TZ="JST-9"), universal_newlines=True).returncode

    def own(self, name): return "/u/" + subinvite.page_token(self.tokens[name])

    def record(self, name):
        with open(os.path.join(self.d, "info", hashlib.sha256(self.tokens[name].encode()).hexdigest() + ".json")) as f: return json.load(f)

    def fetch(self, path, host="vpn.example:8446", lang=""):
        r = exchange(self.port, ("GET %s HTTP/1.1\r\nHost: %s\r\n%s\r\n" % (path, host, "Accept-Language: %s\r\n" % lang if lang else "")).encode())
        head, body = r.split(b"\r\n\r\n", 1)
        return head.decode(), body.decode()


class DevicePage(Devices):
    """The device's own page, /u/TOKEN: what it used each day and hour, its last session, pause and hours."""
    def test_the_file_has_its_own_numbers(self):
        r = self.record("mine")
        self.assertEqual(r["days"][-1], [300 * self.MB, 20 * self.MB]); self.assertEqual(r["days"][-11], [900 * self.MB, 50 * self.MB])
        self.assertEqual(sum(sum(x) for x in r["days"]), 1270 * self.MB)          # (not the day more than 30 days ago)
        self.assertEqual(r["hours"][9], [100 * self.MB, 5 * self.MB]); self.assertEqual(sum(sum(x) for x in r["hours"]), 105 * self.MB)
        self.assertEqual(r["seen"], ["wg", self.at - 3600, self.at - 30, 9 * 3600, 9 * 3600])
        self.assertEqual(r["paused"], ["hours", self.at + 5 * 3600 + 30 * 60, 9 * 3600])          # today at 16:00
        self.assertEqual(r["at"], self.at)
        self.assertEqual((r["name"], r["server"], r["off"], r["date"]), ("Alex <iPhone>", "tokyo", 9 * 3600, "2026-12-11"))
        text = json.dumps(r)
        for x in ("777000", "theirs", "reality", "555000"): self.assertNotIn(x, text)
        self.assertNotIn("seen", self.record("idle")); self.assertEqual(sum(sum(x) for x in self.record("idle")["days"]), 0)

    def test_next_hours(self):
        os.environ["TZ"] = "JST-9"; time.tzset()
        try:
            self.assertEqual(subinvite.next_start("1-5 16:00-21:30;6-7 09:00-24:00", self.at), self.at + 5 * 3600 + 30 * 60)
            self.assertEqual(subinvite.next_start("1-5 16:00-21:30;6-7 09:00-24:00", self.at + 12 * 3600), self.at + 22 * 3600 + 30 * 60)          # Saturday 09:00
            self.assertEqual(subinvite.next_start("1 08:00-09:00", self.at), self.at + 2 * 86400 + 21 * 3600 + 30 * 60)          # Monday 08:00
            self.assertEqual(subinvite.next_start("", self.at), 0); self.assertEqual(subinvite.next_start("x", self.at), 0)
        finally:
            del os.environ["TZ"]; time.tzset()

    def test_the_page(self):
        head, body = self.fetch(self.own("mine") + "?lang=en")
        self.assertIn(" 200 ", head.split("\r\n")[0])
        for h in ("Cache-Control: no-store", "Referrer-Policy: no-referrer", "X-Frame-Options: DENY", "Content-Type: text/html; charset=utf-8"): self.assertIn(h, head)
        self.assertNotIn("<script", body); self.assertNotIn("script-src", head); self.assertIn("default-src 'none'", head)
        self.assertIn("<h1>Alex &lt;iPhone&gt;</h1>", body)
        at10 = subinvite.Status(subinvite.good(self.record("mine")), "en", self.at).page()          # (on the test's own clock: the server's is today's)
        self.assertIn("Paused: it&#x27;s outside its internet hours. Internet again today at 16:00.", at10)
        self.assertIn("8.8 GB of 10 GB left this month", body)
        self.assertIn("The limit starts again on 1 January.", body)
        self.assertIn("<li>Mon–Fri 16:00–21:30</li>", body); self.assertIn("Times are UTC+9.", body); self.assertIn("It doesn&#x27;t open the VPN.", body)
        self.assertIn('title="1 Dec: 950 MB"', body)
        self.assertIn('title="09:00: 105 MB"', at10)          # (the hours so far, on the test's clock too); self.assertIn('title="10:00: 0 B"', at10); self.assertNotIn('"11:00', at10)
        self.assertIn("<b>320 MB</b>", body); self.assertIn("<b>1.2 GB</b>", body)
        for x in ("777000", "555000", "theirs"): self.assertNotIn(x, body)

    def test_connected_or_not(self):
        r = subinvite.good(self.record("mine"))
        self.assertIn("Last used the VPN today at 10:29", subinvite.Status(r, "en", self.at).page())          # (paused: its own tries don't count)
        r = dict(r); del r["paused"]
        self.assertIn("In use over WireGuard since 09:30", subinvite.Status(r, "en", self.at).page())
        self.assertIn("正在通过 WireGuard 使用，09:30起", subinvite.Status(r, "zh", self.at).page())
        self.assertIn("Last used the VPN today at 10:29", subinvite.Status(r, "en", self.at + 600).page())
        self.assertIn("Last used the VPN yesterday at 10:29", subinvite.Status(r, "en", self.at + 86400).page())
        old = dict(r, seen=["wg", self.at - 2 * 86400, self.at - 2 * 86400, 9 * 3600, 9 * 3600])
        self.assertIn("Last used the VPN on 9 December at 10:30", subinvite.Status(old, "en", self.at).page())
        self.assertIn("上次使用 VPN：12月9日 10:30", subinvite.Status(old, "zh", self.at).page())
        self.assertIn("Not used on this server yet", self.fetch(self.own("idle"))[1])
        self.assertIn("还没有在这台服务器上用过", self.fetch(self.own("idle"), lang="zh-CN,zh;q=0.9")[1])

    def test_old_numbers_say_so(self):
        r = subinvite.good(self.record("mine"))
        self.assertNotIn("brought them up to date", subinvite.Status(r, "en", self.at + 300).page())
        self.assertIn("These numbers are from today at 10:30: the server hasn&#x27;t brought them up to date since.", subinvite.Status(r, "en", self.at + 301).page())

    def test_each_time_with_its_own_offset(self):
        # written in winter (UTC+1), its end in summer: 1 April 00:00 at UTC+2, which UTC+1 would call 31 March
        import calendar
        r = dict(subinvite.good(self.record("mine")), off=3600, paused=["monthly", calendar.timegm((2026, 3, 31, 22, 0, 0)), 2 * 3600])
        self.assertIn("It has internet again on 1 April.", subinvite.Status(r, "en", calendar.timegm((2026, 3, 10, 12, 0, 0))).page())

    def test_in_use_from_too_many_places(self):
        """vpn-usage's reason "places": nobody knows when it's back, as that depends on where it's turned off."""
        try:
            self.assertEqual(self.userinfo(self.report[:-1] + ["PLACES\tmine\t2\tpause", "INUSE\tmine\t3\t192.0.2.0,198.51.100.0,203.0.113.0", "PAUSED\tmine\tplaces\t2026-12-11"]), 0)
            r = self.record("mine")
        finally:
            self.assertEqual(self.userinfo(self.report), 0)
        self.assertEqual(r["paused"][:2], ["places", 0]); self.assertNotIn("192.0.2", json.dumps(r))
        self.assertIn("<p>Paused: this VPN is in use from too many places. Turn it off where you don&#x27;t need it; it comes back by itself, after an hour at the earliest.</p>", subinvite.Status(subinvite.good(r), "en", self.at).page())
        self.assertIn("<p>已暂停：这个 VPN 同时在太多地方使用。请在不需要的地方关掉它；最早一小时后会自动恢复。</p>", subinvite.Status(subinvite.good(r), "zh", self.at).page())

    def test_paused_with_its_persons_devices(self):
        """The row names a person: this device may be in one place only. The page says nothing of whose it is."""
        try:
            self.assertEqual(self.userinfo(self.report[:-1] + ["PPLACES\tAnn\t2\tpause", "PAUSED\tmine\tplaces\t2026-12-11\tAnn"]), 0)
            r = self.record("mine")
        finally:
            self.assertEqual(self.userinfo(self.report), 0)
        self.assertEqual(r["paused"][:2], ["devices", 0]); self.assertNotIn("Ann", json.dumps(r))
        self.assertIn("<p>Paused: too many of your devices are in use at once. Turn the VPN off on one of them; it comes back by itself, after an hour at the earliest.</p>", subinvite.Status(subinvite.good(r), "en", self.at).page())
        self.assertIn("<p>已暂停：你同时使用的设备太多。请在其中一台上关掉 VPN；最早一小时后会自动恢复。</p>", subinvite.Status(subinvite.good(r), "zh", self.at).page())

    def test_unknown_and_bad_are_404(self):
        for path in ("/u/" + "Z" * 43, "/u/short", "/u/%s/x" % self.tokens["mine"], "/u/", "/u/" + self.tokens["mine"]):          # (not the address's secret)
            head, body = self.fetch(path)
            self.assertIn(" 404 ", head.split("\r\n")[0]); self.assertEqual(body, "not found\n")
        path = os.path.join(self.d, "info", "u-" + hashlib.sha256(subinvite.page_token(self.tokens["idle"]).encode()).hexdigest() + ".json")
        mine = self.record("mine")
        try:
            for bad in ('{"v": 3}', '[]', 'x', dict(days=[[0, 0]] * 29), dict(seen=["wg", -1, 2, 0, 0]), dict(seen=["wg", 10 ** 17, 2, 0, 0]), dict(paused=["why", 0, 0]),
                        dict(spec="1 25:00-26:00;<b>"), dict(total="x"), dict(day="2026-13-01"), dict(date="2026-00-10"), dict(at=10 ** 17), dict(period="week"), dict(off=10 ** 6)):
                bad = bad if isinstance(bad, str) else json.dumps(dict(mine, **bad))
                with open(path, "w") as f: f.write(bad)
                head = self.fetch(self.own("idle"))[0]
                self.assertIn(" 404 ", head.split("\r\n")[0], bad)
        finally:
            self.assertEqual(self.userinfo(self.report), 0)

    def test_the_subscription_names_it(self):
        head, _ = self.fetch("/s/%s" % self.tokens["mine"])
        self.assertIn("profile-web-page-url: https://vpn.example:8446%s\r\n" % self.own("mine"), head + "\r\n")
        self.assertNotIn(self.tokens["mine"], subinvite.page_token(self.tokens["mine"])); self.assertEqual(len(subinvite.page_token(self.tokens["mine"])), 43)
        self.assertIn("subscription-userinfo: ", head)
        head, _ = self.fetch("/s/%s" % self.tokens["idle"], host="[2001:db8::1]:8446")
        self.assertIn("profile-web-page-url: https://[2001:db8::1]:8446/u/", head); self.assertNotIn("subscription-userinfo", head)
        for host in ("evil.example/x", "a b", "x\"y", ""):
            self.assertNotIn("profile-web-page-url", self.fetch("/s/%s" % self.tokens["mine"], host=host)[0], host)
        self.assertNotIn("profile-web-page-url", self.fetch("/s/" + "Z" * 43)[0])

    def test_the_setup_page_links_to_it(self):
        address = "https://vpn.example:8446/s/" + self.tokens["mine"]
        page = subinvite.Page("en").open("mine", "tokyo", {}, (address, ""), [])
        self.assertIn('href="https://vpn.example:8446%s">Open this device&#x27;s page</a>' % self.own("mine"), page)
        self.assertNotIn("/u/" + self.tokens["mine"], page)
        self.assertNotIn("/u/", subinvite.Page("en").open("mine", "tokyo", {}, ("https://elsewhere/s/x", ""), []))


class Notice(Devices):
    """What the owner tells everyone, where to reach them, and the subscription's name in the app."""
    def setUp(self): self.path = os.path.join(self.d, "notice.json")

    def tearDown(self):
        if os.path.exists(self.path): os.unlink(self.path)

    def tell(self, *a, text=""):
        r = subprocess.run([sys.executable, "-I", os.path.join(LIB, "subinvite.py"), "notice", self.path] + list(a), input=text.encode(), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return r.returncode, r.stdout.decode()

    def test_on_the_page(self):
        self.assertNotIn('class="note told"', self.fetch(self.own("mine"))[1])
        self.assertEqual(self.tell("show"), (0, ""))
        rc, out = self.tell("set", text="The server moves on <Sunday>.\n\tBack at\t9 & fine.  \n")
        self.assertEqual(rc, 0); self.assertRegex(out, r"\ANOTICE\t[0-9]+\t0\tThe server moves on <Sunday>\.\\nBack at 9 & fine\.\n\Z")
        for n in self.names:
            body = self.fetch(self.own(n), lang="en")[1]
            self.assertIn("<p>The server moves on &lt;Sunday&gt;.<br>Back at 9 &amp; fine.</p>", body); self.assertIn("From the owner, ", body)
        self.assertIn("管理者的通知，", self.fetch(self.own("mine"), lang="zh")[1])
        self.assertEqual(os.stat(self.path).st_mode & 0o777, 0o640)
        self.assertEqual(self.tell("clear"), (0, "")); self.assertNotIn("Sunday", self.fetch(self.own("mine"))[1])

    def test_it_ends_by_itself(self):
        self.assertEqual(self.tell("set", "3", text="x")[0], 0)
        r = subinvite.told(self.path)
        self.assertEqual(r["until"], r["at"] + 3 * 86400)
        self.assertIn("text", subinvite.told(self.path, r["until"] - 1)); self.assertEqual(subinvite.told(self.path, r["until"]), {})

    def test_the_date_is_on_the_owners_clock(self):
        self.assertIn("From the owner, 12 December<", subinvite.told_html({"text": "x", "at": self.at + 14 * 3600, "until": 0}, "en", 9 * 3600))
        self.assertIn("管理者的通知，12月12日<", subinvite.told_html({"text": "x", "at": self.at + 14 * 3600, "until": 0}, "zh", 9 * 3600))

    def test_contact(self):
        for good, shown in (("https://t.me/alex", '<a href="https://t.me/alex" target="_blank" rel="noopener noreferrer">t.me/alex</a>'), ("alex+vpn@example.com", '<a href="mailto:alex+vpn@example.com">alex+vpn@example.com</a>')):
            self.assertEqual(self.tell("contact", good), (0, "CONTACT\t%s\n" % good))
            self.assertIn(shown, self.fetch(self.own("mine"))[1])
            head = self.fetch("/s/" + self.tokens["mine"])[0]
            self.assertEqual("support-url: " + good in head, good.startswith("https"))          # (an app opens it as a web address)
        self.tell("set", text="hello"); self.assertEqual(self.tell("nocontact")[0], 0)
        self.assertEqual(sorted(subinvite.told(self.path)), ["at", "text", "until"])          # (one doesn't take the other away)

    def test_what_it_doesnt_take(self):
        self.tell("set", text="stays")
        for a, text in ((("set",), ""), (("set",), " \n "), (("set",), "x" * 501), (("set",), "a\x1bb"), (("set",), "a\u202eb"), (("set", "366"), "x"), (("set", "-1"), "x"),
                        (("contact", "http://x.example/"), ""), (("contact", "javascript:alert(1)"), ""), (("contact", 'https://x.example/"onclick='), ""), (("contact", "https://x.example/\r\nSet-Cookie:x"), ""),
                        (("contact", "a b@c.d"), ""), (("what",), "")):
            self.assertEqual(self.tell(*a, text=text)[0], 64, a)
        self.assertEqual(subinvite.told(self.path)["text"], "stays")
        for bad in ("x", "[]", '{"text": 5, "at": 1, "until": 0}', '{"text": "x", "at": "1", "until": 0}', '{"contact": "https://x/\\r\\nA: b"}'):
            with open(self.path, "w") as f: f.write(bad)
            self.assertEqual(subinvite.told(self.path), {}, bad); self.assertIn(" 200 ", self.fetch(self.own("mine"))[0].split("\r\n")[0])

    def test_on_the_setup_page(self):
        token = base64.urlsafe_b64encode(os.urandom(32)).decode().rstrip("=")
        h = hashlib.sha256(token.encode()).hexdigest()
        subprocess.run([sys.executable, "-I", os.path.join(LIB, "subinvite.py"), "render", self.d + "/pages/%s.json" % h, "mine", "tokyo", "3600"],
                       input=b"https://vpn.example:8446/s/" + self.tokens["mine"].encode(), check=True)
        self.tell("set", text="Read <this> first"); self.tell("contact", "https://t.me/alex")          # (after the page was made)
        self.assertNotIn("Read", self.fetch("/p/%s?lang=en" % token)[1])          # (the button's page says nothing)
        body = exchange(self.port, ("POST /p/%s?lang=en HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n" % token).encode()).decode()
        self.assertIn("<p>Read &lt;this&gt; first</p>", body); self.assertIn('href="https://t.me/alex"', body)

    def test_the_apps_name_for_it(self):
        head = self.fetch("/s/" + self.tokens["mine"])[0]
        self.assertIn("profile-title: base64:" + base64.b64encode(b"tokyo").decode() + "\r\n", head + "\r\n")
        self.assertIn("Content-Disposition: attachment; filename*=UTF-8''tokyo\r\n", head + "\r\n")
        self.assertNotIn("profile-title", self.fetch("/s/" + "Z" * 43)[0])
        self.assertEqual(dict(subinvite.titles("a \"é\r\n"))["Content-Disposition"], "attachment; filename*=UTF-8''a%20%22%C3%A9%0D%0A")
        self.assertEqual(subinvite.titles(""), ()); self.assertEqual(subinvite.titles(None), ())


class Clock(unittest.TestCase):
    def test_age(self):
        age, gone = subinvite.age, float("inf")
        self.assertEqual(age([1000, 50, "a"], [1100, 150, "a"]), 100)
        self.assertEqual(age([1000, 50, "a"], [100, 150, "a"]), 100)          # set back: the time since boot counts
        self.assertEqual(age([1000, 50, "a"], [9000, 150, "a"]), 8000)        # set forward: over sooner
        self.assertEqual(age([1000, 50, "a"], [1100, 5, "b"]), 100)           # another boot: the clock
        self.assertEqual(age([1000, 50, "a"], [100, 5, "b"]), gone)           # and set back: over
        self.assertEqual(age([1000, 50, "a"], [1100, 5, "a"]), 100)           # a container's uptime starts again
        self.assertEqual(age([1000, 50, "a"], [100, 5, "a"]), gone)
        self.assertEqual(age([1000, 0, "-"], [970, 0, "-"]), 0)               # a little off is nothing
        self.assertEqual(age([1000, 0, "-"], [100, 900, "-"]), gone)


class Render(unittest.TestCase):
    def rendered(self, *links):
        with tempfile.TemporaryDirectory() as d:
            with open(d + "/l", "w") as f: f.write("\n".join(links) + "\n")
            subprocess.run([sys.executable, os.path.join(LIB, "subrender.py"), d + "/o", "T=" + d + "/l"], check=True)
            with open(d + "/o/links") as f: got = base64.b64decode(f.read()).decode().split()
            with open(d + "/o/clash.yaml") as f: return got, json.load(f)["proxies"]

    REALITY = "vless://u@203.0.113.1:8443?flow=xtls-rprx-vision&security=reality&sni=a.example&fp=chrome&pbk=k&sid=s&type=tcp#x"
    XHTTP = "vless://u@203.0.113.1:8448?security=reality&sni=a.example&fp=chrome&pbk=k&sid=s&type=xhttp&path=%2Fab&mode=auto#x"
    HY2 = "hysteria2://pw@203.0.113.1:8444/?obfs=salamander&obfs-password=o&sni=b.example&insecure=1"

    def test_xhttp_is_a_link_but_no_clash_server(self):
        links, nodes = self.rendered(self.REALITY, self.XHTTP)
        self.assertEqual(links, [self.REALITY.replace("#x", "#T%20Reality"), self.XHTTP.replace("#x", "#T%20Reality%20XHTTP")])
        self.assertEqual([n["name"] for n in nodes], ["T Reality"])

    def test_reality_in_clash(self):
        """Without this option Clash Meta can't get through to Reality at all (tests/server/test_certs.sh tries it for real)."""
        self.assertIs(self.rendered(self.REALITY)[1][0]["reality-opts"]["support-x25519mlkem768"], True)

    def test_port_hopping(self):
        links, nodes = self.rendered(self.HY2 + "&mport=20000-20199#x")
        self.assertIn("mport=20000-20199", links[0])
        self.assertEqual((nodes[0]["port"], nodes[0]["ports"], nodes[0]["hop-interval"]), (8444, "20000-20199", 30))
        for bad in ("&mport=1%2C2", "&mport=x", ""):
            self.assertNotIn("ports", self.rendered(self.HY2 + bad + "#x")[1][0])

    def test_a_pinned_certificate(self):
        """The certificate a link names is the one a Clash app holds the server to. What isn't a SHA-256 is no pin, and the server is as before."""
        pin = "ab" * 32; tuic = "tuic://u:p@203.0.113.1:8445?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=b.example&pinSHA256=%s&allow_insecure=1#x" % pin
        links, nodes = self.rendered(self.HY2.replace("&insecure", "&pinSHA256=%s&insecure" % pin) + "#x", tuic)
        self.assertEqual([(n["type"], n["fingerprint"], n["skip-cert-verify"]) for n in nodes], [("hysteria2", pin, True), ("tuic", pin, True)])
        for l in links: self.assertIn("pinSHA256=" + pin, l)
        for bad in ("", "&pinSHA256=", "&pinSHA256=" + "AB" * 32, "&pinSHA256=" + "ab" * 31, "&pinSHA256=chrome"):
            self.assertNotIn("fingerprint", self.rendered(self.HY2 + bad + "#x")[1][0])

    def test_which_sites_use_the_vpn(self):
        """A device's own choice: its rules in the order they count, and what isn't a choice is none."""
        import subrender as r
        self.assertEqual(r.choice("but\n@cn\nBank.example.com\n@nope\nx;y\nbank.example.com\n"), ("but", ["@cn", "bank.example.com"]))
        for bad in ("", "maybe\nx.com", "@cn"): self.assertIsNone(r.choice(bad))
        for bad in ("com", "-a.com", "a..com", "a.com,DIRECT", "a.com ", "1.2.3.4", "a_b.com", "x" * 64 + ".com", "é.com"): self.assertIsNone(r.SITE.fullmatch(bad), bad)
        self.assertEqual(r.rules_of("everything", []), ["GEOSITE,private,DIRECT", "GEOIP,private,DIRECT,no-resolve", "MATCH,VPN"])
        but = r.rules_of("but", ["@cn", "bank.example.com"])[2:]
        self.assertEqual((but[0], but[-3:]), ("DOMAIN-SUFFIX,bank.example.com,DIRECT", ["GEOSITE,cn,DIRECT", "GEOIP,CN,DIRECT", "MATCH,VPN"])); self.assertIn("DOMAIN-SUFFIX,qq.com,DIRECT", but)
        only = r.rules_of("only", ["@ai"])[2:]
        self.assertIn("DOMAIN-SUFFIX,claude.ai,VPN", only); self.assertEqual(only[-1], "MATCH,DIRECT"); self.assertFalse([x for x in only if "CN" in x or ",cn," in x])
        # (every site in the groups is one, and is there once)
        for g, names in r.GROUPS.items():
            names = names.split(); self.assertEqual(len(names), len(set(names)), g)
            for n in names: self.assertTrue(n == "cn" or r.SITE.fullmatch(n), n)
        # a device that chose nothing has the rules it always had, and is told what goes for the server
        self.assertEqual(r.rules_for("china-direct", ["a.com"])[2:], ["DOMAIN-SUFFIX,a.com,DIRECT", "GEOSITE,cn,DIRECT", "GEOIP,CN,DIRECT", "MATCH,VPN"])
        self.assertEqual((r.chosen("china-direct", ["a.com"]), r.chosen("global", []), r.chosen("global", ["a.com"])), (("but", ["@cn", "a.com"]), ("everything", []), ("but", ["a.com"])))
        links = [("T", self.REALITY)]
        self.assertNotIn("direct-nameserver", json.loads(r.render(links)[1])["dns"])
        conf = json.loads(r.render(links, sites=("only", ["x.com"]))[1]); self.assertEqual((conf["dns"]["direct-nameserver"], conf["rules"][2:]), (["system"], ["DOMAIN-SUFFIX,x.com,VPN", "MATCH,DIRECT"]))

    def test_odd_characters_stay_in_the_yaml(self):
        with tempfile.TemporaryDirectory() as d:
            pw = "a%7F%C2%85%E2%80%A8%1B%22%27%F0%9F%98%80"
            with open(d + "/l", "wb") as f:
                f.write(("hysteria2://%s@203.0.113.1:8444?obfs=salamander&obfs-password=x&sni=s#n\n" % pw).encode() + b"\xff\xfe broken\n")
            said = subprocess.run([sys.executable, os.path.join(LIB, "subrender.py"), d + "/o", "T=" + d + "/l"], check=True, stderr=subprocess.PIPE).stderr
            self.assertIn(b"T: left out a ", said); self.assertEqual(said.count(b"\n"), 1, said)      # the broken line, and only that
            with open(d + "/o/clash.yaml", encoding="utf-8") as f: text = f.read()
            self.assertEqual([c for c in text if ord(c) in (0x7f, 0x85, 0x2028, 0x1b)], [])
            self.assertEqual(json.loads(text)["proxies"][0]["password"], "a\x7f\x85 \x1b\"'\U0001F600")


if __name__ == "__main__":
    unittest.main()
