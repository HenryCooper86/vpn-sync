#!/usr/bin/env python3
"""Tests for the vpn-sync command: python3 tests/test_cli.py

Runs it under /bin/bash with a made-up home and stand-ins for ssh, aws, security and curl, so no
server, key or account is touched. VPNSYNC_CLI=/path/to/vpn-sync tests another copy.
"""
import bisect, ipaddress, json, os, random, re, shutil, subprocess, tempfile, time, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CLI = os.environ.get("VPNSYNC_CLI", os.path.join(HERE, "..", "vpn-sync"))
FAKE = tempfile.mkdtemp(prefix="vpnsync-fake.")       # written once: macOS checks each new program

SSH = r'''#!/usr/bin/env python3
import json, os, re, sys
d = os.environ["FAKE"]; a = sys.argv[1:]; i = 0; opts = []
while i < len(a) and a[i].startswith("-"):
    opts.append(a[i + 1]); i += 2
target, cmd = a[i], " ".join(a[i + 1:])
if cmd.endswith("vpn-notify set"): open(d + "/stdin", "w").write(sys.stdin.read())
if cmd.endswith("vpn-backup restore"): open(d + "/restored", "wb").write(sys.stdin.buffer.read())
if "tar xzf - -C /tmp/vpn-sync-bundle" in cmd: sys.stdin.buffer.read()
with open(d + "/ssh.log", "a") as f: f.write(json.dumps([target, opts, cmd]) + "\n")
if os.path.exists(d + "/blocked"):       # "address:port" a line that no answer comes from; a jump server's counts too
    blocked, proxy = open(d + "/blocked").read().split(), [o for o in opts if o.startswith("ProxyCommand=")]
    if proxy: way = re.search(r"@(\S+)$", proxy[0]).group(1) + ":" + re.search(r" -p (\d+) ", proxy[0]).group(1)
    else: way = target.split("@")[-1] + ":" + a[a.index("-p") + 1]
    if way in blocked: sys.exit(255)
for rule in json.load(open(d + "/ssh.json")):
    pat, rc, out = rule[:3]
    if re.search(pat, target + " " + cmd):
        if len(rule) > 3:                # once: later calls go on to the next rule
            mark = d + "/once-" + re.sub(r"\W", "", pat)
            if os.path.exists(mark): continue
            open(mark, "w").close()
        if out.startswith("@"): sys.stdout.buffer.write(open(out[1:], "rb").read())
        else: sys.stdout.write(out)
        sys.exit(rc)
sys.exit(0)
'''
AWS = r'''#!/usr/bin/env python3
import json, os, sys
d = os.environ["FAKE"]; a = sys.argv[1:]
if a[0] == "configure": print("AKIAFAKE"); sys.exit(0)
body = json.loads(a[a.index("--cli-input-json") + 1]); sub = a[1]
with open(d + "/aws.log", "a") as f: f.write(sub + " " + json.dumps(body, sort_keys=True) + "\n")
ans = json.load(open(d + "/aws.json")).get(sub, {"operations": []})
print("a warning", file=sys.stderr)
print(json.dumps(ans, indent=4))
'''
KEYSCAN = "#!/bin/sh\nexit 0\n"
NOTHING = "#!/bin/sh\nexit 44\n"


def setUpModule():
    for n, text in (("ssh", SSH), ("aws", AWS), ("ssh-keyscan", KEYSCAN), ("security", NOTHING), ("curl", NOTHING)):
        p = os.path.join(FAKE, n)
        with open(p, "w") as f: f.write(text)
        os.chmod(p, 0o755)


def tearDownModule():
    shutil.rmtree(FAKE, ignore_errors=True)


HOSTKEY = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB%s"
OPEN = {"portStates": []}


def rule(proto, a, b=None):
    return {"fromPort": a, "toPort": b or a, "protocol": proto, "state": "open", "cidrs": ["0.0.0.0/0"], "ipv6Cidrs": []}


