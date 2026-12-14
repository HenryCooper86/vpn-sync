// Blocking alerts: every 5 minutes, and whenever the network changes, VPN Sync sends a real
// handshake to each VPN port of every server over this Mac's Wi-Fi or Ethernet (not through a
// connected VPN). A port that stops answering while the server's other ports still do is being
// blocked on the way: VPN Sync says which, and which VPN still gets through.
import SwiftUI
import Network

extension Model {
    /// The probe keys and the ports, from CONFIG_DIR/NAME.probe (vpn-sync probe-info), fetched again
    /// when missing or a day old.
    func probeSetup(_ s: String) async -> (ProbeKeys, [ServerPort])? {
        let f = configDir.appendingPathComponent("\(s).probe")
        let age = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date
        if age == nil || Date().timeIntervalSince(age!) > 86400 {
            let (code, _) = await runCLI(["probe-info", s], quiet: true)
            if code != 0 && age == nil { return nil }
        }
        guard let text = try? String(contentsOf: f, encoding: .utf8) else { return nil }
        var ports = ServerPort.parse(text)
        if let live = watchers[s]?.ports, !live.isEmpty { ports = live }
        ports.removeAll { $0.vpn == "ssh2" }       // not a VPN: nothing to say about it when it's closed
        // a server reached through another one has no public SSH
        if !(configValue("JUMP", server: s) ?? "").isEmpty { ports.removeAll { $0.vpn == "ssh" } }
        return (ProbeKeys(text: text), ports)
    }

