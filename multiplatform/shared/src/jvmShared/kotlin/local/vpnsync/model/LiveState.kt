package local.vpnsync.model

import java.time.Instant

// What a server's snapshots (Snapshot.kt) add up to: who is connected on which VPN and how fast,
// and who connected or disconnected since the one before. No clock and no I/O of its own.

class LiveState {
    var services: Map<String, ServiceState> = emptyMap(); private set
    var ovpn: Map<String, OVPNConn> = emptyMap(); private set
    var wg: Map<String, WGPeer> = emptyMap(); private set
    var rates: Map<String, Rate> = emptyMap(); private set
    /** The server's clock at the last snapshot */
    var lastSnapshot: Instant? = null; private set

    private class Override(val connected: Boolean, val time: Instant, val ip: String)
    private class Counter(val rx: Long, val tx: Long, val time: Long)

    private var first = true
    private var ovpnOverride = mutableMapOf<String, Override>()
    private var prevOVPNFileTime = 0L
    private var prevCounters = mutableMapOf<String, Counter>()
    /** OpenVPN's speeds, kept between status-file rewrites apart from WireGuard's (a device can be on both). */
    private var ovpnRates = mutableMapOf<String, Rate>()

    /** A copy that goes on by itself (Swift's value semantics). */
    fun copy(): LiveState {
        val c = LiveState()
        c.services = services; c.ovpn = ovpn; c.wg = wg; c.rates = rates; c.lastSnapshot = lastSnapshot
        c.first = first; c.ovpnOverride = ovpnOverride.toMutableMap(); c.prevOVPNFileTime = prevOVPNFileTime
        c.prevCounters = prevCounters.toMutableMap(); c.ovpnRates = ovpnRates.toMutableMap()
        return c
    }

    fun wgOnline(n: String): Boolean {
        val hs = wg[n]?.handshake ?: return false
        return (lastSnapshot ?: Instant.now()).secondsSince(hs) < wgOnlineWindow
    }
    /** Everyone connected now, on any VPN. */
    val onlineNames: Set<String> get() = ovpn.keys.toSet() + wg.keys.filter { wgOnline(it) }
    fun isOnline(n: String): Boolean = ovpn[n] != null || wgOnline(n)

    /**
     * After a pause: the next snapshot is no change from the last one (no connects, no speeds from
     * comparing them). What's shown stays until then, and what OpenVPN's log said lasts until its
     * status file is newer, as always.
     */
    fun newBaseline() {
        first = true
        prevCounters = mutableMapOf(); ovpnRates = mutableMapOf(); prevOVPNFileTime = 0
    }

    /** Takes a snapshot in; returns the connects and disconnects it shows, in order. */
    fun apply(s: ServerSnapshot): List<LiveEvent> {
        val now = s.time
        val events = mutableListOf<LiveEvent>()
        services = s.services

        // OpenVPN: the status file is up to a minute old; its log events are instant, so newer ones win
        for (e in s.ovpnEvents) {
            val o = ovpnOverride[e.name]
            if (o != null && o.connected == e.connected && Math.abs(o.time.secondsSince(e.time)) < 5) continue  // logged twice
            ovpnOverride[e.name] = Override(e.connected, e.time, e.ip)
            events.add(LiveEvent(e.time, e.name, "OpenVPN", e.connected, e.ip))
        }
        val o = s.ovpn.toMutableMap()
        val fileTime = instantOf(s.ovpnFileTime)
        for ((n, v) in ovpnOverride) {
            if (v.time >= fileTime) {
                if (v.connected) { if (o[n] == null) o[n] = OVPNConn(v.ip, "", 0, 0, v.time) }
                else o.remove(n)
            }
        }

        // WireGuard (handshake age): connects and disconnects by comparison
        val wasWG = wg.keys.filter { wgOnline(it) }.toSet()
        lastSnapshot = now          // after wasWG: wgOnline compares with it
        wg = s.wg
        val isWG = wg.keys.filter { wgOnline(it) }.toSet()
        if (!first) {
            for (n in (isWG - wasWG).sorted()) events.add(LiveEvent(now, n, "WireGuard", true, wg[n]?.endpoint ?: "-"))
            for (n in (wasWG - isWG).sorted()) events.add(LiveEvent(now, n, "WireGuard", false, wg[n]?.endpoint ?: "-"))
        }
        ovpn = o
        first = false

        // speeds: WireGuard counters are live; OpenVPN's move when its file is rewritten
        val r = mutableMapOf<String, Rate>()
        for ((n, w) in s.wg) if (n in isWG) rate("wg:$n", w.rx, w.tx, now.epochSecond)?.let { r[n] = it }
        if (s.ovpnFileTime != prevOVPNFileTime) {
            ovpnRates = mutableMapOf()
            for ((n, c) in s.ovpn) rate("ovpn:$n", c.rx, c.tx, s.ovpnFileTime)?.let { ovpnRates[n] = it }
            prevOVPNFileTime = s.ovpnFileTime
        }
        for ((n, x) in ovpnRates) if (o[n] != null) r[n] = Rate((r[n]?.down ?: 0.0) + x.down, (r[n]?.up ?: 0.0) + x.up)
        rates = r
        return events
    }

    /**
     * The speed since this counter was last seen, as the device sees it; null the first time and
     * when it started over.
     */
    private fun rate(key: String, rx: Long, tx: Long, time: Long): Rate? {
        val p = prevCounters[key]
        prevCounters[key] = Counter(rx, tx, time)
        if (p == null || time <= p.time || rx < p.rx || tx < p.tx) return null
        val dt = (time - p.time).toDouble()
        return Rate((tx - p.tx).toDouble() / dt, (rx - p.rx).toDouble() / dt)
    }
}
