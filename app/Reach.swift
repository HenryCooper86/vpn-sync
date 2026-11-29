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
        var ports: [ServerPort] = text.split(separator: "\n").compactMap { l in
            let x = l.split(separator: "\t")
            guard x.count == 4, x[0] == "PORT", let n = Int(x[3]) else { return nil }
            return ServerPort(vpn: String(x[1]), proto: String(x[2]), port: n)
        }
        if let live = watchers[s]?.ports, !live.isEmpty { ports = live }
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
        reach[s] = r
        alertReach(s, r)
    }

    /// Stopped VPNs don't count as blocked.
    func reachStopped(_ s: String, _ vpn: String) -> Bool {
        guard let st = watchers[s]?.services[vpn]?.state else { return false }
        return st != "active"
    }

    /// Every server now, every 5 minutes, and on every network change.
    func watchReach() {
        guard reachTask == nil, ProcessInfo.processInfo.environment["VPNSYNC_HOME"] == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                // let the new network settle, then check everything again
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self else { return }
                for s in self.servers { await self.checkReach(s) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "reach.path"))
        pathMonitor = monitor
        reachTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)    // after the first connections settle
            while !Task.isCancelled {
                guard let self else { return }
                for s in self.servers { await self.checkReach(s) }
                try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
            }
        }
    }

    /// A notification when a VPN port stops answering twice in a row (and when it's back).
    private func alertReach(_ s: String, _ r: ProbeReport) {
        let silentNow = Set(r.silent.filter { !reachStopped(s, $0.vpn) }.map(\.id))
        var counts = reachMisses[s] ?? [:]
        for p in r.probes where p.vpn != "ssh" { counts[p.id] = silentNow.contains(p.id) ? (counts[p.id] ?? 0) + 1 : 0 }
        reachMisses[s] = counts
        let blocked = Set(counts.filter { $0.value >= 2 }.keys)
        let before = reachAlerted[s] ?? []
        reachAlerted[s] = blocked
        guard limitAlerts || notify else { return }
        let working = Array(Set(r.probes.filter { $0.vpn != "ssh" && $0.result.ok }.map { portLabel($0.vpn) })).sorted()
        let newly = r.probes.filter { blocked.contains($0.id) && !before.contains($0.id) }
        if !newly.isEmpty {
            let names = ListFormatter.localizedString(byJoining: newly.map(label))
            Notifier.shared.postInfo(id: "\(s)/reach", title: String(localized: "\(names) on \(s) doesn't answer from \(r.network)"),
                body: getsThrough(working, server: s))
        }
        let back = r.probes.filter { before.contains($0.id) && $0.result.ok }
        if !back.isEmpty {
            Notifier.shared.postInfo(id: "\(s)/reach", title: String(localized: "\(ListFormatter.localizedString(byJoining: back.map(label))) on \(s) answers again"),
                                     body: String(localized: "From \(r.network)."))
        }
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

/// Above the device list when a VPN port doesn't answer from this network.
struct ReachBanner: View {
    @EnvironmentObject var m: Model
    let server: String
    var body: some View {
        let blocked = (m.reach[server]?.probes ?? []).filter { (m.reachAlerted[server] ?? []).contains($0.id) }
        if let r = m.reach[server], !blocked.isEmpty {
            let working = Array(Set(r.probes.filter { $0.vpn != "ssh" && $0.result.ok }.map { portLabel($0.vpn) })).sorted()
            HStack(spacing: 12) {
                LucideIcon("shield-alert", size: 16).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(ListFormatter.localizedString(byJoining: blocked.map(m.label))) doesn't answer from \(r.network)")
                        .font(.callout.weight(.semibold))
                    Text(m.getsThrough(working, server: server))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Check Again") { Task { await m.checkReach(server) } }
            }
            .padding(12)
            .glassPanel(16)
        }
    }
}
