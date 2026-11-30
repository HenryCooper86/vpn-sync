#!/usr/bin/env python3
"""Serves pre-made subscription files over HTTPS, as an unprivileged user.

GET /s/TOKEN -> WWW/<sha256 of TOKEN>/{clash.yaml,links}. The token is never logged, and only its
hash is here (vpn-sub keeps the tokens, readable by root). Everything else is a plain 404; there's no listing and nothing is written.
"""
import hashlib, http.server, os, re, socket, socketserver, ssl, sys, threading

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


DEADLINE = 20          # seconds for a whole request


def hang_up(sock):
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:      # it was done already
        pass


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads, request_queue_size = True, 32
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    slots = threading.BoundedSemaphore(48)       # a few dozen devices at once; more is an attack on a small server

    def process_request(self, request, addr):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, addr)
        except BaseException:                    # no thread was started to give it back
            self.slots.release()
            raise

    def process_request_thread(self, request, addr):
        try:
            super().process_request_thread(request, addr)
        finally:
            self.slots.release()

    def finish_request(self, request, addr):     # the TLS handshake in the thread: a slow client can't block others
        request.settimeout(15)
        # the timeout is per read, so a client that sends a byte now and then would stay: cut it off
        own = request.dup()
        cut = threading.Timer(DEADLINE, hang_up, [own])
        cut.daemon = True
        cut.start()
        try:
            with self.ctx.wrap_socket(request, server_side=True) as s:
                self.RequestHandlerClass(s, addr, self)
        finally:
            cut.cancel()
            own.close()

    def handle_error(self, request, addr):
        pass


Server.ctx.options |= ssl.OP_NO_TLSv1 | ssl.OP_NO_TLSv1_1      # (minimum_version needs Python 3.7; RHEL 8 has 3.6)
Server.ctx.load_cert_chain(os.path.join(CRED, "cert"), os.path.join(CRED, "key"))
Server(("0.0.0.0", PORT), Handler).serve_forever()
