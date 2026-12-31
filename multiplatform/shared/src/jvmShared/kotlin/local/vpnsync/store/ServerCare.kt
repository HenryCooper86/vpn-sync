package local.vpnsync.store

// What a server's "Server care" card does (ios/VPNSyncPhone/Model/ServerCare.swift): the security audit (vpn-audit), the
// server's own alerts (vpn-notify), dynamic DNS (vpn-ddns), an encrypted backup (vpn-backup), and the overage guard
// (vpn-usage guard) in the data allowance card, the privacy switches (vpn-privacy) and Reach Home (vpn-home). Secrets (a
// token, a heartbeat address, the passphrase) go over stdin or stay on this device; they are in no command line, no log,
// no error text and no saved state, and aren't shown again. Servers with older tools say so, as everywhere. Kept by the
// page, not by its sheets.

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import local.vpnsync.link.KeysChange
import local.vpnsync.link.LinkType
import local.vpnsync.link.changingKeys
import local.vpnsync.model.AlertsSetup
import local.vpnsync.model.AuditFinding
import local.vpnsync.model.BackupSeal
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.DynamicDNS
import local.vpnsync.model.NotSent
import local.vpnsync.model.SSHError
import local.vpnsync.model.SecurityAudit
import local.vpnsync.model.ServerAlerts
import local.vpnsync.model.ServerGuard
import local.vpnsync.model.ServerHome
import local.vpnsync.model.shellQuoted
import local.vpnsync.model.ServerPort
import local.vpnsync.model.ServerDisguise
import local.vpnsync.model.ServerPrivacy
import local.vpnsync.model.StoreError
import local.vpnsync.model.answerLost
import local.vpnsync.model.notDone
import local.vpnsync.model.reason
import local.vpnsync.model.tooOld
import local.vpnsync.model.toolsTooOld
import local.vpnsync.tr

/** What to say, and whether it went well. */
data class CareResult(val text: String, val ok: Boolean)

/** A switch the server didn't change, and why. */
data class PrivacyFailure(val key: ServerPrivacy.Key, val why: String)

class ServerCare {
    // The privacy switches; [privacyChanging]: the one being changed, the others wait for it
    var privacy: ServerPrivacy? by mutableStateOf(null); private set
    var privacyChanging: ServerPrivacy.Key? by mutableStateOf(null); private set
    var privacyNote: String? by mutableStateOf(null); private set
    var privacyNeedsTools: Boolean by mutableStateOf(false); private set
    var privacyFailed: PrivacyFailure? by mutableStateOf(null); private set
    private var privacyChanges = 0          // (a reading asked for before a change isn't what the server has after it)
    // Reach Home; [homeBusy]: what is changing (a thing's address, "scan", "who", "setup" or "off"), the rest waits for it
    var home: ServerHome? by mutableStateOf(null); private set
    var homeBusy: String? by mutableStateOf(null); private set
    var homeNote: String? by mutableStateOf(null); private set          // the server couldn't be read
    var homeNeedsTools: Boolean by mutableStateOf(false); private set
    var homeFailed: String? by mutableStateOf(null); private set        // a change it didn't make
    private var homeChanges = 0
    // The audit
    var findings: List<AuditFinding>? by mutableStateOf(null); private set
    var auditing: Boolean by mutableStateOf(false); private set
    var auditNote: String? by mutableStateOf(null); private set
    // The server's own alerts
    var alerts: ServerAlerts? by mutableStateOf(null); private set
    var alertsNote: String? by mutableStateOf(null); private set
    // Dynamic DNS: null: not read; Status(null): off
    var ddns: DynamicDNS.Status? by mutableStateOf(null); private set
    var ddnsNote: String? by mutableStateOf(null); private set
    val ddnsNow: DynamicDNS? get() = ddns?.dns
    val ddnsKnown: Boolean get() = ddns != null

    /** What the card says it knows: alerts and dynamic DNS are read when the page opens (a few lines each). */
    suspend fun load(server: String, store: Store) {
        loadAlerts(server, store)
        loadDDNS(server, store)
    }

    // MARK: privacy switches

