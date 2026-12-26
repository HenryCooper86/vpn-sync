// What the server tools print, read into what the phone shows. Servers with older tools print less or
// something else, so each reader takes what it understands and leaves the rest. Foundation only, so the
// tests can compile it.
import Foundation

/// A device on the server, from its profiles (vpn-export-profiles --list).
struct DeviceInfo: Identifiable, Hashable {
    let name: String
    var id: String { name }

    /// `vpn-export-profiles --list`: one DEVICE line each.
    static func parse(_ out: String) -> [DeviceInfo] {
        out.split(separator: "\n").compactMap { l in
            let f = l.split(separator: "\t").map(String.init)
            guard f.count >= 5, f[0] == "DEVICE" else { return nil }
            return DeviceInfo(name: f[1])
        }
    }

    /// Every device: its profiles, anyone connected, anyone with usage or a limit. Who's online comes
    /// first, then by name.
    static func all(_ devices: [DeviceInfo], online: Set<String>, usage: UsageState?) -> [DeviceInfo] {
        var byName = Dictionary(uniqueKeysWithValues: devices.map { ($0.name, $0) })
        let extra = online.union(usage?.usage.keys.map { $0 } ?? []).union(usage?.limits.keys.map { $0 } ?? [])
        for n in extra where byName[n] == nil { byName[n] = DeviceInfo(name: n) }
        return byName.values.sorted {
            let a = online.contains($0.name), b = online.contains($1.name)
            if a != b { return a }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

enum ProfileCheck {
    /// `vpn-endpoint-sync --dry-run`: the server's public IP, the name the profiles have instead when dynamic DNS
    /// is on, the IPv6 address when IPv6 is on, and how many profiles still use another address.
    static func endpoint(_ out: String) -> (ip: String?, host: String?, ipv6: String?, stale: Int) {
        var ip: String?, host: String?, ipv6: String?, stale = 0
        for l in out.split(separator: "\n").map(String.init) {
            if l.hasPrefix("ENDPOINT=") { ip = String(l.dropFirst(9)) }
            if l.hasPrefix("HOST=") { host = String(l.dropFirst(5)) }
            if l.hasPrefix("IPV6=") { ipv6 = String(l.dropFirst(5)) }
            if l.hasPrefix("public IP is "), let n = l.split(separator: ";").last?.split(separator: " ").first.flatMap({ Int($0) }) { stale = n }
        }
        return (ip, host, ipv6, stale)
    }

    /// `vpn-export-profiles --hashes`: device → VPN → fingerprint.
    static func hashes(_ out: String) -> [String: [String: String]] {
        var now: [String: [String: String]] = [:]
        for l in out.split(separator: "\n") {
            let f = l.split(separator: "\t").map(String.init)
            guard f.count == 4, f[0] == "FILE" else { continue }
            now[f[1], default: [:]][f[2]] = f[3]
        }
        return now
    }

    /// What changed since the last check: devices added and removed, and the VPNs of the others whose profile changed.
    static func changes(before: [String: [String: String]], now: [String: [String: String]])
        -> (added: [String], removed: [String], updated: [(name: String, vpns: [String])]) {
        func order(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        var updated: [(name: String, vpns: [String])] = []
        for n in now.keys.sorted(by: order) {
            guard let b = before[n], let a = now[n] else { continue }
            let vpns = Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.sorted().map(portLabel)
            if !vpns.isEmpty { updated.append((n, vpns)) }
        }
        return (now.keys.filter { before[$0] == nil }.sorted(by: order), before.keys.filter { now[$0] == nil }.sorted(by: order), updated)
    }
}

/// `vpn-update apply`: the UPDATED lines, program and new version.
func updatedPrograms(_ out: String) -> [(id: String, version: String)] {
    ServerUpkeep.updatedPrograms(out).map { ($0.id, $0.new) }
}

/// The devices online in a `vpn-status` answer, by their labels, nil when it holds no snapshot.
func onlineLabels(_ out: String, labels saved: [String: String]) -> [String]? {
    var p = SnapshotParser(), snap: ServerSnapshot?
    for l in (out + "\n").split(separator: "\n") { if let s = p.feed(String(l)) { snap = s } }
    guard let snap else { return nil }
    var state = LiveState()
    _ = state.apply(snap)
    let labels = snap.usage?.labels ?? saved
    return state.onlineNames.map { labels[$0] ?? $0 }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

/// What the iPhone asks of vpn-home (Reach Home; its answers are read by ServerHome in shared/). Every word that was
/// typed, or that a server said, is quoted. This Mac as the one at home is set up on that Mac, not from here.
enum HomeCommand {
    case status, code, scan, off
    case setupLinux
    case setupRouter(network: String)
    case share(address: String, on: Bool, name: String?)
    case who([String])

    /// Setting up and turning off bring and take the port home calls.
    var movesPort: Bool {
        switch self {
        case .setupLinux, .setupRouter, .off: return true
        default: return false
        }
    }

    /// The command and what comes after it.
    var words: (command: String, args: [String]) {
        switch self {
        case .status: return ("status", [])
        case .code: return ("code", [])
        case .scan: return ("scan", [])
        case .off: return ("off", [])
        case .setupLinux: return ("setup", ["linux"])
        case .setupRouter(let n): return ("setup", ["router", "--lan", shellQuoted(n)])
        case .share(let a, let on, let name): return ("share", [shellQuoted(a), on ? "on" : "off"] + (name.map { [shellQuoted($0)] } ?? []))
        case .who(let w): return ("who", w.isEmpty ? ["none"] : w.map(shellQuoted))
        }
    }
    /// How long it may take: setting up installs packages, and looking around asks every address at home.
    var timeout: Int {
        switch self {
        case .status: return 30
        case .setupLinux, .setupRouter: return 600
        case .scan: return 400
        default: return 120
        }
    }

    /// A network as homes have them, such as 192.168.1.0/24.
    static func isNetwork(_ s: String) -> Bool { s.wholeMatch(of: #/(10|172|192)(\.[0-9]{1,3}){3}\/(2[2-9])/#) != nil }
}

/// What comes after `vpn-sub sites` (Choose Sites; its answers are read by ServerSites in shared/): the device's name
/// and, to change the choice, the words for it. Every word is quoted, whatever was typed or a server said.
func sitesArguments(_ device: String, _ choice: ServerSites? = nil) -> String {
    ([device] + (choice?.toolWords ?? [])).map(shellQuoted).joined(separator: " ")
}

/// What comes after `vpn-addon strong` (AmneziaWG's stronger disguise; its answers are read by ServerDisguise in shared/).
enum DisguiseCommand {
    static func change(_ device: String, stronger: Bool) -> String { (stronger ? "use " : "not ") + shellQuoted(device) }
    /// AmneziaWG 3.1 for a server that has version 2: every device on it needs its new profile then.
    static let renew = "renew"
    /// The stronger one's UDP port, from the STRONG line; nil while nobody uses it.
    static func port(_ out: String) -> Int? {
        for line in out.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t")
            if f.count >= 2, f[0] == "STRONG" { return Int(f[1]) }
        }
        return nil
    }
}

/// What follows a change in the provider's firewall: a port of Reach Home or of the stronger disguise comes or goes.
struct PortStep: Equatable {
    var port: Int
    var open: Bool

    /// The stronger disguise's UDP port comes with the first device on it and goes with the last.
    static func moved(was: Int?, now: Int?) -> [PortStep] {
        guard was != now else { return [] }
        return (was.map { [PortStep(port: $0, open: false)] } ?? []) + (now.map { [PortStep(port: $0, open: true)] } ?? [])
    }
    /// The UDP port home calls, as the server lists it (vpn-status); nil while it isn't set up.
    static func homePort(_ status: String) -> Int? {
        ServerPort.parse(status).first { $0.vpn == "home" && $0.proto == "udp" }?.port
    }
    /// After vpn-home: a setup opens home's port (again, if it was set up before), off closes it. `off`: the server has
    /// no home now; `port`: the one it has, or had before it went.
    static func home(_ command: HomeCommand, off: Bool, port: Int?) -> [PortStep] {
        guard let port else { return [] }
        switch command {
        case .setupLinux, .setupRouter: return off ? [] : [PortStep(port: port, open: true)]
        case .off: return off ? [PortStep(port: port, open: false)] : []
        default: return []
        }
    }
}

/// What's asked of vpn-relay on each of two servers in a row, and what's read from its answers (the rest is read by
/// TwoServers in shared/).
enum TwoCommand {
    /// On the way in: the device's packets go on to WireGuard on host:port, the server called `exit`.
    static func pass(_ device: String, exit: String, host: String, port: Int) -> String {
        [shellQuoted(device), shellQuoted(exit), shellQuoted(host), String(port)].joined(separator: " ")
    }
    /// On the way out: the device comes in by the server called `entry`, at address:port.
    static func via(_ device: String, entry: String, address: String, port: Int) -> String { pass(device, exit: entry, host: address, port: port) }

    /// "WHERE <address> <WireGuard's port>": where the way out is.
    static func place(_ out: String) -> (host: String, port: Int)? {
        for f in lines(out) where f.count >= 3 && f[0] == "WHERE" { if let p = Int(f[2]) { return (f[1], p) } }
        return nil
    }
    /// "PASS <udp port> <address>": what the profile calls on the way in.
    static func passed(_ out: String) -> (port: Int, address: String)? {
        for f in lines(out) where f.count >= 3 && f[0] == "PASS" { if let p = Int(f[1]) { return (p, f[2]) } }
        return nil
    }
    /// The UDP ports a way in passes on from (its RELAY lines).
    static func ports(_ status: String) -> [Int] { lines(status).filter { $0.count >= 2 && $0[0] == "RELAY" }.compactMap { Int($0[1]) } }
    /// This device goes out through `exit` already.
    static func has(_ status: String, _ device: String, exit: String) -> Bool { lines(status).contains { $0.count >= 3 && $0[0] == "FIRST" && $0[1] == device && $0[2] == exit } }

    private static func lines(_ s: String) -> [[String]] {
        s.split(whereSeparator: \.isNewline).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    }
}

extension PortStep {
    /// The port a way in passes on from: opened when it's new, and with a provider's firewall to look into, in any case.
    static func passing(_ port: Int, before: [Int], provider: Bool) -> [PortStep] {
        before.contains(port) && !provider ? [] : [PortStep(port: port, open: true)]
    }
    /// The ports nothing is passed on from any more.
    static func unused(_ before: [Int], now: [Int]) -> [PortStep] {
        Set(before).subtracting(now).sorted().map { PortStep(port: $0, open: false) }
    }
}
