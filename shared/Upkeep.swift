// Shared by the Mac and iPhone apps (Foundation only).
// A server's upkeep (vpn-update, vpn-ssh-port): whether it wants a restart, pending security updates,
// newer versions of Xray and sing-box, and the second SSH port.
import Foundation

struct ServerUpkeep: Equatable {
    struct Program: Equatable, Identifiable {
        var id: String, name: String
        var installed: String?, latest: String?
        var newer: Bool
        /// The newer one fixes a security hole this one has (server tools from 1.12.0 on say so).
        var urgent = false
    }
    var reboot = false
    var security: Int?               // nil: the server can't say
    var uptime: TimeInterval?
    var programs: [Program] = []
    /// Newer versions known; from the live stream, which doesn't name them.
    var updates = 0
    /// How many of them fix a security hole.
    var urgent = 0
    /// The version of the server's tools; "" when they're from before they said, nil when it wasn't asked.
    var tools: String?
    /// The server's memory and its swap, in bytes; nil when its tools don't say (before 1.3.0).
    var memory: Int64?, swap: Int64?

    /// "UPKEEP <reboot> <security|-> <updates> <tools|-> <urgent>" in the live stream (the last from 1.12.0 on).
    static func live(_ f: [String]) -> ServerUpkeep? {
        guard f.first == "UPKEEP", f.count >= 4 else { return nil }
        return ServerUpkeep(reboot: f[1] == "1", security: Int(f[2]), updates: Int(f[3]) ?? 0, urgent: f[safe: 5].flatMap { Int($0) } ?? 0,
                            tools: f[safe: 4].map { $0 == "-" ? "" : $0 } ?? "")
    }
    /// What "vpn-update status" or "check" prints; nil when there's none of it (older server tools).
    static func parse(_ out: String) -> ServerUpkeep? {
        var u = ServerUpkeep(), seen = false
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            func v(_ i: Int) -> String? { f[safe: i].flatMap { $0 == "-" || $0.isEmpty ? nil : $0 } }
            switch f.first ?? "" {
            case "REBOOT": u.reboot = f[safe: 1] == "1"; u.tools = u.tools ?? ""; seen = true
            case "TOOLS": u.tools = v(1) ?? ""
            case "SECURITY": u.security = v(1).flatMap { Int($0) }; seen = true
            case "UPTIME": u.uptime = v(1).flatMap { TimeInterval($0) }
            case "MEMORY": u.memory = v(1).flatMap { Int64($0) }; u.swap = f[safe: 2].flatMap { Int64($0) }
            case "UPDATE" where f.count >= 6:
                u.programs.append(Program(id: f[1], name: f[2], installed: v(3), latest: v(4), newer: f[5] == "1", urgent: f[5] == "1" && f[safe: 6] == "urgent")); seen = true
            default: break
            }
        }
        u.updates = u.programs.filter(\.newer).count
        u.urgent = u.programs.filter(\.urgent).count
        return seen ? u : nil
    }
    /// What to show: the live stream's numbers when they came after the last reading, or else the reading's. The stream
    /// says them every few minutes, so right after an install or an update the reading knows better until then.
    static func newest(live: ServerUpkeep?, at liveTime: Date, reading: ServerUpkeep?, at readTime: Date) -> ServerUpkeep? {
        guard let live, liveTime > readTime else { return reading ?? live }
        return live.with(reading: reading)
    }
    /// The live stream's numbers, with what only a reading says: the programs, the uptime, the memory.
    func with(reading r: ServerUpkeep?) -> ServerUpkeep {
        var u = self
        u.programs = r?.programs ?? []; u.uptime = r?.uptime; u.memory = r?.memory; u.swap = r?.swap
        return u
    }
    var toolsState: ServerTools.State { tools.map { ServerTools.state($0) } ?? .current }
    /// A small server (512 MB or 1 GB) without swap: an update that needs more memory than there is stops it answering.
    /// Advice, not something that's wrong now, so it isn't part of wantsAttention.
    var shortOfMemory: Bool { memory.map { $0 > 0 && $0 < 1_200_000_000 } == true && swap == 0 }
    /// "412 MB of memory and no swap: …"; nil when there's enough, or swap.
    var memoryText: String? {
        guard shortOfMemory, let memory else { return nil }
        return String(localized: "\(formatBytes(memory)) of memory and no swap: an update can use it all up, and the server stops answering.")
    }
    var wantsAttention: Bool { reboot || (security ?? 0) > 0 || updates > 0 || toolsState == .older }
    /// "Urgent update, restart needed, 3 security updates, 1 newer version"; nil when there's nothing to do.
    var summary: String? {
        var p: [String] = []
        if urgent > 0 { p.append(String(localized: "Urgent update")) }
        let updates = updates - min(urgent, updates)
        if reboot { p.append(String(localized: "Restart needed")) }
        if let s = security, s > 0 { p.append(s == 1 ? String(localized: "1 security update") : String(localized: "\(s) security updates")) }
        if updates > 0 { p.append(updates == 1 ? String(localized: "1 newer version") : String(localized: "\(updates) newer versions")) }
        if toolsState == .older { p.append(String(localized: "Server tools to update")) }
        return p.isEmpty ? nil : p.joined(separator: clauseSep)
    }
    /// "Server tools 1.1.1, newest 1.2.0"; nil when they're this version's.
    var toolsText: String? {
        guard let tools else { return nil }
        switch toolsState {
        case .current: return nil
        case .older: return tools.isEmpty ? String(localized: "The server tools are from an earlier version.")
                                          : String(localized: "Server tools \(tools), newest \(ServerTools.version).")
        case .newer: return String(localized: "The server tools (\(tools)) are newer than this app (\(ServerTools.version)). Update VPN Sync.")
        }
    }

    /// Parses `UPDATED <id> <old> <new>` lines from `vpn-update apply` (including CLI-prefixed lines like `server: UPDATED …`).
    static func updatedPrograms(_ out: String) -> [(id: String, old: String, new: String)] {
        out.split(separator: "\n").compactMap { line in
            let w = line.split(whereSeparator: { " \t:".contains($0) }).map(String.init)
            guard let i = w.firstIndex(of: "UPDATED"), w.count > i + 3 else { return nil }
            return (w[i + 1], w[i + 2], w[i + 3])
        }
    }
}

