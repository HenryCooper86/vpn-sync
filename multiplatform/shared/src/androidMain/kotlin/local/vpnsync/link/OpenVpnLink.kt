package local.vpnsync.link

import kotlinx.coroutines.delay
import local.vpnsync.tr

/**
 * One OpenVPN connection, from its start until it's stopped: what its library asks for, and what it said last. The other
 * types' tun is there before they begin; here the server says what it should be like, so until then there is another one
 * ([first]), which nobody reads from: as with the others, nothing goes past the VPN from the moment it's put up, also
 * when the server never answers.
 *
 * It's the same again when the connection was up and then ends for good, as it does when the server's certificate is another
 * one: the library closes its tun, but there is a second number of it here ([held]), so it stays until the connection is stopped,
 * and nobody reads from it. (Another empty one wouldn't do: Android takes about 2 ms to put one in the place of another.)
 * So it isn't only a server that falls silent that lets nothing out, as with the other types. A first connection that fails for
 * good is just over; [hold] says that this isn't one, as it was connected before the system ended the app.
 *
 * The library calls on a thread of its own. Nothing here waits for a lock of [OneTunnel]'s: whoever stops the connection
 * holds that one, and waits for a call that is under way.
 */
internal class OpenVpnLink(
    /** Which apps the library's tun is for: those of the first one. */
    private val apps: LinkProfile.Apps,
    /** How long it may take to be connected ([ProfileCheck.patience]): also anew, before that counts as no answer. */
    private val patience: Long,
    /** The first one, which is there already. */
    first: OwnTun,
    private val hold: Boolean = false,
    /** Keeps a socket out of the VPN; false: Android doesn't let this app. */
    private val keepOut: (Int) -> Boolean,
    /** Makes a tun in place of the one there is ([Place.tun]). */
    private val make: (TunSpec, still: () -> Boolean) -> OwnTun?,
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

    /** This app's own number of the tun that is there: the empty one, then the library's. */
    private val lock = Any()
    private var held: OwnTun? = first
    private fun letGo() { synchronized(lock) { held.also { held = null } }?.close() }
    /** It has ended for good, and its tun lets nothing out all the same. */
    val holds: Boolean get() = over != null && synchronized(lock) { held != null } && (connected || hold)

    private val last = LongArray(3)

    override fun protect(socket: Int): Boolean = keepOut(socket)

    override fun establish(tun: OpenVpnNative.Tun): Int {
        val made = make(TunSpec.of(tun, apps)) { !stopped } ?: return -1
        val mine = try { made.again() } catch (e: Exception) { made.close(); throw e }
        // (the new one is there before the old one goes. Android itself takes a few milliseconds to change over, in which
        // something can get outside: only its own block prevents that)
        val (wanted, old) = synchronized(lock) { if (stopped) false to null else (true to held).also { held = mine } }
        if (!wanted) { mine.close(); made.close(); return -1 }
        old?.close()
        return made.detach()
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
     * it's known why ([over]), a moment after the library first says so, unless its place is kept ([holds]). One that has been
     * trying again for longer than a connection takes has no answer: the library goes on naming the last one from before.
     */
    @Synchronized fun stats(into: LongArray, ask: (LongArray) -> Int): Int {
        if (over != null) {
            if (!holds) return Native.ENDED
            last.copyInto(into); into[2] = 0
            return 0
        }
        val code = ask(last)
        if (code != 0 && code != Native.ENDED) return code
        last.copyInto(into)
        if (lost?.let { awake() - it >= patience } == true) into[2] = 0
        return 0
    }

    /** Stops it with [stop], the library's, and gives its code back. After [OpenVpnNative.NOT_YET] a call to Android is stuck. */
    fun stop(stop: () -> Int): Int {
        synchronized(lock) { stopped = true }
        val code = stop()
        letGo()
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

/** The same of a connection that was up, and whose place is kept: never without a sentence, as the usual words are about one that didn't start. */
internal fun openVpnOver(code: Int): LinkFailed =
    openVpnFailed(code).let { if (it.sentence != null) it else LinkFailed(it.why, sentence = tr("The VPN connection broke off for good. Connect again.")) }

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