    suspend fun loadPrivacy(server: String, store: Store): Unit = withContext(store.main) {
        if (privacyChanging != null) return@withContext
        privacyNote = null; privacyNeedsTools = false; privacyFailed = null
        val seen = privacyChanges
        try {
            val now = askPrivacy(server, store, listOf("status"), 30)
            if (seen == privacyChanges) privacy = now
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            if (seen == privacyChanges) {
                privacy = null
                privacyNote = said(e)
                privacyNeedsTools = privacyNote == toolsTooOld(server)
            }
        }
    }

    /** The switch moves at once, and back when the server didn't do it ([privacyFailed] says why). */
    suspend fun setPrivacy(
        k: ServerPrivacy.Key, on: Boolean, server: String, store: Store, choice: String? = null, samePerson: Boolean? = null,
    ): Unit = withContext(store.main) {
        val was = privacy
        if (was == null || privacyChanging != null) return@withContext
        privacyChanging = k; privacyFailed = null; privacyChanges++
        val picked = samePerson?.let { if (it) "same" else "all" } ?: choice
        val asked = was[k].copy(on = on, choice = picked ?: was[k].choice, problem = null)
        privacy = was.with(k, asked)
        val words = ServerPrivacy.command(
            k, on, choice ?: when (k) { ServerPrivacy.Key.dns -> was.provider; ServerPrivacy.Key.logs -> was.days.toString(); else -> null }, samePerson,
        )
        try {
            privacy = askPrivacy(server, store, words, 300)         // (the first time a package may be installed)
        } catch (e: CancellationException) {
            privacy = was
            throw e
        } catch (e: Exception) {
            // with its answer lost, it may be done all the same: the server says what it has
            var now: ServerPrivacy? = null
            if (answerLost(e)) {
                store.waitForTools(server, 120)
                now = try { askPrivacy(server, store, listOf("status"), 30) } catch (c: CancellationException) { throw c } catch (_: Exception) { null }
            }
            privacy = now ?: was
            val done = now != null && now[k].on == on && (picked == null || now[k].choice == picked)
            if (!done) privacyFailed = PrivacyFailure(k, said(e))
        } finally { privacyChanging = null }
    }

    private suspend fun askPrivacy(server: String, store: Store, words: List<String>, timeout: Int): ServerPrivacy {
        val r = store.run(server, "/usr/local/sbin/vpn-privacy " + words.joinToString(" "), timeout = timeout)
        if (r.code < 0) throw SSHError.Closed
        if (r.code != 0) throw StoreError.Failed(
            if (r.tooOld("vpn-privacy", words[0])) toolsTooOld(server)
            else ServerPrivacy.refusal(r.stderr + "\n" + r.text) ?: r.reason("vpn-privacy"),
        )
        return ServerPrivacy.parse(r.text) ?: throw StoreError.Failed(tr("The server's answer couldn't be read."))
    }

    // MARK: Reach Home

    /** What became of home's port in the provider's firewall, after it was set up or turned off. */
    var homeSaid: String? by mutableStateOf(null); private set

    /** Home's UDP port as the server lists it now (vpn-status); null when it can't be told. */
    private suspend fun homePort(server: String, store: Store): Int? = try {
        ServerPort.parse(store.tool(server, "/usr/local/sbin/vpn-status", timeout = 30)).firstOrNull { it.vpn == "home" }?.port
    } catch (e: CancellationException) { throw e } catch (_: Exception) { null }

    /** Home calls a port of its own, which the provider's firewall has to let in. */
    private suspend fun openHomePort(server: String, store: Store) {
        if (store.demo) return
        val port = homePort(server, store)
        homeSaid = if (port != null) store.portFirewall(server, ServerPort("home", "udp", port), open = true)
        else tr("Allow Reach Home's UDP port in the server's cloud firewall, if it has one. The Ports card shows which one.")
    }

    /** What was said about a firewall belongs to the change just made: gone when a sheet is opened again. */
    fun forgetSaid() { homeSaid = null; disguiseSaid = null; disguiseFailed = null }

    suspend fun loadHome(server: String, store: Store): Unit = withContext(store.main) {
        if (homeBusy != null) return@withContext
        homeNote = null; homeNeedsTools = false; homeFailed = null
        val seen = homeChanges
        try {
            val now = askHome(server, store, listOf("status"), 30).first
            if (seen == homeChanges) home = now
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            if (seen == homeChanges) {
                home = null
                homeNote = said(e)
                homeNeedsTools = homeNote == toolsTooOld(server)
            }
        }
    }

