package local.vpnsync.model

import java.time.Instant
import java.time.LocalDate
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import local.vpnsync.tr

// What a server's live stream (vpn-status) describes: connections per VPN, speeds, services,
// connect/disconnect events and traffic over time.

/** `port` is the device's own (source) port, as the server sees it; null from older server tools. */
data class OVPNConn(val realIP: String, val vpnIP: String, val rx: Long, val tx: Long, val since: Instant, val port: Int? = null)
data class WGPeer(val endpoint: String?, val vpnIP: String, val rx: Long, val tx: Long, val handshake: Instant?, val port: Int? = null)

/**
 * A port (or port range, for Hysteria2 port hopping) the server listens on (PORT / PORTRANGE lines).
 * vpn: openvpn, wireguard, reality, an add-on or ssh.
 */
data class ServerPort(
    val vpn: String,
    val proto: String,      // tcp or udp
    val port: Int,
    val toPort: Int? = null,
) {
    val endPort: Int get() = toPort ?: port
    val isRange: Boolean get() = endPort != port
    val portText: String get() = if (isRange) "$port-$endPort" else "$port"
    /**
     * Home's way in and the other server's: they never answer a stranger, so they aren't probed. Nor is Pocket ID's TCP 80:
     * something listens there only while its certificate is checked. The firewalls still need it open.
     */
    val silent: Boolean get() = vpn == "home" || vpn == "relay" || (vpn == "pocketid" && proto == "tcp" && port == 80)

    companion object {
        /** Parses PORT and PORTRANGE TSV lines (as printed by vpn-status / vpn-probe-info). */
        fun parse(text: String): List<ServerPort> = text.split("\n").filter { it.isNotEmpty() }.mapNotNull { l ->
            val x = l.split("\t").filter { it.isNotEmpty() }
            if (x.size >= 4 && x[0] == "PORT") {
                x[3].toIntOrNull()?.let { return@mapNotNull ServerPort(x[1], x[2], it) }
            }
            if (x.size >= 5 && x[0] == "PORTRANGE") {
                val a = x[3].toIntOrNull()
                val b = x[4].toIntOrNull()
                if (a != null && b != null && a <= b) return@mapNotNull ServerPort(x[1], x[2], a, if (b > a) b else null)
            }
            null
        }
    }
}

/** "TCP 443", "UDP 500, 4500", "UDP 8444, 20000-50000", or null when the server didn't say. */
fun List<ServerPort>.text(vpn: String): String? {
    val mine = filter { it.vpn == vpn }
    if (mine.isEmpty()) return null
    return mine.groupBy { it.proto }.toSortedMap()
        .map { (proto, ports) -> proto.uppercase() + " " + ports.joinToString(", ") { it.portText } }
        .joinToString(clauseSep)
}

/** An add-on on a server (vpn-addon): an extra VPN (Hysteria2, TUIC…) or a service (fail2ban…). */
data class AddonInfo(val id: String, val kind: String /* vpn or service */, val name: String) {
    val isVPN: Boolean get() = kind == "vpn"
}

/** Add-on names as servers report them, so an add-on's ports and links read "Hysteria2", not "hysteria2". */
object AddonNames {
    private val names = ConcurrentHashMap<String, String>(mapOf(
        "hysteria2" to "Hysteria2", "shadowsocks" to "Shadowsocks 2022", "tuic" to "TUIC v5", "amneziawg" to "AmneziaWG",
        "reality-xhttp" to "Reality XHTTP"))
    fun set(id: String, name: String) { names[id] = name }
    fun get(id: String): String? = names[id]
}

/** The server's CPU, memory and disk (HEALTH lines). */
data class ServerHealth(
    val cpu: Int,
    val memUsed: Long, val memTotal: Long,
    val diskUsed: Long, val diskTotal: Long,
    val load: Double,
) {
    val memFraction: Double get() = if (memTotal > 0) memUsed.toDouble() / memTotal else 0.0
    val diskFraction: Double get() = if (diskTotal > 0) diskUsed.toDouble() / diskTotal else 0.0
    /** What's running low, if anything: memory or disk past 90%. */
    val warnings: List<String> get() {
        val w = mutableListOf<String>()
        if (memFraction >= 0.9) w.add(tr("memory is %lld%% used", (memFraction * 100).toInt()))
        if (diskFraction >= 0.9) w.add(tr("the disk is %lld%% full", (diskFraction * 100).toInt()))
        return w
    }
}

/** The name people know a PORT line's vpn by. */
fun portLabel(vpn: String): String = when (vpn) {
    "openvpn" -> "OpenVPN"
    "wireguard" -> "WireGuard"
    "reality" -> "Reality"
    "ssh" -> "SSH"
    "ssh2" -> tr("SSH's second port")
    "home" -> tr("Reach Home")
    "relay" -> tr("Two Servers in a Row")
    else -> AddonNames.get(vpn) ?: vpn
}

