package local.vpnsync.store

// Setting a server up from this app, as `vpn-sync server probe` and `vpn-sync server install` do it (server_probe and
// server_install in the vpn-sync command): look at what the server has, upload the server tools (the repo's server/
// folder, packed into the app's resources by the build), run install.sh as root with the same arguments, and then read
// the server as usual. "Update the server tools" is the same run with --no-openvpn --no-wireguard (vpn-sync update
// NAME tools). Only the fixed bundle and the fixed scripts are ever run as root; what is typed goes to the server as
// checked words and numbers (SetupChoices.arguments). Never in demo mode.
//
// The installer runs on the server by itself (SetupCommand): this app starts it, follows its output, and when the
// connection goes (the app in the background, a network that drops) connects again and follows on from where it was,
// until its exit code is there. One run per server: every way in shows the one that is going. The run is kept in the
// settings until its end is known, so an app that Android ended picks it up again.

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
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
import local.vpnsync.model.sentences
import local.vpnsync.resources.Res
import local.vpnsync.tr

/** The server tools to upload: files/server-tools.tgz among the resources (the build packs ../server into it). The tests give their own. */
object ServerToolsBundle {
    var load: suspend () -> ByteArray = { Res.readBytes("files/server-tools.tgz") }
}

/** What a setup came to: the ports the server listens on for VPNs, and what happened with them in the provider's firewall. */
data class SetupOutcome(val ports: List<ServerPort>, val notes: List<String>)

/** One sentence and another, when there is one. */
private fun plusSentence(a: String, b: String): String = if (b.isBlank()) a else sentences(a, b)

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

/** A setup this device started and hasn't seen the end of, as it is kept in the settings ("setup." + the server's name). */
@Serializable
internal data class PendingSetup(val id: String, val toolsOnly: Boolean, val client: String? = null)

/** A setup of one server, from its start to its end. The store keeps it, so the sheet can be closed and opened again. */
class SetupRun internal constructor(
    val server: String,
    internal val id: String,
    /** Update the server tools: no VPN is installed. */
    val toolsOnly: Boolean,
    /** The first device's name, when a VPN is installed (and so it is made). */
    val client: String?,
    /** Picked up again after this app was ended while it ran. */
    val resumed: Boolean = false,
) {
    enum class Phase { Running, Reconnecting, Finished, Failed }

    var phase: Phase by mutableStateOf(Phase.Running); internal set
    /** The installer's output, as it comes (and what this app says between). */
    val output = mutableStateListOf<String>()
    var outcome: SetupOutcome? by mutableStateOf(null); internal set
    var error: String? by mutableStateOf(null); internal set
    /** How many sheets show it now; when none does, its end is said in a toast. */
    var watching: Int by mutableIntStateOf(0)
    /** Its end was shown, in a sheet or a toast. */
    var seen: Boolean = false
    val active: Boolean get() = phase == Phase.Running || phase == Phase.Reconnecting

    /** The log's lines followed so far: where following goes on from. */
    internal var lines = 0
    internal var job: Job? = null
    internal var onLine: (String) -> Unit = {}
    internal fun say(line: String) { output += line; onLine(line) }
}

private fun pendingKey(name: String) = "setup.$name"
private fun Store.keepPending(r: SetupRun) = prefs.put(pendingKey(r.server), PendingSetup.serializer(), PendingSetup(r.id, r.toolsOnly, r.client))
private fun Store.forgetPending(r: SetupRun) {
    if (prefs.get(pendingKey(r.server), PendingSetup.serializer())?.id == r.id) prefs.remove(pendingKey(r.server))
}

/**
 * Starts setting a server up with [arguments] (SetupChoices.arguments, or SetupCommand.toolsOnly), or gives back the run
 * that is going on it already: this app never starts a second one. [client]: the first device's name, when a VPN is
 * installed. An argument that isn't a plain word throws here, before anything is sent.
 */
fun Store.startSetUp(name: String, arguments: List<String>, client: String? = null, onLine: (String) -> Unit = {}): SetupRun {
    setups[name]?.takeIf { it.active }?.let { return it }
    val id = SetupCommand.newId()
    val script = SetupCommand.start(id, arguments)
    val r = SetupRun(name, id, arguments == SetupCommand.toolsOnly, client)
    r.onLine = onLine
    setups[name] = r
    r.job = scope.launch { carryOut(r) { begin(r, script) } }
    return r
}

/**
 * A setup this device started and whose end it doesn't know yet (the app was ended meanwhile, or it gave up waiting for
 * the server): followed again from the start of its output. Null when there is none.
 */
