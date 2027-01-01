package local.vpnsync.ovpncheck;

import android.content.Intent;
import android.net.VpnService;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.system.Os;
import android.system.OsConstants;
import android.util.Log;
import java.io.File;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import local.vpnsync.link.Native;
import local.vpnsync.link.OpenVpnNative;

/**
 * What check/emulator.sh asks for, one thing after the other. What it finds is in logcat under "ovpncheck": a line for each
 * thing, beginning with "ok" or "BAD", and "DONE" at the end. Nothing of a profile is ever said.
 */
public final class CheckService extends VpnService {
    static final ExecutorService one = Executors.newSingleThreadExecutor();
    static Session now;

    static void say(String s) { Log.i("ovpncheck", s); }
    static void check(boolean good, String s) { say((good ? "ok " : "BAD ") + s); }

    @Override public int onStartCommand(Intent i, int flags, int id) {
        String what = i == null ? null : i.getStringExtra("do");
        if (what != null) one.execute(() -> {
            try { act(what, i); } catch (Throwable t) { say("BAD " + what + " threw " + t); }
            say("DONE " + what);
        });
        return START_NOT_STICKY;
    }

    void act(String what, Intent i) throws Exception {
        String name = i.getStringExtra("profile"), web = i.getStringExtra("web");
        byte[] profile = name == null ? null : Files.readAllBytes(new File(getFilesDir(), name).toPath());
        int n = i.getIntExtra("n", 10), ms = i.getIntExtra("ms", 20_000);
        switch (what) {
            case "up": now = new Session(profile, null); check(now.await(1, ms), "up: " + now.told()); break;
            case "down": check(now.stop() == 0, "down: " + now.told()); now = null; break;
            case "get": { String got = soon(web, ms); check(got.startsWith("200") != i.getBooleanExtra("dead", false), "get: " + got); break; }
            case "told": say("ok told: " + now.told()); break;
            case "wait": check(now.await(i.getIntExtra("for", 1), ms), "wait: " + now.told()); break;
            case "reconnect": reconnect(ms, i.getBooleanExtra("dead", false)); break;
            case "loop": loop(profile, web, n); break;
            case "busy": busy(profile, n); break;
            case "ends": ends(profile, i.getIntExtra("code", 0), ms); break;
            case "what": what(profile, ms); break;
            case "early": early(profile); break;
            case "inside": inside(profile, Files.readAllBytes(new File(getFilesDir(), i.getStringExtra("ends")).toPath())); break;
            case "throws": throwing(profile); break;
            case "numbers": numbers(profile); break;
            case "both": both(profile, web, i.getStringExtra("settings"), i.getStringExtra("web2"), n); break;
            case "ipv6": ipv6(profile, i.getStringExtra("to")); break;
            case "speed": speed(profile, web); break;
            default: say("BAD ? " + what);
        }
    }

    /** dead: there's no network, so nothing may come of it. */
    void reconnect(int ms, boolean dead) throws Exception {
        now.forget();
        long t = SystemClock.elapsedRealtime();
        int code = OpenVpnNative.reconnect(now.handle);
        boolean up = now.await(1, ms); // (only said after a "reconnecting", which may have come before this: TCP notices by itself)
        check(code == 0 && up != dead && now.times(-1) == 0, "reconnect in " + (SystemClock.elapsedRealtime() - t) + " ms: " + now.told());
    }

    /** Up, something fetched, down; and as many files and threads as before. */
    void loop(byte[] profile, String web, int n) throws Exception {
        round(profile, web); // (what a first time leaves for good, such as the threads of Android's own calls)
        Thread.sleep(1000);
        int[] before = left();
        int good = 0; long slowest = 0;
        for (int k = 1; k <= n; k++) {
            long t = round(profile, web);
            if (t >= 0) good++;
            slowest = Math.max(slowest, t);
        }
        Thread.sleep(1500);
        int[] after = left();
        check(good == n, "rounds: " + good + " of " + n + ", the slowest up in " + slowest + " ms");
        check(after[0] <= before[0] && after[1] <= before[1] && after[2] == 0, "left: files " + before[0] + " -> " + after[0] + ", threads " + before[1] + " -> " + after[1] + ", tuns " + after[2]);
    }
    /** How long until it was up, or -1. */
    long round(byte[] profile, String web) throws Exception {
        long t = SystemClock.elapsedRealtime();
        Session s = new Session(profile, null);
        boolean up = s.await(1, 20_000);
        long took = SystemClock.elapsedRealtime() - t;
        String got = up ? soon(web, 8000) : "-";
        int code = s.stop();
        boolean good = up && got.startsWith("200") && code == 0 && left()[2] == 0;
        if (!good || took > 3000) say("round: number " + s.handle + ", up " + up + " in " + took + " ms, get " + got + ", stopped " + code + " in " + s.stopMs + " ms, " + s.told());
        return good ? took : -1;
    }

