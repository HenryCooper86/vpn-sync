#!/usr/bin/env python3
"""Tests for server/lib/sbcount.py, the counter of the sing-box add-ons: python3 tests/test_sbcount.py

A stand-in for sing-box's API (gRPC-Web, as sing-box 1.14 answers it) on the loopback, which the tests tell what
to list and send; the counter runs as it does on a server, as a program of its own."""
import http.server, json, os, queue, signal, socket, subprocess, sys, tempfile, threading, time, unittest

LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "lib")
sys.dont_write_bytecode = True
sys.path.append(LIB)
import sbcount

SECRET = "s3cret-for-the-test"


# ---- protobuf, written
def v(n):
    n &= (1 << 64) - 1
    b = b""
    while n >= 128: b += bytes([n & 127 | 128]); n >>= 7
    return b + bytes([n])


def f(k, x):
    if isinstance(x, str): x = x.encode()
    return v(k << 3 | 2) + v(len(x)) + x if isinstance(x, bytes) else v(k << 3) + v(x)


def con(cid, user, up, down, ended=False, source=""):
    return f(1, cid) + f(2, "in") + (f(6, source) if source else b"") + f(10, user) + f(16, up) + f(17, down) + (f(13, 1764000000000) if ended else b"")


def ev(typ, cid, c=None, du=0, dd=0):
    return (f(1, typ) if typ else b"") + f(2, cid) + (f(3, c) if c is not None else b"") + (f(4, du) if du else b"") + (f(5, dd) if dd else b"")


def frame(m):
    return b"\0" + len(m).to_bytes(4, "big") + m


END = b"\x80" + len(b"grpc-status: 0\r\n").to_bytes(4, "big") + b"grpc-status: 0\r\n"


class API:
    """sing-box as far as the counter sees it. conns: id -> [user, up, down]; closed: the ones that ended that it
    still lists (the last 1000 at most, and none once it has tidied its memory: forget); started: which start of it
    this is (ms)."""

    def __init__(self):
        self.started = int(time.time() * 1000)
        self.conns, self.closed, self.subs, self.total = {}, {}, [], [0, 0]
        self.secret, self.calls = SECRET, []
        self.lock, self.made, self.waited = threading.RLock(), 0, 0
        api = self

        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length", 0)))
                m = self.path.rsplit("/", 1)[-1]
                api.calls.append(m)
                self.send_response(200); self.send_header("Content-Type", "application/grpc-web+proto")
                if self.headers.get("Authorization") != "Bearer " + api.secret:
                    self.send_header("Grpc-Status", "16"); self.end_headers(); return
                self.end_headers()
                if m == "GetStartedAt": self.wfile.write(frame(f(1, api.started)) + END)
                elif m == "SubscribeStatus": self.wfile.write(frame(f(8, api.total[0]) + f(9, api.total[1])))
                elif m == "SubscribeConnections":
                    q = queue.Queue()
                    with api.lock:
                        first = [ev(0, c, con(c, u, a, b)) for c, (u, a, b) in api.conns.items()]
                        first += [ev(0, c, con(c, u, a, b, True)) for c, (u, a, b) in api.closed.items()]
                        q.put(frame(b"".join(f(1, e) for e in first) + f(2, 1)))
                        api.subs.append(q); api.made += 1
                    try:
                        while True:
                            x = q.get()
                            if x is None: break
                            self.wfile.write(x); self.wfile.flush()
                    except OSError:
                        pass
                    finally:
                        if q in api.subs: api.subs.remove(q)

            def log_message(self, *a): pass

        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.srv.daemon_threads = True
        self.port = self.srv.server_port
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def send(self, *events, raw=None):
        x = raw if raw is not None else frame(b"".join(f(1, e) for e in events))
        with self.lock:
            for q in list(self.subs): q.put(x)

    def cut(self, raw=b""):
        """The streams end, after RAW."""
        with self.lock:
            for q in list(self.subs):
                if raw: q.put(raw)
                q.put(None)
            self.subs.clear()

    def wait_subscribed(self):
        """Until the counter has connected once more than the last time this was asked."""
        for _ in range(400):
            if self.made > self.waited: self.waited = self.made; return
            time.sleep(0.05)
        raise AssertionError("the counter didn't connect")

    # what a connection does, told as sing-box tells it
    def opened(self, cid, user, up=0, down=0, source=""):
        with self.lock:
            self.conns[cid] = [user, up, down]; self.total[0] += up; self.total[1] += down
            self.send(ev(0, cid, con(cid, user, up, down, source=source)))

    def carried(self, cid, up, down, tell=True):
        with self.lock:
            c = self.conns[cid]; c[1] += up; c[2] += down; self.total[0] += up; self.total[1] += down
            if tell: self.send(ev(1, cid, du=up, dd=down))

    def ended(self, cid, up=0, down=0, tell=True, numbers=True):
        with self.lock:
            c = self.conns.pop(cid); c[1] += up; c[2] += down; self.total[0] += up; self.total[1] += down
            self.closed[cid] = c
            while len(self.closed) > 1000: del self.closed[next(iter(self.closed))]
            if tell: self.send(ev(2, cid, con(cid, c[0], c[1], c[2], True) if numbers else None))

    def forget(self):
        """sing-box tidied its memory (Go's garbage collection): the connections that ended are off its list."""
        with self.lock: self.closed.clear()

    def restart(self):
        """sing-box started again: what was open is gone."""
        with self.lock:
            self.cut(); self.conns.clear(); self.closed.clear(); self.total = [0, 0]
            self.started += 5000

    def stop(self):
        self.cut(); self.srv.shutdown(); self.srv.server_close()


