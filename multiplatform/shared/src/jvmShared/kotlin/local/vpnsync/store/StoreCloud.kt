package local.vpnsync.store

// A server at its cloud provider (Store.swift's "the provider" and "the provider's firewall"): its state, Stop and
// Start, the month's data allowance, and the VPN ports in its firewall, with the same care the command takes: only a
// rule VPN Sync added is taken away, what's taken away is remembered (closedPorts.<server>) and opened again on start,
// and a firewall that guards other servers too is left alone. Never in demo mode.

import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.builtins.ListSerializer
import local.vpnsync.cloud.AWSKey
import local.vpnsync.cloud.CloudFirewall
import local.vpnsync.cloud.CloudInstance
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.cloud.CloudServer
import local.vpnsync.cloud.CloudServers
import local.vpnsync.cloud.FirewallPlan
import local.vpnsync.cloud.PortRule
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.ServerPort
import local.vpnsync.model.StoreError
import local.vpnsync.model.listSep
import local.vpnsync.tr

/** The Lightsail key, when this device has it (never in demo mode). Never shown. */
val Store.awsKey: AWSKey? get() { secretsChanged; return if (demo) null else keychain.aws() }

/** Whether this device has the provider's token (the Lightsail key for Lightsail). Never reads it out loud. */
fun Store.hasToken(p: CloudProvider): Boolean {
    secretsChanged
    return if (demo) false else if (p == CloudProvider.lightsail) keychain.aws() != null else keychain.token(p) != null
}

/** Forgets the Lightsail key, and what it told about the Lightsail servers. */
fun Store.removeLightsailKey() {
    val names = servers.filter { provider(it.name) == CloudProvider.lightsail }.map { it.name }
    keychain.deleteAWS()
    secretsChanged += 1
    for (n in names) forgetCloud(n)
}

/** Forgets a provider's API token, and what it told about the servers on that provider. */
fun Store.removeToken(p: CloudProvider) {
    val names = servers.filter { provider(it.name) == p }.map { it.name }
    keychain.deleteToken(p)
    secretsChanged += 1
    for (n in names) forgetCloud(n)
}

internal fun Store.forgetCloud(name: String) {
    instances.remove(name); allowances.remove(name); allowanceErrors.remove(name)
}

/** Where the server runs, when it is known: Hetzner, DigitalOcean or Vultr by its provider and id, Lightsail by its region. */
fun Store.provider(name: String): CloudProvider? {
    val s = server(name) ?: return null
    return CloudProvider.of(s.provider, s.providerID, s.region)
}

/** The provider's name for texts: Lightsail when the server's provider isn't known (as before there were others). */
fun Store.providerLabel(name: String): String = (provider(name) ?: CloudProvider.lightsail).label

/** The server at its provider, when this device has what it takes (the AWS key or the provider's token). Never in demo mode. */
fun Store.cloud(name: String): CloudServer? {
    secretsChanged
    if (demo) return null
    val s = server(name) ?: return null
    val p = provider(name) ?: return null
    val lightsail = p == CloudProvider.lightsail
    return CloudServers.make(p, if (lightsail) (s.instance ?: s.name) else s.providerID, s.region,
        aws = if (lightsail) keychain.aws() else null, token = if (lightsail) null else keychain.token(p), transport = transport)
}

fun Store.canPower(name: String): Boolean = cloud(name) != null

/**
 * Asks the provider for the server's state; a new public IP (Lightsail without a static IP, after a stop and start)
 * becomes the address the app connects to.
 */
suspend fun Store.refreshInstance(name: String): CloudInstance? = withContext(main) {
    val s = server(name) ?: return@withContext null
    val c = cloud(name) ?: return@withContext null
    val i = try { withContext(io) { c.state() } } catch (e: CancellationException) { throw e } catch (_: Exception) { return@withContext null }
    instances[name] = i
    val ip = i.ip
    if (i.isRunning && ip != null && ip != s.lastIP && server(name) != null) {
        setServers(servers.map { if (it.name == name) it.copy(lastIP = ip) else it })
        save()
        disconnect(name)
    }
    i
}

