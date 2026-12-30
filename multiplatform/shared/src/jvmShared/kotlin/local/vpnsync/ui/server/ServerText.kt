// The words of a server's page that are worked out from its state (ServerView.swift's computed strings): the
// status line, what the port check found, what Check Profiles found, why Stop/Start needs a key, and what each
// confirmation says. Pure functions, so they can be tested without drawing anything.
package local.vpnsync.ui.server

import java.time.Instant
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.model.ServiceAction
import local.vpnsync.model.formatLocale
import local.vpnsync.model.joinNames
import local.vpnsync.model.portLabel
import local.vpnsync.model.sentences
import local.vpnsync.probe.PortProbe
import local.vpnsync.probe.ProbeReport
import local.vpnsync.probe.ProbeResult
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.awsKey
import local.vpnsync.store.provider
import local.vpnsync.store.providerLabel
import local.vpnsync.tr

internal fun clockWithSeconds(t: Instant): String =
    DateTimeFormatter.ofLocalizedTime(FormatStyle.MEDIUM).withLocale(formatLocale).format(t.atZone(java.time.ZoneId.systemDefault()))

internal fun statusText(live: ServerLive): String = when (val l = live.link) {
    ServerLive.Link.Off -> tr("Not connected")
    ServerLive.Link.Connecting -> tr("Connecting…")
    ServerLive.Link.Live -> live.lastSnapshot?.let { tr("Updated %@", clockWithSeconds(it)) } ?: tr("Live")
    is ServerLive.Link.Retrying -> tr("%@ Retrying…", l.why)
}

internal fun serviceStateLabel(state: String): String = when (state) {
    "inactive" -> tr("stopped")
    "failed" -> tr("failed")
    "active" -> tr("running")
    "activating" -> tr("starting…")
    "deactivating" -> tr("stopping…")
    "unknown" -> tr("unknown")
    else -> state
}

/** "WireGuard UDP 51820" */
private fun probeName(p: PortProbe) = "${portLabel(p.vpn)} ${p.proto.uppercase()} ${p.port}"

/** The ports that stayed silent from this network, leaving out VPNs that aren't running. */
internal fun reachBlocked(live: ServerLive): List<PortProbe> =
    (live.reach?.silent ?: emptyList()).filter { !live.notRunning(it.vpn) }

/** "Checked from Wi-Fi: WireGuard doesn't answer…" */
internal fun reachText(live: ServerLive, name: String): String {
    if (live.reachThroughVpn) return tr("Disconnect to check for blocked ports. Now the check would go through the VPN.")
    val r: ProbeReport = live.reach
        ?: return if (live.reaching) tr("Checking each VPN from this network…") else tr("Check whether each VPN gets through from this network.")
    val blocked = reachBlocked(live)
    // ports with no check (or no key for it): nothing is known about them
    val unchecked = r.probes.filter { p -> p.result is ProbeResult.Failed && p.vpn != "ssh" && !live.notRunning(p.vpn) }
    if (blocked.isEmpty() && unchecked.isNotEmpty()) {
        val list = joinNames(unchecked.map(::probeName))
        if (r.probes.any { it.vpn != "ssh" && it.result.ok }) return tr("Every VPN that could be checked answers from %@. Not checked: %@.", r.network, list)
        if (r.anyAnswered || r.probes.all { it.result is ProbeResult.Failed }) return tr("Not checked from %@: %@.", r.network, list)
    }
    if (blocked.isEmpty()) {
        return if (r.anyAnswered) tr("Every running VPN answers from %@.", r.network)
        else tr("Nothing on %@ answers from %@. The server may be down, or its address blocked here.", name, r.network)
    }
    val names = joinNames(blocked.map(::probeName))
    // a VPN that has another port blocked is named with the port that works
    val partly = blocked.map { it.vpn }.toSet()
    val working = r.probes.filter { it.vpn != "ssh" && it.result.ok }.map { if (it.vpn in partly) probeName(it) else portLabel(it.vpn) }
    val ok = working.toSet().sorted()
    val head = tr("%@ doesn't answer from %@; this network may be blocking it.", names, r.network)
    if (ok.isEmpty()) return head
    val list = joinNames(ok)
    return sentences(head, if (ok.size == 1) tr("%@ gets through.", list) else tr("%@ get through.", list))
}

/** The dot after a port: green answered, orange stayed silent, grey not running or not checked; null: no probe. */
internal enum class Reach { Answers, Silent, Off, NotChecked }

internal fun reachOf(live: ServerLive, vpn: String): Reach? {
    val probes = live.reach?.probes?.filter { it.vpn == vpn } ?: emptyList()
    if (probes.isEmpty()) return null
    val ok = probes.all { it.result.ok }
    val off = vpn != "ssh" && live.notRunning(vpn)
    val silent = probes.any { it.result == ProbeResult.NoAnswer || it.result == ProbeResult.Refused }
    return when {
        ok -> Reach.Answers
        off -> Reach.Off
        silent -> Reach.Silent
        else -> Reach.NotChecked
    }
}

internal fun reachLabel(r: Reach): String = when (r) {
    Reach.Answers -> tr("answers from this network")
    Reach.Off -> tr("not running")
    Reach.Silent -> tr("no answer from this network")
    Reach.NotChecked -> tr("Not checked")
}

