package local.vpnsync.link

import java.io.Closeable
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** A tun that is this app's: closed by it, or given away. */
internal interface OwnTun : Closeable {
    /** Its number, which is someone else's to close from now on. */
    fun detach(): Int
    /** Another number of the same tun, which is there until both are closed. Throws when this process has none left. */
    fun again(): OwnTun
}

/** The VPN service, as far as a tunnel needs it ([TunnelService]). */
internal interface Place {
    /** How often the VPN was taken from it, or it ended: a tunnel made at another number than now is over. */
    val ends: Int
    /**
     * Makes a tun in place of the one there is; null when this app isn't let, or it isn't wanted any more by the time there
     * is one ([still]): it's gone again then. Throws what Android throws.
     */
    fun tun(spec: TunSpec, still: () -> Boolean = { true }): OwnTun?
    fun protect(socket: Int): Boolean
    val keptOn: Boolean
    val blocks: Boolean
}

/** [Native]'s functions. */
internal interface GoLibrary {
    fun start(kind: Int, fd: Int, settings: String, protector: Any): Int
    fun stats(handle: Int, into: LongArray): Int
    fun networkChanged(handle: Int): Int
    fun stop(handle: Int): Int
}

/** [OpenVpnNative]'s. */
internal interface OpenVpnLibrary {
    fun start(profile: ByteArray, calls: OpenVpnNative.Calls): Int
    fun stats(handle: Int, into: LongArray): Int
    fun reconnect(handle: Int): Int
    fun stop(handle: Int): Int
}

/** What [OneTunnel] needs of the system. */
internal interface Around {
    fun allowed(): Boolean
    /** The VPN service, started; null when it doesn't come. */
    suspend fun come(): Place?
    /** Has it go, and waits for that. */
    suspend fun leave()
    val goLibrary: GoLibrary
    val openVpn: OpenVpnLibrary
    /** Milliseconds that the device was awake for. */
    fun awake(): Long
    /** Says when the device is on another network, for as long as it isn't cancelled ([followNetworks]). */
    suspend fun networks(cuts: Boolean, changed: () -> Int)
    /** Says when the device has slept too long ([reconnectAfterSleep]). */
    suspend fun sleeps(answered: () -> Long, reconnect: () -> Unit)
    fun say(what: String)
}

/**
 * The one tunnel there may be, of whichever type, in one of the two libraries, and what comes one after the other: up, down, and
 * what it's like. [AndroidTunnel] says who does what; everything that is Android's is in [Around] and [Place].
 */
internal class OneTunnel(private val io: CoroutineScope) {
    /** A library that a tunnel is in, with the number it has there. The codes are the library's; [Native]'s for what both have. */
    private interface Core {
        fun stats(into: LongArray): Int
        /** Why it ended by itself, where the library says that. */
        fun why(): LinkFailed? = null
        /** The same, of one that was up and whose place is kept ([OpenVpnLink.holds]). */
        fun over(): LinkFailed? = null
        fun stop(): Int
        /** Tells the library what happens to the device, for as long as the tunnel is up. */
        suspend fun follow()
    }

    /** A tunnel that is up. [at]: what [Place.ends] was when it was made. */
    private class Up(val core: Core, val around: Around, val place: Place, val at: Int, val following: Job) {
        val over: Boolean get() = place.ends != at
    }

    private val turn = Mutex()
    @Volatile private var running: Up? = null
    /**
     * Under [turn]: asks the library once more to let go of a connection that it couldn't stop, since a call to Android was
     * stuck, and gives its code back. A tun that such a call makes after all would take the place of the next tunnel's, of whatever type.
     */
    private var stuck: (() -> Int)? = null

    suspend fun up(ready: Ready, around: Around, hold: Boolean): Unit = turn.withLock {
        if (!around.allowed()) throw LinkFailed(LinkFailed.Why.NotAllowed)
        if (running != null) takeDown()
        stuck?.let {
            val code = it()
            if (code == OpenVpnNative.NOT_YET) { around.say("the last one is still stuck"); throw LinkFailed(LinkFailed.Why.Other) }
            stuck = null
        }
        try { bringUp(ready, around, hold) } catch (e: Exception) { around.leave(); throw e }
    }

