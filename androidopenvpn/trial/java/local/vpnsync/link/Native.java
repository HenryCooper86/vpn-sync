package local.vpnsync.link;

/** The other library, androidtunnel/'s, under the name that it's found by: for trying both in one process. */
public final class Native {
    static { System.loadLibrary("vpnsync-tunnel"); }
    private Native() {}
    public static native int start(int kind, int fd, String settings, Object protector);
    public static native int stats(int handle, long[] into);
    public static native int networkChanged(int handle);
    public static native int stop(int handle);
}