/** Reads the plan's data allowance and how much of it is used. */
suspend fun Store.refreshAllowance(name: String): Unit = withContext(main) {
    if (demo) {
        allowances[name] = DataAllowance(2048.0, 640_000_000_000, 760_000_000_000, 2_100_000_000,
            DataAllowance.month(clock()).second, updated = clock())
        return@withContext
    }
    val label = providerLabel(name)
    provider(name)?.let { if (!it.hasAllowance) return@withContext }        // DigitalOcean: its API has none for one droplet
    val s = server(name)
    val c = cloud(name)
    if (s == null || c == null) {
        allowanceErrors[name] = if ((provider(name) ?: CloudProvider.lightsail) == CloudProvider.lightsail)
            tr("This device doesn't have the Lightsail key or %@'s Lightsail details.", name)
        else tr("This device doesn't have the %@ token or %@'s %@ details.", label, name, label)
        return@withContext
    }
    allowanceErrors.remove(name)
    val instance = s.instance ?: name
    try {
        // never "Reading…" forever: give up after 40 seconds and say so
        val a = try { withTimeout(40.seconds) { withContext(io) { c.allowance(clock()) } } }
                catch (_: TimeoutCancellationException) { throw StoreError.Failed(tr("%@ didn't answer within 40 seconds.", label)) }
        if (a != null) allowances[name] = a
        else if (c.provider == CloudProvider.lightsail) allowanceErrors[name] = tr("Lightsail didn't report a data allowance for the instance %@.", instance)
        else allowanceErrors[name] = tr("%@ didn't report a data allowance for this server.", label)
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        allowanceErrors[name] = said(e)
    }
}

/**
 * Stops or starts the server at its provider; starting waits until it's running, then reconnects the live view.
 * Stopping closes the server's VPN ports in the provider's firewall where the app may (SSH stays open) and starting
 * opens them again. Returns what happened in the firewall, as sentences; throws when the server isn't running in the end.
 */
suspend fun Store.power(name: String, start: Boolean): List<String> = withContext(main) {
    val c = cloud(name) ?: return@withContext emptyList()
    val label = c.provider.label
    val notes = mutableListOf<String>()
    if (start) {
        withContext(io) { c.start() }
        instances[name] = CloudInstance("pending", null, instances[name]?.staticIP ?: false)
        notes += reopenPorts(name, c)
        var running = false
        for (i in 0 until 40) {
            if (running) break
            delay(5.seconds)
            running = refreshInstance(name)?.isRunning ?: false
        }
        if (!running) {
            live[name]?.restart()
            val why = tr("%@ isn't running 3 minutes after the start. Look at it in the %@ console.", name, label)
            throw StoreError.Failed((listOf(why) + notes).joinToString(" "))
        }
        delay(20.seconds)        // the VPNs and SSH need a moment
        live[name]?.restart()
    } else {
        val plan = portsToClose(name, c, notes)
        withContext(io) { c.stop() }
        notes += closePorts(plan, name, c)
        instances[name] = CloudInstance("stopping", null, instances[name]?.staticIP ?: false)
        live[name]?.stop()
        disconnect(name)
        stopPolls.remove(name)?.cancel()
        stopPolls[name] = scope.launch {
            for (i in 0 until 24) {
                delay(5.seconds)
                if (refreshInstance(name)?.state == "stopped") break
            }
        }
    }
    notes
}

// the provider's firewall

private val ruleList = ListSerializer(PortRule.serializer())
private fun closedKey(name: String) = "closedPorts.$name"

/** The rules the last stop closed (on this device), to open again on start. */
internal fun Store.closedRules(name: String): List<PortRule> = prefs.get(closedKey(name), ruleList) ?: emptyList()

internal fun Store.saveClosed(rules: List<PortRule>, name: String) =
    prefs.put(closedKey(name), ruleList, rules.ifEmpty { null })

/** The server's VPN ports (not SSH's): live, else the last ones it reported to this device. */
private fun Store.vpnPorts(name: String): List<ServerPort> {
    val p = live[name]?.ports ?: emptyList()
    return (p.ifEmpty { ServerLive.cachedPorts(prefs, name) }).filter { it.vpn != "ssh" && it.vpn != "ssh2" }
}

/** "The Hetzner firewall web also guards a and b. This app leaves it as it is; VPN Sync on the Mac asks first." */
fun sharedFirewallNote(p: CloudProvider, f: CloudFirewall): String =
    tr("The %@ firewall %@ also guards %@. This app leaves it as it is; VPN Sync on the Mac asks first.", p.label, f.name, f.others.joinToString(listSep))

/**
 * "The Vultr firewall web lets UDP 51820 in from 203.0.113.4/32 only. This app leaves it as it is." (a rule for exactly
 * that port that the owner narrowed: not widened, nor another put next to it)
 */
fun narrowedNote(p: CloudProvider, f: CloudFirewall, port: ServerPort): String {
    val what = "${port.proto.uppercase()} ${port.port}"
    val src = f.rules.firstOrNull { FirewallPlan.narrowed(it, port) }?.let { FirewallPlan.sources(it) }
    return if (src != null) tr("The %@ firewall %@ lets %@ in from %@ only. This app leaves it as it is.", p.label, f.name, what, src)
    else tr("The %@ firewall %@ lets %@ in from some sources only. This app leaves it as it is.", p.label, f.name, what)
}