class CLI_(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = os.path.join(self.tmp.name, "home dir")      # with a space, on purpose
        self.fake = os.path.join(self.tmp.name, "fake")
        self.conf = os.path.join(self.home, ".config", "vpn-sync")
        for d in (self.home, self.fake, self.conf, self.home + "/Desktop", self.conf + "/keys", self.home + "/tmp"): os.makedirs(d, exist_ok=True)
        self.key = os.path.join(self.tmp.name, "key.pem")
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", self.key], check=True)
        self.ssh([]); self.aws({})

    def tearDown(self):
        self.tmp.cleanup()

    def put(self, path, text):
        with open(path, "w", encoding="utf-8") as f: f.write(text)

    def get(self, path):
        with open(path, encoding="utf-8", errors="replace") as f: return f.read()

    def ssh(self, rules):
        self.put(self.fake + "/ssh.json", json.dumps(rules))

    def blocked(self, *ways):
        self.put(self.fake + "/blocked", "\n".join(ways))

    def aws(self, answers):
        self.put(self.fake + "/aws.json", json.dumps(answers))

    def log(self, name):
        p = os.path.join(self.fake, name + ".log")
        return self.get(p).splitlines() if os.path.exists(p) else []

    def run_cli(self, *args, stdin="", cwd=None, more=None):
        env = {"PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.home, "TMPDIR": self.home + "/tmp", "FAKE": self.fake,
               "VPNSYNC_NO_MUX": self.no_mux, "VPNSYNC_RETRY": "0", "LANG": self.lang, "VPN_SYNC_APP": self.home + "/no app"}
        env.update(more or {})
        r = subprocess.run(["/bin/bash", CLI, *args], input=stdin, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           universal_newlines=True, encoding="utf-8", env=env, cwd=cwd or self.home, timeout=60)
        return r.returncode, r.stdout
    no_mux, lang = "1", "en_US.UTF-8"

    def server(self, name, alias=None, host="203.0.113.1", region="", extra=""):
        shutil.copy(self.key, self.conf + "/keys/%s.pem" % name)
        self.put(self.conf + "/%s.conf" % name, 'HOST=%s\nSSH_USER=root\nSSH_KEY="%s/keys/%s.pem"\nSSH_PORT=22\nHOST_ALIAS=%s\nDEST_PARENT="%s/Desktop"\n%sLIGHTSAIL_INSTANCE=%s\n%s'
                 % (host, self.conf, name, alias or name, self.home, "LIGHTSAIL_REGION=%s\n" % region if region else "", name, extra))
        with open(self.conf + "/known_hosts", "a") as f: f.write("%s %s\n" % (alias or name, HOSTKEY % name))

    def profiles(self, devices):
        src = os.path.join(self.tmp.name, "src"); shutil.rmtree(src, ignore_errors=True)
        for d in ("OpenVPN", "WireGuard"): os.makedirs(os.path.join(src, d))
        for n in devices:
            self.put(src + "/OpenVPN/%s.ovpn" % n, "remote 203.0.113.1 443\n" + devices[n])
            self.put(src + "/WireGuard/%s.conf" % n, devices[n])
        tar = os.path.join(self.tmp.name, "p.tgz")
        subprocess.run(["tar", "czf", tar, "-C", src, "."], check=True, env={"COPYFILE_DISABLE": "1", "PATH": "/usr/bin:/bin"})
        return [["vpn-endpoint-sync", 0, "ok\nENDPOINT=203.0.113.1\n"], ["vpn-export-profiles", 0, "@" + tar]]


class Servers(CLI_):
    def test_a_bad_key_keeps_the_working_one(self):
        self.server("tokyo")
        bad = os.path.join(self.tmp.name, "bad.pem")
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "secret", "-f", bad], check=True)
        before = self.get(self.conf + "/keys/tokyo.pem")
        rc, out = self.run_cli("server", "edit", "tokyo", "--key", bad)
        self.assertNotEqual(rc, 0, out); self.assertIn("passphrase", out)
        self.assertEqual(self.get(self.conf + "/keys/tokyo.pem"), before)
        self.assertEqual(os.listdir(self.conf + "/keys"), ["tokyo.pem"])

    def test_edit_replaces_a_key(self):
        self.server("tokyo"); os.remove(self.conf + "/keys/tokyo.pem")
        rc, out = self.run_cli("server", "edit", "tokyo", "--key", self.key)
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.get(self.conf + "/keys/tokyo.pem"), self.get(self.key))
        self.assertEqual(os.stat(self.conf + "/keys/tokyo.pem").st_mode & 0o777, 0o600)

    def test_editing_keeps_the_last_address(self):
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.9\n")
        rc, out = self.run_cli("server", "edit", "tokyo", "--host", "203.0.113.1", "--user", "ubuntu")
        self.assertEqual(rc, 0, out); self.assertEqual(self.get(self.conf + "/tokyo.last-ip"), "203.0.113.9\n")
        self.run_cli("server", "edit", "tokyo", "--host", "203.0.113.7")
        self.assertEqual(self.get(self.conf + "/tokyo.last-ip"), "203.0.113.7\n")

    def test_region_can_be_cleared_and_kept(self):
        self.server("tokyo", region="ap-northeast-1")
        self.run_cli("server", "edit", "tokyo", "--user", "ubuntu")
        self.assertIn("LIGHTSAIL_REGION=ap-northeast-1", self.get(self.conf + "/tokyo.conf"))
        for value in ("", "none"):
            self.server("tokyo", region="ap-northeast-1")
            rc, out = self.run_cli("server", "edit", "tokyo", "--region", value)
            self.assertEqual(rc, 0, out); self.assertNotIn("LIGHTSAIL_REGION", self.get(self.conf + "/tokyo.conf"))

    def test_jump_needs_a_private_address(self):
        self.server("tokyo"); self.server("osaka")
        rc, out = self.run_cli("server", "edit", "tokyo", "--jump", "osaka")
        self.assertNotEqual(rc, 0, out); self.assertNotIn("JUMP=", self.get(self.conf + "/tokyo.conf"))

    def test_options_without_a_value_say_so(self):
        self.server("tokyo")
        for opt in ("--key", "--jump", "--host"):
            rc, out = self.run_cli("server", "edit", "tokyo", opt)
            self.assertNotEqual(rc, 0); self.assertIn("needs a value", out)

    def test_no_host_key_says_why(self):
        rc, out = self.run_cli("server", "hostkey", "--host", "203.0.113.1")
        self.assertNotEqual(rc, 0); self.assertIn("no SSH host key received", out)

    def test_a_renamed_server_keeps_its_host_key(self):
        self.server("tokyo")
        rc, out = self.run_cli("server", "rename", "tokyo", "osaka"); self.assertEqual(rc, 0, out)
        rc, out = self.run_cli("server", "add", "tokyo", "--host", "203.0.113.2", "--key", self.key, "--hostkey-line", HOSTKEY % "second")
        self.assertEqual(rc, 0, out)
        kh = self.get(self.conf + "/known_hosts")
        self.assertIn("tokyo " + HOSTKEY % "tokyo", kh); self.assertIn("tokyo-2 " + HOSTKEY % "second", kh)
        self.run_cli("server", "remove", "tokyo")
        kh = self.get(self.conf + "/known_hosts")
        self.assertIn("tokyo " + HOSTKEY % "tokyo", kh); self.assertNotIn("second", kh)

    def test_removing_one_of_two_with_the_same_alias_keeps_the_pin(self):
        self.server("osaka", alias="tokyo"); self.server("tokyo")
        self.run_cli("server", "remove", "tokyo")
        self.assertIn("tokyo ", self.get(self.conf + "/known_hosts"))

    def test_list_and_remove_without_the_key_file(self):
        self.server("a"); self.server("b"); os.remove(self.conf + "/keys/a.pem")
        rc, out = self.run_cli("server", "list")
        self.assertEqual([l.split("\t")[0] for l in out.splitlines()], ["a", "b"], out)
        rc, out = self.run_cli("server", "remove", "a")
        self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(self.conf + "/a.conf"))

    def test_rename_and_remove_take_the_side_files(self):
        self.server("tokyo"); os.makedirs(self.conf + "/stats")
        side = ["last-ip", "ports", "closed-ports", "probe"]
        for s in side: self.put(self.conf + "/tokyo." + s, "x\n")
        for s in ("json", "reach.tsv"): self.put(self.conf + "/stats/tokyo." + s, "x")
        rc, out = self.run_cli("server", "rename", "tokyo", "osaka"); self.assertEqual(rc, 0, out)
        for s in side: self.assertTrue(os.path.exists(self.conf + "/osaka." + s), s)
        self.assertEqual(sorted(os.listdir(self.conf + "/stats")), ["osaka.json", "osaka.reach.tsv"])
        self.run_cli("server", "remove", "osaka")
        self.assertEqual([f for f in os.listdir(self.conf) if f.startswith("osaka")], [])

    def test_rename_only_the_capitals(self):
        self.server("tokyo"); os.makedirs(self.home + "/Desktop/tokyo-203.0.113.1"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.1\n")
        rc, out = self.run_cli("server", "rename", "tokyo", "Tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("Tokyo.conf", os.listdir(self.conf)); self.assertIn("Tokyo.last-ip", os.listdir(self.conf))
        self.assertEqual(os.listdir(self.conf + "/keys"), ["Tokyo.pem"])
        self.assertEqual(os.listdir(self.home + "/Desktop"), ["Tokyo-203.0.113.1"])
        self.assertIn("Tokyo.pem", self.get(self.conf + "/Tokyo.conf"))

    def test_names_that_would_be_commands(self):
        for n in ("status", "ports", "help", "-x"):
            rc, out = self.run_cli("server", "add", n, "--host", "203.0.113.1", "--key", self.key, "--hostkey-line", HOSTKEY % "x")
            self.assertNotEqual(rc, 0, n); self.assertFalse(os.path.exists(self.conf + "/%s.conf" % n))

    def test_help(self):
        texts = [self.run_cli(a) for a in ("help", "--help", "-h")]
        for rc, out in texts:
            self.assertEqual(rc, 0, out); self.assertTrue(out.startswith("vpn-sync — manage"), out[:80])
            self.assertIn("\nServers:\n", out); self.assertNotIn("set -euo", out); self.assertNotIn("#", out.split("\n")[0])
        self.assertEqual(len({out for _, out in texts}), 1)
        # every command word is in it
        cli = re.search(r'^COMMANDS="([^"]*)"', self.get(CLI), re.M).group(1).split()
        for c in cli:
            if c != "probe-info": self.assertRegex(texts[0][1], r"(?m)^  vpn-sync (\S+ \| )?%s\b" % re.escape(c), c)

    def bundle(self, version="1.3.0"):
        d = self.home + "/.local/share/vpn-sync/server/lib"; os.makedirs(d, exist_ok=True)
        self.put(d + "/VERSION", version + "\n")

    def test_version(self):
        self.assertEqual(self.run_cli("--version"), (0, "vpn-sync of an unknown version (no server tools in %s/.local/share/vpn-sync/server)\n" % self.home))
        self.bundle("1.3.0")
        for a in ("version", "--version"): self.assertEqual(self.run_cli(a), (0, "vpn-sync 1.3.0\n"))

    def answers(self, tools="1.3.0", disk="41%", off=0, memory="2032041984\t0", services=("openvpn\tactive", "wireguard\tactive", "reality\tmissing"), more=""):
        """What a server says to the doctor's one question."""
        return ["echo TIME", 0, "TIME %d\nDISK %s\nTOOLS %s\nSUDO\nREBOOT\t0\nSECURITY\t-\nUPTIME\t99\nTOOLS\t%s\nMEMORY\t%s\n%s%s"
                % (time.time() + off, disk, tools, tools, memory, "".join("SERVICE\t%s\t0\n" % x for x in services), more)]

    def test_doctor_with_nothing_to_fix(self):
        self.bundle(); self.server("tokyo"); self.server("home", host="203.0.113.2")
        self.ssh([self.answers(more="ADDON\thysteria2\tvpn\tactive\tcatalog\tHysteria2\tudp 8444\nADDON\tbbr\tservice\tnone\tcatalog\tTCP BBR\t\n")])
        rc, out = self.run_cli("doctor")
        self.assertEqual(rc, 0, out)
        self.assertEqual(out.count("  ok  answers at 203.0.113."), 2, out)
        for line in ("This Mac\n  ok  vpn-sync 1.3.0\n", "  --  the Mac app isn't in /Applications", "  ok  python3", "  ok  an AWS key, for Lightsail", "\ntokyo\n  ok  its SSH key and pinned host key\n",
                     "  ok  server tools 1.3.0\n  ok  running: openvpn wireguard hysteria2\n  ok  disk 41% used\n  ok  its clock agrees with this Mac's\n"):
            self.assertIn(line, out)
        self.assertTrue(out.endswith("\nNothing to fix.\n"), out); self.assertNotIn("!!", out)
        # nothing was changed there: one look, and one question
        self.assertEqual(len(self.log("ssh")), 4, self.log("ssh"))
        # only the one that's named
        rc, out = self.run_cli("doctor", "home")
        self.assertEqual(rc, 0, out); self.assertNotIn("tokyo", out); self.assertIn("\nhome\n", out)

    def test_doctor_says_what_to_fix_and_how(self):
        self.bundle(); self.server("tokyo")
        self.ssh([self.answers(tools="1.2.3", disk="95%", off=400, memory="431104000\t0", services=("openvpn\tactive", "wireguard\tfailed", "reality\tinactive"),
                               more="REBOOT\t1\nSECURITY\t3\nUPDATE\txray\tXray (Reality)\t26.10.2\t26.11.9\t1\nADDON\ttuic\tvpn\tfailed\tcatalog\tTUIC v5\tudp 8445\n")])
        rc, out = self.run_cli("doctor")
        self.assertEqual(rc, 1, out)
        for line in ("  !!  server tools 1.2.3, this Mac has 1.3.0: vpn-sync update tokyo tools\n", "  !!  wireguard has failed: vpn-sync service tokyo wireguard restart\n",
                     "  !!  reality is stopped: vpn-sync service tokyo reality start\n", "  !!  tuic has failed: vpn-sync service tokyo tuic restart\n", "  ok  running: openvpn\n",
                     "  !!  its disk is 95% full\n", "  --  needs a reboot to finish an update: vpn-sync reboot tokyo\n", "  --  3 security updates to install; the Security updates add-on would, every day: vpn-sync addon tokyo install auto-updates\n",
                     "  --  411 MB of memory and no swap, so an update can use it all up: vpn-sync addon tokyo install swap\n",
                     "  --  Xray (Reality) 26.11.9 is out (this is 26.10.2): vpn-sync update tokyo apply xray\n"):
            self.assertIn(line, out)
        self.assertRegex(out, r"  !!  its clock is (39\d|40\d) seconds from this Mac's")
        self.assertTrue(out.endswith("\n6 things to fix: the lines marked !!\n"), out)
        self.ssh([self.answers(more="SECURITY\t1\nADDON\tauto-updates\tservice\tnone\tcatalog\tSecurity updates\t\n")])
        self.assertIn("  --  1 security update to install; the Security updates add-on does that every day\n", self.run_cli("doctor")[1])
        # with swap, or enough memory, the memory isn't mentioned
        self.ssh([self.answers(memory="431104000\t1073737728")]); self.assertNotIn("swap", self.run_cli("doctor")[1])
        # tools newer than this Mac's, and a server without them
        self.ssh([self.answers(tools="1.4.0")]); self.assertIn("  !!  server tools 1.4.0, newer than this Mac's 1.3.0: update VPN Sync on this Mac\n", self.run_cli("doctor")[1])
        self.ssh([["echo TIME", 0, "TIME %d\nDISK 9%%\nTOOLS\nSUDO\n" % time.time()]])
        rc, out = self.run_cli("doctor"); self.assertIn("  !!  no server tools yet: vpn-sync server install tokyo\n", out); self.assertTrue(out.endswith("\n1 thing to fix: the line marked !!\n"), out)
        self.ssh([["echo TIME", 0, "DISK 9%%\nTOOLS\nHASTOOLS\nSUDO\nTIME %d\n" % time.time()]])
        self.assertIn("  !!  server tools from before 1.2.0, this Mac has 1.3.0: vpn-sync update tokyo tools\n", self.run_cli("doctor")[1])
        # a key only its owner can use is fine, whatever else its mode says; and nothing in the question needs a shell to split words
        os.chmod(self.conf + "/keys/tokyo.pem", 0o700); self.ssh([self.answers()]); self.assertEqual(self.run_cli("doctor")[0], 0)
        self.assertNotRegex(self.log("ssh")[-1], r"for t in")

    def test_doctor_when_a_server_cant_be_asked(self):
        self.bundle(); self.server("tokyo", region="ap-northeast-1"); self.server("home", host="203.0.113.2"); self.server("usa", host="203.0.113.3"); self.server("far", host="203.0.113.4")
        self.server("deaf", host="203.0.113.5")
        os.remove(self.conf + "/keys/home.pem"); os.chmod(self.conf + "/keys/usa.pem", 0o644)
        self.put(self.conf + "/known_hosts", "".join(l + "\n" for l in self.get(self.conf + "/known_hosts").splitlines() if not l.startswith("far ")))
        self.blocked("203.0.113.1:22", "10.8.0.1:22", "10.7.0.1:22")
        self.ssh([["@203.0.113.5 echo DISK", 0, "TIME 1\nDISK 1%\nTOOLS 1.3.0\n"]])
        rc, out = self.run_cli("doctor")
        self.assertEqual(rc, 1, out)
        for line in ("tokyo\n  ok  its SSH key and pinned host key\n  !!  no answer over SSH; vpn-sync --check tokyo shows what was tried, and vpn-sync aws state tokyo whether it's running\n",
                     "home\n  !!  its SSH key isn't there (%s/keys/home.pem): vpn-sync server edit home --key FILE.pem\n" % self.conf,
                     "usa\n  !!  its SSH key can be read by others, and ssh refuses such a key: chmod 600 ", "far\n  !!  its host key isn't pinned. ",
                     "  !!  root can't use sudo there without a password, which every change needs\n", "\n5 things to fix: the lines marked !!\n"):
            self.assertIn(line, out)
        # a name that isn't a server's
        rc, out = self.run_cli("doctor", "nobody"); self.assertEqual(rc, 1, out); self.assertIn("no server named 'nobody'", out)
        self.assertEqual(self.run_cli("doctor", "--fix")[0], 1)

    def test_doctor_on_a_mac_that_isnt_set_up(self):
        rc, out = self.run_cli("doctor", more={"PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin"})
        self.assertEqual(rc, 1, out)
        self.assertIn("  !!  the server tools that vpn-sync uploads aren't in ", out); self.assertIn("  --  no servers yet: vpn-sync server add ", out); self.assertIn("  --  vpn-sync isn't in your PATH", out)
        # the app and the command go together
        app = self.home + "/VPN Sync.app"; os.makedirs(app + "/Contents")
        self.put(app + "/Contents/Info.plist", '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>1.2.9</string></dict></plist>\n')
        self.bundle("1.3.0"); rc, out = self.run_cli("doctor", more={"VPN_SYNC_APP": app})
        self.assertEqual(rc, 1, out); self.assertIn("  !!  the Mac app is 1.2.9 and this command 1.3.0: run ./install-mac.sh again, which installs both\n", out)
        self.bundle("1.2.3"); rc, out = self.run_cli("doctor", more={"VPN_SYNC_APP": app, "PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin:" + self.home + "/.local/bin"})
        self.assertEqual(rc, 0, out); self.assertIn("  ok  the Mac app, 1.2.9\n", out); self.assertNotIn("PATH", out)

    def test_the_build_says_what_it_needs_before_it_starts(self):
        # stand-ins for Apple's tools; a build that could start isn't tried here (it installs the app)
        build = os.path.join(HERE, "..", "app", "build.sh"); bin = os.path.join(self.tmp.name, "tools"); os.makedirs(bin)
        def tools(select, sdk):
            for n, text in (("xcode-select", "#!/bin/sh\nexit %d\n" % select), ("xcrun", '#!/bin/sh\n[ "$*" = "--sdk macosx --show-sdk-version" ] || exit 9\n%s\n' % sdk)):
                self.put(bin + "/" + n, text); os.chmod(bin + "/" + n, 0o755)
            r = subprocess.run(["/bin/bash", build], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True, env={"PATH": bin + ":/usr/bin:/bin", "HOME": self.home}, timeout=30)
            return r.returncode, r.stdout
        for select, sdk, said in ((1, "echo 26.0", "xcode-select --install"), (0, "exit 1", "xcode-select --install"), (0, "echo 15.5", "the ones here build for macOS 15.5")):
            rc, out = tools(select, sdk)
            self.assertEqual(rc, 1, out); self.assertIn("building the app needs Xcode 26 or later", out); self.assertIn(said, out); self.assertIn("./install-mac.sh --no-app", out)

    def complete(self, *words):
        """What zsh would offer after those words (the last one is being typed), with stand-ins for its own compadd and _files."""
        bin = os.path.join(self.tmp.name, "bin"); os.makedirs(bin, exist_ok=True)
        self.put(bin + "/vpn-sync", '#!/bin/sh\nexec /bin/bash "%s" "$@"\n' % CLI); os.chmod(bin + "/vpn-sync", 0o755)
        script = r'''compadd() { local -a out; while [[ $# -gt 0 && $1 == -* ]]; do if [[ $1 == -a ]]; then out+=(${(P)2}); shift 2; elif [[ $1 == -- ]]; then shift; break; else shift; fi; done; (( $# + $#out )) && print -l -- $out "$@"; return 0 }
_files() { print FILES }
source <(vpn-sync completion zsh)
words=(vpn-sync "$@"); CURRENT=$#words; _vpn_sync'''
        r = subprocess.run(["/bin/zsh", "-f", "-c", script, "zsh", *words], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True, timeout=60,
                           env={"PATH": bin + ":" + FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.home, "FAKE": self.fake, "VPNSYNC_NO_MUX": "1", "TMPDIR": self.home + "/tmp"})
        self.assertEqual(r.returncode, 0, r.stdout)
        return r.stdout.split()

    @unittest.skipUnless(os.path.exists("/bin/zsh"), "no zsh here")
    def test_completion(self):
        rc, out = self.run_cli("completion", "zsh"); self.assertEqual(rc, 0, out); self.assertTrue(out.startswith("#compdef vpn-sync\n"), out[:40])
        self.assertEqual(subprocess.run(["/bin/zsh", "-n", "/dev/stdin"], input=out, universal_newlines=True).returncode, 0)
        self.assertEqual(self.run_cli("completion")[0], 1); self.assertEqual(self.run_cli("completion", "fish")[0], 1)
        self.server("tokyo"); self.server("home", host="203.0.113.2")
        self.put(self.conf + "/tokyo.last-ip", "203.0.113.1")
        for d, f in (("OpenVPN", "phone.ovpn"), ("OpenVPN", "laptop.ovpn"), ("WireGuard", "phone.conf"), ("WireGuard", "tv.conf"), ("Links", "other.txt")):
            os.makedirs(self.home + "/Desktop/tokyo-203.0.113.1/" + d, exist_ok=True); self.put(self.home + "/Desktop/tokyo-203.0.113.1/%s/%s" % (d, f), "")
        self.assertEqual(self.run_cli("completion", "devices", "tokyo"), (0, "laptop\nphone\ntv\n"))
        for other in ("home", "nobody", "../tokyo"): self.assertEqual(self.run_cli("completion", "devices", other), (0, ""))
        # every command word is offered first, and the servers
        first = self.complete("")
        cli = re.search(r'^COMMANDS="([^"]*)"', self.get(CLI), re.M).group(1).split()
        self.assertEqual(sorted(set(cli) - {"probe-info"} - set(first)), []); self.assertLessEqual({"tokyo", "home", "--check", "--version"}, set(first))
        for words, offered in ((("status", ""), ["home", "tokyo"]), (("tokyo", ""), ["home", "tokyo"]), (("--check", "tokyo", ""), ["home", "tokyo"]), (("doctor", "tokyo", ""), ["home", "tokyo"]),
                               (("pause", "tokyo", ""), ["laptop", "phone", "tv"]), (("limit", "tokyo", "phone", ""), ["--action", "--clear", "--daily", "--monthly"]),
                               (("update", "tokyo", ""), ["apply", "check", "status", "tools"]), (("update", "tokyo", "apply", ""), ["all", "sing-box", "xray"]),
                               (("server", ""), ["add", "edit", "hostkey", "install", "list", "probe", "remove", "rename"]), (("server", "remove", ""), ["home", "tokyo"]),
                               (("server", "add", "x", "--key", ""), ["FILES"]), (("backup", "tokyo", ""), ["FILES"]), (("restore", ""), ["home", "tokyo"]),
                               (("ports", "set", "tokyo", ""), ["openvpn", "reality", "wireguard"]), (("ports", "set", "tokyo", "openvpn", ""), []), (("ports", "set", "tokyo", "openvpn", "443", ""), ["tcp", "udp"]),
                               (("ports", "fallback", "tokyo", "on", ""), ["tcp", "udp"]), (("aws", "stop", ""), ["home", "tokyo"]), (("aws", "set", ""), []),
                               (("sub", "tokyo", "push", "phone", ""), ["home", "tokyo"]), (("service", "tokyo", "all", ""), ["restart", "start", "status", "stop"]),
                               (("--ip", ""), []), (("help", ""), []), (("completion", ""), ["zsh"])):
            self.assertEqual(sorted(self.complete(*words)), offered, words)
        # the catalog's add-ons, from this Mac's copy of it; a tab asks nothing of a server
        self.assertEqual(self.complete("addon", "tokyo", "install", ""), [])
        os.makedirs(self.home + "/.local/share/vpn-sync/server/addons")
        for n in ("bbr.sh", "swap.sh", "notes.txt"): self.put(self.home + "/.local/share/vpn-sync/server/addons/" + n, "")
        self.assertEqual(self.complete("addon", "tokyo", "install", ""), ["bbr", "swap"]); self.assertEqual(self.complete("addon", "tokyo", "uninstall", ""), ["bbr", "swap"])
        self.assertEqual(self.log("ssh"), [])

    def test_the_mac_app_knows_the_same_commands(self):
        # the Add Server sheet refuses these names itself (app/ServerViews.swift)
        cli = set(re.search(r'^COMMANDS="([^"]*)"', self.get(CLI), re.M).group(1).split())
        app = set(re.findall(r'"([a-z-]+)"', re.search(r"let cliCommands: Set<String> = \[([^\]]*)\]",
                                                        self.get(os.path.join(HERE, "..", "app", "ServerViews.swift"))).group(1)))
        self.assertEqual(cli, app)

    def test_no_tunnels_stays_no_tunnels(self):
        self.server("tokyo", extra='TUNNEL_IPS=""\n')
        self.run_cli("server", "edit", "tokyo", "--user", "ubuntu")
        self.assertIn('TUNNEL_IPS=""', self.get(self.conf + "/tokyo.conf"))

    def test_servers_never_share_a_connection(self):
        self.no_mux = "0"
        self.server("a", alias="lightsail-ubuntu-2vcpu-tokyo"); self.server("b", alias="lightsail-ubuntu-2vcpu-seoul")
        self.run_cli("reboot", "a"); self.run_cli("reboot", "b")
        paths = {o.split("=", 1)[1] for l in self.log("ssh") for o in json.loads(l)[1] if o.startswith("ControlPath=")}
        self.assertEqual(len(paths), 2, paths)
        for p in paths: self.assertLess(len(p) - 2 + 40 + 17, 104)


class Sync(CLI_):
    def test_a_new_name_cant_start_with_a_dash(self):
        self.server("tokyo")
        rc, out = self.run_cli("tokyo", "--add", "-x"); self.assertNotEqual(rc, 0); self.assertIn("can't start with -", out)

    def test_no_temporary_files_are_left(self):
        # each server syncs in a subshell of its own: its fetched profiles (keys in them) go with it
        self.server("tokyo"); self.ssh(self.profiles({"tv": "1"}))
        for args in (("tokyo",), ("--check", "tokyo")):
            rc, out = self.run_cli(*args); self.assertEqual(rc, 0, out)
            self.assertEqual(os.listdir(self.home + "/tmp"), [], args)

    def test_sync_replaces_profiles(self):
        self.server("tokyo"); self.ssh(self.profiles({"tv": "1"})); dest = self.home + "/Desktop/tokyo-203.0.113.1"
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.ssh(self.profiles({"phone": "2"}))
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(os.listdir(dest + "/OpenVPN"), ["phone.ovpn"])
        self.assertEqual(sorted(os.listdir(dest)), ["OpenVPN", "WireGuard"])
        self.assertEqual(os.stat(dest + "/WireGuard/phone.conf").st_mode & 0o777, 0o600)

    def test_an_unwritable_folder_fails(self):
        self.server("tokyo"); self.ssh(self.profiles({"tv": "1"})); desk = self.home + "/Desktop"
        os.chmod(desk, 0o500)
        try: rc, out = self.run_cli("tokyo")
        finally: os.chmod(desk, 0o700)
        self.assertNotEqual(rc, 0, out); self.assertIn("couldn't save", out); self.assertNotIn("profiles: 1", out)
        self.assertFalse(os.path.exists(self.conf + "/tokyo.last-ip"))

    def test_a_failed_save_keeps_the_old_profiles(self):
        self.server("tokyo"); dest = self.home + "/Desktop/tokyo-203.0.113.1"; os.makedirs(dest + "/OpenVPN"); self.put(dest + "/OpenVPN/old.ovpn", "x")
        self.ssh(self.profiles({"tv": "1"}))
        fake_mv = os.path.join(FAKE, "mv"); self.put(fake_mv, '#!/bin/sh\ncase "$*" in *"/.new."*) exit 1 ;; esac\nexec /bin/mv "$@"\n'); os.chmod(fake_mv, 0o755)
        try: rc, out = self.run_cli("tokyo")
        finally: os.remove(fake_mv)
        self.assertNotEqual(rc, 0, out); self.assertTrue(os.path.exists(dest + "/OpenVPN/old.ovpn"))

    def test_a_leftover_folder_isnt_an_ip_change(self):
        self.server("tokyo"); self.ssh(self.profiles({"tv": "1"})); self.run_cli("tokyo")
        os.makedirs(self.home + "/Desktop/tokyo-203.0.113.99")
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out); self.assertNotIn("IP changed", out)
        rc, out = self.run_cli("--check", "tokyo"); self.assertIn("up to date", out)

    def test_a_new_ip_renames_the_folder(self):
        self.server("tokyo"); os.makedirs(self.home + "/Desktop/tokyo-203.0.113.99"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.99\n")
        self.ssh(self.profiles({"tv": "1"}))
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out); self.assertIn("IP changed 203.0.113.99 -> 203.0.113.1", out)
        self.assertEqual(os.listdir(self.home + "/Desktop"), ["tokyo-203.0.113.1"])

    def test_check_lists_the_vpns(self):
        self.server("tokyo"); self.ssh(self.profiles({"tv": "1"})); self.run_cli("tokyo"); self.ssh(self.profiles({"tv": "2"}))
        rc, out = self.run_cli("--check", "tokyo"); self.assertIn("would update: tv (OpenVPN, WireGuard)", out)

    def test_wildcards_arent_device_names(self):
        self.server("tokyo"); self.ssh(self.profiles({"tv": "1"})); self.put(self.home + "/tv", "")
        rc, out = self.run_cli("--remove", "*", "tokyo")
        self.assertNotEqual(rc, 0); self.assertEqual([l for l in self.log("ssh") if "remove-client" in l], [])


STATUS = "SNAPSHOT\t1\nPORT\topenvpn\ttcp\t443\nPORT\twireguard\tudp\t51820\nPORT\thysteria2\tudp\t8444\nPORT\ttuic\tudp\t8445\nPORT\tssh\ttcp\t22\n"


class Firewall(CLI_):
    def setUp(self):
        super().setUp()
        self.server("tokyo", region="ap-northeast-1")

    def changes(self):
        out = []
        for l in self.log("aws"):
            sub, body = l.split(" ", 1)
            if sub.endswith("public-ports"): i = json.loads(body)["portInfo"]; out.append((sub.split("-")[0], i["protocol"], i["fromPort"], i["toPort"]))
        return out

    def test_ports_include_add_ons(self):
        self.ssh([["vpn-status", 0, STATUS]])
        rc, out = self.run_cli("ports", "tokyo"); self.assertIn("hysteria2", out); self.assertIn("UDP 8445", out)

    def test_sub_on_leaves_a_web_servers_port_open(self):
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 80)]}})
        self.ssh([["vpn-sub status", 0, "SUB\toff\n"], ["vpn-sub enable", 1, "TCP 80 is already in use\n"]])
        rc, out = self.run_cli("sub", "tokyo", "on", "--accept-tos"); self.assertNotEqual(rc, 0, out)
        self.assertNotIn(("close", "tcp", 80, 80), self.changes())

    def test_sub_off_when_it_was_never_on(self):
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 80)]}}); self.ssh([["vpn-sub status", 0, "SUB\toff\n"]])
        rc, out = self.run_cli("sub", "tokyo", "off"); self.assertEqual(rc, 0, out); self.assertEqual(self.changes(), [])

    def test_sub_off_closes_what_on_opened(self):
        self.aws({"get-instance-port-states": OPEN}); self.ssh([["vpn-sub status", 0, "SUB\toff\n"]])
        rc, out = self.run_cli("sub", "tokyo", "on", "--accept-tos"); self.assertEqual(rc, 0, out)
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 80), rule("tcp", 8446)]}}); self.ssh([["vpn-sub status", 0, "SUB\ton\t8446\t203.0.113.1\t9\n"]])
        rc, out = self.run_cli("sub", "tokyo", "off"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.changes()[-2:], [("close", "tcp", 80, 80), ("close", "tcp", 8446, 8446)])

    def test_sub_link_and_its_exit_codes(self):
        a = "https://203.0.113.1:8446/s/" + "a" * 43
        self.ssh([["vpn-sub link tv", 0, a + "\n"], ["vpn-sub rotate tv", 0, a + "\n"], ["vpn-sub link pc", 66, "vpn-sub: pc has no link\n"], ["test -x", 0, ""]])
        for what in ("link", "rotate"):
            rc, out = self.run_cli("sub", "tokyo", what, "tv"); self.assertEqual(rc, 0, out); self.assertEqual(out.splitlines()[-1], a)
        rc, out = self.run_cli("sub", "tokyo", "link", "pc"); self.assertEqual(rc, 66, out)         # the apps tell it by the code

    def test_a_lost_connection_after_the_port_moved(self):
        self.aws({"get-instance-port-states": OPEN})
        self.ssh([["vpn-set-port", 255, "", "once"], ["vpn-status", 0, STATUS, "once"],
                  ["vpn-status", 0, STATUS.replace("51820", "51999")], *self.profiles({"tv": "1"})])
        # "test -x vpn-set-port" must not use up the dropped call
        self.ssh([["test -x", 0, ""]] + json.loads(self.get(self.fake + "/ssh.json")))
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999"); self.assertEqual(rc, 0, out)
        self.assertIn("CHANGED=wireguard udp 51999", out); self.assertNotIn(("close", "udp", 51999, 51999), self.changes())

    def test_a_lost_connection_before_the_port_moved(self):
        self.aws({"get-instance-port-states": OPEN})
        self.ssh([["test -x", 0, ""], ["vpn-set-port", 255, ""], ["vpn-status", 0, STATUS]])
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999"); self.assertNotEqual(rc, 0)
        self.assertEqual(self.changes(), [("open", "udp", 51999, 51999), ("close", "udp", 51999, 51999)])

    REALITY = "PORT\treality\ttcp\t8443\n"

    def test_reality_moves(self):
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 8443)]}})
        self.ssh([["test -x|grep -q", 0, ""], ["vpn-set-port reality 9443 tcp", 0, "PORT_OLD\treality\ttcp\t8443\nPORT_NEW\treality\ttcp\t9443\n"],
                  ["vpn-status", 0, STATUS + self.REALITY, "once"], ["vpn-status", 0, STATUS + self.REALITY.replace("8443", "9443")], *self.profiles({"tv": "1"})])
        rc, out = self.run_cli("ports", "set", "tokyo", "reality", "9443"); self.assertEqual(rc, 0, out)
        self.assertIn("CHANGED=reality tcp 9443", out); self.assertEqual(self.changes(), [("open", "tcp", 9443, 9443), ("close", "tcp", 8443, 8443)])
        for bad in (("reality", "9443", "udp"), ("reality", "0"), ("tuic", "9443")):
            self.assertNotEqual(self.run_cli("ports", "set", "tokyo", *bad)[0], 0)

    def test_reality_on_older_tools(self):
        self.aws({"get-instance-port-states": OPEN})
        self.ssh([["grep -q", 1, ""], ["vpn-status", 0, STATUS + self.REALITY], ["vpn-reality status", 0, "REALITY\ton\t8443\twww.microsoft.com\n"]])
        for a in (("ports", "set", "tokyo", "reality", "9443"), ("reality", "tokyo", "site", "www.apple.com"), ("reality", "tokyo", "xhttp", "on"), ("addon", "tokyo", "hop", "hysteria2", "on")):
            rc, out = self.run_cli(*a); self.assertNotEqual(rc, 0); self.assertIn("too old", out)
        self.assertEqual(self.changes(), [])

    def reality(self, xhttp="", rc=0):
        self.put(self.fake + "/aws.log", "")
        self.ssh([["test -x|grep -q", 0, ""], ["vpn-reality status", 0, "REALITY\ton\t8443\twww.microsoft.com" + ("\t" + xhttp if xhttp else "") + "\n"],
                  ["vpn-reality (set|xhttp)", rc, "said\nREALITY\ton\n"], ["vpn-status", 0, STATUS + self.REALITY], *self.profiles({"tv": "1"})])

    def test_xhttp(self):
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 8443)]}})
        self.reality(); rc, out = self.run_cli("reality", "tokyo", "xhttp", "on"); self.assertEqual(rc, 0, out)
        self.assertIn("XHTTP=8448", out); self.assertEqual(self.changes(), [("open", "tcp", 8448, 8448)]); self.assertIn("vpn-reality xhttp on --port 8448", "\n".join(self.log("ssh")))
        self.reality(rc=1); rc, out = self.run_cli("reality", "tokyo", "xhttp", "on", "9000"); self.assertNotEqual(rc, 0); self.assertIn("server: said", out)
        self.assertEqual(self.changes(), [("open", "tcp", 9000, 9000), ("close", "tcp", 9000, 9000)])
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 8443), rule("tcp", 8448)]}})
        self.reality("8448"); rc, out = self.run_cli("reality", "tokyo", "xhttp", "on"); self.assertEqual(rc, 0); self.assertIn("already", out); self.assertEqual(self.changes(), [])
        self.reality("8448"); rc, out = self.run_cli("reality", "tokyo", "xhttp", "off"); self.assertEqual(rc, 0, out); self.assertIn("XHTTP=off", out); self.assertEqual(self.changes(), [("close", "tcp", 8448, 8448)])
        self.reality(); rc, out = self.run_cli("reality", "tokyo", "xhttp", "off"); self.assertEqual(rc, 0); self.assertEqual(self.changes(), [])

    def test_site(self):
        self.reality(); rc, out = self.run_cli("reality", "tokyo", "site", "www.apple.com"); self.assertEqual(rc, 0, out)
        self.assertIn("SITE=www.apple.com", out); self.assertEqual(self.changes(), []); self.assertIn("vpn-reality set --sni www.apple.com", "\n".join(self.log("ssh")))
        self.reality(rc=1); rc, out = self.run_cli("reality", "tokyo", "site", "www.apple.com"); self.assertNotEqual(rc, 0); self.assertIn("wasn't changed", out)
        self.put(self.fake + "/ssh.log", "")
        for bad in (("site",), ("site", "a b"), ("site", "x;id.com"), ("site", "localhost"), ("xhttp",), ("xhttp", "on", "0"), ("xhttp", "on", "x"), ("xhttp", "off", "8448"), ("status", "x"), ()):
            self.assertNotEqual(self.run_cli("reality", "tokyo", *bad)[0], 0, bad)
        self.assertEqual(self.log("ssh"), [])

    def hop(self, was="", rc=0):
        self.put(self.fake + "/aws.log", "")
        self.ssh([["test -x|grep -q", 0, ""], ["vpn-addon hop", rc, "HOP\thysteria2\tx\n"], ["vpn-status", 0, STATUS + (("PORTRANGE\thysteria2\tudp\t%s\t%s\n" % tuple(was.split("-"))) if was else "")],
                  *self.profiles({"tv": "1"})])

    def test_hopping_opens_and_closes_its_range(self):
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 8444)]}})
        self.hop(); rc, out = self.run_cli("addon", "tokyo", "hop", "hysteria2", "on"); self.assertEqual(rc, 0, out); self.assertIn("HOP=20000-20199", out)
        self.assertEqual(self.changes(), [("open", "udp", 20000, 20199)])
        self.hop(rc=1); rc, out = self.run_cli("addon", "tokyo", "hop", "hysteria2", "on", "30000-30099"); self.assertNotEqual(rc, 0)
        self.assertEqual(self.changes(), [("open", "udp", 30000, 30099), ("close", "udp", 30000, 30099)])
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 8444), rule("udp", 20000, 20199)]}})
        self.hop("20000-20199"); rc, out = self.run_cli("addon", "tokyo", "hop", "hysteria2", "on", "30000-30099"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.changes(), [("open", "udp", 30000, 30099), ("close", "udp", 20000, 20199)])
        self.hop("20000-20199"); rc, out = self.run_cli("addon", "tokyo", "hop", "hysteria2", "off"); self.assertEqual(self.changes(), [("close", "udp", 20000, 20199)], out)
        self.hop("20000-20199"); rc, out = self.run_cli("addon", "tokyo", "uninstall", "hysteria2"); self.assertEqual(rc, 0, out); self.assertIn(("close", "udp", 20000, 20199), self.changes())
        self.hop("20000-20199"); rc, out = self.run_cli("ports", "tokyo"); self.assertRegex(out, r"hysteria2 +UDP 844\d, 20000-20199")
        for bad in (("tuic", "on"), ("hysteria2",), ("hysteria2", "on", "1-2"), ("hysteria2", "on", "x;id"), ("hysteria2", "off", "20000-20199")):
            self.assertNotEqual(self.run_cli("addon", "tokyo", "hop", *bad)[0], 0, bad)

    def test_a_range_comes_out_of_a_wider_rule(self):
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 19990, 20250)]}})
        self.hop("20000-20199"); self.run_cli("addon", "tokyo", "hop", "hysteria2", "off")
        self.assertEqual(self.changes(), [("close", "udp", 19990, 20250), ("open", "udp", 19990, 19999), ("open", "udp", 20200, 20250)])

    def test_stop_closes_the_range_too(self):
        self.hop("20000-20199")
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 20000, 20199), rule("tcp", 443), rule("tcp", 22)]}, "get-instance": {"instance": {"state": {"name": "stopping"}}}})
        rc, out = self.run_cli("aws", "stop", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn(("close", "udp", 20000, 20199), self.changes())
        # (a rule that has more in it than the VPNs' ports stays)
        self.hop("20000-20199"); self.aws({"get-instance-port-states": {"portStates": [rule("udp", 20000, 20300)]}, "get-instance": {"instance": {"state": {"name": "stopping"}}}})
        self.run_cli("aws", "stop", "tokyo"); self.assertEqual(self.changes(), [])

    def test_open_all_has_the_range(self):
        self.hop("20000-20199"); self.aws({"get-instance-port-states": OPEN}); self.run_cli("ports", "open", "tokyo"); self.assertIn(("open", "udp", 20000, 20199), self.changes())

    def test_stop_closes_a_merged_range_and_start_reopens_it(self):
        self.ssh([["vpn-status", 0, STATUS]])
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 8444, 8445), rule("tcp", 443), rule("udp", 51820), rule("tcp", 22)]},
                  "get-instance": {"instance": {"state": {"name": "stopping"}}}})
        rc, out = self.run_cli("aws", "stop", "tokyo"); self.assertEqual(rc, 0, out); self.assertNotIn("SyntaxError", out)
        self.assertIn(("close", "udp", 8444, 8445), self.changes()); self.assertNotIn(("close", "tcp", 22, 22), self.changes())
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 8444)]}, "get-instance": {"instance": {"state": {"name": "pending"}}}})
        self.run_cli("aws", "start", "tokyo"); self.assertIn(("open", "udp", 8444, 8445), self.changes())

    def test_snapshots_through_the_aws_cli(self):
        self.aws({"get-instance-snapshots": {"instanceSnapshots": [
            {"name": "vpnsync-tokyo-20260101-000000-ports", "fromInstanceName": "tokyo", "state": "available", "createdAt": "2026-01-01T00:00:00+00:00", "sizeInGb": 20},
            {"name": "vpnsync-tokyo-20260201-000000-install", "fromInstanceName": "tokyo", "state": "available", "createdAt": "2026-02-01T00:00:00+00:00", "sizeInGb": 20}]}})
        rc, out = self.run_cli("aws", "snapshots", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([l.split("\t")[1][-7:] for l in out.splitlines() if l.startswith("SNAPSHOT")], ["install", "0-ports"], out)

    def test_unknown_options_do_nothing(self):
        for args in (("aws", "static-ip", "tokyo", "--dryrun"), ("addon", "tokyo", "install", "tuic", "--prot", "1"), ("speed", "tokyo", "--gb", "1")):
            rc, out = self.run_cli(*args); self.assertNotEqual(rc, 0, args)
        self.assertEqual([l for l in self.log("aws") if "attach" in l or "allocate" in l or "create" in l], [])

    def test_addon_install_options_in_any_order(self):
        self.aws({"get-instance-port-states": OPEN}); self.ssh([["vpn-addon install", 0, ""]])
        rc, out = self.run_cli("addon", "tokyo", "install", "tuic", "--no-snapshot", "--port", "9999"); self.assertEqual(rc, 0, out)
        self.assertTrue(any("install tuic --port 9999" in l for l in self.log("ssh"))); self.assertFalse(any("create-instance-snapshot" in l for l in self.log("aws")))

    def test_a_dropped_connection_isnt_old_tools(self):
        self.ssh([["test -x", 255, ""]])
        rc, out = self.run_cli("usage", "tokyo"); self.assertNotEqual(rc, 0); self.assertIn("lost the connection", out)


class Other(CLI_):
    def test_expire(self):
        self.server("tokyo")
        for bad in ("soon", "", "2026-1-1", "30"):
            rc, out = self.run_cli("expire", "tokyo", "tv", bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        rc, out = self.run_cli("expire", "tokyo", "tv", "2026-12-31"); self.assertEqual(rc, 0, out)
        self.assertTrue(any("vpn-usage expire tv 2026-12-31 --tz " in l for l in self.log("ssh")), self.log("ssh"))
        self.run_cli("expire", "tokyo", "tv", "never"); self.assertTrue(any(json.loads(l)[2].endswith("vpn-usage expire tv never") for l in self.log("ssh")))

    def test_limits_list_devices_with_a_last_day(self):
        self.server("tokyo"); self.ssh([["vpn-usage report", 0, "USAGEAT\t1\t2026-11-30\nUSAGE\ttv\t1\t1\t1\t1\nUSAGE\tpc\t1\t1\t1\t1\nEXPIRY\ttv\t2026-12-31\nEXPIRY\tguest\t2026-11-01\nPAUSED\tguest\texpired\t2026-11-02\n"]])
        rc, out = self.run_cli("limits", "tokyo"); self.assertIn("active, until 2026-12-31", out); self.assertIn("expired after 2026-11-01", out); self.assertNotIn("pc ", out)

    def test_alert_secrets_stay_out_of_arguments(self):
        self.server("tokyo")
        rc, out = self.run_cli("alerts", "tokyo", "set", "telegram", "--lang", "zh-Hans", stdin="12345:secrettoken\n42"); self.assertEqual(rc, 0, out)
        self.assertNotIn("secrettoken", "".join(self.log("ssh"))); self.assertNotIn("secrettoken", out)
        self.assertEqual(json.loads(self.get(self.fake + "/stdin")), {"kind": "telegram", "label": "tokyo", "lang": "zh-Hans", "token": "12345:secrettoken", "chat": "42"})
        for bad in (("set",), ("set", "mail"), ("nope",), ("test", "x"), ("set", "ntfy", "--lang", "fr")):
            rc, out = self.run_cli("alerts", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)

    def test_geo_lookup(self):
        os.makedirs(self.conf + "/geo"); self.put(self.conf + "/geo/ipv4-num.csv", "16909056,16909311,AU\n")
        self.assertEqual(self.run_cli("geo", "lookup", "1.2.3.08"), (0, "COUNTRY=AU\n"))
        rc, out = self.run_cli("geo", "lookup", "1.2.3.999"); self.assertNotEqual(rc, 0); self.assertNotIn("no server named", out)


class Found(CLI_):
    def test_a_jump_server_with_spaces_in_its_paths(self):
        self.server("osaka", host="203.0.113.5"); self.server("tokyo", extra='JUMP=osaka\nPRIVATE_IP=10.0.0.2\n')
        self.run_cli("status", "tokyo")
        opts = [o for l in self.log("ssh") for o in json.loads(l)[1]]
        proxy = next(o for o in opts if o.startswith("ProxyCommand="))[13:]
        words = subprocess.run(["/bin/sh", "-c", "printf '%s\\n' " + proxy], stdout=subprocess.PIPE, universal_newlines=True, check=True).stdout.splitlines()
        self.assertIn(self.conf + "/keys/osaka.pem", words); self.assertIn('UserKnownHostsFile="%s/known_hosts"' % self.conf, words)
        # what ssh itself makes of the list of files
        mine = next(o for o in opts if o.startswith("UserKnownHostsFile="))
        g = subprocess.run(["/usr/bin/ssh", "-F", "/dev/null", "-G", "-o", mine, "x"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True).stdout
        self.assertIn("userknownhostsfile %s/known_hosts\n" % self.conf, g)

    def test_an_addon_goes_when_the_ports_cant_be_read(self):
        self.server("tokyo"); self.ssh([["vpn-status", 1, ""], ["vpn-addon uninstall", 0, "REMOVED=tuic\n"]])
        rc, out = self.run_cli("addon", "tokyo", "uninstall", "tuic"); self.assertEqual(rc, 0, out); self.assertIn("REMOVED=tuic", out)

    def test_a_second_port_without_the_first_says_why(self):
        self.server("tokyo"); self.ssh([["vpn-openvpn-fallback status", 0, "FALLBACK\toff\n"], ["vpn-status", 0, "SNAPSHOT\n"]])
        rc, out = self.run_cli("ports", "fallback", "tokyo", "on", "--no-snapshot"); self.assertNotEqual(rc, 0); self.assertIn("couldn't read OpenVPN's port", out)

    def test_names_that_mean_something_to_ports(self):
        for n in ("set", "open", "fallback"):
            rc, out = self.run_cli("server", "add", n, "--host", "203.0.113.1", "--key", self.key, "--hostkey-line", HOSTKEY % "x")
            self.assertNotEqual(rc, 0); self.assertIn("pick another", out)

    def test_aws_options_that_dont_apply(self):
        self.server("tokyo", region="ap-northeast-1")
        for bad in (("state", "tokyo", "--dry-run"), ("stop", "tokyo", "--wait"), ("start", "tokyo", "--dry-run"), ("state", "tokyo", "--wait")):
            rc, out = self.run_cli("aws", *bad); self.assertNotEqual(rc, 0, bad); self.assertIn("for s", out)
        rc, out = self.run_cli("aws", "stop", "tokyo", "--keep-ports", "--dry-run"); self.assertEqual(rc, 0, out); self.assertIn("leave the Lightsail firewall", out)
        self.assertEqual(self.log("aws"), [])


class Backup(CLI_):
    PW = "correct horse battery"
    MANIFEST = ("format 1\ncreated 2026-11-30T00:00:00Z\nendpoint 203.0.113.1\ndns 3\nopenvpn tcp 443 10.8.0.0\nsecond udp 1194\n"
                "wireguard 51820 10.7.0\naddon hysteria2 8444\nleft-out AdGuard Home\ndevice phone\ndevice tv\n")

    def archive(self, manifest=MANIFEST, first="manifest"):
        d = tempfile.mkdtemp(dir=self.tmp.name)
        for n, text in (("manifest", manifest), ("secret", "-----BEGIN PRIVATE KEY-----\n" * 50)): self.put(os.path.join(d, n), text)
        tgz = os.path.join(self.tmp.name, "b.tgz")
        subprocess.run(["tar", "--format", "ustar", "-czf", tgz, "-C", d, first, "secret" if first == "manifest" else "manifest"],
                       check=True, env={"COPYFILE_DISABLE": "1", "PATH": "/usr/bin:/bin"})
        return tgz

    def make(self, **kw):
        tgz = self.archive(**kw); self.server("tokyo"); self.ssh([["vpn-backup create", 0, "@" + tgz]])
        f = os.path.join(self.home, "my backup")
        rc, out = self.run_cli("backup", "tokyo", f, stdin=self.PW + "\n")
        return f, rc, out

    def bundle(self):
        d = self.home + "/.local/share/vpn-sync/server"; os.makedirs(d); self.put(d + "/install.sh", "")

    def restore_rules(self, have="checked\n", result="RESTORED=x\n", rc=0):
        self.ssh([["echo checked", 0, have], ["install.sh", 0, "SETUP_OK\n"], ["vpn-backup restore", rc, result]] + self.profiles({"phone": "x"}))

    def test_a_backup_is_encrypted_and_private(self):
        f, rc, out = self.make(); self.assertEqual(rc, 0, out)
        self.assertIn("devices: phone, tv", out); self.assertIn("not in it: AdGuard Home", out)
        with open(f, "rb") as h: data = h.read()
        self.assertTrue(data.startswith(b"VPNSYNC-BACKUP 1\n")); self.assertNotIn(b"PRIVATE KEY", data); self.assertNotIn(b"manifest", data)
        self.assertEqual(os.stat(f).st_mode & 0o777, 0o600)
        self.assertEqual([n for n in os.listdir(self.home) if ".new." in n], [])
        self.assertNotIn(self.PW, out + "".join(self.log("ssh")))
        rc, out = self.run_cli("backup", "--show", f, stdin=self.PW + "\n"); self.assertEqual(rc, 0, out); self.assertIn("OpenVPN on TCP 443", out)

    def test_wrong_passphrase_or_changed_file(self):
        f, rc, out = self.make()
        rc, out = self.run_cli("backup", "--show", f, stdin="wrong horse battery\n"); self.assertNotEqual(rc, 0); self.assertIn("wrong passphrase", out)
        with open(f, "rb") as h: data = h.read()
        for at in (20, 40, len(data) // 2, len(data) - 1):      # the salt, openssl's salt, the text, the HMAC
            bad = bytearray(data); bad[at] ^= 1
            with open(f + "2", "wb") as h: h.write(bad)
            rc, out = self.run_cli("backup", "--show", f + "2", stdin=self.PW + "\n"); self.assertNotEqual(rc, 0, at)
        with open(f + "2", "wb") as h: h.write(data[:-10])
        rc, out = self.run_cli("backup", "--show", f + "2", stdin=self.PW + "\n"); self.assertNotEqual(rc, 0)
        self.put(f + "3", "hello"); rc, out = self.run_cli("backup", "--show", f + "3", stdin=self.PW + "\n"); self.assertIn("not a VPN Sync backup", out)

    def test_an_incomplete_backup_is_not_kept(self):
        tgz = self.archive()
        with open(tgz, "rb") as h: data = h.read()
        with open(tgz, "wb") as h: h.write(data[:-40])
        self.server("tokyo"); f = self.home + "/b"
        for rule in (["vpn-backup create", 0, "@" + tgz], ["vpn-backup create", 1, ""], ["vpn-backup create", 255, "@" + self.archive(first="secret")]):
            self.ssh([rule]); rc, out = self.run_cli("backup", "tokyo", f, stdin=self.PW + "\n")
            self.assertNotEqual(rc, 0, out); self.assertFalse(os.path.exists(f)); self.assertEqual([n for n in os.listdir(self.home) if n.startswith("b.")], [])

    def test_a_backup_never_replaces_a_file(self):
        self.server("tokyo"); f = self.home + "/b"; self.put(f, "mine")
        rc, out = self.run_cli("backup", "tokyo", f, stdin=self.PW + "\n"); self.assertNotEqual(rc, 0); self.assertEqual(self.get(f), "mine"); self.assertEqual(self.log("ssh"), [])

    def test_passphrase_rules(self):
        self.server("tokyo")
        for pw in ("", "short\n"):
            rc, out = self.run_cli("backup", "tokyo", self.home + "/b", stdin=pw); self.assertNotEqual(rc, 0, pw); self.assertIn("passphrase", out)
        self.assertEqual(self.log("ssh"), [])

    def test_restore_sets_up_a_fresh_server(self):
        f, rc, out = self.make(); self.bundle(); self.restore_rules(); self.put(self.fake + "/ssh.log", "")
        rc, out = self.run_cli("restore", "tokyo", f, stdin=self.PW + "\n"); self.assertEqual(rc, 0, out)
        cmds = [json.loads(l)[2] for l in self.log("ssh")]
        self.assertTrue(any("install.sh --openvpn-proto tcp --openvpn-port 443 --wireguard-port 51820 --dns 3 --client restoring;" in c for c in cmds), cmds)
        with open(self.fake + "/restored", "rb") as a, open(os.path.join(self.tmp.name, "b.tgz"), "rb") as b: self.assertEqual(a.read(), b.read())
        self.assertNotIn(self.PW, out + "".join(cmds)); self.assertEqual(os.listdir(self.home + "/tmp"), [])

    def test_restore_leaves_a_server_with_vpns_alone(self):
        f, rc, out = self.make(); self.bundle(); self.restore_rules(have="/etc/wireguard/wg0.conf\nchecked\n")
        rc, out = self.run_cli("restore", "tokyo", f, stdin=self.PW + "\n"); self.assertNotEqual(rc, 0); self.assertIn("--replace", out)
        self.assertFalse(any("install.sh" in l or "vpn-backup restore" in l for l in self.log("ssh")))
        rc, out = self.run_cli("restore", "tokyo", f, "--replace", stdin=self.PW + "\n"); self.assertEqual(rc, 0, out)
        self.restore_rules(have=""); rc, out = self.run_cli("restore", "tokyo", f, stdin=self.PW + "\n"); self.assertNotEqual(rc, 0); self.assertIn("couldn't check", out)

    def test_a_restore_that_stops_is_reported(self):
        f, rc, out = self.make(); self.bundle()
        for result, code in (("OpenVPN: 2 device(s)\n", 0), ("RESTORED=x\n", 255)):
            self.restore_rules(result=result, rc=code); rc, out = self.run_cli("restore", "tokyo", f, stdin=self.PW + "\n")
            self.assertNotEqual(rc, 0, out); self.assertIn("didn't finish", out)

    def test_a_manifest_cant_run_commands(self):
        for line in ("openvpn tcp 443;id 10.8.0.0", "openvpn $(id) 443 x", "wireguard 1;id x"):
            f, rc, out = self.make(manifest="format 1\n" + line + "\n"); self.assertEqual(rc, 0, out)
            if not os.path.isdir(self.home + "/.local"): self.bundle()
            self.restore_rules(); rc, out = self.run_cli("restore", "tokyo", f, stdin=self.PW + "\n"); self.assertNotEqual(rc, 0, out)
            self.assertFalse(any("install.sh" in l for l in self.log("ssh"))); os.remove(f)

    def test_asks_twice_on_a_terminal(self):
        import pty, select
        self.server("tokyo"); self.ssh([["vpn-backup create", 0, "@" + self.archive()]])
        env = {"PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.home, "TMPDIR": self.home + "/tmp", "FAKE": self.fake, "VPNSYNC_NO_MUX": "1", "VPNSYNC_RETRY": "0"}
        for second, good in ((self.PW, True), ("something else", False)):
            f = self.home + "/tty%d" % good; m, s = pty.openpty()
            p = subprocess.Popen(["/bin/bash", CLI, "backup", "tokyo", f], stdin=s, stdout=s, stderr=s, env=env, close_fds=True, start_new_session=True); os.close(s)
            text, answers = "", [("characters): ", self.PW), ("again: ", second)]
            while True:
                if not select.select([m], [], [], 30)[0]: break
                try: b = os.read(m, 4096)
                except OSError: break
                if not b: break
                text += b.decode("utf-8", "replace")
                if answers and text.endswith(answers[0][0]): os.write(m, (answers.pop(0)[1] + "\n").encode())
            os.close(m); self.assertEqual(p.wait(30) == 0, good, text); self.assertEqual(os.path.exists(f), good); self.assertNotIn(self.PW, text)


OLD_HELP = "vpn-usage — per-device data usage, limits and pausing.\n\n  vpn-usage collect   x\n  vpn-usage show [name]   x\n  vpn-usage report\n"
NASTY = "A's \"TV\" $HOME `id` $(id);id&|>x \\ *! 客厅"


class Calls(CLI_):
    def setUp(self):
        super().setUp()
        self.server("tokyo")

    def cmds(self, part=""):
        return [c for c in (json.loads(l)[2] for l in self.log("ssh")) if part in c]

    def words(self, cmd, tool):
        """what the server's shell makes of it"""
        assert tool in cmd, cmd
        out = []
        for sh in ("/bin/sh", "/bin/bash", "/bin/zsh"):
            out.append(subprocess.run([sh, "-c", cmd.replace("/usr/local/sbin/" + tool, "printf '%s\\0'")], stdout=subprocess.PIPE, check=True, env={"PATH": "/usr/bin:/bin"}).stdout.decode().split("\0")[:-1])
        self.assertEqual(out[0], out[1]); self.assertEqual(out[0], out[2])
        return out[0]


class Devices(Calls):
    def test_text_reaches_the_server_as_it_is(self):
        rc, out = self.run_cli("label", "tokyo", "tv", NASTY); self.assertEqual(rc, 0, out)
        self.assertEqual(self.words(self.cmds("vpn-usage label")[0], "vpn-usage"), ["label", "tv", NASTY])
        rc, out = self.run_cli("person", "tokyo", "set", "tv", NASTY); self.assertEqual(rc, 0, out)
        self.assertEqual(self.words(self.cmds("vpn-usage person")[0], "vpn-usage"), ["person", "tv", NASTY])
        for args, want in ((("limit", NASTY, "--daily", "5GB", "--action", "pause"), ["person-limit", NASTY, "--daily", "5GB", "--action", "pause"]),
                           (("expire", NASTY, "30d"), ["person-expire", NASTY, "30d"]), (("expire", NASTY, "never"), ["person-expire", NASTY, "never"]),
                           (("limit", NASTY, "--clear"), ["person-limit", NASTY, "--clear"]),
                           (("pause", NASTY), ["person-pause", NASTY]), (("resume", NASTY), ["person-resume", NASTY])):
            self.put(self.fake + "/ssh.log", "")
            rc, out = self.run_cli("person", "tokyo", *args); self.assertEqual(rc, 0, out)
            got = self.words(self.cmds("vpn-usage person-")[0], "vpn-usage")
            if "--daily" in args or "30d" in args: self.assertEqual(got[-2], "--tz"); got = got[:-2]
            self.assertEqual(got, want)

    def test_single_quotes_and_c_locale(self):
        for t in ("'", "''''", "'; id; '", "a'b'c", "-x"[1:], "\\'"):
            self.put(self.fake + "/ssh.log", ""); rc, out = self.run_cli("label", "tokyo", "tv", t); self.assertEqual(rc, 0, out)
            self.assertEqual(self.words(self.cmds("vpn-usage label")[0], "vpn-usage"), ["label", "tv", t])
        self.lang = "C"; self.put(self.fake + "/ssh.log", "")
        rc, out = self.run_cli("label", "tokyo", "tv", "客厅" * 20); self.assertEqual(rc, 0, out)
        self.assertEqual(self.words(self.cmds("vpn-usage label")[0], "vpn-usage"), ["label", "tv", "客厅" * 20])

    def test_text_is_trimmed_and_checked_here(self):
        rc, out = self.run_cli("label", "tokyo", "tv", "  Living room "); self.assertEqual(rc, 0, out)
        self.assertEqual(self.words(self.cmds("vpn-usage label")[0], "vpn-usage")[2], "Living room")
        self.put(self.fake + "/ssh.log", "")
        for bad in ("", "   ", "-x", "@x", " @x", "a\tb", "a\nb", "a\x1b[31m", "x" * 41, "客" * 41, "a b", b"\xff\xfe"):
            for args in (("label", "tokyo", "tv", bad), ("person", "tokyo", "set", "tv", bad), ("person", "tokyo", "pause", bad)):
                rc, out = self.run_cli(*args); self.assertNotEqual(rc, 0, (args, out)); self.assertIn("1 to 40", out)
        for bad in (("label", "tokyo", "tv"), ("label", "tokyo", "tv", "Living", "room"), ("label", "tokyo", "t v", "x"), ("person", "tokyo", "set", "tv"),
                    ("person", "tokyo", "set", "$(id)", "x"), ("person", "tokyo", "limit", "Al"), ("person", "tokyo", "limit", "Al", "--daily", "x;id"),
                    ("person", "tokyo", "expire", "Al", "soon"), ("person", "tokyo", "what"), ("person", "tokyo", "list", "x"), ("person",), ("label",)):
            rc, out = self.run_cli(*bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])

    def test_label_and_person_can_be_taken_away(self):
        self.run_cli("label", "tokyo", "tv", "--clear"); self.assertEqual(self.words(self.cmds("vpn-usage label")[0], "vpn-usage"), ["label", "tv", "--clear"])
        self.run_cli("person", "tokyo", "set", "tv", "none"); self.assertEqual(self.words(self.cmds("vpn-usage person")[0], "vpn-usage"), ["person", "tv", "none"])

    def test_cap(self):
        rc, out = self.run_cli("cap", "tokyo", "tv", "--down", "20", "--up", "0.5"); self.assertEqual(rc, 0, out)
        self.assertIn("/usr/local/sbin/vpn-usage cap tv --down 20 --up 0.5", self.cmds())
        rc, out = self.run_cli("cap", "tokyo", "tv", "--clear"); self.assertIn("/usr/local/sbin/vpn-usage cap tv --clear", self.cmds())
        self.put(self.fake + "/ssh.log", "")
        for bad in ((), ("--down",), ("--down", "0.05"), ("--down", "10001"), ("--down", "-1"), ("--down", "1;id"), ("--clear", "--down", "1"), ("20",), ("--down", "1", "x")):
            rc, out = self.run_cli("cap", "tokyo", "tv", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])

    def test_hours(self):
        for given, want in (("1-5 07:00-22:00;6-7 08:00-23:30", None), (" 1-5 07:00 - 22:00 ; 6 - 7 08:00-24:00 ", "1-5 07:00-22:00;6-7 08:00-24:00"), ("7 22:00-06:00", None),
                            (";".join(["1 00:00-01:00"] * 7), None)):
            self.put(self.fake + "/ssh.log", ""); rc, out = self.run_cli("hours", "tokyo", "tv", given); self.assertEqual(rc, 0, out)
            got = self.words(self.cmds("vpn-usage hours")[0], "vpn-usage"); self.assertEqual(got[:3], ["hours", "tv", want or given]); self.assertEqual(got[3], "--tz")
        self.run_cli("hours", "tokyo", "tv", "always"); self.assertIn("/usr/local/sbin/vpn-usage hours tv always", self.cmds())
        self.put(self.fake + "/ssh.log", "")
        for bad in ("", "0 07:00-08:00", "8 07:00-08:00", "1 7:00-8:00", "1 24:00-08:00", "1 07:00-24:30", "1 07:60-08:00", "1-5", "Always", "1 07:00-08:00;", "1 07:00-08:00; id",
                    ";".join(["1 00:00-01:00"] * 8), "1 07:00-08:00\n2 07:00-08:00"):
            rc, out = self.run_cli("hours", "tokyo", "tv", bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])

    def test_old_tools_say_so_and_other_errors_keep_their_code(self):
        self.ssh([["test -x", 0, ""], ["vpn-usage (label|person|cap|hours)", 64, OLD_HELP]])
        for a in (("label", "tokyo", "tv", "x"), ("cap", "tokyo", "tv", "--clear"), ("hours", "tokyo", "tv", "always"), ("person", "tokyo", "pause", "Al")):
            rc, out = self.run_cli(*a); self.assertEqual(rc, 1, out); self.assertIn("too old", out); self.assertNotIn("vpn-usage collect", out)
        for code, text in ((64, "usage: vpn-usage label <device> <text>\n"), (66, "no device named tv\n"), (70, "this kernel can't\n"), (75, "busy\n")):
            self.ssh([["test -x", 0, ""], ["vpn-usage label", code, text]]); rc, out = self.run_cli("label", "tokyo", "tv", "x"); self.assertEqual(rc, code); self.assertIn(text, out)
        self.ssh([["test -x", 0, ""], ["vpn-usage label", 255, ""]]); rc, out = self.run_cli("label", "tokyo", "tv", "x"); self.assertIn("lost the connection", out)

    REPORT = ("USAGEAT\t1\t2026-11-30\nUSAGE\ttv\t1073741824\t0\t1073741824\t0\nUSAGE\tphone\t0\t0\t0\t0\nUSAGE\tpc\t1\t1\t1\t1\nUSAGE\told\t1\t1\t1\t1\nPERSON\ttv\tAlex 陈\nPERSON\tphone\tAlex 陈\n"
              "PLIMIT\tAlex 陈\t2147483648\t0\tpause\nPEXPIRY\tAlex 陈\t2026-12-31\nEXPIRY\tphone\t2026-12-01\nLABEL\ttv\tLiving room\nLABEL\tpc\tDesk\nCAP\tphone\t20000\t500\nHOURS\tpc\t1-5 07:00-22:00\n"
              "PAUSED\tpc\thours\t2026-11-30\nPAUSED\ttv\tdaily\t2026-11-30\tAlex 陈\n")

    def test_the_usage_table(self):
        self.ssh([["vpn-usage report", 0, self.REPORT]])
        for self.lang in ("en_US.UTF-8", "C"):
            rc, out = self.run_cli("usage", "tokyo"); self.assertEqual(rc, 0, out)
            row = {l.split()[0]: l for l in out.splitlines()}
            self.assertIn("paused until midnight (Alex 陈), until 2026-12-31 (Alex 陈)  [Living room, Alex 陈]", row["tv"])
            self.assertIn("active, until 2026-12-01, at most 20 down 0.5 up Mbit/s  [Alex 陈]", row["phone"])
            self.assertIn("outside its hours, hours 1-5 07:00-22:00  [Desk]", row["pc"]); self.assertTrue(row["old"].endswith("active"), row["old"])
        rc, out = self.run_cli("limits", "tokyo"); self.assertNotIn("old ", out); self.assertIn("pc ", out)
        rc, raw = self.run_cli("usage", "tokyo", "--raw"); self.assertIn(self.REPORT.strip(), raw)

    def test_the_list_of_people(self):
        self.ssh([["vpn-usage report", 0, self.REPORT]])
        for a in (("person", "tokyo"), ("person", "tokyo", "list")):
            rc, out = self.run_cli(*a); self.assertEqual(rc, 0, out)
            self.assertRegex(out.splitlines()[-1], r"1 GB +1 GB +2 GB/day, pause +50% of day +2026-12-31 +Alex 陈: tv, phone")
        self.ssh([["vpn-usage report", 0, "USAGEAT\t1\t2026-11-30\n"]]); rc, out = self.run_cli("person", "tokyo"); self.assertEqual(rc, 0); self.assertIn("no people yet", out)


class Upkeep(Calls):
    def test_status_and_check(self):
        text = "REBOOT\t1\nSECURITY\t2\nUPTIME\t99\nUPDATE\txray\tXray\t26.1\t26.2\t1\nUPDATE\tsing-box\tsing-box\t1.1\t1.1\t0\n"
        self.ssh([["vpn-update (status|check)", 0, text], ["test -x", 0, ""]])
        for a, cmd in (((), "status"), (("status",), "status"), (("check",), "check"), (("check", "--now"), "check --now")):
            rc, out = self.run_cli("update", "tokyo", *a); self.assertEqual(rc, 0, out); self.assertIn(text, out); self.assertIn("/usr/local/sbin/vpn-update " + cmd, self.cmds())
            self.assertIn("apply xray", out); self.assertNotIn("apply sing-box", out); self.assertIn("2 security updates", out)

    def test_apply(self):
        self.ssh([["vpn-update apply", 0, "downloading\nUPDATED\txray\t1\t2\nCURRENT\tsing-box\t3\n"], ["test -x", 0, ""]])
        rc, out = self.run_cli("update", "tokyo", "apply", "all"); self.assertEqual(rc, 0, out)
        self.assertIn("\nUPDATED\txray\t1\t2\n", out); self.assertIn("\nCURRENT\tsing-box\t3\n", out); self.assertIn("  server: downloading", out)
        for code in (1, 70, 75):
            self.ssh([["vpn-update apply", code, "put back\n"], ["test -x", 0, ""]]); rc, out = self.run_cli("update", "tokyo", "apply", "xray"); self.assertEqual(rc, code, out); self.assertIn("put back", out)
        self.ssh([["vpn-update apply", 255, ""], ["test -x", 0, ""]]); rc, out = self.run_cli("update", "tokyo", "apply", "xray"); self.assertIn("lost the connection", out)

    def test_the_tools_version(self):
        lib = self.home + "/.local/share/vpn-sync/server/lib"; os.makedirs(lib); self.put(lib + "/VERSION", "1.10.0\n")
        for theirs, said in (("1.10.0", None), ("1.9.3", "server tools: 1.9.3, this Mac has 1.10.0"), ("-", "server tools: -"), (None, "from before 1.2.0"), ("1.10.1", "newer than this Mac's")):
            self.ssh([["vpn-update status", 0, "REBOOT\t0\n" + ("TOOLS\t%s\n" % theirs if theirs else "")], ["test -x", 0, ""]])
            rc, out = self.run_cli("update", "tokyo"); self.assertEqual(rc, 0, out)
            if said: self.assertIn(said, out)
            else: self.assertNotIn("server tools", out)

    def test_updating_the_tools_keeps_the_vpns(self):
        b = self.home + "/.local/share/vpn-sync/server"; os.makedirs(b); self.put(b + "/install.sh", "")
        self.ssh(self.profiles({"tv": "1"})); rc, out = self.run_cli("update", "tokyo", "tools"); self.assertEqual(rc, 0, out)
        self.assertIn("install.sh --no-openvpn --no-wireguard;", "\n".join(self.log("ssh")))
        self.assertNotEqual(self.run_cli("update", "tokyo", "tools", "x")[0], 0)

    def test_what_isnt_counted_is_said(self):
        self.ssh([["vpn-usage report", 0, "USAGEAT\t1\t2026-11-30\nUSAGE\ttv\t1\t1\t1\t1\nUNCOUNTED\ttuic\nUNCOUNTED\thysteria2\n"], ["test -x", 0, ""]])
        rc, out = self.run_cli("usage", "tokyo"); self.assertIn("(not counted: tuic, hysteria2)", out)

    def test_bad_arguments_and_old_tools(self):
        for bad in (("apply",), ("apply", "nginx"), ("apply", "xray;id"), ("status", "x"), ("check", "x"), ("nope",)):
            rc, out = self.run_cli("update", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        self.ssh([["test -x", 1, ""]])
        for a in (("update", "tokyo"), ("rekey", "tokyo", "tv"), ("ssh-port", "tokyo", "status"), ("networks", "tokyo")):
            rc, out = self.run_cli(*a); self.assertNotEqual(rc, 0); self.assertIn("too old", out)


class Rekey(Calls):
    def test_new_keys_then_a_sync(self):
        self.ssh([["test -x", 0, ""], ["vpn-rekey tv", 0, "removed\nREKEYED=tv\n"]] + self.profiles({"tv": "new"}))
        rc, out = self.run_cli("rekey", "tokyo", "tv"); self.assertEqual(rc, 0, out); self.assertEqual(out.splitlines()[-1], "REKEYED=tv")
        self.assertIn("new", self.get(self.home + "/Desktop/tokyo-203.0.113.1/WireGuard/tv.conf"))
        c = self.cmds(); self.assertLess(c.index("/usr/local/sbin/vpn-rekey tv"), c.index("/usr/local/sbin/vpn-export-profiles"))

    def test_the_name_exactly(self):
        for bad in ((), ("tv", "x"), ("t v",), ("tv ",), ("*",), ("--all",), ("",), ("tv;id",)):
            rc, out = self.run_cli("rekey", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.cmds("vpn-rekey"), [])

    def test_half_way_still_syncs_and_fails(self):
        self.ssh([["test -x", 0, ""], ["vpn-rekey tv", 70, "tv was removed but couldn't be added again\n"]] + self.profiles({"pc": "x"}))
        rc, out = self.run_cli("rekey", "tokyo", "tv"); self.assertEqual(rc, 70, out); self.assertIn("couldn't be added again", out); self.assertNotIn("REKEYED", out)
        self.assertEqual(os.listdir(self.home + "/Desktop/tokyo-203.0.113.1/WireGuard"), ["pc.conf"])
        self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""], ["vpn-rekey tv", 66, "no device named tv\n"]] + self.profiles({"pc": "x"})); rc, out = self.run_cli("rekey", "tokyo", "tv"); self.assertEqual(rc, 66); self.assertEqual(self.cmds("vpn-export"), [])
        self.ssh([["test -x", 0, ""], ["vpn-rekey tv", 0, ""]] + self.profiles({"pc": "x"})); rc, out = self.run_cli("rekey", "tokyo", "tv"); self.assertEqual(rc, 1, out)

    def test_a_lost_connection(self):
        self.ssh([["test -x", 0, ""], ["vpn-rekey tv", 255, ""]]); rc, out = self.run_cli("rekey", "tokyo", "tv"); self.assertNotEqual(rc, 0); self.assertIn("isn't known", out)


