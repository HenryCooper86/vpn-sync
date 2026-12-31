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
import local.vpnsync.store.deviceProfiles
import local.vpnsync.tr
import local.vpnsync.tv.WireGuardConf

/** What became of a change to a device on its server. */
enum class KeysChange { Done, NotDone, /** The answer was lost, or only part of it was done. */ Unsure }

/**
 * This phone, tablet or computer as a device of the person's own servers: which device it is on each, and connecting as it.
 * One per process, made by the app and not by a window: the connection stays when the activity or the window goes, and under
 * the app lock. So it has no [Store] of its own (that one can be swapped for the sample's): who needs a server hands it in.
 *
 * Settings are `this.*`; a server's WireGuard profile is the secret `this.<server>`, one of another type
 * `this/<type>/<server>` ([LinkModel]). Everything here is called on the main thread.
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

    /** The kinds of VPN this app can put up here. */
    val types: Set<LinkType> get() = tunnel.types

    /**
     * The server [e]'s WireGuard profile goes in through, when that is another of the person's servers than its own (two
     * servers in a row); null when it goes straight there, or that can't be told.
     */
    suspend fun firstThrough(store: Store, e: LinkEntry): String? {
        val conf = try { withContext(io) { secrets.get(account(e)) } } catch (x: CancellationException) { throw x } catch (_: Exception) { null }
        val host = conf?.let { hostOf(WireGuardConf.endpoint(it)) } ?: return null
        if (isAt(store, e.server, host)) return null
        return store.servers.firstOrNull { it.name != e.server && isAt(store, it.name, host) }?.name
    }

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
     * Every type comes at once, and those the server has no more go (the chosen one stays chosen: [LinkNote.TypeGone]).
     */
    suspend fun getAgain(store: Store, server: String): Boolean {
        val e = entry(server) ?: return false
        problem = null
        return direct(wanted == e, false) {
            try { take(store, e, again = true); true } catch (x: CancellationException) { throw x } catch (x: Exception) { problem = said(x); false }
        }
    }

    /**
     * What else this device has on [server] that isn't here yet is fetched and added: for a set-up from before there
     * were types, one made by an app that knew fewer of them, and a server that got another since. Nothing goes down, and
     * the profiles that are here aren't written again. Once while the app runs, unless the person asks [again]. With the
     * chosen type gone, that one is among what is looked for. Throws what to show.
     */
    suspend fun lookForTypes(store: Store, server: String, again: Boolean = false) = taking.withLock {
        val e = entry(server) ?: return@withLock
        val others = tunnel.types - has(e)
        if (others.isEmpty() || !again && e in looked) return@withLock
        bring(store, e, again = true, only = others)
        looked += e
    }
    private val looked = mutableSetOf<LinkEntry>()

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

    /** Whether the change [around] makes for these is to what is up, with a block that holds, or a connection that is over and lets nothing out. */
    private fun inTheWay(store: Store, server: String, devices: List<String>, holds: Boolean = tunnel.blocked()): Boolean {
        val up = wanted
        return holds && up != null && up.device in devices && (up.server == server || goesInThrough(store, server))
    }

    /** Before Get Its Profile Again, or new keys: it's lifted for a moment, or everything goes outside for one ([LinkEngine.shut]). null when neither is in the way. */
    fun blockLifts(store: Store, server: String, devices: List<String> = listOfNotNull(entry(server)?.device)): String? =
        if (inTheWay(store, server, devices, tunnel.shut())) tr("VPN Sync turns the VPN off to fetch the new profile. Until it's connected again, everything on this device uses the internet outside the VPN.")
        else if (!inTheWay(store, server, devices)) null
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

    private suspend fun take(store: Store, e: LinkEntry, again: Boolean, only: Set<LinkType>? = null, must: Boolean = false) =
        taking.withLock { bring(store, e, again, only, must) }

    /**
     * [e]'s profiles are fetched and kept; [taking] is held. With [only], those types alone are brought up to date, and
     * what is up is put up again only when the one it uses is among them. With [must], all of those have to come: else it
     * throws and nothing changes.
     */
    private suspend fun bring(store: Store, e: LinkEntry, again: Boolean, only: Set<LinkType>?, must: Boolean = false) {
        fun gone() = store.server(e.server) == null || again && entry(e.server) != e
        val all = fetch(store, e)
        if (gone()) return
        // (one that can't be used was left out of [all]: that is no sign the server has it no more)
        if (must && only != null && !all.keys.containsAll(only)) throw StoreError.Failed(tr("%@'s profile on %@ can't be used here.", e.device, e.server))
        // (when that would leave none, everything that did come is taken)
        val part = only?.takeIf { (has(e) - it).isNotEmpty() || all.keys.any { t -> t in it } }
        val found = if (part == null) all else all.filterKeys { it in part }
        try { withContext(io) { write(e, found) } } catch (x: CancellationException) { throw x } catch (x: Exception) { throw StoreError.Failed(tr("Couldn't save the profile: %@", said(x))) }
        // (forgotten while it was being written)
        if (gone()) { val added = found.keys + has(e); withContext(io) { removeTypes(e, added) }; return }
        if (part == null) keepTypes(e, found.keys)
        // (up again only when the profile in use is one that was brought, or one that went)
        else keepTypes(e, has(e) - part + found.keys, reconnect = use(e)?.let { it in part && (it in has(e) || it in found) } == true)
    }

    /** All of [found] or nothing: when the store fails part way, what was there before is put back, as far as it lets that. */
    private fun write(e: LinkEntry, found: Map<LinkType, String>) {
        val before = found.keys.associateWith { t -> runCatching { secrets.get(account(e, t)) } }
        try { writeTypes(e, found) } catch (x: Exception) {
            for ((t, was) in before) was.onSuccess { old ->
                if (old == null) removeTypes(e, setOf(t)) else runCatching { secrets.set(account(e, t), old) }
            }
            throw x
        }
    }

    /** What the device has on the server that the engine can connect with, in the order a choice lists them; never empty. */
    private suspend fun fetch(store: Store, e: LinkEntry): Map<LinkType, String> {
        fetching = e.server
        try {
            // (it's finished also when the app is left meanwhile)
            val offered = store.changing { store.deviceProfiles(e.server, e.device) }.filterKeys { it in tunnel.types }
            val found = offered.filter { (type, text) -> ProfileCheck.problem(TypedProfile(type, text)) == null }
            if (found.isNotEmpty()) return found
            val (type, text) = offered.entries.firstOrNull() ?: throw StoreError.Failed(
                if (tunnel.types == setOf(LinkType.WireGuard)) tr("%@ has no WireGuard profile, which is what VPN Sync connects with.", e.device)
                else tr("%@ has no profile that VPN Sync can connect with.", e.device),
            )
            throw StoreError.Failed(
                when (ProfileCheck.problem(TypedProfile(type, text))) {
                    WireGuardConf.Problem.Disguised -> tr("This profile has the stronger disguise, which VPN Sync can't connect with yet.")
                    // (a link written by older server tools: updating them writes the links again, with the certificate)
                    WireGuardConf.Problem.NoPin -> tr("This Hysteria2 link has no certificate pin, so VPN Sync can't tell your server from another. Choose Set Up This Server… in the server's menu, then try again.")
                    else -> tr("%@'s profile on %@ can't be used here.", e.device, e.server)
                },
            )
        } finally { fetching = null }
    }

    // MARK: changes on the server that cut this device off

    /**
     * Runs [change], which gives [devices] new keys on [server] or [removes] them. If this device is one of them and connected
     * through that server, the command would cut off its own way there: so it's disconnected first, then the change is made,
     * then the new profile is fetched and it's connected again; or the profile is forgotten. The person may press Disconnect
     * meanwhile, or choose another server, and that's then how it is. When it isn't connected, only the profile is seen to.
     * A change to some [types] alone (a disguise) leaves a connection with another one up, and only fetches. So does one
     * that doesn't [cuts] the profile in use off (the stronger disguise is added beside the standard one): it runs through
     * the VPN, and the connection goes over to the new profile once that is here.
     */
    suspend fun around(
        store: Store, server: String, devices: List<String>, removes: Boolean, types: Set<LinkType> = EVERY_TYPE, cuts: Boolean = true,
        change: suspend () -> KeysChange,
    ) {
        // (a chosen type the server stopped having may be back with the change)
        val mine = entry(server)?.takeIf { it.device in devices && (has(it) + listOfNotNull(use(it))).any { t -> t in types } }
        val up = wanted
        // (with two servers in a row the profile is one server's and goes in through the other)
        val cut = cuts && up != null && up.device in devices && use(up) in types && (up.server == server || goesInThrough(store, server))
        // (a block stays when this device is removed: the change goes through the tunnel then, which it may cut itself)
        val held = tunnel.blocked()
        direct(cut && !(held && removes), Unit) {
            val r = change()
            if (mine == null || entry(server) != mine || r == KeysChange.NotDone) return@direct
            if (r == KeysChange.Done && removes) { forget(server); return@direct }
            // (where the change didn't cut, what is here still works and goes only for a new one of its type)
            try { take(store, mine, again = true, only = types.takeIf { it != EVERY_TYPE }, must = !cuts) } catch (x: CancellationException) { throw x } catch (x: Exception) {
                // the one it has is good for nothing now, unless the change left it; not known for sure, it's tried
                if (r == KeysChange.Done) {
                    // (with a block the old one is put up again, so that the block is)
                    if (cuts && wanted == mine && use(mine) in types && !held) disconnect()
                    val what = if (types == EVERY_TYPE) tr("The keys were replaced, but the new profile didn't get here.")
                        else tr("The disguise was changed, but the new profile didn't get here.")
                    problem = sentences(what, said(x))
                }
            }
            // (where it stayed up meanwhile, it goes over to the new profile now: what comes next waits for that)
            if (!cuts) withTimeoutOrNull(PATIENCE_MS) { settled() }
        }
    }

    private fun goesInThrough(store: Store, server: String): Boolean = hostOf(endpoint)?.let { isAt(store, server, it) } == true

    /** "203.0.113.7:443" without the port. */
    private fun hostOf(endpoint: String?): String? = endpoint?.substringBeforeLast(':')?.removeSurrounding("[", "]")

    private fun isAt(store: Store, server: String, host: String): Boolean =
        store.server(server)?.hosts?.any { it.equals(host, ignoreCase = true) } == true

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
            // (every type and the choice; what can't be moved is fetched again by hand)
            try {
                val found = has(e).mapNotNull { t -> secrets.get(account(e, t))?.let { t to it } }.toMap()
                val later = copyUnknown(e, n)
                if (found.isNotEmpty() || later) { write(n, found); keepTypes(n, found.keys, like = e) }
            } catch (_: Exception) {}
        }
        // (what is up goes over to the new name with it)
        (if (was == e) entry(new) else was)?.let { choose(it) }
        remove(e)
    }
}

/** New keys, and removing a device, are a change to every type it has. */
private val EVERY_TYPE = LinkType.entries.toSet()

/** [ThisDevice.around] where the app connects by itself; else just [change]. */
internal suspend fun Store.changingKeys(
    server: String, devices: List<String>, removes: Boolean, types: Set<LinkType> = EVERY_TYPE, cuts: Boolean = true,
    change: suspend () -> KeysChange,
) {
    val t = thisDevice
    if (t == null) change() else t.around(this, server, devices, removes, types, cuts, change)
}