    /** Asked again while the sheet is open: what can't be read now is left as it was. */
    suspend fun pollHome(server: String, store: Store): Unit = withContext(store.main) {
        if (homeBusy != null) return@withContext
        val seen = homeChanges
        val now = try { askHome(server, store, listOf("status"), 30).first } catch (e: CancellationException) { throw e } catch (_: Exception) { return@withContext }
        if (seen == homeChanges && homeBusy == null) home = now
    }

    /** The command or router's settings for a home that's set up already. They hold its key: not kept here. */
    suspend fun homeCode(server: String, store: Store): String? = withContext(store.main) {
        try { ServerHome.code(askHome(server, store, listOf("code"), 60).second).ifEmpty { null } }
        catch (e: CancellationException) { throw e } catch (e: Exception) { homeFailed = said(e); null }
    }

    /** Makes home's keys. Returns what goes there (a command, or settings); null when it wasn't done, [homeFailed] says why. */
    suspend fun setUpHome(way: ServerHome.Way, network: String, server: String, store: Store): String? = withContext(store.main) {
        val words = ServerHome.setUpWords(way, network)
        if (words == null || homeBusy != null) return@withContext null
        homeBusy = "setup"; homeFailed = null; homeSaid = null; homeChanges++
        try {
            val (now, out) = askHome(server, store, words, 300)          // (the first time packages may be installed)
            home = now
            openHomePort(server, store)
            ServerHome.code(out).ifEmpty { null }
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            // with its answer lost, it may be done all the same: the server has the command then
            if (answerLost(e)) {
                store.waitForTools(server, 120)
                val now = try { askHome(server, store, listOf("status"), 30).first } catch (c: CancellationException) { throw c } catch (_: Exception) { null }
                if (now != null) home = now
                if (now?.way == way && now.state != ServerHome.State.off) {
                    openHomePort(server, store)
                    val code = homeCode(server, store)
                    if (code != null) return@withContext code
                }
            }
            homeFailed = said(e)
            null
        } finally { homeBusy = null }
    }

    /**
     * One change: [words] after "vpn-home" (null: nothing the server takes), shown at once as [at] has it, and back when
     * the server didn't do it. [done] tells from what the server has whether it's made, for an answer that got lost.
     */
    suspend fun changeHome(
        what: String, words: List<String>?, server: String, store: Store, timeout: Int = 90,
        at: (ServerHome) -> ServerHome = { it }, done: (ServerHome) -> Boolean = { false },
    ): Unit = withContext(store.main) {
        val was = home
        if (was == null || words == null || homeBusy != null) return@withContext
        homeBusy = what; homeFailed = null; homeSaid = null; homeChanges++
        home = at(was)
        // (off takes the port off the list: it's read first, to close it afterwards)
        var port: Int? = null
        try {
            if (what == "off" && !store.demo) port = homePort(server, store)
            home = askHome(server, store, words, timeout).first
        } catch (e: CancellationException) {
            home = was
            throw e
        } catch (e: Exception) {
            if (answerLost(e)) store.waitForTools(server, 120)
            val now = try { askHome(server, store, listOf("status"), 30).first } catch (c: CancellationException) { throw c } catch (_: Exception) { null }
            home = now ?: was
            if (!(answerLost(e) && now != null && done(now))) homeFailed = said(e)
        } finally {
            try {
                val closed = port
                if (closed != null && homeFailed == null && home?.state == ServerHome.State.off) {
                    homeSaid = store.portFirewall(server, ServerPort("home", "udp", closed), open = false)
                }
            } finally { homeBusy = null }
        }
    }

    /** The server's state, and all it said (which has home's key in it after "setup" and "code"). */
    private suspend fun askHome(server: String, store: Store, words: List<String>, timeout: Int): Pair<ServerHome, String> {
        val r = store.run(server, "/usr/local/sbin/vpn-home " + words.joinToString(" "), timeout = timeout)
        if (r.code < 0) throw SSHError.Closed
        if (r.code != 0) throw StoreError.Failed(
            if (r.tooOld("vpn-home", words[0])) toolsTooOld(server)
            else ServerHome.refusal(r.stderr + "\n" + r.text) ?: r.reason("vpn-home"),
        )
        val h = ServerHome.parse(r.text) ?: throw StoreError.Failed(tr("The server's answer couldn't be read."))
        return Pair(h, r.text)
    }

