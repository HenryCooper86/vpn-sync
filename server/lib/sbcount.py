#!/usr/bin/env python3
"""Adds up what each device carries on the sing-box add-ons (Hysteria2, Shadowsocks 2022, TUIC), for vpn-usage.

  sbcount.py [ADDONS STATE]      (vpnsync-count.service: /etc/vpn-sync/addons /var/lib/vpn-sync/usage)

sing-box keeps no totals per user. Its API (the "api" service, sing-box 1.14 and newer) tells a client that stays
connected about every connection: a line when it starts, what it carried in each second, and its totals when it
ends. This stays connected to each add-on's sing-box and adds that up per device, in STATE/sb-<id>.json:
  {"mark": M, "users": {"phone": [from the device, to it], ...}, ...}
which vpn-usage reads as it reads Xray's statistics. The totals only grow; "mark" is new when they begin again.

An add-on is counted when ADDONS/<id>/config.json has the API in it (the service tagged vpnsync-api, on the
loopback, with its secret). That list is read again every 10 seconds and on SIGHUP: an add-on added or taken away
while this runs is followed.

Kept with the totals, so that nothing is counted twice or lost when either side starts again:
  started  which start of that sing-box the rest is from (it says, GetStartedAt)
  open     each open connection: whose, and how much of it is counted
  done     connections that ended (a client that connects again is told of those that ended since that sing-box
           last tidied its memory (Go's garbage collection: every few seconds when it's busy, or after minutes),
           at most the last 1000. So none is forgotten here by age, only when the list is longer than DONE_KEEP)
  owed     counted ahead of sing-box (between two of its readings), taken off what comes next
  cut      connections whose end came without their numbers (and they didn't follow): what they carried since
           they were last heard of isn't counted
  seen     what this start of sing-box carried that's in the totals; lost: what it carried that isn't, as its own
           total of everything says (looked at once a minute); lostbefore: the same of the starts before
  places   {device: {network: when a connection from there last began}}, for vpn-report, which works out from how many
           places a device is in use at once. Only the network (a /24, or a /48 for IPv6), for 5 minutes
Connected again to the same start of sing-box, what it lists is set against "open" and "done": what ended or went
on meanwhile counts once. A new start of sing-box: all it lists is new. The first time (no file yet), what a
sing-box that was running long before carried so far isn't counted. It's written every 10 seconds while
something changes, and when this stops.

What it can't know: what connections carried in the last second before their sing-box stopped, what ended while
this wasn't connected and that sing-box has forgotten since (its list of ended ones is emptied whenever its
memory is tidied, and that can be a moment later. When this is killed, a connection that ended just before or in
the 2 seconds until it's back can so miss all since the last write), and what sing-box drops when this is held
up for long, as it doesn't wait (its buffers and the socket's hold the news of some hundreds of connections,
more as the system lets the socket grow). The last two are in "lost", as far as
sing-box's own total shows them; the first can't be, as that sing-box is gone. And a connection's totals at its
end are what sing-box had added up when it said so: now and then that's before the last bytes one side sent (seen
on about one very short connection in a hundred, a request of 82 bytes each).
"""
import collections, http.client, ipaddress, json, os, signal, socket, struct, sys, threading, time

ADDONS = sys.argv[1] if len(sys.argv) > 1 else "/etc/vpn-sync/addons"
STATE = sys.argv[2] if len(sys.argv) > 2 else "/var/lib/vpn-sync/usage"
TAG = "vpnsync-api"
SAVE_EVERY = float(os.environ.get("VPNSYNC_COUNT_SAVE", 10))
LOOK_EVERY = float(os.environ.get("VPNSYNC_COUNT_LOOK", 60))
SCAN_EVERY = 10
LARGEST = 32 << 20               # the largest message taken (a list of some 100000 connections)
DONE_KEEP = 2048                 # ended connections remembered, however long ago (sing-box's own list has 1000 at most)
PLACES_KEEP = 300                # networks are kept this many seconds (vpn-report looks once a minute),
PLACES_MOST = 64                 # and this many of a device's
OPEN_MOST = 200000               # (a stream that never says a connection ended can't grow this without end)
NEW, UPDATE, CLOSED = 0, 1, 2

stopping = threading.Event()


def log(*a):
    print(*a, file=sys.stderr, flush=True)


# ---- protobuf, the little of it that's needed
def varint(b, i):
    v = s = 0
    while True:
        c = b[i]; i += 1; v |= (c & 127) << s; s += 7
        if c < 128: return v, i


