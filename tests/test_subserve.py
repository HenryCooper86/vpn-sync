#!/usr/bin/env python3
"""Tests for the subscription server and files: python3 tests/test_subserve.py"""
import hashlib, json, os, socket, ssl, subprocess, sys, tempfile, time, unittest

LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "lib")
TOKEN = "A" * 43


class Serve(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        d = cls.tmp.name
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", d + "/key", "-out", d + "/cert", "-days", "2", "-subj", "/CN=x"],
                       check=True, stderr=subprocess.DEVNULL)
        www = os.path.join(d, "www", hashlib.sha256(TOKEN.encode()).hexdigest())
        os.makedirs(www)
        for n in ("links", "clash.yaml"):
            with open(os.path.join(www, n), "w") as f: f.write(n)
        s = socket.socket(); s.bind(("127.0.0.1", 0)); cls.port = s.getsockname()[1]; s.close()
        cls.p = subprocess.Popen([sys.executable, os.path.join(LIB, "subserve.py"), os.path.join(d, "www"), str(cls.port)], env=dict(os.environ, CREDENTIALS_DIRECTORY=d))
        for _ in range(100):
            try: socket.create_connection(("127.0.0.1", cls.port), 1).close(); break
            except OSError: time.sleep(0.1)

    @classmethod
    def tearDownClass(cls):
        cls.p.kill(); cls.p.wait(); cls.tmp.cleanup()

    def tls(self):
        c = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT); c.check_hostname = False; c.verify_mode = ssl.CERT_NONE
        return c.wrap_socket(socket.create_connection(("127.0.0.1", self.port), 30))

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


class Render(unittest.TestCase):
    def test_odd_characters_stay_in_the_yaml(self):
        with tempfile.TemporaryDirectory() as d:
            pw = "a%7F%C2%85%E2%80%A8%1B%22%27%F0%9F%98%80"
            with open(d + "/l", "wb") as f:
                f.write(("hysteria2://%s@203.0.113.1:8444?obfs=salamander&obfs-password=x&sni=s#n\n" % pw).encode() + b"\xff\xfe broken\n")
            subprocess.run([sys.executable, os.path.join(LIB, "subrender.py"), d + "/o", "T=" + d + "/l"], check=True)
            with open(d + "/o/clash.yaml", encoding="utf-8") as f: text = f.read()
            self.assertEqual([c for c in text if ord(c) in (0x7f, 0x85, 0x2028, 0x1b)], [])
            self.assertEqual(json.loads(text)["proxies"][0]["password"], "a\x7f\x85 \x1b\"'\U0001F600")


if __name__ == "__main__":
    unittest.main()
