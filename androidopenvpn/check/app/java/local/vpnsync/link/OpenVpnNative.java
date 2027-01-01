package local.vpnsync.link;

/** What the library looks for, as ../../../../../../README.md has it. The apps have this in Kotlin. */
public final class OpenVpnNative {
    static { System.loadLibrary("vpnsync-openvpn"); }
    private OpenVpnNative() {}

    public interface Calls {
        boolean protect(int socket);
        int establish(Tun tun);
        void event(int what);
    }

    public static final class Tun {
        public final String[] addresses, routes, dns, search;
        public final int mtu;
        public final boolean ipv6, besides;
        public Tun(String[] addresses, String[] routes, String[] dns, String[] search, int mtu, boolean ipv6, boolean besides) {
            this.addresses = addresses; this.routes = routes; this.dns = dns; this.search = search;
            this.mtu = mtu; this.ipv6 = ipv6; this.besides = besides;
        }
    }

    public static native int start(byte[] profile, Calls calls);
    public static native int stats(int handle, long[] into);
    public static native int reconnect(int handle);
    public static native int stop(int handle);
}
