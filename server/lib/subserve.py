#!/usr/bin/env python3
"""Serves pre-made subscription files over HTTPS, as an unprivileged user.

GET /s/TOKEN -> WWW/<sha256 of TOKEN>/{clash.yaml,links}. The token is never stored or logged, only
its hash is on disk. Everything else is a plain 404; there's no listing and nothing is written.
"""
import hashlib, http.server, os, re, socket, socketserver, ssl, sys

WWW, PORT = sys.argv[1], int(sys.argv[2])
CRED = os.environ["CREDENTIALS_DIRECTORY"]
PATH = re.compile(r"/s/([A-Za-z0-9_-]{43})(?:\?format=(links|clash))?")
# apps that read a Clash profile (and so get the China-direct rules); the rest get the link list
CLASH = re.compile(r"clash|mihomo|stash|shadowrocket|hiddify|meta", re.I)


class Handler(http.server.BaseHTTPRequestHandler):
    server_version, sys_version, protocol_version, timeout = "srv", "", "HTTP/1.1", 15

    def do_GET(self):
        m = PATH.fullmatch(self.path)
        body = None
        if m:
            kind = m.group(2) or ("clash" if CLASH.search(self.headers.get("User-Agent", "")) else "links")
            f = os.path.join(WWW, hashlib.sha256(m.group(1).encode()).hexdigest(), "clash.yaml" if kind == "clash" else "links")
            try:
                with open(f, "rb") as h:
                    body = h.read()
            except OSError:
                pass
        self.send_response(200 if body is not None else 404)
        body = body if body is not None else b"not found\n"
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Profile-Update-Interval", "6")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        self.close_connection = True

    def log_message(self, *a):           # paths carry the tokens
        pass


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads, request_queue_size = True, 32
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)

    def finish_request(self, request, addr):     # the TLS handshake in the thread: a slow client can't block others
        request.settimeout(15)
        with self.ctx.wrap_socket(request, server_side=True) as s:
            self.RequestHandlerClass(s, addr, self)

    def handle_error(self, request, addr):
        pass


Server.ctx.minimum_version = ssl.TLSVersion.TLSv1_2
Server.ctx.load_cert_chain(os.path.join(CRED, "cert"), os.path.join(CRED, "key"))
Server(("0.0.0.0", PORT), Handler).serve_forever()
