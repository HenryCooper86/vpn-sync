#!/usr/bin/env python3
"""Localhost-only Web UI for VPN Sync (Linux, Windows/WSL, and macOS).

  webpanel.py CLI_PATH [PORT]

Binds strictly to 127.0.0.1 with a random per-session token so nothing is ever exposed to the LAN
or internet. Calls the local `vpn-sync` CLI for live status, doctor, audit, and guest-pass creation.
"""
import html, http.server, json, os, secrets, subprocess, sys, urllib.parse

CLI = sys.argv[1]
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
CSRF = secrets.token_hex(24)

HTML = """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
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
const CSRF = "__CSRF__";
async function api(path, body){
  const r = await fetch(path, body ? {method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF},body:JSON.stringify(body)} : {});
  return r.json();
}
function esc(s){return String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))}
async function loadAll(){
  const d = await api('/api/servers');
  const box = document.getElementById('servers');
  if(!d.servers || !d.servers.length){box.innerHTML='<div class="card soft">No servers configured yet. Run <code>vpn-sync server add</code>.</div>';return;}
  box.innerHTML = d.servers.map(s=>`<div class="card">
    <div class="row"><h2>${esc(s.name)}</h2><span class="soft">${esc(s.address||'')}</span></div>
    <div class="soft" style="margin-bottom:10px">${esc(s.online||'')}</div>
    <div style="display:flex;gap:6px;flex-wrap:wrap">
      <button onclick="runCmd('sync','${esc(s.name)}')">Sync</button>
      <button class="sec" onclick="runCmd('usage','${esc(s.name)}')">Usage</button>
      <button class="sec" onclick="runCmd('audit','${esc(s.name)}')">Security Audit</button>
    </div></div>`).join('');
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
        p = subprocess.run([CLI, *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=timeout)
        return p.returncode, p.stdout
    except Exception as e:
        return 1, str(e)


class Handler(http.server.BaseHTTPRequestHandler):
    def send_json(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/" or self.path == "/index.html":
            body = HTML.replace("__CSRF__", CSRF).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path == "/api/servers":
            _, raw = run_cli("server", "list", timeout=15)
            _, online_raw = run_cli("online", "--json", timeout=25)
            try:
                online_map = json.loads(online_raw)
            except Exception:
                online_map = {}
            servers = []
            for line in raw.splitlines():
                parts = line.split()
                if not parts or line.startswith((" ", "\t", "No ", "vpn-sync:")):
                    continue
                name = parts[0]
                addr = parts[1] if len(parts) > 1 else ""
                info = online_map.get(name)
                summary = f"{len(info.get('online', []))} online" if isinstance(info, dict) and "online" in info else "status pending"
                servers.append({"name": name, "address": addr, "online": summary})
            return self.send_json(200, {"servers": servers})
        self.send_error(404)

    def do_POST(self):
        if self.path != "/api/run" or self.headers.get("X-CSRF") != CSRF:
            return self.send_json(403, {"error": "forbidden"})
        n = int(self.headers.get("Content-Length") or "0")
        if n <= 0 or n > 4096:
            return self.send_json(400, {"error": "bad request"})
        req = json.loads(self.rfile.read(n).decode("utf-8"))
        cmd, srv = req.get("cmd", ""), req.get("server", "")
        if cmd == "doctor":
            rc, out = run_cli("doctor")
        elif cmd == "sync" and srv:
            rc, out = run_cli(srv)
        elif cmd == "usage" and srv:
            rc, out = run_cli("usage", srv)
        elif cmd == "audit" and srv:
            rc, out = run_cli("audit", srv)
        else:
            return self.send_json(400, {"error": "unknown command"})
        self.send_json(200, {"code": rc, "output": out})

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    httpd = http.server.HTTPServer(("127.0.0.1", PORT), Handler)
    print(f"VPN Sync local web dashboard: http://127.0.0.1:{PORT}/  (Ctrl-C to stop)", flush=True)
    if os.environ.get("VPNSYNC_ROUNDS"):
        httpd.server_close()
        sys.exit(0)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