    func checkReach(_ s: String) async {
        guard !reachRunning.contains(s) else { return }
        if instanceStates[s]?.isRunning == false { reach[s] = nil; return }
        reachRunning.insert(s); defer { reachRunning.remove(s) }
        let ipFile = configDir.appendingPathComponent("\(s).last-ip")
        guard let host = (try? String(contentsOf: ipFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty, let (keys, ports) = await probeSetup(s), !ports.isEmpty else { return }
        let r = await Prober.run(host: host, ports: ports, keys: keys)
        guard servers.contains(s) else { return }        // renamed or removed meanwhile
        let network = reach[s]?.network
        reach[s] = r
        reachLog(s).append(r) { self.reachStopped(s, $0) }     // for the 24-hour report
        if let network, network != r.network {
            // another network: what was silent on the old one says nothing about this one
            reachMisses[s] = nil; reachLastMiss[s] = nil; reachAlerted[s] = nil; reachDismissed[s] = nil; reachNotified[s] = nil
        }
        alertReach(s, r)
    }

    /// After a sleep or a change of network, vpn-sync's shared SSH connections (ControlMaster sockets in
    /// /tmp/vpnsync-UID) may be dead but still in use: the next command waits about 40 s for the keepalive to give up,
    /// and the live view keeps its old numbers as "Live". They take nothing new from here on (`ssh -O stop`: what runs
    /// on one, from here or a terminal, goes on to its end), so the next command connects anew, and so do the watchers.
    func resetSharedConnections() async {
        guard !resettingConnections else { return }
        resettingConnections = true; defer { resettingConnections = false }
        let left = await Task.detached { Self.leaveSharedSockets() }.value
        Log.live.info("shared connections left: \(left, privacy: .public)")
        for s in Array(watchers.keys) { restartWatcher(s) }
    }

    nonisolated private static func leaveSharedSockets() -> Int {
        let dir = "/tmp/vpnsync-\(getuid())"
        let fm = FileManager.default
        var n = 0
        for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
            let path = "\(dir)/\(name)"
            guard (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeSocket else { continue }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            p.arguments = ["-F", "/dev/null", "-O", "stop", "-o", "ControlPath=\(path)", "vpn-sync"]
            p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil { p.waitUntilExit(); n += 1 }
        }
        return n
    }

    /// Stopped VPNs don't count as blocked.
    func reachStopped(_ s: String, _ vpn: String) -> Bool {
        guard let st = watchers[s]?.services[vpn]?.state else { return false }
        return st != "active"
    }

    /// The server itself says the VPN is running. Without that (Live off, not connected yet) a
    /// silent port may just be a stopped VPN, so it isn't called blocked.
    private func reachRunning(_ s: String, _ vpn: String) -> Bool { watchers[s]?.services[vpn]?.state == "active" }

    /// Every server now, every 5 minutes, and on every debounced network change.
    func watchReach() {
        guard reachTask == nil, ProcessInfo.processInfo.environment["VPNSYNC_HOME"] == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            // the kind of network, not the VPN tunnels on top of it (a VPN switching on isn't a new network)
            let key = path.availableInterfaces.filter { $0.type != .other && $0.type != .loopback }
                .map { "\($0.type):\($0.name)" }.sorted().joined(separator: ",")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.networkOnline = online
                self.pathCheckTask?.cancel()
                // (offline in between, as between two Wi-Fi networks on the same interface, counts as another one)
                guard online else { self.lastPathKey = ""; return }
                // (kept until it's done: the next update, of the same network, cancels this one's wait)
                if self.lastPathKey != nil && self.lastPathKey != key { self.networkMoved = true }
                self.lastPathKey = key
                self.pathCheckTask = Task { @MainActor [weak self] in
                    // Debounce rapid network/VPN toggles so we only probe once the route settles.
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    if let self, self.networkMoved, !Task.isCancelled, self.networkOnline { self.networkMoved = false; await self.resetSharedConnections() }
                    guard let self, !Task.isCancelled, self.networkOnline, !self.inWakeGrace else { return }
                    for s in self.servers { await self.checkReach(s) }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "reach.path"))
        pathMonitor = monitor
        reachTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)    // after the first connections settle
            while !Task.isCancelled {
                guard let self else { return }
                if self.networkOnline, !self.inWakeGrace {
                    for s in self.servers { await self.checkReach(s) }
                }
                try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
            }
        }
    }

    /// A notification when a VPN port stops answering twice in a row (at least 30s apart), with a 30m per-port cooldown.
    private func alertReach(_ s: String, _ r: ProbeReport) {
        let now = Date()
        let silentNow = Set(r.silent.filter { reachRunning(s, $0.vpn) }.map(\.id))
        var counts = reachMisses[s] ?? [:]
        var lastMiss = reachLastMiss[s] ?? [:]
        for p in r.probes where p.vpn != "ssh" {
            if silentNow.contains(p.id) {
                // Only count a second miss if at least 30s passed since the previous miss (avoids momentary blips).
                if let prev = lastMiss[p.id], now.timeIntervalSince(prev) < 30 {
                    counts[p.id] = max(counts[p.id] ?? 1, 1)
                } else {
                    counts[p.id] = (counts[p.id] ?? 0) + 1
                    lastMiss[p.id] = now
                }
            } else {
                counts[p.id] = 0
                lastMiss.removeValue(forKey: p.id)
            }
        }
        reachMisses[s] = counts
        reachLastMiss[s] = lastMiss
        let blocked = Set(counts.filter { $0.value >= 2 }.keys)
        // a closed banner stays closed until its port answers again (or the network changes)
        let dismissed = (reachDismissed[s] ?? []).intersection(blocked)
        reachDismissed[s] = dismissed
        let before = (reachAlerted[s] ?? []).union(dismissed)
        reachAlerted[s] = blocked.subtracting(dismissed)
        // "answers again" is only for a "doesn't answer" the user was shown
        var shown = (reachNotified[s] ?? []).intersection(blocked.union(r.probes.filter { $0.result.ok }.map(\.id)))
        guard notify, networkOnline, !inWakeGrace else { reachNotified[s] = shown; return }
        var times = reachAlertTime[s] ?? [:]
        let newly = r.probes.filter { p in
            blocked.contains(p.id) && !before.contains(p.id)
                && (times[p.id].map { now.timeIntervalSince($0) >= 1800 } ?? true)
        }
        if !newly.isEmpty {
            for p in newly { times[p.id] = now; shown.insert(p.id) }
            reachAlertTime[s] = times
            let names = ListFormatter.localizedString(byJoining: newly.map(label))
            let workingWithMs = workingDetailed(r, blocked: blocked)
            Notifier.shared.postInfo(
                id: "\(s)/reach",
                title: String(localized: "\(names) doesn't answer"),
                subtitle: "\(s) · \(r.network)",
                body: getsThrough(workingWithMs, server: s),
                sound: true,
                cooldown: 1800
            )
        }
        let back = r.probes.filter { shown.contains($0.id) && $0.result.ok }
        shown.subtract(back.map(\.id))
        reachNotified[s] = shown
        if !back.isEmpty {
            let details = back.map { p -> String in
                if case .answered(let ms) = p.result { return "\(label(p)) (\(ms) ms)" }
                return label(p)
            }
            Notifier.shared.postInfo(
                id: "\(s)/reach",
                title: String(localized: "\(ListFormatter.localizedString(byJoining: back.map(label))) answers again"),
                subtitle: "\(s) · \(r.network)",
                body: String(localized: "Verified on \(r.network): \(ListFormatter.localizedString(byJoining: details))."),
                cooldown: 600
            )
        }
    }

    /// Working VPNs formatted with latency for detailed reachability alerts.
    private func workingDetailed(_ r: ProbeReport, blocked: Set<String>) -> [String] {
        let partly = Set(r.probes.filter { blocked.contains($0.id) }.map(\.vpn))
        var best: [String: (label: String, ms: Int)] = [:]
        for p in r.probes where p.vpn != "ssh" {
            guard case .answered(let ms) = p.result else { continue }
            let name = partly.contains(p.vpn) ? "\(portLabel(p.vpn)) \(p.proto.uppercased()) \(p.port)" : portLabel(p.vpn)
            if let cur = best[name], cur.ms <= ms { continue }
            best[name] = (name, ms)
        }
        return best.values.sorted { $0.ms < $1.ms }.map { "\($0.label) (\($0.ms) ms)" }
    }

    /// The VPNs that answer. One that has another port blocked is named with the port that works.
    func working(_ r: ProbeReport, blocked: Set<String>) -> [String] {
        let partly = Set(r.probes.filter { blocked.contains($0.id) }.map(\.vpn))
        return Array(Set(r.probes.filter { $0.vpn != "ssh" && $0.result.ok }.map {
            partly.contains($0.vpn) ? "\(portLabel($0.vpn)) \($0.proto.uppercased()) \($0.port)" : portLabel($0.vpn)
        })).sorted()
    }

    /// "This network may be blocking it. OpenVPN still gets through: use that profile for now."
    func getsThrough(_ working: [String], server s: String) -> String {
        if working.isEmpty { return String(localized: "This network may be blocking it. No other VPN on \(s) answers either.") }
        let list = ListFormatter.localizedString(byJoining: working)
        return working.count == 1
            ? String(localized: "This network may be blocking it. \(list) still gets through: use that profile for now.")
            : String(localized: "This network may be blocking it. \(list) still get through: use one of those profiles for now.")
    }

    /// "WireGuard (UDP 443)"
    func label(_ p: PortProbe) -> String { "\(portLabel(p.vpn)) (\(p.proto.uppercased()) \(p.port))" }
}