    // MARK: AmneziaWG's stronger disguise

    var disguise: ServerDisguise? by mutableStateOf(null); private set
    /** The server couldn't be read; [disguiseMissing]: it has no AmneziaWG. */
    var disguiseNote: String? by mutableStateOf(null); private set
    var disguiseMissing by mutableStateOf(false); private set
    var disguiseNeedsTools by mutableStateOf(false); private set
    /** The device that's changing; [RENEWING]: all that use the stronger one. */
    var disguiseBusy: String? by mutableStateOf(null); internal set
    var disguiseFailed: String? by mutableStateOf(null); private set
    /** What became of its port in the provider's firewall, after a change that brought or took it. */
    var disguiseSaid: String? by mutableStateOf(null); private set
    private var disguiseChanges = 0

    companion object {
        /** In [disguiseBusy] while the stronger disguise is renewed (no device has this name). */
        const val RENEWING = "*"
    }

    private suspend fun askDisguise(server: String, store: Store, args: String, timeout: Int): ServerDisguise {
        val out = store.newTool(server, "vpn-addon", "strong", args, timeout = timeout)
        return ServerDisguise.parse(out) ?: throw StoreError.Failed(tr("The server's answer couldn't be read."))
    }

    suspend fun loadDisguise(server: String, store: Store): Unit = withContext(store.main) {
        if (disguiseBusy != null) return@withContext
        val seen = disguiseChanges          // (something changed while this was read: what was read is from before)
        try {
            val now = askDisguise(server, store, "status", 30)
            if (seen != disguiseChanges || disguiseBusy != null) return@withContext
            disguise = now; disguiseNote = null; disguiseMissing = false; disguiseNeedsTools = false
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            if (seen != disguiseChanges) return@withContext
            // (what's there stays; the next look may work)
            val why = said(e)
            disguiseMissing = ServerDisguise.missing(why)
            disguiseNeedsTools = why == toolsTooOld(server)
            if (disguiseMissing || disguiseNeedsTools) disguise = null
            disguiseNote = if (disguiseMissing) tr("This is part of AmneziaWG, WireGuard that's harder to recognise. Install it on %@ first.", server) else why
        }
    }

    /** Which of the two a device uses. */
    suspend fun changeDisguise(device: String, stronger: Boolean, server: String, store: Store) =
        // (the stronger one is added beside the standard one, and what a device has goes on working until it has the new one)
        disguiseStep(device, (if (stronger) "use " else "not ") + shellQuoted(device), server, store, cuts = !stronger) { now ->
            now.devices.firstOrNull { it.name == device }?.stronger == stronger
        }

    /** Version 3.1's settings for a stronger one of version 2: each device on it waits for its new profile then. */
    suspend fun renewDisguise(server: String, store: Store) = disguiseStep(RENEWING, "renew", server, store) { !it.old }

    /** [who] is busy meanwhile; [done]: what the server has is what was asked for. */
    private suspend fun disguiseStep(
        who: String, args: String, server: String, store: Store, cuts: Boolean = true, done: (ServerDisguise) -> Boolean,
    ): Unit = withContext(store.main) {
        val was = disguise ?: return@withContext
        if (disguiseBusy != null) return@withContext
        disguiseBusy = who; disguiseFailed = null; disguiseSaid = null; disguiseChanges++
        try {
            // (this device may be one of them, and connected with AmneziaWG: the change makes its profile another, and may
            // end the one it has)
            val devices = if (who == RENEWING) was.devices.filter { it.stronger }.map { it.name } else listOf(who)
            store.changingKeys(server, devices, removes = false, types = setOf(LinkType.AmneziaWG), cuts = cuts) {
                var result = KeysChange.Done
                try {
                    disguise = askDisguise(server, store, args, 300)
                    disguiseNote = null
                } catch (e: CancellationException) { throw e } catch (e: Exception) {
                    disguiseFailed = notDone(e)
                    if (e is NotSent) return@changingKeys KeysChange.NotDone
                    // (with its answer lost it may be done all the same: what is, is read again)
                    if (answerLost(e)) store.waitForTools(server, 120)
                    val now = try { askDisguise(server, store, "status", 30) } catch (c: CancellationException) { throw c } catch (_: Exception) { null }
                    result = KeysChange.Unsure
                    if (now != null) {
                        disguise = now
                        if (done(now)) { disguiseFailed = null; result = KeysChange.Done } else if (!answerLost(e)) result = KeysChange.NotDone
                    }
                }
                // its port comes and goes with it, in the provider's firewall too (before anything connects to it)
                val port = disguise?.port
                if (port != was.port) {
                    disguiseSaid = listOfNotNull(
                        was.port?.let { store.portFirewall(server, ServerPort("amneziawg", "udp", it), open = false) },
                        port?.let { store.portFirewall(server, ServerPort("amneziawg", "udp", it), open = true) },
                    ).joinToString(" ").ifEmpty { null }
                }
                result
            }
        } finally { disguiseBusy = null }
    }

