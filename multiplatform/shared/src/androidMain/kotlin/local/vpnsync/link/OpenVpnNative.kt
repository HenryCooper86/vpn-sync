package local.vpnsync.link

/**
 * The library with OpenVPN: androidopenvpn/, whose README.md says what goes in, what comes back and which threads may wait
 * for which. It looks this class, [Calls] and [Tun] up by their names as it's loaded, with every member they have here, and
 * isn't loaded when one is missing. Nothing of this belongs on the main thread.
 */
internal object OpenVpnNative {
    init { System.loadLibrary("vpnsync-openvpn") }

    /** What the library asks and says, on its own thread, one call after the other. An exception is a no. */
    interface Calls {
        /** Before each socket is used: VpnService.protect(socket). */
        fun protect(socket: Int): Boolean
        /** Makes the tun: its number, which is the library's from then on, or -1. */
        fun establish(tun: Tun): Int
        /** [CONNECTED], [RECONNECTING], or a code below 0: it's over, and this is the last call. */
        fun event(what: Int)
    }

    /** What the tun is to be like, as the server said. */
    class Tun(
        /** "10.8.0.2/24" */
        @JvmField val addresses: Array<String>,
        /** "0.0.0.0/0"; what is left out on purpose is already taken out of them. */
        @JvmField val routes: Array<String>,
        /** "1.1.1.1" */
        @JvmField val dns: Array<String>,
        /** "example.com" */
        @JvmField val search: Array<String>,
        @JvmField val mtu: Int,
        /** The server gave an IPv6 address. */
        @JvmField val ipv6: Boolean,
        /** Not everything is to use the VPN: the rest goes its usual way. */
        @JvmField val besides: Boolean,
    )

    const val CONNECTED = 1
    const val RECONNECTING = 2

    /** The connection's number, above 0, or a code below 0. [profile] is the text of a file with the keys in it. */
    @JvmStatic external fun start(profile: ByteArray, calls: Calls): Int
    /** 0, and [into] (three or more) has bytes received, bytes sent, and when the server last answered; or a code, and it's as it was. */
    @JvmStatic external fun stats(handle: Int, into: LongArray): Int
    /** The device is on another network. 0 or a code. */
    @JvmStatic external fun reconnect(handle: Int): Int
    /** 0 or a code. Waits for a call that is under way. */
    @JvmStatic external fun stop(handle: Int): Int

    /** Nothing, but the library is there after it. Throws a [LinkageError] on a device it isn't built for. */
    fun load() {}

    // (-1, -7 and -8 are what they are in [Native])
    /** The profile isn't taken. */
    const val PROFILE = -2
    const val NO_TUN = -4
    /** There is another connection still. */
    const val BUSY = -6
    /** The server's certificate isn't one that the profile takes. */
    const val SERVER_CERTIFICATE = -10
    /** The server doesn't take the profile's. */
    const val OUR_CERTIFICATE = -11
    const val NOTHING_IN_COMMON = -12
    const val LOGIN = -13
    const val SERVER_ENDED = -14
    /** Told to stop, but a call is still under way: it goes by itself as soon as that returns. */
    const val NOT_YET = -15
}
