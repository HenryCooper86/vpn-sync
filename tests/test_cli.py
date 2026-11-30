#!/usr/bin/env python3
"""Tests for the vpn-sync command: python3 tests/test_cli.py

Runs it under /bin/bash with a made-up home and stand-ins for ssh, aws, security and curl, so no
server, key or account is touched. VPNSYNC_CLI=/path/to/vpn-sync tests another copy.
"""
import json, os, shutil, subprocess, tempfile, unittest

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
        with open(path, "w") as f: f.write(text)

    def get(self, path):
        with open(path) as f: return f.read()

    def ssh(self, rules):
        self.put(self.fake + "/ssh.json", json.dumps(rules))

    def aws(self, answers):
        self.put(self.fake + "/aws.json", json.dumps(answers))

    def log(self, name):
        p = os.path.join(self.fake, name + ".log")
        return self.get(p).splitlines() if os.path.exists(p) else []

    def run_cli(self, *args, stdin="", cwd=None):
        env = {"PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.home, "TMPDIR": self.home + "/tmp", "FAKE": self.fake,
               "VPNSYNC_NO_MUX": self.no_mux, "VPNSYNC_RETRY": "0", "LANG": "en_US.UTF-8"}
        r = subprocess.run(["/bin/bash", CLI, *args], input=stdin, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           universal_newlines=True, env=env, cwd=cwd or self.home, timeout=60)
        return r.returncode, r.stdout
    no_mux = "1"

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
        for n in ("status", "ports", "-x"):
            rc, out = self.run_cli("server", "add", n, "--host", "203.0.113.1", "--key", self.key, "--hostkey-line", HOSTKEY % "x")
            self.assertNotEqual(rc, 0, n); self.assertFalse(os.path.exists(self.conf + "/%s.conf" % n))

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


if __name__ == "__main__":
    unittest.main()
