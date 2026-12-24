// Live monitoring. One ServerWatcher per server reads `vpn-sync watch <server>` (a single SSH
// session streaming a snapshot every few seconds) and keeps per-device connection state,
// transfer rates, service state and a connect/disconnect log. Events become notifications.
import SwiftUI
import AppKit
import UserNotifications
import os
import Charts

enum LiveLink: Equatable { case off, connecting, live, retrying }

// MARK: - Watcher

@MainActor
final class ServerWatcher {
    let server: String
    weak var model: Model?

    private(set) var link: LiveLink = .off { didSet { changed() } }
    /// Connections, speeds and services (the same logic as the iPhone's)
    private var state = LiveState()
    var ovpnLive: [String: OVPNConn] { state.ovpn }
    var wgLive: [String: WGPeer] { state.wg }
    var rates: [String: Rate] { state.rates }
    var services: [String: ServiceState] { state.services }
    var lastSnapshot: Date? { state.lastSnapshot }
    /// What the server listens on (PORT lines, every ~30 s); kept across reconnects.
    private(set) var ports: [ServerPort] = []
    /// Add-ons (vpn-addon) and the server's CPU/memory/disk, from every snapshot
    private(set) var addons: [AddonInfo] = []
    private(set) var health: ServerHealth?
    private(set) var healthHistory: [HealthPoint] = []     // CPU/RAM/load, last 15 minutes
    private(set) var linkQualityHistory: [LinkQualityPoint] = []  // TCP retransmit %, last 15 minutes
    private var prevNetCounters: NetCounters?
    /// Restart needed, security updates, newer versions (UPKEEP lines, every ~5 min)
    private(set) var upkeep: ServerUpkeep?
    private(set) var upkeepTime = Date.distantPast
    private(set) var events: [LiveEvent] = []

    // Traffic statistics (see TrafficStats below; today's figures are saved per day)
    private(set) var history: [TrafficPoint] = []          // total speed, last hour
    private(set) var stats = TrafficStats()
    private(set) var serverTotals: ServerTotals?
    private(set) var serverDaily: [String: DayTraffic] = [:]          // last 30 days, by date
    private(set) var deviceHistory: [String: [TrafficPoint]] = [:]    // per device, last 15 minutes
    /// What each OpenVPN client reported about itself (platform, app), from DEVINFO lines.
    private(set) var devInfo: [String: (platform: String, app: String)] = [:]
    private var prevBytes: [String: (rx: Int64, tx: Int64)] = [:]
    private var snapshotsSinceSave = 0

    /// For idle auto-stop (IdleClock): when the live link began, when a snapshot last arrived and when use was last seen
    /// (this Mac's clock): connected devices on any VPN, speed, a counted device's data growing, or the server's network
    /// interface moving more than the watch itself does (the only sign of Reality and the add-ons that aren't counted).
    private(set) var liveSince: Date?
    private(set) var lastArrival: Date?
    private(set) var lastUse: Date?
    private var prevIfaceBytes: (total: Int64, time: Date)?
    private var prevUsageBytes: Int64?

    private var process: Process?
    private var lineBuffer = ""
    private var parser = SnapshotParser()
    private var stateCheck = Date.distantPast
    private var firstSnapshot = true
    private var failures = 0
    private var retryTask: Task<Void, Never>?

    var running: Bool { process != nil || retryTask != nil }

    init(server: String, model: Model) {
        self.server = server
        self.model = model
        self.stats = TrafficStats.load(server: server)
    }

    func wgOnline(_ name: String) -> Bool { state.wgOnline(name) }
    func isOnline(_ name: String) -> Bool { state.isOnline(name) }
    /// Everyone connected now, on any VPN.
    var onlineNames: Set<String> { state.onlineNames }

    /// Every server's changes refresh the UI: the menu bar shows all servers.
    private func changed() { model?.objectWillChange.send() }

    /// Devices connected right now, by name: how each is connected and how fast.
    /// `from`: the flag and address alone, for where the whole line doesn't fit.
    var onlineDevices: [(name: String, via: String, from: String, rate: Rate?)] {
        let names = onlineNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.map { n in
            let o = ovpnLive[n], w = wgOnline(n) ? wgLive[n] : nil
            var vpns: [String] = []
            if o != nil { vpns.append("OpenVPN") }
            if w != nil { vpns.append("WireGuard") }
            // the first connection's address, with the device's own port when the server reports it
            let first: (ip: String, port: Int?)? = o.map { ($0.realIP, $0.port) }
                ?? w.flatMap { p in p.endpoint.map { ($0, p.port) } }
            let list: String
            switch vpns.count {
            case 1: list = vpns[0]
            case 2: list = String(localized: "\(vpns[0]) and \(vpns[1])")
            case 3: list = String(localized: "\(vpns[0]), \(vpns[1]) and \(vpns[2])")
            default: list = vpns.joined(separator: listSep)
            }
            let from = first.map { f in (GeoDB.shared.country(f.ip).map { flagEmoji($0) + " " } ?? "") + addressWithPort(f.ip, f.port) }
            let via = String(localized: "\(list) from \(from ?? unknownAddressText())")
            return (n, via, from ?? unknownAddressText(), rates[n])
        }
    }

    // MARK: lifecycle

