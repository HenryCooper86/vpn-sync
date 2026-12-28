package local.vpnsync.link

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.EmptyCoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import local.vpnsync.platform.Prefs
import local.vpnsync.platform.Secrets
import local.vpnsync.tv.WireGuardConf

/** What connecting needs of the system: one WireGuard tunnel. Each platform has its own; the tests have a made-up one. */
interface LinkEngine {
    /** Whether the system lets this app be the VPN. */
    fun allowed(): Boolean
    /** Asks the person, with the system's own question; whether they said yes. */
    suspend fun ask(): Boolean
    /**
     * Puts [profile] (a WireGuard .conf) up in place of what's there. That goes down first, and it's the engine that does it:
     * an engine that blocks what goes past the VPN keeps the block meanwhile. Throws [LinkFailed], and nothing else.
     */
    suspend fun up(profile: String, options: LinkOptions)
    /** Everything as it was before [up], the block too. Works without a network, without the server, and when nothing is up. */
    suspend fun down()
    /** null when no tunnel is up (another VPN app took over, or the system ended it). */
    suspend fun stats(): LinkStats?
}

/** What a person chose about the tunnel. An engine that can't do one of these leaves it. */
data class LinkOptions(
    /** Only these apps use the VPN (Android's package names); empty: all. */
    val only: Set<String> = emptySet(),
    /** All but these. */
    val except: Set<String> = emptySet(),
    /** Nothing leaves outside the VPN while it's up. */
    val block: Boolean = false,
)

/** Bytes since the tunnel is up, and when the server last answered (ms since 1970, 0: not yet). */
data class LinkStats(
    val received: Long, val sent: Long, val answered: Long,
    /** The system itself keeps this VPN on (Android's Always-on VPN): disconnecting it here wouldn't hold. */
    val keptOn: Boolean = false,
    /** And lets nothing past it (Android's Block connections without VPN). */
    val blocks: Boolean = false,
)

open class LinkFailed(val why: Why, cause: Throwable? = null) : Exception(why.name, cause) { enum class Why { NotAllowed, NoName, Other } }

enum class LinkState { Off, Connecting, Connected, NoAnswer }
/** Why it's off though it was wanted, or what else to say once. */
enum class LinkNote { NotAllowed, NoName, Failed, TakenOver, NotReadable }

/** A profile on this device, without its key. */
data class LinkEntry(val server: String, val device: String) { val id: String get() = "$server/$device" }

/**
 * Connecting, for the TV and for the other apps. Everything here runs on the main thread ([scope]'s); the tunnel goes to
 * threads of its own. What is up follows what is wanted: presses only change [wanted], and one worker brings the tunnel to
 * it, so quick presses can't leave it half way.
 */
