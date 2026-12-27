package local.vpnsync.tv

import androidx.compose.runtime.mutableStateMapOf
import local.vpnsync.store.startAfresh
import local.vpnsync.store.ServerCare
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.vpnsync.model.ServerTools
import local.vpnsync.model.ServerUpkeep
import local.vpnsync.model.ServiceAction
import local.vpnsync.model.SetupCommand
import local.vpnsync.model.StoreError
import local.vpnsync.model.sentences
import local.vpnsync.ssh.ExportedServer
import local.vpnsync.store.ServerExtras
import local.vpnsync.store.ServerLive
import local.vpnsync.store.SetupRun
import local.vpnsync.store.Store
import local.vpnsync.store.forgetSetup
import local.vpnsync.store.importExported
import local.vpnsync.store.remove
import local.vpnsync.store.startSetUp
import local.vpnsync.tr
import local.vpnsync.ui.server.ServerActions
import local.vpnsync.ui.server.confirmButtonTitle
import local.vpnsync.ui.server.confirmMessage
import local.vpnsync.ui.server.confirmTitle

/** A change waiting for the PIN: what it's called, what will happen, and the doing. [opens]: it only opens pages, also while something is being done. */
class TvChange(val server: String, val title: String, val text: String, val button: String, val opens: Boolean = false, val run: () -> Job?)

/** Updates that are being installed on [server]: the parts, how far it is and what came of each. Kept until it was looked at. */
class TvWork(val server: String, names: List<String>, private val clock: () -> Long) {
    enum class State { Waits, Works, Done, Failed }
    inner class Step(val name: String) {
        var state: State by mutableStateOf(State.Waits); internal set
        /** What came of it. */
        var note: String? by mutableStateOf(null); internal set
        /** What it's at, where that's known. */
        var now: () -> String? by mutableStateOf({ null }); internal set
        internal var began = 0L
        internal var end: Long? = null
        val seconds: Long get() = ((end ?: clock()) - began).coerceAtLeast(0) / 1000
    }
    val steps = names.map { Step(it) }
    var ended: Boolean by mutableStateOf(false); internal set
    /** The one it's at, from 1. */
    val at: Int get() = steps.count { it.state != State.Waits }.coerceAtLeast(1)
    val allDone: Boolean get() = steps.all { it.state == State.Done }

    internal suspend fun step(i: Int, what: suspend (Step) -> String): Boolean {
        val s = steps[i]
        s.began = clock(); s.state = State.Works
        try { s.note = what(s); s.end = clock(); s.state = State.Done } catch (e: CancellationException) { throw e } catch (e: Exception) { s.note = local.vpnsync.store.said(e); s.end = clock(); s.state = State.Failed }
        return s.state == State.Done
    }
}

/** The parts of [TvServers.Page.Manage], in the order they're listed. */
enum class TvPart { Devices, Traffic, Activity, Health, Ports, Care, Server, All }

/** How long the PIN stays good while nobody presses anything. */
private const val LEFT = 5 * 60_000L

/**
 * The servers' part of the TV app (docs/tv-app.md): which of its screens is open, the PIN, and what may be done. What it
 * shows and does is the phone app's [store]. All on the main thread.
 */