/** "203.0.113.5:51234", "[2001:db8::5]:51234", or the address alone without a port. */
fun addressWithPort(ip: String, port: Int?): String {
    if (port == null) return ip
    return if (ip.contains(":")) "[$ip]:$port" else "$ip:$port"
}

/** The 8th field of an OVPN / WG line: the device's port, or null ("-" or older tools). */
fun portField(f: List<String>): Int? = if (f.size > 7) f[7].toIntOrNull() else null

/** Bytes per second as seen from the device: down = server→device, up = device→server. */
data class Rate(val down: Double, val up: Double)
/** state: active, inactive, failed, missing… */
data class ServiceState(val state: String, val since: Instant?)
data class LiveEvent(
    val time: Instant,
    val device: String,
    val vpn: String,        // "OpenVPN" / "WireGuard"
    val connected: Boolean,
    val ip: String,
) {
    val id: String = UUID.randomUUID().toString()
}

/** A service action waiting for confirmation. vpn: "openvpn", "wireguard", "reality", an add-on, "all" or "reboot". */
data class ServiceAction(
    val server: String,
    val vpn: String,
    val action: String,     // start, stop, restart, reboot
) {
    val id: String get() = "$server/$vpn/$action"
    val vpnLabel: String get() = when (vpn) {
        "all", "reboot" -> tr("all VPNs")
        else -> portLabel(vpn)          // an add-on by its name
    }
}

/**
 * A WireGuard peer counts as connected while its last handshake is this recent
 * (clients send keepalives, so connected peers re-handshake every 2 minutes).
 */
const val wgOnlineWindow: Double = 180.0
const val watchInterval = 3

data class TrafficPoint(
    val time: Instant,
    val down: Double,      // bytes/s, all devices
    val up: Double,
    val online: Int = 0,   // devices connected at that moment
) {
    val id: Instant get() = time
}

/** One CPU/memory/load reading over time (buffered from HEALTH lines in the live stream). */
data class HealthPoint(
    val time: Instant,
    val cpu: Int,
    val memFraction: Double,
    val load: Double,
) {
    val id: Instant get() = time
}

/** Raw kernel TCP counters from /proc/net/snmp (NETQ lines in vpn-status). */
data class NetCounters(
    val outSegs: Long,
    val retransSegs: Long,
    val currEstab: Int,
)

/** Live link quality sample computed between two NETQ snapshots. */
data class LinkQualityPoint(
    val time: Instant,
    val retransmitPct: Double,   // 0...100
    val currEstab: Int,
) {
    val id: Instant get() = time

    companion object {
        /** Computes TCP retransmission % from two consecutive kernel counter readings. */
        fun between(prev: NetCounters, cur: NetCounters, time: Instant): LinkQualityPoint? {
            val dOut = cur.outSegs - prev.outSegs
            val dRet = cur.retransSegs - prev.retransSegs
            if (dOut < 0 || dRet < 0) return null
            val pct = if (dOut > 0) minOf(100.0, maxOf(0.0, dRet.toDouble() / dOut.toDouble() * 100)) else 0.0
            return LinkQualityPoint(time, pct, cur.currEstab)
        }
    }
}

/** Today's VPN traffic for one clock hour (0...23), from HOUR lines in vpn-usage. */
data class HourTraffic(
    val hour: Int,          // 0...23
    val down: Long,
    val up: Long,
) {
    val id: Int get() = hour
    val total: Long get() = down + up
    val label: String get() = "%02d:00".format(Locale.ROOT, hour)
}

/** Server traffic for one day (vnstat; in = received, out = sent). */
data class DayTraffic(
    val day: String,       // yyyy-mm-dd
    val rx: Long,
    val tx: Long,
) {
    val id: String get() = day
    val total: Long get() = rx + tx
    val date: Instant get() {
        // by way of noon: where summer time starts at midnight, that day has no 00:00
        val p = Regex("""(\d{1,4})-(\d{1,2})-(\d{1,2})""").matchEntire(day) ?: return Instant.now()
        val d = try {
            LocalDate.of(p.groupValues[1].toInt(), p.groupValues[2].toInt(), p.groupValues[3].toInt())
        } catch (e: Exception) { return Instant.now() }
        return d.atTime(12, 0).atZone(zone()).toLocalDate().atStartOfDay(zone()).toInstant()
    }
}

data class ServerTotals(
    val iface: String,
    val todayRx: Long, val todayTx: Long, val monthRx: Long, val monthTx: Long,
)

/**
 * An add-on's name and description in the app's language. The server's own words (English) are for
 * add-ons this app doesn't know: newer ones, and your own scripts.
 */