/// What "vpn-update security" answered: "SECURED <installed|-> <still waiting|->" and "REBOOT <0|1>".
struct SecurityInstall: Equatable {
    var installed: Int?           // nil: the server can't count them
    var left: Int?
    var reboot = false

    /// nil when there's no SECURED line (it didn't get that far).
    static func parse(_ out: String) -> SecurityInstall? {
        var r: SecurityInstall?
        var boot = false
        for line in out.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if f.first == "SECURED", f.count >= 3 { r = SecurityInstall(installed: Int(f[1]), left: Int(f[2])) }
            if f.first == "REBOOT", f.count >= 2 { boot = f[1] == "1" }
        }
        r?.reboot = boot
        return r
    }

    /// "3 security updates installed. The server needs a restart to finish."
    var text: String {
        var p: [String] = []
        switch installed {
        case nil: p.append(String(localized: "The security updates are installed."))
        case 0?: p.append((left ?? 0) > 0 ? String(localized: "No security update was installed.") : String(localized: "No security updates to install."))
        case 1?: p.append(String(localized: "1 security update installed."))
        case let n?: p.append(String(localized: "\(n) security updates installed."))
        }
        if let l = left, l > 0 { p.append(l == 1 ? String(localized: "1 still waits.") : String(localized: "\(l) still wait.")) }
        if reboot { p.append(String(localized: "The server needs a restart to finish.")) }
        return p.dropFirst().reduce(p[0], sentences)
    }
}

/// "SSHPORT on <port>" or "SSHPORT off"; nil: neither.
enum SSHPort {
    static let usual = 8447
    static func parse(_ out: String) -> Int?? {
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            guard f.first == "SSHPORT" else { continue }
            if f[safe: 1] == "off" { return .some(nil) }
            if f[safe: 1] == "on", let p = f[safe: 2].flatMap({ Int($0) }) { return .some(p) }
        }
        return nil
    }
}