class SSHPort(Firewall):
    def ports(self, opened=()):
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 22)] + [rule("tcp", p) for p in opened]}})

    def setUp(self):
        super().setUp(); self.ports(); self.record = self.conf + "/tokyo.ssh-port"

    def note(self):
        return self.get(self.record).split() if os.path.exists(self.record) else []

    def on(self, *args, rc=0, text="SSHPORT on 8447\n", more=()):
        self.ssh([["test -x", 0, ""], ["vpn-ssh-port status", 0, "SSHPORT\toff\n", "once"], ["vpn-ssh-port on", rc, text], *more])
        return self.run_cli("ssh-port", "tokyo", "on", *args)

    def test_on_opens_the_port_first(self):
        rc, out = self.on(); self.assertEqual(rc, 0, out); self.assertIn("\nSSHPORT\ton\t8447\n", "\n" + out); self.assertIn("answers on port 8447", out)
        self.assertEqual(self.changes(), [("open", "tcp", 8447, 8447)]); self.assertEqual(self.note(), ["8447"])
        self.assertIn("ALT_PORT=8447\n", self.get(self.conf + "/tokyo.conf")); self.assertTrue(any(json.loads(l)[2].endswith("vpn-ssh-port on 8447") for l in self.log("ssh")))

    def test_a_refusal_closes_it_again(self):
        self.ports([])
        rc, out = self.on("9000", rc=1, text="port 9000 is in use\n"); self.assertNotEqual(rc, 0); self.assertIn("in use", out)
        self.assertEqual(self.changes()[0], ("open", "tcp", 9000, 9000)); self.assertNotIn("ALT_PORT", self.get(self.conf + "/tokyo.conf"))

    def test_a_refusal_closes_it_out_of_a_merged_range(self):
        # Lightsail merges 8447 with the 8446 that was there, so the answer to reading it changes
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 22), rule("tcp", 8446)]}})
        fake = self.fake + "/aws.json"
        merged = json.dumps({"get-instance-port-states": {"portStates": [rule("tcp", 22), rule("tcp", 8446, 8447)]}})
        self.ssh([["test -x", 0, ""], ["vpn-ssh-port status", 0, "SSHPORT\toff\n"], ["vpn-ssh-port on", 1, "no\n"]])
        real = os.path.join(FAKE, "ssh"); was = self.get(real)
        self.put(real, was.replace("sys.exit(rc)", "if 'vpn-ssh-port on' in cmd: open(%r, 'w').write(%r)\n        sys.exit(rc)" % (fake, merged)))
        try: rc, out = self.run_cli("ssh-port", "tokyo", "on")
        finally: self.put(real, was)
        self.assertNotEqual(rc, 0, out)
        self.assertEqual(self.changes(), [("open", "tcp", 8447, 8447), ("close", "tcp", 8446, 8447), ("open", "tcp", 8446, 8446)]); self.assertEqual(self.note(), [])

    def test_a_port_that_was_open_stays(self):
        self.ports([8447]); rc, out = self.on(); self.assertEqual(rc, 0, out); self.assertEqual(self.note(), [])
        rc, out = self.off(); self.assertEqual(rc, 0, out); self.assertEqual(self.changes(), []); self.assertNotIn("ALT_PORT", self.get(self.conf + "/tokyo.conf"))

    def off(self, rc=0, more=(), status="SSHPORT\ton\t8447\n"):
        self.ssh([["test -x", 0, ""], ["vpn-ssh-port status", 0, status], ["vpn-ssh-port off", rc, "done\n"], *more])
        return self.run_cli("ssh-port", "tokyo", "off")

    def test_off_closes_what_on_opened(self):
        self.on(); self.ports([8447]); self.put(self.fake + "/aws.log", "")
        rc, out = self.off(); self.assertEqual(rc, 0, out); self.assertEqual(self.changes(), [("close", "tcp", 8447, 8447)]); self.assertEqual(self.note(), [])
        self.assertNotIn("ALT_PORT", self.get(self.conf + "/tokyo.conf")); self.assertTrue(os.path.exists(self.record))

    def test_off_that_fails_changes_nothing(self):
        self.on(); self.ports([8447]); self.put(self.fake + "/aws.log", "")
        rc, out = self.off(rc=1); self.assertNotEqual(rc, 0); self.assertEqual(self.changes(), []); self.assertEqual(self.note(), ["8447"]); self.assertIn("ALT_PORT=8447", self.get(self.conf + "/tokyo.conf"))

    def test_off_when_it_is_off_already_still_tidies_up(self):
        self.on(); self.ports([8447]); self.put(self.fake + "/aws.log", "")
        rc, out = self.off(status="SSHPORT\toff\n"); self.assertEqual(rc, 0, out); self.assertEqual(self.changes(), [("close", "tcp", 8447, 8447)]); self.assertNotIn("ALT_PORT", self.get(self.conf + "/tokyo.conf"))

    def test_off_keeps_a_port_something_else_uses(self):
        self.on(); self.ports([8447]); self.put(self.fake + "/aws.log", "")
        rc, out = self.off(more=[["vpn-status", 0, "PORT\tcustom\ttcp\t8447\n"]]); self.assertEqual(rc, 0, out); self.assertEqual(self.changes(), [])

    def test_off_closes_every_port_it_noted(self):
        self.put(self.record, "9001\n9002\n8447\n"); self.ports([8447, 9001, 9002])
        rc, out = self.off(more=[["vpn-status", 0, "PORT\tcustom\ttcp\t9001\n"]]); self.assertEqual(rc, 0, out)
        self.assertEqual(self.changes(), [("close", "tcp", 9002, 9002), ("close", "tcp", 8447, 8447)]); self.assertEqual(self.note(), [])
        self.put(self.record, "9001\n9002\n"); self.server("tokyo")                     # not on Lightsail anymore: nothing to close
        rc, out = self.off(); self.assertEqual(rc, 0, out); self.assertEqual(self.note(), ["9001", "9002"])

    def test_a_refusal_keeps_the_notes_of_others(self):
        self.put(self.record, "9001\n9002\n"); real = os.path.join(FAKE, "ssh"); was = self.get(real)
        self.put(real, was.replace("sys.exit(rc)", "if 'vpn-ssh-port on' in cmd: open(%r, 'w').write(%r)\n        sys.exit(rc)" % (self.fake + "/aws.json", json.dumps({"get-instance-port-states": {"portStates": [rule("tcp", 8447)]}}))))
        try: rc, out = self.on(rc=1, text="no\n")
        finally: self.put(real, was)
        self.assertNotEqual(rc, 0); self.assertEqual(self.note(), ["9001", "9002"]); self.assertEqual(self.changes()[-1], ("close", "tcp", 8447, 8447))

    def test_off_not_over_the_port_itself(self):
        self.on(); self.blocked("203.0.113.1:22")
        rc, out = self.off(); self.assertNotEqual(rc, 0); self.assertIn("answers only on port 8447", out); self.assertFalse(any("vpn-ssh-port off" in l for l in self.log("ssh")))

    def test_on_again_repairs(self):
        self.ssh([["test -x", 0, ""], ["vpn-ssh-port status", 0, "SSHPORT\ton\t9001\n"]])
        rc, out = self.run_cli("ssh-port", "tokyo", "on"); self.assertEqual(rc, 0, out); self.assertIn("ALT_PORT=9001", self.get(self.conf + "/tokyo.conf")); self.assertEqual(self.changes(), [("open", "tcp", 9001, 9001)])
        self.assertFalse(any("vpn-ssh-port on" in l for l in self.log("ssh")))
        rc, out = self.run_cli("ssh-port", "tokyo", "on", "9002"); self.assertNotEqual(rc, 0); self.assertIn("turn it off first", out)

    def test_a_lost_connection(self):
        rc, out = self.on(rc=255, text="", more=[["vpn-ssh-port status", 0, "SSHPORT\ton\t8447\n"]]); self.assertEqual(rc, 0, out); self.assertIn("ALT_PORT=8447", self.get(self.conf + "/tokyo.conf"))
        os.remove(self.conf + "/tokyo.conf"); self.server("tokyo", region="ap-northeast-1"); self.put(self.fake + "/aws.log", "")
        for f in os.listdir(self.fake):
            if f.startswith("once-"): os.remove(self.fake + "/" + f)
        rc, out = self.on(rc=255, text="", more=[["vpn-ssh-port status", 0, "SSHPORT\toff\n"]]); self.assertNotEqual(rc, 0); self.assertNotIn("ALT_PORT", self.get(self.conf + "/tokyo.conf"))

    def test_without_a_lightsail_key_or_region(self):
        self.server("osaka"); self.ssh([["test -x", 0, ""], ["vpn-ssh-port status", 0, "SSHPORT\toff\n"]])
        rc, out = self.run_cli("ssh-port", "osaka", "on"); self.assertEqual(rc, 0, out); self.assertIn("provider's firewall", out); self.assertEqual(self.log("aws"), [])

    def test_status_and_bad_arguments(self):
        self.ssh([["test -x", 0, ""], ["vpn-ssh-port status", 0, "SSHPORT on 8447\n"]])
        rc, out = self.run_cli("ssh-port", "tokyo", "status"); self.assertEqual(rc, 0, out); self.assertIn("SSHPORT\ton\t8447\n", out); self.assertIn("--alt-port 8447", out)
        self.put(self.fake + "/ssh.log", "")
        for bad in ((), ("on", "22"), ("on", "70000"), ("on", "x"), ("on", "8447", "x"), ("off", "x"), ("status", "x")):
            rc, out = self.run_cli("ssh-port", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), []); self.assertEqual(self.changes(), [])
        self.ssh([["test -x", 0, ""], ["vpn-ssh-port status", 1, "broken\n"]])
        rc, out = self.run_cli("ssh-port", "tokyo", "on"); self.assertNotEqual(rc, 0); self.assertEqual(self.changes(), [])

    def test_the_second_port_isnt_a_vpn_port(self):
        self.ssh([["vpn-status", 0, STATUS + "PORT\tssh2\ttcp\t8447\n"], ["vpn-report show", 0, "REPORT\t1\nEND\n"]])
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 443), rule("tcp", 8447), rule("tcp", 22)]}, "get-instance": {"instance": {"state": {"name": "stopping"}}}})
        rc, out = self.run_cli("aws", "stop", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual(self.changes(), [("close", "tcp", 443, 443)])
        rc, out = self.run_cli("report", "tokyo", "--raw"); self.assertNotIn("8447", out)
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertNotIn("8447", out)
        rc, out = self.run_cli("ports", "tokyo"); self.assertRegex(out, r"SSH 2nd +TCP 8447")


class AltPort(Calls):
    def tried(self):
        return [(json.loads(l)[0].split("@")[1], json.loads(l)[1][json.loads(l)[1].index(self.conf + "/keys/tokyo.pem") + 1]) for l in self.log("ssh") if json.loads(l)[2] == "true"]

    def test_the_order(self):
        self.server("tokyo", extra="ALT_PORT=8447\n"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.9\n")
        self.blocked("203.0.113.9:22", "203.0.113.9:8447", "203.0.113.1:22")
        rc, out = self.run_cli("status", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("203.0.113.1 (port 8447)", out)
        self.assertEqual(self.tried(), [("203.0.113.9", "22"), ("203.0.113.9", "8447"), ("203.0.113.1", "22"), ("203.0.113.1", "8447")])
        opts = json.loads(self.log("ssh")[-1])[1]; self.assertIn("8447", opts); self.assertIn("HostKeyAlias=tokyo", opts)      # what follows uses it too
        self.assertIn("vpn-status", json.loads(self.log("ssh")[-1])[2])

    def test_none_without_one(self):
        self.blocked("203.0.113.1:22"); self.run_cli("status", "tokyo"); self.assertNotIn("8447", "".join(self.log("ssh")))
        self.assertEqual(self.tried(), [("203.0.113.1", "22"), ("10.8.0.1", "22")])

    def test_two_servers_in_one_run(self):
        self.server("tokyo", extra="ALT_PORT=8447\n"); self.server("osaka", host="203.0.113.5"); self.blocked("203.0.113.1:22"); self.ssh(self.profiles({"tv": "1"}))
        rc, out = self.run_cli("tokyo", "osaka"); self.assertEqual(rc, 0, out)
        self.assertEqual({o for l in self.log("ssh") for t, opts, c in [json.loads(l)] if "203.0.113.5" in t for o in opts if o in ("22", "8447")}, {"22"})

    def test_a_jump_server_that_is_blocked(self):
        self.server("osaka", host="203.0.113.5", extra="ALT_PORT=8500\n"); self.server("tokyo", host="", extra="JUMP=osaka\nPRIVATE_IP=10.0.0.2\nALT_PORT=8447\n"); self.blocked("203.0.113.5:22")
        rc, out = self.run_cli("status", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("10.0.0.2 via osaka (port 8500)", out)
        for l in self.log("ssh")[1:]:
            t, opts, cmd = json.loads(l); proxy = next(o for o in opts if o.startswith("ProxyCommand="))
            self.assertIn(" -p 8500 ", proxy); self.assertIn("HostKeyAlias=osaka", proxy); self.assertIn("22", opts)
        self.assertEqual(len(self.log("ssh")), 3)

    def test_connections_arent_shared_across_ports(self):
        self.no_mux = "0"; self.server("tokyo", extra="ALT_PORT=8447\n"); self.blocked("203.0.113.1:22"); self.run_cli("status", "tokyo")
        seen = set()
        for l in self.log("ssh")[:2]:
            t, opts, _ = json.loads(l); path = next(o for o in opts if o.startswith("ControlPath=")); port = "22" if "22" in opts else "8447"
            g = subprocess.run(["/usr/bin/ssh", "-F", "/dev/null", "-G", "-p", port, "-o", path, t], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True).stdout
            seen.add(next(x for x in g.splitlines() if x.startswith("controlpath")))
        self.assertEqual(len(seen), 2, seen)

    def test_edit_rename_remove(self):
        rc, out = self.run_cli("server", "edit", "tokyo", "--alt-port", "08447"); self.assertEqual(rc, 0, out); self.assertIn("ALT_PORT=8447\n", self.get(self.conf + "/tokyo.conf"))
        self.run_cli("server", "edit", "tokyo", "--user", "ubuntu"); self.assertIn("ALT_PORT=8447\n", self.get(self.conf + "/tokyo.conf"))
        self.put(self.conf + "/tokyo.ssh-port", "8447\n")
        self.run_cli("server", "rename", "tokyo", "osaka"); self.assertIn("ALT_PORT=8447\n", self.get(self.conf + "/osaka.conf")); self.assertEqual(self.get(self.conf + "/osaka.ssh-port"), "8447\n")
        for bad in ("0", "70000", "x", "8447x", ""):
            before = self.get(self.conf + "/osaka.conf"); rc, out = self.run_cli("server", "edit", "osaka", "--alt-port", bad)
            if bad: self.assertNotEqual(rc, 0, bad); self.assertEqual(self.get(self.conf + "/osaka.conf"), before)
        self.run_cli("server", "edit", "osaka", "--alt-port", "8447")
        self.run_cli("server", "edit", "osaka", "--alt-port", "none"); self.assertNotIn("ALT_PORT", self.get(self.conf + "/osaka.conf"))
        self.run_cli("server", "remove", "osaka"); self.assertEqual([f for f in os.listdir(self.conf) if f.startswith("osaka")], [])
        rc, out = self.run_cli("server", "add", "seoul", "--host", "203.0.113.2", "--key", self.key, "--hostkey-line", HOSTKEY % "x", "--alt-port", "8447"); self.assertEqual(rc, 0, out); self.assertIn("ALT_PORT=8447", self.get(self.conf + "/seoul.conf"))

    def test_the_new_words_arent_server_names(self):
        for n in ("update", "ssh-port", "rekey", "label", "person", "cap", "hours", "networks", "split"):
            rc, out = self.run_cli("server", "add", n, "--host", "203.0.113.1", "--key", self.key, "--hostkey-line", HOSTKEY % "x"); self.assertNotEqual(rc, 0, n); self.assertIn("pick another", out)
            rc, out = self.run_cli("--help"); self.assertIn("vpn-sync %s <server>" % n, out)


class Networks(Calls):
    TEXT = "HERE\t203.0.113.0/24\nNET\t203.0.113.0/24\twireguard\t5\t4\t900\t1795996800\tcuts\nNET\t198.51.100.0/24\topenvpn\t1\t1\t9\t1795996800\tfew\nEND\n"

    def test_networks(self):
        self.ssh([["test -x", 0, ""], ["vpn-report networks", 0, self.TEXT]])
        rc, out = self.run_cli("networks", "tokyo", "--raw"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(self.TEXT), out)
        rc, out = self.run_cli("networks", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertRegex(out, r"203\.0\.113\.0/24 +WireGuard +5 +4 .*then goes silent +<- this network"); self.assertRegex(out, r"198.*OpenVPN.*too few to tell\n")

    def test_the_address_is_the_one_the_server_sees(self):
        self.ssh([["test -x", 0, ""], ["vpn-report networks", 0, self.TEXT]]); self.run_cli("networks", "tokyo")
        cmd = self.cmds("vpn-report networks")[0].replace("/usr/local/sbin/vpn-report", "printf '%s '")
        for client, want in (("198.51.100.7 5022 22", "198.51.100.7"), ("2001:db8::1 1 22", "2001:db8::1"), (None, "x")):
            for sh in ("/bin/sh", "/bin/bash", "/bin/zsh"):
                env = {"PATH": "/usr/bin:/bin"}
                if client: env["SSH_CLIENT"] = client
                self.assertEqual(subprocess.run([sh, "-c", cmd], stdout=subprocess.PIPE, universal_newlines=True, env=env).stdout, "networks --at %s " % want)

    def test_old_tools_and_cut_answers(self):
        self.ssh([["test -x", 0, ""], ["vpn-report networks", 64, "invalid device name\n"]]); rc, out = self.run_cli("networks", "tokyo"); self.assertNotEqual(rc, 0); self.assertIn("too old", out)
        self.ssh([["test -x", 0, ""], ["vpn-report networks", 0, "HERE\t-\n"]]); rc, out = self.run_cli("networks", "tokyo", "--raw"); self.assertNotEqual(rc, 0)
        self.ssh([["test -x", 0, ""], ["vpn-report networks", 0, "HERE\t-\nEND\n"]]); rc, out = self.run_cli("networks", "tokyo"); self.assertEqual(rc, 0); self.assertIn("no connections", out)
        for bad in ((), ("tokyo", "--x"), ("tokyo", "--raw", "x")): self.assertNotEqual(self.run_cli("networks", *bad)[0], 0)


class Invite(Calls):
    URL = "https://203.0.113.1:8446/p/" + "a_-B" * 10

    def test_only_the_address(self):
        self.ssh([["test -x", 0, ""], ["vpn-sub invite", 0, "made a page for tv\n" + self.URL + "\n"]])
        rc, out = self.run_cli("sub", "tokyo", "invite", "tv"); self.assertEqual(rc, 0, out); self.assertEqual(out.splitlines()[-1], self.URL); self.assertNotIn("made a page", out)
        self.assertIn("/usr/local/sbin/vpn-sub invite tv --hours 24", self.cmds())
        self.run_cli("sub", "tokyo", "invite", "tv", "--hours", "048"); self.assertIn("/usr/local/sbin/vpn-sub invite tv --hours 48", self.cmds())
        for d, _, files in os.walk(self.home):
            for f in files: self.assertNotIn(self.URL, self.get(os.path.join(d, f)), f)
        self.assertNotIn(self.URL, "".join(self.log("ssh")))

    def test_the_others(self):
        self.ssh([["test -x", 0, ""], ["vpn-sub invites", 0, "INVITE\ttv\t1\t0\n"], ["vpn-sub uninvite tv", 0, "gone\n"]])
        rc, out = self.run_cli("sub", "tokyo", "invites"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("INVITE\ttv\t1\t0\n"))
        rc, out = self.run_cli("sub", "tokyo", "uninvite", "tv"); self.assertEqual(rc, 0, out); self.assertIn("gone", out)
        self.ssh([["test -x", 0, ""]]); rc, out = self.run_cli("sub", "tokyo", "invites"); self.assertEqual(rc, 0, out)

    def test_errors(self):
        for bad in (("invite",), ("invite", "t v"), ("invite", "tv", "--hours"), ("invite", "tv", "--hours", "0"), ("invite", "tv", "--hours", "169"), ("invite", "tv", "--hours", "1", "x"), ("invite", "tv", "48"),
                    ("uninvite",), ("uninvite", "$(id)"), ("uninvite", "tv", "x"), ("invites", "x")):
            rc, out = self.run_cli("sub", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        self.ssh([["test -x", 0, ""], ["vpn-sub invite", 64, "vpn-sub — one link\n  vpn-sub status\n  vpn-sub enable\n  vpn-sub disable\n"]])
        for a in (("invite", "tv"), ("invites",)): rc, out = self.run_cli("sub", "tokyo", *a); self.assertNotEqual(rc, 0); self.assertIn("too old", out)
        self.ssh([["test -x", 0, ""], ["vpn-sub invite", 66, "no device named tv\n"]]); rc, out = self.run_cli("sub", "tokyo", "invite", "tv"); self.assertEqual(rc, 66); self.assertIn("no device", out)
        self.ssh([["test -x", 0, ""], ["vpn-sub invite", 0, "https://evil/x\n"]]); rc, out = self.run_cli("sub", "tokyo", "invite", "tv"); self.assertNotEqual(rc, 0)


WG = "[Interface]\nAddress = 10.7.0.2/24, fddd:2c4::2/64\nDNS = %s\nPrivateKey = KEY%s\n\n[Peer]\nPublicKey = P\nPresharedKey = S\nAllowedIPs = %s\nEndpoint = %s:51820\nPersistentKeepalive = 25\n"
LOCAL = [ipaddress.ip_network(n) for n in ("0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4", "240.0.0.0/4")]


def num(a): return int(ipaddress.ip_address(a))


def spans(nets):
    """sorted, joined (first, last) of some networks; they must not overlap"""
    out = []
    for n in sorted(nets, key=lambda n: int(n.network_address)):
        a, b = int(n.network_address), int(n.broadcast_address)
        assert not out or a > out[-1][1], "overlap at %s" % n
        if out and a == out[-1][1] + 1: out[-1][1] = b
        else: out.append([a, b])
    return [tuple(x) for x in out]


def joined(ranges):
    out = []
    for a, b in sorted(ranges):
        if out and a <= out[-1][1] + 1: out[-1][1] = max(out[-1][1], b)
        else: out.append([a, b])
    return [tuple(x) for x in out]


def inverse(ranges):
    out, p = [], 0
    for a, b in joined(ranges):
        if a > p: out.append((p, a - 1))
        p = b + 1
    if p < 1 << 32: out.append((p, (1 << 32) - 1))
    return out


def inside(addr, sp):
    i = bisect.bisect_right(sp, (addr, 1 << 33)) - 1
    return i >= 0 and sp[i][0] <= addr <= sp[i][1]


class Split(Calls):
    # some ranges in China, of all sizes and not on CIDR borders, next to each other and next to private ones
    CN = [(num("1.0.1.0"), num("1.0.3.255")), (num("1.0.4.0"), num("1.0.7.200")), (num("14.0.0.0"), num("14.15.255.255")), (num("36.1.2.3"), num("36.9.8.7")),
          (num("114.114.0.0"), num("114.114.255.255")), (num("223.5.0.0"), num("223.5.255.255")), (num("223.255.0.0"), num("223.255.255.255")),
          (num("9.255.0.0"), num("10.0.255.255")), (num("203.0.112.0"), num("203.0.115.255"))]
    big = False

    def setUp(self):
        super().setUp(); self.put(self.conf + "/tokyo.last-ip", "203.0.113.1\n"); self.table(self.CN)
        self.dir = self.home + "/Desktop/tokyo-203.0.113.1"

    def table(self, cn):
        os.makedirs(self.conf + "/geo", exist_ok=True)
        rows = [(a, b, "CN") for a, b in cn] + [(num("8.8.8.0"), num("8.8.8.255"), "US"), (num("101.0.0.0"), num("101.0.0.255"), "HK")]
        self.put(self.conf + "/geo/ipv4-num.csv", "".join("%d,%d,%s\n" % r for r in sorted(rows)))

    def wg(self, n="1", dns="8.8.8.8, 8.8.4.4", allowed="0.0.0.0/0, ::/0", endpoint="203.0.113.1"):
        return WG % (dns, n, allowed, endpoint)

    def make(self, text, dev="tv", ovpn=True):
        for d in ("WireGuard", "OpenVPN"): os.makedirs(self.dir + "/" + d, exist_ok=True)
        self.put(self.dir + "/WireGuard/%s.conf" % dev, text)
        if ovpn: self.put(self.dir + "/OpenVPN/%s.ovpn" % dev, "client\nremote 203.0.113.1 443\n<ca>\nCERT\n</ca>\n")
        rc, out = self.run_cli("split", "tokyo", dev); self.assertEqual(rc, 0, out)
        return out

    def allowed(self, dev="tv"):
        line = [l for l in self.get(self.dir + "/Split/%s.conf" % dev).splitlines() if l.startswith("AllowedIPs")]
        self.assertEqual(len(line), 1); self.all = [w.strip() for w in line[0].split("=")[1].split(",")]
        self.assertLessEqual(len(self.all), 800); self.assertEqual(len(self.all), len(set(self.all)))
        return spans([ipaddress.ip_network(w) for w in self.all if ":" not in w])     # (strict: no host bits)

    def routes(self, dev="tv"):
        out = {"net_gateway": [], "vpn_gateway": []}; n = 0
        for l in self.get(self.dir + "/Split/%s.ovpn" % dev).splitlines():
            if l.startswith("route "): _, net, mask, gw = l.split(); out[gw].append(ipaddress.ip_network(net + "/" + mask)); n += 1
        self.assertLessEqual(n, 800)
        return spans(out["net_gateway"]), [str(x) for x in out["vpn_gateway"]]

    def test_exactly_everything_else(self):
        out = self.make(self.wg()); sp = self.allowed()
        local = [(int(n.network_address), int(n.broadcast_address)) for n in LOCAL]
        # everything but China, private ranges and the server; with the VPN's own network and the other tunnel's end
        want = inverse(self.CN + local + [(num("203.0.113.1"),) * 2]) + [(num("10.7.0.0"), num("10.7.0.255")), (num("10.8.0.1"),) * 2]
        self.assertEqual(sp, joined(want)); self.assertEqual(self.all[-1], "::/0")
        net, vpn = self.routes(); self.assertEqual(vpn, [])
        self.assertEqual(net, joined([(a, b) if b < num("10.0.0.0") or a >= num("11.0.0.0") else (a, num("9.255.255.255")) for a, b in self.CN]))
        self.assertIn("100% of China", out); self.assertIn("SPLIT=%s/Split/tv.conf\n" % self.dir, out); self.assertIn("SPLIT=%s/Split/tv.ovpn\n" % self.dir, out)

    def test_addresses_one_by_one(self):
        self.make(self.wg()); sp = self.allowed()
        for a, vpn in (("8.8.8.8", 1), ("8.8.4.4", 1), ("101.0.0.1", 1), ("1.0.0.255", 1), ("1.0.1.0", 0), ("1.0.7.200", 0), ("1.0.7.201", 1), ("36.1.2.2", 1), ("36.1.2.3", 0), ("36.9.8.7", 0), ("36.9.8.8", 1),
                       ("203.0.113.1", 0), ("203.0.111.255", 1), ("203.0.116.0", 1), ("10.7.0.1", 1), ("10.7.0.77", 1), ("10.8.0.1", 1), ("10.8.0.2", 0), ("10.0.0.1", 0), ("192.168.1.1", 0), ("172.16.0.1", 0),
                       ("172.15.255.255", 1), ("172.32.0.0", 1), ("127.0.0.1", 0), ("169.254.1.1", 0), ("100.64.0.1", 0), ("100.128.0.0", 1), ("224.0.0.251", 0), ("255.255.255.255", 0), ("223.254.0.1", 1), ("223.255.1.1", 0)):
            self.assertEqual(inside(num(a), sp), bool(vpn), a)

    def test_the_vpns_dns_stays_in_the_vpn(self):
        self.make(self.wg(dns="223.5.5.5, 10.0.0.53, 8.8.8.8, 2001:4860::1, lan")); sp = self.allowed()
        for a in ("223.5.5.5", "10.0.0.53", "8.8.8.8"): self.assertTrue(inside(num(a), sp), a)
        for a in ("223.5.5.4", "223.5.5.6", "10.0.0.52"): self.assertFalse(inside(num(a), sp), a)
        self.assertEqual(self.routes()[1], ["223.5.5.5/32"])
        os.remove(self.dir + "/WireGuard/tv.conf"); self.put(self.dir + "/OpenVPN/tv.ovpn", "client\ndhcp-option DNS 114.114.114.114\ndhcp-option DNS 8.8.8.8")     # no newline at its end
        rc, out = self.run_cli("split", "tokyo", "tv"); self.assertEqual(rc, 0, out); self.assertEqual(self.routes()[1], ["114.114.114.114/32"]); self.assertIn("8.8.8.8\nroute ", self.get(self.dir + "/Split/tv.ovpn"))

    def test_the_rest_of_the_profile_stays(self):
        self.make(self.wg()); a = self.get(self.dir + "/WireGuard/tv.conf").splitlines(); b = self.get(self.dir + "/Split/tv.conf").splitlines()
        self.assertEqual([l for l in a if not l.startswith("AllowedIPs")], [l for l in b if not l.startswith("AllowedIPs")]); self.assertEqual(len(a), len(b))
        o = self.get(self.dir + "/OpenVPN/tv.ovpn"); s = self.get(self.dir + "/Split/tv.ovpn"); self.assertTrue(s.startswith(o + "route "), s[:200])
        for f in ("tv.conf", "tv.ovpn"): self.assertEqual(os.stat(self.dir + "/Split/" + f).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(self.dir + "/Split").st_mode & 0o777, 0o700); self.assertEqual(sorted(os.listdir(self.dir + "/Split")), ["tv.conf", "tv.ovpn"])

    def test_other_kinds_of_profile(self):
        self.make(self.wg(allowed="0.0.0.0/0")); self.allowed(); self.assertNotIn("::/0", self.all)
        self.make(self.wg(allowed="0.0.0.0/1, 128.0.0.0/1")); self.assertFalse(inside(num("14.0.0.1"), self.allowed())); self.assertTrue(inside(num("8.8.8.8"), self.allowed()))
        self.make(self.wg(allowed="10.0.0.0/8, 14.0.0.0/8", dns="10.0.0.53")); self.assertEqual(self.allowed(), joined([(num("10.0.0.0"), num("10.255.255.255")), (num("14.16.0.0"), num("14.255.255.255"))]))
        self.make(self.wg(endpoint="vpn.example.com")); self.assertFalse(inside(num("203.0.113.1"), self.allowed()))
        self.make(self.wg(endpoint="198.51.100.9")); sp = self.allowed(); self.assertFalse(inside(num("198.51.100.9"), sp)); self.assertTrue(inside(num("198.51.100.10"), sp))
        self.make(self.wg(), dev="pc", ovpn=False); self.assertIn("pc.conf", os.listdir(self.dir + "/Split")); self.assertNotIn("pc.ovpn", os.listdir(self.dir + "/Split"))

    def big_table(self, seed=1, n=6000):
        rnd = random.Random(seed); out, p = [], num("1.0.0.0")
        while p < num("223.0.0.0") and len(out) < n:
            p += rnd.choice([1, 256, 1024]) * rnd.randint(1, 400); size = rnd.choice([rnd.randint(1, 300), 256 * rnd.randint(1, 64), 1024 * rnd.randint(1, 300), 1024 * rnd.randint(1, 1000)])
            if rnd.random() < .9: p += -p % 1024
            out.append((p, p + size - 1)); p += size
            if rnd.random() < .2: out.append((p, p + 255)); p += 256          # the next one touches it
        return out

    def test_a_big_table(self):
        for seed in (1, 2, 3):
            cn = self.big_table(seed); self.table(cn); out = self.make(self.wg()); ranges = [r for r in inverse([(int(n.network_address), int(n.broadcast_address)) for n in LOCAL])]
            whole = []                                                       # China's joined ranges without private addresses
            for a, b in joined(cn):
                for x, y in ranges:
                    if max(a, x) <= min(b, y): whole.append((max(a, x), min(b, y)))
            for kind, cut in re.findall(r"tv\.(conf|ovpn): .*ranges of (\d+) addresses", out):
                cut = int(cut); kept = [r for r in whole if r[1] - r[0] + 1 >= cut]; self.assertGreater(len(kept), 20); self.assertLess(len(kept), len(whole))
                if kind == "ovpn": self.assertEqual(self.routes()[0], joined(kept)); continue
                sp = self.allowed(); self.assertGreater(len(self.all), 600)
                server = (num("203.0.113.1"),) * 2
                want = inverse(kept + [(int(n.network_address), int(n.broadcast_address)) for n in LOCAL] + [server]) + [(num("10.7.0.0"), num("10.7.0.255")), (num("10.8.0.1"),) * 2] + \
                       [(num(d),) * 2 for d in ("8.8.8.8", "8.8.4.4")]
                self.assertEqual(sp, joined(want))
                for a, b in kept:                                            # none of a block from the cutoff up goes through the VPN
                    for x in (a, (a + b) // 2, b): self.assertFalse(inside(x, sp) and x not in (num("8.8.8.8"), num("8.8.4.4")))
                # one size smaller wouldn't have fitted
                smaller = max(r[1] - r[0] + 1 for r in whole if r[1] - r[0] + 1 < cut); more = [r for r in whole if r[1] - r[0] + 1 >= smaller]
                w = inverse(more + [(int(n.network_address), int(n.broadcast_address)) for n in LOCAL] + [server])
                self.assertGreater(sum(len(list(ipaddress.summarize_address_range(ipaddress.ip_address(a), ipaddress.ip_address(b)))) for a, b in w) + 3, 800)

    def test_without_a_table_or_a_device(self):
        os.makedirs(self.dir + "/WireGuard"); self.put(self.dir + "/WireGuard/tv.conf", self.wg()); t = self.conf + "/geo/ipv4-num.csv"
        for text in ("1,2,US\n", "5,1,CN\n", "1,99999999999,CN\n", "x,1,CN\n"):
            self.put(t, text); rc, out = self.run_cli("split", "tokyo", "tv"); self.assertNotEqual(rc, 0, text); self.assertNotIn("Traceback", out, text); self.assertFalse(os.path.exists(self.dir + "/Split"))
        self.put(t, ""); rc, out = self.run_cli("split", "tokyo", "tv"); self.assertNotEqual(rc, 0); self.assertIn("geo update", out)
        for bad in ((), ("tokyo",), ("tokyo", "../x"), ("tokyo", "tv", "x"), ("nope", "tv")): self.assertNotEqual(self.run_cli("split", *bad)[0], 0)
        self.table(self.CN); self.put(self.dir + "/WireGuard/tv.conf", "[Peer]\nAllowedIPs = what\n"); rc, out = self.run_cli("split", "tokyo", "tv"); self.assertNotEqual(rc, 0); self.assertNotIn("Traceback", out)
        self.assertEqual(self.log("ssh"), [])
        os.remove(self.dir + "/WireGuard/tv.conf"); self.ssh(self.profiles({"pc": "x"})); rc, out = self.run_cli("split", "tokyo", "tv"); self.assertNotEqual(rc, 0); self.assertIn("no device named tv", out)

    def test_it_gets_the_profiles_first(self):
        self.ssh(self.profiles({"tv": self.wg()})); rc, out = self.run_cli("split", "tokyo", "tv"); self.assertEqual(rc, 0, out); self.allowed()
        n = len(self.log("ssh")); rc, out = self.run_cli("split", "tokyo", "tv"); self.assertEqual(rc, 0, out); self.assertEqual(len(self.log("ssh")), n)     # and needs no server then

    def synced(self, devices, ip="203.0.113.1", rc=0):
        rules = self.profiles(devices); rules[0][2] = "ENDPOINT=%s\n" % ip; self.ssh(rules)
        got, out = self.run_cli("tokyo"); self.assertEqual(got, rc, out)
        return out

    def test_a_sync_makes_them_again(self):
        self.synced({"tv": self.wg("1"), "pc": self.wg("1"), "guest": self.wg("1")})
        for d in ("tv", "guest"): self.assertEqual(self.run_cli("split", "tokyo", d)[0], 0)
        os.remove(self.dir + "/Split/guest.ovpn")
        out = self.synced({"tv": self.wg("2", endpoint="203.0.113.1"), "pc": self.wg("2"), "guest": self.wg("2")}); self.assertIn("3 profiles made again", out)
        self.assertEqual(sorted(os.listdir(self.dir + "/Split")), ["guest.conf", "tv.conf", "tv.ovpn"]); self.assertIn("KEY2", self.get(self.dir + "/Split/tv.conf")); self.allowed()
        self.assertEqual(os.stat(self.dir + "/Split/tv.conf").st_mode & 0o777, 0o600); self.assertEqual(os.stat(self.dir + "/Split").st_mode & 0o777, 0o700)
        # a removed device's go, a new address comes in
        out = self.synced({"tv": self.wg("3", endpoint="203.0.113.50")}, ip="203.0.113.50"); self.dir = self.home + "/Desktop/tokyo-203.0.113.50"
        self.assertEqual(sorted(os.listdir(self.dir + "/Split")), ["tv.conf", "tv.ovpn"]); sp = self.allowed(); self.assertFalse(inside(num("203.0.113.50"), sp)); self.assertIn("KEY3", self.get(self.dir + "/Split/tv.conf"))
        self.assertEqual(sorted(os.listdir(self.dir)), ["OpenVPN", "Split", "WireGuard"])
        self.synced({"pc": self.wg("3")}, ip="203.0.113.50"); self.assertEqual(sorted(os.listdir(self.dir)), ["OpenVPN", "WireGuard"])
        rc, out = self.run_cli("--check", "tokyo"); self.assertIn("up to date", out)

    def test_a_sync_without_the_table_keeps_them_and_says_so(self):
        self.synced({"tv": self.wg("1"), "pc": self.wg("1")})
        for d in ("tv", "pc"): self.run_cli("split", "tokyo", d)
        os.remove(self.conf + "/geo/ipv4-num.csv"); out = self.synced({"tv": self.wg("2")}); self.assertIn("weren't made again", out); self.assertIn("geo update", out)
        self.assertEqual(sorted(os.listdir(self.dir + "/Split")), ["tv.conf", "tv.ovpn"]); self.assertIn("KEY1", self.get(self.dir + "/Split/tv.conf")); self.assertIn("KEY2", self.get(self.dir + "/WireGuard/tv.conf"))

    def test_a_failed_save_keeps_them(self):
        self.synced({"tv": self.wg("1")}); self.run_cli("split", "tokyo", "tv")
        fake_mv = os.path.join(FAKE, "mv"); self.put(fake_mv, '#!/bin/sh\ncase "$*" in *"/.new."*) exit 1 ;; esac\nexec /bin/mv "$@"\n'); os.chmod(fake_mv, 0o755)
        try: self.synced({"tv": self.wg("2")}, rc=1)
        finally: os.remove(fake_mv)
        self.assertIn("KEY1", self.get(self.dir + "/Split/tv.conf")); self.assertIn("KEY1", self.get(self.dir + "/WireGuard/tv.conf"))
        self.assertEqual([f for f in os.listdir(self.dir) if f.startswith(".new")], [])

    def test_no_python_in_a_sync_without_them(self):
        os.remove(self.conf + "/geo/ipv4-num.csv"); out = self.synced({"tv": self.wg("1")}); self.assertNotIn("China", out); self.assertEqual(sorted(os.listdir(self.dir)), ["OpenVPN", "WireGuard"])

    def test_amneziawg_files(self):
        src = os.path.join(self.tmp.name, "awg"); os.makedirs(src + "/Links/amneziawg")
        for d in ("OpenVPN", "WireGuard"): os.makedirs(src + "/" + d)
        self.put(src + "/Links/amneziawg/tv.conf", "a"); self.put(src + "/Links/amneziawg/tv-qr.png", "q"); tar = os.path.join(self.tmp.name, "awg.tgz")
        subprocess.run(["tar", "czf", tar, "-C", src, "."], check=True, env={"COPYFILE_DISABLE": "1", "PATH": "/usr/bin:/bin"})
        self.ssh([["vpn-endpoint-sync", 0, "ENDPOINT=203.0.113.1\n"], ["vpn-export-profiles", 0, "@" + tar]])
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out); self.assertIn("1 add-on links", out); f = self.dir + "/Links/amneziawg/tv.conf"
        self.assertEqual(self.get(f), "a"); self.assertEqual(os.stat(f).st_mode & 0o777, 0o600)
        rc, out = self.run_cli("--check", "tokyo"); self.assertIn("up to date", out); self.put(f, "b"); rc, out = self.run_cli("--check", "tokyo"); self.assertIn("would update: tv (amneziawg)", out)


if __name__ == "__main__":
    unittest.main()