fun Store.resumeSetUp(name: String): SetupRun? {
    setups[name]?.takeIf { it.active }?.let { return it }
    if (demo || server(name) == null) return null
    val p = prefs.get(pendingKey(name), PendingSetup.serializer()) ?: return null
    if (!SetupCommand.isRunId(p.id)) { prefs.remove(pendingKey(name)); return null }
    val r = SetupRun(name, p.id, p.toolsOnly, p.client, resumed = true)
    setups[name] = r
    r.say(tr("Following the setup that was started on %@ before.", name))
    r.job = scope.launch { carryOut(r) {} }
    return r
}

/** At start: every setup that was going when this app was ended is followed again. */
internal fun Store.resumeSetups() {
    if (demo) return
    for (s in servers) resumeSetUp(s.name)
}

/** The setups going on (or ended and not yet seen) are forgotten with their server. */
internal fun Store.dropSetup(name: String) { setups.remove(name)?.job?.cancel() }

/** The same, and it isn't followed again at the next start either: another server may have that name by then. */
internal fun Store.forgetSetup(name: String) { dropSetup(name); prefs.remove(pendingKey(name)) }

/** Starts the run and waits for its end: the outcome, or throws with the words to show. */
suspend fun Store.setUpServer(name: String, arguments: List<String>, client: String? = null, onLine: (String) -> Unit): SetupOutcome = withContext(main) {
    val r = startSetUp(name, arguments, client, onLine)
    r.job?.join()
    if (r.phase == SetupRun.Phase.Finished) r.outcome ?: SetupOutcome(emptyList(), emptyList())
    else throw StoreError.Failed(r.error ?: tr("Setup didn't finish."))
}

/** The whole run: [starting] it (nothing for one picked up again), following it, and what came of it. */
private suspend fun Store.carryOut(r: SetupRun, starting: suspend () -> Unit) {
    val name = r.server
    try {
        if (demo) throw StoreError.Failed(tr("Not available with the made-up demo servers."))
        if (server(name) == null) throw StoreError.UnknownServer(name)
        // (its first steps and its last are a change that runs, whatever becomes of the app; following it in between waits
        // for the app, as the installer goes on by itself)
        changing(starting)
        val end = follow(r)
        changing { ended(r, end) }
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        r.error = said(e)
        r.phase = SetupRun.Phase.Failed
    }
    if (r.watching == 0) {
        show(if (r.phase == SetupRun.Phase.Finished) tr("%@ is ready.", name) else plusSentence(tr("Setting up %@ didn't finish.", name), r.error ?: ""))
    }
    r.seen = r.watching > 0 || r.phase == SetupRun.Phase.Finished
}

/** The upload didn't get through, or the start never went out. */
private fun notStarted(name: String, e: Exception) = StoreError.Failed(
    if (answerLost((e as? NotSent)?.error ?: e)) tr("The connection to %@ was lost before the installer started. Nothing was installed: Check Again.", name) else said(e))

/** Uploads the bundle and starts the installer on the server. Throws with the words to show when it didn't start. */
private suspend fun Store.begin(r: SetupRun, script: String) {
    val name = r.server
    val bundle = ServerToolsBundle.load()
    r.say(tr("Installing on %@", name))
    try {
        needSudo(name)
        r.say(tr("Uploading the tools"))
        // (as the user, into a folder of this run's own; the start moves it into root's)
        val up = run(name, SetupCommand.upload(r.id), stdin = bundle, timeout = 180, root = false)
        if (up.code != 0) throw StoreError.Failed(tr("The upload failed.") + lastLines(up.stderr).let { if (it.isEmpty()) "" else " $it" })
    } catch (e: CancellationException) {
        throw e
    } catch (e: StoreError) {
        throw e
    } catch (e: Exception) {
        throw notStarted(name, e)
    }
    // kept before it starts: a start whose answer is lost is followed all the same, and following says whether it began
    keepPending(r)
    val started = try {
        run(name, "bash -s", stdin = script.toByteArray(), timeout = 90)
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        if (answerLost(e)) return
        forgetPending(r)
        throw notStarted(name, e)
    }
    val said = started.text.lines().map { it.trim() }
    if (started.code == 0 && "STARTED ${r.id}" in said) {
        r.say(tr("Running the installer (a fresh OpenVPN install takes a few minutes)"))
        return
    }
    forgetPending(r)
    if (started.code == 0 && said.any { it.startsWith("BUSY ") }) {
        throw StoreError.Failed(tr("%@ is being set up already, from this device or another. Wait until that has finished, then Check Again.", name))
    }
    if (started.code == 0 && "NOUPLOAD" in said) throw StoreError.Failed(tr("The upload failed."))
    throw StoreError.Failed(plusSentence(tr("The installer couldn't be started on %@.", name), lastLines(started.stderr.ifEmpty { started.text })))
}

/**
 * Follows the run's output from where it got to, connecting again whenever the connection goes, until its end: its exit
 * code, Gone (it ended without one), or null (the server has no such run). While the app is in the background or locked
 * it waits. Throws when the server can't be followed (it gave up, or the login doesn't work any more): the run is kept
 * then, and opening Set Up again follows it once more.
 */
