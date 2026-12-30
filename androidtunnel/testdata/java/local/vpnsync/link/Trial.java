package local.vpnsync.link;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CountDownLatch;

/** Run by jni_test.go: Trial LIBRARY SETTINGS KIND FD... : each descriptor is a tun, for one start. The server answers. */
public class Trial {
    static native int elsewhere(Object protector, int fd);

    /** As VpnService has it, with more than one "protect". */
    public static class Service {
        final List<Integer> asked = new ArrayList<>();
        volatile Thread by;
        boolean answer = true;
        RuntimeException broken;
        CountDownLatch entered, go;
        public boolean protect(java.net.Socket s) { throw new AssertionError("not this one"); }
        public boolean protect(int fd) {
            by = Thread.currentThread();
            asked.add(fd);
            if (entered != null) { entered.countDown(); try { go.await(); } catch (InterruptedException e) { throw new RuntimeException(e); } }
            if (broken != null) throw broken;
            return answer;
        }
    }

    static int fails = 0;
    static void ok(String what, Object got, Object want) {
        if (!got.equals(want)) { fails++; System.out.println("FAIL " + what + ": " + got + ", not " + want); }
    }

    public static void main(String[] a) throws Exception {
        System.load(a[0]);
        String settings = Files.readString(Path.of(a[1]));
        int kind = Integer.parseInt(a[2]);
        int[] fds = Arrays.stream(a, 3, a.length).mapToInt(Integer::parseInt).toArray();
        int n = 0;
        long[] s = new long[3];

        ok("nothing is up", Native.stats(1, s) + " " + Native.networkChanged(1) + " " + Native.stop(1) + " " + Native.stop(0), "-7 -7 -7 -7");
        ok("no settings", Native.start(kind, fds[n++], null, new Service()), -2);
        ok("settings that aren't", Native.start(kind, fds[n++], "PrivateKey = x", new Service()), -2);
        ok("no protector", Native.start(kind, fds[n++], settings, null), -5);
        ok("one that can't protect", Native.start(kind, fds[n++], settings, "a string"), -5);
        ok("no such type", Native.start(77, fds[n++], settings, new Service()), -9);
        ok("no tun", Native.start(kind, -1, settings, new Service()), -4);
        Service no = new Service(); no.answer = false;
        ok("protect says no", Native.start(kind, fds[n++], settings, no), -5);
        Service broken = new Service(); broken.broken = new IllegalStateException("on purpose");
        ok("protect throws", Native.start(kind, fds[n++], settings, broken), -5);

        Service yes = new Service();
        int h = Native.start(kind, fds[n++], settings, yes);
        ok("it's up", h > 0, true);
        ok("asked", yes.asked.size(), 2);
        ok("on this thread", yes.by, Thread.currentThread());
        ok("a second one", Native.start(kind, fds[n++], settings, new Service()), -6);
        for (int i = 0; i < 200 && s[2] == 0; i++) { ok("stats", Native.stats(h, s), 0); Thread.sleep(50); }
        ok("the server answered " + Arrays.toString(s), Math.abs(s[2] - System.currentTimeMillis()) < 20_000 && s[0] > 0 && s[1] > 0, true);
        try { Native.stats(h, new long[2]); ok("too few numbers", "nothing", "an exception"); } catch (ArrayIndexOutOfBoundsException e) { /* as it should */ }
        ok("the network changed", Native.networkChanged(h) + " " + yes.asked.size(), "0 4");
        System.gc();
        ok("after a collection", Native.networkChanged(h) + " " + yes.asked.size(), "0 6");

        // stopped, twice, while protect is being asked: both wait for it
        yes.entered = new CountDownLatch(1); yes.go = new CountDownLatch(1);
        int[] got = new int[3];
        Thread change = new Thread(() -> got[0] = Native.networkChanged(h)); change.start();
        yes.entered.await();
        Thread one = new Thread(() -> got[1] = Native.stop(h)), two = new Thread(() -> got[2] = Native.stop(h));
        one.start(); two.start();
        one.join(300); two.join(300);
        ok("they wait", one.isAlive() && two.isAlive(), true);
        ok("none starts meanwhile", Native.start(kind, fds[n++], settings, new Service()), -6);
        yes.go.countDown();
        change.join(); one.join(); two.join();
        ok("changed and stopped", Arrays.toString(got), "[0, 0, 0]");
        ok("stopped", Native.stats(h, s) + " " + Native.networkChanged(h) + " " + Native.stop(h), "-7 -7 -7");

        // a thread that Java doesn't know: known for as long as it asks
        for (int i = 0; i < 20; i++) {
            Service other = new Service();
            ok("asked from elsewhere", elsewhere(other, 5) + " " + other.asked, "1 [5]");
            ok("by another thread", other.by != Thread.currentThread(), true);
            other.by.join(5000);
            ok("which Java forgets again", other.by.isAlive(), false);
            other.broken = new IllegalStateException("on purpose");
            ok("which throws", elsewhere(other, 6), 0);
        }

        // again and again, each with a number of its own
        int last = h;
        while (n < fds.length) {
            Service again = new Service();
            int g = Native.start(kind, fds[n++], settings, again);
            ok("once more", g > last, true);
            ok("the old number", Native.stop(last), -7);
            ok("stopped again", Native.stop(g), 0);
            last = g;
        }
        System.out.println(fails == 0 ? "ALL WELL" : fails + " FAILED");
        System.exit(fails == 0 ? 0 : 1);
    }
}
