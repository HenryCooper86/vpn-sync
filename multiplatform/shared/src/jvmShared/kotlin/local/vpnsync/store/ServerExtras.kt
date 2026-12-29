package local.vpnsync.store

// What a server's page asks for besides its live stream (ios/VPNSyncPhone/Model/ServerExtras.swift): upkeep
// (vpn-update), the second SSH port (vpn-ssh-port) and what worked on each network (vpn-report networks). Kept by the
// page, not by its cards. Servers with older tools don't have them, and the page then leaves them out.

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.withContext
import local.vpnsync.model.NetworkHistory
import local.vpnsync.model.SSHPort
import local.vpnsync.model.SSHPortAnswer
import local.vpnsync.model.SecurityInstall
import local.vpnsync.model.Subscription
import local.vpnsync.model.ServerUpkeep
import local.vpnsync.model.shellQuoted
import local.vpnsync.model.updatedPrograms
import local.vpnsync.tr

class ServerExtras {
    var upkeep: ServerUpkeep? by mutableStateOf(null); private set
    var upkeepTime: Long? = null; private set
    var upkeepNote: String? by mutableStateOf(null); private set
    var checking: Boolean by mutableStateOf(false); private set
    /** null: not known (older tools, or not read yet); SSHPortAnswer(null): it has none. */
    var sshPort: SSHPortAnswer? by mutableStateOf(null); private set
    var networks: NetworkHistory? by mutableStateOf(null); private set
    var networksNote: String? by mutableStateOf(null); private set
    var loadingNetworks: Boolean by mutableStateOf(false); private set
    /** This network, as the server calls it. */
    var here: String? by mutableStateOf(null); private set

    /** Subscriptions are on, and the devices' own pages with them. */
    var pages: Boolean by mutableStateOf(false); private set

    suspend fun load(server: String, store: Store) {
        loadUpkeep(server, store)
        loadSSHPort(server, store)
        loadNetworks(server, store)
        loadPages(server, store)
    }

    private suspend fun loadPages(server: String, store: Store): Unit = withContext(store.main) {
        try {
            val r = store.run(server, "/usr/local/sbin/vpn-sub status", timeout = 30)
            pages = r.code == 0 && Subscription.parse(r.text)?.on == true
        } catch (e: CancellationException) { throw e } catch (_: Exception) {}
    }

    // MARK: upkeep

    /** [check]: ask GitHub for newer versions now. */
    suspend fun loadUpkeep(server: String, store: Store, check: Boolean = false): Unit = withContext(store.main) {
        if (check) checking = true
        try {
            if (check) store.newTool(server, "vpn-update", "check", "--now", timeout = 90)
            val u = ServerUpkeep.parse(store.newTool(server, "vpn-update", "status", timeout = 30))
            upkeepTime = System.nanoTime(); upkeep = u
            upkeepNote = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (check) upkeepNote = said(e)
        } finally {
            if (check) checking = false
        }
    }

    /** Updates one program. Returns what to say. */
    suspend fun update(id: String, server: String, store: Store): String =
        try { updateNow(id, server, store) } catch (e: CancellationException) { throw e } catch (e: Exception) { said(e) }

    /** The same; throws when it wasn't updated. */
    suspend fun updateNow(id: String, server: String, store: Store): String {
        try {
            val out = store.newTool(server, "vpn-update", "apply", shellQuoted(id), timeout = if (id == "pocketid") 600 else 300)      // (a big download, and up to five minutes to start)
            val new = updatedPrograms(out).map { tr("%@ is now %@.", programName(it.id), it.version) }
            return if (new.isEmpty()) tr("Nothing newer to install.") else new.joinToString(" ")
        } finally { loadUpkeep(server, store) }
    }

