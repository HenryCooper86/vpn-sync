package local.vpnsync.link

import java.io.Closeable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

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
    /** The library for [Ready.kind], loaded. Throws a LinkageError. */
    fun load(kind: Int)
    /** This app's own name, and the number that an app has now; null when it isn't installed. */
    val own: String
    fun number(app: String): Int?
    /** The profiles come from someone else ([ProfileCheck.problemFromOutside]). */
    val fromOutside: Boolean
    val names: Names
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

        /** It was connected and isn't now, with a tun that lets nothing out ([OpenVpnLink.shut]). The rest is only for such a one. */
        val shut: Boolean get() = false
        /** [stop], but the tun stays. */
        fun quit(): Int = stop()
        /** What the tun takes. */
        val takes: Takes? get() = null
        /** The tun, which is the caller's from now on. */
        fun give(): OwnTun? = null
    }

    /** Nothing but a tun that nobody reads. */
    private class Empty(private var tun: OwnTun?, override val takes: Takes) : Core {
        override fun stats(into: LongArray) = Native.NONE
        override fun stop(): Int { give()?.close(); return 0 }
        override suspend fun follow() {}
        override fun quit() = 0
        override fun give(): OwnTun? = tun.also { tun = null }
    }

    /** A tunnel that is up. [at]: what [Place.ends] was when it was made. */
    private class Up(val core: Core, val around: Around, val place: Place, val at: Int, val following: Job?, closed: Boolean = false) {
        val over: Boolean get() = place.ends != at
        /** There is no library in it (any more), only the tun, which stays until there's another in its place, or [down]. */
        @Volatile var closed = closed
        /** Why that is so: what went wrong last. */
        @Volatile var failed: LinkFailed? = null
        val shut: Boolean get() = !over && (closed || core.shut)
    }

    private val turn = Mutex()
    @Volatile private var running: Up? = null
    /**
     * Under [turn]: asks the library once more to let go of a connection that it couldn't stop, since a call to Android was
     * stuck, and gives its code back. A tun that such a call makes after all would take the place of the next tunnel's, of whatever type.
     */
    private var stuck: (() -> Int)? = null

    /** Whether one that was connected isn't now, and its tun is there all the same: nothing gets out, and nothing through. */
    val shut: Boolean get() = running?.shut == true

    // MARK: from a profile

    /** Ends with [callOff]. */
    @Volatile private var wanted: Job? = null
    private fun calledOff() = LinkFailed(LinkFailed.Why.Dismissed)

    /** [connect] or [shutAgain], as it is under way, isn't wanted any more: it waits for no name, and starts nothing from here on. */
    fun callOff() { wanted?.cancel() }

    /** [what] is told how long it's wanted. (That begins with the call, before anything is left to another thread.) */
    private suspend fun <T> whileWanted(what: suspend (Job) -> T): T {
        val mine = Job(); wanted = mine
        return withContext(io.coroutineContext.minusKey(Job)) { what(mine) }
    }

    /**
     * [profile] up in the place of what there is, for as long as it's wanted. What let nothing out until now goes on so, whatever comes of this,
     * and so does OpenVPN that was connected before the system ended the app ([LinkOptions.hold]). Where that was so and another VPN app takes
     * over on the way, it ends with [LinkFailed.Why.TakenOver], and Android is asked for nothing. Throws [LinkFailed].
     */
    suspend fun connect(profile: TypedProfile, options: LinkOptions, around: Around) {
        // (read before anything else. The model has only just looked whether it's still there; Android can say that it's taken on any
        // thread, so also in the microseconds between: then this is a new connection, which takes it back)
        var held = shut
        whileWanted { mine -> try {
            val shut = shut(if (options.hold && !held) empty(profile.type, options, around) else null, around, mine::isActive)
            held = held || shut
            // (the name first: it's asked for through what is up, and that stays when it isn't found. The library too: a
            // tun that nobody reads would take everything and lead nowhere)
            val ready = aside(mine) {
                val strict = strict(profile.type, around.fromOutside)
                ready(profile, options, around.own, around.fromOutside, shut, lookUp = { if (shut) around.names.outside(it, strict) else around.names.usual(it, strict) }) { around.number(it) != null }
            }
            around.load(ready.kind)
            up(ready, around, options.hold, mine::isActive, held)
            around.say("up: ${profile.type.id}")
        } catch (e: CancellationException) { throw e
        } catch (e: LinkFailed) {
            // (what went wrong after another app took over went wrong because of that)
            val why = if (held && gone && e.why != LinkFailed.Why.Dismissed) LinkFailed(LinkFailed.Why.TakenOver) else e
            around.say("not up: ${profile.type.id}, ${why.why}"); if (why.why != LinkFailed.Why.Dismissed) failed(why); throw why
        } catch (e: Exception) { throw other(e, around) } catch (e: LinkageError) { throw other(e, around) } }
    }

    /** What was there is no more, and it wasn't this that took it down: Android did, mostly for another VPN app. */
    private val gone: Boolean get() = running?.over != false

    /** (the kind of thing it was, and not its words: what they quote may be of the profile) */
    private fun other(e: Throwable, around: Around): LinkFailed {
        around.say("not up: ${e.javaClass.simpleName}")
        return LinkFailed(LinkFailed.Why.Other, e).also(::failed)
    }

    /** [LinkEngine.shutAgain]. */
    suspend fun shutAgain(type: LinkType, options: LinkOptions, around: Around): Boolean {
        val empty = empty(type, options, around) ?: return shut
        return whileWanted { mine ->
            try { shut(empty, around, mine::isActive) } catch (e: LinkFailed) { throw e } catch (e: CancellationException) { throw e } catch (e: Exception) { throw other(e, around) }
        }
    }

    /**
     * The tun that comes first where one was connected before the system ended the app. Only OpenVPN has one: the other types come back as
     * they always did, with the name looked up first and nothing in its way.
     */
    private fun empty(type: LinkType, options: LinkOptions, around: Around): TunSpec? =
        if (type == LinkType.OpenVPN) TunSpec.meanwhile(LinkProfile.chosenApps(options, around.own) { around.number(it) != null }) else null

    /**
     * What [ask] gives, which looks a name up: that can take half a minute with a name server that says nothing, and nothing ends it. So it has a thread
     * of its own, which is left to itself as soon as nobody wants it any more ([mine]), or after [LOOK_UP_MS].
     */
    private suspend fun <T : Any> aside(mine: Job, ask: () -> T): T {
        val asked = io.async { runCatching(ask) }
        return withTimeoutOrNull(LOOK_UP_MS) { select { mine.onJoin { throw calledOff() }; asked.onAwait { it.getOrThrow() } } } ?: throw LinkFailed(LinkFailed.Why.NoName)
    }

    // MARK: up, down and in between

    /**
     * To come before [up], and before the server's name is looked up for it. What is [shut] stays so, with nothing going on in it any more: from here
     * on only a new tun takes the place of its own, or [down]. When there's nothing and [empty] is given, there was one that was connected
     * before the system ended the app: then such a tun is put up. Says whether it's [shut] now: the name can't be asked for in the
     * usual way then. [still]: whether it's wanted.
     */
    suspend fun shut(empty: TunSpec?, around: Around, still: () -> Boolean = { true }): Boolean = turn.withLock {
        if (!still()) throw calledOff()
        val up = running
        when {
            up != null -> up.shut.also { if (it) close(up) }
            empty == null || stuck != null -> false
            else -> {
                if (!around.allowed()) throw LinkFailed(LinkFailed.Why.NotAllowed)
                try {
                    val place = around.come() ?: throw LinkFailed(LinkFailed.Why.Other)
                    val at = place.ends
                    val takes = Takes(empty, around::number)
                    val tun = place.tun(empty, still) ?: throw if (still()) LinkFailed(LinkFailed.Why.NotAllowed) else calledOff()
                    running = Up(Empty(tun, takes), around, place, at, null, closed = true)
                } catch (e: Exception) { around.leave(); throw e }
                true
            }
        }
    }

    /** Under [turn]: the library lets go of [up], and the tun stays. */
    private fun close(up: Up) {
        if (up.closed) return
        up.failed = up.core.over()
        up.closed = true
        up.following?.cancel()
        up.around.say("closed, and nothing gets out: ${up.core.quit()}")
    }

    /** What was to come in the place of one that is [shut] didn't, and why. */
    fun failed(why: LinkFailed) { running?.takeIf { it.closed }?.failed = why }

    /**
     * Puts [ready] up in the place of what there is. One that is [shut] stays so until the new tun is there, and also when it then goes wrong.
     * [held]: [shut] said that there is one. When it's gone by now another VPN app has its place. Android isn't asked
     * then at all, since that would take it back; one that lost its place gets no tun either.
     */
    suspend fun up(ready: Ready, around: Around, hold: Boolean, still: () -> Boolean = { true }, held: Boolean = false): Unit = turn.withLock {
        if (!still()) throw calledOff()
        if (held) { if (gone) throw LinkFailed(LinkFailed.Why.TakenOver) } else if (!around.allowed()) throw LinkFailed(LinkFailed.Why.NotAllowed)
        val before = running?.takeIf { it.shut }
        if (before != null) close(before) else if (running != null) takeDown()
        stuck?.let {
            val code = it()
            if (code == OpenVpnNative.NOT_YET) { around.say("the last one is still stuck"); throw LinkFailed(LinkFailed.Why.Other) }
            stuck = null
        }
        if (before != null) instead(before, ready, still)
        else try { bringUp(ready, around, hold, still) } catch (e: Exception) { around.leave(); throw e }
    }

    private suspend fun bringUp(ready: Ready, around: Around, hold: Boolean, still: () -> Boolean) {
        val place = around.come() ?: throw LinkFailed(LinkFailed.Why.Other)
        val at = place.ends
        val takes = Takes(ready.tun, around::number)
        val tun = place.tun(ready.tun, still) ?: throw if (still()) LinkFailed(LinkFailed.Why.NotAllowed) else calledOff()
        val core = if (ready.kind == Ready.OPENVPN) try { openVpn(ready, around, place, tun, takes, hold) } catch (e: Throwable) { tun.close(); throw e }
            else goCore(ready, around, place, tun)
        running = Up(core, around, place, at, io.launch { core.follow() })
    }

    /**
     * The same in the place of [before], which is closed: on the same service, and there is a tun all along. OpenVPN's library begins
     * with the one that is there, when that takes everything of all the apps that are to use the VPN: Android isn't asked for another
     * then until the server's own, so there isn't even the moment that it takes to change over (a few milliseconds, and about 100
     * when the apps are others). An app that is to be let out from now on is so once it's connected.
     */
    private fun instead(before: Up, ready: Ready, still: () -> Boolean) {
        val around = before.around; val place = before.place
        val same = ready.kind == Ready.OPENVPN && before.core.takes?.covers(ready.tun) == true
        val takes = if (same) before.core.takes!! else Takes(ready.tun, around::number)
        val tun = (if (same) before.core.give() else null) ?: place.tun(ready.tun) ?: throw LinkFailed(LinkFailed.Why.NotAllowed)
        // (the one before is nothing any more, once there is another)
        before.core.give()?.close()
        running = Up(Empty(tun, takes), around, place, before.at, null, closed = true)
        // (Android can take its time for that tun. It's the only one there is, so it stays also when nobody wants the rest any more)
        if (!still()) throw calledOff()
        val core = if (ready.kind == Ready.OPENVPN) openVpn(ready, around, place, tun, takes, hold = true)
            // (that library closes what it's given when it doesn't start)
            else goCore(ready, around, place, tun.again()).also { tun.close() }
        running = Up(core, around, place, before.at, io.launch { core.follow() })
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

    /**
     * [tun] is an empty one, there until the server has said what its own should be like. When this throws, it's still the caller's.
     */
    private fun openVpn(ready: Ready, around: Around, place: Place, tun: OwnTun, takes: Takes, hold: Boolean): Core {
        val library = around.openVpn
        val link = OpenVpnLink(ready.patience, tun, takes, ready.tun.apps, hold, keepOut = place::protect, make = place::tun, awake = around::awake, number = around::number)
        val handle = library.start(ready.settings.encodeToByteArray(), link)
        if (handle < 0) { around.say("the tunnel didn't start: $handle"); throw openVpnFailed(handle) }
        return object : Core {
            private var said = false
            override fun stats(into: LongArray) = link.stats(into) { library.stats(handle, it) }
            override fun why() = link.over?.let { around.say("it ended: $it"); openVpnFailed(it) }
            override fun over() = if (!link.holds) null else link.over?.let { if (!said) { said = true; around.say("it ended: $it; nothing gets out") }; openVpnOver(it) }
            private fun ask() = library.stop(handle).also { if (it == OpenVpnNative.NOT_YET) stuck = { library.stop(handle) } }
            override fun stop() = link.stop(::ask)
            override suspend fun follow() {
                coroutineScope {
                    launch { around.networks(cuts = true) { library.reconnect(handle) } }
                    launch { around.sleeps(answered = { LongArray(3).also { library.stats(handle, it) }[2] }) { around.say("after sleep: ${library.reconnect(handle)}") } }
                }
            }
            override val shut get() = link.shut
            override fun quit() = link.quit(::ask)
            override val takes get() = link.takes
            override fun give() = link.give()
        }
    }

    suspend fun down(): Unit = turn.withLock { if (running != null) takeDown() }

    suspend fun stats(): LinkStats? {
        val up = running?.takeIf { !it.over } ?: return null
        // (nothing is asked for any more: there are no figures)
        if (up.closed) return LinkStats(0, 0, 0, keptOn = up.place.keptOn, blocks = up.place.blocks, over = up.failed ?: LinkFailed(LinkFailed.Why.Other))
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
        up.following?.cancel()
        // (it waits for a word of another network that is under way)
        val code = up.core.stop()
        running = null
        up.around.say("down: $code")
        up.around.leave()
    }

    private companion object {
        /** For all that is looked up for one connection. */
        const val LOOK_UP_MS = 30_000L
    }
}