/// One line per port: "WireGuard UDP 443 — answers, 113 ms".
struct ReachRows: View {
    @EnvironmentObject var m: Model
    let server: String
    var body: some View {
        if let r = m.reach[server] {
            ForEach(r.probes) { p in Text(line(p)) }
        } else {
            Text("Not checked yet")
        }
    }
    private func line(_ p: PortProbe) -> String {
        let port = "\(portLabel(p.vpn)) \(p.proto.uppercased()) \(p.port)"
        switch p.result {
        case .answered(let ms): return String(localized: "\(port): answers, \(ms) ms")
        case _ where p.vpn != "ssh" && m.reachStopped(server, p.vpn): return String(localized: "\(port): not running")
        case .noAnswer: return String(localized: "\(port): no answer")
        case .refused: return String(localized: "\(port): refused")
        case .failed(let why): return String(localized: "\(port): not checked (\(why))")
        }
    }
}

/// The small × that closes a notice (what it said comes back only when it's true again).
struct CloseNoticeButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) { LucideIcon("x", size: 12).padding(4).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help("Close").accessibilityLabel(Text("Close"))
    }
}

/// Above the device list when a VPN port doesn't answer from this network.
struct ReachBanner: View {
    @EnvironmentObject var m: Model
    let server: String
    var body: some View {
        let blocked = (m.reach[server]?.probes ?? []).filter { (m.reachAlerted[server] ?? []).contains($0.id) }
        if let r = m.reach[server], !blocked.isEmpty {
            HStack(spacing: 12) {
                LucideIcon("shield-alert", size: 16).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(ListFormatter.localizedString(byJoining: blocked.map(m.label))) doesn't answer from \(r.network)")
                        .font(.callout.weight(.semibold))
                    Text(m.getsThrough(m.working(r, blocked: Set(blocked.map(\.id))), server: server))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    NetworkHint(server: server)
                }
                Spacer()
                Button("Check Again") { Task { await m.checkReach(server) } }
                CloseNoticeButton { m.reachDismissed[server, default: []].formUnion(m.reachAlerted[server] ?? []); m.reachAlerted[server] = nil }
            }
            .padding(12)
            .glassPanel(16)
        }
    }
}

