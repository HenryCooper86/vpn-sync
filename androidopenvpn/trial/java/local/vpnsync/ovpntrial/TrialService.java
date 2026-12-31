package local.vpnsync.ovpntrial;

import android.content.Intent;
import android.net.VpnService;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.system.Os;
import android.util.Log;
import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import local.vpnsync.link.Native;
import local.vpnsync.openvpn.OpenVpn;

/** Everything the trial does, one thing after the other on one thread; the results are in logcat under "ovpntrial". */
public final class TrialService extends VpnService {
    static final ExecutorService one = Executors.newSingleThreadExecutor();
    static Session now;

    static void say(String s) { Log.i("ovpntrial", s); }

    @Override public int onStartCommand(Intent i, int flags, int id) {
        String what = i == null ? null : i.getStringExtra("do");
        if (what != null) one.execute(() -> {
            try { act(what, i); } catch (Throwable t) { say("THREW " + t); }
            say("DONE " + what);
        });
        return START_NOT_STICKY;
    }
    @Override public void onRevoke() { say("revoked"); Session s = now; if (s != null) OpenVpn.stop(s.handle); }

    void act(String what, Intent i) throws Exception {
        String profile = i.getStringExtra("profile");
        String web = i.getStringExtra("web");
        switch (what) {
            case "up": now = new Session(profile, null); now.start(); say("up: " + now.await(40_000)); say(now.told()); break;
            case "down": say("down: " + now.end()); now = null; say(left()); break;
            case "get": say("get: " + get(web)); say(now.told()); break;
            case "look": look(i.getStringExtra("name")); break;
            case "stats": say(now.told()); break;
            case "left": say(left()); break;
            case "reconnect": now.connected = false; OpenVpn.reconnect(now.handle, 0); say("reconnect: " + now.await(40_000)); say(now.told()); break;
            case "pause": OpenVpn.pause(now.handle); break;
            case "resume": now.connected = false; OpenVpn.resume(now.handle); say("resume: " + now.await(40_000)); say(now.told()); break;
            case "wait": say("wait: " + now.await(i.getIntExtra("ms", 60_000))); say(now.told()); break;
            case "loop": loop(profile, web, i.getIntExtra("n", 10)); break;
            case "refused": { // how it ends, and when
                Session s = new Session(profile, null);
                long t = SystemClock.elapsedRealtime();
                if (s.handle == 0) { say("refused: not even opened"); break; }
                s.start();
                s.thread.join(i.getIntExtra("ms", 60_000));
                say("refused: " + (s.thread.isAlive() ? "still trying" : "ended with " + s.code) + " after " + (SystemClock.elapsedRealtime() - t) + " ms, connected " + s.connected);
                say(s.told()); say(s.end()); break;
            }
            case "throw": { // exceptions out of each call: Java's own, and ART's null checks, which are signals
                Session s = new Session(profile, i.getStringExtra("in"));
                s.start();
                say("throw in " + s.bad + ": connected " + s.await(12_000) + ", " + s.told());
                say(s.end()); break;
            }
            case "taken": { // another tun takes this one's place, as another VPN app does, and nobody tells the core
                Session s = new Session(profile, null);
                s.start(); s.await(40_000);
                long c0 = cpu(); Thread.sleep(5000); long c1 = cpu();
                ParcelFileDescriptor other = new Builder().setSession("other").addAddress("10.99.0.2", 32).addRoute("10.99.0.0", 24).establish();
                Thread.sleep(1000);
                long c2 = cpu(); Thread.sleep(5000); long c3 = cpu();
                say("taken: CPU in 5 s before " + (c1 - c0) + " ms, after " + (c3 - c2) + " ms; " + s.told());
                say("taken: " + s.end()); other.close(); say(left()); break;
            }
            case "both": both(profile, web, i.getStringExtra("settings"), i.getStringExtra("web2"), i.getIntExtra("n", 5), i.getBooleanExtra("openvpn", true), i.getIntExtra("connect", 8000)); break;
            default: say("? " + what);
        }
    }

