// One server, live: a `vpn-status --watch 3` stream over SSH while the app is open, turned
// into who's online on which VPN, speeds, services, usage and limits, and an activity log.
import SwiftUI
import os

/// The icons here; the rules are in shared/DeviceKinds.swift.
extension DeviceKind {
    var symbol: String {
        switch self {
        case .iphone, .androidPhone, .phone: return "iphone"
        case .ipad, .tablet: return "ipad"
        case .mac, .laptop: return "laptopcomputer"
        case .windows, .linux: return "desktopcomputer"
        case .tv, .androidTV, .appleTV: return "tv"
        case .unknown: return "questionmark.circle"
        }
    }
}

@MainActor
final class ServerLive: ObservableObject, Identifiable {
    enum Link: Equatable { case off, connecting, live, retrying(String) }

    let name: String
    private weak var store: Store?
    nonisolated var id: String { name }

    @Published private(set) var link: Link = .off
    /// Connections, speeds and services (the same logic as the Mac's)
    @Published private var state = LiveState()
    var lastSnapshot: Date? { state.lastSnapshot }
    var services: [String: ServiceState] { state.services }
    var ovpn: [String: OVPNConn] { state.ovpn }
    var wg: [String: WGPeer] { state.wg }
    var rates: [String: Rate] { state.rates }
    @Published private(set) var history: [TrafficPoint] = []          // all devices, last 15 minutes
    @Published private(set) var deviceHistory: [String: [TrafficPoint]] = [:]  // per device, last 15 minutes
    @Published private(set) var healthHistory: [HealthPoint] = []    // CPU/RAM/load, last 15 minutes
    @Published private(set) var linkQualityHistory: [LinkQualityPoint] = []  // TCP retransmit %, last 15 minutes
    private var prevNetCounters: NetCounters?
    @Published private(set) var events: [LiveEvent] = []
    @Published private(set) var usage: UsageState?
    @Published private(set) var usageEvents: [UsageEvent] = []
    @Published private(set) var totals: ServerTotals?
    @Published private(set) var days: [DayTraffic] = []
    @Published private(set) var devInfo: [String: (platform: String, app: String)] = [:]
    @Published private(set) var devices: [DeviceInfo] = []
    /// What the server listens on (PORT lines, every ~30 s)
    @Published private(set) var ports: [ServerPort] = []
    /// Add-ons (extra VPNs and services) and the server's CPU, memory and disk
    @Published private(set) var addons: [AddonInfo] = []
    @Published private(set) var health: ServerHealth?
    /// Restart needed, security updates, newer versions (UPKEEP lines, every ~5 min)
    @Published private(set) var upkeep: ServerUpkeep?
    /// When the stream last said them (the card shows its own reading when that came after).
    private(set) var upkeepTime = Date.distantPast

    /// Trends, by the devices they are of (none: all of them).
    @Published private(set) var trends: [[String]: TrendRead] = [:]

    private var task: Task<Void, Never>?
    private var parser = SnapshotParser()
    private var instanceAsked = Date.distantPast
    private var altAsked = false

    /// The store's settings as they were when this was made (see Store.prefs).
    private let prefs: UserDefaults

    init(name: String, store: Store) {
        self.name = name; self.store = store; self.prefs = store.prefs
        if !store.demo {
            let cached = prefs.stringArray(forKey: "devices.\(name)") ?? []
            if !cached.isEmpty { self.devices = cached.map(DeviceInfo.init(name:)) }
            let savedPorts = Self.cachedPorts(name, in: prefs)
            if !savedPorts.isEmpty { self.ports = savedPorts }
        }
    }