open class LinkModel(
    protected val prefs: Prefs, protected val secrets: Secrets, private val engine: LinkEngine, protected val scope: CoroutineScope,
    /** What its settings' names begin with, and its profiles' ("tv."). */
    protected val kept: String,
    protected val now: () -> Long = System::currentTimeMillis,
    /** Told when it's to be connected and when no longer (the Android service that keeps the app alive meanwhile). */
    private val keepAlive: (Boolean) -> Unit = {},
    /** Asked each time the tunnel goes up. */
    private val options: () -> LinkOptions = { LinkOptions() },
    /** Where profiles are read and written: a desktop's keyring may take its time. */
    protected val io: CoroutineContext = EmptyCoroutineContext,
) {
    val profiles = mutableStateListOf<LinkEntry>()
    var chosen: LinkEntry? by mutableStateOf(null); private set
    var link: LinkState by mutableStateOf(LinkState.Off); private set
    var note: LinkNote? by mutableStateOf(null); private set
    var stats: LinkStats? by mutableStateOf(null); private set
    /** Since when it's connected, on [now]'s clock. */
    var since: Long? by mutableStateOf(null); private set
    var endpoint: String? by mutableStateOf(null); private set
    /** [LinkStats.keptOn] and [LinkStats.blocks], as the engine last said while the tunnel was up; false once it's off. */
    var keptOn: Boolean by mutableStateOf(false); private set
    var blocks: Boolean by mutableStateOf(false); private set

    /** Connect again when the device starts, if it was connected when it was turned off. */
    var atStart: Boolean by mutableStateOf(prefs.bool(kept + AT_START) ?: false); private set

    /** What is to be up; [link] says how far that is. */
    protected var wanted: LinkEntry? = null; private set
    /** Whether a person is there, waiting for it; else it was the device that started, and nobody would try again. */
    private var pressed = false
    /** How many of [off] run now. */
    private var holds = 0
    private val work = Channel<Unit>(Channel.CONFLATED)
    private val worker: Job
    /** How often the worker was asked, and up to which of those it's done. */
    private var asked = 0
    private val brought = MutableStateFlow(0)

    init {
        profiles.addAll(read())
        chosen = profiles.firstOrNull { it.id == prefs.string(kept + CHOSEN) } ?: profiles.firstOrNull()
        // (asked twice at once, the first time does for both: no second reconnect right after the first)
        worker = scope.launch { for (x in work) if (brought.value < asked) { val n = asked; bring(); brought.value = n } }
    }

    val on: Boolean get() = link != LinkState.Off

    /** What [e]'s profile is kept under. Two with the same take each other's place. */
    protected open fun account(e: LinkEntry): String = kept + e.id

    // MARK: connecting

    fun press() { if (on) disconnect() else connect() }

    open fun connect() {
        val p = chosen ?: return
        note = null
        scope.launch {
            if (!engine.allowed() && !engine.ask()) { note = LinkNote.NotAllowed; return@launch }
            want(p)
        }
    }

    open fun disconnect() { note = null; want(null) }

    fun choose(p: LinkEntry) {
        if (p !in profiles) return
        chosen = p
        prefs.setString(kept + CHOSEN, p.id)
        if (on && wanted != p) want(p)
    }

    /** What [options] says is another now: a tunnel that is up is put up again with it. */
    fun optionsChanged() { if (on && wanted != null && holds == 0) begin() }

    fun connectAtStart(yes: Boolean) { atStart = yes; prefs.setBool(kept + AT_START, yes) }

    /** After the device started ([started]), or the system started the app again: up again if it was, without asking anything. */
    fun connectAgain(started: Boolean) {
        if (on || prefs.bool(kept + WAS_ON) != true) return
        // (turned off with the device, then: opening the app later doesn't connect either)
        if (started && !atStart) { prefs.setBool(kept + WAS_ON, false); return }
        if (chosen != null && engine.allowed()) want(chosen, pressed = false)
    }

    /** The system started the app to be its VPN (Android's Always-on): up, as after the device's start, and again and again. */
    fun systemAsks() { if (!on && chosen != null) { note = null; want(chosen, pressed = false) } }

    /** On a network where it's to connect by itself: up, without asking anything, and again and again. */
    fun connectAway() { if (!on && chosen != null && engine.allowed()) { note = null; want(chosen, pressed = false) } }

    private fun want(p: LinkEntry?, pressed: Boolean = true) {
        wanted = p; this.pressed = pressed
        if (p == null) { keptOn = false; blocks = false }
        prefs.setBool(kept + WAS_ON, p != null)
        keepAlive(p != null)
        begin()
    }

    /** Has the worker look at what's wanted. */
    private fun begin() {
        link = if (wanted == null) LinkState.Off else LinkState.Connecting
        since = null; stats = null
        asked++
        work.trySend(Unit)
    }

    /** Waits until the tunnel is as it was wanted when this was called: up (answered or not), or down. */
    protected suspend fun settled() { val n = asked; brought.first { it >= n } }

    /**
     * Runs [what] with the tunnel down, and puts it up again after it if it's still wanted then. Meanwhile it stays wanted:
     * [link] says Connecting, the app is kept alive, and an app that is ended on the way connects again when it's back.
     */
    protected suspend fun <T> off(what: suspend () -> T): T {
        holds++
        try {
            begin(); settled()
            return what()
        } finally {
            holds--
            if (holds == 0 && wanted != null) begin()
        }
    }

    /** Whether [p] is what the tunnel is to be brought to now. */
    private fun due(p: LinkEntry) = wanted == p && holds == 0

    private var watching: Job? = null

    private suspend fun bring() {
        watching?.cancel(); watching = null
        val p = wanted
        if (p == null || holds > 0) { down(); endpoint = null; return }
        val conf = conf(p)
        if (!due(p)) return
        if (conf == null) { gaveUp(p, LinkNote.NotReadable); return }
        endpoint = WireGuardConf.endpoint(conf)
        clockIsRight(p)
        if (!due(p)) return
        try { up(p, conf) } catch (e: LinkFailed) {
            gaveUp(p, when (e.why) { LinkFailed.Why.NotAllowed -> LinkNote.NotAllowed; LinkFailed.Why.NoName -> LinkNote.NoName; LinkFailed.Why.Other -> LinkNote.Failed })
            return
        }
        if (due(p)) watching = scope.launch { watch(p) }
    }

    /** Goes up each time the tunnel goes up or down: a connection from before that is dead. */
    var turns = 0; private set
    private var isUp = false

    private suspend fun down() {
        try { engine.down() } catch (e: CancellationException) { throw e } catch (_: Exception) {}
        if (isUp) { isUp = false; turns++ }
    }

    /**
     * A device without a clock of its own starts with an old time until the network tells it. A WireGuard server refuses who
     * comes from before their last visit, and with the VPN up the right time couldn't come in: so the clock is waited for.
     */
    private suspend fun clockIsRight(p: LinkEntry) {
        val last = prefs.string(kept + CLOCK)?.toLongOrNull() ?: return
        var waited = 0L
        while (due(p) && now() < last && waited < CLOCK_MS) { delay(LOOK_MS); waited += LOOK_MS }
    }

    /**
     * Up. A server's name that isn't found is looked up again, since the network may be only just coming: after a power cut a
     * TV is there long before the router, so with nobody waiting it goes on for as long as it's wanted. A busy device that has
     * only just started can also be too slow for the tunnel's own service, so that is tried again then too.
     */
    private suspend fun up(p: LinkEntry, conf: String) {
        var names = 0; var others = 0
        val began = now()
        while (due(p)) try { engine.up(conf, options()); isUp = true; turns++; return } catch (e: LinkFailed) {
            val again = when (e.why) {
                LinkFailed.Why.NoName -> ++names < NAME_TRIES && now() - began < NAMES_MS || !pressed
                LinkFailed.Why.Other -> !pressed && ++others < OTHER_TRIES
                LinkFailed.Why.NotAllowed -> false
            }
            if (!again || !due(p)) throw e
            // (the tunnel to the server before may be a dead one, and names are asked for through it)
            if (names == 1 && e.why == LinkFailed.Why.NoName) down()
            val pause = if (names >= NAME_TRIES) LATER_MS else NAME_MS
            var waited = 0L
            while (due(p) && waited < pause) { delay(LOOK_MS); waited += LOOK_MS }
        }
    }

    /** Off, and why; not when something else is wanted by now. (An engine may have put back the tunnel that was there before.) */
    private suspend fun gaveUp(p: LinkEntry, why: LinkNote) {
        down()
        if (!due(p)) return
        // (what may work the next time is tried again when the device starts the next time)
        wanted = null; prefs.setBool(kept + WAS_ON, why == LinkNote.NoName || why == LinkNote.Failed)
        link = LinkState.Off; since = null; stats = null; endpoint = null; note = why; keptOn = false; blocks = false
        keepAlive(false)
    }

    /** What the server says: it answered, not yet, or not for a while. */
    private suspend fun watch(p: LinkEntry) {
        val began = now()
        while (due(p)) {
            val s = engine.stats()
            if (!due(p)) return
            if (s == null) { gaveUp(p, LinkNote.TakenOver); return }
            stats = s; keptOn = s.keptOn; blocks = s.blocks
            // (an answer from before this tunnel isn't one; a second's room: the library rounds)
            val fresh = s.answered >= began - 1_000 && now() - s.answered < STALE_MS
            link = when {
                fresh -> LinkState.Connected
                link == LinkState.Connected || now() - began >= PATIENCE_MS -> LinkState.NoAnswer
                else -> link
            }
            since = if (fresh) since ?: now() else null
            if (fresh && s.answered - (prefs.string(kept + CLOCK)?.toLongOrNull() ?: 0) !in 0..60_000) prefs.setString(kept + CLOCK, s.answered.toString())
            delay(LOOK_MS)
        }
    }

    // MARK: profiles

    /** [e]'s profile is kept now ([account]), in place of one that was there: it's in the list, and what is up gets it. */
    protected fun took(e: LinkEntry) {
        val i = profiles.indexOfFirst { account(it) == account(e) }
        val old = profiles.getOrNull(i)
        if (old != e) { if (old == null) profiles.add(e) else profiles[i] = e; write() }
        note = null
        if (chosen == null || chosen == old || !on) { chosen = e; prefs.setString(kept + CHOSEN, e.id) }
        if (on && wanted == (old ?: e)) want(e)          // (its new keys)
    }

    open fun remove(e: LinkEntry) {
        if (wanted == e) want(null) else if (chosen == e && !on) prefs.setBool(kept + WAS_ON, false)
        profiles.remove(e); write()
        try { secrets.remove(account(e)) } catch (_: Exception) {}
        if (chosen == e) { chosen = profiles.firstOrNull(); prefs.setString(kept + CHOSEN, chosen?.id) }
    }

    private suspend fun conf(e: LinkEntry): String? = try { withContext(io) { secrets.get(account(e)) } } catch (x: CancellationException) { throw x } catch (_: Exception) { null }

    // (a device's name has no "/"; a server's could)
    private fun read(): List<LinkEntry> = try {
        Json.decodeFromString(LIST, prefs.string(kept + PROFILES) ?: "[]").filter { '/' in it }.map { LinkEntry(it.substringBeforeLast('/'), it.substringAfterLast('/')) }
    } catch (_: IllegalArgumentException) { emptyList() }

    private fun write() = prefs.setString(kept + PROFILES, Json.encodeToString(LIST, profiles.map { it.id }))

    companion object {
        const val PATIENCE_MS = 15_000L
        /** WireGuard shakes hands every 2 minutes; the profiles' keepalive sees to it that there's always something to send. */
        const val STALE_MS = 180_000L
        const val LOOK_MS = 1_000L
        const val CLOCK_MS = 120_000L
        const val NAME_MS = 3_000L
        const val NAME_TRIES = 12
        const val NAMES_MS = 45_000L
        const val OTHER_TRIES = 5
        const val LATER_MS = 30_000L
        // the settings, after [kept]
        private const val WAS_ON = "on"
        /** When the server last answered: the clock was right then. */
        private const val CLOCK = "clock"
        private const val AT_START = "atStart"
        private const val CHOSEN = "chosen"
        private const val PROFILES = "profiles"
        private val LIST = ListSerializer(String.serializer())
    }
}
