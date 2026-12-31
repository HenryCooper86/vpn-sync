#!/usr/bin/env python3
"""Serves pre-made subscription files over HTTPS, as an unprivileged user.

  subserve.py WWW PORT [BASE]          (without BASE, as an earlier version's unit starts it: no setup pages)

GET /s/TOKEN -> WWW/<sha256 of TOKEN>/{clash.yaml,links}. The token is never logged, and only its
hash is here (vpn-sub keeps the tokens, readable by root). Everything else is a plain 404; there's no listing.
With BASE, a device with a limit or a last day has BASE/info/<the same hash>.json (subinvite.py userinfo),
and its answers say what it has left: subscription-userinfo: upload=N; download=N; total=N; expire=EPOCH,
without the fields it has no number for. Its setup page shows the same.

/u/PAGE -> the device's own page (with BASE): what it used each day and hour, what it has left, whether it's in
use and why it's paused, from BASE/info/u-<sha256 of PAGE>.json (the same file under another name). PAGE is
subinvite.page_token(TOKEN): it opens the page, and can't be turned back into the address. No file, no page.
Its subscription's answers name it (profile-web-page-url), which Hiddify shows.

An answer also has the subscription's name, the server's (profile-title and Content-Disposition: an app shows the
end of the address without one, and that's the secret). BASE/notice.json is what the owner tells everyone and where
to reach them (vpn-sub notice): on the pages, and to the app (support-url, for a web address).

/p/TOKEN -> a one-time setup page, BASE/pages/<sha256 of TOKEN>.json (subinvite.py): GET shows a button,
POST opens it. The first time leaves a mark in BASE/opened, the one thing written here; without a mark
nothing is shown, so a folder that can't be written keeps the pages shut. While it's open,
GET ?file=KIND is the device's profile. An address that's unknown, over or used up is the same 404.
"""
import base64, hashlib, http.server, os, re, socket, socketserver, ssl, sys, threading

sys.path.append(os.path.dirname(os.path.abspath(__file__)))          # (-I leaves it out)
try:
    import subinvite
except ImportError:          # half installed: the subscriptions go on
    subinvite = None

WWW, PORT = sys.argv[1], int(sys.argv[2])
PAGES, OPENED, INFO, TOLD = (os.path.join(sys.argv[3], d) for d in ("pages", "opened", "info", "notice.json")) if len(sys.argv) > 3 and subinvite else (None,) * 4
CRED = os.environ["CREDENTIALS_DIRECTORY"]
PATH = re.compile(r"/s/([A-Za-z0-9_-]{43})(?:\?format=(links|clash))?")
# apps that read a Clash profile (and so get the China-direct rules); the rest get the link list
CLASH = re.compile(r"clash|mihomo|stash|shadowrocket|hiddify|meta", re.I)
# (what chat apps add to a link's end doesn't matter)
PAGE = re.compile(r"/p/([A-Za-z0-9_-]{43})(?:\?([!-~]{0,300}))?")
OWN = re.compile(r"/u/([A-Za-z0-9_-]{43})(?:\?(?:lang=(en|zh)|[!-~]{0,300}))?")
HOST = re.compile(r"(?:[A-Za-z0-9.-]{1,253}|\[[0-9A-Fa-f:.]{2,45}\])(?::[0-9]{1,5})?")
ASKED = re.compile(r"(?:^|&)(?:lang=(en|zh)|file=(wireguard|openvpn|amneziawg|iphone|mac))(?=&|$)")
FILE = re.compile(r"[A-Za-z0-9_-]{1,15}\.(?:conf|ovpn|mobileconfig)")
APPLE = "application/x-apple-aspen-config"
TYPES = {"openvpn": "application/x-openvpn-profile", "iphone": APPLE, "mac": APPLE}
BODY = 1024          # bytes a POST may have; the button's has none


def language(header):
    """en or zh, whichever the browser likes better."""
    best = {"en": 0.0, "zh": 0.0}
    for part in header[:500].lower().split(","):
        tag, _, rest = part.strip().partition(";")
        rest = rest.strip()
        q = re.fullmatch(r"q=([01](?:\.[0-9]{0,3})?)", rest)
        q = float(q.group(1)) if q else (0.0 if rest else 1.0)
        if tag[:2] in best and tag[2:3] in ("", "-"):
            best[tag[:2]] = max(best[tag[:2]], q)
    return "zh" if best["zh"] > best["en"] else "en"