    private suspend fun bringUp(ready: Ready, around: Around, hold: Boolean) {
        val place = around.come() ?: throw LinkFailed(LinkFailed.Why.Other)
        val at = place.ends
        val tun = place.tun(ready.tun) ?: throw LinkFailed(LinkFailed.Why.NotAllowed)
        val core = if (ready.kind == Ready.OPENVPN) openVpn(ready, around, place, tun, hold) else goCore(ready, around, place, tun)
        running = Up(core, around, place, at, io.launch { core.follow() })
    }

    private fun goCore(ready: Ready, around: Around, place: Place, tun: OwnTun): Core {
        val library = around.goLibrary
        // (the library's from here on, and closed by it whatever comes)
        val handle = library.start(ready.kind, tun.detach(), ready.settings, place)
        if (handle < 0) { around.say("the tunnel didn't start: $handle"); throw LinkFailed(whyOf(handle)) }
        return object : Core {
            override fun stats(into: LongArray) = library.stats(handle, into)
            override fun stop() = library.stop(handle)
            override suspend fun follow() = around.networks(cuts = ready.kind == Native.XRAY) { library.networkChanged(handle) }
        }
    }

    /** [tun]: the empty one that is there until the server has said what its own should be like. */
    private fun openVpn(ready: Ready, around: Around, place: Place, tun: OwnTun, hold: Boolean): Core {
        val library = around.openVpn
        val link = OpenVpnLink(ready.tun.apps, ready.patience, tun, hold, keepOut = place::protect, make = place::tun, awake = around::awake)
        val handle = try {
            val code = library.start(ready.settings.encodeToByteArray(), link)
            if (code < 0) { around.say("the tunnel didn't start: $code"); throw openVpnFailed(code) }
            code
        } catch (e: Throwable) { tun.close(); throw e }
        return object : Core {
            private var said = false
            override fun stats(into: LongArray) = link.stats(into) { library.stats(handle, it) }
            override fun why() = link.over?.let { around.say("it ended: $it"); openVpnFailed(it) }
            override fun over() = if (!link.holds) null else link.over?.let { if (!said) { said = true; around.say("it ended: $it; nothing gets out") }; openVpnOver(it) }
            override fun stop() = link.stop { library.stop(handle) }.also { if (it == OpenVpnNative.NOT_YET) stuck = { library.stop(handle) } }
            override suspend fun follow() {
                coroutineScope {
                    launch { around.networks(cuts = true) { library.reconnect(handle) } }
                    launch { around.sleeps(answered = { LongArray(3).also { library.stats(handle, it) }[2] }) { around.say("after sleep: ${library.reconnect(handle)}") } }
                }
            }
        }
    }

    suspend fun down(): Unit = turn.withLock { if (running != null) takeDown() }

    suspend fun stats(): LinkStats? {
        val up = running?.takeIf { !it.over } ?: return null
        val figures = LongArray(3)
        val code = up.core.stats(figures)
        if (code == Native.ENDED) {
            // (asked first: taking it down ends the service too. Android ending it is a reason of its own, whatever the library makes of that)
            val why = if (up.over) null else up.core.why()
            turn.withLock { if (running === up) takeDown() }
            if (why != null) throw why
        }
        if (code == Native.ENDED || code == Native.NONE) return null
        return LinkStats(figures[0], figures[1], figures[2], keptOn = up.place.keptOn, blocks = up.place.blocks, over = up.core.over())
    }

    /** The service was told that it's no longer the VPN, or is going: see [Place.ends]. */
    fun over() { io.launch { turn.withLock { if (running?.over == true) takeDown() } } }

    /** Under [turn]: down, and the service gone with it. */
    private suspend fun takeDown() {
        val up = running ?: return
        up.following.cancel()
        // (it waits for a word of another network that is under way)
        val code = up.core.stop()
        running = null
        up.around.say("down: $code")
        up.around.leave()
    }
}
