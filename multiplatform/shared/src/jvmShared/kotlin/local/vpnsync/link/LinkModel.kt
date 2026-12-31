package local.vpnsync.link

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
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
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import local.vpnsync.platform.Prefs
import local.vpnsync.platform.Secrets

/** What connecting needs of the system: one VPN tunnel. Each platform has its own; the tests have a made-up one. */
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
    /** The kinds of VPN it can put up. One that lists more than WireGuard takes the profile with its type, below. */
    val types: Set<LinkType> get() = setOf(LinkType.WireGuard)
    /**
     * [up] with the type that says which core takes the profile, and what [LinkModel] calls. An engine that only knows
     * WireGuard leaves this as it is: another type is refused, and never handed to it as if it were WireGuard.
     */
    suspend fun up(profile: TypedProfile, options: LinkOptions) {
        if (profile.type != LinkType.WireGuard) throw LinkFailed(LinkFailed.Why.Other)
        up(profile.text, options)
    }
    /**
     * Everything as it was before [up], the block too. Works without a network, without the server, and when nothing is up.
     * May throw [LinkFailed] when it couldn't and [isUp] or [blocked] still says so: it then stays shown as connected.
     * With nothing left there, what it threw is dropped, unless it's one to [LinkFailed.tell].
     */
    suspend fun down()
    /**
     * null when no tunnel is up (another VPN app took over, or the system ended it) and nothing blocks or holds it in its place.
     * Throws [LinkFailed] when it's gone because connecting failed for good after [up] had returned. (One that [keepsShut] says
     * [LinkStats.over] instead, for a connection that was up.)
     */
    suspend fun stats(): LinkStats?
    /** Whether it keeps the place of a connection that was up and failed for good. Only such a one is told of [LinkOptions.hold]. */
    val keepsShut: Boolean get() = false
    /**
     * Whether it does so now: nothing gets out, and nothing through either. From there [up] opens nothing on its way, and what goes
     * wrong leaves it so, whichever profile it's for: only [down] ends it. (Also while the next one is on its way up in its place.)
     */
    fun shut(): Boolean = false
    /** What is on its way up in the place of such a one is given up, and its place stays [shut]. */
    suspend fun stopTrying() {}
    /**
     * For a connection of [type] that was up before the system ended the app ([LinkOptions.hold]), and to come before all that can take its
     * time or go wrong: it's [shut] from here on, if the engine does that for this type. Does nothing where there is something up. Says whether
     * it's [shut]. Throws [LinkFailed] when it can't; [up] tries it once more.
     */
    suspend fun shutAgain(type: LinkType, options: LinkOptions): Boolean = false
    /**
     * What [up] or [shutAgain] is at isn't wanted any more: it needn't come to its end, and nothing is put up or started from here on. Called on
     * the thread that they are called on, and waits for nothing. What they throw then says nothing.
     */
    fun callOff() {}

    // The rest is for an engine whose tunnel and block outlive the app (the Linux computer's).

    /** Whether there is a tunnel now. */
    fun isUp(): Boolean = false
    /** Whether a block of the engine's own holds now, tunnel or not: only [down], which the person asks for, takes it away. */
    fun blocked(): Boolean = false
    /** The tunnel went by itself; what is kept for it may stay (connecting when the computer starts). */
    suspend fun lost() = down()
    /** Whether a tunnel that is gone was taken down on purpose (on a Wi-Fi the person trusts, or by a command): nothing went wrong then. */
    fun ended(): Boolean = false
    /** [LinkOptions.atStart] was switched, and nothing is put up again for it. Throws [LinkFailed] when it couldn't. */
    suspend fun startAtBoot(yes: Boolean) {}
    /** Whether the port checks would now go through this VPN instead of the network itself. */
    fun probesInside(): Boolean = false
}

/** What a person chose about the tunnel. An engine that can't do one of these leaves it. */
data class LinkOptions(
    /** Only these apps use the VPN (Android's package names); empty: all. */
    val only: Set<String> = emptySet(),
    /** All but these. */
    val except: Set<String> = emptySet(),
    /** Nothing leaves outside the VPN while it's up. */
    val block: Boolean = false,
    /** The system itself brings it up when the computer starts. */
    val atStart: Boolean = false,
    /**
     * Not chosen, but known: it was connected already since the person asked for it, and is put up again without them. Should
     * it then fail for good, nothing may get out past it all the same ([LinkStats.over]).
     */
    val hold: Boolean = false,
)

