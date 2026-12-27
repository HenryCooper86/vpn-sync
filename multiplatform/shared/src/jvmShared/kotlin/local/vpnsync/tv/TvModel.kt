package local.vpnsync.tv

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.IOException
import java.net.InetAddress
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import local.vpnsync.platform.Prefs
import local.vpnsync.platform.Secrets
import local.vpnsync.ssh.ExportedServer

/** What the TV app needs of the system's VPN. The Android app has it (tvApp's WireGuardTunnel); the tests have one of their own. */
interface TvTunnel {
    /** Whether Android lets this app be the VPN. */
    fun allowed(): Boolean
    /** Asks the person, with Android's own question; whether they said yes. */
    suspend fun ask(): Boolean
    /** Puts [conf] up in place of what's there. Throws [TvTunnelFailed]. */
    suspend fun up(conf: String)
    suspend fun down()
    /** null when no tunnel is up (another VPN app took over, or Android ended it). */
    suspend fun stats(): TvStats?
}

/** Bytes since the tunnel is up, and when the server last answered (ms since 1970, 0: not yet). */
data class TvStats(val received: Long, val sent: Long, val answered: Long)

class TvTunnelFailed(val why: Why, cause: Throwable? = null) : Exception(why.name, cause) { enum class Why { NotAllowed, NoName, Other } }

enum class TvLink { Off, Connecting, Connected, NoAnswer }
/** Why it's off though it was wanted, or what else to say once. */
enum class TvNote { NotAllowed, NoName, Failed, TakenOver, NotReadable }

/** A profile on the TV, without its key. */
data class TvEntry(val server: String, val device: String) { val id: String get() = "$server/$device" }

/**
 * The TV app's state. Everything here runs on the main thread ([scope]'s); the tunnel and the receiver go to threads of
 * their own. What is up follows what is wanted: presses only change [wanted], and one worker brings the tunnel to it, so
 * quick presses can't leave it half way.
 */