    // MARK: security audit

    /**
     * [harden]: vpn-audit --harden (what's safe: the permissions of the secret files, SSH passwords off when a key login exists,
     * MPTCP off), which prints the audit again. Returns what went wrong, or null.
     */
    suspend fun audit(server: String, store: Store, harden: Boolean = false): String? = withContext(store.main) {
        auditing = true
        try {
            val out = store.newTool(server, "vpn-audit", if (harden) "--harden" else "", timeout = 180)
            val list = SecurityAudit.parse(out)
            if (list.isEmpty()) throw StoreError.Failed(tr("The server's answer couldn't be read."))
            findings = list; auditNote = null
            null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // with its answer lost, the hardening may be done all the same: the card shows what the server has now
            if (harden && answerLost(e)) {
                store.waitForTools(server, 60)
                val again = try { SecurityAudit.parse(store.newTool(server, "vpn-audit", "", timeout = 180)) } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
                if (again.isNotEmpty()) { findings = again; auditNote = null; return@withContext null }
            }
            auditNote = said(e)
            said(e)
        } finally { auditing = false }
    }

    // MARK: alerts

    suspend fun loadAlerts(server: String, store: Store): Unit = withContext(store.main) {
        try {
            alerts = ServerAlerts.parse(store.newTool(server, "vpn-notify", "status", timeout = 30))
            alertsNote = if (alerts == null) tr("The server's answer couldn't be read.") else null
        } catch (e: CancellationException) { throw e } catch (e: Exception) { alertsNote = said(e) }
    }

    /** Sets alerts up, then sends a test. Returns what to say and whether it went well. */
    suspend fun setUpAlerts(
        kind: AlertsSetup.Kind, address: String, token: String, chat: String, lang: String, server: String, store: Store,
    ): CareResult {
        val input = AlertsSetup.settings(kind, server, lang, address, token, chat) ?: return CareResult(tr("That isn't enough to set alerts up."), false)
        val before = alerts?.kind
        try { store.newTool(server, "vpn-notify", "set", stdin = input, timeout = 60) }
        catch (e: CancellationException) { throw e } catch (e: Exception) {
            // the card shows what the server has; with the answer lost, a change it shows was made all the same
            if (answerLost(e)) store.waitForTools(server, 60)
            loadAlerts(server, store)
            if (!(answerLost(e) && before != null && before != kind.raw && alerts?.kind == kind.raw)) return CareResult(said(e), false)
        }
        loadAlerts(server, store)
        return testAlerts(server, store)
    }

    suspend fun testAlerts(server: String, store: Store): CareResult = try {
        store.newTool(server, "vpn-notify", "test", timeout = 60)
        CareResult(tr("Sent a test. If it doesn't arrive, check the address."), true)
    } catch (e: CancellationException) { throw e } catch (e: Exception) { loadAlerts(server, store); CareResult(said(e), false) }

    /** Null: done; else what went wrong. */
    suspend fun turnOffAlerts(server: String, store: Store): String? {
        try { store.newTool(server, "vpn-notify", "off", timeout = 60) }
        catch (e: CancellationException) { throw e } catch (e: Exception) { loadAlerts(server, store); return said(e) }
        loadAlerts(server, store)
        return null
    }

