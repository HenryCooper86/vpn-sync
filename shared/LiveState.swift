// Shared by the Mac and iPhone apps (Foundation only).
// What a server's snapshots (Snapshot.swift) add up to: who is connected on which VPN and how fast,
// and who connected or disconnected since the one before. No clock and no I/O of its own.
import Foundation

struct LiveState {
    private(set) var services: [String: ServiceState] = [:]
    private(set) var ovpn: [String: OVPNConn] = [:]
    private(set) var wg: [String: WGPeer] = [:]
    private(set) var rates: [String: Rate] = [:]
    /// The server's clock at the last snapshot
    private(set) var lastSnapshot: Date?

    private var first = true
    private var ovpnOverride: [String: (connected: Bool, time: Date, ip: String)] = [:]
    private var prevOVPNFileTime = 0
    private var prevCounters: [String: (rx: Int64, tx: Int64, time: Int)] = [:]
    /// OpenVPN's speeds, kept between status-file rewrites apart from WireGuard's (a device can be on both).
    private var ovpnRates: [String: Rate] = [:]

    func wgOnline(_ n: String) -> Bool {
        guard let hs = wg[n]?.handshake else { return false }
        return (lastSnapshot ?? Date()).timeIntervalSince(hs) < wgOnlineWindow
    }
    /// Everyone connected now, on any VPN.
    var onlineNames: Set<String> { Set(ovpn.keys).union(wg.keys.filter { wgOnline($0) }) }
    func isOnline(_ n: String) -> Bool { ovpn[n] != nil || wgOnline(n) }

    /// After a pause: the next snapshot is no change from the last one (no connects, no speeds from
    /// comparing them). What's shown stays until then, and what OpenVPN's log said lasts until its
    /// status file is newer, as always.
    mutating func newBaseline() {
        first = true
        prevCounters = [:]; ovpnRates = [:]; prevOVPNFileTime = 0
    }

    /// Takes a snapshot in; returns the connects and disconnects it shows, in order.
    mutating func apply(_ s: ServerSnapshot) -> [LiveEvent] {
        let now = s.time
        var events: [LiveEvent] = []
        services = s.services

        // OpenVPN: the status file is up to a minute old; its log events are instant, so newer ones win
        for e in s.ovpnEvents {
            if let o = ovpnOverride[e.name], o.connected == e.connected, abs(o.time.timeIntervalSince(e.time)) < 5 { continue }  // logged twice
            ovpnOverride[e.name] = (e.connected, e.time, e.ip)
            events.append(LiveEvent(time: e.time, device: e.name, vpn: "OpenVPN", connected: e.connected, ip: e.ip))
        }
        var o = s.ovpn
        let fileTime = Date(timeIntervalSince1970: TimeInterval(s.ovpnFileTime))
        for (n, v) in ovpnOverride where v.time >= fileTime {
            if v.connected { if o[n] == nil { o[n] = OVPNConn(realIP: v.ip, vpnIP: "", rx: 0, tx: 0, since: v.time) } }
            else { o[n] = nil }
        }

        // WireGuard (handshake age): connects and disconnects by comparison
        let wasWG = Set(wg.keys.filter { wgOnline($0) })
        lastSnapshot = now          // after wasWG: wgOnline compares with it
        wg = s.wg
        let isWG = Set(wg.keys.filter { wgOnline($0) })
        if !first {
            for n in isWG.subtracting(wasWG).sorted() { events.append(LiveEvent(time: now, device: n, vpn: "WireGuard", connected: true, ip: wg[n]?.endpoint ?? "-")) }
            for n in wasWG.subtracting(isWG).sorted() { events.append(LiveEvent(time: now, device: n, vpn: "WireGuard", connected: false, ip: wg[n]?.endpoint ?? "-")) }
        }
        ovpn = o
        first = false

        // speeds: WireGuard counters are live; OpenVPN's move when its file is rewritten
        var r: [String: Rate] = [:]
        for (n, w) in s.wg where isWG.contains(n) { r[n] = rate("wg:\(n)", rx: w.rx, tx: w.tx, time: Int(now.timeIntervalSince1970)) }
        if s.ovpnFileTime != prevOVPNFileTime {
            ovpnRates = [:]
            for (n, c) in s.ovpn { ovpnRates[n] = rate("ovpn:\(n)", rx: c.rx, tx: c.tx, time: s.ovpnFileTime) }
            prevOVPNFileTime = s.ovpnFileTime
        }
        for (n, x) in ovpnRates where o[n] != nil { r[n] = Rate(down: (r[n]?.down ?? 0) + x.down, up: (r[n]?.up ?? 0) + x.up) }
        rates = r
        return events
    }

    /// The speed since this counter was last seen, as the device sees it; nil the first time and
    /// when it started over.
    private mutating func rate(_ key: String, rx: Int64, tx: Int64, time: Int) -> Rate? {
        defer { prevCounters[key] = (rx, tx, time) }
        guard let p = prevCounters[key], time > p.time, rx >= p.rx, tx >= p.tx else { return nil }
        let dt = Double(time - p.time)
        return Rate(down: Double(tx - p.tx) / dt, up: Double(rx - p.rx) / dt)
    }
}