    /** Up and down again while other programs send and fetch as much as goes through: stop() has to come back. */
    void busy(byte[] profile, int n) throws Exception {
        int good = 0, up = 0; long slowest = 0;
        for (int k = 1; k <= n; k++) {
            Session s = new Session(profile, null);
            if (s.await(1, 20_000)) up++;
            Thread.sleep(37 * k % 400);
            int code = s.stop();
            slowest = Math.max(slowest, s.stopMs);
            if (code == 0) good++;
            else { say("BAD busy " + k + ": number " + s.handle + ", stopped " + code + " in " + s.stopMs + " ms, " + s.told()); break; }
        }
        check(good == n && up == n && left()[2] == 0, "busy: " + up + " up and " + good + " stopped of " + n + ", the slowest in " + slowest + " ms");
    }

    /** With a profile that doesn't lead anywhere: ends with this code by itself (0: goes on trying, until it's stopped). */
    void ends(byte[] profile, int code, int ms) throws Exception {
        Session s = new Session(profile, null);
        if (s.handle < 0) { check(s.handle == code, "ends: refused at once with " + s.handle); return; }
        boolean ended = s.await(-1, ms);
        if (code == 0) check(!ended && s.times(1) == 0, "ends: still trying after " + ms + " ms");
        else {
            check(ended && s.last() == code, "ends: " + s.told());
            check(OpenVpnNative.reconnect(s.handle) == -8 && OpenVpnNative.stats(s.handle, new long[3]) == -8 && new Session(profile, null).handle == -6, "ends: it's there until it's stopped");
        }
        check(s.stop() == 0 && s.stopMs < 1000, "ends: stopped in " + s.stopMs + " ms, " + s.told());
        check(left()[2] == 0, "ends: no tun left");
    }

    /** What comes of a profile, without a view on it. */
    void what(byte[] profile, int ms) throws Exception {
        Session s = new Session(profile, null);
        if (s.handle < 0) { say("refused at once, " + s.handle); return; }
        long to = SystemClock.elapsedRealtime() + ms;
        while (SystemClock.elapsedRealtime() < to && s.times(1) == 0 && s.times(-1) == 0) Thread.sleep(50);
        if (s.times(1) > 0) Thread.sleep(300);
        say((s.times(-1) > 0 ? "over, " + s.last() : s.times(1) > 0 ? "up" : "still trying") + ": " + s.told());
        s.stop();
    }

    /** stop() at each moment of a connection. */
    void early(byte[] profile) throws Exception {
        say("" + Arrays.toString(left()));
        int bad = 0, n = 0; long slowest = 0;
        for (int round = 0; round < 3; round++)
            for (int us : new int[] {0, 100, 300, 600, 1000, 2000, 3000, 4000, 5000, 7000, 10_000, 15_000, 20_000, 30_000, 50_000, 80_000, 150_000, 300_000}) {
                Session s = new Session(profile, null);
                TimeUnit.MICROSECONDS.sleep(us);
                int code = s.stop();
                int told = s.count();
                Thread.sleep(10);
                n++; slowest = Math.max(slowest, s.stopMs);
                if (s.handle < 0 || code != 0 || s.count() != told || s.times(-1) != 0 || left()[2] != 0) { bad++; say("after " + us + " us: " + code + ", " + s.told()); }
            }
        check(bad == 0, "early: " + (n - bad) + " of " + n + " stopped, the slowest in " + slowest + " ms");
        say("" + Arrays.toString(left()));
    }