def fields(b):
    """(number, value) of each field: a number, or the bytes of a text or a message."""
    i, n = 0, len(b)
    while i < n:
        k, i = varint(b, i)
        t = k & 7
        if t == 0: v, i = varint(b, i)
        elif t == 2:
            ln, i = varint(b, i); v = b[i:i + ln]; i += ln
            if i > n: raise ValueError("cut short")
        elif t == 1:
            if i + 8 > n: raise ValueError("cut short")
            v = b[i:i + 8]; i += 8
        elif t == 5:
            if i + 4 > n: raise ValueError("cut short")
            v = b[i:i + 4]; i += 4
        else: raise ValueError("wire type %d" % t)
        yield k >> 3, v


def number(v):
    b = bytearray()
    while v >= 128: b.append(v & 127 | 128); v >>= 7
    b.append(v)
    return bytes(b)


def signed(v):
    return v - (1 << 64) if v >= 1 << 63 else v


def frame(msg=b""):
    return b"\0" + struct.pack(">I", len(msg)) + msg


def connection(b):
    """(id, user, up, down, ended) of a Connection."""
    cid, user, up, down, ended = "", "", 0, 0, 0
    for f, v in fields(b):
        if f == 1 and isinstance(v, bytes): cid = v.decode("utf-8", "replace")
        elif f == 10 and isinstance(v, bytes): user = v.decode("utf-8", "replace")
        elif f == 13 and isinstance(v, int): ended = v
        elif f == 16 and isinstance(v, int): up = signed(v)
        elif f == 17 and isinstance(v, int): down = signed(v)
    return cid, user, up, down, bool(ended)


def came_from(b):
    """The network a Connection comes from ("" when it doesn't say): its field 6, "source", is the device's address and
    port as sing-box sees them, 203.0.113.7:51820 or [2001:db8::1]:51820."""
    src = next((v.decode("utf-8", "replace") for f, v in fields(b) if f == 6 and isinstance(v, bytes)), "")
    a = src[1:].split("]")[0] if src.startswith("[") else src.split(":")[0] if src.count(":") == 1 else src
    try:
        a = ipaddress.ip_address(a.split("%")[0])
        a = getattr(a, "ipv4_mapped", None) or a
        return str(ipaddress.ip_network("%s/%d" % (a, 24 if a.version == 4 else 48), strict=False).network_address)
    except ValueError:
        return ""