class TvModel(
    private val prefs: Prefs, private val secrets: Secrets, private val tunnel: TvTunnel, private val scope: CoroutineScope,
    /** The TV's own address on the home network, or null without one. */
    private val address: () -> InetAddress?,
    private val now: () -> Long = System::currentTimeMillis,
    /** Told when it's to be connected and when no longer (the Android service that keeps the app alive meanwhile). */
    private val keepAlive: (Boolean) -> Unit = {},
    /** Another app's VPN is on: Android then keeps what comes from the home network from every app it covers. */
    private val otherVpn: () -> Boolean = { false },
    /** Keeps servers that were sent; false when the TV couldn't. */
    private val takeServers: suspend (List<ExportedServer>) -> Boolean = { false },
) {
    val profiles = mutableStateListOf<TvEntry>()
    var chosen: TvEntry? by mutableStateOf(null); private set
    var link: TvLink by mutableStateOf(TvLink.Off); private set
    var note: TvNote? by mutableStateOf(null); private set
    var stats: TvStats? by mutableStateOf(null); private set
    /** Since when it's connected, on [now]'s clock. */
    var since: Long? by mutableStateOf(null); private set
    var endpoint: String? by mutableStateOf(null); private set

    /** Connect again when the TV starts, if it was connected when it was turned off. */
    var atStart: Boolean by mutableStateOf(prefs.bool(AT_START) ?: false); private set

    private var wanted: TvEntry? = null
    /** Whether a person is there, waiting for it; else it was the TV that started, and nobody would try again. */
    private var pressed = false
    private val work = Channel<Unit>(Channel.CONFLATED)
    private val worker: Job

    init {
        profiles.addAll(read())
        chosen = profiles.firstOrNull { it.id == prefs.string(CHOSEN) } ?: profiles.firstOrNull()
        worker = scope.launch { for (x in work) bring() }
    }

    val on: Boolean get() = link != TvLink.Off

    // MARK: connecting

    fun press() { if (on) disconnect() else connect() }

    fun connect() {
        val p = chosen ?: return
        note = null
        scope.launch {
            if (!tunnel.allowed() && !tunnel.ask()) { note = TvNote.NotAllowed; return@launch }
            want(p)
        }
    }

    fun disconnect() { note = null; want(null) }

    fun choose(p: TvEntry) {
        if (p !in profiles) return
        chosen = p
        prefs.setString(CHOSEN, p.id)
        if (on && wanted != p) want(p)
    }

    fun connectAtStart(yes: Boolean) { atStart = yes; prefs.setBool(AT_START, yes) }

    /** After the TV started, or Android started the app's process again: up again if it was, without asking anything. */
    fun resume(tvStarted: Boolean) {
        if (on || prefs.bool(WAS_ON) != true) return
        // (turned off with the TV, then: opening the app later doesn't connect either)
        if (tvStarted && !atStart) { prefs.setBool(WAS_ON, false); return }
        if (chosen != null && tunnel.allowed()) want(chosen, pressed = false)
    }

    private fun want(p: TvEntry?, pressed: Boolean = true) {
        wanted = p; this.pressed = pressed
        prefs.setBool(WAS_ON, p != null)
        link = if (p == null) TvLink.Off else TvLink.Connecting
        since = null; stats = null
        keepAlive(p != null)
        work.trySend(Unit)
    }

    private var watching: Job? = null

    private suspend fun bring() {
        watching?.cancel(); watching = null
        val p = wanted
        if (p == null) { try { tunnel.down() } catch (e: CancellationException) { throw e } catch (_: Exception) {}; endpoint = null; return }
        val conf = conf(p)
        if (conf == null) { gaveUp(p, TvNote.NotReadable); return }
        endpoint = WireGuardConf.endpoint(conf)
        clockIsRight(p)
        if (wanted != p) return
        try { up(p, conf) } catch (e: TvTunnelFailed) {
            gaveUp(p, when (e.why) { TvTunnelFailed.Why.NotAllowed -> TvNote.NotAllowed; TvTunnelFailed.Why.NoName -> TvNote.NoName; TvTunnelFailed.Why.Other -> TvNote.Failed })
            return
        }
        if (wanted == p) watching = scope.launch { watch(p) }
    }

    /**
     * A TV without a clock of its own starts with an old time until the network tells it. A WireGuard server refuses who
     * comes from before their last visit, and with the VPN up the right time couldn't come in: so the clock is waited for.
     */
    private suspend fun clockIsRight(p: TvEntry) {
        val last = prefs.string(CLOCK)?.toLongOrNull() ?: return
        var waited = 0L
        while (wanted == p && now() < last && waited < CLOCK_MS) { delay(LOOK_MS); waited += LOOK_MS }
    }

    /**
     * Up. A server's name that isn't found is looked up again, since the network may be only just coming: after a power cut the
     * TV is there long before the router, so with nobody waiting it goes on for as long as it's wanted. A busy TV that has only
     * just started can also be too slow for the tunnel's own service, so that is tried again then too.
     */
    private suspend fun up(p: TvEntry, conf: String) {
        var names = 0; var others = 0
        val began = now()
        while (wanted == p) try { tunnel.up(conf); return } catch (e: TvTunnelFailed) {
            val again = when (e.why) {
                TvTunnelFailed.Why.NoName -> ++names < NAME_TRIES && now() - began < NAMES_MS || !pressed
                TvTunnelFailed.Why.Other -> !pressed && ++others < OTHER_TRIES
                TvTunnelFailed.Why.NotAllowed -> false
            }
            if (!again || wanted != p) throw e
            // (the tunnel to the server before may be a dead one, and names are asked for through it)
            if (names == 1 && e.why == TvTunnelFailed.Why.NoName) try { tunnel.down() } catch (x: CancellationException) { throw x } catch (_: Exception) {}
            val pause = if (names >= NAME_TRIES) LATER_MS else NAME_MS
            var waited = 0L
            while (wanted == p && waited < pause) { delay(LOOK_MS); waited += LOOK_MS }
        }
    }

    /** Off, and why; not when something else is wanted by now. */
    private suspend fun gaveUp(p: TvEntry, why: TvNote) {
        try { tunnel.down() } catch (e: CancellationException) { throw e } catch (_: Exception) {}
        if (wanted != p) return
        // (what may work the next time is tried again when the TV starts the next time)
        wanted = null; prefs.setBool(WAS_ON, why == TvNote.NoName || why == TvNote.Failed)
        link = TvLink.Off; since = null; stats = null; endpoint = null; note = why
        keepAlive(false)
    }

    /** What the server says: it answered, not yet, or not for a while. */
    private suspend fun watch(p: TvEntry) {
        val began = now()
        while (wanted == p) {
            val s = tunnel.stats()
            if (wanted != p) return
            if (s == null) { gaveUp(p, TvNote.TakenOver); return }
            stats = s
            // (an answer from before this tunnel isn't one; a second's room: the library rounds)
            val fresh = s.answered >= began - 1_000 && now() - s.answered < STALE_MS
            link = when {
                fresh -> TvLink.Connected
                link == TvLink.Connected || now() - began >= PATIENCE_MS -> TvLink.NoAnswer
                else -> link
            }
            since = if (fresh) since ?: now() else null
            if (fresh && s.answered - (prefs.string(CLOCK)?.toLongOrNull() ?: 0) !in 0..60_000) prefs.setString(CLOCK, s.answered.toString())
            delay(LOOK_MS)
        }
    }

    // MARK: profiles

    /** Keeps [p], in place of the one with the same server and device; false when the TV couldn't. */
    fun keep(p: TvProfile): Boolean {
        val e = TvEntry(p.server.trim().take(60), p.device.trim().take(60))
        if (e.server.isEmpty() || e.device.isEmpty() || (e.server + e.device).any { it < ' ' || it == '/' }) return false
        try { secrets.set(ACCOUNT + e.id, p.conf) } catch (_: Exception) { return false }
        if (e !in profiles) { profiles.add(e); write() }
        note = null
        if (chosen == null || !on) { chosen = e; prefs.setString(CHOSEN, e.id) }
        if (on && wanted == e) want(e)          // (its new keys)
        return true
    }

    fun remove(e: TvEntry) {
        if (wanted == e) want(null) else if (chosen == e && !on) prefs.setBool(WAS_ON, false)
        profiles.remove(e); write()
        try { secrets.remove(ACCOUNT + e.id) } catch (_: Exception) {}
        if (chosen == e) { chosen = profiles.firstOrNull(); prefs.setString(CHOSEN, chosen?.id) }
    }

    private fun conf(e: TvEntry): String? = try { secrets.get(ACCOUNT + e.id) } catch (_: Exception) { null }

    private fun read(): List<TvEntry> = try {
        Json.decodeFromString(LIST, prefs.string(PROFILES) ?: "[]").mapNotNull { id -> id.split("/").takeIf { it.size == 2 }?.let { TvEntry(it[0], it[1]) } }
    } catch (_: IllegalArgumentException) { emptyList() }

    private fun write() = prefs.setString(PROFILES, Json.encodeToString(LIST, profiles.map { it.id }))

    // MARK: getting one

    sealed class Adding {
        object NoNetwork : Adding()
        object OtherVpn : Adding()
        class Waiting(val at: TvAddress) : Adding()
        class Got(val entry: TvEntry) : Adding()
        /** The code is used up: 10 minutes, or 10 wrong tries. */
        object Over : Adding()
    }
    var adding: Adding? by mutableStateOf(null); private set
    private var receiver: TvReceiver? = null
    private var timer: Job? = null

    /** A new code on the screen, and the port open. */
    fun add() {
        stopAdding()
        val host = address()
        if (host == null) { adding = Adding.NoNetwork; return }
        if (otherVpn()) { adding = Adding.OtherVpn; return }
        var got: TvEntry? = null
        lateinit var r: TvReceiver
        r = TvReceiver(host, taken = { p ->
            // (on the main thread, as all of this: the receiver's own waits for it)
            val kept = kotlinx.coroutines.runBlocking(scope.coroutineContext.minusKey(Job)) {
                receiver === r && when (p) {
                    is TvProfile -> keep(p).also { if (it) got = TvEntry(p.server.trim().take(60), p.device.trim().take(60)) }
                    is TvServerKeys -> takeServers(p.servers)
                }
            }
            if (kept) TvReceiver.OK else TvReceiver.NOT_KEPT
        }, ended = { why ->
            scope.launch {
                if (receiver !== r) return@launch
                stopAdding()
                // (servers: their own part of the app shows what's next, TvServers.take)
                adding = if (why == TvReceiver.End.Taken) got?.let { Adding.Got(it) } else Adding.Over
            }
        })
        val at = try { r.start() } catch (_: IOException) { adding = Adding.NoNetwork; return }
        receiver = r
        adding = Adding.Waiting(at)
        timer = scope.launch { delay(TvReceiver.MINUTES * 60_000L); if (receiver === r) { stopAdding(); adding = Adding.Over } }
    }

    /** The screen with the code is gone: so is the code. */
    fun stopAdding() {
        timer?.cancel(); timer = null
        receiver?.close(); receiver = null
        adding = null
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
        const val WAS_ON = "tv.on"
        /** When the server last answered: the clock was right then. */
        const val CLOCK = "tv.clock"
        private const val AT_START = "tv.atStart"
        private const val CHOSEN = "tv.chosen"
        private const val PROFILES = "tv.profiles"
        private const val ACCOUNT = "tv."
        private val LIST = ListSerializer(String.serializer())
    }
}