    /** stop() while a callback is running: from another thread, and from the callback itself. */
    void inside(byte[] profile, byte[] ends) throws Exception {
        for (String where : new String[] {"protect", "establish", "event"}) {
            // the callback goes on for a second, and stop() waits for it
            Session s = new Session(profile, where + "-slow");
            check(s.in.await(20, TimeUnit.SECONDS), "inside " + where + ": there");
            int code = s.stop();
            check(code == 0 && s.stopMs > 300 && s.stopMs < 3000 && left()[2] == 0, "inside " + where + ", from another thread: " + code + " in " + s.stopMs + " ms, " + s.told());
            // it doesn't come back for longer than stop() waits
            s = new Session(profile, where + "-stuck");
            s.in.await(20, TimeUnit.SECONDS);
            code = s.stop();
            int busy = new Session(profile, null).handle;
            check(code == -15 && s.stopMs < 6000 && busy == -6, "inside " + where + ", stuck: " + code + " in " + s.stopMs + " ms, a second one " + busy);
            s.out.countDown();
            Thread.sleep(300);
            check(s.stop() == -7 && left()[2] == 0, "inside " + where + ", stuck: gone by itself afterwards, " + s.told());
            // the callback says it itself
            s = new Session(profile, where + "-stop");
            s.in.await(20, TimeUnit.SECONDS);
            Thread.sleep(500);
            check(s.inner == -15 && s.stop() == -7 && left()[2] == 0, "inside " + where + ", by the callback itself: " + s.inner + ", " + s.told());
        }
        // the core has ended by itself, and stop() is said in the very call that tells so
        Session s = new Session(ends, "last-stop");
        check(s.await(-1, 20_000), "inside the last event: there");
        Thread.sleep(300);
        check(s.inner == 0 && s.stop() == -7 && left()[2] == 0, "inside the last event, by the callback itself: " + s.inner + ", " + s.told());
        s = new Session(profile, null);
        check(s.await(1, 20_000) && s.stop() == 0, "inside: a new one goes on as ever");
    }

    /** Exceptions out of each callback: Java's own, and one that the runtime makes out of a signal. */
    void throwing(byte[] profile) throws Exception {
        for (String how : new String[] {"-throw", "-null"}) {
            Session s = new Session(profile, "protect" + how);
            check(!s.await(1, 5000) && s.times(-1) == 0 && s.stop() == 0, "throws in protect" + how + ": " + s.told());
            s = new Session(profile, "establish" + how);
            check(s.await(-1, 10_000) && s.last() == -4 && s.stop() == 0, "throws in establish" + how + ": " + s.told());
            s = new Session(profile, "event" + how);
            check(s.await(1, 10_000) && s.stop() == 0, "throws in event" + how + ": " + s.told());
        }
        Session s = new Session(profile, "protect-no");
        check(!s.await(1, 5000) && s.times(-1) == 0 && s.stop() == 0 && s.protects > 1, "protect says no: " + s.protects + " tries, " + s.told());
        s = new Session(profile, "establish-no");
        check(s.await(-1, 10_000) && s.last() == -4 && s.stop() == 0, "establish says no: " + s.told());
    }

    void numbers(byte[] profile) throws Exception {
        long[] f = {5, 5, 5};
        check(OpenVpnNative.stop(12345) == -7 && OpenVpnNative.stats(12345, f) == -7 && OpenVpnNative.reconnect(12345) == -7 && f[0] == 5, "numbers: none with this one");
        check(OpenVpnNative.start(null, null) == -2 && OpenVpnNative.start(new byte[0], new Session(null, null)) == -2, "numbers: nothing to start");
        check(OpenVpnNative.start(new byte[1_000_000], new Session(null, null)) == -2, "numbers: too long to be a profile");
        Session s = new Session(profile, null);
        check(new Session(profile, null).handle == -6, "numbers: a second one is refused");
        s.await(1, 20_000);
        check(OpenVpnNative.stats(s.handle, new long[2]) == -1 && OpenVpnNative.stats(s.handle, null) == -1, "numbers: no room for the figures");
        int[] codes = new int[8];
        Thread[] all = new Thread[8];
        for (int k = 0; k < 8; k++) { int j = k; all[k] = new Thread(() -> codes[j] = OpenVpnNative.stop(s.handle)); all[k].start(); }
        for (Thread t : all) t.join();
        boolean good = true, once = false;
        for (int c : codes) { good &= c == 0 || c == -7; once |= c == 0; }
        check(good && once && s.stop() == -7, "numbers: stopped by eight at once: " + Arrays.toString(codes));
    }