    func start() {
        guard process == nil, FileManager.default.isExecutableFile(atPath: cliURL.path) else { return }
        retryTask?.cancel(); retryTask = nil
        resetState()
        link = .connecting
        let p = Process()
        p.executableURL = cliURL
        p.arguments = ["watch", server, "--interval", String(watchInterval)]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let text = UTF8Pieces()
        pipe.fileHandleForReading.readabilityHandler = { [weak self, weak p] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            guard let p else { return }
            let s = text.next(d)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.consume(s, from: p) } }
        }
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(proc) } }
        }
        do { try p.run(); process = p; Log.live.info("watching \(self.server, privacy: .private)") }
        catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            p.terminationHandler = nil
            link = .off
            Log.live.error("couldn't start watching \(self.server, privacy: .private): \(Log.kind(error), privacy: .public)")
        }
    }

    func stop() {
        stats.save(server: server)
        retryTask?.cancel(); retryTask = nil
        if process != nil { Log.live.info("stopped watching \(self.server, privacy: .private)") }
        if let p = process {
            process = nil
            if p.isRunning { p.terminate() }
        }
        link = .off
    }

    private func resetState() {
        state = LiveState(); parser = SnapshotParser()
        lineBuffer = ""; firstSnapshot = true
        prevBytes = [:]       // what was used while not watching isn't today's to count
        liveSince = nil; lastArrival = nil; prevIfaceBytes = nil; prevUsageBytes = nil
    }

    private func ended(_ proc: Process) {
        guard proc === process else { return }   // stopped on purpose, or replaced
        process = nil
        guard let m = model, m.monitoring, m.servers.contains(server) else { link = .off; return }
        // Dropped (network, IP change, reboot…): try again, backing off up to a minute.
        failures += 1
        Log.live.error("watching \(self.server, privacy: .private) ended (exit \(proc.terminationStatus, privacy: .public)), try \(self.failures, privacy: .public)")
        // 127: the server answered, but its tools aren't on it (never set up, or VPN Sync was taken off it).
        // Its address is right, so there is nothing to look up; it is asked again once a minute, for when
        // the tools are back.
        let noTools = proc.terminationStatus == 127
        // Second failure in a row: maybe a new IP after a stop/start. Look it up and resync.
        if !noTools && (failures == 2 || failures % 10 == 0) {
            let s = server
            Task { @MainActor [weak m] in await m?.recover(s) }
        }
        link = .retrying
        let delay = UInt64(noTools ? 60 : min(60, 5 * failures)) * 1_000_000_000
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            if let m = self.model, m.monitoring, m.servers.contains(self.server) { self.start() }
        }
    }

    // MARK: parsing

    private func consume(_ chunk: String, from p: Process) {
        guard p === process else { return }
        lineBuffer += chunk
        while let nl = lineBuffer.firstIndex(of: "\n") {
            let line = String(lineBuffer[..<nl])
            lineBuffer = String(lineBuffer[lineBuffer.index(after: nl)...])
            handle(line)
        }
    }

    private func handle(_ line: String) {
        if line.hasPrefix("WATCHING\t") { link = .live; liveSince = Date() }
        else if let s = parser.feed(line) { commit(s) }
    }

    private func commit(_ s: ServerSnapshot) {
        if failures > 0 { Log.live.info("watching \(self.server, privacy: .private) is back after \(self.failures, privacy: .public) tries") }
        failures = 0
        // a snapshot means the server answers: an earlier "unreachable" is over, and a "stopped"
        // banner (Lightsail state) that's still up is out of date
        if let m = model {
            m.unreachableNotified.remove(server)
            // the "Can't reach" card is over too (not over a command that's running, nor a sync that recovers it)
            if m.server == server, m.status == .unreachable, !m.recovering.contains(server) { m.status = .idle }
            if let st = m.instanceStates[server], !st.isRunning, Date().timeIntervalSince(stateCheck) > 20 {
                stateCheck = Date()
                Task { await m.refreshInstanceState(server) }
            }
        }
        if let h = s.health {
            if h != health { health = h; model?.healthChanged(server, h) }
            healthHistory.append(HealthPoint(time: s.time, cpu: h.cpu, memFraction: h.memFraction, load: h.load))
            let cutoff = s.time.addingTimeInterval(-900)
            if let i = healthHistory.firstIndex(where: { $0.time >= cutoff }), i > 0 { healthHistory.removeFirst(i) }
        }
        if let nc = s.netCounters {
            if let prev = prevNetCounters, let pt = LinkQualityPoint.between(prev, nc, at: s.time) {
                linkQualityHistory.append(pt)
                let cutoff = s.time.addingTimeInterval(-900)
                if let i = linkQualityHistory.firstIndex(where: { $0.time >= cutoff }), i > 0 { linkQualityHistory.removeFirst(i) }
            }
            prevNetCounters = nc
        }
        if let u = s.upkeep { upkeep = u; upkeepTime = Date() }
        for (n, v) in s.devInfo { devInfo[n] = v }
        for d in s.days { serverDaily[d.day] = d }
        if let t = s.totals { serverTotals = t }
        if let u = s.usage { model?.setUsage(u, server: server) }
        if !s.ports.isEmpty, s.ports != ports { ports = s.ports }
        if s.addons != addons { addons = s.addons }
        for e in state.apply(s) { addEvent(e) }
        noteUse(s)
        accumulate(s)
        if firstSnapshot { injectSampleEventsIfRequested() }
        firstSnapshot = false
        changed()
        if model?.server == server { writeDebugState() }
    }

    private func noteUse(_ s: ServerSnapshot) {
        let now = Date()
        lastArrival = now
        var used = !onlineNames.isEmpty || rates.values.contains { $0.down + $0.up > IdleClock.useRate }
        if let t = s.totals {
            let total = t.todayRx + t.todayTx
            if let p = prevIfaceBytes, total >= p.total {
                let dt = max(1, now.timeIntervalSince(p.time))
                if dt < IdleClock.maxGap, Double(total - p.total) / dt > IdleClock.useRate { used = true }
            }
            prevIfaceBytes = (total, now)
        }
        if let u = s.usage {
            let total = u.usage.values.reduce(Int64(0)) { $0 + $1.today }
            if let p = prevUsageBytes, total > p { used = true }
            prevUsageBytes = total
        }
        if used { lastUse = now }
    }

    /// Test hook (VPNSYNC_SAMPLE_EVENTS=1): fill the Activity list with sample events for a
    /// screenshot. They are not notified, counted or saved.
    func injectSampleEventsIfRequested() {
        guard ProcessInfo.processInfo.environment["VPNSYNC_SAMPLE_EVENTS"] != nil, events.isEmpty else { return }
        let now = Date()
        let online = Array(ovpnLive.keys) + wgLive.keys.filter { wgOnline($0) }
        let names = (online + ["tv", "laptop", "phone"]).prefix(4)
        var out: [LiveEvent] = []
        for (i, minutesAgo) in [2, 5, 9, 14, 18, 23, 31, 37, 44, 52].enumerated() {
            let n = names[names.startIndex + i % names.count]
            out.append(LiveEvent(time: now.addingTimeInterval(Double(-minutesAgo * 60)), device: n,
                                 vpn: i % 2 == 0 ? "OpenVPN" : "WireGuard", connected: i % 3 != 1, ip: "203.0.113.\(10 + i)"))
        }
        events = out
        changed()
    }

    private func addEvent(_ e: LiveEvent) {
        if e.connected { stats.rollDay(); stats.connections += 1 }
        events.insert(e, at: 0)
        if events.count > 300 { events.removeLast(events.count - 300) }
        model?.liveEvent(e, server: server)
        changed()
    }

    /// Adds this snapshot's byte counts to today's totals and the speed history.
    private func accumulate(_ s: ServerSnapshot) {
        let now = s.time
        stats.rollDay()
        func add(_ key: String, device: String, proto: String, rx: Int64, tx: Int64) {
            defer { prevBytes[key] = (rx, tx) }
            guard let p = prevBytes[key] else { return }          // first sighting: don't count history
            // a counter that went down means a new session: count from zero
            let dRx = rx >= p.rx ? rx - p.rx : rx
            let dTx = tx >= p.tx ? tx - p.tx : tx
            guard dRx > 0 || dTx > 0 else { return }
            stats.add(device: device, proto: proto, down: dTx, up: dRx)   // server tx = device download
        }
        for (n, w) in s.wg { add("wg:\(n)", device: n, proto: "WireGuard", rx: w.rx, tx: w.tx) }
        for (n, o) in s.ovpn { add("ovpn:\(n)", device: n, proto: "OpenVPN", rx: o.rx, tx: o.tx) }

        let down = rates.values.reduce(0) { $0 + $1.down }
        let up = rates.values.reduce(0) { $0 + $1.up }
        let onlineNames = self.onlineNames
        let online = onlineNames.count
        history.append(TrafficPoint(time: now, down: down, up: up, online: online))
        let cutoff = now.addingTimeInterval(-3600)
        if let i = history.firstIndex(where: { $0.time >= cutoff }), i > 0 { history.removeFirst(i) }
        // per-device speed, last 15 minutes (online devices; 0 when connected but idle)
        let devCutoff = now.addingTimeInterval(-900)
        for n in onlineNames.union(deviceHistory.keys) {
            var h = deviceHistory[n] ?? []
            let r = rates[n]
            h.append(TrafficPoint(time: now, down: r?.down ?? 0, up: r?.up ?? 0))
            if let i = h.firstIndex(where: { $0.time >= devCutoff }), i > 0 { h.removeFirst(i) }
            deviceHistory[n] = h.allSatisfy({ $0.down == 0 && $0.up == 0 }) && !onlineNames.contains(n) ? nil : h
        }
        stats.peakDown = max(stats.peakDown, down)
        stats.peakUp = max(stats.peakUp, up)
        stats.maxOnline = max(stats.maxOnline, online)

        snapshotsSinceSave += 1
        if snapshotsSinceSave >= 20 { snapshotsSinceSave = 0; stats.save(server: server) }
    }

    /// Test hook: with VPNSYNC_DEBUG_DIR set, write the selected server's live state after every snapshot.
    private func writeDebugState() {
        guard let dir = ProcessInfo.processInfo.environment["VPNSYNC_DEBUG_DIR"] else { return }
        var out = "server=\(server) link=\(link) snapshot=\(Int(lastSnapshot?.timeIntervalSince1970 ?? 0)) online=\(onlineNames.count)\n"
        for (k, s) in services.sorted(by: { $0.key < $1.key }) { out += "SERVICE \(k) \(s.state)\n" }
        let names = Set(ovpnLive.keys).union(wgLive.keys).sorted()
        for n in names {
            let r = rates[n].map { "down=\(Int($0.down)) up=\(Int($0.up))" } ?? "-"
            out += "\(n)\tonline=\(isOnline(n))\tovpn=\(ovpnLive[n]?.realIP ?? "-")\twg=\(wgOnline(n) ? (wgLive[n]?.endpoint ?? "?") : "-")\trate=\(r)\n"
        }
        for e in events.prefix(10) { out += "EVENT \(Int(e.time.timeIntervalSince1970)) \(e.device) \(e.vpn) \(e.connected ? "connected" : "disconnected") \(e.ip)\n" }
        out += "NOTIFY \(model?.notify ?? false) auth=\(Notifier.shared.authStatus)\n"
        for p in model?.reach[server]?.probes ?? [] { out += "REACH \(p.vpn) \(p.proto) \(p.port) \(p.result) alerted=\(model?.reachAlerted[server]?.contains(p.id) ?? false)\n" }
        if let a = model?.allowances[server] { out += "ALLOWANCE \(a.used) of \(Int64(a.allowanceBytes)) level=\(a.level.rawValue)\n" }
        try? out.write(toFile: dir + "/live-state.txt", atomically: true, encoding: .utf8)
    }
}