class Handler(http.server.BaseHTTPRequestHandler):
    server_version, sys_version, protocol_version, timeout = "srv", "", "HTTP/1.1", 15

    def do_GET(self):
        if self.path.startswith("/p/"):
            return self.setup_page(False)
        if self.path.startswith("/u/"):
            return self.own_page()
        m = PATH.fullmatch(self.path)
        body, left = None, None
        if m:
            kind = m.group(2) or ("clash" if CLASH.search(self.headers.get("User-Agent", "")) else "links")
            h = hashlib.sha256(m.group(1).encode()).hexdigest()
            try:
                with open(os.path.join(WWW, h, "clash.yaml" if kind == "clash" else "links"), "rb") as f:
                    body = f.read()
                left = INFO and subinvite.left(INFO, h)
            except OSError:
                pass
        headers = (("subscription-userinfo", subinvite.header(left)),) if left else ()
        if body is not None and INFO:
            headers += subinvite.titles((subinvite.record(INFO, h) or {}).get("server"))
            contact = subinvite.told(TOLD).get("contact", "")
            if contact.startswith("https://"): headers += (("support-url", contact),)
        host = self.headers.get("Host", "")
        if body is not None and INFO and HOST.fullmatch(host):
            page = subinvite.page_token(m.group(1))
            if os.path.isfile(os.path.join(INFO, "u-" + hashlib.sha256(page.encode()).hexdigest() + ".json")):
                headers += (("profile-web-page-url", "https://%s/u/%s" % (host, page)),)
        self.answer(body, headers=headers)

    def own_page(self):
        m = OWN.fullmatch(self.path)
        body = None
        if m and INFO:
            lang = m.group(2) or language(self.headers.get("Accept-Language", ""))
            try:
                body = subinvite.status(INFO, hashlib.sha256(m.group(1).encode()).hexdigest(), lang, said=subinvite.told(TOLD))
            except Exception as e:          # (a file good() let through: a plain 404, and a line without the secret)
                print("a device page couldn't be made: %s" % type(e).__name__, file=sys.stderr, flush=True)
        if body is None:
            return self.answer(None)
        self.answer(body.encode(), "text/html; charset=utf-8", subinvite.STATUS_HEADERS)

    def do_POST(self):
        if not self.path.startswith("/p/"):
            return self.send_error(http.HTTPStatus.NOT_IMPLEMENTED, "Unsupported method (%r)" % self.command)
        # the whole body first, whatever the address: one that's too long, or of unknown length, isn't from the button
        n = self.headers.get_all("Content-Length") or ["0"]
        if len(n) > 1 or not re.fullmatch("[0-9]{1,4}", n[0]) or int(n[0]) > BODY or "Transfer-Encoding" in self.headers:
            return self.answer(None)
        if len(self.rfile.read(int(n[0]))) < int(n[0]):          # it went away
            self.close_connection = True
            return
        self.setup_page(True)

    def setup_page(self, press):
        """A setup page: press is the button."""
        m = PAGE.fullmatch(self.path)
        if not m or not PAGES:
            return self.answer(None)
        asked = ASKED.findall(m.group(2) or "")
        lang = next((x[0] for x in asked if x[0]), None) or language(self.headers.get("Accept-Language", ""))
        kind = next((x[1] for x in asked if x[1]), None)
        h = hashlib.sha256(m.group(1).encode()).hexdigest()
        path = os.path.join(OPENED, h)
        page, first = subinvite.load(PAGES, h), subinvite.opened(path)
        if press and kind is None and subinvite.works(page, first):
            try:
                first = subinvite.mark(path)
            except OSError as e:
                print("a setup page couldn't be opened: nothing can be written in %s (%s)" % (OPENED, e.strerror), file=sys.stderr, flush=True)
                return self.answer(None)
            page = subinvite.load(PAGES, h)          # (one taken back in the meantime isn't shown)
        if not subinvite.works(page, first) or (kind and (press or first is None)):
            return self.answer(None)
        headers = subinvite.HEADERS
        try:
            if kind:
                name, data = page["files"][kind]
                body, what = base64.b64decode(data), TYPES.get(kind, "application/octet-stream")
                # (a configuration profile is for the system, which asks what to do with it: an attachment would only be saved)
                headers += (("Content-Disposition", '%s; filename="%s"' % ("inline" if TYPES.get(kind) == APPLE else "attachment", FILE.fullmatch(name).group())),)
            else:
                body, what = page["page" if press else "ask"][lang], "text/html; charset=utf-8"
                if press:
                    said = subinvite.told(TOLD)
                    body = body.replace(subinvite.LEFT, subinvite.told_html(said, lang) + subinvite.left_html(subinvite.left(INFO, page.get("info")), lang)
                                        + subinvite.contact_html(said, lang), 1)
                body = body.encode()
        except (KeyError, TypeError, ValueError, AttributeError):          # it has no such file
            return self.answer(None)
        self.answer(body, what, headers)

    def answer(self, body, kind=None, headers=()):
        """A setup page or its file when kind is given, else a subscription (headers: more of its own); no body: 404."""
        self.send_response(200 if body is not None else 404)
        if body is None:
            body, headers = b"not found\n", ()
        if not kind:
            kind, headers = "text/plain; charset=utf-8", (("Cache-Control", "no-store"), ("Profile-Update-Interval", "6")) + tuple(headers)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        for k, v in headers:
            self.send_header(k, v)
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


class ServerV6(Server):
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()


Server.ctx.options |= ssl.OP_NO_TLSv1 | ssl.OP_NO_TLSv1_1      # (minimum_version needs Python 3.7; RHEL 8 has 3.6)
Server.ctx.load_cert_chain(os.path.join(CRED, "cert"), os.path.join(CRED, "key"))
try:
    httpd = ServerV6(("::", PORT), Handler)
except OSError:
    httpd = Server(("0.0.0.0", PORT), Handler)
httpd.serve_forever()