/// Speed test (vpn-sync speed): latency, download and upload over the network (or the jump) and
/// through the VPN this Mac is on, with each VPN's handshake time from the reachability check.
struct SpeedCard: View {
    @EnvironmentObject var m: Model
    let server: String
    @State private var rows: [Row] = []
    @State private var running = false
    @State private var error: String?
    @State private var when: Date?

    struct Row: Hashable { var label: String; var rtt: Int; var down: Double; var up: Double }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Speed test").font(.system(.callout, design: .rounded).weight(.semibold))
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button(running ? "Testing…" : rows.isEmpty ? "Run" : "Run Again") { Task { await run() } }
                    .disabled(running)
            }
            if !rows.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Text("Path"); Text("Latency"); Text("Download"); Text("Upload")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(rows, id: \.self) { r in
                        GridRow {
                            Text(pathLabel(r.label))
                            Text("\(r.rtt) ms").monospacedDigit()
                            Text(mbit(r.down)).monospacedDigit()
                            Text(mbit(r.up)).monospacedDigit()
                        }
                        .font(.callout)
                    }
                }
            }
            if let r = m.reach[server], r.anyAnswered {
                let vpns = r.probes.filter { $0.vpn != "ssh" }
                Text(String(localized: "Handshake from \(r.network): ") + vpns.map { p -> String in
                    switch p.result {
                    case .answered(let ms): return "\(portLabel(p.vpn)) \(p.proto.uppercased()) \(p.port) \(ms) ms"
                    case .failed: return String(localized: "\(portLabel(p.vpn)) \(p.proto.uppercased()) \(p.port) not checked")
                    default: return String(localized: "\(portLabel(p.vpn)) \(p.proto.uppercased()) \(p.port) no answer")
                    }
                }.joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            Text(rows.isEmpty
                 ? String(localized: "Measures the way to \(server) from this Mac: over your network, and through its VPN when this Mac is connected to one. Uses about 20 MB down and 10 MB up per path.")
                 : String(localized: "Over SSH, one connection, so a VPN app with several connections can do better. \(when?.formatted(date: .omitted, time: .shortened) ?? "")"))
                .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
        .onChange(of: server) { rows = []; error = nil }
    }

    private func pathLabel(_ l: String) -> String {
        switch l {
        case "network": return String(localized: "Your network")
        case "jump": return String(localized: "Through \(configValue("JUMP", server: server) ?? "the jump server")")
        default: return String(localized: "Through \(portLabel(l))")
        }
    }

    private func mbit(_ bps: Double) -> String { String(format: "%.0f Mbit/s", bps * 8 / 1_000_000) }

    private func run() async {
        running = true; error = nil
        defer { running = false }
        let srv = server       // the card may be shown for another server by the time it finishes
        let (code, out) = await m.runCLI(["speed", srv, "--mb", "20"], quiet: true)
        guard srv == server else { return }
        rows = out.split(separator: "\n").compactMap { l in
            let f = l.split(separator: "\t").map(String.init)
            guard f.count == 5, f[0] == "SPEED", let rtt = Int(f[2]), let d = Double(f[3]), let u = Double(f[4]) else { return nil }
            return Row(label: f[1], rtt: rtt, down: d, up: u)
        }
        when = Date()
        if code != 0 || rows.isEmpty { error = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "") }
        await m.checkReach(srv)
    }
}