/** A firewall that guards other servers too and has a rule VPN Sync added for exactly this port. */
fun sharedRule(p: ServerPort, provider: CloudProvider, fws: List<CloudFirewall>): CloudFirewall? {
    if (provider != CloudProvider.hetzner && provider != CloudProvider.vultr) return null
    return fws.firstOrNull { f -> f.others.isNotEmpty() && f.rules.any { it.isExactly(p) && it.ours == true } }
}

private data class Planned(val firewall: CloudFirewall, val rule: PortRule)

/**
 * The firewall rules for exactly one VPN port each (and the firewall they are in) that may be taken away; rules wider
 * than that, and firewalls the app may not change, are left alone.
 */
private suspend fun Store.portsToClose(name: String, c: CloudServer, notes: MutableList<String>): List<Planned> {
    if (c.provider == CloudProvider.digitalocean) {
        notes += tr("The DigitalOcean firewall is left as it is: this app can't tell which of its rules VPN Sync added.")
        return emptyList()
    }
    val ports = vpnPorts(name)
    if (ports.isEmpty()) return emptyList()
    return try {
        val fws = withContext(io) { c.firewalls() }
        val plan = mutableListOf<Planned>()
        val shared = mutableListOf<CloudFirewall>()
        for (p in ports) {
            val mine = FirewallPlan.closable(p, c.provider, fws)
            for (m in mine) if (plan.none { it.firewall.id == m.firewall.id && it.rule == m.rule }) plan += Planned(m.firewall, m.rule)
            if (mine.isEmpty()) sharedRule(p, c.provider, fws)?.let { f -> if (shared.none { it.id == f.id }) shared += f }
        }
        for (f in shared) notes += sharedFirewallNote(c.provider, f)
        plan
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        notes += tr("The %@ firewall is left as it is: %@", c.provider.label, said(e))
        emptyList()
    }
}

private suspend fun Store.closePorts(plan: List<Planned>, name: String, c: CloudServer): List<String> {
    if (plan.isEmpty()) return emptyList()
    val label = c.provider.label
    // remembered first (with its firewall): a rule closed but not remembered would stay closed after a start
    val rules = plan.map { it.rule.copy(firewall = it.firewall.id) }
    val saved = closedRules(name)
    saveClosed(saved + rules.filter { it !in saved }, name)
    val closed = mutableListOf<String>()
    val failed = mutableListOf<String>()
    for ((f, r) in plan) {
        try { withContext(io) { c.close(r, f) }; closed += r.label }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { failed += r.label }
    }
    val notes = mutableListOf<String>()
    if (closed.isNotEmpty()) notes += tr("Its VPN ports are closed in the %@ firewall until it starts again: %@. SSH stays open.", label, closed.joinToString(listSep))
    if (failed.isNotEmpty()) {
        notes += if (c.provider == CloudProvider.lightsail)
            tr("Couldn't close %@ in the Lightsail firewall. Check the key's policy (VPN Sync on the Mac: Settings → Cloud).", failed.joinToString(listSep))
        else tr("Couldn't close %@ in the %@ firewall. Check the token's permissions (VPN Sync on the Mac: Settings → Cloud).", failed.joinToString(listSep), label)
    }
    return notes
}

private data class Opening(val firewall: CloudFirewall, val rule: PortRule, val note: String)

/**
 * Opens what the last stop closed; stopped elsewhere (the Mac, the provider's console), it opens the ports the server
 * last reported instead.
 */