object AddonText {
    fun name(id: String, given: String): String = when (id) {
        "auto-updates" -> tr("Security updates")
        "swap" -> tr("Swap file")
        else -> given
    }
    fun about(id: String, given: String): String = when (id) {
        "amneziawg" -> tr("WireGuard that's harder to recognise and block. A profile and QR code per device for the AmneziaWG app. Ubuntu only; needs 900 MB of memory.")
        "adguard" -> tr("Blocks ads, trackers and malware for every device on the VPN, with no profile changes. Its panel opens only through the VPN.")
        "auto-updates" -> tr("Installs security updates every day on its own. The server isn't rebooted; VPN Sync's Reboot does that when you choose.")
        "bbr" -> tr("A faster TCP congestion control for long, lossy links: helps OpenVPN over TCP and Reality. Takes effect at once.")
        "fail2ban" -> tr("Bans addresses that keep failing SSH logins for 10 minutes. VPN Sync's own connections use keys and aren't affected.")
        "hysteria2" -> tr("QUIC with obfuscation, fast on long or lossy connections. A link per device for Shadowrocket, Streisand, V2Box or Hiddify.")
        "netdata" -> tr("Detailed live charts of CPU, memory, disk, network and services. The dashboard opens only through the VPN. Uses 100-200 MB of memory.")
        "pocketid" -> tr("Sign in to your own apps with a passkey instead of a password (OpenID Connect). Needs dynamic DNS, and TCP 80 for its certificate. Uses about 70 MB of memory.")
        "shadowsocks" -> tr("Light and widely supported; the 2022 edition resists replay and probing. A link per device for Shadowrocket, Streisand, V2Box or Outline-style apps.")
        "swap" -> tr("1 GB of disk that stands in for memory, so a server with 512 MB or 1 GB gets through its own updates. Not needed with 2 GB or more.")
        "tuic" -> tr("QUIC with BBR congestion control, low latency. A link per device for Shadowrocket, Streisand, V2Box or Hiddify.")
        else -> given
    }

    private val signInNote = Regex("""Open the sign-in link and add a passkey within 10 minutes\. It signs you in as (.+?), works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown\.""")
    private val ddnsOffNote = Regex("""Dynamic DNS is off\. Pocket ID and its passkeys work only while (\S+) still leads to this server: turn dynamic DNS on again with that name\.""")
    private val movesNote = Regex("""Pocket ID moves to (\S+) once there is a certificate for it\. The passkeys made for (\S+) stop working then\.""")

    /** A NOTE= line of vpn-addon info. The names in it (the admin, the addresses) are the server's. */
    fun note(given: String): String {
        when (given) {
            "Open the panel while connected to this server's VPN." -> return tr("Open the panel while connected to this server's VPN.")
            "Open the dashboard while connected to this server's VPN." -> return tr("Open the dashboard while connected to this server's VPN.")
            "Pocket ID isn't running." -> return tr("Pocket ID isn't running.")
        }
        signInNote.matchEntire(given)?.let {
            return tr("Open the sign-in link and add a passkey within 10 minutes. It signs you in as %@, works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown.", it.groupValues[1])
        }
        ddnsOffNote.matchEntire(given)?.let {
            return tr("Dynamic DNS is off. Pocket ID and its passkeys work only while %@ still leads to this server: turn dynamic DNS on again with that name.", it.groupValues[1])
        }
        movesNote.matchEntire(given)?.let {
            return tr("Pocket ID moves to %@ once there is a certificate for it. The passkeys made for %@ stop working then.", it.groupValues[1], it.groupValues[2])
        }
        return given
    }
}

/**
 * What vpn-addon info says about a service with a panel (Pocket ID, AdGuard Home, Netdata). The sign-in link and the
 * password are secrets: asked for when they're shown, and kept nowhere.
 */
data class ServiceInfo(
    val panel: String? = null,
    /** Pocket ID's one-time link, which signs its admin in; only while the admin has no passkey. */
    val signIn: String? = null,
    val user: String? = null,
    val password: String? = null,
    val note: String? = null,
) {
    // (never in a log or a crash report by way of this)
    override fun toString(): String = "ServiceInfo(panel=$panel)"

    /** The name in the panel's address: Pocket ID's is the one its passkeys belong to. */
    val panelName: String? get() = panel?.let { runCatching { java.net.URI(it).host }.getOrNull() }

    companion object {
        /** The add-ons that have something to show. */
        val shown = setOf("adguard", "netdata", "pocketid")

        fun parse(out: String): ServiceInfo {
            var i = ServiceInfo()
            for (line in out.split("\n")) {
                val eq = line.indexOf('=')
                if (eq < 0) continue
                val value = line.substring(eq + 1).trim()
                if (value.isEmpty()) continue
                i = when (line.substring(0, eq)) {
                    "PANEL" -> if (value.startsWith("https://") || value.startsWith("http://")) i.copy(panel = value) else i
                    "SIGNIN" -> if (value.startsWith("https://")) i.copy(signIn = value) else i
                    "USER" -> i.copy(user = value)
                    "PASSWORD" -> i.copy(password = value)
                    "NOTE" -> i.copy(note = AddonText.note(value))
                    else -> i
                }
            }
            return i
        }
    }
}
