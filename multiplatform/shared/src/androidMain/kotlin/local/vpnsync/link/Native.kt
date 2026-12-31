package local.vpnsync.link

/**
 * The library with every VPN type that is written in Go: androidtunnel/, whose README.md says what goes in, what comes back
 * and which threads may wait for which. The names here are what it is found by. Nothing of this belongs on the main thread.
 */
internal object Native {
    init { System.loadLibrary("vpnsync-tunnel") }

    /** The tunnel's number, above 0, or a code below 0. [fd] is the library's from here on, whatever comes back. */
    @JvmStatic external fun start(kind: Int, fd: Int, settings: String, protector: Any): Int
    /** 0, and [into] (three or more) has bytes received, bytes sent, and when the server last answered; or a code, and it's as it was. */
    @JvmStatic external fun stats(handle: Int, into: LongArray): Int
    /** 0 or a code. */
    @JvmStatic external fun networkChanged(handle: Int): Int
    /** 0 or a code. */
    @JvmStatic external fun stop(handle: Int): Int

    /** Nothing, but the library is there after it. Throws a [LinkageError] on a device it isn't built for. */
    fun load() {}

    const val WIREGUARD = 1
    const val AMNEZIAWG = 2
    /** Reality, Hysteria2 and Shadowsocks: the settings say which. */
    const val XRAY = 3

    const val NO_ADDRESS = -3
    /** The tun is gone, as when another VPN app takes over; the tunnel still has to be stopped. */
    const val ENDED = -8
    /** (stopped already, or never there) */
    const val NONE = -7
}

/** What a code of [Native.start] is to the person. (protect saying no is [LinkFailed.Why.Other]: the next try asks Android whether this app may.) */
internal fun whyOf(code: Int): LinkFailed.Why = if (code == Native.NO_ADDRESS) LinkFailed.Why.NoName else LinkFailed.Why.Other