    /** The heartbeat's address (null: stop it) goes over stdin. Null: done; else what went wrong. */
    suspend fun setHeartbeat(address: String?, server: String, store: Store): String? {
        try {
            if (address != null) {
                val input = AlertsSetup.heartbeat(address) ?: return tr("The heartbeat is fetched over https: an https:// address is needed.")
                store.newTool(server, "vpn-notify", "heartbeat", "set", stdin = input, timeout = 60)
            } else store.newTool(server, "vpn-notify", "heartbeat", "off", timeout = 60)
        } catch (e: CancellationException) { throw e } catch (e: Exception) { loadAlerts(server, store); return said(e) }
        loadAlerts(server, store)
        return null
    }

    // MARK: dynamic DNS

    suspend fun loadDDNS(server: String, store: Store): Unit = withContext(store.main) {
        try {
            val d = DynamicDNS.parse(store.newTool(server, "vpn-ddns", "status", timeout = 30)) ?: throw StoreError.Failed(tr("The server's answer couldn't be read."))
            ddns = d; ddnsNote = null
            d.dns?.let { store.ddnsNames[server] = it.name } ?: store.ddnsNames.remove(server)
        } catch (e: CancellationException) { throw e } catch (e: Exception) { ddnsNote = said(e) }
    }

    /**
     * Dynamic DNS on (the token over stdin), or off: [p] null. The server points the name at itself and waits until it leads
     * there (up to 3 minutes) before every profile and link gets it. A name of the owner's own has no token: nothing goes on
     * stdin, whatever was typed before it was chosen, and the server only waits. [afterChange] checks the server's profiles again, which
     * it has changed. Null: done; else what went wrong.
     */
    suspend fun setDDNS(p: DynamicDNS.Provider?, name: String, token: String, server: String, store: Store, afterChange: suspend () -> Unit = {}): String? {
        try {
            if (p != null) {
                val own = p == DynamicDNS.Provider.own
                val input = if (own) null else DynamicDNS.tokenInput(token)
                if (!DynamicDNS.validName(name, p) || (!own && input == null)) return tr("That name or token can't be used.")
                // (a name of the owner's own as two words of the command: tools from before it answer with their help, which has
                // no "vpn-ddns set own", and that is how they are known to be too old)
                if (own) store.newTool(server, "vpn-ddns", "set own", shellQuoted(name.trim()), stdin = null, timeout = 420)
                else store.newTool(server, "vpn-ddns", "set", DynamicDNS.setArguments(p, name), stdin = input, timeout = 420)
            } else store.newTool(server, "vpn-ddns", "off", timeout = 300)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // with its answer lost, it may be done all the same: the server says so once it's done with it
            if (answerLost(e)) {
                store.waitForTools(server, 120)
                loadDDNS(server, store)
                if (ddnsKnown && (p != null) == (ddnsNow != null)) return null
            } else loadDDNS(server, store)
            return said(e)
        }
        loadDDNS(server, store)
        // the server changed its profiles; the page's check shows what's new
        try { afterChange() } catch (e: CancellationException) { throw e } catch (_: Exception) {}
        return null
    }

    // MARK: backup

    /**
     * Makes a backup of the server, sealed with the passphrase, in the bytes of the file `vpn-sync backup` makes. The passphrase
     * is used here and kept nowhere. The key is stretched off the main thread. Throws what went wrong.
     */
    suspend fun backup(server: String, passphrase: String, store: Store): ByteArray {
        val r = store.run(server, "/usr/local/sbin/vpn-backup create", timeout = 600)
        if (r.code < 0) throw SSHError.Closed
        if (r.code != 0) throw StoreError.Failed(if (r.tooOld("vpn-backup", "create")) toolsTooOld(server) else r.reason("vpn-backup"))
        val tgz = r.stdout
        return withContext(store.io) {
            val file = BackupSeal.seal(tgz, passphrase)
            // opened again, as the command does: nothing is handed out that can't be read back
            if (!BackupSeal.open(file, passphrase).contentEquals(tgz)) throw BackupSeal.Failure.Crypto
            file
        }
    }
}

// MARK: the overage guard

/** One change of a server's guard at a time: a reading passed on, or turning it on or off. */
private fun Store.guardLock(s: String): Mutex = guardLocks.getOrPut(s) { Mutex() }

/** A reading of the allowance older than this isn't passed on as the month's use: the server's own count is newer. */
internal val freshReading = 15.minutes

