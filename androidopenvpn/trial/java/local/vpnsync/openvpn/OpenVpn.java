package local.vpnsync.openvpn;

/** What jni/openvpn.cpp has, which says how it's used. */
public final class OpenVpn {
    static { System.loadLibrary("vpnsync-openvpn"); }
    private OpenVpn() {}

    /** Called on the thread that is in {@link #run}. What they throw counts as a no. */
    public interface Calls {
        boolean protect(int socket);
        /** The tun, detached: the library closes it. Or -1. */
        int establish(String[] addresses, String[] routes, String[] excluded, String[] dns, String[] search, int mtu, boolean ipv4, boolean ipv6);
        void event(String name, boolean error, boolean fatal);
    }

    public static native long open(byte[] profile, Calls calls);
    public static native int run(long handle);
    public static native void stop(long handle);
    public static native void reconnect(long handle, int seconds);
    public static native void pause(long handle);
    public static native void resume(long handle);
    public static native long[] counters(long handle);
    public static native void close(long handle);
}