private suspend fun Store.follow(r: SetupRun): SetupCommand.Followed? {
    val name = r.server
    var failures = 0
    while (true) {
        if (awaitFront()) failures = 0
        if (server(name) == null) throw StoreError.UnknownServer(name)
        var c: ServerConnection? = null
        try {
            c = connection(name)
            r.phase = SetupRun.Phase.Running
            var end: SetupCommand.Followed? = null
            // no output for a long while is normal (apt, dnf); a connection that went away is found by the question it asks every 30 seconds
            c.lines(SetupCommand.follow(sudo(name), r.id, r.lines), idle = 30.minutes, ask = 30.seconds).flowOn(io).collect { line ->
                when (val f = SetupCommand.Followed.parse(line)) {
                    is SetupCommand.Followed.Line -> { r.lines += 1; failures = 0; r.say(f.text) }
                    is SetupCommand.Followed.Ended, SetupCommand.Followed.Gone -> end = f
                    null -> {}
                }
            }
            end?.let { return it }
            throw SSHError.Closed           // (it stopped without saying how: as when the connection goes)
        } catch (e: CancellationException) {
            throw e
        } catch (e: SSHError.Command) {
            // the server has no such run (its folder was taken away, or the start never got there)
            if (e.code == 127 || e.err.contains("No such file", ignoreCase = true)) return null
            throw StoreError.Failed(sentences(tr("Couldn't follow the setup on %@: %@", name, lastLines(e.err).ifEmpty { said(e) }),
                tr("It goes on on the server by itself: open Set Up again later to see how it ended.")))
        } catch (e: Exception) {
            if (e === SSHError.HostKeyMismatch || e === SSHError.AuthFailed || e === SSHError.BadPinnedKey || e is StoreError) {
                throw StoreError.Failed(sentences(tr("Couldn't follow the setup on %@: %@", name, said(e)),
                    tr("It goes on on the server by itself: open Set Up again later to see how it ended.")))
            }
            c?.let { if (!it.isActive || answerLost(e)) lost(name, it) }
            failures += 1
            if (failures > 30) throw StoreError.Failed(sentences(tr("%@ couldn't be reached for a long while.", name),
                tr("It goes on on the server by itself: open Set Up again later to see how it ended.")))
            r.phase = SetupRun.Phase.Reconnecting
            delay(minOf(5L * failures, 60L).seconds)
        }
    }
}

/** Waits while the app is in the background or locked (no connection is made then). True when it had to. */
internal suspend fun Store.awaitFront(): Boolean {
    var waited = false
    while (inBackground || locked) { waited = true; delay(1.seconds) }
    return waited
}

/** What came of the run: the ports and the firewall when it went well; its folder on the server is taken away. */
private suspend fun Store.ended(r: SetupRun, end: SetupCommand.Followed?) {
    val name = r.server
    val gone = end == null
    if (!gone) try { run(name, SetupCommand.finish(r.id), timeout = 30) } catch (e: CancellationException) { throw e } catch (_: Exception) {}
    forgetPending(r)
    when (end) {
        null -> throw StoreError.Failed(tr("This setup can't be found on %@ any more. Check Again to see what the server has.", name))
        SetupCommand.Followed.Gone -> throw StoreError.Failed(tr("The installer on %@ stopped before it finished and left no exit code: the server may have restarted, or the installer was ended. A VPN it was installing may be only half set up. Check Again, then run Set Up again: it keeps what is already there.", name))
        is SetupCommand.Followed.Ended -> if (end.code != 0) {
            val last = lastLines(r.output.takeLast(minOf(r.lines, 2)).joinToString("\n"))
            throw StoreError.Failed(tr("The install failed on %@.", name) + if (last.isEmpty()) "" else " $last")
        }
        is SetupCommand.Followed.Line -> {}
    }
    r.say(tr("The install finished"))
    val ports = try { setupPorts(name) } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
    val notes = openSetupPorts(name, ports)
    // (the live view reads the devices again as it starts: the new device is on the page at once)
    live[name]?.restart()
    r.outcome = SetupOutcome(ports, notes)
    r.phase = SetupRun.Phase.Finished
}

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
                else -> if (provider.isKeyed) tr("This device has no %@ key for it. Open these ports in the firewall at %@: %@.", provider.label, provider.label, list)
                    else tr("This device has no %@ token for it. Open these ports in the firewall at %@: %@.", provider.label, provider.label, list)
            })
    }
    val label = c.provider.label
    val help = if (c.provider == CloudProvider.lightsail) tr("Open it on the instance's Networking tab, or check the key's policy (VPN Sync on the Mac: Settings → Cloud).")
        else if (c.provider.isKeyed) tr("Open it in the firewall at %@, or check the key's permissions (VPN Sync on the Mac: Settings → Cloud).", label)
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
