package local.vpnsync.link

import java.io.Closeable
import kotlinx.coroutines.delay
import local.vpnsync.tr

/**
 * One OpenVPN connection, from its start until it's stopped: what its library asks for, and what it said last. The other
 * types' tun is there before they begin; here the server says what it should be like, so until then there is another one
 * ([meanwhile]), which nobody reads from: as with the others, nothing goes past the VPN from the moment it's put up, also
 * when the server never answers.
 *
 * The library calls on a thread of its own. Nothing here waits for a lock of [AndroidTunnel]'s: whoever stops the connection
 * holds that one, and waits for a call that is under way.
 */
internal class OpenVpnLink(
    private val apps: LinkProfile.Apps,
    /** How long it may take to be connected ([ProfileCheck.patience]): also anew, before that counts as no answer. */
    private val patience: Long,
    private val meanwhile: Closeable,
    /** Keeps a socket out of the VPN; false: Android doesn't let this app. */
    private val keepOut: (Int) -> Boolean,
    /** Makes a tun in place of the one there is, and gives its number away; null: Android doesn't let this app. */
    private val make: (TunSpec) -> Int?,
    /** Milliseconds that the device was awake for. */
    private val awake: () -> Long,
) : OpenVpnNative.Calls {
    /** Why it ended by itself: the library's code, or null while it hasn't. */
    @Volatile var over: Int? = null; private set
    /** Since when it isn't connected any more and tries again, on [awake]'s clock; null while it is, or never was. */
    @Volatile private var lost: Long? = null
    @Volatile private var connected = false
    /** It's being stopped: no tun is made any more, which would take the place of the next connection's. */
    @Volatile private var stopped = false

    private val last = LongArray(3)

    override fun protect(socket: Int): Boolean = keepOut(socket)

    override fun establish(tun: OpenVpnNative.Tun): Int {
        if (stopped) return -1
        val number = make(TunSpec.of(tun, apps)) ?: return -1
        // (the new one is there: nothing gets out in between)
        meanwhile.close()
        return number
    }

    override fun event(what: Int) {
        when {
            what < 0 -> over = what
            what == OpenVpnNative.CONNECTED -> { connected = true; lost = null }
            what == OpenVpnNative.RECONNECTING && connected && lost == null -> lost = awake()
        }
    }

    /**
     * The library's figures as [LinkStats] wants them, or a code. A connection that has ended by itself is [Native.ENDED] once
     * it's known why ([over]), a moment after the library first says so. One that has been trying again for longer than a
     * connection takes has no answer: the library goes on naming the last one from before.
     */
    @Synchronized fun stats(into: LongArray, ask: (LongArray) -> Int): Int {
        if (over != null) return Native.ENDED
        val code = ask(last)
        if (code != 0 && code != Native.ENDED) return code
        last.copyInto(into)
        if (lost?.let { awake() - it >= patience } == true) into[2] = 0
        return 0
    }

    /** Stops it with [stop], the library's, and gives its last code back. */
    fun stop(stop: () -> Int): Int {
        stopped = true
        var code = stop()
        // (a call to Android that takes this long is stuck; it's waited for once more, since the next connection can't begin before)
        if (code == OpenVpnNative.NOT_YET) code = stop()
        meanwhile.close()
        return code
    }
}

/**
 * What a code of [OpenVpnNative] is to the person. Where a new profile helps it's [LinkFailed.Why.Profile], which offers one. The sentences
 * go for a phone and a TV alike; without one it's said in the usual words for the reason.
 */
internal fun openVpnFailed(code: Int): LinkFailed = when (code) {
    OpenVpnNative.PROFILE -> LinkFailed(LinkFailed.Why.Profile)
    OpenVpnNative.SERVER_CERTIFICATE -> LinkFailed(LinkFailed.Why.Profile, sentence =
        tr("What answered couldn't prove that it's your server, so VPN Sync didn't connect. If the server was set up anew, this device needs a new profile. A wrong date on this device can be the reason too."))
    OpenVpnNative.OUR_CERTIFICATE, OpenVpnNative.LOGIN -> LinkFailed(LinkFailed.Why.Profile, sentence =
        tr("The server doesn't accept this device's OpenVPN profile any more. It needs a new one."))
    OpenVpnNative.NOTHING_IN_COMMON -> LinkFailed(LinkFailed.Why.Other, sentence =
        tr("The server's OpenVPN is set up in a way that VPN Sync can't use. Updating the server may help, or choose another type to connect."))
    OpenVpnNative.SERVER_ENDED -> LinkFailed(LinkFailed.Why.Other, sentence = tr("The server ended the connection. Connect again."))
    else -> LinkFailed(LinkFailed.Why.Other)
}

/** For how long nothing may have come from the server after the device slept, before it's asked anew: from then on it may have forgotten the device. */
internal const val SILENT_MS = 120_000L
/** How often it's looked whether the device slept; the wait stands still while it does, and wakes nothing. */
internal const val SLEPT_LOOK_MS = 2_000L

/**
 * OpenVPN's own timers stand still while the device sleeps, so after a long sleep it would take a while to notice that the
 * connection is dead: it's told to connect anew at once. [asleep]: for how long the device has slept, all in all. [answered]:
 * when the server last answered, by [now]'s clock, or 0. It goes on for as long as it isn't cancelled.
 */
internal suspend fun reconnectAfterSleep(asleep: () -> Long, now: () -> Long, answered: () -> Long, reconnect: () -> Unit) {
    var before = asleep()
    while (true) {
        delay(SLEPT_LOOK_MS)
        val all = asleep()
        if (all - before < 1_000) continue
        before = all
        val last = answered()
        if (last > 0 && now() - last > SILENT_MS) reconnect()
    }
}
