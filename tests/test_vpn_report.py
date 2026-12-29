#!/usr/bin/env python3
"""Tests for server/bin/vpn-report: python3 tests/test_vpn_report.py

Runs the tool itself, with stand-ins for journalctl, wg and systemctl, minute by minute.
"""
import json, os, shutil, stat, subprocess, sys, tempfile, time, unittest

TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server", "bin", "vpn-report")
A, B = "openvpn-server@server.service", "openvpn-server@server-b.service"
T0 = 1764000000
STARTED, STOPPED, FAILED = ("39f53479d3a045ac8e11786248231fbf", "9d1aaa27d60140bd96365438aad20286",
                            "be02cf6855d2428ba40df7e9d022f03d")

JOURNALCTL = r'''#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
units = [a[i + 1] for i, x in enumerate(a) if x == "-u"]
tag = a[a.index("-t") + 1] if "-t" in a else None
cur = next((int(x.split("=")[1]) for x in a if x.startswith("--after-cursor=")), -1)
since = int(a[a.index("--since") + 1][1:]) if "--since" in a else 0
for i, l in enumerate(open(os.environ["FAKE_JOURNAL"])):
    e = json.loads(l)
    if i <= cur or int(e["__REALTIME_TIMESTAMP"]) / 1e6 < since: continue
    if tag: ok = e.get("SYSLOG_IDENTIFIER") == tag
    elif "-k" in a: ok = e.get("_TRANSPORT") == "kernel"
    else: ok = e.get("_SYSTEMD_UNIT") in units or e.get("UNIT") in units
    if ok:
        e["__CURSOR"] = str(i)
        print(json.dumps(e))
'''


XRAY = r'''#!/usr/bin/env python3
import json, os, sys
open(os.environ["FAKE_XRAY"] + ".asked", "a").write(sys.argv[2] + "\n")
on = json.load(open(os.environ["FAKE_XRAY"]))
if on is None: sys.exit(1)
if sys.argv[2] == "statsgetallonlineusers": print(json.dumps({"users": ["user>>>%s>>>online" % n for n in on]} if on else {}))
else: print(json.dumps({"ips": on[sys.argv[sys.argv.index("-email") + 1]], "name": "x"}))
'''

FAKE = tempfile.mkdtemp(prefix="vpn-report-fake.")


def setUpModule():
    for n, text in (("awg", '#!/bin/sh\n[ -n "$FAKE_AWG" ] && cat "$FAKE_AWG"\n'), ("xray", XRAY), ("journalctl", JOURNALCTL), ("wg", '#!/bin/sh\n[ -n "$FAKE_WG_FAILS" ] && sleep 60\ncat "$FAKE_WG"\n'),
                    ("systemctl", '#!/bin/sh\ncat "$FAKE_STATES"\n')):
        p = os.path.join(FAKE, n)
        with open(p, "w") as f:
            f.write(text)
        os.chmod(p, 0o755)


def tearDownModule():
    shutil.rmtree(FAKE, ignore_errors=True)


