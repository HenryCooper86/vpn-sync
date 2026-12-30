package local.vpnsync.link;

/** What the app's Native.kt is to Java. */
class Native {
    static native int start(int kind, int fd, String settings, Object protector);
    static native int stats(int handle, long[] into);
    static native int networkChanged(int handle);
    static native int stop(int handle);
}
