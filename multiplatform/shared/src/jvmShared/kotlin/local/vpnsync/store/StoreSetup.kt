package local.vpnsync.store

// Setting a server up from this app, as `vpn-sync server probe` and `vpn-sync server install` do it (server_probe and
// server_install in the vpn-sync command): look at what the server has, upload the server tools (the repo's server/
// folder, packed into the app's resources by the build), run install.sh as root with the same arguments, and then read
// the server as usual. "Update the server tools" is the same run with --no-openvpn --no-wireguard (vpn-sync update
// NAME tools). Only the fixed bundle and the fixed probe script are ever run as root; what is typed goes to the server
// as checked words and numbers (SetupChoices.arguments). Never in demo mode.

import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.withContext
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.cloud.FirewallPlan
import local.vpnsync.model.NotSent
import local.vpnsync.model.SETUP_PROBE_SCRIPT
import local.vpnsync.model.SSHError
import local.vpnsync.model.ServerPort
import local.vpnsync.model.SetupCommand
import local.vpnsync.model.SetupProbe
import local.vpnsync.model.StoreError
import local.vpnsync.model.answerLost
import local.vpnsync.model.listSep
import local.vpnsync.resources.Res
import local.vpnsync.tr

/** The server tools to upload: files/server-tools.tgz among the resources (the build packs ../server into it). The tests give their own. */
object ServerToolsBundle {
    var load: suspend () -> ByteArray = { Res.readBytes("files/server-tools.tgz") }
}

/** What a setup came to: the ports the server listens on for VPNs, and what happened with them in the provider's firewall. */
data class SetupOutcome(val ports: List<ServerPort>, val notes: List<String>)

/** The last two lines of what a server said, as the Mac's panel shows them. */
private fun lastLines(text: String): String = text.lines().filter { it.isNotBlank() }.takeLast(2).joinToString(" ")

/** The login can run what it needs as root without a password (the command's `sudo -n true`). */
private suspend fun Store.needSudo(name: String) {
    val r = run(name, "true", timeout = 30)
    if (r.code < 0) throw SSHError.Closed
    if (r.code != 0) throw StoreError.Failed(tr("The SSH user can't run sudo without a password. Use root or a user with passwordless sudo."))
}

/**
 * What the server has (the Mac's server probe), over this app's own SSH. Throws with the words to show: the server can't
 * be reached, or its login can't use sudo without a password.
 */
suspend fun Store.probeServer(name: String): SetupProbe = withContext(main) {
    if (demo) throw StoreError.Failed(tr("Not available with the made-up demo servers."))
    val text = try {
        needSudo(name)
        val p = run(name, "bash -s", stdin = SETUP_PROBE_SCRIPT.toByteArray(), timeout = 60)
        if (p.code != 0) throw StoreError.Failed(tr("Couldn't reach %@: %@", name, lastLines(p.stderr.ifEmpty { p.text })))
        p.text
    } catch (e: CancellationException) {
        throw e
    } catch (e: StoreError) {
        throw e
    } catch (e: Exception) {
        throw StoreError.Failed(tr("Couldn't reach %@: %@", name, lastLines(said(e))))
    }
    SetupProbe.parse(text) ?: throw StoreError.Failed(tr("Couldn't reach %@: %@", name, lastLines(text)))
}

/**
 * Uploads the server tools and runs install.sh with [arguments] (SetupChoices.arguments, or SetupCommand.toolsOnly), the
 * server's output going to [onLine] as it comes. Then the ports it listens on are read and opened in the provider's
 * firewall where this device can; the live view starts again. A connection that drops mid-way throws (the installer can
 * be run again: it keeps what is there). Throws with the words to show.
 */
suspend fun Store.setUpServer(name: String, arguments: List<String>, onLine: (String) -> Unit): SetupOutcome = withContext(main) {
    if (demo) throw StoreError.Failed(tr("Not available with the made-up demo servers."))
    if (server(name) == null) throw StoreError.UnknownServer(name)
    val command = SetupCommand.run(sudo(name), arguments)
    val bundle = ServerToolsBundle.load()
    onLine(tr("Installing on %@", name))
    try {
        needSudo(name)
        onLine(tr("Uploading the tools"))
        // (as the user, not root: the folder is the user's, mode 700, and install.sh reads it as root)
        val up = run(name, SetupCommand.UNPACK, stdin = bundle, timeout = 180, root = false)
        if (up.code != 0) throw StoreError.Failed(tr("The upload failed.") + lastLines(up.stderr).let { if (it.isEmpty()) "" else " $it" })
        onLine(tr("Running the installer (a fresh OpenVPN install takes a few minutes)"))
        stream(name, command, onLine)
        onLine(tr("The install finished"))
    } catch (e: CancellationException) {
        throw e
    } catch (e: StoreError) {
        throw e
    } catch (e: Exception) {
        if (answerLost(e)) throw StoreError.Failed(tr("The connection to %@ was lost. It may still be setting up: wait a few minutes, then Check Again. Setup keeps what is already there.", name))
        throw StoreError.Failed(said(e))
    }
    val ports = try { setupPorts(name) } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
    val notes = openSetupPorts(name, ports)
    live[name]?.restart()
    SetupOutcome(ports, notes)
}