# ---- one add-on's numbers
class Counts:
    def __init__(self, aid):
        self.id, self.path = aid, os.path.join(STATE, "sb-%s.json" % aid)
        self.lock = threading.Lock()
        self.dirty, self.saved = False, 0.0
        s = None
        try:
            with open(self.path) as f: s = json.load(f)
            if not isinstance(s.get("users"), dict) or not isinstance(s.get("mark"), str): s = None
        except (OSError, ValueError, AttributeError):
            s = None
        if s is None:
            s = {"mark": os.urandom(8).hex(), "since": int(time.time()), "users": {}}
            self.dirty = True
        self.mark, self.since, self.started = s["mark"], s.get("since", 0), s.get("started")
        self.users = {u: list(v) for u, v in s["users"].items()}
        self.owed = {u: list(v) for u, v in (s.get("owed") or {}).items()}
        self.open = {c: list(v) for c, v in (s.get("open") or {}).items()}
        self.done = collections.OrderedDict((c, t) for c, t in (s.get("done") or []))
        self.cut = s.get("cut", 0)
        self.seen, self.lost, self.lostbefore = s.get("seen"), s.get("lost") or [0, 0], s.get("lostbefore") or [0, 0]
        self.looks = []
        self.late = collections.OrderedDict()          # ended without their numbers, which may still follow: as in "open"
        self.places = {}
        try:
            self.places = {u: {str(n): int(t) for n, t in v.items()} for u, v in (s.get("places") or {}).items()}
        except (AttributeError, TypeError, ValueError):
            pass

    def seen_from(self, user, net):
        """A connection of this user began just now, from that network."""
        if not user or "\t" in user or "\n" in user or not net: return
        p = self.places.setdefault(user, {})
        p[net] = int(time.time()); self.dirty = True
        if len(p) > PLACES_MOST: del p[min(p, key=p.get)]

    def forget_places(self):
        """The networks that were kept long enough go, also when nothing else is new."""
        at = time.time()
        for u in list(self.places):
            now = {n: t for n, t in self.places[u].items() if at - PLACES_KEEP < t < at + PLACES_KEEP}
            if len(now) < len(self.places[u]): self.dirty = True
            if now: self.places[u] = now
            else: del self.places[u]

    def add(self, user, up, down):
        """Into the user's totals, which never go down: what was counted ahead is owed, and taken off later."""
        if not user or "\t" in user or "\n" in user: return
        if self.seen is not None: self.seen[0] += up; self.seen[1] += down
        t = self.users.setdefault(user, [0, 0])
        o = self.owed.get(user) or [0, 0]
        for i, d in ((0, up), (1, down)):
            if d < 0: o[i] -= d
            elif d:
                p = min(o[i], d); o[i] -= p; t[i] += d - p
        if o[0] or o[1]: self.owed[user] = o
        else: self.owed.pop(user, None)
        if up or down: self.dirty = True

    def finish(self, cid):
        self.done[cid] = int(time.time())
        self.done.move_to_end(cid)
        while len(self.done) > DONE_KEEP: self.done.popitem(last=False)
        self.dirty = True

    def ended(self, cid, user, up, down):
        """A connection's totals at its end."""
        k = self.late.pop(cid, None)
        if k: self.cut -= 1
        elif cid in self.done: return
        else: k = self.open.pop(cid, None)
        if k: self.add(user or k[0], up - k[1], down - k[2])
        else: self.add(user, up, down)
        self.finish(cid)

    def vanished(self, cid):
        """An open connection that ended, without its numbers. They can still follow: a sing-box that tidied its memory
        that very moment says first that it's gone, and then its end as always."""
        self.late[cid] = self.open.pop(cid); self.cut += 1
        while len(self.late) > DONE_KEEP: self.late.popitem(last=False)
        self.finish(cid)

    def going(self, cid, user, up, down):
        """A connection that's open, with its totals so far."""
        if cid in self.done: return
        k = self.open.get(cid)
        if k: self.add(k[0], up - k[1], down - k[2]); k[1], k[2] = up, down
        else:
            if len(self.open) >= OPEN_MOST: self.vanished(next(iter(self.open)))
            self.add(user, up, down); self.open[cid] = [user, up, down]
        self.dirty = True

    def begin(self, started, listed):
        """What a stream lists first: [(id, user, up, down, ended)], from the sing-box that started at STARTED (ms)."""
        if self.started != started:
            self.cut += len(self.open); self.open = {}; self.done.clear(); self.late.clear(); self.looks = []
            self.lostbefore = [self.lostbefore[0] + self.lost[0], self.lostbefore[1] + self.lost[1]]; self.lost = [0, 0]
            if self.started is None and started < (self.since - 60) * 1000:
                # the first time, and that sing-box was there long before: what it carried so far isn't counted
                self.seen = None
                self.open = {c: [u, a, b] for c, u, a, b, e in listed if not e}
                for c, u, a, b, e in listed:
                    if e: self.finish(c)
                self.started = started; self.dirty = True
                return
            # a new start of sing-box, or one from just before this began: all it lists is new. What was open on
            # the one before was cut off, and its last second isn't known
            self.seen = [0, 0]
        now = set()
        for c, u, a, b, e in listed:
            if e: self.ended(c, u, a, b)
            else: self.going(c, u, a, b); now.add(c)
        for c in [c for c in self.open if c not in now]:
            # ended while this wasn't connected, and no longer listed: its last part isn't known
            self.vanished(c)
        self.started = started
        self.dirty = True

    def event(self, ev):
        typ, cid, con, du, dd = NEW, "", None, 0, 0
        for f, v in fields(ev):
            if f == 1 and isinstance(v, int): typ = v
            elif f == 2 and isinstance(v, bytes): cid = v.decode("utf-8", "replace")
            elif f == 3 and isinstance(v, bytes): con = v
            elif f == 4 and isinstance(v, int): du = signed(v)
            elif f == 5 and isinstance(v, int): dd = signed(v)
        if typ == UPDATE:
            k = self.open.get(cid)
            if k and (du or dd):
                self.add(k[0], du, dd); k[1] += du; k[2] += dd
        elif typ == NEW and con is not None:
            c, u, a, b, e = connection(con)
            if (c or cid) not in self.open and (c or cid) not in self.done and (c or cid) not in self.late: self.seen_from(u, came_from(con))
            if e: self.ended(c or cid, u, a, b)
            else: self.going(c or cid, u, a, b)
        elif typ == CLOSED:
            if con is not None:
                c, u, a, b, e = connection(con)
                self.ended(c or cid, u, a, b)
            elif cid in self.open: self.vanished(cid)
            # (one never heard of: nothing of it is counted, and its numbers are taken if they follow)

    def look(self, started, total):
        """sing-box's own total of everything this start of it carried, read more than a second before (each second
        brings what the connections carried in the one before): what of it isn't counted is lost. The smaller of two
        looks, as one can come while this is still taking in the second before."""
        if started != self.started or self.seen is None: return
        self.looks = (self.looks + [[total[0] - self.seen[0], total[1] - self.seen[1]]])[-2:]
        if len(self.looks) < 2: return
        for i in (0, 1):
            m = min(x[i] for x in self.looks)
            if m > self.lost[i]: self.lost[i] = m; self.dirty = True

    def save(self, force=False):
        with self.lock:
            self.forget_places()
            if not self.dirty or (not force and time.time() - self.saved < SAVE_EVERY): return
            s = {"mark": self.mark, "since": self.since, "started": self.started, "users": self.users, "owed": self.owed,
                 "cut": self.cut, "seen": self.seen, "lost": self.lost, "lostbefore": self.lostbefore,
                 "open": self.open, "done": list(self.done.items()), "places": self.places}
            text = json.dumps(s, separators=(",", ":"))
            self.dirty, self.saved = False, time.time()
        tmp = self.path + ".new"
        try:
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as f:
                f.write(text); f.flush(); os.fsync(f.fileno())
            os.replace(tmp, self.path)
        except OSError as e:
            log("%s: couldn't write %s: %s" % (self.id, self.path, e.strerror))
            with self.lock: self.dirty = True