private suspend fun Store.reopenPorts(name: String, c: CloudServer): List<String> {
    val label = c.provider.label
    val saved = closedRules(name)
    val help = if (c.provider == CloudProvider.lightsail)
        tr("Open them on the instance's Networking tab, or check the key's policy (VPN Sync on the Mac: Settings → Cloud).")
    else tr("Open them in the firewall at %@, or check the token's permissions (VPN Sync on the Mac: Settings → Cloud).", label)
    val fws = try { withContext(io) { c.firewalls() } } catch (e: CancellationException) { throw e } catch (_: Exception) {
        return if (saved.isEmpty()) emptyList()
        else listOf(tr("Couldn't open %@ in the %@ firewall.", saved.joinToString(listSep) { it.label }, label) + " " + help)
    }
    val ports = vpnPorts(name)
    // what to open, and in which firewall
    val want = mutableListOf<Opening>()
    val shared = mutableListOf<CloudFirewall>()
    val narrowed = mutableListOf<Pair<CloudFirewall, ServerPort>>()
    fun plan(p: ServerPort) {
        when (val o = FirewallPlan.opening(p, fws)) {
            is FirewallPlan.Opening.Into -> want += Opening(o.firewall, FirewallPlan.newRule(p, c.provider, fws, o.firewall), FirewallPlan.note(p.vpn))
            is FirewallPlan.Opening.Shared -> if (shared.none { it.id == o.firewall.id }) shared += o.firewall
            is FirewallPlan.Opening.Restricted -> narrowed += Pair(o.firewall, p)
            FirewallPlan.Opening.Allowed, FirewallPlan.Opening.NoFirewall -> {}
        }
    }
    if (saved.isEmpty()) {
        for (p in ports) plan(p)
    } else {
        // each rule the stop took away, as it was (its own sources): what of it isn't there yet
        for (r in saved) {
            val need = FirewallPlan.missing(r, fws) ?: continue
            val vpn = ports.firstOrNull { r.covers(it) }
            // the same firewall, when it is still there and still guards only this server (Lightsail's one always is)
            val same = fws.firstOrNull { (it.id == r.firewall || (r.firewall == null && c.provider == CloudProvider.lightsail)) && it.others.isEmpty() }
            if (same != null) want += Opening(same, need, FirewallPlan.note(vpn?.vpn ?: ""))
            else if (vpn != null) plan(vpn)
            else fws.firstOrNull { it.others.isEmpty() }?.let { want += Opening(it, need, FirewallPlan.note("")) }
        }
    }
    val opened = mutableListOf<String>()
    val left = mutableListOf<PortRule>()
    for ((f, r, note) in want) {
        try { withContext(io) { c.open(r, f, note) }; opened += r.label }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { left += r }
    }
    if (saved.isNotEmpty()) {
        // a saved rule is forgotten once what it describes is back, as the firewall says after the opening (a half
        // that couldn't be opened, or one left alone, is tried again at the next start)
        var after: List<CloudFirewall>? = fws
        if (want.isNotEmpty()) after = try { withContext(io) { c.firewalls() } } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
        val still = if (after != null) saved.filter { FirewallPlan.missing(it, after) != null }
        else saved.filter { r -> left.any { it.fromPort == r.fromPort && it.toPort == r.toPort && it.protocol == r.protocol } }
        saveClosed(still, name)
    }
    val notes = mutableListOf<String>()
    if (opened.isNotEmpty()) notes += tr("Its VPN ports are open again in the %@ firewall: %@.", label, opened.joinToString(listSep))
    if (left.isNotEmpty()) notes += tr("Couldn't open %@ in the %@ firewall.", left.joinToString(listSep) { it.label }, label) + " " + help
    for (f in shared) notes += sharedFirewallNote(c.provider, f)
    for ((f, p) in narrowed) notes += narrowedNote(c.provider, f, p)
    return notes
}

/**
 * Opens or closes the second SSH port in the provider's firewall, like the VPN ports (ServerExtras.swift). Returns what
 * happened, or null when there was nothing to do.
 */
suspend fun Store.sshFirewall(name: String, port: Int, open: Boolean): String? = withContext(main) {
    if (demo || server(name) == null) return@withContext null
    val manual = tr("Open TCP %@ in the server's cloud firewall too, if it has one.", port.toString())
    val c = cloud(name) ?: return@withContext if (open) manual else null
    val label = c.provider.label
    val p = ServerPort("ssh2", "tcp", port)
    try {
        val fws = withContext(io) { c.firewalls() }
        if (open) {
            when (val o = FirewallPlan.opening(p, fws)) {
                FirewallPlan.Opening.Allowed, FirewallPlan.Opening.NoFirewall -> return@withContext null
                is FirewallPlan.Opening.Shared -> return@withContext sharedFirewallNote(c.provider, o.firewall)
                is FirewallPlan.Opening.Restricted -> return@withContext narrowedNote(c.provider, o.firewall, p)
                is FirewallPlan.Opening.Into -> {
                    withContext(io) { c.open(FirewallPlan.newRule(p, c.provider, fws, o.firewall), o.firewall, FirewallPlan.note(p.vpn)) }
                    return@withContext tr("TCP %@ is open in the %@ firewall.", port.toString(), label)
                }
            }
        }
        if (c.provider == CloudProvider.digitalocean) {
            return@withContext tr("The DigitalOcean firewall is left as it is: close TCP %@ in it yourself if you want to.", port.toString())
        }
        val mine = FirewallPlan.closable(p, c.provider, fws)
        if (mine.isEmpty()) return@withContext sharedRule(p, c.provider, fws)?.let { sharedFirewallNote(c.provider, it) }
        for (m in mine) withContext(io) { c.close(m.rule, m.firewall) }
        tr("TCP %@ is closed in the %@ firewall.", port.toString(), label)
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        if (open) tr("Couldn't open TCP %@ in the %@ firewall: %@", port.toString(), label, said(e))
        else tr("Couldn't close TCP %@ in the %@ firewall: %@", port.toString(), label, said(e))
    }
}
