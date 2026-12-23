package local.vpnsync.store

// What a server's "Server care" card does (ios/VPNSyncPhone/Model/ServerCare.swift): the security audit (vpn-audit), the
// server's own alerts (vpn-notify), dynamic DNS (vpn-ddns), an encrypted backup (vpn-backup), and the overage guard
// (vpn-usage guard) in the data allowance card,
// and the privacy switches (vpn-privacy). Secrets (a token, a heartbeat address, the passphrase) go over stdin or stay
// on this device; they are in no command line, no log, no error text and no saved state, and aren't shown again. Servers with
// older tools say so, as everywhere. Kept by the page, not by its sheets.

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import local.vpnsync.model.AlertsSetup
import local.vpnsync.model.AuditFinding
import local.vpnsync.model.BackupSeal
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.DynamicDNS
import local.vpnsync.model.SSHError
import local.vpnsync.model.SecurityAudit
import local.vpnsync.model.ServerAlerts
import local.vpnsync.model.ServerGuard
import local.vpnsync.model.ServerPrivacy
import local.vpnsync.model.StoreError
import local.vpnsync.model.answerLost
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
        } catch (e: CancellationException) { throw e } catch (e: Exception) { ddnsNote = said(e) }
    }

    /**
     * Dynamic DNS on (the token over stdin), or off: [p] null. The server points the name at itself and waits until it leads
     * there (up to 3 minutes) before every profile and link gets it. [afterChange] checks the server's profiles again, which
     * it has changed. Null: done; else what went wrong.
     */
    suspend fun setDDNS(p: DynamicDNS.Provider?, name: String, token: String, server: String, store: Store, afterChange: suspend () -> Unit = {}): String? {
        try {
            if (p != null) {
                val input = DynamicDNS.tokenInput(token)
                if (!DynamicDNS.validName(name, p) || input == null) return tr("That name or token can't be used.")
                store.newTool(server, "vpn-ddns", "set", DynamicDNS.setArguments(p, name), stdin = input, timeout = 420)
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
 */
suspend fun Store.setGuard(s: String, keep: List<String>?): String? = withContext(main) {
    guardChanging += s
    try {
        guardLock(s).withLock {
            val out = if (keep != null) {
                var a = allowances[s] ?: return@withLock tr("The data allowance hasn't been read yet.")
                if (!a.freshAt(clock())) { refreshAllowance(s); a = allowances[s] ?: a }
                if (guards[s] == null) readGuard(s)
                val used = when {
                    a.freshAt(clock()) -> a.used
                    guards[s]?.on == true -> null
                    ServerGuard.month(a.updated) == ServerGuard.month(clock()) -> a.used
                    else -> null
                }
                newTool(s, "vpn-usage", "guard", ServerGuard.onArguments(a.allowanceBytes.toLong(), a.outOnly, used, keep), timeout = 90)
            } else newTool(s, "vpn-usage", "guard", "off", timeout = 60)
            ServerGuard.parse(out)?.let { guards[s] = it; guardNotes.remove(s) }
            null
        }
    } catch (e: CancellationException) { throw e } catch (e: Exception) { said(e) }
    finally { guardChanging -= s }
}

/** Read in the last 15 minutes. */
private fun DataAllowance.freshAt(now: java.time.Instant): Boolean = java.time.Duration.between(updated, now).toMillis() <= freshReading.inWholeMilliseconds

/** Runs [block] on the store's scope: what went wrong is said in a toast, as for every other piece of work. */
internal fun Store.launchCareWork(block: suspend () -> Unit): kotlinx.coroutines.Job = scope.launch {
    try { block() } catch (e: CancellationException) { throw e } catch (e: Exception) { show(said(e)) }
}