/** Why Stop/Start (and the allowance) needs the provider's key or token, and how to get it. */
internal fun powerHelpText(store: Store, name: String): String {
    if (store.demo) return tr("Not available with the made-up demo servers.")
    val s = store.server(name)
    val p = store.provider(name)
    if (p != null && p != CloudProvider.lightsail) {
        val steps = if (p.isKeyed) tr("On the Mac, open VPN Sync → Settings → Other Devices, tick Include the %@ key, click Export to Other Devices…, send the file to this device and open it with VPN Sync.", p.label)
            else tr("On the Mac, open VPN Sync → Settings → Other Devices, tick Include the %@ token, click Export to Other Devices…, send the file to this device and open it with VPN Sync.", p.label)
        return if (p.isKeyed) tr("This device doesn't have the %@ key yet. %@", p.label, steps)
            else tr("This device doesn't have the %@ token yet. %@", p.label, steps)
    }
    val steps = tr("On the Mac, open VPN Sync → Settings → Other Devices, tick Include the Lightsail key, click Export to Other Devices…, send the file to this device and open it with VPN Sync.")
    if (s?.region == null && store.awsKey == null) return tr("This device doesn't know %@'s Lightsail details or have the Lightsail key yet. %@", name, steps)
    if (s?.region == null) return tr("This device doesn't know %@'s Lightsail details yet (it was imported before they were included). %@", name, steps)
    return tr("This device doesn't have the Lightsail key yet. %@", steps)
}

internal fun powerHelpTitle(store: Store, name: String): String =
    if ((store.provider(name) ?: CloudProvider.lightsail) == CloudProvider.lightsail) tr("Stopping and starting needs the Lightsail key")
    else if (store.provider(name)?.isKeyed == true) tr("Stopping and starting needs the %@ key", store.providerLabel(name))
    else tr("Stopping and starting needs the %@ token", store.providerLabel(name))

internal fun confirmButtonTitle(a: ServiceAction): String {
    if (a.vpn == "instance") return tr("Stop Server")
    return when (a.action) {
        "reboot" -> tr("Reboot")
        "stop" -> tr("Stop")
        else -> tr("Restart")
    }
}

internal fun confirmTitle(a: ServiceAction, name: String): String = when {
    a.action == "reboot" -> tr("Reboot %@?", name)
    a.vpn == "instance" -> tr("Stop the server %@?", name)
    a.action == "stop" -> tr("Stop %@ on %@?", a.vpnLabel, name)
    else -> tr("Restart %@ on %@?", a.vpnLabel, name)
}

internal fun confirmMessage(a: ServiceAction, store: Store, name: String, live: ServerLive): String {
    if (a.vpn == "instance") {
        val p = store.provider(name) ?: CloudProvider.lightsail
        val label = p.label
        val down = if (p == CloudProvider.lightsail) tr("The Lightsail instance shuts down: every device is disconnected until you start it again.")
        else tr("The %@ server shuts down: every device is disconnected until you start it again.", label)
        if (p.keepsAddress) return down
        val keeps = store.instances[name]?.staticIP == true || live.lastCheck?.host != null
        return if (keeps) down
            else tr("The Lightsail instance shuts down: every device is disconnected until you start it again. Without a static IP it gets a new address when it starts; phones and TVs then need their WireGuard profiles again.")
    }
    return when (a.action) {
        "reboot" -> tr("Every device is disconnected for about a minute.")
        "stop" -> tr("Devices on it are disconnected and can't connect until you start it again.")
        else -> tr("Devices on it reconnect on their own.")
    }
}

internal fun updateMessage(live: ServerLive): String {
    val ip = live.lastCheck?.host ?: live.lastCheck?.ip ?: tr("its current IP")
    return tr("The server rewrites its profiles for %@. Every device then needs its new profile: open it here and share it, or scan its QR code.", ip)
}

internal fun staleText(c: ServerLive.CheckResult): String {
    c.host?.let { host ->           // dynamic DNS: what they should have is the name
        return if (c.staleFiles == 1) tr("1 profile file on the server doesn't have %@ yet.", host)
        else tr("%lld profile files on the server don't have %@ yet.", c.staleFiles, host)
    }
    val ip = c.ip ?: tr("on a new IP")
    return if (c.staleFiles == 1) tr("1 profile file on the server still uses an old address; the server is now %@.", ip)
    else tr("%lld profile files on the server still use an old address; the server is now %@.", c.staleFiles, ip)
}

internal fun ipv6Text(c: ServerLive.CheckResult, v6: String): String =
    c.host?.let { tr("Also reachable over IPv6 at %@: %@ leads to both addresses.", v6, it) }
        ?: tr("Also reachable over IPv6 at %@: OpenVPN profiles have it as a second address; WireGuard and the links stay on IPv4.", v6)

internal fun unchangedText(c: ServerLive.CheckResult): String {
    c.host?.let { host ->           // dynamic DNS
        val now = c.ip ?: tr("the server's address")
        return if (c.firstCheck) tr("Every profile uses %@, the server's name instead of its IP (now %@). From the next check on, devices added, removed or given new profiles are listed here.", host, now)
        else tr("Every profile uses %@, the server's name instead of its IP (now %@); no device was added, removed or given a new profile since your last check.", host, now)
    }
    val ip = c.ip ?: tr("the server's address")
    return if (c.firstCheck) tr("Every profile uses %@. From the next check on, devices added, removed or given new profiles are listed here.", ip)
    else tr("Every profile uses %@; no device was added, removed or given a new profile since your last check.", ip)
}