# ---- the API, as gRPC-Web over HTTP/1.1
class Stream:
    def __init__(self, port, secret):
        self.port, self.secret, self.http, self.sock = port, secret, None, None
        self._lock, self._stopped = threading.Lock(), False

    def call(self, method, msg=b""):
        """(connection, response, socket) of a call."""
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            sock.settimeout(10); sock.connect(("127.0.0.1", self.port))
            h = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10); h.sock = sock
            h.request("POST", "/daemon.StartedService/" + method, frame(msg),
                      {"Content-Type": "application/grpc-web+proto", "X-Grpc-Web": "1", "Authorization": "Bearer " + self.secret})
            r = h.getresponse()
        except BaseException:
            sock.close(); raise
        if r.status != 200:
            h.close(); sock.close(); raise ConnectionError("HTTP %d" % r.status)
        return h, r, sock

    def first(self, method, msg=b""):
        """The first answer to a call, as {field: value}."""
        h, r, sock = self.call(method, msg)
        try:
            m = self.read(r)
            if m is None: raise ConnectionError("no answer")
            return dict(fields(m))
        finally:
            h.close(); sock.close()

    def started(self):
        v = self.first("GetStartedAt").get(1, 0)
        return v if isinstance(v, int) else 0

    def total(self):
        """sing-box's own total of what all its connections carried, (up, down)."""
        f = self.first("SubscribeStatus", b"\x08" + number(3600 * 10 ** 9))
        return tuple(signed(x) if isinstance(x, int) else 0 for x in (f.get(8, 0), f.get(9, 0)))

    def read(self, r):
        """The next message, or None at the stream's end."""
        head = r.read(5)
        if len(head) < 5: return None
        n = struct.unpack(">I", head[1:])[0]
        if n > LARGEST: raise ConnectionError("a message of %d bytes" % n)
        body = r.read(n)
        if len(body) < n: return None
        if head[0] & 0x80:
            # the end, and why
            st = [l.split(b":", 1)[1].strip() for l in body.split(b"\r\n") if l.lower().startswith(b"grpc-status:")]
            if st and st[0] != b"0":
                msg = [l.split(b":", 1)[1].strip() for l in body.split(b"\r\n") if l.lower().startswith(b"grpc-message:")]
                raise ConnectionError("sing-box says %s %s" % (st[0].decode(), msg[0].decode("utf-8", "replace") if msg else ""))
            return None
        return body

    def subscribe(self):
        # (what sing-box sends while this is held up, on a busy machine, waits in the socket as far as the system
        # lets it grow; what doesn't fit, sing-box drops, and that shows as lost)
        h, r, s = self.call("SubscribeConnections")
        with self._lock:
            if self._stopped:
                h.close(); s.close()
                raise ConnectionError("stopped")
            self.http, self.sock = h, s
            # (a stream with nothing to say says nothing: no time limit on it. A sing-box that stops closes it)
            s.settimeout(None)
        return r

    def shutdown(self):
        """From another thread: the stream ends, and its reader goes on."""
        with self._lock:
            self._stopped = True
            s = self.sock
        if s:
            try: s.shutdown(socket.SHUT_RDWR)
            except OSError: pass

    def close(self):
        with self._lock:
            h, s, self.http, self.sock = self.http, self.sock, None, None
        if h: h.close()
        if s: s.close()