    void loop(String profile, String web, int n) throws Exception {
        say("before: " + left());
        int good = 0;
        for (int k = 1; k <= n; k++) {
            Session s = new Session(profile, null);
            long t = SystemClock.elapsedRealtime();
            s.start();
            boolean up = s.await(40_000);
            long took = SystemClock.elapsedRealtime() - t;
            String got = up ? soon(web) : "-";
            if (took > 1000) say("slow: " + s.events);
            String end = s.end();
            if (up && got.startsWith("200")) good++;
            say("round " + k + ": up " + up + " in " + took + " ms, get " + got + ", " + end + ", " + left());
        }
        say("loop: " + good + "/" + n + " good");
        Thread.sleep(2000);
        say("after: " + left());
    }

    /** OpenVPN, then the Go library's WireGuard at once, and round again: both runtimes in this one process. */
    void both(String profile, String web, String file, String web2, int n, boolean first, int connect) throws Exception {
        String settings = new String(Files.readAllBytes(new File(getFilesDir(), file).toPath()), StandardCharsets.US_ASCII);
        say("before: " + left());
        for (int k = 1; k <= n; k++) {
            connectMs = connect;
            boolean up = false; String got = "-", end = "-";
            if (first) {
                Session s = new Session(profile, null);
                s.start();
                up = s.await(40_000);
                got = up ? soon(web) : "-";
                end = s.end();
            }
            long t = SystemClock.elapsedRealtime();
            ParcelFileDescriptor tun = new Builder().setSession("wg").addAddress("10.77.0.2", 32).addRoute("10.77.0.0", 24).setMtu(1280).setBlocking(true).establish();
            int h = Native.start(1, tun.detachFd(), settings, this);
            String got2 = h > 0 ? soon(web2) : "-";
            long took = SystemClock.elapsedRealtime() - t;
            long[] f = new long[3];
            int st = Native.stats(h, f);
            // a crash on purpose that ART has to catch by signal, with Go's handlers installed
            boolean npe = false; try { nothing().length(); } catch (NullPointerException e) { npe = true; }
            say("both " + k + ": openvpn " + up + " " + got + ", " + end + "; wireguard " + h + " " + got2 + " in " + took + " ms, stats " + st + " " + Arrays.toString(f) + ", stop " + Native.stop(h) + ", npe caught " + npe + "; " + left());
        }
        connectMs = 8000;
        Thread.sleep(2000);
        say("after: " + left());
    }

    static long cpu() { return android.os.Process.getElapsedCpuTime(); }

    static String nothing() { return System.nanoTime() == 0 ? "" : null; }

    void look(String name) {
        long t = SystemClock.elapsedRealtime();
        try { say("look: " + InetAddress.getAllByName(name).length + " addresses in " + (SystemClock.elapsedRealtime() - t) + " ms"); }
        catch (Exception e) { say("look: none, " + (SystemClock.elapsedRealtime() - t) + " ms"); }
    }

    /** What the web server says, which is the address it sees; a socket of the app's own, not protected. */
    static int connectMs = 8000;
    static String from = "";

    static String get(String web) {
        String[] at = web.split("[:/]", 3);
        try (Socket s = new Socket()) {
            s.setSoTimeout(8000);
            s.connect(new InetSocketAddress(at[0], Integer.parseInt(at[1])), connectMs);
            from = s.getLocalAddress().getHostAddress();
            s.getOutputStream().write(("GET /" + (at.length > 2 ? at[2] : "") + " HTTP/1.0\r\n\r\n").getBytes());
            byte[] all = s.getInputStream().readAllBytes();
            String t = new String(all, StandardCharsets.ISO_8859_1);
            String body = t.substring(t.indexOf("\r\n\r\n") + 4);
            return t.substring(9, 12) + " " + (body.length() < 60 ? body.trim() : body.length() + " bytes");
        } catch (Exception e) { return "nothing (" + e.getClass().getSimpleName() + ")"; }
    }

    /** (Android sends what this app sends through the tun only a moment after establish() has returned) */
    static String soon(String web) throws InterruptedException {
        long t = SystemClock.elapsedRealtime();
        String got; int tries = 0;
        do { got = get(web); tries++; if (got.startsWith("200")) break; Thread.sleep(25); } while (SystemClock.elapsedRealtime() - t < 8000);
        return got + " (try " + tries + ", " + (SystemClock.elapsedRealtime() - t) + " ms)";
    }

