#!/usr/bin/env python3
"""Tests for the vpn-sync command: python3 tests/test_cli.py

Runs it under /bin/bash with a made-up home and stand-ins for ssh, aws, security and curl, so no
server, key or account is touched. VPNSYNC_CLI=/path/to/vpn-sync tests another copy.

On a Mac and on Linux. On Linux the stand-ins are those of what Linux has instead: secret-tool for the Keychain, xclip, xdg-open,
notify-send and systemctl; what is about the Mac's own apps is skipped there (the skips say so), and class Linux has the tests
of what only Linux does.
"""
import bisect, codecs, datetime, fcntl, hashlib, hmac, http.server, ipaddress, json, os, pty, random, re, select, shlex, shutil, signal, socket, struct, subprocess, sys, tempfile, termios, threading, time, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
LINUX = sys.platform.startswith("linux")
MAC_ONLY = unittest.skipIf(LINUX, "about the Mac's own apps, its Keychain or its defaults: on Linux, class Linux says what happens instead")
SECRET_IN = "the keyring or the secrets folder" if LINUX else "the Keychain"      # (on Linux, before the first secret saved records where)
SECRET_MINE = "this computer's keyring" if LINUX else "this Mac's Keychain"
THIS = "This computer" if LINUX else "This Mac"
CLI = os.environ.get("VPNSYNC_CLI", os.path.join(HERE, "..", "vpn-sync"))
# the command's own version, and others around it: a newer one, an older one, and one that is newer only by number (1.19 > 1.9)
MINE = re.search(r'^VPN_SYNC_VERSION="([^"]+)"$', open(CLI, encoding="utf-8").read(), re.M).group(1)
_MAJOR, _MINOR = (int(x) for x in MINE.split(".")[:2])
NEW, OLD, WIDER = "%d.0.0" % (_MAJOR + 1), "0.1.0", "%d.%d.0" % (_MAJOR, _MINOR + 10)
FAKE = tempfile.mkdtemp(prefix="vpnsync-fake.")       # written once: macOS checks each new program

SSH = r'''#!/usr/bin/env python3
import json, os, re, sys
d = os.environ["FAKE"]; a = sys.argv[1:]; i = 0; opts = []
while i < len(a) and a[i].startswith("-"):
    opts.append(a[i + 1]); i += 2
target, cmd = a[i], " ".join(a[i + 1:])
if cmd.endswith(("vpn-notify set", "vpn-notify heartbeat set")): open(d + "/stdin", "w").write(sys.stdin.read())
if " --auto " in cmd and "/vpn-sub invite " in cmd: open(d + "/stdin", "w").write(sys.stdin.read())
if "/vpn-ddns set " in cmd: open(d + "/stdin", "w").write(sys.stdin.read())
if re.search(r"vpn-backup restore( --label \S+)?$", cmd): open(d + "/restored", "wb").write(sys.stdin.buffer.read())
if "tar xzf - -C /tmp/vpn-sync-bundle" in cmd: sys.stdin.buffer.read()
with open(d + "/ssh.log", "a") as f: f.write(json.dumps([target, opts, cmd]) + "\n")
with open(d + "/order.log", "a") as f: f.write("ssh " + json.dumps(cmd) + "\n")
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
with open(d + "/order.log", "a") as f: f.write("aws " + sub + " " + json.dumps(body, sort_keys=True) + "\n")
ans = json.load(open(d + "/aws.json")).get(sub, {"operations": []})
if isinstance(ans, list):                # one answer a call, and the last from then on
    n = d + "/seq-" + sub; i = int(open(n).read()) if os.path.exists(n) else 0
    open(n, "w").write(str(i + 1)); ans = ans[min(i, len(ans) - 1)]
print("a warning", file=sys.stderr)
if isinstance(ans, dict) and set(ans) == {"fail"}: print(ans["fail"], file=sys.stderr); sys.exit(254)
print(json.dumps(ans, indent=4))
'''
OPENER = '#!/bin/sh\necho "$@" >> "$FAKE/open.log"\n'
PBCOPY = '#!/bin/sh\ncat > "$FAKE/clip"\n'
# ssh-keyscan: nothing, unless a test put what a server shows in $FAKE/keyscan.out
KEYSCAN = '#!/bin/sh\n[ ! -f "$FAKE/keyscan.out" ] || cat "$FAKE/keyscan.out"\nexit 0\n'
NOTED = '#!/bin/sh\nn=${0##*/}\nfor a in "$@"; do printf "%s\\t" "$a" >> "$FAKE/$n.log"; done\necho >> "$FAKE/$n.log"\n'
# The Mac app's program, as vpn-sync asks things of it: --probe answers what the test put in probe.out, --export writes a file,
# --airdrop says what the test put in airdrop.out (SENT until then)
APP = '''#!/bin/sh
for a in "$@"; do printf "%s\\t" "$a" >> "$FAKE/app.log"; done; echo >> "$FAKE/app.log"
case "$1" in
--probe) [ -f "$3" ] || { echo "usage" >&2; exit 1; }; if [ -f "$FAKE/probe.$2" ]; then cat "$FAKE/probe.$2"; else cat "$FAKE/probe.out"; fi; [ ! -f "$FAKE/probe.next" ] || mv "$FAKE/probe.next" "$FAKE/probe.out" ;;
--export) [ -f "$FAKE/export.fails" ] && { echo "tokyo: key file not found" >&2; exit 1; }; echo sealed > "$2"; printf "PASSPHRASE\\tABCD-EFGH-JKLM-NPQR\\n" ;;
--running) if [ -f "$FAKE/app.runs" ]; then echo RUNNING; else echo NONE; fi ;;
--quit) if [ -f "$FAKE/app.asks" ]; then echo ASKED; elif [ -f "$FAKE/app.runs" ]; then rm "$FAKE/app.runs"; echo QUIT; else echo NONE; fi ;;
--airdrop) [ -f "$2" ] || { echo "usage" >&2; exit 1; }; [ ! -f "$FAKE/airdrop.fails" ] || { echo "AirDrop isn't there on this Mac" >&2; exit 1; }
    if [ -f "$FAKE/airdrop.out" ]; then cat "$FAKE/airdrop.out"; else echo SENT; fi ;;
*) echo "a window would open" >&2; exit 9 ;;
esac
'''
NOTHING = "#!/bin/sh\nexit 44\n"
# adb: the phones of $FAKE/adb.devices ("ID<tab>state" lines; one phone until a test writes it), whose files are in $FAKE/phone.
# Always there, so that no test reaches a real phone on this Mac's cable
ADB = '''#!/bin/sh
for a in "$@"; do printf "%s\\t" "$a" >> "$FAKE/adb.log"; done; echo >> "$FAKE/adb.log"
if [ "$1" = devices ]; then
	echo "List of devices attached"; if [ -f "$FAKE/adb.devices" ]; then cat "$FAKE/adb.devices"; else printf "PHONE1\\tdevice\\n"; fi; echo; exit 0
fi
[ "$1" = -s ] || exit 1; shift 2
case "$1" in
push) [ ! -f "$FAKE/adb.fails" ] || { echo "adb: error: failed to copy" >&2; exit 1; }
	mkdir -p "$FAKE/phone$(dirname "$3")"; cat "$2" > "$FAKE/phone$3"; [ ! -f "$FAKE/adb.cuts" ] || : > "$FAKE/phone$3"; echo "1 file pushed" ;;
shell) f=${2#*\\'}; f=${f%\\'*}; h=$(shasum -a 256 < "$FAKE/phone$f"); echo "${h%% *}  $f" ;;
esac
'''
# curl: nothing, but for GitHub's list of releases, which it answers from $FAKE/latest.json when a test put one there, and the
# cloud providers' APIs (CLOUD); every call is in curl.log
CURL = '''#!/bin/sh
for a in "$@"; do printf "%s\\t" "$a" >> "$FAKE/curl.log"; done; echo >> "$FAKE/curl.log"
case "$*" in *api.github.com/repos/HenryCooper86/vpn-sync/releases/latest*) [ -f "$FAKE/latest.json" ] && exec cat "$FAKE/latest.json" ;; esac
case "$*" in *https://api.hetzner.cloud/*|*https://api.digitalocean.com/*|*https://api.vultr.com/*) exec /usr/bin/python3 -I "${0%/*}/cloudapi" "$@" ;; esac
case "$*" in *.tencentcloudapi.com/*|*.aliyuncs.com/*|*.myhuaweicloud.com/*) exec /usr/bin/python3 -I "${0%/*}/keyedapi" "$@" ;; esac
exit 44
'''
# The APIs of Tencent Cloud, Alibaba Cloud and Huawei Cloud, whose requests are signed with a key pair. Answers from
# $FAKE/keyed.json, by "provider Action" (or "provider Action region"; Huawei's action is its method and path, as
# "GET /v1/{project}/cloudservers/ID", the project's id written {project}, and a path that ends in * stands for all that
# begin so; its region is the one in the host's name, or the host's first word when it has none: iam, bss, bss-intl):
# what the action answers (Tencent's goes inside its "Response"),
# {"error": {"Code", "Message"}, "status": N}, {"lost": true}, or a list of them (one a call, the last from then on); an
# action with no answer is refused as unknown.
# Each call goes in keyed.log as [provider, region, action, parameters, key id]. The signature is worked out again here,
# from what arrived and the test's secret: one that differs, a secret that reached curl at all, or a request of another
# shape than the provider takes is noted in cloud.bad, which every test checks is empty at its end.
KEYED = r'''
import hashlib, hmac, json, os, re, sys, urllib.parse
d, a = os.environ["FAKE"], sys.argv[1:]
KEYS = __KEYS__
cfg = sys.stdin.read()
heads = {k.lower(): v.strip() for k, v in re.findall(r'header = "([^:"]+):([^"]*)"', cfg)}
body, url, w, method = "", None, None, "GET"
i = 0
while i < len(a):
    if a[i] == "-X": method = a[i + 1]; i += 1
    elif a[i] in ("--data-binary", "--data", "-d"): body = a[i + 1]; i += 1
    elif a[i] == "-w": w = a[i + 1]; i += 1
    elif a[i] in ("-m", "-H", "-K", "--connect-timeout"): i += 1
    elif a[i].startswith("https://"): url = a[i]
    i += 1
u = urllib.parse.urlparse(url)
provider = "tencent" if u.netloc.endswith(".tencentcloudapi.com") else "huawei" if u.netloc.endswith(".myhuaweicloud.com") else "alibaba"
kid, secret = KEYS[provider]
sha = lambda s: hashlib.sha256(s.encode()).hexdigest()
mac = lambda k, s: hmac.new(k, s.encode(), hashlib.sha256).digest()
bad = []
auth = heads.get("authorization", "")
try:
    assert method == "POST" or provider == "huawei", "not a POST"
    assert not any(s in " ".join(a) + cfg for _, s in KEYS.values()), "the secret reached curl"
    assert "Credential" not in " ".join(a) and "Signature" not in " ".join(a), "the signature is in the arguments"
    if provider == "huawei":
        m = re.fullmatch(r"(ecs|vpc|iam)\.([a-z0-9-]+)\.myhuaweicloud\.com", u.netloc)
        assert m or u.netloc in ("iam.myhuaweicloud.com", "bss-intl.myhuaweicloud.com", "bss.myhuaweicloud.com"), "address"
        region = m.group(2) if m else u.netloc.split(".")[0]
        assert method in ("GET", "POST", "PUT", "DELETE") and (body == "" or method in ("POST", "PUT")), "method"
        assert heads.get("content-type") == "application/json", "content type"
        pairs = urllib.parse.parse_qsl(u.query, keep_blank_values=True)
        enc = lambda s: urllib.parse.quote(s, safe="~")
        query = "&".join("%s=%s" % (enc(k), enc(v)) for k, v in sorted(pairs))
        assert query == u.query, "the query isn't sorted and encoded as it is signed"
        pm = re.match(r"/v[0-9.]+/([0-9a-f]{32})/", u.path)
        assert heads.get("x-project-id") == (pm.group(1) if pm else None), "a project in the path and not in X-Project-Id, or the other way round"
        signed = {k: v for k, v in heads.items() if k in ("content-type", "x-sdk-date", "x-project-id")}; signed["host"] = u.netloc
        names = ";".join(sorted(signed))
        canon = "%s\n%s\n%s\n%s\n%s\n%s" % (method, u.path if u.path.endswith("/") else u.path + "/", query, "".join("%s:%s\n" % (k, signed[k]) for k in sorted(signed)), names, sha(body))
        sig = hmac.new(secret.encode(), ("SDK-HMAC-SHA256\n%s\n%s" % (heads["x-sdk-date"], sha(canon))).encode(), hashlib.sha256).hexdigest()
        action = "%s %s" % (method, u.path.replace(pm.group(1), "{project}") if pm else u.path)
        params = json.loads(body) if body else dict(pairs)
        assert auth == "SDK-HMAC-SHA256 Access=%s, SignedHeaders=%s, Signature=%s" % (kid, names, sig), "signature"
    elif provider == "tencent":
        action, region = heads.get("x-tc-action", ""), heads.get("x-tc-region", "")
        params = json.loads(body)
        assert u.netloc == "lighthouse.tencentcloudapi.com" and u.path == "/" and not u.query, "address"
        assert heads.get("x-tc-version") == "2020-03-24" and heads.get("content-type") == "application/json; charset=utf-8", "version, content type"
        ts = int(heads["x-tc-timestamp"]); day = __import__("time").strftime("%Y-%m-%d", __import__("time").gmtime(ts))
        canon = "POST\n/\n\ncontent-type:application/json; charset=utf-8\nhost:%s\n\ncontent-type;host\n%s" % (u.netloc, sha(body))
        key = mac(mac(mac(("TC3" + secret).encode(), day), "lighthouse"), "tc3_request")
        sig = hmac.new(key, ("TC3-HMAC-SHA256\n%d\n%s/lighthouse/tc3_request\n%s" % (ts, day, sha(canon))).encode(), hashlib.sha256).hexdigest()
        assert auth == "TC3-HMAC-SHA256 Credential=%s/%s/lighthouse/tc3_request, SignedHeaders=content-type;host, Signature=%s" % (kid, day, sig), "signature"
    else:
        action = heads.get("x-acs-action", "")
        pairs = urllib.parse.parse_qsl(u.query, keep_blank_values=True)
        params = {k: (json.loads(v) if v[:1] in "[{" else v) for k, v in pairs}
        region = params.get("RegionId", "")
        assert re.fullmatch(r"swas\.[a-z0-9-]+\.aliyuncs\.com", u.netloc) and u.path == "/", "address"
        assert body == "" and heads.get("content-type") == "", "a body, or a Content-Type that isn't signed"
        assert not region or u.netloc == "swas.%s.aliyuncs.com" % region, "RegionIdNotMatchHost"
        assert heads.get("x-acs-version") == "2020-06-01" and heads.get("x-acs-content-sha256") == sha(""), "version, body hash"
        signed = {k: v for k, v in heads.items() if k.startswith("x-acs-")}; signed["host"] = u.netloc
        enc = lambda s: urllib.parse.quote(s, safe="-_.~")
        query = "&".join("%s=%s" % (enc(k), enc(v)) for k, v in sorted(pairs))
        assert query == u.query, "the parameters aren't sorted and encoded as they are signed"
        names = ";".join(sorted(signed))
        canon = "POST\n/\n%s\n%s\n%s\n%s" % (query, "".join("%s:%s\n" % (k, signed[k]) for k in sorted(signed)), names, sha(""))
        sig = hmac.new(secret.encode(), ("ACS3-HMAC-SHA256\n" + sha(canon)).encode(), hashlib.sha256).hexdigest()
        assert auth == "ACS3-HMAC-SHA256 Credential=%s,SignedHeaders=%s,Signature=%s" % (kid, names, sig), "signature"
except (AssertionError, ValueError, KeyError) as e:
    bad.append(str(e) or type(e).__name__)
    action, region, params = heads.get("x-tc-action") or heads.get("x-acs-action") or "%s %s" % (method, u.path), "", None
seen = re.search(r"(?:Credential|Access)=([A-Za-z0-9]+)", auth)
with open(d + "/keyed.log", "a") as f: f.write(json.dumps([provider, region, action, params, seen.group(1) if seen else None]) + "\n")
def out(status, doc):
    if provider == "tencent": doc, status = {"Response": dict(doc, RequestId="req-1")}, 200
    elif provider == "alibaba": doc = dict(doc, RequestId="req-1")
    if not (provider == "huawei" and status == 204): sys.stdout.write(json.dumps(doc))
    if w: sys.stdout.write("\n%d" % status)
    sys.exit(0)
def fail(code, msg, status=400):
    if provider == "huawei": out(status, {"error": {"code": code, "message": msg}} if code.startswith("Ecs.") else {"error_code": code, "error_msg": msg})
    out(status, {"Error": {"Code": code, "Message": msg}} if provider == "tencent" else {"Code": code, "Message": msg})
if bad:
    if "signature" in bad[0] and seen and seen.group(1) != kid:      # (another key than the test's: the provider's own refusal)
        if provider == "huawei": fail("APIGW.0301", "Incorrect IAM authentication information: ak not exist", 401)
        fail("AuthFailure.SecretIdNotFound" if provider == "tencent" else "InvalidAccessKeyId.NotFound", "the key isn't one of theirs", 404)
    with open(d + "/cloud.bad", "a") as f: f.write("%s %s: %s\n" % (provider, action, bad[0]))
    if provider == "huawei": fail("APIGW.0301", "the stand-in refused it: %s" % bad[0], 401)
    fail("AuthFailure.SignatureFailure" if provider == "tencent" else "SignatureDoesNotMatch", "the stand-in refused it: %s" % bad[0])
answers = json.load(open(d + "/keyed.json")) if os.path.exists(d + "/keyed.json") else {}
key = "%s %s %s" % (provider, action, region)
if key not in answers: key = "%s %s" % (provider, action)
if key not in answers:      # (a path that ends in *: the longest that fits)
    stars = sorted((k for k in answers if k.endswith("*") and key.startswith(k[:-1])), key=len)
    if stars: key = stars[-1]
ans = answers.get(key)
if isinstance(ans, list):
    n = d + "/seq-" + re.sub(r"\W", "_", key); k = int(open(n).read()) if os.path.exists(n) else 0
    open(n, "w").write(str(k + 1)); ans = ans[min(k, len(ans) - 1)]
if isinstance(ans, dict) and ans.get("lost"): sys.exit(28)
if ans is None: fail("InvalidAction", "the stand-in has no answer for %s" % action, 404 if provider == "huawei" else 400)
if isinstance(ans, dict) and "error" in ans: fail(ans["error"]["Code"], ans["error"].get("Message", ""), ans.get("status", 400))
if isinstance(ans, dict) and set(ans) == {"status"}: out(ans["status"], {})
out(200, ans)
'''
# The APIs of Hetzner, DigitalOcean and Vultr: answers from $FAKE/cloud.json, by "METHOD /path?query" (or "METHOD /path"): a JSON
# document (200), {"status": N, "body": …}, {"lost": true} (curl gives up: no answer), or a list of them (one a call, and the last from
# then on); 404 for anything else.
# Each call goes in cloud.log as [method, path, body, token]: the token is the one that came on stdin (curl -K -), and
# "IN ARGS" when it was in the arguments
CLOUD = r'''
import json, os, re, sys, urllib.parse
d, a = os.environ["FAKE"], sys.argv[1:]
cfg = sys.stdin.read()
m = re.search(r'header = "Authorization: Bearer ([^"]+)"', cfg)
token = m.group(1) if m else None
if any("Bearer" in x for x in a): token = "IN ARGS"
method, body, url, w = "GET", None, None, None
i = 0
while i < len(a):
    if a[i] == "-X": method = a[i + 1]; i += 1
    elif a[i] in ("--data-binary", "--data", "-d"): body = a[i + 1]; i += 1
    elif a[i] == "-w": w = a[i + 1]; i += 1
    elif a[i] in ("-m", "-H", "-K", "--connect-timeout"): i += 1
    elif a[i].startswith("https://"): url = a[i]
    i += 1
u = urllib.parse.urlparse(url)
path = re.sub(r"^/v[12]", "", u.path) + ("?" + u.query if u.query else "")
with open(d + "/cloud.log", "a") as f: f.write(json.dumps([method, path, json.loads(body) if body else None, token]) + "\n")
# a body of a shape the provider refuses (required fields, no others, their values) is refused here too, and noted in
# cloud.bad, which every test checks is empty at its end
def shape(host, method, path, b):
    s = path.split("?")[0]
    def need(o, req, opt=()):
        assert isinstance(o, dict), "not an object"
        assert set(req) <= set(o), "missing %s" % sorted(set(req) - set(o))
        assert set(o) <= set(req) | set(opt), "unknown %s" % sorted(set(o) - set(req) - set(opt))
    if b is None:
        assert method in ("GET", "DELETE") or re.fullmatch(r"/servers/\d+/actions/(shutdown|poweron|poweroff)|/instances/[^/]+/(halt|start)", s), "no body"
        assert not (host == "api.digitalocean.com" and re.fullmatch(r"/firewalls/[^/]+/rules", s)), "no body"
        return
    if host == "api.hetzner.cloud":
        if s.endswith("/actions/set_rules"):
            need(b, ["rules"]); assert isinstance(b["rules"], list)
            for r in b["rules"]:
                need(r, ["direction", "protocol"], ["port", "source_ips", "destination_ips", "description"])
                assert r["direction"] in ("in", "out") and r["protocol"] in ("tcp", "udp", "icmp", "esp", "gre"), "direction, protocol"
                assert ("port" in r and r["port"]) if r["protocol"] in ("tcp", "udp") else "port" not in r or r["port"] is None, "port"
                if r["direction"] == "in": assert isinstance(r.get("source_ips"), list) and r["source_ips"], "source_ips"
                else: assert isinstance(r.get("destination_ips"), list) and r["destination_ips"], "destination_ips"
        elif s.endswith("/actions/create_image"): need(b, ["type"], ["description", "labels"])
        elif s == "/ssh_keys": need(b, ["name", "public_key"], ["labels"]); assert b["public_key"].startswith("ssh-ed25519 "), "public_key"
        elif s == "/servers":
            need(b, ["name", "server_type", "image", "location", "ssh_keys"], ["start_after_create", "labels", "firewalls", "user_data"])
            assert isinstance(b["ssh_keys"], list) and all(isinstance(k, int) for k in b["ssh_keys"]), "ssh_keys are ids"
        else: raise AssertionError("a body Hetzner takes nowhere here")
    elif host == "api.digitalocean.com":
        if re.fullmatch(r"/firewalls/[^/]+/rules", s):
            need(b, [], ["inbound_rules", "outbound_rules"]); assert b, "no rules"
            for r in b.get("inbound_rules", []):
                need(r, ["protocol", "sources"], ["ports"]); assert r["protocol"] in ("tcp", "udp", "icmp"), "protocol"
                assert isinstance(r.get("ports", ""), str), "ports"
                need(r["sources"], [], ["addresses", "tags", "droplet_ids", "load_balancer_uids", "kubernetes_ids"]); assert r["sources"], "sources"
        elif re.fullmatch(r"/droplets/\d+/actions", s): need(b, ["type"], ["name"])
        elif s == "/account/keys": need(b, ["name", "public_key"]); assert b["public_key"].startswith("ssh-ed25519 "), "public_key"
        elif s == "/droplets":
            need(b, ["name", "region", "size", "image"], ["ssh_keys", "user_data", "tags", "backups", "ipv6", "monitoring", "vpc_uuid"])
            assert isinstance(b["ssh_keys"], list) and all(isinstance(k, (int, str)) for k in b["ssh_keys"]), "ssh_keys"
        else: raise AssertionError("a body DigitalOcean takes nowhere here")
    else:
        if re.fullmatch(r"/firewalls/[^/]+/rules", s):
            need(b, ["ip_type", "protocol", "subnet", "subnet_size"], ["port", "source", "notes"])
            assert b["ip_type"] in ("v4", "v6") and isinstance(b["subnet_size"], int) and not isinstance(b["subnet_size"], bool), "ip_type, subnet_size"
        elif s == "/snapshots": need(b, ["instance_id"], ["description"])
        elif s == "/ssh-keys": need(b, ["name", "ssh_key"]); assert b["ssh_key"].startswith("ssh-ed25519 "), "ssh_key"
        elif s == "/instances":
            need(b, ["region", "plan"], ["os_id", "label", "hostname", "sshkey_id", "user_data", "backups", "enable_ipv6"])
            assert isinstance(b["os_id"], int) and isinstance(b["sshkey_id"], list) and all(isinstance(k, str) for k in b["sshkey_id"]), "os_id, sshkey_id"
        else: raise AssertionError("a body Vultr takes nowhere here")
try: shape(u.netloc, method, path, json.loads(body) if body else None)
except (AssertionError, ValueError) as e:
    with open(d + "/cloud.bad", "a") as f: f.write("%s %s: %s\n" % (method, path, e))
    sys.stdout.write(json.dumps({"error": {"code": "invalid_input", "message": "the stand-in refused it: %s" % e}}))
    if w: sys.stdout.write("\n422")
    sys.exit(0)
answers = json.load(open(d + "/cloud.json")) if os.path.exists(d + "/cloud.json") else {}
key = method + " " + path
ans = answers.get(key, answers.get(method + " " + path.split("?")[0]))
if isinstance(ans, list):
    n = d + "/seq-" + re.sub(r"\W", "_", key); k = int(open(n).read()) if os.path.exists(n) else 0
    open(n, "w").write(str(k + 1)); ans = ans[min(k, len(ans) - 1)]
if isinstance(ans, dict) and ans.get("lost"): sys.exit(28)        # (the answer never came: curl's timeout)
if ans is None: ans = {"status": 404, "body": {"error": {"code": "not_found", "message": "not found"}}}
if not (isinstance(ans, dict) and "status" in ans): ans = {"status": 200, "body": ans}
if ans.get("body") is not None: sys.stdout.write(json.dumps(ans["body"]))
if w: sys.stdout.write("\n%d" % ans["status"])
'''
# The key pairs the tests save for Tencent Cloud and Alibaba Cloud (an id and a secret, as theirs look), which KEYED checks signatures with
KEYS = {"tencent": ("TKID" + "T3stK3y1" * 4, "tcS3cret" + "Ab12" * 6), "alibaba": ("ALID5t" + "Zz09Yy18" * 2 + "Qq", "alS3cret" + "Cd34" * 5 + "Ef"),
        "huawei": ("HW4K" + "T3STK3Y1" * 2, "hwS3cret" + "Gh56" * 8)}
KEYED = KEYED.replace("__KEYS__", repr(KEYS))
# (saved choices, in $FAKE/defaults.json; what it prints is what the real one prints)
DEFAULTS = '''#!/usr/bin/python3 -I
import json, os, sys
p = os.environ["FAKE"] + "/defaults.json"
try: d = json.load(open(p))
except Exception: d = {}
a = sys.argv[1:]
if a[0] == "read":
    v = d.get(a[1], {}).get(a[2])
    if v is None: sys.stderr.write("The domain/default pair of (%s, %s) does not exist\\n" % (a[1], a[2])); sys.exit(1)
    if isinstance(v, bool): print(1 if v else 0)
    elif isinstance(v, list): print("(\\n" + ",\\n".join('    "%s"' % x for x in v) + "\\n)")
    elif isinstance(v, dict): print("{\\n" + "".join('    "%s" = %s;\\n' % (k, x) for k, x in sorted(v.items())) + "}")
    else: print(v)
    sys.exit(0)
if a[0] == "write":
    kind, rest = a[3], a[4:]
    d.setdefault(a[1], {})[a[2]] = {"-string": lambda: rest[0], "-bool": lambda: rest[0] == "true", "-int": lambda: int(rest[0]), "-array": lambda: rest, "-dict": lambda: dict(zip(rest[::2], rest[1::2]))}[kind]()
elif a[0] == "delete":
    if a[2] not in d.get(a[1], {}): sys.exit(1)
    del d[a[1]][a[2]]
else: sys.exit(64)
with open(p, "w") as f: json.dump(d, f, ensure_ascii=False)
'''
# (a secret a test put in $FAKE/keychain-<service>, and no other)
KEYCHAIN = '''#!/bin/bash
# (as the real one: a secret with more than plain letters comes as hex from -w, and as 0xHEX from -g)
export LC_ALL=C
if [ "$1" = -i ]; then      # a line on stdin, as vpn-sync sends a secret: never in the arguments
	read -r line; [[ $line =~ -s\ ([^ ]+) ]] || exit 1; s=${BASH_REMATCH[1]}
	if [[ $line =~ -a\ ([^ ]+) ]]; then printf '%s' "${BASH_REMATCH[1]}" > "$FAKE/keychain-$s.account"; fi
	if [[ $line =~ -X\ ([0-9a-f]+)$ ]]; then printf '%s' "${BASH_REMATCH[1]}" | xxd -r -p > "$FAKE/keychain-$s"
	elif [[ $line =~ -w\ ([^ ]+)$ ]]; then printf '%s' "${BASH_REMATCH[1]}" > "$FAKE/keychain-$s"; else exit 1; fi
	exit 0
fi
s=""; w=0; g=0; what="$1"
while [ $# -gt 0 ]; do case "$1" in -s) s="$2"; shift ;; -w) w=1 ;; -g) g=1 ;; esac; shift; done
[ -f "$FAKE/keychain-$s" ] || exit 44
[ "$what" != delete-generic-password ] || { rm -f "$FAKE/keychain-$s" "$FAKE/keychain-$s.account"; exit 0; }
# (an item's account, as the real one prints its attributes; a test that put only the secret there has "token")
[ $w = 1 ] || [ $g = 1 ] || { printf '    "acct"<blob>="%s"\n' "$(cat "$FAKE/keychain-$s.account" 2>/dev/null || echo token)"; exit 0; }
p=$(cat "$FAKE/keychain-$s"); plain=1
case "$p" in *[!\\ -~]*|*\\"*|*\\\\*) plain=0 ;; esac
hex=$(printf '%s' "$p" | xxd -p | tr -d '\\n')
if [ $w = 1 ]; then if [ $plain = 1 ]; then printf '%s\\n' "$p"; else printf '%s\\n' "$hex"; fi; fi
if [ $g = 1 ]; then
	if [ $plain = 1 ]; then printf 'password: "%s"\\n' "$p" >&2; else printf 'password: 0x%s  "…"\\n' "$(printf '%s' "$hex" | tr a-f A-F)" >&2; fi
fi
'''


# (what Linux has for the Keychain: the same files, a secret on stdin and never in the arguments; $FAKE/secret-tool.down: no session bus)
SECRET_TOOL = '''#!/bin/bash
echo "$*" >> "$FAKE/secret-tool.log"
if [ -f "$FAKE/secret-tool.down" ]; then echo "secret-tool: Cannot autolaunch D-Bus without X11 \\$DISPLAY" >&2; exit 1; fi
cmd=$1; shift; s=""; a=""
[ "$cmd" != store ] || shift
while [ $# -ge 2 ]; do case "$1" in service) s=$2 ;; account) a=$2 ;; esac; shift 2; done
case "$cmd" in
store) cat > "$FAKE/keychain-$s"; printf '%s' "$a" > "$FAKE/keychain-$s.account" ;;
lookup) [ -f "$FAKE/keychain-$s" ] || exit 1; printf '%s' "$(cat "$FAKE/keychain-$s")" ;;
search) [ -f "$FAKE/keychain-$s" ] || exit 1; echo "[/org/freedesktop/secrets/collection/login/1]"; echo "label = $s"; echo "secret = not shown"
	echo "attribute.account = $(cat "$FAKE/keychain-$s.account" 2>/dev/null)"; echo "attribute.service = $s" ;;
clear) rm -f "$FAKE/keychain-$s" "$FAKE/keychain-$s.account" ;;
*) exit 2 ;;
esac
'''
# (a systemd user manager that answers, unless $FAKE/systemd.down; what it was asked is in systemctl.log, and the timer is active from enable to disable)
SYSTEMCTL = '''#!/bin/sh
echo "$*" >> "$FAKE/systemctl.log"
[ ! -f "$FAKE/systemd.down" ] || { echo "Failed to connect to bus: No medium found" >&2; exit 1; }
case "$*" in
*" enable "*) : > "$FAKE/systemd.active" ;;
*" disable "*) rm -f "$FAKE/systemd.active" ;;
*" is-active "*) [ -f "$FAKE/systemd.active" ] ;;
esac
'''


def setUpModule():
    for n, text in (("ssh", SSH), ("aws", AWS), ("ssh-keyscan", KEYSCAN), ("security", KEYCHAIN), ("curl", CURL), ("open", OPENER), ("pbcopy", PBCOPY), ("launchctl", NOTED), ("osascript", NOTED), ("defaults", DEFAULTS), ("cloudapi", CLOUD), ("keyedapi", KEYED), ("secret-tool", SECRET_TOOL), ("xclip", PBCOPY), ("wl-copy", '#!/bin/sh\ncat > "$FAKE/clip.wl"\n'), ("xdg-open", OPENER), ("adb", ADB), ("notify-send", NOTED), ("systemctl", SYSTEMCTL)):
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
        bad = os.path.join(self.fake, "cloud.bad"); bad = self.get(bad) if os.path.exists(bad) else ""
        self.tmp.cleanup()
        self.assertEqual(bad, "", "the cloud stand-in refused a body")

    def put(self, path, text):
        with open(path, "w", encoding="utf-8") as f: f.write(text)

    def get(self, path):
        with open(path, encoding="utf-8", errors="replace") as f: return f.read()

    def ssh(self, rules):
        self.put(self.fake + "/ssh.json", json.dumps(rules))

    def notified(self):
        """The notifications that were asked for, one line each as osascript's stand-in logs them (on Linux, made of notify-send's)."""
        if not LINUX: return self.log("osascript")
        return ["\t".join(["-e", "on run a", "-e", "display notification (item 1 of a) with title (item 2 of a)", "-e", "end run", f[2], f[1], ""]) for f in (l.split("\t") for l in self.log("notify-send"))]

    def clear_notified(self):
        p = self.fake + "/" + ("notify-send" if LINUX else "osascript") + ".log"
        if os.path.exists(p): os.remove(p)

    def prefs_file(self):
        """Where the app's saved choices are: the stand-in's defaults.json on a Mac, ~/.config/vpn-sync/prefs on Linux."""
        return self.conf + "/prefs" if LINUX else self.fake + "/defaults.json"

    def saved(self):
        """What vpn-sync prefs saved, as the Mac's defaults keeps it (on Linux: read back from the file, with the same keys and values)."""
        if not LINUX: return json.loads(self.get(self.fake + "/defaults.json"))["local.vpn-sync"]
        out = {}
        for line in self.get(self.prefs_file()).splitlines():
            k, v = line.split("=", 1); v = v.replace("\\n", "\n")
            if k == "AppleLanguages": v = v.split("\n")
            elif k in ("groupByPerson", "notify", "limitAlerts", "menuBarLimits", "monitoring"): v = v == "1"
            elif k == "usageWarnAt": v = int(v)
            elif k == "deviceKinds": v = dict(re.findall(r'"([^"]+)" = (\w+);', v))
            out[k] = v
        return out

    def set_language(self, *languages):
        """What the app has chosen as its language, or this system's: a Mac's (-g) or Linux's (LANGUAGE)."""
        if LINUX: return {"LANGUAGE": ":".join(l.replace("-", "_") for l in languages)}
        d = json.loads(self.get(self.fake + "/defaults.json")) if os.path.exists(self.fake + "/defaults.json") else {}
        d["-g"] = {"AppleLanguages": list(languages)}; self.put(self.fake + "/defaults.json", json.dumps(d)); return {}

    def blocked(self, *ways):
        self.put(self.fake + "/blocked", "\n".join(ways))

    def aws(self, answers):
        self.put(self.fake + "/aws.json", json.dumps(answers))

    def log(self, name):
        p = os.path.join(self.fake, name + ".log")
        return self.get(p).splitlines() if os.path.exists(p) else []

    def run_cli(self, *args, stdin="", cwd=None, more=None, split=False):
        env = {"PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.home, "TMPDIR": self.home + "/tmp", "FAKE": self.fake,
               "VPNSYNC_NO_MUX": self.no_mux, "VPNSYNC_RETRY": "0", "LANG": self.lang, "VPN_SYNC_APP": self.home + "/no app"}
        env.update(more or {})
        r = subprocess.run(["/bin/bash", CLI, *args], input=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE if split else subprocess.STDOUT,
                           universal_newlines=True, encoding="utf-8", env=env, cwd=cwd or self.home, timeout=60)
        return (r.returncode, r.stdout, r.stderr) if split else (r.returncode, r.stdout)

    def json_of(self, *args, rc=0, more=None):
        """--json: stdout is one JSON document and nothing else; the exit code is what the text's is."""
        code, out, err = self.run_cli(*args, "--json", more=more, split=True)
        self.assertEqual(code, rc, out + err)
        return json.loads(out)
    no_mux, lang = "1", "en_US.UTF-8"

    def server(self, name, alias=None, host="203.0.113.1", region="", extra=""):
        shutil.copy(self.key, self.conf + "/keys/%s.pem" % name)
        self.put(self.conf + "/%s.conf" % name, 'HOST=%s\nSSH_USER=root\nSSH_KEY="%s/keys/%s.pem"\nSSH_PORT=22\nHOST_ALIAS=%s\nDEST_PARENT="%s/Desktop"\n%sLIGHTSAIL_INSTANCE=%s\n%s'
                 % (host, self.conf, name, alias or name, self.home, "LIGHTSAIL_REGION=%s\n" % region if region else "", name, extra))
        with open(self.conf + "/known_hosts", "a") as f: f.write("%s %s\n" % (alias or name, HOSTKEY % name))

    def profiles(self, devices, one=False):
        # (packed as the server does: compressed, but not when it's asked for ONE device's)
        src = os.path.join(self.tmp.name, "src"); shutil.rmtree(src, ignore_errors=True)
        for d in ("OpenVPN", "WireGuard"): os.makedirs(os.path.join(src, d))
        for n in devices:
            self.put(src + "/OpenVPN/%s.ovpn" % n, "remote 203.0.113.1 443\n" + devices[n])
            self.put(src + "/WireGuard/%s.conf" % n, devices[n])
        tar = os.path.join(self.tmp.name, "p.tgz")
        subprocess.run(["tar", "cf" if one else "czf", tar, "-C", src, "."], check=True, env={"COPYFILE_DISABLE": "1", "PATH": "/usr/bin:/bin"})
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

    def test_openvpn_connect_follows_a_new_address_unless_told_not_to(self):
        d = self.home + "/Library/Application Support/OpenVPN Connect/profiles"; os.makedirs(d); f = d + "/phone.ovpn"
        for how, follows in (((), True), (("--no-apps",), False), ({"VPNSYNC_NO_APPS": "1"}, False)):
            self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.9\n"); self.put(f, "remote 203.0.113.9 443\n")
            self.ssh(self.profiles({"phone": "x"}))
            rc, out = self.run_cli(*how, "tokyo") if isinstance(how, tuple) else self.run_cli("tokyo", more=how)
            self.assertEqual(rc, 0, out); self.assertEqual(self.get(f), "remote 203.0.113.%d 443\n" % (1 if follows else 9), how)
            self.assertEqual("OpenVPN Connect: updated phone.ovpn" in out, follows, how)

    def test_editing_keeps_the_last_address(self):
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.9\n")
        rc, out = self.run_cli("server", "edit", "tokyo", "--host", "203.0.113.1", "--user", "ubuntu")
        self.assertEqual(rc, 0, out); self.assertEqual(self.get(self.conf + "/tokyo.last-ip"), "203.0.113.9\n")
        self.run_cli("server", "edit", "tokyo", "--host", "203.0.113.7")
        self.assertEqual(self.get(self.conf + "/tokyo.last-ip"), "203.0.113.7\n")

    def test_a_last_address_that_is_no_address_is_taken_as_none(self):
        # (the file's content becomes part of a folder's name on the Desktop)
        self.server("tokyo"); os.makedirs(self.home + "/Desktop/elsewhere/Split")
        for what in ("../elsewhere/x", "203.0.113.9/../../elsewhere", "tokyo.example.com", "203.0.113.9 x", "203.0.113.9\n../elsewhere", ""):
            self.put(self.conf + "/tokyo.last-ip", what + "\n")
            self.assertEqual(self.json_of("server", "list")["servers"][0]["last_ip"], None, what)
        self.put(self.conf + "/tokyo.last-ip", "203.0.113.9\n")
        self.assertEqual(self.json_of("server", "list")["servers"][0]["last_ip"], "203.0.113.9")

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

    def test_a_server_that_cant_be_logged_in_to_isnt_kept(self):
        """a failed add leaves nothing behind: the same name works as soon as what was wrong is fixed"""
        add = ("server", "add", "tokyo", "--host", "203.0.113.2", "--key", self.key, "--hostkey-line", HOSTKEY % "x")
        for rules, why in (([["", 255, ""]], "couldn't log in as ubuntu, so tokyo isn't saved"), ([["sudo", 1, ""]], "can't use sudo without a password, so tokyo isn't saved")):
            self.ssh(rules); rc, out = self.run_cli(*add); self.assertEqual(rc, 1, out); self.assertIn(why, out.splitlines()[-1]); self.assertNotIn("added server", out)
            self.assertEqual([f for f in os.listdir(self.conf) if "tokyo" in f], []); self.assertEqual(os.listdir(self.conf + "/keys"), []); self.assertEqual(self.get(self.conf + "/known_hosts"), "")
            self.assertTrue(os.path.exists(self.key))
        # a key kept under that name before is as it was, and another server's pin stays
        self.server("osaka"); pins = self.get(self.conf + "/known_hosts"); self.put(self.conf + "/keys/tokyo.pem", "an older key\n")
        self.ssh([["", 255, ""]]); self.assertEqual(self.run_cli(*add)[0], 1)
        self.assertEqual(self.get(self.conf + "/keys/tokyo.pem"), "an older key\n"); self.assertEqual(sorted(os.listdir(self.conf + "/keys")), ["osaka.pem", "tokyo.pem"]); self.assertEqual(self.get(self.conf + "/known_hosts"), pins)
        self.ssh([]); rc, out = self.run_cli(*add); self.assertEqual(rc, 0, out); self.assertIn("added server tokyo\n  login ok", out)
        self.assertTrue(os.path.exists(self.conf + "/tokyo.conf")); self.assertEqual(self.get(self.conf + "/keys/tokyo.pem"), self.get(self.key))
        # and one that is saved isn't touched by adding it again
        self.ssh([["", 255, ""]]); rc, out = self.run_cli(*add); self.assertEqual(rc, 1); self.assertIn("already exists", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))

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

    def test_rename_and_remove_take_the_plan_and_the_pins(self):
        self.server("tokyo"); self.server("usa", host="203.0.113.2")
        self.put(self.conf + "/backups.json", json.dumps({"folder": "/x", "every": "day", "keep": 5, "skipped": ["tokyo"], "results": {"tokyo": {"file": "a"}, "usa": {"file": "b"}}}))
        for a in (("pin", "tokyo", "tv"), ("pin", "usa", "tv"), ("kind", "tokyo", "tv", "appletv"), ("kind", "usa", "pc", "windows")): self.assertEqual(self.run_cli("prefs", *a)[0], 0)
        plan = lambda: json.loads(self.get(self.conf + "/backups.json")); look = self.saved
        rc, out = self.run_cli("server", "rename", "tokyo", "osaka"); self.assertEqual(rc, 0, out)
        self.assertEqual(plan()["skipped"], ["osaka"]); self.assertEqual(plan()["results"], {"osaka": {"file": "a"}, "usa": {"file": "b"}})
        self.assertEqual(look(), {"pinned": "osaka/tv\nusa/tv", "deviceKinds": {"osaka/tv": "appleTV", "usa/pc": "windows"}})
        rc, out = self.run_cli("server", "remove", "osaka"); self.assertEqual(rc, 0, out)
        self.assertEqual(plan()["skipped"], []); self.assertEqual(plan()["results"], {"usa": {"file": "b"}})
        self.assertEqual(look(), {"pinned": "usa/tv", "deviceKinds": {"usa/pc": "windows"}})
        # nothing of the kind: nothing is written
        os.remove(self.prefs_file()); os.remove(self.conf + "/backups.json"); self.run_cli("server", "rename", "usa", "home")
        self.assertFalse(os.path.exists(self.prefs_file())); self.assertFalse(os.path.exists(self.conf + "/backups.json"))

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
        # its own version, with or without server tools, and not theirs: they stay behind when a release changes only the apps
        self.assertEqual(self.run_cli("--version"), (0, "vpn-sync %s\n" % MINE))
        self.bundle("1.3.0")
        for a in ("version", "--version"): self.assertEqual(self.run_cli(a), (0, "vpn-sync %s\n" % MINE))

    def test_json_server_list_and_version(self):
        self.server("tokyo"); self.server("home", host="203.0.113.2", extra="JUMP=tokyo\n"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.1")
        self.assertEqual(self.json_of("server", "list"), {"servers": [{"name": "home", "host": "203.0.113.2", "last_ip": None, "user": "root", "jump": "tokyo", "provider": None, "provider_id": None},
                                                                     {"name": "tokyo", "host": "203.0.113.1", "last_ip": "203.0.113.1", "user": "root", "jump": None, "provider": None, "provider_id": None}]})
        self.assertEqual(self.json_of("server", "list")["servers"][1]["name"], "tokyo")
        self.assertEqual(self.run_cli("server", "list", "--json", "x")[0], 1)
        self.assertEqual(self.json_of("version"), {"version": MINE, "tools": None}); self.bundle("1.3.0")
        self.assertEqual(self.json_of("version"), {"version": MINE, "tools": "1.3.0"}); self.assertEqual(self.json_of("--version"), {"version": MINE, "tools": "1.3.0"})
        self.assertEqual(self.run_cli("version", "--nonsense")[0], 1)
        self.assertEqual(self.log("ssh"), [])

    def latest(self, tag):
        self.put(self.fake + "/latest.json", json.dumps({"url": "https://api.github.com/x", "tag_name": tag, "name": "VPN Sync " + tag, "draft": False}))

    def test_version_latest(self):
        self.bundle("1.5.0")        # (server tools older than the command, as after a release that changed only the apps)
        mine = "vpn-sync %s\n" % MINE
        # without a way to ask: the version, one line of its own, and 1; nothing is asked unless it's wanted
        self.assertEqual(self.run_cli("version"), (0, mine)); self.assertEqual(self.log("curl"), [])
        rc, out, err = self.run_cli("version", "--latest", split=True); self.assertEqual((rc, out), (1, mine)); self.assertEqual(err, "vpn-sync: couldn't ask GitHub for the newest version (is this Mac online?)\n")
        # what is asked: one request for the public list of releases, over https, with a short timeout and nothing else
        (asked,) = self.log("curl"); self.assertEqual(asked.split("\t")[:-1][-1], "https://api.github.com/repos/HenryCooper86/vpn-sync/releases/latest")
        self.assertIn("--proto\t=https\t", asked); self.assertRegex(asked, r"\t-m\t6\t"); self.assertNotRegex(asked, r"(?i)authorization|token|--data|-d\t|-u\t|--user|-K\t|cookie|-e\t")
        self.latest("v" + NEW); self.put(self.fake + "/curl.log", "")
        text = mine + "  %s is out (this is %s): https://github.com/HenryCooper86/vpn-sync/releases/tag/v%s\n  to update: " % (NEW, MINE, NEW) + ("git pull in VPN Sync's folder and then ./install-linux.sh, as you installed it\n" if LINUX else "the app from that page, or brew upgrade vpn-sync, or git pull in VPN Sync's folder and then ./install-mac.sh, as you installed it\n")
        self.assertEqual(self.run_cli("version", "--latest"), (0, text)); self.assertEqual(self.run_cli("version", "--json", "--latest")[0], 0)
        # its own release is the newest, whatever the server tools' version is
        self.latest(MINE); self.assertEqual(self.run_cli("version", "--latest"), (0, mine + "  this is the newest version\n"))
        self.latest("v" + OLD); self.assertEqual(self.run_cli("version", "--latest"), (0, mine + "  this is newer than the newest release (%s)\n" % OLD))
        self.latest("v" + WIDER); self.assertIn(WIDER + " is out", self.run_cli("version", "--latest")[1])
        for bad in ("latest", "", "v1.6; rm -rf /"): self.latest(bad); self.assertEqual(self.run_cli("version", "--latest")[0], 1, bad)
        self.put(self.fake + "/latest.json", "<html>"); self.assertEqual(self.run_cli("version", "--latest")[0], 1)
        # as JSON: what it asked and what it found, in numbers and words a script can read; one that can't ask has "error", and 1
        self.latest("v" + NEW); got = self.json_of("version", "--latest")
        self.assertEqual(got, {"version": MINE, "tools": "1.5.0", "latest": NEW, "newer": True, "url": "https://github.com/HenryCooper86/vpn-sync/releases/tag/v" + NEW, "error": None})
        self.latest("v" + MINE); got = self.json_of("version", "--latest"); self.assertEqual((got["newer"], got["url"]), (False, None))
        os.remove(self.fake + "/latest.json"); rc, out, err = self.run_cli("version", "--latest", "--json", split=True); self.assertEqual(rc, 1)
        self.assertEqual(json.loads(out), {"version": MINE, "tools": "1.5.0", "latest": None, "newer": None, "url": None, "error": "couldn't ask GitHub for the newest version (is this Mac online?)"})
        # a Mac without the tools can still ask what is out
        shutil.rmtree(self.home + "/.local/share"); self.latest("v" + NEW); rc, out = self.run_cli("version", "--latest"); self.assertEqual(rc, 0); self.assertIn("%s is out (this is %s)" % (NEW, MINE), out)
        self.assertEqual(self.run_cli("version", "--now")[0], 1); self.assertEqual(self.run_cli("version", "--latest", "x")[0], 1)

    def test_doctor_says_when_a_newer_version_is_out(self):
        self.bundle("1.3.0"); self.server("tokyo"); self.ssh([self.answers()])
        note = "  --  vpn-sync %s is out (this is %s): https://github.com/HenryCooper86/vpn-sync/releases/tag/v%s (to update: " % (NEW, MINE, NEW) + ("git pull in VPN Sync's folder and then ./install-linux.sh, as you installed it" if LINUX else "the app from that page, or brew upgrade vpn-sync, or git pull in VPN Sync's folder and then ./install-mac.sh, as you installed it") + ")\n"
        # not online: nothing is said, and it is as it was
        rc, out = self.run_cli("doctor"); self.assertEqual(rc, 0, out); self.assertNotIn("is out", out); self.assertTrue(out.endswith("\nNothing to fix.\n"), out)
        (asked,) = self.log("curl"); self.assertRegex(asked, r"\t-m\t3\t"); self.assertRegex(asked, r"--connect-timeout\t3\t")
        self.latest("v" + NEW); rc, out = self.run_cli("doctor"); self.assertEqual(rc, 0, out); self.assertIn(THIS + "\n  ok  vpn-sync %s, with server tools 1.3.0\n" % MINE, out); self.assertIn(note, out); self.assertTrue(out.endswith("\nNothing to fix.\n"), out)
        self.assertIn({"status": "note", "text": note[6:-1]}, self.json_of("doctor")["sections"][0]["checks"])
        # this version, or an older one: nothing, though the server tools (1.3.0) are older than the newest release
        for tag in ("v" + MINE, "v" + OLD): self.latest(tag); self.assertNotIn("is out", self.run_cli("doctor")[1])
        # the Mac app's switch: no command asks
        self.latest("v" + NEW); self.put(self.fake + "/curl.log", ""); rc, out = self.run_cli("doctor", more={"VPNSYNC_NO_LATEST": "1"}); self.assertEqual(rc, 0, out); self.assertNotIn("is out", out); self.assertEqual(self.log("curl"), [])
        # no server tools here: the command still knows its own version
        shutil.rmtree(self.home + "/.local/share"); self.assertIn(note, self.run_cli("doctor")[1])

    def test_json_online(self):
        self.server("tokyo"); self.server("usa", host="203.0.113.9", extra="VPN_HOSTS=\n")
        self.ssh([["vpn-status$", 0, self.SNAP % (1000, 2048, 4096, 950, "PAUSED\ttablet\tmanual\t2026-12-01\n")]])
        self.assertEqual(self.json_of("online", "tokyo"), {"online": 2, "paused": 1, "servers": [{"name": "tokyo", "online": 2, "paused": 1}]})
        self.assertEqual(self.json_of("online")["online"], 4)
        self.blocked("203.0.113.9:22", "10.8.0.1:22", "10.7.0.1:22")
        # (a server that doesn't answer: the exit code is 1, as the text's is, and it is said in its entry)
        got = self.json_of("online", rc=1)
        self.assertEqual(got, {"online": 2, "paused": 1, "servers": [{"name": "tokyo", "online": 2, "paused": 1}, {"name": "usa", "error": "can not be reached"}]})
        self.assertEqual(self.run_cli("online", "--json", "--now")[0], 1)

    def test_json_doctor(self):
        self.bundle(); self.server("tokyo")
        self.ssh([self.answers(tools="1.2.3", disk="95%", more="REBOOT\t1\n")])
        got = self.json_of("doctor", rc=1); self.assertFalse(got["ok"]); self.assertEqual(got["problems"], 2)
        self.assertEqual([x["name"] for x in got["sections"]], [THIS, "tokyo"])
        mac, tokyo = got["sections"]
        self.assertEqual(mac["checks"][0], {"status": "ok", "text": "vpn-sync %s, with server tools 1.3.0" % MINE})
        self.assertIn({"status": "problem", "text": "server tools 1.2.3, this Mac has 1.3.0: vpn-sync update tokyo tools"}, tokyo["checks"])
        self.assertIn({"status": "problem", "text": "its disk is 95% full"}, tokyo["checks"]); self.assertIn({"status": "note", "text": "needs a reboot to finish an update: vpn-sync reboot tokyo"}, tokyo["checks"])
        self.assertEqual(sum(c["status"] == "problem" for x in got["sections"] for c in x["checks"]), got["problems"])
        self.assertNotIn("to fix", json.dumps(got))
        self.ssh([self.answers()]); got = self.json_of("doctor", "tokyo"); self.assertTrue(got["ok"]); self.assertEqual([x["name"] for x in got["sections"]], [THIS, "tokyo"])
        self.assertEqual(os.listdir(self.home + "/tmp"), [])       # (nothing of it is left behind)
        # not a server: nothing on stdout, and the same exit code
        rc, out, err = self.run_cli("doctor", "nobody", "--json", split=True); self.assertEqual(rc, 1); self.assertIn("no server named 'nobody'", err)
        got = json.loads(out); self.assertEqual((got["ok"], got["problems"], got["sections"][-1]), (False, 1, {"name": "nobody", "checks": []}))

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
        for line in (THIS + "\n  ok  vpn-sync %s, with server tools 1.3.0\n" % MINE, "  --  the Mac app isn't in /Applications" if not LINUX else "  ok  secrets are kept ", "  ok  python3", "  ok  an AWS key, for Lightsail", "\ntokyo\n  ok  its SSH key and pinned host key\n",
                     "  ok  server tools 1.3.0\n  ok  running: openvpn wireguard hysteria2\n  ok  disk 41% used\n  ok  its clock agrees with this Mac's\n"):
            self.assertIn(line, out)
        self.assertTrue(out.endswith("\nNothing to fix.\n"), out); self.assertNotIn("!!", out)
        # nothing was changed there: one look, and one question
        self.assertEqual(len(self.log("ssh")), 4, self.log("ssh"))
        # only the one that's named
        rc, out = self.run_cli("doctor", "home")
        self.assertEqual(rc, 0, out); self.assertNotIn("tokyo", out); self.assertIn("\nhome\n", out)

    def test_doctor_and_a_name_of_your_own(self):
        self.bundle(); self.server("tokyo")
        on = "DDNS\ton\town\tvpn.example.com\t203.0.113.1\t%s\t1700000000\t%s\n"
        for leads, err, line in (("203.0.113.1", "-", "  ok  dynamic DNS: vpn.example.com leads to its IP\n"),
                                 ("203.0.113.9", "it leads to 203.0.113.9, not to this server's IP 203.0.113.1",
                                  "  !!  dynamic DNS: vpn.example.com, a name of your own, leads to 203.0.113.9, not its IP 203.0.113.1: change its record where you keep your DNS\n"),
                                 ("-", "-", "  !!  dynamic DNS: vpn.example.com, a name of your own, leads to nothing, not its IP 203.0.113.1: change its record where you keep your DNS\n")):
            self.ssh([self.answers(more=on % (leads, err))]); rc, out = self.run_cli("doctor"); self.assertIn(line, out)
            self.assertNotIn("moves it", out); self.assertNotIn("couldn't be moved", out)
        # IPv6 on and no record for it: a sync wouldn't add one
        v6 = "IPV6\ton\t2001:db8::9\t2001:db8::9\tvpn.example.com doesn't lead to 2001:db8::9 over IPv6 yet\n"
        self.ssh([self.answers(more=on % ("203.0.113.1", "-") + v6)]); rc, out = self.run_cli("doctor")
        self.assertIn("  !!  IPv6: vpn.example.com doesn't lead to 2001:db8::9 over IPv6 yet: give it an AAAA record for 2001:db8::9 where you keep your DNS (a name of your own)\n", out)
        self.assertNotIn("that follows it", out)
        self.ssh([self.answers(more="DDNS\ton\tduckdns\ttokyo.duckdns.org\t203.0.113.1\t203.0.113.1\t1700000000\t-\n" + v6.replace("vpn.example.com", "tokyo.duckdns.org"))])
        self.assertIn("over IPv6 yet: vpn-sync tokyo (that follows it)\n", self.run_cli("doctor")[1])

    def test_doctor_and_dynamic_dns(self):
        self.bundle(); self.server("tokyo")
        on = "DDNS\ton\tduckdns\ttokyo.duckdns.org\t203.0.113.1\t%s\t1700000000\t%s\n"
        for leads, err, line in (("203.0.113.1", "-", "  ok  dynamic DNS: tokyo.duckdns.org leads to its IP\n"),
                                 ("203.0.113.9", "-", "  !!  dynamic DNS: tokyo.duckdns.org leads to 203.0.113.9, not its IP 203.0.113.1: vpn-sync tokyo (that moves it)\n"),
                                 ("-", "-", "  !!  dynamic DNS: tokyo.duckdns.org leads to nothing, not its IP 203.0.113.1: vpn-sync tokyo (that moves it)\n"),
                                 ("203.0.113.9", "no answer from DuckDNS", "  !!  dynamic DNS: tokyo.duckdns.org couldn't be moved to its IP (no answer from DuckDNS); it's tried again every 15 minutes, or now: vpn-sync tokyo\n"),
                                 ("203.0.113.9", "DuckDNS refused the update: is the name in the account whose token this is?",
                                  "  !!  dynamic DNS: tokyo.duckdns.org couldn't be moved to its IP (DuckDNS refused the update: is the name in the account whose token this is?): vpn-sync ddns tokyo duckdns tokyo.duckdns.org, with a token that works\n")):
            self.ssh([self.answers(more=on % (leads, err))]); rc, out = self.run_cli("doctor"); self.assertIn(line, out)
        self.ssh([self.answers(more="DDNS\toff\n")]); self.assertNotIn("dynamic DNS", self.run_cli("doctor")[1])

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
        # an update that fixes a security hole is one of them
        self.ssh([self.answers(more="UPDATE\txray\tXray (Reality)\t26.10.2\t26.10.31\t1\turgent\n")]); rc, out = self.run_cli("doctor"); self.assertEqual(rc, 1, out)
        self.assertIn("  !!  Xray (Reality) 26.10.31 fixes a security hole (this is 26.10.2): vpn-sync update tokyo apply xray\n", out); self.assertNotIn("  --  Xray", out)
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

    def test_doctor_checks_what_a_server_watches(self):
        self.bundle(); self.server("tokyo"); self.server("home", host="203.0.113.2")
        tell = lambda tokyo, home: self.ssh([["@203.0.113.1 echo DISK", 0, self.answers(more=tokyo)[2]], ["@203.0.113.2 echo DISK", 0, self.answers(more=home)[2]]])
        on = "NOTIFY\ton\twebhook\t%s\t0\t-\n"
        # two with alerts on and none watching the other: advice (and nothing to fix)
        tell(on % "tokyo", on % "home"); rc, out = self.run_cli("doctor"); self.assertEqual(rc, 0, out)
        self.assertIn("Between servers\n  --  no server watches another, so one that hangs or loses its network stays silent: vpn-sync alerts home watch tokyo\n", out)
        # one watches the other where this Mac finds it: nothing more to say; and the same with only one of them looked at
        tell(on % "tokyo" + "WATCH\thome\tup\t0\t203.0.113.2\t22\n", on % "home"); rc, out = self.run_cli("doctor"); self.assertEqual(rc, 0, out)
        self.assertIn("  ok  watches: home\n", out); self.assertNotIn("Between servers", out)
        rc, out = self.run_cli("doctor", "home"); self.assertNotIn("Between servers", out)
        # alerts on in one only: no advice
        tell(on % "tokyo", "NOTIFY\toff\n"); self.assertNotIn("Between servers", self.run_cli("doctor")[1])
        # watched at an address that isn't the one this Mac has now: the command that puts it right
        for there, said in (("203.0.113.99\t22", "it watches home at 203.0.113.99 port 22, and this Mac has 203.0.113.2 port 22 for it now: vpn-sync alerts tokyo watch home"),
                            ("203.0.113.2\t2200", "it watches home at 203.0.113.2 port 2200, and this Mac has 203.0.113.2 port 22 for it now: vpn-sync alerts tokyo watch home")):
            tell(on % "tokyo" + "WATCH\thome\tup\t0\t%s\n" % there, "NOTIFY\toff\n"); rc, out = self.run_cli("doctor"); self.assertEqual(rc, 1, out)
            self.assertIn("  !!  %s\n" % said, out); self.assertTrue(out.endswith("\n1 thing to fix: the line marked !!\n"), out)
        self.put(self.conf + "/home.last-ip", "203.0.113.50"); tell(on % "tokyo" + "WATCH\thome\tup\t0\t203.0.113.2\t22\n", "NOTIFY\toff\n")
        self.assertIn("this Mac has 203.0.113.50 port 22 for it now: vpn-sync alerts tokyo watch home\n", self.run_cli("doctor")[1])
        # one that isn't a server here, and one that can't be watched from there
        tell(on % "tokyo" + "WATCH\tghost\tup\t0\t203.0.113.7\t22\n", "NOTIFY\toff\n")
        self.assertIn("  !!  it watches ghost, and this Mac has no server of that name (removed or renamed?): vpn-sync alerts tokyo unwatch ghost\n", self.run_cli("doctor")[1])
        self.server("far", host="", extra="JUMP=home\nPRIVATE_IP=10.0.0.9\n"); tell(on % "tokyo" + "WATCH\tfar\tup\t0\t10.0.0.9\t22\n", "NOTIFY\toff\n")
        self.assertIn("  !!  it watches far, which it can't any more (far is reached through home, on a private network: only home can watch it): vpn-sync alerts tokyo unwatch far\n", self.run_cli("doctor", "tokyo")[1])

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

    @MAC_ONLY
    def test_doctor_on_a_mac_that_isnt_set_up(self):
        rc, out = self.run_cli("doctor", more={"PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin"})
        self.assertEqual(rc, 1, out)
        self.assertIn("  !!  vpn-sync %s, but the server tools it uploads aren't in " % MINE, out); self.assertIn("  --  no servers yet: vpn-sync server add ", out); self.assertIn("  --  vpn-sync isn't in your PATH", out)
        # the app and the command go together
        app = self.home + "/VPN Sync.app"; os.makedirs(app + "/Contents")
        self.put(app + "/Contents/Info.plist", '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>1.2.9</string></dict></plist>\n')
        self.bundle("1.3.0"); rc, out = self.run_cli("doctor", more={"VPN_SYNC_APP": app})
        self.assertEqual(rc, 1, out); self.assertIn("  !!  the Mac app is 1.2.9 and this command %s: run ./install-mac.sh again, which installs both\n" % MINE, out)
        # (an app of the command's x.y goes with it, whatever the server tools' version)
        same = "%d.%d.0" % (_MAJOR, _MINOR); self.put(app + "/Contents/Info.plist", self.get(app + "/Contents/Info.plist").replace("1.2.9", same))
        self.bundle("1.2.3"); rc, out = self.run_cli("doctor", more={"VPN_SYNC_APP": app, "PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin:" + self.home + "/.local/bin"})
        self.assertEqual(rc, 0, out); self.assertIn("  ok  the Mac app, %s\n" % same, out); self.assertNotIn("PATH", out)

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
        mac_app = {"app", "iphone", "reach"}          # (need the Mac app: not offered on Linux)
        self.assertEqual(sorted(set(cli) - {"probe-info"} - (mac_app if LINUX else set()) - set(first)), [])
        if LINUX: self.assertEqual(mac_app & set(first), set())
        self.assertLessEqual({"tokyo", "home", "--check", "--version"}, set(first))
        for words, offered in ((("status", ""), ["home", "tokyo"]), (("tokyo", ""), ["home", "tokyo"]), (("--check", "tokyo", ""), ["home", "tokyo"]), (("doctor", "tokyo", ""), ["--json", "home", "tokyo"]),
                               (("server", "list", ""), ["--json"]), (("version", ""), ["--json", "--latest"]), (("update", "tokyo", "status", ""), ["--json"]), (("online", ""), ["--json", "home", "tokyo"]), (("usage", "tokyo", ""), ["--json", "--raw", "home", "tokyo"]),
                               (("pause", "tokyo", ""), ["laptop", "phone", "tv"]), (("limit", "tokyo", "phone", ""), ["--action", "--clear", "--daily", "--monthly"]),
                               (("update", "tokyo", ""), ["apply", "check", "security", "status", "tools"]), (("update", "tokyo", "apply", ""), ["all", "pocketid", "sing-box", "xray"]),
                               (("server", ""), ["add", "edit", "hostkey", "install", "list", "newkey", "probe", "remove", "rename", "uninstall"]), (("server", "newkey", ""), ["home", "tokyo"]), (("server", "remove", ""), ["home", "tokyo"]), (("server", "uninstall", ""), ["home", "tokyo"]),
                               (("server", "uninstall", "tokyo", ""), ["--dry-run", "--with-addons", "--yes"]),
                               (("server", "add", "x", "--key", ""), ["FILES"]), (("backup", "tokyo", ""), ["FILES"]), (("restore", ""), ["home", "tokyo"]),
                               (("ports", "set", "tokyo", ""), ["openvpn", "reality", "wireguard"]), (("ports", "set", "tokyo", "openvpn", ""), []), (("ports", "set", "tokyo", "openvpn", "443", ""), ["--yes", "tcp", "udp"]),
                               (("ports", "fallback", "tokyo", "on", ""), ["--yes", "tcp", "udp"]), (("aws", "stop", ""), ["home", "tokyo"]), (("aws", "set", ""), []),
                               (("cloud", ""), ["allowance", "console", "create", "delete", "firewall", "ip", "list", "policy", "regions", "restart", "sizes", "snapshot", "snapshots", "start", "state", "static-ip", "stop", "token"]),
                               (("cloud", "create", ""), ["alibaba", "digitalocean", "hetzner", "huawei", "lightsail", "tencent", "vultr"]), (("cloud", "create", "hetzner", "x", ""), ["--dry-run", "--install", "--json", "--region", "--size", "--yes"]),
                               (("cloud", "sizes", "vultr", ""), ["--json", "--region"]), (("overview", ""), ["--json", "--no-allowance", "--no-reach", "home", "tokyo"]), (("best", ""), ["--json", "home", "tokyo"]), (("guest-pass", "tokyo", ""), ["--cap", "--days", "--json", "--label", "--limit"]),
                               (("cloud", "regions", ""), ["alibaba", "digitalocean", "hetzner", "huawei", "lightsail", "tencent", "vultr"]),
                               (("cloud", "token", ""), ["remove", "set", "status"]), (("cloud", "token", "set", ""), ["alibaba", "digitalocean", "hetzner", "huawei", "lightsail", "tencent", "vultr"]),
                               (("cloud", "list", ""), ["alibaba", "digitalocean", "hetzner", "huawei", "lightsail", "tencent", "vultr"]), (("cloud", "stop", ""), ["home", "tokyo"]), (("cloud", "stop", "tokyo", ""), []),
                               (("server", "edit", "tokyo", "--provider", ""), ["alibaba", "digitalocean", "hetzner", "huawei", "none", "tencent", "vultr"]),
                               (("sub", "tokyo", "push", "phone", ""), ["home", "tokyo"]), (("service", "tokyo", "all", ""), ["restart", "start", "status", "stop"]),
                               (("--ip", ""), []), (("help", ""), []), (("completion", ""), ["bash", "install", "zsh"]),
                               # (--yes wherever a command may change a provider's firewall that guards other servers too)
                               (("ports", "open", "tokyo", ""), ["--yes"]), (("ports", "set", "tokyo", "wireguard", "51999", ""), ["--yes"]), (("ports", "fallback", "tokyo", "off", ""), ["--yes"]),
                               (("guard", "tokyo", ""), ["off", "on", "status", "used"]), (("guard", "tokyo", "on", ""), ["--allowance", "--counts", "--keep", "--used"]), (("guard", "tokyo", "status", ""), ["--json"]),
                               (("reality", "tokyo", ""), ["site", "sites", "status", "xhttp"]), (("reality", "tokyo", "sites", ""), ["--json"]),
                               (("reality", "tokyo", "xhttp", ""), ["off", "on"]), (("reality", "tokyo", "xhttp", "on", ""), ["--yes"]),
                               (("addon", "tokyo", "install", "bbr", ""), ["--no-snapshot", "--port", "--yes"]), (("addon", "tokyo", "custom", "x", ""), ["--file", "--kind", "--name", "--no-snapshot", "--ports", "--unit", "--url", "--yes"]),
                               (("addon", "tokyo", "hop", "hysteria2", "on", ""), ["--yes"]), (("sub", "tokyo", "on", ""), ["--accept-tos", "--yes"]), (("ssh-port", "tokyo", "on", ""), ["--yes"]),
                               (("restore", "tokyo", "f", ""), ["--no-snapshot", "--replace", "--yes"]), (("server", "install", "tokyo", ""), ["--client", "--dns", "--no-openvpn", "--no-wireguard",
                                "--openvpn-port", "--openvpn-proto", "--reality", "--reality-port", "--wireguard-port", "--yes"])):
            self.assertEqual(sorted(self.complete(*words)), offered, words)
        # the catalog's add-ons, from this Mac's copy of it; a tab asks nothing of a server
        self.assertEqual(self.complete("addon", "tokyo", "install", ""), [])
        os.makedirs(self.home + "/.local/share/vpn-sync/server/addons")
        for n in ("bbr.sh", "swap.sh", "notes.txt"): self.put(self.home + "/.local/share/vpn-sync/server/addons/" + n, "")
        self.assertEqual(self.complete("addon", "tokyo", "install", ""), ["bbr", "swap"]); self.assertEqual(self.complete("addon", "tokyo", "uninstall", ""), ["bbr", "swap"])
        self.assertEqual(self.log("ssh"), [])

    SNAP = ("SNAPSHOT\t%d\nOVPNTIME\t990\nSERVICE\topenvpn\tactive\t5\nSERVICE\twireguard\tactive\t5\nSERVICE\treality\tmissing\t0\nADDON\thysteria2\tvpn\tHysteria2\n"
            "SERVICE\thysteria2\tfailed\t0\nHEALTH\t7\t432013312\t953155584\t7945689497\t41446998016\t0.14\nTOTALS\teth0\t1073741824\t2147483648\t5368709120\t5368709120\n"
            "OVPN\tlaptop\t198.51.100.9\t10.8.0.2\t1048576\t5242880\t400\t50000\nWG\tphone\t203.0.113.77\t10.7.0.2\t%d\t%d\t%d\t40000\nWG\told\t-\t10.7.0.3\t0\t0\t100\t-\n%sEND\n")

    def app(self, version="1.4.0"):
        """A Mac app in the made-up home, for what vpn-sync asks of its program."""
        app = self.home + "/VPN Sync.app"; os.makedirs(app + "/Contents/MacOS", exist_ok=True)
        self.put(app + "/Contents/Info.plist", '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>%s</string></dict></plist>\n' % version)
        self.put(app + "/Contents/MacOS/VPNSync", APP); os.chmod(app + "/Contents/MacOS/VPNSync", 0o755)
        return {"VPN_SYNC_APP": app}

    @MAC_ONLY
    def test_reach_is_a_handshake_to_each_port(self):
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.7\n")
        # without the app, or with one from before this, nothing is run: an older app would open a window
        rc, out = self.run_cli("reach", "tokyo"); self.assertEqual(rc, 1); self.assertIn("this needs the Mac app, which isn't installed", out)
        rc, out = self.run_cli("reach", "tokyo", more=self.app("1.3.0")); self.assertEqual(rc, 1); self.assertIn("this needs the Mac app 1.4.0 or later", out)
        self.assertEqual(self.log("app"), [])
        app = self.app()
        self.ssh([["vpn-probe-info", 0, "WG_SERVER\tAAAA\n"], ["vpn-status$", 0, "PORT\topenvpn\ttcp\t443\nPORT\twireguard\tudp\t51820\nPORT\tssh\ttcp\t22\n"]])
        self.put(self.fake + "/probe.out", "NETWORK\tWi-Fi\nPROBE\tssh\ttcp\t22\tok\t31\nPROBE\topenvpn\ttcp\t443\tok\t40\nPROBE\twireguard\tudp\t51820\tok\t38\n")
        rc, out = self.run_cli("reach", "tokyo", more=app); self.assertEqual(rc, 0, out)
        self.assertEqual(out, "tokyo (203.0.113.7), from Wi-Fi\n  ok  SSH (TCP 22)                 31 ms\n  ok  OpenVPN (TCP 443)            40 ms\n  ok  WireGuard (UDP 51820)        38 ms\nEvery port answers.\n")
        # the ports and keys were asked of the server once, and kept; the address is the one of its last sync
        self.assertEqual(self.log("app")[-1].split("\t")[:3], ["--probe", "203.0.113.7", self.conf + "/tokyo.probe"])
        self.assertEqual(os.stat(self.conf + "/tokyo.probe").st_mode & 0o777, 0o600); n = len(self.log("ssh"))
        self.put(self.fake + "/probe.out", "NETWORK\tWi-Fi\nPROBE\tssh\ttcp\t22\tok\t31\nPROBE\topenvpn\ttcp\t443\tok\t40\nPROBE\twireguard\tudp\t51820\tnone\nPROBE\treality\ttcp\t8443\tfailed\tno key\n")
        # asked again each time, as a VPN may have moved; a server that can't be asked is checked with what it said last
        self.ssh([["vpn-probe-info", 0, "WG_SERVER\tAAAA\n"], ["vpn-status$", 0, "PORT\topenvpn\ttcp\t443\nPORT\twireguard\tudp\t51821\nPORT\tssh\ttcp\t22\n"]])
        rc, out = self.run_cli("reach", more=app); self.assertEqual(rc, 1, out); self.assertGreater(len(self.log("ssh")), n)
        self.assertIn("udp\t51821", self.get(self.conf + "/tokyo.probe")); self.assertNotIn("51820", self.get(self.conf + "/tokyo.probe"))
        self.ssh([["vpn-probe-info", 1, ""]]); rc, out = self.run_cli("reach", "tokyo", more=app); self.assertIn("tokyo (203.0.113.7)", out)
        self.assertIn("udp\t51821", self.get(self.conf + "/tokyo.probe"))
        self.assertIn("  !!  WireGuard (UDP 51820)        no answer\n", out); self.assertIn("  --  Reality (TCP 8443)           not checked: no key\n", out)
        self.assertIn("WireGuard didn't answer while the server did: blocked on the way from this network, or stopped (vpn-sync service tokyo all status). OpenVPN gets through.\n", out)
        # nothing answers: that says nothing about one port
        self.put(self.fake + "/probe.out", "NETWORK\tEthernet\nPROBE\tssh\ttcp\t22\tnone\nPROBE\twireguard\tudp\t51820\tnone\n")
        rc, out = self.run_cli("reach", "tokyo", more=app); self.assertEqual(rc, 1, out); self.assertNotIn("!!", out); self.assertIn("Nothing answered: tokyo is down", out)
        # reached through another server: its SSH isn't one to compare with
        self.server("inner", extra="JUMP=tokyo\n"); self.put(self.conf + "/inner.probe", "PORT\twireguard\tudp\t51820\n")
        self.run_cli("reach", "inner", more=app); self.assertEqual(self.log("app")[-1].split("\t")[3], "--no-ssh")
        rc, out = self.run_cli("reach", "nobody", more=app); self.assertEqual(rc, 1); self.assertIn("no server named 'nobody'", out)
        # again and again: what changed is said, and no more; a notification when asked for, not for a first time that's fine
        ok = "NETWORK\tWi-Fi\nPROBE\tssh\ttcp\t22\tok\t%d\nPROBE\twireguard\tudp\t51820\t%s\n"
        self.put(self.fake + "/probe.out", ok % (31, "ok\t38")); os.remove(self.fake + "/osascript.log") if os.path.exists(self.fake + "/osascript.log") else None
        rc, out = self.run_cli("reach", "tokyo", "--interval", "30", "--notify", more=dict(app, VPNSYNC_ROUNDS="3")); self.assertEqual(rc, 0, out)
        self.assertEqual(out.count("tokyo (203.0.113.7)"), 1); self.assertRegex(out, r"^\d{4}-\d\d-\d\d \d\d:\d\d\ntokyo "); self.assertEqual(self.log("osascript"), [])
        self.put(self.fake + "/probe.next", ok % (35, "none"))
        rc, out = self.run_cli("reach", "tokyo", "--interval", "30", "--notify", more=dict(app, VPNSYNC_ROUNDS="3")); self.assertEqual(rc, 1, out)
        self.assertEqual(out.count("tokyo (203.0.113.7)"), 2); self.assertEqual(out.count("Every port answers."), 1)
        said = self.log("osascript"); self.assertEqual(len(said), 1, said); self.assertIn("WireGuard didn't answer while the server did", said[0]); self.assertIn("VPN Sync: ports", said[0])
        for bad, why in ((("reach", "--notify"), "--notify goes with --interval"), (("reach", "--interval", "5"), "30 seconds or more"), (("reach", "--often"), "usage: vpn-sync reach")):
            rc, out = self.run_cli(*bad, more=app); self.assertEqual(rc, 1, bad); self.assertIn(why, out)

    @MAC_ONLY
    def test_the_mac_app_itself(self):
        app = self.app(); where = app["VPN_SYNC_APP"]
        for words in (("app",), ("app", "status")): self.assertEqual(self.run_cli(*words, more=app), (0, "The Mac app isn't running (vpn-sync app open).\n"))
        self.assertEqual(self.run_cli("app", "quit", more=app), (0, "The Mac app wasn't running.\n"))
        self.assertEqual(self.run_cli("app", "open", more=app), (0, "Opened the Mac app.\n")); self.assertEqual(self.get(self.fake + "/open.log").split("\n")[-2], where)
        self.put(self.fake + "/app.runs", ""); self.assertEqual(self.run_cli("app", more=app), (0, "The Mac app is running.\n"))
        self.put(self.fake + "/app.asks", ""); rc, out = self.run_cli("app", "quit", more=app); self.assertEqual(rc, 0); self.assertIn("was asked to quit, and is still there", out)
        os.remove(self.fake + "/app.asks"); self.assertEqual(self.run_cli("app", "quit", more=app), (0, "The Mac app has quit.\n"))
        self.assertEqual(self.log("app")[-1].split("\t")[0], "--quit"); self.assertEqual(self.run_cli("app", more=app)[1], "The Mac app isn't running (vpn-sync app open).\n")
        for bad in (("app", "close"), ("app", "quit", "now")): rc, out = self.run_cli(*bad, more=app); self.assertEqual(rc, 1, bad); self.assertIn("usage: vpn-sync app [open|quit]", out)
        rc, out = self.run_cli("app", "quit"); self.assertEqual(rc, 1); self.assertIn("this needs the Mac app", out)

    @MAC_ONLY
    def test_the_iphones_file(self):
        self.server("tokyo"); self.server("usa"); app = self.app()
        rc, out = self.run_cli("iphone", more=app); self.assertEqual(rc, 0, out); f = self.home + "/Desktop/VPN Sync servers.vpnsync"
        self.assertEqual(self.get(f), "sealed\n"); self.assertEqual(self.log("app")[-1].split("\t")[:4], ["--export", f, "tokyo", "usa"])
        self.assertIn("saved %s: tokyo usa\n" % f, out); self.assertIn("It asks for this passphrase:\nABCD-EFGH-JKLM-NPQR\n", out)
        rc, out = self.run_cli("iphone", "usa", "--no-key", "--to", self.home + "/x.vpnsync", more=app); self.assertEqual(rc, 0, out)
        self.assertEqual(self.log("app")[-1].split("\t")[:3], ["--export", self.home + "/x.vpnsync", "usa"])
        # --show: the Finder shows it; --airdrop: the app's program opens AirDrop's window for it, and says whether it went
        rc, out = self.run_cli("iphone", "usa", "--show", "--airdrop", more=app); self.assertEqual(rc, 0, out)
        self.assertEqual(self.get(self.fake + "/open.log").split("\n")[-2], "-R " + f); self.assertEqual(self.log("app")[-1].split("\t")[:2], ["--airdrop", f])
        self.assertTrue(out.endswith("The Finder shows it.\nAirDrop's window is open: choose the iPhone there.\nSent.\n"), out)
        self.put(self.fake + "/airdrop.out", "CANCELLED\n"); rc, out = self.run_cli("iphone", "--airdrop", more=app); self.assertEqual(rc, 0, out)
        self.assertTrue(out.endswith("Not sent: the file is still at %s\n" % f), out); self.assertNotIn("The Finder shows it.", out)
        self.put(self.fake + "/airdrop.fails", ""); rc, out = self.run_cli("iphone", "--airdrop", more=app); self.assertEqual(rc, 1, out)
        self.assertIn("AirDrop isn't there on this Mac", out); self.assertIn("AirDrop didn't take it: send %s another way" % f, out)
        self.put(self.fake + "/export.fails", ""); rc, out = self.run_cli("iphone", "tokyo", "--to", self.home + "/y.vpnsync", more=app)
        self.assertEqual(rc, 1); self.assertIn("tokyo: key file not found", out); self.assertIn("nothing was exported", out); self.assertFalse(os.path.exists(self.home + "/y.vpnsync"))
        for args, why in ((("iphone", "nobody"), "no server named 'nobody'"), (("iphone", "--to", self.home + "/none/x"), "no folder"), (("iphone", "--what"), "usage: vpn-sync iphone")):
            rc, out = self.run_cli(*args, more=app); self.assertEqual(rc, 1, args); self.assertIn(why, out)

    @MAC_ONLY
    def test_the_file_goes_to_the_android_phone_on_the_cable(self):
        self.server("tokyo"); app = self.app(); f = self.home + "/Desktop/VPN Sync servers.vpnsync"; there = self.fake + "/phone/sdcard/Download/VPN Sync servers.vpnsync"
        rc, out = self.run_cli("iphone", "tokyo", "--android", more=app); self.assertEqual(rc, 0, out)
        self.assertEqual(self.get(there), "sealed\n"); self.assertIn("Copied to the phone's Downloads.", out); self.assertIn("ABCD-EFGH-JKLM-NPQR", out)
        self.assertNotIn("ABCD", "".join(self.log("adb")))
        # --send: a file made before (the app's Copy to Android Phone); an emulator isn't a phone
        self.put(f, "newer\n"); self.put(self.fake + "/adb.devices", "emulator-5554\tdevice\nPHONE2\tdevice\n"); n = len(self.log("app"))
        rc, out = self.run_cli("iphone", "--send", f, more=app); self.assertEqual(rc, 0, out); self.assertEqual(self.get(there), "newer\n")
        self.assertEqual(self.log("adb")[-1].split("\t")[:2], ["-s", "PHONE2"]); self.assertEqual(len(self.log("app")), n)
        # what can be in the way, each with what to do
        for devices, why in (("", "no Android phone answers: connect it with a cable"), ("emulator-5554\tdevice\n", "no Android phone answers"), ("PHONE1\toffline\n", "no Android phone answers"),
                             ("PHONE1\tunauthorized\n", "doesn't trust this Mac yet"), ("PHONE1\tdevice\nPHONE2\tdevice\n", "2 Android phones are connected")):
            self.put(self.fake + "/adb.devices", devices); rc, out = self.run_cli("iphone", "--send", f, more=app); self.assertEqual(rc, 1, devices); self.assertIn(why, out)
        os.remove(self.fake + "/adb.devices")
        for name, why in (("adb.fails", "the phone didn't take the file"), ("adb.cuts", "the copy on the phone isn't the same")):
            self.put(self.fake + "/" + name, ""); rc, out = self.run_cli("iphone", "--send", f, more=app); self.assertEqual(rc, 1, out); self.assertIn(why, out); os.remove(self.fake + "/" + name)
        rc, out = self.run_cli("iphone", "--send", self.home + "/none", more=app); self.assertEqual(rc, 1); self.assertIn("--send needs a file made before", out)

    @MAC_ONLY
    def test_the_iphones_file_takes_the_tokens_of_the_servers_clouds(self):
        # the token of each other cloud the servers (or their jump servers) are on, when one is saved; --no-key: none
        self.server("tokyo", extra="PROVIDER=hetzner\nPROVIDER_ID=42\n"); self.server("usa", extra="PROVIDER=vultr\nPROVIDER_ID=1d9a7c3e-0000-4000-8000-000000000001\n")
        self.server("osaka", extra="JUMP=tokyo\nPRIVATE_IP=10.0.0.2\n"); app = self.app()
        for p in ("hetzner", "digitalocean"): self.put(self.fake + "/keychain-vpn-sync-" + p, TOKENS[p])
        rc, out = self.run_cli("iphone", "osaka", "usa", more=app); self.assertEqual(rc, 0, out)
        self.assertEqual(self.log("app")[-1].split("\t")[1:6], [self.home + "/Desktop/VPN Sync servers.vpnsync", "--token", "hetzner", "osaka", "usa"])
        self.assertIn(": osaka usa, the Hetzner token\n", out); self.assertNotIn(TOKENS["hetzner"], out)
        rc, out = self.run_cli("iphone", "osaka", "--no-key", more=app); self.assertEqual(rc, 0, out)
        self.assertEqual(self.log("app")[-1].split("\t")[2:4], ["osaka", ""])

    def test_online_is_one_line(self):
        self.server("tokyo"); self.server("usa", host="203.0.113.9", extra="VPN_HOSTS=\n")
        self.ssh([["vpn-status$", 0, self.SNAP % (1000, 2048, 4096, 950, "PAUSED\ttablet\tmanual\t2026-12-01\n")]])
        self.assertEqual(self.run_cli("online", "tokyo"), (0, "tokyo: 2 devices online, 1 paused\n"))
        self.assertEqual(self.run_cli("online"), (0, "4 devices online (tokyo 2, usa 2), 2 paused\n"))
        self.blocked("203.0.113.9:22", "10.8.0.1:22", "10.7.0.1:22")
        self.assertEqual(self.run_cli("online"), (1, "2 devices online (tokyo 2, usa can't be reached), 1 paused\n"))
        self.assertEqual(self.run_cli("online", "usa"), (1, "0 devices online (usa can't be reached)\n"))

    def test_watch_says_when_the_tools_arent_on_the_server(self):
        """The Mac app's live view runs "vpn-sync watch": 127 tells it the server answers but has no tools (never set up, or VPN Sync taken off it), so it doesn't go looking for a new IP."""
        self.server("tokyo"); self.ssh([[r" test -x /usr/local/sbin/vpn-status \|\| exit 127; (sudo )?/usr/local/sbin/vpn-status --watch 3$", 127, ""]])
        rc, out = self.run_cli("watch", "tokyo"); self.assertEqual(rc, 127, out); self.assertIn("WATCHING\ttokyo\t3", out)

    def test_the_same_as_the_apps(self):
        """tests/parity: one stream of snapshots, and what the apps (asked in tests/test_shared.swift) and these two commands must both make of it."""
        d = os.path.join(HERE, "parity"); want = [l for l in self.get(d + "/live-expected.txt").splitlines() if not l.startswith("#")]
        self.server("tokyo"); self.ssh([["vpn-status --watch 5$", 0, self.get(d + "/live.txt")]])
        rc, out = self.run_cli("events", "tokyo"); said = ["events"]
        for l in out.splitlines():
            m = re.match(r"\d\d:\d\d:\d\d  (\S+) (connected|disconnected) \((\w+)", l)
            if m: said.append(" ".join(m.groups()))
            else: self.assertRegex(l, r"  watching tokyo: 2 connected \(laptop, phone\)$")
        rc, out = self.run_cli("live", "tokyo", "--interval", "5"); online = ["online"]
        for frame in out.split("\n\ntokyo"):
            rows = frame.split("\nDEVICE", 1)[1].splitlines()[1:] if "\nDEVICE" in frame else []
            online.append(" ".join(sorted({r.split()[0].rstrip("*") for r in rows if r.strip()})))
        self.assertEqual(said + online, want)
        # what the log said is a row of its own until the file has it: where from, since when, and no numbers yet
        self.assertRegex(out.split("\n\ntokyo")[1], r"(?m)^tv +OpenVPN +198\.51\.100\.7 +2 s +0 B +0 B *$")

    def test_speeds_and_kinds_as_the_apps_have_them(self):
        """tests/parity, the other two files: a speed as text in both units, and what a device is. The apps are asked the same in tests/test_shared.swift."""
        d = os.path.join(HERE, "parity"); lines = lambda n: [l.split("\t") for l in self.get(d + "/" + n).splitlines() if not l.startswith("#")]
        self.server("tokyo"); rates = lines("rates.txt"); self.assertGreater(len(rates), 30)
        total, stream = 0, "SNAPSHOT\t1000\nWG\tphone\t203.0.113.77\t10.7.0.2\t0\t0\t1000\t40000\nEND\n"
        for i, r in enumerate(rates):
            total += int(r[0]); stream += "SNAPSHOT\t%d\nWG\tphone\t203.0.113.77\t10.7.0.2\t0\t%d\t%d\t40000\nEND\n" % (1001 + i, total, 1001 + i)
        self.ssh([["vpn-status --watch 1$", 0, stream]])
        for unit, column in (("bytes", 1), ("bits", 2)):
            self.assertEqual(self.run_cli("prefs", "units", unit)[0], 0)
            rc, out = self.run_cli("live", "tokyo", "--interval", "1")
            self.assertEqual(re.findall(r"(?m)^phone .*↓ (.+?)  ↑ ", out), [r[column] for r in rates], unit)
        # what a device is: as its OpenVPN app said (kept from the server's last report), else from its name
        kinds, want = lines("kinds.txt"), [l[0] for l in lines("kinds-expected.txt")]; self.assertGreater(len(kinds), 40)
        raw = {"Mac": "mac", "iPhone": "iphone", "iPad": "ipad", "Android phone": "androidPhone", "Android TV": "androidTV", "Apple TV": "appleTV", "Windows PC": "windows",
               "Linux": "linux", "Phone": "phone", "Tablet": "tablet", "TV": "tv", "Laptop": "laptop", "not known": "unknown"}
        said = []
        for name, plat in kinds:
            self.put(self.conf + "/tokyo.devinfo", "" if plat == "-" else "DEVINFO\t%s\t%s\t-\n" % (name, plat))
            rc, out = self.run_cli("prefs", "kind", "tokyo", name); self.assertEqual(rc, 0, out)
            m = re.match(r"%s: (.+) \(worked out from its name and VPN app\)$" % re.escape(name), out.strip()); self.assertTrue(m, out); said.append(raw[m.group(1)])
        self.assertEqual(said, want)
        # the report is where that comes from, and the table and the menus show it; what the user said comes first
        os.remove(self.conf + "/tokyo.devinfo")
        self.ssh([["vpn-usage report", 0, "USAGEAT\t1764500000\t2026-11-30\nUSAGE\tdad\t1\t2\t3\t4\nUSAGE\tlounge-tv\t1\t2\t3\t4\nUSAGE\tguest\t1\t2\t3\t4\n"],
                  ["vpn-status$", 0, "SNAPSHOT\t1\nDEVINFO\tdad\tandroid\t-\nEND\n"]])
        rc, out = self.run_cli("usage", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertRegex(out, r"(?m)^dad .*\[Android phone\]$"); self.assertRegex(out, r"(?m)^lounge-tv .*\[TV\]$"); self.assertRegex(out, r"(?m)^guest .*active$")
        self.assertEqual(self.get(self.conf + "/tokyo.devinfo"), "DEVINFO\tdad\tandroid\t-\n")
        self.assertEqual(self.run_cli("prefs", "kind", "tokyo", "dad", "ipad")[0], 0)
        self.assertEqual(self.run_cli("prefs", "kind", "tokyo", "dad")[1].strip(), "dad: iPad (as you said)")
        self.assertRegex(self.run_cli("usage", "tokyo")[1], r"(?m)^dad .*\[iPad\]$")
        self.assertNotIn("DEVINFO", self.run_cli("usage", "tokyo", "--raw")[1])

    def test_events_are_what_changed(self):
        self.server("tokyo")
        one = lambda *lines: "SNAPSHOT\t1000\nSERVICE\topenvpn\tactive\t5\n" + "".join(l + "\n" for l in lines) + "END\n"
        wg = "WG\tphone\t203.0.113.77\t10.7.0.2\t1\t1\t950\t40000"; ovpn = "OVPN\tlaptop\t198.51.100.9\t10.8.0.2\t1\t1\t400\t50000"
        low, fine = "HEALTH\t7\t95\t100\t50\t100\t0.1", "HEALTH\t7\t40\t100\t50\t100\t0.1"
        stream = (one("SERVICE\twireguard\tactive\t5", fine, ovpn) + one("SERVICE\twireguard\tactive\t5", fine, ovpn, wg, "LABEL\tphone\tMum\x1b[2J")
                  + one("SERVICE\twireguard\tfailed\t0", low, wg, "LABEL\tphone\tMum", "EVENT\t1000\topenvpn\tlaptop\tdisconnected\t198.51.100.9")
                  + one("SERVICE\twireguard\tfailed\t0", low, wg, "LABEL\tphone\tMum")
                  + one("SERVICE\twireguard\tactive\t5", fine))
        self.ssh([["vpn-status --watch 5", 0, stream]])
        rc, out = self.run_cli("events", "tokyo", "--notify"); self.assertEqual(rc, 1, out)
        said = [l.split("  ", 1)[1] for l in out.splitlines()]; self.assertRegex(out.splitlines()[0], r"^\d\d:\d\d:\d\d  ")
        self.assertEqual(said, ["watching tokyo: 1 connected (laptop)", "phone [Mum[2J] connected (WireGuard, from 203.0.113.77)", "laptop disconnected (OpenVPN)",
                                "WireGuard has stopped", "memory is 95% used", "phone [Mum] disconnected (WireGuard)", "WireGuard is running again"])
        # each of those is a notification too, but not where it starts; the words are arguments, never a script
        notes = [l.split("\t") for l in self.notified()]; self.assertEqual(len(notes), len(said) - 1)
        self.assertEqual(notes[0][-3:-1], ["phone [Mum[2J] connected (WireGuard, from 203.0.113.77)", "VPN Sync: tokyo"]); self.assertNotIn("Mum", " ".join(notes[0][:6]))
        self.clear_notified(); self.run_cli("events", "tokyo"); self.assertEqual(self.notified(), [])
        rc, out = self.run_cli("events", "tokyo", "--interval", "0"); self.assertEqual(rc, 1); self.assertIn("--interval: 1-999 seconds", out)
        # a server that answers and has nothing to watch says so, once; one that doesn't answer is the one that can't be reached
        self.ssh([["test -x /usr/local/sbin/vpn-status", 1, ""]]); rc, out = self.run_cli("events", "tokyo", "--notify"); self.assertEqual(rc, 1)
        self.assertIn("tokyo has no server tools yet", out); self.assertNotIn("can't be reached", out); self.assertEqual(self.notified(), [])
        self.ssh([]); self.blocked("203.0.113.1:22", "10.8.0.1:22", "10.7.0.1:22"); rc, out = self.run_cli("events", "tokyo"); self.assertEqual(rc, 1)
        self.assertIn("tokyo can't be reached; trying again until it answers", out)

    @unittest.skipUnless(shutil.which("zsh"), "no zsh here")
    def test_completion_is_set_up_once(self):
        rc, out = self.run_cli("completion", "install"); self.assertEqual(rc, 0, out); f = self.home + "/.zshrc"
        self.assertEqual(self.get(f), "\n# VPN Sync: its commands, your servers and their devices after a tab\nautoload -Uz compinit && compinit\ncommand -v vpn-sync >/dev/null && source <(vpn-sync completion zsh)\n")
        self.assertIn("vpn-sync isn't in your PATH yet", out)
        rc, out = self.run_cli("completion", "install"); self.assertEqual(rc, 0); self.assertIn("already", out); self.assertEqual(self.get(f).count("completion zsh"), 1)
        # what is there stays, and one that calls compinit isn't given another
        self.put(f, "export A=1\nautoload -Uz compinit; compinit"); self.run_cli("completion", "install")
        self.assertTrue(self.get(f).startswith("export A=1\nautoload -Uz compinit; compinit\n\n# VPN Sync")); self.assertEqual(self.get(f).count("compinit"), 2)
        # a ZDOTDIR that ~/.zshenv sets is where zsh reads it, also when this is run from the app, which doesn't have it
        before = self.get(f); os.makedirs(self.home + "/zsh"); self.put(self.home + "/.zshenv", 'export ZDOTDIR="$HOME/zsh"\n')
        rc, out = self.run_cli("completion", "install"); self.assertEqual(rc, 0, out); self.assertEqual(self.get(f), before)
        self.assertIn("source <(vpn-sync completion zsh)", self.get(self.home + "/zsh/.zshrc"))

    def test_live_is_a_snapshot_to_read(self):
        self.server("tokyo")
        self.ssh([["vpn-status$", 0, self.SNAP % (1000, 2048, 4096, 950, "USAGEAT\t1000\t2026-12-03\nPAUSED\ttablet\tmanual\t2026-12-01\nPAUSED\tkid\thours\t2026-12-03\nLABEL\tphone\tMum\n")]])
        rc, out = self.run_cli("live", "tokyo", "--once"); self.assertEqual(rc, 0, out)
        for line in ("tokyo  ·  CPU 7%, load 0.14 · memory 412 MB of 909 MB · disk 7.4 GB of 38.6 GB\n", "OpenVPN running · WireGuard running · Hysteria2 failed\n",
                     "Today 3 GB, this month 10 GB (through its eth0)\n", "\nPaused: tablet (by you), kid (outside its hours)\n"):
            self.assertIn(line, out)
        rows = [l.split() for l in out.splitlines() if l.startswith(("DEVICE", "laptop", "phone", "old"))]
        self.assertEqual(rows, [["DEVICE", "VPN", "FROM", "CONNECTED", "DOWN", "UP"], ["laptop", "OpenVPN", "198.51.100.9", "10", "min", "5", "MB", "1", "MB"],
                                ["phone", "WireGuard", "203.0.113.77", "-", "4", "KB", "2", "KB", "[Mum]"]], out)
        # with the country table, where each comes from
        os.makedirs(self.conf + "/geo"); self.put(self.conf + "/geo/ipv4-num.csv", "16777216,16777471,AU\n3325256704,3325256959,JP\n3405803776,3405804031,SG\n")
        rc, out = self.run_cli("live", "tokyo", "--once"); self.assertIn("198.51.100.9 JP ", out); self.assertIn("203.0.113.77 SG ", out)
        # nobody there, and a server that says nothing
        self.ssh([["vpn-status$", 0, "SNAPSHOT\t5\nSERVICE\topenvpn\tinactive\t0\nEND\n"]])
        rc, out = self.run_cli("live", "tokyo", "--once"); self.assertEqual(rc, 0); self.assertTrue(out.endswith("ok\ntokyo\nOpenVPN stopped\n\nNobody is connected.\n"), out)
        self.ssh([["vpn-status$", 1, ""]]); rc, out = self.run_cli("live", "tokyo", "--once"); self.assertEqual(rc, 1); self.assertIn("couldn't read its status", out)
        for bad in (("live",), ("live", "tokyo", "--interval", "0"), ("live", "tokyo", "--often")): self.assertEqual(self.run_cli(*bad)[0], 1, bad)

    def test_live_says_how_fast_from_the_second_snapshot_on(self):
        self.server("tokyo")
        self.ssh([["vpn-status --watch 5$", 0, self.SNAP % (1000, 2048, 4096, 950, "") + self.SNAP % (1005, 7048, 629096, 1004, "")]])
        rc, out = self.run_cli("live", "tokyo", "--interval", "5"); self.assertEqual(rc, 0, out)
        first, second = out.split("\n\ntokyo")
        self.assertNotIn("NOW", first); self.assertNotIn("↓", first); self.assertNotIn("\033", out)
        self.assertRegex(second, r"(?m)^phone +WireGuard +203\.0\.113\.77 +- +614\.4 KB +6\.9 KB   ↓ 122 KB/s  ↑ 1000 B/s$")       # (as the app writes a speed)
        self.assertRegex(second, r"(?m)^laptop .* 1 MB$")      # OpenVPN's numbers are a minute old: no speed from them yet
        # the unit and the pins are the app's: chosen there or here
        self.assertEqual(self.run_cli("prefs", "units", "bits")[0], 0); self.assertEqual(self.run_cli("prefs", "pin", "tokyo", "phone")[0], 0)
        rc, out = self.run_cli("live", "tokyo", "--interval", "5"); second = out.split("\n\ntokyo")[1]
        self.assertRegex(second, r"(?m)^phone\* +WireGuard +203\.0\.113\.77 +- +614\.4 KB +6\.9 KB   ↓ 1\.0 Mbit/s  ↑ 8 kbit/s$")
        rows = [l.split()[0] for l in second.splitlines() if l.startswith(("laptop", "phone"))]; self.assertEqual(rows, ["phone*", "laptop"])
        # from the third snapshot on, a small chart of a device's last speeds: the highest of them a full block
        self.ssh([["vpn-status --watch 5$", 0, self.SNAP % (1000, 2048, 4096, 950, "") + self.SNAP % (1005, 7048, 629096, 1004, "")
                   + self.SNAP % (1010, 8048, 1254096, 1004, "") + self.SNAP % (1015, 8048, 1316596, 1004, "")]])
        rc, out = self.run_cli("live", "tokyo", "--interval", "5"); frames = out.split("\n\ntokyo")
        self.assertNotIn("█", frames[1]); self.assertRegex(frames[2], r"(?m)^phone\* .*  ██$")
        self.assertRegex(frames[3], r"(?m)^phone\* .*↓ 100 kbit/s  ↑ 0 bit/s  ██▂$")

    def test_how_things_look_is_the_apps_own(self):
        self.server("tokyo")
        rc, out = self.run_cli("prefs"); self.assertEqual(rc, 0, out)
        self.assertEqual(out, "Language     %s (English)\nAppearance   auto\nUnits        MB/s\nGrouped      no\nPinned       none\n" % ("this system's" if LINUX else "this Mac's") +
                              "Warns        at 80% of a limit\nNotifies     on; about limits: on\nMenu bar     limits on\nLive         on\n"
                              "Device types worked out from each device's name and VPN app\n" + ("(kept in %s)\n" % self.prefs_file() if LINUX else "(the Mac app's own choices on this Mac: set here, they are set there)\n"))
        for a in (("language", "zh"), ("appearance", "dark"), ("units", "bits"), ("group", "on"), ("pin", "tokyo", "tv"), ("pin", "tokyo", "phone"), ("pin", "tokyo", "tv"),
                  ("kind", "tokyo", "tv", "appletv"), ("kind", "tokyo", "phone", "android")):
            rc, out = self.run_cli("prefs", *a); self.assertEqual(rc, 0, out)
        saved = self.saved
        self.assertEqual(saved(), {"AppleLanguages": ["zh-Hans"], "appearance": "dark", "rateUnit": "bits", "groupByPerson": True, "pinned": "tokyo/phone\ntokyo/tv",
                                   "deviceKinds": {"tokyo/tv": "appleTV", "tokyo/phone": "androidPhone"}})
        rc, out = self.run_cli("prefs")
        for line in ("Language     Chinese\n", "Appearance   dark\n", "Units        Mbit/s\n", "Grouped      by person\n", "Pinned       tokyo/phone tokyo/tv\n",
                     "Device type  tokyo/phone: Android phone\n", "Device type  tokyo/tv: Apple TV\n"): self.assertIn(line, out)
        for a in (("language", "system"), ("appearance", "auto"), ("units", "bytes"), ("group", "off"), ("pin", "tokyo", "tv", "off"), ("kind", "tokyo", "tv", "auto")):
            rc, out = self.run_cli("prefs", *a); self.assertEqual(rc, 0, out)
        self.assertEqual(saved(), {"appearance": "auto", "rateUnit": "bytes", "groupByPerson": False, "pinned": "tokyo/phone", "deviceKinds": {"tokyo/phone": "androidPhone"}})
        # with no choice in the app, the first of this Mac's languages that VPN Sync speaks
        more = self.set_language("ja-JP", "zh-Hans-CN", "en-US")
        self.assertIn("Language     %s (Chinese)\n" % ("this system's" if LINUX else "this Mac's"), self.run_cli("prefs", more=more)[1])
        for bad, why in ((("language", "fr"), "usage: vpn-sync prefs language"), (("pin", "nobody", "tv"), "no server named 'nobody'"), (("pin", "tokyo", "a b"), "device name"),
                         (("pin", "tokyo", "tv", "on"), "usage: vpn-sync prefs pin"), (("kind", "tokyo", "tv", "fridge"), "usage: vpn-sync prefs kind"), (("units",), "usage: vpn-sync prefs units"),
                         (("group", "maybe"), "usage: vpn-sync prefs group"), (("appearance", "pink"), "usage: vpn-sync prefs appearance"), (("what",), "usage: vpn-sync prefs")):
            rc, out = self.run_cli("prefs", *bad); self.assertEqual(rc, 1, bad); self.assertIn(why, out)
        self.assertEqual(self.log("ssh"), [])

    def test_traffic_is_a_line_a_day(self):
        self.server("tokyo")
        days = "".join("DAY\t2026-11-%02d\t%d\t%d\n" % (d, d * 1048576, 2 * d * 1048576) for d in range(1, 31))
        self.ssh([["vpn-status$", 0, "SNAPSHOT\t1\nTOTALS\teth0\t1073741824\t2147483648\t5368709120\t5368709120\n" + days + "END\n"]])
        rc, out = self.run_cli("traffic", "tokyo"); self.assertEqual(rc, 0, out); lines = out.splitlines()[1:]         # (after "trying … ok")
        self.assertEqual([l.split() for l in lines[:5]], [["tokyo,", "through", "its", "eth0"], ["Today", "1", "GB", "received", "2", "GB", "sent"], ["This", "month", "5", "GB", "received", "5", "GB", "sent"], [], ["DAY", "RECEIVED", "SENT"]])
        self.assertEqual(len(lines), 35); self.assertEqual(lines[5].split(), ["2026-11-30", "30", "MB", "60", "MB", "#" * 30]); self.assertEqual(lines[-1].split(), ["2026-11-01", "1", "MB", "2", "MB", "#"])
        rc, out = self.run_cli("traffic", "tokyo", "--days", "3"); self.assertEqual([l.split()[0] for l in out.splitlines()[6:]], ["2026-11-30", "2026-11-29", "2026-11-28"])
        self.ssh([["vpn-status$", 0, "SNAPSHOT\t1\nEND\n"]]); rc, out = self.run_cli("traffic", "tokyo"); self.assertEqual(rc, 0); self.assertIn("tokyo has no numbers yet", out)
        for bad in (("traffic",), ("traffic", "tokyo", "--days", "31"), ("traffic", "tokyo", "--days")): self.assertEqual(self.run_cli(*bad)[0], 1, bad)

    def test_trends_from_every_day_the_server_kept(self):
        self.server("tokyo"); parity = os.path.join(os.path.dirname(os.path.abspath(__file__)), "parity")
        self.ssh([["vpn-usage history$", 0, self.get(parity + "/history.txt")], ["vpn-usage history tv phone$", 0, "HISTORYAT\t1\t2026-12-14\n"]])
        # the same answers as the apps' (shared/UsageHistory.swift and UsageHistory.kt)
        want = {}
        for l in self.get(parity + "/history-expected.txt").splitlines():
            k, v = l.split(" ", 1)
            want.setdefault(k, v)
            if k == "monthly": want.setdefault("months", []).append(v.split(" ")[:2])
        d = self.json_of("trends", "tokyo")
        self.assertEqual([len(d["days"]), d["days"][0]["day"], d["days"][-1]["day"]], [int(want["days"].split()[0])] + want["days"].split()[1:])
        self.assertEqual([d["month_bytes"], d["change_percent"], d["change_days"]], [int(want["month"])] + [int(x) for x in want["change"].split()])
        self.assertEqual([d["pace_bytes_a_day"], d["month_at_this_pace_bytes"]], [int(x) for x in want["pace"].split()])
        self.assertEqual(list(d["weekdays"].values()), [int(x) for x in want["week"].split()[:7]]); self.assertEqual(list(d["weekdays"])[0], "monday")
        self.assertEqual([[m["month"], str(m["bytes"])] for m in d["months"]], want["months"])
        rc, out = self.run_cli("trends", "tokyo"); self.assertEqual(rc, 0, out)
        for s in ("tokyo, counted since 2026-08-16", "61% more than in the same days last month", "by the end of the month", "2026-12"): self.assertIn(s, out)
        self.assertRegex(out, r"Saturday .* busiest\n"); self.assertRegex(out, r"2026-12 .* 7 \S+ GB, 007 ")
        rc, out = self.run_cli("trends", "tokyo", "tv", "phone"); self.assertEqual(rc, 0, out); self.assertIn("tv, phone on tokyo: nothing counted yet", out)
        self.assertIn("HISTORYAT\t1\t2026-12-14", self.run_cli("trends", "tokyo", "tv", "phone", "--raw")[1])
        for bad in (("trends",), ("trends", "tokyo", "--days"), ("trends", "tokyo", "a b"), ("trends", "tokyo", "--raw", "--json")): self.assertEqual(self.run_cli(*bad)[0], 1, bad)
        self.ssh([["vpn-usage history", 64, "  vpn-usage report\n  vpn-usage show\n  vpn-usage log\n"]]); rc, out = self.run_cli("trends", "tokyo"); self.assertEqual(rc, 1); self.assertIn("server tools are too old", out)

    def test_a_message_and_a_contact_on_the_devices_pages(self):
        self.server("tokyo")
        self.ssh([["vpn-sub notice$", 0, "NOTICE\t1765000000\t0\tMoving on Sunday.\\nNew links follow \\\\o/\nCONTACT\thttps://t.me/me\n"]])
        rc, out = self.run_cli("sub", "tokyo", "notice"); self.assertEqual(rc, 0, out)
        self.assertRegex(out, r"On every device's page since 20\d\d-\d\d-\d\d:\n  Moving on Sunday\.\n  New links follow \\o/\nWhere to ask you: https://t\.me/me\n")
        self.ssh([["vpn-sub notice$", 0, ""]]); self.assertIn("Nothing: no message and no address", self.run_cli("sub", "tokyo", "contact")[1])
        for args, sent in ((("notice", "set", "Back at 8"), "vpn-sub notice set"), (("notice", "set", "Back at 8", "--days", "07"), "vpn-sub notice set --days 7"), (("notice", "clear"), "vpn-sub notice clear"),
                           (("contact", "me@example.com"), "vpn-sub contact me@example.com"), (("contact", "clear"), "vpn-sub contact clear")):
            rc, out = self.run_cli("sub", "tokyo", *args); self.assertEqual(rc, 0, out); self.assertEqual(json.loads(self.log("ssh")[-1])[2].split("/")[-1], sent)
            self.assertNotIn("Back at 8", self.log("ssh")[-1])                  # (over stdin: not in a list of processes)
        for bad in (("notice", "set"), ("notice", "set", " "), ("notice", "set", "a", "b"), ("notice", "set", "x", "--days", "0"), ("notice", "set", "x", "--days", "366"), ("notice", "what"), ("notice", "clear", "x"), ("contact", "a", "b")):
            self.assertEqual(self.run_cli("sub", "tokyo", *bad)[0], 1, bad)
        self.ssh([["grep -q", 1, ""]]); rc, out = self.run_cli("sub", "tokyo", "notice", "clear"); self.assertEqual(rc, 1); self.assertIn("server tools are too old", out)

    def test_a_domain_that_skips_the_vpn(self):
        self.server("tokyo"); self.ssh([["vpn-sub bypass", 0, "example.cn\n"]])
        for args, sent in ((("add", "example.cn"), "add example.cn"), (("remove", "x; reboot"), "remove x\\;\\ reboot"), (("list",), "list")):
            rc, out = self.run_cli("sub", "tokyo", "bypass", *args); self.assertEqual(rc, 0, out); self.assertNotIn("not found", out)
            self.assertEqual(json.loads(self.log("ssh")[-1])[2].split("/")[-1], "vpn-sub bypass " + sent)

    def test_stronger_disguise(self):
        self.server("tokyo"); now = int(time.time())
        off = "STRONG\toff\nDEVICE\tphone\tstandard\t%d\t0\t0\nDEVICE\ttv\tstandard\t0\t0\t0\n" % (now - 7300)
        on = "STRONG\t51831\nDEVICE\tphone\tstronger\t%d\t0\t%d\nDEVICE\ttv\tstandard\t%d\t0\t0\n" % (now - 7300, now - 60, now - 20)
        ssh = lambda before, *more: self.ssh([["grep -q", 0, ""], ["vpn-addon strong status", 0, before]] + list(more))
        ssh(off); rc, out = self.run_cli("disguise", "tokyo"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(off), out)
        for w in ("0 of 2 devices use the stronger disguise", "phone: standard, last seen 2 h ago", "tv: standard, not connected yet"): self.assertIn(w, out)
        self.assertNotIn("AmneziaVPN", out)
        ssh(off, ["vpn-addon strong use", 0, on]); rc, out = self.run_cli("disguise", "tokyo", "stronger", "phone"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(on), out)
        self.assertTrue(any(json.loads(l)[-1].endswith("vpn-addon strong use phone") for l in self.log("ssh")))
        for w in ("1 of 2 devices", "phone: stronger, send its new profile to finish; the old one works until then", "tv: standard, connected", "AmneziaVPN 5.0.1.5 or AmneziaWG 3.1"): self.assertIn(w, out)
        self.assertIn("UDP 51831", out)          # (a provider without an API: which port to allow)
        self.assertNotIn("renew", out)
        # made with the version networks have learned to block: it says so, and renew gives the new one
        old = on.replace("51831", "51831\told"); ssh(old); out = self.run_cli("disguise", "tokyo")[1]; self.assertIn("vpn-sync disguise tokyo renew", out); self.assertNotIn("AmneziaWG 3.1", out)
        ssh(old, ["vpn-addon strong renew", 0, on]); rc, out = self.run_cli("disguise", "tokyo", "renew"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(on), out); self.assertNotIn("UDP 51831", out)
        ssh(old, ["vpn-addon strong renew", 255, ""]); rc, out = self.run_cli("disguise", "tokyo", "renew"); self.assertNotEqual(rc, 0); self.assertIn("isn't known whether that was done", out)
        self.ssh([["grep -q", 1, ""]]); self.assertIn("server tools are too old", self.run_cli("disguise", "tokyo", "renew")[1]); self.assertNotEqual(self.run_cli("disguise", "tokyo", "renew", "phone")[0], 0)
        ssh(on, ["vpn-addon strong not", 0, off]); rc, out = self.run_cli("disguise", "tokyo", "standard", "phone", "tv"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(off), out)
        ssh(on.replace("\t0\t%d\n" % (now - 60), "\t0\t%d\n" % (now - 90000))); self.assertIn("its app may be too old", self.run_cli("disguise", "tokyo")[1])
        ssh(on.replace("\t0\t%d\n" % (now - 60), "\t%d\t%d\n" % (now - 5, now - 90000))); self.assertIn("phone: stronger, connected", self.run_cli("disguise", "tokyo")[1])
        ssh(off, ["vpn-addon strong use", 1, "this server's AmneziaWG doesn't take the stronger disguise; it may be too old\nvpn-addon: AmneziaWG's stronger disguise is as it was\n"])
        rc, out = self.run_cli("disguise", "tokyo", "stronger", "phone"); self.assertEqual(rc, 1); self.assertIn("  server: this server's AmneziaWG doesn't take", out); self.assertIn("the disguise on tokyo wasn't changed", out)
        self.ssh([["grep -q", 0, ""], ["vpn-addon strong status", 66, ""]]); self.assertIn("AmneziaWG isn't installed on tokyo (vpn-sync addon tokyo install amneziawg)", self.run_cli("disguise", "tokyo")[1])
        self.ssh([["grep -q", 1, ""]]); self.assertIn("server tools are too old", self.run_cli("disguise", "tokyo")[1])
        self.put(self.fake + "/ssh.log", "")
        for bad in ((), ("tokyo", "stronger"), ("tokyo", "maybe", "phone"), ("tokyo", "status", "phone"), ("tokyo", "stronger", "a b"), ("tokyo", "stronger", "x;id")): self.assertNotEqual(self.run_cli("disguise", *bad)[0], 0, bad)
        self.assertEqual(self.log("ssh"), [])

    def test_two_servers_in_a_row(self):
        self.server("tokyo"); self.server("osaka"); now = int(time.time())
        none, one = "", "RELAY\t51841\t203.0.113.7\t51820\tosaka\nFIRST\tphone\tosaka\n"
        there = lambda t: "SECOND\tphone\ttokyo\t203.0.113.1\t51841\t1\t%d\n" % t
        def ssh(before, *more): self.ssh([["test -x", 0, ""]] + list(more) + [["vpn-relay where", 0, "WHERE\t203.0.113.7\t51820\n"], ["vpn-relay status", 0, before]])
        ran = lambda: [json.loads(l)[-1].split("sbin/")[-1] for l in self.log("ssh") if "vpn-relay " in l]
        ssh(none); rc, out = self.run_cli("two-servers", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("no device goes through two servers", out)
        # on: the way out says where it is, the way in passes on to it, then the device is made there
        self.put(self.fake + "/ssh.log", "")
        ssh(there(0), ["vpn-relay pass", 0, "PASS\t51841\t203.0.113.1\n" + one], ["vpn-relay via", 0, there(0)])
        rc, out = self.run_cli("two-servers", "tokyo", "on", "phone", "osaka"); self.assertEqual(rc, 0, out)
        self.assertEqual(ran()[:4], ["vpn-relay status", "vpn-relay where", "vpn-relay pass phone osaka 203.0.113.7 51820", "vpn-relay via phone tokyo 203.0.113.1 51841"])
        self.assertIn("UDP 51841", out)          # (a provider without an API: which port to allow)
        self.assertIn("phone: in through tokyo, out through osaka: not connected yet: it needs its new WireGuard profile", out); self.assertIn("TWO\tphone\tosaka\tok\t0\n", out); self.assertIn(one, out)
        # the way out can't: the way in lets go again, and says so
        self.put(self.fake + "/ssh.log", "")
        ssh(none, ["vpn-relay pass", 0, "PASS\t51841\t203.0.113.1\n" + one], ["vpn-relay via", 65, "vpn-relay: phone is here without WireGuard, which the way out needs\n"], ["vpn-relay unpass", 0, ""])
        rc, out = self.run_cli("two-servers", "tokyo", "on", "phone", "osaka"); self.assertEqual(rc, 1); self.assertIn("  server: phone is here without WireGuard", out); self.assertIn("osaka wasn't changed", out)
        self.assertEqual(ran()[-1], "vpn-relay unpass phone")
        ssh(none); self.ssh([["test -x", 0, ""], ["vpn-relay where", 65, "vpn-relay: there's no WireGuard here, which the way out needs\n"], ["vpn-relay status", 0, ""]])
        rc, out = self.run_cli("two-servers", "tokyo", "on", "phone", "osaka"); self.assertEqual(rc, 1); self.assertIn("osaka can't be the way out; nothing changed", out)
        # what became of one: there, moved, gone, not known
        for said, words, line in ((there(now - 20), "connected", "ok\t%d" % (now - 20)), (there(now - 7300), "last seen 2 h ago", "ok\t%d" % (now - 7300)), ("", "osaka doesn't have it any more", "gone\t0")):
            ssh(one + said); rc, out = self.run_cli("two-servers", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn(words, out); self.assertIn("TWO\tphone\tosaka\t%s\n" % line, out)
        self.ssh([["test -x", 0, ""], ["vpn-relay where", 0, "WHERE\t203.0.113.99\t51820\n"], ["vpn-relay status", 0, one + there(now)]]); rc, out = self.run_cli("two-servers", "tokyo", "status"); self.assertIn("osaka has another address or port now", out); self.assertIn("TWO\tphone\tosaka\tmoved", out)
        self.ssh([["test -x", 0, ""], ["vpn-relay where", 255, ""], ["vpn-relay status", 0, one]]); rc, out = self.run_cli("two-servers", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("TWO\tphone\tosaka\tunknown\t0", out)
        ssh(there(now)); self.assertIn("phone: in through tokyo, out through osaka", self.run_cli("two-servers", "osaka")[1])
        # what one server says never becomes a command on the other
        for bad in ("51820; id", "$(id)", "", "x"):
            self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""], ["vpn-relay where", 0, "WHERE\t203.0.113.7\t%s\n" % bad], ["vpn-relay status", 0, ""]])
            rc, out = self.run_cli("two-servers", "tokyo", "on", "phone", "osaka"); self.assertEqual(rc, 1, bad); self.assertFalse([x for x in ran() if "pass" in x], bad)
            ssh(none, ["vpn-relay pass", 0, "PASS\t%s\t203.0.113.1\n" % bad], ["vpn-relay via", 0, there(0)]); self.put(self.fake + "/ssh.log", "")
            rc, out = self.run_cli("two-servers", "tokyo", "on", "phone", "osaka"); self.assertEqual(rc, 1, bad); self.assertFalse([x for x in ran() if " via " in x], bad)
        # by its name here, whatever it's called on the server
        self.put(self.conf + "/osaka.last-ip", "203.0.113.7\n"); ssh(one.replace("osaka", "Main")); self.assertIn("out through osaka", self.run_cli("two-servers", "tokyo")[1])
        # removed, or new keys: the same on the server it comes out of. The way in says which one that is, whatever became of the answer
        left = "LEFT\tphone\tMain\t203.0.113.7\n"; sync = ["vpn-endpoint-sync", 0, "ENDPOINT=203.0.113.1\n"]
        def after(args, *rules):
            self.put(self.conf + "/osaka.last-ip", "203.0.113.7\n")          # (the sync after it reads the stand-in's one address)
            self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""]] + list(rules) + [["vpn-relay settled", 0, ""], sync])
            return self.run_cli(*args)
        remove = ("--remove", "phone", "tokyo"); rekey = ("rekey", "tokyo", "phone"); gone = ["vpn-remove-client", 0, "REMOVED=phone\n"]
        rc, out = after(remove, gone, ["vpn-relay status", 0, left], ["vpn-relay unvia", 0, ""]); self.assertIn("doesn't come out of osaka any more", out); self.assertIn("vpn-relay settled phone", ran())
        rc, out = after(rekey, ["vpn-rekey phone", 0, "REKEYED=phone\n"], ["vpn-relay status", 0, one.replace("osaka", "Main")]); self.assertIn("new keys on osaka too", out)
        # it can't be done there, or it was there for itself: said, with what to run, and the way in keeps it
        for rule in (["vpn-relay unvia", 70, ""], ["vpn-relay unvia", 0, "HERE\tphone\n"]):
            rc, out = after(remove, gone, ["vpn-relay status", 0, left], rule); self.assertIn("still work: vpn-sync --remove phone osaka", out); self.assertIn("ALSO\tphone\tosaka\n", out)
            self.assertNotIn("any more either", out); self.assertNotIn("vpn-relay settled phone", ran())
        # a removal that failed half way, and new keys that did: the same
        self.assertIn("doesn't come out of osaka", after(remove, ["vpn-remove-client", 70, ""], ["vpn-relay status", 0, left], ["vpn-relay unvia", 0, ""])[1])
        self.assertIn("ALSO\tphone\tosaka\n", after(rekey, ["vpn-rekey phone", 70, "phone has new keys, but not everything went right\n"], ["vpn-relay status", 0, one.replace("osaka", "Main")])[1])
        self.assertNotIn("ALSO", after(rekey, ["vpn-rekey phone", 66, ""], ["vpn-relay status", 0, one])[1])          # (nothing was changed)
        # the way in doesn't answer any more: not taken for a no
        self.assertIn("ALSO\tphone\t\n", after(remove, ["vpn-remove-client", 255, ""], ["vpn-relay status", 255, ""])[1])
        # one that was left behind: seen in the list, and dealt with by off, and before a new one of that name goes the same way
        ssh(left); self.assertIn("phone was removed from tokyo, but may still get in to osaka: vpn-sync two-servers tokyo off phone", self.run_cli("two-servers", "tokyo")[1])
        for args in (("off", "phone"), ("on", "phone", "osaka")):
            self.put(self.conf + "/osaka.last-ip", "203.0.113.7\n"); self.put(self.fake + "/ssh.log", "")
            ssh(left, ["vpn-relay unvia", 0, ""], ["vpn-relay settled", 0, ""], ["vpn-relay unpass", 0, ""], ["vpn-relay pass", 0, "PASS\t51841\t203.0.113.1\n" + one], ["vpn-relay via", 0, there(0)])
            rc, out = self.run_cli("two-servers", "tokyo", *args); self.assertEqual(rc, 0, out); self.assertIn("vpn-relay settled phone", ran())
            if args[0] == "on": self.assertLess(ran().index("vpn-relay settled phone"), [i for i, x in enumerate(ran()) if x.startswith("vpn-relay pass")][0])
        self.assertIn("ALSO\tphone\t\n", after(rekey, ["vpn-rekey phone", 255, ""])[1])
        self.put(self.conf + "/osaka.last-ip", "203.0.113.7\n")
        # a server's name for another one is a word, never a file: this one's profile isn't run
        self.put(self.home + "/Desktop/x.conf", "touch '%s/ran'\n" % self.home)
        for bad in ("../../Desktop/x", self.home + "/Desktop/x"):
            evil = "RELAY\t51841\t203.0.113.50\t51820\t%s\nFIRST\tphone\t%s\nSECOND\ttv\t%s\t203.0.113.51\t51841\t1\t0\nLEFT\tphone\t%s\t203.0.113.50\n" % ((bad,) * 4)
            ssh(evil); self.run_cli("two-servers", "tokyo"); self.run_cli("two-servers", "tokyo", "off", "phone"); self.run_cli("two-servers", "tokyo", "off", "tv"); self.run_cli("two-servers", bad)
            after(remove, gone, ["vpn-relay status", 0, evil]); self.assertFalse(os.path.exists(self.home + "/ran"), bad)
        self.put(self.conf + "/osaka.last-ip", "203.0.113.7\n")
        # off: both let go
        self.put(self.fake + "/ssh.log", ""); ssh(one, ["vpn-relay unvia", 0, ""], ["vpn-relay unpass", 0, ""])
        rc, out = self.run_cli("two-servers", "tokyo", "off", "phone"); self.assertEqual(rc, 0, out); self.assertEqual([r for r in ran() if "un" in r], ["vpn-relay unvia phone", "vpn-relay unpass phone"])
        # off, said on the way out: also when the way in has let go of it already, or isn't in the list
        self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""], ["vpn-relay unvia", 0, ""], ["vpn-relay status", 0, there(0)]])
        rc, out = self.run_cli("two-servers", "osaka", "off", "phone"); self.assertEqual(rc, 0, out); self.assertIn("vpn-relay unvia phone", ran())
        gone = there(0).replace("tokyo", "nagoya").replace("203.0.113.1\t", "203.0.113.99\t"); self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""], ["vpn-relay unvia", 0, ""], ["vpn-relay status", 0, gone]])
        rc, out = self.run_cli("two-servers", "osaka", "off", "phone"); self.assertEqual(rc, 0, out); self.assertIn("nagoya isn't in your list", out); self.assertIn("vpn-relay unvia phone", ran())
        self.ssh([["test -x", 1, ""]]); self.assertIn("server tools are too old", self.run_cli("two-servers", "tokyo")[1])
        self.put(self.fake + "/ssh.log", "")
        for bad in ((), ("tokyo", "on", "phone"), ("tokyo", "on", "phone", "tokyo"), ("tokyo", "on", "phone", "nope"), ("tokyo", "on", "x;id", "osaka"), ("tokyo", "off"), ("tokyo", "maybe"), ("tokyo", "status", "x"), ("tokyo", "on", "phone", "../x")): self.assertNotEqual(self.run_cli("two-servers", *bad)[0], 0, bad)
        self.assertEqual(self.log("ssh"), [])

    def test_which_sites_use_the_vpn(self):
        self.server("tokyo"); said = "SITES\tbut\tdevice\nSITE\t@cn\nSITE\tbank.example.com\nSITEGROUP\tcn\tcn qq.com\n"
        ssh = lambda: self.ssh([["grep -q", 0, ""], ["vpn-sub sites", 0, said]])
        ssh(); rc, out = self.run_cli("sub", "tokyo", "sites", "phone"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(said), out); self.assertIn("phone: these go direct, all others use the VPN: sites in China, bank.example.com", out)
        for args, sent in ((["everything"], "everything"), (["server"], "server"), (["but", "cn", "https://www.Bank.example.com/login?x=1"], "but @cn bank.example.com"), (["only", "streaming, ai,x.com", "social"], "only @streaming @ai x.com @social")):
            ssh(); rc, out = self.run_cli("sub", "tokyo", "sites", "phone", *args); self.assertEqual(rc, 0, out); self.assertEqual(json.loads(self.log("ssh")[-1])[2].split("/")[-1], "vpn-sub sites phone " + sent)
        self.put(self.fake + "/ssh.log", "")
        for bad in ((), ("a b",), ("phone", "but"), ("phone", "only", ","), ("phone", "but", "nonsense"), ("phone", "but", "x.com;id"), ("phone", "but", "$(id).com"), ("phone", "everything", "x.com"), ("phone", "maybe", "x.com")):
            self.assertNotEqual(self.run_cli("sub", "tokyo", "sites", *bad)[0], 0, bad)
        self.assertEqual(self.log("ssh"), [])
        self.ssh([["grep -q", 1, ""]]); self.assertIn("server tools are too old", self.run_cli("sub", "tokyo", "sites", "phone")[1])

    def test_show_is_what_a_device_has_on_this_mac(self):
        self.server("tokyo"); rc, out = self.run_cli("show", "tokyo", "phone"); self.assertEqual(rc, 1); self.assertIn("no profiles of tokyo on this Mac yet (run: vpn-sync tokyo)", out)
        self.put(self.conf + "/tokyo.last-ip", "203.0.113.1"); d = self.home + "/Desktop/tokyo-203.0.113.1"
        for f, text in (("OpenVPN/phone.ovpn", "client\n"), ("WireGuard/phone.conf", "[Interface]\n"), ("WireGuard/phone-wireguard-qr.png", "png"), ("Reality/phone.txt", "vless://one\nvless://two\n"),
                        ("Reality/phone-reality-qr.png", "png"), ("Links/hysteria2/phone.txt", "hysteria2://h\n"), ("Links/hysteria2/phone-qr.png", "png"), ("Links/amneziawg/phone.conf", "[Interface]\nJc = 4\n"),
                        ("Split/phone.conf", "x"), ("OpenVPN/tv.ovpn", "client\n"), ("Links/tuic/tv.txt", "tuic://t\n")):
            os.makedirs(os.path.dirname(d + "/" + f), exist_ok=True); self.put(d + "/" + f, text)
        rc, out = self.run_cli("show", "tokyo", "phone"); self.assertEqual(rc, 0, out)
        self.assertEqual([l.split(None, 1) for l in out.splitlines()], [["phone", "on tokyo: " + d], ["openvpn", "OpenVPN/phone.ovpn"], ["wireguard", "WireGuard/phone.conf"], ["QR", "code: WireGuard/phone-wireguard-qr.png"],
                         ["reality", "vless://one"], ["reality", "vless://two"], ["QR", "code: Reality/phone-reality-qr.png"], ["hysteria2", "hysteria2://h"], ["QR", "code: Links/hysteria2/phone-qr.png"],
                         ["amneziawg", "Links/amneziawg/phone.conf"], ["split-wireguard", "Split/phone.conf"]])
        self.assertEqual(self.log("ssh"), [])
        # its QR codes open to be scanned: all of them, or one VPN's
        self.run_cli("show", "tokyo", "phone", "--qr"); self.assertEqual(self.log("open"), [d + "/WireGuard/phone-wireguard-qr.png", d + "/Reality/phone-reality-qr.png", d + "/Links/hysteria2/phone-qr.png"])
        os.remove(self.fake + "/open.log"); rc, out = self.run_cli("show", "tokyo", "phone", "--qr", "Reality"); self.assertEqual((rc, self.log("open")), (0, [d + "/Reality/phone-reality-qr.png"]), out)
        rc, out = self.run_cli("show", "tokyo", "phone", "--qr", "openvpn"); self.assertEqual(rc, 1); self.assertIn("has no QR code here", out)
        rc, out = self.run_cli("show", "tokyo", "phone", "--qr", "tuic"); self.assertEqual(rc, 1); self.assertIn("phone has no tuic here; it has: openvpn wireguard reality hysteria2 amneziawg split-wireguard", out)
        os.remove(self.fake + "/open.log"); self.assertEqual(self.run_cli("show", "tokyo", "phone", "--open"), (0, "opened %s\n" % d)); self.assertEqual(self.log("open"), [d])
        # a link or a profile to the clipboard; the link by itself only when there's one
        self.assertEqual(self.run_cli("show", "tokyo", "phone", "--copy", "hysteria2"), (0, "copied phone's hysteria2 link\n")); self.assertEqual(self.get(self.fake + "/clip"), "hysteria2://h\n")
        self.assertEqual(self.run_cli("show", "tokyo", "phone", "--copy", "wireguard"), (0, "copied phone's wireguard profile\n")); self.assertEqual(self.get(self.fake + "/clip"), "[Interface]\n")
        rc, out = self.run_cli("show", "tokyo", "phone", "--copy"); self.assertEqual(rc, 1); self.assertIn("which one? phone has: openvpn", out)
        self.assertEqual(self.run_cli("show", "tokyo", "tv", "--copy"), (0, "copied tv's tuic link\n")); self.assertEqual(self.get(self.fake + "/clip"), "tuic://t\n")
        # (not on Linux: there are no such apps; class Linux says what it does)
        # a profile into its app on this Mac, as the app's "Import … Profile on This Mac": with the app when it is there, else as macOS opens the file
        if not LINUX:
            apps = os.path.join(self.home, "Apps"); os.makedirs(apps + "/WireGuard.app"); os.remove(self.fake + "/open.log")
            self.assertEqual(self.run_cli("show", "tokyo", "phone", "--import", "wireguard", more={"VPNSYNC_APPS_DIR": apps}), (0, "opened phone's wireguard profile in WireGuard\n"))
            self.assertEqual(self.run_cli("show", "tokyo", "phone", "--import", "OpenVPN", more={"VPNSYNC_APPS_DIR": apps}), (0, "opened phone's openvpn profile\n"))
            self.assertEqual(self.log("open"), ["-a %s/WireGuard.app %s/WireGuard/phone.conf" % (apps, d), d + "/OpenVPN/phone.ovpn"])
            os.makedirs(apps + "/OpenVPN Connect/OpenVPN Connect.app"); os.remove(self.fake + "/open.log"); self.run_cli("show", "tokyo", "phone", "--import", "openvpn", more={"VPNSYNC_APPS_DIR": apps})
            self.assertEqual(self.log("open"), ["-a %s/OpenVPN Connect/OpenVPN Connect.app %s/OpenVPN/phone.ovpn" % (apps, d)])
        for bad in (("--import",), ("--import", "reality"), ("--import", "wireguard", "x")):
            rc, out = self.run_cli("show", "tokyo", "phone", *bad); self.assertEqual(rc, 1, bad); self.assertIn("--import openvpn|wireguard", out)
        rc, out = self.run_cli("show", "tokyo", "tv", "--import", "wireguard"); self.assertEqual(rc, 1); self.assertIn("tv has no wireguard here", out)
        rc, out = self.run_cli("show", "tokyo", "nobody"); self.assertEqual(rc, 1); self.assertIn("no device named nobody in tokyo's profiles on this Mac", out)
        for bad in (("show", "tokyo"), ("show", "tokyo", "phone", "--print"), ("show", "tokyo", "../phone"), ("show", "tokyo", "phone", "--open", "x")): self.assertEqual(self.run_cli(*bad)[0], 1, bad)

    def test_history_is_what_was_run_and_when(self):
        self.assertEqual(self.run_cli("history"), (0, "nothing yet\n"))
        self.put(self.conf + "/history.log", "2026-12-01T08:00:00Z start vpn-sync tokyo\n2026-12-01T08:00:09Z end vpn-sync tokyo\n2026-12-01T09:30:00Z start vpn-sync usage tokyo --raw (background)\n"
                 "2026-12-02T23:15:00Z start vpn-sync label tokyo phone Mum's phone\n2026-12-02T23:15:01Z end vpn-sync label tokyo phone Mum's phone\nnot a line of it\n")
        utc = {"TZ": "UTC"}
        self.assertEqual(self.run_cli("history", more=utc), (0, "2026-12-01 08:00  vpn-sync tokyo\n2026-12-02 23:15  vpn-sync label tokyo phone Mum's phone\n"))
        self.assertEqual(self.run_cli("history", "1", more=utc), (0, "2026-12-02 23:15  vpn-sync label tokyo phone Mum's phone\n"))
        self.assertEqual(self.run_cli("history", "--all", more=utc)[1].splitlines()[1], "2026-12-01 09:30  vpn-sync usage tokyo --raw (background)")
        self.assertEqual(self.run_cli("history", more={"TZ": "Asia/Tokyo"})[1].splitlines()[1], "2026-12-03 08:15  vpn-sync label tokyo phone Mum's phone")
        for bad in (("history", "0"), ("history", "many")): self.assertEqual(self.run_cli(*bad)[0], 1, bad)
        # (nothing is written for a command that no terminal ran: the app writes its own lines)
        self.assertNotIn("history", self.get(self.conf + "/history.log"))

    def test_restart_stops_waits_and_starts(self):
        self.server("tokyo", region="ap-northeast-1")
        state = lambda s: {"instance": {"state": {"name": s}, "publicIpAddress": "203.0.113.1"}}
        self.aws({"get-instance": [state("running"), state("stopping"), state("stopping"), state("stopped"), state("running")]})
        rc, out = self.run_cli("aws", "restart", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
        self.assertEqual([l.split()[0] for l in self.log("aws")], ["get-instance", "stop-instance", "get-instance", "get-instance", "get-instance", "start-instance", "get-instance"])
        self.assertIn("waiting for tokyo to stop", out); self.assertTrue(out.endswith("STATE=running\nIP=203.0.113.1\nSTATIC_IP=no\n"), out)
        # one that never stops is left to you, with the command that starts it
        for f in os.listdir(self.fake):
            if f.startswith("seq-") or f == "aws.log": os.remove(self.fake + "/" + f)
        self.aws({"get-instance": state("stopping")})
        rc, out = self.run_cli("aws", "restart", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 1, out)
        self.assertIn("tokyo is still stopping; start it when it has stopped: vpn-sync aws start tokyo --wait --keep-ports", out); self.assertNotIn("start-instance", " ".join(self.log("aws")))
        self.server("home"); rc, out = self.run_cli("aws", "restart", "home"); self.assertEqual(rc, 1); self.assertIn("home isn't a Lightsail server", out)
        # one that is stopped already is only started
        for f in os.listdir(self.fake):
            if f.startswith("seq-") or f == "aws.log": os.remove(self.fake + "/" + f)
        self.aws({"get-instance": [state("stopped"), state("running")]})
        rc, out = self.run_cli("aws", "restart", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
        self.assertEqual([l.split()[0] for l in self.log("aws")], ["get-instance", "start-instance", "get-instance"])

    def test_the_policy_and_the_console(self):
        rc, out = self.run_cli("aws", "policy"); self.assertEqual(rc, 0); self.assertEqual(len(json.loads(out)["Statement"][0]["Action"]), 13)
        # the Mac app shows the same one (Settings → Lightsail)
        app = re.search(r'let lightsailPolicy = """\n(.*?)"""', self.get(os.path.join(HERE, "..", "app", "SettingsView.swift")), re.S).group(1)
        self.assertEqual(out, app)
        self.server("tokyo", region="ap-northeast-1"); self.server("home")
        self.assertEqual(self.run_cli("aws", "console", "tokyo"), (0, "https://ap-northeast-1.console.aws.amazon.com/lightsail/webapp/home/instances\n")); self.assertEqual(self.log("open"), [])
        rc, out = self.run_cli("aws", "console", "home"); self.assertEqual(rc, 1); self.assertIn("home isn't a Lightsail server", out)

    def test_the_mac_app_knows_the_same_commands(self):
        # the Add Server sheet refuses these names itself (app/ServerViews.swift)
        cli = set(re.search(r'^COMMANDS="([^"]*)"', self.get(CLI), re.M).group(1).split())
        app = set(re.findall(r'"([a-z0-9-]+)"', re.search(r"let cliCommands: Set<String> = \[([^\]]*)\]",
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

    def test_profiles_with_a_name(self):
        """Dynamic DNS: profiles have a name. The folder keeps the IP's name, OpenVPN Connect gets the name, and an IP change needs nothing of the devices."""
        d = self.home + "/Library/Application Support/OpenVPN Connect/profiles"; os.makedirs(d); f = d + "/phone.ovpn"
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.1\n"); self.put(f, "remote 203.0.113.1 443\n")
        rules = self.profiles({"phone": "x"}); desk = self.home + "/Desktop"
        said = lambda ip, host="tokyo.duckdns.org": ["vpn-endpoint-sync", 0, "up to date: all configs use %s\n%sENDPOINT=%s\n" % (host or ip, "HOST=%s\n" % host if host else "", ip)]
        self.ssh([said("203.0.113.1")] + rules[1:])
        rc, out = self.run_cli("--check", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("  current IP: 203.0.113.1\n  profiles have: tokyo.duckdns.org (dynamic DNS)\n", out); self.assertNotIn("HOST=", out)
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out); self.assertNotIn("HOST=", out)
        self.assertEqual(os.listdir(desk), ["tokyo-203.0.113.1"]); self.assertEqual(self.get(f), "remote tokyo.duckdns.org 443\n")
        self.assertIn("  profiles have tokyo.duckdns.org now (dynamic DNS): give each device its new profile once", out)
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out); self.assertNotIn("profiles have", out); self.assertNotIn("OpenVPN Connect", out)
        # a new IP: the folder follows it, the devices follow the name
        self.ssh([said("203.0.113.7")] + rules[1:])
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("  IP changed 203.0.113.1 -> 203.0.113.7: devices whose profiles have tokyo.duckdns.org follow by themselves; others need their new profiles.", out)
        self.assertEqual(os.listdir(desk), ["tokyo-203.0.113.7"]); self.assertEqual(self.get(f), "remote tokyo.duckdns.org 443\n"); self.assertNotIn("re-import", out)
        # turned off: the IP again, in OpenVPN Connect too
        self.ssh([said("203.0.113.7", "")] + rules[1:])
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("  profiles have the IP again, not tokyo.duckdns.org: give each device its new profile once", out); self.assertEqual(self.get(f), "remote 203.0.113.7 443\n")
        self.assertFalse(os.path.exists(self.conf + "/tokyo.ddns-host"))

    def test_a_new_ip_and_a_name_of_your_own(self):
        """Nothing moves a name of your own: after a new IP the command says where to point it."""
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.1\n"); self.put(self.conf + "/tokyo.ddns-host", "vpn.example.com\n")
        rules = self.profiles({"phone": "x"})
        self.ssh([["vpn-endpoint-sync", 0, "up to date: all configs use vpn.example.com\nHOST=vpn.example.com\nENDPOINT=203.0.113.7\n"],
                  ["vpn-ddns status", 0, "DDNS\ton\town\tvpn.example.com\t203.0.113.7\t203.0.113.1\t1700000000\tit leads to 203.0.113.1, not to this server's IP 203.0.113.7\n"]] + rules[1:])
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("  IP changed 203.0.113.1 -> 203.0.113.7: profiles have vpn.example.com, a name of your own: point it at 203.0.113.7 where you keep your DNS, and devices connect again.", out)
        self.assertNotIn("follow by themselves", out)
        self.assertEqual(self.get(self.conf + "/tokyo.ddns-host"), "vpn.example.com own\n")          # the Mac app reads the mark
        # with a provider that moves it again: the mark goes
        same = ["vpn-endpoint-sync", 0, "up to date: all configs use vpn.example.com\nHOST=vpn.example.com\nENDPOINT=203.0.113.7\n"]
        # no answer about the name: what was known stays
        self.ssh([same] + rules[1:]); rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.get(self.conf + "/tokyo.ddns-host"), "vpn.example.com own\n")
        # a new IPv6 address: its record is the owner's to change too
        self.put(self.conf + "/tokyo.ipv6", "2001:db8::1\n")
        self.ssh([["vpn-endpoint-sync", 0, "up to date: all configs use vpn.example.com\nIPV6=2001:db8::2\nHOST=vpn.example.com\nENDPOINT=203.0.113.7\n"]] + rules[1:])
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("  IPv6 address changed 2001:db8::1 -> 2001:db8::2: profiles have vpn.example.com, a name of your own: change its AAAA record to 2001:db8::2 where you keep your DNS", out)
        self.assertNotIn("leads to the new one", out)
        # with a provider that moves it again: the mark goes
        self.ssh([same, ["vpn-ddns status", 0, "DDNS\ton\tcloudflare\tvpn.example.com\t203.0.113.7\t203.0.113.7\t1700000000\t-\n"]] + rules[1:])
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out); self.assertNotIn("profiles have vpn.example.com now", out)
        self.assertEqual(self.get(self.conf + "/tokyo.ddns-host"), "vpn.example.com\n")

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

    def test_no_snapshot_for_a_change_that_cant_be_made(self):
        moves = [["test -x", 0, ""], ["vpn-set-port", 0, "PORT_OLD\twireguard\tudp\t51820\nPORT_NEW\twireguard\tudp\t51999\n"], ["vpn-status", 0, STATUS, "once"],
                 ["vpn-status", 0, STATUS.replace("51820", "51999")], *self.profiles({"tv": "1"})]
        self.ssh(moves); self.aws({"get-instance-port-states": {"fail": "An error occurred (AccessDeniedException): not allowed"}})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999"); self.assertEqual(rc, 1, out)
        self.assertIn("couldn't read tokyo's Lightsail firewall", out); self.assertIn("nothing changed", out)
        self.assertEqual({l.split()[0] for l in self.log("aws")}, {"get-instance-port-states"})      # (read twice: once more for the reason)
        self.assertFalse(any("vpn-set-port wireguard" in l for l in self.log("ssh")))
        # readable: the snapshot, then the firewall, then the server
        for f in os.listdir(self.fake):
            if f.startswith("once-"): os.remove(self.fake + "/" + f)
        self.ssh(moves); self.put(self.fake + "/aws.log", ""); self.aws({"get-instance-port-states": OPEN})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999"); self.assertEqual(rc, 0, out)
        subs = [l.split()[0] for l in self.log("aws")]
        self.assertLess(subs.index("create-instance-snapshot"), subs.index("open-instance-public-ports")); self.assertIn("CHANGED=wireguard udp 51999", out)

    def opened(self):
        return [json.loads(l.split(" ", 1)[1])["portInfo"] for l in self.log("aws") if l.startswith("open-instance-public-ports")]

    def test_ipv6(self):
        on = "IPV6\ton\t2001:db8::9\t2001:db8::9\t-\n"
        for bad in ((), ("nope",), ("status", "x"), ("on", "x"), ("off", "x")):
            rc, out = self.run_cli("ipv6", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        # on: the server first, then Lightsail's IPv6 rules for its VPN ports (with the IPv4 sources a rule has), then a sync
        v6 = {"portStates": [dict(rule("tcp", 443), ipv6Cidrs=["::/0"])]}
        self.aws({"get-instance-port-states": [{"portStates": [rule("tcp", 22), rule("tcp", 443), rule("udp", 20000, 20199)]}, v6]})
        sync = self.profiles({"tv": "1"}); sync[0][2] = "ok\nIPV6=2001:db8::9\nENDPOINT=203.0.113.1\n"
        self.ssh([["test -x", 0, ""], ["vpn-ipv6 on", 0, "this server's public IPv6 address is 2001:db8::9\nIPv6 is on: 2001:db8::9\n" + on],
                  ["vpn-status", 0, STATUS + "PORTRANGE\thysteria2\tudp\t20000\t20199\n"]] + sync)
        rc, out = self.run_cli("ipv6", "tokyo", "on"); self.assertEqual(rc, 0, out)
        self.assertIn("  server: IPv6 is on: 2001:db8::9\n", out); self.assertTrue(out.endswith("  IPv6 is on: devices can reach tokyo at 2001:db8::9 too\n"
            "  OpenVPN profiles have it after the IPv4 address; WireGuard and the links stay on IPv4\n" + on), out)
        self.assertEqual([(i["protocol"], i["fromPort"], i["toPort"], i.get("cidrs"), i["ipv6Cidrs"]) for i in self.opened()],
                         [("tcp", 443, 443, ["0.0.0.0/0"], ["::/0"]), ("udp", 51820, 51820, None, ["::/0"]), ("udp", 8444, 8444, None, ["::/0"]),
                          ("udp", 8445, 8445, None, ["::/0"]), ("udp", 20000, 20199, ["0.0.0.0/0"], ["::/0"])])
        self.assertIn("Lightsail firewall: opened TCP 443, UDP 51820, UDP 8444, UDP 8445, UDP 20000-20199 for IPv6", out)
        self.assertTrue(any("vpn-endpoint-sync" in l for l in self.log("ssh")), "the profiles are synced")
        self.assertEqual(self.get(self.conf + "/tokyo.ipv6"), "2001:db8::9\n")
        # from now on a port opened is opened for IPv6 too
        open(self.fake + "/aws.log", "w").close(); self.aws({"get-instance-port-states": OPEN})
        self.ssh([["test -x", 0, ""], ["vpn-set-port", 255, ""], ["vpn-status", 0, STATUS]])
        self.run_cli("ports", "set", "tokyo", "wireguard", "51999")
        self.assertEqual(self.opened()[0], {"fromPort": 51999, "toPort": 51999, "protocol": "udp", "cidrs": ["0.0.0.0/0"], "ipv6Cidrs": ["::/0"]})
        # status, also when the address moved
        self.ssh([["test -x", 0, ""], ["vpn-ipv6 status", 0, "IPV6\ton\t2001:db8::9\t2001:db8::10\tthe server has 2001:db8::10 now, not 2001:db8::9\n"]])
        rc, out = self.run_cli("ipv6", "tokyo", "status"); self.assertEqual(rc, 0, out)
        self.assertIn("  ! the server has 2001:db8::10 now, not 2001:db8::9 (run: vpn-sync tokyo, which follows it)\n", out)
        self.ssh([["test -x", 0, ""], ["vpn-ipv6 status", 0, "IPV6\toff\t-\t-\t-\n"]])
        rc, out = self.run_cli("ipv6", "tokyo", "status"); self.assertTrue(rc == 0 and out.endswith("  IPv6 is off, and tokyo has no public IPv6 address\nIPV6\toff\t-\t-\t-\n"), out)
        # refused: nothing changed, so nothing to sync and no firewall
        open(self.fake + "/ssh.log", "w").close(); open(self.fake + "/aws.log", "w").close()
        self.ssh([["test -x", 0, ""], ["vpn-ipv6 on", 69, "vpn-ipv6: this server has no public IPv6 address; nothing was changed\n"]])
        rc, out = self.run_cli("ipv6", "tokyo", "on"); self.assertEqual(rc, 1, out)
        self.assertIn("  server: this server has no public IPv6 address; nothing was changed\n", out); self.assertIn("IPv6 on tokyo is as it was", out)
        self.assertFalse(any("vpn-endpoint-sync" in l for l in self.log("ssh"))); self.assertEqual(self.log("aws"), [])
        # off: the IPv6 rules close; when Lightsail took a rule's IPv4 sources with them, they're given back
        self.aws({"get-instance-port-states": [v6, OPEN]}); os.remove(self.fake + "/seq-get-instance-port-states")
        sync = self.profiles({"tv": "1"})
        self.ssh([["test -x", 0, ""], ["vpn-ipv6 off", 0, "IPv6 is off\nIPV6\toff\t-\t2001:db8::9\t-\n"], ["vpn-status", 0, STATUS]] + sync)
        rc, out = self.run_cli("ipv6", "tokyo", "off"); self.assertEqual(rc, 0, out)
        calls = [(l.split(" ", 1)[0], json.loads(l.split(" ", 1)[1])["portInfo"]) for l in self.log("aws") if "public-ports" in l]
        self.assertEqual(calls, [("close-instance-public-ports", {"fromPort": 443, "toPort": 443, "protocol": "tcp", "ipv6Cidrs": ["::/0"]}),
                                 ("open-instance-public-ports", {"fromPort": 443, "toPort": 443, "protocol": "tcp", "cidrs": ["0.0.0.0/0"]})])
        self.assertFalse(os.path.exists(self.conf + "/tokyo.ipv6"))
        self.assertTrue(out.endswith("  IPv6 is off; tokyo has the IPv6 address 2001:db8::9 (vpn-sync ipv6 tokyo on)\nIPV6\toff\t-\t2001:db8::9\t-\n"), out)
        # tools from before
        self.ssh([["test -x", 1, ""]]); rc, out = self.run_cli("ipv6", "tokyo", "status")
        self.assertNotEqual(rc, 0); self.assertIn("tokyo can't use IPv6 yet: its server tools are too old (run: vpn-sync server install tokyo)", out)

    def test_at_home(self):
        off = "HOME\toff\t-\t-\t-\t0\t-\n"
        on = "HOME\ton\tlinux\traspberry-pi\t192.168.1.0/24\t1790000000\t-\nHOMEWHO\t@Maya\nHOMEDEV\t192.168.1.20\tfiles\tnas\tdiskstation\t10.80.77.10\ton\nHOMEDEV\t192.168.1.30\tcamera\tcamera\t-\t10.80.77.11\toff\n"
        for bad in (("setup",), ("setup", "windows"), ("setup", "mac", "--lan", "x"), ("lan", "1.2.3"), ("share", "nas"), ("share", "nas;id", "on"), ("share", "nas", "maybe"), ("who",), ("off", "now"), ("nonsense",)):
            rc, out = self.run_cli("at-home", "tokyo", *bad); self.assertNotEqual(rc, 0, bad); self.assertIn("usage: vpn-sync at-home", out)
        self.assertEqual(self.run_cli("at-home")[0], 1)
        self.assertNotEqual(self.run_cli("at-home", "tokyo", "who", "a b")[0], 0)
        self.ssh([["test -x", 0, ""], ["vpn-home status", 0, off]])
        rc, out = self.run_cli("at-home", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("no home is connected to tokyo", out); self.assertTrue(out.endswith(off), out)
        for args, sent in ((["scan"], "scan"), (["share", "nas", "on"], "share nas on"), (["share", "192.168.1.20", "on", "family"], "share 192.168.1.20 on family"), (["lan", "192.168.1.0/24"], "lan 192.168.1.0/24"), (["off"], "off")):
            self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""], ["vpn-home " + sent, 0, on]])
            rc, out = self.run_cli("at-home", "tokyo", *args); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(on), out)
            for line in ("home is connected, through raspberry-pi (192.168.1.0/24)", "nas.home: files, diskstation, at 192.168.1.20 there", "who reaches it: Maya", "2 found at home"): self.assertIn(line, out)
            self.assertNotIn("camera.home", out); self.assertTrue(any('/usr/local/sbin/vpn-home %s"]' % sent in l for l in self.log("ssh")), self.log("ssh"))
        self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""], ["vpn-home who", 0, on]])
        rc, out = self.run_cli("at-home", "tokyo", "who", "@Maya Li", "phone"); self.assertEqual(rc, 0, out); self.assertTrue(any("vpn-home who" in l and "Maya" in l and "phone" in l for l in self.log("ssh")), self.log("ssh"))
        code = "echo SDRz | base64 -d | gunzip | sudo bash\n"
        self.ssh([["test -x", 0, ""], ["vpn-home setup linux", 0, code + off.replace("off", "waiting")]])
        rc, out = self.run_cli("at-home", "tokyo", "setup", "linux"); self.assertEqual(rc, 0, out); self.assertIn(code, out); self.assertIn("waiting for home to connect", out)
        self.ssh([["test -x", 0, ""], ["vpn-home scan", 69, "vpn-home: home isn't connected now\n"]])
        rc, out = self.run_cli("at-home", "tokyo", "scan"); self.assertEqual(rc, 1, out); self.assertIn("  server: home isn't connected now", out)
        self.ssh([["test -x", 1, ""]]); self.assertIn("server tools are too old (run: vpn-sync server install tokyo)", self.run_cli("at-home", "tokyo")[1])
        self.assertIn("usage: vpn-sync at-home", self.run_cli("at-home", "tokyo", "setup", "mac", "--lan", "192.168.1.0/24")[1])
        self.assertIn("that takes the VPN Sync app", self.run_cli("at-home", "tokyo", "setup", "mac", more={"VPNSYNC_HOMEGATE": "/nowhere"})[1])

    @MAC_ONLY
    def test_this_mac_at_home(self):
        """setup mac: launchd keeps the app's program running with settings only the user can read, until home is forgotten or something else connects it"""
        import plistlib
        gate = self.fake + "/gate"; self.put(gate, "#!/bin/sh\necho 192.168.1.0/24\n"); os.chmod(gate, 0o755); env = {"VPNSYNC_HOMEGATE": gate}
        conf = "[Interface]\nPrivateKey = SECRET=\n[Peer]\nEndpoint = vpn.example.com:51822\n"; line = "HOME\t%s\t%s\t-\t192.168.1.0/24\t0\t-\n"
        self.server("tokyo"); kept, agent = self.conf + "/tokyo.home", self.home + "/Library/LaunchAgents/com.vpnsync.home.tokyo.plist"
        start = lambda: (self.ssh([["test -x", 0, ""], ["vpn-home setup mac --lan 192.168.1.0/24", 0, conf + line % ("waiting", "mac")]]), self.run_cli("at-home", "tokyo", "setup", "mac", more=env))[1]
        rc, out = start(); self.assertEqual(rc, 0, out); self.assertNotIn("SECRET", out); self.assertIn("this Mac calls tokyo by itself from now on", out)
        self.assertEqual(self.get(kept), "# network: 192.168.1.0/24\n" + conf); self.assertEqual(os.stat(kept).st_mode & 0o777, 0o600)
        with open(agent, "rb") as f: job = plistlib.load(f)
        self.assertEqual(job["ProgramArguments"], [gate, "run", kept, "192.168.1.0/24"]); self.assertEqual(job["AssociatedBundleIdentifiers"], ["local.vpn-sync"]); self.assertTrue(job["KeepAlive"] and job["RunAtLoad"])
        did = lambda: [l.split("\t")[0] for l in self.log("launchctl")]
        self.assertEqual(did(), ["bootout", "bootstrap"])
        # a look leaves a running one alone; a server renamed takes it along
        self.ssh([["test -x", 0, ""], ["vpn-home status", 0, line % ("on", "mac")]]); self.assertEqual(self.run_cli("at-home", "tokyo", more=env)[0], 0); self.assertEqual(did(), ["bootout", "bootstrap", "print"])
        rc, out = self.run_cli("server", "rename", "tokyo", "osaka", more=env); self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(agent) or os.path.exists(kept))
        moved = agent.replace("tokyo", "osaka"); self.assertTrue(os.path.exists(moved)); self.assertEqual(os.stat(self.conf + "/osaka.home").st_mode & 0o777, 0o600)
        self.assertEqual(self.run_cli("server", "rename", "osaka", "tokyo", more=env)[0], 0); self.assertTrue(os.path.exists(agent))
        # gone with the home, when something else connects it, and with the server
        for args, answer in ((["off"], line % ("off", "-")), (["status"], line % ("on", "linux"))):
            start(); self.ssh([["test -x", 0, ""], ["vpn-home " + args[0], 0, answer]]); rc, out = self.run_cli("at-home", "tokyo", *args, more=env); self.assertEqual(rc, 0, out)
            self.assertFalse(os.path.exists(agent) or os.path.exists(kept), args); self.assertEqual(did()[-1], "bootout")
        start(); self.assertEqual(self.run_cli("server", "remove", "tokyo", more=env)[0], 0); self.assertFalse(os.path.exists(agent) or os.path.exists(kept))

    def test_privacy(self):
        off = "PRIVACY\tapart\toff\tsame\t-\nPRIVACY\tdns\toff\tquad9\t-\nPRIVACY\tlogs\toff\t1\t-\nPRIVACY\tinternals\toff\t-\t-\n"
        on = "PRIVACY\tapart\ton\tsame\t-\nPRIVACY\tdns\ton\tquad9\tQuad9 doesn't answer\nPRIVACY\tlogs\ton\t3\t-\nPRIVACY\tinternals\ton\t-\t-\n"
        # what isn't a setting never reaches the server
        for bad in (("nope",), ("apart",), ("apart", "x"), ("apart", "on", "--same-person"), ("apart", "on", "--same-person", "x"), ("apart", "on", "x", "on"), ("dns", "x;id"), ("dns",),
                    ("logs", "0"), ("logs", "31"), ("logs", "1;id"), ("logs", "-1"), ("internals", "x"), ("internals", "on", "x"), ("status", "x")):
            rc, out = self.run_cli("privacy", "tokyo", *bad); self.assertNotEqual(rc, 0, bad); self.assertIn("usage: vpn-sync privacy", out)
        self.assertEqual(self.run_cli("privacy")[0], 1)
        self.assertEqual(self.log("ssh"), [])
        self.ssh([["test -x", 0, ""], ["vpn-privacy status", 0, off]])
        rc, out = self.run_cli("privacy", "tokyo"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(off), out)
        for line in ("devices on tokyo can reach each other (vpn-sync privacy tokyo apart on)", "in the clear (vpn-sync privacy tokyo dns quad9)", "until the server needs the space", "devices can ask the cloud provider about tokyo"): self.assertIn(line, out)
        for args, sent in ((("apart", "on"), "apart on"), (("apart", "on", "--same-person", "off"), "apart on --same-person off"), (("dns", "cloudflare"), "dns cloudflare"), (("logs", "3"), "logs 3"), (("internals", "off"), "internals off")):
            self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""], ["vpn-privacy " + sent, 0, on]])
            rc, out = self.run_cli("privacy", "tokyo", *args); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(on), out)
            self.assertTrue(any('"/usr/local/sbin/vpn-privacy %s"]' % sent in l for l in self.log("ssh")), self.log("ssh"))
        for line in ("kept apart, but for one person's own", "encrypted, to Quad9", "  ! Quad9 doesn't answer\n", "deleted after 3 days", "devices can't ask the cloud provider"): self.assertIn(line, out)
        self.put(self.fake + "/ssh.log", ""); self.ssh([["test -x", 0, ""], ["vpn-privacy off && ", 0, off]])
        rc, out = self.run_cli("privacy", "tokyo", "off"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith(off), out); self.assertTrue(any('vpn-privacy off && /usr/local/sbin/vpn-privacy status"]' in l for l in self.log("ssh")), self.log("ssh"))
        # AdGuard Home has the names; a refusal and a server that's too old are said
        self.ssh([["test -x", 0, ""], ["vpn-privacy status", 0, "PRIVACY\tdns\toff\tadguard\t-\n"]]); self.assertIn("AdGuard Home looks them up", self.run_cli("privacy", "tokyo", "status")[1])
        for why, said in (("AdGuard Home has stopped", "AdGuard Home has stopped on tokyo, so sites may not open"), ("AdGuard Home isn't running", "in the clear: AdGuard Home isn't running")):
            self.ssh([["test -x", 0, ""], ["vpn-privacy status", 0, "PRIVACY\tdns\toff\tadguard\t%s\n" % why]]); rc, out = self.run_cli("privacy", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn(said, out); self.assertNotIn("  ! ", out)
        self.ssh([["test -x", 0, ""], ["vpn-privacy dns", 1, "vpn-privacy: Quad9 doesn't answer this server over TLS (port 853); everything is as it was\n"]])
        rc, out = self.run_cli("privacy", "tokyo", "dns", "quad9"); self.assertEqual(rc, 1, out); self.assertIn("  server: Quad9 doesn't answer this server", out); self.assertIn("privacy on tokyo is as it was", out)
        self.ssh([["test -x", 1, ""]]); rc, out = self.run_cli("privacy", "tokyo"); self.assertEqual(rc, 1); self.assertIn("server tools are too old (run: vpn-sync server install tokyo)", out)

    def test_ipv6_off_gives_ipv4_back_when_the_read_after_fails(self):
        """a closing for IPv6 that may have taken the IPv4 sources too: a read after it that fails is no sign they are there"""
        v6 = {"portStates": [dict(rule("tcp", 443), ipv6Cidrs=["::/0"])]}
        throttled = {"fail": "An error occurred (ThrottlingException): Rate exceeded"}
        for opened, said in (({"operations": []}, None), (throttled, "  ! TCP 443 is closed for IPv4 too now: open it again on the instance's Networking tab\n")):
            self.put(self.fake + "/aws.log", ""); [os.remove(self.fake + "/" + f) for f in os.listdir(self.fake) if f.startswith("seq-")]
            self.aws({"get-instance-port-states": [v6, throttled], "open-instance-public-ports": opened})
            self.ssh([["test -x", 0, ""], ["vpn-ipv6 off", 0, "IPv6 is off\nIPV6\toff\t-\t2001:db8::9\t-\n"], ["vpn-status", 0, "SNAPSHOT\t1\nPORT\topenvpn\ttcp\t443\n"]] + self.profiles({"tv": "1"}))
            rc, out = self.run_cli("ipv6", "tokyo", "off"); self.assertEqual(rc, 0, out)
            calls = [(l.split(" ", 1)[0], json.loads(l.split(" ", 1)[1])["portInfo"]) for l in self.log("aws") if "public-ports" in l]
            self.assertEqual(calls, [("close-instance-public-ports", {"fromPort": 443, "toPort": 443, "protocol": "tcp", "ipv6Cidrs": ["::/0"]}),
                                     ("open-instance-public-ports", {"fromPort": 443, "toPort": 443, "protocol": "tcp", "cidrs": ["0.0.0.0/0"]})])
            if said: self.assertIn(said, out)

    def test_a_rule_from_only_some_addresses_is_the_owners(self):
        """allowed is a rule that lets all of IPv4 in (and all of IPv6, with IPv6 on); a rule for exactly the port from only some
        addresses is left as it is, and said; one from some addresses for a range the port is in says nothing of the port"""
        narrow = lambda proto, a, b=None, **src: dict(rule(proto, a, b), **dict({"cidrs": []}, **src))
        states = [narrow("tcp", 0, 65535, cidrs=["10.0.0.0/16"]), narrow("udp", 51820, ipv6Cidrs=["::/0"]), narrow("udp", 8444, cidrs=["198.51.100.0/24"]), rule("udp", 8445)]
        self.aws({"get-instance-port-states": {"portStates": states}}); self.ssh([["test -x", 0, ""], ["vpn-report show", 0, "REPORT\t1\nEND\n"], ["vpn-status", 0, STATUS]])
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.opened(), [{"fromPort": 443, "toPort": 443, "protocol": "tcp", "cidrs": ["0.0.0.0/0"], "ipv6Cidrs": ["::/0"]},
                                         {"fromPort": 51820, "toPort": 51820, "protocol": "udp", "cidrs": ["0.0.0.0/0"], "ipv6Cidrs": ["::/0"]}])
        self.assertIn("  UDP 8444 is allowed only from 198.51.100.0/24 in the Lightsail firewall: left as it is. Open it there for everyone if devices elsewhere should connect.\n", out)
        self.assertIn("Lightsail firewall: UDP 8445 already allowed", out)
        rc, out = self.run_cli("report", "tokyo", "--raw"); self.assertEqual(rc, 0, out)
        self.assertEqual([l for l in out.splitlines() if l.startswith("FW")], ["FW\topenvpn\ttcp\t443\tclosed", "FW\twireguard\tudp\t51820\tclosed", "FW\thysteria2\tudp\t8444\trestricted", "FW\ttuic\tudp\t8445\topen"])
        rc, out = self.run_cli("cloud", "firewall", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(out, "FIREWALL\tlightsail\ttokyo\t-\nRULE\tlightsail\ttcp\t0-65535\t-\trestricted\nRULE\tlightsail\tudp\t51820\t-\topen6\nRULE\tlightsail\tudp\t8444\t-\trestricted\n"
                              "RULE\tlightsail\tudp\t8445\t-\topen4\n")
        # with IPv6 on, a port open for IPv4 only gets its IPv6 side, with the IPv4 sources it has
        self.put(self.conf + "/tokyo.ipv6", "2001:db8::9\n"); self.put(self.fake + "/aws.log", "")
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.opened()[-1], {"fromPort": 8445, "toPort": 8445, "protocol": "udp", "ipv6Cidrs": ["::/0"], "cidrs": ["0.0.0.0/0"]})
        self.assertIn("Lightsail firewall: opened UDP 8445 for IPv6 too (tuic)", out); self.assertNotIn(8444, [i["fromPort"] for i in self.opened()])
        # all of IPv4, and only some IPv6 addresses: that IPv6 list is the owner's, left as it is (never made ::/0)
        self.put(self.fake + "/aws.log", ""); self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 443), dict(rule("udp", 51820), ipv6Cidrs=["2001:db8::/32"])]}})
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn(443, [i["fromPort"] for i in self.opened()]); self.assertNotIn(51820, [i["fromPort"] for i in self.opened()])
        self.assertIn("UDP 51820 is allowed only from 0.0.0.0/0, 2001:db8::/32 in the Lightsail firewall: left as it is", out)
        # a port move to a port the owner narrowed: said before anything changes, once, and the move goes on
        os.remove(self.conf + "/tokyo.ipv6"); self.put(self.fake + "/aws.log", "")
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 51820), narrow("udp", 51999, cidrs=["203.0.113.7/32"])]}})
        self.ssh([["test -x", 0, ""], ["vpn-set-port", 0, "PORT_OLD\twireguard\tudp\t51820\nPORT_NEW\twireguard\tudp\t51999\n"], ["vpn-status", 0, STATUS, "once"],
                  ["vpn-status", 0, STATUS.replace("51820", "51999")], *self.profiles({"tv": "1"})])
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
        said = "  UDP 51999 is allowed only from 203.0.113.7/32 in the Lightsail firewall: left as it is."
        self.assertEqual(out.count(said), 1, out); self.assertLess(out.index(said), out.index("server:") if "server:" in out else out.index("CHANGED="))
        self.assertIn("CHANGED=wireguard udp 51999", out); self.assertEqual(self.changes(), [("close", "udp", 51820, 51820)])

    def test_a_sync_keeps_the_ipv6_address(self):
        sync = self.profiles({"tv": "1"}); sync[0][2] = "ok\nIPV6=2001:db8::9\nENDPOINT=203.0.113.1\n"; self.ssh(sync)
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out); self.assertNotIn("IPV6=", out)
        self.assertEqual(self.get(self.conf + "/tokyo.ipv6"), "2001:db8::9\n")
        # it moved: OpenVPN Connect's profiles follow
        os.makedirs(self.home + "/Library/Application Support/OpenVPN Connect/profiles", exist_ok=True)
        p = self.home + "/Library/Application Support/OpenVPN Connect/profiles/tv.ovpn"; self.put(p, "remote 203.0.113.1 443\nremote 2001:db8::9 443\n")
        sync = self.profiles({"tv": "1"}); sync[0][2] = "ok\nIPV6=2001:db8::10\nENDPOINT=203.0.113.1\n"; self.ssh(sync)
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("IPv6 address changed 2001:db8::9 -> 2001:db8::10", out)
        self.assertEqual(self.get(self.conf + "/tokyo.ipv6"), "2001:db8::10\n")
        self.ssh(self.profiles({"tv": "1"})); self.run_cli("tokyo"); self.assertFalse(os.path.exists(self.conf + "/tokyo.ipv6"))

    def test_an_ipv6_address_is_one_before_it_goes_anywhere(self):
        """the server's IPv6 address, and the one kept on this Mac, reach sed's program only when they are addresses:
        otherwise there is none, and that is said"""
        os.makedirs(self.home + "/Library/Application Support/OpenVPN Connect/profiles", exist_ok=True)
        p = self.home + "/Library/Application Support/OpenVPN Connect/profiles/tv.ovpn"; self.put(p, "remote 203.0.113.1 443\nremote a/b 443\n")
        self.put(self.conf + "/tokyo.ipv6", "a/b\n")
        sync = self.profiles({"tv": "1"}); sync[0][2] = "ok\nIPV6=2001:DB8::10\nENDPOINT=203.0.113.1\n"; self.ssh(sync)
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("  ! tokyo.ipv6 on this Mac doesn't hold an IPv6 address; taken as none\n", out)
        self.assertEqual(self.get(p), "remote 203.0.113.1 443\nremote a/b 443\n"); self.assertEqual(self.get(self.conf + "/tokyo.ipv6"), "2001:DB8::10\n")
        sync = self.profiles({"tv": "1"}); sync[0][2] = "ok\nIPV6=2001:db8::10/;e id\nENDPOINT=203.0.113.1\n"; self.ssh(sync)
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("  ! the server's IPv6 address isn't one; taken as none\n", out); self.assertFalse(os.path.exists(self.conf + "/tokyo.ipv6"))
        # ipv6 on
        self.aws({"get-instance-port-states": OPEN})
        self.ssh([["test -x", 0, ""], ["vpn-ipv6 on", 0, "IPv6 is on\nIPV6\ton\t2001:db8::9/x\t2001:db8::9/x\t-\n"], ["vpn-status", 0, STATUS]] + self.profiles({"tv": "1"}))
        rc, out = self.run_cli("ipv6", "tokyo", "on"); self.assertEqual(rc, 0, out)
        self.assertIn("  ! tokyo's IPv6 address isn't one; taken as none\n", out); self.assertFalse(os.path.exists(self.conf + "/tokyo.ipv6"))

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

    SITES = ("CURRENT\twww.microsoft.com\nSITE\twww.apple.com\tok\t41\t-\nSITE\twww.microsoft.com\tok\t120\t-\nSITE\twww.cisco.com\tno\t80\th2\n"
             "SITE\twww.google.com\tno\t-\tnoanswer\nSITE\twww.icloud.com\tno\t35\tapple\nSITE\twww.sony.com\tno\t90\tx25519\n")

    def test_sites(self):
        self.ssh([["test -x|grep -q", 0, ""], ["vpn-reality sites", 0, self.SITES]])
        rc, out = self.run_cli("reality", "tokyo", "sites"); self.assertEqual(rc, 0, out)
        self.assertIn("tried from tokyo just now", out); self.assertIn("www.apple.com", out); self.assertIn("41 ms", out)
        self.assertRegex(out, r"www\.microsoft\.com +120 ms   <- now\n"); self.assertIn("no HTTP/2", out); self.assertIn("no answer", out); self.assertRegex(out, r"www\.icloud\.com +Apple: blocked more and more\n"); self.assertIn("no X25519 key exchange", out)
        self.assertLess(out.index("www.apple.com"), out.index("www.microsoft.com")); self.assertLess(out.index("www.microsoft.com"), out.index("www.cisco.com"))
        self.assertIn("use one: vpn-sync reality tokyo site HOST", out)
        rc, out = self.run_cli("reality", "tokyo", "sites", "www.apple.com", "www.sony.com"); self.assertEqual(rc, 0, out)
        self.assertIn("vpn-reality sites www.apple.com www.sony.com", "\n".join(self.log("ssh")))
        rc, out, err = self.run_cli("reality", "tokyo", "sites", "--json", split=True); self.assertEqual(rc, 0, err)
        j = json.loads(out); self.assertEqual((j["name"], j["current"]), ("tokyo", "www.microsoft.com"))
        self.assertEqual(j["sites"][0], {"host": "www.apple.com", "ok": True, "ms": 41, "why": None, "current": False})
        self.assertEqual(j["sites"][1]["current"], True); self.assertEqual(j["sites"][2], {"host": "www.cisco.com", "ok": False, "ms": 80, "why": "h2", "current": False})
        self.assertEqual(j["sites"][3], {"host": "www.google.com", "ok": False, "ms": None, "why": "noanswer", "current": False})
        # (a server that has no Reality has no current site)
        self.ssh([["test -x|grep -q", 0, ""], ["vpn-reality sites", 0, "SITE\twww.apple.com\tok\t41\t-\n"]])
        rc, out, err = self.run_cli("reality", "tokyo", "sites", "--json", split=True); self.assertEqual((rc, json.loads(out)["current"]), (0, None), err)
        self.assertNotIn("<- now", self.run_cli("reality", "tokyo", "sites")[1])

    def test_sites_wrong(self):
        self.ssh([["grep -q", 1, ""], ["test -x", 0, ""]])
        rc, out = self.run_cli("reality", "tokyo", "sites"); self.assertNotEqual(rc, 0); self.assertIn("too old", out)
        self.put(self.fake + "/ssh.log", "")
        for bad in (("sites", "a b"), ("sites", "x;id.com"), ("sites", "localhost"), ("status", "--json"), ("site", "www.apple.com", "--json"), ("sites", "--json", "x;y.com")):
            self.assertNotEqual(self.run_cli("reality", "tokyo", *bad)[0], 0, bad)
        self.assertEqual(self.log("ssh"), [])

    def hop(self, was="", rc=0):
        self.put(self.fake + "/aws.log", "")
        self.ssh([["test -x|grep -q", 0, ""], ["vpn-addon hop", rc, "HOP\thysteria2\tx\n"], ["vpn-status", 0, STATUS + (("PORTRANGE\thysteria2\tudp\t%s\t%s\n" % tuple(was.split("-"))) if was else "")],
                  *self.profiles({"tv": "1"})])

    def test_counting_the_sing_box_add_ons(self):
        """addon count on|off|status: what the server says, passed on; refused on older tools, and nothing else is taken."""
        status = "COUNT\ton\nCOUNTER\tactive\t19300000\nCOUNTED\thysteria2\tyes\t1764000000\t0\t0\n"
        self.ssh([["test -x|grep -q", 0, ""], ["vpn-addon count status", 0, status], ["vpn-addon count on", 0, "each device's data on the sing-box add-ons is counted\n"]])
        rc, out = self.run_cli("addon", "tokyo", "count", "status"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("ok\n" + status), out)
        rc, out = self.run_cli("addon", "tokyo", "count", "on"); self.assertEqual(rc, 0, out); self.assertIn("COUNT=on", out); self.assertIn("is counted", out)
        self.ssh([["test -x|grep -q", 0, ""], ["vpn-addon count off", 1, "vpn-addon: counting is off, but an add-on still has sing-box's API on\n"]])
        rc, out = self.run_cli("addon", "tokyo", "count", "off"); self.assertNotEqual(rc, 0); self.assertIn("counting on tokyo wasn't changed", out); self.assertIn("still has sing-box's API", out)
        self.ssh([["test -x", 0, ""], ["grep -q", 1, ""]])
        rc, out = self.run_cli("addon", "tokyo", "count", "on"); self.assertNotEqual(rc, 0); self.assertIn("too old", out)
        self.put(self.fake + "/ssh.log", "")
        for bad in ((), ("maybe",), ("on", "now"), ("status", "x")):
            rc, out = self.run_cli("addon", "tokyo", "count", *bad); self.assertNotEqual(rc, 0, bad); self.assertIn("usage: vpn-sync addon <server> count", out)
        self.assertEqual(self.log("ssh"), [])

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

    def test_a_stop_leaves_the_firewall_as_it_is(self):
        self.hop("20000-20199")
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 20000, 20199), rule("tcp", 443), rule("tcp", 22)]}, "get-instance": {"instance": {"state": {"name": "stopping"}}}})
        rc, out = self.run_cli("aws", "stop", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual(self.changes(), [])
        self.assertNotIn("PORTS_", out); self.assertFalse(os.path.exists(self.conf + "/tokyo.closed-ports"))
        rc, out = self.run_cli("aws", "stop", "tokyo", "--dry-run"); self.assertEqual(rc, 0, out); self.assertIn("would stop tokyo; the Lightsail firewall stays as it is", out)

    def test_open_all_has_the_range(self):
        self.hop("20000-20199"); self.aws({"get-instance-port-states": OPEN}); self.run_cli("ports", "open", "tokyo"); self.assertIn(("open", "udp", 20000, 20199), self.changes())

    def test_a_start_reopens_what_an_older_stop_closed(self):
        # (a stop from before 1.9.6 closed the VPNs' ports and wrote them down; a start still opens them, a merged range whole)
        self.ssh([["vpn-status", 0, STATUS]])
        self.put(self.conf + "/tokyo.closed-ports", 'hysteria2\t{"fromPort": 8444, "toPort": 8445, "protocol": "udp"}\nopenvpn\t{"fromPort": 443, "toPort": 443, "protocol": "tcp"}\n')
        self.aws({"get-instance-port-states": {"portStates": [rule("udp", 8444), rule("tcp", 443), rule("tcp", 22)]}, "get-instance": {"instance": {"state": {"name": "pending"}}}})
        rc, out = self.run_cli("aws", "start", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.changes(), [("open", "udp", 8444, 8445)]); self.assertIn("PORTS_OPENED=UDP 8444-8445, TCP 443\n", out); self.assertNotIn("PORTS_FAILED", out)
        self.assertFalse(os.path.exists(self.conf + "/tokyo.closed-ports"))

    def test_snapshots_through_the_aws_cli(self):
        self.aws({"get-instance-snapshots": {"instanceSnapshots": [
            {"name": "vpnsync-tokyo-20260101-000000-ports", "fromInstanceName": "tokyo", "state": "available", "createdAt": "2026-01-01T00:00:00+00:00", "sizeInGb": 20},
            {"name": "vpnsync-tokyo-20260201-000000-install", "fromInstanceName": "tokyo", "state": "available", "createdAt": "2026-02-01T00:00:00+00:00", "sizeInGb": 20}]}})
        rc, out = self.run_cli("aws", "snapshots", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([l.split("\t")[1][-7:] for l in out.splitlines() if l.startswith("SNAPSHOT")], ["install", "0-ports"], out)

    SNAPS = {"instanceSnapshots": [
        {"name": "vpnsync-tokyo-20260101-000000-ports", "fromInstanceName": "tokyo", "state": "available", "createdAt": "2026-01-01T00:00:00+00:00", "sizeInGb": 20},
        {"name": "vpnsync-tokyo-20260201-000000-install", "fromInstanceName": "tokyo", "state": "available", "createdAt": "2026-02-01T00:00:00+00:00", "sizeInGb": 20},
        {"name": "by-hand", "fromInstanceName": "tokyo", "state": "available", "createdAt": "2026-03-01T00:00:00+00:00", "sizeInGb": 20}]}

    def lightsail_there(self, static=True, **more):
        """tokyo at Lightsail, with VPN Sync's static IP and two snapshots of its own; nothing asked of it yet"""
        self.server("tokyo", region="ap-northeast-1"); self.put(self.fake + "/aws.log", "")
        for f in os.listdir(self.fake):
            if f.startswith("seq-"): os.remove(self.fake + "/" + f)
        self.aws(dict({"get-instance": {"instance": {"state": {"name": "running"}, "publicIpAddress": "203.0.113.1", "isStaticIp": static}},
                       "get-static-ip": {"staticIp": {"name": "vpnsync-tokyo", "ipAddress": "203.0.113.1", "attachedTo": "tokyo", "isAttached": True}},
                       "get-instance-snapshots": self.SNAPS}, **more))

    def did(self, *subs):
        return [l.split(" ", 1)[0] for l in self.log("aws") if l.split(" ", 1)[0] in subs]

    def test_delete_says_what_goes_and_deletes_nothing_without_the_name(self):
        self.lightsail_there()
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--dry-run"); self.assertEqual(rc, 0, out)
        for line in ("PROVIDER=lightsail", "REMOTE_NAME=tokyo", "IP=203.0.113.1", "STATE=running", "STATIC_IP=vpnsync-tokyo", "SNAPSHOTS=2"): self.assertIn(line + "\n", out)
        self.assertIn("nothing was deleted (--dry-run)", out); self.assertNotIn("LOCAL_IP=", out)
        for args in ((), ("--confirm", "Tokyo"), ("--confirm", "osaka"), ("--yes",), ("--confirm",), ("--snapshots", "--confirm", "")):
            rc, out = self.run_cli("cloud", "delete", "tokyo", *args); self.assertEqual(rc, 1, out)
        # (--yes, which answers a shared firewall's question, is no yes to this)
        self.assertIn("add --confirm tokyo", self.run_cli("cloud", "delete", "tokyo", "--yes")[1]); self.assertEqual(self.run_cli("aws", "delete", "tokyo", "--yes")[0], 1)
        self.assertEqual(self.did("delete-instance", "release-static-ip", "delete-instance-snapshot"), []); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))

    def test_delete_takes_the_instance_its_static_ip_and_this_macs_entry(self):
        self.lightsail_there()
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.did("delete-instance", "release-static-ip", "delete-instance-snapshot"), ["delete-instance", "release-static-ip"])
        self.assertIn('delete-instance {"forceDeleteAddOns": true, "instanceName": "tokyo"}', self.log("aws")); self.assertIn('release-static-ip {"staticIpName": "vpnsync-tokyo"}', self.log("aws"))
        self.assertIn("DELETED=yes\n", out); self.assertIn("SNAPSHOTS_LEFT=2\n", out); self.assertNotIn("STATIC_IP_LEFT", out)
        self.assertIn("removed server tokyo from this Mac (its Desktop folder is untouched)", out)
        self.assertFalse(os.path.exists(self.conf + "/tokyo.conf")); self.assertFalse(os.path.exists(self.conf + "/keys/tokyo.pem"))
        # with --snapshots: VPN Sync's own, never one made by hand, and only once the instance is gone
        self.lightsail_there(static=False)
        rc, out = self.run_cli("aws", "delete", "tokyo", "--snapshots", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        log = self.log("aws"); gone = [l for l in log if l.startswith("delete-instance-snapshot")]
        self.assertEqual(sorted(gone), ['delete-instance-snapshot {"instanceSnapshotName": "vpnsync-tokyo-20260101-000000-ports"}', 'delete-instance-snapshot {"instanceSnapshotName": "vpnsync-tokyo-20260201-000000-install"}'])
        self.assertLess(log.index('delete-instance {"forceDeleteAddOns": true, "instanceName": "tokyo"}'), log.index(gone[0]))
        self.assertEqual(self.did("release-static-ip"), []); self.assertNotIn("_LEFT", out); self.assertNotIn("STATIC_IP", out)

    def test_a_key_that_may_not_delete_changes_nothing(self):
        self.lightsail_there(**{"delete-instance": {"fail": "An error occurred (AccessDeniedException) when calling the DeleteInstance operation: User: arn:aws:iam::1:user/x is not authorized to perform: lightsail:DeleteInstance"}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--snapshots", "--confirm", "tokyo"); self.assertEqual(rc, 1, out)
        self.assertIn("DENIED=delete\n", out); self.assertIn("lightsail:DeleteInstance and lightsail:ReleaseStaticIp", out); self.assertIn("vpn-sync aws policy --delete", out)
        self.assertEqual(self.did("release-static-ip", "delete-instance-snapshot"), []); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))
        rc, out = self.run_cli("aws", "policy", "--delete"); self.assertEqual(rc, 0, out)
        self.assertLessEqual({"lightsail:DeleteInstance", "lightsail:ReleaseStaticIp", "lightsail:GetStaticIps"}, set(json.loads(out)["Statement"][0]["Action"]))
        rc, usual = self.run_cli("aws", "policy"); self.assertEqual(rc, 0, usual)
        self.assertFalse({"lightsail:DeleteInstance", "lightsail:ReleaseStaticIp", "lightsail:GetStaticIps"} & set(json.loads(usual)["Statement"][0]["Action"]))
        self.assertEqual(self.run_cli("cloud", "policy", "lightsail", "--delete")[1], out); self.assertEqual(self.run_cli("cloud", "policy", "lightsail")[1], usual)
        # another failure: it isn't said to be gone, and this Mac keeps it
        self.lightsail_there(**{"delete-instance": {"fail": "Could not connect to the endpoint URL"}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out)
        self.assertIn("wasn't deleted, as far as Lightsail shows: it still has tokyo after the request (Could not connect", out); self.assertIn("its static IP stays and is billed", out)
        self.assertNotIn("DENIED", out); self.assertNotIn("DELETED", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf")); self.assertEqual(self.did("release-static-ip"), [])

    def test_a_delete_whose_answer_was_lost_is_checked_with_lightsail(self):
        lost = {"fail": "Could not connect to the endpoint URL"}; there = {"instance": {"state": {"name": "running"}, "publicIpAddress": "203.0.113.1", "isStaticIp": True}}
        # gone afterwards: the request did arrive, so its static IP is released and this Mac's entry goes
        self.lightsail_there(**{"delete-instance": lost, "get-instance": [there, {"fail": "An error occurred (NotFoundException) when calling the GetInstance operation: The Instance does not exist: tokyo"}]})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("DELETED=yes\n", out); self.assertEqual(self.did("delete-instance", "release-static-ip"), ["delete-instance", "release-static-ip"]); self.assertFalse(os.path.exists(self.conf + "/tokyo.conf"))
        # and Lightsail can't be asked either: neither "deleted" nor "nothing was deleted" is said, and this Mac keeps it
        self.lightsail_there(**{"delete-instance": lost, "get-instance": [there, lost]})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out)
        self.assertIn("DELETED=unknown\n", out); self.assertIn("it isn't known whether tokyo was deleted", out); self.assertIn("its static IP stays and is billed", out)
        self.assertNotIn("nothing was deleted", out); self.assertNotIn("DELETED=yes", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf")); self.assertEqual(self.did("release-static-ip"), [])

    def test_delete_goes_by_the_name_as_its_file_has_it_and_refuses_a_second_entry_of_the_same_server(self):
        self.lightsail_there(); self.server("osaka", extra="JUMP=tokyo\n")
        # (a disk that takes Tokyo for tokyo would read tokyo's settings, and miss that osaka connects through tokyo)
        rc, out = self.run_cli("cloud", "delete", "Tokyo", "--confirm", "Tokyo"); self.assertEqual(rc, 1, out); self.assertIn("no server named 'Tokyo'", out)
        os.remove(self.conf + "/osaka.conf")
        self.server("kyoto", region="ap-northeast-1")
        self.put(self.conf + "/kyoto.conf", self.get(self.conf + "/kyoto.conf").replace("LIGHTSAIL_INSTANCE=kyoto", "LIGHTSAIL_INSTANCE=tokyo"))
        for args in (("--dry-run",), ("--confirm", "tokyo")):
            rc, out = self.run_cli("cloud", "delete", "tokyo", *args); self.assertEqual(rc, 1, out); self.assertIn("kyoto is the same Lightsail instance on this Mac", out)
        self.assertEqual(self.did("delete-instance"), [])

    def test_a_static_ip_that_stays_is_said(self):
        self.lightsail_there(**{"release-static-ip": {"fail": "An error occurred (AccessDeniedException): not authorized to perform: lightsail:ReleaseStaticIp"}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
        self.assertIn("STATIC_IP_LEFT=vpnsync-tokyo\n", out); self.assertEqual(self.did("release-static-ip"), ["release-static-ip"]); self.assertFalse(os.path.exists(self.conf + "/tokyo.conf"))
        # one of another name is found in the list, and asked for again while Lightsail still has it attached
        self.lightsail_there(**{"get-static-ip": {"fail": "An error occurred (NotFoundException): The StaticIp does not exist: vpnsync-tokyo"},
                                "get-static-ips": {"staticIps": [{"name": "other", "attachedTo": "osaka"}, {"name": "StaticIp-1", "attachedTo": "tokyo", "isAttached": True}]},
                                "release-static-ip": [{"fail": "still attached"}, {"operations": []}]})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
        self.assertIn("STATIC_IP=StaticIp-1\n", out); self.assertIn("released its static IP StaticIp-1", out); self.assertEqual(self.did("release-static-ip"), ["release-static-ip"] * 2)
        self.assertNotIn("STATIC_IP_LEFT", out)
        # and one whose name this key may not look up: said before, and after
        self.lightsail_there(**{"get-static-ip": {"fail": "NotFoundException"}, "get-static-ips": {"fail": "AccessDeniedException"}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("STATIC_IP=unnamed\n", out); self.assertIn("STATIC_IP_LEFT=unnamed\n", out); self.assertEqual(self.did("release-static-ip"), [])

    def test_delete_refuses_a_server_others_connect_through_and_one_with_no_cloud(self):
        self.lightsail_there(); self.server("osaka", extra="JUMP=tokyo\nPRIVATE_IP=10.0.0.9\n")
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("osaka connects through tokyo", out)
        rc, out = self.run_cli("cloud", "delete", "osaka", "--confirm", "osaka"); self.assertEqual(rc, 1, out); self.assertIn("has no cloud set", out)
        self.assertEqual(self.did("delete-instance"), []); self.assertEqual(self.log("aws"), [])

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


VID = "0f3b5c1e-2a4d-4e6f-8a9b-1c2d3e4f5a6b"
GID = "5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c"       # a Vultr firewall group's
TOKENS = {"hetzner": "hz" + "A1b2" * 15, "digitalocean": "dop_v1_" + "c3d4" * 16, "vultr": "V7W8X9Y0" * 4 + "ABCD"}


def hz(status="running", ip="203.0.113.7", fws=(), **more):
    """a Hetzner server, as GET /servers/{id} has it"""
    return {"server": dict({"id": 42, "name": "tokyo-1", "status": status, "public_net": {"ipv4": {"ip": ip}, "firewalls": [{"id": f, "status": "applied"} for f in fws]},
                            "location": {"name": "nbg1"}}, **more)}


def hzrule(proto, port, desc=None):
    return {"direction": "in", "protocol": proto, "port": str(port), "source_ips": ["0.0.0.0/0", "::/0"], "destination_ips": [], "description": desc}


def hzfw(rules, servers=(42,), fid=7, selector=None):
    applied = [{"type": "server", "server": {"id": s}} for s in servers]
    if selector: applied.append({"type": "label_selector", "label_selector": {"selector": selector[0]}, "applied_to_resources": [{"type": "server", "server": {"id": s}} for s in selector[1]]})
    return {"firewall": {"id": fid, "name": "fw-%d" % fid, "rules": rules, "applied_to": applied}}


def do(status="active", ip="203.0.113.7", tags=()):
    return {"droplet": {"id": 42, "name": "tokyo-1", "status": status, "tags": list(tags), "region": {"slug": "sgp1"},
                        "networks": {"v4": [{"ip_address": "10.130.0.2", "type": "private"}, {"ip_address": ip, "type": "public"}]}}}


def vu(power="running", status="active", ip="203.0.113.7", group="", **more):
    return {"instance": dict({"id": VID, "label": "tokyo-1", "main_ip": ip, "status": status, "power_status": power, "server_status": "ok", "region": "nrt",
                              "firewall_group_id": group, "allowed_bandwidth": 2000}, **more)}


def page(key, items, nxt=None, provider="hetzner"):
    """one page of a list, with what says whether there's another"""
    if provider == "hetzner": return {key: items, "meta": {"pagination": {"page": 1, "next_page": nxt}}}
    if provider == "digitalocean": return {key: items, "links": {"pages": {"next": "https://api.digitalocean.com/v2/x?page=%s&per_page=200" % nxt} if nxt else {}}, "meta": {"total": len(items)}}
    return {key: items, "meta": {"total": len(items), "links": {"next": nxt or "", "prev": ""}}}


class PocketID(CLI_):
    """The Pocket ID add-on: Let's Encrypt's terms, and TCP 80 in the provider's firewall."""
    changes = Firewall.changes

    def setUp(self):
        super().setUp()
        self.server("tokyo", region="ap-northeast-1")

    TERMS = "this makes a Let's Encrypt account and accepts its terms (https://letsencrypt.org/repository/): add --accept-tos"
    HAS = "ADDON\tpocketid\tservice\tactive\tcatalog\tPocket ID\ttcp 8449 tcp 80\n"
    PORTS = STATUS + "PORT\tpocketid\ttcp\t8449\nPORT\tpocketid\ttcp\t80\n"
    PORTS_SUBS = STATUS + "PORT\tpocketid\ttcp\t8449\n"
    TOKEN = "AbC123secretTOKEN"

    def rules(self, *more, subs="off", has="", status=None):
        self.ssh(list(more) + [["vpn-addon list", 0, has], ["vpn-sub status", 0, "SUB\t%s\n" % ("off" if subs == "off" else "on\t8446\t203.0.113.1\t9")],
                               ["vpn-status", 0, status or (self.PORTS if subs == "off" else self.PORTS_SUBS)]])

    def open_at_provider(self, *ports):
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", p) for p in ports]}})

    def record(self, name="pocketid-ports"):
        p = self.conf + "/tokyo." + name
        return self.get(p).split() if os.path.exists(p) else None

    def install(self, *more, rc=0):
        got, out = self.run_cli("addon", "tokyo", "install", "pocketid", "--no-snapshot", *more)
        self.assertEqual(got, rc, out)
        return out

    def ran(self, what):
        return [json.loads(l)[2] for l in self.log("ssh") if what in json.loads(l)[2]]

    def order(self):
        out = []
        for l in self.log("order"):
            if l.startswith("aws "):
                _, sub, body = l.split(" ", 2)
                if sub.endswith("public-ports"): out.append("%s %d" % (sub.split("-")[0], json.loads(body)["portInfo"]["fromPort"]))
            elif "vpn-addon install" in l: out.append("install")
            elif "vpn-backup restore" in l: out.append("restore")
        return out

    def test_without_the_terms_nothing_changes(self):
        self.open_at_provider(); self.rules()
        rc, out = self.run_cli("addon", "tokyo", "install", "pocketid"); self.assertEqual(rc, 1, out)
        self.assertIn(self.TERMS, out); self.assertEqual(self.ran("vpn-addon install"), []); self.assertEqual(self.changes(), [])
        self.assertEqual([l for l in self.log("aws") if "snapshot" in l], [])

    def test_port_80_is_open_before_the_install(self):
        self.open_at_provider(); self.rules()
        out = self.install("--accept-tos", "--port", "8449")
        self.assertEqual(self.ran("vpn-addon install"), ["/usr/local/sbin/vpn-addon install pocketid --port 8449 --accept-tos"])
        self.assertEqual(self.order()[:2], ["open 80", "install"], out); self.assertIn("open 8449", self.order()[2:])
        self.assertEqual(self.record(), ["80"]); self.assertIn("INSTALLED=pocketid", out)
        self.assertIn("vpn-sync addon tokyo info pocketid", out)

    def test_port_80_that_was_open_before_isnt_called_its_own(self):
        self.open_at_provider(80); self.rules(); self.install("--accept-tos")
        self.assertEqual(self.record(), [])

    def test_a_failed_install_leaves_nothing_open(self):
        self.open_at_provider(); self.rules(["vpn-addon install", 1, "Pocket ID needs dynamic DNS\n"])
        # (the firewall as it is after the opening, for the closing)
        self.aws({"get-instance-port-states": [OPEN, OPEN, {"portStates": [rule("tcp", 80)]}]})
        out = self.install("--accept-tos", rc=1)
        self.assertEqual(self.order(), ["open 80", "install", "close 80"], out); self.assertIsNone(self.record())
        self.assertIn("pocketid wasn't installed on tokyo", out)

    def test_a_failed_install_leaves_what_was_open(self):
        self.open_at_provider(80); self.rules(["vpn-addon install", 1, "no\n"])
        self.install("--accept-tos", rc=1); self.assertEqual(self.changes(), [])

    def test_a_lost_install_keeps_port_80_and_knows_whose(self):
        self.open_at_provider(); self.rules(["vpn-addon install", 255, ""])
        out = self.install("--accept-tos", rc=1); self.assertIn("lost the connection", out)
        self.assertEqual(self.changes(), [("open", "tcp", 80, 80)]); self.assertEqual(self.record(), ["80"])
        # tried again, and it fails: the 80 of the lost try goes too
        self.open_at_provider(80); self.rules(["vpn-addon install", 1, "no\n"]); self.install("--accept-tos", rc=1)
        self.assertEqual(self.changes()[-1], ("close", "tcp", 80, 80)); self.assertIsNone(self.record())

    def test_with_subscriptions_on_no_terms_and_no_80(self):
        self.open_at_provider(80); self.rules(subs="on"); out = self.install()
        self.assertEqual(self.ran("vpn-addon install"), ["/usr/local/sbin/vpn-addon install pocketid"])
        self.assertEqual(self.changes(), [("open", "tcp", 443, 443), ("open", "udp", 51820, 51820), ("open", "udp", 8444, 8444), ("open", "udp", 8445, 8445), ("open", "tcp", 8449, 8449)], out)
        self.assertIsNone(self.record())

    def test_installed_already_asks_nothing(self):
        self.open_at_provider(); self.rules(has=self.HAS); self.install()

    def test_without_dynamic_dns_nothing_is_touched(self):
        self.open_at_provider(); self.rules(["vpn-ddns status", 0, "DDNS\toff\n"])
        rc, out = self.run_cli("addon", "tokyo", "install", "pocketid", "--accept-tos"); self.assertEqual(rc, 1, out)
        self.assertIn("Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one", out)
        self.assertEqual(self.log("aws"), []); self.assertEqual(self.ran("vpn-addon install"), [])

    WARNING = "Pocket ID is on tokyo.duckdns.org. Its passkeys stop working when that name no longer leads to this server: everyone needs a new one."

    def test_dynamic_dns_says_what_it_does_to_pocket_id(self):
        conf = ["addons/pocketid/conf", 0, "tokyo.duckdns.org\n"]
        for args, said in ((("off",), True), (("duckdns", "other"), True), (("cloudflare", "vpn.example.com"), True), (("duckdns", "Tokyo"), False),
                           (("duckdns", "tokyo.duckdns.org"), False), (("status",), False)):
            # (the server refuses, so nothing else runs; the line is said before it's asked)
            self.rules(conf, ["vpn-ddns off", 1, "no\n"], ["vpn-ddns set", 1, "no\n"], ["vpn-ddns status", 0, "DDNS\toff\n"], has=self.HAS)
            rc, out = self.run_cli("ddns", "tokyo", *args, stdin="token\n"); self.assertEqual(self.WARNING in out, said, (args, out))
        self.rules(conf, ["vpn-ddns off", 1, "no\n"]); self.assertNotIn("Pocket ID", self.run_cli("ddns", "tokyo", "off")[1])
        # it can't be asked: the command goes on as before
        self.rules(["vpn-addon list", 255, ""], ["vpn-ddns off", 1, "no\n"])
        rc, out = self.run_cli("ddns", "tokyo", "off"); self.assertIn("dynamic DNS on tokyo is as it was", out); self.assertNotIn("Pocket ID", out)

    def test_its_name_is_read_without_making_a_sign_in_link(self):
        self.rules(["addons/pocketid/conf", 0, "tokyo.duckdns.org\n"], has=self.HAS)
        rc, out = self.run_cli("addon", "tokyo", "domain", "pocketid"); self.assertEqual(rc, 0, out)
        self.assertIn("NAME=tokyo.duckdns.org\n", out); self.assertEqual(self.ran("vpn-addon info"), [])
        self.rules(); rc, out = self.run_cli("addon", "tokyo", "domain", "pocketid"); self.assertEqual(rc, 0, out); self.assertNotIn("NAME=", out)

    def test_tools_that_dont_know_it(self):
        self.open_at_provider(); self.rules(["test -f", 1, ""])
        out = self.install("--accept-tos", rc=1); self.assertIn("server tools are too old", out); self.assertEqual(self.changes(), [])

    def test_without_a_key_for_the_provider_nothing_is_noted_about_80(self):
        os.remove(self.conf + "/tokyo.conf"); self.server("tokyo", extra="PROVIDER=hetzner\nPROVIDER_ID=42\n"); self.rules()
        out = self.install("--accept-tos"); self.assertIn("allow TCP 80 in tokyo's provider firewall first", out); self.assertIsNone(self.record())

    def test_a_server_without_a_cloud_is_told_what_to_allow(self):
        self.server("osaka", host="203.0.113.2"); self.rules()
        rc, out = self.run_cli("addon", "osaka", "install", "pocketid", "--accept-tos"); self.assertEqual(rc, 0, out)
        self.assertIn("allow TCP 80 in osaka's provider firewall first (Pocket ID's certificate needs it)", out)

    def test_other_add_ons_dont_get_the_terms(self):
        self.open_at_provider(); self.rules()
        rc, out = self.run_cli("addon", "tokyo", "install", "tuic", "--no-snapshot", "--accept-tos"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.ran("vpn-addon install"), ["/usr/local/sbin/vpn-addon install tuic"]); self.assertEqual(self.ran("vpn-sub status"), [])

    # ---- subscriptions off and on

    def subs_off(self, has):
        self.open_at_provider(80, 8446); self.put(self.conf + "/tokyo.sub-ports", " 80 8446\n")
        self.ssh([["vpn-sub status", 0, "SUB\ton\t8446\t203.0.113.1\t9\n"], ["vpn-addon list", 0, has]])
        rc, out = self.run_cli("sub", "tokyo", "off"); self.assertEqual(rc, 0, out)
        return out

    def test_sub_off_keeps_80_for_pocket_id(self):
        out = self.subs_off(self.HAS)
        self.assertEqual(self.changes(), [("close", "tcp", 8446, 8446)], out)
        self.assertIn("TCP 80 stays open (Pocket ID's certificate needs it)", out); self.assertNotIn("close TCP 80", out)
        self.assertEqual(self.record(), ["80"])

    def test_sub_off_without_pocket_id_closes_80(self):
        self.subs_off("")
        self.assertEqual(self.changes(), [("close", "tcp", 80, 80), ("close", "tcp", 8446, 8446)]); self.assertIsNone(self.record())

    def test_sub_off_that_cant_tell_changes_nothing(self):
        self.open_at_provider(80); self.rules(["vpn-addon list", 255, ""], subs="on")
        rc, out = self.run_cli("sub", "tokyo", "off"); self.assertNotEqual(rc, 0, out)
        self.assertEqual(self.ran("vpn-sub disable"), []); self.assertEqual(self.changes(), [])

    def test_sub_off_closes_the_80_of_a_pocket_id_another_mac_removed(self):
        # (this Mac's record still says it opened 80 for Pocket ID; the server says there's none)
        self.put(self.conf + "/tokyo.pocketid-ports", "80\n"); self.open_at_provider(80, 8446); self.put(self.conf + "/tokyo.sub-ports", " 8446\n")
        self.ssh([["vpn-sub status", 0, "SUB\ton\t8446\t203.0.113.1\t9\n"], ["vpn-addon list", 0, ""]])
        rc, out = self.run_cli("sub", "tokyo", "off"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.closed(), [80, 8446], out); self.assertIsNone(self.record())

    def test_sub_off_leaves_an_80_that_was_there_before_the_removed_pocket_id(self):
        self.put(self.conf + "/tokyo.pocketid-ports", "\n"); self.open_at_provider(80, 8446); self.put(self.conf + "/tokyo.sub-ports", " 8446\n")
        self.ssh([["vpn-sub status", 0, "SUB\ton\t8446\t203.0.113.1\t9\n"], ["vpn-addon list", 0, ""]])
        rc, out = self.run_cli("sub", "tokyo", "off"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.closed(), [8446], out); self.assertIsNone(self.record())

    def test_taking_vpn_sync_off_closes_the_80_of_a_pocket_id_another_mac_removed(self):
        self.put(self.conf + "/tokyo.pocketid-ports", "80\n"); self.open_at_provider(80, 8446); self.put(self.conf + "/tokyo.sub-ports", " 8446\n")
        self.ssh([["vpn-uninstall --dry-run", 0, "What goes:\n"], ["vpn-status", 0, STATUS], ["vpn-uninstall", 0, "gone\n"]])
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.closed(), [80, 8446], out); self.assertIsNone(self.record())

    # ---- removing

    def uninstall(self, record, subs="off", sub_record=None):
        self.open_at_provider(80, 8449)
        if record is not None: self.put(self.conf + "/tokyo.pocketid-ports", record + "\n")
        if sub_record is not None: self.put(self.conf + "/tokyo.sub-ports", sub_record + "\n")
        self.rules(subs=subs, has=self.HAS)
        rc, out = self.run_cli("addon", "tokyo", "uninstall", "pocketid"); self.assertEqual(rc, 0, out)
        self.assertIsNone(self.record()); self.assertIn("REMOVED=pocketid", out)
        return out

    def closed(self):
        return sorted(c[2] for c in self.changes() if c[0] == "close")

    def test_removing_it_closes_the_80_it_opened(self):
        self.uninstall("80"); self.assertEqual(self.closed(), [80, 8449])

    def test_removing_it_leaves_an_80_that_was_there(self):
        out = self.uninstall(""); self.assertEqual(self.closed(), [8449]); self.assertIn("it was allowed before Pocket ID was installed", out)

    def test_removing_one_set_up_elsewhere_says_about_80(self):
        out = self.uninstall(None); self.assertEqual(self.closed(), [8449]); self.assertIn("close TCP 80 on the instance's Networking tab if nothing else uses it", out)

    def test_removing_it_with_subscriptions_on_hands_80_to_them(self):
        self.uninstall("80", subs="on", sub_record=" 8446")
        self.assertEqual(self.closed(), [8449]); self.assertEqual(self.record("sub-ports"), ["8446", "80"])

    def server_uninstall(self, *more):
        self.open_at_provider(80, 8446); self.put(self.conf + "/tokyo.sub-ports", " 80 8446\n")
        self.ssh([["vpn-uninstall --dry-run", 0, "What goes:\n"], ["vpn-status", 0, self.PORTS_SUBS], ["vpn-uninstall", 0, "gone\n"]])
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes", *more); self.assertEqual(rc, 0, out)
        return out

    def test_taking_vpn_sync_off_keeps_80_for_the_pocket_id_that_stays(self):
        out = self.server_uninstall(); self.assertEqual(self.closed(), [8446], out); self.assertEqual(self.record(), ["80"])
        self.put(self.fake + "/aws.log", "")
        self.server_uninstall("--with-addons"); self.assertEqual(self.closed(), [80, 8446]); self.assertIsNone(self.record())

    # (with add-ons whose ports the command opened: a service, a VPN that hops, and one more)
    ADDONS = ("ADDON\tpocketid\tservice\tPocket ID\nADDON\thysteria2\tvpn\tHysteria2\nADDON\ttuic\tvpn\tTUIC v5\n"
              "PORT\tpocketid\ttcp\t9449\nPORTRANGE\thysteria2\tudp\t20000\t20199\n")

    def take_off(self, *more, rc=0, uninstall=(0, "gone\n")):
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 443), rule("tcp", 9449), rule("udp", 51820), rule("udp", 8444), rule("udp", 8445), rule("udp", 20000, 20199)]}})
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, "What goes:\n"], ["vpn-status", 0, STATUS + self.ADDONS], ["vpn-uninstall", uninstall[0], uninstall[1]]])
        got, out = self.run_cli("server", "uninstall", "tokyo", "--yes", *more); self.assertEqual(got, rc, out)
        return out

    def test_taking_the_add_ons_off_closes_their_ports(self):
        out = self.take_off("--with-addons")
        self.assertEqual(self.closed(), [8444, 8445, 9449, 20000], out)

    def test_add_ons_that_stay_keep_their_ports(self):
        self.take_off(); self.assertEqual(self.closed(), [])

    def test_taking_the_add_ons_off_leaves_an_80_that_was_there(self):
        self.put(self.conf + "/tokyo.pocketid-ports", "\n"); self.ADDONS += "PORT\tpocketid\ttcp\t80\n"
        out = self.take_off("--with-addons"); self.assertNotIn(80, self.closed())
        self.assertIn("TCP 80 stays open: it was allowed before Pocket ID was installed", out)

    def test_add_ons_that_may_be_gone_have_their_ports_said(self):
        for uninstall in ((255, ""), (70, "still partly here\n")):
            out = self.take_off("--with-addons", rc=1 if uninstall[0] == 255 else 70, uninstall=uninstall)
            self.assertEqual(self.closed(), [], out)
            self.assertIn("if the add-ons are gone, close these in the Lightsail firewall yourself: UDP 8444, UDP 8445, TCP 9449, UDP 20000-20199", out)

    def test_a_shared_firewall_keeps_the_add_ons_ports_and_says_so(self):
        self.server("osaka", extra="PROVIDER=hetzner\nPROVIDER_ID=42\n")
        self.put(self.fake + "/keychain-vpn-sync-hetzner", TOKENS["hetzner"])
        self.put(self.fake + "/cloud.json", json.dumps({"GET /servers/42": hz(fws=(7,)), "GET /servers": page("servers", []), "GET /servers?per_page=50&page=1": page("servers", [hz()["server"]]),
                                                        "GET /firewalls/7": hzfw([hzrule("tcp", 22), hzrule("tcp", 9449, "VPN Sync: Pocket ID")], servers=(42, 43))}))
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, "What goes:\n"], ["vpn-status", 0, STATUS + self.ADDONS], ["vpn-uninstall", 0, "gone\n"]])
        rc, out = self.run_cli("server", "uninstall", "osaka", "--yes", "--with-addons"); self.assertEqual(rc, 0, out)
        self.assertIn("FIREWALL_SHARED=7\t", out)
        self.assertIn("Hetzner firewall: TCP 9449 left open (close it in the Hetzner console if nothing else needs it)", out)

    # ---- update, info, restore, completion, menus

    def test_update_apply(self):
        self.ssh([["vpn-update apply", 0, "UPDATED\tpocketid\t1\t2\n"]])
        rc, out = self.run_cli("update", "tokyo", "apply", "pocketid"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.ran("vpn-update apply"), ["/usr/local/sbin/vpn-update apply pocketid"]); self.assertIn("UPDATED\tpocketid", out)

    def test_the_sign_in_link_is_shown_and_written_nowhere(self):
        link = "https://me.duckdns.org:8449/lc/" + self.TOKEN
        self.ssh([["vpn-addon info", 0, "PANEL=https://me.duckdns.org:8449\nSIGNIN=%s\nNOTE=Add a passkey.\n" % link]])
        t = Term(self, args=("addon", "tokyo", "info", "pocketid"))
        try: shown = t.expect("NOTE=Add a passkey.")
        finally: t.close()
        self.assertIn("  one-time sign-in link, a secret (whoever opens it is signed in as the admin):\nSIGNIN=%s\n" % link, shown)
        self.assertIn("vpn-sync addon tokyo info pocketid", self.get(self.conf + "/history.log"))
        for top, _, files in os.walk(self.home):
            for f in files:
                with open(os.path.join(top, f), "rb") as h: self.assertNotIn(self.TOKEN.encode(), h.read(), f)

    def restore(self, installed):
        pw = "correct horse battery"
        d = tempfile.mkdtemp(dir=self.tmp.name)
        self.put(d + "/manifest", "format 2\nendpoint 203.0.113.1\ndns 3\nwireguard 51820 10.7.0\naddon pocketid 8449 me.duckdns.org\n")
        tgz = os.path.join(self.tmp.name, "b.tgz")
        subprocess.run(["tar", "--format", "ustar", "-czf", tgz, "-C", d, "manifest"], check=True, env={"COPYFILE_DISABLE": "1", "PATH": "/usr/bin:/bin"})
        self.ssh([["vpn-backup create", 0, "@" + tgz]]); f = os.path.join(self.home, "b")
        rc, out = self.run_cli("backup", "tokyo", f, stdin=pw + "\n"); self.assertEqual(rc, 0, out)
        b = self.home + "/.local/share/vpn-sync/server"; os.makedirs(b); self.put(b + "/install.sh", "")
        self.aws({"get-instance-port-states": [OPEN, {"portStates": [rule("tcp", 80)]}]})
        self.ssh([["for f in", 0, "checked\n"], ["vpn-backup restore", 0, "RESTORED=tokyo\n"], ["vpn-addon list", 0, self.HAS if installed else ""],
                  ["vpn-sub status", 0, "SUB\toff\n"], *self.profiles({"tv": "1"})])
        self.put(self.fake + "/order.log", "")
        rc, out = self.run_cli("restore", "tokyo", f, "--no-snapshot", stdin=pw + "\n"); self.assertEqual(rc, 0, out)
        return out

    def test_a_restore_opens_80_before_pocket_id_is_installed(self):
        out = self.restore(True); self.assertEqual(self.order()[:2], ["open 80", "restore"], out); self.assertEqual(self.record(), ["80"])
        self.assertNotIn("close 80", self.order())

    def test_a_restore_that_left_pocket_id_out_closes_80_again(self):
        out = self.restore(False); self.assertEqual(self.order()[:3], ["open 80", "restore", "close 80"], out); self.assertIsNone(self.record())

    def test_the_menus_and_completion_have_it(self):
        rc, out = self.run_cli("tui", "--plan"); self.assertEqual(rc, 0, out)
        self.assertIn("vpn-sync update SERVER apply all|xray|sing-box|pocketid", out); self.assertIn("vpn-sync addon SERVER install <ID> [--port N] [--accept-tos]", out)
        rc, out = self.run_cli("completion", "zsh"); self.assertIn("compadd xray sing-box pocketid all", out)
        self.assertIn("$words[5] == pocketid ]]; then compadd -- --port --accept-tos", out)

    def test_a_firewall_of_other_servers_is_asked_about_first(self):
        self.server("osaka", extra="PROVIDER=hetzner\nPROVIDER_ID=42\n")
        self.put(self.fake + "/keychain-vpn-sync-hetzner", TOKENS["hetzner"])
        self.put(self.fake + "/cloud.json", json.dumps({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22)], servers=(42, 43)), "GET /servers": page("servers", [])}))
        self.rules()
        rc, out = self.run_cli("addon", "osaka", "install", "pocketid", "--accept-tos", "--no-snapshot"); self.assertEqual(rc, 3, out)
        self.assertIn("FIREWALL_SHARED=7\t", out); self.assertEqual(self.ran("vpn-addon install"), [])


class Cloud(CLI_):
    """Hetzner, DigitalOcean and Vultr: stand-ins for their APIs (CLOUD), never the real ones"""

    def on(self, provider, pid="42", name="tokyo", token=True, extra=""):
        self.server(name, extra="PROVIDER=%s\nPROVIDER_ID=%s\n%s" % (provider, pid, extra))
        if token: self.put(self.fake + "/keychain-vpn-sync-" + provider, TOKENS[provider])

    def cloud(self, answers):
        self.put(self.fake + "/cloud.json", json.dumps(answers)); self.put(self.fake + "/cloud.log", "")
        for f in os.listdir(self.fake):
            if f.startswith("seq-"): os.remove(self.fake + "/" + f)

    def calls(self, method=None):
        out = [json.loads(l) for l in self.log("cloud")]
        return [c for c in out if method is None or c[0] == method]

    def asked(self):
        return [c[0] + " " + c[1] for c in self.calls()]

    def assertTokenSafe(self, provider, out=""):
        """the token came on stdin, each time; never in curl's arguments, nor in what was printed"""
        self.assertTrue(self.calls()); self.assertEqual({c[3] for c in self.calls()}, {TOKENS[provider]})
        self.assertNotIn(TOKENS[provider], "".join(self.log("curl")) + out)

    # ---- settings

    def test_a_provider_in_the_settings(self):
        rc, out = self.run_cli("server", "add", "tokyo", "--host", "203.0.113.7", "--key", self.key, "--provider", "hetzner", "--provider-id", "42", "--hostkey-line", HOSTKEY % "x")
        self.assertEqual(rc, 0, out); conf = self.get(self.conf + "/tokyo.conf")
        self.assertIn("PROVIDER=hetzner\nPROVIDER_ID=42\n", conf); self.assertNotIn("LIGHTSAIL_REGION", conf)
        self.assertEqual(self.calls(), [])                                          # (no token: nothing asked)
        lst = self.json_of("server", "list")["servers"]; self.assertEqual((lst[0]["provider"], lst[0]["provider_id"]), ("hetzner", "42"))
        # Lightsail instead: the provider goes; and back
        rc, out = self.run_cli("server", "edit", "tokyo", "--region", "ap-northeast-1"); self.assertEqual(rc, 0, out)
        conf = self.get(self.conf + "/tokyo.conf"); self.assertIn("LIGHTSAIL_REGION=ap-northeast-1", conf); self.assertNotIn("PROVIDER", conf)
        self.assertEqual(self.json_of("server", "list")["servers"][0]["provider"], "lightsail")
        rc, out = self.run_cli("server", "edit", "tokyo", "--provider", "vultr", "--provider-id", VID); self.assertEqual(rc, 0, out)
        conf = self.get(self.conf + "/tokyo.conf"); self.assertIn("PROVIDER=vultr\nPROVIDER_ID=%s\n" % VID, conf); self.assertNotIn("LIGHTSAIL_REGION", conf)
        rc, out = self.run_cli("server", "edit", "tokyo", "--provider-id", "1d9a7c3e-0000-4000-8000-000000000001"); self.assertEqual(rc, 0, out)
        self.assertIn("PROVIDER_ID=1d9a7c3e-0000-4000-8000-000000000001", self.get(self.conf + "/tokyo.conf"))
        rc, out = self.run_cli("server", "edit", "tokyo", "--provider", "none"); self.assertEqual(rc, 0, out); self.assertNotIn("PROVIDER", self.get(self.conf + "/tokyo.conf"))
        self.assertIsNone(self.json_of("server", "list")["servers"][0]["provider"])
        before = self.get(self.conf + "/tokyo.conf")
        for bad in (("--provider", "aws", "--provider-id", "1"), ("--provider", "hetzner"), ("--provider", "hetzner", "--provider-id", "x1"),
                    ("--provider", "vultr", "--provider-id", "42"), ("--provider", "digitalocean", "--provider-id", "42", "--region", "ap-northeast-1"),
                    ("--provider-id", "42"), ("--provider", "hetzner", "--provider-id", "1;id")):
            rc, out = self.run_cli("server", "edit", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.get(self.conf + "/tokyo.conf"), before)

    def test_adding_one_looks_it_up_when_a_token_is_there(self):
        self.put(self.fake + "/keychain-vpn-sync-digitalocean", TOKENS["digitalocean"]); self.cloud({"GET /droplets/42": do(ip="203.0.113.9")})
        rc, out = self.run_cli("server", "add", "tokyo", "--host", "203.0.113.7", "--key", self.key, "--provider", "digitalocean", "--provider-id", "42", "--hostkey-line", HOSTKEY % "x")
        self.assertEqual(rc, 0, out); self.assertIn("DigitalOcean droplet 42: tokyo-1, 203.0.113.9, running, in sgp1", out)
        self.assertIn("its address there is 203.0.113.9, and this Mac has 203.0.113.7", out)
        rc, out = self.run_cli("server", "edit", "tokyo", "--provider-id", "43"); self.assertEqual(rc, 0, out); self.assertIn("didn't show its droplet 43", out)  # (kept: it's information)
        self.assertIn("PROVIDER_ID=43", self.get(self.conf + "/tokyo.conf"))

    def test_a_lightsail_file_is_as_it_was(self):
        self.server("tokyo", region="ap-northeast-1"); self.aws({"get-instance": {"instance": {"state": {"name": "running"}, "publicIpAddress": "203.0.113.5", "isStaticIp": True}}})
        rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("\nSTATE=running\nIP=203.0.113.5\nSTATIC_IP=yes\n"), out)
        self.assertEqual([l.split()[0] for l in self.log("aws")], ["get-instance"]); self.assertEqual(self.calls(), [])
        self.assertEqual(self.json_of("server", "list")["servers"][0]["provider"], "lightsail")
        # and one on another cloud isn't Lightsail's
        self.on("hetzner", name="osaka"); rc, out = self.run_cli("aws", "state", "osaka"); self.assertEqual(rc, 1)
        self.assertIn("osaka isn't a Lightsail server: it is on Hetzner (vpn-sync cloud state osaka)", out)
        self.server("plain"); rc, out = self.run_cli("cloud", "state", "plain"); self.assertEqual(rc, 1); self.assertIn("plain has no cloud set", out)

    # ---- tokens

    def test_a_token_goes_to_the_keychain_and_nowhere_else(self):
        tok = TOKENS["hetzner"]; self.cloud({"GET /servers?per_page=1": page("servers", [])})
        rc, out = self.run_cli("cloud", "token", "set", "hetzner", stdin="  %s  \n" % tok); self.assertEqual(rc, 0, out)
        self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-hetzner"), tok); self.assertIn("Hetzner takes it", out)
        self.assertEqual(self.asked(), ["GET /servers?per_page=1"]); self.assertTokenSafe("hetzner", out)
        rc, out = self.run_cli("cloud", "token", "status"); self.assertEqual(rc, 0, out)
        self.assertEqual([l for l in out.splitlines() if l.startswith("TOKEN")], ["TOKEN\tlightsail\taws-cli", "TOKEN\thetzner\tsaved", "TOKEN\tdigitalocean\tnone", "TOKEN\tvultr\tnone", "TOKEN\ttencent\tnone", "TOKEN\talibaba\tnone", "TOKEN\thuawei\tnone"])
        self.assertNotIn(tok, out)
        rc, out = self.run_cli("cloud", "token", "remove", "hetzner"); self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(self.fake + "/keychain-vpn-sync-hetzner"))
        rc, out = self.run_cli("cloud", "token", "remove", "hetzner"); self.assertEqual(rc, 0, out); self.assertIn("no Hetzner token saved", out)
        # one the provider refuses isn't kept; one it can't be asked about is
        self.cloud({"GET /droplets?per_page=1": {"status": 401, "body": {"id": "Unauthorized", "message": "Unable to authenticate you"}}})
        rc, out = self.run_cli("cloud", "token", "set", "digitalocean", stdin=TOKENS["digitalocean"] + "\n"); self.assertEqual(rc, 1, out)
        self.assertIn("DigitalOcean refused the token (Unable to authenticate you)", out); self.assertFalse(os.path.exists(self.fake + "/keychain-vpn-sync-digitalocean"))
        self.cloud({"GET /instances?per_page=1": {"status": 500, "body": {"error": "", "status": 500}}})
        rc, out = self.run_cli("cloud", "token", "set", "vultr", stdin=TOKENS["vultr"]); self.assertEqual(rc, 0, out); self.assertIn("whether it works isn't known yet", out)
        self.assertTokenSafe("vultr", out)
        for bad in (("set", "hetzner"), ("set", "aws"), ("set",), ("remove", "nope"), ("status", "x", "y")):
            rc, out = self.run_cli("cloud", "token", *bad, stdin="short\n"); self.assertNotEqual(rc, 0, bad)
        self.assertFalse(os.path.exists(self.fake + "/keychain-vpn-sync-hetzner"))
        rc, out = self.run_cli("cloud", "token", "set", "hetzner", stdin="has spaces in it, so it isn't a token\n"); self.assertIn("doesn't look like a Hetzner API token", out)

    def test_a_refused_token_leaves_the_saved_one(self):
        """the new token is tried before it is saved, on stdin as a saved one is: a refusal keeps the one that works"""
        old, new = TOKENS["hetzner"], "hz" + "Z9y8" * 15
        self.put(self.fake + "/keychain-vpn-sync-hetzner", old)
        self.cloud({"GET /servers?per_page=1": {"status": 401, "body": {"error": {"code": "unauthorized", "message": "unable to authenticate"}}}})
        rc, out = self.run_cli("cloud", "token", "set", "hetzner", stdin=new + "\n"); self.assertEqual(rc, 1, out)
        self.assertIn("Hetzner refused the token (unable to authenticate)", out); self.assertIn("nothing was saved; the token saved before stays", out)
        self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-hetzner"), old); self.assertEqual([c[3] for c in self.calls()], [new])
        self.assertNotIn(new, "".join(self.log("curl")) + out)
        # Vultr's refusal may be its Access Control: said so, and not saved either
        self.put(self.fake + "/keychain-vpn-sync-vultr", TOKENS["vultr"])
        self.cloud({"GET /instances?per_page=1": {"status": 401, "body": {"error": "Unauthorized IP address: 198.51.100.4", "status": 401}}})
        rc, out = self.run_cli("cloud", "token", "set", "vultr", stdin="V" * 36 + "\n"); self.assertEqual(rc, 1, out)
        self.assertIn("If the key is right, add this computer's public address to its Access Control list", out)
        self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-vultr"), TOKENS["vultr"])
        # taken: saved in its place
        self.cloud({"GET /servers?per_page=1": page("servers", [])})
        rc, out = self.run_cli("cloud", "token", "set", "hetzner", stdin=new + "\n"); self.assertEqual(rc, 0, out); self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-hetzner"), new)

    def test_the_policies(self):
        for p, word in (("hetzner", "Read & Write"), ("digitalocean", "firewall:update"), ("vultr", "Access Control"), ("lightsail", "lightsail:StopInstance")):
            rc, out = self.run_cli("cloud", "policy", p); self.assertEqual(rc, 0, out); self.assertIn(word, out)
        self.assertNotEqual(self.run_cli("cloud", "policy")[0], 0); self.assertNotEqual(self.run_cli("cloud", "policy", "linode")[0], 0)

    # ---- state, address, stop and start

    def test_state_and_address_the_same_way_on_each(self):
        for p, pid, answers, ip in (("hetzner", "42", {"GET /servers/42": hz("off")}, "203.0.113.7"),
                                    ("digitalocean", "42", {"GET /droplets/42": do("new", ip="203.0.113.8")}, "203.0.113.8"),
                                    ("vultr", VID, {"GET /instances/" + VID: vu("stopped", ip="203.0.113.9")}, "203.0.113.9")):
            self.on(p, pid); self.cloud(answers)
            want = {"hetzner": "stopped", "digitalocean": "pending", "vultr": "stopped"}[p]
            rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual((rc, out), (0, "STATE=%s\nIP=%s\nSTATIC_IP=yes\n" % (want, ip)), p)
            rc, out = self.run_cli("cloud", "ip", "tokyo"); self.assertEqual((rc, out), (0, "IP=%s\n" % ip), p)
            self.assertTokenSafe(p, out)
            self.assertEqual({c[0] for c in self.calls()}, {"GET"})
        for status, state in (("running", "running"), ("starting", "pending"), ("initializing", "pending"), ("stopping", "stopping"), ("migrating", "migrating")):
            self.on("hetzner"); self.cloud({"GET /servers/42": hz(status)})
            self.assertIn("STATE=%s\n" % state, self.run_cli("cloud", "state", "tokyo")[1])
        self.on("vultr", VID); self.cloud({"GET /instances/" + VID: vu("running", "pending", ip="0.0.0.0")})
        self.assertEqual(self.run_cli("cloud", "state", "tokyo"), (0, "STATE=pending\nSTATIC_IP=yes\n"))
        self.assertEqual(self.run_cli("cloud", "ip", "tokyo")[0], 1)

    def test_what_a_provider_doesnt_have_is_said_once(self):
        self.on("digitalocean")
        rc, out = self.run_cli("cloud", "static-ip", "tokyo"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("needs no static IP\nUNSUPPORTED=static-ip\n"), out)
        rc, out = self.run_cli("cloud", "allowance", "tokyo"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("UNSUPPORTED=allowance\n"), out)
        rc, out = self.run_cli("cloud", "list", "lightsail"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("UNSUPPORTED=list\n"), out)
        self.assertEqual(self.calls(), [])
        self.assertNotEqual(self.run_cli("cloud", "static-ip", "tokyo", "--now")[0], 0)

    def test_stop_and_start(self):
        for p, pid, get, stop, start in (("hetzner", "42", ("/servers/42", hz("stopping"), hz("running")), ("POST /servers/42/actions/shutdown", None), ("POST /servers/42/actions/poweron", None)),
                                         ("digitalocean", "42", ("/droplets/42", do("off"), do("active")), ("POST /droplets/42/actions", {"type": "shutdown"}), ("POST /droplets/42/actions", {"type": "power_on"})),
                                         ("vultr", VID, ("/instances/" + VID, vu("stopped"), vu("running")), ("POST /instances/%s/halt" % VID, None), ("POST /instances/%s/start" % VID, None))):
            self.on(p, pid); self.cloud({"GET " + get[0]: get[1], stop[0]: {"status": 204, "body": None}, start[0]: {"action": {"id": 1}}})
            rc, out = self.run_cli("cloud", "stop", "tokyo", "--keep-ports"); self.assertEqual(rc, 0, out)
            self.assertIn("REQUESTED=stop\n", out); self.assertEqual([c[:3] for c in self.calls("POST")], [stop[0].split(" ") + [stop[1]]], p)
            self.cloud({"GET " + get[0]: [get[1], get[1], get[2]], start[0]: {"action": {"id": 1}}})
            rc, out = self.run_cli("cloud", "start", "tokyo", "--wait", "--keep-ports", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
            self.assertTrue(out.endswith("STATE=running\nIP=203.0.113.7\nSTATIC_IP=yes\n"), out); self.assertEqual([c[:3] for c in self.calls("POST")], [start[0].split(" ") + [start[1]]], p)
            self.assertEqual(len(self.calls("GET")), 3)
            self.assertTokenSafe(p, out)
        for bad in (("state", "tokyo", "--wait"), ("stop", "tokyo", "--wait"), ("start", "tokyo", "--dry-run"), ("stop",), ("stop", "nowhere")):
            self.assertNotEqual(self.run_cli("cloud", *bad)[0], 0, bad)

    def test_restart_cuts_the_power_of_one_that_doesnt_stop(self):
        self.on("hetzner")
        self.cloud({"GET /servers/42": [hz("running")] * 26 + [hz("off"), hz("starting"), hz("running")], "POST /servers/42/actions/shutdown": {"action": {}},
                    "POST /servers/42/actions/poweroff": {"action": {}}, "POST /servers/42/actions/poweron": {"action": {}}})
        rc, out = self.run_cli("cloud", "restart", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
        self.assertEqual([c[1] for c in self.calls("POST")], ["/servers/42/actions/shutdown", "/servers/42/actions/poweroff", "/servers/42/actions/poweron"])
        self.assertIn("cutting its power", out); self.assertTrue(out.endswith("STATE=running\nIP=203.0.113.7\nSTATIC_IP=yes\n"), out)
        # (one that is stopped is only started; "running" while it stops is no start elsewhere)
        self.cloud({"GET /servers/42": [hz("off"), hz("running")], "POST /servers/42/actions/poweron": {"action": {}}})
        rc, out = self.run_cli("cloud", "restart", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
        self.assertEqual([c[1] for c in self.calls("POST")], ["/servers/42/actions/poweron"])

    # ---- the API's refusals and odd answers

    def test_refusals_and_odd_answers(self):
        self.on("hetzner")
        for answer, said in (({"status": 401, "body": {"error": {"code": "unauthorized", "message": "unable to authenticate"}}}, "Hetzner refused the token (unable to authenticate): a wrong one, or deleted (vpn-sync cloud token set hetzner)"),
                             ({"status": 403, "body": {"error": {"code": "forbidden", "message": "insufficient permissions"}}}, "the token isn't allowed to do this (insufficient permissions)"),
                             ({"status": 404, "body": {"error": {"code": "not_found", "message": "server with ID '42' not found"}}}, "not found (server with ID '42' not found)"),
                             ({"status": 503, "body": "<html>gateway</html>"}, "Hetzner: it answered with an error (HTTP 503)"),
                             ({"status": 200, "body": {"server": "odd"}}, "an answer this doesn't understand")):
            self.cloud({"GET /servers/42": answer}); rc, out = self.run_cli("cloud", "ip", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn(said, out)
        # the rate limit: asked again, twice, after a wait
        self.cloud({"GET /servers/42": [{"status": 429, "body": {"error": {"code": "rate_limit_exceeded", "message": "limit"}}}] * 2 + [hz()]})
        rc, out = self.run_cli("cloud", "ip", "tokyo", more={"VPNSYNC_RATE_WAIT": "0"}); self.assertEqual((rc, out), (0, "IP=203.0.113.7\n")); self.assertEqual(len(self.calls()), 3)
        self.cloud({"GET /servers/42": {"status": 429, "body": {"error": {"code": "rate_limit_exceeded", "message": "limit"}}}})
        rc, out = self.run_cli("cloud", "ip", "tokyo", more={"VPNSYNC_RATE_WAIT": "0"}); self.assertEqual(rc, 1); self.assertIn("rate limit was reached", out); self.assertEqual(len(self.calls()), 3)
        # Hetzner's firewall still busy with the last action (409 conflict, 423 locked): asked again in the same way
        for code, c in ((409, "conflict"), (423, "locked")):
            self.cloud({"GET /servers/42": [{"status": code, "body": {"error": {"code": c, "message": "an action is running"}}}] * 2 + [hz()]})
            rc, out = self.run_cli("cloud", "ip", "tokyo", more={"VPNSYNC_RATE_WAIT": "0"}); self.assertEqual((rc, out), (0, "IP=203.0.113.7\n")); self.assertEqual(len(self.calls()), 3)
        # Vultr: its access control is the likely reason
        self.on("vultr", VID); self.cloud({"GET /instances/" + VID: {"status": 401, "body": {"error": "Invalid API token.", "status": 401}}})
        rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 1); self.assertIn("this Mac's address isn't in its access control", out)
        # no token: said, and nothing asked
        self.on("digitalocean", token=False); self.cloud({}); rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 1)
        self.assertIn("no DigitalOcean token saved: vpn-sync cloud token set digitalocean", out); self.assertEqual(self.calls(), [])

    def test_text_and_ids_from_an_api_are_checked(self):
        """an API's text reaches the lines the apps read and the terminal as printable characters only; its ids reach an address
        only with the shape the provider's ids have"""
        evil = "web\tFIREWALL_SHARED=1\tx\ty\n\x1b[2Jz‮"
        self.on("hetzner"); self.ports_moves()
        self.cloud({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": dict(hzfw([hzrule("tcp", 22)], servers=(42, 43)), firewall=dict(hzfw([hzrule("tcp", 22)], servers=(42, 43))["firewall"], name=evil)),
                    "GET /servers?per_page=50&page=1": page("servers", [hz()["server"], dict(hz()["server"], id=43, name=evil)])})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 3, out)
        (line,) = [l for l in out.splitlines() if l.startswith("FIREWALL_SHARED=")]
        self.assertEqual(line, "FIREWALL_SHARED=7\tweb FIREWALL_SHARED=1 x y [2Jz\tweb FIREWALL_SHARED=1 x y [2Jz (not on this Mac)")
        self.assertNotIn("\x1b", out); self.assertNotIn("‮", out)
        self.on("vultr", VID)
        self.cloud({"GET /instances?per_page=500": page("instances", [dict(vu()["instance"], label=evil)], None, "vultr")})
        rc, out = self.run_cli("cloud", "list", "vultr"); self.assertEqual(rc, 0, out); self.assertEqual(out, "SERVER\t%s\tweb FIREWALL_SHARED=1 x y [2Jz\t203.0.113.7\trunning\tnrt\ttokyo\n" % VID)
        self.cloud({"GET /instances/" + VID: {"status": 400, "body": {"error": "no\x1b[31m\tway", "status": 400}}})
        rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 1); self.assertIn("Vultr: no[31m way (HTTP 400)", out); self.assertNotIn("\x1b", out)
        # ids: a firewall's, a group's, a rule's, a snapshot's
        for p, pid, answers in (("hetzner", "42", {"GET /servers/42": hz(fws=("7/../8",))}),
                                ("digitalocean", "42", {"GET /droplets/42": do(), "GET /firewalls?per_page=200&page=1": page("firewalls", [{"id": "../droplets", "name": "x", "droplet_ids": [42], "tags": [], "inbound_rules": []}], None, "digitalocean")}),
                                ("vultr", VID, {"GET /instances/" + VID: vu(group="../instances")}),
                                ("vultr", VID, {"GET /instances/" + VID: vu(group=GID), "GET /firewalls/" + GID: {"firewall_group": {"id": GID, "description": "vpn", "instance_count": 1}},
                                                "GET /firewalls/%s/rules?per_page=500" % GID: page("firewall_rules", [{"id": "1/../2", "ip_type": "v4", "action": "accept", "protocol": "udp", "port": "51820", "subnet": "0.0.0.0", "subnet_size": 0, "source": "", "notes": "VPN Sync: WireGuard"}], None, "vultr")})):
            self.on(p, pid); self.ports_moves(); self.cloud(answers)
            rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 1, (p, out))
            self.assertIn("(an answer this doesn't understand); nothing changed", out); self.assertEqual({c[0] for c in self.calls()}, {"GET"}, p)
        self.on("vultr", VID)
        snap = lambda i, day: {"id": i, "description": "vpnsync-%s-202612%02d-000000-ports" % (VID, day), "date_created": "2026-12-%02dT00:00:00+00:00" % day, "size": 1, "status": "complete"}
        self.cloud({"GET /snapshots?per_page=500": page("snapshots", [snap("a0000000-0000-4000-8000-000000000002", 2), snap("../instances/x", 1)], None, "vultr"),
                    "POST /snapshots": {"status": 201, "body": {"snapshot": {"id": "x"}}}})
        rc, out = self.run_cli("cloud", "snapshot", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual(self.calls("DELETE"), [])
        self.assertIn("the older snapshot vpnsync-%s-20261201-000000-ports wasn't deleted: an answer this doesn't understand" % VID, out)

    def test_the_list_of_servers_page_by_page(self):
        self.on("hetzner", pid="43", name="osaka")
        self.cloud({"GET /servers?per_page=50&page=1": page("servers", [hz()["server"]], 2), "GET /servers?per_page=50&page=2": page("servers", [dict(hz("off", ip="198.51.100.4")["server"], id=43, name="osaka-1")])})
        rc, out = self.run_cli("cloud", "list", "hetzner"); self.assertEqual(rc, 0, out)
        self.assertEqual(out, "SERVER\t42\ttokyo-1\t203.0.113.7\trunning\tnbg1\t-\nSERVER\t43\tosaka-1\t198.51.100.4\tstopped\tnbg1\tosaka\n")
        self.put(self.fake + "/keychain-vpn-sync-digitalocean", TOKENS["digitalocean"])
        self.cloud({"GET /droplets?per_page=200&page=1": page("droplets", [do()["droplet"]], 2, "digitalocean"), "GET /droplets?per_page=200&page=2": page("droplets", [], None, "digitalocean")})
        rc, out = self.run_cli("cloud", "list", "digitalocean"); self.assertEqual((rc, out), (0, "SERVER\t42\ttokyo-1\t203.0.113.7\trunning\tsgp1\t-\n"))
        self.put(self.fake + "/keychain-vpn-sync-vultr", TOKENS["vultr"])
        self.cloud({"GET /instances?per_page=500": page("instances", [vu()["instance"]], "bmV4dA==", "vultr"), "GET /instances?per_page=500&cursor=bmV4dA%3D%3D": page("instances", [], None, "vultr")})
        rc, out = self.run_cli("cloud", "list", "vultr"); self.assertEqual((rc, out), (0, "SERVER\t%s\ttokyo-1\t203.0.113.7\trunning\tnrt\t-\n" % VID))
        self.assertEqual(self.asked(), ["GET /instances?per_page=500", "GET /instances?per_page=500&cursor=bmV4dA%3D%3D"])

    # ---- snapshots and the data allowance

    def test_snapshots_keep_the_newest(self):
        self.on("hetzner")
        mine = lambda i, day, state="available": {"id": i, "type": "snapshot", "status": state, "description": "vpnsync-42-202612%02d-000000-ports" % day, "image_size": 2.5,
                                                   "created": "2026-12-%02dT00:00:00Z" % day, "created_from": {"id": 42, "name": "tokyo-1"}}
        other = dict(mine(9, 3), description="vpnsync-43-20261203-000000-ports", created_from={"id": 43, "name": "osaka-1"})
        self.cloud({"POST /servers/42/actions/create_image": {"status": 201, "body": {"image": {"id": 99}, "action": {"id": 5}}},
                    "GET /images?type=snapshot&per_page=50&page=1": page("images", [mine(3, 2), other, dict(mine(8, 4), description="by hand")], 2),
                    "GET /images?type=snapshot&per_page=50&page=2": page("images", [mine(1, 1), mine(4, 3, "creating")]), "DELETE /images/1": {"status": 204, "body": None}})
        rc, out = self.run_cli("cloud", "snapshot", "tokyo", "before"); self.assertEqual(rc, 0, out)
        (made,) = self.calls("POST"); self.assertEqual(made[2]["type"], "snapshot"); self.assertRegex(made[2]["description"], r"^vpnsync-42-\d{8}-\d{6}-before$")
        self.assertIn("SNAPSHOT_TAKEN=" + made[2]["description"], out); self.assertEqual([c[1] for c in self.calls("DELETE")], ["/images/1"])
        rc, out = self.run_cli("cloud", "snapshots", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(out.splitlines(), ["SNAPSHOT\tvpnsync-42-20261203-000000-ports\tpending\t1796256000\t2.5\tports", "SNAPSHOT\tvpnsync-42-20261202-000000-ports\tavailable\t1796169600\t2.5\tports",
                                            "SNAPSHOT\tvpnsync-42-20261201-000000-ports\tavailable\t1796083200\t2.5\tports"])
        # the others' way of listing them
        self.on("vultr", VID)
        self.cloud({"POST /snapshots": {"status": 201, "body": {"snapshot": {"id": "s9"}}}, "GET /snapshots?per_page=500": page("snapshots", [
            {"id": "a0000000-0000-4000-8000-000000000001", "description": "vpnsync-%s-20261201-000000-ports" % VID, "date_created": "2026-12-01T00:00:00+00:00", "size": 3 * 1024 ** 3, "status": "complete"},
            {"id": "a0000000-0000-4000-8000-000000000002", "description": "vpnsync-%s-20261202-000000-install" % VID, "date_created": "2026-12-02T00:00:00+00:00", "size": 3 * 1024 ** 3, "status": "complete"},
            {"id": "a0000000-0000-4000-8000-000000000003", "description": "someone else's", "date_created": "2026-12-03T00:00:00+00:00", "size": 1, "status": "complete"}], None, "vultr"), "DELETE /snapshots/a0000000-0000-4000-8000-000000000001": {"status": 204, "body": None}})
        rc, out = self.run_cli("cloud", "snapshot", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.calls("POST")[0][2]["instance_id"], VID); self.assertEqual([c[1] for c in self.calls("DELETE")], ["/snapshots/a0000000-0000-4000-8000-000000000001"])
        self.assertIn("SNAPSHOT\tvpnsync-%s-20261202-000000-install\tavailable\t1796169600\t3.0\tinstall" % VID, self.run_cli("cloud", "snapshots", "tokyo")[1])
        self.on("digitalocean")
        self.cloud({"POST /droplets/42/actions": {"status": 201, "body": {"action": {"id": 3}}}, "GET /droplets/42/snapshots?per_page=200&page=1": page("snapshots", [
            {"id": 11, "name": "vpnsync-42-20261201-000000-ports", "created_at": "2026-12-01T00:00:00Z", "size_gigabytes": 1.25, "type": "snapshot"}], None, "digitalocean")})
        rc, out = self.run_cli("cloud", "snapshot", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual(self.calls("POST")[0][2]["type"], "snapshot"); self.assertEqual(self.calls("DELETE"), [])
        # refused: said, and a change it comes before goes ahead
        self.cloud({"POST /droplets/42/actions": {"status": 403, "body": {"id": "forbidden", "message": "You are not authorized"}}})
        rc, out = self.run_cli("cloud", "snapshot", "tokyo"); self.assertEqual(rc, 1); self.assertIn("no snapshot of tokyo: DigitalOcean: the token isn't allowed to do this", out)

    def test_delete_at_each_provider(self):
        snap = {"id": 3, "type": "snapshot", "status": "available", "description": "vpnsync-42-20261202-000000-ports", "image_size": 2.5, "created": "2026-12-02T00:00:00Z", "created_from": {"id": 42, "name": "tokyo-1"}}
        self.on("hetzner")
        self.cloud({"GET /servers/42": hz(), "GET /images?type=snapshot&per_page=50&page=1": page("images", [snap, dict(snap, id=4, description="by hand")]), "DELETE /servers/42": {"action": {"id": 9}},
                    "DELETE /images/3": {"status": 204, "body": None}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--dry-run"); self.assertEqual(rc, 0, out)
        # (this Mac has another address for it than Hetzner: said, since what is deleted can't be had back)
        for line in ("PROVIDER=hetzner", "REMOTE_NAME=tokyo-1", "IP=203.0.113.7", "STATE=running", "SNAPSHOTS=1", "LOCAL_IP=203.0.113.1"): self.assertIn(line + "\n", out)
        self.assertIn("is it the right one?", out); self.assertNotIn("STATIC_IP", out); self.assertEqual(self.calls("DELETE"), [])
        rc, out = self.run_cli("cloud", "delete", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("add --confirm tokyo", out); self.assertEqual(self.calls("DELETE"), [])
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([c[1] for c in self.calls("DELETE")], ["/servers/42"]); self.assertIn("DELETED=yes\n", out); self.assertIn("SNAPSHOTS_LEFT=1\n", out)
        self.assertFalse(os.path.exists(self.conf + "/tokyo.conf")); self.assertTokenSafe("hetzner", out)
        self.on("hetzner"); self.put(self.fake + "/cloud.log", "")
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--snapshots", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([c[1] for c in self.calls("DELETE")], ["/servers/42", "/images/3"]); self.assertNotIn("_LEFT", out)
        self.on("digitalocean")
        self.cloud({"GET /droplets/42": do(ip="203.0.113.1"), "GET /droplets/42/snapshots?per_page=200&page=1": page("snapshots", [], None, "digitalocean"), "DELETE /droplets/42": {"status": 204, "body": None}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([c[1] for c in self.calls("DELETE")], ["/droplets/42"]); self.assertIn("SNAPSHOTS=0\n", out); self.assertNotIn("LOCAL_IP=", out); self.assertNotIn("_LEFT", out)
        self.on("vultr", VID)
        self.cloud({"GET /instances/" + VID: vu(), "GET /snapshots?per_page=500": page("snapshots", [], None, "vultr"), "DELETE /instances/" + VID: {"status": 204, "body": None}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([c[1] for c in self.calls("DELETE")], ["/instances/" + VID]); self.assertFalse(os.path.exists(self.conf + "/tokyo.conf"))

    def test_a_token_that_may_not_delete_and_an_answer_that_never_came(self):
        self.on("digitalocean")
        base = {"GET /droplets/42": do(), "GET /droplets/42/snapshots?per_page=200&page=1": page("snapshots", [], None, "digitalocean")}
        self.cloud(dict(base, **{"DELETE /droplets/42": {"status": 403, "body": {"id": "forbidden", "message": "You are not authorized"}}}))
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out)
        self.assertIn("DENIED=delete\n", out); self.assertIn("nothing was deleted", out); self.assertIn("vpn-sync cloud policy digitalocean", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))
        self.cloud(dict(base, **{"DELETE /droplets/42": {"lost": True}}))
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out)
        # the answer never came, and DigitalOcean still shows the droplet
        self.assertIn("wasn't deleted, as far as DigitalOcean shows: it still has", out); self.assertNotIn("DENIED", out); self.assertNotIn("DELETED", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))
        # …and it is gone when asked afterwards: deleted, and off this Mac
        self.cloud(dict(base, **{"GET /droplets/42": [do(), {"status": 404, "body": {"id": "not_found", "message": "The resource you requested could not be found."}}], "DELETE /droplets/42": {"lost": True}}))
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("DELETED=yes\n", out); self.assertFalse(os.path.exists(self.conf + "/tokyo.conf"))
        # …and it can't be asked afterwards either
        self.on("digitalocean")
        self.cloud(dict(base, **{"GET /droplets/42": [do(), {"lost": True}], "DELETE /droplets/42": {"lost": True}}))
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out)
        self.assertIn("DELETED=unknown\n", out); self.assertIn("it isn't known whether tokyo was deleted", out); self.assertNotIn("nothing was deleted", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))
        # Hetzner's delete protection is the server's own switch, not the token's
        self.on("hetzner")
        self.cloud({"GET /servers/42": hz(), "GET /images?type=snapshot&per_page=50&page=1": page("images", [], None, "hetzner"),
                    "DELETE /servers/42": {"status": 403, "body": {"error": {"code": "protected", "message": "server deletion is protected"}}}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out)
        self.assertIn("Hetzner protects", out); self.assertNotIn("DENIED", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))
        self.on("digitalocean"); self.cloud(base)
        self.assertIn("droplet:delete", self.run_cli("cloud", "policy", "digitalocean")[1])
        # gone there already: said, with how to take it off this Mac; and with no token nothing is asked
        self.cloud({}); rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("vpn-sync server remove tokyo", out)
        os.remove(self.fake + "/keychain-vpn-sync-digitalocean"); self.cloud({})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("no DigitalOcean token saved", out); self.assertEqual(self.calls(), [])

    def test_a_change_takes_a_snapshot_first(self):
        self.on("hetzner"); self.cloud({"POST /servers/42/actions/create_image": {"status": 201, "body": {}}, "GET /images?type=snapshot&per_page=50&page=1": page("images", []),
                                        "GET /servers/42": hz()})
        self.ssh([["test -x", 0, ""], ["vpn-addon install", 0, ""]])
        rc, out = self.run_cli("addon", "tokyo", "install", "tuic"); self.assertEqual(rc, 0, out)
        self.assertRegex(self.calls("POST")[0][2]["description"], r"-addon$"); self.assertIn("INSTALLED=tuic", out)
        self.cloud({}); rc, out = self.run_cli("addon", "tokyo", "install", "tuic", "--no-snapshot"); self.assertEqual(rc, 0, out); self.assertEqual(self.calls("POST"), [])

    def test_the_data_allowance(self):
        G = 1024 ** 3
        self.on("hetzner"); self.cloud({"GET /servers/42": hz(included_traffic=20 * 1024 * G, outgoing_traffic=3 * G, ingoing_traffic=5 * G)})
        rc, out = self.run_cli("cloud", "allowance", "tokyo"); self.assertEqual(rc, 0, out); kv = dict(l.split("=", 1) for l in out.splitlines() if "=" in l)
        self.assertEqual((kv["ALLOWANCE_GB"], kv["IN"], kv["OUT"], kv["USED"], kv["COUNTS"]), ("20480", str(5 * G), str(3 * G), str(3 * G), "out"))
        for k in ("RATE", "PROJECTED", "MONTH_START", "MONTH_END"): self.assertRegex(kv[k], r"^\d+$")
        self.assertIn("3.0 GB of 20480 GB used this month (0%)", out)
        today = datetime.datetime.now(datetime.timezone.utc).date(); old = today - datetime.timedelta(days=40)
        self.on("vultr", VID); self.cloud({"GET /instances/" + VID: vu(), "GET /instances/%s/bandwidth" % VID: {"bandwidth": {
            str(old): {"incoming_bytes": 9 * G, "outgoing_bytes": 9 * G}, str(today): {"incoming_bytes": G, "outgoing_bytes": 2 * G}}}})
        rc, out = self.run_cli("cloud", "allowance", "tokyo"); self.assertEqual(rc, 0, out); kv = dict(l.split("=", 1) for l in out.splitlines() if "=" in l)
        self.assertEqual((kv["ALLOWANCE_GB"], kv["IN"], kv["OUT"], kv["USED"]), ("2000", str(G), str(2 * G), str(2 * G)))

    def test_the_overage_guard(self):
        G, month = 1024 ** 3, "2026-12"
        on = "GUARD\ton\t%d\t%s\t%d\t" + month + "\t1765800000\t2\t%s\n"
        sent = lambda: [c.split("vpn-usage guard ", 1)[1] for c in (json.loads(l)[-1] for l in self.log("ssh")) if "sbin/vpn-usage guard " in c]
        # what the provider says: the allowance, what's used, and what counts; the pinned devices are kept
        self.on("hetzner"); self.cloud({"GET /servers/42": hz(included_traffic=20 * 1024 * G, outgoing_traffic=3 * G, ingoing_traffic=5 * G)})
        for d in ("tv", "mac"): self.assertEqual(self.run_cli("prefs", "pin", "tokyo", d)[0], 0)
        self.ssh([["grep -q", 0, ""], ["vpn-usage guard", 0, on % (20 * 1024 * G, "out", 3 * G, "mac,tv")]])
        rc, out = self.run_cli("guard", "tokyo", "on"); self.assertEqual(rc, 0, out); self.assertTokenSafe("hetzner", out)
        self.assertEqual(sent(), ["on --allowance %d --counts out --used %d --keep mac,tv" % (20 * 1024 * G, 3 * G)])
        for t in ("at 95% of 20 TB a month", "3 GB used in 2026-12 (only data out counts", "never paused: mac,tv", "paused until the next month: 2 "): self.assertIn(t, out)
        self.assertFalse(any("hetzner-token" in l or "Bearer" in l for l in self.log("ssh")))
        # said by hand, nobody is asked
        self.put(self.fake + "/ssh.log", ""); self.cloud({})
        rc, out = self.run_cli("guard", "tokyo", "on", "--allowance", "1.5TB", "--used", "20GB", "--counts", "both", "--keep", "none"); self.assertEqual(rc, 0, out)
        self.assertEqual(sent(), ["on --allowance 1.5TB --counts both --used 20GB"]); self.assertEqual(self.calls(), [])
        # only the allowance said: the provider still knows what is used; when it can't be asked, the server counts from now
        self.put(self.fake + "/ssh.log", ""); rc, out = self.run_cli("guard", "tokyo", "on", "--allowance", "1.5TB", "--keep", "none"); self.assertEqual(rc, 0, out)
        self.assertEqual(sent(), ["on --allowance 1.5TB --counts out"]); self.assertIn("so it counts from now", out)
        self.cloud({"GET /servers/42": hz(included_traffic=20 * 1024 * G, outgoing_traffic=3 * G, ingoing_traffic=5 * G)}); self.put(self.fake + "/ssh.log", "")
        rc, out = self.run_cli("guard", "tokyo", "on", "--allowance", "1.5TB", "--keep", "none"); self.assertEqual(rc, 0, out); self.assertEqual(sent(), ["on --allowance 1.5TB --counts out --used %d" % (3 * G)])
        self.assertEqual(self.json_of("guard", "tokyo"), {"name": "tokyo", "on": True, "allowance_bytes": 20 * 1024 * G, "counts": "out", "used_bytes": 3 * G, "month": month,
                         "provider_read_at": 1765800000, "paused": 2, "kept": ["mac", "tv"]})
        self.ssh([["grep -q", 0, ""], ["vpn-usage guard", 0, "GUARD\toff\n"]]); self.put(self.fake + "/ssh.log", "")
        for a in ((), ("status",), ("off",)): rc, out = self.run_cli("guard", "tokyo", *a); self.assertEqual((rc, out.split("\n")[-2]), (0, "The overage guard is off on tokyo."), out)
        self.assertEqual(sent(), ["status", "status", "off"])
        # the provider's number, said or asked for
        self.put(self.fake + "/ssh.log", ""); self.cloud({"GET /servers/42": hz(included_traffic=20 * 1024 * G, outgoing_traffic=7 * G, ingoing_traffic=5 * G)})
        for a in (("120GB",), ()): self.assertEqual(self.run_cli("guard", "tokyo", "used", *a)[0], 0)
        now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m"); self.assertEqual(sent(), ["used 120GB " + now, "used %d %s" % (7 * G, now)])
        # a provider that says nothing, a server on none, no token, an older server
        self.put(self.fake + "/ssh.log", ""); self.on("digitalocean"); rc, out = self.run_cli("guard", "tokyo", "on"); self.assertEqual(rc, 1); self.assertIn("add --allowance SIZE", out)
        for bad in (("on", "--allowance", "much"), ("on", "--counts", "in", "--allowance", "1TB"), ("on", "--keep", "a b", "--allowance", "1TB"), ("on", "--allowance"), ("on", "x", "y"), ("off", "x"), ("status", "x"), ("maybe",), ("off", "--json"), ("used",), ("used", "much"), ("used", "1GB", "x")):
            self.assertNotEqual(self.run_cli("guard", "tokyo", *bad)[0], 0, bad)
        self.assertEqual(sent(), [])
        self.ssh([["grep -q 'vpn-usage guard on'", 1, ""], ["test -x", 0, ""]]); rc, out = self.run_cli("guard", "tokyo", "on", "--allowance", "1TB"); self.assertEqual(rc, 1); self.assertIn("tokyo can't do this yet: its server tools are too old", out)
        self.assertEqual(sent(), [])

    # ---- what else asks the provider: a new address, the doctor, backups

    def test_a_new_address_from_the_provider(self):
        self.on("hetzner", extra=""); self.put(self.conf + "/tokyo.last-ip", "203.0.113.1\n"); self.blocked("203.0.113.1:22")
        self.cloud({"GET /servers/42": hz(ip="203.0.113.7")}); self.ssh([["vpn-status", 0, STATUS]])
        rc, out = self.run_cli("ports", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("Hetzner reports a new IP for tokyo: 203.0.113.7 (was 203.0.113.1)", out)
        # (the same one: nothing to report, and no second try of it)
        self.cloud({"GET /servers/42": hz(ip="203.0.113.1")}); rc, out = self.run_cli("ports", "tokyo"); self.assertNotIn("reports a new IP", out)
        self.assertEqual(out.count("trying 203.0.113.1 "), 1, out)

    def test_the_doctor_knows_which_tokens_are_missing(self):
        self.on("vultr", VID, token=False); self.ssh([["", 0, ""]])
        rc, out = self.run_cli("doctor", "tokyo", more={"VPNSYNC_NO_LATEST": "1"}); self.assertIn("no Vultr token: vpn-sync cloud can't stop, start or snapshot a server there", out)
        self.blocked("203.0.113.1:22", "10.8.0.1:22", "10.7.0.1:22"); rc, out = self.run_cli("doctor", "tokyo", more={"VPNSYNC_NO_LATEST": "1"}); self.assertIn("vpn-sync cloud state tokyo whether it's running", out)
        self.put(self.fake + "/keychain-vpn-sync-vultr", TOKENS["vultr"]); rc, out = self.run_cli("doctor", "tokyo", more={"VPNSYNC_NO_LATEST": "1"}); self.assertIn("a Vultr token", out)

    # ---- firewalls

    def ports_moves(self, new="51999"):
        for f in os.listdir(self.fake):
            if f.startswith("once-"): os.remove(self.fake + "/" + f)
        self.ssh([["test -x", 0, ""], ["vpn-set-port", 0, "PORT_OLD\twireguard\tudp\t51820\nPORT_NEW\twireguard\tudp\t%s\n" % new], ["vpn-status", 0, STATUS, "once"],
                  ["vpn-status", 0, STATUS.replace("51820", new)], *self.profiles({"tv": "1"})])

    def set_rules(self):
        return [c[2]["rules"] for c in self.calls("POST") if c[1].endswith("/actions/set_rules")]

    def test_hetzner_opens_the_new_port_and_closes_only_its_own_rule(self):
        self.on("hetzner"); self.ports_moves()
        fw = hzfw([hzrule("tcp", 22), hzrule("tcp", 443), hzrule("udp", 51820, "VPN Sync: WireGuard")])
        self.cloud({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": fw, "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {"actions": []}}})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
        opened, closed = self.set_rules()
        self.assertEqual(opened[-1], {"description": "VPN Sync: WireGuard", "direction": "in", "protocol": "udp", "port": "51999", "source_ips": ["0.0.0.0/0", "::/0"]})
        self.assertEqual(opened[:3], [{"direction": "in", "protocol": "tcp", "port": "22", "source_ips": ["0.0.0.0/0", "::/0"]}, {"direction": "in", "protocol": "tcp", "port": "443", "source_ips": ["0.0.0.0/0", "::/0"]},
                                      {"direction": "in", "protocol": "udp", "port": "51820", "source_ips": ["0.0.0.0/0", "::/0"], "description": "VPN Sync: WireGuard"}])
        self.assertEqual([r["port"] for r in closed], ["22", "443"]); self.assertIn("Hetzner firewall: opened UDP 51999", out); self.assertIn("Hetzner firewall: closed UDP 51820", out)
        # rules of other kinds (out, ICMP, ESP, GRE) go back as they are, every time
        # (and a rule for every TCP port from a few addresses: "any" is Hetzner's word for every port; it covers the port only as
        # part of a wider range, so it says nothing about it)
        others = [{"direction": "out", "protocol": "tcp", "port": "any", "source_ips": [], "destination_ips": ["0.0.0.0/0", "::/0"], "description": "web out"},
                  {"direction": "in", "protocol": "tcp", "port": "any", "source_ips": ["198.51.100.0/24"], "destination_ips": [], "description": "office"},
                  {"direction": "in", "protocol": "icmp", "port": None, "source_ips": ["0.0.0.0/0", "::/0"], "destination_ips": [], "description": None},
                  {"direction": "in", "protocol": "esp", "port": None, "source_ips": ["198.51.100.0/24"], "destination_ips": [], "description": "ipsec"},
                  {"direction": "in", "protocol": "gre", "port": None, "source_ips": ["198.51.100.9/32"], "destination_ips": [], "description": None}]
        sent = [{"direction": "out", "protocol": "tcp", "port": "any", "destination_ips": ["0.0.0.0/0", "::/0"], "description": "web out"},
                {"direction": "in", "protocol": "tcp", "port": "any", "source_ips": ["198.51.100.0/24"], "description": "office"},
                {"direction": "in", "protocol": "icmp", "source_ips": ["0.0.0.0/0", "::/0"]},
                {"direction": "in", "protocol": "esp", "source_ips": ["198.51.100.0/24"], "description": "ipsec"}, {"direction": "in", "protocol": "gre", "source_ips": ["198.51.100.9/32"]}]
        self.ports_moves(); self.cloud({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw(others[:3] + [hzrule("udp", 51820, "VPN Sync: WireGuard")] + others[3:]),
                                        "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {"actions": []}}})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
        opened, closed = self.set_rules()
        self.assertEqual([r for r in opened if r["protocol"] not in ("tcp", "udp") or r["direction"] == "out" or r["port"] == "any"], sent); self.assertEqual(closed, sent)
        # a rule someone else made is left, and said so
        self.ports_moves(); self.cloud({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22), hzrule("udp", 51820, "mine"), hzrule("udp", 51999)])})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out); self.assertEqual(self.set_rules(), [])
        self.assertIn("Hetzner firewall: UDP 51999 is already allowed", out); self.assertIn("UDP 51820 is allowed by a rule VPN Sync didn't add; left as it is", out)

    def test_no_firewall_there_is_left_so(self):
        self.on("hetzner"); self.cloud({"GET /servers/42": hz()}); self.ssh([["vpn-status", 0, STATUS]])
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual(self.calls("POST"), [])
        self.assertEqual(out.count("no Hetzner firewall guards tokyo"), 1, out)
        rc, out = self.run_cli("cloud", "firewall", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("FIREWALL\tnone\n", out)
        # without a token: what to allow by hand
        os.remove(self.fake + "/keychain-vpn-sync-hetzner"); self.cloud({}); rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("Hetzner firewall: no token saved; allow these in the Hetzner console (if it has a firewall): TCP 443, UDP 51820, UDP 8444, UDP 8445", out); self.assertEqual(self.calls(), [])

    def test_a_shared_firewall_needs_a_yes(self):
        self.on("hetzner"); self.on("hetzner", pid="43", name="osaka"); self.on("hetzner", pid="42", name="tokyo")
        self.ports_moves()
        answers = {"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22), hzrule("udp", 51820, "VPN Sync: WireGuard")], servers=(42,), selector=("env=vpn", (42, 43, 44))),
                   "GET /servers?per_page=50&page=1": page("servers", [hz()["server"], dict(hz()["server"], id=43, name="osaka-1"), dict(hz()["server"], id=44, name="seoul-1")]),
                   "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}}
        self.cloud(answers)
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 3, out)
        self.assertIn("the Hetzner firewall fw-7 guards other servers too: osaka, seoul-1 (not on this Mac), servers labelled env=vpn", out)
        self.assertIn("FIREWALL_SHARED=7\tfw-7\tosaka, seoul-1 (not on this Mac), servers labelled env=vpn\n", out); self.assertEqual(self.set_rules(), [])
        self.assertFalse(any("vpn-set-port wireguard" in l for l in self.log("ssh")))
        self.ports_moves(); self.cloud(answers)
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot", "--yes"); self.assertEqual(rc, 0, out); self.assertEqual(len(self.set_rules()), 2)
        # a port that a server of this Mac behind it uses stays open
        self.put(self.conf + "/osaka.ports", "wireguard udp 51820\n")
        self.ports_moves(); self.cloud(answers)
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot", "--yes"); self.assertEqual(rc, 0, out); self.assertEqual(len(self.set_rules()), 1)
        self.assertIn("UDP 51820 stays open (osaka, behind the same firewall, uses it too)", out)
        rc, out = self.run_cli("cloud", "firewall", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual(out, "FIREWALL\t7\tfw-7\tosaka, seoul-1 (not on this Mac), servers labelled env=vpn\nRULE\t7\ttcp\t22\tother\topen\nRULE\t7\tudp\t51820\tvpn-sync\topen\n")

    def test_a_yes_for_some_shared_firewalls_only(self):
        """VPNSYNC_FW_OK: the ids of the shared firewalls the owner said yes to (the Mac app asks about each); any other is
        left as without a yes, named, and the exit is as the command's kind has it"""
        self.on("hetzner")
        fw7 = hzfw([hzrule("tcp", 22), hzrule("tcp", 443, "VPN Sync: OpenVPN")], servers=(42, 43), fid=7)
        fw8 = hzfw([hzrule("tcp", 22), hzrule("udp", 51820, "VPN Sync: WireGuard")], servers=(42, 44), fid=8)
        answers = {"GET /servers/42": hz(fws=(7, 8)), "GET /firewalls/7": fw7, "GET /firewalls/8": fw8,
                   "GET /servers?per_page=50&page=1": page("servers", [hz()["server"], dict(hz()["server"], id=43, name="web-1"), dict(hz()["server"], id=44, name="lab-1")]),
                   "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}, "POST /firewalls/8/actions/set_rules": {"status": 201, "body": {}},
                   "POST /servers/42/actions/shutdown": {}}
        posts = lambda: [c[1] for c in self.calls("POST")]
        moved = lambda: sum("vpn-set-port wireguard" in l for l in self.log("ssh"))
        # a port change (exit 3 without a yes): the new port goes into 7, the old one's rule is in 8
        for ok, rc_want, changed, named in (("7", 0, ["/firewalls/7/actions/set_rules"], "8\tfw-8\tlab-1 (not on this Mac)"),
                                            ("8", 3, [], "7\tfw-7\tweb-1 (not on this Mac)"),
                                            ("7 8", 0, ["/firewalls/7/actions/set_rules", "/firewalls/8/actions/set_rules"], None),
                                            ("99", 3, [], "7\tfw-7\tweb-1 (not on this Mac)"),
                                            ("7;8 8x/7", 3, [], "7\tfw-7\tweb-1 (not on this Mac)")):
            self.ports_moves(); self.cloud(answers); before = moved()
            rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot", more={"VPNSYNC_FW_OK": ok}); self.assertEqual(rc, rc_want, (ok, out))
            self.assertEqual(posts(), changed, ok)
            self.assertEqual(moved(), before + (rc_want == 0), ok)
            if named: self.assertIn("FIREWALL_SHARED=%s\n" % named, out, ok); self.assertEqual(out.count("FIREWALL_SHARED="), 1, ok)
            else: self.assertNotIn("FIREWALL_SHARED", out, ok)
        # a stop asks nothing of a firewall, shared or not
        self.ssh([["vpn-status", 0, STATUS]]); self.cloud(answers)
        rc, out = self.run_cli("cloud", "stop", "tokyo", more={"VPNSYNC_FW_OK": "7 8"}); self.assertEqual(rc, 0, out)
        self.assertEqual(posts(), ["/servers/42/actions/shutdown"]); self.assertNotIn("FIREWALL_SHARED", out)

    def test_no_snapshot_for_a_change_a_shared_firewall_refuses(self):
        """the question comes before the snapshot: without a yes nothing but reads is asked of the provider, the server is
        left as it was, and the exit is 3; with one, the snapshot, then the firewall, then the server"""
        do_fw = {"id": "fb6045f1-cf1d-4ca3-bfac-18832663025b", "name": "vpn", "status": "succeeded", "droplet_ids": [], "tags": ["vpn"],
                 "inbound_rules": [{"protocol": "tcp", "ports": "22", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}]}
        vu_rule = {"id": 1, "ip_type": "v4", "action": "accept", "protocol": "tcp", "port": "22", "subnet": "0.0.0.0", "subnet_size": 0, "source": "", "notes": ""}
        cases = (("hetzner", "42", {"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22)], selector=("env=vpn", (42, 44))),
                                    "GET /servers?per_page=50&page=1": page("servers", [hz()["server"], dict(hz()["server"], id=44, name="seoul-1")]),
                                    "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}},
                                    "POST /servers/42/actions/create_image": {"status": 201, "body": {}}, "GET /images?type=snapshot&per_page=50&page=1": page("images", [])},
                  "/servers/42/actions/create_image", "/firewalls/7/actions/set_rules"),
                 ("digitalocean", "42", {"GET /droplets/42": do(tags=["vpn"]), "GET /firewalls?per_page=200&page=1": page("firewalls", [do_fw], None, "digitalocean"),
                                         "GET /droplets?per_page=200&page=1": page("droplets", [do(tags=["vpn"])["droplet"], dict(do(tags=["vpn"])["droplet"], id=77, name="web-1")], None, "digitalocean"),
                                         "POST /firewalls/%s/rules" % do_fw["id"]: {"status": 204, "body": None},
                                         "POST /droplets/42/actions": {"status": 201, "body": {"action": {"id": 3}}},
                                         "GET /droplets/42/snapshots?per_page=200&page=1": page("snapshots", [], None, "digitalocean")},
                  "/droplets/42/actions", "/firewalls/%s/rules" % do_fw["id"]),
                 ("vultr", VID, {"GET /instances/" + VID: vu(group="5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c"),
                                 "GET /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c": {"firewall_group": {"id": "5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c", "description": "vpn", "instance_count": 2, "rule_count": 1, "max_rule_count": 50}},
                                 "GET /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules?per_page=500": page("firewall_rules", [vu_rule], None, "vultr"),
                                 "GET /instances?per_page=500": page("instances", [vu(group="5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c")["instance"], dict(vu(group="5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c")["instance"], id="9c1d0e2f-0000-4000-8000-00000000000a", label="lab-1")], None, "vultr"),
                                 "POST /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules": {"status": 201, "body": {"firewall_rule": {"id": 4}}},
                                 "POST /snapshots": {"status": 201, "body": {"snapshot": {"id": "s9"}}}, "GET /snapshots?per_page=500": page("snapshots", [], None, "vultr")},
                  "/snapshots", "/firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules"))
        moved = lambda: sum("vpn-set-port wireguard" in l for l in self.log("ssh"))
        for p, pid, answers, snap, opens in cases:
            self.on(p, pid); self.ports_moves(); self.cloud(answers); before = moved()
            rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999"); self.assertEqual(rc, 3, (p, out))
            self.assertIn("FIREWALL_SHARED=", out); self.assertEqual({c[0] for c in self.calls()}, {"GET"}, p); self.assertEqual(moved(), before, p)
            self.assertNotIn("SNAPSHOT_TAKEN", out)
            self.ports_moves(); self.cloud(answers)
            rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--yes"); self.assertEqual(rc, 0, (p, out))
            posts = [c[1] for c in self.calls("POST")]; self.assertEqual(posts[0], snap, p); self.assertIn(opens, posts[1:], p)
            self.assertEqual(moved(), before + 1, p); self.assertIn("CHANGED=wireguard udp 51999", out)
        # the same for the second OpenVPN port
        self.on("hetzner"); self.cloud(cases[0][2])
        self.ssh([["test -x", 0, ""], ["vpn-openvpn-fallback status", 0, "FALLBACK\toff\n"], ["vpn-status", 0, STATUS], ["vpn-openvpn-fallback enable", 0, ""]])
        rc, out = self.run_cli("ports", "fallback", "tokyo", "on"); self.assertEqual(rc, 3, out)
        self.assertEqual({c[0] for c in self.calls()}, {"GET"}); self.assertFalse(any("vpn-openvpn-fallback enable" in l for l in self.log("ssh")))

    def test_a_stop_leaves_the_firewall_and_a_start_opens_what_an_older_stop_closed(self):
        self.on("hetzner"); self.ssh([["vpn-status", 0, STATUS]])
        fw = hzfw([hzrule("tcp", 22, "VPN Sync: SSH"), hzrule("tcp", 443, "VPN Sync: OpenVPN"), hzrule("udp", 51820, "VPN Sync: WireGuard"), hzrule("udp", 8444)])
        self.cloud({"GET /servers/42": hz("stopping", fws=(7,)), "GET /firewalls/7": fw, "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}, "POST /servers/42/actions/shutdown": {}})
        rc, out = self.run_cli("cloud", "stop", "tokyo", "--dry-run"); self.assertEqual(rc, 0, out); self.assertIn("would stop tokyo; the Hetzner firewall stays as it is", out)
        self.assertEqual(self.calls("POST"), [])
        rc, out = self.run_cli("cloud", "stop", "tokyo"); self.assertEqual(rc, 0, out); self.assertNotIn("PORTS_", out)
        self.assertTrue(out.endswith("STATE=stopping\nIP=203.0.113.7\nSTATIC_IP=yes\n"), out)
        self.assertEqual([c[1] for c in self.calls("POST")], ["/servers/42/actions/shutdown"]); self.assertFalse(os.path.exists(self.conf + "/tokyo.closed-ports"))
        # (what a stop from before 1.9.6 closed and wrote down)
        self.put(self.conf + "/tokyo.closed-ports", 'openvpn\t{"fromPort":443,"toPort":443,"protocol":"tcp"}\nwireguard\t{"fromPort":51820,"toPort":51820,"protocol":"udp"}\n')
        self.cloud({"GET /servers/42": hz("running", fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22)]), "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}, "POST /servers/42/actions/poweron": {}})
        rc, out = self.run_cli("cloud", "start", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("PORTS_OPENED=TCP 443, UDP 51820\n", out)
        self.assertEqual([r[-1]["description"] for r in self.set_rules()], ["VPN Sync: OpenVPN", "VPN Sync: WireGuard"]); self.assertFalse(os.path.exists(self.conf + "/tokyo.closed-ports"))

    def test_subscriptions_already_on_open_their_ports_with_a_yes(self):
        # (sub on goes on without the yes and leaves a shared firewall closed; run again with it, the ports are opened, and noted for sub off)
        self.on("hetzner")
        answers = {"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22)], servers=(42, 43)),
                   "GET /servers?per_page=50&page=1": page("servers", [hz()["server"], dict(hz()["server"], id=43, name="web-1")]),
                   "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}}
        self.cloud(answers); self.ssh([["vpn-sub status", 0, "SUB\toff\n"], ["vpn-sub enable", 0, ""]])
        rc, out = self.run_cli("sub", "tokyo", "on", "--accept-tos"); self.assertEqual(rc, 0, out)
        self.assertIn("FIREWALL_SHARED=7\tfw-7\tweb-1 (not on this Mac)\n", out); self.assertEqual(self.set_rules(), [])
        self.cloud(answers); self.ssh([["vpn-sub status", 0, "SUB\ton\t8446\t203.0.113.1\t9\n"]])
        rc, out = self.run_cli("sub", "tokyo", "on", "--accept-tos", "--yes"); self.assertEqual(rc, 0, out)
        self.assertIn("subscriptions are already on for tokyo", out); self.assertNotIn("FIREWALL_SHARED", out)
        self.assertEqual([r[-1]["port"] for r in self.set_rules()], ["80", "8446"]); self.assertEqual(self.get(self.conf + "/tokyo.sub-ports").split(), ["80", "8446"])
        self.assertFalse(any("vpn-sub enable" in l for l in self.log("ssh")[-3:]))

    def test_ssh_s_rule_is_never_touched(self):
        self.on("hetzner", extra="ALT_PORT=8447\n"); self.put(self.conf + "/tokyo.sub-ports", "22 8447 8446\n")
        self.ssh([["vpn-sub status", 0, "SUB\ton\t8446\t203.0.113.1\t9\n"], ["vpn-sub disable", 0, ""]])
        self.cloud({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22, "VPN Sync: x"), hzrule("tcp", 8447, "VPN Sync: second SSH port"), hzrule("tcp", 8446, "VPN Sync: subscriptions")]),
                    "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}})
        rc, out = self.run_cli("sub", "tokyo", "off"); self.assertEqual(rc, 0, out)
        (left,) = self.set_rules(); self.assertEqual([r["port"] for r in left], ["22", "8447"]); self.assertIn("TCP 22 is how SSH gets in; left as it is", out)

    def test_digitalocean_notes_the_rules_it_adds(self):
        self.on("digitalocean"); self.ports_moves()
        fw = {"id": "fb6045f1-cf1d-4ca3-bfac-18832663025b", "name": "vpn", "status": "succeeded", "droplet_ids": [], "tags": ["vpn"],
              "inbound_rules": [{"protocol": "tcp", "ports": "22", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}, {"protocol": "udp", "ports": "51820", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}]}
        fid = fw["id"]
        added = lambda port: dict(fw, inbound_rules=fw["inbound_rules"] + [{"protocol": "udp", "ports": port, "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}])
        answers = {"GET /droplets/42": do(tags=["vpn"]), "GET /firewalls?per_page=200&page=1": [page("firewalls", [f], None, "digitalocean") for f in (fw, fw, added("51999"))],
                   "GET /droplets?per_page=200&page=1": page("droplets", [do(tags=["vpn"])["droplet"]], None, "digitalocean"),
                   "POST /firewalls/%s/rules" % fid: {"status": 204, "body": None}, "DELETE /firewalls/%s/rules" % fid: {"status": 204, "body": None}}
        self.cloud(answers)
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
        self.assertEqual([c[2] for c in self.calls("POST")], [{"inbound_rules": [{"protocol": "udp", "ports": "51999", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}]}])
        self.assertEqual(self.calls("DELETE"), []); self.assertIn("UDP 51820 is allowed by a rule VPN Sync didn't add; left as it is", out)
        self.assertEqual(self.get(self.conf + "/cloud-rules"), "digitalocean\t%s\tudp\t51999\n" % fid); self.assertEqual(os.stat(self.conf + "/cloud-rules").st_mode & 0o777, 0o600)
        # and takes away only those
        fw["inbound_rules"].append({"protocol": "udp", "ports": "51999", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}})
        answers["GET /firewalls?per_page=200&page=1"] = [page("firewalls", [f], None, "digitalocean") for f in (fw, fw, added("51777"))]
        self.ports_moves(); self.ssh([["test -x", 0, ""], ["vpn-set-port", 0, ""], ["vpn-status", 0, STATUS.replace("51820", "51999"), "once"], ["vpn-status", 0, STATUS.replace("51820", "51777")], *self.profiles({"tv": "1"})])
        self.cloud(answers); rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51777", "--no-snapshot"); self.assertEqual(rc, 0, out)
        self.assertEqual([c[2] for c in self.calls("DELETE")], [{"inbound_rules": [{"protocol": "udp", "ports": "51999", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}]}])
        self.assertEqual(self.get(self.conf + "/cloud-rules"), "digitalocean\t%s\tudp\t51777\n" % fid)
        # a tag that other droplets have: they're named first
        answers["GET /droplets?per_page=200&page=1"] = page("droplets", [do(tags=["vpn"])["droplet"], dict(do(tags=["vpn"])["droplet"], id=77, name="web-1")], None, "digitalocean")
        self.ports_moves("51666"); self.cloud(answers); rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51666", "--no-snapshot"); self.assertEqual(rc, 3, out)
        self.assertIn("FIREWALL_SHARED=%s\tvpn\tweb-1 (not on this Mac)\n" % fid, out); self.assertEqual(self.calls("POST"), [])

    def test_a_rule_from_only_some_addresses_is_the_owners_at_each(self):
        """as on Lightsail: allowed is a rule that lets all of IPv4 in; one for exactly the port from only some addresses is left and
        said (VPN Sync's own, narrowed since, too); one from some addresses for a range says nothing of the port; ::/0 alone gets IPv4"""
        said = lambda port, frm, fw: "  UDP %s is allowed only from %s in the %s: left as it is. Open it there for everyone if devices elsewhere should connect.\n" % (port, frm, fw)
        report = [["test -x", 0, ""], ["vpn-report show", 0, "REPORT\t1\nEND\n"], ["vpn-status", 0, STATUS]]
        # Hetzner
        self.on("hetzner"); self.ssh(report)
        fw = hzfw([hzrule("tcp", 22), dict(hzrule("tcp", "1-65535"), source_ips=["10.0.0.0/16"]), dict(hzrule("udp", 51820), source_ips=["::/0"]),
                   dict(hzrule("udp", 8444), source_ips=["203.0.113.7/32"]), dict(hzrule("udp", 8445, "VPN Sync: TUIC"), source_ips=["198.51.100.0/24"])])
        answers = {"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": fw, "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}}
        self.cloud(answers); rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([r[-1] for r in self.set_rules()], [{"description": "VPN Sync: OpenVPN", "direction": "in", "protocol": "tcp", "port": "443", "source_ips": ["0.0.0.0/0", "::/0"]},
                                                             {"description": "VPN Sync: WireGuard", "direction": "in", "protocol": "udp", "port": "51820", "source_ips": ["0.0.0.0/0", "::/0"]}])
        self.assertIn(said(8444, "203.0.113.7/32", "Hetzner firewall “fw-7”"), out); self.assertIn(said(8445, "198.51.100.0/24", "Hetzner firewall “fw-7”"), out)
        self.cloud(answers); rc, out = self.run_cli("report", "tokyo", "--raw"); self.assertEqual(rc, 0, out)
        self.assertEqual([l for l in out.splitlines() if l.startswith("FW")], ["FW\topenvpn\ttcp\t443\tclosed", "FW\twireguard\tudp\t51820\tclosed", "FW\thysteria2\tudp\t8444\trestricted", "FW\ttuic\tudp\t8445\trestricted"])
        self.cloud(answers); rc, out = self.run_cli("cloud", "firewall", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([l.split("\t")[3:] for l in out.splitlines() if l.startswith("RULE")], [["22", "other", "open"], ["1-65535", "other", "restricted"], ["51820", "other", "open6"], ["8444", "other", "restricted"], ["8445", "vpn-sync", "restricted"]])
        # with IPv6 on: a port open for IPv4 only gets its IPv6 side
        self.put(self.conf + "/tokyo.ipv6", "2001:db8::9\n"); self.ssh([["vpn-status", 0, "SNAPSHOT\t1\nPORT\topenvpn\ttcp\t443\n"]])
        self.cloud(dict(answers, **{"GET /firewalls/7": hzfw([hzrule("tcp", 22), dict(hzrule("tcp", 443), source_ips=["0.0.0.0/0"])])}))
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("Hetzner firewall: opened TCP 443 for IPv6 too (OpenVPN)", out)
        self.assertEqual([r[-1] for r in self.set_rules()], [{"description": "VPN Sync: OpenVPN", "direction": "in", "protocol": "tcp", "port": "443", "source_ips": ["::/0"]}])
        # all of IPv4, and only some IPv6 addresses: that IPv6 list is the owner's, left as it is (no ::/0 rule beside it)
        self.cloud(dict(answers, **{"GET /firewalls/7": hzfw([hzrule("tcp", 22), dict(hzrule("tcp", 443), source_ips=["0.0.0.0/0", "2001:db8::/32"])])}))
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual(self.set_rules(), [])
        self.assertIn("TCP 443 is allowed only from 0.0.0.0/0, 2001:db8::/32 in the Hetzner firewall “fw-7”: left as it is", out)
        os.remove(self.conf + "/tokyo.ipv6")
        # a port move to one the owner narrowed: said before anything changes, once; nothing added; the move goes on
        self.ports_moves(); self.cloud(dict(answers, **{"GET /firewalls/7": hzfw([hzrule("tcp", 22), hzrule("udp", 51820, "VPN Sync: WireGuard"), dict(hzrule("udp", 51999), source_ips=["203.0.113.7/32"])])}))
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
        self.assertEqual(out.count(said(51999, "203.0.113.7/32", "Hetzner firewall “fw-7”")), 1, out)
        self.assertLess(out.index(said(51999, "203.0.113.7/32", "Hetzner firewall “fw-7”")), out.index("CHANGED="))
        (closed,) = self.set_rules(); self.assertEqual([r["port"] for r in closed], ["22", "51999"]); self.assertIn("CHANGED=wireguard udp 51999", out)
        # DigitalOcean
        self.on("digitalocean"); self.ssh(report)
        fid = "fb6045f1-cf1d-4ca3-bfac-18832663025b"
        dofw = {"id": fid, "name": "vpn", "status": "succeeded", "droplet_ids": [42], "tags": [], "inbound_rules": [
            {"protocol": "tcp", "ports": "22", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}, {"protocol": "tcp", "ports": "all", "sources": {"tags": ["office"]}},
            {"protocol": "udp", "ports": "51820", "sources": {"addresses": ["::/0"]}},
            {"protocol": "udp", "ports": "8444", "sources": {"addresses": ["203.0.113.7/32", "198.51.100.0/24", "192.0.2.0/24", "192.0.2.9/32"]}},
            {"protocol": "udp", "ports": "8445", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}]}
        self.cloud({"GET /droplets/42": do(), "GET /firewalls?per_page=200&page=1": page("firewalls", [dofw], None, "digitalocean"), "POST /firewalls/%s/rules" % fid: {"status": 204, "body": None}})
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([c[2]["inbound_rules"][0]["ports"] for c in self.calls("POST")], ["443", "51820"])
        self.assertIn(said(8444, "203.0.113.7/32, 198.51.100.0/24, 192.0.2.0/24 and 1 more", "DigitalOcean firewall “vpn”"), out); self.assertIn("UDP 8445 already allowed", out)
        # Vultr: an open rule for IPv6 isn't added again
        self.on("vultr", VID); self.ssh(report)
        vrule = lambda i, t, proto, port, net, size, src="": {"id": i, "ip_type": t, "action": "accept", "protocol": proto, "port": port, "subnet": net, "subnet_size": size, "source": src, "notes": ""}
        rules = [vrule(1, "v4", "tcp", "22", "0.0.0.0", 0), vrule(2, "v4", "tcp", "443", "", 0, "cloudflare"), vrule(3, "v6", "udp", "51820", "::", 0),
                 vrule(4, "v4", "udp", "8444", "203.0.113.7", 32), vrule(5, "v4", "udp", "8445", "0.0.0.0", 0), vrule(6, "v6", "udp", "8445", "::", 0)]
        answers = {"GET /instances/" + VID: vu(group=GID), "GET /firewalls/" + GID: {"firewall_group": {"id": GID, "description": "vpn", "instance_count": 1, "rule_count": 6, "max_rule_count": 50}},
                   "GET /firewalls/%s/rules?per_page=500" % GID: page("firewall_rules", rules, None, "vultr"), "POST /firewalls/%s/rules" % GID: {"status": 201, "body": {"firewall_rule": {"id": 9}}}}
        self.cloud(answers); rc, out = self.run_cli("ports", "open", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertEqual([(c[2]["ip_type"], c[2]["port"]) for c in self.calls("POST")], [("v4", "51820")]); self.assertNotIn("open for IPv4 only", out)
        self.assertIn("  TCP 443 is allowed only from cloudflare in the Vultr firewall “vpn”", out); self.assertIn(said(8444, "203.0.113.7/32", "Vultr firewall “vpn”"), out)
        self.cloud(answers); rc, out = self.run_cli("report", "tokyo", "--raw"); self.assertEqual(rc, 0, out)
        self.assertEqual([l for l in out.splitlines() if l.startswith("FW")], ["FW\topenvpn\ttcp\t443\trestricted", "FW\twireguard\tudp\t51820\tclosed", "FW\thysteria2\tudp\t8444\trestricted", "FW\ttuic\tudp\t8445\topen"])

    def test_who_else_a_firewall_guards_is_never_taken_for_nobody(self):
        """a read that fails is no "no other servers": DigitalOcean's firewalls of a whole account on stdin (more than an
        argument may hold), a Hetzner label selector, a Vultr group whose count isn't there"""
        # DigitalOcean: another firewall of the account with a name longer than an argument may be
        self.on("digitalocean"); self.ports_moves()
        fid = "fb6045f1-cf1d-4ca3-bfac-18832663025b"
        fw = {"id": fid, "name": "vpn", "status": "succeeded", "droplet_ids": [], "tags": ["vpn"], "inbound_rules": [{"protocol": "tcp", "ports": "22", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}]}
        big = {"id": "0b6045f1-cf1d-4ca3-bfac-18832663025c", "name": "x" * (1100 * 1024), "status": "succeeded", "droplet_ids": [99], "tags": [], "inbound_rules": []}
        self.cloud({"GET /droplets/42": do(tags=["vpn"]), "GET /firewalls?per_page=200&page=1": page("firewalls", [fw, big], None, "digitalocean"),
                    "GET /droplets?per_page=200&page=1": page("droplets", [do(tags=["vpn"])["droplet"], dict(do(tags=["vpn"])["droplet"], id=77, name="web-1")], None, "digitalocean"),
                    "POST /firewalls/%s/rules" % fid: {"status": 204, "body": None}})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 3, out[-2000:])
        self.assertIn("FIREWALL_SHARED=%s\tvpn\tweb-1 (not on this Mac)\n" % fid, out); self.assertEqual(self.calls("POST"), [])
        # Hetzner: a label selector guards whatever has the label, those to come too, even when today it is only this server
        self.on("hetzner"); self.ports_moves()
        self.cloud({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22)], servers=(), selector=("env=vpn", (42,))),
                    "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 3, out)
        self.assertIn("FIREWALL_SHARED=7\tfw-7\tservers labelled env=vpn\n", out); self.assertEqual(self.set_rules(), [])
        self.assertEqual(self.asked(), ["GET /servers/42", "GET /firewalls/7"])         # (no other server to name)
        # Vultr: a group that doesn't say how many it guards
        self.on("vultr", VID); self.ports_moves()
        self.cloud({"GET /instances/" + VID: vu(group=GID), "GET /firewalls/" + GID: {"firewall_group": {"id": GID, "description": "vpn", "rule_count": 1}},
                    "GET /firewalls/%s/rules?per_page=500" % GID: page("firewall_rules", [], None, "vultr")})
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 1, out)
        self.assertIn("couldn't read tokyo's Vultr firewall (an answer this doesn't understand); nothing changed", out); self.assertEqual(self.calls("POST"), [])

    def test_uninstalls_yes_is_its_own_and_never_a_shared_firewalls(self):
        """the apps and the menu always pass --yes to server uninstall: a firewall that guards others too keeps its ports, and says so"""
        self.on("hetzner"); self.put(self.conf + "/tokyo.sub-ports", " 80 8446\n"); self.put(self.conf + "/tokyo.ssh-port", "8447\n")
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, "What goes:\n"], ["vpn-status", 0, "SNAPSHOT\t1\n"], ["vpn-uninstall", 0, "gone\n"]])
        fw = hzfw([hzrule("tcp", 22), hzrule("tcp", 80, "VPN Sync: subscriptions"), hzrule("tcp", 8446, "VPN Sync: subscriptions"), hzrule("tcp", 8447, "VPN Sync: second SSH port")], servers=(42, 43))
        self.cloud({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": fw, "GET /servers?per_page=50&page=1": page("servers", [hz()["server"], dict(hz()["server"], id=43, name="web-1")]),
                    "POST /firewalls/7/actions/set_rules": {"status": 201, "body": {}}})
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.set_rules(), []); self.assertIn("FIREWALL_SHARED=7\tfw-7\tweb-1 (not on this Mac)\n", out)
        self.assertIn("Hetzner firewall: TCP 8446 left open (close it in the Hetzner console if nothing else needs it)", out); self.assertNotIn("again with --yes", out)
        # (VPNSYNC_YES, given on purpose, is a yes)
        self.put(self.conf + "/tokyo.sub-ports", "8446\n")
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes", more={"VPNSYNC_YES": "1"}); self.assertEqual(rc, 0, out); self.assertEqual(len(self.set_rules()), 1)

    def test_the_stand_in_refuses_what_a_provider_would(self):
        """the stand-in's own check: bodies of a shape a provider refuses are refused here too, and noted"""
        def send(method, url, body):
            r = subprocess.run([FAKE + "/curl", "-X", method, "--data-binary", json.dumps(body), "-w", "\n%{http_code}", url], input="",
                               stdout=subprocess.PIPE, universal_newlines=True, env=dict(os.environ, FAKE=self.fake))
            return r.stdout.rsplit("\n", 1)[-1]
        hz_, do_, vu_ = "https://api.hetzner.cloud/v1/firewalls/7/actions/set_rules", "https://api.digitalocean.com/v2/firewalls/x/rules", "https://api.vultr.com/v2/firewalls/x/rules"
        ok = [(hz_, {"rules": [{"direction": "in", "protocol": "tcp", "port": "22", "source_ips": ["0.0.0.0/0"]}, {"direction": "out", "protocol": "icmp", "destination_ips": ["::/0"]}]}),
              (do_, {"inbound_rules": [{"protocol": "udp", "ports": "51820", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}]}),
              (vu_, {"ip_type": "v6", "protocol": "udp", "subnet": "::", "subnet_size": 0, "port": "51820", "notes": "x"})]
        bad = [(hz_, [{"direction": "in", "protocol": "tcp", "port": "22", "source_ips": ["0.0.0.0/0"]}]), (hz_, {"rules": [], "more": 1}),
               (hz_, {"rules": [{"direction": "in", "protocol": "tcp", "port": "22"}]}), (hz_, {"rules": [{"direction": "up", "protocol": "tcp", "port": "22", "source_ips": ["0.0.0.0/0"]}]}),
               (hz_, {"rules": [{"direction": "in", "protocol": "udp", "source_ips": ["0.0.0.0/0"]}]}), (hz_, {"rules": [{"direction": "in", "protocol": "tcp", "port": "22", "source_ips": ["0.0.0.0/0"], "id": 1}]}),
               (do_, {"inbound_rules": [{"protocol": "udp", "ports": "1", "sources": ["0.0.0.0/0"]}]}), (do_, {"inbound_rules": [{"protocol": "udp", "ports": "1", "sources": {"ips": ["0.0.0.0/0"]}}]}),
               (do_, {"inbound_rules": [{"protocol": "udp", "ports": "1"}]}), (do_, {"rules": []}), (do_, {}),
               (vu_, {"ip_type": "v5", "protocol": "udp", "subnet": "::", "subnet_size": 0}), (vu_, {"ip_type": "v4", "protocol": "udp", "subnet": "0.0.0.0", "subnet_size": "0"}),
               (vu_, {"ip_type": "v4", "protocol": "udp", "subnet": "0.0.0.0"}), (vu_, {"ip_type": "v4", "protocol": "udp", "subnet": "0.0.0.0", "subnet_size": 0, "note": "x"})]
        self.assertEqual([send("POST", u, b) for u, b in ok], ["404"] * 3)
        self.assertEqual([send("POST", u, b) for u, b in bad], ["422"] * len(bad))
        self.assertEqual(len(self.get(self.fake + "/cloud.bad").splitlines()), len(bad)); os.remove(self.fake + "/cloud.bad")

    def test_a_firewall_given_to_tags_without_the_droplets_listed_guards_others(self):
        """CFW_PY itself: a firewall given to tags whose droplets weren't listed names them among the others"""
        code = re.search(r"\nCFW_PY='\n(.*?)\n'\n", self.get(CLI), re.S).group(1)
        fw = {"id": "fb6045f1-cf1d-4ca3-bfac-18832663025b", "name": "vpn", "droplet_ids": [], "tags": ["web", "vpn"], "inbound_rules": []}
        r = subprocess.run(["/usr/bin/python3", "-I", "-c", code, "digitalocean", "42", "", ""], input=json.dumps(do(tags=["vpn"])) + json.dumps([fw]),
                           stdout=subprocess.PIPE, universal_newlines=True, check=True)
        self.assertEqual(json.loads(r.stdout)["firewalls"][0]["others"], ["droplets tagged vpn, web"])

    def test_digitalocean_takes_away_only_the_rule_as_it_added_it(self):
        """a note is a rule VPN Sync added only while that rule is as it added it; a DELETE has that rule in it and nothing else"""
        self.on("digitalocean")
        fid = "fb6045f1-cf1d-4ca3-bfac-18832663025b"
        mine = {"protocol": "udp", "ports": "51820", "sources": {"addresses": ["::/0", "0.0.0.0/0"]}}
        owners = {"protocol": "udp", "ports": "51820", "sources": {"addresses": ["198.51.100.4/32"], "tags": ["office"]}}
        for rules, deleted in (([mine, owners], [{"inbound_rules": [{"protocol": "udp", "ports": "51820", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}]}]),
                               ([owners], []), ([dict(mine, sources={"addresses": ["0.0.0.0/0", "::/0"], "droplet_ids": [77]})], [])):
            fw = {"id": fid, "name": "vpn", "status": "succeeded", "droplet_ids": [42], "tags": [],
                  "inbound_rules": [{"protocol": "tcp", "ports": "22", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}] + rules}
            added = dict(fw, inbound_rules=fw["inbound_rules"] + [{"protocol": "udp", "ports": "51999", "sources": {"addresses": ["0.0.0.0/0", "::/0"]}}])
            self.put(self.conf + "/cloud-rules", "digitalocean\t%s\tudp\t51820\ndigitalocean\t%s\ttcp\t443\n" % (fid, "0b6045f1-cf1d-4ca3-bfac-18832663025c"))
            self.ports_moves(); self.cloud({"GET /droplets/42": do(), "GET /firewalls?per_page=200&page=1": [page("firewalls", [f], None, "digitalocean") for f in (fw, fw, added)],
                                            "POST /firewalls/%s/rules" % fid: {"status": 204, "body": None}, "DELETE /firewalls/%s/rules" % fid: {"status": 204, "body": None}})
            rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
            self.assertEqual([c[2] for c in self.calls("DELETE")], deleted, rules)
            # (the notes of rules that are no longer as they were added, and of firewalls that are gone, are dropped)
            self.assertEqual(self.get(self.conf + "/cloud-rules"), "digitalocean\t%s\tudp\t51999\n" % fid)
            if not deleted: self.assertIn("UDP 51820 is allowed by a rule VPN Sync didn't add; left as it is", out)

    def test_vultr_adds_a_rule_for_each_kind_of_address(self):
        self.on("vultr", VID); self.ports_moves()
        rules = [{"id": 1, "ip_type": "v4", "action": "accept", "protocol": "tcp", "port": "22", "subnet": "0.0.0.0", "subnet_size": 0, "source": "", "notes": ""},
                 {"id": 2, "ip_type": "v4", "action": "accept", "protocol": "udp", "port": "51820", "subnet": "0.0.0.0", "subnet_size": 0, "source": "", "notes": "VPN Sync: WireGuard"},
                 {"id": 3, "ip_type": "v6", "action": "accept", "protocol": "udp", "port": "51820", "subnet": "::", "subnet_size": 0, "source": "", "notes": "VPN Sync: WireGuard"}]
        answers = {"GET /instances/" + VID: vu(group="5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c"), "GET /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c": {"firewall_group": {"id": "5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c", "description": "vpn", "instance_count": 1, "rule_count": 3, "max_rule_count": 50}},
                   "GET /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules?per_page=500": page("firewall_rules", rules, None, "vultr"), "POST /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules": {"status": 201, "body": {"firewall_rule": {"id": 4}}},
                   "DELETE /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules/2": {"status": 204, "body": None}, "DELETE /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules/3": {"status": 204, "body": None}}
        self.cloud(answers)
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
        self.assertEqual([c[2] for c in self.calls("POST")], [{"ip_type": "v4", "protocol": "udp", "subnet": "0.0.0.0", "subnet_size": 0, "port": "51999", "notes": "VPN Sync: WireGuard"},
                                                              {"ip_type": "v6", "protocol": "udp", "subnet": "::", "subnet_size": 0, "port": "51999", "notes": "VPN Sync: WireGuard"}])
        self.assertEqual([c[1] for c in self.calls("DELETE")], ["/firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules/2", "/firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c/rules/3"])
        # a group of several instances: refused without a yes, the others named
        answers["GET /firewalls/5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c"]["firewall_group"]["instance_count"] = 3
        answers["GET /instances?per_page=500"] = page("instances", [vu(group="5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c")["instance"], dict(vu(group="5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c")["instance"], id="9c1d0e2f-0000-4000-8000-00000000000a", label="lab-1")], None, "vultr")
        self.ports_moves(); self.cloud(answers); rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 3, out)
        self.assertIn("FIREWALL_SHARED=5e3c6c1a-8d2f-4b7e-9a1c-2f4d6e8a0b1c\tvpn\tlab-1 (not on this Mac), 1 more\n", out); self.assertEqual(self.calls("POST"), [])
        # with VPNSYNC_YES as with --yes
        self.ports_moves(); self.cloud(answers); rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot", more={"VPNSYNC_YES": "1"}); self.assertEqual(rc, 0, out)
        self.assertEqual(len(self.calls("POST")), 2)

    def test_the_report_has_the_firewall(self):
        self.on("hetzner")
        self.ssh([["test -x", 0, ""], ["vpn-report show", 0, "REPORT\t1\nEND\n"], ["vpn-status", 0, STATUS]])
        self.cloud({"GET /servers/42": hz(fws=(7,)), "GET /firewalls/7": hzfw([hzrule("tcp", 22), hzrule("tcp", 443), hzrule("udp", 8000, None) | {"port": "8000-8500"}])})
        rc, out = self.run_cli("report", "tokyo", "--raw"); self.assertEqual(rc, 0, out)
        self.assertEqual([l for l in out.splitlines() if l.startswith("FW")], ["FW\topenvpn\ttcp\t443\topen", "FW\twireguard\tudp\t51820\tclosed", "FW\thysteria2\tudp\t8444\topen", "FW\ttuic\tudp\t8445\topen"])
        self.assertTrue(out.endswith("END\n"))


def hzs(sid=4242, ip="203.0.113.50", status="initializing"):
    """a Hetzner server, as it is just after the request that makes it"""
    return {"server": {"id": sid, "name": "newbox", "status": status, "public_net": {"ipv4": {"ip": ip}, "firewalls": []}, "location": {"name": "fsn1"}}}


def dos(ip=None, status="new", did=777):
    return {"droplet": {"id": did, "name": "newbox", "status": status, "tags": [], "region": {"slug": "sgp1"},
                        "networks": {"v4": [{"ip_address": ip, "type": "public"}] if ip else []}}}


TID, AID = "lhins-abc12345", "ace0706b2ac4454d984295a94213a0b1"       # a Lighthouse instance's id, a Simple Application Server's
HID, HPROJ, HSG = "72a270de-665a-4f46-8d64-24ad6edccdd2", "0a1b2c3d" * 4, "b88fdd7e-fe03-4e3f-ab64-1e5e1f8de0d9"       # Huawei: an ECS server, a region's project, a security group


def hw(status="ACTIVE", ip="203.0.113.7", flexus=True, **more):
    """a Huawei Cloud server (a Flexus L instance's, unless flexus is False), as ECS has it"""
    nets = [{"version": "4", "addr": "172.31.0.9", "OS-EXT-IPS:type": "fixed"}] + ([{"version": "4", "addr": ip, "OS-EXT-IPS:type": "floating"}] if ip else [])
    return dict({"id": HID, "name": "tokyo-1", "status": status, "addresses": {"vpc-1": nets}, "security_groups": [{"id": HSG, "name": "sg-default-smb"}],
                 "OS-EXT-AZ:availability_zone": "ap-southeast-3a", "OS-EXT-STS:task_state": None, "key_name": None,
                 "metadata": {"charging_mode": "1", "lockSource": "hcss", "lockSourceId": "65dea8d23005da564c78d9d2", "lockScene": "OTHER_SVC_LOCK=changeos,resize,delete"} if flexus else {"charging_mode": "0"}}, **more)


def hwrule(proto, ports, note="", prefix="0.0.0.0/0", n=1, **more):
    """a rule of a Huawei security group, as VPC lists it"""
    return dict({"id": "%08d-0000-4000-8000-000000000000" % n, "security_group_id": HSG, "direction": "ingress", "protocol": proto, "ethertype": "IPv6" if ":" in str(prefix) else "IPv4",
                 "multiport": ports, "remote_ip_prefix": prefix, "remote_group_id": None, "action": "allow", "priority": 1, "description": note, "enabled": True}, **more)


def tc(state="RUNNING", ip="203.0.113.7", **more):
    """a Tencent Lighthouse instance, as DescribeInstances has it"""
    return dict({"InstanceId": TID, "InstanceName": "tokyo-1", "InstanceState": state, "PublicAddresses": [ip] if ip else None, "PrivateAddresses": ["10.0.4.9"],
                 "Zone": "ap-singapore-1", "BundleId": "bundle2022_gen_02", "InstanceChargeType": "PREPAID", "ExpiredTime": "2027-01-21T04:00:00Z", "LatestOperationState": "SUCCESS"}, **more)


def al(status="Running", ip="203.0.113.7", **more):
    """an Alibaba Simple Application Server, as ListInstances has it"""
    return dict({"InstanceId": AID, "InstanceName": "tokyo-1", "Status": status, "PublicIpAddress": ip, "InnerIpAddress": "172.16.0.9", "RegionId": "ap-southeast-1",
                 "PlanId": "swas.s2.c2m1s40b3t04", "ChargeType": "PrePaid", "ExpiredTime": "2027-01-21T04:00:00Z", "BusinessStatus": "Normal"}, **more)


class Keyed(CLI_):
    """Tencent Cloud and Alibaba Cloud: a key pair, signed requests, a region to each server. Stand-ins (KEYED), never the real ones"""
    PIDS = {"tencent": "ap-singapore:" + TID, "alibaba": "ap-southeast-1:" + AID}

    def on(self, provider, name="tokyo", key=True, extra=""):
        self.server(name, extra="PROVIDER=%s\nPROVIDER_ID=%s\n%s" % (provider, self.PIDS[provider], extra))
        if key: self.put(self.fake + "/keychain-vpn-sync-" + provider, KEYS[provider][1]); self.put(self.fake + "/keychain-vpn-sync-%s.account" % provider, KEYS[provider][0])

    def api(self, answers):
        self.put(self.fake + "/keyed.json", json.dumps(answers)); self.put(self.fake + "/keyed.log", "")
        for f in os.listdir(self.fake):
            if f.startswith("seq-"): os.remove(self.fake + "/" + f)

    def calls(self, action=None):
        out = [json.loads(l) for l in self.log("keyed")]
        return [c for c in out if action is None or c[2] == action]

    def asked(self):
        return [c[2] for c in self.calls()]

    def assertKeySafe(self, provider, out=""):
        """signed with the saved key each time; its secret nowhere in curl's arguments nor in what was printed (KEYED checks what curl was told)"""
        self.assertTrue(self.calls()); self.assertEqual({c[4] for c in self.calls()}, {KEYS[provider][0]})
        self.assertNotIn(KEYS[provider][1], "".join(self.log("curl")) + out)

    # ---- the signatures, against the providers' own published examples

    def sign(self, provider, host, region, action, req, key, at, nonce="", edit=None, more=()):
        src = re.search(r"^KEYED_SIGN_PY='\n(.*?)^'$", self.get(CLI), re.M | re.S).group(1)
        if edit: self.assertIn(edit[0], src); src = src.replace(*edit)
        r = subprocess.run(["/usr/bin/python3", "-I", "-c", src, provider, host, region, action, req, *more], input="%s\n%s\n" % key, capture_output=True, text=True,
                           env=dict(os.environ, VPNSYNC_SIGN_AT=str(at), VPNSYNC_SIGN_NONCE=nonce))
        self.assertEqual(r.returncode, 0, r.stderr); return r.stdout

    def test_the_signatures_are_the_ones_the_providers_publish(self):
        # Tencent Cloud's signature v3 page: its example request and time (the page's own key isn't written here, as GitHub's secret scanning takes it for a real one: its published signature (72e4…5168) was reproduced with it, and this is the same request's with a key of ours)
        # (the example's body is signed as it is written there, spaces and all; ours is written without them)
        body = '{"Limit": 1, "Filters": [{"Values": ["\\u672a\\u547d\\u540d"], "Name": "instance-name"}]}'
        out = self.sign("tencent", "cvm.tencentcloudapi.com", "ap-guangzhou", "DescribeInstances", body, ("VPNSYNCTESTKEYID0000000001", "TestSecretKey0000000000000000000001"), 1551113065,
                        edit=('body = json.dumps(json.loads(req or "{}"), separators=(",", ":"))', "body = req"))
        self.assertIn('header = "Authorization: TC3-HMAC-SHA256 Credential=VPNSYNCTESTKEYID0000000001/2019-02-25/cvm/tc3_request, SignedHeaders=content-type;host, '
                      'Signature=8d299437e29f0f85bf51e77173304d2d90c89560c5cc0b19635547364fc4cab0"', out)
        self.assertEqual(out.splitlines()[:2], ["https://cvm.tencentcloudapi.com/", body]); self.assertIn('header = "X-TC-Timestamp: 1551113065"', out)
        # Alibaba Cloud's V3 signature page: RunInstances of ECS at 2023-10-26T10:22:32Z
        out = self.sign("alibaba", "ecs.cn-shanghai.aliyuncs.com", "cn-shanghai", "RunInstances", '{"RegionId":"cn-shanghai","ImageId":"win2019_1809_x64_dtc_zh-cn_40G_alibase_20230811.vhd"}',
                        ("YourAccessKeyId", "YourAccessKeySecret"), 1698315752, "3156853299f313e23d1673dc12e1703d", edit=('"x-acs-version": "2020-06-01"', '"x-acs-version": "2014-05-26"'))
        self.assertIn('header = "Authorization: ACS3-HMAC-SHA256 Credential=YourAccessKeyId,SignedHeaders=host;x-acs-action;x-acs-content-sha256;x-acs-date;x-acs-signature-nonce;x-acs-version,'
                      'Signature=06563a9e1b43f5dfe96b81484da74bceab24a1d853912eee15083a6f0f3283c0"', out)
        self.assertEqual(out.splitlines()[:2], ["https://ecs.cn-shanghai.aliyuncs.com/?ImageId=win2019_1809_x64_dtc_zh-cn_40G_alibase_20230811.vhd&RegionId=cn-shanghai", ""])
        # neither key is in what the signer prints
        self.assertNotIn("TestSecretKey0000000000000000000001", out); self.assertNotIn("YourAccessKeySecret", out)

    # ---- the key

    def test_a_key_is_an_id_and_a_secret_and_is_tried_before_it_is_saved(self):
        for p, label in (("tencent", "Tencent Cloud"), ("alibaba", "Alibaba Cloud")):
            self.api({"tencent DescribeRegions": {"TotalCount": 1, "RegionSet": [{"Region": "ap-singapore", "RegionName": "Singapore", "RegionState": "AVAILABLE"}]},
                      "alibaba ListRegions": {"Regions": [{"RegionId": "ap-southeast-1", "LocalName": "Singapore", "RegionEndpoint": "swas.ap-southeast-1.aliyuncs.com"}]}})
            rc, out = self.run_cli("cloud", "token", "status", p); self.assertEqual((rc, out.splitlines()[0]), (0, "TOKEN\t%s\tnone" % p))
            for bad in ("", KEYS[p][0] + "\n", "short\n" + KEYS[p][1] + "\n", KEYS[p][0] + "\nwith spaces in it and \"quotes\"\n"):
                rc, out = self.run_cli("cloud", "token", "set", p, stdin=bad); self.assertEqual(rc, 1, out); self.assertIn("doesn't look like a %s key" % label, out)
            self.assertEqual(self.calls(), [])
            rc, out = self.run_cli("cloud", "token", "set", p, stdin="%s\n%s\n" % KEYS[p]); self.assertEqual(rc, 0, out); self.assertIn("saved the %s key" % label, out); self.assertIn("takes it", out)
            self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-" + p), KEYS[p][1]); self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-%s.account" % p), KEYS[p][0])
            self.assertKeySafe(p, out)
            rc, out = self.run_cli("cloud", "token", "status", p); self.assertEqual(out.splitlines()[0], "TOKEN\t%s\tsaved" % p)
            # another key, which the provider doesn't know: nothing is saved, and the one saved before stays
            rc, out = self.run_cli("cloud", "token", "set", p, stdin="%s\n%s\n" % (KEYS[p][0][:-4] + "Wr0n", KEYS[p][1])); self.assertEqual(rc, 1, out)
            self.assertIn("%s refused the key" % label, out); self.assertIn("nothing was saved; the key saved before stays", out)
            self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-%s.account" % p), KEYS[p][0])
            rc, out = self.run_cli("cloud", "token", "remove", p); self.assertEqual(rc, 0, out); self.assertIn("removed the %s key" % label, out)
            self.assertFalse(os.path.exists(self.fake + "/keychain-vpn-sync-" + p))

    # ---- a server's settings, its state, stop and start

    def test_a_server_there_is_its_region_and_its_id(self):
        self.server("tokyo")
        for p, word in (("tencent", "Lighthouse"), ("alibaba", "Simple Application Server")):
            for bad in (self.PIDS[p].split(":")[1], "Not-A-Region:" + self.PIDS[p].split(":")[1], self.PIDS[p].split(":")[0] + ":42", "42"):
                rc, out = self.run_cli("server", "edit", "tokyo", "--provider", p, "--provider-id", bad); self.assertEqual(rc, 1, out); self.assertIn(word, out)
            rc, out = self.run_cli("server", "edit", "tokyo", "--provider", p, "--provider-id", self.PIDS[p]); self.assertEqual(rc, 0, out)
            self.assertIn("PROVIDER=%s\nPROVIDER_ID=%s\n" % (p, self.PIDS[p]), self.get(self.conf + "/tokyo.conf"))
            rc, out = self.run_cli("server", "list", "--json"); self.assertEqual(rc, 0, out); one = json.loads(out)["servers"][0]; self.assertEqual((one["provider"], one["provider_id"]), (p, self.PIDS[p]))

    def test_state_stop_and_start(self):
        for p, one, stop, start, stopped in (("tencent", {"tencent DescribeInstances": {"TotalCount": 1, "InstanceSet": [tc()]}}, "StopInstances", "StartInstances", {"TotalCount": 1, "InstanceSet": [tc("STOPPED")]}),
                                             ("alibaba", {"alibaba ListInstances": {"TotalCount": 1, "Instances": [al()]}}, "StopInstance", "StartInstance", {"TotalCount": 1, "Instances": [al("Stopped")]})):
            self.on(p); self.api(dict(one, **{"%s %s" % (p, stop): {}, "%s %s" % (p, start): {}}))
            rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("STATE=running\nIP=203.0.113.7\nSTATIC_IP=yes\n", out)
            region, iid = self.PIDS[p].split(":")
            self.assertEqual([c[1] for c in self.calls()], [region]); self.assertKeySafe(p, out)
            want = {"InstanceIds": [iid]} if p == "tencent" else {"RegionId": region, "InstanceIds": [iid]}
            self.assertEqual(self.calls()[0][3], want)
            rc, out = self.run_cli("cloud", "stop", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("REQUESTED=stop", out)
            self.assertEqual(self.calls(stop)[0][3], {"InstanceIds": [iid]} if p == "tencent" else {"RegionId": region, "InstanceId": iid})
            self.api({list(one)[0]: stopped, "%s %s" % (p, start): {}})
            rc, out = self.run_cli("cloud", "start", "tokyo", "--keep-ports"); self.assertEqual(rc, 0, out); self.assertIn("REQUESTED=start", out); self.assertIn("STATE=stopped", out)
            self.assertEqual(self.asked(), [start, list(one)[0].split()[1]])
            # no such instance there; a key that may not; a wrong key
            for answer, text in (({"TotalCount": 0}, "not found"), ({"error": {"Code": "UnauthorizedOperation.NoPermission" if p == "tencent" else "Forbidden.RAM", "Message": "no"}, "status": 403}, "the key isn't allowed to do this"),
                                 ({"error": {"Code": "AuthFailure.SecretIdNotFound" if p == "tencent" else "InvalidAccessKeyId.NotFound", "Message": "no such key"}, "status": 404}, "refused the key")):
                self.api({list(one)[0]: answer})
                rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn(text, out); self.assertNotIn(KEYS[p][1], out)
            os.remove(self.conf + "/tokyo.conf")


class KeyedMore(Keyed):
    """the firewall, snapshots, the data allowance, the list and delete, at Tencent Cloud and Alibaba Cloud"""
    test_the_signatures_are_the_ones_the_providers_publish = test_a_key_is_an_id_and_a_secret_and_is_tried_before_it_is_saved = None
    test_a_server_there_is_its_region_and_its_id = test_state_stop_and_start = None
    ports_moves = Cloud.ports_moves
    ONE = {"tencent": {"tencent DescribeInstances": {"TotalCount": 1, "InstanceSet": [tc()]}}, "alibaba": {"alibaba ListInstances": {"TotalCount": 1, "Instances": [al(CreationTime="2026-03-09T04:00:00Z")]}}}

    @staticmethod
    def rules(p, *them):
        """a firewall's rules as the provider lists them: (protocol, port, description[, from])"""
        if p == "tencent":
            return {"TotalCount": len(them), "FirewallVersion": 3, "FirewallRuleSet": [
                {"Protocol": r[0], "Port": r[1], "CidrBlock": r[3] if len(r) > 3 else "0.0.0.0/0", "Action": "ACCEPT", "FirewallRuleDescription": r[2], "AppType": "Custom"} for r in them]}
        return {"TotalCount": len(them), "FirewallRules": [
            {"RuleId": "%032x" % (i + 1), "RuleProtocol": r[0], "Port": r[1].replace("-", "/"), "SourceCidrIp": r[3] if len(r) > 3 else "0.0.0.0/0", "Policy": "accept", "Remark": r[2], "InstanceId": AID} for i, r in enumerate(them)]}

    def test_a_port_change_opens_the_new_one_and_closes_only_its_own_rule(self):
        for p, lst, add, rm, label in (("tencent", "DescribeFirewallRules", "CreateFirewallRules", "DeleteFirewallRules", "Tencent Cloud"), ("alibaba", "ListFirewallRules", "CreateFirewallRules", "DeleteFirewallRule", "Alibaba Cloud")):
            region, iid = self.PIDS[p].split(":")
            self.on(p); self.ports_moves()
            self.api(dict(self.ONE[p], **{"%s %s" % (p, lst): self.rules(p, ("TCP", "22", ""), ("TCP", "443", "web"), ("UDP", "51820", "VPN Sync: WireGuard")), "%s %s" % (p, add): {}, "%s %s" % (p, rm): {}}))
            rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
            self.assertIn("%s firewall: opened UDP 51999" % label, out); self.assertIn("%s firewall: closed UDP 51820" % label, out)
            added, gone = self.calls(add)[0][3], self.calls(rm)[0][3]
            if p == "tencent":
                self.assertEqual(added, {"InstanceId": iid, "FirewallRules": [{"Protocol": "UDP", "Port": "51999", "CidrBlock": "0.0.0.0/0", "Action": "ACCEPT", "FirewallRuleDescription": "VPN Sync: WireGuard"}]})
                self.assertEqual(gone, {"InstanceId": iid, "FirewallRules": [{"Protocol": "UDP", "Port": "51820", "CidrBlock": "0.0.0.0/0", "Action": "ACCEPT", "FirewallRuleDescription": "VPN Sync: WireGuard"}]})
            else:
                self.assertEqual(added, {"RegionId": region, "InstanceId": iid, "FirewallRules": [{"RuleProtocol": "UDP", "Port": "51999", "SourceCidrIp": "0.0.0.0/0", "Remark": "VPN Sync: WireGuard"}]})
                self.assertEqual(gone, {"RegionId": region, "InstanceId": iid, "RuleId": "%032x" % 3})
            self.assertKeySafe(p, out)
            # a rule someone else made for the old port is left, and one for the new port is enough as it is; a rule for
            # every port (Tencent's ALL, Alibaba's 1/65535) covers the new one too
            for there in ((("UDP", "51820", "mine"), ("UDP", "51999", "")), (("UDP", "51820", "mine"), ("ALL" if p == "tencent" else "TCP+UDP", "ALL" if p == "tencent" else "1-65535", "everything"))):
                self.ports_moves(); self.api(dict(self.ONE[p], **{"%s %s" % (p, lst): self.rules(p, ("TCP", "22", ""), *there)}))
                rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
                self.assertEqual(self.calls(add) + self.calls(rm), []); self.assertIn("UDP 51999 is already allowed", out); self.assertIn("UDP 51820 is allowed by a rule VPN Sync didn't add; left as it is", out)
            # one that lets only some addresses in is the owner's choice
            self.ports_moves(); self.api(dict(self.ONE[p], **{"%s %s" % (p, lst): self.rules(p, ("TCP", "22", ""), ("UDP", "51999", "office", "198.51.100.0/24"))}))
            rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out); self.assertEqual(self.calls(add), []); self.assertIn("198.51.100.0/24", out)
            if p == "tencent":
                # a rule for IPv6 only (no CidrBlock, an Ipv6CidrBlock) doesn't let IPv4 in: the port is still opened
                six = self.rules(p, ("TCP", "22", ""), ("UDP", "51999", "six")); six["FirewallRuleSet"][1].pop("CidrBlock"); six["FirewallRuleSet"][1]["Ipv6CidrBlock"] = "::/0"
                self.ports_moves(); self.api(dict(self.ONE[p], **{"%s %s" % (p, lst): six, "%s %s" % (p, add): {}}))
                rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out); self.assertEqual(len(self.calls(add)), 1, out); self.assertIn("Tencent Cloud firewall: opened UDP 51999", out)
            os.remove(self.conf + "/tokyo.conf")

    def test_snapshots_keep_the_newest(self):
        for p in ("tencent", "alibaba"):
            region, iid = self.PIDS[p].split(":"); tag = iid if p == "tencent" else iid[:8]
            names = ["vpnsync-%s-20261201-000000-ports" % tag, "vpnsync-%s-20261202-000000-install" % tag]
            if p == "tencent":
                snaps = {"TotalCount": 3, "SnapshotSet": [{"SnapshotId": "lhsnap-aaaa1111", "SnapshotName": names[0], "SnapshotState": "NORMAL", "CreatedTime": "2026-12-01T00:00:00Z", "DiskSize": 50},
                                                          {"SnapshotId": "lhsnap-bbbb2222", "SnapshotName": names[1], "SnapshotState": "NORMAL", "CreatedTime": "2026-12-02T00:00:00Z", "DiskSize": 50},
                                                          {"SnapshotId": "lhsnap-cccc3333", "SnapshotName": "by hand", "SnapshotState": "NORMAL", "CreatedTime": "2026-12-03T00:00:00Z", "DiskSize": 50}]}
                answers = {"tencent CreateInstanceSnapshot": {"SnapshotId": "lhsnap-dddd4444"}, "tencent DescribeSnapshots": snaps, "tencent DeleteSnapshots": {}}
                make, rm, old = "CreateInstanceSnapshot", "DeleteSnapshots", {"SnapshotIds": ["lhsnap-aaaa1111"]}
            else:
                snaps = {"TotalCount": 3, "Snapshots": [{"SnapshotId": "s-bp1aaaa1111aaaa", "SnapshotName": names[0], "Status": "Accomplished", "CreationTime": "2026-12-01T00:00:00Z", "InstanceId": iid},
                                                        {"SnapshotId": "s-bp1bbbb2222bbbb", "SnapshotName": names[1], "Status": "accomplished", "CreationTime": "2026-12-02T00:00:00Z", "InstanceId": iid},
                                                        {"SnapshotId": "s-bp1cccc3333cccc", "SnapshotName": "by-hand", "Status": "accomplished", "CreationTime": "2026-12-03T00:00:00Z", "InstanceId": iid}]}
                answers = {"alibaba ListDisks": {"Disks": [{"DiskId": "d-bp14wq0149cpp2xy0001", "DiskType": "System", "Size": 40}]}, "alibaba CreateSnapshot": {"SnapshotId": "s-bp1dddd4444dddd"},
                           "alibaba ListSnapshots": snaps, "alibaba DeleteSnapshot": {}}
                make, rm, old = "CreateSnapshot", "DeleteSnapshot", {"RegionId": region, "SnapshotId": "s-bp1aaaa1111aaaa"}
            self.on(p); self.api(answers)
            rc, out = self.run_cli("cloud", "snapshots", "tokyo"); self.assertEqual(rc, 0, out)
            self.assertEqual([l.split("\t")[1] for l in out.splitlines() if l.startswith("SNAPSHOT")], names[::-1]); self.assertNotIn("by", out)
            rc, out = self.run_cli("cloud", "snapshot", "tokyo", "a-long-reason-for-it"); self.assertEqual(rc, 0, out)
            name = self.calls(make)[0][3]["SnapshotName"]; self.assertRegex(name, r"^vpnsync-%s-\d{8}-\d{6}-a-long-rea" % tag); self.assertLessEqual(len(name), 60 if p == "tencent" else 50)
            if p == "alibaba": self.assertEqual(self.calls(make)[0][3]["DiskId"], "d-bp14wq0149cpp2xy0001")
            else: self.assertEqual(self.calls("DescribeSnapshots")[0][3], {"Filters": [{"Name": "instance-id", "Values": [iid]}], "Limit": 100})
            self.assertEqual([c[3] for c in self.calls(rm)], [old]); self.assertIn("deleted the older snapshot " + names[0], out); self.assertKeySafe(p, out)
            os.remove(self.conf + "/tokyo.conf")

    def test_the_data_allowance(self):
        G = 1024 ** 3; now = datetime.datetime.now(datetime.timezone.utc)
        iso = lambda d: d.strftime("%Y-%m-%dT%H:%M:%SZ")
        self.on("tencent"); start, end = now - datetime.timedelta(days=10), now + datetime.timedelta(days=20)
        self.api(dict(self.ONE["tencent"], **{"tencent DescribeInstancesTrafficPackages": {"TotalCount": 1, "InstanceTrafficPackageSet": [{"InstanceId": TID, "TrafficPackageSet": [
            {"TrafficPackageId": "old", "TrafficUsed": 99 * G, "TrafficPackageTotal": 500 * G, "TrafficOverflow": 0, "StartTime": iso(start - datetime.timedelta(days=30)), "EndTime": iso(start), "Status": "NETWORK_NORMAL"},
            {"TrafficPackageId": "now", "TrafficUsed": 30 * G, "TrafficPackageTotal": 500 * G, "TrafficPackageRemaining": 470 * G, "TrafficOverflow": 0, "StartTime": iso(start), "EndTime": iso(end), "Status": "NETWORK_NORMAL"}]}]}}))
        rc, out = self.run_cli("cloud", "allowance", "tokyo"); self.assertEqual(rc, 0, out); kv = dict(l.split("=", 1) for l in out.splitlines() if "=" in l)
        self.assertEqual((kv["ALLOWANCE_GB"], kv["OUT"], kv["USED"], kv["COUNTS"]), ("500", str(30 * G), str(30 * G), "out")); self.assertNotIn("OVER", kv)
        self.assertEqual((int(kv["MONTH_START"]), int(kv["MONTH_END"])), (int(start.replace(microsecond=0).timestamp()), int(end.replace(microsecond=0).timestamp())))
        self.assertAlmostEqual(int(kv["PROJECTED"]) / G, 90, delta=2); self.assertIn("30.0 GB of 500 GB used this month (6%)", out); self.assertIn("at Tencent Cloud only data out counts", out)
        self.assertEqual(self.calls("DescribeInstancesTrafficPackages")[0][3], {"InstanceIds": [TID]})
        os.remove(self.conf + "/tokyo.conf"); self.on("alibaba")
        self.api(dict(self.ONE["alibaba"], **{"alibaba ListInstancesTrafficPackages": {"InstanceTrafficPackageUsages": [{"InstanceId": AID, "TrafficUsed": 410 * G, "TrafficPackageTotal": 400 * G, "TrafficPackageRemaining": 0, "TrafficOverflow": 10 * G}]}}))
        rc, out = self.run_cli("cloud", "allowance", "tokyo"); self.assertEqual(rc, 0, out); kv = dict(l.split("=", 1) for l in out.splitlines() if "=" in l)
        self.assertEqual((kv["ALLOWANCE_GB"], kv["USED"], kv["OVER"]), ("400", str(410 * G), str(10 * G))); self.assertIn("10.0 GB over the allowance already, which Alibaba Cloud bills by the GB", out)
        # its month turns on the day of the month the server was made on (the 9th, 04:00 UTC)
        s, e = datetime.datetime.fromtimestamp(int(kv["MONTH_START"]), datetime.timezone.utc), datetime.datetime.fromtimestamp(int(kv["MONTH_END"]), datetime.timezone.utc)
        self.assertEqual((s.day, s.hour, e.day), (9, 4, 9)); self.assertTrue(s <= now < e); self.assertTrue(27 < (e - s).days < 32)
        self.assertEqual(self.calls("ListInstancesTrafficPackages")[0][3], {"RegionId": "ap-southeast-1", "InstanceIds": [AID]})

    def test_the_list_asks_every_region(self):
        self.server("tokyo", extra="PROVIDER=tencent\nPROVIDER_ID=%s\n" % self.PIDS["tencent"]); self.put(self.fake + "/keychain-vpn-sync-tencent", KEYS["tencent"][1]); self.put(self.fake + "/keychain-vpn-sync-tencent.account", KEYS["tencent"][0])
        self.api({"tencent DescribeRegions": {"TotalCount": 3, "RegionSet": [{"Region": r, "RegionName": r, "RegionState": "AVAILABLE"} for r in ("ap-singapore", "ap-tokyo", "ap-beijing")]},
                  "tencent DescribeInstances ap-singapore": {"TotalCount": 1, "InstanceSet": [tc()]}, "tencent DescribeInstances ap-tokyo": {"TotalCount": 1, "InstanceSet": [tc(InstanceId="lhins-zzzz9999", InstanceName="other\tone", Zone="ap-tokyo-2")]},
                  "tencent DescribeInstances ap-beijing": {"error": {"Code": "AuthFailure.InvalidRegion", "Message": "not open"}}})
        rc, out = self.run_cli("cloud", "list", "tencent"); self.assertEqual(rc, 0, out)
        self.assertEqual(sorted(l for l in out.splitlines() if l.startswith("SERVER")), ["SERVER\tap-singapore:lhins-abc12345\ttokyo-1\t203.0.113.7\trunning\tap-singapore-1\ttokyo",
                                                                                      "SERVER\tap-tokyo:lhins-zzzz9999\tother one\t203.0.113.7\trunning\tap-tokyo-2\t-"])
        self.assertEqual(sorted(c[1] for c in self.calls("DescribeInstances")), ["ap-beijing", "ap-singapore", "ap-tokyo"])
        # no region answers: the first one's reason
        self.api({"tencent DescribeRegions": {"TotalCount": 1, "RegionSet": [{"Region": "ap-singapore", "RegionState": "AVAILABLE"}]}, "tencent DescribeInstances": {"error": {"Code": "UnauthorizedOperation", "Message": "no"}}})
        rc, out = self.run_cli("cloud", "list", "tencent"); self.assertEqual(rc, 1, out); self.assertIn("couldn't list Tencent Cloud's servers", out)
        self.put(self.fake + "/keychain-vpn-sync-alibaba", KEYS["alibaba"][1]); self.put(self.fake + "/keychain-vpn-sync-alibaba.account", KEYS["alibaba"][0])
        self.api({"alibaba ListRegions": {"Regions": [{"RegionId": "ap-southeast-1", "LocalName": "Singapore", "RegionEndpoint": "swas.ap-southeast-1.aliyuncs.com"}]}, "alibaba ListInstances": {"TotalCount": 1, "PageNumber": 1, "Instances": [al()]}})
        rc, out = self.run_cli("cloud", "list", "alibaba"); self.assertEqual(rc, 0, out); self.assertEqual(out.strip(), "SERVER\tap-southeast-1:%s\ttokyo-1\t203.0.113.7\trunning\tap-southeast-1\t-" % AID)
        self.assertEqual(self.calls("ListInstances")[0][3], {"RegionId": "ap-southeast-1", "PageNumber": "1", "PageSize": "100"})

    def test_delete_returns_a_tencent_instance_and_terminates_it(self):
        self.on("tencent", extra="")
        snap = {"TotalCount": 1, "SnapshotSet": [{"SnapshotId": "lhsnap-aaaa1111", "SnapshotName": "vpnsync-%s-20261201-000000-ports" % TID, "SnapshotState": "NORMAL", "CreatedTime": "2026-12-01T00:00:00Z", "DiskSize": 50}]}
        base = {"tencent DescribeInstances": [{"TotalCount": 1, "InstanceSet": [tc(ip="203.0.113.1")]}], "tencent DescribeSnapshots": snap,
                "tencent DescribeInstancesReturnable": {"TotalCount": 1, "InstanceReturnableSet": [{"InstanceId": TID, "IsReturnable": True, "ReturnFailCode": 0, "ReturnFailMessage": ""}]}}
        self.api(base)
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--dry-run"); self.assertEqual(rc, 0, out)
        for line in ("PROVIDER=tencent", "REMOTE_NAME=tokyo-1", "IP=203.0.113.1", "STATE=running", "SNAPSHOTS=1"): self.assertIn(line + "\n", out)
        self.assertIn("returned to Tencent Cloud, which refunds the days not used by its own rules", out); self.assertNotIn("LOCAL_IP", out)
        self.assertEqual([a for a in self.asked() if a in ("IsolateInstances", "TerminateInstances")], [])
        rc, out = self.run_cli("cloud", "delete", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("add --confirm tokyo", out)
        self.api(dict(base, **{"tencent DescribeInstances": [{"TotalCount": 1, "InstanceSet": [tc(ip="203.0.113.1")]}, {"TotalCount": 1, "InstanceSet": [tc("STOPPING", ip="203.0.113.1")]}, {"TotalCount": 1, "InstanceSet": [tc("SHUTDOWN", ip="203.0.113.1")]}],
                               "tencent IsolateInstances": {}, "tencent TerminateInstances": {}, "tencent DeleteSnapshots": {}}))
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--snapshots", "--confirm", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
        acts = [a for a in self.asked() if a in ("IsolateInstances", "TerminateInstances", "DeleteSnapshots")]; self.assertEqual(acts, ["IsolateInstances", "TerminateInstances", "DeleteSnapshots"])
        self.assertEqual(self.calls("IsolateInstances")[0][3], {"InstanceIds": [TID], "IsolateDataDisk": True}); self.assertEqual(self.calls("TerminateInstances")[0][3], {"InstanceIds": [TID]})
        self.assertIn("DELETED=yes\n", out); self.assertNotIn("_LEFT", out); self.assertNotIn("RETURNED_ONLY", out); self.assertFalse(os.path.exists(self.conf + "/tokyo.conf")); self.assertKeySafe("tencent", out)
        # one Tencent doesn't take back; a key that may not; one returned that can't be terminated yet
        self.on("tencent"); self.api(dict(base, **{"tencent DescribeInstancesReturnable": {"InstanceReturnableSet": [{"InstanceId": TID, "IsReturnable": False, "ReturnFailCode": 2, "ReturnFailMessage": "The resource has expired"}]}}))
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("doesn't take tokyo-1 back (The resource has expired)", out); self.assertNotIn("IsolateInstances", self.asked())
        self.api(dict(base, **{"tencent IsolateInstances": {"error": {"Code": "UnauthorizedOperation.NoPermission", "Message": "no"}}}))
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("DENIED=delete\n", out); self.assertIn("nothing was deleted", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))
        self.api(dict(base, **{"tencent IsolateInstances": {}, "tencent TerminateInstances": {"error": {"Code": "UnsupportedOperation.InvalidInstanceState", "Message": "not SHUTDOWN yet"}}}))
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo", more={"VPNSYNC_POLL": "0"}); self.assertEqual(rc, 0, out)
        self.assertIn("RETURNED_ONLY=yes\n", out); self.assertIn("DELETED=yes\n", out); self.assertIn("SNAPSHOTS_LEFT=1\n", out); self.assertFalse(os.path.exists(self.conf + "/tokyo.conf"))

    def test_alibaba_has_no_delete_and_says_where_it_is_done(self):
        self.on("alibaba"); self.api(self.ONE["alibaba"])
        for args in (("--dry-run",), ("--confirm", "tokyo")):
            rc, out = self.run_cli("cloud", "delete", "tokyo", *args); self.assertEqual(rc, 1, out)
            self.assertIn("UNSUPPORTED=delete\n", out); self.assertIn("Alibaba Cloud's API has no way to delete", out); self.assertIn("vpn-sync cloud console tokyo", out)
        self.assertEqual(self.calls(), []); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))

    def test_the_policies_and_the_console(self):
        for p, word in (("tencent", "lighthouse:DescribeInstances"), ("alibaba", "swas-open:ListInstances")):
            rc, out = self.run_cli("cloud", "policy", p); self.assertEqual(rc, 0, out); self.assertIn(word, out)
            json.loads(out[out.index("{"):out.rindex("}") + 1])
        self.on("alibaba"); self.put(self.fake + "/open.log", "")
        for currency, site in (("USD", "alibabacloud.com"), ("CNY", "aliyun.com")):
            self.api({"alibaba ListPlans": {"Plans": [{"PlanId": "swas.s2.c2m1s40b3t04", "Currency": currency, "OriginPrice": "9"}]}})
            rc, out = self.run_cli("cloud", "console", "tokyo"); self.assertEqual(rc, 0, out)
            self.assertIn("https://swasnext.console.%s/servers/ap-southeast-1/%s" % (site, AID), out + "".join(self.log("open")))


class KeyedMake(Keyed):
    """regions, sizes and buying a server at Tencent Cloud and Alibaba Cloud (stand-ins: nothing is ever bought)"""
    test_the_signatures_are_the_ones_the_providers_publish = test_a_key_is_an_id_and_a_secret_and_is_tried_before_it_is_saved = None
    test_a_server_there_is_its_region_and_its_id = test_state_stop_and_start = None
    REGIONS = {"tencent": {"TotalCount": 2, "RegionSet": [{"Region": "ap-singapore", "RegionName": "Southeast Asia (Singapore)", "RegionState": "AVAILABLE", "IsChinaMainland": False},
                                                         {"Region": "ap-beijing", "RegionName": "North China (Beijing)", "RegionState": "AVAILABLE", "IsChinaMainland": True},
                                                         {"Region": "ap-closed", "RegionName": "Closed", "RegionState": "UNAVAILABLE"}]},
               "alibaba": {"Regions": [{"RegionId": "ap-southeast-1", "LocalName": "Singapore", "RegionEndpoint": "swas.ap-southeast-1.aliyuncs.com"}, {"RegionId": "cn-hongkong", "LocalName": "China (Hong Kong)"}]}}
    BUNDLES = {"TotalCount": 3, "BundleSet": [
        {"BundleId": "bundle2022_gen_02", "CPU": 2, "Memory": 2, "SystemDiskSize": 50, "MonthlyTraffic": 500, "InternetMaxBandwidthOut": 5, "BundleSalesState": "AVAILABLE", "SupportLinuxUnixPlatform": True, "BundleTypeDescription": "General",
         "Price": {"InstancePrice": {"Currency": "USD", "OriginalBundlePrice": 60, "OriginalPrice": 60, "Discount": 66.23, "DiscountPrice": 39.74}}},
        {"BundleId": "bundle2022_gen_01", "CPU": 1, "Memory": 1, "SystemDiskSize": 25, "MonthlyTraffic": 1024, "BundleSalesState": "AVAILABLE", "SupportLinuxUnixPlatform": True, "BundleTypeDescription": "General",
         "Price": {"InstancePrice": {"Currency": "USD", "OriginalPrice": 5.0}}},
        {"BundleId": "bundle_sold", "CPU": 1, "Memory": 1, "SystemDiskSize": 25, "MonthlyTraffic": 100, "BundleSalesState": "SOLD_OUT", "Price": {"InstancePrice": {"Currency": "USD", "OriginalPrice": 1}}}]}
    PLANS = {"Plans": [{"PlanId": "swas.s2.c2m1s40b3t04", "Core": 2, "Memory": 1, "DiskSize": 40, "Bandwidth": 200, "Flow": 400, "Currency": "USD", "OriginPrice": "9", "SupportPlatform": "Linux,Windows"},
                       {"PlanId": "swas.s2.c2m2s60b4t06", "Core": 2, "Memory": 2, "DiskSize": 60, "Bandwidth": 200, "Flow": 2048, "Currency": "USD", "OriginPrice": "15.5", "SupportPlatform": "Linux"},
                       {"PlanId": "swas.win", "Core": 2, "Memory": 4, "DiskSize": 60, "Flow": 600, "Currency": "USD", "OriginPrice": "20", "SupportPlatform": "Windows"}]}
    BLUEPRINTS = {"TotalCount": 3, "BlueprintSet": [{"BlueprintId": "lhbp-deb12abc", "OsName": "Debian 12.0 64bit", "BlueprintState": "NORMAL", "Platform": "DEBIAN"},
                                                    {"BlueprintId": "lhbp-ubu22abc", "OsName": "Ubuntu Server 22.04 LTS 64bit", "BlueprintState": "NORMAL", "Platform": "UBUNTU"},
                                                    {"BlueprintId": "lhbp-ubu24abc", "OsName": "Ubuntu Server 24.04 LTS 64bit", "BlueprintState": "NORMAL", "Platform": "UBUNTU"}]}
    IMAGES = {"Images": [{"ImageId": "a" * 32, "ImageName": "Debian-12.5", "ImageType": "system", "Platform": "Linux"}, {"ImageId": "b" * 32, "ImageName": "Ubuntu-24.04", "ImageType": "system", "Platform": "Linux"}]}

    def make(self, *more, **how): return CloudMake.make(self, *more, **how)

    def setUp(self):
        super().setUp()
        for p in ("tencent", "alibaba"): self.put(self.fake + "/keychain-vpn-sync-" + p, KEYS[p][1]); self.put(self.fake + "/keychain-vpn-sync-%s.account" % p, KEYS[p][0])
        self.pub = self.get(self.key + ".pub").split()[:2]
        self.put(self.fake + "/keyscan.out", "203.0.113.50 %s %s\n" % tuple(self.pub))

    def tencent(self, **more):
        new = dict(InstanceId="lhins-new00001", InstanceName="newbox")
        answers = {"tencent DescribeRegions": self.REGIONS["tencent"], "tencent DescribeBundles": self.BUNDLES, "tencent DescribeBlueprints": self.BLUEPRINTS, "tencent ImportKeyPair": {"KeyId": "lhkp-key00001"},
                   "tencent CreateInstances": {"InstanceIdSet": ["lhins-new00001"]}, "tencent AssociateInstancesKeyPairs": {}, "tencent StartInstances": {},
                   "tencent DescribeInstances": [{"TotalCount": 0, "InstanceSet": []}, {"TotalCount": 1, "InstanceSet": [tc("PENDING", ip=None, **new)]}, {"TotalCount": 1, "InstanceSet": [tc(ip="203.0.113.50", **new)]},
                                                 {"TotalCount": 1, "InstanceSet": [tc("STOPPING", ip="203.0.113.50", LatestOperationState="OPERATING", **new)]}, {"TotalCount": 1, "InstanceSet": [tc("STOPPED", ip="203.0.113.50", **new)]},
                                                 {"TotalCount": 1, "InstanceSet": [tc(ip="203.0.113.50", **new)]}]}
        answers.update({"tencent " + k: v for k, v in more.items()}); self.api(answers)

    def alibaba(self, **more):
        new = dict(InstanceId="c" * 32, InstanceName="newbox")
        answers = {"alibaba ListRegions": self.REGIONS["alibaba"], "alibaba ListPlans": self.PLANS, "alibaba ListImages": self.IMAGES, "alibaba ImportKeyPair": {"KeyPairName": "x"},
                   "alibaba CreateInstances": {"InstanceIds": ["c" * 32]}, "alibaba UpdateInstanceAttribute": {}, "alibaba AttachKeyPair": {"TotalCount": 1, "FailCount": 0, "Results": [{"Success": True, "InstanceId": "c" * 32, "Code": "200"}]},
                   "alibaba RebootInstance": {}, "alibaba ListInstances": [{"TotalCount": 0, "Instances": []}, {"TotalCount": 1, "Instances": [al("Pending", ip="", **new)]}, {"TotalCount": 1, "Instances": [al(ip="203.0.113.50", **new)]},
                                                                           {"TotalCount": 1, "Instances": [al("Starting", ip="203.0.113.50", **new)]}, {"TotalCount": 1, "Instances": [al(ip="203.0.113.50", **new)]}]}
        answers.update({"alibaba " + k: v for k, v in more.items()}); self.api(answers)

    def test_regions_and_sizes(self):
        self.tencent(); rc, out = self.run_cli("cloud", "regions", "tencent")
        self.assertEqual((rc, out.splitlines()), (0, ["ap-singapore     Southeast Asia (Singapore)", "ap-beijing       North China (Beijing)"]))
        rc, out = self.run_cli("cloud", "sizes", "tencent", "--region", "ap-singapore")
        self.assertEqual((rc, out.splitlines()), (0, ["bundle2022_gen_01  1 vCPU, 1 GB RAM, 25 GB disk, 1 TB traffic; 5.00 USD a month (General)", "bundle2022_gen_02  2 vCPU, 2 GB RAM, 50 GB disk, 500 GB traffic; 39.74 USD a month (General)"]))
        self.assertEqual(self.calls("DescribeBundles")[0][1], "ap-singapore")
        rc, out = self.run_cli("cloud", "sizes", "tencent"); self.assertEqual(rc, 1); self.assertIn("which region?", out)
        self.alibaba(); rc, out = self.run_cli("cloud", "regions", "alibaba"); self.assertEqual(out.splitlines(), ["ap-southeast-1   Singapore", "cn-hongkong      China (Hong Kong)"])
        rc, out = self.run_cli("cloud", "sizes", "alibaba", "--region", "ap-southeast-1")
        self.assertEqual((rc, out.splitlines()), (0, ["swas.s2.c2m1s40b3t04 2 vCPU, 1 GB RAM, 40 GB disk, 400 GB traffic; 9.00 USD a month", "swas.s2.c2m2s60b4t06 2 vCPU, 2 GB RAM, 60 GB disk, 2 TB traffic; 15.50 USD a month"]))
        self.assertEqual(self.calls("ListPlans")[0][1:4], ["ap-southeast-1", "ListPlans", {"RegionId": "ap-southeast-1"}]); self.assertKeySafe("alibaba", out)

    def test_a_dry_run_shows_the_month_that_would_be_paid_and_buys_nothing(self):
        for p, region, size, price in (("tencent", "ap-singapore", "bundle2022_gen_02", "39.74 USD"), ("alibaba", "ap-southeast-1", "swas.s2.c2m1s40b3t04", "9.00 USD")):
            getattr(self, p)(); rc, out = self.make("--dry-run", provider=p, region=region, size=size, yes=False); self.assertEqual(rc, 0, out)
            self.assertIn("A month of it is paid at once", out); self.assertIn("  Price      %s a month" % price, out); self.assertIn("paid now, for the first month", out); self.assertIn("a new RSA key", out); self.assertIn("dry run: nothing was made", out)
            self.assertEqual([a for a in self.asked() if a in ("CreateInstances", "ImportKeyPair")], []); self.assertEqual(os.listdir(self.conf + "/keys") if os.path.isdir(self.conf + "/keys") else [], [])
            # nobody to ask, and no --yes: nothing is bought
            getattr(self, p)(); rc, out = self.make(provider=p, region=region, size=size, yes=False); self.assertEqual(rc, 1, out); self.assertIn("nobody can be asked", out); self.assertNotIn("CreateInstances", self.asked())
        # a size or a region that isn't there, and no Ubuntu 24.04 image: nothing is bought
        self.tencent(); rc, out = self.make(provider="tencent", region="ap-singapore", size="bundle_sold"); self.assertEqual(rc, 1); self.assertIn("isn't a size of Tencent Cloud that can be made in ap-singapore", out)
        rc, out = self.make(provider="tencent", region="ap-nowhere", size="bundle2022_gen_02"); self.assertEqual(rc, 1); self.assertIn("isn't a region of Tencent Cloud", out)
        self.tencent(DescribeBlueprints={"TotalCount": 1, "BlueprintSet": self.BLUEPRINTS["BlueprintSet"][:2]}); rc, out = self.make(provider="tencent", region="ap-singapore", size="bundle2022_gen_02")
        self.assertEqual(rc, 1); self.assertIn("Tencent Cloud lists no Ubuntu 24.04 image in ap-singapore: nothing was made", out); self.assertNotIn("CreateInstances", self.asked())

    def test_tencent_buys_it_binds_the_key_and_starts_it_again(self):
        self.tencent(); rc, out = self.make(provider="tencent", region="ap-singapore", size="bundle2022_gen_02"); self.assertEqual(rc, 0, out)
        made = self.calls("CreateInstances"); self.assertEqual(len(made), 1); body = made[0][3]; token = body.pop("ClientToken")
        self.assertEqual(body, {"BundleId": "bundle2022_gen_02", "BlueprintId": "lhbp-ubu24abc", "InstanceName": "newbox", "InstanceCount": 1, "InstanceChargePrepaid": {"Period": 1, "RenewFlag": "NOTIFY_AND_MANUAL_RENEW"}})
        self.assertRegex(token, r"^vpnsync-newbox-\d+$"); self.assertEqual(made[0][1], "ap-singapore")
        key = self.calls("ImportKeyPair")[0][3]; self.assertRegex(key["KeyName"], r"^vs_\d{10}_newbox$"); self.assertLessEqual(len(key["KeyName"]), 25); self.assertTrue(key["PublicKey"].startswith("ssh-rsa "))
        self.assertEqual(self.calls("AssociateInstancesKeyPairs")[0][3], {"InstanceIds": ["lhins-new00001"], "KeyIds": ["lhkp-key00001"]})
        acts = [a for a in self.asked() if a in ("ImportKeyPair", "CreateInstances", "AssociateInstancesKeyPairs", "StartInstances")]
        self.assertEqual(acts, ["ImportKeyPair", "CreateInstances", "AssociateInstancesKeyPairs", "StartInstances"])       # (the key first: one Tencent doesn't take is known before anything is paid)
        conf = self.get(self.conf + "/newbox.conf"); self.assertIn("PROVIDER=tencent\nPROVIDER_ID=ap-singapore:lhins-new00001\n", conf); self.assertIn("SSH_USER=ubuntu\n", conf); self.assertIn("HOST=203.0.113.50\n", conf)
        self.assertIn("bought: the instance newbox at Tencent Cloud (id ap-singapore:lhins-new00001) in ap-singapore, paid for a month", out); self.assertKeySafe("tencent", out)
        # a long name with a - in it: the key's name stays one Tencent takes
        self.tencent(); rc, out = self.make(provider="tencent", name="my-very-long-server-name", region="ap-singapore", size="bundle2022_gen_02", extra={"VPNSYNC_CREATE_TRIES": "0"})
        self.assertRegex(self.calls("ImportKeyPair")[0][3]["KeyName"], r"^vs_\d{10}_my_very_lon$")

    def test_alibaba_buys_it_names_it_binds_the_key_and_restarts_it(self):
        self.alibaba(); rc, out = self.make(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04"); self.assertEqual(rc, 0, out)
        made = self.calls("CreateInstances"); self.assertEqual(len(made), 1); body = made[0][3]; token = body.pop("ClientToken"); self.assertRegex(token, r"^vpnsync-newbox-\d+$")
        self.assertEqual(body, {"RegionId": "ap-southeast-1", "ImageId": "b" * 32, "PlanId": "swas.s2.c2m1s40b3t04", "Period": "1", "AutoRenew": "false", "Amount": "1"})
        key = self.calls("ImportKeyPair")[0][3]; self.assertRegex(key["KeyPairName"], r"^vpnsync-newbox-\d+$"); self.assertTrue(key["PublicKeyBody"].startswith("ssh-rsa "))
        self.assertEqual(self.calls("UpdateInstanceAttribute")[0][3], {"RegionId": "ap-southeast-1", "InstanceId": "c" * 32, "InstanceName": "newbox"})
        self.assertEqual(self.calls("AttachKeyPair")[0][3], {"RegionId": "ap-southeast-1", "InstanceIds.1": "c" * 32, "KeyPairName": key["KeyPairName"]})
        acts = [a for a in self.asked() if a in ("ImportKeyPair", "CreateInstances", "UpdateInstanceAttribute", "AttachKeyPair", "RebootInstance")]
        self.assertEqual(acts, ["ImportKeyPair", "CreateInstances", "UpdateInstanceAttribute", "AttachKeyPair", "RebootInstance"])
        conf = self.get(self.conf + "/newbox.conf"); self.assertIn("PROVIDER=alibaba\nPROVIDER_ID=ap-southeast-1:%s\n" % ("c" * 32), conf); self.assertIn("SSH_USER=root\n", conf); self.assertKeySafe("alibaba", out)

    def test_a_refusal_buys_nothing_and_a_failure_afterwards_says_what_exists(self):
        # no money, a key that may not, a key Tencent doesn't take: nothing exists, and the key made here is gone again
        for answer, words in (({"CreateInstances": {"error": {"Code": "FailedOperation.InsufficientBalance", "Message": "Insufficient account balance"}}}, "Tencent Cloud refused: FailedOperation.InsufficientBalance: Insufficient account balance. Nothing was made"),
                              ({"CreateInstances": {"error": {"Code": "UnauthorizedOperation.NoPermission", "Message": "no"}}}, "the key isn't allowed to do this"),
                              ({"ImportKeyPair": {"error": {"Code": "InvalidParameterValue.KeyPairPublicKeyMalformed", "Message": "bad key"}}}, "KeyPairPublicKeyMalformed: bad key. Nothing was made")):
            self.tencent(**answer); rc, out = self.make(provider="tencent", region="ap-singapore", size="bundle2022_gen_02"); self.assertEqual(rc, 1, out); self.assertIn(words, out)
            self.assertEqual([f for f in os.listdir(self.conf + "/keys") if f.startswith("newbox-")], []); self.assertFalse(os.path.exists(self.conf + "/newbox.conf")); self.assertEqual(len(self.calls("CreateInstances")), 0 if "ImportKeyPair" in answer else 1)
        self.alibaba(CreateInstances={"error": {"Code": "PaymentFailed", "Message": "Payment failed, possibly insufficient balance."}, "status": 403}); rc, out = self.make(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04")
        self.assertEqual(rc, 1, out); self.assertIn("Alibaba Cloud refused: PaymentFailed", out); self.assertIn("no instance was made", out)
        # bought, but the key couldn't be bound: it exists, is paid for, and that is said with what to do
        self.tencent(AssociateInstancesKeyPairs={"error": {"Code": "UnsupportedOperation.InvalidInstanceState", "Message": "wrong state"}}); rc, out = self.make(provider="tencent", region="ap-singapore", size="bundle2022_gen_02")
        self.assertEqual(rc, 1, out); self.assertIn("the SSH key couldn't be bound to newbox", out); self.assertIn("the instance newbox (id ap-singapore:lhins-new00001) in ap-singapore, address 203.0.113.50", out)
        self.assertIn("newbox doesn't have that key yet, so nothing can log in to it: bind the key to it in Tencent Cloud's console", out); self.assertFalse(os.path.exists(self.conf + "/newbox.conf"))
        self.assertEqual(len([f for f in os.listdir(self.conf + "/keys") if f.startswith("newbox-") and f.endswith(".pem")]), 1)
        # a name Tencent already has there: nothing is asked for
        self.tencent(DescribeInstances={"TotalCount": 1, "InstanceSet": [tc(InstanceName="NewBox")]}); rc, out = self.make(provider="tencent", region="ap-singapore", size="bundle2022_gen_02")
        self.assertEqual(rc, 1, out); self.assertIn("Tencent Cloud already has an instance called newbox", out); self.assertNotIn("CreateInstances", self.asked())

    def test_a_failure_that_may_have_gone_through_is_never_called_nothing_made(self):
        keys = lambda: [f for f in os.listdir(self.conf + "/keys") if f.startswith("newbox-") and f.endswith(".pem")]
        new, none = dict(InstanceId="c" * 32, InstanceName=""), {"TotalCount": 0, "Instances": []}
        # Alibaba fails at the request that buys (a 500): it is asked which servers it has, and the one that wasn't there before is the one bought
        fault = {"error": {"Code": "InternalError", "Message": "The request processing has failed due to some unknown error."}, "status": 500}
        self.alibaba(CreateInstances=fault, ListInstances=[none, {"TotalCount": 2, "Instances": [al(), al("Pending", ip="", **new)]}, {"TotalCount": 2, "Instances": [al(), al(ip="203.0.113.50", **new)]},
                                                         {"TotalCount": 1, "Instances": [al("Starting", ip="203.0.113.50", **new)]}, {"TotalCount": 1, "Instances": [al(ip="203.0.113.50", **new)]}])
        rc, out = self.make(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04"); self.assertEqual(rc, 1, out)       # (the first list had no server at all, so two are new: it can't tell which)
        self.assertIn("shows more than one new server in ap-southeast-1", out); self.assertNotIn("Nothing was made", out); self.assertEqual(len(keys()), 1); self.assertEqual(len(self.calls("CreateInstances")), 1)
        for f in keys(): os.remove(self.conf + "/keys/" + f); os.remove(self.conf + "/keys/" + f + ".pub")
        one = {"TotalCount": 1, "Instances": [al()]}
        self.alibaba(CreateInstances=fault, ListInstances=[one, {"TotalCount": 2, "Instances": [al(), al("Pending", ip="", **new)]}, {"TotalCount": 1, "Instances": [al(ip="203.0.113.50", **new)]},
                                                         {"TotalCount": 1, "Instances": [al("Starting", ip="203.0.113.50", **new)]}, {"TotalCount": 1, "Instances": [al(ip="203.0.113.50", **new)]}])
        rc, out = self.make(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04"); self.assertEqual(rc, 0, out)
        self.assertIn("asking Alibaba Cloud whether it has a new one in ap-southeast-1", out); self.assertIn("Alibaba Cloud has it: it was made, though its answer didn't say so", out)
        self.assertIn("PROVIDER_ID=ap-southeast-1:%s\n" % ("c" * 32), self.get(self.conf + "/newbox.conf")); self.assertEqual(len(self.calls("CreateInstances")), 1)
        os.remove(self.conf + "/newbox.conf")
        for f in keys(): os.remove(self.conf + "/keys/" + f); os.remove(self.conf + "/keys/" + f + ".pub")
        # and when it shows none: it may still be being made, the key made here is kept, and --json says it may exist
        self.alibaba(CreateInstances=fault, ListInstances=one); rc, out = self.make("--json", provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04"); self.assertEqual(rc, 1, out)
        doc = json.loads(out[out.index("{"):]); self.assertEqual((doc["created"], doc["may_exist"], doc["added_to_vpn_sync"]), (False, True, False)); self.assertIn("it may still be being made", doc["error"]); self.assertEqual(len(keys()), 1)
        for f in keys(): os.remove(self.conf + "/keys/" + f); os.remove(self.conf + "/keys/" + f + ".pub")
        # an answer nobody understands is the same; a refusal with a reason (a 4xx) is still nothing made
        self.alibaba(CreateInstances={"error": {"Code": "ServiceUnavailable", "Message": "busy"}, "status": 503}, ListInstances=one); rc, out = self.make(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04")
        self.assertEqual(rc, 1, out); self.assertNotIn("Nothing was made", out); self.assertEqual(len(keys()), 1)
        for f in keys(): os.remove(self.conf + "/keys/" + f); os.remove(self.conf + "/keys/" + f + ".pub")
        self.alibaba(CreateInstances={"error": {"Code": "InvalidPlanId.Malformed", "Message": "no such plan"}, "status": 400}, ListInstances=one); rc, out = self.make(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04")
        self.assertEqual(rc, 1, out); self.assertIn("Alibaba Cloud refused: InvalidPlanId.Malformed: no such plan. Nothing was made", out); self.assertEqual(keys(), []); self.assertEqual(self.asked().count("ListInstances"), 1)
        # Tencent's status is always 200: a code that isn't known for a refusal is asked about by the server's name
        for code, refusal in (("InternalError", False), ("FailedOperation.RequestError", False), ("InvalidParameterValue.BundleIdMalformed", True), ("ResourcesSoldOut.ZonesHasNoBundleConfigs", True), ("LimitExceeded.InstanceQuotaLimitExceeded", True)):
            self.tencent(CreateInstances={"error": {"Code": code, "Message": "x"}}, DescribeInstances={"TotalCount": 0, "InstanceSet": []}); rc, out = self.make(provider="tencent", region="ap-singapore", size="bundle2022_gen_02")
            self.assertEqual(rc, 1, out); self.assertEqual("Nothing was made" in out, refusal, code); self.assertEqual(len(keys()), 0 if refusal else 1, code); self.assertEqual(self.asked().count("DescribeInstances"), 1 if refusal else 4, code)
            for f in keys(): os.remove(self.conf + "/keys/" + f); os.remove(self.conf + "/keys/" + f + ".pub")
        self.tencent(CreateInstances={"error": {"Code": "InternalError", "Message": "x"}}); rc, out = self.make(provider="tencent", region="ap-singapore", size="bundle2022_gen_02", extra={"VPNSYNC_CREATE_TRIES": "0"})
        self.assertIn("Tencent Cloud has it: it was made, though its answer didn't say so", out); self.assertIn("id ap-singapore:lhins-new00001", out)

    def test_alibaba_buys_no_second_server_while_an_earlier_try_may_have_bought_one(self):
        ago = lambda m: (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=m)).strftime("%Y-%m-%dT%H:%M:%SZ")
        size = dict(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04")
        # a server made ten minutes ago that isn't one here (the earlier try's has no name yet): nothing is bought
        self.alibaba(ListInstances={"TotalCount": 1, "Instances": [al(InstanceId="d" * 32, InstanceName="", CreationTime=ago(10))]}); rc, out = self.make(**size); self.assertEqual(rc, 1, out)
        self.assertRegex(out, r"has a server in ap-southeast-1 that was made (10|11) minutes ago and isn't one of the servers here \(id ap-southeast-1:d{32}\): an earlier try may have bought it, so nothing was bought now")
        self.assertEqual([a for a in self.asked() if a in ("CreateInstances", "ImportKeyPair")], []); self.assertEqual([f for f in os.listdir(self.conf + "/keys") if f.startswith("newbox-")], [])
        # one that is a server here, an old one, and one that doesn't say when it was made don't stop it
        self.server("other", extra="PROVIDER=alibaba\nPROVIDER_ID=ap-southeast-1:%s\n" % ("d" * 32))
        for inst in (al(InstanceId="d" * 32, InstanceName="", CreationTime=ago(10)), al(InstanceId="e" * 32, InstanceName="old", CreationTime=ago(90)), al(InstanceId="e" * 32, InstanceName="old")):
            self.alibaba(ListInstances={"TotalCount": 1, "Instances": [inst]}); rc, out = self.make("--dry-run", **size); self.assertEqual(rc, 0, out); self.assertIn("dry run: nothing was made", out)
        # and a name it already has there
        self.alibaba(ListInstances={"TotalCount": 1, "Instances": [al(InstanceId="e" * 32, InstanceName="NewBox")]}); rc, out = self.make(**size); self.assertEqual(rc, 1, out)
        self.assertIn("Alibaba Cloud already has an instance called newbox (id ap-southeast-1:%s)" % ("e" * 32), out); self.assertNotIn("CreateInstances", self.asked())

    def test_no_price_is_never_bought_unasked(self):
        plans = {"Plans": [dict(self.PLANS["Plans"][0], OriginPrice=None)]}; plans["Plans"][0].pop("OriginPrice")
        self.alibaba(ListPlans=plans); rc, out = self.make(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04"); self.assertEqual(rc, 1, out)
        self.assertIn("Alibaba Cloud gives no price for swas.s2.c2m1s40b3t04, and a month of it would be paid at once: nothing was bought", out); self.assertEqual([a for a in self.asked() if a in ("CreateInstances", "ImportKeyPair")], [])
        self.alibaba(ListPlans=plans); rc, out = self.make("--dry-run", provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04"); self.assertEqual(rc, 0, out); self.assertIn("Price      Alibaba Cloud gives none", out)

    def test_the_key_counts_as_bound_only_once_the_restart_was_seen(self):
        new = dict(InstanceId="c" * 32, InstanceName="newbox"); run = {"TotalCount": 1, "Instances": [al(ip="203.0.113.50", **new)]}
        # after the restart was asked for Alibaba still shows it running, twice: that isn't taken for "running again"
        self.alibaba(ListInstances=[{"TotalCount": 0, "Instances": []}, run, run, run, {"TotalCount": 1, "Instances": [al("Stopping", ip="203.0.113.50", **new)]}, run])
        rc, out = self.make(provider="alibaba", region="ap-southeast-1", size="swas.s2.c2m1s40b3t04", extra={"VPNSYNC_CREATE_TRIES": "30"}); self.assertEqual(rc, 0, out)
        # (four looks until it runs again, where the first used to be enough; and one more when the server is added)
        calls = self.asked(); self.assertEqual(calls[calls.index("RebootInstance") + 1:].count("ListInstances"), 5, calls)

    def test_the_policies_name_every_request_that_is_made(self):
        src = self.get(CLI)
        for p, service in (("tencent", "lighthouse"), ("alibaba", "swas-open")):
            rc, out = self.run_cli("cloud", "policy", p); self.assertEqual(rc, 0, out)
            used = set(re.findall(r'keyed_call %s "?\$[A-Za-z_{}%%\[\]-]+"? ([A-Z][A-Za-z]+)' % p, src)) | set(re.findall(r'%s:(?:one)?\) out=\$\(keyed_call %s "\$region" ([A-Z][A-Za-z]+)' % (p, p), src)) | {"CreateInstances"}
            self.assertGreater(len(used), 14, used)
            for action in sorted(used): self.assertIn('"%s:%s"' % (service, action), out, "%s: the policy doesn't allow %s" % (p, action))


class KeyedHuawei(Keyed):
    """Huawei Cloud: its servers are ECS's, their firewall a security group of VPC's, a region is a project of the account, and a
    Flexus L instance is given back through its billing. Stand-ins, never the real ones"""
    test_the_signatures_are_the_ones_the_providers_publish = test_a_key_is_an_id_and_a_secret_and_is_tried_before_it_is_saved = None
    test_a_server_there_is_its_region_and_its_id = test_state_stop_and_start = None
    PIDS = dict(Keyed.PIDS, huawei="ap-southeast-3:" + HID)
    ports_moves = Cloud.ports_moves
    PROJECTS = {"projects": [{"id": HPROJ, "name": "ap-southeast-3", "enabled": True, "domain_id": "d" * 32}, {"id": "f" * 32, "name": "MOS", "enabled": True}]}
    ONE, ACT, RULES, ALL = "huawei GET /v1/{project}/cloudservers/" + HID, "huawei POST /v1/{project}/cloudservers/action", "huawei GET /v3/{project}/vpc/security-group-rules", "huawei GET /v1/{project}/cloudservers/detail"
    ADD, RM, BACK = "huawei POST /v3/{project}/vpc/security-group-rules", "huawei DELETE /v3/{project}/vpc/security-group-rules/*", "huawei POST /v2/orders/subscriptions/resources/unsubscribe"

    def hw(self, answers=None, **more):
        self.api(dict({"huawei GET /v3/projects": self.PROJECTS, self.ONE: {"server": hw(**more)}}, **(answers or {})))

    def did(self, action):
        return [c for c in self.calls() if c[2] == action.split(" ", 1)[1] or (action.endswith("*") and c[2].startswith(action.split(" ", 1)[1][:-1]))]

    def test_the_signature_is_the_one_huaweis_own_signer_makes(self):
        # the request of Huawei's signing page (its key is masked there, so the signature is the one its own SDK's signer gives for a test key)
        at = int(datetime.datetime(2019, 11, 15, 3, 36, 55, tzinfo=datetime.timezone.utc).timestamp()); key = ("TESTACCESSKEY00000001", "TestSecretKey0000000000000000000000000001")
        project = "77b6a44cba5143ab91d13ab9a8ff44fd"
        out = self.sign("huawei", "service.region.example.com", "", "GET", "", key, at, more=("/v1/%s/vpcs?marker=13551d6b-755d-4757-b956-536f674975c0&limit=2" % project, ""))
        self.assertIn('header = "Authorization: SDK-HMAC-SHA256 Access=TESTACCESSKEY00000001, SignedHeaders=content-type;host;x-sdk-date, Signature=9be3940e2133eaac13dec84ebe15fd05d2c264c32241635d9095e888b6d4f894"', out)
        self.assertEqual(out.splitlines()[:2], ["https://service.region.example.com/v1/%s/vpcs?limit=2&marker=13551d6b-755d-4757-b956-536f674975c0" % project, ""]); self.assertIn('header = "X-Sdk-Date: 20191115T033655Z"', out)
        out = self.sign("huawei", "ecs.ap-southeast-3.myhuaweicloud.com", "ap-southeast-3", "POST", '{"os-stop": {"servers": [{"id": "72a270de-665a-4f46-8d64-24ad6edccdd1"}]}}', key, at,
                        more=("/v1/%s/cloudservers/action" % project, project))
        self.assertIn('header = "Authorization: SDK-HMAC-SHA256 Access=TESTACCESSKEY00000001, SignedHeaders=content-type;host;x-project-id;x-sdk-date, Signature=afb25f2dea860f9536ab32e0cca23ee7a37380eba6233b8fb777994008d7d254"', out)
        self.assertIn('header = "X-Project-Id: %s"' % project, out); self.assertNotIn(key[1], out)

    def test_the_key_and_the_project_of_a_region(self):
        self.api({"huawei GET /v3/projects": self.PROJECTS})
        rc, out = self.run_cli("cloud", "token", "set", "huawei", stdin="%s\n%s\n" % ("HW4K" + "0THERK3Y" * 2, KEYS["huawei"][1])); self.assertEqual(rc, 1, out)
        self.assertIn("Huawei Cloud refused the key", out); self.assertIn("nothing was saved", out); self.assertFalse(os.path.exists(self.fake + "/keychain-vpn-sync-huawei"))
        rc, out = self.run_cli("cloud", "token", "set", "huawei", stdin="%s\n%s\n" % KEYS["huawei"]); self.assertEqual(rc, 0, out); self.assertIn("saved the Huawei Cloud key", out); self.assertIn("takes it", out)
        self.assertEqual(self.calls()[-1][:4], ["huawei", "iam", "GET /v3/projects", {}]); self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-huawei.account").strip(), KEYS["huawei"][0])
        # a server there: its region, a colon, the server's id; the region's project is asked for once and kept
        self.server("tokyo"); rc, out = self.run_cli("server", "edit", "tokyo", "--provider", "huawei", "--provider-id", HID); self.assertEqual(rc, 1, out)
        self.put(self.conf + "/tokyo.conf", self.get(self.conf + "/tokyo.conf") + "PROVIDER=huawei\nPROVIDER_ID=%s\n" % self.PIDS["huawei"])
        self.hw(); rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("STATE=running\nIP=203.0.113.7\nSTATIC_IP=yes\n", out)
        self.assertEqual([c[1:4] for c in self.calls()], [["ap-southeast-3", "GET /v3/projects", {"name": "ap-southeast-3"}], ["ap-southeast-3", "GET /v1/{project}/cloudservers/" + HID, {}]])
        self.hw(); rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual(self.asked(), ["GET /v1/{project}/cloudservers/" + HID]); self.assertKeySafe("huawei", out)
        self.assertEqual(self.get(self.conf + "/huawei-projects"), "%s ap-southeast-3 %s\n" % (KEYS["huawei"][0], HPROJ))
        # an account with no project for the region; another key forgets what was kept
        self.on("huawei", name="osaka"); self.put(self.conf + "/osaka.conf", self.get(self.conf + "/osaka.conf").replace("ap-southeast-3:", "ap-southeast-1:"))
        self.api({"huawei GET /v3/projects": {"projects": []}}); rc, out = self.run_cli("cloud", "state", "osaka"); self.assertEqual(rc, 1, out); self.assertIn("no project for the region ap-southeast-1", out)
        rc, out = self.run_cli("cloud", "token", "remove", "huawei"); self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(self.conf + "/huawei-projects"))

    def test_state_stop_and_start_through_ecs(self):
        self.on("huawei"); self.hw({self.ACT: {"job_id": "ff80808290c6b7b60191ef4d78411d8d"}})
        rc, out = self.run_cli("cloud", "stop", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("REQUESTED=stop", out)
        self.assertEqual(self.did(self.ACT)[0][3], {"os-stop": {"type": "SOFT", "servers": [{"id": HID}]}})
        self.hw({self.ACT: {"job_id": "j"}}, status="SHUTOFF"); rc, out = self.run_cli("cloud", "start", "tokyo", "--keep-ports"); self.assertEqual(rc, 0, out); self.assertIn("STATE=stopped", out)
        self.assertEqual(self.did(self.ACT)[0][3], {"os-start": {"servers": [{"id": HID}]}})
        self.hw(**{"OS-EXT-STS:task_state": "powering-off"}); rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertIn("STATE=stopping\n", out)
        self.hw(status="BUILD", ip=None); rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertIn("STATE=pending\n", out); self.assertNotIn("\nIP=", "\n" + out)
        for answer, text in (({"error": {"Code": "Ecs.0114", "Message": "Instance could not be found"}, "status": 404}, "not found"), ({"error": {"Code": "APIGW.0302", "Message": "not allowed"}, "status": 403}, "the key isn't allowed to do this"),
                             ({"error": {"Code": "APIGW.0301", "Message": "verify aksk signature fail"}, "status": 401}, "refused the key")):
            self.api({"huawei GET /v3/projects": self.PROJECTS, self.ONE: answer})
            rc, out = self.run_cli("cloud", "state", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn(text, out); self.assertNotIn(KEYS["huawei"][1], out)

    def test_what_huawei_doesnt_have_is_said(self):
        self.on("huawei"); self.hw()
        for args, word in ((("cloud", "snapshot", "tokyo"), "UNSUPPORTED=snapshots"), (("cloud", "snapshots", "tokyo"), "UNSUPPORTED=snapshots"), (("cloud", "allowance", "tokyo"), "UNSUPPORTED=allowance")):
            rc, out = self.run_cli(*args); self.assertEqual(rc, 0, out); self.assertIn(word + "\n", out); self.assertIn("Huawei Cloud", out)
        self.assertEqual(self.calls(), [])
        for args, word in ((("cloud", "regions", "huawei"), "no list of its regions"), (("cloud", "sizes", "huawei", "--region", "ap-southeast-3"), "no list of its regions"),
                           (("cloud", "create", "huawei", "newbox", "--region", "ap-southeast-3", "--size", "hf.large.1.30m.linux", "--yes"), "can't be bought from here")):
            rc, out = self.run_cli(*args); self.assertEqual(rc, 1, out); self.assertIn(word, out)
        self.assertEqual(self.calls(), [])
        rc, out = self.run_cli("cloud", "policy", "huawei"); self.assertEqual(rc, 0, out); self.assertIn("vpc:securityGroupRules:create", json.loads(out[out.index("{"):out.rindex("}") + 1])["Statement"][0]["Action"])
        self.put(self.fake + "/open.log", ""); rc, out = self.run_cli("cloud", "console", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("https://console-intl.huaweicloud.com/", out + "".join(self.log("open")))

    def test_the_list_goes_by_the_accounts_projects(self):
        self.on("huawei"); two = dict(self.PROJECTS, projects=self.PROJECTS["projects"] + [{"id": "e" * 32, "name": "ap-southeast-1", "enabled": True}, {"id": "c" * 32, "name": "cn-north-4", "enabled": False}])
        self.api({"huawei GET /v3/projects": two, self.ALL + " ap-southeast-3": {"count": 2, "servers": [hw(), hw(id=HID[:-1] + "9", name="other", status="SHUTOFF", ip=None)]}, self.ALL + " ap-southeast-1": {"count": 0, "servers": []}})
        rc, out = self.run_cli("cloud", "list", "huawei"); self.assertEqual(rc, 0, out)
        self.assertEqual(sorted(l for l in out.splitlines() if l.startswith("SERVER")), ["SERVER\tap-southeast-3:%s\ttokyo-1\t203.0.113.7\trunning\tap-southeast-3a\ttokyo" % HID,
                                                                                      "SERVER\tap-southeast-3:%s9\tother\t-\tstopped\tap-southeast-3a\t-" % HID[:-1]])
        self.assertEqual(sorted(c[1] for c in self.calls() if c[2].endswith("/detail")), ["ap-southeast-1", "ap-southeast-3"]); self.assertKeySafe("huawei", out)

    def test_the_security_group_is_its_firewall_and_one_shared_needs_a_yes(self):
        self.on("huawei"); self.ports_moves()
        rules = {"security_group_rules": [hwrule("tcp", "22", n=1), hwrule(None, None, "the group itself", None, n=2, remote_group_id=HSG), hwrule("udp", "51820", "VPN Sync: WireGuard", n=3),
                                          hwrule("udp", "51820", "VPN Sync: WireGuard", "::/0", n=4), hwrule("tcp", "80,443", "web", n=5), hwrule("udp", "1-65535", "out", n=6, direction="egress")]}
        base = {self.RULES: rules, self.ALL: {"count": 1, "servers": [hw()]}, self.ADD: {"security_group_rule": {"id": "99999999-0000-4000-8000-000000000000"}}, self.RM: {"status": 204}}
        self.hw(base); rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
        self.assertIn("Huawei Cloud firewall: opened UDP 51999", out); self.assertIn("Huawei Cloud firewall: closed UDP 51820", out)
        self.assertEqual([c[3] for c in self.did(self.ADD)], [{"security_group_rule": {"security_group_id": HSG, "direction": "ingress", "ethertype": "IPv4", "protocol": "udp", "multiport": "51999", "remote_ip_prefix": "0.0.0.0/0",
                                                                                      "action": "allow", "priority": 1, "description": "VPN Sync: WireGuard"}}])
        self.assertEqual(sorted(c[2].rsplit("/", 1)[1] for c in self.did(self.RM)), ["00000003-0000-4000-8000-000000000000", "00000004-0000-4000-8000-000000000000"])
        self.assertEqual(self.did(self.RULES)[0][3], {"security_group_id": HSG, "limit": "2000"}); self.assertKeySafe("huawei", out)
        # a rule someone else made stays; one from the group's own servers only doesn't open the port to anyone else
        self.ports_moves(); self.hw(dict(base, **{self.RULES: {"security_group_rules": [hwrule("tcp", "22"), hwrule(None, None, "", None, n=2, remote_group_id=HSG), hwrule("udp", "51820", "mine", n=3)]}}))
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 0, out)
        self.assertIn("opened UDP 51999", out); self.assertIn("UDP 51820 is allowed by a rule VPN Sync didn't add; left as it is", out); self.assertEqual(self.did(self.RM), [])
        # another server in the same group (every Flexus L instance of a region is): asked first
        self.ports_moves(); self.hw(dict(base, **{self.ALL: {"count": 2, "servers": [hw(), hw(id=HID[:-1] + "9", name="seoul-1")]}}))
        rc, out = self.run_cli("ports", "set", "tokyo", "wireguard", "51999", "--no-snapshot"); self.assertEqual(rc, 3, out)
        self.assertIn("the Huawei Cloud firewall sg-default-smb guards other servers too: seoul-1 (not on this Mac)", out); self.assertIn("FIREWALL_SHARED=%s\tsg-default-smb\tseoul-1 (not on this Mac)\n" % HSG, out)
        self.assertEqual(self.did(self.ADD) + self.did(self.RM), [])

    def test_delete_gives_a_flexus_l_instance_back_through_billing(self):
        self.on("huawei", extra=""); self.hw({self.BACK: {"order_ids": ["CS241125191112O62"], "fail_resource_infos": []}}, ip="203.0.113.1")
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--dry-run"); self.assertEqual(rc, 0, out)
        for line in ("PROVIDER=huawei", "REMOTE_NAME=tokyo-1", "IP=203.0.113.1", "STATE=running", "SNAPSHOTS=0"): self.assertIn(line + "\n", out)
        self.assertIn("unsubscribed from at Huawei Cloud", out); self.assertEqual(self.did(self.BACK), [])
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("DELETED=yes\n", out); self.assertFalse(os.path.exists(self.conf + "/tokyo.conf"))
        self.assertEqual([c[1:4] for c in self.did(self.BACK)], [["bss-intl", "POST /v2/orders/subscriptions/resources/unsubscribe", {"resource_ids": ["65dea8d23005da564c78d9d2"], "unsubscribe_type": 1}]]); self.assertKeySafe("huawei", out)
        # a key of an account on the site for mainland China: its billing is at another address, which is asked next
        self.on("huawei"); self.hw({self.BACK + " bss-intl": {"error": {"Code": "APIGW.0301", "Message": "Incorrect IAM authentication information"}, "status": 401}, self.BACK + " bss": {"order_ids": ["CS1"]}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual([c[1] for c in self.did(self.BACK)], ["bss-intl", "bss"])
        # one bought a moment ago; a key that may not; a server that is no Flexus L instance
        self.on("huawei"); self.hw({self.BACK: {"error": {"Code": "CBC.99003651", "Message": "Unsubscription not supported. An operation is being performed on the instance."}}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("doesn't take tokyo-1 back now", out); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))
        self.hw({self.BACK: {"error": {"Code": "CBC.0151", "Message": "Access denied."}, "status": 403}})
        rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("DENIED=delete\n", out); self.assertIn("nothing was deleted", out)
        self.hw({self.BACK: {}}, flexus=False); rc, out = self.run_cli("cloud", "delete", "tokyo", "--confirm", "tokyo"); self.assertEqual(rc, 1, out)
        self.assertIn("isn't a Flexus L instance", out); self.assertEqual(self.did(self.BACK), []); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf"))


class CloudMake(CLI_):
    """cloud regions, sizes and create: stand-ins for the providers' APIs (and for aws), so nothing is ever made"""
    cloud, calls, asked, assertTokenSafe = Cloud.cloud, Cloud.calls, Cloud.asked, Cloud.assertTokenSafe
    GOT = {"hetzner": "newbox", "digitalocean": "newbox", "vultr": "newbox"}
    LOC = page("locations", [{"name": "fsn1", "description": "Falkenstein DC Park 1", "city": "Falkenstein", "country": "DE"},
                             {"name": "hel1", "description": "Helsinki DC Park 1", "city": "Helsinki", "country": "FI"}])
    TYPES = page("server_types", [
        {"name": "cx22", "description": "CX22", "cores": 2, "memory": 4.0, "disk": 40, "cpu_type": "shared", "architecture": "x86", "deprecated": False, "deprecation": None,
         "prices": [{"location": "fsn1", "price_monthly": {"net": "3.79", "gross": "4.51"}, "included_traffic": 21990232555520},
                    {"location": "hel1", "price_monthly": {"net": "4.00", "gross": "4.76"}, "included_traffic": 21990232555520}]},
        {"name": "cax11", "description": "CAX11", "cores": 2, "memory": 4.0, "disk": 40, "cpu_type": "shared", "architecture": "arm", "deprecated": False, "deprecation": None,
         "prices": [{"location": "fsn1", "price_monthly": {"net": "3.29", "gross": "3.92"}, "included_traffic": 21990232555520}]},
        {"name": "cx11", "description": "old", "cores": 1, "memory": 2.0, "disk": 20, "cpu_type": "shared", "architecture": "x86", "deprecated": True,
         "prices": [{"location": "fsn1", "price_monthly": {"net": "1", "gross": "1"}, "included_traffic": 1}]}])
    DO_REGIONS = page("regions", [{"slug": "sgp1", "name": "Singapore 1", "available": True}, {"slug": "old1", "name": "Closed", "available": False}], provider="digitalocean")
    DO_SIZES = page("sizes", [{"slug": "s-1vcpu-1gb", "memory": 1024, "vcpus": 1, "disk": 25, "transfer": 1.0, "price_monthly": 6.0, "available": True, "regions": ["sgp1", "nyc3"]},
                              {"slug": "s-1vcpu-2gb", "memory": 2048, "vcpus": 1, "disk": 50, "transfer": 2.0, "price_monthly": 12.0, "available": True, "regions": ["nyc3"]},
                              {"slug": "gone", "memory": 512, "vcpus": 1, "disk": 10, "transfer": 0.5, "price_monthly": 1.0, "available": False, "regions": ["sgp1"]}], provider="digitalocean")
    VU_REGIONS = page("regions", [{"id": "nrt", "city": "Tokyo", "country": "JP", "continent": "Asia"}, {"id": "sgp", "city": "Singapore", "country": "SG"}], provider="vultr")
    VU_PLANS = page("plans", [{"id": "vc2-1c-1gb", "vcpu_count": 1, "ram": 1024, "disk": 25, "bandwidth": 1024, "monthly_cost": 5, "type": "vc2", "locations": ["nrt", "sgp"]},
                              {"id": "vc2-1c-2gb", "vcpu_count": 1, "ram": 2048, "disk": 55, "bandwidth": 2048, "monthly_cost": 10, "type": "vc2", "locations": ["sgp"]},
                              {"id": "vc2-1c-0.5gb-v6", "vcpu_count": 1, "ram": 512, "disk": 10, "bandwidth": 512, "monthly_cost": 2.5, "type": "vc2", "locations": ["ewr"]},
                              {"id": "vc2-1c-0.5gb", "vcpu_count": 1, "ram": 512, "disk": 10, "bandwidth": 512, "monthly_cost": 3.5, "type": "vc2", "locations": ["ewr"]}], provider="vultr")
    LS_REGIONS = {"regions": [{"name": "ap-northeast-1", "displayName": "Tokyo", "availabilityZones": [{"zoneName": "ap-northeast-1a", "state": "available"}, {"zoneName": "ap-northeast-1b", "state": "unavailable"}]},
                              {"name": "us-east-1", "displayName": "Virginia", "availabilityZones": [{"zoneName": "us-east-1a", "state": "available"}]}]}
    LS_BUNDLES = {"bundles": [{"bundleId": "nano_3_0", "price": 5.0, "cpuCount": 2, "ramSizeInGb": 0.5, "diskSizeInGb": 20, "transferPerMonthInGb": 1024, "isActive": True, "supportedPlatforms": ["LINUX_UNIX"]},
                              {"bundleId": "nano_win_3_0", "price": 10.0, "cpuCount": 1, "ramSizeInGb": 1, "diskSizeInGb": 40, "transferPerMonthInGb": 1024, "isActive": True, "supportedPlatforms": ["WINDOWS"]},
                              {"bundleId": "micro_2_0", "price": 7.0, "cpuCount": 1, "ramSizeInGb": 1, "diskSizeInGb": 40, "transferPerMonthInGb": 2048, "isActive": False, "supportedPlatforms": ["LINUX_UNIX"]}]}

    def setUp(self):
        super().setUp()
        self.put(self.fake + "/keychain-vpn-sync-hetzner", TOKENS["hetzner"])
        self.pub = self.get(self.key + ".pub").split()[:2]
        self.put(self.fake + "/keyscan.out", "203.0.113.50 %s %s\n" % tuple(self.pub))

    def hetzner(self, **more):
        answers = {"GET /locations": self.LOC, "GET /server_types": self.TYPES, "GET /pricing": {"pricing": {"currency": "EUR"}},
                   "GET /servers": [page("servers", []), page("servers", [hzs()["server"]])], "POST /ssh_keys": {"ssh_key": {"id": 99}},
                   "POST /servers": hzs(), "GET /servers/4242": hzs(status="running")}
        answers.update(more); self.cloud(answers)

    def make(self, *more, provider="hetzner", name="newbox", region="fsn1", size="cx22", yes=True, extra=None):
        args = ["cloud", "create", provider, name, "--region", region, "--size", size, *more] + (["--yes"] if yes else [])
        # (a new server's key is named after the second: one of the last try's, still there, is refused before anything is asked)
        while any(f.startswith("%s-%d." % (name, time.time())) for f in os.listdir(self.conf + "/keys")): time.sleep(0.05)
        return self.run_cli(*args, more=dict({"VPNSYNC_POLL": "0", "VPNSYNC_CREATE_TRIES": "4"}, **(extra or {})))

    def posts(self, path=None):
        return [c for c in self.calls("POST") if path is None or c[1] == path]

    # ---- regions and sizes

    def test_regions_of_each_provider(self):
        self.put(self.fake + "/keychain-vpn-sync-digitalocean", TOKENS["digitalocean"]); self.put(self.fake + "/keychain-vpn-sync-vultr", TOKENS["vultr"])
        self.cloud({"GET /locations": self.LOC, "GET /regions": self.DO_REGIONS}); rc, out = self.run_cli("cloud", "regions", "hetzner")
        self.assertEqual((rc, out.splitlines()), (0, ["fsn1             Falkenstein, DE", "hel1             Helsinki, FI"]))
        rc, out = self.run_cli("cloud", "regions", "digitalocean"); self.assertEqual((rc, out.splitlines()), (0, ["sgp1             Singapore 1"]))      # (one that is closed isn't offered)
        self.cloud({"GET /regions": self.VU_REGIONS}); rc, out = self.run_cli("cloud", "regions", "vultr"); self.assertEqual(out.splitlines(), ["nrt              Tokyo, JP", "sgp              Singapore, SG"])
        self.assertTokenSafe("vultr", out)
        self.aws({"get-regions": self.LS_REGIONS}); rc, out, err = self.run_cli("cloud", "regions", "lightsail", split=True)
        self.assertEqual((rc, out.splitlines()), (0, ["ap-northeast-1a  Tokyo (ap-northeast-1)", "us-east-1a       Virginia (us-east-1)"]))
        self.assertEqual(self.log("aws")[0].split()[0], "get-regions")
        doc = self.json_of("cloud", "regions", "lightsail"); self.assertEqual([r["id"] for r in doc["regions"]], ["ap-northeast-1a", "us-east-1a"])
        # no token: nothing is asked
        os.remove(self.fake + "/keychain-vpn-sync-hetzner"); self.cloud({}); rc, out = self.run_cli("cloud", "regions", "hetzner"); self.assertEqual(rc, 1); self.assertIn("no Hetzner token saved", out); self.assertEqual(self.calls(), [])
        for bad in (("regions",), ("regions", "aws"), ("regions", "vultr", "--region", "nrt"), ("sizes", "vultr", "--nope")):
            self.assertEqual(self.run_cli("cloud", *bad)[0], 1, bad)

    def test_sizes_have_the_prices_the_provider_gives(self):
        self.hetzner(); rc, out = self.run_cli("cloud", "sizes", "hetzner", "--region", "fsn1")
        self.assertEqual((rc, out.splitlines()), (0, ["cax11              2 vCPU, 4 GB RAM, 40 GB disk, 20 TB traffic; 3.92 EUR a month (shared ARM)",
                                                      "cx22               2 vCPU, 4 GB RAM, 40 GB disk, 20 TB traffic; 4.51 EUR a month (shared)"]))      # (cheapest first; a deprecated one isn't offered)
        rc, out = self.run_cli("cloud", "sizes", "hetzner", "--region", "hel1"); self.assertEqual(out.splitlines(), ["cx22               2 vCPU, 4 GB RAM, 40 GB disk, 20 TB traffic; 4.76 EUR a month (shared)"])
        rc, out = self.run_cli("cloud", "sizes", "hetzner"); self.assertIn("from 3.92 EUR a month", out)
        doc = self.json_of("cloud", "sizes", "hetzner", "--region", "fsn1"); self.assertEqual([(s["id"], s["price_monthly"], s["currency"]) for s in doc["sizes"]], [("cax11", 3.92, "EUR"), ("cx22", 4.51, "EUR")])
        self.assertTokenSafe("hetzner")
        self.put(self.fake + "/keychain-vpn-sync-digitalocean", TOKENS["digitalocean"]); self.cloud({"GET /sizes": self.DO_SIZES})
        rc, out = self.run_cli("cloud", "sizes", "digitalocean", "--region", "sgp1"); self.assertEqual(out.splitlines(), ["s-1vcpu-1gb        1 vCPU, 1 GB RAM, 25 GB disk, 1 TB traffic; 6.00 USD a month"])
        self.put(self.fake + "/keychain-vpn-sync-vultr", TOKENS["vultr"]); self.cloud({"GET /plans": self.VU_PLANS})
        rc, out = self.run_cli("cloud", "sizes", "vultr", "--region", "nrt"); self.assertEqual(out.splitlines(), ["vc2-1c-1gb         1 vCPU, 1 GB RAM, 25 GB disk, 1 TB traffic; 5.00 USD a month (vc2)"])
        # (the small one is in one region only, and the one without an IPv4 address is never offered)
        rc, out = self.run_cli("cloud", "sizes", "vultr", "--region", "ewr"); self.assertEqual(out.splitlines(), ["vc2-1c-0.5gb       1 vCPU, 512 MB RAM, 10 GB disk, 512 GB traffic; 3.50 USD a month (vc2)"])
        self.aws({"get-bundles": self.LS_BUNDLES}); rc, out, err = self.run_cli("cloud", "sizes", "lightsail", "--region", "ap-northeast-1a", split=True)
        self.assertEqual((rc, out.splitlines()), (0, ["nano_3_0           2 vCPU, 512 MB RAM, 20 GB disk, 1 TB traffic; 5.00 USD a month"]))       # (not Windows, not one that is retired)
        self.assertEqual(self.json_of("cloud", "sizes", "lightsail", "--region", "ap-northeast-1a")["region"], "ap-northeast-1")

    # ---- what is shown before, and what is made

    def test_the_plan_and_its_price_come_first_and_a_dry_run_makes_nothing(self):
        self.hetzner(); rc, out = self.make("--dry-run", yes=False); self.assertEqual(rc, 0, out)
        for line in ("  Provider   Hetzner\n", "  Name       newbox\n", "  Region     fsn1 (Falkenstein, DE)\n", "  Size       cx22: 2 vCPU, 4 GB RAM, 40 GB disk, 20 TB traffic a month\n",
                     "  Price      4.51 EUR a month, as Hetzner gives it (gross, for fsn1)\n", "  Image      Ubuntu 24.04\n", "  Firewall   none is made\n", "dry run: nothing was made\n"): self.assertIn(line, out)
        self.assertEqual(self.posts(), []); self.assertEqual(os.listdir(self.conf + "/keys"), []); self.assertFalse(os.path.exists(self.conf + "/newbox.conf"))
        self.hetzner(); doc = self.json_of("cloud", "create", "hetzner", "newbox", "--region", "fsn1", "--size", "cx22", "--dry-run")
        self.assertEqual((doc["created"], doc["may_exist"], doc["monthly_price"], doc["currency"]), (False, False, 4.51, "EUR")); self.assertEqual(self.posts(), [])

    def test_nothing_is_made_that_nobody_said_yes_to(self):
        self.hetzner(); rc, out = self.make(yes=False); self.assertEqual(rc, 1, out); self.assertIn("nobody can be asked: nothing was made", out)
        self.assertEqual(self.posts(), []); self.assertEqual(os.listdir(self.conf + "/keys"), [])
        self.hetzner(); self.assertEqual(self.run_cli("cloud", "create", "hetzner", "newbox", "--region", "fsn1", "--size", "cx22", more={"VPNSYNC_YES": "1", "VPNSYNC_POLL": "0"})[0], 0)

    def test_hetzner(self):
        self.hetzner(); rc, out = self.make(); self.assertEqual(rc, 0, out)
        keys = self.posts("/ssh_keys"); servers = self.posts("/servers"); self.assertEqual((len(keys), len(servers)), (1, 1))
        kname = keys[0][2]["name"]; self.assertRegex(kname, r"^vpnsync-newbox-\d+$"); self.assertTrue(keys[0][2]["public_key"].startswith("ssh-ed25519 "))
        self.assertEqual(servers[0][2], {"name": "newbox", "server_type": "cx22", "image": "ubuntu-24.04", "location": "fsn1", "ssh_keys": [99]})
        made = [f for f in os.listdir(self.conf + "/keys") if f.startswith("newbox-")]; self.assertEqual(sorted(made), sorted(["%s.pem" % kname[len("vpnsync-"):], "%s.pem.pub" % kname[len("vpnsync-"):]]))
        pem = self.conf + "/keys/" + kname[len("vpnsync-"):] + ".pem"; self.assertEqual(oct(os.stat(pem).st_mode & 0o777), "0o600"); self.assertEqual(keys[0][2]["public_key"].split()[:2], self.get(pem + ".pub").split()[:2])
        conf = self.get(self.conf + "/newbox.conf"); self.assertIn("HOST=203.0.113.50\n", conf); self.assertIn("SSH_USER=root\n", conf); self.assertIn("PROVIDER=hetzner\nPROVIDER_ID=4242\n", conf)
        self.assertIn("newbox " + " ".join(self.pub), self.get(self.conf + "/known_hosts")); self.assertEqual(self.get(self.conf + "/newbox.last-ip").strip(), "203.0.113.50")
        self.assertIn("made: the server newbox at Hetzner (id 4242) in fsn1", out); self.assertIn("its host key fingerprint, as it showed itself just now: SHA256:", out)
        self.assertIn("Next: vpn-sync server install newbox\n", out); self.assertTokenSafe("hetzner", out)
        self.assertEqual(self.asked()[:3], ["GET /locations?per_page=50&page=1", "GET /server_types?per_page=50&page=1", "GET /pricing"])
        # (it is there to be asked about, with the others)
        self.assertEqual(self.json_of("server", "list")["servers"][0]["provider_id"], "4242")

    def test_digitalocean_and_its_address_that_comes_late(self):
        self.put(self.fake + "/keychain-vpn-sync-digitalocean", TOKENS["digitalocean"])
        self.cloud({"GET /regions": self.DO_REGIONS, "GET /sizes": self.DO_SIZES, "GET /droplets": [page("droplets", [], provider="digitalocean"), page("droplets", [dos()["droplet"]], provider="digitalocean")],
                    "POST /account/keys": {"ssh_key": {"id": 55}}, "POST /droplets": dos(), "GET /droplets/777": [dos(), dos(), dos("203.0.113.50", "active")]})
        rc, out = self.make(provider="digitalocean", region="sgp1", size="s-1vcpu-1gb"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.posts("/droplets")[0][2], {"name": "newbox", "region": "sgp1", "size": "s-1vcpu-1gb", "image": "ubuntu-24-04-x64", "ssh_keys": [55]}); self.assertEqual(len(self.posts("/droplets")), 1)
        self.assertIn("Price      6.00 USD a month, as DigitalOcean gives it\n", out)
        self.assertIn("PROVIDER=digitalocean\nPROVIDER_ID=777\n", self.get(self.conf + "/newbox.conf")); self.assertIn("HOST=203.0.113.50\n", self.get(self.conf + "/newbox.conf")); self.assertTokenSafe("digitalocean", out)

    def test_vultr(self):
        self.put(self.fake + "/keychain-vpn-sync-vultr", TOKENS["vultr"]); k = "7e1c4a58-3b2d-4f6a-9c8e-0a1b2c3d4e5f"
        self.cloud({"GET /regions": self.VU_REGIONS, "GET /plans": self.VU_PLANS, "GET /instances": [page("instances", [], provider="vultr"), page("instances", [vu()["instance"]], provider="vultr")],
                    "POST /ssh-keys": {"ssh_key": {"id": k}}, "POST /instances": vu(ip="0.0.0.0", status="pending", power="stopped"), "GET /instances/%s" % VID: [vu(ip="0.0.0.0", status="pending"), vu(ip="203.0.113.50")]})
        rc, out = self.make(provider="vultr", region="nrt", size="vc2-1c-1gb"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.posts("/instances")[0][2], {"region": "nrt", "plan": "vc2-1c-1gb", "os_id": 2284, "label": "newbox", "hostname": "newbox", "sshkey_id": [k]})
        self.assertIn("PROVIDER=vultr\nPROVIDER_ID=%s\n" % VID, self.get(self.conf + "/newbox.conf")); self.assertTokenSafe("vultr", out)

    def test_lightsail(self):
        nf = {"fail": "An error occurred (NotFoundException) when calling the GetInstance operation: Instance does not exist: newbox"}
        self.aws({"get-regions": self.LS_REGIONS, "get-bundles": self.LS_BUNDLES, "import-key-pair": {"operation": {}}, "create-instances": {"operations": [{}]},
                  "get-instance": [nf, {"instance": {"state": {"name": "pending"}}}, {"instance": {"state": {"name": "running"}, "publicIpAddress": "203.0.113.50"}}]})
        rc, out = self.make(provider="lightsail", region="ap-northeast-1a", size="nano_3_0"); self.assertEqual(rc, 0, out)
        log = [l.split(" ", 1) for l in self.log("aws")]; made = [json.loads(b) for s, b in log if s == "create-instances"]
        self.assertEqual(len(made), 1); self.assertEqual({k: v for k, v in made[0].items() if k != "keyPairName"}, {"instanceNames": ["newbox"], "availabilityZone": "ap-northeast-1a", "blueprintId": "ubuntu_24_04", "bundleId": "nano_3_0"})
        imp = [json.loads(b) for s, b in log if s == "import-key-pair"]; self.assertEqual(imp[0]["keyPairName"], made[0]["keyPairName"]); self.assertTrue(imp[0]["publicKeyBase64"].startswith("ssh-ed25519 "))
        conf = self.get(self.conf + "/newbox.conf"); self.assertIn("LIGHTSAIL_REGION=ap-northeast-1\n", conf); self.assertIn("SSH_USER=ubuntu\n", conf); self.assertNotIn("PROVIDER=", conf)
        self.assertIn("Price      5.00 USD a month, as Lightsail gives it\n", out); self.assertIn("Firewall   none is made; Lightsail's own rules apply", out)

    # ---- what goes wrong

    def test_lightsail_refusing_is_not_lightsail_not_answering(self):
        nf = {"fail": "An error occurred (NotFoundException) when calling the GetInstance operation: Instance does not exist: newbox"}
        def go(why):
            self.put(self.fake + "/aws.log", ""); [os.remove(self.fake + "/" + f) for f in os.listdir(self.fake) if f.startswith("seq-")]
            self.aws({"get-regions": self.LS_REGIONS, "get-bundles": self.LS_BUNDLES, "import-key-pair": {"operation": {}}, "create-instances": {"fail": why}, "get-instance": nf})
            rc, out = self.make(provider="lightsail", region="ap-northeast-1a", size="nano_3_0"); self.assertEqual(rc, 1, out)
            self.assertEqual([l.split()[0] for l in self.log("aws")].count("create-instances"), 1)
            return out, os.listdir(self.conf + "/keys")
        out, keys = go("An error occurred (InvalidInputException) when calling the CreateInstances operation: You have reached the maximum number of instances")
        self.assertIn("it wasn't made", out); self.assertIn("no instance was made", out); self.assertEqual(keys, [])
        # its answer lost: it may be there in a minute, so its key is kept, and it says to look
        for why in ('Read timeout on endpoint URL: "https://lightsail.ap-northeast-1.amazonaws.com/"', "An error occurred (ServiceException) when calling the CreateInstances operation: try later"):
            out, keys = go(why); self.assertIn("it may still be being made", out); self.assertIn("Don't run this again before you have looked", out); self.assertEqual(len(keys), 2, why)
            for f in keys: os.remove(self.conf + "/keys/" + f)

    def test_a_refused_token_stops_before_anything_is_made(self):
        self.hetzner(**{"GET /locations": {"status": 401, "body": {"error": {"code": "unauthorized", "message": "unable to authenticate"}}}})
        rc, out = self.make(); self.assertEqual(rc, 1); self.assertIn("Hetzner refused the token (unable to authenticate)", out); self.assertEqual(self.posts(), []); self.assertEqual(os.listdir(self.conf + "/keys"), [])
        # the key import, the first thing that is made: refused there, and the key here goes again
        self.hetzner(**{"POST /ssh_keys": {"status": 403, "body": {"error": {"code": "forbidden", "message": "read only token"}}}})
        rc, out = self.make(); self.assertEqual(rc, 1); self.assertIn("isn't allowed to do this (read only token)", out); self.assertIn("Nothing was made", out)
        self.assertEqual(self.posts("/servers"), []); self.assertEqual(os.listdir(self.conf + "/keys"), [])

    def test_a_quota_says_nothing_was_made_and_what_is_left(self):
        self.hetzner(**{"POST /servers": {"status": 422, "body": {"error": {"code": "resource_limit_exceeded", "message": "server limit reached"}}}})
        rc, out = self.make(); self.assertEqual(rc, 1, out); self.assertEqual(len(self.posts("/servers")), 1)
        self.assertIn("Hetzner refused: server limit reached (HTTP 422). Nothing was made", out)
        self.assertIn("What exists now:\n  at Hetzner: no server was made\n  at Hetzner: an SSH key named vpnsync-newbox-", out); self.assertIn("remove it when you don't need it: https://console.hetzner.com/projects", out)
        self.assertEqual(os.listdir(self.conf + "/keys"), []); self.assertFalse(os.path.exists(self.conf + "/newbox.conf"))

    def test_an_answer_that_is_lost_does_not_make_a_second_server(self):
        # DigitalOcean doesn't mind two of one name: the request goes once, and the provider is asked what exists
        self.put(self.fake + "/keychain-vpn-sync-digitalocean", TOKENS["digitalocean"])
        base = {"GET /regions": self.DO_REGIONS, "GET /sizes": self.DO_SIZES, "POST /account/keys": {"ssh_key": {"id": 55}}, "POST /droplets": {"lost": True}, "GET /droplets/777": dos("203.0.113.50", "active")}
        self.cloud(dict(base, **{"GET /droplets": [page("droplets", [], provider="digitalocean"), page("droplets", [dos()["droplet"]], provider="digitalocean")]}))
        rc, out = self.make(provider="digitalocean", region="sgp1", size="s-1vcpu-1gb"); self.assertEqual(rc, 0, out)
        self.assertEqual(len(self.posts("/droplets")), 1); self.assertIn("DigitalOcean has it: it was made, though its answer didn't say so", out); self.assertIn("PROVIDER_ID=777", self.get(self.conf + "/newbox.conf"))
        os.remove(self.conf + "/newbox.conf")
        # and when it doesn't show: it may be made, and that is said, with where to look; still one request, and the key stays
        self.cloud(dict(base, **{"GET /droplets": page("droplets", [], provider="digitalocean")}))
        rc, out = self.make(provider="digitalocean", region="sgp1", size="s-1vcpu-1gb"); self.assertEqual(rc, 1, out); self.assertEqual(len(self.posts("/droplets")), 1)
        self.assertIn("DigitalOcean doesn't show it yet: it may still be being made", out); self.assertIn("may have made it", out); self.assertIn("Don't run this again before you have looked", out)
        self.assertIn("on this Mac: its private key ", out); self.assertFalse(os.path.exists(self.conf + "/newbox.conf")); self.assertTokenSafe("digitalocean", out)
        # a server error that comes back is as little known: the same
        self.cloud(dict(base, **{"POST /droplets": {"status": 504, "body": {"id": "gateway", "message": "timeout"}}, "GET /droplets": page("droplets", [], provider="digitalocean")}))
        rc, out = self.make(provider="digitalocean", region="sgp1", size="s-1vcpu-1gb"); self.assertEqual(rc, 1, out); self.assertEqual(len(self.posts("/droplets")), 1); self.assertIn("may still be being made", out)

    def test_a_rate_limit_on_the_request_that_makes_it_is_not_asked_again(self):
        self.hetzner(**{"POST /servers": [{"status": 429, "body": {"error": {"code": "rate_limit_exceeded", "message": "slow down"}}}, hzs()]})
        rc, out = self.make(extra={"VPNSYNC_RATE_WAIT": "0"}); self.assertEqual(rc, 1, out); self.assertEqual(len(self.posts("/servers")), 1); self.assertIn("Nothing was made", out)

    def test_a_server_that_has_no_address_yet_is_said_with_how_to_remove_it(self):
        self.put(self.fake + "/keychain-vpn-sync-digitalocean", TOKENS["digitalocean"])
        self.cloud({"GET /regions": self.DO_REGIONS, "GET /sizes": self.DO_SIZES, "GET /droplets": page("droplets", [], provider="digitalocean"), "POST /account/keys": {"ssh_key": {"id": 55}},
                    "POST /droplets": dos(), "GET /droplets/777": dos()})
        rc, out = self.make(provider="digitalocean", region="sgp1", size="s-1vcpu-1gb"); self.assertEqual(rc, 1, out); self.assertEqual(len(self.posts("/droplets")), 1)
        self.assertIn("vpn-sync: DigitalOcean hasn't given newbox an address yet. It is made", out)
        self.assertIn("  at DigitalOcean: the droplet newbox (id 777) in sgp1. It is billed until it is deleted\n", out)
        self.assertIn("To remove it: delete it in DigitalOcean's console, https://cloud.digitalocean.com/droplets/777. VPN Sync never deletes anything by itself", out)
        self.assertFalse([c for c in self.calls() if c[0] == "DELETE"]); self.assertFalse(os.path.exists(self.conf + "/newbox.conf"))

    def test_a_server_that_does_not_answer_on_ssh_is_said_with_how_to_add_it(self):
        self.hetzner(); os.remove(self.fake + "/keyscan.out"); rc, out = self.make(); self.assertEqual(rc, 1, out)
        self.assertIn("vpn-sync: newbox doesn't answer on SSH yet (203.0.113.50, port 22)", out); self.assertIn("at Hetzner: the server newbox (id 4242) in fsn1, address 203.0.113.50. It is billed", out)
        m = re.search(r"vpn-sync server add newbox --host 203.0.113.50 --key ((?:\\ |\S)+) --user root --provider hetzner --provider-id 4242", out); self.assertTrue(m, out); self.assertTrue(os.path.exists(m.group(1).replace("\\ ", " ")))
        self.assertFalse(os.path.exists(self.conf + "/newbox.conf")); self.assertEqual(len(self.posts("/servers")), 1)

    def test_stopped_halfway_it_says_what_exists(self):
        # (SIGTERM here: a suite started in the background has SIGINT ignored, which no script can undo)
        # (the third never waits between its looks, so it is stopped while it asks, with what the asking says kept quiet)
        for where, says, poll in (("waiting for its address", "server newbox (id 4242) in fsn1", "2"), ("making the server", "was sent, and may have made it", "2"),
                                  ("waiting for its address", "server newbox (id 4242) in fsn1", "0")):
            self.hetzner(**{"GET /servers/4242": hzs(ip=None, status="initializing")} if "address" in where else {"POST /servers": {"status": 504, "body": {}}, "GET /servers": page("servers", [])})
            env = {"PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.home, "TMPDIR": self.home + "/tmp", "FAKE": self.fake, "VPNSYNC_NO_MUX": self.no_mux, "VPNSYNC_RETRY": "0",
                   "LANG": self.lang, "VPN_SYNC_APP": self.home + "/no app", "VPNSYNC_POLL": poll, "VPNSYNC_CREATE_TRIES": "20" if poll == "2" else "5000"}
            log = self.home + "/out"; f = open(log, "w")
            p = subprocess.Popen(["/bin/bash", CLI, "cloud", "create", "hetzner", "newbox", "--region", "fsn1", "--size", "cx22", "--yes"], stdin=subprocess.DEVNULL, stdout=f, stderr=f, env=env, cwd=self.home, start_new_session=True)
            wait = "waiting for its address" if "address" in where else "asking Hetzner whether"
            for _ in range(200):
                if wait in self.get(log): break
                time.sleep(0.1)
            time.sleep(0.3); os.killpg(p.pid, signal.SIGTERM); rc = p.wait(timeout=30); f.close(); out = self.get(log)
            self.assertEqual(rc, 1, out); self.assertIn("vpn-sync: stopped halfway", out); self.assertIn("What exists now:", out); self.assertIn(says, out); self.assertEqual(out.count("What exists now:"), 1)
            self.assertEqual(len(self.posts("/servers")), 1); self.assertEqual(len([k for k in os.listdir(self.conf + "/keys") if k.endswith(".pem")]), 1)
            for k in os.listdir(self.conf + "/keys"): os.remove(self.conf + "/keys/" + k)
            self.put(self.fake + "/curl.log", ""); [os.remove(self.fake + "/" + x) for x in os.listdir(self.fake) if x.startswith("seq-") or x == "cloud.log"]

    def test_one_that_is_there_already_is_not_made_again(self):
        self.hetzner(**{"GET /servers": page("servers", [dict(hzs()["server"], name="NewBox")])})
        rc, out = self.make(); self.assertEqual(rc, 1, out); self.assertIn("Hetzner already has a server called newbox (id 4242): nothing was made", out); self.assertEqual(self.posts(), [])
        # it can't be asked: nothing is made either
        self.hetzner(**{"GET /servers": {"status": 500, "body": {"error": {"message": "oops"}}}}); rc, out = self.make(); self.assertEqual(rc, 1, out)
        self.assertIn("couldn't ask Hetzner whether it has a server called newbox: nothing was made", out); self.assertEqual(self.posts(), [])

    def test_what_is_wrong_with_the_words_is_said_first(self):
        self.hetzner(); self.server("tokyo")
        for words, why in (({"name": "tokyo"}, "VPN Sync has a server called tokyo"), ({"name": "history"}, "is a vpn-sync command"), ({"name": "-x"}, "the name"), ({"name": "a b"}, "the name"),
                           ({"name": "new_box"}, "host name"), ({"region": "nowhere"}, "isn't a region of Hetzner"), ({"size": "cx99"}, "isn't a size of Hetzner that can be made in fsn1"),
                           ({"region": "hel1", "size": "cax11"}, "can be made in hel1"), ({"region": "fsn1;x"}, "not a region"), ({"size": "cx22 x"}, "not a size")):
            rc, out = self.make(**{"name": "newbox", "region": "fsn1", "size": "cx22", **words}); self.assertEqual(rc, 1, (words, out)); self.assertIn(why, out); self.assertEqual(self.posts(), [], words)
        for args in (("cloud", "create"), ("cloud", "create", "hetzner"), ("cloud", "create", "hetzner", "newbox"), ("cloud", "create", "hetzner", "newbox", "--region", "fsn1"), ("cloud", "create", "aws", "x", "--region", "a", "--size", "b"),
                     ("cloud", "create", "hetzner", "newbox", "--region", "fsn1", "--size", "cx22", "--nope")):
            self.assertEqual(self.run_cli(*args)[0], 1, args)
        self.assertEqual(self.posts(), [])
        os.remove(self.fake + "/keychain-vpn-sync-hetzner"); rc, out = self.make(); self.assertEqual(rc, 1); self.assertIn("no Hetzner token saved", out)

    def test_json_is_one_document(self):
        self.hetzner(); doc = self.json_of("cloud", "create", "hetzner", "newbox", "--region", "fsn1", "--size", "cx22", "--yes", more={"VPNSYNC_POLL": "0"})
        self.assertEqual((doc["created"], doc["id"], doc["address"], doc["user"], doc["added_to_vpn_sync"], doc["error"]), (True, "4242", "203.0.113.50", "root", True, None))
        self.assertTrue(doc["key_file"].endswith(".pem")); self.assertRegex(doc["provider_key"], r"^vpnsync-newbox-\d+$"); self.assertTrue(doc["host_key_fingerprint"].startswith("SHA256:"))
        os.remove(self.conf + "/newbox.conf"); os.remove(self.fake + "/keyscan.out")
        # (the key file is named from the second it was made in: a fast machine would still have the first call's, and the command refuses to write over it)
        for k in os.listdir(self.conf + "/keys"):
            if k.startswith("newbox-"): os.remove(self.conf + "/keys/" + k)
        self.hetzner(); code, out, err = self.run_cli("cloud", "create", "hetzner", "newbox", "--region", "fsn1", "--size", "cx22", "--yes", "--json", more={"VPNSYNC_POLL": "0", "VPNSYNC_CREATE_TRIES": "2"}, split=True)
        self.assertEqual(code, 1); doc = json.loads(out); self.assertEqual((doc["created"], doc["may_exist"], doc["added_to_vpn_sync"]), (True, False, False)); self.assertIn("doesn't answer on SSH", doc["error"])

    def test_a_bought_server_is_kept_when_the_login_doesnt_work_yet(self):
        self.hetzner(); self.ssh([["", 255, ""]]); rc, out = self.make(); self.assertEqual(rc, 0, out)
        self.assertIn("saved, but couldn't log in yet", out); self.assertIn("(it is added; the login didn't work yet", out); self.assertTrue(os.path.exists(self.conf + "/newbox.conf"))

    def test_install_is_offered_and_asked_for(self):
        self.hetzner(); rc, out = self.make("--install"); self.assertEqual(rc, 1, out); self.assertIn("installing the VPNs (vpn-sync server install newbox)", out)
        self.assertIn("server bundle missing", out); self.assertIn("newbox is made and added: vpn-sync server install newbox tries again", out); self.assertTrue(os.path.exists(self.conf + "/newbox.conf"))


class Other(CLI_):
    def test_expire(self):
        self.server("tokyo")
        for bad in ("soon", "", "2026-1-1", "30"):
            rc, out = self.run_cli("expire", "tokyo", "tv", bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        rc, out = self.run_cli("expire", "tokyo", "tv", "2026-12-31"); self.assertEqual(rc, 0, out)
        self.assertTrue(any("vpn-usage expire tv 2026-12-31 --tz " in l for l in self.log("ssh")), self.log("ssh"))
        self.run_cli("expire", "tokyo", "tv", "never"); self.assertTrue(any(json.loads(l)[2].endswith("vpn-usage expire tv never") for l in self.log("ssh")))

    def test_guest_passes_and_a_pause_until_the_next_month(self):
        self.server("tokyo")
        for bad in (("guest", "tokyo", "tv", "--cleer"), ("guest", "tokyo", "tv", "--clear", "x"), ("guest", "tokyo"), ("guest", "tokyo", "a b"),
                    ("pause", "tokyo", "tv", "--until"), ("pause", "tokyo", "tv", "--until-next-month", "x")):
            rc, out = self.run_cli(*bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        sent = lambda: [json.loads(l)[2] for l in self.log("ssh")]
        for words, tail in ((("guest", "tokyo", "tv"), "vpn-usage guest tv"), (("guest", "tokyo", "tv", "--clear"), "vpn-usage guest tv --clear"),
                            (("pause", "tokyo", "tv", "--until-next-month"), "vpn-usage pause tv --until-next-month"), (("pause", "tokyo", "tv"), "vpn-usage pause tv")):
            rc, out = self.run_cli(*words); self.assertEqual(rc, 0, out); self.assertTrue(any(c.endswith(tail) for c in sent()), (tail, sent()))
        # a server whose tools are older says so, and nothing is changed
        self.ssh([["grep -q 'vpn-usage guest <name>'", 1, ""]]); os.remove(self.fake + "/ssh.log")
        rc, out = self.run_cli("guest", "tokyo", "tv"); self.assertEqual(rc, 1, out)
        self.assertIn("tokyo can't keep a list of guest passes yet: its server tools are too old (run: vpn-sync server install tokyo)", out)
        self.ssh([["grep -q -e --until-next-month", 1, ""]])
        rc, out = self.run_cli("pause", "tokyo", "tv", "--until-next-month"); self.assertEqual(rc, 1, out)
        self.assertIn("tokyo can't pause a device until the next month yet: its server tools are too old (run: vpn-sync server install tokyo)", out)
        self.assertFalse(any(re.search(r"sbin/vpn-usage (guest|pause) ", c) for c in sent()), sent())
        # and how such a pause reads
        self.ssh([["vpn-usage report", 0, "USAGEAT\t1\t2026-12-07\nUSAGE\ttv\t1\t1\t1\t1\nPAUSED\ttv\toverage\t2026-12-03\n"]])
        rc, out = self.run_cli("limits", "tokyo"); self.assertEqual(rc, 0, out); self.assertIn("paused until the next month", out)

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

    def test_dynamic_dns_with_a_name_of_your_own(self):
        """own: no token is asked for or sent, and what is wrong with it is where it leads, which is its owner's to change."""
        self.server("tokyo"); on = "DDNS\ton\town\tvpn.example.com\t203.0.113.1\t%s\t1700000000\t%s\n"
        for bad in (("own",), ("own", "nodot"), ("own", "1.2.3.4"), ("own", "a b")):
            rc, out = self.run_cli("ddns", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        self.ssh([["vpn-ddns set", 0, "vpn.example.com leads here\ndynamic DNS is on: profiles and links use vpn.example.com\n"], ["vpn-ddns status", 0, on % ("203.0.113.1", "-")]]
                 + self.profiles({"tv": "1"}))
        rc, out = self.run_cli("ddns", "tokyo", "own", "vpn.example.com", stdin=""); self.assertEqual(rc, 0, out)
        self.assertTrue(any(json.loads(l)[2].endswith("vpn-ddns set own vpn.example.com") for l in self.log("ssh")))
        self.assertFalse(os.path.exists(self.fake + "/stdin") and self.get(self.fake + "/stdin"), "nothing goes to the server on stdin")
        self.assertNotIn("token", out)
        self.assertTrue(any("vpn-endpoint-sync" in l for l in self.log("ssh")), "the profiles are synced")
        self.assertTrue(out.endswith("  dynamic DNS is on (a name of your own): profiles and links have vpn.example.com\n  vpn.example.com leads to 203.0.113.1, the server's IP\n" + on % ("203.0.113.1", "-")), out)
        # the server's tools are from before this choice: said, and nothing is tried
        open(self.fake + "/ssh.log", "w").close(); self.ssh([["grep -q 'set own'", 1, ""]])
        rc, out = self.run_cli("ddns", "tokyo", "own", "vpn.example.com"); self.assertNotEqual(rc, 0)
        self.assertIn("tokyo can't do this yet: its server tools are too old (run: vpn-sync server install tokyo)", out)
        self.assertFalse(any("vpn-ddns set" in l for l in self.log("ssh")))
        # refused: the server's reason is on the last line, where the Mac app reads it
        self.ssh([["vpn-ddns set", 70, "vpn-ddns: vpn.example.com doesn't lead to 203.0.113.1 yet (public resolvers say nothing); nothing was changed: give it an A record for 203.0.113.1 where you keep your DNS, and try again (one you have just added can take up to half an hour to be seen)\n"]])
        rc, out = self.run_cli("ddns", "tokyo", "own", "vpn.example.com"); self.assertNotEqual(rc, 0)
        self.assertTrue(out.rstrip().endswith("dynamic DNS on tokyo is as it was: vpn.example.com doesn't lead to 203.0.113.1 yet (public resolvers say nothing); nothing was changed: give it an A record for 203.0.113.1 where you keep your DNS, and try again (one you have just added can take up to half an hour to be seen)"), out)
        self.ssh([["vpn-ddns status", 0, on % ("203.0.113.9", "it leads to 203.0.113.9, not to this server's IP 203.0.113.1")]])
        rc, out = self.run_cli("ddns", "tokyo", "status"); self.assertEqual(rc, 0, out)
        self.assertIn("  ! vpn.example.com leads to 203.0.113.9, not the server's IP 203.0.113.1: change its record where you keep your DNS (nothing here moves a name of your own)\n", out)
        self.assertNotIn("the last update failed", out); self.assertNotIn("which moves it", out)

    def test_dynamic_dns(self):
        self.server("tokyo"); on = "DDNS\ton\tduckdns\ttokyo.duckdns.org\t203.0.113.1\t203.0.113.1\t1700000000\t-\n"
        for bad in ((), ("nope",), ("duckdns",), ("duckdns", "1.2.3.4"), ("duckdns", "a b"), ("cloudflare", "nodot"), ("status", "x"), ("off", "x")):
            rc, out = self.run_cli("ddns", "tokyo", *bad, stdin="token\n"); self.assertNotEqual(rc, 0, bad)
        rc, out = self.run_cli("ddns", "tokyo", "duckdns", "mytokyo", stdin=""); self.assertNotEqual(rc, 0); self.assertIn("no token given", out)
        self.assertEqual(self.log("ssh"), [])
        self.ssh([["vpn-ddns set", 0, "DuckDNS points tokyo.duckdns.org at 203.0.113.1\ndynamic DNS is on: profiles and links use tokyo.duckdns.org\n"], ["vpn-ddns status", 0, on]]
                 + self.profiles({"tv": "1"}))
        rc, out = self.run_cli("ddns", "tokyo", "duckdns", "mytokyo", stdin="  secret-token-123  \n"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.get(self.fake + "/stdin"), "secret-token-123\n"); self.assertNotIn("secret-token", "".join(self.log("ssh")) + out)
        self.assertTrue(any(json.loads(l)[2].endswith("vpn-ddns set duckdns mytokyo") for l in self.log("ssh")))
        self.assertIn("  server: dynamic DNS is on: profiles and links use tokyo.duckdns.org\n", out)
        self.assertTrue(any("vpn-endpoint-sync" in l for l in self.log("ssh")), "the profiles are synced")
        self.assertTrue(out.endswith("  dynamic DNS is on (DuckDNS): profiles and links have tokyo.duckdns.org\n  tokyo.duckdns.org leads to 203.0.113.1, the server's IP\n" + on), out)
        # status, also when something's wrong
        self.ssh([["vpn-ddns status", 0, "DDNS\ton\tcloudflare\tvpn.example.com\t203.0.113.1\t203.0.113.9\t1700000000\tno answer from Cloudflare\n"]])
        rc, out = self.run_cli("ddns", "tokyo", "status"); self.assertEqual(rc, 0, out)
        for line in ("  dynamic DNS is on (Cloudflare): profiles and links have vpn.example.com\n", "  ! vpn.example.com leads to 203.0.113.9, not the server's IP 203.0.113.1 (run: vpn-sync tokyo, which moves it)\n",
                     "  ! the last update failed: no answer from Cloudflare (tried again every 15 minutes)\n"):
            self.assertIn(line, out)
        self.ssh([["vpn-ddns status", 0, "DDNS\toff\n"]]); rc, out = self.run_cli("ddns", "tokyo", "status"); self.assertTrue(rc == 0 and out.endswith("ok\n  dynamic DNS is off: profiles and links have the IP\nDDNS\toff\n"), out)
        # refused: nothing changed, so nothing to sync
        open(self.fake + "/ssh.log", "w").close()
        self.ssh([["vpn-ddns set", 65, "vpn-ddns: DuckDNS refused the update: is the name in the account whose token this is?; nothing was changed\n"]])
        rc, out = self.run_cli("ddns", "tokyo", "cloudflare", "vpn.example.com", stdin="tok\n"); self.assertNotEqual(rc, 0)
        self.assertIn("  server: DuckDNS refused the update", out); self.assertIn("dynamic DNS on tokyo is as it was", out)
        self.assertFalse(any("vpn-endpoint-sync" in l for l in self.log("ssh")))
        self.ssh([["vpn-ddns off", 0, "dynamic DNS is off: profiles and links use 203.0.113.1 again\n"], ["vpn-ddns status", 0, "DDNS\toff\n"]] + self.profiles({"tv": "1"}))
        rc, out = self.run_cli("ddns", "tokyo", "off"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("DDNS\toff\n"), out)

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

    def test_a_second_port_on_tcp_443_when_thats_free(self):
        for more, port in (("", "443"), ("PORT\treality\ttcp\t443\n", "8443"), ("PORT\treality\ttcp\t8443\n", "443")):
            self.server("tokyo"); self.put(self.fake + "/ssh.log", "")
            self.ssh([["test -x", 0, ""], ["vpn-openvpn-fallback status", 0, "FALLBACK\toff\n"], ["vpn-status", 0, "SNAPSHOT\t1\nPORT\topenvpn\tudp\t1194\n" + more], ["vpn-openvpn-fallback enable", 1, "no\n"]])
            self.run_cli("ports", "fallback", "tokyo", "on", "--no-snapshot")
            self.assertTrue(any("vpn-openvpn-fallback enable tcp %s " % port in l for l in self.log("ssh")), (more, self.log("ssh")))

    def test_names_that_mean_something_to_ports(self):
        for n in ("set", "open", "fallback"):
            rc, out = self.run_cli("server", "add", n, "--host", "203.0.113.1", "--key", self.key, "--hostkey-line", HOSTKEY % "x")
            self.assertNotEqual(rc, 0); self.assertIn("pick another", out)

    def test_aws_options_that_dont_apply(self):
        self.server("tokyo", region="ap-northeast-1")
        for bad in (("state", "tokyo", "--dry-run"), ("stop", "tokyo", "--wait"), ("start", "tokyo", "--dry-run"), ("state", "tokyo", "--wait")):
            rc, out = self.run_cli("aws", *bad); self.assertNotEqual(rc, 0, bad); self.assertIn("for s", out)
        rc, out = self.run_cli("aws", "stop", "tokyo", "--keep-ports", "--dry-run"); self.assertEqual(rc, 0, out); self.assertIn("the Lightsail firewall stays as it is", out)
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

    def folder(self, *names):
        d = os.path.join(self.home, "Backups of mine"); os.makedirs(d, exist_ok=True)
        for n in names: self.put(os.path.join(d, n), "old")
        return d

    def test_every_server_into_one_folder(self):
        self.server("tokyo"); self.server("usa"); self.ssh([["vpn-backup create", 0, "@" + self.archive()]])
        rc, out = self.run_cli("backups"); self.assertEqual(rc, 0, out)
        self.assertIn("No folder for backups yet", out); self.assertIn("No passphrase in %s yet: vpn-sync backups passphrase" % SECRET_IN, out)
        self.assertRegex(out, r"tokyo +no backup yet\n"); self.assertEqual(self.log("ssh"), [])
        rc, out = self.run_cli("backups", "now"); self.assertNotEqual(rc, 0); self.assertIn("no folder for backups yet", out)
        rc, out = self.run_cli("backups", "now", "--folder", self.home + "/nowhere"); self.assertNotEqual(rc, 0); self.assertIn("isn't there", out)
        d = self.folder("VPNSync-tokyo-2026-01-01-0000.vpnbackup", "VPNSync-tokyo-2026-01-02-0000.vpnbackup", "VPNSync-tokyo-2026-01-03-0000.vpnbackup",
                        "VPNSync-tokyo2-2026-01-01-0000.vpnbackup", "VPNSync-tokyo-mine.vpnbackup", "notes.txt")
        self.put(self.fake + "/keychain-vpn-sync-backups", self.PW + "\n")
        rc, out = self.run_cli("backups", "now", "--folder", d, "--keep", "02"); self.assertEqual(rc, 0, out)
        left = sorted(os.listdir(d)); new = [n for n in left if re.match(r"VPNSync-(tokyo|usa)-%s-\d{4}\.vpnbackup$" % time.strftime("%Y-%m-%d"), n)]
        self.assertEqual(len(new), 2, left); self.assertNotIn(self.PW, out)
        # each server's newest two stay; a name this doesn't make is never removed
        self.assertEqual(sorted(set(left) - set(new)), ["VPNSync-tokyo-2026-01-03-0000.vpnbackup", "VPNSync-tokyo-mine.vpnbackup", "VPNSync-tokyo2-2026-01-01-0000.vpnbackup", "notes.txt"])
        self.assertIn("removed the older VPNSync-tokyo-2026-01-02-0000.vpnbackup", out)
        for n in new:
            self.assertEqual(os.stat(os.path.join(d, n)).st_mode & 0o777, 0o600)
            rc, out = self.run_cli("backup", "--show", os.path.join(d, n), stdin=self.PW + "\n"); self.assertEqual(rc, 0, out); self.assertIn("devices: phone, tv", out)
        # again in the same minute: that's the backup
        rc, out = self.run_cli("backups", "now", "--folder", d, "--keep", "2")
        if time.strftime("%Y-%m-%d-%H%M") in new[0]: self.assertIn("has a backup from this minute", out)

    def test_due_and_what_goes_as_the_app_has_it(self):
        """tests/parity/backups.json: when a backup is due and which older ones go. The Mac app's rules are asked the same in tests/test_shared.swift."""
        cases = json.loads(self.get(os.path.join(HERE, "parity", "backups.json")))
        stamp = lambda ago: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - ago))
        self.put(self.fake + "/keychain-vpn-sync-backups", "a long passphrase here")
        self.ssh([["vpn-backup create", 0, "@" + self.archive()]]); d = self.folder()
        only = lambda names: [os.remove(os.path.join(self.conf, f)) for f in os.listdir(self.conf) if f.endswith(".conf")] and None or [self.server(s) for s in names]
        self.assertGreaterEqual(len(cases["due"]), 4); self.assertGreaterEqual(len(cases["prune"]), 5)
        for i, c in enumerate(cases["due"]):
            only(c["servers"]); d = os.path.join(self.home, "due %d" % i); os.makedirs(d)
            results = {s: {k: (stamp(v) if k in ("made", "tried") else v) for k, v in r.items()} for s, r in c["results"].items()}
            self.put(self.conf + "/backups.json", json.dumps({"folder": d if c["folder"] else "", "every": c["every"], "keep": 50, "skipped": c["skipped"], "results": results}))
            rc, out = self.run_cli("backups", "now", "--due")
            self.assertEqual(sorted(re.findall(r"(?m)^== backing up (\S+)", out)), sorted(c["due"]), (i, out))
        only(["tokyo"])
        for i, c in enumerate(cases["prune"]):
            d2 = os.path.join(self.home, "prune %d" % i); os.makedirs(d2)
            for n in c["names"]: self.put(os.path.join(d2, n), "old")
            self.put(self.conf + "/backups.json", "{}")
            rc, out = self.run_cli("backups", "set", "--folder", d2, "--every", "day", "--keep", str(c["keep"])); self.assertEqual(rc, 0, out)
            rc, out = self.run_cli("backups", "now", "tokyo"); self.assertEqual(rc, 0, out)
            left = set(os.listdir(d2)); self.assertEqual(sorted(n for n in c["names"] if n not in left), c["deleted"], (i, out))
            self.assertEqual(len([n for n in left if n not in c["names"]]), 1, left)       # (and the one just made is there)

    def test_the_plan_from_a_terminal(self):
        self.server("tokyo"); self.server("usa"); self.ssh([["vpn-backup create", 0, "@" + self.archive()]]); d = self.folder()
        plan = lambda: json.loads(self.get(self.conf + "/backups.json"))
        # what the app wrote, and what another version put there, stays
        self.put(self.conf + "/backups.json", json.dumps({"folder": "", "every": "off", "keep": 5, "skipped": [], "later": {"x": 1},
                                                         "results": {"usa": {"made": "2026-01-01T00:00:00Z", "file": "old", "warned": "2026-01-02T00:00:00Z"}}}))
        rc, out = self.run_cli("backups", "set", "--folder", d, "--every", "day", "--keep", "03", "--skip", "usa"); self.assertEqual(rc, 0, out)
        self.assertEqual({k: v for k, v in plan().items() if k != "results"}, {"folder": os.path.realpath(d), "every": "day", "keep": 3, "skipped": ["usa"], "later": {"x": 1}})
        self.assertEqual(os.stat(self.conf + "/backups.json").st_mode & 0o777, 0o600)
        self.assertIn("Backups go to %s, every day; the newest 3 of each server are kept." % os.path.realpath(d), out); self.assertRegex(out, r"usa +left out")
        for args, why in ((("--every", "hour"), "day, week or off"), (("--keep", "0"), "1 or more"), (("--skip", "nobody"), "no server named 'nobody'"), (("--folder", d + "/none"), "no folder"), (("--keep",), "needs a value")):
            rc, out = self.run_cli("backups", "set", *args); self.assertEqual(rc, 1, args); self.assertIn(why, out)
        # the passphrase: twice at a terminal, a line otherwise; in the Keychain in any writing, and in nobody's arguments
        rc, out = self.run_cli("backups", "passphrase", stdin="short\n"); self.assertEqual(rc, 1); self.assertIn("at least 10 characters", out)
        pw = "密码是很长的一句话 and more"
        rc, out = self.run_cli("backups", "passphrase", stdin=pw + "\n"); self.assertEqual(rc, 0, out); self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-backups"), pw)
        self.assertNotIn(pw, out)
        # what is due: tokyo has none yet; usa is left out
        rc, out = self.run_cli("backups", "now", "--due"); self.assertEqual(rc, 0, out); made = os.listdir(d)
        self.assertEqual(len(made), 1); self.assertTrue(made[0].startswith("VPNSync-tokyo-")); r = plan()["results"]
        self.assertEqual(r["tokyo"]["file"], made[0]); self.assertRegex(r["tokyo"]["made"], r"^20\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ$"); self.assertEqual(r["usa"]["file"], "old")
        rc, out = self.run_cli("backup", "--show", os.path.join(d, made[0]), stdin=pw + "\n"); self.assertEqual(rc, 0, out)
        # now nothing is due, and nothing is asked of a server
        n = len(self.log("ssh")); self.assertEqual(self.run_cli("backups", "now", "--due"), (0, "")); self.assertEqual(len(self.log("ssh")), n)
        # taken in again, usa is due (its last is from January); one that fails is said in the plan, and waits 3 hours
        self.run_cli("backups", "set", "--include", "usa"); self.ssh([["vpn-backup create", 1, ""]])
        rc, out = self.run_cli("backups", "now", "--due"); self.assertEqual(rc, 1, out); r = plan()["results"]["usa"]
        self.assertIn("couldn't make it", r["error"]); self.assertEqual(r["made"], "2026-01-01T00:00:00Z"); self.assertEqual(r["warned"], "2026-01-02T00:00:00Z")
        n = len(self.log("ssh")); self.assertEqual(self.run_cli("backups", "now", "--due"), (0, "")); self.assertEqual(len(self.log("ssh")), n)
        # one at a time, with the app and with launchd's run: what runs by itself leaves it to whoever is at it, and
        # a backup asked for by hand waits; what a program that died left behind is taken after an hour
        self.put(self.conf + "/backups.json", json.dumps(dict(plan(), results={}))); self.ssh([["vpn-backup create", 0, "@" + self.archive()]])
        os.mkdir(self.conf + "/backups.lock"); n = len(os.listdir(d))
        self.assertEqual(self.run_cli("backups", "now", "--due"), (0, "")); self.assertEqual(len(os.listdir(d)), n); self.assertEqual(plan()["results"], {})
        rc, out = self.run_cli("backups", "now", "tokyo"); self.assertEqual(rc, 1, out); self.assertIn("another backup is being made: waiting", out); self.assertIn("another one is still running", out)
        self.assertTrue(os.path.isdir(self.conf + "/backups.lock"))
        old = time.time() - 2 * 3600; os.utime(self.conf + "/backups.lock", (old, old))
        rc, out = self.run_cli("backups", "now", "--due"); self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(self.conf + "/backups.lock"))
        self.assertEqual(sorted(plan()["results"]), ["tokyo", "usa"])
        # another folder for once: the plan isn't told
        self.ssh([["vpn-backup create", 0, "@" + self.archive()]]); other = os.path.join(self.home, "elsewhere"); os.makedirs(other)
        before = plan(); rc, out = self.run_cli("backups", "now", "tokyo", "--folder", other); self.assertEqual(rc, 0, out); self.assertEqual(plan(), before)
        # without a passphrase, what runs by itself asks for nothing
        os.remove(self.fake + "/keychain-vpn-sync-backups"); self.run_cli("backups", "set", "--every", "week")
        self.put(self.conf + "/backups.json", json.dumps(dict(plan(), results={})))
        rc, out = self.run_cli("backups", "now", "--due", stdin=pw + "\n"); self.assertEqual(rc, 1); self.assertIn("no passphrase for backups in %s: vpn-sync backups passphrase" % SECRET_MINE, out)

    @MAC_ONLY
    def test_by_itself_is_launchds(self):
        self.server("tokyo"); d = self.folder(); agent = self.home + "/Library/LaunchAgents/com.vpnsync.backups.plist"
        for ready, why in ((lambda: None, "no folder for backups yet"), (lambda: self.run_cli("backups", "set", "--folder", d), "say how often first"),
                           (lambda: self.run_cli("backups", "set", "--every", "week"), "no passphrase in the Keychain yet")):
            ready(); rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 1, out); self.assertIn(why, out); self.assertFalse(os.path.exists(agent))
        self.assertEqual(self.log("launchctl"), []); self.assertEqual(self.run_cli("backups", "auto", "status"), (0, "off\n"))
        self.put(self.fake + "/keychain-vpn-sync-backups", self.PW)
        rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 0, out)
        import plistlib
        with open(agent, "rb") as f: job = plistlib.load(f)
        self.assertEqual(job["ProgramArguments"], [os.path.realpath(CLI), "backups", "now", "--due"]); self.assertEqual(job["StartInterval"], 3600); self.assertEqual(job["Label"], "com.vpnsync.backups")
        self.assertEqual([l.split("\t")[0] for l in self.log("launchctl")], ["bootout", "bootstrap"]); self.assertEqual(self.log("launchctl")[1].split("\t")[2], agent)
        self.assertIn("also while the Mac app is closed", self.run_cli("backups")[1]); self.assertIn("on:", self.run_cli("backups", "auto", "status")[1])
        rc, out = self.run_cli("backups", "auto", "off"); self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(agent)); self.assertEqual(self.log("launchctl")[-1].split("\t")[0], "bootout")

    def test_a_stopped_server_on_another_cloud(self):
        self.server("tokyo", extra="PROVIDER=hetzner\nPROVIDER_ID=42\n"); self.put(self.fake + "/keychain-vpn-sync-hetzner", TOKENS["hetzner"])
        self.ssh([["vpn-backup create", 0, "@" + self.archive()]]); self.put(self.fake + "/keychain-vpn-sync-backups", self.PW)
        self.run_cli("backups", "set", "--folder", self.folder(), "--every", "day")
        self.put(self.fake + "/cloud.json", json.dumps({"GET /servers/42": hz("off")}))
        n = len(self.log("ssh")); self.assertEqual(self.run_cli("backups", "now", "--due"), (0, "")); self.assertEqual(len(self.log("ssh")), n)
        self.assertEqual([json.loads(l)[1] for l in self.log("cloud")], ["/servers/42"])

    def test_a_stopped_server_and_the_backup_just_made(self):
        self.server("tokyo", region="ap-northeast-1"); self.ssh([["vpn-backup create", 0, "@" + self.archive()]]); self.put(self.fake + "/keychain-vpn-sync-backups", self.PW)
        # (two from another time zone, whose names come after any made now)
        d = self.folder("VPNSync-tokyo-2099-01-01-0900.vpnbackup", "VPNSync-tokyo-2099-01-02-0900.vpnbackup", "notes.txt")
        self.run_cli("backups", "set", "--folder", d, "--every", "day", "--keep", "2")
        plan = lambda: json.loads(self.get(self.conf + "/backups.json"))
        # a Lightsail server that is stopped: nothing is tried, and nothing is a failure
        state = lambda s: {"instance": {"state": {"name": s}, "publicIpAddress": "203.0.113.1"}}
        self.aws({"get-instance": state("stopped")})
        n = len(self.log("ssh")); self.assertEqual(self.run_cli("backups", "now", "--due"), (0, "")); self.assertEqual(plan()["results"], {}); self.assertEqual(len(self.log("ssh")), n)
        self.assertFalse(os.path.exists(self.conf + "/backups.lock"))
        # running again, it is made; of the others the newest stays, and the one just made is never the one that goes
        self.aws({"get-instance": state("running")})
        rc, out = self.run_cli("backups", "now", "--due"); self.assertEqual(rc, 0, out); new = plan()["results"]["tokyo"]["file"]
        self.assertEqual(sorted(os.listdir(d)), sorted([new, "VPNSync-tokyo-2099-01-02-0900.vpnbackup", "notes.txt"])); self.assertNotIn("2099", new)

    @MAC_ONLY
    def test_on_already_stays_on(self):
        self.server("tokyo"); d = self.folder(); self.put(self.fake + "/keychain-vpn-sync-backups", self.PW)
        self.run_cli("backups", "set", "--folder", d, "--every", "day")
        rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 0, out); n = len(self.log("launchctl"))
        # (taking it out and in again would end a backup it is making)
        rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 0, out); self.assertIn("on already", out)
        self.assertEqual([l.split("\t")[0] for l in self.log("launchctl")[n:]], ["print"])
        # the plan moved: it is told again
        self.put(self.home + "/Library/LaunchAgents/com.vpnsync.backups.plist", "old")
        rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 0, out); self.assertEqual([l.split("\t")[0] for l in self.log("launchctl")[-2:]], ["bootout", "bootstrap"])

    def test_a_passphrase_in_any_writing(self):
        """The Keychain hands over a passphrase that isn't plain letters as hex: the backup is made with the passphrase."""
        for pw in ("密码是很长的一句话，没有人猜得到", 'with "quotes" and \\back', "deadbeefdeadbeefdead"):
            self.server("tokyo"); self.ssh([["vpn-backup create", 0, "@" + self.archive()]]); d = self.folder()
            for n in os.listdir(d): os.remove(os.path.join(d, n))
            self.put(self.fake + "/keychain-vpn-sync-backups", pw)
            rc, out = self.run_cli("backups", "now", "--folder", d); self.assertEqual(rc, 0, out)
            f = os.path.join(d, os.listdir(d)[0])
            rc, out = self.run_cli("backup", "--show", f, stdin=pw + "\n"); self.assertEqual(rc, 0, (pw, out)); self.assertIn("devices: phone, tv", out)

    def test_the_folder_and_who_is_left_out_are_the_apps(self):
        self.server("tokyo"); self.server("usa", host="203.0.113.9"); self.ssh([["vpn-backup create", 0, "@" + self.archive()]])
        d = self.folder("VPNSync-usa-2026-01-01-0000.vpnbackup")
        self.put(self.conf + "/backups.json", json.dumps({"folder": d, "every": "week", "keep": 3, "skipped": ["tokyo"], "results": {}}))
        rc, out = self.run_cli("backups"); self.assertEqual(rc, 0, out)
        self.assertIn("Backups go to %s, every week; the newest 3 of each server are kept." % d, out)
        self.assertRegex(out, r"tokyo +left out"); self.assertRegex(out, r"usa +VPNSync-usa-2026-01-01-0000\.vpnbackup")
        # no passphrase in the Keychain: asked for, and a short one isn't taken
        rc, out = self.run_cli("backups", "now", stdin="short\n"); self.assertNotEqual(rc, 0); self.assertIn("at least 10 characters", out)
        rc, out = self.run_cli("backups", "now", stdin=self.PW + "\n"); self.assertEqual(rc, 0, out)
        self.assertEqual(len([n for n in os.listdir(d) if n.startswith("VPNSync-usa-")]), 2); self.assertEqual([n for n in os.listdir(d) if "tokyo" in n], [])
        # named, it's backed up all the same; a server that can't be reached doesn't stop the others
        self.server("usa", host="203.0.113.9", extra="VPN_HOSTS=\n"); self.blocked("203.0.113.9:22", "10.8.0.1:22", "10.7.0.1:22")
        os.remove(os.path.join(d, [n for n in os.listdir(d) if time.strftime("%Y-%m-%d") in n][0]))
        rc, out = self.run_cli("backups", "now", "usa", "tokyo", stdin=self.PW + "\n"); self.assertEqual(rc, 1, out)
        self.assertIn("! no backup of usa was made", out); self.assertEqual(len([n for n in os.listdir(d) if n.startswith("VPNSync-tokyo-")]), 1)
        rc, out = self.run_cli("backups", "now", "nobody", stdin=self.PW + "\n"); self.assertNotEqual(rc, 0); self.assertIn("no server named 'nobody'", out)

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

    def test_amneziawg_adguard_and_alerts_are_named(self):
        """Format 2 holds AmneziaWG, AdGuard Home's settings and the alerts: shown, restored under the server's name; a newer one is refused."""
        m = self.MANIFEST.replace("format 1", "format 2") + "addon amneziawg 51821 10.66.1.0/24\naddon adguard 0 10.7.0.1\naddon bbr 0\nalerts telegram\n"
        f, rc, out = self.make(manifest=m); self.assertEqual(rc, 0, out)
        for line in ("add-on amneziawg on port 51821", "add-on adguard with its settings", "alerts to Telegram", "not in it: AdGuard Home"): self.assertIn("  " + line + "\n", out)
        self.assertRegex(out, r"  add-on bbr\n")
        self.bundle(); self.restore_rules(); rc, out = self.run_cli("restore", "tokyo", f, stdin=self.PW + "\n"); self.assertEqual(rc, 0, out)
        self.assertIn("alerts to Telegram", out)
        self.assertTrue(any("vpn-backup restore --label tokyo" in c for c in [json.loads(l)[2] for l in self.log("ssh")]), self.log("ssh"))
        os.remove(f); f, rc, out = self.make(manifest=m.replace("format 2", "format 3")); self.assertEqual(rc, 0, out)
        self.restore_rules(); self.put(self.fake + "/ssh.log", ""); rc, out = self.run_cli("restore", "tokyo", f, stdin=self.PW + "\n"); self.assertNotEqual(rc, 0, out)
        self.assertIn("made by a newer VPN Sync", out); self.assertFalse(any("install.sh" in l for l in self.log("ssh")))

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
        for sh in [x for x in ("/bin/sh", "/bin/bash", "/bin/zsh") if os.path.exists(x)]:
            out.append(subprocess.run([sh, "-c", cmd.replace("/usr/local/sbin/" + tool, "printf '%s\\0'")], stdout=subprocess.PIPE, check=True, env={"PATH": "/usr/bin:/bin"}).stdout.decode().split("\0")[:-1])
        for other in out[1:]: self.assertEqual(out[0], other)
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
                    ("person", "tokyo", "set", "$(id)", "x"), ("person", "tokyo", "limit"), ("person", "tokyo", "limit", "Al", "--daily", "x;id"),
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
        for bad in (("--down",), ("--down", "0.05"), ("--down", "10001"), ("--down", "-1"), ("--down", "1;id"), ("--clear", "--down", "1"), ("20",), ("--down", "1", "x")):
            rc, out = self.run_cli("cap", "tokyo", "tv", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        # with nothing said about it, the device as it is (what the menus run when every answer is left empty); a person's limit the same
        rc, out = self.run_cli("cap", "tokyo", "tv"); self.assertEqual(rc, 0, out); self.assertIn("/usr/local/sbin/vpn-usage report", " ".join(self.cmds())); self.assertNotIn("vpn-usage cap", " ".join(self.cmds()))
        rc, out = self.run_cli("person", "tokyo", "limit", "Al"); self.assertEqual(rc, 0, out); self.assertNotIn("person-limit", " ".join(self.cmds()))
        rc, out = self.run_cli("backups", "set"); self.assertEqual(rc, 0, out); self.assertIn("vpn-sync backups set --folder", out)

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

    def test_places(self):
        for args, want in ((("2",), "tv 2"), (("20", "--action", "pause"), "tv 20 --action pause"), (("1", "--action", "alert"), "tv 1 --action alert"), (("none",), "tv none")):
            self.put(self.fake + "/ssh.log", ""); rc, out = self.run_cli("places", "tokyo", "tv", *args); self.assertEqual(rc, 0, out)
            self.assertIn("/usr/local/sbin/vpn-usage places " + want, self.cmds()); self.assertIn("vpn-usage report", " ".join(self.cmds()))
        # with no number: what the server says, and nothing else
        self.ssh([["vpn-usage places tv$", 0, "places at once for tv: at most 2, pauses; in use from 3 places now (198.51.100.0/24,192.0.2.0/24)\n"]])
        rc, out = self.run_cli("places", "tokyo", "tv"); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("in use from 3 places now (198.51.100.0/24,192.0.2.0/24)\n"), out)
        # (a number alone goes as it is: vpn-usage keeps what the limit did)
        for args, want in ((("2",), ["2"]), (("3", "--action", "pause"), ["3", "--action", "pause"]), (("none",), ["none"])):
            self.put(self.fake + "/ssh.log", ""); rc, out = self.run_cli("person", "tokyo", "places", NASTY, *args); self.assertEqual(rc, 0, out)
            self.assertEqual(self.words(self.cmds("vpn-usage person-places")[0], "vpn-usage"), ["person-places", NASTY] + want)

    def test_places_bad_arguments(self):
        # what vpn-usage wouldn't take is refused here, with its words and its exit code, and no server is asked
        for args, why in ((("0",), "1 to 20"), (("21",), "1 to 20"), (("05",), "1 to 20"), (("2;id",), "1 to 20"), (("$(id)",), "1 to 20"), (("--action", "pause"), "1 to 20"), (("none", "--action", "pause"), "1 to 20"),
                          (("2", "--actions", "pause"), "unknown option: --actions"), (("2", "pause"), "unknown option: pause"), (("2", "--action"), "alert or pause"), (("2", "--action", "stop"), "alert or pause"), (("2", "--action", "pause", "x"), "alert or pause")):
            for before in (("places", "tokyo", "tv"), ("person", "tokyo", "places", "Al")):
                rc, out = self.run_cli(*(before + args)); self.assertEqual(rc, 64, (before, args, out)); self.assertIn(why, out)
        rc, out = self.run_cli("person", "tokyo", "places", "Al"); self.assertEqual(rc, 64, out); self.assertIn("1 to 20", out)
        for bad in (("places",), ("places", "tokyo"), ("places", "tokyo", "t v"), ("places", "tokyo", "$(id)", "2"), ("person", "tokyo", "places"), ("person", "tokyo", "places", "@x", "2")):
            rc, out = self.run_cli(*bad); self.assertEqual(rc, 1, (bad, out))
        self.assertEqual(self.log("ssh"), [])

    def test_places_on_older_tools_and_the_tools_own_errors(self):
        commands = (("places", "tokyo", "tv"), ("places", "tokyo", "tv", "2"), ("person", "tokyo", "places", "Al", "2"))
        self.ssh([["test -x", 0, ""], ["vpn-usage (places|person-places)", 64, OLD_HELP]])
        for a in commands:
            rc, out = self.run_cli(*a); self.assertEqual(rc, 1, out); self.assertIn("server tools are too old (run: vpn-sync server install tokyo)", out); self.assertNotIn("vpn-usage collect", out)
        for code, text in ((64, "give a number from 1 to 20, or none\n"), (66, "no device named tv\n"), (75, "vpn-usage is busy; try again\n")):
            self.ssh([["test -x", 0, ""], ["vpn-usage (places|person-places)", code, text]])
            for a in commands: rc, out = self.run_cli(*a); self.assertEqual(rc, code, (a, out)); self.assertIn(text, out)

    def test_places_in_the_tables_the_live_view_and_json(self):
        report = self.REPORT + ("PLACES\ttv\t2\tpause\nPLACES\told\t1\talert\nPPLACES\tAlex 陈\t3\tpause\nINUSE\ttv\t3\t198.51.100.0/24,192.0.2.0/24,2001:db8:1::/48\n"
                                "INUSE\tpc\t2\t198.51.100.0/24,192.0.2.0/24\nPAUSED\tphone\tplaces\t2026-11-30\nPAUSED\tmac\tplaces\t2026-11-30\tAlex 陈\n")
        self.ssh([["vpn-usage report", 0, report]])
        rc, out = self.run_cli("usage", "tokyo"); self.assertEqual(rc, 0, out); row = {l.split()[0]: l for l in out.splitlines()}
        self.assertIn("in use from 3 places, at most 2 places at once (pauses)", row["tv"]); self.assertTrue(row["old"].endswith("active, at most 1 places at once"), row["old"])
        self.assertIn("in use from 2 places", row["pc"]); self.assertNotIn("at most", row["pc"]); self.assertIn("paused, in use from too many places", row["phone"]); self.assertIn("paused, too many devices in use at once (Alex 陈)", row["mac"])
        rc, out = self.run_cli("limits", "tokyo"); self.assertIn("old ", out)
        rc, out = self.run_cli("person", "tokyo"); self.assertTrue(out.splitlines()[-1].endswith("Alex 陈: tv, phone; at most 3 devices at once (pauses)"), out)
        t = self.json_of("usage", "tokyo")["servers"][0]; d = {x["name"]: x for x in t["devices"]}
        self.assertEqual(d["tv"]["places"], {"now": 3, "networks": ["198.51.100.0/24", "192.0.2.0/24", "2001:db8:1::/48"], "limit": 2, "action": "pause"})
        self.assertEqual(d["pc"]["places"], {"now": 2, "networks": ["198.51.100.0/24", "192.0.2.0/24"], "limit": None, "action": None})
        self.assertEqual(d["old"]["places"], {"now": None, "networks": [], "limit": 1, "action": "alert"}); self.assertIsNone(d["phone"]["places"])
        self.assertEqual(d["phone"]["paused"]["reason"], "places"); self.assertEqual(t["people"][0]["places"], {"limit": 3, "action": "pause"})
        self.assertIn("old", [x["name"] for x in self.json_of("limits", "tokyo")["servers"][0]["devices"]])
        self.ssh([["vpn-status$", 0, "SNAPSHOT\t100\n" + report + "END\n"]])
        rc, out = self.run_cli("live", "tokyo", "--once"); self.assertEqual(rc, 0, out)
        self.assertIn("phone (in use from too many places)", out); self.assertIn("mac (too many devices in use at once)", out); self.assertIn("In use from several places: tv (3), pc (2)\n", out)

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
            self.assertIn("paused until midnight (Alex 陈), until 2026-12-31 (Alex 陈)  [Living room, Alex 陈, TV]", row["tv"])       # (what it is: worked out from its name, as the app does)
            self.assertIn("active, until 2026-12-01, at most 20 down 0.5 up Mbit/s  [Alex 陈, Phone]", row["phone"])
            self.assertIn("outside its hours, hours 1-5 07:00-22:00  [Desk, Windows PC]", row["pc"]); self.assertTrue(row["old"].endswith("active"), row["old"])
        rc, out = self.run_cli("limits", "tokyo"); self.assertNotIn("old ", out); self.assertIn("pc ", out)

    def test_json_usage(self):
        self.ssh([["vpn-usage report", 0, self.REPORT + "UNCOUNTED\treality\n"]])
        got = self.json_of("usage", "tokyo"); self.assertEqual(list(got), ["servers"]); (t,) = got["servers"]
        self.assertEqual((t["name"], t["at"], t["day"], t["uncounted"]), ("tokyo", 1, "2026-11-30", ["reality"]))
        d = {x["name"]: x for x in t["devices"]}; self.assertEqual(sorted(d), ["old", "pc", "phone", "tv"])
        self.assertEqual((d["tv"]["today_down_bytes"], d["tv"]["month_up_bytes"], d["old"]["today_up_bytes"]), (1073741824, 0, 1))
        self.assertEqual((d["tv"]["label"], d["tv"]["person"], d["old"]["label"]), ("Living room", "Alex 陈", None))
        self.assertEqual(d["tv"]["paused"], {"reason": "daily", "since": "2026-11-30", "person": "Alex 陈"}); self.assertEqual(d["pc"]["paused"], {"reason": "hours", "since": "2026-11-30", "person": None})
        self.assertEqual(d["phone"]["cap"], {"down_kbit": 20000, "up_kbit": 500}); self.assertEqual(d["pc"]["hours"], "1-5 07:00-22:00"); self.assertIsNone(d["old"]["cap"])
        # (the last day is its own or its person's, whichever comes first, as the text says)
        self.assertEqual((d["phone"]["expires"], d["phone"]["expires_of_person"], d["tv"]["expires"], d["tv"]["expires_of_person"]), ("2026-12-01", None, "2026-12-31", "Alex 陈"))
        self.assertEqual(t["people"], [{"name": "Alex 陈", "limit": {"daily_bytes": 2147483648, "monthly_bytes": 0, "action": "pause"}, "expires": "2026-12-31", "places": None}])
        # limits: those with a limit, a pause, a last day, hours or a cap
        self.assertEqual([x["name"] for x in self.json_of("limits", "tokyo")["servers"][0]["devices"]], ["pc", "phone", "tv"])
        # more servers: each in its own entry; one that doesn't answer says so, and the exit code is 1
        self.server("usa", host="203.0.113.9"); self.blocked("203.0.113.9:22", "10.8.0.1:22", "10.7.0.1:22")
        got = self.json_of("usage", rc=1); self.assertEqual([x["name"] for x in got["servers"]], ["tokyo", "usa"]); self.assertIn("error", got["servers"][1]); self.assertNotIn("error", got["servers"][0])
        self.assertEqual(self.run_cli("usage", "tokyo", "--raw", "--json")[0], 1)
        self.ssh([["vpn-usage report", 0, "USAGEAT\t1\t2026-11-30\n"]]); self.assertEqual(self.json_of("usage", "tokyo")["servers"][0]["devices"], [])

    def test_the_usage_table_as_the_app_lists_them(self):
        self.ssh([["vpn-usage report", 0, self.REPORT]])
        for a in (("pin", "tokyo", "old"), ("kind", "tokyo", "old", "laptop")): self.assertEqual(self.run_cli("prefs", *a)[0], 0)
        rc, out = self.run_cli("usage", "tokyo"); self.assertEqual(rc, 0, out)
        rows = [l for l in out.splitlines() if l.split()[:1] and l.split()[0].rstrip("*") in ("tv", "phone", "pc", "old")]
        self.assertEqual([r.split()[0] for r in rows], ["old*", "tv", "pc", "phone"], out); self.assertTrue(rows[0].endswith("active  [Laptop]"), rows[0])
        # under the person they belong to, who is then not named on each line
        self.assertEqual(self.run_cli("prefs", "group", "on")[0], 0)
        rc, out = self.run_cli("usage", "tokyo"); lines = out.splitlines(); i = lines.index("Alex 陈:"); j = lines.index("nobody's:"); self.assertLess(i, j)
        self.assertEqual([l.split()[0] for l in lines[i + 1:j]], ["tv", "phone"]); self.assertEqual([l.split()[0] for l in lines[j + 1:]], ["old*", "pc"])
        self.assertTrue(lines[i + 1].endswith("[Living room, TV]"), lines[i + 1])
        # one device's own line has no heading
        rc, out = self.run_cli("limit", "tokyo", "tv"); self.assertNotIn("Alex 陈:", out); self.assertIn("[Living room, Alex 陈, TV]", out)
        # near its limit: at the part of a limit where the app warns (80% until chosen); the app's other choices about notices are set here too
        self.ssh([["vpn-usage report", 0, self.REPORT + "LIMIT\told\t4\t0\talert\n"]])       # (2 of the 4 bytes of its day)
        self.assertNotIn("near its limit", self.run_cli("limit", "tokyo", "old")[1]); self.assertIn("Warns        at 80% of a limit", self.run_cli("prefs")[1])
        self.assertEqual(self.run_cli("prefs", "warn", "50"), (0, "At 50% of a limit the app warns (after it's opened again), and vpn-sync usage says near its limit.\n"))
        rc, out = self.run_cli("limit", "tokyo", "old"); self.assertIn("50% of day", out); self.assertIn("active, near its limit", out)
        self.assertEqual(self.run_cli("prefs", "warn", "off")[0], 0); self.assertNotIn("near its limit", self.run_cli("limit", "tokyo", "old")[1])
        for name, key in (("notify", "notify"), ("limit-notify", "limitAlerts"), ("menubar", "menuBarLimits"), ("live", "monitoring")):
            rc, out = self.run_cli("prefs", name, "off"); self.assertEqual(rc, 0, out); self.assertIn(": off. The app has it after it's opened again.", out)
            self.assertIs(self.saved()[key], False)
            self.assertEqual(self.run_cli("prefs", name, "on")[0], 0); self.assertIs(self.saved()[key], True)
            for bad in ((), ("maybe",), ("on", "x")): self.assertEqual(self.run_cli("prefs", name, *bad)[0], 1, (name, bad))
        self.assertEqual(self.saved()["usageWarnAt"], 0)
        self.run_cli("prefs", "notify", "off"); out = self.run_cli("prefs")[1]
        for line in ("Warns        only when a limit is reached", "Notifies     off; about limits: on", "Menu bar     limits on", "Live         on"): self.assertIn(line, out)
        for bad in ((), ("60",), ("80", "x")): self.assertEqual(self.run_cli("prefs", "warn", *bad)[0], 1, bad)
        rc, raw = self.run_cli("usage", "tokyo", "--raw"); self.assertIn(self.REPORT.strip(), raw)

    def test_the_list_of_people(self):
        self.ssh([["vpn-usage report", 0, self.REPORT]])
        for a in (("person", "tokyo"), ("person", "tokyo", "list")):
            rc, out = self.run_cli(*a); self.assertEqual(rc, 0, out)
            self.assertRegex(out.splitlines()[-1], r"1 GB +1 GB +2 GB/day, pause +50% of day +2026-12-31 +Alex 陈: tv, phone")
        self.ssh([["vpn-usage report", 0, "USAGEAT\t1\t2026-11-30\n"]]); rc, out = self.run_cli("person", "tokyo"); self.assertEqual(rc, 0); self.assertIn("no people yet", out)


class GuestPass(Calls):
    """guest-pass: the steps of the Mac app's Guest Pass, run one after the other, with stand-ins for the server"""
    URL = "https://203.0.113.1:8446/p/" + "a_-B" * 10

    def setUp(self):
        super().setUp()
        self.ok = [["vpn-add-client", 0, "ADDED=guest-1\n"], ["test -x", 0, ""], ["vpn-sub invite", 0, "made a page for guest-1\n" + self.URL + "\n"], ["vpn-usage", 0, "OK\n"]] + self.profiles({"guest-1": "x"})
        self.ssh(self.ok)

    def test_one_step_makes_it_all_and_says_where_it_is(self):
        day = (datetime.date.today() + datetime.timedelta(days=7)).isoformat()
        rc, out = self.run_cli("guest-pass", "tokyo"); self.assertEqual(rc, 0, out)
        for line in ("guest pass guest-1 on tokyo: last day %s\n" % day, "  ok  the device\n", "  ok  the mark as a guest pass\n", "  ok  its last day, %s\n" % day, "  made a setup link, good for 24 hours\n",
                     "Its profiles and QR codes are in %s/Desktop/tokyo-203.0.113.1:\n" % self.home, "  openvpn: OpenVPN/guest-1.ovpn\n", "  wireguard: WireGuard/guest-1.conf\n", "Setup link: " + self.URL + "\n"): self.assertIn(line, out)
        cmds = self.cmds()
        self.assertTrue(any(c.endswith("vpn-add-client  guest-1") for c in cmds), cmds); self.assertTrue(any("guest guest-1" in c for c in cmds), cmds)
        self.assertTrue(any("vpn-usage expire guest-1 %s" % day in c for c in cmds)); self.assertTrue(any("vpn-sub invite guest-1 --hours 24" in c for c in cmds))
        self.assertFalse(any("vpn-usage limit" in c or "vpn-usage cap" in c or "vpn-usage label" in c for c in cmds))
        # the next one is the next name
        os.makedirs(self.home + "/Desktop/tokyo-203.0.113.1/WireGuard", exist_ok=True)
        rc, out = self.run_cli("guest-pass", "tokyo", "--days", "0"); self.assertIn("guest pass guest-2 on tokyo: last day %s\n" % datetime.date.today().isoformat(), out)

    def test_a_limit_a_cap_and_a_label(self):
        rc, out = self.run_cli("guest-pass", "tokyo", "guest-1", "--days", "3", "--limit", "5GB", "--cap", "20", "--label", "Alex's phone"); self.assertEqual(rc, 0, out)
        cmds = self.cmds(); self.assertTrue(any("vpn-usage limit guest-1 --monthly 5GB --action pause" in c for c in cmds), cmds)
        self.assertTrue(any("vpn-usage cap guest-1 --down 20 --up 20" in c for c in cmds)); labelled = [c for c in cmds if "vpn-usage label" in c]
        self.assertEqual(self.words(labelled[0], "vpn-usage"), ["label", "guest-1", "Alex's phone"])
        self.assertIn("  ok  its data limit, 5GB a month\n", out); self.assertIn("  ok  its speed cap, 20 Mbit/s\n", out)

    def test_a_step_that_fails_says_what_was_done_and_what_is_left(self):
        self.ssh([["vpn-usage expire", 1, "no\n"]] + self.ok)
        rc, out = self.run_cli("guest-pass", "tokyo", "guest-1", "--limit", "5GB"); self.assertEqual(rc, 1, out)
        day = (datetime.date.today() + datetime.timedelta(days=7)).isoformat()
        self.assertIn("vpn-sync: the guest pass isn't finished: its last day, %s failed\n" % day, out); self.assertIn("  Done: the device; the mark as a guest pass\n", out)
        self.assertIn("  Still to do, by hand:\n    vpn-sync expire tokyo guest-1 %s\n    vpn-sync limit tokyo guest-1 --monthly 5GB --action pause\n" % day, out)
        self.assertIn("Nothing was undone. To take the device away: vpn-sync --remove guest-1 tokyo\n", out)
        self.assertFalse(any("vpn-usage limit" in c or "vpn-remove-client" in c for c in self.cmds()))      # (and nothing after it was tried, nothing undone)
        # the first step: nothing is known to have worked
        self.ssh([["vpn-add-client", 1, "no\n"]] + self.ok[1:]); rc, out = self.run_cli("guest-pass", "tokyo", "guest-1"); self.assertEqual(rc, 1, out); self.assertIn("  Done: nothing that is known to have worked", out)
        self.assertFalse(any("vpn-usage expire guest-1 " in c and not c.startswith("grep") for c in self.cmds()))       # (it never got to the last day)

    def test_no_setup_link_without_subscriptions(self):
        self.ssh([["vpn-sub invite", 1, "subscriptions are off\n"]] + self.ok); rc, out = self.run_cli("guest-pass", "tokyo", "guest-1"); self.assertEqual(rc, 0, out)
        self.assertIn("  no setup link (it needs subscriptions: vpn-sync sub tokyo on --accept-tos)\n", out); self.assertNotIn("Setup link:", out)

    def test_json(self):
        doc = self.json_of("guest-pass", "tokyo", "guest-1", "--limit", "5GB", "--cap", "20", "--label", "Alex")
        self.assertEqual((doc["server"], doc["device"], doc["monthly_limit"], doc["speed_cap_mbit"], doc["label"], doc["setup_link"], doc["error"]), ("tokyo", "guest-1", "5GB", 20.0, "Alex", self.URL, None))
        self.assertEqual(sorted(p["id"] for p in doc["profiles"]), ["openvpn", "wireguard"]); self.assertTrue(doc["folder"].endswith("/Desktop/tokyo-203.0.113.1")); self.assertEqual(doc["done"][0], "the device")
        self.ssh([["vpn-usage guest", 1, "no\n"]] + self.ok); code, out, err = self.run_cli("guest-pass", "tokyo", "guest-1", "--json", split=True)
        self.assertEqual(code, 1); doc = json.loads(out); self.assertEqual(doc["done"], ["the device"]); self.assertIn("the mark as a guest pass failed", doc["error"])

    def test_the_words_are_checked_first(self):
        for args in ((), ("--days", "3"), ("nobody",), ("tokyo", "-x"), ("tokyo", "a b"), ("tokyo", "guest-1", "--days", "400"), ("tokyo", "guest-1", "--days", "x"), ("tokyo", "guest-1", "--limit", "lots"), ("tokyo", "guest-1", "--cap", "0"),
                     ("tokyo", "guest-1", "--cap", "fast"), ("tokyo", "guest-1", "--label"), ("tokyo", "guest-1", "--label", "-x"), ("tokyo", "guest-1", "extra"), ("tokyo", "guest-1", "--nope"), ("tokyo", "x;touch ran")):
            rc, out = self.run_cli("guest-pass", *args); self.assertEqual(rc, 1, args); self.assertEqual(self.cmds(), [], args)


class Fleet(CLI_):
    """overview and best: all servers at once, and the one to use now, by the Mac app's rule (ServerRank.rank)"""
    G = 1024 ** 3
    on, cloud, calls, assertTokenSafe, app = Cloud.on, Cloud.cloud, Cloud.calls, Cloud.assertTokenSafe, Servers.app

    def snap(self, ovpn=0, wg=0, services="", cpu=7, today=(1073741824, 2147483648)):
        now = int(time.time())
        return ("SNAPSHOT\t%d\nOVPNTIME\t%d\nSERVICE\topenvpn\tactive\t5\nSERVICE\twireguard\tactive\t5\n%sHEALTH\t%d\t432013312\t953155584\t7945689497\t41446998016\t0.14\nTOTALS\teth0\t%d\t%d\t5368709120\t5368709120\n%s%sEND\n"
                % (now, now, services, cpu, today[0], today[1], "".join("OVPN\tdev%d\t198.51.100.9\t10.8.0.2\t1\t1\t400\t50000\n" % i for i in range(ovpn)),
                   "".join("WG\tw%d\t203.0.113.77\t10.7.0.2\t1\t1\t%d\t40000\n" % (i, now - 5) for i in range(wg))))

    def servers(self, *rows):
        """rows: (name, host, snapshot or None for one that can't be read, probe rows or None)"""
        rules = []
        for i, (name, host, snap, probe) in enumerate(rows):
            self.server(name, host=host)
            rules.append([host.replace(".", r"\.") + r" .*vpn-status$", 0 if snap else 255, snap or ""])
            self.put(self.conf + "/" + name + ".last-ip", host + "\n")
            self.put(self.conf + "/" + name + ".probe", "PORT\twireguard\tudp\t51820\n")
            if probe is not None: self.put(self.fake + "/probe." + host, probe)
        self.ssh(rules + [["vpn-probe-info", 0, "WG_SERVER\tAAAA\n"]])

    def probe(self, **ports):
        """ports: ssh, openvpn, wireguard as "ok:MS", "none" or "refused" -> the app's rows"""
        out = "NETWORK\tWi-Fi\n"
        for vpn, proto, port in (("ssh", "tcp", 22), ("openvpn", "tcp", 443), ("wireguard", "udp", 51820)):
            v = ports.get(vpn)
            if v is None: continue
            out += "PROBE\t%s\t%s\t%d\t%s\n" % (vpn, proto, port, v.replace(":", "\t"))
        return out

    def test_the_overview_of_every_server(self):
        self.servers(("tokyo", "203.0.113.1", self.snap(ovpn=2, wg=1), None), ("osaka", "203.0.113.5", self.snap(ovpn=0, wg=1, cpu=40, today=(5 * self.G, self.G)), None))
        rc, out = self.run_cli("overview", "--no-reach", "--no-allowance"); self.assertEqual(rc, 0, out)
        self.assertEqual(out.splitlines()[0], "4 devices online (osaka 1, tokyo 3); today down 3.0 GB, up 6.0 GB")
        self.assertIn("  tokyo  3 online · CPU 7%, RAM 45% · today down 2.0 GB, up 1.0 GB", out); self.assertIn("  osaka  1 online · CPU 40%, RAM 45% · today down 1.0 GB, up 5.0 GB", out)
        self.assertNotIn("Best right now", out); self.assertEqual(self.log("app"), [])
        doc = self.json_of("overview", "--no-reach", "--no-allowance", "tokyo")
        r = doc["servers"][0]; self.assertEqual((doc["devices_online"], doc["best"], doc["probed"], r["name"], r["online"], r["cpu_percent"], r["memory_percent"], r["disk_percent"], r["today_up_bytes"], r["today_down_bytes"], r["reach"], r["rank"]),
                                               (3, None, False, "tokyo", 3, 7, 45, 19, self.G, 2 * self.G, "skipped", None))
        self.assertEqual(len(doc["servers"]), 1)

    def test_a_server_that_cant_be_read_is_said(self):
        self.servers(("tokyo", "203.0.113.1", self.snap(ovpn=1), None), ("osaka", "203.0.113.5", None, None))
        rc, out = self.run_cli("overview", "--no-reach"); self.assertEqual(rc, 1, out)
        self.assertIn("  osaka  can't be read over SSH", out); self.assertIn("  tokyo  1 online", out)
        code, o, e = self.run_cli("overview", "--no-reach", "--json", split=True); self.assertEqual(code, 1); doc = json.loads(o)
        self.assertEqual([(r["name"], r["online"], r["error"]) for r in doc["servers"]], [("osaka", None, "can't be read over SSH"), ("tokyo", 1, None)])

    def test_the_allowance_of_a_server_at_a_provider(self):
        self.on("hetzner"); self.cloud({"GET /servers/42": hz(included_traffic=20 * self.G, outgoing_traffic=5 * self.G, ingoing_traffic=1 * self.G)})
        self.ssh([["vpn-status$", 0, self.snap(ovpn=1)]])
        rc, out = self.run_cli("overview", "--no-reach"); self.assertEqual(rc, 0, out); self.assertIn(" · 25% of 20 GB", out)
        r = self.json_of("overview", "--no-reach", "tokyo")["servers"][0]; self.assertEqual((r["month_allowance_gb"], r["month_used_bytes"], r["month_percent"]), (20, 5 * self.G, 25))
        self.assertTokenSafe("hetzner")
        n = len(self.calls()); rc, out = self.run_cli("overview", "--no-reach", "--no-allowance"); self.assertEqual(rc, 0, out); self.assertNotIn("% of", out); self.assertEqual(len(self.calls()), n)
        self.cloud({"GET /servers/42": {"status": 401, "body": {}}}); rc, out = self.run_cli("overview", "--no-reach"); self.assertEqual(rc, 0, out); self.assertNotIn("% of", out)

    @MAC_ONLY
    def test_the_best_server_by_the_apps_rule(self):
        everything = self.probe(ssh="ok:30", openvpn="ok:60", wireguard="ok:62")
        self.servers(("tokyo", "203.0.113.1", self.snap(ovpn=1), everything),
                     ("osaka", "203.0.113.5", self.snap(wg=1), self.probe(ssh="ok:10", openvpn="ok:20", wireguard="none")),         # quicker, but a VPN is blocked
                     ("sydney", "203.0.113.9", self.snap(), self.probe(ssh="none", openvpn="none", wireguard="none")),                 # nothing answers
                     ("lima", "203.0.113.11", self.snap(), self.probe(ssh="ok:5")))                                                    # up, but no VPN answers
        app = self.app()
        rc, out = self.run_cli("best", more=app); self.assertEqual(rc, 0, out); self.assertEqual(out, "Best right now: tokyo (60 ms, all ports open)\n")
        doc = json.loads(self.run_cli("best", "--json", more=app)[1])
        self.assertEqual([(r["name"], r["rank"], r["best"], r["reachable"], r["open_vpns"], r["blocked"], r["latency_ms"]) for r in doc["servers"]],
                         [("tokyo", 1, True, True, 2, 0, 60), ("osaka", 2, False, True, 1, 1, 20), ("lima", 3, False, True, 0, 0, 5), ("sydney", 4, False, False, 0, 0, None)])
        self.assertEqual(doc["best"], "tokyo"); self.assertEqual(doc["servers"][1]["detail"], "20 ms, 1 port blocked"); self.assertEqual(doc["servers"][3]["detail"], "unreachable from this network")
        # a VPN stopped on purpose isn't blocked: then the quicker one is the best
        self.servers(("tokyo", "203.0.113.1", self.snap(ovpn=1), everything),
                     ("osaka", "203.0.113.5", self.snap(wg=1, services=""), self.probe(ssh="ok:10", openvpn="ok:20", wireguard="none")))
        self.ssh([["203\\.0\\.113\\.5 .*vpn-status$", 0, self.snap().replace("SERVICE\twireguard\tactive", "SERVICE\twireguard\tinactive")], ["203\\.0\\.113\\.1 .*vpn-status$", 0, self.snap()], ["vpn-probe-info", 0, "WG_SERVER\tAAAA\n"]])
        doc = json.loads(self.run_cli("best", "--json", more=app)[1]); self.assertEqual((doc["best"], doc["servers"][0]["stopped"], doc["servers"][0]["blocked"]), ("osaka", ["wireguard"], 0))
        # the names given are the only ones asked; the ports and keys were asked of each server, the handshakes sent to its address
        n = len(self.log("app")); rc, out = self.run_cli("best", "tokyo", more=app); self.assertEqual(rc, 0, out); self.assertEqual(out, "Best right now: tokyo (60 ms, all ports open)\n"); self.assertEqual(len(self.log("app")), n + 1)
        self.assertEqual(self.log("app")[-1].split("\t")[:3], ["--probe", "203.0.113.1", self.conf + "/tokyo.probe"])

    @MAC_ONLY
    def test_the_overview_with_the_best_marked(self):
        self.servers(("tokyo", "203.0.113.1", self.snap(ovpn=1), self.probe(ssh="ok:30", openvpn="ok:60")), ("osaka", "203.0.113.5", self.snap(wg=2), self.probe(ssh="ok:10", wireguard="ok:20")))
        rc, out = self.run_cli("overview", "--no-allowance", more=self.app()); self.assertEqual(rc, 0, out)
        self.assertEqual(out.splitlines()[:2], ["3 devices online (osaka 2, tokyo 1); today down 4.0 GB, up 2.0 GB", "Best right now: osaka (20 ms, all ports open)"])
        self.assertIn("  osaka (best) 20 ms, all ports open · 2 online", out); self.assertIn("  tokyo        60 ms, all ports open · 1 online", out)

    @MAC_ONLY
    def test_a_server_that_cant_be_probed(self):
        self.servers(("tokyo", "203.0.113.1", self.snap(ovpn=1), self.probe(ssh="ok:30", openvpn="ok:60")), ("osaka", "203.0.113.5", self.snap(), None))
        os.remove(self.conf + "/osaka.probe")
        self.ssh([["203\\.0\\.113\\.5 .*vpn-status$", 0, self.snap()], ["203\\.0\\.113\\.1 .*vpn-status$", 0, self.snap(ovpn=1)], ["vpn-probe-info", 1, ""]])
        rc, out = self.run_cli("overview", "--no-allowance", more=self.app()); self.assertEqual(rc, 0, out)
        self.assertIn("  osaka        not probed: couldn't be asked for its ports (vpn-sync probe-info osaka) · 0 online", out); self.assertIn("  tokyo (best) 60 ms", out)

    @MAC_ONLY
    def test_the_best_isnt_called_the_fastest(self):
        # open ports count before speed: the slower server with nothing blocked is the best one, and no line says it's the fastest
        self.servers(("tokyo", "203.0.113.1", self.snap(), self.probe(ssh="ok:70", openvpn="none", wireguard="ok:70")), ("usa", "203.0.113.5", self.snap(), self.probe(ssh="ok:260", openvpn="ok:260", wireguard="ok:260")))
        rc, out = self.run_cli("overview", "--no-allowance", more=self.app()); self.assertEqual(rc, 0, out)
        self.assertIn("  usa   (best) 260 ms, all ports open", out); self.assertIn("  tokyo        70 ms, 1 port blocked", out); self.assertNotIn("fastest", out)

    @MAC_ONLY
    def test_nothing_answers(self):
        self.servers(("tokyo", "203.0.113.1", self.snap(), self.probe(ssh="none", wireguard="none")))
        rc, out = self.run_cli("best", more=self.app()); self.assertEqual(rc, 1); self.assertEqual(out, "No server answers from this network\n")
        rc, o, e = self.run_cli("best", "--json", more=self.app(), split=True); self.assertEqual(rc, 1); self.assertIsNone(json.loads(o)["best"])

    def test_without_the_mac_app(self):
        self.servers(("tokyo", "203.0.113.1", self.snap(ovpn=1), None))
        rc, out = self.run_cli("best"); self.assertEqual(rc, 1); self.assertIn("needs the Mac app", out); self.assertEqual(self.log("ssh"), [])
        rc, out = self.run_cli("overview", "--no-allowance"); self.assertEqual(rc, 0, out); self.assertIn("  tokyo  not probed: needs the Mac app", out); self.assertNotIn("Best right now", out)

    def test_the_words_are_checked(self):
        self.servers(("tokyo", "203.0.113.1", self.snap(), None))
        for args in (("overview", "--often"), ("best", "--no-reach"), ("best", "--no-allowance"), ("overview", "nobody"), ("best", "nobody"), ("overview", "x;touch ran"), ("best", "-x")):
            rc, out = self.run_cli(*args); self.assertEqual(rc, 1, args); self.assertEqual(self.log("ssh"), [], args)


class Idle(CLI_):
    """idle: the Mac app's Idle auto-stop for a terminal or a timer. The clock is VPNSYNC_NOW; the servers are Hetzner's, answered by stand-ins"""
    on, cloud, calls, asked, assertTokenSafe = Cloud.on, Cloud.cloud, Cloud.calls, Cloud.asked, Cloud.assertTokenSafe
    T0 = 1_800_000_000; snaps = None; counting = True      # (counting: looking at it is traffic too, a byte a second here)
    STOP = {"GET /servers/42": hz("stopping"), "POST /servers/42/actions/shutdown": {"status": 204, "body": None}}

    def snap(self, online=0, month=5000000, usage=0, totals=True):
        now = self.T0
        return ("SNAPSHOT\t%d\nOVPNTIME\t%d\nSERVICE\topenvpn\tactive\t5\nHEALTH\t7\t432013312\t953155584\t7945689497\t41446998016\t0.14\n%s%sUSAGE\ttv\t1\t2\t%d\t%d\nEND\n"
                % (now, now, "TOTALS\teth0\t1\t2\t%d\t0\n" % month if totals else "", "".join("OVPN\tdev%d\t198.51.100.9\t10.8.0.2\t1\t1\t400\t50000\n" % i for i in range(online)), usage, 0))

    def set_up(self, snap=None, snap_osaka=None):
        """tokyo at Hetzner (42), which can be stopped; osaka, a second server that is on no cloud here"""
        self.on("hetzner", "42", name="tokyo"); self.server("osaka", host="203.0.113.5")
        self.set_snaps(snap or self.snap(), snap_osaka or self.snap())
        self.cloud(self.STOP)

    def set_snaps(self, tokyo, osaka=None):
        rules = [[r"203\.0\.113\.1 .*vpn-status$", 0 if tokyo else 255, tokyo or ""]]
        if osaka is not None: rules.append([r"203\.0\.113\.5 .*vpn-status$", 0 if osaka else 255, osaka or ""])
        self.snaps = rules; self.ssh(rules)

    def look(self, at, *args, **kw):
        if self.snaps: self.ssh([[w, rc, re.sub(r"(TOTALS\teth0\t1\t2\t)(\d+)", lambda m: m.group(1) + str(int(m.group(2)) + (at if self.counting else 0)), o)] for w, rc, o in self.snaps])
        return self.run_cli("idle", "check", "tokyo", *args, more={"VPNSYNC_NOW": str(self.T0 + at)}, **kw)

    def test_a_quiet_server_is_stopped_after_the_hours(self):
        self.set_up()
        for at in range(0, 3600, 600):
            rc, out = self.look(at, "--hours", "1"); self.assertEqual(rc, 0, out)
            self.assertEqual(self.calls("POST"), [], at)
        rc, out = self.look(3600, "--hours", "1"); self.assertEqual(rc, 0, out)
        self.assertRegex(out, r"  tokyo  stopped: no use for 1 h 0 min \(the limit is 1 h\); the VPN ports stay open \(start it again: vpn-sync cloud start tokyo")
        self.assertEqual([c[:2] for c in self.calls("POST")], [["POST", "/servers/42/actions/shutdown"]]); self.assertTokenSafe("hetzner")
        self.assertFalse(os.path.exists(self.conf + "/tokyo.idle"))              # (stopped: the clock is over)
        self.assertEqual(len(self.notified()), 1)
        # a stopped server can't be read: nothing more is said or done about it
        self.set_snaps(None); rc, out = self.look(4200, "--hours", "1"); self.assertEqual(rc, 0, out); self.assertIn("not looked at: it can't be read right now", out); self.assertEqual(len(self.calls("POST")), 1)

    def test_the_first_look_only_starts_the_clock(self):
        self.set_up(); rc, out = self.look(0, "--hours", "1"); self.assertEqual(rc, 0, out); self.assertEqual(out, "  tokyo  watching from now\n")
        self.assertEqual(sorted(self.get(self.conf + "/tokyo.idle").split()), sorted(["seen=%d" % self.T0, "since=%d" % self.T0, "month=5000000", "usage=0", "moved=%d" % self.T0]))
        self.assertEqual(os.stat(self.conf + "/tokyo.idle").st_mode & 0o777, 0o600)
        rc, out = self.look(600, "--hours", "1"); self.assertEqual(out, "  tokyo  idle for 10 min of 1 h\n")

    def test_use_starts_the_clock_again(self):
        self.set_up()
        self.look(0, "--hours", "1"); self.look(600, "--hours", "1"); self.look(1200, "--hours", "1")
        # a device is online at 1800: the idle time counts from there
        self.set_snaps(self.snap(online=1), self.snap()); rc, out = self.look(1800, "--hours", "1"); self.assertIn("in use: 1 device online", out)
        self.set_snaps(self.snap(), self.snap())
        for at in range(2400, 5400, 600): rc, out = self.look(at, "--hours", "1"); self.assertEqual(self.calls("POST"), [], at)
        rc, out = self.look(5400, "--hours", "1"); self.assertIn("no use for 1 h 0 min", out); self.assertEqual(len(self.calls("POST")), 1)

    def test_traffic_and_counted_usage_are_use(self):
        self.set_up(); self.look(0, "--hours", "1")
        # 300,000 bytes since the last look is the line: a little under is the looking itself
        self.set_snaps(self.snap(month=5000000 + 299000), self.snap()); rc, out = self.look(600, "--hours", "1"); self.assertEqual(out, "  tokyo  idle for 10 min of 1 h\n")
        self.set_snaps(self.snap(month=5000000 + 600000), self.snap()); rc, out = self.look(1200, "--hours", "1"); self.assertEqual(out, "  tokyo  in use: traffic\n")
        self.set_snaps(self.snap(month=5000000 + 600000, usage=4096), self.snap()); rc, out = self.look(1800, "--hours", "1"); self.assertEqual(out, "  tokyo  in use: usage counted\n")
        # a counter that went back (a new month, a reinstall) is not something to stop on
        self.set_snaps(self.snap(month=100, usage=4096), self.snap()); rc, out = self.look(2400, "--hours", "1"); self.assertEqual(out, "  tokyo  in use: traffic\n")

    def test_someone_on_reality_that_isnt_counted_is_use(self):
        # nothing of it shows but the server's traffic: 1.5 MB in 5 minutes is a chat, not nobody
        self.set_up()
        for i in range(15):
            self.set_snaps(self.snap(month=5000000 + i * 1500000), self.snap()); rc, out = self.look(i * 300, "--hours", "1"); self.assertEqual(rc, 0, out)
        self.assertEqual(out, "  tokyo  in use: traffic\n"); self.assertEqual(self.calls("POST"), [])

    def test_a_counter_that_stands_still_stops_nothing(self):
        self.set_up(); self.counting = False
        for at in range(0, 7800, 600):
            rc, out = self.look(at, "--hours", "1"); self.assertEqual(rc, 0, out); self.assertEqual(self.calls("POST"), [], at)
            if at == 1800: self.assertEqual(out, "  tokyo  not looked at: its traffic counter (vnstat) stands still, so use can't be seen\n"); self.assertFalse(os.path.exists(self.conf + "/tokyo.idle"))

    def test_a_gap_starts_the_clock_again(self):
        self.set_up(); self.look(0, "--hours", "1"); self.look(600, "--hours", "1")
        rc, out = self.look(2000, "--hours", "1"); self.assertEqual(out, "  tokyo  watching from now\n")           # (the Mac slept, or no one looked)
        self.look(2600, "--hours", "1"); rc, out = self.look(3200, "--hours", "1"); self.assertEqual(out, "  tokyo  idle for 20 min of 1 h\n"); self.assertEqual(self.calls("POST"), [])
        # and a clock that runs backwards
        rc, out = self.look(100, "--hours", "1"); self.assertEqual(out, "  tokyo  watching from now\n")

    def test_never_a_server_that_is_kept_or_reached_through_or_without_a_token(self):
        self.set_up()
        # on the keep list
        rc, out = self.run_cli("idle", "keep", "tokyo", "on"); self.assertEqual(rc, 0, out); self.assertEqual(self.run_cli("idle", "keep"), (0, "tokyo\n"))
        rc, out = self.look(0, "--hours", "1"); self.assertEqual(out, "  tokyo  kept: it is on the keep list (vpn-sync idle keep tokyo off)\n"); self.assertEqual(self.log("ssh"), [])
        self.run_cli("idle", "keep", "tokyo", "off"); self.assertEqual(self.run_cli("idle", "keep"), (0, "none: every cloud server may be stopped, but one that others are reached through\n"))
        # another is reached through it
        self.server("inner", host="", extra="JUMP=tokyo\nPRIVATE_IP=10.0.0.2\n")
        rc, out = self.look(0, "--hours", "1"); self.assertEqual(out, "  tokyo  kept: inner is reached through it\n"); self.assertEqual(self.log("ssh"), [])
        os.remove(self.conf + "/inner.conf")
        # no cloud account for it, or no token saved
        self.server("home"); rc, out = self.run_cli("idle", "check", "home", "--hours", "1"); self.assertEqual(out, "  home  kept: it has no cloud account here to stop it with\n")
        os.remove(self.fake + "/keychain-vpn-sync-hetzner"); rc, out = self.look(0, "--hours", "1"); self.assertEqual(out, "  tokyo  kept: no Hetzner token or key is saved to stop it with\n")
        self.assertEqual(self.log("ssh"), []); self.assertEqual(self.calls("POST"), [])
        # the only server
        for n in ("osaka", "home"): os.remove(self.conf + "/%s.conf" % n)
        self.put(self.fake + "/keychain-vpn-sync-hetzner", TOKENS["hetzner"]); rc, out = self.look(0, "--hours", "1"); self.assertEqual(out, "  tokyo  kept: it is the only server\n")

    def test_one_that_cant_be_read_is_never_stopped(self):
        self.set_up(); self.look(0, "--hours", "1")
        self.set_snaps(None, self.snap()); rc, out = self.look(600, "--hours", "1"); self.assertEqual(rc, 0, out); self.assertIn("not looked at: it can't be read right now", out)
        self.assertFalse(os.path.exists(self.conf + "/tokyo.idle"))                  # (what was counted is not trusted any more)
        # no traffic counter: there is no way to see use
        self.set_snaps(self.snap(totals=False), self.snap()); rc, out = self.look(1200, "--hours", "1"); self.assertIn("not looked at: it keeps no traffic counter (vnstat)", out)
        self.assertEqual(self.calls("POST"), [])

    def test_a_dry_run_says_and_saves_nothing(self):
        self.set_up()
        for at in range(0, 3600, 600): self.look(at, "--hours", "1")
        before = self.get(self.conf + "/tokyo.idle")
        rc, out = self.look(3600, "--hours", "1", "--dry-run"); self.assertEqual(rc, 0, out); self.assertRegex(out, r"  tokyo  would stop it: no use for 1 h 0 min \(the limit is 1 h\)")
        self.assertEqual(self.get(self.conf + "/tokyo.idle"), before); self.assertEqual(self.calls("POST"), []); self.assertEqual(self.notified(), [])
        # a first look with --dry-run starts nothing
        os.remove(self.conf + "/tokyo.idle"); self.look(0, "--hours", "1", "--dry-run"); self.assertFalse(os.path.exists(self.conf + "/tokyo.idle"))

    def test_a_stop_that_fails_is_said_and_tried_again(self):
        self.set_up()
        for at in range(0, 3600, 600): self.look(at, "--hours", "1")
        self.cloud({"GET /servers/42": hz("running"), "POST /servers/42/actions/shutdown": {"status": 500, "body": {"error": {"message": "try later"}}}})
        rc, out = self.look(3600, "--hours", "1"); self.assertEqual(rc, 1, out); self.assertRegex(out, r"  tokyo  stop-failed: no use for 1 h 0 min \(the limit is 1 h\); stopping it failed: "); self.assertEqual(self.notified(), [])
        self.assertTrue(os.path.exists(self.conf + "/tokyo.idle"))
        self.cloud(self.STOP); rc, out = self.look(3900, "--hours", "1"); self.assertEqual(rc, 0, out); self.assertIn("  tokyo  stopped:", out)

    def test_off_means_nothing_is_looked_at(self):
        self.set_up()
        rc, out = self.run_cli("idle", "check"); self.assertEqual(rc, 0, out); self.assertIn("idle auto-stop is off", out); self.assertEqual(self.log("ssh"), [])
        self.assertEqual(self.json_of("idle", "check"), {"hours": 0, "dry_run": False, "servers": []})

    def test_the_setting_is_the_apps_own(self):
        self.set_up()
        for bad in (("set",), ("set", "3"), ("set", "off", "x"), ("keep", "tokyo"), ("keep", "nobody", "on"), ("keep", "tokyo", "maybe"), ("check", "--hours", "0"), ("check", "--hours", "x"), ("check", "--often"), ("check", "nobody"), ("auto",), ("auto", "maybe"), ("later",), ("watch", "--interval", "5")):
            rc, out = self.run_cli("idle", *bad); self.assertEqual(rc, 1, bad); self.assertIn("vpn-sync", out)
        rc, out = self.run_cli("idle", "set", "4"); self.assertEqual(rc, 0, out); self.assertIn("a cloud server with no use for 4 hours is stopped", out)
        d = self.json_of("idle"); self.assertEqual((d["hours"], d["timer"]), (4, False)); self.assertEqual([(x["name"], x["state"]) for x in d["servers"]], [("osaka", "kept"), ("tokyo", "unwatched")])
        self.assertIn("no cloud account here", d["servers"][0]["reason"])
        # the setting is the one that is used when none is given
        self.look(0); rc, out = self.look(600); self.assertEqual(out, "  tokyo  idle for 10 min of 4 h\n")
        rc, out = self.run_cli("idle", "status", more={"VPNSYNC_NOW": str(self.T0 + 700)}); self.assertEqual(rc, 0, out)
        self.assertIn("on: a cloud server with no use for 4 hours is stopped", out); self.assertIn("  tokyo  watching: idle for 11 min", out); self.assertIn("  osaka  kept:", out)
        d = self.json_of("idle", "status", more={"VPNSYNC_NOW": str(self.T0 + 700)}); self.assertEqual(d["servers"][1]["idle_seconds"], 700)
        # looked at long ago: not watched
        rc, out = self.run_cli("idle", "status", more={"VPNSYNC_NOW": str(self.T0 + 5000)}); self.assertIn("  tokyo  unwatched: not looked at for 1 h 13 min: the clock starts again at the next look", out)
        rc, out = self.run_cli("idle", "set", "off"); self.assertEqual(rc, 0, out); self.assertIn("off: no server is stopped", self.run_cli("idle")[1])

    def test_json_of_a_look(self):
        self.set_up(); self.look(0, "--hours", "1")
        d = self.json_of("idle", "check", "--hours", "1", more={"VPNSYNC_NOW": str(self.T0 + 600)})
        self.assertEqual(d, {"hours": 1, "dry_run": False, "servers": [{"name": "osaka", "action": "kept", "reason": "it has no cloud account here to stop it with"},
                                                                   {"name": "tokyo", "action": "wait", "reason": "idle for 10 min of 1 h"}]})

    def test_watch_looks_again_and_again(self):
        self.set_up()
        rc, out = self.run_cli("idle", "watch", "--hours", "1", "--dry-run", more={"VPNSYNC_ROUNDS": "3", "VPNSYNC_NOW": str(self.T0)}); self.assertEqual(rc, 0, out)
        self.assertEqual(out, "")      # (quiet but for a stop)
        asked = len([l for l in self.log("ssh") if "vpn-status" in l]); self.run_cli("idle", "check", "--hours", "1", "--dry-run"); once = len([l for l in self.log("ssh") if "vpn-status" in l]) - asked
        self.assertEqual(asked, 3 * once); self.assertGreater(once, 0)

    @MAC_ONLY
    def test_by_itself_is_launchds(self):
        self.set_up(); agent = self.home + "/Library/LaunchAgents/com.vpnsync.idle.plist"
        rc, out = self.run_cli("idle", "auto", "on"); self.assertEqual(rc, 1, out); self.assertIn("choose the hours first: vpn-sync idle set 4", out); self.assertFalse(os.path.exists(agent)); self.assertEqual(self.log("launchctl"), [])
        self.assertEqual(self.run_cli("idle", "auto", "status"), (0, "off\n")); self.run_cli("idle", "set", "8")
        rc, out = self.run_cli("idle", "auto", "on"); self.assertEqual(rc, 0, out); self.assertIn("looked at every 5 minutes", out)
        import plistlib
        with open(agent, "rb") as f: job = plistlib.load(f)
        self.assertEqual(job["ProgramArguments"], [os.path.realpath(CLI), "idle", "check"]); self.assertEqual(job["StartInterval"], 300); self.assertEqual(job["Label"], "com.vpnsync.idle")
        self.assertEqual([l.split("\t")[0] for l in self.log("launchctl")], ["bootout", "bootstrap"]); self.assertEqual(self.log("launchctl")[1].split("\t")[2], agent)
        self.assertIn("by a timer", self.run_cli("idle")[1]); self.assertTrue(self.json_of("idle")["timer"]); n = len(self.log("launchctl"))
        rc, out = self.run_cli("idle", "auto", "on"); self.assertEqual(rc, 0, out); self.assertEqual([l.split("\t")[0] for l in self.log("launchctl")[n:]], ["print"])
        rc, out = self.run_cli("idle", "auto", "off"); self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(agent)); self.assertEqual(self.log("launchctl")[-1].split("\t")[0], "bootout")
        rc, out = self.run_cli("idle", "auto", "on", more={"VPN_SYNC_CONFIG_DIR": self.conf}); self.assertEqual(rc, 0, out)
        with open(agent, "rb") as f: self.assertEqual(plistlib.load(f)["EnvironmentVariables"], {"VPN_SYNC_CONFIG_DIR": self.conf})


class Upkeep(Calls):
    def test_status_and_check(self):
        text = "REBOOT\t1\nSECURITY\t2\nUPTIME\t99\nUPDATE\txray\tXray\t26.1\t26.2\t1\nUPDATE\tsing-box\tsing-box\t1.1\t1.1\t0\n"
        self.ssh([["vpn-update (status|check)", 0, text], ["test -x", 0, ""]])
        for a, cmd in (((), "status"), (("status",), "status"), (("check",), "check"), (("check", "--now"), "check --now")):
            rc, out = self.run_cli("update", "tokyo", *a); self.assertEqual(rc, 0, out); self.assertIn(text, out); self.assertIn("/usr/local/sbin/vpn-update " + cmd, self.cmds())
            self.assertIn("apply xray", out); self.assertNotIn("apply sing-box", out); self.assertIn("2 security updates", out)

    def test_json_status(self):
        text = "REBOOT\t1\nSECURITY\t2\nUPTIME\t99\nTOOLS\t1.4.0\nMEMORY\t1073741824\t0\nUPDATE\txray\tXray\t26.1\t26.2\t1\nUPDATE\tsing-box\tsing-box\t-\t-\t0\n"
        self.ssh([["vpn-update status", 0, text], ["test -x", 0, ""]])
        for a in (("status",), ()):
            rc, out, err = self.run_cli("update", "tokyo", *a, "--json", split=True); self.assertEqual(rc, 0, err)
            self.assertEqual(json.loads(out), {"name": "tokyo", "reboot": True, "security_updates": 2, "uptime_seconds": 99, "tools_version": "1.4.0", "tools_this_mac": None,
                                               "memory_bytes": 1073741824, "swap_bytes": 0,
                                               "updates": [{"id": "xray", "name": "Xray", "installed": "26.1", "newest": "26.2", "newer": True, "urgent": False}, {"id": "sing-box", "name": "sing-box", "installed": None, "newest": None, "newer": False, "urgent": False}]})
        self.ssh([["vpn-update status", 0, "REBOOT\t0\nSECURITY\t-\nUPTIME\t5\nTOOLS\t-\n"], ["test -x", 0, ""]])
        got = self.json_of("update", "tokyo", "status"); self.assertEqual((got["security_updates"], got["tools_version"], got["reboot"], got["updates"]), (None, None, False, []))
        for bad in (("check",), ("apply", "xray"), ("security",), ("tools",)): self.assertEqual(self.run_cli("update", "tokyo", *bad, "--json")[0], 1, bad)
        self.ssh([["vpn-update status", 70, "no\n"], ["test -x", 0, ""]]); rc, out, err = self.run_cli("update", "tokyo", "status", "--json", split=True); self.assertEqual((rc, out), (70, ""))

    def test_one_that_fixes_a_hole_stands_out(self):
        self.ssh([["vpn-update status", 0, "REBOOT\t0\nSECURITY\t0\nUPTIME\t5\nTOOLS\t1.12.0\nUPDATE\txray\tXray (Reality)\t26.10.2\t26.10.31\t1\turgent\nUPDATE\tsing-box\tsing-box\t1.1\t1.2\t1\n"], ["test -x", 0, ""]])
        rc, out = self.run_cli("update", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("  URGENT, it fixes a security hole: Xray (Reality): 26.10.31 is out (this is 26.10.2): vpn-sync update tokyo apply xray\n", out); self.assertIn("\n  sing-box: 1.2 is out", out)
        self.assertEqual([u["urgent"] for u in self.json_of("update", "tokyo", "status")["updates"]], [True, False])

    def test_apply(self):
        self.ssh([["vpn-update apply", 0, "downloading\nUPDATED\txray\t1\t2\nCURRENT\tsing-box\t3\n"], ["test -x", 0, ""]])
        rc, out = self.run_cli("update", "tokyo", "apply", "all"); self.assertEqual(rc, 0, out)
        self.assertIn("\nUPDATED\txray\t1\t2\n", out); self.assertIn("\nCURRENT\tsing-box\t3\n", out); self.assertIn("  server: downloading", out)
        for code in (1, 70, 75):
            self.ssh([["vpn-update apply", code, "put back\n"], ["test -x", 0, ""]]); rc, out = self.run_cli("update", "tokyo", "apply", "xray"); self.assertEqual(rc, code, out); self.assertIn("put back", out)
        self.ssh([["vpn-update apply", 255, ""], ["test -x", 0, ""]]); rc, out = self.run_cli("update", "tokyo", "apply", "xray"); self.assertIn("lost the connection", out)

    def test_security_updates_now(self):
        self.ssh([["vpn-update security", 0, "fetching the package lists\ninstalling libssl3 tzdata\nSECURED\t2\t1\nREBOOT\t1\n"], ["test -x", 0, ""]])
        rc, out = self.run_cli("update", "tokyo", "security"); self.assertEqual(rc, 0, out)
        self.assertIn("/usr/local/sbin/vpn-update security", self.cmds())
        for said in ("\nSECURED\t2\t1\n", "\nREBOOT\t1\n", "  server: installing libssl3 tzdata", "  2 security updates installed on tokyo", "  1 still waits\n", "(vpn-sync reboot tokyo)"): self.assertIn(said, out)
        for answer, said, unsaid in (("SECURED\t0\t0\nREBOOT\t0\n", "no security updates to install on tokyo", "reboot"), ("SECURED\t1\t0\nREBOOT\t0\n", "1 security update installed on tokyo", "still wait"),
                                     ("SECURED\t-\t-\nREBOOT\t0\n", "tokyo's security updates are installed", "still wait")):
            self.ssh([["vpn-update security", 0, answer], ["test -x", 0, ""]]); rc, out = self.run_cli("update", "tokyo", "security"); self.assertEqual(rc, 0, out); self.assertIn(said, out); self.assertNotIn(unsaid, out)
        # what went wrong on the server is said, with its exit code
        self.ssh([["vpn-update security", 75, "SECURED\t0\t2\nvpn-update: the system is installing packages itself right now; try again in a few minutes\n"], ["test -x", 0, ""]])
        rc, out = self.run_cli("update", "tokyo", "security"); self.assertEqual(rc, 75, out); self.assertIn("try again in a few minutes", out); self.assertIn("2 still wait\n", out); self.assertNotIn("no security updates to install", out)
        self.ssh([["vpn-update security", 70, "E: dpkg returned an error\nSECURED\t1\t1\nREBOOT\t0\nvpn-update: not every security update was installed\n"], ["test -x", 0, ""]])
        rc, out = self.run_cli("update", "tokyo", "security"); self.assertEqual(rc, 70, out); self.assertIn("1 security update installed on tokyo", out); self.assertIn("not every security update was installed on tokyo", out)
        self.ssh([["vpn-update security", 255, ""], ["test -x", 0, ""]]); rc, out = self.run_cli("update", "tokyo", "security"); self.assertNotEqual(rc, 0); self.assertIn("lost the connection to tokyo; it goes on installing by itself", out)
        # server tools from before 1.5.0 answer with their usage
        self.ssh([["vpn-update security", 64, "vpn-update status ...\n"], ["test -x", 0, ""]]); rc, out = self.run_cli("update", "tokyo", "security"); self.assertNotEqual(rc, 0); self.assertIn("its server tools are too old (vpn-sync update tokyo tools)", out)
        rc, out = self.run_cli("update", "tokyo", "security", "now"); self.assertNotEqual(rc, 0); self.assertIn("usage: vpn-sync update", out)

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
        self.ssh([["vpn-usage report", 0, "USAGEAT\t1\t2026-11-30\nUSAGE\ttv\t1\t1\t1\t1\nUNCOUNTED\treality\nUNCOUNTED\ttuic\nUNCOUNTED\thysteria2\nUNCOUNTED\tmine\n"], ["test -x", 0, ""]])
        rc, out = self.run_cli("usage", "tokyo"); self.assertIn("(not counted: reality, mine)", out)
        self.assertIn("(counted when counting is switched on: tuic, hysteria2; vpn-sync addon tokyo count on)", out)

    def test_bad_arguments_and_old_tools(self):
        for bad in (("apply",), ("apply", "nginx"), ("apply", "xray;id"), ("status", "x"), ("check", "x"), ("nope",)):
            rc, out = self.run_cli("update", "tokyo", *bad); self.assertNotEqual(rc, 0, bad)
        self.assertEqual(self.log("ssh"), [])
        self.ssh([["test -x", 1, ""]])
        for a in (("update", "tokyo"), ("rekey", "tokyo", "tv"), ("ssh-port", "tokyo", "status"), ("networks", "tokyo")):
            rc, out = self.run_cli(*a); self.assertNotEqual(rc, 0); self.assertIn("too old", out)


class Watch(Calls):
    """vpn-sync alerts SERVER watch | unwatch | heartbeat: a server tells when another stops answering, and fetches an address every 5 minutes."""
    OLD = "vpn-notify set < JSON\n  vpn-notify status\n  vpn-notify test\n  vpn-notify off\n"

    def tools(self, *rules): self.ssh([*rules, ["test -x", 0, ""]])

    def alerts(self, *a, **kw):
        self.tools(*kw.pop("rules", [["vpn-notify", 0, ""]])); return self.run_cli("alerts", "tokyo", *a, **kw)

    def test_a_server_watches_another_at_the_address_this_mac_has_for_it(self):
        self.server("osaka", host="203.0.113.2"); self.server("kyoto", host="203.0.113.3", extra="SSH_PORT=2200\n")
        rc, out = self.alerts("watch", "osaka", rules=[["vpn-notify watch", 0, "watching osaka\n"]]); self.assertEqual(rc, 0, out)
        self.assertIn("watching osaka\n", out); self.assertEqual(self.cmds("vpn-notify "), ["/usr/local/sbin/vpn-notify watch osaka 203.0.113.2 22"])
        self.assertEqual(self.get(self.conf + "/tokyo.watching"), "osaka\n")
        # the last address it answered on, else the host; and the SSH port that server has
        self.put(self.conf + "/osaka.last-ip", "203.0.113.22"); self.alerts("watch", "osaka"); self.alerts("watch", "kyoto")
        self.assertEqual(self.cmds("vpn-notify ")[-2:], ["/usr/local/sbin/vpn-notify watch osaka 203.0.113.22 22", "/usr/local/sbin/vpn-notify watch kyoto 203.0.113.3 2200"])
        self.assertEqual(self.get(self.conf + "/tokyo.watching"), "kyoto\nosaka\n")
        rc, out = self.alerts("unwatch", "osaka", rules=[["vpn-notify unwatch", 0, "no longer watching osaka\n"]]); self.assertEqual(rc, 0, out); self.assertEqual(self.cmds("vpn-notify ")[-1], "/usr/local/sbin/vpn-notify unwatch osaka")
        self.assertEqual(self.get(self.conf + "/tokyo.watching"), "kyoto\n")
        self.alerts("unwatch", "kyoto"); self.assertFalse(os.path.exists(self.conf + "/tokyo.watching"))
        # one that was removed here can still be let go of
        self.alerts("unwatch", "ghost"); self.assertEqual(self.cmds("vpn-notify ")[-1], "/usr/local/sbin/vpn-notify unwatch ghost")

    def test_a_server_on_a_private_network_is_watched_by_the_one_it_is_reached_through(self):
        self.server("osaka", host="203.0.113.2"); self.server("kobe", host="", extra="JUMP=tokyo\nPRIVATE_IP=10.0.0.9\n")
        rc, out = self.alerts("watch", "kobe"); self.assertEqual(rc, 0, out); self.assertEqual(self.cmds("vpn-notify "), ["/usr/local/sbin/vpn-notify watch kobe 10.0.0.9 22"])
        before = len(self.log("ssh")); self.tools(["vpn-notify", 0, ""])
        rc, out = self.run_cli("alerts", "osaka", "watch", "kobe"); self.assertNotEqual(rc, 0); self.assertIn("kobe is reached through tokyo, on a private network: only tokyo can watch it", out)
        self.assertEqual(len(self.log("ssh")), before)

    def test_what_isnt_asked_right_is_refused_before_a_server_is_asked(self):
        self.server("osaka", host="203.0.113.2"); before = len(self.log("ssh"))
        for words in (("watch",), ("watch", "tokyo"), ("watch", "nobody"), ("watch", "osaka", "x"), ("watch", "a b"), ("unwatch",), ("unwatch", "tokyo"), ("unwatch", "osaka", "x"), ("unwatch", "-x"),
                      ("heartbeat", "http://hc-ping.com/x"), ("heartbeat", "hc-ping.com"), ("heartbeat", "https://hc ping.com/x"), ("heartbeat", "off", "x"), ("heartbeat", "https://hc-ping.com/x", "y"), ("status", "x")):
            rc, out = self.run_cli("alerts", "tokyo", *words); self.assertNotEqual(rc, 0, words); self.assertNotIn("trying", out, words)
        self.assertEqual(len(self.log("ssh")), before)
        self.assertIn("no server named 'nobody'", self.run_cli("alerts", "tokyo", "watch", "nobody")[1]); self.assertIn("can't watch itself", self.run_cli("alerts", "tokyo", "watch", "tokyo")[1])

    def test_a_server_without_alerts_or_with_old_tools_says_so(self):
        self.server("osaka", host="203.0.113.2")
        rc, out = self.alerts("watch", "osaka", rules=[["vpn-notify watch", 66, "alerts aren't set up\n"]]); self.assertNotEqual(rc, 0)
        self.assertIn("tokyo has no alerts set up yet, and would have no way to tell you (vpn-sync alerts tokyo set ntfy|telegram|webhook)", out); self.assertFalse(os.path.exists(self.conf + "/tokyo.watching"))
        for words in (("watch", "osaka"), ("unwatch", "osaka"), ("heartbeat", "https://hc-ping.com/x"), ("heartbeat", "off")):
            rc, out = self.alerts(*words, rules=[["vpn-notify (watch|unwatch|heartbeat)", 64, self.OLD]]); self.assertNotEqual(rc, 0, words)
            self.assertIn("tokyo can't do this yet: its server tools are too old (run: vpn-sync server install tokyo)", out, words)
            self.ssh([["test -x", 1, ""]]); rc, out = self.run_cli("alerts", "tokyo", *words); self.assertNotEqual(rc, 0, words); self.assertIn("tokyo can't send alerts yet: its server tools are too old (run: vpn-sync server install tokyo)", out)
            self.ssh([["vpn-notify", 255, ""], ["test -x", 0, ""]]); rc, out = self.run_cli("alerts", "tokyo", *words); self.assertNotEqual(rc, 0, words); self.assertIn("lost the connection to tokyo", out)

    def test_status_and_off_keep_this_macs_note_of_who_is_watched(self):
        self.server("osaka", host="203.0.113.2")
        said = "NOTIFY\ton\twebhook\ttokyo\t0\t-\nWATCH\tosaka\tup\t0\t203.0.113.2\t22\nWATCH\tkobe\tdown\t3\t10.0.0.9\t22\nHEARTBEAT\thc-ping.com\t1780000000\t-\n"
        rc, out = self.alerts("status", rules=[["vpn-notify status", 0, said]]); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("ok\n" + said), out)
        self.assertEqual(self.get(self.conf + "/tokyo.watching"), "kobe\nosaka\n")
        rc, out = self.alerts("status", rules=[["vpn-notify status", 0, "NOTIFY\toff\n"]]); self.assertEqual(rc, 0, out); self.assertTrue(out.endswith("ok\nNOTIFY\toff\n"), out); self.assertFalse(os.path.exists(self.conf + "/tokyo.watching"))
        self.put(self.conf + "/tokyo.watching", "osaka\n"); self.alerts("status", rules=[["vpn-notify status", 70, "oops\n"]]); self.assertEqual(self.get(self.conf + "/tokyo.watching"), "osaka\n")
        self.alerts("off", rules=[["vpn-notify off", 0, "alerts are off; no longer watching osaka\n"]]); self.assertFalse(os.path.exists(self.conf + "/tokyo.watching"))

    def test_removing_or_renaming_a_server_says_who_still_watches_it(self):
        self.server("osaka", host="203.0.113.2"); self.server("kobe", host="203.0.113.3")
        self.put(self.conf + "/tokyo.watching", "kobe\nosaka\n"); self.put(self.conf + "/kobe.watching", "osaka\n"); before = len(self.log("ssh"))
        rc, out = self.run_cli("server", "rename", "osaka", "kyoto"); self.assertEqual(rc, 0, out)
        for line in ("  ! kobe still watches osaka, by its old name, and will say osaka when it stops answering. To change that: vpn-sync alerts kobe unwatch osaka; vpn-sync alerts kobe watch kyoto\n",
                     "  ! tokyo still watches osaka, by its old name, and will say osaka when it stops answering. To change that: vpn-sync alerts tokyo unwatch osaka; vpn-sync alerts tokyo watch kyoto\n"):
            self.assertIn(line, out)
        rc, out = self.run_cli("server", "remove", "kyoto"); self.assertEqual(rc, 0, out); self.assertNotIn("still watches", out)       # (it wasn't called that by them)
        rc, out = self.run_cli("server", "remove", "kobe"); self.assertEqual(rc, 0, out)
        self.assertIn("  ! tokyo still watches kobe, and will tell you when it stops answering. To end that: vpn-sync alerts tokyo unwatch kobe\n", out)
        self.assertFalse(os.path.exists(self.conf + "/kobe.watching")); self.assertEqual(len(self.log("ssh")), before)          # (no server was asked, none was changed)
        # a server that watches goes with its note
        self.server("kobe", host="203.0.113.3"); self.run_cli("server", "rename", "kobe", "nara"); self.put(self.conf + "/nara.watching", "tokyo\n")
        self.assertEqual(self.run_cli("server", "remove", "nara")[0], 0); self.assertFalse(os.path.exists(self.conf + "/nara.watching"))

    def test_a_heartbeat_address_goes_over_stdin_and_never_into_an_argument(self):
        for words, stdin in ((("heartbeat",), "https://hc-ping.com/secret-id\n"), (("heartbeat", "https://hc-ping.com/secret-id"), "")):
            rc, out = self.alerts(*words, stdin=stdin, rules=[["vpn-notify heartbeat set", 0, "heartbeat to hc-ping.com every 5 minutes\n"]]); self.assertEqual(rc, 0, out)
            self.assertIn("heartbeat to hc-ping.com every 5 minutes\n", out); self.assertNotIn("secret-id", out)
            self.assertEqual(json.loads(self.get(self.fake + "/stdin")), {"url": "https://hc-ping.com/secret-id"})
            self.assertNotIn("secret-id", "".join(self.log("ssh"))); self.assertIn("/usr/local/sbin/vpn-notify heartbeat set", self.cmds()[-1])
        rc, out = self.alerts("heartbeat", stdin="", rules=[["vpn-notify heartbeat set", 0, ""]]); self.assertNotEqual(rc, 0); self.assertIn("an https:// address is needed", out)
        rc, out = self.alerts("heartbeat", stdin="http://hc-ping.com/x\n"); self.assertNotEqual(rc, 0)

    def test_a_heartbeat_address_typed_in_a_terminal_isnt_kept_in_the_history(self):
        t = Term(self, args=("alerts", "nobody", "heartbeat", "https://hc-ping.com/secret-id"))
        try: t.expect("no server named")
        finally: t.close()
        h = self.get(self.conf + "/history.log"); self.assertNotIn("secret-id", h); self.assertIn(" start vpn-sync alerts nobody heartbeat https://…\n", h)
        rc, out = self.alerts("heartbeat", "off", rules=[["vpn-notify heartbeat off", 0, "heartbeat is off\n"]]); self.assertEqual((rc, out.endswith("heartbeat is off\n")), (0, True)); self.assertEqual(self.cmds("vpn-notify ")[-1], "/usr/local/sbin/vpn-notify heartbeat off")
        rc, out = self.alerts("heartbeat", "https://hc-ping.com/x", rules=[["vpn-notify heartbeat set", 70, "the server said no\n"]]); self.assertEqual(rc, 70); self.assertIn("the server said no", out)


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


class JsonPorts(Calls):
    def test_json_ports(self):
        snap = ("SNAPSHOT\t1000\nPORT\topenvpn\tudp\t1194\nPORT\twireguard\tudp\t51820\nPORT\tssh\ttcp\t22\nPORT\thysteria2\tudp\t8445\nPORTRANGE\thysteria2\tudp\t20000\t20199\n"
                "OVPN\tlaptop\t198.51.100.9\t10.8.0.2\t1\t2\t3\t50000\nWG\tphone\t203.0.113.77\t10.7.0.2\t0\t0\t950\t40000\nWG\told\t-\t10.7.0.3\t0\t0\t100\t-\nEND\n")
        self.ssh([["vpn-status$", 0, snap]])
        got = self.json_of("ports"); self.assertEqual(list(got), ["servers"]); (t,) = got["servers"]
        self.assertEqual(t["listens"][0], {"vpn": "openvpn", "proto": "udp", "from": 1194, "to": 1194}); self.assertEqual(t["listens"][-1], {"vpn": "hysteria2", "proto": "udp", "from": 20000, "to": 20199})
        self.assertEqual(t["devices"], [{"name": "laptop", "vpn": "openvpn", "from_ip": "198.51.100.9", "from_port": 50000}, {"name": "phone", "vpn": "wireguard", "from_ip": "203.0.113.77", "from_port": 40000}])
        self.assertEqual(t["name"], "tokyo")
        self.server("usa", host="203.0.113.9"); self.blocked("203.0.113.9:22", "10.8.0.1:22", "10.7.0.1:22")
        got = self.json_of("ports", rc=1); self.assertEqual([x["name"] for x in got["servers"]], ["tokyo", "usa"]); self.assertIn("error", got["servers"][1])
        self.ssh([["vpn-status$", 0, "SNAPSHOT\t1\nEND\n"]]); rc, out, err = self.run_cli("ports", "tokyo", "--json", split=True); self.assertEqual(rc, 1); self.assertIn("don't report ports yet", err)


class Uninstall(Calls):
    PLAN = "VPN Sync is taken off this server. What goes:\n  its tools\nWhat stays:\n  OpenVPN, as it is, with its profiles\n"

    def ran(self): return [c for c in self.cmds("vpn-uninstall") if c.startswith("/usr/local/sbin/")]

    def test_the_list_first_and_nothing_changed_with_a_dry_run(self):
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, self.PLAN], ["vpn-uninstall", 0, "gone\n"]])
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--dry-run"); self.assertEqual(rc, 0, out); self.assertIn(self.PLAN, out)
        self.assertEqual(self.ran(), ["/usr/local/sbin/vpn-uninstall --dry-run"])
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--with-addons", "--dry-run"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.ran()[-1], "/usr/local/sbin/vpn-uninstall --dry-run --with-addons")
        self.assertEqual([c for c in self.ran() if "--dry-run" not in c], [])

    def test_taking_it_off(self):
        self.put(self.conf + "/tokyo.probe", "keys"); self.put(self.conf + "/tokyo.conf", self.get(self.conf + "/tokyo.conf") + "ALT_PORT=8447\n")
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, self.PLAN], ["vpn-uninstall", 0, "  its timers are gone\nVPN Sync is off this server.\n"]])
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.ran(), ["/usr/local/sbin/vpn-uninstall --dry-run", "/usr/local/sbin/vpn-uninstall"])
        for said in (self.PLAN, "its timers are gone\n", "vpn-sync server remove tokyo forgets it", "vpn-sync server install tokyo puts the tools back"): self.assertIn(said, out)
        # what stays on this Mac: its entry and profiles; what goes: the keys for the checks, and the second SSH port it used
        self.assertFalse(os.path.exists(self.conf + "/tokyo.probe")); self.assertTrue(os.path.exists(self.conf + "/tokyo.conf")); self.assertNotIn("ALT_PORT", self.get(self.conf + "/tokyo.conf"))
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--with-addons", "--yes"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.ran()[-1], "/usr/local/sbin/vpn-uninstall --with-addons")
        # the words in any order; and nothing else
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes", "--now"); self.assertNotEqual(rc, 0); self.assertIn("usage: vpn-sync server uninstall", out)
        rc, out = self.run_cli("server", "uninstall"); self.assertNotEqual(rc, 0); self.assertIn("usage: vpn-sync server uninstall", out)
        rc, out = self.run_cli("server", "uninstall", "nowhere", "--yes"); self.assertNotEqual(rc, 0); self.assertIn("no server named 'nowhere'", out)

    def test_in_a_terminal_it_asks_first(self):
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, self.PLAN], ["vpn-uninstall", 0, "gone\n"]])
        for answer, ran in (("n\r", False), ("\r", False), ("y\r", True)):
            self.put(self.fake + "/ssh.log", "")
            t = Term(self, args=("server", "uninstall", "tokyo"))
            try:
                shown = t.expect("Take VPN Sync off tokyo? [y/N]"); self.assertIn("What stays:", shown)
                t.keys(*answer[:-1], "enter"); t.expect("nothing was changed" if not ran else "forgets it")
            finally: t.close()
            self.assertEqual("/usr/local/sbin/vpn-uninstall" in self.ran(), ran, answer)
        # (--yes: without)
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes"); self.assertEqual(rc, 0); self.assertNotIn("[y/N]", out)

    def test_what_went_wrong(self):
        # tools from before: they don't have it
        self.ssh([["test -x", 1, ""]]); rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes")
        self.assertNotEqual(rc, 0); self.assertIn("its server tools are too old (run: vpn-sync server install tokyo)", out); self.assertEqual(self.ran(), [])
        # some of it is left: the tool says so, and so does the exit code; this Mac keeps what it has until it's done
        self.put(self.conf + "/tokyo.probe", "keys")
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, self.PLAN], ["vpn-uninstall", 70, "! BBR is removed didn't work: no\n"]])
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes"); self.assertEqual(rc, 70, out); self.assertIn("BBR is removed didn't work", out); self.assertIn("still partly on tokyo", out)
        self.assertTrue(os.path.exists(self.conf + "/tokyo.probe")); self.assertNotIn("puts the tools back", out)
        # a lost connection is said, and the exit isn't a success
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, self.PLAN], ["vpn-uninstall", 255, ""]])
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes"); self.assertNotEqual(rc, 0); self.assertIn("lost the connection to tokyo", out)
        self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 255, ""]])
        rc, out = self.run_cli("server", "uninstall", "tokyo", "--dry-run"); self.assertNotEqual(rc, 0); self.assertIn("lost the connection to tokyo", out)


class UninstallFirewall(Firewall):
    def test_the_providers_firewall_keeps_what_is_in_use(self):
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 80), rule("tcp", 8446), rule("tcp", 8447)]}})
        for snap, closed in (("SNAPSHOT\t1\nPORT\tssh2\ttcp\t8447\n", {8446, 8447}), ("SNAPSHOT\t1\nPORT\treality\ttcp\t8447\n", {8446})):
            self.put(self.conf + "/tokyo.sub-ports", "8446\n"); self.put(self.conf + "/tokyo.ssh-port", "8447\n"); self.put(self.fake + "/aws.log", "")
            self.ssh([["test -x", 0, ""], ["vpn-uninstall --dry-run", 0, "What goes:\n"], ["vpn-status", 0, snap], ["vpn-uninstall", 0, "gone\n"]])
            rc, out = self.run_cli("server", "uninstall", "tokyo", "--yes"); self.assertEqual(rc, 0, out)
            self.assertEqual({c[2] for c in self.changes() if c[0] == "close"}, closed, out)
            self.assertEqual((self.get(self.conf + "/tokyo.sub-ports"), self.get(self.conf + "/tokyo.ssh-port")), ("", ""))
            if 8447 not in closed: self.assertIn("TCP 8447 stays open (still in use)", out)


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
        rc, out = self.run_cli("aws", "stop", "tokyo"); self.assertEqual(rc, 0, out); self.assertEqual(self.changes(), [])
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
            for sh in [x for x in ("/bin/sh", "/bin/bash", "/bin/zsh") if os.path.exists(x)]:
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

    def test_automatic(self):
        rules = [["test -x", 0, ""], ["vpn-sub invite", 0, "x\n" + self.URL + "\n"], ["grep -q", 0, ""]]
        self.ssh(rules)
        rc, out = self.run_cli("sub", "tokyo", "invite", "tv", "--auto", "away", "--trust", "Home", "--hours", "3", "--trust", "Café 5G"); self.assertEqual((rc, out.splitlines()[-1]), (0, self.URL))
        self.assertIn("/usr/local/sbin/vpn-sub invite tv --hours 3 --auto away", self.cmds()); self.assertNotIn("Home", "".join(self.cmds()))
        self.assertEqual(self.get(os.path.join(self.fake, "stdin")), "Home\nCafé 5G\n")
        for mode in ("always", "mobile"):
            self.assertEqual(self.run_cli("sub", "tokyo", "invite", "tv", "--auto", mode)[0], 0); self.assertIn("/usr/local/sbin/vpn-sub invite tv --hours 24 --auto " + mode, self.cmds())
        for bad in (("--auto",), ("--auto", "x"), ("--auto", "away"), ("--auto", "away", "--trust"), ("--auto", "away", "--trust", ""), ("--auto", "always", "--trust", "Home"), ("--trust", "Home"), ("--auto", "away", "--trust", "a" * 33), ("--auto", "away", "--trust", "a\nb")):
            self.assertNotEqual(self.run_cli("sub", "tokyo", "invite", "tv", *bad)[0], 0, bad)
        self.ssh([["grep -q", 1, ""]] + rules[:2]); rc, out = self.run_cli("sub", "tokyo", "invite", "tv", "--auto", "always"); self.assertNotEqual(rc, 0); self.assertIn("too old", out)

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

    def test_a_name_as_the_address(self):
        """Dynamic DNS: the profiles have a name; the server's IP, as the last sync saw it, still stays out of the tunnel."""
        self.make(self.wg(endpoint="tokyo.duckdns.org")); sp = self.allowed()
        self.assertFalse(inside(num("203.0.113.1"), sp)); self.assertIn("Endpoint = tokyo.duckdns.org:", self.get(self.dir + "/Split/tv.conf"))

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

    def test_the_network_that_stands_for_home(self):
        """Reach Home: private networks stay out of a China-direct profile, but not the one home is reached by."""
        self.make(self.wg()); self.allowed(); self.assertNotIn("10.80.77.0/24", self.all)
        home = "HOME\ton\tlinux\tpi\t192.168.1.0/24\t1790000000\t-\nHOMEDEV\t192.168.1.20\tfiles\tnas\t-\t10.80.77.10\ton\n"
        self.ssh([["test -x", 0, ""], ["vpn-home status", 0, home]]); rc, out = self.run_cli("at-home", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("1 China-direct profile made again", out); sp = self.allowed(); self.assertIn("10.80.77.0/24", self.all); self.assertFalse(inside(num("10.80.78.1"), sp)); self.assertFalse(inside(num("192.168.1.20"), sp))
        self.assertNotIn("made again", self.run_cli("at-home", "tokyo")[1])
        self.make(self.wg(), ovpn=False); self.allowed(); self.assertIn("10.80.77.0/24", self.all)
        self.ssh([["test -x", 0, ""], ["vpn-home status", 0, "HOME\toff\t-\t-\t-\t0\t-\n"]]); self.assertIn("made again", self.run_cli("at-home", "tokyo")[1]); self.allowed(); self.assertNotIn("10.80.77.0/24", self.all)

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


class Term:
    """vpn-sync tui in a terminal of its own: keys go in, and what it drew comes out as text."""
    def __init__(self, test, rows=50, cols=160, args=("tui",), more=None):
        env = {"PATH": FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": test.home, "TMPDIR": test.home + "/tmp", "FAKE": test.fake, "VPNSYNC_NO_MUX": "1",
               "VPNSYNC_RETRY": "0", "LANG": "en_US.UTF-8", "TERM": "xterm-256color", "VPN_SYNC_APP": test.home + "/no app"}
        env.update(more or {})
        self.pid, self.fd = pty.fork()
        if self.pid == 0: os.chdir(test.home); os.execve("/bin/bash", ["/bin/bash", CLI, *args], env)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        self.raw, self.seen, self.test = "", 0, test
        self.dec = codecs.getincrementaldecoder("utf-8")("replace")

    def read(self, wait):
        if select.select([self.fd], [], [], wait)[0]:
            try: new = os.read(self.fd, 65536)
            except OSError: new = b""
            if new: self.raw += self.dec.decode(new); return True
            time.sleep(min(wait, 0.05))       # it has ended: nothing more comes
        return False

    def expect(self, text, timeout=20):
        """Waits for that text on the screen as it was drawn last, and gives that screen back."""
        end = time.time() + timeout
        def screen(): return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b[78]", "", self.raw[self.seen:].rsplit("\x1b[H", 1)[-1]).replace("\r", "")
        while True:
            if text in screen():
                while self.read(0.15): pass          # the rest of it
                if text in screen(): new = screen(); self.seen = len(self.raw); return new
            if time.time() > end: self.test.fail("%r never came; the terminal had:\n%s" % (text, screen()[-3000:]))
            self.read(0.2)

    def keys(self, *keys):
        for k in keys:
            os.write(self.fd, {"down": "\x1b[B", "up": "\x1b[A", "left": "\x1b[D", "enter": "\r", "esc": "\x1b", "bs": "\x7f"}.get(k, k).encode())
            time.sleep(0.4 if k == "esc" else 0.12)   # a key at a time, as from a hand (Esc is told from an arrow by what follows within 0.1 s)

    def close(self):
        try: os.close(self.fd)
        except OSError: pass
        for _ in range(50):
            if os.waitpid(self.pid, os.WNOHANG)[0]: return
            time.sleep(0.1)
        os.kill(self.pid, 9); os.waitpid(self.pid, 0)


class Menus(CLI_):
    def plan(self):
        rc, out = self.run_cli("tui", "--plan"); self.assertEqual(rc, 0, out)
        return [tuple(l.split("\t")) for l in out.splitlines()]

    def test_the_menus_have_every_command_and_option(self):
        """What vpn-sync help lists, the menus can do: every command, every word a command takes, every option. And nothing else."""
        src = self.get(CLI); head = []
        for l in src.split("\n")[1:]:
            if not l.startswith("#"): break
            head.append(re.sub(r"^# ?", "", l))
        plan = self.plan(); cmds = [c[len("vpn-sync"):].strip() for _, c in plan]
        self.assertGreater(len(plan), 120); self.assertEqual(len(set(plan)), len(plan))
        for where, c in plan: self.assertRegex(where, r"^VPN Sync( › [^›]+)+$"); self.assertTrue(c.startswith("vpn-sync"), c)
        commands = set(re.search(r'^COMMANDS="([^"]*)"', src, re.M).group(1).split())
        firsts = {c.split()[0] if c else "" for c in cmds}
        # probe-info is the apps' own; tui is the menus themselves
        self.assertEqual(commands - firsts, {"probe-info", "tui"})
        self.assertNotIn("<--", " ".join(cmds))      # (an option is never a word that's asked for)
        self.assertEqual(firsts - commands, {"", "SERVER", "--check", "--ip", "--add", "--remove", "--no-apps"})
        option = r"(?<![\w-])--[a-z][a-z-]+"
        # --hostkey-line is how the apps pass on a fingerprint that was confirmed in them; in a terminal, server add asks.
        # --json is for scripts: the menus show every one of those commands as the text a person reads
        # --confirm is the server's name given ahead, by the app's sheet or a script: in the menus the command shows what would be
        # deleted and then asks for the name itself
        self.assertEqual(set(re.findall(option, "\n".join(head))) - set(re.findall(option, " ".join(cmds))), {"--help", "--version", "--hostkey-line", "--json", "--confirm"})
        self.assertEqual(set(re.findall(option, " ".join(cmds))) - set(re.findall(option, "\n".join(head))), set())
        forms = 0
        for l in head:
            if not l.startswith("  vpn-sync "): continue
            form = re.split(r"\s{2,}", l[len("  vpn-sync "):])[0]; cmd = form.split()[0]
            if cmd[0] in "-[": continue
            forms += 1
            rest = re.sub(r'<[^>]*>|"[^"]*"|https?://\S*|[A-Z]+\.[a-z]+', " ", form[len(cmd):])
            words = set(re.findall(r"(?<![\w-])[a-z][a-z0-9-]*(?![\w-])", rest))
            have = set(re.findall(r"[a-z0-9][a-z0-9-]*", " ".join(c for c in cmds if c.split()[:1] == [cmd]).lower()))
            self.assertEqual(words - have, set(), form)
        self.assertGreater(forms, 80)

    def test_the_menus_in_chinese(self):
        """Every text of the menus has a Chinese one, and what an entry runs is the same in both."""
        plan = self.plan(); rc, out = self.run_cli("tui", "--plan", more={"VPNSYNC_LANG": "zh"}); self.assertEqual(rc, 0, out)
        self.assertNotIn("untranslated", out)
        zh = [tuple(l.split("\t")) for l in out.splitlines()]
        self.assertEqual([c for _, c in zh], [c for _, c in plan])
        for (a, _), (b, _) in zip(plan, zh): self.assertRegex(b.rsplit(" › ", 1)[-1], "[\u4e00-\u9fff]", a)
        # in the source: each text that is shown has a line in tui_zh, and each line there is of a text that is shown
        src = self.get(CLI); i = src.index("\nmenu_backups() {"); j = src.index("# tui_zh ENGLISH"); body = src[:j]; table = src[j:src.index("tui_cmd() {", j)]
        arms = {m.group(1).replace("'\\''", "'") for m in re.finditer(r"^\t'((?:[^']|'\\'')*)'\) REPLY='", table, re.M)}
        self.assertGreater(len(arms), 400)
        for m in re.finditer(r'^\s*(?:[^#\n]*\b)?([HTES]) "((?:[^"\\]|\\.)*)"(?: "((?:[^"\\]|\\.)*)")?', src[i:j], re.M):
            for text in m.group(2), m.group(3):
                if text and "$" not in text: self.assertIn(text, arms)
        for m in re.finditer(r'\btl "((?:[^"\\$]|\\.)+)"', body): self.assertIn(m.group(1), arms)
        # (and what is only shown while they run: a question, a choice that is no word of a command, what a device is)
        shown = re.findall(r'\btui_(?:ask|top|yes) "((?:[^"\\$]|\\.)+)"', body) + re.findall(r'"(\((?:as it is|another)\))"', body)
        shown += [l for l in re.findall(r'\) echo "?([A-Za-z ]+?)"? ;;', src[src.index("\nkind_label() {"):src.index("\n# prefs_look")]) if l not in ("Mac", "iPhone", "iPad", "Linux", "Android TV", "Apple TV")]
        self.assertGreaterEqual(len(shown), 7, shown)
        for text in shown: self.assertIn(text, arms)
        for text in arms:
            self.assertTrue(text in body or text.replace("'", "'\"'\"'") in body, "no longer used: " + text)
        for m in re.finditer(r'^\t"([^"]*)"\) REPLY="', table, re.M):
            self.assertIn(m.group(1).replace("${SRV}", "$SRV").replace("${DEV}", "$DEV"), body)

    def test_chinese_menus_in_a_terminal(self):
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.9")
        os.makedirs(self.home + "/Desktop/tokyo-203.0.113.9/WireGuard"); self.put(self.home + "/Desktop/tokyo-203.0.113.9/WireGuard/phone.conf", "")
        self.put(self.home + "/Desktop/tokyo-203.0.113.9/WireGuard/tv.conf", ""); self.put(self.home + "/Desktop/tokyo-203.0.113.9/WireGuard/Live.conf", "")
        self.assertEqual(self.run_cli("prefs", "kind", "tokyo", "phone", "laptop")[0], 0)
        # the language is the app's: chosen there, or with vpn-sync prefs language
        self.assertEqual(self.run_cli("prefs", "language", "zh")[0], 0); self.assertEqual(self.run_cli("prefs", "pin", "tokyo", "tv")[0], 0)
        self.assertEqual(self.run_cli("prefs", "kind", "tokyo", "tv", "appletv")[0], 0)
        import unicodedata
        def wide(t): return sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in t)
        for lang in ("en_US.UTF-8", "C"):      # (a terminal whose programs count bytes: it counts characters for itself)
            t = Term(self, more={"LANG": lang})
            try:
                first = t.expect("q 退出")
                for line in (" 服务器\n", "  ▸ tokyo ›", " 所有服务器\n", "    体检 ", " 这台 Mac\n", "    添加服务器…", "↑↓ 选择 · ⏎ 打开 · ← 返回 · / 查找 · q 退出"): self.assertIn(line, first)
                # what each entry is about starts in one column, whatever its name is written in
                at = {wide(l[:l.index(d)]) for l in first.splitlines() for d in ("同步会改动什么", "每台设备今天和本月的用量", "检查这台 Mac 的设置") if d in l}
                self.assertEqual(len(at), 1, first)
                # found by its English name too
                t.keys("/", "d", "o", "c", "t"); self.assertIn("  ▸ 体检 ", t.expect("/ doct"))
                t.keys("esc", "enter"); server = t.expect("q 退出"); self.assertIn(" VPN Sync › tokyo (203.0.113.9)\n", server); self.assertIn(" $ vpn-sync tokyo\n", server)
                t.keys("/", "设"); found = t.expect("/ 设"); self.assertIn("  ▸ 设备 ›", found)
                t.keys("enter", "enter"); devices = t.expect("q 退出")
                self.assertIn(" VPN Sync › tokyo › 设备\n", devices); self.assertRegex(devices, r"▸ tv › +★ · Apple TV\n +Live › *\n +phone › +笔记本电脑\n")
                # a name is shown as it is, also one that reads like an entry
                self.assertNotIn("实时 ›", devices); t.keys("down", "enter"); self.assertIn(" VPN Sync › tokyo › Live\n", t.expect("q 退出")); t.keys("left"); t.expect("q 退出"); t.keys("up"); t.expect("q 退出")
                t.keys("enter"); device = t.expect("q 退出"); self.assertIn(" VPN Sync › tokyo › tv\n", device)
                t.keys("/", "r", "e", "p", "l", "a", "c", "e"); t.expect("/ replace"); t.keys("enter", "enter")
                asked = t.expect("y：是 · n 或 esc：否"); self.assertIn("更换 tv 的密钥？", asked); self.assertIn("$ vpn-sync rekey tokyo tv …", asked)
                t.keys("n"); t.expect("q 退出"); t.keys("q")
            finally: t.close()
        # light or dark is the app's too: colors of their own, set again after each bold or dimmed stretch; auto is the terminal's own
        for look, base in (("dark", "\x1b[38;5;252;48;5;235m"), ("light", "\x1b[38;5;236;48;5;255m"), ("auto", None)):
            self.assertEqual(self.run_cli("prefs", "appearance", look)[0], 0)
            t = Term(self, more={"VPNSYNC_LANG": "en"})
            try:
                t.expect("q quit"); t.keys("enter"); t.expect("q quit")
                if base:
                    self.assertIn("\x1b[?1049h\x1b[?25l" + base + "\x1b[2J", t.raw); frames = t.raw.split("\x1b[2J", 1)[1]
                    self.assertNotRegex(frames.replace("\x1b[0m" + base, ""), r"\x1b\[0m")
                    # a terminal erases with its own color: so every frame paints the whole screen first, and erases nothing
                    self.assertNotRegex(frames, r"\x1b\[[KJ]"); self.assertRegex(frames, r"\x1b\[\?7l\x1b\[1;1H( {40,}\r?\n){7,} {40,}\x1b\[1;1H")
                else: self.assertNotIn("38;5;", t.raw)
                t.keys("q")
                while t.read(0.3): pass
                # (and the terminal has its own colors back when the menus are left)
                if base: self.assertIn("\x1b[0m\x1b[?7h\x1b[?25h\x1b[?1049l", t.raw)
            finally: t.close()
        # asked for by itself, whatever the app has
        t = Term(self, more={"VPNSYNC_LANG": "en"})
        try: self.assertIn(" Servers\n", t.expect("q quit")); t.keys("q")
        finally: t.close()

    def test_a_menu_needs_a_terminal(self):
        rc, out = self.run_cli("tui"); self.assertEqual(rc, 1); self.assertIn("vpn-sync tui needs a terminal", out)
        self.assertEqual(self.run_cli("tui", "now")[0], 1)

    def test_from_the_first_menu_to_a_command_that_ran(self):
        os.makedirs(self.home + "/.local/share/vpn-sync/server/lib"); self.put(self.home + "/.local/share/vpn-sync/server/lib/VERSION", "1.4.0\n")
        self.server("tokyo"); self.server("home", host="203.0.113.2"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.9")
        for f in ("OpenVPN/phone.ovpn", "WireGuard/phone.conf", "WireGuard/laptop.conf"):
            os.makedirs(os.path.dirname(self.home + "/Desktop/tokyo-203.0.113.9/" + f), exist_ok=True); self.put(self.home + "/Desktop/tokyo-203.0.113.9/" + f, "")
        self.ssh([["vpn-usage pause phone", 0, "PAUSED\tphone\n"], ["vpn-usage", 0, "OK\n"]])
        t = Term(self)
        try:
            first = t.expect("q quit")
            for line in (" VPN Sync %s\n" % MINE, " Servers\n", "  ▸ home ›", "203.0.113.2", "    tokyo ›", "203.0.113.9", " All servers\n", "    Doctor ", " This Mac\n", "    Add a server…"): self.assertIn(line, first)
            t.keys("down", "enter"); server = t.expect("q quit")
            self.assertIn(" VPN Sync › tokyo (203.0.113.9)\n", server); self.assertIn("  ▸ Sync ", server); self.assertIn(" $ vpn-sync tokyo\n", server)
            # / finds an entry by what it says
            t.keys("/", "d", "e", "v", "i"); found = t.expect("/ devi")
            self.assertIn("  ▸ Devices ›", found); self.assertNotIn("Check", found); self.assertNotIn("Profiles", found)
            t.keys("enter", "enter"); devices = t.expect("q quit")
            self.assertIn(" VPN Sync › tokyo › Devices\n", devices); self.assertIn("  ▸ laptop ›", devices); self.assertIn("    phone ›", devices); self.assertIn("    Add devices…", devices)
            t.keys("down", "enter"); device = t.expect("q quit")
            self.assertIn(" VPN Sync › tokyo › phone\n", device); self.assertIn(" $ vpn-sync limit tokyo phone\n", device)
            # the line at the foot is the command the entry runs, before anything is asked
            t.keys("down"); self.assertIn(" $ vpn-sync limit tokyo phone [--daily SIZE] [--monthly SIZE] [--action alert|pause]\n", t.expect("q quit"))
            t.keys("down", "down"); self.assertIn("  ▸ Pause ", t.expect("$ vpn-sync pause tokyo phone\n"))
            t.keys("enter"); ran = t.expect("any key goes back to the menu")
            self.assertIn("$ vpn-sync pause tokyo phone\n", ran); self.assertIn("(done; any key", ran)
            self.assertIn("vpn-usage pause phone", " ".join(self.log("ssh")))
            t.keys(" "); self.assertIn("  ▸ Pause ", t.expect("q quit"))
            # what a terminal ran is in the history
            self.assertRegex(self.get(self.conf + "/history.log"), r"^20\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ start vpn-sync pause tokyo phone\n$")
            # and what the menus showed of it is what the command prints by itself, to the letter
            rc, alone = self.run_cli("pause", "tokyo", "phone"); self.assertEqual(rc, 0, alone); self.assertTrue(alone.strip()); self.assertIn("$ vpn-sync pause tokyo phone\n" + alone, ran)
            # ← goes back a menu; q leaves, and the terminal is as it was
            t.keys("left"); self.assertIn(" VPN Sync › tokyo › Devices\n", t.expect("q quit"))
            t.keys("q"); t.read(1); self.assertTrue(t.raw.endswith("\x1b[?7h\x1b[?25h\x1b[?1049l"), repr(t.raw[-40:]))
        finally: t.close()

    def test_turning_dynamic_dns_off_says_what_it_does_to_pocket_id(self):
        self.server("tokyo")
        self.ssh([["addons/pocketid/conf", 0, "tokyo.duckdns.org\n"], ["vpn-addon list", 0, "ADDON\tpocketid\tservice\tactive\tcatalog\tPocket ID\ttcp 8449\n"]])
        for lang, said in (("en", "Pocket ID is on tokyo.duckdns.org. Its passkeys stop working"), ("zh", "Pocket ID 在 tokyo.duckdns.org 上。")):
            t = Term(self, more={"VPNSYNC_LANG": lang})
            try:
                t.expect("tokyo"); t.keys("enter"); t.expect("tokyo"); t.keys("/", *"dynamic", "enter", "enter")
                t.expect(" $ vpn-sync ddns tokyo "); t.keys("\x1b[F"); t.expect(" $ vpn-sync ddns tokyo off"); t.keys("enter"); asked = t.expect(said, timeout=30)
                self.assertIn("Profiles and links of tokyo" if lang == "en" else "tokyo 的", asked)
                t.keys("n", "q"); t.read(1)
            finally: t.close()
        self.assertFalse(any("vpn-ddns off" in l for l in self.log("ssh")))

    def test_questions_and_ways_out_of_them(self):
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.9")
        os.makedirs(self.home + "/Desktop/tokyo-203.0.113.9/WireGuard"); self.put(self.home + "/Desktop/tokyo-203.0.113.9/WireGuard/phone.conf", "")
        self.ssh([["vpn-usage", 0, "OK\n"], ["vpn-status", 0, "SNAPSHOT\t1\nPORT\topenvpn\ttcp\t443\nEND\n"]])
        t = Term(self)
        try:
            t.expect("q quit"); t.keys("enter"); t.expect("q quit"); t.keys("/", "d", "e", "v", "i", "enter", "enter"); t.expect("q quit"); t.keys("enter"); t.expect("q quit")
            # a limit: what's typed, what's left empty, and one of a list
            t.keys("down", "enter"); asked = t.expect("esc leave it")
            self.assertIn(" $ vpn-sync limit tokyo phone …\n", asked); self.assertIn(" The most in a day, like 500MB or 2GB. 0: none. Empty: as it is\n", asked)
            t.keys("2", "G", "X", "bs", "B", "enter"); self.assertIn(" $ vpn-sync limit tokyo phone --daily 2GB …\n", t.expect("The most in a month"))
            t.keys("enter"); pick = t.expect("esc leave it"); self.assertIn("  ▸ alert \n", pick); self.assertIn("    pause\n", pick); self.assertIn("    (as it is)\n", pick)
            t.keys("down", "enter"); ran = t.expect("any key goes back")
            self.assertIn("$ vpn-sync limit tokyo phone --daily 2GB --action pause\n", ran); self.assertIn("vpn-usage limit phone --daily 2GB --action pause", " ".join(self.log("ssh")))
            t.keys(" "); t.expect("q quit"); os.remove(self.fake + "/ssh.log")
            # Esc in a question leaves the command; n to "are you sure" too
            t.keys("enter"); t.expect("The most in a day"); t.keys("5", "G", "B", "esc"); t.expect("q quit")
            t.keys("/", "r", "e", "p", "l", "a", "c", "e", "enter", "enter"); sure = t.expect("y: yes")
            self.assertIn(" Replace the keys of phone? Its profiles, subscription address and setup link stop working until it has the new ones.\n", sure)
            t.keys("n"); self.assertIn("  ▸ Replace its keys…", t.expect("q quit")); self.assertEqual(self.log("ssh"), [])
            # options that are there or not: space ticks them
            t.keys("left"); t.expect("tokyo › Devices"); t.keys("left"); self.assertIn("  ▸ Devices ›", t.expect("q quit")); t.keys("/", "p", "o", "r", "t", "s", "enter", "enter"); t.expect("What it listens on")
            t.keys("/", "w", "i", "r", "e", "enter", "enter"); t.expect("The new port"); t.keys("5", "1", "8", "2", "1", "enter"); ticks = t.expect("space tick")
            self.assertIn("  [ ] --no-firewall ", ticks); self.assertIn("  [ ] --no-snapshot ", ticks); self.assertIn("leave the provider's firewall to you", ticks)
            t.keys("down", " "); self.assertIn("  [x] --no-snapshot ", t.expect("space tick")); t.keys("enter"); t.expect("Move WireGuard?"); t.keys("y")
            self.assertIn("$ vpn-sync ports set tokyo wireguard 51821 --no-snapshot\n", t.expect("any key goes back"))
        finally: t.close()

    def test_a_limit_of_places_always_says_what_happens(self):
        """What happens when there are more is asked and sent each time, and removing the limit is an entry of its own."""
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.9")
        os.makedirs(self.home + "/Desktop/tokyo-203.0.113.9/WireGuard"); self.put(self.home + "/Desktop/tokyo-203.0.113.9/WireGuard/phone.conf", "")
        self.ssh([["vpn-usage", 0, "OK\n"], ["vpn-status", 0, "SNAPSHOT\t1\nPORT\topenvpn\ttcp\t443\nEND\n"]])
        t = Term(self)
        try:
            t.expect("q quit"); t.keys("enter"); t.expect("q quit"); t.keys("/", "d", "e", "v", "i", "enter", "enter"); t.expect("q quit"); t.keys("enter"); t.expect("q quit")
            t.keys("/", "p", "l", "a", "c", "e", "s", " ", "a", "t", "enter", "enter"); self.assertIn(" At most how many places, 1 to 20?\n", t.expect("esc leave it"))
            t.keys("3", "enter"); pick = t.expect("esc leave it"); self.assertIn("  ▸ alert \n", pick); self.assertIn("    pause\n", pick); self.assertNotIn("(as it is)", pick)
            t.keys("down", "enter"); self.assertIn("$ vpn-sync places tokyo phone 3 --action pause\n", t.expect("any key goes back"))
            self.assertIn("vpn-usage places phone 3 --action pause", " ".join(self.log("ssh")))
        finally: t.close()

    def test_history_has_what_was_typed_and_no_more(self):
        """A command that runs others inside itself is one line of the history: the one that was typed."""
        self.server("tokyo", region="ap-northeast-1")
        state = lambda s: {"instance": {"state": {"name": s}, "publicIpAddress": "203.0.113.1"}}
        self.aws({"get-instance": [state("running"), state("stopping"), state("stopped"), state("running")]})
        t = Term(self, args=("aws", "restart", "tokyo"), more={"VPNSYNC_POLL": "0"})
        try: t.expect("STATE=running")
        finally: t.close()
        self.assertEqual(len(self.log("aws")), 6)
        self.assertEqual([l.split(" ", 2)[2] for l in self.get(self.conf + "/history.log").splitlines()], ["vpn-sync aws restart tokyo"])

    def test_a_menu_that_is_no_servers_stays(self):
        self.server("tokyo")
        t = Term(self)
        try:
            t.expect("q quit"); t.keys("/", "l", "i", "g", "h", "t", "enter", "enter"); t.expect("Is a key saved?")
            t.keys("enter"); t.expect("any key goes back to the menu"); t.keys(" ")
            self.assertIn("The policy a key needs", t.expect("q quit"))
            t.keys("q")
        finally: t.close()

    def test_a_server_named_as_a_command_is_said(self):
        self.server("tokyo"); self.server("history")
        rc, out = self.run_cli("doctor", "history")
        self.assertIn("  !!  'history' is a command of vpn-sync now, so that is what vpn-sync history runs: vpn-sync server rename history NEW_NAME\n", out)
        self.assertNotIn("is a command", self.run_cli("doctor", "tokyo")[1])

    def test_a_name_is_never_run(self):
        """A file with a name no device or server has isn't in the menus: an entry's name is part of what it runs."""
        self.server("tokyo"); d = self.home + "/Desktop/tokyo-203.0.113.1"; os.makedirs(d + "/OpenVPN")
        self.put(self.conf + "/tokyo.last-ip", "203.0.113.1")
        for n in ("phone", "x;touch ${HOME}_ran;y", "$(touch ran)", "a b"): self.put(d + "/OpenVPN/%s.ovpn" % n, "")
        self.put(self.conf + "/bad;touch ran;.conf", "HOST=203.0.113.1\n")
        t = Term(self)
        try:
            s = t.expect("tokyo"); self.assertNotIn("touch", s)
            t.keys("enter"); t.expect("Devices"); t.keys("/", "d", "e", "v", "i", "enter", "enter"); s = t.expect("phone")
            self.assertNotIn("touch", s); self.assertNotIn("a b", s)
            t.keys("q")
        finally: t.close()
        self.assertEqual([n for n in os.listdir(self.home) + os.listdir(self.tmp.name) if "ran" in n], [])

    def test_a_server_that_was_removed_is_left(self):
        self.server("tokyo"); self.server("home", host="203.0.113.2")
        t = Term(self)
        try:
            t.expect("q quit"); t.keys("enter"); t.expect("VPN Sync › home"); t.keys("/", "e", "n", "t", "r", "y", "enter", "enter"); t.expect("Its entry on this Mac")
            t.keys("/", "r", "e", "m", "o", "v", "enter", "enter"); t.expect("Remove home from this Mac? The server itself stays as it is."); t.keys("y")
            self.assertIn("removed server home", t.expect("any key goes back")); t.keys(" ")
            first = t.expect("q quit"); self.assertIn(" Servers\n  ▸ tokyo ›", first); self.assertNotIn("home", first)
        finally: t.close()


class Taken(CLI_):
    """What the menus and the Mac app say to vpn-sync is said to it here, on a made-up server, and it takes each as one of its commands.
    (Whether a command does its work is what the other tests ask. This asks that neither says a thing the command line doesn't know.)"""
    REJECTED = r"usage: vpn-sync|unknown option|unknown command|unexpected|no server named|\(only --|is only for|needs a value"

    def taken(self, words, why, env=None):
        for f in os.listdir(self.conf):
            if f.endswith(".conf"): os.remove(os.path.join(self.conf, f))
        self.server("tokyo", region="ap-northeast-1"); self.server("osaka")
        self.aws({"get-instance": {"instance": {"state": {"name": "running"}, "publicIpAddress": "203.0.113.1", "isStaticIp": True}}})
        rc, out = self.run_cli(*words, more=dict(env or {}, VPNSYNC_ROUNDS="1"))
        m = re.search(r"(?m)^.*(%s).*$" % self.REJECTED, out)
        if m: self.refused.append("%s: vpn-sync %s\n      %s" % (why, " ".join(words), m.group(0)[:160]))

    def setUp(self):
        super().setUp(); self.refused = []

    def samples(self):
        f = os.path.join(self.home, "a file"); self.put(f, "x"); d = os.path.join(self.home, "a folder"); os.makedirs(d, exist_ok=True)
        return f, d

    def test_what_the_apps_controls_run(self):
        """tests/app-buttons.txt: the command lines the Mac app runs when its buttons, menus and sheets are pressed (tests/test_app_buttons.py
        presses them and holds the app to this list). The command takes each one."""
        names = {"Tokyo": "tokyo", "Frankfurt": "osaka", "Oregon": "osaka", "living-room-tv": "tv", "alex-iphone": "tv", "work-laptop": "tv"}
        day, ran = (datetime.date.today() + datetime.timedelta(days=30)).isoformat(), 0
        f, d = self.samples()
        with open(os.path.join(HERE, "app-buttons.txt"), encoding="utf-8") as listed: text = listed.read()
        for n, line in enumerate(text.split("\n"), 1):
            if not line.strip() or line.startswith("#"): continue
            steps, cmds = line.split("\t")[0], [c[7:] if c.startswith("menus: ") else c for c in line.split("\t")[1:] if re.match(r"(menus: )?(VPNSYNC_\w+=\S+ )*vpn-sync( |$)", c)]
            self.assertTrue(cmds or "\tonly the app: " in line, "line %d" % n)
            for cmd in cmds:
                # (what the app's settings put in the environment, what a file panel answered, the name of a temporary file)
                words = [a or b for a, b in re.findall(r'"([^"]*)"|(\S+)', cmd)]; env = dict(w.split("=", 1) for w in words[:words.index("vpn-sync")])
                words = [f if w in ("*", "{file}") else names.get(w, w).replace("{+30d}", day).replace("{folder}", d).replace("{home}", self.home) for w in words[words.index("vpn-sync") + 1:]]
                self.taken(words, "app-buttons.txt line %d (%s)" % (n, steps), env); ran += 1
        self.assertEqual(self.refused, [], "\n" + "\n".join(self.refused)); self.assertGreater(ran, 45)

    def test_every_entry_of_the_menus(self):
        """Each entry of vpn-sync tui, as the menus would run it: with nothing that can be left out, and with all of it."""
        f, d = self.samples()
        word = {"<ADDRESS>": "203.0.113.9", "<DAY>": "2027-01-31", "<DAYS>": "7", "<N>": "7", "<WIFI>": "Home", "<DEVICE>": "tv", "<FILE>": f, "<HOST>": "203.0.113.5", "<HOURS>": "1-5 07:00-22:00", "<ID>": "hysteria2",
                "<IP>": "203.0.113.9", "<NAME>": "mine", "<NAMES>": "tv9", "<NETWORK>": "192.168.1.0/24", "<WHO>": "tv", "<NEW>": "kyoto", "<OTHER_SERVER>": "osaka", "<PERSON>": "Alex", "<PORT>": "1194", "<TEXT>": "Desk", "<REGION>": "ap-northeast-1a", "<SIZE>": "nano_3_0",
                "<VPN>": "openvpn", "<ITEM>": "cn", "SERVER": "tokyo", "DEVICE": "tv", "[FROM-TO]": "20000-30000", "[N]": "5", "[DEVICE]": "guest-3", "[SERVER]": "tokyo", "<SERVER>": "tokyo", "[NAME_THERE]": "tv", "[PORT]": "1194", "[REASON]": "manual", "[SIZE]": "1GB",
                "[tcp|udp]": "udp", "[VPN]": "openvpn", "[DOMAIN]": "example.com"}
        value = {"SIZE": "1GB", "PORT": "1194", "NAME": "tv", "N": "3", "1-7": "1", "MBIT": "5", "FILE": f, "DIR": d, "HOST": "203.0.113.5", "SERVERS": "osaka", "SECONDS": "5",
                 "SERVER": "osaka", "IP": "10.0.0.5", "PORTS": "udp 9000", "REGION": "ap-northeast-1", "UNIT": "x.service", "URL": "https://example.com/x.sh", "USER": "ubuntu"}
        rc, out = self.run_cli("tui", "--plan"); self.assertEqual(rc, 0, out); ran = 0
        for line in out.splitlines():
            where, cmd = line.split("\t"); tokens = re.findall(r"\[[^\]]*\]|<[^>]*>|\S+", cmd)[1:]
            lines = set()
            for full in (False, True):
                words = []
                for t in tokens:
                    if t.startswith("[--"):
                        if not full: continue
                        o = t[1:-1].split(" ", 1); words.append(o[0])
                        if len(o) > 1: words.append(value[o[1]] if o[1] in value else o[1].split("|")[0])
                    elif t.startswith("["):
                        if full: words.append(word[t])
                    elif t in word: words.append(word[t])
                    elif t.startswith("<"): self.fail("a word the menus ask for that this test has no example of: %s (%s)" % (t, cmd))
                    else: words.append(t.split("|")[0] if "|" in t else t)
                lines.add(tuple(words))
            for words in sorted(lines): self.taken(list(words), where); ran += 1
        self.assertEqual(self.refused, [], "\n" + "\n".join(self.refused)); self.assertGreater(ran, 180)
        plan = [l.split("\t")[1] for l in out.splitlines()]
        for cmd in ("vpn-sync places SERVER DEVICE <N> --action alert|pause", "vpn-sync places SERVER DEVICE none", "vpn-sync person SERVER places <PERSON> <N> --action alert|pause", "vpn-sync person SERVER places <PERSON> none"):
            self.assertIn(cmd, plan)

    # A list of words in the app that begins like a command and isn't one by itself: why.
    NOT_BY_ITSELF = {
        '"update", "ssh-port", "rekey", "label", "person", "cap", "hours", "places", "networks", "split", "doctor", "history", "backups", "ddns", "ipv6", "cloud", "to-tv"': "the words an older vpn-sync doesn't know",
        '"ports", "fallback"': "compared with the first words of a step", '"ports", "set"': "compared with the first words of a step",
        '"ports", "open"': "compared with the first words of a command, for a shared firewall's question",
        '"server", "install"': "compared with the first words of a command, for a shared firewall's question",
        '"reality"': "a list of VPNs", '"status"': "the second word of update, after the server",
    }
    # One that goes on: what the app puts after it, at the least.
    GOES_ON = {
        '"server", "hostkey", "--port", info.port': ["--host", "203.0.113.5"], '"server", "hostkey", "--port", port': ["--host", "203.0.113.5"],
        'adding ? "--add" : "--remove", names.joined(separator: ",")': ["tokyo"], '"--ip", ip': ["tokyo"],
        '"addon", server, "hop", "hysteria2"': ["on", "20000-30000"], '"ssh-port", server': ["status"],
        '"sub", server': ["invite", "tv", "--auto", "away", "--trust", "Home"],
        '"person", s, "expire", name': ["2027-01-31"], '"expire", s, name': ["never"],
    }
    # What stands for a value the app works out.
    VALUES = {"way.rawValue": "linux", "entry": "tokyo", "way.entry": "tokyo", "holder(way)": "tokyo", "exit": "osaka", "s": "tokyo", "server": "tokyo", "srv": "tokyo", "a.server": "tokyo", "target.server": "tokyo", "old": "tokyo", "new": "kyoto", "device": "tv", "target.device": "tv",
              "other": "osaka", "to.at": "192.168.1.20:47800", "id": "hysteria2", "a.id": "hysteria2", "p.id": "xray", "kind": "ntfy", "lang": "en", "person": "Alex", 'person ?? "none"': "none", "String(p)": "2222",
              "String(hours)": "12", "String(watchInterval)": "5", "String(a.used)": "1400000000000", "String(Int64(a.allowanceBytes))": "2199023255552", "String(dns)": "1", "client": "tv", 'names.joined(separator: ",")': "tv9", "what": "status", "a.vpn": "openvpn",
              "a.action": "restart", "action": "on", "arg(ovpnPort)": "1194", "ovpnProto": "udp", "arg(wgPort)": "51821", "arg(realityPort)": "443", "fbProto": "udp", "arg(fbPort)": "1195",
              "arg(xhPort)": "8448", "siteTyped": "www.microsoft.com", "host": "www.apple.com", "curOVPNPort": "1194", "curOVPNProto": "udp", "curWGPort": "51820", "info.port": "22", "port": "22",
              "a.down": "20", "a.up": "5", "InternetHours(rules: rules).spec": "1-5 07:00-22:00", 'ServerText.clean(text) ?? ""': "Desk", "text": "Desk", 'days > 0 ? String(days) : "off"': "7",
              "name.trimmingCharacters(in: .whitespaces)": "Mine", "clean": "Back at 8", "c": "https://t.me/you", "ip": "203.0.113.9", "p.rawValue": "hetzner", "dns.rawValue": "duckdns", "provider.rawValue": "vultr", "prov.rawValue": "tencent", "r": "ap-singapore", "region": "ap-singapore", "plan": "bundle_starter_nmc_lin_med2_01"}

    def test_every_command_line_in_the_app(self):
        """Each list of words the Mac app's code hands to vpn-sync, with an example for what it works out."""
        f, d = self.samples(); app = os.path.join(HERE, "..", "app"); src = self.get(CLI)
        commands = set(re.search(r'^COMMANDS="([^"]*)"', src, re.M).group(1).split()) | {"--check", "--add", "--remove", "--ip"}
        seen, ran, alone, missing = set(), 0, set(), set()
        # (and what the app runs again after a question about a shared firewall, worked out in shared code)
        files = [os.path.join(app, n) for n in sorted(os.listdir(app)) if n.endswith(".swift") and n != "make-icon.swift"]
        for path in files + [os.path.join(HERE, "..", "shared", "SharedFirewall.swift")]:
            n = os.path.basename(path)
            text = MacApp.code(self.get(path))
            for m in re.finditer(r"\[([^\[\]\n]*)\]", text):
                body = m.group(1).strip()
                if not body or '":' in body or body in seen: continue
                parts, depth, quote, cur = [], 0, False, ""
                for c in body:
                    if c == '"': quote = not quote
                    if not quote and c in "(": depth += 1
                    if not quote and c in ")": depth -= 1
                    if c == "," and not quote and depth == 0: parts.append(cur.strip()); cur = ""
                    else: cur += c
                parts.append(cur.strip())
                lit = lambda e: re.fullmatch(r'"([^"]*)"', e)
                either = lambda e: re.fullmatch(r'[\w.]+ \? "([^"]+)" : "([^"]+)"', e)
                first = lit(parts[0]).group(1) if lit(parts[0]) else either(parts[0]).group(1) if either(parts[0]) else None
                called = re.search(r"(runCLI|cli)\($", text[max(0, m.start() - 10):m.start()])
                if first is None and not (called and parts == ["s"]): continue
                if first is not None and first not in commands: continue
                seen.add(body)
                if body in self.NOT_BY_ITSELF: alone.add(body); continue
                for pick in (1, 2):
                    words = []
                    for i, e in enumerate(parts):
                        if lit(e): words.append(lit(e).group(1))
                        elif either(e): words.append(either(e).group(pick))
                        elif e in ("file.path", "to.path", "tmp.path"): words.append(f)
                        elif e == "name":       # a server's after server and ports, a person's after person, else a device's
                            words.append("tokyo" if words[0] in ("server", "ports") else "Alex" if words[0] == "person" else "tv")
                        elif e in self.VALUES: words.append(self.VALUES[e])
                        else: missing.add("%s has [%s]: this test has no example for %s" % (n, body, e)); words = None; break
                    if words is None: break
                    words += self.GOES_ON.get(body, [])
                    self.taken(words, n); ran += 1
                    if not any(either(e) for e in parts): break
        self.assertEqual(self.refused, [], "\n" + "\n".join(self.refused))
        self.assertEqual(sorted(missing), [], "\n" + "\n".join(sorted(missing)))
        self.assertEqual(alone, set(self.NOT_BY_ITSELF), "not in the app any more")
        self.assertEqual(set(self.GOES_ON) - seen, set(), "not in the app any more")
        self.assertGreater(ran, 90)
        # and an option the app spells out is one the command line has
        options = set(re.findall(r"(?<![\w-])--[a-z][a-z-]+", "\n".join(l for l in src.split("\n")[1:600] if l.startswith("#"))))
        for n in sorted(os.listdir(app)):
            if n.endswith(".swift") and n != "make-icon.swift":
                # (not the lines that run another program: codesign, and open reopening the app after an update)
                own = "\n".join(l for l in MacApp.code(self.get(os.path.join(app, n))).split("\n") if '"/usr/bin/' not in l and "reopenOptions" not in l)
                for o in set(re.findall(r'"(--[a-z][a-z-]+)"', own)):
                    if o not in ("--probe", "--export", "--no-ssh", "--running", "--quit", "--token", "--nc"): self.assertIn(o, options, "%s says %s" % (n, o))


class MacApp(unittest.TestCase):
    """The Mac app next to the command line: what one can do, the other can, or it's written here why not."""
    # A command the app never runs under its own name: what it has in its place (a pattern in its sources), or None and why.
    OTHERWISE = {
        "guest-pass": (r"struct GuestPassSheet", "Guest Pass… in a device's … menu: its sheet runs the same steps, one command each (add, guest, expire, limit, label, sub invite)"),
        "idle": (r"func checkIdleServers", "Idle auto-stop in the All Servers Overview: the same rule and setting (idleStopHours); the command can also look by itself, with a timer"),
        "overview": (r"struct FleetSheet", "All Servers Overview… in the Tools menu: the same list, from the same snapshots"),
        "best": (r'String\(localized: "Best Server Now"\)', "Best Server Now in the overview; the same rule, ServerRank.rank"),
        "tui": (r"exec '.*' tui", "Tools → Open Menus in Terminal starts it"),
        "app": (r'Button\("Quit"\) \{ NSApp\.terminate\(nil\) \}', "it is the app: its Quit, and Open VPN Sync in the menu bar"),
        "web": (r"struct MenuBarPanel", "localhost web dashboard for Linux/terminal users; Mac users have the native app"),
        "prefs": (r'@AppStorage\("appearance"\)', "Settings → Appearance, the chart's Units, Group by Person, and Pin and Device Type on each device: the same saved choices"),
        "live": (r'\["watch"', "the Live view, from vpn-sync watch"),
        "events": (r"func post\(_ e: LiveEvent", "its notifications and the list of what happened, from the same stream"),
        "online": (r"struct MenuBarLabel", "the number in the menu bar"),
        "reach": (r"Prober\.run\(host:", "it sends the handshakes itself, every 5 minutes and from Ports → Check Now; the command borrows its program"),
        "traffic": (r"struct Sparkline", "the charts, from the same snapshots"),
        "show": (r"NSWorkspace\.shared\.(open|activateFileViewerSelecting)", "QR codes, links and Show in Finder on each device"),
        "limits": (r'\["usage", s, "--raw"\]', "Settings → Limits, from vpn-sync usage"),
    }
    # An option the app never passes: what it has in its place, or None and why.
    OPTIONS = {
        "--delete": (r"lightsail:DeleteInstance and lightsail:ReleaseStaticIp", "the Delete sheet names the permissions a Lightsail key lacks itself; the whole policy with them is the command's to print"),
        "--help": (r'runCLI\(\["help"\]', "Tools → Command Reference…"), "--version": (r"ServerTools\.version", "its own version, next to each server's"),
        "--cap": (r'"--down", a\.down, "--up", a\.up', "a device's settings → Speed cap (the Guest Pass sheet has no field for it: the command sets it in the same step)"),
        "--label": (r'\["label", server, device, ServerText\.clean', "the label field of the Guest Pass sheet"),
        "--limit": (r"UsageLimit\(daily: 0, monthly: Int64\(capGB\)", "the Guest Pass sheet's monthly cap, in GB"),
        "--no-reach": (r"struct FleetSheet", "the overview probes when it is opened and from Probe All: it has no switch for it"),
        "--no-allowance": (r"struct FleetSheet", "the app shows the allowance it has already read; it asks the providers on its own"),
        "--import": (r"func importOnThisMac", "a device's menu → Import … Profile on This Mac"),
        "--no-apps": (r'env\["VPNSYNC_NO_APPS"\]', "Settings → General"),
        "--no-snapshot": (r'env\["VPNSYNC_NO_SNAPSHOT"\]', "Settings → General"),
        "--url": (r"URLSession", "the app downloads a script itself and hands over the file"),
        "--once": (r'\["watch"', "the Live view"),
        "--open": (r"activateFileViewerSelecting|NSWorkspace\.shared\.open", "Show in Finder"),
        "--qr": (r"qrCodeGenerator", "the QR code of each device"),
        "--same-person": (r"ServerPrivacy\.command\(.*samePerson: samePerson\)", "Allow it between one person's devices, in Privacy & Protection (the words are shared/ServerPrivacy.swift's)"),
        "--auto": (r"AutoConnect\.arguments\(", "Connect Automatically… in a device's menu (the words are shared/AutoConnect.swift's)"), "--trust": (r"AutoConnect\.arguments\(", "Connect Automatically… → Add Wi-Fi"),
        "--copy": (r"NSPasteboard", "Copy on each link"),
        "--folder": (r"plan\.folder", "Settings → Backups"), "--keep": (r"plan\.keep", "Settings → Backups"),
        "--every": (r"plan\.every", "Settings → Backups"), "--skip": (r"plan\.skipped", "Settings → Backups"), "--include": (r"plan\.skipped", "Settings → Backups"),
        "--due": (r"plan\.due\(s\)", "it makes those that are due while it runs"),
        "--notify": (r"Notifier\.shared\.post", "Settings → General → Notifications"),
        "--install": (r'"server", "install", name', "Install… on a server's menu: the app adds the server first, then installs"),
        "--no-key": (r"includeAWS", "Include the Lightsail key, in the export"), "--to": (r'"VPN Sync servers\.vpnsync"', "the export goes to the Desktop"),
    }

    @staticmethod
    def code(text):
        """Swift without its comments: what only a comment says isn't something the app does."""
        return re.sub(r"(?m)(^|\s)//.*$", r"\1", text)

    @staticmethod
    def read(path):
        with open(path, encoding="utf-8") as f: return f.read()

    def setUp(self):
        app = os.path.join(HERE, "..", "app")
        self.app = "\n".join(self.code(self.read(os.path.join(app, n))) for n in sorted(os.listdir(app)) if n.endswith(".swift"))
        self.src = self.read(CLI); self.head = []
        for l in self.src.split("\n")[1:]:
            if not l.startswith("#"): break
            self.head.append(re.sub(r"^# ?", "", l))

    def check(self, names, runs, table):
        for n in names:
            if runs(n):
                self.assertNotIn(n, table, "the app has %s now: take it out of the list" % n); continue
            self.assertIn(n, table, "the app can't do '%s': give it a place there, or say here why it has none" % n)
            have, why = table[n]; self.assertTrue(why)
            if have: self.assertTrue(re.search(have, self.app), "what the app has in place of %s is gone: %s" % (n, have))
        self.assertEqual(sorted(set(table) - set(names)), [], "not the command line's any more")

    def test_every_command_is_in_the_app(self):
        commands = re.search(r'^COMMANDS="([^"]*)"', self.src, re.M).group(1).split()
        self.check([c for c in commands if c != "help"], lambda c: re.search(r'\["%s"[,\]]' % re.escape(c), self.app), self.OTHERWISE)

    def test_the_backups_passphrase_is_one_keychain_item(self):
        # (the app keeps it with the Keychain's own calls, the command with /usr/bin/security: the same service and account, so either reads the other's)
        cli, swift = self.read(CLI), self.read(os.path.join(HERE, "..", "app", "Backups.swift"))
        self.assertIn('KC_BACKUPS="vpn-sync-backups"', cli); self.assertIn('static let service = "vpn-sync-backups"', swift)
        self.assertIn('add-generic-password -U -s %s -a passphrase', cli); self.assertIn('find-generic-password -s "$KC_BACKUPS" -a passphrase', cli)
        self.assertIn('kSecAttrService as String: service, kSecAttrAccount as String: "passphrase"', swift)

    def test_the_pocket_id_sign_in_link_is_copied_as_a_secret(self):
        # (clipboard histories leave out what is marked so: the one-time link signs in whoever opens it, and the password is one)
        app, addons = self.read(os.path.join(HERE, "..", "app", "VPNSync.swift")), self.read(os.path.join(HERE, "..", "app", "Addons.swift"))
        secret = app[app.index("static func copySecret("):].split("\n    }\n")[0]
        self.assertIn('"org.nspasteboard.ConcealedType"', secret)
        self.assertIn("Outside.copySecret(p) } label: { LucideIcon(\"copy\", size: 12, label: String(localized: \"Copy the sign-in link\"))", addons)
        self.assertIn("Outside.copySecret(pw)", addons)

    def test_the_mac_reads_pocket_ids_name_without_making_a_sign_in_link(self):
        row = self.read(os.path.join(HERE, "..", "app", "DynamicDNSRow.swift"))
        self.assertIn('["addon", server, "domain", "pocketid"]', row); self.assertNotIn('"info", "pocketid"', row)

    def test_every_option_is_in_the_app(self):
        options = sorted(set(re.findall(r"(?<![\w-])--[a-z][a-z-]+", "\n".join(self.head))) - {"--hostkey-line"})
        self.check(options, lambda o: '"%s"' % o in self.app, self.OPTIONS)

    def test_what_the_app_adds_is_in_its_menus_and_runs_the_command(self):
        for words in ('["completion", "install"]', '["backups", "auto", on ? "on" : "off"]', '["aws", "static-ip", a.server, "--dry-run"]', '["--no-profiles"]',
                      '["doctor"]', '["history", "200"]', '["update", s, "apply", "all"]', '["check", "--now"]', '["ports", "open", s]',
                      '["sub", target.server, "push", target.device, other]', '["--hours", String(hours)]', '["aws", "console", s]', '["--no-firewall"]'):
            self.assertTrue(words in self.app, words)
        tools = self.read(os.path.join(HERE, "..", "app", "Tools.swift"))
        for item in ("Check Setup…", "Sync All Servers", "Check All Servers", "Command History…", "Open Menus in Terminal", "Command Reference…", "Set Up Tab Completion for zsh"): self.assertTrue('"%s"' % item in tools, item)

@unittest.skipUnless(LINUX, "what only Linux does")
class Linux(CLI_):
    """What the command does on Linux where a Mac does something else: where secrets and settings are kept, the hourly backups,
    what is about the Mac's own apps, the clipboard, notifications, dates. (Everything else is the tests of the other classes.)"""
    AWS_ID, AWS_SECRET = "AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
    DOCTOR = {"VPNSYNC_NO_LATEST": "1"}
    PW, folder = Backup.PW, Backup.folder

    def path_without(self, *names):
        """A PATH of the stand-ins and the system's programs, but for these."""
        d = tempfile.mkdtemp(dir=self.tmp.name, prefix="path-without-")
        for src in (FAKE, "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"):
            if not os.path.isdir(src): continue
            for n in os.listdir(src):
                p = os.path.join(src, n)
                if n in names or os.path.lexists(os.path.join(d, n)) or os.path.isdir(p) or not os.access(p, os.X_OK): continue
                os.symlink(p, os.path.join(d, n))
        return d

    def aws_set(self, **more):
        return self.run_cli("aws", "set", stdin="%s\n%s\n" % (self.AWS_ID, self.AWS_SECRET), more=more)

    def mode(self, path): return os.stat(path).st_mode & 0o777

    def test_secrets_are_in_the_keyring_when_secret_tool_answers(self):
        rc, out = self.aws_set(); self.assertEqual(rc, 0, out); self.assertIn("saved Lightsail access key %s to the keyring" % self.AWS_ID, out)
        self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-lightsail"), self.AWS_SECRET); self.assertEqual(self.get(self.fake + "/keychain-vpn-sync-lightsail.account"), self.AWS_ID)
        self.assertFalse(os.path.exists(self.conf + "/secrets"))
        log = "\n".join(self.log("secret-tool")); self.assertNotIn(self.AWS_SECRET, log)           # (on stdin: never in the arguments)
        self.assertIn("store --label=VPN Sync Lightsail access service vpn-sync-lightsail account " + self.AWS_ID, log)
        rc, out = self.run_cli("aws", "status"); self.assertEqual(rc, 0, out); self.assertEqual(out.splitlines()[:2], ["KEY=" + self.AWS_ID, "STORE=secret-tool"])
        rc, out = self.run_cli("doctor", more=self.DOCTOR); self.assertIn("  ok  secrets are kept in the desktop's keyring (secret-tool) (recorded in %s/secret-store;" % self.conf, out); self.assertIn("  ok  an AWS key, for Lightsail\n", out)
        rc, out = self.run_cli("aws", "remove"); self.assertEqual(rc, 0, out); self.assertIn("removed the Lightsail key from the keyring", out)
        self.assertFalse(os.path.exists(self.fake + "/keychain-vpn-sync-lightsail")); self.assertIn("KEY=none", self.run_cli("aws", "status")[1])
        rc, out = self.run_cli("aws", "remove"); self.assertEqual((rc, out), (0, "no Lightsail key saved\n"))

    def test_secrets_are_files_when_secret_tool_does_not_answer(self):
        self.put(self.fake + "/secret-tool.down", "")
        rc, out = self.aws_set(); self.assertEqual(rc, 0, out); self.assertIn("saved Lightsail access key %s to the secrets folder" % self.AWS_ID, out)
        f, d = self.conf + "/secrets/vpn-sync-lightsail", self.conf + "/secrets"
        self.assertEqual(self.get(f), self.AWS_ID + "\n" + self.AWS_SECRET + "\n"); self.assertEqual((self.mode(f), self.mode(d)), (0o600, 0o700))
        self.assertEqual(os.listdir(d), ["vpn-sync-lightsail"]); self.assertEqual([l for l in self.log("secret-tool") if "store" in l or self.AWS_SECRET in l], [])
        self.assertEqual(self.run_cli("aws", "status")[1].splitlines()[:2], ["KEY=" + self.AWS_ID, "STORE=file"])
        rc, out = self.run_cli("doctor", more=self.DOCTOR); self.assertIn("  ok  secrets are kept in files under %s, as protected as an SSH key (recorded in " % d, out)
        self.assertEqual(self.get(self.conf + "/secret-store"), "file\n"); self.assertIn("  ok  an AWS key, for Lightsail\n", out)
        self.assertEqual(self.aws_set()[0], 0); self.assertEqual(os.listdir(d), ["vpn-sync-lightsail"])                # (replaced, not added)
        rc, out = self.run_cli("aws", "remove"); self.assertEqual(rc, 0, out); self.assertIn("removed the Lightsail key from the secrets folder", out); self.assertEqual(os.listdir(d), [])
        rc, out = self.run_cli("aws", "set", stdin="%s\nshort\n" % self.AWS_ID); self.assertEqual(rc, 1); self.assertEqual(os.listdir(d), [])

    def test_secrets_are_files_when_asked_and_when_secret_tool_is_not_installed(self):
        self.assertEqual(self.aws_set(VPNSYNC_SECRET_STORE="file")[0], 0)
        self.assertEqual(self.log("secret-tool"), []); self.assertTrue(os.path.exists(self.conf + "/secrets/vpn-sync-lightsail")); self.assertFalse(os.path.exists(self.fake + "/keychain-vpn-sync-lightsail"))
        os.remove(self.conf + "/secrets/vpn-sync-lightsail"); path = self.path_without("secret-tool")
        self.assertFalse(os.path.exists(path + "/secret-tool")); self.assertTrue(os.path.exists(path + "/ssh"))
        rc, out = self.aws_set(PATH=path); self.assertEqual(rc, 0, out); self.assertIn("to the secrets folder", out); self.assertEqual(self.log("secret-tool"), [])
        rc, out = self.run_cli("doctor", more=dict(self.DOCTOR, PATH=path)); self.assertIn("  ok  secrets are kept in files under ", out); self.assertNotIn("secret-tool is installed", out)

    LOCKED = ("vpn-sync: the keyring doesn't answer (it is locked, or there is no desktop session here): unlock it and run this again, "
              "or keep secrets in files from now on: VPNSYNC_SECRET_STORE=file vpn-sync …\n")

    def test_the_store_the_first_secret_went_to_is_kept(self):
        """the first secret saved records where; a recorded keyring that doesn't answer stops a command that needs a secret
        with one line, and never sends it to the files; VPNSYNC_SECRET_STORE records another"""
        rec = self.conf + "/secret-store"
        self.assertEqual(self.run_cli("server", "list")[0], 0); self.assertFalse(os.path.exists(rec))
        rc, out = self.aws_set(); self.assertEqual(rc, 0, out); self.assertEqual((self.get(rec), self.mode(rec)), ("secret-tool\n", 0o600))
        self.put(self.fake + "/secret-tool.down", "")
        rc, out = self.run_cli("cloud", "token", "status"); self.assertEqual((rc, out), (1, self.LOCKED))
        rc, out = self.run_cli("cloud", "token", "set", "hetzner", stdin=TOKENS["hetzner"] + "\n"); self.assertEqual((rc, out), (1, self.LOCKED))
        self.assertFalse(os.path.exists(self.conf + "/secrets"))
        # (from inside the $(…) of a $(…): the command ends there, with nothing more said)
        self.server("tokyo", extra="PROVIDER=hetzner\nPROVIDER_ID=42\n"); self.put(self.fake + "/keychain-vpn-sync-hetzner", TOKENS["hetzner"])
        rc, out = self.run_cli("cloud", "ip", "tokyo"); self.assertEqual((rc, out), (1, self.LOCKED)); self.assertEqual(self.log("cloud"), [])
        rc, out = self.run_cli("doctor", more=self.DOCTOR)
        self.assertIn("  !!  secrets are kept in the desktop's keyring (secret-tool; recorded in %s), and it doesn't answer: unlock it" % rec, out); self.assertNotIn("AWS key", out)
        self.assertEqual(self.run_cli("server", "list")[0], 0)                  # (what needs no secret works)
        # another, asked for: recorded from then on
        rc, out = self.aws_set(VPNSYNC_SECRET_STORE="file"); self.assertEqual(rc, 0, out); self.assertIn("to the secrets folder", out); self.assertEqual(self.get(rec), "file\n")
        os.remove(self.fake + "/secret-tool.down")
        self.assertEqual(self.run_cli("aws", "status")[1].splitlines()[:2], ["KEY=" + self.AWS_ID, "STORE=file"])
        rc, out = self.run_cli("doctor", more=self.DOCTOR); self.assertIn("  ok  secrets are kept in files under %s/secrets, as protected as an SSH key (recorded in %s;" % (self.conf, rec), out)
        self.assertEqual(self.run_cli("aws", "status", more={"VPNSYNC_SECRET_STORE": "keyring"})[0], 1)
        # none recorded (as before 1.7.0): the keyring when it answers, then the files
        os.remove(rec); os.remove(self.fake + "/keychain-vpn-sync-hetzner")
        self.put(self.fake + "/keychain-vpn-sync-vultr", TOKENS["vultr"])
        self.assertEqual(self.run_cli("cloud", "token", "status")[1].splitlines(), ["TOKEN\tlightsail\tsaved", "TOKEN\thetzner\tnone", "TOKEN\tdigitalocean\tnone", "TOKEN\tvultr\tsaved", "TOKEN\ttencent\tnone",
                                                                                  "TOKEN\talibaba\tnone", "TOKEN\thuawei\tnone", "STORE\tsecret-tool"])
        self.put(self.fake + "/secret-tool.down", "")
        self.assertEqual(self.run_cli("cloud", "token", "status")[1].splitlines(), ["TOKEN\tlightsail\tsaved", "TOKEN\thetzner\tnone", "TOKEN\tdigitalocean\tnone", "TOKEN\tvultr\tnone", "TOKEN\ttencent\tnone", "TOKEN\talibaba\tnone", "TOKEN\thuawei\tnone", "STORE\tfile"])
        rc, out = self.run_cli("doctor", more=self.DOCTOR); self.assertIn("  --  secret-tool is installed but doesn't answer (no desktop session, or a locked keyring), so one saved now goes to files\n", out)
        self.assertFalse(os.path.exists(rec))

    def test_the_backups_passphrase_is_a_file_too(self):
        more = {"VPNSYNC_SECRET_STORE": "file"}; d = self.conf + "/secrets"
        self.assertIn("No passphrase in the secrets folder yet", self.run_cli("backups", more=more)[1])
        rc, out = self.run_cli("backups", "passphrase", stdin="a long passphrase here\na long passphrase here\n", more=more); self.assertEqual(rc, 0, out)
        self.assertIn("is in the secrets folder (%s)" % d, out); self.assertEqual(self.get(d + "/vpn-sync-backups"), "passphrase\na long passphrase here\n"); self.assertEqual(self.mode(d + "/vpn-sync-backups"), 0o600)
        self.assertIn("Their passphrase is in the secrets folder", self.run_cli("backups", more=more)[1])
        rc, out = self.run_cli("backups", "passphrase", stdin="a\nb\n", more=more); self.assertEqual(self.get(d + "/vpn-sync-backups"), "passphrase\na long passphrase here\n")

    def test_preferences_are_a_file(self):
        f = self.conf + "/prefs"
        rc, out = self.run_cli("prefs"); self.assertEqual(rc, 0, out)
        self.assertEqual(out, "Language     this system's (English)\nAppearance   auto\nUnits        MB/s\nGrouped      no\nPinned       none\n"
                              "Warns        at 80% of a limit\nNotifies     on; about limits: on\nMenu bar     limits on\nLive         on\n"
                              "Device types worked out from each device's name and VPN app\n(kept in " + f + ")\n")
        self.assertFalse(os.path.exists(f)); self.assertIn("(Chinese)", self.run_cli("prefs", more={"LANG": "zh_CN.UTF-8"})[1])
        for a in (("language", "zh"), ("appearance", "dark"), ("units", "bits"), ("group", "on"), ("pin", "tokyo", "tv"), ("pin", "tokyo", "phone"), ("pin", "tokyo", "tv"),
                  ("kind", "tokyo", "tv", "appletv"), ("kind", "tokyo", "phone", "android"), ("warn", "off"), ("notify", "off")):
            if a[0] == "pin" or a[0] == "kind": self.server("tokyo")
            rc, out = self.run_cli("prefs", *a); self.assertEqual(rc, 0, out)
        self.assertEqual(self.mode(f), 0o600)
        saved = dict(l.split("=", 1) for l in self.get(f).splitlines()); self.assertEqual(sorted(saved), ["AppleLanguages", "appearance", "deviceKinds", "groupByPerson", "notify", "pinned", "rateUnit", "usageWarnAt"])
        self.assertEqual((saved["AppleLanguages"], saved["appearance"], saved["rateUnit"], saved["groupByPerson"], saved["notify"], saved["usageWarnAt"]), ("zh-Hans", "dark", "bits", "1", "0", "0"))
        self.assertEqual(saved["pinned"], "tokyo/phone\\ntokyo/tv"); self.assertEqual(sorted(saved["deviceKinds"].split("\\n")), ['    "tokyo/phone" = androidPhone;', '    "tokyo/tv" = appleTV;'])
        rc, out = self.run_cli("prefs")
        for line in ("Language     Chinese\n", "Appearance   dark\n", "Units        Mbit/s\n", "Grouped      by person\n", "Pinned       tokyo/phone tokyo/tv\n", "Warns        only when a limit is reached\n",
                     "Notifies     off; about limits: on\n", "Device type  tokyo/phone: Android phone\n", "Device type  tokyo/tv: Apple TV\n"): self.assertIn(line, out)
        for a in (("language", "system"), ("appearance", "auto"), ("units", "bytes"), ("group", "off"), ("pin", "tokyo", "tv", "off"), ("kind", "tokyo", "tv", "auto"), ("kind", "tokyo", "phone", "auto"), ("pin", "tokyo", "phone", "off")):
            rc, out = self.run_cli("prefs", *a); self.assertEqual(rc, 0, out)
        saved = dict(l.split("=", 1) for l in self.get(f).splitlines()); self.assertEqual(saved, {"appearance": "auto", "rateUnit": "bytes", "groupByPerson": "0", "notify": "0", "usageWarnAt": "0"})
        self.assertEqual(self.run_cli("prefs", "language", "fr")[0], 1)

    def test_a_server_renamed_takes_its_pins_along(self):
        self.server("tokyo"); self.run_cli("prefs", "pin", "tokyo", "tv"); self.run_cli("prefs", "kind", "tokyo", "tv", "appletv")
        rc, out = self.run_cli("server", "rename", "tokyo", "osaka"); self.assertEqual(rc, 0, out)
        saved = dict(l.split("=", 1) for l in self.get(self.conf + "/prefs").splitlines()); self.assertEqual(saved["pinned"], "osaka/tv"); self.assertEqual(saved["deviceKinds"], '    "osaka/tv" = appleTV;')

    def test_backups_by_itself_is_a_systemd_timer(self):
        self.server("tokyo"); d = self.folder(); unit = self.home + "/.config/systemd/user/vpn-sync-backups"
        for ready, why in ((lambda: None, "no folder for backups yet"), (lambda: self.run_cli("backups", "set", "--folder", d), "say how often first"),
                           (lambda: self.run_cli("backups", "set", "--every", "week"), "no passphrase in the keyring or the secrets folder yet")):
            ready(); rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 1, out); self.assertIn(why, out); self.assertFalse(os.path.exists(unit + ".timer"))
        self.assertEqual(self.log("systemctl"), []); self.assertEqual(self.run_cli("backups", "auto", "status"), (0, "off\n"))
        self.put(self.fake + "/keychain-vpn-sync-backups", self.PW)
        rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 0, out); self.assertIn("on: every hour", out); self.assertIn("loginctl enable-linger", out)
        service, timer = self.get(unit + ".service"), self.get(unit + ".timer")
        self.assertIn('ExecStart="%s" backups now --due\n' % os.path.realpath(CLI), service); self.assertIn("Type=oneshot\n", service); self.assertIn("StandardOutput=append:%s/backups.log\n" % self.conf, service)
        self.assertNotIn("Environment=", service); self.assertIn("OnUnitActiveSec=1h\n", timer); self.assertIn("WantedBy=timers.target\n", timer)
        self.assertEqual(self.log("systemctl"), ["--user show-environment", "--user daemon-reload", "--user enable --now vpn-sync-backups.timer"])
        self.assertIn("by a systemd timer", self.run_cli("backups")[1]); self.assertIn("on:", self.run_cli("backups", "auto", "status")[1])
        n = len(self.log("systemctl")); rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 0, out); self.assertIn("on already", out)
        self.assertNotIn("enable", " ".join(self.log("systemctl")[n:]))
        rc, out = self.run_cli("backups", "auto", "off"); self.assertEqual(rc, 0, out); self.assertEqual([os.path.exists(unit + e) for e in (".timer", ".service")], [False, False])
        self.assertIn("--user disable --now vpn-sync-backups.timer", self.log("systemctl")); self.assertEqual(self.run_cli("backups", "auto", "status"), (0, "off\n"))
        self.assertEqual(os.listdir(self.home + "/.config/systemd/user"), [])                  # (what it added, it took away)
        rc, out = self.run_cli("backups", "auto", "on", more={"VPN_SYNC_CONFIG_DIR": self.conf}); self.assertEqual(rc, 0, out)
        self.assertIn('Environment="VPN_SYNC_CONFIG_DIR=%s"\n' % self.conf, self.get(unit + ".service"))

    def test_idle_auto_stop_by_itself_is_a_systemd_timer(self):
        self.server("tokyo"); unit = self.home + "/.config/systemd/user/vpn-sync-idle"
        rc, out = self.run_cli("idle", "auto", "on"); self.assertEqual(rc, 1, out); self.assertIn("choose the hours first", out); self.assertEqual(self.log("systemctl"), [])
        self.run_cli("idle", "set", "4"); rc, out = self.run_cli("idle", "auto", "on"); self.assertEqual(rc, 0, out); self.assertIn("looked at every 5 minutes", out)
        service, timer = self.get(unit + ".service"), self.get(unit + ".timer")
        self.assertIn('ExecStart="%s" idle check\n' % os.path.realpath(CLI), service); self.assertIn("StandardOutput=append:%s/idle.log\n" % self.conf, service); self.assertIn("OnUnitActiveSec=5min\n", timer)
        self.assertEqual(self.log("systemctl"), ["--user show-environment", "--user daemon-reload", "--user enable --now vpn-sync-idle.timer"])
        self.assertIn("on:", self.run_cli("idle", "auto", "status")[1]); n = len(self.log("systemctl")); rc, out = self.run_cli("idle", "auto", "on"); self.assertEqual(rc, 0, out); self.assertNotIn("enable", " ".join(self.log("systemctl")[n:]))
        rc, out = self.run_cli("idle", "auto", "off"); self.assertEqual(rc, 0, out); self.assertEqual([os.path.exists(unit + e) for e in (".timer", ".service")], [False, False])
        self.assertIn("--user disable --now vpn-sync-idle.timer", self.log("systemctl")); self.put(self.fake + "/systemd.down", "")
        rc, out = self.run_cli("idle", "auto", "on"); self.assertEqual(rc, 1, out); self.assertIn("*/5 * * * * %s idle check >> %s/idle.log 2>&1\n" % (os.path.realpath(CLI), self.conf.replace(" ", "\\ ")), out)

    def test_without_a_user_manager_it_says_the_crontab_line(self):
        self.server("tokyo"); d = self.folder(); self.run_cli("backups", "set", "--folder", d, "--every", "day"); self.put(self.fake + "/keychain-vpn-sync-backups", self.PW)
        self.put(self.fake + "/systemd.down", "")
        rc, out = self.run_cli("backups", "auto", "on"); self.assertEqual(rc, 1, out)
        self.assertIn("systemd's user manager doesn't answer here", out); self.assertIn("nothing was installed", out)
        self.assertIn("17 * * * * %s backups now --due >> %s/backups.log 2>&1\n" % (os.path.realpath(CLI), self.conf.replace(" ", "\\ ")), out)
        self.assertFalse(os.path.exists(self.home + "/.config/systemd")); self.assertEqual(self.run_cli("backups", "auto", "status"), (0, "off\n"))
        self.assertEqual(self.run_cli("backups", "auto", "off")[0], 0)                          # (off is no error, with nothing there)
        out = self.run_cli("backups", "auto", "on", more={"PATH": self.path_without("systemctl")}); self.assertEqual(out[0], 1); self.assertIn("nothing was installed", out[1])

    def test_what_is_about_the_mac_apps_says_so(self):
        self.server("tokyo")
        for args in (("iphone",), ("iphone", "tokyo", "--no-key"), ("app",), ("app", "open"), ("reach",), ("reach", "tokyo"), ("reach", "tokyo", "--interval", "60", "--notify")):
            rc, out = self.run_cli(*args, split=True)[:2]; self.assertEqual(rc, 1, args); self.assertEqual(self.run_cli(*args)[1].count("that needs the Mac app"), 1, args)
        self.assertEqual(self.run_cli("app", "quit")[1], "vpn-sync: app: that needs the Mac app\n")
        self.assertEqual(self.log("ssh"), []); self.assertEqual(self.run_cli("app", "close")[0], 1)
        rc, out = self.run_cli("help"); self.assertEqual(rc, 0, out); self.assertIn("On Linux (bash 3.2 or newer", out)

    def test_show_on_linux(self):
        self.server("tokyo"); self.put(self.conf + "/tokyo.last-ip", "203.0.113.1"); d = self.home + "/Desktop/tokyo-203.0.113.1"
        for f, text in (("OpenVPN/phone.ovpn", "client\n"), ("WireGuard/phone.conf", "[Interface]\n"), ("WireGuard/phone-wireguard-qr.png", "png"), ("Reality/phone.txt", "vless://one\n")):
            os.makedirs(os.path.dirname(d + "/" + f), exist_ok=True); self.put(d + "/" + f, text)
        self.run_cli("show", "tokyo", "phone", "--qr", "wireguard"); self.assertEqual(self.log("open"), [d + "/WireGuard/phone-wireguard-qr.png"])      # (xdg-open)
        os.remove(self.fake + "/open.log"); self.assertEqual(self.run_cli("show", "tokyo", "phone", "--open"), (0, "opened %s\n" % d)); self.assertEqual(self.log("open"), [d])
        self.assertEqual(self.run_cli("show", "tokyo", "phone", "--copy", "wireguard"), (0, "copied phone's wireguard profile\n")); self.assertEqual(self.get(self.fake + "/clip"), "[Interface]\n")
        self.assertEqual(self.run_cli("show", "tokyo", "phone", "--copy", "reality")[0], 0); self.assertEqual(self.get(self.fake + "/clip"), "vless://one\n")
        os.remove(self.fake + "/clip"); self.assertEqual(self.run_cli("show", "tokyo", "phone", "--copy", "wireguard", more={"WAYLAND_DISPLAY": "wayland-0"})[0], 0)
        self.assertEqual(self.get(self.fake + "/clip.wl"), "[Interface]\n"); self.assertFalse(os.path.exists(self.fake + "/clip"))                       # (wl-copy, on Wayland)
        rc, out = self.run_cli("show", "tokyo", "phone", "--copy", "wireguard", more={"PATH": self.path_without("xclip", "xsel", "wl-copy")})
        self.assertEqual(rc, 1); self.assertIn("couldn't copy it (no wl-copy, xclip or xsel here)", out)
        rc, out = self.run_cli("show", "tokyo", "phone", "--open", more={"PATH": self.path_without("xdg-open")}); self.assertEqual(rc, 1); self.assertIn("no xdg-open here", out)
        # the apps that import a profile are the Mac's: it says where the file is, to import by hand, and no program is opened
        os.remove(self.fake + "/open.log")
        self.assertEqual(self.run_cli("show", "tokyo", "phone", "--import", "wireguard"), (0, "phone's wireguard profile: %s/WireGuard/phone.conf\n(import it by hand in your VPN program: the Mac apps that take it in aren't here)\n" % d))
        self.assertFalse(os.path.exists(self.fake + "/open.log")); self.assertEqual(self.run_cli("show", "tokyo", "phone", "--import", "reality")[0], 1)

    def test_a_notification_is_notify_send(self):
        self.server("tokyo")
        one = lambda *lines: "SNAPSHOT\t1000\nSERVICE\topenvpn\tactive\t5\n" + "".join(l + "\n" for l in lines) + "END\n"
        wg = "WG\tphone\t203.0.113.77\t10.7.0.2\t1\t1\t950\t40000"
        self.ssh([["vpn-status --watch 5", 0, one() + one(wg, "LABEL\tphone\tMum\x1b[2J") + one()]])
        rc, out = self.run_cli("events", "tokyo", "--notify"); self.assertEqual(rc, 1, out)
        notes = [l.split("\t") for l in self.log("notify-send")]; self.assertEqual(notes[0], ["--", "VPN Sync: tokyo", "phone [Mum[2J] connected (WireGuard, from 203.0.113.77)", ""])
        self.assertEqual(len(notes), 2, notes); os.remove(self.fake + "/notify-send.log"); self.run_cli("events", "tokyo"); self.assertEqual(self.log("notify-send"), [])
        rc, out = self.run_cli("events", "tokyo", "--notify", more={"PATH": self.path_without("notify-send")}); self.assertEqual(rc, 1, out); self.assertEqual(self.log("notify-send"), [])   # (none here: no notification, no error)

    def test_dates_and_sizes(self):
        h = self.conf + "/history.log"
        self.put(h, "2026-12-01T10:00:00Z start vpn-sync usage tokyo\n2026-12-01T22:30:15Z start vpn-sync doctor (background)\ngarbage start vpn-sync x\n")
        self.assertEqual(self.run_cli("history", more={"TZ": "Asia/Shanghai"}), (0, "2026-12-01 18:00  vpn-sync usage tokyo\ngarbage  vpn-sync x\n"))
        self.assertEqual(self.run_cli("history", "--all", more={"TZ": "America/Santiago"})[1].splitlines()[:2], ["2026-12-01 07:00  vpn-sync usage tokyo", "2026-12-01 19:30  vpn-sync doctor (background)"])
        self.assertEqual(self.run_cli("history", "--all", more={"TZ": "UTC"})[1].splitlines()[2], "garbage  vpn-sync x")                              # (what isn't a time is shown as it is)
        # a history over 2 MB is cut to its last megabyte by the next command typed in a terminal
        self.put(h, "".join("2026-12-01T10:00:00Z start vpn-sync line %06d %s\n" % (i, "x" * 60) for i in range(26000))); self.assertGreater(os.path.getsize(h), 2000000)
        pid, fd = pty.fork()
        if pid == 0:
            os.chdir(self.home); os.execve("/bin/bash", ["/bin/bash", CLI, "status", "nobody"], {"PATH": FAKE + ":/usr/bin:/bin", "HOME": self.home, "FAKE": self.fake, "VPNSYNC_NO_MUX": "1"})
        while True:
            try:
                if not os.read(fd, 4096): break
            except OSError: break
        os.waitpid(pid, 0); self.assertLess(os.path.getsize(h), 1100000); self.assertTrue(self.get(h).rstrip().endswith("vpn-sync status nobody"))

    def test_doctor_is_about_this_computer(self):
        self.server("tokyo"); self.ssh([["", 0, ""]])
        rc, out = self.run_cli("doctor", more=self.DOCTOR); self.assertEqual(out.splitlines()[0], "This computer", out)
        for line in ("  ok  python3\n", "  ok  secrets are kept in the desktop's keyring when it answers, else in files under %s/secrets (the first one saved decides, from then on)\n" % self.conf): self.assertIn(line, out)
        self.assertIn("the server tools it uploads aren't in", out); self.assertIn("./install-linux.sh", out); self.assertNotIn("Mac", out.split("tokyo\n")[0].replace("the Mac app", ""))
        self.assertEqual([x["name"] for x in self.json_of("doctor", "tokyo", more=self.DOCTOR, rc=1)["sections"]][0], "This computer")
        os.makedirs(self.home + "/.local/share/vpn-sync/server/lib"); self.put(self.home + "/.local/share/vpn-sync/server/lib/VERSION", "1.7.0\n")
        rc, out = self.run_cli("doctor", more=self.DOCTOR); self.assertIn("  ok  vpn-sync %s, with server tools 1.7.0\n" % MINE, out)
        rc, out = self.run_cli("doctor", more=dict(self.DOCTOR, PATH=self.path_without("curl"))); self.assertIn("curl is missing: apt install curl, or dnf install curl", out)
        self.assertFalse(os.path.exists(self.conf + "/secrets"))


class SendToTV(CLI_):
    """vpn-sync to-tv, to a stand-in for the TV app (multiplatform/…/tv, whose own tests open a message made like the command's)."""
    CODE = "7K2M9QXA4TBE"

    def seal(self, magic, data, code=CODE):
        salt = os.urandom(16); k = hashlib.pbkdf2_hmac("sha256", code.encode(), salt, 200000, 64)
        o = subprocess.run(["openssl", "enc", "-e", "-aes-256-ctr", "-pbkdf2", "-md", "sha256", "-pass", "pass:" + k[:32].hex()], input=data, stdout=subprocess.PIPE, check=True).stdout
        return magic + salt + o + hmac.new(k[32:], magic + salt + o, hashlib.sha256).digest()

    def opened(self, magic, m):
        self.assertTrue(m.startswith(magic)); b, tag, n = m[:-32], m[-32:], len(magic); k = hashlib.pbkdf2_hmac("sha256", self.CODE.encode(), b[n:n + 16], 200000, 64)
        if not hmac.compare_digest(hmac.new(k[32:], b, hashlib.sha256).digest(), tag): return None
        return subprocess.run(["openssl", "enc", "-d", "-aes-256-ctr", "-pbkdf2", "-md", "sha256", "-pass", "pass:" + k[:32].hex()], input=b[n + 16:], stdout=subprocess.PIPE, check=True).stdout

    def tv(self, answer="ok", reply=None):
        got, test = [], self
        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a): pass
            def do_POST(self):
                m = self.rfile.read(int(self.headers["Content-Length"])); d = test.opened(b"VPNSYNC-TV 1\n", m); got.append((self.path, m, d and json.loads(d)))
                out = b"" if d is None else reply(m) if reply else test.seal(b"VPNSYNC-TV-REPLY 1\n", (hashlib.sha256(m).hexdigest() + " " + answer).encode())
                self.send_response(403 if d is None else 200); self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)
        s = http.server.HTTPServer(("127.0.0.1", 0), H); threading.Thread(target=s.serve_forever, daemon=True).start(); self.addCleanup(s.server_close); self.addCleanup(s.shutdown)
        return "127.0.0.1:%d" % s.server_port, got

    def setUp(self):
        super().setUp(); self.server("tokyo"); self.ssh(self.profiles({"tv": "[Interface]\nPrivateKey = SECRETKEY\n"}, one=True))

    def test_it_gets_there(self):
        at, got = self.tv(); rc, out = self.run_cli("to-tv", "tokyo", "tv", at, stdin="7k2m-9qxa-4tbe\n")
        self.assertEqual(rc, 0, out); self.assertIn("tv is on the TV now", out)
        path, m, d = got[0]; self.assertEqual((path, d), ("/vpnsync-tv", {"server": "tokyo", "device": "tv", "conf": "[Interface]\nPrivateKey = SECRETKEY\n"}))
        self.assertNotIn(b"SECRETKEY", m); self.assertNotIn("SECRETKEY", out); self.assertEqual(os.listdir(self.home + "/tmp"), [])
        # the address over stdin too, as it's typed
        rc, out = self.run_cli("to-tv", "tokyo", "tv", stdin="%s\n7K2M 9QXA 4TBE\n" % at); self.assertEqual(rc, 0, out); self.assertEqual(len(got), 2)

    def test_what_the_tv_says(self):
        at, got = self.tv(); rc, out = self.run_cli("to-tv", "tokyo", "tv", at, stdin="AAAA-AAAA-AAAA\n"); self.assertNotEqual(rc, 0); self.assertIn("isn't the code on the TV", out)
        at, _ = self.tv(answer="NotKept"); rc, out = self.run_cli("to-tv", "tokyo", "tv", at, stdin=self.CODE); self.assertNotEqual(rc, 0); self.assertIn("didn't take the profile", out)
        at, _ = self.tv(answer="Disguised"); rc, out = self.run_cli("to-tv", "tokyo", "tv", at, stdin=self.CODE); self.assertNotEqual(rc, 0); self.assertIn("has the stronger disguise", out)
        # an answer that isn't the TV's: another code's, one to another message, none
        other = lambda m: self.seal(b"VPNSYNC-TV-REPLY 1\n", (hashlib.sha256(m).hexdigest() + " ok").encode(), "AAAAAAAAAAAA"); older = lambda m: self.seal(b"VPNSYNC-TV-REPLY 1\n", b"0" * 64 + b" ok")
        for r in (other, older, lambda m: b"ok"):
            at, _ = self.tv(reply=r); rc, out = self.run_cli("to-tv", "tokyo", "tv", at, stdin=self.CODE); self.assertNotEqual(rc, 0, out); self.assertIn("isn't known whether it has the profile", out)
        s = socket.socket(); s.bind(("127.0.0.1", 0)); at = "127.0.0.1:%d" % s.getsockname()[1]; s.close()
        rc, out = self.run_cli("to-tv", "tokyo", "tv", at, stdin=self.CODE); self.assertNotEqual(rc, 0); self.assertIn("no TV waits at", out)

    def test_servers(self):
        self.server("outside", host="203.0.113.2", extra="JUMP=tokyo\nPRIVATE_IP=172.26.0.2\nALT_PORT=2222\n"); self.server("alone", host="203.0.113.3"); self.put(self.conf + "/outside.last-ip", "203.0.113.9\n")
        key = self.get(self.conf + "/keys/tokyo.pem"); at, got = self.tv(); rc, out = self.run_cli("to-tv", "--servers", stdin=at + "\n7k2m-9qxa-4tbe\n"); self.assertEqual(rc, 0, out)
        self.assertIn("Choose a PIN there", out); path, m, d = got[0]; self.assertEqual((path, list(d)), ("/vpnsync-tv", ["servers"])); by = {s["name"]: s for s in d["servers"]}
        self.assertEqual(sorted(by), ["alone", "outside", "tokyo"]); self.assertNotIn(key.encode()[40:90], m); self.assertNotIn("PRIVATE KEY", out)
        self.assertEqual(by["tokyo"], {"name": "tokyo", "host": "203.0.113.1", "user": "root", "port": 22, "hostKey": HOSTKEY % "tokyo", "key": key})
        self.assertEqual({k: by["outside"][k] for k in ("jump", "privateIP", "altPort", "lastIP")}, {"jump": "tokyo", "privateIP": "172.26.0.2", "altPort": 2222, "lastIP": "203.0.113.9"})
        # the one it's reached through comes along; nobody else does
        rc, out = self.run_cli("to-tv", "--servers", "outside", stdin=at + "\n" + self.CODE); self.assertEqual(rc, 0, out); self.assertEqual([s["name"] for s in got[1][2]["servers"]], ["outside", "tokyo"])
        self.assertEqual(os.listdir(self.home + "/tmp"), [])

    def test_servers_that_dont_get_there(self):
        for answer, says in (("NotAProfile", "too old to manage servers"), ("NotKept", "didn't take the servers")):
            at, _ = self.tv(answer=answer); rc, out = self.run_cli("to-tv", "--servers", stdin=at + "\n" + self.CODE); self.assertNotEqual(rc, 0); self.assertIn(says, out)
        at, got = self.tv(); self.put(self.conf + "/known_hosts", ""); rc, out = self.run_cli("to-tv", "--servers", stdin=at + "\n" + self.CODE); self.assertNotEqual(rc, 0); self.assertIn("host key isn't known", out)
        for a in (("nowhere",), ("../x",), ("--x",)): rc, out = self.run_cli("to-tv", "--servers", *a, stdin=at + "\n" + self.CODE); self.assertNotEqual(rc, 0, out); self.assertNotIn("Traceback", out)
        self.assertEqual(got, [])

    def test_what_is_typed(self):
        for a, code, says in (("203.0.113.9", self.CODE, "home network"), ("192.168.1.300", self.CODE, "home network"), ("tv.local", self.CODE, "address is the one"), ("192.168.1.2:0", self.CODE, "address is the one"),
                              ("192.168.1.2:99999", self.CODE, "address is the one"), ("192.168.1.2", "7K2M", "12 letters"), ("192.168.1.2", "7K2M9QXA4TBU", "12 letters"), ("192.168.1.2", "", "12 letters")):
            rc, out = self.run_cli("to-tv", "tokyo", "tv", a, stdin=code + "\n"); self.assertNotEqual(rc, 0, out); self.assertIn(says, out, (a, code)); self.assertNotIn("Traceback", out)
        for a in ((), ("tokyo",), ("tokyo", "--x", "192.168.1.2"), ("nowhere", "tv", "192.168.1.2")): self.assertNotEqual(self.run_cli("to-tv", *a, stdin=self.CODE)[0], 0)
        self.ssh([["vpn-export-profiles", 65, "no such device\n"]]); rc, out = self.run_cli("to-tv", "tokyo", "gone", "192.168.1.2", stdin=self.CODE); self.assertNotEqual(rc, 0); self.assertIn("no device gone", out)


class KnownWords(unittest.TestCase):
    """What the command looks for in a server's tool, to know that it's new enough, is in the tool as it is here."""
    def test_every_one_is_there(self):
        src = open(CLI, encoding="utf-8").read(); server = os.path.join(HERE, "..", "server", "bin"); seen = 0
        for m in re.finditer(r'''remote "(?:[^"\\]|\\.)*?grep (-q[^"]*?) /usr/local/sbin/([a-z-]+)[^"]*"''', src):
            line = src[:m.start()].count("\n") + 1; seen += 1
            self.assertNotIn("$", m.group(1), "vpn-sync:%d: words that aren't known here can't be checked" % line)
            r = subprocess.run("grep %s %s" % (m.group(1), shlex.quote(os.path.join(server, m.group(2)))), shell=True)
            self.assertEqual(r.returncode, 0, "vpn-sync:%d: %s isn't in server/bin/%s, so every server is too old" % (line, m.group(1), m.group(2)))
        self.assertGreater(seen, 10)


class LostAnswers(CLI_):
    """What's said and done when a server's answer, or a part of the work, goes missing half way."""
    SNAP = "SNAPSHOT\t1000\nPORT\topenvpn\ttcp\t443\nPORT\thysteria2\tudp\t8444\nEND\n"

    def cloud(self):
        self.server("tokyo", region="ap-northeast-1")
        self.aws({"get-instance-port-states": {"portStates": [rule("tcp", 22), rule("udp", 8444)]}})

    def asked(self): return [json.loads(l)[2] for l in self.log("ssh")]

    def start(self, *args, path=""):
        env = {"PATH": path + FAKE + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.home, "TMPDIR": self.home + "/tmp", "FAKE": self.fake, "VPNSYNC_NO_MUX": "1",
               "VPNSYNC_RETRY": "0", "LANG": self.lang, "VPN_SYNC_APP": self.home + "/no app"}
        return subprocess.Popen(["/bin/bash", CLI, *args], env=env, cwd=self.home, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, start_new_session=True)

    def slow(self, name, script):
        d = self.home + "/slow"; os.makedirs(d, exist_ok=True); self.put(d + "/" + name, "#!/bin/sh\n" + script); os.chmod(d + "/" + name, 0o755); return d + ":"

    def test_never_stopped_follows_a_rename(self):
        for n in ("tokyo", "osaka"): self.server(n, region="ap-northeast-1")
        self.assertEqual(self.run_cli("idle", "keep", "tokyo", "on")[0], 0)
        rc, out = self.run_cli("server", "rename", "tokyo", "japan"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.get(self.conf + "/idle-keep").split(), ["japan"])
        rc, out = self.run_cli("server", "remove", "japan", "--yes"); self.assertEqual(rc, 0, out)
        self.assertEqual(self.get(self.conf + "/idle-keep").split(), [])

    def test_ports_that_couldnt_be_read(self):
        self.cloud(); self.ssh([["vpn-status", 255, ""]])
        rc, out = self.run_cli("ports", "open", "tokyo"); self.assertNotEqual(rc, 0, out); self.assertIn("couldn't read which ports tokyo uses", out)
        for a in (("hop", "hysteria2", "off"), ("uninstall", "hysteria2")):
            rc, out = self.run_cli("addon", "tokyo", *a); self.assertNotEqual(rc, 0, out)
        self.assertFalse([c for c in self.asked() if re.search("sbin/vpn-addon (uninstall|hop)", c)])
        self.assertFalse([l for l in self.log("aws") if not l.startswith("get-")])

    def test_a_lost_answer_isnt_a_failure(self):
        self.cloud(); self.ssh([["vpn-status", 0, self.SNAP], ["sbin/vpn-(addon (un)?install|usage [a-z]|service [a-z])", 255, ""]])
        for a in (("addon", "tokyo", "install", "hysteria2", "--no-snapshot"), ("addon", "tokyo", "uninstall", "hysteria2"), ("pause", "tokyo", "tv"),
                  ("limit", "tokyo", "tv", "--daily", "5GB"), ("service", "tokyo", "all", "restart")):
            rc, out = self.run_cli(*a); self.assertNotEqual(rc, 0, out); self.assertIn("lost the connection to tokyo", out, a); self.assertIn("isn't known", out, a)
        self.ssh([["vpn-status", 255, ""]]); rc, out = self.run_cli("live", "tokyo"); self.assertNotEqual(rc, 0); self.assertIn("lost the connection", out)

    def test_subscriptions_that_may_be_on_keep_their_ports(self):
        self.server("tokyo", region="ap-northeast-1")
        self.aws({"get-instance-port-states": [{"portStates": [rule("tcp", 22)]}] * 2 + [{"portStates": [rule("tcp", 22), rule("tcp", 80), rule("tcp", 8446)]}]})
        self.ssh([["vpn-sub status", 0, "SUB\toff\n"], ["vpn-sub enable", 255, ""]])
        rc, out = self.run_cli("sub", "tokyo", "on", "--accept-tos"); self.assertNotEqual(rc, 0); self.assertIn("isn't known whether subscriptions are on", out)
        self.assertFalse([l for l in self.log("aws") if l.startswith("close")]); self.assertTrue(os.path.exists(self.conf + "/tokyo.sub-ports"))

    def test_a_name_thats_taken_is_nobodys_guest_pass(self):
        self.server("tokyo"); self.ssh([["vpn-add-client", 65, "name 'phone' is already used (OpenVPN WireGuard)\nnothing was created\n"]] + self.profiles({"phone": "x"}))
        rc, out = self.run_cli("guest-pass", "tokyo", "phone"); self.assertNotEqual(rc, 0); self.assertIn("has a device called phone already", out); self.assertNotIn("--remove", out)

    def test_another_host_key(self):
        self.server("tokyo"); p = self.slow("ssh", 'echo "@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed." >&2; exit 255\n')
        for a in (("--check", "tokyo"), ("doctor", "tokyo")):
            r = self.start(*a, path=p); out = r.communicate(timeout=50)[0]; self.assertNotEqual(r.returncode, 0, out); self.assertIn("another SSH host key", out)

    def test_two_syncs_at_once(self):
        self.server("tokyo"); names = {"d%d" % i: "x" for i in range(6)}; self.ssh(self.profiles(names)); self.assertEqual(self.run_cli("tokyo")[0], 0)
        d = self.home + "/Desktop/tokyo-203.0.113.1"
        for _ in range(4):
            both = [self.start("tokyo") for _ in range(3)]
            for r in both: out = r.communicate(timeout=50)[0]; self.assertEqual(r.returncode, 0, out)
            self.assertEqual([len(os.listdir(d + "/" + k)) for k in ("OpenVPN", "WireGuard")], [6, 6])
        self.assertFalse([f for f in os.listdir(d) if f.startswith(".new")]); self.assertFalse(os.path.exists(self.conf + "/tokyo.syncing"))

    def test_one_winner_when_mkdir_says_yes_to_all(self):
        """Ubuntu 26.04's mkdir tells several at once that each has made the folder: still only one has it."""
        src = open(CLI).read(); i = src.index('\none_file() {'); fns = src[i:src.index("\nsync_server() {", i)]
        p = self.slow("mkdir", '/bin/mkdir "$@" 2>/dev/null; [ -d "$1" ]\n'); inside = self.home + "/inside"; log = self.home + "/log"
        script = 'set -u; CONFIG_DIR=$1 S_NAME=x\n' + fns + '\nsleep() { command sleep 0.02; }\nfor i in 1 2 3 4 5 6 7 8; do ( for j in 1 2 3 4 5; do sync_lock || { echo "rc $?"; exit; }\n' \
            '( set -C; : > "$2" ) 2>/dev/null || echo two; sync_mine || echo lost; rm -f "$2"; echo had >> "$3"; one_folder_off "$SYNC_LOCK"; done ) & done; wait\n'
        r = subprocess.run(["/bin/bash", "-c", script, "x", self.conf, inside, log], env={"PATH": p + "/usr/bin:/bin"}, capture_output=True, text=True, timeout=60)
        self.assertEqual((r.stdout, r.stderr), ("", "")); self.assertEqual(self.get(log).split(), ["had"] * 40); self.assertFalse([f for f in os.listdir(self.conf) if f.startswith("x.syncing")])

    def test_an_older_sync_doesnt_undo_a_rekey(self):
        self.server("tokyo"); self.ssh(self.profiles({"phone": "OLD"})); self.assertEqual(self.run_cli("tokyo")[0], 0)
        old = os.path.join(self.tmp.name, "old.tgz"); shutil.copy(os.path.join(self.tmp.name, "p.tgz"), old); began = self.home + "/began"
        a = self.start("tokyo", path=self.slow("ssh", 'case "$*" in *vpn-export-profiles*) touch "%s"; cat "%s"; sleep 3; exit 0;; esac\nexec "%s/ssh" "$@"\n' % (began, old, FAKE)))
        for _ in range(200):
            if os.path.exists(began): break
            time.sleep(.05)
        self.ssh([["vpn-rekey", 0, "REKEYED=phone\n"]] + self.profiles({"phone": "NEW"}))
        rc, out = self.run_cli("rekey", "tokyo", "phone"); self.assertEqual(rc, 0, out); a.communicate(timeout=50)
        self.assertIn("NEW", self.get(self.home + "/Desktop/tokyo-203.0.113.1/WireGuard/phone.conf"))

    def test_a_dead_syncs_lock_is_taken_over(self):
        self.server("tokyo"); self.ssh(self.profiles({"phone": "x"})); d = self.conf + "/tokyo.syncing"; os.mkdir(d)
        gone = subprocess.Popen(["true"]); gone.wait(); self.put(d + "/pid", "%d some time\n" % gone.pid)
        rc, out = self.run_cli("tokyo"); self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(d))
        # that number is another program's by now
        os.mkdir(d); self.put(d + "/pid", "%d Thu Jan 1 00:00:00 1970\n" % os.getpid())
        rc, out = self.run_cli("tokyo", more={"VPNSYNC_SYNC_WAIT": "2"}); self.assertEqual(rc, 0, out); self.assertFalse(os.path.exists(d))

    def test_the_next_syncs_lock_isnt_taken_for_the_dead_one(self):
        """Three at once: the first ends while the third looks at its lock, and by then the second has it."""
        src = open(CLI).read(); i = src.index('\none_file() {'); fns = src[i:src.index("\nsync_server() {", i)]
        d = self.conf + "/x.syncing"; os.makedirs(d); self.put(d + "/pid", "111 first\n")
        # (the first is gone by the time it's asked for, and the second's lock is there)
        script = 'set -u; CONFIG_DIR=$1 S_NAME=x VPNSYNC_SYNC_WAIT=2\n' + fns + '\nkill() { echo "222 second" > "$CONFIG_DIR/x.syncing/pid"; [ "$2" = 222 ]; }\nsync_who() { [ "$1" = 222 ] && echo "222 second" || echo "$1 me"; }\n' \
            'mv() { [ "$1" != "$CONFIG_DIR/x.syncing" ] || echo "taken away"; command mv "$@"; }\nrm() { case "$2" in "$CONFIG_DIR/x.syncing/"*) echo "taken away" ;; esac; command rm "$@"; }\nsync_lock; echo "rc $?"\n'
        r = subprocess.run(["/bin/bash", "-c", script, "x", self.conf], capture_output=True, text=True, timeout=30)
        self.assertEqual(r.stdout, "rc 1\n", r.stderr); self.assertEqual(self.get(d + "/pid"), "222 second\n"); self.assertEqual([f for f in os.listdir(self.conf) if f.startswith("x.syncing")], ["x.syncing"])

    def test_a_sync_that_goes_on_after_its_command_was_killed(self):
        """The Mac app stops a command by its process alone; the sync in it goes on. The next one waits for that."""
        self.server("tokyo"); self.ssh(self.profiles({"phone": "OLD"})); self.assertEqual(self.run_cli("tokyo")[0], 0); began = self.home + "/began"
        old = os.path.join(self.tmp.name, "old.tgz"); shutil.copy(os.path.join(self.tmp.name, "p.tgz"), old)
        a = self.start("tokyo", path=self.slow("ssh", 'case "$*" in *vpn-export-profiles*) touch "%s"; cat "%s"; sleep 9; exit 0;; esac\nexec "%s/ssh" "$@"\n' % (began, old, FAKE)))
        for _ in range(200):
            if os.path.exists(began): break
            time.sleep(.05)
        rc, out = self.run_cli("tokyo", more={"VPNSYNC_SYNC_WAIT": "2"}); self.assertNotEqual(rc, 0); self.assertIn("another sync of tokyo", out)
        a.kill(); a.wait()          # (looked after, as the app does: else its number stays taken)
        self.ssh([["vpn-rekey", 0, "REKEYED=phone\n"]] + self.profiles({"phone": "NEW"}))
        rc, out = self.run_cli("rekey", "tokyo", "phone"); self.assertEqual(rc, 0, out); a.communicate(timeout=50); time.sleep(3)
        self.assertIn("NEW", self.get(self.home + "/Desktop/tokyo-203.0.113.1/WireGuard/phone.conf")); self.assertFalse(os.path.exists(self.conf + "/tokyo.syncing"))

    def test_a_settings_folder_that_cant_be_written(self):
        self.server("tokyo"); self.ssh(self.profiles({"phone": "x"})); self.assertEqual(self.run_cli("tokyo")[0], 0)
        p = self.slow("mkdir", 'case "$*" in *.syncing) exit 1;; esac\nexec /bin/mkdir "$@"\n'); t = time.time()
        r = self.start("tokyo", path=p); out = r.communicate(timeout=50)[0]; self.assertNotEqual(r.returncode, 0); self.assertIn("couldn't write in", out); self.assertLess(time.time() - t, 20)

    def test_the_vpns_own_address_may_be_another_servers(self):
        """This Mac is connected to another server, which answers at 10.8.0.1 with its own key: no alarm about this one's."""
        self.server("tokyo"); p = self.slow("ssh", 'case "$*" in *@10.*) echo "Host key verification failed." >&2;; esac; exit 255\n')
        for a in (("--check", "tokyo"), ("doctor", "tokyo")):
            r = self.start(*a, path=p); out = r.communicate(timeout=50)[0]; self.assertNotEqual(r.returncode, 0, out); self.assertNotIn("another SSH host key", out)

    def test_subscriptions_tried_again_after_a_lost_answer(self):
        self.server("tokyo", region="ap-northeast-1"); shut, both = {"portStates": [rule("tcp", 22)]}, {"portStates": [rule("tcp", 22), rule("tcp", 80), rule("tcp", 8446)]}
        self.aws({"get-instance-port-states": [shut] * 2 + [both]}); self.ssh([["vpn-sub status", 0, "SUB\toff\n"], ["vpn-sub enable", 255, ""]])
        self.assertNotEqual(self.run_cli("sub", "tokyo", "on", "--accept-tos")[0], 0)
        self.aws({"get-instance-port-states": both}); self.ssh([["vpn-sub status", 0, "SUB\toff\n"], ["vpn-sub enable", 0, "SUB\ton\n"]])
        rc, out = self.run_cli("sub", "tokyo", "on", "--accept-tos"); self.assertEqual(rc, 0, out); self.assertEqual(self.get(self.conf + "/tokyo.sub-ports").split(), ["80", "8446"])

    def test_ctrl_c_while_the_files_are_replaced(self):
        self.server("tokyo"); self.ssh(self.profiles({"phone": "x"})); self.assertEqual(self.run_cli("tokyo")[0], 0); d = self.home + "/Desktop/tokyo-203.0.113.1"
        r = self.start("tokyo", path=self.slow("mv", 'case "$1" in */.new.*/WireGuard) touch "%s/moving"; sleep 2;; esac\nexec /bin/mv "$@"\n' % self.home))
        for _ in range(400):
            if os.path.exists(self.home + "/moving"): break
            time.sleep(.05)
        os.killpg(r.pid, signal.SIGINT); r.communicate(timeout=50)
        self.assertEqual([os.listdir(d + "/" + k) for k in ("OpenVPN", "WireGuard")], [["phone.ovpn"], ["phone.conf"]])


class RoadmapRegressions(CLI_):
    def test_completion_bash(self):
        rc, out = self.run_cli("completion", "bash"); self.assertEqual(rc, 0, out)
        self.assertIn("_vpn_sync_bash", out); self.assertIn("complete -o default -F _vpn_sync_bash vpn-sync", out)
        chk = subprocess.run(["bash", "-n"], input=out, text=True, capture_output=True)
        self.assertEqual(chk.returncode, 0, chk.stderr)

    def test_backups_skip_whitespace_and_empty(self):
        self.server("tokyo"); self.server("home")
        rc, out = self.run_cli("backups", "set", "--skip", " tokyo , home "); self.assertEqual(rc, 0, out)
        rc, out = self.run_cli("backups", "set", "--skip", "tokyo,,home"); self.assertEqual(rc, 1)
        rc, out = self.run_cli("backups", "set", "--skip", " , "); self.assertEqual(rc, 1)

    def test_server_lightsail_instance_flag(self):
        self.server("tokyo")
        rc, out = self.run_cli("server", "edit", "tokyo", "--region", "ap-northeast-1", "--instance", "MyLightsail-1")
        self.assertEqual(rc, 0, out)
        self.assertIn("LIGHTSAIL_INSTANCE=MyLightsail-1", self.get(self.conf + "/tokyo.conf"))
        rc, out = self.run_cli("server", "edit", "tokyo", "--instance", "none"); self.assertEqual(rc, 0, out)
        self.assertIn("LIGHTSAIL_INSTANCE=tokyo", self.get(self.conf + "/tokyo.conf"))
        rc, out = self.run_cli("server", "edit", "tokyo", "--instance", "bad name!"); self.assertEqual(rc, 1)

    def test_online_replays_openvpn_events(self):
        self.server("tokyo")
        snap = "SNAPSHOT\t1000\nOVPNTIME\t950\nOVPN\tphone\t1.2.3.4\t10.8.0.2\t1\t1\t900\t-\nEVENT\t960\topenvpn\tphone\tdisconnected\t1.2.3.4\nEVENT\t970\topenvpn\tlaptop\tconnected\t5.6.7.8\nEVENT\t940\topenvpn\tignored\tconnected\t9.9.9.9\nEND\n"
        self.ssh([["vpn-status", 0, snap]])
        rc, out = self.run_cli("online", "tokyo"); self.assertEqual(rc, 0, out)
        self.assertIn("1 device online", out)

    def test_homebrew_bundle_wrapper_doctor(self):
        bundle = os.path.join(self.tmp.name, "brew-bundle")
        os.makedirs(bundle + "/lib"); self.put(bundle + "/lib/VERSION", "1.7.0\n")
        rc, out = self.run_cli("doctor", more={"VPN_SYNC_BUNDLE": bundle, "VPNSYNC_NO_LATEST": "1"})
        self.assertIn("ok  vpn-sync %s, with server tools 1.7.0" % MINE, out)


if __name__ == "__main__":
    unittest.main()