def listed(m):
    out, reset = [], False
    for f, v in fields(m):
        if f == 1:
            con = dict(fields(v)).get(3) if isinstance(v, bytes) else None
            if isinstance(con, bytes): out.append(connection(con))
        elif f == 2 and isinstance(v, int): reset = bool(v)
    return out, reset


class Follower(threading.Thread):
    """One add-on: stays connected, and connects again after a break (1 s, then longer, up to 30 s)."""

    def __init__(self, counts, port, secret):
        super().__init__(daemon=True)
        self.c, self.key, self.stream = counts, (port, secret), Stream(port, secret)
        self.quit = threading.Event()
        self.said = ""

    def say(self, text):
        if text != self.said: log("%s: %s" % (self.c.id, text)); self.said = text

    def stop(self):
        self.quit.set(); self.stream.shutdown()

    def run(self):
        self.wait = 1
        while not self.quit.is_set() and not stopping.is_set():
            try:
                self.follow()
            except Exception as e:
                # (anything: a thread that ended here would stay listed, and never be started again)
                if not self.quit.is_set():
                    self.say("can't read sing-box's API (%s)" % (e.strerror if isinstance(e, OSError) and e.strerror else e or type(e).__name__))
            finally:
                self.stream.close()
            if self.quit.wait(self.wait): break
            self.wait = min(self.wait * 2, 30)

    def follow(self):
        before = self.stream.started()
        r = self.stream.subscribe()
        m = self.stream.read(r)
        if m is None: raise ConnectionError("the stream ended at once")
        first, reset = listed(m)
        if not reset: raise ValueError("the stream didn't begin with its list")
        # (a sing-box that started again in between: its list would be taken for the other one's)
        if self.stream.started() != before: return
        with self.c.lock: self.c.begin(before, first)
        self.say("counting"); self.wait = 1
        while True:
            m = self.stream.read(r)
            if m is None: return
            with self.c.lock:
                for f, v in fields(m):
                    if f == 1: self.c.event(v)


# ---- which add-ons, and the main loop
def wanted():
    """{id: (port, secret)} of the add-ons whose sing-box has the API."""
    out = {}
    try: names = sorted(os.listdir(ADDONS))
    except OSError: return out
    for aid in names:
        p = os.path.join(ADDONS, aid, "config.json")
        if not os.path.isfile(os.path.join(ADDONS, aid + ".conf")) or not os.path.isfile(p): continue
        try:
            with open(p) as f: c = json.load(f)
            for s in c.get("services") or []:
                if s.get("tag") == TAG and s.get("type") == "api" and s.get("secret"):
                    out[aid] = (int(s["listen_port"]), s["secret"])
        except (OSError, ValueError, TypeError, AttributeError, KeyError):
            pass
    return out


def look(followers):
    """What each sing-box says it carried in all, against what's counted (Counts.look)."""
    got = []
    for f in followers:
        try:
            st = f.stream.started(); t = f.stream.total()
            if f.stream.started() == st: got.append((f, st, t))
        except Exception:
            pass
    if got and not stopping.wait(1.5):
        for f, st, t in got:
            with f.c.lock: f.c.look(st, t)


def keep_going(following):
    """Saves what's due, and starts again a follower whose thread has ended (it shouldn't, but it must not stay listed dead)."""
    for aid, f in list(following.items()):
        f.c.save()
        if not f.is_alive() and not stopping.is_set():
            log("%s: counting had stopped, starting it again" % aid)
            following[aid] = Follower(f.c, *f.key); following[aid].start()


def main():
    os.umask(0o077)
    following = {}
    scan = threading.Event()
    signal.signal(signal.SIGTERM, lambda *a: stopping.set())
    signal.signal(signal.SIGINT, lambda *a: stopping.set())
    signal.signal(signal.SIGHUP, lambda *a: scan.set())
    last = looked = 0.0
    while not stopping.is_set():
        if scan.is_set() or time.time() - last >= SCAN_EVERY:
            scan.clear(); last = time.time()
            want = wanted()
            for aid in list(following):
                if want.get(aid) != following[aid].key:
                    following[aid].stop(); following[aid].join(5); following[aid].c.save(True); del following[aid]
                    log("%s: no longer counted here" % aid)
            for aid, (port, secret) in want.items():
                if aid not in following:
                    following[aid] = Follower(Counts(aid), port, secret); following[aid].start()
        if time.time() - looked >= LOOK_EVERY:
            looked = time.time(); look(list(following.values()))
        keep_going(following)
        stopping.wait(1)
    for f in following.values(): f.stop()
    for f in following.values(): f.join(5); f.c.save(True)


if __name__ == "__main__":
    main()
