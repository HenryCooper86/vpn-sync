package local.vpnsync.link;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.concurrent.atomic.AtomicInteger;

/** Run by jni_test.go: XrayTrial LIBRARY SETTINGS FD... : Xray asks protect later on too, from threads that Java doesn't know. Its server says nothing. */
public class XrayTrial {
    public static class Service {
        final AtomicInteger here = new AtomicInteger(), elsewhere = new AtomicInteger();
        final Thread starter = Thread.currentThread();
        volatile boolean answer = true;
        public boolean protect(int fd) {
            (Thread.currentThread() == starter ? here : elsewhere).incrementAndGet();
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
        int[] fds = Arrays.stream(a, 2, a.length).mapToInt(Integer::parseInt).toArray();
        int n = 0;
        long[] s = new long[3];
        ok("settings that aren't", Native.start(3, fds[n++], "{}", new Service()), -2);
        ok("a name for an address", Native.start(3, fds[n++], settings.replace("127.0.0.1", "vpn.example.org"), new Service()), -3);
        ok("no protector", Native.start(3, fds[n++], settings, null), -5);
        Service no = new Service(); no.answer = false;
        ok("protect says no", Native.start(3, fds[n++], settings, no), -5);

        while (n + 1 < fds.length) {
            Service service = new Service();
            int h = Native.start(3, fds[n++], settings, service);
            ok("it's up", h > 0, true);
            ok("asked here", service.here.get(), 1);
            ok("a second one", Native.start(3, fds[n++], settings, new Service()), -6);
            for (int i = 0; i < 200 && service.elsewhere.get() == 0; i++) Thread.sleep(50);
            ok("asked elsewhere", service.elsewhere.get() > 0, true);
            System.gc();
            ok("the network changed", Native.networkChanged(h), 0);
            ok("asked here again", service.here.get(), 2);
            service.answer = false;
            ok("without a socket", Native.networkChanged(h), -5);
            ok("it's still up", Native.stats(h, s) + " " + Arrays.toString(s), "0 [0, 0, 0]");
            service.answer = true;
            ok("the next one", Native.networkChanged(h), 0);
            ok("stopped", Native.stop(h), 0);
            int asked = service.here.get() + service.elsewhere.get();
            Thread.sleep(100);
            ok("not asked any more", service.here.get() + service.elsewhere.get(), asked);
            ok("gone", Native.stats(h, s) + " " + Native.networkChanged(h) + " " + Native.stop(h), "-7 -7 -7");
        }
        System.out.println(fails == 0 ? "ALL WELL" : fails + " FAILED");
        System.exit(fails == 0 ? 0 : 1);
    }
}