// MARK: - Notifications

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private(set) var authStatus = "unknown"

    func setup() {
        UNUserNotificationCenter.current().delegate = self
        refreshStatus()
    }

    func refreshStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let text: String
            switch s.authorizationStatus {
            case .authorized, .provisional, .ephemeral: text = "authorized"
            case .denied: text = "denied"
            case .notDetermined: text = "notDetermined"
            @unknown default: text = "unknown"
            }
            if text == "denied" { Log.app.notice("notifications are refused in System Settings") }
            Task { @MainActor in Notifier.shared.authStatus = text }
        }
    }

    /// Asks macOS for permission the first time (the user answers in the system prompt).
    func requestPermission() {
        if Outside.recorded { fputs("ASKED\tnotifications\n", stderr); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if !granted { Log.app.notice("notification permission not given\(error.map { ": " + Log.kind($0) } ?? "", privacy: .public)") }
            Task { @MainActor in Notifier.shared.refreshStatus() }
        }
    }

    private var lastInfoNotify: [String: (time: Date, title: String)] = [:]
    private var lastDeviceNotify: [String: (time: Date, ip: String)] = [:]
    private var suppressedFlaps: [String: Int] = [:]
    private var sessionStart: [String: Date] = [:]
    private var pendingDisconnects: [String: Task<Void, Never>] = [:]

    /// A general notice (IP changed, server unreachable…). Deduplicates identical alerts within `cooldown`.
    func postInfo(id: String, title: String, subtitle: String? = nil, body: String, sound: Bool = false, cooldown: TimeInterval = 600) {
        let now = Date()
        if cooldown > 0, let prev = lastInfoNotify[id], prev.title == title, now.timeIntervalSince(prev.time) < cooldown {
            return
        }
        lastInfoNotify[id] = (now, title)
        let c = UNMutableNotificationContent()
        c.title = title
        if let subtitle, !subtitle.isEmpty { c.subtitle = subtitle }
        c.body = body
        if sound { c.sound = .default }
        c.threadIdentifier = id.components(separatedBy: "/").first ?? id
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    func post(_ e: LiveEvent, server: String) {
        let m = Model.shared
        // Suppress transient reconnect chatter right after Mac wakes from sleep.
        if m?.inWakeGrace == true { return }
        let mode = m?.notifyDevices ?? "connect"
        let key = "\(server)/\(e.device)"
        // a connect and a disconnect each have their own cooldown: a disconnect soon after a connect is news
        let upKey = key + "\tup", downKey = key + "\tdown"

        if e.connected {
            // Reconnected within the 15s disconnect grace window: absorb brief hiccup silently.
            if let pending = pendingDisconnects.removeValue(forKey: key) {
                pending.cancel()
                suppressedFlaps[key, default: 0] += 1
                return
            }
            sessionStart[key] = e.time
            guard mode != "off" else { return }
            let cooldown = TimeInterval(m?.notifyCooldown ?? 900)
            let prev = lastDeviceNotify[upKey]
            let ipChanged = prev != nil && e.ip != "-" && prev!.ip != "-" && prev!.ip != e.ip
            if cooldown > 0, let prev, !ipChanged, Date().timeIntervalSince(prev.time) < cooldown {
                suppressedFlaps[key, default: 0] += 1
                return
            }
            let skipped = suppressedFlaps.removeValue(forKey: key) ?? 0
            lastDeviceNotify[upKey] = (Date(), e.ip)
            deliverDeviceBanner(e, server: server, previousIP: ipChanged ? prev?.ip : nil, duration: nil, skipped: skipped)
        } else {
            let started = sessionStart.removeValue(forKey: key) ?? m?.watchers[server]?.ovpnLive[e.device]?.since
            guard mode == "all" else { return }
            pendingDisconnects[key]?.cancel()
            pendingDisconnects[key] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.pendingDisconnects.removeValue(forKey: key)
                guard Model.shared?.watchers[server]?.isOnline(e.device) != true else { return }
                let cooldown = TimeInterval(Model.shared?.notifyCooldown ?? 900)
                if cooldown > 0, let prev = self.lastDeviceNotify[downKey], Date().timeIntervalSince(prev.time) < cooldown {
                    self.suppressedFlaps[key, default: 0] += 1
                    return
                }
                let skipped = self.suppressedFlaps.removeValue(forKey: key) ?? 0
                self.lastDeviceNotify[downKey] = (Date(), e.ip)
                let dur = started.map { max(1, Int(e.time.timeIntervalSince($0))) }
                self.deliverDeviceBanner(e, server: server, previousIP: nil, duration: dur, skipped: skipped)
            }
        }
    }

    private func deliverDeviceBanner(_ e: LiveEvent, server: String, previousIP: String?, duration: Int?, skipped: Int) {
        let m = Model.shared
        let c = UNMutableNotificationContent()
        let name = m?.deviceTitle(e.device, server: server) ?? e.device
        let person = m?.usageByServer[server]?.person[e.device]
        c.title = e.connected ? String(localized: "\(name) connected") : String(localized: "\(name) disconnected")
        c.subtitle = person.map { "\(server) · \($0)" } ?? server

        var parts: [String] = []
        if e.ip == "-" {
            parts.append(e.vpn)
        } else if let prev = previousIP {
            parts.append(String(localized: "\(e.vpn) from \(e.ip) (was \(prev))"))
        } else {
            parts.append(e.connected ? String(localized: "\(e.vpn) from \(e.ip)") : "\(e.vpn) · \(e.ip)")
        }
        if let dur = duration {
            parts.append(String(localized: "online \(formatSessionDuration(dur))"))
        }
        if let today = m?.usageByServer[server]?.usage[e.device]?.today, today > 0 {
            parts.append(String(localized: "\(formatBytes(today)) today"))
        }
        if let online = m?.watchers[server]?.onlineNames.count {
            parts.append(String(localized: "\(online) online"))
        }
        if skipped > 0 {
            parts.append(skipped == 1
                         ? String(localized: "1 brief reconnect skipped")
                         : String(localized: "\(skipped) brief reconnects skipped"))
        }
        c.body = parts.joined(separator: " · ")
        c.threadIdentifier = server
        // One notification per device: a newer one replaces the older one.
        let req = UNNotificationRequest(identifier: "\(server)/\(e.device)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private func formatSessionDuration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let mins = seconds / 60
        if mins < 60 { return "\(mins)m" }
        let hrs = mins / 60, rem = mins % 60
        return rem == 0 ? "\(hrs)h" : "\(hrs)h \(rem)m"
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}

// MARK: - Model glue

extension Model {
    var live: ServerWatcher? { watchers[server] }
    var liveState: LiveLink { live?.link ?? .off }
    var ovpnLive: [String: OVPNConn] { live?.ovpnLive ?? [:] }
    var wgLive: [String: WGPeer] { live?.wgLive ?? [:] }
    var rates: [String: Rate] { live?.rates ?? [:] }
    var events: [LiveEvent] { live?.events ?? [] }
    var lastSnapshot: Date? { live?.lastSnapshot }
    var services: [String: ServiceState] { live?.services ?? [:] }
    var ports: [ServerPort] { live?.ports ?? [] }
    var addons: [AddonInfo] { live?.addons ?? [] }
    var health: ServerHealth? { live?.health }

    func isOnline(_ name: String) -> Bool { live?.isOnline(name) ?? false }
    func wgOnline(_ name: String) -> Bool { live?.wgOnline(name) ?? false }
    var onlineCount: Int { allDeviceNames.filter { isOnline($0) }.count }
    /// Profile devices plus any device only seen live (e.g. created outside VPN Sync).
    var allDeviceNames: [String] {
        var names = devices.map(\.name)
        for n in Set(ovpnLive.keys).union(wgLive.keys) where !names.contains(n) { names.append(n) }
        return names
    }
    /// Devices online on any server, for the menu-free summary.
    var onlineEverywhere: Int {
        watchers.values.reduce(0) { sum, w in sum + w.onlineNames.count }
    }

    /// Keeps exactly one running watcher per configured server while monitoring is on.
    func syncWatchers() {
        for (name, w) in watchers where !servers.contains(name) {
            w.stop(); watchers[name] = nil
        }
        guard monitoring else { return }
        for s in servers where !parkedServers.contains(s) {
            let w = watchers[s] ?? ServerWatcher(server: s, model: self)
            watchers[s] = w
            if !w.running { w.start() }
        }
        objectWillChange.send()
    }

    func startMonitoring() { syncWatchers() }

    func stopMonitoring() {
        for w in watchers.values { w.stop() }
        objectWillChange.send()
    }

    func restartWatcher(_ name: String) {
        guard monitoring, let w = watchers[name] else { return }
        w.stop(); w.start()
    }

    func setMonitoring(_ on: Bool) {
        monitoring = on
        if on { syncWatchers() } else { stopMonitoring(); watchers = [:]; objectWillChange.send() }
    }

    func setNotify(_ on: Bool) {
        notify = on
        if on { Notifier.shared.requestPermission() }
    }

    func liveEvent(_ e: LiveEvent, server: String) {
        if notify { Notifier.shared.post(e, server: server) }
    }

    // MARK: services

    /// Allows every VPN port the server listens on in its provider's firewall (vpn-sync ports open). A firewall that
    /// guards other servers too is asked about first (runCLI).
    func openFirewall(_ s: String) async {
        let label = providerLabel(s)
        let (code, out) = await cli(["ports", "open", s], label: String(localized: "Opening \(s)'s ports in the \(label) firewall…"))
        guard code != -2 else { return }
        // (vpn-sync says each port as "Hetzner firewall: opened UDP 51820"; the line that names a shared one is the question's)
        let said = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { ($0.contains("\(label) firewall") || $0.hasPrefix("! ")) && !$0.hasPrefix("FIREWALL_SHARED=") }
        if code == 0 { notices = said.isEmpty ? [String(localized: "The \(label) firewall allows every VPN port of \(s).")] : said.map { $0.replacingOccurrences(of: "! ", with: "") } }
        else { setFailed(code, toolError(s, out)) }
    }

    /// Asks before a server is stopped or given a static IP; for a static IP, with what Lightsail would be told
    /// (vpn-sync aws static-ip … --dry-run). A stop leaves the firewall as it is, so there's nothing to ask of it first.
    func askWithPlan(_ a: ServiceAction) async {
        servicePlan = nil
        if a.vpn == "staticip" {
            let (code, out) = await runCLI(["aws", "static-ip", a.server, "--dry-run"], quiet: true)
            if code == 0, let plan = out.split(separator: "\n").last(where: { $0.hasPrefix("would ") }) { servicePlan = String(plan) }
        }
        confirmService = a
    }

    /// The provider's console in the browser: Lightsail's page of instances in the server's region (vpn-sync aws
    /// console), the server's page at the others (vpn-sync cloud console).
    func openConsole(_ s: String) async {
        let (code, out) = await runCLI(isLightsail(s) ? ["aws", "console", s] : ["cloud", "console", s], quiet: true)
        let link = out.split(separator: "\n").last { $0.hasPrefix("https://") }.flatMap { URL(string: String($0)) }
        if code == 0, let link { Outside.open(link) } else { setFailed(code, toolError(s, out)) }
    }

    /// Runs a confirmed service action.
    func runService(_ a: ServiceAction) async {
        if a.vpn == "instance", a.action == "restart" { await restartInstance(a.server); return }
        if a.vpn == "instance" { await powerServer(a.server, start: a.action == "start"); return }
        if a.vpn == "staticip" { await makeStaticIP(a.server); return }
        let args = a.action == "reboot" ? ["reboot", a.server] : ["service", a.server, a.vpn, a.action]
        let label = a.action == "reboot" ? String(localized: "Rebooting \(a.server)…")
            : a.action == "stop" ? String(localized: "Stopping \(a.vpnLabel)…")
            : a.action == "start" ? String(localized: "Starting \(a.vpnLabel)…")
            : String(localized: "Restarting \(a.vpnLabel)…")
        let (code, out) = await cli(args, label: label)
        if code == 0 {
            notices = [a.action == "reboot" ? String(localized: "\(a.server) is rebooting. Live monitoring reconnects when it's back.")
                       : a.action == "stop" ? String(localized: "\(a.vpnLabel) on \(a.server): stopped.")
                       : a.action == "start" ? String(localized: "\(a.vpnLabel) on \(a.server): started.")
                       : String(localized: "\(a.vpnLabel) on \(a.server): restarted.")]
        } else {
            let err = lastLines(out, 2)
            setFailed(code, a.action == "stop" ? String(localized: "\(a.vpnLabel) stop failed: \(err)")
                             : a.action == "start" ? String(localized: "\(a.vpnLabel) start failed: \(err)")
                             : a.action == "restart" ? String(localized: "\(a.vpnLabel) restart failed: \(err)")
                             : a.action == "reboot" ? String(localized: "\(a.server) reboot failed: \(err)")
                             : "\(a.vpnLabel) \(a.action) failed: \(err)")
        }
    }
}


// MARK: - Formatting and views

/// One line describing a device's live connection.
struct LiveLine: View {
    @EnvironmentObject var m: Model
    let name: String
    var body: some View {
        if let text = summary {
            Text(text).font(.caption).foregroundStyle(m.isOnline(name) ? .primary : .secondary)
                .lineLimit(1).truncationMode(.tail)
                .help(portsHelp)
        }
    }

    private var location: String? {
        if let o = m.ovpnLive[name] { return countryOf(o.realIP) }
        if m.wgOnline(name), let ep = m.wgLive[name]?.endpoint { return countryOf(ep) }
        return nil
    }

    /// Each connection: the server port it uses and the device's own address and port.
    private var portsHelp: String {
        var lines: [String] = []
        let ports = m.ports
        func line(_ vpn: String, _ label: String, _ ip: String?, _ port: Int?) {
            let from = ip.flatMap { $0 == "-" ? nil : addressWithPort($0, port) } ?? unknownAddressText()
            let base = ports.text(vpn).map { String(localized: "\(label) to \($0) from \(from)") } ?? String(localized: "\(label) from \(from)")
            lines.append(base + (ip.flatMap(countryOf).map { " (\($0))" } ?? ""))
        }
        if let o = m.ovpnLive[name] { line("openvpn", "OpenVPN", o.realIP, o.port) }
        if m.wgOnline(name), let w = m.wgLive[name] { line("wireguard", "WireGuard", w.endpoint, w.port) }
        if lines.isEmpty, let loc = location { return String(localized: "Connecting from \(loc)") }
        return lines.joined(separator: "\n")
    }

    private func from(_ ip: String?, _ port: Int?) -> String {
        guard let ip, ip != "-" else { return unknownAddressText() }
        let flag = GeoDB.shared.country(ip).map { flagEmoji($0) + " " } ?? ""
        return flag + addressWithPort(ip, port)
    }

    private var summary: String? {
        guard m.lastSnapshot != nil else { return nil }
        var parts: [String] = []
        func conn(_ vpn: String, _ addr: String, since: Date?) -> String {
            if parts.isEmpty {
                if let since { return String(localized: "On \(vpn) from \(addr) since \(since.formatted(date: .omitted, time: .shortened))") }
                return String(localized: "On \(vpn) from \(addr)")
            }
            return String(localized: "and \(vpn) from \(addr)")
        }
        if let o = m.ovpnLive[name] {
            parts.append(conn("OpenVPN", from(o.realIP, o.port), since: o.since))
        }
        if m.wgOnline(name), let w = m.wgLive[name] {
            parts.append(conn("WireGuard", from(w.endpoint, w.port), since: nil))
        }
        if !parts.isEmpty { return parts.joined(separator: clauseSep) }
        if let hs = m.wgLive[name]?.handshake {
            return String(localized: "Last seen \(hs.formatted(.relative(presentation: .named)))")
        }
        if let e = m.events.first(where: { $0.device == name && !$0.connected }) {
            return String(localized: "Disconnected \(e.time.formatted(.relative(presentation: .named)))")
        }
        return String(localized: "Not connected")
    }
}

struct LiveToggle: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var t
    var body: some View {
        Group {
            HStack(spacing: 6) {
                Button { m.setMonitoring(!m.monitoring) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 8, height: 8)
                            .shadow(color: m.liveState == .live ? color.opacity(0.9) : .clear, radius: 4)
                        Text(label)
                    }
                }
                .glassButton()
                .help(m.monitoring ? "Live monitoring of all servers is on. Click to stop." : "Show who is connected, live")
                Button { m.setNotify(!m.notify) } label: {
                    LucideIcon(m.notify ? "bell" : "bell-off")
                }
                .glassButton()
                .disabled(!m.monitoring)
                .help(m.notify ? "Notifications are on for every server. Click to turn off."
                               : "Notifications are off. Click to get a banner when a device connects or disconnects.")
                .accessibilityLabel(m.notify ? "Turn notifications off" : "Turn notifications on")
            }
        }
    }
    private var color: Color {
        switch m.liveState {
        case .live: return t.online
        case .connecting, .retrying: return .orange
        case .off: return .secondary
        }
    }
    private var label: String {
        switch m.liveState {
        case .live: return String(localized: "Live")
        case .connecting: return String(localized: "Connecting")
        case .retrying: return String(localized: "Reconnecting")
        case .off: return m.monitoring ? String(localized: "Live") : String(localized: "Live off")
        }
    }
}

