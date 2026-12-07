#!/usr/bin/env python3
"""Localhost-only Web UI for VPN Sync (Linux, Windows/WSL, and macOS).

  webpanel.py CLI_PATH [PORT]

Binds to 127.0.0.1 only, so nothing is exposed to the LAN or the internet. A page on another site can still
reach 127.0.0.1 from the browser (and, through DNS rebinding, under a name of its own), so every request needs
both a Host of 127.0.0.1:PORT or localhost:PORT and the random token made at start: the address printed at
start has it (?token=…), and the page passes it on in a header. Lists the servers with how many devices are
online, and runs the local `vpn-sync` CLI for a sync, usage, the security audit and doctor.
"""
import hmac, http.server, json, os, re, secrets, subprocess, sys, urllib.parse

CLI = sys.argv[1]
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
TOKEN = secrets.token_urlsafe(32)
HOSTS = {"127.0.0.1:%d" % PORT, "localhost:%d" % PORT}
SERVER_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_-]{0,39}")
# what the page may run: the command line's words for each, and whether it names a server
ACTIONS = {"doctor": (["doctor"], False), "sync": ([], True), "usage": (["usage"], True), "audit": (["audit"], True)}

HTML = """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>VPN Sync — Local Dashboard</title>
<style>
:root{color-scheme:light dark;--bg:#f3f5f8;--card:#fff;--ink:#161b22;--soft:#57606a;--line:#d0d7de;--accent:#0969da;--ok:#1a7f37;--warn:#9a6700;--bad:#cf222e}
@media(prefers-color-scheme:dark){:root{--bg:#0d1117;--card:#161b22;--ink:#e6edf3;--soft:#8b949e;--line:#30363d;--accent:#58a6ff;--ok:#3fb950;--warn:#d29922;--bad:#f85149}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
main{max-width:960px;margin:0 auto;padding:24px 16px 48px}
header{display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;margin-bottom:20px}
h1{margin:0;font-size:24px}h2{margin:0 0 10px;font-size:17px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:14px;margin-bottom:18px}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:16px}
.row{display:flex;justify-content:space-between;align-items:center;gap:8px;margin:6px 0}
.soft{color:var(--soft);font-size:13px}.ok{color:var(--ok)}.warn{color:var(--warn)}.bad{color:var(--bad)}
button{background:var(--accent);color:#fff;border:0;border-radius:8px;padding:7px 12px;font:inherit;font-weight:600;cursor:pointer}
button.sec{background:transparent;color:var(--ink);border:1px solid var(--line)}
button:disabled{opacity:.5;cursor:default}
pre{background:var(--bg);border:1px solid var(--line);border-radius:10px;padding:12px;overflow:auto;font:13px/1.45 ui-monospace,Menlo,Consolas,monospace;max-height:360px;white-space:pre-wrap}
</style></head><body><main>
<header><div><h1>VPN Sync</h1><div class="soft">Local dashboard (127.0.0.1 only)</div></div>
<div style="display:flex;gap:8px"><button onclick="loadAll()">Refresh</button><button class="sec" onclick="runCmd('doctor')">Run Doctor</button></div></header>
<div id="servers" class="grid"><div class="card soft">Loading servers…</div></div>
<div class="card"><h2>Output</h2><pre id="out">Select a server action above.</pre></div>
</main><script>
const TOKEN = "__TOKEN__";
async function api(path, body){
  const h = {'X-VPNSync-Token': TOKEN};
  if (body) h['Content-Type'] = 'application/json';
  const r = await fetch(path, body ? {method:'POST',headers:h,body:JSON.stringify(body)} : {headers:h});
  return r.json();
}
function esc(s){return String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))}
async function loadAll(){
  const d = await api('/api/servers');
  const box = document.getElementById('servers');
  if(!d.servers || !d.servers.length){box.innerHTML='<div class="card soft">No servers configured yet. Run <code>vpn-sync server add</code>.</div>';return;}
  box.innerHTML = d.servers.map((s,i)=>`<div class="card">
    <div class="row"><h2>${esc(s.name)}</h2><span class="soft">${esc(s.address||'')}</span></div>
    <div class="soft" style="margin-bottom:10px">${esc(s.online||'')}</div>
    <div style="display:flex;gap:6px;flex-wrap:wrap">
      <button data-i="${i}" data-cmd="sync">Sync</button>
      <button class="sec" data-i="${i}" data-cmd="usage">Usage</button>
      <button class="sec" data-i="${i}" data-cmd="audit">Security Audit</button>
    </div></div>`).join('');
  box.querySelectorAll('button[data-cmd]').forEach(b=>b.onclick=()=>runCmd(b.dataset.cmd, d.servers[+b.dataset.i].name));
}
async function runCmd(cmd, server){
  const pre = document.getElementById('out');
  pre.textContent = 'Running ' + cmd + (server ? ' ' + server : '') + '…';
  const r = await api('/api/run', {cmd, server: server||''});
  pre.textContent = r.output || r.error || '(no output)';
  if(cmd==='sync') loadAll();
}
loadAll();
</script></body></html>"""