    /// The ports the server reported last time (kept for a stop while it doesn't answer).
    static func cachedPorts(_ name: String, in prefs: UserDefaults = Prefs.d) -> [ServerPort] {
        (prefs.stringArray(forKey: "ports.\(name)") ?? []).compactMap { l in
            let f = l.split(separator: " ")
            guard f.count == 3 else { return nil }
            let parts = f[2].split(separator: "-")
            if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]), a <= b {
                return ServerPort(vpn: String(f[0]), proto: String(f[1]), port: a, toPort: b > a ? b : nil)
            }
            guard let n = Int(f[2]) else { return nil }
            return ServerPort(vpn: String(f[0]), proto: String(f[1]), port: n)
        }
    }

    // MARK: derived

    func wgOnline(_ n: String) -> Bool { state.wgOnline(n) }
    var onlineNames: Set<String> { state.onlineNames }
    func isOnline(_ n: String) -> Bool { state.isOnline(n) }

    /// Every device: its profiles, anyone connected, anyone with usage or a limit.
    var allDevices: [DeviceInfo] { DeviceInfo.all(devices, online: onlineNames, usage: usage) }

    func kind(_ n: String) -> DeviceKind { DeviceKind.of(n, platform: devInfo[n]?.platform) }

    /// What to call a device: its label, else its name.
    func title(_ n: String) -> String { usage?.title(n) ?? n }

    /// "WireGuard from 203.0.113.5", "OpenVPN and WireGuard from …", or nil when offline.
    func via(_ n: String) -> String? {
        var vpns: [String] = []
        if ovpn[n] != nil { vpns.append("OpenVPN") }
        if wgOnline(n) { vpns.append("WireGuard") }
        guard !vpns.isEmpty else { return nil }
        let from = ovpn[n].map { addressWithPort($0.realIP, $0.port) }
            ?? wg[n]?.endpoint.map { addressWithPort($0, wg[n]?.port) }
        let names = ListFormatter.localizedString(byJoining: vpns)
        return from.map { String(localized: "\(names) from \($0)") } ?? names
    }

    /// Each VPN a device is connected on now: the server's port and the device's address and port.
    func connections(_ n: String) -> [(vpn: String, server: String?, from: String, vpnIP: String?)] {
        var out: [(String, String?, String, String?)] = []
        func from(_ ip: String?, _ port: Int?) -> String {
            guard let ip, ip != "-" else { return String(localized: "unknown address") }
            return addressWithPort(ip, port)
        }
        if let o = ovpn[n] { out.append(("OpenVPN", ports.text("openvpn"), from(o.realIP, o.port), o.vpnIP.isEmpty ? nil : o.vpnIP)) }
        if wgOnline(n), let w = wg[n] { out.append(("WireGuard", ports.text("wireguard"), from(w.endpoint, w.port), w.vpnIP)) }
        return out
    }

    /// When a device was last seen, for offline devices.
    func lastSeen(_ n: String) -> Date? {
        let e = events.first { $0.device == n && !$0.connected }?.time
        let hs = wg[n]?.handshake
        return [e, hs].compactMap { $0 }.max()
    }

    var limitAttention: (paused: Int, near: Int) { usage?.limitAttention(warn: usageWarnFraction) ?? (0, 0) }


    // MARK: running

    func start() {
        guard task == nil, store?.locked == false else { return }
        state.newBaseline()
        // the iPhone may be on another network now
        network += 1; reach = nil; recheck += 1
        task = Task { await self.loop() }
    }

    func stop() {
        task?.cancel(); task = nil
        devicesTask?.cancel()
        confirmTask?.cancel(); settleTask?.cancel()
        if link != .off { link = .off }
    }

    func restart() { stop(); start() }

    private func loop() async {
        if store?.demo == true { await demoLoop(); return }
        var delay: UInt64 = 2
        altAsked = false
        while !Task.isCancelled {
            guard let store else { return }
            link = .connecting
            var open: SSHConnection?
            do {
                let conn = try await store.connection(name)
                open = conn
                // the device list comes alongside the live stream, not before it
                if Task.isCancelled { return }
                devicesTask = Task { await self.refreshDevices() }
                parser = SnapshotParser()
                // a line every 3 seconds; its device scan may wait 20 for another one, but the server
                // itself answers meanwhile
                for try await line in conn.lines(store.sudo(name) + "/usr/local/sbin/vpn-status --watch 3", idle: .seconds(25), ask: .seconds(9)) {
                    if let snap = parser.feed(line) {
                        apply(snap)
                        delay = 2
                    }
                }
                if Task.isCancelled { return }
                Log.live.error("the live stream of \(self.name, privacy: .private) ended without an error")
                link = .retrying(String(localized: "The live view stopped."))
            } catch {
                if Task.isCancelled { return }
                // (a timeout here is a stream that went silent)
                Log.live.error("the live view of \(self.name, privacy: .private) stopped: \(Log.kind(error), privacy: .public), trying again in \(delay, privacy: .public) s")
                if case SSHError.timeout = error, !store.vpnOn, store.server(name)?.altPort == nil {
                    link = .retrying(String(localized: "Port 22 timed out — turn on VPN or enable 2nd SSH port."))
                } else {
                    link = .retrying(error.localizedDescription)
                }
                if let open, !open.isActive || open.lookedBlocked {
                    await store.lost(name, open)          // the next one may use the other SSH port
                    if Task.isCancelled { return }
                }
                // stopped at its provider, or back with a new IP (taken from the provider)?
                let ipBefore = store.server(name)?.lastIP
                if let i = await store.refreshInstance(name), !Task.isCancelled {
                    if i.isDown {
                        Log.live.notice("\(self.name, privacy: .private) is \(i.state, privacy: .public) at its provider")
                        link = .retrying(String(localized: "The server is \(i.label)."))
                        delay = 30
                    } else if i.isRunning, store.server(name)?.lastIP != ipBefore {
                        // Provider reported a new IP: reconnect right away without waiting for backoff.
                        delay = 2
                        continue
                    }
                }
            }
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            delay = min(delay * 2, 30)
        }
    }

    /// Demo: a snapshot from DemoData every 3 seconds, like vpn-status --watch 3.
    private func demoLoop() async {
        link = .connecting
        await refreshDevices()
        var n = 0
        while !Task.isCancelled {
            var p = SnapshotParser()
            for line in DemoData.snapshot(name, full: n % 10 == 0) { if let s = p.feed(line) { apply(s) } }
            n += 1
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    // MARK: check (like the Mac's Check: what changed, without changing anything)

    struct CheckResult: Equatable {
        var time = Date()
        var ip: String?
        /// With dynamic DNS on: the name the profiles have instead of the IP
        var host: String?
        /// With IPv6 on: the server's IPv6 address
        var ipv6: String?
        /// Profiles on the server that still use an old address (0 = up to date)
        var staleFiles = 0
        var firstCheck = false
        var added: [String] = []
        var removed: [String] = []
        var updated: [(name: String, vpns: [String])] = []
        var changed: Bool { staleFiles > 0 || !added.isEmpty || !removed.isEmpty || !updated.isEmpty }
        static func == (a: CheckResult, b: CheckResult) -> Bool { a.time == b.time }
    }
    // MARK: reachability from this network (Probe.swift)

    @Published private(set) var reach: ProbeReport?
    @Published private(set) var reaching = false
    private var probeKeys: ProbeKeys?       // nil: fetched at the next check
    /// Counts the networks (and pauses) so far: a check begun on another one isn't shown or recorded.
    private var network = 0
    /// Goes up when an open server's ports should be checked again.
    @Published private(set) var recheck = 0
    private var askIP = false
    private var confirmTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var devicesTask: Task<Void, Never>?

    /// Another network: forgets what the last one let through and checks again once it has settled.
    func networkChanged() {
        network += 1; reach = nil
        confirmTask?.cancel(); settleTask?.cancel()
        settleTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { recheck += 1 }
        }
    }

    /// The server's public IP now: what it or Lightsail last reported, asked again after a check
    /// that nothing answered.
    private func reachHost() async -> String? {
        guard let store, let s = store.server(name) else { return nil }
        if let ip = s.lastIP, !(askIP && link == .live) { return ip }
        if let out = try? await store.tool(name, "/usr/local/sbin/vpn-endpoint-sync --dry-run", timeout: 60),
           let l = out.split(separator: "\n").first(where: { $0.hasPrefix("ENDPOINT=") }) {
            let ip = String(l.dropFirst(9))
            askIP = false
            store.noteIP(name, ip)
            return ip
        }
        return s.lastIP ?? (s.jump == nil ? s.host : nil)
    }

    /// Sends a real handshake to each VPN port over Wi-Fi or cellular (not through a connected VPN).
    /// A VPN that stays silent is checked once more after 30 seconds: one lost packet isn't blocking,
    /// and the record counts a port as blocked from the second check on.
    func checkReach(confirm: Bool = true) async {
        guard let store, !store.locked, !reaching else { return }
        reaching = true; defer { reaching = false }
        if store.demo {
            try? await Task.sleep(nanoseconds: 700_000_000)
            reach = ProbeReport(probes: [
                PortProbe(vpn: "openvpn", proto: "tcp", port: 443, result: .answered(ms: 92)),
                PortProbe(vpn: "wireguard", proto: "udp", port: 51820, result: .noAnswer),
                PortProbe(vpn: "reality", proto: "tcp", port: 8443, result: .answered(ms: 96))], network: String(localized: "Wi-Fi"))
            return
        }
        var r: ProbeReport, from: Int
        repeat {
            from = network
            // the iPhone's own probe peer; older tools ignore the argument and give the Mac's
            if probeKeys == nil { probeKeys = (try? await store.tool(name, "/usr/local/sbin/vpn-probe-info iphone", timeout: 30)).map(ProbeKeys.init(text:)) }
            guard let host = await reachHost() else { return }
            var list = ports.isEmpty ? Self.cachedPorts(name, in: prefs) : ports
            list.removeAll { $0.isQuiet || ($0.vpn == "ssh" && store.server(name)?.jump != nil) }
            guard !list.isEmpty, !store.locked else { return }
            r = await Prober.run(host: host, ports: list, keys: probeKeys)
        } while from != network
        reach = r
        store.reachLog(name).append(r) { self.notRunning($0) }     // for the 24-hour report
        let silent = r.silent.contains { !notRunning($0.vpn) }
        if silent || !r.anyAnswered { probeKeys = nil }            // the server may have new ones
        if !r.anyAnswered { askIP = true }
        if silent, confirm {
            confirmTask?.cancel()
            confirmTask = Task {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !Task.isCancelled { await checkReach(confirm: false) }
            }
        }
    }

    // MARK: speed test (over SSH: latency, then 10 MB down and 5 MB up)

    struct Speed: Equatable { var rtt: Int; var down: Double; var up: Double; var time = Date() }
    @Published private(set) var speed: Speed?
    @Published private(set) var speedRunning = false
    @Published private(set) var speedError: String?

    func runSpeed() async {
        guard let store, !speedRunning else { return }
        speedRunning = true; speedError = nil; defer { speedRunning = false }
        if store.demo {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            speed = Speed(rtt: 84, down: 11_400_000, up: 4_100_000); return
        }
        do {
            var best = Int.max
            for _ in 0..<3 {
                let t0 = Date(); let ping = try await store.run(name, "true", timeout: 20, root: false)
                guard ping.code == 0 else { throw ping.code < 0 ? SSHError.closed : StoreError.failed(String(localized: "Speed test failed.")) }
                best = min(best, Int(Date().timeIntervalSince(t0) * 1000))
            }
            let rtt = Double(best) / 1000
            let down = 10_000_000, up = 5_000_000
            var t0 = Date()
            let r = try await store.run(name, "head -c \(down) /dev/zero", timeout: 120, root: false)
            guard r.code == 0, !r.stdout.isEmpty else { throw r.code < 0 ? SSHError.closed : StoreError.failed(String(localized: "Download test failed.")) }
            let dSecs = max(Date().timeIntervalSince(t0) - rtt, 0.001)
            t0 = Date()
            let ur = try await store.run(name, "cat > /dev/null", stdin: Data(count: up), timeout: 120, root: false)
            guard ur.code == 0 else { throw ur.code < 0 ? SSHError.closed : StoreError.failed(String(localized: "Upload test failed.")) }
            let uSecs = max(Date().timeIntervalSince(t0) - rtt, 0.001)
            speed = Speed(rtt: best, down: Double(r.stdout.count) / dSecs, up: Double(up) / uSecs)
        } catch { speedError = error.localizedDescription }
    }

    /// A VPN that isn't running doesn't count as blocked.
    func notRunning(_ vpn: String) -> Bool { services[vpn].map { $0.state != "active" } ?? false }

    @Published var lastCheck: CheckResult?
    @Published var checking = false
    @Published var checkError: String?

    private var hashKey: String { "profileHashes.\(name)" }

    /// Asks the server whether its profiles use its current IP, and compares each device's profile
    /// fingerprints with the last check: added, removed and changed devices. Remembers this check.
    func check() async throws {
        guard let store else { return }
        checking = true; checkError = nil; defer { checking = false }
        var r = CheckResult()
        let out = try await store.tool(name, "/usr/local/sbin/vpn-endpoint-sync --dry-run", timeout: 60)
        let e = ProfileCheck.endpoint(out)
        (r.ip, r.host, r.ipv6, r.staleFiles) = (e.ip, e.host, e.ipv6, e.stale)
        if let ip = r.ip { store.noteIP(name, ip) }
        // fingerprints now: device → VPN → hash
        let h = try await store.tool(name, "/usr/local/sbin/vpn-export-profiles --hashes", timeout: 30)
        let now = ProfileCheck.hashes(h)
        if let data = prefs.data(forKey: hashKey),
           let before = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            (r.added, r.removed, r.updated) = ProfileCheck.changes(before: before, now: now)
        } else {
            r.firstCheck = true
        }
        if let data = try? JSONEncoder().encode(now) { prefs.set(data, forKey: hashKey) }
        lastCheck = r
        if !r.added.isEmpty || !r.removed.isEmpty { await refreshDevices() }
    }

    /// The server rewrites its profiles for its current IP (the server half of the Mac's Sync).
    func updateProfiles() async throws {
        guard let store else { return }
        _ = try await store.tool(name, "/usr/local/sbin/vpn-endpoint-sync", timeout: 180)
        try await check()
    }

    /// The device list (profiles on the server). false: it couldn't be read.
    @discardableResult
    func refreshDevices() async -> Bool {
        guard let out = try? await store?.tool(name, "/usr/local/sbin/vpn-export-profiles --list", timeout: 30) else { return false }
        devices = DeviceInfo.parse(out)
        if store?.demo == false { prefs.set(devices.map(\.name), forKey: "devices.\(name)") }     // for shortcuts
        return true
    }

    /// The usage report right now (after a limit or pause change).
    func refreshUsage() async {
        guard let out = try? await store?.tool(name, "/usr/local/sbin/vpn-usage report", timeout: 30),
              let u = UsageState.parse(out) else { return }
        setUsage(u)
    }

    /// Every day the server has kept, of these devices together. Kept for ten minutes.
    func readTrends(_ devices: [String]) async {
        guard let store, trends[devices]?.isFresh != true else { return }
        do {
            let out = try await store.newTool(name, "vpn-usage", "history", devices.map(shellQuoted).joined(separator: " "), timeout: 60)
            let h = UsageHistory.parse(out)
            guard !Task.isCancelled else { return }
            trends[devices] = TrendRead(history: h, error: h == nil ? String(localized: "The server's answer couldn't be read.") : nil)
        } catch {
            guard !Task.isCancelled else { return }
            if error is StoreError { trends[devices] = TrendRead(error: error.localizedDescription) }
            // cut off: said, but not kept, and an older reading stays
            else if trends[devices]?.history == nil { trends[devices] = TrendRead(error: error.localizedDescription, time: .distantPast) }
        }
    }

    // MARK: what the device list and a device's page both do; the result is a toast

    func setPaused(_ device: String, _ on: Bool) async {
        guard let store else { return }
        do {
            _ = try await store.newTool(name, "vpn-usage", on ? "pause" : "resume", shellQuoted(device))
            await refreshUsage()
        } catch {
            if answerLost(error) { await refreshUsage() }        // it may have been done all the same
            guard answerLost(error), let u = usage, (u.paused[device] != nil) == on else { store.show(error.localizedDescription); return }
        }
        store.show(on ? String(localized: "\(title(device)) is paused: connected, but no internet.") : String(localized: "\(title(device)) is back online."))
    }

    /// Removes devices; true when all are gone. What's left is read again either way: some may have
    /// been removed before a failure, with their usage and limits.
    func remove(_ names: [String]) async -> Bool {
        guard let store else { return false }
        var failure: String?
        #if VPNSYNC_TUNNEL
        failure = await removeAround(names, store)
        #else
        do { _ = try await store.tool(name, "/usr/local/sbin/vpn-remove-client \(names.map(shellQuoted).joined(separator: " "))", timeout: 140 + 40 * names.count) }
        catch {
            failure = error.localizedDescription
            if answerLost(error) {
                await store.waitForTools(name, seconds: 60)
                if await refreshDevices(), !devices.contains(where: { names.contains($0.name) }) { failure = nil }
            }
        }
        #endif
        await refreshDevices()
        await refreshUsage()
        let also = await store.alsoThere(name, names, rekey: false)          // (whichever way it went: some may be gone)
        let done = failure ?? (names.count == 1 ? String(localized: "Removed \(names[0]). Sync on the Mac to update its Desktop folder.")
                                                : String(localized: "Removed \(names.count) devices."))
        store.show([done, also].compactMap { $0 }.joined(separator: " "))
        return failure == nil
    }

    private func setUsage(_ u: UsageState) {
        if let old = usage, old != u {
            let new = UsageEvent.changes(from: old, to: u)
            if !new.isEmpty { usageEvents = Array((new.reversed() + usageEvents).prefix(200)) }
        }
        if store?.demo == false, usage?.labels != u.labels { prefs.set(u.labels, forKey: "labels.\(name)") }
        usage = u
    }

    /// The second SSH port is used when the normal one doesn't get through. It's forgotten when the
    /// server itself says it's off, not for a list without it.
    private func noteSecondPort(_ ports: [ServerPort]) {
        guard let store else { return }
        if let p = ports.first(where: { $0.vpn == "ssh2" })?.port {
            store.noteAltPort(name, p); altAsked = false
        } else if store.server(name)?.altPort != nil, !altAsked {
            altAsked = true
            Task {
                guard let r = try? await store.run(name, "/usr/local/sbin/vpn-ssh-port status", timeout: 30), r.code == 0,
                      let on = SSHPort.parse(r.text) else { return }
                store.noteAltPort(name, on)
            }
        }
    }

    private func addEvent(_ e: LiveEvent) {
        events.insert(e, at: 0)
        if events.count > 300 { events.removeLast(events.count - 300) }
    }

    private func apply(_ s: ServerSnapshot) {
        let now = s.time
        link = .live
        // it's up, whatever the provider last said ("stopped" stays on screen otherwise)
        if let i = store?.instances[name], !i.isRunning, now.timeIntervalSince(instanceAsked) > 15 {
            instanceAsked = now
            Task { await store?.refreshInstance(name) }
        }
        if s.addons != addons { addons = s.addons }
        if let h = s.health {
            if h != health { health = h }
            healthHistory.append(HealthPoint(time: now, cpu: h.cpu, memFraction: h.memFraction, load: h.load))
            let cutoff = now.addingTimeInterval(-900)
            if let i = healthHistory.firstIndex(where: { $0.time >= cutoff }), i > 0 { healthHistory.removeFirst(i) }
        }
        if let nc = s.netCounters {
            if let prev = prevNetCounters, let pt = LinkQualityPoint.between(prev, nc, at: now) {
                linkQualityHistory.append(pt)
                let cutoff = now.addingTimeInterval(-900)
                if let i = linkQualityHistory.firstIndex(where: { $0.time >= cutoff }), i > 0 { linkQualityHistory.removeFirst(i) }
            }
            prevNetCounters = nc
        }
        if !s.ports.isEmpty, s.ports != ports {
            ports = s.ports
            prefs.set(ports.map { "\($0.vpn) \($0.proto) \($0.portText)" }, forKey: "ports.\(name)")
        }
        if !s.ports.isEmpty { noteSecondPort(s.ports) }
        if let k = s.upkeep { upkeepTime = Date(); if k != upkeep { upkeep = k } }

        for e in state.apply(s) { addEvent(e) }

        let down = rates.values.reduce(0) { $0 + $1.down }, up = rates.values.reduce(0) { $0 + $1.up }
        let online = onlineNames
        history.append(TrafficPoint(time: now, down: down, up: up, online: online.count))
        let cutoff = now.addingTimeInterval(-900)
        if let i = history.firstIndex(where: { $0.time >= cutoff }), i > 0 { history.removeFirst(i) }
        for n in online.union(deviceHistory.keys) {
            var h = deviceHistory[n] ?? []
            let r = rates[n]
            h.append(TrafficPoint(time: now, down: r?.down ?? 0, up: r?.up ?? 0))
            if let i = h.firstIndex(where: { $0.time >= cutoff }), i > 0 { h.removeFirst(i) }
            deviceHistory[n] = h.allSatisfy({ $0.down == 0 && $0.up == 0 }) && !online.contains(n) ? nil : h
        }

        if let u = s.usage { setUsage(u) }
        if let tt = s.totals { totals = tt }
        if !s.days.isEmpty { days = s.days.sorted { $0.day < $1.day } }
        for (n, v) in s.devInfo { devInfo[n] = v }
        store?.objectWillChange.send()      // the home screen's totals cover every server
    }
}