class Report(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = self.tmp.name
        self.now = T0
        self.handshakes = {}                  # name -> (handshake, endpoint)
        self.rx = {}                          # name -> bytes received from it (1 when it isn't here)
        self.wg_up = True
        self.states = {}                      # unit -> state
        p = lambda n: os.path.join(self.d, n)
        self.p = p
        self.put("journal", ""); self.put("boot", "boot-1"); self.put("stat", "btime %d\n" % (T0 - 900000))
        self.put("endpoint", "198.51.100.24"); self.put("server.conf", "port 443\n"); self.put("paused", "")
        self.put("wg0.conf", "".join("# BEGIN_PEER %s\n[Peer]\nPublicKey = KEY-%s\nAllowedIPs = 10.7.0.2/32\n# END_PEER %s\n" % (n, n, n)
                                     for n in ("phone", "tv")))
        os.mkdir(p("addons")); os.mkdir(p("pki")); os.mkdir(p("usage"))
        self.put("pki/index.txt", "V\t350101000000Z\t\t01\tunknown\t/CN=server\nV\t350101000000Z\t\t02\tunknown\t/CN=laptop\nV\t350101000000Z\t\t03\tunknown\t/CN=pixel\n"
                                  "R\t350101000000Z\t250101000000Z\t04\tunknown\t/CN=gone\n")
        self.put("status", "")

    def tearDown(self):
        self.tmp.cleanup()

    def read(self, *name):
        with open(os.path.join(self.d, *name)) as f:
            return f.read()

    def put(self, name, text):
        with open(self.p(name), "w") as f:
            f.write(text)

    def env(self):
        e = dict(os.environ, VPN_REPORT_DIR=self.p("report"), VPN_REPORT_NOW=str(self.now), FAKE_JOURNAL=self.p("journal"),
                 JOURNALCTL=FAKE + "/journalctl", WG=FAKE + "/wg", SYSTEMCTL=FAKE + "/systemctl",
                 FAKE_WG=self.p("wgdump"), FAKE_STATES=self.p("states"),
                 VPN_REPORT_BOOT_ID=self.p("boot"), VPN_REPORT_STAT=self.p("stat"), VPN_REPORT_ENDPOINT=self.p("endpoint"),
                 VPN_REPORT_STATUS=self.p("status"), VPN_REPORT_STATUS_B="", VPN_REPORT_PAUSED=self.p("paused"), VPN_REPORT_USAGE_LAST=self.p("last"),
                 VPN_REPORT_USAGE=self.p("usage"), RELAY_SECOND=self.p("second.tsv"),
                 OVPN_SERVER_CONF=self.p("server.conf"), WG_CONF=self.p("wg0.conf"), XRAY_CONF=self.p("xray.json"),
                 AWG=FAKE + "/awg", FAKE_AWG=self.p("awgdump"), XRAY_BIN=FAKE + "/xray", XRAY_API="/none", FAKE_XRAY=self.p("online"), ADDON_DIR=self.p("addons"), OVPN_PKI=self.p("pki"), VPN_SYNC_CONF=self.p("none"), TZ="UTC")
        return e

    def tool(self, *args):
        r = subprocess.run([sys.executable, TOOL] + list(args), env=self.env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual(r.stderr.decode(), "")
        return r.returncode, r.stdout.decode()

    def collect(self, at=None):
        if at is not None:
            self.now = at
        dump = "PRIV\tPUB\t51820\toff\n" + "".join("KEY-%s\tPSK\t%s\t10.7.0.2/32\t%d\t%d\t1\t25\n" % (n, ep, hs, self.rx.get(n, 1)) for n, (hs, ep) in self.handshakes.items())
        self.put("wgdump", dump if self.wg_up else "")
        units = sorted([A, "wg-quick@wg0.service"] + ([B] if os.path.exists(self.p("server-b.conf")) else [])
                       + (["xray.service"] if os.path.exists(self.p("xray.json")) else []) + (["vpnsync-amneziawg.service"] if os.path.exists(self.p("addons/amneziawg.conf")) else []))
        self.put("states", "\n".join(self.states.get(u, "active") for u in units) + "\n")
        self.assertEqual(self.tool("collect")[0], 0)

    def log(self, t, msg, unit=A, **extra):
        e = {"__REALTIME_TIMESTAMP": str(t * 1000000), "MESSAGE": msg}
        if unit:
            e["_SYSTEMD_UNIT"] = unit
        e.update(extra)
        with open(self.p("journal"), "a") as f:
            f.write(json.dumps(e) + "\n")

    def connect(self, t, name, src, unit=A):
        self.log(t, "%s [%s] Peer Connection Initiated with [AF_INET]%s" % (src, name, src), unit)

    def svc(self, t, unit, mid):
        self.log(t, "x", None, UNIT=unit, MESSAGE_ID=mid, _SYSTEMD_UNIT="init.scope")

    def show(self, hours=24):
        code, out = self.tool("show", "--hours", str(hours))
        self.assertEqual(code, 0)
        rows = [l.split("\t") for l in out.splitlines()]
        self.assertEqual(rows[-1], ["END"])
        return rows

    def dev(self, rows, name):
        r = next(r for r in rows if r[0] == "DEV" and r[1] == name)
        return dict(zip(("verdict", "online", "connects", "drops", "inter", "longest", "nets", "live"), [r[2]] + [int(x) for x in r[3:]]))

    def segs(self, rows, name):
        return [(int(r[3]), int(r[4]), r[2], r[5], r[6]) for r in rows if r[0] == "SEG" and r[1] == name]

    def issues(self, rows, name):
        return {r[3]: r[4:] for r in rows if r[0] == "ISSUE" and r[1] == name}

    # ------------------------------------------------------------ OpenVPN

    def test_openvpn_reasons(self):
        self.collect()
        t, src = T0 + 60, "203.0.113.7:5000"
        for i, (msg, reason) in enumerate([
                ("[laptop] Inactivity timeout (--ping-restart), restarting", "timeout"),
                ("Connection reset, restarting [-1]", "reset"),
                ("SIGTERM[soft,remote-exit] received, client-instance exiting", "left"),
                ("TLS Error: TLS handshake failed", "tls"),
                ("SIGUSR1[soft,something] received, client-instance restarting", "unknown")]):
            self.connect(t, "laptop", src)
            self.log(t + 100, "laptop/%s %s" % (src, msg))
            # the line that always follows must not count as a second drop
            self.log(t + 100, "laptop/%s SIGUSR1[soft,ping-restart] received, client-instance restarting" % src)
            t += 200
        self.collect(t)
        rows = self.show()
        self.assertEqual([s[3] for s in self.segs(rows, "laptop")], ["timeout", "reset", "left", "tls", "unknown"])
        d = self.dev(rows, "laptop")
        self.assertEqual((d["connects"], d["drops"], d["online"], d["inter"], d["live"]), (5, 5, 500, 3, 0))
        self.assertEqual(d["verdict"], "unstable")           # timeout, reset, tls, then back each time
        self.assertEqual(self.issues(rows, "laptop")["interrupted"], ["3"])

    def test_lines_from_a_real_server(self):
        """As OpenVPN 2.6.19 wrote them (addresses changed)."""
        self.collect()
        self.connect(T0 + 10, "laptop", "203.0.113.7:54562")
        # ordinary lines after connecting, full of words that also end connections
        for line in ("SENT CONTROL [laptop]: 'PUSH_REPLY,route-gateway 10.8.0.1,topology subnet,ping 10,ping-restart 120,explicit-exit-notify,peer-id 0' (status=1)",
                     "Timers: ping 10, ping-restart 240", "Protocol options: explicit-exit-notify 1, protocol-flags cc-exit tls-ekm dyn-tls-crypt",
                     "MULTI: Learn: 10.8.0.2 -> laptop/203.0.113.7:54562"):
            self.log(T0 + 11, "laptop/203.0.113.7:54562 " + line)
        self.log(T0 + 70, "laptop/203.0.113.7:54562 CC-EEN exit message received by peer")
        self.log(T0 + 70, "laptop/203.0.113.7:54562 Delayed exit in 5 seconds")
        self.log(T0 + 75, "laptop/203.0.113.7:54562 SIGTERM[soft,delayed-exit] received, client-instance exiting")
        self.connect(T0 + 100, "pixel", "203.0.113.8:44664")
        self.log(T0 + 160, "pixel/203.0.113.8:44664 Connection reset, restarting [0]")
        self.log(T0 + 160, "pixel/203.0.113.8:44664 SIGUSR1[soft,connection-reset] received, client-instance restarting")
        self.log(T0 + 200, "tls-crypt unwrap error: packet authentication failed")                # UDP: no client in front
        self.log(T0 + 200, "TLS Error: tls-crypt unwrapping failed from [AF_INET]192.0.2.5:60729")
        self.log(T0 + 201, "192.0.2.6:54170 tls-crypt unwrap error: packet authentication failed")   # TCP
        self.log(T0 + 201, "192.0.2.6:54170 TLS Error: tls-crypt unwrapping failed from [AF_INET]192.0.2.6:54170")
        self.log(T0 + 201, "192.0.2.6:54170 Fatal TLS error (check_tls_errors_co), restarting")
        self.log(T0 + 202, "192.0.2.7:57861 [UNDEF] Inactivity timeout (--ping-restart), restarting")
        self.log(T0 + 203, "192.0.2.8:41394 WARNING: Bad encapsulated packet length from peer (27253), which must be > 0")
        self.put("status", "TIME,x,%d\nCLIENT_LIST,UNDEF,192.0.2.9:36502,,,409,6145,x,%d,UNDEF,5,0,BF-CBC\n" % (T0 + 230, T0 + 220))
        self.collect(T0 + 240)
        rows = self.show()
        self.assertEqual([(s[1] - s[0], s[3]) for s in self.segs(rows, "laptop")], [(60, "left")])
        self.assertEqual([(s[1] - s[0], s[3]) for s in self.segs(rows, "pixel")], [(60, "closed")])
        self.assertEqual(self.issues(rows, "-")["strangers"], ["4"])
        self.assertNotIn("UNDEF", [r[1] for r in rows if r[0] == "DEV"])

    def test_ordinary_disconnects_are_not_faults(self):
        self.collect()
        for k in range(6):
            self.connect(T0 + 10 + k * 120, "laptop", "203.0.113.7:%d" % (5000 + k))
            self.log(T0 + 70 + k * 120, "laptop/203.0.113.7:%d Connection reset, restarting [0]" % (5000 + k))
        self.collect(T0 + 900)
        rows = self.show()
        self.assertEqual(self.dev(rows, "laptop")["verdict"], "good")
        self.assertEqual(self.issues(rows, "laptop"), {})

    def test_only_the_network_is_kept(self):
        self.collect()
        self.connect(T0 + 10, "laptop", "203.0.113.77:5000")
        self.log(T0 + 20, "198.51.100.99:333 TLS Error: TLS key negotiation failed to occur within 60 seconds (check your network connectivity)")
        self.handshakes["phone"] = (T0 + 30, "192.0.2.55:4000")
        self.collect(T0 + 60)
        self.log(T0 + 70, "laptop/203.0.113.77:5000 Connection reset, restarting [0]")
        self.collect(T0 + 120)
        for f in os.listdir(self.p("report")):
            if f.startswith("day-"):
                text = self.read("report", f)
                for ip in ("203.0.113.77", "198.51.100.99", "192.0.2.55"):
                    self.assertNotIn(ip, text)
                self.assertIn("203.0.113.0", text)
                self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.p("report"), f)).st_mode), 0o600)

    def test_second_port_counts(self):
        self.collect()
        self.connect(T0 + 10, "pixel", "203.0.113.7:5000", B)
        self.log(T0 + 70, "pixel/203.0.113.7:5000 Connection reset, restarting [0]", B)
        self.collect(T0 + 120)
        self.assertEqual(self.dev(self.show(), "pixel")["connects"], 1)

    def test_renegotiation_is_one_connection(self):
        self.collect()
        for k in range(3):
            self.connect(T0 + 10 + k * 3600, "laptop", "203.0.113.7:5000")
        self.collect(T0 + 3 * 3600)
        d = self.dev(self.show(), "laptop")
        self.assertEqual((d["connects"], d["drops"], d["live"]), (1, 0, 1))

    def test_replaced_and_shared_profile(self):
        self.collect()
        for k in range(6):
            self.connect(T0 + 10 + k * 60, "laptop", "203.0.113.7:%d" % (5000 + k) if k % 2 else "198.51.100.8:%d" % (6000 + k))
        self.collect(T0 + 400)
        rows = self.show()
        self.assertEqual([s[3] for s in self.segs(rows, "laptop")], ["replaced"] * 5 + ["open"])
        self.assertEqual(self.issues(rows, "laptop")["shared"], ["5"])
        self.assertEqual(self.dev(rows, "laptop")["nets"], 2)

    def test_float_keeps_the_connection(self):
        self.collect()
        self.connect(T0 + 10, "laptop", "203.0.113.7:5000")
        self.log(T0 + 100, "laptop/203.0.113.7:5000 peer 0 (laptop) floated from 203.0.113.7:5000 to [AF_INET]192.0.2.9:7000")
        self.log(T0 + 200, "laptop/192.0.2.9:7000 SIGTERM[soft,remote-exit] received, client-instance exiting")
        self.collect(T0 + 240)
        rows = self.show()
        self.assertEqual([(s[0], s[1], s[3]) for s in self.segs(rows, "laptop")], [(T0 + 10, T0 + 200, "left")])
        self.assertEqual(self.dev(rows, "laptop")["nets"], 2)

    def test_status_file_repairs_the_log(self):
        self.put("status", "TIME,x,%d\nCLIENT_LIST,laptop,203.0.113.7:5000,10.8.0.2,,1,1,x,%d,UNDEF,0,0\n" % (T0, T0 - 7200))
        self.collect()
        rows = self.show()
        self.assertEqual(self.dev(rows, "laptop")["live"], 1)
        self.assertEqual(self.segs(rows, "laptop")[0][0], T0 - 7200)
        self.put("status", "TIME,x,%d\n" % (T0 + 300))           # gone, with nothing in the log
        self.collect(T0 + 60 * 5)
        self.assertEqual(self.segs(self.show(), "laptop")[0][3], "unknown")
        self.put("status", "TIME,x,%d\nCLIENT_LIST,pixel,203.0.113.7:5001,10.8.0.2,,1,1,x,%d,UNDEF,0,0\n" % (T0 + 300, T0 + 200))
        self.collect(T0 + 3000)                                  # a stale file proves nothing
        self.assertEqual(self.dev(self.show(), "pixel")["live"], 0)

    def test_status_lag_does_not_reopen(self):
        self.collect()
        self.connect(T0 + 10, "laptop", "203.0.113.7:5000")
        self.collect(T0 + 30)
        self.log(T0 + 58, "laptop/203.0.113.7:5000 Connection reset, restarting [0]")
        self.put("status", "TIME,x,%d\nCLIENT_LIST,laptop,203.0.113.7:5000,10.8.0.2,,1,1,x,%d,UNDEF,0,0\n" % (T0 + 50, T0 + 10))
        self.collect(T0 + 60)
        self.assertEqual([s[3] for s in self.segs(self.show(), "laptop")], ["closed"])

    def test_new_connection_not_in_the_status_file_yet(self):
        self.collect()
        self.put("status", "TIME,x,%d\n" % (T0 + 30))
        self.connect(T0 + 40, "laptop", "203.0.113.7:5000")
        self.collect(T0 + 60)
        self.assertEqual(self.dev(self.show(), "laptop")["live"], 1)

    def test_names_in_certificates_nobody_signed(self):
        self.collect()
        for i in range(300):
            self.log(T0 + 5, "203.0.113.7:%d VERIFY ERROR: depth=0, error=certificate has expired: CN=r%d, serial=5" % (i + 1, i))
        self.log(T0 + 6, "203.0.113.7:2 VERIFY ERROR: depth=0, error=unable to get local issuer certificate: CN=laptop, serial=4")
        self.collect(T0 + 60)
        rows = self.show()
        self.assertEqual([r for r in rows if r[0] == "DEV" and r[1].startswith("r")], [])
        self.assertEqual([r for r in rows if r[0] == "ERR" and r[1] == "laptop"], [])

    def test_certificates(self):
        self.collect()
        self.log(T0 + 5, "203.0.113.7:1 VERIFY ERROR: depth=0, error=certificate has expired: CN=laptop, serial=5")
        self.log(T0 + 6, "203.0.113.7:2 VERIFY ERROR: depth=0, error=certificate revoked: CN=gone, serial=4")
        self.log(T0 + 7, "203.0.113.7:3 VERIFY ERROR: depth=0, error=CRL has expired: CN=pixel, serial=6")
        self.collect(T0 + 60)
        rows = self.show()
        self.assertEqual(self.dev(rows, "laptop")["verdict"], "problem")
        self.assertIn("expired", self.issues(rows, "laptop"))
        self.assertIn("revoked", self.issues(rows, "gone"))
        self.assertIn("crl", self.issues(rows, "-"))
        self.assertEqual(self.issues(rows, "pixel"), {})

    def test_handshakes_from_a_known_network(self):
        self.collect()
        self.connect(T0 + 5, "laptop", "203.0.113.7:5000")
        self.log(T0 + 65, "laptop/203.0.113.7:5000 Connection reset, restarting [0]")
        for k in range(4):
            self.log(T0 + 100 + k * 60, "203.0.113.%d:9%d TLS Error: TLS key negotiation failed to occur within 60 seconds" % (20 + k, k))
        self.log(T0 + 400, "192.0.2.1:99 TLS Error: tls-crypt unwrapping failed from [AF_INET]192.0.2.1:99")
        self.collect(T0 + 460)
        rows = self.show()
        self.assertEqual(self.issues(rows, "laptop")["handshake"], ["4"])
        self.assertEqual(self.issues(rows, "-")["strangers"], ["5"])
        self.assertEqual(self.issues(rows, "pixel"), {})

    def test_a_scan_stays_small(self):
        self.collect()
        for k in range(3000):
            self.log(T0 + 5, "%d.%d.0.1:99 TLS Error: tls-crypt unwrapping failed from [AF_INET]1.1.1.1:99" % (k // 250 + 1, k % 250))
        self.collect(T0 + 60)
        rows = self.show()
        self.assertEqual(self.issues(rows, "-")["strangers"], ["3000"])
        lines = sum(len(self.read("report", f).splitlines()) for f in os.listdir(self.p("report")) if f.startswith("day-"))
        self.assertLess(lines, 70)

    def test_hostile_names_and_text(self):
        self.collect()
        self.log(T0 + 5, "203.0.113.7:1 [../../etc/passwd] Peer Connection Initiated with [AF_INET]203.0.113.7:1")
        self.log(T0 + 5, "203.0.113.7:1 [a\tb\tc] Peer Connection Initiated with [AF_INET]203.0.113.7:1")
        self.log(T0 + 5, "203.0.113.7:1 VERIFY ERROR: depth=0, error=bad\tthing\nEND: CN=x" + "y" * 40)
        self.log(T0 + 5, [104, 105, 255])
        self.log(T0 + 5, None)
        self.collect(T0 + 60)
        rows = self.show()
        self.assertEqual(sorted(r[1] for r in rows if r[0] == "DEV"), ["laptop", "pixel"])

    # ------------------------------------------------------------ WireGuard

    def test_wireguard_session(self):
        self.collect()
        for m in range(1, 11):                                  # handshakes every 2 minutes for 10 minutes
            self.handshakes["phone"] = (T0 + (m // 2) * 120 + 5, "203.0.113.7:4000")
            self.collect(T0 + m * 60 + 10)
        for m in range(11, 20):
            self.collect(T0 + m * 60 + 10)
        rows = self.show()
        s = self.segs(rows, "phone")
        self.assertEqual(len(s), 1)
        self.assertEqual((s[0][1], s[0][3]), (T0 + 5 * 120 + 5 + 180, "quiet"))
        self.assertEqual(self.dev(rows, "phone")["verdict"], "good")

    def test_wireguard_gone_and_back_between_looks(self):
        self.handshakes["phone"] = (T0 - 100, "203.0.113.7:4000")
        self.collect()
        self.collect(T0 + 60)
        self.handshakes["phone"] = (T0 + 115, "203.0.113.7:4000")
        self.collect(T0 + 120)
        s = self.segs(self.show(), "phone")
        self.assertEqual([x[3] for x in s], ["quiet", "open"])
        self.assertEqual((s[0][1], s[1][0]), (T0 + 80, T0 + 115))

    def test_wireguard_roams(self):
        self.handshakes["phone"] = (T0 - 5, "203.0.113.7:4000")
        self.collect()
        self.handshakes["phone"] = (T0 + 50, "192.0.2.7:4000")
        self.collect(T0 + 60)
        d = self.dev(self.show(), "phone")
        self.assertEqual((d["drops"], d["nets"]), (0, 2))

    def test_wireguard_restart_is_the_servers(self):
        self.handshakes["phone"] = (T0 - 5, "203.0.113.7:4000")
        self.collect()
        self.handshakes["phone"] = (0, "(none)")
        self.svc(T0 + 20, "wg-quick@wg0.service", STOPPED)
        self.svc(T0 + 25, "wg-quick@wg0.service", STARTED)
        self.collect(T0 + 60)
        rows = self.show()
        self.assertEqual([s[3] for s in self.segs(rows, "phone")], ["server"])
        self.assertEqual([r for r in rows if r[0] == "SVC" and r[1] == "wireguard"], [["SVC", "wireguard", "1", "0", "5", "active"]])
        self.assertIn("server", self.issues(rows, "phone"))

    def test_wireguard_interface_down(self):
        self.handshakes["phone"] = (T0 - 5, "203.0.113.7:4000")
        self.collect()
        self.wg_up = False
        self.collect(T0 + 60)
        self.assertEqual([s[3] for s in self.segs(self.show(), "phone")], ["server"])

    # ------------------------------------------------------------ the server

    def test_service_stop_closes_openvpn(self):
        self.collect()
        self.connect(T0 + 5, "laptop", "203.0.113.7:5000")
        self.svc(T0 + 65, A, STOPPED)
        self.states[A] = "inactive"
        self.collect(T0 + 120)
        rows = self.show()
        self.assertEqual([s[3] for s in self.segs(rows, "laptop")], ["server"])
        self.assertEqual(self.issues(rows, "-")["svcdown"], ["openvpn", "inactive"])
        self.assertEqual(self.dev(rows, "laptop")["verdict"], "good")       # not the device's fault

    def test_reboot(self):
        self.handshakes["phone"] = (T0 - 5, "203.0.113.7:4000")
        self.connect(T0 - 50, "laptop", "203.0.113.7:5000")
        self.collect()
        self.put("boot", "boot-2"); self.put("stat", "btime %d\n" % (T0 + 200))
        self.handshakes["phone"] = (T0 + 260, "203.0.113.7:4000")
        self.connect(T0 + 250, "laptop", "203.0.113.7:5001")
        self.collect(T0 + 300)
        rows = self.show()
        self.assertEqual([s[3] for s in self.segs(rows, "laptop")], ["server", "open"])
        self.assertEqual([s[3] for s in self.segs(rows, "phone")], ["server", "open"])
        self.assertEqual(self.issues(rows, "-")["reboot"], [str(T0 + 200), "200"])
        self.assertNotIn("notrecording", self.issues(rows, "-"))

    def test_failure_seen_once(self):
        self.collect()
        self.svc(T0 + 10, A, FAILED); self.svc(T0 + 10, A, "d9b373ed55a64feb8242e02dbe79a49c")
        self.svc(T0 + 12, A, STARTED)
        self.collect(T0 + 60)
        rows = self.show()
        self.assertEqual([r for r in rows if r[0] == "SVC" and r[1] == "openvpn"], [["SVC", "openvpn", "1", "1", "2", "active"]])
        self.assertIn("svcfail", self.issues(rows, "-"))

    def test_ip_change_pause_and_memory(self):
        self.collect()
        self.put("endpoint", "198.51.100.25")
        self.log(T0 + 5, "laptop paused by hand", None, SYSLOG_IDENTIFIER="vpn-usage")
        self.log(T0 + 6, "laptop limit set: 1 GB a day, alerts only", None, SYSLOG_IDENTIFIER="vpn-usage")
        self.log(T0 + 7, "Out of memory: Killed process 77 (openvpn) total-vm:1kB", None, _TRANSPORT="kernel")
        self.collect(T0 + 60)
        rows = self.show()
        i = self.issues(rows, "-")
        self.assertIn("ran out of memory once; openvpn was stopped most.", self.tool("text")[1])
        self.assertEqual((i["ipchange"], i["oom"]), (["1"], ["1", "openvpn"]))
        self.assertEqual(self.dev(rows, "laptop")["verdict"], "paused")
        self.assertEqual(self.issues(rows, "laptop")["paused"], ["hand"])

    def test_nothing_new_is_read_twice(self):
        self.connect(T0 - 500, "laptop", "203.0.113.7:5000")
        self.log(T0 - 400, "laptop/203.0.113.7:5000 Connection reset, restarting [0]")
        for k in range(4):
            self.collect(T0 + k * 60)
        self.assertEqual(self.dev(self.show(), "laptop")["connects"], 1)

    def test_not_recording(self):
        self.assertIn("notrecording", self.issues(self.show(), "-"))
        self.collect()
        self.assertNotIn("notrecording", self.issues(self.show(), "-"))
        self.now = T0 + 3600
        self.assertEqual(self.issues(self.show(), "-")["notrecording"], ["3600"])

    def test_an_open_connection_stops_at_the_last_look(self):
        self.connect(T0 - 100, "laptop", "203.0.113.7:5000")
        self.collect()
        self.now = T0 + 7200
        self.assertEqual(self.segs(self.show(), "laptop")[0][1], T0 + 120)

    def test_old_days_go(self):
        self.collect()
        self.connect(T0 + 10, "laptop", "203.0.113.7:5000")
        self.collect(T0 + 60)
        self.collect(T0 + 9 * 86400)
        self.assertTrue(all(f >= "day-2025-12-02" for f in os.listdir(self.p("report")) if f.startswith("day-")))

    def test_clipped_to_the_window(self):
        self.connect(T0 - 50000, "laptop", "203.0.113.7:5000")
        self.collect()
        self.assertEqual(self.dev(self.show(1), "laptop")["online"], 3600)
        self.assertEqual(self.dev(self.show(1), "laptop")["connects"], 0)

    def test_forget(self):
        self.connect(T0 - 500, "laptop", "203.0.113.7:5000")
        self.connect(T0 - 500, "pixel", "203.0.113.8:5000")
        self.collect()
        self.assertEqual(self.tool("forget", "laptop")[0], 0)
        rows = self.show()
        self.assertEqual(self.segs(rows, "laptop"), [])
        self.assertEqual(len(self.segs(rows, "pixel")), 1)
        self.collect(T0 + 60)                                    # and it doesn't come back
        self.assertEqual(self.segs(self.show(), "laptop"), [])

    def loop(self, start, n, name="pixel", port=5000):
        """n connections of 25 s, 5 s apart"""
        for i in range(n):
            self.connect(start + i * 30, name, "203.0.113.8:%d" % (port + i))
            self.log(start + i * 30 + 25, "%s/203.0.113.8:%d Connection reset, restarting [0]" % (name, port + i))

    def test_stuck_reconnecting(self):
        self.loop(T0 - 20000, 60)
        self.connect(T0 - 18200, "pixel", "203.0.113.8:7000")        # and then it stayed
        self.connect(T0 - 9000, "laptop", "203.0.113.7:5000")        # from the same network, no trouble
        self.collect()
        rows = self.show()
        d = self.dev(rows, "pixel")
        self.assertEqual((d["verdict"], d["connects"], d["drops"]), ("problem", 61, 60))
        self.assertEqual(self.issues(rows, "pixel")["loop"], ["60", str(T0 - 18205), "1"])
        self.assertEqual([r[3:] for r in rows if r[0] == "SEG" and r[1] == "pixel"],
                         [[str(T0 - 20000), str(T0 - 18205), "loop", "203.0.113.0", "60"],
                          [str(T0 - 18200), str(T0), "open", "203.0.113.0", "1"]])
        self.assertEqual(self.dev(rows, "laptop")["verdict"], "good")
        self.assertNotIn("loop", self.issues(rows, "laptop"))
        self.assertIn("stuck reconnecting: 60 connections", self.tool("text", "pixel")[1])
        self.assertIn("kept reconnecting (60 times)", self.tool("text", "pixel")[1])

    def test_a_few_short_connections_are_not_a_loop(self):
        self.loop(T0 - 20000, 4)
        self.loop(T0 - 10000, 9, "laptop")
        self.collect()
        rows = self.show()
        self.assertEqual((self.dev(rows, "pixel")["verdict"], len(self.segs(rows, "pixel"))), ("good", 4))
        self.assertEqual((self.dev(rows, "laptop")["verdict"], len(self.segs(rows, "laptop"))), ("good", 1))

    def test_the_second_port_off_is_not_down(self):
        self.put("server-b.conf", "port 1194\n")
        self.svc(T0 - 5000, B, STARTED); self.svc(T0 - 4000, B, STOPPED); self.svc(T0 - 2000, B, STARTED)
        self.states[B] = "active"
        self.collect()
        self.assertEqual([r for r in self.show() if r[0] == "SVC" and r[1] == "openvpn"], [["SVC", "openvpn", "0", "0", "0", "active"]])
        self.svc(T0 + 10, A, STOPPED); self.svc(T0 + 20, B, STOPPED); self.svc(T0 + 50, A, STARTED); self.svc(T0 + 55, B, STARTED)
        self.collect(T0 + 60)
        self.assertEqual([r for r in self.show() if r[0] == "SVC" and r[1] == "openvpn"], [["SVC", "openvpn", "1", "0", "30", "active"]])

    def test_a_busy_log_takes_little_memory(self):
        # a real server: 100,000 lines a day. Read all at once they took 300 MB, on a server with 400
        pad = "VERIFY KU OK " + "x" * 120
        with open(self.p("journal"), "w") as f:
            for i in range(120000):
                t = T0 - 86000 + i // 2
                msg = "203.0.113.7:5000 [laptop] Peer Connection Initiated with [AF_INET]203.0.113.7:5000" if i == 5 else \
                    "laptop/203.0.113.7:5000 Connection reset, restarting [0]" if i == 119000 else "198.51.%d.9:5000 %s" % (i % 250, pad)
                f.write(json.dumps({"__REALTIME_TIMESTAMP": str(t * 1000000), "MESSAGE": msg, "_SYSTEMD_UNIT": A,
                                    "_CMDLINE": "y" * 600}) + "\n")
        code = "import resource, runpy, sys\nsys.argv = ['vpn-report', 'collect']\ntry:\n runpy.run_path(%r, run_name='__main__')\n" \
               "except SystemExit:\n pass\nprint(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss)" % TOOL
        r = subprocess.run([sys.executable, "-c", code], env=self.env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual(r.stderr.decode(), "")
        mb = int(r.stdout) / (1024 * 1024 if sys.platform == "darwin" else 1024)
        self.assertLess(mb, 60)
        self.assertEqual(self.segs(self.show(), "laptop"), [(T0 - 86000 + 2, T0 - 86000 + 59500, "openvpn", "closed", "203.0.113.0")])

    def test_a_backlog_is_read_over_several_runs(self):
        os.environ["VPN_REPORT_READ_LIMIT"] = "0"                # one line a run
        self.addCleanup(os.environ.pop, "VPN_REPORT_READ_LIMIT")
        self.connect(T0 - 5000, "laptop", "203.0.113.7:5000")
        self.log(T0 - 4000, "laptop/203.0.113.7:5000 Connection reset, restarting [0]")
        self.connect(T0 - 3000, "laptop", "203.0.113.7:6000")
        # who's on now isn't mixed into the old log
        self.put("status", "TIME,x,%d\nCLIENT_LIST,laptop,203.0.113.7:6000,10.8.0.2,,1,1,x,%d\n" % (T0, T0 - 3000))
        for i in range(5):
            self.collect(T0 + i)
        self.assertEqual([s[:2] for s in self.segs(self.show(), "laptop")][0], (T0 - 5000, T0 - 4000))
        self.assertEqual(len(self.segs(self.show(), "laptop")), 2)

    def test_a_lost_place_counts_nothing_twice(self):
        self.collect()
        before = self.read("report", "state.json")
        self.connect(T0 + 5, "laptop", "203.0.113.7:5000")
        self.log(T0 + 30, "laptop/203.0.113.7:5000 Connection reset, restarting [0]")
        self.collect(T0 + 60)
        self.put("report/state.json", before)                    # its save was lost (full disk, power cut)
        self.collect(T0 + 61)
        self.assertEqual(len(self.segs(self.show(), "laptop")), 1)

    def test_a_broken_state_file_starts_over(self):
        self.collect()
        for bad in ("null", "[]", "", "{"):
            self.put("report/state.json", bad)
            self.collect(self.now + 60)
            self.show()

    def test_a_container_killed_for_memory(self):
        self.collect()
        self.log(T0 + 7, "Memory cgroup out of memory: Killed process 77 (xray) total-vm:1kB", None, _TRANSPORT="kernel")
        self.collect(T0 + 60)
        self.assertEqual(self.issues(self.show(), "-")["oom"], ["1", "xray"])

    def test_forget_keeps_the_rest(self):
        self.connect(T0 - 500, "laptop", "203.0.113.7:5000"); self.connect(T0 - 400, "pixel", "203.0.113.8:5000")
        self.collect()
        self.assertEqual(self.tool("forget", "laptop")[0], 0)
        days = "".join(self.read("report", f) for f in os.listdir(self.p("report")) if f.startswith("day-"))
        self.assertIn("pixel", days); self.assertNotIn("laptop", days)

    def test_text_and_arguments(self):
        self.connect(T0 - 500, "laptop", "203.0.113.7:5000")
        self.log(T0 - 100, "laptop/203.0.113.7:5000 Connection reset, restarting [0]")
        self.collect()
        self.assertIn("laptop", self.tool("text")[1])
        self.assertIn("1 x closed", self.tool("text", "laptop")[1])
        self.assertEqual(self.tool("text", "nobody")[0], 66)
        for bad in (["show", "--hours", "0"], ["show", "--hours", "999"], ["show", "--hours"], ["nonsense"], []):
            r = subprocess.run([sys.executable, TOOL] + bad, env=self.env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(r.returncode, 64, bad)
        r = subprocess.run([sys.executable, TOOL, "text", "../x"], env=self.env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual(r.returncode, 64)

    # ------------------------------------------------------------ AmneziaWG and Reality

    def reality(self, at, **on):
        """A look with these on Reality: name -> address."""
        self.put("xray.json", '{"security": "reality", "tag": "vpnsync-api-in"}')
        self.put("online", json.dumps({n: {a: 5} for n, a in on.items()}))
        self.collect(at)

    def test_reality(self):
        for k in range(10):
            self.reality(T0 + k * 60, phone="203.0.113.9")
        self.assertEqual(self.segs(self.show(), "phone"), [(T0, T0 + 540, "reality", "open", "203.0.113.0")])
        self.reality(T0 + 600); self.reality(T0 + 660)                          # a moment without a connection is still it
        self.reality(T0 + 720, phone="198.51.100.4")                            # and from elsewhere it's the same device
        self.assertEqual(len(self.segs(self.show(), "phone")), 1)
        for k in range(13, 20):
            self.reality(T0 + k * 60)
        rows = self.show()
        self.assertEqual([s[2:4] + (s[1],) for s in self.segs(rows, "phone")], [("reality", "idle", T0 + 780)])
        d = self.dev(rows, "phone")
        self.assertEqual((d["verdict"], d["drops"], d["inter"], d["live"]), ("good", 0, 0, 0))

    def counted(self, at, *rows):
        """What vpn-usage counted just before."""
        self.put("last", "".join(r + "\n" for r in rows))
        os.utime(self.p("last"), (at, at))

    def asked(self):
        n = len(self.read("online.asked").splitlines()) if os.path.exists(self.p("online.asked")) else 0
        if n: os.remove(self.p("online.asked"))
        return n

    def test_reality_is_not_asked_while_nothing_moves(self):
        a = "reality:phone\tphone\t10\t20"
        self.counted(T0, a); self.reality(T0); self.assertEqual(self.asked(), 1)        # the first time, anyway
        for k in (1, 2, 3):
            self.counted(T0 + k * 60, a, "wg:x\tx\t%d\t1" % k); self.reality(T0 + k * 60)
        self.assertEqual(self.asked(), 0)
        t = T0 + 240                                                                  # data: it's on at once
        b = "reality:phone\tphone\t900\t20"
        self.counted(t, b); self.reality(t, phone="203.0.113.9"); self.assertGreater(self.asked(), 0)
        for k in range(1, 4):                                                         # and asked while it's on, data or not
            self.counted(t + k * 60, b); self.reality(t + k * 60, phone="203.0.113.9"); self.assertGreater(self.asked(), 0)
        self.assertEqual(self.segs(self.show(), "phone"), [(t, t + 180, "reality", "open", "203.0.113.0")])
        for k in range(4, 12):
            self.counted(t + k * 60, b); self.reality(t + k * 60)
        self.asked(); self.counted(t + 720, b); self.reality(t + 720); self.assertEqual(self.asked(), 0)
        self.assertEqual(self.segs(self.show(), "phone")[0][3], "idle")

    def test_reality_is_asked_when_nothing_is_counted(self):
        a = "reality:phone\tphone\t10\t20"
        self.counted(T0, a); self.reality(T0); self.asked()
        self.reality(T0 + 600); self.assertEqual(self.asked(), 1)                     # an old count says nothing
        self.counted(T0 + 660, a); self.reality(T0 + 660); self.assertEqual(self.asked(), 1)
        os.remove(self.p("last")); self.reality(T0 + 720); self.assertEqual(self.asked(), 1)

    def test_reality_is_asked_again_after_no_answer(self):
        a = "reality:phone\tphone\t10\t20"
        self.counted(T0, a); self.reality(T0)
        os.remove(self.p("online")); self.counted(T0 + 60, a + "0"); self.collect(T0 + 60); self.asked()
        self.counted(T0 + 120, a + "0"); self.reality(T0 + 120, phone="203.0.113.9")
        self.assertEqual(self.segs(self.show(), "phone")[0][0], T0 + 120)

    def test_reality_in_use_now_and_then_is_no_trouble(self):
        for k in range(120):
            self.reality(T0 + k * 60, **({"phone": "203.0.113.9"} if k % 6 == 0 else {}))
        rows = self.show()
        d = self.dev(rows, "phone")
        self.assertEqual((d["verdict"], d["drops"], d["inter"], self.issues(rows, "phone")), ("good", 0, 0, {}))
        self.assertGreater(d["connects"], 10)
        self.assertEqual([r[7] for r in self.nets() if r[0] == "NET"], ["few"])            # short ones: it can't be said to work

    def test_reality_network_works_after_a_long_one(self):
        for k in range(8):
            self.reality(T0 + k * 60, phone="203.0.113.9")
        self.assertEqual([r[1:4] + [r[7]] for r in self.nets() if r[0] == "NET"], [["203.0.113.0", "reality", "0", "works"]])

    def test_reality_that_cant_be_asked(self):
        self.reality(T0, phone="203.0.113.9")
        self.put("online", "null")
        self.collect(T0 + 60); self.assertEqual(self.segs(self.show(), "phone")[0][3], "open")
        self.collect(T0 + 300); self.assertEqual(self.segs(self.show(), "phone")[0][1:4], (T0 + 60, "reality", "server"))
        self.put("xray.json", '{"security": "reality"}')                        # one that doesn't count
        self.collect(T0 + 360); self.assertEqual(len(self.segs(self.show(), "phone")), 1)

    def test_reality_odd_answers(self):
        self.reality(T0, **{"../x": "203.0.113.9"})
        for text in ('{"a": "b"}', '{"phone": {"x": null}}', '{"phone": {"not an address": 5}}', '{"phone": []}'):
            self.put("online", text); self.collect(T0 + 60)
        self.assertNotIn("../x", self.read("report", "state.json"))

    def amnezia(self, hs, ep="203.0.113.9:4000", name="phone", rx=1):
        self.put("addons/amneziawg.conf", 'ID=amneziawg\nNAME="AmneziaWG"\nKIND=vpn\nUNITS="vpnsync-amneziawg.service"\n')
        os.makedirs(self.p("addons/amneziawg"), exist_ok=True)
        self.put("addons/amneziawg/config.json", json.dumps({"users": [{"name": name, "public": "K"}]}))
        self.put("awgdump", "PRIV\tPUB\t51821\t4\t40\t80\toff\nK\tPSK\t%s\t10.66.0.2/32\t%d\t%d\t1\t25\n" % (ep, hs, rx))

    def test_amneziawg_is_like_wireguard(self):
        self.handshakes = {"phone": (T0 - 10, "198.51.100.7:1")}
        self.amnezia(T0 - 5); self.collect(T0)
        self.assertEqual(sorted(s[2:] for s in self.segs(self.show(), "phone")), [("amneziawg", "open", "203.0.113.0"), ("wireguard", "open", "198.51.100.0")])
        self.handshakes = {"phone": (T0 + 590, "198.51.100.7:1")}; self.collect(T0 + 120); self.collect(T0 + 240)
        rows = self.show()
        self.assertEqual([s[1:4] for s in self.segs(rows, "phone") if s[2] == "amneziawg"], [(T0 - 5 + 180, "amneziawg", "quiet")])
        self.assertEqual([r[2] for r in rows if r[0] == "SEG" and r[5] == "open"], ["wireguard"])

    def test_amneziawg_cut_restart_and_removal(self):
        for k in range(4):
            self.amnezia(T0 + k * 600); self.collect(T0 + k * 600 + 1); self.collect(T0 + k * 600 + 300)
        self.assertEqual([r[2:5] + [r[7]] for r in self.nets() if r[0] == "NET"], [["amneziawg", "4", "4", "cuts"]])
        self.assertEqual(self.issues(self.show(), "phone")["cuts"], ["amneziawg", "203.0.113.0", "4", "4"])
        self.amnezia(T0 + 3000); self.collect(T0 + 3001); self.put("boot", "boot-2"); self.collect(T0 + 3060)
        self.assertEqual([s[3] for s in self.segs(self.show(), "phone")][-2:], ["server", "open"])
        os.unlink(self.p("addons/amneziawg.conf")); self.collect(T0 + 3120)
        self.assertEqual([s[3] for s in self.segs(self.show(), "phone")][-1], "server")

    def test_forget_reality_and_amneziawg(self):
        self.amnezia(T0); self.reality(T0 + 1, phone="203.0.113.9")
        self.assertEqual(self.tool("forget", "phone")[0], 0)
        self.assertNotIn("phone", self.read("report", "state.json"))

    # ------------------------------------------------------------ networks

    def events(self, *lines, partial=""):
        """Writes what collect would have recorded: each line is a tuple of fields."""
        os.makedirs(self.p("report"), exist_ok=True)
        with open(os.path.join(self.p("report"), time.strftime("day-%Y-%m-%d.tsv", time.gmtime(T0))), "a") as f:
            for l in lines:
                f.write("\t".join(str(x) for x in l) + "\n")
            f.write(partial)

    def nets(self, *args):
        code, out = self.tool("networks", *args)
        self.assertEqual(code, 0)
        rows = [l.split("\t") for l in out.splitlines()]
        self.assertEqual(rows[-1], ["END"])
        return rows[:-1]

    def cut(self, name, a, length, net, reason="quiet", vpn="wireguard"):
        self.events((a, "up", name, vpn, net), (a + length, "down", name, vpn, reason, a, net))

    def test_networks_wireguard_cuts(self):
        # a real server: a connection that lasted, then two of a single handshake each (3 minutes of silence)
        h = 7 * 3600
        self.cut("phone", T0 - h, 421, "203.0.113.0")
        self.cut("phone", T0 - h + 510, 180, "203.0.113.0")
        self.cut("phone", T0 - h + 1080, 180, "203.0.113.0")
        rows = self.nets()
        self.assertEqual(rows[0], ["NET", "203.0.113.0", "wireguard", "3", "2", str(421 + 360), str(T0 - h + 1260), "cuts"])
        self.assertEqual(rows[1], ["ISSUE", "phone", "warn", "cuts", "wireguard", "203.0.113.0", "2", "3"])
        self.assertEqual(self.nets("--at", "203.0.113.99")[0], ["HERE", "203.0.113.0"])

    def test_networks_what_is_not_a_cut(self):
        n = "198.51.100.0"
        self.cut("phone", T0 - 90000, 4000, n)                       # a phone going to sleep after a long session
        self.cut("phone", T0 - 80000, 100, n, "server")
        self.cut("phone", T0 - 70000, 100, n, "replaced", "openvpn")
        self.cut("phone", T0 - 60000, 100, n, "left", "wireguard")
        self.cut("phone", T0 - 50000, 301, n)                         # just over
        self.cut("laptop", T0 - 40000, 300, n)                        # exactly five minutes
        self.events((T0 - 300, "up", "tv", "wireguard", n))           # still open: not counted yet
        self.put("report/state.json", json.dumps({"last": T0, "wg": {"tv": {"on": True, "t": T0 - 300, "hs": T0 - 20, "net": n}}}))
        rows = self.nets()
        wg = [r for r in rows if r[:3] == ["NET", n, "wireguard"]][0]
        self.assertEqual(wg[3:5], ["5", "1"])                         # 5 ended, one cut
        self.assertEqual(wg[7], "works")
        self.assertEqual([r[7] for r in rows if r[2] == "openvpn"], ["works"])

    def test_networks_openvpn_timeouts_and_verdicts(self):
        for i in range(2):
            self.cut("laptop", T0 - 5000 + i * 1000, 200, "192.0.2.0", "timeout", "openvpn")
        self.assertEqual(self.nets()[0][3:], ["2", "2", "400", str(T0 - 5000 + 1000 + 200), "few"])
        self.cut("laptop", T0 - 3000, 3000, "192.0.2.0", "timeout", "openvpn")    # long: fine
        self.cut("laptop", T0 - 2000, 3000, "192.0.2.0", "left", "openvpn")
        self.assertEqual(self.nets()[0][7], "works")                              # 2 of 4 is under 60%
        self.cut("laptop", T0 - 100, 50, "192.0.2.0", "timeout", "openvpn")
        r = self.nets()[0]
        self.assertEqual((r[3], r[4], r[7]), ("5", "3", "cuts"))

    def test_networks_roaming_belongs_to_where_it_started(self):
        a, b = "203.0.113.0", "192.0.2.0"
        for i in range(3):
            t = T0 - 9000 + i * 1000
            self.events((t, "up", "phone", "wireguard", a), (t + 100, "roam", "phone", "wireguard", b),
                        (t + 180, "down", "phone", "wireguard", "quiet", t, b))
        rows = {r[1]: r for r in self.nets()}
        self.assertEqual(rows[a][3:5], ["3", "3"])
        self.assertEqual(rows[a][5], "300")                       # 100 s each, until the roam
        self.assertEqual(rows[b][3:6], ["0", "0", "240"])         # its time, no sessions
        self.assertEqual(rows[b][7], "works")

    def test_networks_paused_and_restarts_are_not_cuts(self):
        n = "203.0.113.0"
        for i, who in enumerate(("a1", "a2", "a3", "a4")):
            self.cut(who, T0 - 9000 + i * 1000, 180, n)
        self.events((T0 - 9000 - 5, "pause", "a1", "hand"), (T0 - 8000 + 100, "pause", "a2", "daily"),
                    (T0 - 8000 + 150, "resume", "a2", "period"))
        self.put("paused", "a3\tmanual\t%s\n" % time.strftime("%Y-%m-%d", time.gmtime(T0 - 86400)))
        self.assertEqual(self.nets()[0][3:5], ["4", "1"])
        self.cut("a5", T0 - 500, 180, n, "server")
        self.assertEqual(self.nets()[0][3:5], ["5", "1"])

    def test_networks_issue_for_a_device_on_a_cutting_network(self):
        n = "203.0.113.0"
        for i in range(4):
            self.cut("phone", T0 - 20000 + i * 1000, 180, n)
        self.cut("tv", T0 - 30000, 180, "192.0.2.0", "quiet")
        self.cut("tv", T0 - 20000, 4000, "192.0.2.0")
        rows = self.nets()
        self.assertEqual([r for r in rows if r[0] == "ISSUE"], [["ISSUE", "phone", "warn", "cuts", "wireguard", n, "4", "4"]])
        self.collect(T0 + 10)
        self.assertEqual(self.issues(self.show(), "phone")["cuts"], ["wireguard", n, "4", "4"])
        self.assertNotIn("cuts", self.issues(self.show(), "tv"))
        self.assertIn("cut", self.tool("text", "phone")[1])
        # a newer network that is fine: no issue
        self.cut("phone", T0 - 100, 3000, "192.0.2.0")
        self.assertEqual([r for r in self.nets() if r[0] == "ISSUE"], [])

    def test_networks_here(self):
        for ip, want in (("203.0.113.77", "203.0.113.0"), ("10.1.2.3", "-"), ("192.168.1.1", "-"), ("127.0.0.1", "-"), ("100.64.0.9", "-"),
                         ("nonsense", "-"), ("", "-"), ("2001:db8:1:2::5", "2001:db8:1::"), ("fe80::1", "-"), ("::ffff:203.0.113.9", "203.0.113.0")):
            self.assertEqual(self.nets("--at", ip)[0], ["HERE", want], ip)
        for bad in (["--at"], ["x"], ["--at", "1.2.3.4", "x"]):
            r = subprocess.run([sys.executable, TOOL, "networks"] + bad, env=self.env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(r.returncode, 64, bad)

    def test_networks_nothing_and_bounded_and_damaged(self):
        self.assertEqual(self.nets(), [])                         # no directory at all
        for i in range(90):
            self.cut("phone", T0 - 1000 - i, 100, "203.0.%d.0" % i, "left")
        self.events((T0 - 5, "up", "phone", "wireguard", "198.51.100.0"), partial="%d\tdown\tphone\twirega" % T0)   # half-written
        self.put("report/state.json", '{"last": 12, "wg": {"phone": {"on": tr')                                  # half-written
        rows = self.nets()
        self.assertEqual(len([r for r in rows if r[0] == "NET"]), 60)
        self.assertEqual(rows[0][1], "203.0.0.0")                 # newest first

    def test_networks_hostile_data(self):
        self.events((T0 - 300, "up", "x\ty", "wireguard", "1.2.3.0\tNET"), (T0 - 100, "down", "x", "wireguard", "quiet", T0 - 300, "bad net; $(x)"),
                    (T0 - 90, "up", "ok", "wireguard", ".*"), (T0 - 10, "down", "ok", "wireguard", "quiet", T0 - 90, ".*"))
        self.assertEqual(self.nets(), [])

    # ------------------------------------------------------------ moved

    def known(self, name):
        """The server has every VPN, and name has a profile on each (what a device that moved has to have)."""
        os.makedirs(self.p("report"), exist_ok=True)
        path = self.p("report/state.json")
        st = json.loads(self.read("report", "state.json")) if os.path.exists(path) else {}
        for k in ("wg", "awg", "reality"):
            st.setdefault(k, {}).setdefault(name, {"hs": 0, "on": False, "t": 0, "net": "-", "seen": 0})
        with open(path, "w") as f: json.dump(st, f)
        self.put("xray.json", '{"x": "reality"}')
        self.put("addons/amneziawg.conf", 'ID=amneziawg\nKIND=vpn\nUNITS="vpnsync-amneziawg.service"\n')
        idx = self.read("pki", "index.txt")
        if "/CN=%s\n" % name not in idx:
            self.put("pki/index.txt", idx + "V\t350101000000Z\t\t09\tunknown\t/CN=%s\n" % name)

    def used(self, name, vpn, days_ago, net="198.51.100.0", length=3000, reason="left"):
        """One connection of name over vpn, that many days (24-hour periods) before now, and 10 hours into it."""
        self.known(name)
        a = T0 - days_ago * 86400 - 10 * 3600
        self.events((a, "up", name, vpn, net), (a + length, "down", name, vpn, reason, a, net))

    def moved(self, name="phone", **more):
        rows = self.show(**more)
        return self.issues(rows, name).get("moved")

    def test_moved_to_another_vpn(self):
        for k in (2, 3, 4, 6):
            self.used("phone", "wireguard", k)
        self.used("phone", "reality", 0, "203.0.113.0")
        day = time.strftime("%Y-%m-%d", time.localtime(T0 - 2 * 86400 - 10 * 3600 + 3000))
        self.assertEqual(self.moved(), ["wireguard", "reality", day])
        rows = self.show()
        self.assertEqual([r for r in rows if r[0] == "ISSUE" and r[1] == "phone"], [["ISSUE", "phone", "warn", "moved", "wireguard", "reality", day]])
        self.assertEqual(self.dev(rows, "phone")["verdict"], "good")
        # the same wherever the report's window ends: it looks at the 7 days kept
        self.assertEqual(self.moved(hours=1), ["wireguard", "reality", day])
        self.assertEqual(self.moved(hours=168), ["wireguard", "reality", day])
        out = self.tool("text", "phone")[1]
        self.assertIn("It moved from WireGuard to Reality on %s: WireGuard may be blocked where it is now." % day, out)
        self.assertNotIn("moved", self.tool("text")[1])

    def test_moved_needs_three_days_and_a_gap(self):
        for k in (2, 5):
            self.used("phone", "wireguard", k)
        self.used("phone", "reality", 0)
        self.assertIsNone(self.moved())                              # two days aren't a habit
        self.used("phone", "wireguard", 3)
        self.assertEqual(self.moved()[:2], ["wireguard", "reality"])
        self.used("phone", "wireguard", 0, length=600)               # back on it in the last 24 hours
        self.assertIsNone(self.moved())

    def test_moved_not_without_another_vpn_or_for_days_off(self):
        for k in (1, 2, 3):
            self.used("phone", "wireguard", k)
        self.assertIsNone(self.moved())                              # it just isn't connected: it may be off
        self.used("phone", "openvpn", 0)
        self.assertEqual(self.moved()[:2], ["wireguard", "openvpn"])
        # a day counts once however many connections it has, and the 7th day isn't one of the six
        for n in range(5):
            self.used("tv", "wireguard", 2, length=100 + n)
        self.used("tv", "wireguard", 7); self.used("tv", "reality", 0)
        self.assertIsNone(self.moved("tv"))

    def test_moved_not_when_the_owner_explains_it(self):
        def gone(change, why, who="phone"):
            self.tearDown(); self.setUp()
            for k in (2, 3, 4):
                self.used("phone", "wireguard", k)
            self.used("phone", "reality", 0)
            self.assertEqual(self.moved()[:2], ["wireguard", "reality"], why)
            change()
            self.assertIsNone(self.moved(), why)
        # taken out (its records stay)
        gone(lambda: os.unlink(self.p("wg0.conf")), "WireGuard uninstalled")
        # the device has no profile on it any more
        gone(lambda: self.put("report/state.json", json.dumps({"awg": {"phone": {}}, "reality": {"phone": {}}, "wg": {}})), "profile removed")
        # a port or a site changed by a tool: the mark it leaves
        gone(lambda: self.put("report/changed.tsv", "%d\twireguard\n" % (T0 - 3600)), "port changed")
        # ... which is forgotten after two days
        self.tearDown(); self.setUp()
        for k in (2, 3, 4):
            self.used("phone", "wireguard", k)
        self.used("phone", "reality", 0); self.put("report/changed.tsv", "%d\twireguard\n%d\treality\n" % (T0 - 3 * 86400, T0 - 3600))
        self.assertEqual(self.moved()[:2], ["wireguard", "reality"])        # (the move is to Reality: only the VPN left counts)
        # its service stopped, or failed, in the last 24 hours
        gone(lambda: self.events((T0 - 5 * 3600, "svc", "wireguard", "stop", "wg-quick@wg0.service")), "service stopped")
        gone(lambda: self.events((T0 - 5 * 3600, "svc", "wireguard", "fail", "wg-quick@wg0.service")), "service failed")
        # ... and isn't running now
        gone(lambda: self.put("report/state.json", json.dumps({"wg": {"phone": {}}, "awg": {"phone": {}}, "reality": {"phone": {}}, "svc": {"wg-quick@wg0.service": "failed"}})), "not running")

    def test_the_tools_leave_the_mark(self):
        # (server/bin: the ones that change a VPN call report_mark; a container test runs them for real)
        import re
        for tool, n in (("vpn-reality", 3), ("vpn-set-port", 1), ("vpn-addon", 2)):
            src = open(os.path.join(os.path.dirname(TOOL), tool)).read()
            self.assertGreaterEqual(len(re.findall(r"report_mark", src)), n, tool)

    def test_moved_one_per_device_the_most_used(self):
        for k in (2, 3, 4):
            self.used("phone", "openvpn", k)
        for k in (2, 3, 4, 5):
            self.used("phone", "amneziawg", k)
        self.used("phone", "reality", 0, length=100); self.used("phone", "wireguard", 0, length=2000)
        rows = self.show()
        self.assertEqual([r[3:6] for r in rows if r[0] == "ISSUE" and r[1] == "phone" and r[3] == "moved"], [["moved", "amneziawg", "wireguard"]])

    def test_moved_counts_a_connection_that_is_open(self):
        for k in (2, 3, 4):
            self.used("phone", "reality", k)
        self.handshakes = {"phone": (T0 - 10, "198.51.100.7:1")}
        self.collect(T0 - 1)
        self.assertEqual(self.moved()[:2], ["reality", "wireguard"])

    # ------------------------------------------------------------ places at once

    HOME, AWAY, FAR = "203.0.113.7", "198.51.100.8", "192.0.2.9"

    def places(self, name="phone"):
        """(how many places, their networks, how many of them on a VPN that stays connected while paused)."""
        for l in self.read("report", "places.tsv").splitlines():
            f = l.split("\t")
            if f[:2] == ["DEV", name]:
                return int(f[2]), f[3], int(f[4])

    def begin(self):
        """The look before the first: every device is there and has sent nothing yet."""
        for n in ("phone", "tv"):
            self.handshakes[n] = (0, "(none)")
        self.collect(T0 - 60)

    def on_wg(self, k, addr, name="phone", sent=1000, port=4000):
        """Minute k: the device's WireGuard endpoint is there, and it sent something since the last look."""
        at = T0 + k * 60
        self.rx[name] = self.rx.get(name, 1) + sent
        self.handshakes[name] = (at - 5, "%s:%d" % (addr, port))
        self.collect(at)

    def on_reality(self, k, ips, name="phone"):
        """Minute k: Xray's list for the device, address -> when a connection from it last began."""
        self.put("xray.json", '{"security": "reality", "tag": "vpnsync-api-in"}')
        self.put("online", json.dumps({name: ips}))
        self.collect(T0 + k * 60)

    def test_places_one_that_moves_is_one(self):
        self.begin()
        for k in range(36):
            self.on_wg(k, (self.HOME, self.AWAY, self.FAR)[k // 12])
            self.assertEqual(self.places()[0], 1, k)
        self.assertEqual(self.places(), (1, "-", 1))
        self.assertNotIn("places", self.issues(self.show(), "phone"))

    def test_places_out_and_back_home_is_one(self):
        self.begin()
        for k in range(40):
            self.on_wg(k, self.AWAY if 12 <= k < 20 else self.HOME)
            self.assertEqual(self.places()[0], 1, k)

    def test_places_dual_stack_is_one(self):
        for k in range(25):
            t = T0 + k * 60
            self.on_reality(k, {self.HOME: t - 3, "2001:db8:1:2::5": t - 4})
        self.assertEqual(self.places(), (1, "-", 0))

    def test_places_the_same_16_is_one(self):
        self.begin()
        for k in range(25):
            self.on_wg(k, "203.0.%d.7" % (k % 5))
        self.assertEqual(self.places()[0], 1)

    def test_places_the_same_32_is_one_and_another_is_two(self):
        for k in range(25):
            t = T0 + k * 60
            self.on_reality(k, {"2001:db8:%x::5" % (k % 3 + 1): t - 3, "2001:db8:9::5": t - 4})
        self.assertEqual(self.places()[0], 1)
        for k in range(25, 50):
            t = T0 + k * 60
            self.on_reality(k, {"2001:db8:1::5": t - 3, "2001:db9:9::5": t - 4, self.HOME: t - 5})
        self.assertEqual(self.places(), (2, "2001:db8:1::,2001:db9:9::", 0))          # (the larger of IPv4's and IPv6's)

    def test_places_a_flipping_wireguard_endpoint_is_two(self):
        self.begin()
        got = []
        for k in range(20):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
            got.append(self.places()[0])
        # each return is a mark (HOME's from minute 2): 5 of them 10 minutes apart, for both, is minute 13
        self.assertEqual(got.index(2), 13)
        self.assertEqual(self.places(), (2, "198.51.100.0,203.0.113.0", 2))
        self.assertEqual(self.issues(self.show(), "phone")["places"], ["2"])
        self.assertIn("In use from up to 2 places at once.", self.tool("text", "phone")[1])

    def test_places_go_down_again(self):
        self.begin()
        for k in range(20):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        got = []
        for k in range(20, 45):
            self.on_wg(k, self.HOME)
            got.append(self.places()[0])
        self.assertEqual(got[:10], [2] * 10); self.assertEqual(got[-1], 1)
        self.assertLess(got.index(1), 22)          # (its last mark is over after 10 minutes, and it shows the highest of 10 looks)

    def test_places_an_endpoint_that_sends_nothing_proves_nothing(self):
        self.begin()
        for k in range(25):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME, sent=0)
        self.assertIsNone(self.places())

    def test_places_amneziawg_too(self):
        for k in range(20):
            self.amnezia(T0 + k * 60 - 5, (self.AWAY if k % 2 else self.HOME) + ":4000", rx=k + 1); self.collect(T0 + k * 60)
        self.assertEqual(self.places(), (2, "198.51.100.0,203.0.113.0", 2))

    def test_places_openvpn_swaps_are_two(self):
        self.begin()
        for k in range(20):
            self.connect(T0 + k * 60 - 30, "laptop", (self.AWAY if k % 2 else self.HOME) + ":%d" % (5000 + k))
            self.collect(T0 + k * 60)
        self.assertEqual(self.places("laptop"), (2, "198.51.100.0,203.0.113.0", 2))
        i = self.issues(self.show(), "laptop")
        self.assertEqual(i["places"], ["2"]); self.assertNotIn("shared", i)          # (the same thing, said better)

    def test_places_openvpn_status_counts_while_it_grows(self):
        def status(at, rx, src):
            self.put("status", "TIME,x,%d\nCLIENT_LIST,laptop,%s:5000,10.8.0.2,,%d,1,x,%d,UNDEF,0,0\n" % (at, src, rx, T0 - 7200))
        for k in range(20):
            at = T0 + k * 60
            status(at, 5, self.HOME); self.collect(at)
        self.assertIsNone(self.places("laptop"))
        for k in range(20, 25):
            at = T0 + k * 60
            status(at, 5 + k, self.HOME); self.collect(at)
        self.assertEqual(self.places("laptop"), (1, "-", 1))

    def test_places_an_old_log_isnt_now(self):
        for k in range(200):                          # yesterday's connections, read at the first look
            self.connect(T0 - 40000 + k * 60, "laptop", (self.AWAY if k % 2 else self.HOME) + ":%d" % (5000 + k))
        self.collect()
        self.assertIsNone(self.places("laptop"))

    def test_places_two_reality_addresses_are_two(self):
        got = []
        for k in range(15):
            t = T0 + k * 60
            self.on_reality(k, {self.HOME: t - 3, self.AWAY: t - 20})
            got.append(self.places()[0])
        self.assertEqual(got.index(2), 10)          # (5 marks, 10 minutes from the first to the last)
        self.assertEqual(self.places(), (2, "198.51.100.0,203.0.113.0", 0))

    def test_places_old_reality_addresses_are_ignored(self):
        for k in range(25):
            t = T0 + k * 60
            self.on_reality(k, {self.HOME: t - 3, self.AWAY: T0 - 3, self.FAR: t - 91})          # (one lingers from long ago, one is over 90 s back)
        self.assertEqual(self.places()[0], 1)
        self.assertNotIn("192.0.2.0", self.read("report", "places.json"))

    def test_places_the_sing_box_add_ons_count_when_their_counter_runs(self):
        """What vpnsync-count wrote down: the networks new connections of each device came from, and when."""
        os.mkdir(self.p("addons/hysteria2")); self.put("addons/hysteria2/config.json", json.dumps({"inbounds": [{"users": [{"name": "phone"}, {"name": "../x"}]}]}))
        def look(k, **nets):
            self.put("usage/sb-hysteria2.json", json.dumps({"mark": "m", "users": {}, "places": dict(nets, gone={"192.0.2.0": T0 + k * 60}, **{"../x": {"192.0.2.0": T0 + k * 60}})}))
            self.collect(T0 + k * 60)
        for k in range(15):
            look(k, phone={"203.0.113.0": T0 + k * 60 - 20, "198.51.100.0": T0 + k * 60 - 50})
        self.assertEqual(self.places(), (2, "198.51.100.0,203.0.113.0", 0))
        self.assertIsNone(self.places("gone")); self.assertNotIn("../x", self.read("report", "places.json"))          # (removed: its counts are still there)
        for k in range(15, 40):          # one of them hasn't come back since
            look(k, phone={"203.0.113.0": T0 + k * 60 - 20, "198.51.100.0": T0 + 14 * 60 - 50})
        self.assertEqual(self.places()[0], 1)
        for bad in ("", "[]", '{"places": 5}', '{"places": {"phone": 5}}', '{"places": {"phone": {"203.0.113.0": "x"}}}', '{"mark": "an older counter"}'):
            self.put("usage/sb-hysteria2.json", bad); self.collect(self.now + 60)

    def test_places_no_answer_is_never_two(self):
        self.begin()
        for k in range(9):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        self.wg_up = False
        for k in range(9, 30):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
            self.assertEqual((self.places() or (0,))[0] < 2, True, k)
        for k in range(30, 32):
            self.on_reality(k, {self.HOME: T0 + k * 60})
        self.put("online", "null")
        for k in range(32, 50):
            self.collect(T0 + k * 60)
            self.assertLess((self.places() or (0,))[0], 2)

    def test_places_a_device_that_comes_through_another_server_is_left_out(self):
        self.put("second.tsv", "phone\tosaka\t198.51.100.8\t51820\t1\n")
        self.begin()
        for k in range(20):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        self.assertIsNone(self.places())

    def test_places_a_clock_that_jumps_back_empties_them(self):
        self.begin()
        for k in range(20):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        self.collect(T0 - 86400)
        self.assertEqual(self.read("report", "places.tsv"), "AT\t%d\n" % (T0 - 86400))
        self.assertNotIn("203.0.113", self.read("report", "places.json"))

    def test_places_survive_a_restart_but_not_a_long_silence(self):
        self.begin()
        for k in range(12):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        self.put("boot", "boot-2"); self.rx.clear()
        for k in range(12, 16):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        self.assertEqual(self.places()[0], 2)
        self.collect(T0 + 3600)
        self.assertIsNone(self.places())

    def test_places_on_a_full_disk_the_old_files_stay(self):
        import resource
        self.begin()
        for k in range(16):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        was = self.read("report", "places.tsv"), self.read("report", "places.json")
        self.now += 60; self.rx["phone"] += 5
        self.put("wgdump", self.read("wgdump").replace("\t%d\t1\t25" % (self.rx["phone"] - 5), "\t%d\t1\t25" % self.rx["phone"]))
        subprocess.run([sys.executable, TOOL, "collect"], env=self.env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_FSIZE, (0, resource.RLIM_INFINITY)))
        self.assertEqual((self.read("report", "places.tsv"), self.read("report", "places.json")), was)

    def test_places_a_broken_file_starts_over(self):
        self.collect()
        for bad in ("null", "[]", "{", '{"last": "x"}', '{"last": 1, "seen": {"phone": [[1, 2]]}}', '{"last": 1, "seen": {"phone": 5}}', '{"last": 1, "looks": 7, "people": []}'):
            self.put("report/places.json", bad)
            self.on_wg((self.now - T0) // 60 + 1, self.HOME)
            self.assertEqual(self.read("report", "places.tsv").splitlines()[0], "AT\t%d" % self.now, bad)

    def person(self, who="Ann"):
        for l in self.read("report", "places.tsv").splitlines():
            f = l.split("\t")
            if f[:2] == ["PERSON", who]:
                return int(f[2]), int(f[3])

    def test_places_a_persons_devices(self):
        self.put("usage/people.tsv", "phone\tAnn\ntv\tAnn\nlaptop\tBob\n")
        self.begin()
        def look(k, *names):
            for n in names:
                self.rx[n] = self.rx.get(n, 1) + 10
                self.handshakes[n] = (T0 + k * 60 - 5, self.HOME + ":4000")
            self.collect(T0 + k * 60)
        for k in range(9):
            look(k, "phone", "tv")
            self.assertEqual(self.person()[0], 0, k)          # (not yet 10 looks in a row; the first one was empty)
        look(9, "phone", "tv")
        self.assertEqual(self.person(), (2, 2)); self.assertIsNone(self.person("Bob"))
        look(10, "phone"); look(11, "phone"); self.assertEqual(self.person(), (2, 2))          # (in one of the last three looks)
        look(12, "phone"); self.assertEqual(self.person(), (1, 2))          # one look with fewer: not over any more. What stays is the highest
        for k in range(13, 22): look(k, "phone")
        self.assertEqual(self.person(), (1, 1))

    def test_places_a_persons_device_thats_paused_already_isnt_counted(self):
        """It has no internet, though WireGuard stays connected and its data keeps growing. The person's own pause for
        places is different: those count on, or it would be lifted while they are all still connected."""
        self.put("usage/people.tsv", "phone\tAnn\ntv\tAnn\n")
        self.begin()
        k = 0
        for paused, want in (("", 2), ("tv\thours\t2026-01-20\n", 1), ("tv\tmanual\t2026-01-20\n", 1), ("tv\tdaily\t2026-01-20\tAnn\n", 1),
                             ("tv\texpired\t2026-01-20\n", 1), ("tv\tplaces\t2026-01-20\n", 1), ("tv\tplaces\t2026-01-20\tAnn\n", 2),
                             ("tv\tplaces\t2026-01-20\tAnn\nphone\tplaces\t2026-01-20\tAnn\n", 2)):
            self.put("paused", paused)
            for _ in range(10):
                for n in ("phone", "tv"):
                    self.rx[n] = self.rx.get(n, 1) + 10
                    self.handshakes[n] = (T0 + k * 60 - 5, self.HOME + ":4000")
                self.collect(T0 + k * 60); k += 1
            self.assertEqual(self.person(), (want, want), paused)

    def test_places_a_persons_device_outside_its_hours_doesnt_keep_the_others_paused(self):
        """The TV stays connected and counts for nothing, before the pause, during it and after one of the others is turned off."""
        names = ["tv", "a", "b", "c"]
        self.put("wg0.conf", "".join("# BEGIN_PEER %s\n[Peer]\nPublicKey = KEY-%s\nAllowedIPs = 10.7.0.2/32\n# END_PEER %s\n" % (n, n, n) for n in names))
        self.put("usage/people.tsv", "".join(n + "\tAnn\n" for n in names)); self.put("paused", "tv\thours\t2026-01-20\n")
        self.begin()
        def looks(first, count, on):
            for k in range(first, first + count):
                for n in on:
                    self.rx[n] = self.rx.get(n, 1) + 10; self.handshakes[n] = (T0 + k * 60 - 5, self.HOME + ":4000")
                self.collect(T0 + k * 60)
        looks(0, 12, names); self.assertEqual(self.person(), (3, 3))
        self.put("paused", "tv\thours\t2026-01-20\n" + "".join(n + "\tplaces\t2026-01-20\tAnn\n" for n in names[1:]))
        looks(12, 5, names); self.assertEqual(self.person(), (3, 3))
        looks(17, 13, names[:3]); self.assertEqual(self.person(), (2, 2))
        self.put("paused", ""); looks(30, 10, names[:3]); self.assertEqual(self.person(), (3, 3))          # (its hours began)

    def test_places_a_device_seen_from_thousands_of_networks_keeps_64(self):
        t = T0
        ips = {"%d.%d.%d.9" % (11 + i // 2500, i // 50 % 50, i % 50): t - 3 for i in range(3000)}
        began = time.time()
        self.on_reality(0, ips)
        self.assertLess(time.time() - began, 20)
        self.assertEqual(len(json.loads(self.read("report", "places.json"))["seen"]["phone"]), 64)
        self.on_reality(1, {a: t + 57 for a in ips})          # (64 of each look)
        self.assertEqual(len(json.loads(self.read("report", "places.json"))["seen"]["phone"]), 128)

    def test_places_a_person_whose_device_is_in_two_places(self):
        self.put("usage/people.tsv", "phone\tAnn\ntv\tAnn\n")
        self.begin()
        for k in range(30):
            self.rx["tv"] = self.rx.get("tv", 1) + 10; self.handshakes["tv"] = (T0 + k * 60 - 5, self.HOME + ":1")
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        self.assertEqual(self.person(), (3, 3))
        self.collect(T0 + 30 * 60 + 600)          # a gap: 10 looks in a row begin again
        self.assertIn(self.person(), (None, (0, 0)))

    def test_places_only_networks_are_kept(self):
        self.begin()
        for k in range(20):
            t = T0 + k * 60
            self.connect(t - 30, "laptop", (self.AWAY if k % 2 else self.HOME) + ":%d" % (5000 + k))
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        for k in range(20, 40):
            self.on_reality(k, {self.HOME: T0 + k * 60, "2001:db8:1:2::5": T0 + k * 60})
        for f in os.listdir(self.p("report")):
            if f.startswith("places") or f.startswith("day-"):
                text = self.read("report", f)
                for a in (self.HOME, self.AWAY, "2001:db8:1:2"):
                    self.assertNotIn(a, text, f)
                self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.p("report"), f)).st_mode), 0o600)

    def test_places_forgotten_with_the_device(self):
        self.put("usage/people.tsv", "phone\tAnn\ntv\tAnn\n")
        self.begin()
        for k in range(20):
            self.rx["tv"] = self.rx.get("tv", 1) + 10; self.handshakes["tv"] = (T0 + k * 60 - 5, self.HOME + ":1")
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        at = self.read("report", "places.tsv").splitlines()[0]
        self.put("usage/people.tsv", "tv\tBob\n")          # (vpn-usage forgets it first)
        self.now += 20
        self.assertEqual(self.tool("forget", "phone")[0], 0)
        self.assertIsNone(self.places()); self.assertEqual(self.places("tv")[0], 1)
        for f in ("places.tsv", "places.json"):
            self.assertNotIn("phone", self.read("report", f)); self.assertNotIn("Ann", self.read("report", f))
        self.assertEqual(self.read("report", "places.tsv").splitlines()[0], at)
        self.assertNotIn("places", self.issues(self.show(), "phone"))

    def test_places_in_the_report_are_the_most_in_its_time(self):
        self.known("phone"); self.known("tv")
        self.events((T0 - 30 * 3600, "places", "phone", 5), (T0 - 20 * 3600, "places", "phone", 3), (T0 - 600, "places", "phone", 2), (T0 - 60, "places", "tv", "x"))
        rows = self.show()
        self.assertEqual(self.issues(rows, "phone")["places"], ["3"]); self.assertNotIn("places", self.issues(rows, "tv"))
        self.assertEqual(self.issues(self.show(1), "phone")["places"], ["2"]); self.assertEqual(self.issues(self.show(48), "phone")["places"], ["5"])

    def test_places_are_noted_once_an_hour(self):
        self.begin()
        for k in range(90):
            self.on_wg(k, self.AWAY if k % 2 else self.HOME)
        lines = [l for f in os.listdir(self.p("report")) if f.startswith("day-") for l in self.read("report", f).splitlines() if "\tplaces\t" in l]
        self.assertEqual([l.split("\t")[1:] for l in lines], [["places", "phone", "2"]] * 2)

    def test_a_pause_for_places(self):
        self.collect()
        self.log(T0 + 5, "laptop paused: places (3 at once, 2 allowed)", None, SYSLOG_IDENTIFIER="vpn-usage")
        self.collect(T0 + 60)
        rows = self.show()
        self.assertEqual(self.issues(rows, "laptop")["paused"], ["places"]); self.assertEqual(self.dev(rows, "laptop")["verdict"], "paused")
        self.assertIn("It was paused (in use from too many places).", self.tool("text", "laptop")[1])
        self.log(T0 + 65, "laptop has internet again: its pause for places is over", None, SYSLOG_IDENTIFIER="vpn-usage")
        self.collect(T0 + 120); self.assertNotEqual(self.dev(self.show(), "laptop")["verdict"], "paused")

    def test_a_pause_with_the_persons_devices(self):
        """That device may have been in one place all along: too many devices were in use."""
        self.collect()
        self.log(T0 + 5, "laptop paused: places (3 at once by the devices of Ann (at once), 2 allowed)", None, SYSLOG_IDENTIFIER="vpn-usage")
        self.log(T0 + 6, "pixel paused: places (3 at once, 2 allowed)", None, SYSLOG_IDENTIFIER="vpn-usage")
        self.collect(T0 + 60)
        rows = self.show()
        self.assertEqual(self.issues(rows, "laptop")["paused"], ["devices"]); self.assertEqual(self.dev(rows, "laptop")["verdict"], "paused"); self.assertEqual(self.issues(rows, "pixel")["paused"], ["places"])
        self.assertIn("It was paused (too many devices of its person in use at once).", self.tool("text", "laptop")[1])


if __name__ == "__main__":
    unittest.main()