    /** OpenVPN, then the Go library's WireGuard at once, and round again: two runtimes in this one process. */
    void both(byte[] profile, String web, String file, String web2, int n) throws Exception {
        String settings = new String(Files.readAllBytes(new File(getFilesDir(), file).toPath()), StandardCharsets.US_ASCII);
        int good = 0;
        for (int k = 1; k <= n; k++) {
            boolean first = round(profile, web) >= 0;
            ParcelFileDescriptor tun = new Builder().setSession("wg").addAddress("10.77.0.2", 32).addRoute("10.77.0.0", 24).setMtu(1280).setBlocking(true).establish();
            int h = Native.start(1, tun.detachFd(), settings, this);
            String got = h > 0 ? soon(web2, 8000) : "-";
            boolean npe = false;
            try { nothing().length(); } catch (NullPointerException e) { npe = true; } // (a signal, with Go's handlers there)
            int code = Native.stop(h);
            if (first && h > 0 && got.startsWith("200") && npe && code == 0) good++;
            else say("both " + k + ": openvpn " + first + ", wireguard " + h + " " + got + ", stopped " + code + ", null check " + npe);
        }
        check(good == n, "both: " + good + " of " + n);
    }

    /** What becomes of IPv6 while the server has none: as the library asks for it, and with all of it routed into the tun. */
    void ipv6(byte[] profile, String to) throws Exception {
        String before = reach(to);
        check(before.startsWith("reached"), "ipv6, without the VPN: " + before);
        for (String how : new String[] {"as it comes", "routed"}) {
            Session s = new Session(profile, how.equals("routed") ? "establish-all6" : null);
            boolean up = s.await(1, 20_000);
            Thread.sleep(500);
            String got = reach(to);
            check(up && !got.startsWith("reached"), "ipv6, " + how + ": " + got + "; " + s.told());
            s.stop();
        }
    }
    static String reach(String to) {
        long t = SystemClock.elapsedRealtime();
        String at = "";
        try (Socket s = new Socket()) {
            try { s.connect(new InetSocketAddress(to, 8001), 5000); at = "reached"; } catch (Exception e) { at = "nothing (" + e.getMessage() + ")"; }
        } catch (Exception e) { at = "?"; }
        return at + " after " + (SystemClock.elapsedRealtime() - t) + " ms";
    }

    void speed(byte[] profile, String web) throws Exception {
        Session s = new Session(profile, null);
        s.await(1, 20_000);
        soon(web, 8000);
        String at = web.split("/")[0];
        for (int k = 0; k < 5; k++) {
            long t = SystemClock.elapsedRealtimeNanos(), c = android.os.Process.getElapsedCpuTime();
            String got = get(at + "/100000000");
            double sec = (SystemClock.elapsedRealtimeNanos() - t) / 1e9;
            say("ok speed: " + got + ", " + Math.round(800 / sec) + " Mbit/s, CPU " + (android.os.Process.getElapsedCpuTime() - c) + " ms");
        }
        s.stop();
    }

    static String nothing() { return System.nanoTime() == 0 ? "" : null; }

    /** What the web server says, which is the address it sees; over a socket of the app's own that isn't protected. */
    static String get(String web) {
        String[] at = web.split("[:/]", 3);
        try (Socket s = new Socket()) {
            s.setSoTimeout(8000);
            s.connect(new InetSocketAddress(at[0], Integer.parseInt(at[1])), 3000);
            s.getOutputStream().write(("GET /" + (at.length > 2 ? at[2] : "") + " HTTP/1.0\r\n\r\n").getBytes());
            byte[] some = new byte[1 << 16], head = null; long all = 0;
            for (int k; (k = s.getInputStream().read(some)) > 0; all += k) if (head == null) head = Arrays.copyOf(some, k);
            String t = head == null ? "" : new String(head, StandardCharsets.ISO_8859_1);
            return t.length() < 12 ? "nothing" : t.substring(9, 12) + " " + all + " bytes";
        } catch (Exception e) { return "nothing (" + e.getClass().getSimpleName() + ")"; }
    }
    /** (Android sends through the tun only a moment after establish() has returned) */
    static String soon(String web, int ms) throws InterruptedException {
        long t = SystemClock.elapsedRealtime();
        String got;
        do { got = get(web); if (got.startsWith("200")) break; Thread.sleep(25); } while (SystemClock.elapsedRealtime() - t < ms);
        return got + " after " + (SystemClock.elapsedRealtime() - t) + " ms";
    }