/** Bytes since the tunnel is up, and when the server last answered (ms since 1970, 0: not yet). */
data class LinkStats(
    val received: Long, val sent: Long, val answered: Long,
    /** The system itself keeps this VPN on (Android's Always-on VPN): disconnecting it here wouldn't hold. */
    val keptOn: Boolean = false,
    /** And lets nothing past it (Android's Block connections without VPN). */
    val blocks: Boolean = false,
    /** The tunnel isn't there just now, though the engine still holds the connection (a Linux computer's, after networking was off). */
    val gone: Boolean = false,
    /**
     * The connection was up and has failed for good since: why. The engine keeps its place, where nothing gets out, until it's
     * told to put it up again or to take it down.
     */
    val over: LinkFailed? = null,
)

open class LinkFailed(
    val why: Why, cause: Throwable? = null,
    /** What to say instead of the usual words for [why]. */
    val sentence: String? = null,
    /** A tunnel that is still there after this is one the engine left as it was: it isn't to be taken down. */
    val kept: Boolean = false,
    /** From [LinkEngine.down]: its sentence is to be said also when nothing is left there. */
    val tell: Boolean = false,
) : Exception(why.name, cause) {
    enum class Why {
        NotAllowed, NoName, Other,
        /** The profile can't be used, or not any more: a new one helps, trying again doesn't. */
        Profile,
        /** Nothing got out before, and now another VPN app has the place of that, or the system ended it: it isn't taken back. */
        TakenOver,
        /** The person closed the system's password window: nothing is wrong, and nothing is said. */
        Dismissed,
    }
}

/** Bytes a second. */
data class LinkSpeed(val received: Double, val sent: Double)

/** Looks further apart than this don't say how fast it is now: the device slept in between. */
private const val APART_MS = 10_000L

/** From the look [a] to the look [b], [ms] later; null when that says nothing about now. Counters that began again are no speed below zero. */
fun linkSpeed(a: LinkStats, b: LinkStats, ms: Long): LinkSpeed? = if (ms !in 1..APART_MS) null
    else LinkSpeed((b.received - a.received).coerceAtLeast(0) * 1000.0 / ms, (b.sent - a.sent).coerceAtLeast(0) * 1000.0 / ms)

enum class LinkState { Off, Connecting, Connected, NoAnswer }
/** Why it's off though it was wanted, or what else to say once. */
enum class LinkNote {
    NotAllowed, NoName, Failed, TakenOver, NotReadable,
    /**
     * The server no longer has the type that was chosen, or what was chosen can't be read here ([LinkModel.use] is null).
     * Another one isn't used unasked.
     */
    TypeGone,
}

/** A profile on this device, without its key. */
data class LinkEntry(val server: String, val device: String) { val id: String get() = "$server/$device" }

/**
 * Which types a profile has here, and which of them is chosen; that one may be among them no longer. By [LinkType.id], so
 * that what a later version wrote about a type this one doesn't know is still there when it comes back. [use] is null when
 * what is written can't be read here: it isn't guessed at. [was] is the entry as it was read, where there is more in it
 * than these two.
 */
private data class Kinds(val use: String?, val has: Set<String>, val was: JsonElement? = null)

/** What a profile is when nothing says otherwise, as all were before there were types. */
private val PLAIN = Kinds(LinkType.WireGuard.id, setOf(LinkType.WireGuard.id))

