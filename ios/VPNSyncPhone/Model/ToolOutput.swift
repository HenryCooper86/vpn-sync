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
    out.split(separator: "\n").map { $0.components(separatedBy: "\t") }
        .filter { $0.first == "UPDATED" && $0.count >= 4 }.map { ($0[1], $0[3]) }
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

extension UsageState {
    /// Devices and people to point out: paused (not for their hours), and near a limit at `warn` (a fraction; nil: no warning).
    func limitAttention(warn: Double?) -> (paused: Int, near: Int) {
        let near = limits.filter { n, l in
            paused[n] == nil && (l.tightest(usage[n] ?? DeviceUsage())?.fraction ?? 0) >= (warn ?? .infinity)
        }.count
        let people = personLimits.filter { p, l in
            !l.pauses || !paused.values.contains { $0.person == p }
        }.filter { p, l in (l.tightest(usage(ofPerson: p))?.fraction ?? 0) >= (warn ?? .infinity) }.count
        return (paused.values.filter { $0.reason != "hours" }.count, near + people)
    }
}
