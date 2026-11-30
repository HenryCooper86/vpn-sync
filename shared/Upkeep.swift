// Shared by the Mac and iPhone apps (Foundation only).
// A server's upkeep (vpn-update, vpn-ssh-port): whether it wants a restart, pending security updates,
// newer versions of Xray and sing-box, and the second SSH port.
import Foundation

struct ServerUpkeep: Equatable {
    struct Program: Equatable, Identifiable {
        var id: String, name: String
        var installed: String?, latest: String?
        var newer: Bool
    }
    var reboot = false
    var security: Int?               // nil: the server can't say
    var uptime: TimeInterval?
    var programs: [Program] = []
    /// Newer versions known; from the live stream, which doesn't name them.
    var updates = 0

    /// "UPKEEP <reboot> <security|-> <updates>" in the live stream.
    static func live(_ f: [String]) -> ServerUpkeep? {
        guard f.first == "UPKEEP", f.count >= 4 else { return nil }
        return ServerUpkeep(reboot: f[1] == "1", security: Int(f[2]), updates: Int(f[3]) ?? 0)
    }
    /// What "vpn-update status" or "check" prints; nil when there's none of it (older server tools).
    static func parse(_ out: String) -> ServerUpkeep? {
        var u = ServerUpkeep(), seen = false
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            func v(_ i: Int) -> String? { f[safe: i].flatMap { $0 == "-" || $0.isEmpty ? nil : $0 } }
            switch f.first ?? "" {
            case "REBOOT": u.reboot = f[safe: 1] == "1"; seen = true
            case "SECURITY": u.security = v(1).flatMap { Int($0) }; seen = true
            case "UPTIME": u.uptime = v(1).flatMap { TimeInterval($0) }
            case "UPDATE" where f.count >= 6:
                u.programs.append(Program(id: f[1], name: f[2], installed: v(3), latest: v(4), newer: f[5] == "1")); seen = true
            default: break
            }
        }
        u.updates = u.programs.filter(\.newer).count
        return seen ? u : nil
    }
    var wantsAttention: Bool { reboot || (security ?? 0) > 0 || updates > 0 }
    /// "Restart needed, 3 security updates, 1 newer version"; nil when there's nothing to do.
    var summary: String? {
        var p: [String] = []
        if reboot { p.append(String(localized: "Restart needed")) }
        if let s = security, s > 0 { p.append(s == 1 ? String(localized: "1 security update") : String(localized: "\(s) security updates")) }
        if updates > 0 { p.append(updates == 1 ? String(localized: "1 newer version") : String(localized: "\(updates) newer versions")) }
        return p.isEmpty ? nil : p.joined(separator: clauseSep)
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
    static func address(in out: String) -> String? {
        out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.range(of: #"^https://[0-9.]+:[0-9]+/p/[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil }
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
        let c = ListFormatter.localizedString(byJoining: cut)
        return good.isEmpty
            ? String(localized: "\(c) connects on this network and then goes silent: it's probably blocked here. Try Reality or OpenVPN's second port.")
            : String(localized: "\(c) connects on this network and then goes silent: it's probably blocked here. \(ListFormatter.localizedString(byJoining: good)) works.")
    }
}