private fun typeOf(id: String?): LinkType? = LinkType.entries.firstOrNull { it.id == id }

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
    /** By [LinkEntry.id]; only those that are more than [PLAIN]. */
    private val kinds = mutableStateMapOf<String, Kinds>()
    /** What is kept about the types couldn't be read at all. It's left as it is until a type is chosen. */
    private var garbled = false
    var link: LinkState by mutableStateOf(LinkState.Off); private set
    var note: LinkNote? by mutableStateOf(null); private set
    /** The engine's own words for [note] ([LinkFailed.sentence]). */
    var detail: String? by mutableStateOf(null); private set
    var stats: LinkStats? by mutableStateOf(null); private set
    /** Between the last two looks at [stats]; null until there have been two. */
    var speed: LinkSpeed? by mutableStateOf(null); private set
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
    /** The person closed the password window when [off] was to take the tunnel down. */
    private var refused = false
    /** What the tunnel was last put up with, while it is. */
    private var running: LinkEntry? = null
    private val work = Channel<Unit>(Channel.CONFLATED)
    private val worker: Job
    /** How often the worker was asked, and up to which of those it's done. */
    private var asked = 0
    private val brought = MutableStateFlow(0)

    init {
        profiles.addAll(read())
        kinds.putAll(readKinds())
        chosen = profiles.firstOrNull { it.id == prefs.string(kept + CHOSEN) } ?: profiles.firstOrNull()
        // (asked twice at once, the first time does for both: no second reconnect right after the first)
        worker = scope.launch { for (x in work) if (brought.value < asked) { val n = asked; bring(); brought.value = n } }
    }

    /**
     * What it would connect with is another now: another server, a new profile, connecting at the start. For a computer that
     * also connects while the app is closed, and has a copy for that.
     */
    var changed: () -> Unit = {}

    val on: Boolean get() = link != LinkState.Off

    /** Nothing is on its way up or down. */
    val atRest: Boolean get() = holds == 0 && brought.value >= asked

    /** What [e]'s WireGuard profile is kept under. Two with the same take each other's place. */
    protected open fun account(e: LinkEntry): String = kept + e.id

    /**
     * What [e]'s profile of [type] is kept under. WireGuard's is where the only profile was before there were types, so
     * nothing has to move. The others have a "/" where that has [kept]'s dot, which no server's name can turn into.
     */
    protected fun account(e: LinkEntry, type: LinkType): String = account(e, type.id)

    private fun account(e: LinkEntry, type: String): String =
        if (type == LinkType.WireGuard.id) account(e) else "${kept.removeSuffix(".")}/$type/${account(e).removePrefix(kept)}"

    // MARK: types

    /** The types [e] has a profile of here. */
    fun has(e: LinkEntry): Set<LinkType> = kindsOf(e).has.let { ids -> LinkType.entries.filter { it.id in ids }.toSet() }

    /**
     * The type [e] connects with. It's [has]'s no longer when the server stopped having it, and null when what was chosen
     * can't be read here (a later version's type, or broken settings). Nothing connects then.
     */
    fun use(e: LinkEntry): LinkType? = typeOf(kindsOf(e).use)

    private fun kindsOf(e: LinkEntry): Kinds = kinds[e.id] ?: PLAIN

    /** Connect with [type] from now on. What is up, or wanted, as [e] is put up again with it. */
    fun useType(e: LinkEntry, type: LinkType) {
        if (e !in profiles || type == use(e) || type !in has(e)) return
        // (a choice made anew: nothing of one that couldn't be read is kept)
        val old = kindsOf(e)
        setKinds(e.id, Kinds(type.id, old.has, old.was.takeIf { old.use != null }), chosenNow = true)
        if (wanted == e) { quiet(); want(e) } else if (chosen == e) quiet()
        if (chosen == e) changed()
    }

    // MARK: connecting

    fun press() { if (on) disconnect() else connect() }

    open fun connect() {
        val p = chosen ?: return
        quiet()
        scope.launch {
            try {
                if (!engine.allowed() && !engine.ask()) { note = LinkNote.NotAllowed; return@launch }
            } catch (e: LinkFailed) {
                if (e.why != LinkFailed.Why.Dismissed) { note = LinkNote.Failed; detail = e.sentence }
                return@launch
            }
            want(p)
        }
    }

    open fun disconnect() { quiet(); want(null) }

    private fun quiet() { note = null; detail = null }

    fun choose(p: LinkEntry) {
        if (p !in profiles) return
        chosen = p
        prefs.setString(kept + CHOSEN, p.id)
        if (on && wanted != p) want(p)
        changed()
    }

    /** What [options] says is another now: a tunnel that is up is put up again with it. */
    fun optionsChanged() { if (on && wanted != null && holds == 0) begin() }

    /**
     * Connect, on the card of a connection that is wanted but has no tunnel: up again, with a block staying meanwhile. One that was
     * over ([LinkStats.over]) still lets nothing out when it fails again: only Disconnect does.
     */
    fun tryAgain() { if (on) { quiet(); pressed = true; optionsChanged() } }

    fun connectAtStart(yes: Boolean) {
        val was = atStart
        keepAtStart(yes)
        scope.launch {
            try { engine.startAtBoot(yes) } catch (e: LinkFailed) {
                // (the switch says what is so)
                if (was != yes && atStart == yes) { keepAtStart(was); changed() }
                if (e.why != LinkFailed.Why.Dismissed) { note = LinkNote.Failed; detail = e.sentence }
            }
        }
        changed()
    }

    private fun keepAtStart(yes: Boolean) { atStart = yes; prefs.setBool(kept + AT_START, yes) }

    /**
     * A tunnel or a block that is there already (put up when the computer started, or left from before the app was closed),
     * with [e]'s profile: shown as connected, without putting it up again.
     */
    fun adopt(e: LinkEntry, since: Long? = null) {
        if (on || holds > 0 || brought.value < asked || e !in profiles) return
        keep(e, null, null)
        this.since = since
    }

    /** What the port checks would go through ([LinkEngine.probesInside]). */
    fun probesInside(): Boolean = engine.probesInside()

    /** After the device started ([started]), or the system started the app again: up again if it was, without asking anything. */
    fun connectAgain(started: Boolean) {
        if (on || prefs.bool(kept + WAS_ON) != true) return
        // (turned off with the device, then: opening the app later doesn't connect either)
        if (started && !atStart) prefs.setBool(kept + WAS_ON, false)
        else if (chosen != null && engine.allowed()) { want(chosen, pressed = false); return }
        // (it's off, and everything goes outside: whatever connects next is a first one)
        reached = false
    }

    /**
     * The system started the app to be its VPN (Android's Always-on): up, as after the device's start, and again and again. After
     * that start ([started]), with one that isn't to connect then, it's a first connection.
     */
    fun systemAsks(started: Boolean) {
        if (on || chosen == null) return
        if (started && !atStart) reached = false
        quiet(); want(chosen, pressed = false)
    }

    /** On a network where it's to connect by itself: up, without asking anything, and again and again. */
    fun connectAway() { if (!on && chosen != null && engine.allowed()) { quiet(); want(chosen, pressed = false) } }

    /** No longer wanted, with the tunnel and a block of the engine's own left as they are: only Disconnect ends those. */
    protected fun leave() {
        watching?.cancel(); watching = null
        wanted = null; running = null; pressed = false
        link = LinkState.Off; since = null; stats = null; speed = null; endpoint = null; note = null; detail = null; keptOn = false; blocks = false
        prefs.setBool(kept + WAS_ON, false); reached = false
        keepAlive(false)
    }

    /**
     * Whether it was connected since the person last asked for it ([LinkOptions.hold]). Kept, for when the system ends the app and
     * starts it again, or the device itself starts anew.
     */
    private var reached: Boolean = engine.keepsShut && prefs.bool(kept + REACHED) == true
        set(yes) { if (field != yes) { field = yes; prefs.setString(kept + REACHED, if (yes) "true" else null) } }

    /** Disconnect was pressed since the worker last looked: what lets nothing out goes, also when it's to be connected again by now. */
    private var ended = false

    private fun want(p: LinkEntry?, pressed: Boolean = true) {
        wanted = p; this.pressed = pressed
        if (p == null) ended = true
        // (also another profile that is asked for from where nothing gets out: only Disconnect opens that)
        if (p == null || pressed && !engine.shut()) reached = false
        if (p == null) { keptOn = false; blocks = false }
        prefs.setBool(kept + WAS_ON, p != null)
        keepAlive(p != null)
        begin()
    }

    /** Has the worker look at what's wanted. */
    private fun begin() {
        overSaid()
        link = if (wanted == null) LinkState.Off else LinkState.Connecting
        since = null; stats = null; speed = null
        asked++
        // (the worker may be waiting for a name server that says nothing)
        engine.callOff()
        work.trySend(Unit)
    }

    /** What was said of a connection that was over isn't so any more. */
    private fun overSaid() { if (stats?.over != null) quiet() }

    /** Waits until the tunnel is as it was wanted when this was called: up (answered or not), or down. */
    suspend fun settled() { val n = asked; brought.first { it >= n } }

    /**
     * Runs [what] with the tunnel down, and puts it up again after it if it's still wanted then. Meanwhile it stays wanted:
     * [link] says Connecting, the app is kept alive, and an app that is ended on the way connects again when it's back.
     */
    protected suspend fun <T> off(what: suspend () -> T, refusedThen: (() -> T)? = null): T {
        holds++
        try {
            begin(); settled()
            // (the password window was closed: the tunnel is as it was, and [what] isn't done)
            return if (refused && refusedThen != null) refusedThen() else what()
        } finally {
            holds--
            val w = wanted
            if (holds == 0 && w != null) { if (refused) keep(w, null, null) else begin() }
            if (holds == 0) refused = false
        }
    }

    /** Whether [p] is what the tunnel is to be brought to now. */
    private fun due(p: LinkEntry) = wanted == p && holds == 0

    private var watching: Job? = null

    private suspend fun bring() {
        watching?.cancel(); watching = null
        val p = wanted
        val opens = ended; ended = false
        if (p == null || holds > 0) {
            val failed = down()
            if (holds > 0 && p != null && failed?.why == LinkFailed.Why.Dismissed) refused = true
            // (Disconnect didn't happen: what is still there is still shown)
            val still = running ?: chosen
            val there = failed != null && (failed.kept || engine.isUp() || engine.blocked())
            if (there && p == null && wanted == null && still != null && still in profiles) keep(still, failed?.note, failed?.sentence)
            else {
                endpoint = null
                // (it's gone, and there is still something to say about it)
                if (!there && failed != null && p == null && wanted == null) { note = failed.note; detail = failed.sentence }
            }
            return
        }
        // (what was watched until now may have had one more look since [begin])
        overSaid()
        link = LinkState.Connecting; since = null; stats = null; speed = null
        // (another type chosen from here on has the worker asked again: what is under way is then left where it is)
        val type = use(p)
        fun still() = due(p) && use(p) == type
        // (asked once more: that begins anew right after this, and this one was called off and says nothing any more)
        val n = asked
        fun anew() = asked != n
        if (opens && engine.shut()) down()
        // (not with a clock that is still to be set: the time doesn't come in either then, and with an old one no server lets it in)
        var held = engine.shut()
        if (reached && type != null && still() && clockTold()) try { held = engine.shutAgain(type, options()) || held } catch (_: LinkFailed) {}
        val conf = conf(p)
        if (!still()) return
        if (conf == null) { gaveUp(p, if (type in has(p)) LinkNote.NotReadable else LinkNote.TypeGone); return }
        endpoint = ProfileCheck.endpoint(conf)
        clockIsRight(p)
        if (!still()) return
        try { up(p, conf, held, ::anew) } catch (e: LinkFailed) {
            // (what failed with the type before says nothing about the one that is wanted now)
            if (use(p) == type && !anew()) gaveUp(p, e.note, e.sentence, e.kept)
            return
        }
        if (still() && !anew()) { val patience = ProfileCheck.patience(conf); watching = scope.launch { watch(p, patience = patience) } }
    }

    private val LinkFailed.note: LinkNote? get() = when (why) {
        LinkFailed.Why.NotAllowed -> LinkNote.NotAllowed
        LinkFailed.Why.NoName -> LinkNote.NoName
        LinkFailed.Why.Other -> LinkNote.Failed
        LinkFailed.Why.Profile -> LinkNote.NotReadable
        LinkFailed.Why.TakenOver -> LinkNote.TakenOver
        LinkFailed.Why.Dismissed -> null
    }

    /** Goes up each time the tunnel goes up or down: a connection from before that is dead. */
    var turns = 0; private set
    private var isUp = false

    /** Why it couldn't, when something is still there, or when that is to be said all the same. */
    private suspend fun down(): LinkFailed? {
        try { engine.down() } catch (e: CancellationException) { throw e } catch (e: Exception) {
            if ((e as? LinkFailed)?.kept == true || engine.isUp() || engine.blocked()) return e as? LinkFailed ?: LinkFailed(LinkFailed.Why.Other, e)
            gone()
            return (e as? LinkFailed)?.takeIf { it.tell }
        }
        gone()
        return null
    }

    private fun gone() { running = null; if (isUp) { isUp = false; turns++ } }

    /** [e] stays wanted with what is there now, and is watched; nothing is put up. */
    private fun keep(e: LinkEntry, why: LinkNote?, said: String?) {
        watching?.cancel()
        wanted = e; running = e; pressed = false
        chosen = e; prefs.setString(kept + CHOSEN, e.id); prefs.setBool(kept + WAS_ON, true)
        keepAlive(true)
        link = LinkState.Connecting; since = null; stats = null; speed = null; note = why; detail = said
        if (!isUp) { isUp = true; turns++ }
        scope.launch { conf(e)?.let { if (wanted == e) endpoint = ProfileCheck.endpoint(it) } }
        // (an answer from a while ago counts, and without one it says so at once)
        watching = scope.launch { watch(e, began = now() - STALE_MS, said = why != null) }
    }

    /**
     * A device without a clock of its own starts with an old time until the network tells it. A WireGuard server refuses who
     * comes from before their last visit, and with the VPN up the right time couldn't come in: so the clock is waited for.
     */
    private suspend fun clockIsRight(p: LinkEntry) {
        var waited = 0L
        while (due(p) && !clockTold() && waited < CLOCK_MS) { delay(LOOK_MS); waited += LOOK_MS }
    }

    /** Whether it isn't before a time that it was already. */
    private fun clockTold(): Boolean = now() >= (prefs.string(kept + CLOCK)?.toLongOrNull() ?: 0)

    /**
     * Up. A server's name that isn't found is looked up again, since the network may be only just coming: after a power cut a
     * TV is there long before the router, so with nobody waiting it goes on for as long as it's wanted. A busy device that has
     * only just started can also be too slow for the tunnel's own service, so that is tried again then too. It returns
     * without having put anything up once something else is wanted, or the same [anew]. [shut]: nothing got out before this. When
     * another VPN app takes the place of that, it's over, as for one that is [watch]ed: the VPN isn't taken back from it.
     */
    private suspend fun up(p: LinkEntry, conf: TypedProfile, shut: Boolean, anew: () -> Boolean) {
        var names = 0; var others = 0
        val began = now()
        // (with another type chosen, this profile isn't tried again)
        fun still() = due(p) && use(p) == conf.type && !anew()
        var held = shut
        /** Looks after what lets nothing out: whether it's still there, and what the system says of it. */
        suspend fun there(): Boolean {
            if (!held && !engine.shut()) return true
            held = true
            val s = engine.stats() ?: return false
            keptOn = s.keptOn; blocks = s.blocks
            // (taken since that was read, or connected again by itself just before it was to be put up anew)
            if (!engine.shut()) { engine.stats() ?: return false; held = false }
            return true
        }
        while (still()) try {
            if (!there()) throw LinkFailed(LinkFailed.Why.TakenOver)
            if (!still()) return
            engine.up(conf, options().let { if (reached) it.copy(hold = true) else it }); isUp = true; running = p; turns++
            if (stats?.over != null) { overSaid(); stats = null; link = LinkState.Connecting }
            return
        } catch (e: LinkFailed) {
            // (nor by itself where the engine left what was up as it was: a switch of a choice isn't tried over and over)
            val alone = !pressed && !(e.kept && engine.isUp())
            val again = when (e.why) {
                LinkFailed.Why.NoName -> ++names < NAME_TRIES && now() - began < NAMES_MS || alone
                LinkFailed.Why.Other -> alone && ++others < OTHER_TRIES
                LinkFailed.Why.NotAllowed, LinkFailed.Why.Profile, LinkFailed.Why.TakenOver, LinkFailed.Why.Dismissed -> false
            }
            if (!again || !still()) throw e
            // (the tunnel to the server before may be a dead one, and names are asked for through it)
            // (not for the same profile again, as with a switch: what is up stays up)
            if (names == 1 && e.why == LinkFailed.Why.NoName && !engine.blocked() && !engine.shut() && !(running == p && engine.isUp())) {
                down()?.let { if (it.why == LinkFailed.Why.Dismissed) throw it }
            }
            // (nobody waits for it, but nothing gets out meanwhile: so what is the matter is said, though it goes on trying)
            if (engine.shut() && (names >= NAME_TRIES || now() - began >= NAMES_MS)) {
                stats = LinkStats(0, 0, 0, keptOn, blocks, over = e); link = LinkState.NoAnswer; note = e.note; detail = e.sentence
            }
            val pause = if (names >= NAME_TRIES) LATER_MS else NAME_MS
            var waited = 0L
            while (still() && waited < pause && there()) { delay(LOOK_MS); waited += LOOK_MS }
        }
    }

    /** Off, and why; not when something else is wanted by now. (An engine may have put back the tunnel that was there before.) */
    private suspend fun gaveUp(p: LinkEntry, why: LinkNote?, said: String? = null, left: Boolean = false) {
        val type = use(p)
        val n = asked
        // Where nothing gets out it stays so, also when something else is wanted by now, which is seen to next: only Disconnect opens it.
        if (engine.shut()) {
            engine.stopTrying()
            if (due(p) && use(p) == type) keep(p, why, said)
            return
        }
        // A block that holds stays until Disconnect, and so does what was up when the password window was closed, or what the
        // engine left as it was.
        if (due(p) && (engine.blocked() || (why == null || left) && engine.isUp())) {
            keep(running?.takeIf { engine.isUp() && it in profiles } ?: p, why, said)
            return
        }
        // (with no reason there is nothing to take down, and asking would open the password window again)
        // (another app's place now: Connect, which is still offered during that, makes a first connection)
        if (why == LinkNote.TakenOver) { reached = false; try { engine.lost() } catch (e: CancellationException) { throw e } catch (_: Exception) {}; gone() }
        else if (why == null) gone() else down()
        // (nor when the same was asked for once more meanwhile: that is seen to next)
        if (!due(p) || use(p) != type || asked != n) return
        // (what may work the next time is tried again when the device starts the next time)
        wanted = null; prefs.setBool(kept + WAS_ON, why == LinkNote.NoName || why == LinkNote.Failed); reached = false
        link = LinkState.Off; since = null; stats = null; speed = null; endpoint = null; note = why; detail = said; keptOn = false; blocks = false
        keepAlive(false)
    }

    /**
     * What the server says: it answered, not yet, or not for a while. [patience]: how long the first answer may take. [said]: why
     * connecting again went wrong is said already, and stays in the place of why the one before was over.
     */
    private suspend fun watch(p: LinkEntry, began: Long = now(), patience: Long = PATIENCE_MS, said: Boolean = false) {
        var last: Pair<LinkStats, Long>? = null
        while (due(p)) {
            val s = try { engine.stats() } catch (e: LinkFailed) { if (due(p)) gaveUp(p, e.note, e.sentence); return }
            if (!due(p)) return
            if (s == null) { gaveUp(p, if (engine.ended()) null else LinkNote.TakenOver); return }
            val at = now()
            speed = last?.let { linkSpeed(it.first, s, at - it.second) }; last = s to at
            stats = s; keptOn = s.keptOn; blocks = s.blocks
            val over = s.over
            if (over != null) {
                // (watched all the same: another VPN app can still take its place)
                link = LinkState.NoAnswer; since = null; speed = null
                if (!said) { note = over.note; detail = over.sentence }
                // (it may have been connected for less than a look. One that wasn't is never said to be over)
                reached = true
                delay(LOOK_MS); continue
            }
            // (an answer from before this tunnel isn't one; a second's room: the library rounds)
            val fresh = s.answered >= began - 1_000 && now() - s.answered < STALE_MS
            link = when {
                fresh -> LinkState.Connected
                link == LinkState.Connected || now() - began >= patience -> LinkState.NoAnswer
                else -> link
            }
            since = if (fresh) since ?: now() else null
            if (fresh && engine.keepsShut) reached = true
            if (fresh && s.answered - (prefs.string(kept + CLOCK)?.toLongOrNull() ?: 0) !in 0..60_000) prefs.setString(kept + CLOCK, s.answered.toString())
            delay(LOOK_MS)
        }
    }

    // MARK: profiles

    /**
     * [e]'s profile is kept now ([account]), in place of one that was there: it's in the list, and what is up gets it.
     * With the tunnel off it's the chosen one from now on, unless [stays].
     */
    protected fun took(e: LinkEntry, again: Boolean = true, stays: Boolean = false) {
        val i = profiles.indexOfFirst { account(it) == account(e) }
        val old = profiles.getOrNull(i)
        if (old != e) { if (old == null) profiles.add(e) else { profiles[i] = e; setKinds(old.id, PLAIN) }; write() }
        quiet()
        if (chosen == null || chosen == old || !on && !stays) { chosen = e; prefs.setString(kept + CHOSEN, e.id) }
        if (again && on && wanted == (old ?: e)) want(e)          // (its new keys)
        changed()
    }

    // What a fetch brought is kept in two steps, so that the slow one can be on [io] and the caller can look in between
    // whether [e] is still to be had: [writeTypes] there, then [keepTypes] on the main thread. Should it not be,
    // [removeTypes] takes back what was written.

    /** Only the secrets. Throws what the store throws, and may then have written some. */
    protected fun writeTypes(e: LinkEntry, found: Map<LinkType, String>) { for ((t, text) in found) secrets.set(account(e, t), text) }

    /** The secrets of [from]'s types that only a later version knows, under [to] too; whether there were any. */
    protected fun copyUnknown(from: LinkEntry, to: LinkEntry): Boolean {
        val unknown = kindsOf(from).has.filter { typeOf(it) == null }
        for (type in unknown) secrets.get(account(from, type))?.let { secrets.set(account(to, type), it) }
        return unknown.isNotEmpty()
    }

    /** The secrets of these types, as far as the store lets them go. */
    protected fun removeTypes(e: LinkEntry, types: Set<LinkType>) { for (t in types) try { secrets.remove(account(e, t)) } catch (_: Exception) {} }

    /**
     * [e] has the profiles of [types] from now on, which [writeTypes] has written, and it's [took]. Those it had before and
     * has no more are removed. The type that was chosen stays chosen, also when it is one of those: connecting is then
     * refused ([LinkNote.TypeGone]) until another is chosen, since someone who chose a disguised type may be where plain
     * WireGuard gives them away. A new entry gets WireGuard, or else the first there is. [like] is for an entry that takes
     * another's place: its choice comes along. Not [reconnect]: for an entry whose profile in use is as it was, when only
     * the other types were brought up to date. It isn't [took] then, so what is up stays up. Not [again]: it is [took], and
     * what is up stays up all the same. Not [later]: a type only a later version knows goes too. [stays] is [took]'s.
     */
    protected fun keepTypes(
        e: LinkEntry, types: Set<LinkType>, reconnect: Boolean = true, like: LinkEntry? = null, again: Boolean = true, later: Boolean = true,
        stays: Boolean = false,
    ) {
        val before = profiles.firstOrNull { account(it) == account(e) }
        val old = (like ?: before)?.let(::kindsOf)
        val chosenType = if (old != null) old.use
            else (if (LinkType.WireGuard in types) LinkType.WireGuard else types.minOrNull() ?: LinkType.WireGuard).id
        // (those of a later version stay: it finds them again)
        val (unknown, gone) = old?.has.orEmpty().filter { typeOf(it) == null }.partition { later }
        val stale = before?.let { has(it) - types }.orEmpty()
        // (said first: what is read meanwhile is then not there, and isn't taken for unreadable)
        setKinds(e.id, Kinds(chosenType, types.map { it.id }.toSet() + unknown, old?.was))
        if (reconnect) took(e, again, stays)
        removeTypes(e, stale)
        for (type in gone) try { secrets.remove(account(e, type)) } catch (_: Exception) {}
    }

    open fun remove(e: LinkEntry) {
        if (wanted == e) want(null) else if (chosen == e && !on) { prefs.setBool(kept + WAS_ON, false); reached = false }
        // (also a type the engine knows that no record names: left from a save that didn't finish; and a later version's)
        val gone = kindsOf(e).has + listOfNotNull(kindsOf(e).use) + (engine.types + LinkType.WireGuard).map { it.id }
        profiles.remove(e); write()
        for (type in gone) try { secrets.remove(account(e, type)) } catch (_: Exception) {}
        setKinds(e.id, PLAIN)
        // (with no profile left there is no choice to guard: what couldn't be read goes, and set up anew it is read again)
        if (profiles.isEmpty() && garbled) { garbled = false; kinds.clear(); prefs.setString(kept + KINDS, null) }
        if (chosen == e) { chosen = profiles.firstOrNull(); prefs.setString(kept + CHOSEN, chosen?.id); changed() }
    }

    /** The profile of the chosen type; null when it isn't there or can't be read. One that [has] no more isn't read at all. */
    private suspend fun conf(e: LinkEntry): TypedProfile? {
        val type = use(e) ?: return null
        if (type !in has(e)) return null
        return try { withContext(io) { secrets.get(account(e, type)) }?.let { TypedProfile(type, it) } } catch (x: CancellationException) { throw x } catch (_: Exception) { null }
    }

    // (a device's name has no "/"; a server's could)
    private fun read(): List<LinkEntry> = try {
        Json.decodeFromString(LIST, prefs.string(kept + PROFILES) ?: "[]").filter { '/' in it }.map { LinkEntry(it.substringBeforeLast('/'), it.substringAfterLast('/')) }
    } catch (_: IllegalArgumentException) { emptyList() }

    private fun write() = prefs.setString(kept + PROFILES, Json.encodeToString(LIST, profiles.map { it.id }))

    /**
     * Nothing written means WireGuard. What is written and can't be read doesn't: someone who chose a disguised type may be
     * where plain WireGuard gives them away. So each entry is read by itself, and what a later version added is let be.
     */
    private fun readKinds(): Map<String, Kinds> {
        val text = prefs.string(kept + KINDS) ?: return emptyMap()
        val all = try { Json.parseToJsonElement(text) as? JsonObject } catch (_: IllegalArgumentException) { null }
        if (all == null) {
            garbled = true
            return profiles.associate { it.id to unreadable(it, null) }
        }
        fun string(x: JsonElement?) = (x as? JsonPrimitive)?.takeIf { it.isString }?.content
        return all.entries.associate { (id, v) ->
            val o = v as? JsonObject
            val use = string(o?.get("use"))
            val has = (o?.get("has") as? JsonArray)?.map { string(it) }
            id to if (o == null || use == null || has == null) unreadable(profiles.firstOrNull { it.id == id }, v)
                else Kinds(use, has.filterNotNull().toSet(), o.takeIf { it.keys.any { k -> k != "use" && k != "has" } })
        }
    }

    /** With nothing to go by, [e] has the types there is a profile kept for, and none of them is taken as chosen. */
    private fun unreadable(e: LinkEntry?, was: JsonElement?): Kinds = Kinds(
        null,
        if (e == null) emptySet()
        else (engine.types + LinkType.WireGuard).filter { runCatching { secrets.get(account(e, it)) != null }.getOrDefault(true) }.map { it.id }.toSet(),
        was,
    )

    /**
     * Nothing is written for [PLAIN], so where there is only WireGuard the settings are as they always were. What couldn't
     * be read is written back as it was; where that was all of it, nothing is written until the person chooses ([chosenNow]).
     */
    private fun setKinds(id: String, k: Kinds, chosenNow: Boolean = false) {
        if ((kinds[id] ?: PLAIN) == k) return
        if (k == PLAIN) kinds.remove(id) else kinds[id] = k
        if (garbled && !chosenNow) return
        garbled = false
        val all = kinds.entries.sortedBy { it.key }.associate { (i, v) -> i to written(v) }
        prefs.setString(kept + KINDS, if (all.isEmpty()) null else JsonObject(all).toString())
    }

    private fun written(k: Kinds): JsonElement {
        val use = k.use ?: return k.was ?: JsonNull
        val has = k.has.sortedWith(compareBy<String> { typeOf(it)?.ordinal ?: LinkType.entries.size }.thenBy { it })
        return JsonObject((k.was as? JsonObject).orEmpty() + mapOf("use" to JsonPrimitive(use), "has" to JsonArray(has.map(::JsonPrimitive))))
    }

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
        private const val REACHED = "reached"
        private const val CHOSEN = "chosen"
        private const val PROFILES = "profiles"
        private const val KINDS = "types"
        private val LIST = ListSerializer(String.serializer())
    }
}