/// A device's one-time setup page (vpn-sub invite). The address is a secret.
enum SetupLink {
    /// An open setup link: when it ends, and when it was opened (if yet).
    struct Invite: Equatable {
        var ends: Date
        var opened: Date?
    }

    static func address(in out: String) -> String? {
        out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.range(of: #"^https://([0-9.]+|[a-z0-9-]+(\.[a-z0-9-]+)+):[0-9]+/p/[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil }
    }

    /// Parses `INVITE <device> <ends> [opened]` lines from `vpn-sub invites` for one device.
    static func invite(in out: String, for device: String) -> Invite? {
        out.split(separator: "\n").compactMap { l -> Invite? in
            let f = l.components(separatedBy: "\t")
            guard f.count >= 3, f[0].hasSuffix("INVITE"), f[1] == device, let e = TimeInterval(f[2]) else { return nil }
            let o = TimeInterval(f[safe: 3] ?? "") ?? 0
            return Invite(ends: Date(timeIntervalSince1970: e), opened: o > 0 ? Date(timeIntervalSince1970: o) : nil)
        }.last
    }

    static let about = String(localized: "A page with this device's profiles, QR codes and what to install. It can be opened once, within the time you choose, and stays for 15 minutes after that. Send the link only to whoever uses the device.")
}

/// What worked on each network in the last 7 days (vpn-report networks).
struct NetworkHistory: Equatable {
    struct Row: Equatable, Identifiable {
        enum Verdict: String { case works, cuts, few }
        var network: String, vpn: String
        var sessions: Int, cut: Int
        var online: TimeInterval
        var last: Date
        var verdict: Verdict
        var id: String { network + "/" + vpn }
        /// "connects, then goes silent (4 of 5 times)"
        var text: String {
            switch verdict {
            case .works: String(localized: "works")
            case .cuts: String(localized: "connects, then goes silent (\(cut) of \(sessions) times)")
            case .few: String(localized: "too little to tell")
            }
        }
    }
    var here: String?
    var rows: [Row] = []

    /// nil when it isn't an answer (older server tools).
    static func parse(_ out: String) -> NetworkHistory? {
        var h = NetworkHistory(), ended = false
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            switch f.first ?? "" {
            case "HERE": h.here = f[safe: 1].flatMap { $0 == "-" ? nil : $0 }
            case "NET" where f.count >= 8:
                guard let v = Row.Verdict(rawValue: f[7]) else { continue }
                h.rows.append(Row(network: f[1], vpn: f[2], sessions: Int(f[3]) ?? 0, cut: Int(f[4]) ?? 0, online: TimeInterval(f[5]) ?? 0,
                                  last: Date(timeIntervalSince1970: TimeInterval(f[6]) ?? 0), verdict: v))
            case "END": ended = true
            default: break
            }
        }
        return ended ? h : nil
    }
    /// Networks, the newest first.
    var networks: [(name: String, rows: [Row])] {
        var order: [String] = []
        for r in rows.sorted(by: { $0.last > $1.last }) where !order.contains(r.network) { order.append(r.network) }
        return order.map { n in (name: n, rows: rows.filter { $0.network == n }) }
    }
    /// What to say about one network: which VPN it cuts, and what to use instead. nil: nothing is wrong.
    func advice(_ network: String) -> String? {
        let mine = rows.filter { $0.network == network }
        let cut = mine.filter { $0.verdict == .cuts }.map { portLabel($0.vpn) }, good = mine.filter { $0.verdict == .works }.map { portLabel($0.vpn) }
        guard !cut.isEmpty else { return nil }
        let c = ListFormatter.localizedString(byJoining: cut), g = ListFormatter.localizedString(byJoining: good)
        // two sentences, each "works" or "work" by how many it names
        let first = cut.count == 1
            ? String(localized: "\(c) connects on this network and then goes silent: it's probably blocked here.")
            : String(localized: "\(c) connect on this network and then go silent: they're probably blocked here.")
        let then = good.isEmpty ? String(localized: "Try Reality or OpenVPN's second port.")
            : good.count == 1 ? String(localized: "\(g) works.") : String(localized: "\(g) work.")
        return sentences(first, then)
    }
}