/** The installer's output line by line, as the Mac's does ("server: …"); ends with its exit code as an error when it isn't 0. */
private suspend fun Store.stream(name: String, command: String, onLine: (String) -> Unit) {
    var c = connection(name)
    try {
        try {
            collect(c, command, onLine)
        } catch (e: NotSent) {
            // never reached the server: a dropped connection is opened again, once (as for every command here)
            if (c.isActive) throw e
            lost(name, c)
            c = connection(name)
            collect(c, command, onLine)
        }
    } catch (e: CancellationException) {
        throw e
    } catch (e: SSHError.Command) {
        throw StoreError.Failed(tr("The install failed on %@.", name) + lastLines(e.err).let { if (it.isEmpty()) "" else " $it" })
    } catch (e: Exception) {
        if (answerLost(e)) lost(name, c)
        throw e
    }
}

// no output for a long while is normal (apt, dnf); a connection that went away is found by the question it asks every 30 seconds
private suspend fun Store.collect(c: ServerConnection, command: String, onLine: (String) -> Unit) =
    c.lines(command, idle = 30.minutes, ask = 30.seconds).flowOn(io).collect { onLine(it) }

/** The VPN ports the server listens on now (vpn-status's PORT lines; SSH's are left out). */
internal suspend fun Store.setupPorts(name: String): List<ServerPort> {
    val r = run(name, "/usr/local/sbin/vpn-status", timeout = 60)
    if (r.code != 0) return emptyList()
    return ServerPort.parse(r.text).filter { it.vpn != "ssh" && it.vpn != "ssh2" }
}

/** "UDP 1194, TCP 443": the ports as a person says them. */
fun List<ServerPort>.spoken(): String = joinToString(listSep) { "${it.proto.uppercase()} ${it.portText}" }

/**
 * Opens the ports in the provider's firewall where this device holds its key or token (the same care as the command's
 * fw_open_all: a firewall that guards other servers too, or a rule the owner narrowed, is left as it is), and says what
 * to open by hand where it can't. Never fails: it says what happened, as sentences.
 */
internal suspend fun Store.openSetupPorts(name: String, ports: List<ServerPort>): List<String> {
    if (ports.isEmpty()) return emptyList()
    val provider = provider(name)
    val c = cloud(name)
    val list = ports.spoken()
    if (c == null) {
        return listOf(
            when (provider) {
                null -> tr("Open these ports in the server's firewall, if it has one: %@.", list)
                CloudProvider.lightsail -> tr("This device has no Lightsail key for it. Open these ports on the instance's Networking tab: %@.", list)
                else -> tr("This device has no %@ token for it. Open these ports in the firewall at %@: %@.", provider.label, provider.label, list)
            })
    }
    val label = c.provider.label
    val help = if (c.provider == CloudProvider.lightsail) tr("Open it on the instance's Networking tab, or check the key's policy (VPN Sync on the Mac: Settings → Cloud).")
        else tr("Open it in the firewall at %@, or check the token's permissions (VPN Sync on the Mac: Settings → Cloud).", label)
    val fws = try { withContext(io) { c.firewalls() } } catch (e: CancellationException) { throw e } catch (e: Exception) {
        return listOf(tr("Couldn't read the %@ firewall: %@", label, said(e)), tr("Open these ports there: %@.", list))
    }
    val notes = mutableListOf<String>()
    for (p in ports) {
        val what = "${p.proto.uppercase()} ${p.portText}"
        when (val o = FirewallPlan.opening(p, fws)) {
            FirewallPlan.Opening.Allowed, FirewallPlan.Opening.NoFirewall -> notes += tr("%@ is already allowed in the %@ firewall.", what, label)
            is FirewallPlan.Opening.Shared -> notes += sharedFirewallNote(c.provider, o.firewall)
            is FirewallPlan.Opening.Restricted -> notes += narrowedNote(c.provider, o.firewall, p)
            is FirewallPlan.Opening.Into -> try {
                withContext(io) { c.open(FirewallPlan.newRule(p, c.provider, fws, o.firewall), o.firewall, FirewallPlan.note(p.vpn)) }
                notes += tr("%@ is open in the %@ firewall.", what, label)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                notes += tr("Couldn't open %@ in the %@ firewall: %@", what, label, said(e)) + " " + help
            }
        }
    }
    return notes
}