def run_cli(*args, timeout=120):
    try:
        p = subprocess.run([CLI, *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, text=True, timeout=timeout)
        return p.returncode, p.stdout
    except Exception as e:
        return 1, str(e)


def cli_json(*args, timeout=30):
    """What `vpn-sync ... --json` says, or {} when it says nothing that is a JSON object."""
    _, out = run_cli(*args, "--json", timeout=timeout)
    try:
        d = json.loads(out)
    except ValueError:
        return {}
    return d if isinstance(d, dict) else {}


def servers():
    """The servers of `vpn-sync server list --json`: name, and the address it was last reached at (else its host)."""
    out = []
    for s in cli_json("server", "list", timeout=15).get("servers") or []:
        if isinstance(s, dict) and isinstance(s.get("name"), str) and SERVER_RE.fullmatch(s["name"]):
            out.append({"name": s["name"], "address": s.get("last_ip") or s.get("host") or ""})
    return out


class Handler(http.server.BaseHTTPRequestHandler):
    def send_json(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def allowed(self):
        """Host one of ours (no rebound name) and the token, in the header or (for the page) the address."""
        if self.headers.get("Host", "") not in HOSTS:
            return False
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        token = self.headers.get("X-VPNSync-Token") or (query.get("token") or [""])[0]
        return hmac.compare_digest(token.encode("utf-8", "replace"), TOKEN.encode("utf-8"))

    def do_GET(self):
        if not self.allowed():
            return self.send_json(403, {"error": "forbidden"})
        path = urllib.parse.urlsplit(self.path).path
        if path in ("/", "/index.html"):
            body = HTML.replace("__TOKEN__", TOKEN).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == "/api/servers":
            # online --json: {"online": N, "paused": N, "servers": [{"name", "online", "paused"} | {"name", "error"}]}
            online = {s.get("name"): s for s in cli_json("online", timeout=60).get("servers") or [] if isinstance(s, dict)}
            out = []
            for s in servers():
                o = online.get(s["name"])
                if not o: summary = "status pending"
                elif "error" in o: summary = "can't be reached"
                else: summary = "%d online" % o.get("online", 0) + (", %d paused" % o["paused"] if o.get("paused") else "")
                out.append(dict(s, online=summary))
            return self.send_json(200, {"servers": out})
        self.send_json(404, {"error": "not found"})

    def do_POST(self):
        if not self.allowed():
            return self.send_json(403, {"error": "forbidden"})
        if urllib.parse.urlsplit(self.path).path != "/api/run":
            return self.send_json(404, {"error": "not found"})
        try:
            n = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            n = 0
        if n <= 0 or n > 4096:
            return self.send_json(400, {"error": "bad request"})
        try:
            req = json.loads(self.rfile.read(n).decode("utf-8"))
        except ValueError:
            return self.send_json(400, {"error": "bad request"})
        if not isinstance(req, dict):
            return self.send_json(400, {"error": "bad request"})
        cmd, srv = req.get("cmd"), req.get("server") or ""
        if cmd not in ACTIONS:
            return self.send_json(400, {"error": "unknown command"})
        words, needs_server = ACTIONS[cmd]
        if needs_server:
            # one of the servers vpn-sync has, never anything else (an option, another command)
            if not isinstance(srv, str) or not SERVER_RE.fullmatch(srv) or srv not in {s["name"] for s in servers()}:
                return self.send_json(400, {"error": "unknown server"})
            words = words + [srv]
        rc, out = run_cli(*words)
        self.send_json(200, {"code": rc, "output": out})

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    httpd = http.server.HTTPServer(("127.0.0.1", PORT), Handler)
    print(f"VPN Sync local web dashboard: http://127.0.0.1:{PORT}/?token={TOKEN}  (Ctrl-C to stop)", flush=True)
    if os.environ.get("VPNSYNC_ROUNDS"):
        httpd.server_close()
        sys.exit(0)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