    /** Updates every program with a newer version, one after the other. Returns what to say. */
    suspend fun updateAll(server: String, store: Store): String {
        val text = try {
            val out = store.newTool(server, "vpn-update", "apply", "all", timeout = 600)
            if (updatedPrograms(out).isEmpty()) tr("Everything is already the newest version.") else tr("Everything is now the newest version.")
        } catch (e: CancellationException) { throw e } catch (e: Exception) { said(e) }
        loadUpkeep(server, store)
        return text
    }

    /** Installs the server's security updates now. Returns what to say. */
    suspend fun installSecurity(server: String, store: Store): String =
        try { securityNow(server, store) } catch (e: CancellationException) { throw e } catch (e: Exception) { said(e) }

    /** The same; throws when they weren't installed. */
    suspend fun securityNow(server: String, store: Store): String {
        try {
            // (minutes on a small server; it goes on by itself when the connection is lost)
            val out = store.newTool(server, "vpn-update", "security", timeout = 1800)
            return SecurityInstall.parse(out)?.text ?: tr("The security updates are installed.")
        } finally { loadUpkeep(server, store) }
    }

    private fun programName(id: String): String = upkeep?.programs?.firstOrNull { it.id == id }?.name ?: id

    // MARK: the second SSH port

    suspend fun loadSSHPort(server: String, store: Store): Unit = withContext(store.main) {
        val r = try { store.run(server, "/usr/local/sbin/vpn-ssh-port status", timeout = 30) } catch (e: CancellationException) { throw e } catch (_: Exception) { return@withContext }
        if (r.code != 0) return@withContext
        val on = SSHPort.parse(r.text) ?: return@withContext
        sshPort = on
        store.noteAltPort(server, on.port)
    }

    /** Turns the second SSH port on ([port]) or off (null). Returns what to say. */
    suspend fun setSSHPort(port: Int?, server: String, store: Store): String {
        val old = sshPort?.port
        var failure: String? = null
        try {
            if (port != null) store.newTool(server, "vpn-ssh-port", "on", port.toString(), timeout = 90)
            else store.newTool(server, "vpn-ssh-port", "off", timeout = 60)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            failure = said(e)       // turning off the port in use ends this connection
        }
        loadSSHPort(server, store)
        val now = sshPort
        if (now == null || now.port != port) return failure ?: tr("The server's second SSH port is unchanged.")
        val text = mutableListOf(port?.let { tr("SSH answers on TCP %@ too. This device uses it when the normal port doesn't get through.", it.toString()) }
            ?: tr("The second SSH port is off."))
        if (old != null && old != port) store.sshFirewall(server, old, open = false)?.let { text += it }
        if (port != null) store.sshFirewall(server, port, open = true)?.let { text += it }
        return text.joinToString(" ")
    }

    // MARK: networks

    suspend fun loadNetworks(server: String, store: Store): Unit = withContext(store.main) {
        if (loadingNetworks) return@withContext
        loadingNetworks = true
        try {
            // the login shell puts this device's address in, as the server sees it, before sudo drops it
            val h = NetworkHistory.parse(store.newTool(server, "vpn-report", "networks", "--at \"\${SSH_CONNECTION%% *}\"", timeout = 60))
            networks = h
            networksNote = if (h == null) tr("The report couldn't be read.") else null
            here = store.noteHere(server, h?.here)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            networksNote = said(e)
        } finally {
            loadingNetworks = false
        }
    }

    /** What to say about this network: the VPN it cuts, and what to use instead. */
    val advice: String? get() = here?.let { networks?.advice(it) }
}

/**
 * The name the server has for this network. Through a VPN or a jump server it sees another one (or none), so the last
 * one seen from this network counts then.
 */
suspend fun Store.noteHere(name: String, seen: String?): String? {
    if (demo) return seen
    val net = networkName()
    val key = "here.$name"
    var known = prefs.get(key, Kept.stringMap) ?: emptyMap()
    if (seen == null || vpnOn()) return known[net]
    if (known[net] != seen) {
        if (known.size >= 30) known = emptyMap()
        prefs.put(key, Kept.stringMap, known + (net to seen))
    }
    return seen
}