    static String left() {
        Map<String, Integer> kinds = new TreeMap<>();
        File[] fds = new File("/proc/self/fd").listFiles();
        for (File f : fds) {
            String to; try { to = Os.readlink(f.getPath()); } catch (Exception e) { continue; }
            String k = to.startsWith("socket:") ? "socket" : to.equals("/dev/tun") ? "tun" : to.startsWith("anon_inode:") ? to.substring(11) : null;
            if (k != null) kinds.merge(k, 1, Integer::sum);
        }
        return "fds " + fds.length + " " + kinds + ", threads " + new File("/proc/self/task").list().length;
    }

    static String blockedSignals() {
        try (BufferedReader r = new BufferedReader(new FileReader("/proc/thread-self/status"))) {
            for (String l; (l = r.readLine()) != null; ) if (l.startsWith("SigBlk")) return l.substring(7).trim();
        } catch (Exception e) { return "?"; }
        return "?";
    }

    final class Session implements OpenVpn.Calls {
        final long handle;
        final Thread thread;
        final String bad;
        final List<String> events = new ArrayList<>();
        volatile boolean connected;
        volatile int protects, refusedProtects, tuns, code = -99;
        volatile String tun = "", mask = "";

        Session(String file, String bad) throws Exception {
            this.bad = bad;
            handle = OpenVpn.open(Files.readAllBytes(new File(getFilesDir(), file).toPath()), this);
            thread = new Thread(() -> code = OpenVpn.run(handle), "openvpn");
        }
        void start() { if (handle != 0) thread.start(); else say("not opened"); }
        boolean await(long ms) throws InterruptedException {
            long to = SystemClock.elapsedRealtime() + ms;
            while (!connected && thread.isAlive() && SystemClock.elapsedRealtime() < to) Thread.sleep(20);
            return connected;
        }
        String end() throws InterruptedException {
            if (handle == 0) return "never opened";
            long t = SystemClock.elapsedRealtime();
            OpenVpn.stop(handle);
            thread.join(20_000);
            boolean stuck = thread.isAlive();
            if (!stuck) OpenVpn.close(handle);
            return (stuck ? "STUCK" : "ended " + code) + " in " + (SystemClock.elapsedRealtime() - t) + " ms";
        }
        String told() {
            synchronized (events) {
                return "counters " + Arrays.toString(OpenVpn.counters(handle)) + ", protected " + protects + " (refused " + refusedProtects + "), tuns " + tuns + " " + tun + ", events " + events + ", blocked signals " + mask;
            }
        }
        private void maybe(String where) {
            if (bad == null || !bad.startsWith(where)) return;
            if (bad.endsWith("-null")) nothing().length();
            if (bad.endsWith("-gc")) { for (int k = 0; k < 20; k++) { byte[][] a = new byte[200][]; for (int j = 0; j < 200; j++) a[j] = new byte[10_000]; System.gc(); } return; }
            throw new IllegalStateException("on purpose");
        }
        @Override public boolean protect(int socket) {
            mask = blockedSignals();
            maybe("protect");
            boolean ok = TrialService.this.protect(socket);
            protects++; if (!ok) refusedProtects++;
            return ok;
        }
        @Override public int establish(String[] a, String[] r, String[] x, String[] d, String[] s, int mtu, boolean v4, boolean v6) {
            maybe("establish");
            tun = "addresses " + Arrays.toString(a) + " routes " + Arrays.toString(r) + " excluded " + Arrays.toString(x) + " dns " + Arrays.toString(d) + " mtu " + mtu + " allow4 " + v4 + " allow6 " + v6;
            Builder b = new Builder().setSession("trial").setMtu(mtu > 0 ? mtu : 1500);
            for (String n : a) b.addAddress(n.split("/")[0], Integer.parseInt(n.split("/")[1]));
            for (String n : r) b.addRoute(n.split("/")[0], Integer.parseInt(n.split("/")[1]));
            for (String n : d) b.addDnsServer(n);
            for (String n : s) b.addSearchDomain(n);
            ParcelFileDescriptor p = b.establish();
            if (p == null) return -1;
            tuns++;
            return p.detachFd();
        }
        @Override public void event(String name, boolean error, boolean fatal) {
            synchronized (events) { events.add(name + (fatal ? "!!" : error ? "!" : "")); if (events.size() > 40) events.remove(0); }
            say("event " + name + (fatal ? " (fatal)" : error ? " (error)" : ""));
            if (name.equals("CONNECTED")) connected = true;
            if (name.equals("RECONNECTING") || name.equals("DISCONNECTED")) connected = false;
            maybe("event");
        }
    }
}
