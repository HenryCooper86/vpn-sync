package local.vpnsync.model

import java.time.Instant

// Reads the vpn-status stream (see server/bin/vpn-status) into one value per snapshot.

/** An OpenVPN connect or disconnect from its log. */
data class OvpnEvent(val time: Instant, val name: String, val connected: Boolean, val ip: String)
/** What an OpenVPN client reported about itself (DEVINFO). */
data class DevInfo(val platform: String, val app: String)

/**
 * Everything one snapshot (up to its END line) said. Lines that only come every few snapshots
 * (TOTALS, DAY, DEVINFO, the usage report) are null / empty when absent.
 */
data class ServerSnapshot(
    var time: Instant = Instant.now(),
    var services: Map<String, ServiceState> = emptyMap(),
    var ovpn: Map<String, OVPNConn> = emptyMap(),
    var ovpnFileTime: Long = 0,                   // when OpenVPN last wrote its status file
    var wg: Map<String, WGPeer> = emptyMap(),
    /** What the server listens on (empty in snapshots without PORT lines) */
    var ports: List<ServerPort> = emptyList(),
    /** OpenVPN connects/disconnects from its log (instant, unlike the status file) */
    var ovpnEvents: List<OvpnEvent> = emptyList(),
    var totals: ServerTotals? = null,
    var days: List<DayTraffic> = emptyList(),
    var devInfo: Map<String, DevInfo> = emptyMap(),
    var usage: UsageState? = null,
    /** Add-ons (vpn-addon): extra VPNs and services, by id */
    var addons: List<AddonInfo> = emptyList(),
    var health: ServerHealth? = null,
    var netCounters: NetCounters? = null,
    var upkeep: ServerUpkeep? = null,
)

/** Feed it lines; it returns a snapshot at each END. */
class SnapshotParser {
    private var cur = ServerSnapshot()
    private var usage: UsageState? = null

    fun feed(line: String): ServerSnapshot? {
        val f = line.split("\t")
        fun i(k: Int): Long = f.getOrNull(k)?.toLongOrNull() ?: 0
        fun i64(k: Int): Long = i(k)
        fun date(k: Int): Instant = instantOf(i(k))
        when (f.firstOrNull() ?: "") {
            "SNAPSHOT" -> {
                cur = ServerSnapshot(); usage = null
                if (i(1) > 0) cur.time = date(1)
            }
            "SERVICE" -> if (f.size >= 4) {
                cur.services = cur.services + (f[1] to ServiceState(f[2], if (i(3) > 0) date(3) else null))
            }
            "OVPNTIME" -> cur.ovpnFileTime = i(1)
            "OVPN" -> if (f.size >= 7) {
                cur.ovpn = cur.ovpn + (f[1] to OVPNConn(f[2], f[3], i64(4), i64(5), date(6), portField(f)))
            }
            "WG" -> if (f.size >= 7) {
                cur.wg = cur.wg + (f[1] to WGPeer(if (f[2] == "-") null else f[2], f[3], i64(4), i64(5),
                    if (i(6) > 0) date(6) else null, portField(f)))
            }
            "ADDON" -> if (f.size >= 4) {
                cur.addons = cur.addons + AddonInfo(f[1], f[2], f[3])
                AddonNames.set(f[1], f[3])
            }
            "HEALTH" -> if (f.size >= 7) {
                cur.health = ServerHealth(i(1).toInt(), i64(2), i64(3), i64(4), i64(5), swiftDouble(f[6]) ?: 0.0)
            }
            "NETQ" -> if (f.size >= 4) {
                cur.netCounters = NetCounters(i64(1), i64(2), i(3).toInt())
            }
            "UPKEEP" -> cur.upkeep = ServerUpkeep.live(f)
            "PORT" -> if (f.size >= 4) {
                f[3].toIntOrNull()?.let { cur.ports = cur.ports + ServerPort(f[1], f[2], it) }
            }
            "PORTRANGE" -> if (f.size >= 5) {
                val a = f[3].toIntOrNull()
                val b = f[4].toIntOrNull()
                if (a != null && b != null && a <= b) {
                    cur.ports = cur.ports + ServerPort(f[1], f[2], a, if (b > a) b else null)
                }
            }
            "EVENT" -> if (f.size >= 6) {
                cur.ovpnEvents = cur.ovpnEvents + OvpnEvent(if (i(1) > 0) date(1) else cur.time, f[3], f[4] == "connected", f[5])
            }
            "TOTALS" -> if (f.size >= 6) {
                cur.totals = ServerTotals(f[1], i64(2), i64(3), i64(4), i64(5))
            }
            "DAY" -> if (f.size >= 4) {
                cur.days = cur.days + DayTraffic(f[1], i64(2), i64(3))
            }
            "DEVINFO" -> if (f.size >= 4) {
                cur.devInfo = cur.devInfo + (f[1] to DevInfo(f[2], f[3]))
            }
            "USAGEAT" -> {
                val u = UsageState(); u.apply(f); usage = u
            }
            "USAGE", "LIMIT", "PAUSED", "EXPIRY", "PERSON", "PLIMIT", "PEXPIRY", "LABEL", "CAP", "HOURS", "UNCOUNTED", "HOUR", "PLACES", "PPLACES", "INUSE" -> {
                usage?.apply(f)
            }
            "END" -> {
                cur.usage = usage
                val done = cur
                cur = ServerSnapshot(); usage = null
                return done
            }
            else -> {}
        }
        return null
    }
}