/**
 * With each reading of the allowance the server is told what the provider says is used, while its guard is on. While the
 * guard is being changed it isn't: the change passes the number on itself.
 */
suspend fun Store.followGuard(s: String, a: DataAllowance): Unit = withContext(main) {
    if (guards[s] == null) readGuard(s)
    if (guards[s]?.on != true) return@withContext
    val lock = guardLock(s)
    if (!lock.tryLock()) return@withContext
    guardChanging += s
    try {
        val out = newTool(s, "vpn-usage", "guard", ServerGuard.usedArguments(a.used, a.updated), timeout = 60)
        ServerGuard.parse(out)?.let { guards[s] = it }
    } catch (e: CancellationException) { throw e } catch (_: Exception) {
    } finally { guardChanging -= s; lock.unlock() }
}

suspend fun Store.readGuard(s: String): Unit = withContext(main) {
    try {
        val g = ServerGuard.parse(newTool(s, "vpn-usage", "guard", "status", timeout = 30)) ?: throw StoreError.Failed(toolsTooOld(s))
        guards[s] = g; guardNotes.remove(s)
    } catch (e: CancellationException) { throw e } catch (e: Exception) { guardNotes[s] = said(e) }
}

/**
 * On, with the allowance as it was read and the devices to keep (the others are paused at 95%), or off ([keep] null).
 * A change going on (a reading being passed on) is waited for, and then this one is made. Null: done; else what went wrong.
 *
 * What is used goes with it only from a reading of the last 15 minutes: an older one is read again first. When that
 * fails, a guard that is on keeps its own count (no --used), and one that is off gets the old reading when it is of this
 * month (UTC), else it starts from nothing.
 *
 * An answer that was lost or can't be read may stand for a guard that did change: the server is asked what it has, and it's
 * done when that is what was asked for. After a refusal it's asked too, and shown as it is.
 */
suspend fun Store.setGuard(s: String, keep: List<String>?): String? = withContext(main) {
    guardChanging += s
    try {
        guardLock(s).withLock {
            val words: String
            if (keep != null) {
                var a = allowances[s] ?: return@withLock tr("The data allowance hasn't been read yet.")
                if (!a.freshAt(clock())) { refreshAllowance(s); a = allowances[s] ?: a }
                if (guards[s] == null) readGuard(s)
                val used = when {
                    a.freshAt(clock()) -> a.used
                    guards[s]?.on == true -> null
                    ServerGuard.month(a.updated) == ServerGuard.month(clock()) -> a.used
                    else -> null
                }
                words = ServerGuard.onArguments(a.allowanceBytes.toLong(), a.outOnly, used, keep)
            } else words = "off"
            var why = tr("The server's answer couldn't be read.")
            var refused = false
            try {
                val g = ServerGuard.parse(newTool(s, "vpn-usage", "guard", words, timeout = if (keep != null) 90 else 60))
                if (g != null && g.on == (keep != null)) { guards[s] = g; guardNotes.remove(s); return@withLock null }
            } catch (e: CancellationException) { throw e } catch (e: Exception) {
                why = notDone(e)
                if (e is NotSent) return@withLock why          // (what was known still holds)
                refused = !answerLost(e)
                if (!refused) waitForTools(s, 60)
            }
            readGuard(s)
            // it can't be asked: a switch that shows what it was may be wrong, and with none the next reading of the
            // allowance asks again (followGuard)
            if (s in guardNotes) guards.remove(s)
            val now = guards[s]
            val done = now != null && now.on == (keep != null) && (keep == null || now.kept.toSet() == ServerGuard.keepable(keep).toSet())
            if (done && !refused) null else why
        }
    } finally { guardChanging -= s }
}

/** Read in the last 15 minutes. */
private fun DataAllowance.freshAt(now: java.time.Instant): Boolean = java.time.Duration.between(updated, now).toMillis() <= freshReading.inWholeMilliseconds

/** Runs [block] on the store's scope, for reading: what went wrong is said in a toast. What changes a server goes through [Store.launchChange]. */
internal fun Store.launchCareWork(block: suspend () -> Unit): kotlinx.coroutines.Job = scope.launch {
    try { block() } catch (e: CancellationException) { throw e } catch (e: Exception) { show(said(e)) }
}