class TvServers(
    val store: Store, val pin: TvPin,
    /** The TV's own connection, for what to warn of. */
    private val tv: () -> TvEntry?,
    private val work: CoroutineDispatcher = Dispatchers.Default,
    /** Milliseconds that only go forward. */
    private val clock: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    sealed class Page {
        object All : Page()
        data class One(val server: String) : Page()
        data class Device(val server: String, val device: String) : Page()
        class Ask(val change: TvChange, val from: Page) : Page()
        /** Everything the other apps do, on their own pages; on [device]'s when that's what was asked for. Only once the PIN was typed. */
        class Manage(val server: String, val device: String?, val from: Page) : Page() { var part: TvPart by mutableStateOf(TvPart.Devices) }
        /** How far the updates of a server are. */
        data class Work(val server: String) : Page()
        /** Right after servers came, and only then. */
        object NewPin : Page()
        object Forget : Page()
    }

    /** The PIN was typed: nothing asks for it again until the servers' screens close, or for a while nobody pressed anything. */
    var unlocked: Boolean by mutableStateOf(false); private set
    private var pressed = 0L

    /** null: the TV app's own first screen. */
    var page: Page? by mutableStateOf(null); private set
    /** What had the focus on the pages one came from, so that Back leads there again. */
    val focus = mutableMapOf<Page?, String>()
    private var front = true
    private var live = false
    private val extras = mutableMapOf<String, ServerExtras>()
    private val care = mutableMapOf<String, ServerCare>()
    private val busy = mutableMapOf<String, MutableState<String?>>()
    /** The updates being installed, or installed and not looked at yet. */
    val works = mutableStateMapOf<String, TvWork>()
    /** The changes that aren't done yet. */
    private val running = mutableSetOf<Job>()

    init {
        // (anyone may look, so nothing is locked: the PIN guards the changes)
        store.lockEnabled = false
        store.locked = false
        store.keychain.keepOnlyKeysOf(store.servers.map { it.name })
    }

    val any: Boolean get() = store.servers.isNotEmpty()

    fun extras(server: String): ServerExtras = extras.getOrPut(server) { ServerExtras() }
    fun care(server: String): ServerCare = care.getOrPut(server) { ServerCare() }
    fun busy(server: String): MutableState<String?> = busy.getOrPut(server) { mutableStateOf(null) }
    /** What's being done on it, for its pages: also an update of its tools that began before the app was started again. */
    fun doing(server: String): String? = busy(server).value ?: if (store.setups[server]?.active == true) tr("Updating the server tools on %@…", server) else null

    // MARK: the screens

    fun open(p: Page?) {
        page = p
        if (p == null) unlocked = false
        follow()
    }

    /** A key was pressed on the servers' screens. (One that comes too late is asked for the PIN like any other.) */
    fun touched() { lockIfLeft(); pressed = clock() }

    /** Left alone for [LEFT]: the PIN is needed again. (What is being done goes on, and the server's own page says so.) */
    fun lockIfLeft() {
        val p = page
        if (!unlocked || clock() - pressed < LEFT) return
        unlocked = false
        if (p is Page.Manage) open(p.from)
    }

    /** Asks for the PIN, unless it was typed already, and opens everything there is to do on [server], or for its [device]. */
    fun manage(server: String, device: String? = null) {
        val from = page
        if (from == null || from is Page.Ask) return
        val to = Page.Manage(server, device, from)
        lockIfLeft()
        if (unlocked) return open(to)
        pin.look()
        open(Page.Ask(TvChange(server, tr("Manage %@", server), tr("Devices, limits, traffic, updates and the rest. The PIN is good until you leave your servers, or for 5 minutes without pressing anything."), tr("Go On"), opens = true) { open(to); null }, from))
    }

    fun back() = open(when (val p = page) {
        is Page.Work -> { if (works[p.server]?.ended == true) works.remove(p.server); Page.One(p.server) }
        is Page.One -> if (store.servers.size > 1) Page.All else null
        is Page.Device -> Page.One(p.server)
        is Page.Ask -> p.from
        is Page.Manage -> p.from
        Page.Forget -> store.servers.singleOrNull()?.let { Page.One(it.name) } ?: Page.All
        Page.All, Page.NewPin, null -> null
    })

    /** From the first screen: the one server there is, or all. */
    fun enter() { if (any) open(store.servers.singleOrNull()?.let { Page.One(it.name) } ?: Page.All) }

    /** The app is on the screen, or no longer: then the servers' screens close, and what was typed is gone. */
    fun shown(yes: Boolean) {
        front = yes
        if (!yes) { page = null; unlocked = false }
        follow()
    }

    /** The servers are asked only while one of their screens is open. */
    private fun follow() {
        val now = front && page != null && page != Page.NewPin
        if (now == live) return
        live = now
        if (now) store.becameActive() else store.wentToBackground()
    }

    // MARK: getting them

    /**
     * The servers a sender sent, in place of all that were here. The PIN goes with the old ones, and last: whoever sends
     * servers may choose a new one, but not for servers they didn't send.
     */
    suspend fun take(sent: List<ExportedServer>): Boolean {
        val names = sent.map { it.name }
        if (sent.isEmpty() || names.toSet().size != names.size || sent.any { it.name.isBlank() || it.host.isBlank() || it.user.isBlank() || it.hostKey.isBlank() }) return false
        stopChanges()
        try { store.importExported(sent) } catch (e: CancellationException) { throw e } catch (_: Exception) { return false }
        for (s in store.servers.toList()) if (s.name !in names) store.remove(s.name)
        // (one of the same name isn't the same server: nothing of the old one's devices and traffic)
        for (n in names) store.startAfresh(n)
        pin.clear()
        extras.clear(); care.clear(); busy.clear(); focus.clear()
        page = Page.NewPin
        unlocked = false
        live = true          // (taking them over connects to them: not before their screens are open)
        follow()
        return true
    }

    /** The new PIN, typed twice; whether the TV keeps it. */
    fun choosePin(p: String): Boolean {
        if (page != Page.NewPin || pin.exists) return false
        try { pin.set(p) } catch (_: Exception) { return false }
        return true
    }

    /**
     * What's still to be done on the servers that were here isn't: it goes by their names, and the next ones may have the same.
     * (What a server has begun, it finishes by itself.)
     */
    private fun stopChanges() { for (j in running.toList()) j.cancel(); running.clear(); works.clear(); store.stopChanges(); for (s in store.servers) store.forgetSetup(s.name) }

    fun forgetAll() {
        stopChanges()
        for (s in store.servers.toList()) store.remove(s.name)
        pin.clear()
        extras.clear(); care.clear(); busy.clear(); focus.clear()
        page = null; unlocked = false
        follow()
    }

    // MARK: changes

    /** (A second press that comes before the question is on the screen is no second question.) */
    fun ask(c: TvChange) {
        val from = page
        if (from == null || from is Page.Ask || doing(c.server) != null) return
        lockIfLeft()
        if (!unlocked) pin.look()
        open(Page.Ask(c, from))
    }

    var checking: Boolean by mutableStateOf(false); private set

    /** The PIN typed for the change on the screen: the right one does it. [said] hears whether it was. */
    fun confirm(typed: String, said: (Boolean) -> Unit = {}) {
        val p = page as? Page.Ask ?: return
        if (checking) return
        checking = true
        store.scope.launch {
            val right = try { withContext(work) { pin.check(typed) } } finally { checking = false }
            // (Back was pressed, or the app left, while it was looked at: then nothing happens)
            if (right && page === p) { unlocked = true; pressed = clock(); go(p) }
            said(right)
        }
    }

    /** The PIN was typed before: the question is answered with a button. */
    fun yes() {
        val p = page as? Page.Ask ?: return
        lockIfLeft()
        if (unlocked) go(p)
    }

    private fun go(p: Page.Ask) {
        open(p.from)
        if (p.change.opens || doing(p.change.server) == null) p.change.run()?.let { j -> running += j; j.invokeOnCompletion { store.scope.launch { running -= j } } }
    }

    fun pause(server: String, device: String, live: ServerLive, on: Boolean): TvChange {
        val who = live.title(device)
        val me = tv()?.let { it.server == server && it.device == device } == true
        return TvChange(server,
            if (on) tr("Pause %@?", who) else tr("Resume %@?", who),
            when {
                !on -> tr("It gets internet through the VPN again.")
                me -> tr("This TV is that device. Its internet stops too, and to resume it from here you have to disconnect first.")
                else -> tr("It stays connected but has no internet until you resume it.")
            }, if (on) tr("Pause") else tr("Resume")) {
            val b = busy(server)
            b.value = if (on) tr("Pausing %@…", who) else tr("Resuming %@…", who)
            store.launchChange { try { live.setPaused(device, on) } finally { b.value = null } }
        }
    }

    /** Restart a VPN, start one that's stopped, or reboot. */
    fun action(a: ServiceAction, live: ServerLive): TvChange {
        val through = tv()?.server == a.server && (a.action == "reboot" || a.vpn == "wireguard")
        val text = if (a.action == "start") tr("Devices can connect to it again.") else confirmMessage(a, store, a.server, live)
        return TvChange(a.server,
            if (a.action == "start") tr("Start %@ on %@?", a.vpnLabel, a.server) else confirmTitle(a, a.server),
            if (through) text + " " + tr("This TV is connected through it, and reconnects on its own too.") else text,
            if (a.action == "start") tr("Start") else confirmButtonTitle(a)) { ServerActions(store, a.server, live, busy(a.server)).run(a) }
    }

    /** Whether there's something [updates] would install. */
    fun canUpdate(u: ServerUpkeep?): Boolean = u != null && toInstall(u) > 0

    /** How many things that is: the server tools count as one. */
    fun toInstall(u: ServerUpkeep): Int = (u.security ?: 0) + u.programs.count { it.newer } + (if (oldTools(u)) 1 else 0)
    private fun oldTools(u: ServerUpkeep) = u.toolsState == ServerTools.State.older

    /** The server tools (this app has them with it), the security updates and the newer programs, one after the other. */
    fun updates(server: String, u: ServerUpkeep): TvChange =
        TvChange(server, tr("Install the updates on %@?", server),
            sentences(
                if (oldTools(u)) tr("Updating the server tools puts this app's version of VPN Sync's tools on %@. The VPNs and their devices stay as they are.", server) else "",
                if ((u.security ?: 0) > 0 || u.programs.any { it.newer }) tr("Security updates and newer VPN programs. Devices may drop for a few seconds and reconnect on their own. The server isn't restarted. It can take a few minutes.") else "",
            ),
            tr("Install")) {
            val b = busy(server); val x = extras(server)
            val programs = u.programs.filter { it.newer }
            val tools = oldTools(u); val security = (u.security ?: 0) > 0
            val w = TvWork(server, listOfNotNull(tr("Server tools").takeIf { tools }, tr("Security updates").takeIf { security }) + programs.map { it.name }, clock)
            works[server] = w
            open(Page.Work(server))
            b.value = tr("Installing updates…")
            store.launchChange {
                try {
                    var i = 0
                    // (without the tools of this version the rest isn't begun)
                    val go = !tools || w.step(i++) { updateTools(server, it) }
                    if (go) {
                        if (security) w.step(i++) { x.securityNow(server, store) }
                        for (p in programs) w.step(i++) { x.updateNow(p.id, server, store) }
                    }
                    w.ended = true
                    // (whoever looks at it reads it there)
                    if (page != Page.Work(server)) store.show(w.steps.mapNotNull { it.note }.joinToString(" "))
                } finally { b.value = null }
            }
        }

    /** Returns what to say; throws when they weren't installed. The server does it by itself, also when the TV is turned off. */
    private suspend fun updateTools(server: String, step: TvWork.Step): String {
        val r = store.startSetUp(server, SetupCommand.toolsOnly)
        step.now = { if (r.phase == SetupRun.Phase.Reconnecting) tr("Reconnecting") else r.output.lastOrNull { it.startsWith("==> ") }?.drop(4) }
        r.watching += 1             // (its end is said here)
        try { r.job?.join() } finally { r.watching -= 1 }
        if (r.phase != SetupRun.Phase.Finished) throw StoreError.Failed(r.error ?: tr("Setup didn't finish."))
        extras(server).loadUpkeep(server, store)
        return tr("The server tools on %@ are now %@.", server, ServerTools.version)
    }
}
