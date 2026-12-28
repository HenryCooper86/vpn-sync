package local.vpnsync.link

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.EmptyCoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import local.vpnsync.model.StoreError
import local.vpnsync.model.sentences
import local.vpnsync.platform.Prefs
import local.vpnsync.platform.Secrets
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.store.wireGuardProfile
import local.vpnsync.tr
import local.vpnsync.tv.WireGuardConf

/** What became of a change to a device on its server. */
enum class KeysChange { Done, NotDone, /** The answer was lost, or only part of it was done. */ Unsure }

/**
 * This phone, tablet or computer as a device of the person's own servers: which device it is on each, and connecting as it.
 * One per process, made by the app and not by a window: the connection stays when the activity or the window goes, and under
 * the app lock. So it has no [Store] of its own (that one can be swapped for the sample's): who needs a server hands it in.
 *
 * Settings are `this.*`; a server's profile is the secret `this.<server>`. Everything here is called on the main thread.
 */
class ThisDevice(
    prefs: Prefs, secrets: Secrets, private val tunnel: LinkEngine, scope: CoroutineScope,
    now: () -> Long = System::currentTimeMillis, keepAlive: (Boolean) -> Unit = {}, options: () -> LinkOptions = { LinkOptions() },
    io: CoroutineContext = EmptyCoroutineContext,
) : LinkModel(prefs, secrets, tunnel, scope, "this.", now, keepAlive, options, io) {
    /** The server whose profile is being fetched, or null. */
    var fetching: String? by mutableStateOf(null); private set
    /** What went wrong with a profile, as it's to be shown on the card; null when nothing did. */
    var problem: String? by mutableStateOf(null); private set

    /** (One for each server, whatever the device is called there.) */
    override fun account(e: LinkEntry): String = kept + e.server

    /** For how many seconds it has been connected, or null when it isn't. */
    fun connectedFor(): Long? = since?.let { ((now() - it) / 1000).coerceAtLeast(0) }

    /** Which device this one is on [server], or null when it isn't set up there. */
    fun entry(server: String): LinkEntry? = profiles.firstOrNull { it.server == server }

    override fun connect() { problem = null; leftOver = null; super.connect() }
    override fun disconnect() { problem = null; disconnects++; super.disconnect() }
    private var disconnects = 0

    // MARK: its profile

    /** This device is [device] on [server] from now on: its profile is fetched and kept. Throws what to show in the sheet; then nothing changed. */
    suspend fun setUp(store: Store, server: String, device: String) {
        problem = null
        take(store, LinkEntry(server, device), again = false)
    }

    /**
     * Get Its Profile Again: when it's to be connected through [server], disconnected first (a tunnel that doesn't answer lets
     * nothing else out), then fetched, then connected again. False when it couldn't be, and [problem] says why; the one it had stays.
     */
    suspend fun getAgain(store: Store, server: String): Boolean {
        val e = entry(server) ?: return false
        problem = null
        return direct(wanted == e, false) {
            try { take(store, e, again = true); true } catch (x: CancellationException) { throw x } catch (x: Exception) { problem = said(x); false }
        }
    }

    /** This device doesn't use [server]'s VPN any more: disconnected if it does now, and its profile is gone from here. The device stays on the server. */
    fun forget(server: String) { entry(server)?.let { problem = null; remove(it) } }

    /** Stop Using the VPN on This Phone: [forget] for every server, and it doesn't connect at the start any more. */
    fun stopUsing() {
        val first = beforeStopping ?: return forgetAll()
        problem = null
        scope.launch {
            try { settled(); first() } catch (e: LinkFailed) {
                if (e.why != LinkFailed.Why.Dismissed) problem = tr("Nothing was removed.").let { n -> e.sentence?.let { sentences(it, n) } ?: n }
                return@launch
            }
            forgetAll()
        }
    }

    private fun forgetAll() { for (e in profiles.toList()) forget(e.server); problem = null; connectAtStart(false); whenStopped() }

    /**
     * For an engine whose tunnel outlives the app: everything is taken down before [stopUsing] removes a profile. Throws
     * [LinkFailed] when it couldn't, and then nothing is removed.
     */
    var beforeStopping: (suspend () -> Unit)? = null

    /**
     * With the last profile gone, however it went, there's nothing left to connect with: as [stopUsing], what goes with it goes off.
     * A block of the engine's own that holds for [e] stays.
     */
    override fun remove(e: LinkEntry) {
        if (wanted == e && tunnel.blocked()) leave()
        super.remove(e)
        if (profiles.isEmpty()) whenStopped()
    }

    // MARK: left on the computer, with no profile here for it

    /** null: nothing. Else there is a tunnel or a connection of ours that no profile here goes with, and whether it blocks. */
    var leftOver: Boolean? by mutableStateOf(null)
    /** What Disconnect does for it; throws [LinkFailed]. */
    var endLeftOver: suspend () -> Unit = {}

    fun disconnectLeftOver() {
        problem = null
        scope.launch {
            try { endLeftOver(); leftOver = null } catch (e: LinkFailed) { if (e.why != LinkFailed.Why.Dismissed) problem = e.sentence }
        }
    }

    // MARK: a block of the engine's own, and changes that would lift it

    /** Whether the change [around] makes for these has to do with a block that holds: what the person is told before it. */
    private fun inTheWay(store: Store, server: String, devices: List<String>): Boolean {
        val up = wanted
        return tunnel.blocked() && up != null && up.device in devices && (up.server == server || goesInThrough(store, server))
    }

    /** Before Get Its Profile Again, or new keys: it's lifted for a moment. null when none is in the way. */
    fun blockLifts(store: Store, server: String, devices: List<String> = listOfNotNull(entry(server)?.device)): String? =
        if (!inTheWay(store, server, devices)) null
        else tr("“Block the internet without the VPN” is lifted for a moment while the new profile is fetched, and is put back afterwards.")

    /** Before the device or the server is removed: the block stays. null when none is in the way. */
    fun blockStays(store: Store, server: String, devices: List<String> = listOfNotNull(entry(server)?.device)): String? =
        if (!inTheWay(store, server, devices)) null
        else tr("“Block the internet without the VPN” stays on: this computer will have no internet until you disconnect.")

    /** What else goes off with [stopUsing], and with the last profile (the platform's own choices). */
    var whenStopped: () -> Unit = {}

    /** What the card says about connecting by itself when it can't (the platform's own: [Away.warning]). */
    var warning: () -> String? = { null }

    /** (Two at once would write over each other.) */
    private val taking = Mutex()

    private suspend fun take(store: Store, e: LinkEntry, again: Boolean) = taking.withLock {
        fun gone() = store.server(e.server) == null || again && entry(e.server) != e
        val conf = fetch(store, e)
        if (gone()) return@withLock
        try { withContext(io) { secrets.set(account(e), conf) } } catch (x: CancellationException) { throw x } catch (x: Exception) { throw StoreError.Failed(tr("Couldn't save the profile: %@", said(x))) }
        // (forgotten while it was being written)
        if (gone()) { try { withContext(io) { secrets.remove(account(e)) } } catch (x: CancellationException) { throw x } catch (_: Exception) {}; return@withLock }
        took(e)
    }

    private suspend fun fetch(store: Store, e: LinkEntry): String {
        fetching = e.server
        try {
            // (it's finished also when the app is left meanwhile)
            val conf = store.changing { store.wireGuardProfile(e.server, e.device) }
                ?: throw StoreError.Failed(tr("%@ has no WireGuard profile, which is what VPN Sync connects with.", e.device))
            when (WireGuardConf.problem(conf)) {
                null -> return conf
                WireGuardConf.Problem.Disguised -> throw StoreError.Failed(tr("This profile has the stronger disguise, which VPN Sync can't connect with yet."))
                else -> throw StoreError.Failed(tr("%@'s profile on %@ can't be used here.", e.device, e.server))
            }
        } finally { fetching = null }
    }

    // MARK: changes on the server that cut this device off

    /**
     * Runs [change], which gives [devices] new keys on [server] or [removes] them. If this device is one of them and connected
     * through that server, the command would cut off its own way there: so it's disconnected first, then the change is made,
     * then the new profile is fetched and it's connected again; or the profile is forgotten. The person may press Disconnect
     * meanwhile, or choose another server, and that's then how it is. When it isn't connected, only the profile is seen to.
     */
    suspend fun around(store: Store, server: String, devices: List<String>, removes: Boolean, change: suspend () -> KeysChange) {
        val mine = entry(server)?.takeIf { it.device in devices }
        val up = wanted
        // (with two servers in a row the profile is one server's and goes in through the other)
        val cut = up != null && up.device in devices && (up.server == server || goesInThrough(store, server))
        // (a block stays when this device is removed: the change goes through the tunnel then, which it may cut itself)
        val held = tunnel.blocked()
        direct(cut && !(held && removes), Unit) {
            val r = change()
            if (mine == null || entry(server) != mine || r == KeysChange.NotDone) return@direct
            if (r == KeysChange.Done && removes) { forget(server); return@direct }
            try { take(store, mine, again = true) } catch (x: CancellationException) { throw x } catch (x: Exception) {
                // the one it has is good for nothing now; not known for sure, it's tried
                if (r == KeysChange.Done) {
                    // (with a block the old one is put up again, so that the block is)
                    if (wanted == mine && !held) disconnect()
                    problem = sentences(tr("The keys were replaced, but the new profile didn't get here."), said(x))
                }
            }
        }
    }

    private fun goesInThrough(store: Store, server: String): Boolean {
        val host = endpoint?.substringBeforeLast(':')?.removeSurrounding("[", "]") ?: return false
        return store.server(server)?.hosts?.any { it.equals(host, ignoreCase = true) } == true
    }

    /** Runs [what] with the tunnel down when [needed], and gives it time to be up again: what comes next goes through it. */
    private suspend fun <T> direct(needed: Boolean, refusedThen: T, what: suspend () -> T): T {
        if (!needed) return what()
        val held = tunnel.blocked()
        val pressed = disconnects
        try { return off(what) { refusedThen } } finally {
            withTimeoutOrNull(PATIENCE_MS) { settled() }
            if (held && !on && !tunnel.blocked() && pressed == disconnects) {
                val gone = tr("The block couldn't be put back: until you connect, this computer can use the internet outside the VPN.")
                problem = problem?.let { sentences(it, gone) } ?: gone
            }
        }
    }

    // MARK: the list of servers changes

    /** A server has another name now (an import): the same server, so its profile goes along. */
    internal fun renamed(old: String, new: String) {
        val e = entry(old) ?: return
        val was = chosen
        if (entry(new) == null) {
            val n = LinkEntry(new, e.device)
            try { secrets.get(account(e))?.let { secrets.set(account(n), it); took(n) } } catch (_: Exception) {}
        }
        // (what is up goes over to the new name with it)
        (if (was == e) entry(new) else was)?.let { choose(it) }
        remove(e)
    }
}

/** [ThisDevice.around] where the app connects by itself; else just [change]. */
internal suspend fun Store.changingKeys(server: String, devices: List<String>, removes: Boolean, change: suspend () -> KeysChange) {
    val t = thisDevice
    if (t == null) change() else t.around(this, server, devices, removes, change)
}