/// OpenVPN / WireGuard (and Reality and add-on VPNs) service state with start, stop, restart, and a server reboot.
struct ServicesBar: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var t
    /// At the right of the server's name, in a wide window: each VPN with its port (the dot says whether it runs),
    /// as wide as it is and no wider. Otherwise a row of its own, with more or less in it as the window allows.
    var inline = false
    var body: some View {
        Group {
            if inline {
                bar(ports: true, compactPorts: true, state: false, inline: true).fixedSize()
            } else {
                // narrower and narrower: without "running" (the dot still shows it), then Ports as an icon, then
                // without each VPN's port (the Ports menu has them), then Power as an icon; never wider than the
                // window (it scrolls as a last resort)
                ViewThatFits(in: .horizontal) {
                    bar(ports: true, compactPorts: false)
                    bar(ports: true, compactPorts: false, state: false)
                    bar(ports: true, compactPorts: true, state: false)
                    bar(ports: false, compactPorts: true, state: false)
                    bar(ports: false, compactPorts: true, state: false, compactPower: true)
                    bar(ports: false, compactPorts: true, state: false, compactPower: true, collapsed: true)
                    ScrollView(.horizontal) { bar(ports: false, compactPorts: true, state: false, compactPower: true, collapsed: true) }
                        .scrollIndicators(.never)
                }
            }
        }
        .disabled(m.busy || m.server.isEmpty)
        .task(id: m.server) { await m.refreshInstanceState(m.server) }
    }

    /// Every VPN service on the server, in order: the built-in ones, then add-on VPNs.
    private var allServices: [(id: String, label: String)] {
        var out: [(String, String)] = [("openvpn", "OpenVPN"), ("wireguard", "WireGuard")]
        if let s = m.services["reality"], s.state != "missing" { out.append(("reality", "Reality")) }
        for a in m.addons where a.isVPN { out.append((a.id, a.name)) }
        return out.filter { m.services[$0.0]?.state != "missing" }
    }

    /// All services as one menu: a dot each, and a submenu each to start, stop or restart it.
    private var collapsedServices: some View {
        let list = allServices
        let running = list.filter { m.services[$0.id]?.state == "active" }.count
        return Menu {
            ForEach(list, id: \.id) { sv in
                let st = m.services[sv.id]
                Menu("\(sv.label): \(stateText(st))") { serviceActions(sv.id, sv.label, st) }
            }
        } label: {
            HStack(spacing: 5) {
                ForEach(list, id: \.id) { sv in Circle().fill(dotColor(m.services[sv.id])).frame(width: 7, height: 7) }
                Text("VPNs").font(.system(size: 13, weight: .semibold)).padding(.leading, 3)
                Text("\(running) of \(list.count) running").font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .fullLabelMenu()
        .padding(.horizontal, 12).frame(height: 28)
        .glassCapsule()
        .help(list.map { "\($0.label): \(stateText(m.services[$0.id]))" }.joined(separator: "\n"))
    }

    @ViewBuilder private func serviceActions(_ vpn: String, _ label: String, _ s: ServiceState?) -> some View {
        if s?.state == "active" {
            Button("Restart \(label)…") { m.confirmService = ServiceAction(server: m.server, vpn: vpn, action: "restart") }
            Button("Stop \(label)…") { m.confirmService = ServiceAction(server: m.server, vpn: vpn, action: "stop") }
        } else {
            Button("Start \(label)") { Task { await m.runService(ServiceAction(server: m.server, vpn: vpn, action: "start")) } }
            Button("Restart \(label)…") { m.confirmService = ServiceAction(server: m.server, vpn: vpn, action: "restart") }
        }
    }

    private func bar(ports: Bool, compactPorts: Bool, state: Bool = true, compactPower: Bool = false, collapsed: Bool = false, inline: Bool = false) -> some View {
        HStack(spacing: 8) {
            Group {
                HStack(spacing: 8) {
                  if collapsed {
                    collapsedServices
                  } else {
                    serviceMenu("openvpn", "OpenVPN", port: ports, state: state)
                    serviceMenu("wireguard", "WireGuard", port: ports, state: state)
                    if let s = m.services["reality"], s.state != "missing" { serviceMenu("reality", "Reality", port: ports, state: state) }
                    ForEach(m.addons.filter(\.isVPN)) { a in serviceMenu(a.id, a.name, port: ports, state: state) }
                  }
                    Button { m.addonsTarget = PortsTarget(server: m.server) } label: { LucideIcon("plus", label: String(localized: "Add a VPN or service")) }
                        .glassButton()
                        .help("Add a VPN or service to \(m.server): Hysteria2, Shadowsocks 2022, TUIC, AdGuard Home, fail2ban, your own script…")
                }
            }
            if !inline { Spacer(minLength: 8) }
            PortsMenu(compact: compactPorts)
            Menu {
                let all = allServices.count > 2 ? String(localized: "All VPNs") : String(localized: "Both VPNs")
                Button("Restart \(all)…") { m.confirmService = ServiceAction(server: m.server, vpn: "all", action: "restart") }
                Button("Stop \(all)…") { m.confirmService = ServiceAction(server: m.server, vpn: "all", action: "stop") }
                Button("Start \(all)") { Task { await m.runService(ServiceAction(server: m.server, vpn: "all", action: "start")) } }
                    .disabled(allServices.allSatisfy { m.services[$0.id]?.state == "active" })
                // services that add-ons brought (AdGuard Home, fail2ban, Netdata…): the same three
                let extras = m.addons.filter { a in !a.isVPN && m.services[a.id].map { $0.state != "missing" } == true }
                if !extras.isEmpty {
                    Divider()
                    ForEach(extras) { a in
                        Menu("\(a.name): \(stateText(m.services[a.id]))") { serviceActions(a.id, a.name, m.services[a.id]) }
                    }
                }
                Divider()
                Button("Reboot Server…") { m.confirmService = ServiceAction(server: m.server, vpn: "reboot", action: "reboot") }
                if let provider = m.provider(m.server) {
                    let st = m.instanceStates[m.server]
                    Divider()
                    Button("Stop Server…") { Task { await m.askWithPlan(ServiceAction(server: m.server, vpn: "instance", action: "stop")) } }
                        .disabled(st?.isDown == true || st?.state == "pending")
                    Button("Start Server") { Task { await m.powerServer(m.server, start: true) } }
                        // (without a key or token the state isn't known, but a live connection says it's up)
                        .disabled(st?.isRunning == true || st?.state == "pending" || st?.state == "stopping" || m.watchers[m.server]?.link == .live)
                    if provider == .lightsail, st?.staticIP == false {
                        Divider()
                        Button("Make IP Static…") { Task { await m.askWithPlan(ServiceAction(server: m.server, vpn: "staticip", action: "static")) } }
                            .disabled(st?.isRunning != true)
                    }
                    Divider()
                    Button(provider == .lightsail ? String(localized: "Open the Lightsail Console") : String(localized: "Open the \(provider.label) Console")) { Task { await m.openConsole(m.server) } }
                }
            } label: {
                if compactPower { LucideIcon("power", label: String(localized: "Power")) }
                else { Label("Power", lucide: "power").font(.system(size: 13, weight: .semibold)) }
            }
            .fullLabelMenu()
            .padding(.horizontal, 12).frame(height: 28)
            .glassCapsule()
            .help(m.provider(m.server) != nil ? "Start, stop or restart the VPNs; reboot, stop or start the server"
                                          : "Start, stop or restart the VPNs, or reboot the server")
        }
    }


    @ViewBuilder private func serviceMenu(_ vpn: String, _ label: String, port: Bool, state: Bool = true) -> some View {
        let s = m.services[vpn]
        if s?.state != "missing" {
            Menu {
                serviceActions(vpn, label, s)
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(dotColor(s)).frame(width: 8, height: 8)
                        .shadow(color: s?.state == "active" ? t.online.opacity(0.8) : .clear, radius: 3)
                    Text(label).font(.system(size: 13, weight: .semibold))
                    if state { Text(stateText(s)).font(.system(size: 13)).foregroundStyle(.secondary) }
                    if port, let p = m.ports.text(vpn) {
                        Text(p).font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .fullLabelMenu()
            .padding(.horizontal, 12).frame(height: 28)
            .glassCapsule(tint: s?.state == "failed" ? .red : nil)
            .help(serviceHelp(vpn, label, s))
            .accessibilityValue(stateText(s))
        }
    }

    private func serviceHelp(_ vpn: String, _ label: String, _ s: ServiceState?) -> String {
        var t = s?.since.map { String(localized: "\(label) running since \($0.formatted(date: .abbreviated, time: .shortened))") } ?? String(localized: "\(label) service")
        if let p = m.ports.text(vpn) { t += "\n" + String(localized: "Listens on \(p); the server's firewall must allow it.") }
        return t
    }

    private func dotColor(_ s: ServiceState?) -> Color {
        switch s?.state {
        case "active": return t.online
        case "failed": return .red
        case nil: return .secondary
        default: return .orange
        }
    }
    private func stateText(_ s: ServiceState?) -> String {
        switch s?.state {
        case "active": return String(localized: "running", comment: "service state, lowercase")
        case "inactive": return String(localized: "stopped", comment: "service state, lowercase")
        case "failed": return String(localized: "failed", comment: "service state, lowercase")
        case nil: return m.monitoring ? String(localized: "checking", comment: "service state, lowercase") : String(localized: "unknown", comment: "service state, lowercase")
        case let x?: return x
        }
    }
}

struct ActivityView: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var t
    var tall = false
    /// The column beside the devices in a wide window: the time, a dot and what happened, newest first.
    var side = false

    /// A connect/disconnect or a limit event, merged into one list by time.
    private enum Item: Identifiable {
        case live(LiveEvent), usage(UsageEvent)
        var id: UUID { switch self { case .live(let e): return e.id; case .usage(let e): return e.id } }
        var time: Date { switch self { case .live(let e): return e.time; case .usage(let e): return e.time } }
    }
    private var items: [Item] {
        (m.events.map(Item.live) + m.limitEvents.map(Item.usage)).sorted { $0.time > $1.time }
    }

    var body: some View {
        if side {
            sideColumn
        } else if m.activityCount == 0 {
            VStack(alignment: .leading, spacing: 10) {
                Text(m.monitoring ? "Connects, disconnects and usage-limit alerts show up here while VPN Sync is running." : "Turn on Live to see connects, disconnects and usage-limit alerts.")
                    .font(.callout).foregroundStyle(.secondary)
                if tall { reportButton }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if tall { HStack(spacing: 12) { lastHour; reportButton } }
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        let latest = latestEventIDs, latestLimit = latestLimitIDs
                        ForEach(items) { item in
                            switch item {
                            case .live(let e): liveRow(e, latest: latest.contains(e.id))
                            case .usage(let e): limitRow(e, latest: latestLimit.contains(e.id))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollFade(tall ? 28 : 14)
                .frame(maxHeight: tall ? .infinity : 104)
            }
        }
    }

    private var sideColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Activity").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if m.activityCount == 0 {
                Text(m.monitoring ? "Connects, disconnects and usage-limit alerts show up here while VPN Sync is running." : "Turn on Live to see connects, disconnects and usage-limit alerts.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { sideRow($0) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollFade(14)
                .frame(maxHeight: .infinity)
            }
            reportButton
        }
        .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(t.well)
    }

    @ViewBuilder private func sideRow(_ item: Item) -> some View {
        // (12:10 on a 24-hour clock, 12:10 PM on the other)
        let time = item.time.formatted(date: .omitted, time: .shortened)
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(time).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.tertiary)
                .frame(width: time.count > 5 ? 58 : 38, alignment: .leading)
            switch item {
            case .live(let e):
                sideDot(e.connected ? t.online : Color(hex: 0x8A87A8))
                (Text(verbatim: m.deviceLabel(e.device) ?? e.device).fontWeight(.semibold) + Text(verbatim: " ")
                 + Text(e.connected ? "connected" : "disconnected") + Text(verbatim: " ")
                 + Text(e.ip == "-" ? String(localized: "on \(e.vpn)") : String(localized: "on \(e.vpn) from \(withFlag(e.ip))")).foregroundStyle(.secondary))
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    .help(countryOf(e.ip) ?? "")
            case .usage(let e):
                sideDot(limitIcon(e.kind).1)
                (Text(verbatim: m.deviceLabel(e.device) ?? e.device).fontWeight(.semibold) + Text(verbatim: " ") + Text(verbatim: e.text)
                 + Text(verbatim: e.detail.isEmpty ? "" : " " + e.detail).foregroundStyle(.secondary))
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    .contextMenu { LimitMenuItems(m: m, server: m.server, name: e.device) }
            }
        }
    }

    private func sideDot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 0.5 }
    }

    /// What's recorded on the server, also while VPN Sync was closed.
    private var reportButton: some View {
        Button("24-Hour Report…") { m.reportTarget = ReportTarget(server: m.server) }
            .controlSize(.small).glassButton().fixedSize()
            .help("Connects, drops and why, for every device on \(m.server)")
    }

    private func timeText(_ d: Date) -> some View {
        Text(d.formatted(date: .omitted, time: .standard))
            .font(.system(.caption, design: .rounded)).monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 70, alignment: .leading)
    }

    private func liveRow(_ e: LiveEvent, latest: Bool) -> some View {
        HStack(spacing: 10) {
            timeText(e.time)
            Circle().fill(e.connected ? t.online : Color.secondary.opacity(0.6)).frame(width: 7, height: 7)
                .frame(width: 12)
            DeviceTitle(name: e.device, label: m.deviceLabel(e.device), size: 13)
            Text(e.connected ? "connected" : "disconnected").font(.callout)
            Text(e.ip == "-" ? String(localized: "on \(e.vpn)") : String(localized: "on \(e.vpn) from \(withFlag(e.ip))")).font(.callout).foregroundStyle(.secondary)
                .help(countryOf(e.ip) ?? "")
            Spacer()
            // the device's speed now, on its newest event only, while it's online
            if latest && m.isOnline(e.device) {
                Sparkline(history: m.deviceHistory(e.device), name: e.device, width: 70, height: 20)
            }
        }
        .frame(minHeight: 20)
    }

    private func limitIcon(_ k: UsageEvent.Kind) -> (String, Color) {
        switch k {
        case .nearing: return ("gauge", .orange)
        case .reached: return ("gauge", .red)
        case .paused: return ("pause", .orange)
        case .resumed: return ("circle-check", t.online)
        case .limitSet, .limitRemoved: return ("gauge", .secondary)
        }
    }

    private func limitRow(_ e: UsageEvent, latest: Bool) -> some View {
        let (icon, color) = limitIcon(e.kind)
        return HStack(spacing: 10) {
            timeText(e.time)
            LucideIcon(icon, size: 11).foregroundStyle(color).frame(width: 12)
            DeviceTitle(name: e.device, label: m.deviceLabel(e.device), size: 13)
            Text(e.text).font(.callout).lineLimit(1).layoutPriority(1)
            if !e.detail.isEmpty {
                Text(e.detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1).truncationMode(.tail)
                    .help(e.detail)
            }
            Spacer(minLength: 6)
            // pause/resume and the limit, on the device's newest limit event
            if latest {
                if let p = m.pauseInfo(e.device) { PausedBadge(info: p) }
                Menu {
                    LimitMenuItems(m: m, server: m.server, name: e.device)
                } label: { LucideIcon("ellipsis", size: 13, label: String(localized: "Limit options for \(e.device)")).foregroundStyle(.secondary).frame(width: 18, height: 18) }
                    .fullLabelMenu()
                    .disabled(m.busy)
                    .accessibilityLabel("Limit options for \(e.device)")
                    .frame(width: 18, height: 18)
            }
        }
        .frame(minHeight: 20)
        .contextMenu { LimitMenuItems(m: m, server: m.server, name: e.device) }
    }

    /// Newest limit event per device.
    private var latestLimitIDs: Set<UUID> {
        var seen = Set<String>(), ids = Set<UUID>()
        for e in m.limitEvents where !seen.contains(e.device) { seen.insert(e.device); ids.insert(e.id) }
        return ids
    }

    /// Newest event per device (events are newest first).
    private var latestEventIDs: Set<UUID> {
        var seen = Set<String>(), ids = Set<UUID>()
        for e in m.events where !seen.contains(e.device) { seen.insert(e.device); ids.insert(e.id) }
        return ids
    }

    // MARK: last hour strip

    private struct Bucket: Identifiable { let minute: Date; let connects: Int; let disconnects: Int; var id: Date { minute } }

    private var buckets: [Bucket] {
        let cal = Calendar.current
        let now = Date()
        var c: [Date: (Int, Int)] = [:]
        for e in m.events where now.timeIntervalSince(e.time) <= 3600 {
            let minute = cal.dateInterval(of: .minute, for: e.time)?.start ?? e.time
            var v = c[minute] ?? (0, 0)
            if e.connected { v.0 += 1 } else { v.1 += 1 }
            c[minute] = v
        }
        return c.map { Bucket(minute: $0.key, connects: $0.value.0, disconnects: $0.value.1) }.sorted { $0.minute < $1.minute }
    }

    private var lastHour: some View {
        let b = buckets
        let connects = b.reduce(0) { $0 + $1.connects }, disconnects = b.reduce(0) { $0 + $1.disconnects }
        let top = max(b.map { max($0.connects, $0.disconnects) }.max() ?? 1, 1)
        let end = Date(), start = end.addingTimeInterval(-3600)
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Last hour").font(.system(.callout, design: .rounded).weight(.semibold))
                HStack(spacing: 10) {
                    legend(TrafficColor.online(t.dark), connects == 1 ? String(localized: "\(connects) connect") : String(localized: "\(connects) connects"))
                    legend(Color.secondary.opacity(0.6), disconnects == 1 ? String(localized: "\(disconnects) disconnect") : String(localized: "\(disconnects) disconnects"))
                }
            }
            .fixedSize()
            Chart {
                ForEach(b) { x in
                    if x.connects > 0 {
                        BarMark(x: .value("Minute", x.minute, unit: .minute), y: .value("Connects", x.connects))
                            .foregroundStyle(TrafficColor.online(t.dark))
                    }
                    if x.disconnects > 0 {
                        BarMark(x: .value("Minute", x.minute, unit: .minute), y: .value("Disconnects", -x.disconnects))
                            .foregroundStyle(Color.secondary.opacity(0.6))
                    }
                }
                RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.primary.opacity(0.15)).lineStyle(StrokeStyle(lineWidth: 0.5))
            }
            .chartXScale(domain: start...end)
            .chartYScale(domain: -Double(top)...Double(top))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 30)
            .help("Connects (above) and disconnects (below) per minute, last hour")
            .accessibilityLabel("Last hour: \(connects) connects, \(disconnects) disconnects")
        }
        .padding(.bottom, 4)
    }

    private func legend(_ c: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(c).frame(width: 10, height: 4)
            Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

extension Array where Element == ServerPort {
    /// The VPNs to list: OpenVPN, WireGuard and Reality, then the add-on VPNs found in the ports, then SSH.
    var listed: [String] {
        let builtin = ["openvpn", "wireguard", "reality"]
        let addons = Set(map(\.vpn)).subtracting(builtin + ["home", "relay", "ssh", "ssh2"]).sorted { portLabel($0).localizedStandardCompare(portLabel($1)) == .orderedAscending }
        return builtin + addons + ["home", "relay", "ssh", "ssh2"]
    }
}

/// Every port the server listens on, and the address and port each connected device comes from.
struct PortsMenu: View {
    @EnvironmentObject var m: Model
    var compact = false
    var body: some View {
        Menu {
            Section("\(m.server) listens on") {
                if m.ports.isEmpty {
                    Text(m.monitoring ? "Waiting for the server…" : "Turn on Live to see them")
                } else {
                    ForEach(m.ports.listed, id: \.self) { vpn in
                        if let p = m.ports.text(vpn) { Text("\(portLabel(vpn))   \(p)") }
                    }
                }
            }
            Section(reachTitle) {
                ReachRows(server: m.server)
                Button("Check Now") { Task { await m.checkReach(m.server) } }
            }
            Section("Connected devices") {
                let rows = deviceRows
                if rows.isEmpty { Text(m.lastSnapshot == nil ? "Not known yet" : "None connected") }
                ForEach(rows, id: \.self) { Text($0) }
            }
            if !m.ports.isEmpty {
                Divider()
                Button("Change Ports…") { m.portsTarget = PortsTarget(server: m.server) }
                    .disabled(!m.ports.contains { $0.vpn == "openvpn" || $0.vpn == "wireguard" })
                Button("Copy Ports") {
                    let text = m.ports.listed.compactMap { v in m.ports.text(v).map { "\(portLabel(v)): \($0)" } }
                    Outside.copy(text.joined(separator: "\n"))
                }
                if let provider = m.provider(m.server) {
                    Button(provider == .lightsail ? String(localized: "Allow Them in the Lightsail Firewall") : String(localized: "Allow Them in the \(provider.label) Firewall")) {
                        Task { await m.openFirewall(m.server) }
                    }.disabled(m.busy)
                }
            }
        } label: {
            if compact { LucideIcon("shield", label: String(localized: "Ports")) }
            else { Label("Ports", lucide: "shield").font(.system(size: 13, weight: .semibold)) }
        }
        .fullLabelMenu()
        .padding(.horizontal, 12).frame(height: 28)
        .glassCapsule()
        .help("The ports \(m.server) listens on, and where each connected device comes from")
    }

    private var reachTitle: String {
        guard let r = m.reach[m.server] else { return String(localized: "From this network") }
        return String(localized: "From \(r.network), \(r.time.formatted(.relative(presentation: .named)))")
    }

    /// "laptop: WireGuard (UDP 443) from 203.0.113.5:51234"
    private var deviceRows: [String] {
        let ports = m.ports
        return m.allDeviceNames.filter { m.isOnline($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.flatMap { n -> [String] in
            var out: [String] = []
            let who = m.fullTitle(n)
            func add(_ vpn: String, _ ip: String?, _ port: Int?) {
                let from = ip.flatMap { $0 == "-" ? nil : addressWithPort($0, port) } ?? unknownAddressText()
                out.append(ports.text(vpn).map { String(localized: "\(who): \(portLabel(vpn)) (\($0)) from \(from)") }
                           ?? String(localized: "\(who): \(portLabel(vpn)) from \(from)"))
            }
            if let o = m.ovpnLive[n] { add("openvpn", o.realIP, o.port) }
            if m.wgOnline(n), let w = m.wgLive[n] { add("wireguard", w.endpoint, w.port) }
            return out
        }
    }
}

/// Placeholder for a device whose address the server did not report.
func unknownAddressText() -> String { String(localized: "an unknown address") }