class Counting(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); d = self.d = self.tmp.name
        os.makedirs(d + "/addons"); os.makedirs(d + "/usage")
        self.api = API()
        self.addon("hysteria2", self.api)
        self.p = None

    def tearDown(self):
        self.stop_counter()
        self.api.stop(); self.tmp.cleanup()

    def addon(self, aid, api, secret=SECRET):
        open("%s/addons/%s.conf" % (self.d, aid), "w").close()
        os.makedirs("%s/addons/%s" % (self.d, aid), exist_ok=True)
        with open("%s/addons/%s/config.json" % (self.d, aid), "w") as fo:
            json.dump({"inbounds": [{"type": "hysteria2"}], "services": [
                {"type": "api", "tag": "vpnsync-api", "listen": "127.0.0.1", "listen_port": api.port, "secret": secret}]}, fo)

    def start_counter(self):
        self.log = open(self.d + "/log", "ab")
        self.p = subprocess.Popen([sys.executable, "-I", os.path.join(LIB, "sbcount.py"), self.d + "/addons", self.d + "/usage"],
                                  env=dict(os.environ, VPNSYNC_COUNT_SAVE="0.1", VPNSYNC_COUNT_LOOK="0.5"), stdout=self.log, stderr=self.log)

    def stop_counter(self, sig=signal.SIGTERM):
        if self.p:
            self.p.send_signal(sig); self.p.wait(10); self.p = None; self.log.close()

    def state(self, aid="hysteria2"):
        try:
            with open("%s/usage/sb-%s.json" % (self.d, aid)) as fo: return json.load(fo)
        except (OSError, ValueError):
            return {}

    def users(self, aid="hysteria2"):
        return {u: tuple(x) for u, x in self.state(aid).get("users", {}).items()}

    def until(self, what, want, timeout=10):
        got = None
        for _ in range(int(timeout * 20)):
            got = what()
            if got == want: return
            time.sleep(0.05)
        self.assertEqual(got, want)

    def logged(self):
        with open(self.d + "/log") as fo: return fo.read()

    def test_counts_each_device(self):
        a = self.api
        a.opened("c1", "phone"); a.opened("c0", "tablet", 5, 5)
        a.started -= 3600 * 1000          # (a sing-box that ran long before counting began)
        self.start_counter(); a.wait_subscribed()
        self.until(lambda: self.state().get("open", {}).get("c0"), ["tablet", 5, 5])
        self.assertEqual(self.users(), {}, "what was there before isn't counted")
        a.carried("c1", 100, 2000); a.carried("c0", 1, 10)
        a.opened("c2", "phone"); a.carried("c2", 10, 20); a.ended("c2", 1, 2)
        a.ended("c1", 5, 50)
        self.until(self.users, {"phone": (116, 2072), "tablet": (1, 10)})
        a.send(ev(2, "c2", con("c2", "phone", 11, 22, True)))
        a.send(ev(1, "c1", du=7, dd=7))
        time.sleep(0.5)
        self.assertEqual(self.users(), {"phone": (116, 2072), "tablet": (1, 10)}, "an ending told twice, and news of one that ended, count nothing")
        st = self.state()
        self.assertEqual((sorted(st["open"]), st["cut"]), (["c0"], 0))
        self.assertEqual(oct(os.stat(self.d + "/usage/sb-hysteria2.json").st_mode & 0o777), "0o600")
        self.assertNotIn(SECRET, self.logged() + json.dumps(st), "the secret is never written out")

    def test_the_networks_new_connections_come_from(self):
        a = self.api
        a.conns["c0"] = ["phone", 1, 1]          # (one from before: nobody knows when it was last used)
        self.start_counter(); a.wait_subscribed()
        t = int(time.time())
        a.opened("c1", "phone", source="203.0.113.77:51000"); a.opened("c2", "phone", source="203.0.113.78:51001")
        a.opened("c3", "phone", source="[2001:db8:1:2::5]:443"); a.opened("c4", "tablet", source="[::ffff:198.51.100.9]:9")
        a.opened("c5", "tv", source="@"); a.opened("c6", "tv"); a.ended("c0")
        self.until(lambda: {u: sorted(n) for u, n in self.state().get("places", {}).items()}, {"phone": ["2001:db8:1::", "203.0.113.0"], "tablet": ["198.51.100.0"]})
        for n in self.state()["places"]["phone"].values(): self.assertAlmostEqual(n, t, delta=20)
        self.stop_counter(); was = self.state()["places"]
        self.start_counter(); a.wait_subscribed(); a.opened("c7", "tv", source="192.0.2.5:5")
        self.until(lambda: sorted(self.state()["places"].get("tv", {})), ["192.0.2.0"])
        self.assertEqual({u: n for u, n in self.state()["places"].items() if u != "tv"}, was, "they survive a restart, with their times: what's listed then isn't new")
        with open(self.d + "/usage/sb-hysteria2.json") as fo: text = fo.read() + self.logged()
        for x in ("113.77", "113.78", "1:2::5", "100.9", "192.0.2.5"): self.assertNotIn(x, text, "no whole address is kept")

    def test_a_new_sing_box_counts_from_its_start(self):
        a = self.api
        a.opened("c1", "phone", 300, 4000)          # (started a moment before the counter: counting was just turned on)
        self.start_counter(); a.wait_subscribed()
        self.until(self.users, {"phone": (300, 4000)})
        a.carried("c1", 10, 10)
        self.until(self.users, {"phone": (310, 4010)})
        a.restart(); a.wait_subscribed()
        self.until(lambda: self.state()["cut"], 1)          # (what was open when it stopped was cut off)
        a.opened("d1", "phone", 50, 60); a.opened("d2", "laptop"); a.carried("d2", 1, 1); a.ended("d2")
        self.until(self.users, {"phone": (360, 4070), "laptop": (1, 1)})
        mark = self.state()["mark"]
        self.stop_counter(); self.start_counter(); a.wait_subscribed()
        a.carried("d1", 1, 1)
        self.until(self.users, {"phone": (361, 4071), "laptop": (1, 1)})
        self.assertEqual(self.state()["mark"], mark, "the totals go on: the same mark")

    def test_connected_again(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 100, 100)
        a.opened("c2", "phone"); a.carried("c2", 10, 10)
        a.opened("c3", "phone")
        self.until(self.users, {"phone": (110, 110)})
        # the stream ends in the middle of a message; meanwhile c1 goes on, c2 ends, c4 comes and goes, c3 ends and
        # sing-box forgets it, and c5 comes and stays
        a.cut(raw=frame(f(1, ev(1, "c1", du=1, dd=1)))[:7])
        a.carried("c1", 1000, 1000, tell=False); a.ended("c2", 5, 5, tell=False)
        a.opened("c4", "phone", 0, 0); a.ended("c4", 7, 7, tell=False)
        a.ended("c3", 3, 3, tell=False); del a.closed["c3"]
        a.conns["c5"] = ["phone", 20, 20]; a.total[0] += 20; a.total[1] += 20
        a.wait_subscribed()
        self.until(self.users, {"phone": (1142, 1142)})
        a.carried("c1", 1, 1); a.carried("c5", 1, 1)
        self.until(self.users, {"phone": (1144, 1144)})
        st = self.state()
        self.assertEqual((sorted(st["open"]), st["cut"]), (["c1", "c5"], 1), "c3's end wasn't seen")
        self.until(lambda: self.state()["lost"], [3, 3])
        self.assertIn("counting", self.logged())

    def test_an_end_told_without_its_numbers_and_then_with_them(self):
        # (as a sing-box says it that tidied its memory between the two)
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 100, 100); a.opened("c2", "phone"); a.carried("c2", 1, 1)
        a.ended("c1", 5, 50, numbers=False)
        self.until(lambda: (self.users(), self.state().get("cut")), ({"phone": (101, 101)}, 1))
        a.send(ev(2, "c1", con("c1", "phone", 105, 150, True)))
        self.until(lambda: (self.users(), self.state()["cut"]), ({"phone": (106, 151)}, 0))
        # one never heard of before: its numbers count as they come
        a.total[0] += 7; a.total[1] += 70
        a.send(ev(2, "c3")); a.send(ev(2, "c3", con("c3", "phone", 7, 70, True)))
        self.until(self.users, {"phone": (113, 221)})
        for _ in range(2):
            for c, u, d in (("c1", 105, 150), ("c3", 7, 70)): a.send(ev(2, c)); a.send(ev(2, c, con(c, "phone", u, d, True)))
        a.carried("c2", 1, 1)
        self.until(self.users, {"phone": (114, 222)})
        time.sleep(1.5)
        st = self.state()
        self.assertEqual((sorted(st["open"]), st["cut"], st["lost"]), (["c2"], 0, [0, 0]), "told again, it counts nothing")

    def test_ended_and_forgotten_while_it_connects_again(self):
        # (it ends after the counter's stream has begun, and sing-box tidies its memory before it makes its list: the
        # list doesn't have it, and its end comes next)
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 100, 100)
        self.until(self.users, {"phone": (100, 100)})
        a.cut(); a.ended("c1", 5, 500, tell=False); a.forget(); a.wait_subscribed()
        self.until(lambda: self.state()["cut"], 1)
        a.send(ev(2, "c1", con("c1", "phone", 105, 600, True)))
        self.until(lambda: (self.users(), self.state()["cut"]), ({"phone": (105, 600)}, 0))

    def test_ended_and_forgotten_while_it_was_gone(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 100, 100); a.opened("c2", "phone")
        self.until(self.users, {"phone": (100, 100)})
        self.stop_counter(signal.SIGKILL)
        a.carried("c1", 50, 5000, tell=False); a.ended("c1", 1, 1, tell=False); a.forget()
        a.carried("c2", 3, 30, tell=False)
        self.start_counter(); a.wait_subscribed()
        self.until(self.users, {"phone": (103, 130)})
        # (whose it was can't be told, as others can have come and gone meanwhile; how much it was, it says)
        self.until(lambda: (self.state()["lost"], self.state()["cut"]), ([51, 5001], 1))
        self.assertEqual(self.users(), {"phone": (103, 130)})

    def test_one_that_ended_long_ago_is_still_listed(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 100, 100); a.ended("c1", 5, 5)
        self.until(self.users, {"phone": (105, 105)})
        for _ in range(2):
            # (sing-box can list it for as long as it hasn't tidied its memory, and this must not count on when that is)
            self.stop_counter()
            st = self.state(); st["done"] = [[c, t - 7200] for c, t in st["done"]]
            with open(self.d + "/usage/sb-hysteria2.json", "w") as fo: json.dump(st, fo)
            self.start_counter(); a.wait_subscribed()
            time.sleep(1)
            self.assertEqual(self.users(), {"phone": (105, 105)}, "counted once, however long ago it ended")
        self.assertEqual([c for c, t in self.state()["done"]], ["c1"])

    def test_malformed_messages(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 1, 1)
        self.until(self.users, {"phone": (1, 1)})
        for bad in (v(2 << 3) + v(1 << 40) + v(4 << 3 | 2) + v(1) + b"x",          # an id as a number, a size as text
                    f(1, 1) + f(2, "c1") + f(3, v(16 << 3 | 2) + v(1) + b"x" + v(1 << 3) + v(1 << 40)),
                    f(1, 1) + v(2 << 3) + v(5),
                    f(1, b"x")):
            a.send(raw=frame(f(1, bad)))
        a.carried("c1", 1, 1)
        self.until(lambda: self.users()["phone"][0] >= 2, True)
        time.sleep(0.5)
        self.assertIsNone(self.p.poll(), "still running")
        self.assertNotIn("Traceback", self.logged())
        a.carried("c1", 10, 10)
        self.until(lambda: self.users()["phone"][0] >= 12, True)

    def test_stopped_and_started_again(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 100, 100); a.opened("c2", "tablet"); a.carried("c2", 1, 1)
        self.until(self.users, {"phone": (100, 100), "tablet": (1, 1)})
        for sig in (signal.SIGTERM, signal.SIGKILL):
            self.stop_counter(sig)
            a.carried("c1", 50, 50, tell=False); a.opened("x" + str(sig), "phone"); a.ended("x" + str(sig), 9, 9, tell=False)
            a.ended("c2", 2, 2, tell=False) if "c2" in a.conns else None
            self.start_counter(); a.wait_subscribed()
            want = {"phone": (100 + 59, 100 + 59), "tablet": (3, 3)} if sig == signal.SIGTERM else {"phone": (218, 218), "tablet": (3, 3)}
            self.until(self.users, want)
        time.sleep(1)
        self.assertEqual(self.users(), {"phone": (218, 218), "tablet": (3, 3)}, "nothing counted twice")

    def test_a_device_that_never_disconnects(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "tv")
        for _ in range(3000): a.carried("c1", 1, 1000)
        self.until(self.users, {"tv": (3000, 3000000)})
        st = self.state()
        self.assertEqual((len(st["open"]), len(st["done"])), (1, 0))

    def test_thousands_of_connections(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        for i in range(10000):
            c = "k%d" % i
            a.opened(c, "phone" if i % 2 else "tablet"); a.carried(c, 3, 30, tell=i % 3 == 0); a.ended(c, 1, 10)
        self.until(self.users, {"phone": (20000, 200000), "tablet": (20000, 200000)}, 30)
        st = self.state()
        self.assertEqual(len(st["open"]), 0)
        self.assertLessEqual(len(st["done"]), sbcount.DONE_KEEP, "what's remembered of ended ones has an end")
        self.until(lambda: self.state()["lost"], [0, 0])
        rss = int(next(l.split()[1] for l in open("/proc/%d/status" % self.p.pid) if l.startswith("VmRSS"))) if os.path.exists("/proc") else 0
        self.assertLess(rss, 64 * 1024)

    def test_counts_that_go_backwards(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 100, 100)
        self.until(self.users, {"phone": (100, 100)})
        # sing-box's total for it was read a little later than its starting point (counted 20 ahead)
        a.send(ev(1, "c1", du=20, dd=20)); a.send(ev(2, "c1", con("c1", "phone", 100, 100, True)))
        self.until(self.users, {"phone": (120, 120)})
        self.assertEqual(self.state()["owed"], {"phone": [20, 20]}, "the totals don't go down: it's owed")
        a.opened("c2", "phone"); a.carried("c2", 50, 5)
        self.until(self.users, {"phone": (150, 120)})
        self.assertEqual(self.state()["owed"], {"phone": [0, 15]})
        a.send(ev(1, "c2", du=0, dd=0))          # (what sing-box sends when a connection's counters began again)
        a.carried("c2", 1, 100)
        self.until(self.users, {"phone": (151, 205)})

    def test_what_it_drops_is_lost(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 10, 10)
        a.opened("c2", "phone"); a.carried("c2", 500, 5000, tell=False); a.ended("c2", tell=False)          # (dropped)
        a.opened("c3", "phone"); a.carried("c3", 4, 4); a.ended("c3", 1, 1, numbers=False)          # (its end without its numbers)
        self.until(lambda: self.state().get("lost"), [501, 5001])
        self.assertEqual(self.users(), {"phone": (14, 14)})
        self.assertEqual(self.state()["cut"], 1)
        a.restart(); a.wait_subscribed()
        self.until(lambda: (self.state()["lost"], self.state()["lostbefore"]), ([0, 0], [501, 5001]))

    def test_refused_and_broken(self):
        a = self.api
        a.secret = "another"
        self.start_counter()
        self.until(lambda: "can't read sing-box's API" in self.logged(), True)
        self.assertEqual(self.users(), {})
        a.secret = SECRET; a.wait_subscribed()
        a.opened("c1", "phone"); a.carried("c1", 1, 1)
        self.until(self.users, {"phone": (1, 1)})
        # rubbish, and a message too big to take: it connects again and goes on
        a.cut(raw=b"\0\0\0\0\5\xff\xff\xff\xff\xff"); a.wait_subscribed()
        a.cut(raw=b"\0\x7f\xff\xff\xff"); a.wait_subscribed()
        a.carried("c1", 1, 1)
        self.until(self.users, {"phone": (2, 2)})
        a.send(ev(1, "c1", du=1, dd=1) + b"\x07", ev(1, "c1", du=1, dd=1)); a.wait_subscribed()
        a.carried("c1", 1, 1)
        self.until(self.users, {"phone": (3, 3)})
        self.assertIsNone(self.p.poll(), "still running")

    def test_addons_come_and_go(self):
        a = self.api
        self.start_counter(); a.wait_subscribed()
        b = API(); self.addCleanup(b.stop)
        self.addon("tuic", b); self.p.send_signal(signal.SIGHUP); b.wait_subscribed()
        b.opened("t1", "phone"); b.carried("t1", 7, 7)
        self.until(lambda: self.users("tuic"), {"phone": (7, 7)})
        os.remove(self.d + "/addons/tuic.conf"); self.p.send_signal(signal.SIGHUP)
        self.until(lambda: "tuic: no longer counted here" in self.logged(), True)
        self.assertEqual(self.users("tuic"), {"phone": (7, 7)}, "what it counted stays for vpn-usage")
        # the API taken out of an add-on (counting turned off): the same
        with open(self.d + "/addons/hysteria2/config.json", "w") as fo: json.dump({"inbounds": []}, fo)
        self.p.send_signal(signal.SIGHUP)
        self.until(lambda: "hysteria2: no longer counted here" in self.logged(), True)
        n = len(a.calls); time.sleep(1.5)
        self.assertEqual(a.calls[n:], [], "and asks it nothing more")


class Wrong(unittest.TestCase):
    """Fields of the wrong kind, and a thread that ends."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); sbcount.STATE = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def test_a_number_is_never_a_text(self):
        big = v(1 << 3) + v(1 << 40) + v(10 << 3) + v(7) + v(16 << 3 | 2) + v(1) + b"x"
        self.assertEqual(sbcount.connection(big), ("", "", 0, 0, False))
        self.assertEqual(sbcount.connection(v(13 << 3 | 2) + v(1) + b"x"), ("", "", 0, 0, False))
        c = sbcount.Counts("x"); c.begin(int(time.time() * 1000), [])
        c.event(v(2 << 3) + v(1 << 40) + v(4 << 3 | 2) + v(1) + b"x")
        c.event(v(3 << 3) + v(5))
        self.assertEqual(c.users, {})

    def test_a_follower_goes_on_after_anything(self):
        class F(sbcount.Follower):
            n = 0

            def follow(self):
                F.n += 1
                if F.n == 1: raise TypeError("signed(bytes)")
                if F.n == 2: raise MemoryError()
                self.quit.set()
        out = []
        old, sbcount.log = sbcount.log, lambda *a: out.append(a[0])
        try:
            f = F(sbcount.Counts("x"), 1, "s")
            f.quit.wait = lambda t: False          # (no waiting between tries)
            f.start(); f.join(5)
        finally:
            sbcount.log = old
        self.assertFalse(f.is_alive())
        self.assertEqual(F.n, 3, "it tried again after each")
        self.assertEqual(len(out), 2)
        self.assertTrue(all(o.startswith("x: can't read sing-box's API (") for o in out), out)

    def test_a_dead_follower_is_started_again(self):
        c = sbcount.Counts("x")
        f = sbcount.Follower(c, 1, "s"); f.run = lambda: None
        f.start(); f.join(5)
        self.assertFalse(f.is_alive())
        following, started = {"x": f}, []
        old, sbcount.log = sbcount.log, lambda *a: None
        orig = sbcount.Follower.start
        sbcount.Follower.start = lambda self: started.append(self)
        try:
            sbcount.keep_going(following)
        finally:
            sbcount.Follower.start = orig; sbcount.log = old
        self.assertIsNot(following["x"], f)
        self.assertEqual(started, [following["x"]])
        self.assertIs(following["x"].c, c)


class Unit(unittest.TestCase):
    """Counts on its own."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); sbcount.STATE = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def test_a_name_that_isnt_one(self):
        c = sbcount.Counts("x"); c.begin(int(time.time() * 1000), [])
        c.add("a\tb", 1, 1); c.add("", 1, 1); c.add("ok", 1, 1)
        self.assertEqual(c.users, {"ok": [1, 1]})

    def test_networks_go_after_a_few_minutes(self):
        c = sbcount.Counts("x"); c.begin(int(time.time() * 1000), [])
        c.event(ev(0, "c1", con("c1", "phone", 0, 0, source="203.0.113.7:1"))); c.save(True)
        c.places["phone"]["203.0.113.0"] -= sbcount.PLACES_KEEP; c.places["tv"] = {"192.0.2.0": int(time.time())}
        c.save(True)          # (nothing else is new)
        with open(self.tmp.name + "/sb-x.json") as fo: self.assertEqual(list(json.load(fo)["places"]), ["tv"])
        for i in range(sbcount.PLACES_MOST + 9): c.event(ev(0, "d%d" % i, con("d%d" % i, "tv", 0, 0, source="10.%d.%d.7:1" % (i // 250, i % 250))))
        self.assertEqual(len(c.places["tv"]), sbcount.PLACES_MOST)
        c.event(ev(0, "e1", con("e1", "a\tb", 0, 0, source="203.0.113.7:1"))); self.assertNotIn("a\tb", c.places)

    def test_a_file_with_odd_networks(self):
        for bad in ("[]", '{"phone": 5}', '{"phone": {"203.0.113.0": "x"}}', "null"):
            with open(self.tmp.name + "/sb-x.json", "w") as fo: fo.write('{"mark": "m", "users": {"phone": [1, 2]}, "places": %s}' % bad)
            c = sbcount.Counts("x"); self.assertEqual((c.users, c.places), ({"phone": [1, 2]}, {}), bad)

    def test_the_network_of_an_address(self):
        for source, net in (("203.0.113.7:51820", "203.0.113.0"), ("203.0.113.7", "203.0.113.0"), ("[2001:db8:1:2::5]:443", "2001:db8:1::"), ("[fe80::1%eth0]:1", "fe80::"),
                            ("[::ffff:203.0.113.7]:1", "203.0.113.0"), ("", ""), ("x", ""), ("999.1.1.1:5", ""), ("a.example:5", "")):
            self.assertEqual(sbcount.came_from(con("c", "u", 0, 0, source=source)), net, source)
        self.assertEqual(sbcount.came_from(v(6 << 3) + v(5)), "")

    def test_more_open_than_it_keeps(self):
        c = sbcount.Counts("x"); c.begin(int(time.time() * 1000), [])
        most, sbcount.OPEN_MOST = sbcount.OPEN_MOST, 2
        try:
            for i in range(3): c.going("c%d" % i, "ok", 10, 100)
        finally:
            sbcount.OPEN_MOST = most
        self.assertEqual((sorted(c.open), c.cut, c.users), (["c1", "c2"], 1, {"ok": [30, 300]}))
        c.going("c0", "ok", 11, 110)
        c.ended("c0", "ok", 12, 120); c.ended("c0", "ok", 12, 120)
        self.assertEqual((c.cut, c.users), (0, {"ok": [32, 320]}), "what was counted of the one it let go isn't counted again")

    def test_file_that_cant_be_read(self):
        with open(self.tmp.name + "/sb-x.json", "w") as fo: fo.write("{not json")
        c = sbcount.Counts("x")
        self.assertEqual((c.users, c.started), ({}, None))
        c.save(True)
        with open(self.tmp.name + "/sb-x.json") as fo: self.assertEqual(json.load(fo)["users"], {})

    def test_the_largest(self):
        s = sbcount.Stream(1, "x")

        class R:
            def __init__(self, b): self.b = b

            def read(self, n): x, self.b = self.b[:n], self.b[n:]; return x
        with self.assertRaises(ConnectionError): s.read(R(b"\0\x7f\xff\xff\xff"))
        self.assertIsNone(s.read(R(b"\0\0\0")))
        self.assertIsNone(s.read(R(END)))
        no = b"grpc-status: 16\r\ngrpc-message: no\r\n"
        with self.assertRaises(ConnectionError): s.read(R(b"\x80" + len(no).to_bytes(4, "big") + no))


if __name__ == "__main__":
    unittest.main()
