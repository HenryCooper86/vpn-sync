package local.vpnsync.tv

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.IOException
import java.net.InetAddress
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import local.vpnsync.link.LinkEngine
import local.vpnsync.link.LinkEntry
import local.vpnsync.link.LinkFailed
import local.vpnsync.link.LinkModel
import local.vpnsync.link.LinkNote
import local.vpnsync.link.LinkOptions
import local.vpnsync.link.LinkState
import local.vpnsync.link.LinkStats
import local.vpnsync.link.ProfileCheck
import local.vpnsync.platform.Prefs
import local.vpnsync.platform.Secrets
import local.vpnsync.ssh.ExportedServer

/** A tunnel with nothing to choose about it, as on a TV (the TV's own is link/WireGuardTunnel.kt, the phone's too). */
interface TvTunnel : LinkEngine {
    /** Puts [conf] up in place of what's there. Throws [TvTunnelFailed]. */
    suspend fun up(conf: String)
    override suspend fun up(profile: String, options: LinkOptions) = up(profile)
}

class TvTunnelFailed(why: LinkFailed.Why, cause: Throwable? = null) : LinkFailed(why, cause) { typealias Why = LinkFailed.Why }

// connecting is the same as in the other apps (link/LinkModel.kt)
typealias TvStats = LinkStats
typealias TvLink = LinkState
typealias TvNote = LinkNote
typealias TvEntry = LinkEntry

/** The TV app's state: connecting, under the TV's own settings, and getting profiles from a phone or computer. */
class TvModel(
    prefs: Prefs, secrets: Secrets, tunnel: LinkEngine, scope: CoroutineScope,
    /** The TV's own address on the home network, or null without one. */
    private val address: () -> InetAddress?,
    now: () -> Long = System::currentTimeMillis,
    keepAlive: (Boolean) -> Unit = {},
    /** Another app's VPN is on: Android then keeps what comes from the home network from every app it covers. */
    private val otherVpn: () -> Boolean = { false },
    /** Keeps servers that were sent; false when the TV couldn't. */
    private val takeServers: suspend (List<ExportedServer>) -> Boolean = { false },
) : LinkModel(prefs, secrets, tunnel, scope, "tv.", now, keepAlive) {
    private val types = tunnel.types

    /** [connectAgain], after the TV started or Android started the app's process again. */
    fun resume(tvStarted: Boolean) = connectAgain(tvStarted)

    /**
     * Keeps [p] and connects with its type from now on. It takes the place of the one of that type for the same server and
     * device; other types stay. False when the TV couldn't.
     */
    fun keep(p: TvProfile): Boolean {
        val e = TvEntry(p.server.trim().take(60), p.device.trim().take(60))
        if (e.server.isEmpty() || e.device.isEmpty() || (e.server + e.device).any { it < ' ' || it == '/' }) return false
        val type = ProfileCheck.typeOf(p.conf)?.takeIf { it in types } ?: return false
        // (what isn't in the list yet has nothing kept, though [has] says WireGuard for it)
        val before = if (e in profiles) has(e) else emptySet()
        try { writeTypes(e, mapOf(type to p.conf)) } catch (_: Exception) { return false }
        keepTypes(e, before + type, use = type)
        return true
    }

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
        }, types = types)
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
}