    /** Files, threads and tuns that are open in this process. */
    static int[] left() {
        File[] fds = new File("/proc/self/fd").listFiles();
        int tuns = 0;
        for (File f : fds) try { if (Os.readlink(f.getPath()).contains("tun")) tuns++; } catch (Exception e) { }
        return new int[] {fds.length, new File("/proc/self/task").list().length, tuns};
    }

    final class Session implements OpenVpnNative.Calls {
        volatile int handle;
        final String odd;
        final CountDownLatch in = new CountDownLatch(1), out = new CountDownLatch(1), known = new CountDownLatch(1);
        private final List<Integer> events = new ArrayList<>();
        volatile int protects, tuns, inner = 99;
        volatile long stopMs;
        volatile String tun = "";

        Session(byte[] profile, String odd) {
            this.odd = odd == null ? "" : odd;
            if (profile == null) return;
            handle = OpenVpnNative.start(profile, this);
            known.countDown();
        }
        int stop() {
            long t = SystemClock.elapsedRealtime();
            int code = OpenVpnNative.stop(handle);
            stopMs = SystemClock.elapsedRealtime() - t;
            return code;
        }
        /** Until this was said since forget(); -1: any code that says it's over. */
        synchronized boolean await(int what, long ms) throws InterruptedException {
            long to = SystemClock.elapsedRealtime() + ms;
            while (times(what) == 0) {
                long rest = to - SystemClock.elapsedRealtime();
                if (rest <= 0) return false;
                wait(rest);
            }
            return true;
        }
        synchronized int times(int what) { int k = 0; for (int e : events) if (what < 0 ? e < 0 : e == what) k++; return k; }
        synchronized int last() { return events.isEmpty() ? 0 : events.get(events.size() - 1); }
        synchronized int count() { return events.size() + protects + tuns; }
        synchronized void forget() { events.clear(); }
        synchronized String told() {
            long[] f = new long[3];
            int code = OpenVpnNative.stats(handle, f);
            return "events " + events + ", protected " + protects + ", tuns " + tuns + " " + tun
                + (code != 0 ? ", stats " + code : ", in " + f[0] + " out " + f[1] + " answered " + (f[2] == 0 ? "never" : System.currentTimeMillis() - f[2] + " ms ago"));
        }
        private boolean odd(String where) {
            if (!odd.startsWith(where + "-")) return false;
            in.countDown();
            try {
                known.await();
                if (odd.endsWith("-slow")) Thread.sleep(1000);
                if (odd.endsWith("-stuck")) out.await();
            } catch (InterruptedException e) { }
            if (odd.endsWith("-stop")) inner = OpenVpnNative.stop(handle);
            if (odd.endsWith("-throw")) throw new IllegalStateException("on purpose");
            if (odd.endsWith("-null")) nothing().length();
            return odd.endsWith("-no");
        }
        @Override public boolean protect(int socket) {
            protects++;
            return !odd("protect") && CheckService.this.protect(socket);
        }
        @Override public int establish(OpenVpnNative.Tun t) {
            tuns++;
            tun = Arrays.toString(t.addresses) + " routes " + Arrays.toString(t.routes) + " dns " + Arrays.toString(t.dns) + " search " + Arrays.toString(t.search)
                + " mtu " + t.mtu + (t.ipv6 ? " ipv6" : "") + (t.besides ? " besides" : "");
            if (odd("establish")) return -1;
            Builder b = new Builder().setSession("check").setMtu(t.mtu).setBlocking(true);
            for (String a : t.addresses) b.addAddress(a.split("/")[0], Integer.parseInt(a.split("/")[1]));
            if (odd.endsWith("all6")) b.addRoute("::", 0);
            for (String a : t.routes) b.addRoute(a.split("/")[0], Integer.parseInt(a.split("/")[1]));
            for (String a : t.dns) b.addDnsServer(a);
            for (String a : t.search) b.addSearchDomain(a);
            if (t.besides) b.allowFamily(OsConstants.AF_INET).allowFamily(OsConstants.AF_INET6);
            ParcelFileDescriptor p = b.establish();
            return p == null ? -1 : p.detachFd();
        }
        @Override public void event(int what) {
            synchronized (this) { events.add(what); notifyAll(); }
            if (what < 0) odd("last"); else odd("event");
        }
    }
}
