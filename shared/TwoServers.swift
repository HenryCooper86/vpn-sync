// Two servers in a row (vpn-relay on both, vpn-sync two-servers): devices that go in through one and come out of the other.
// The first knows their address and passes sealed packets on; the second knows the sites and sees only the first.
import Foundation

struct TwoServers: Equatable {
    enum State: String { case ok, gone, moved, unknown }
    struct Way: Equatable, Identifiable {
        var device: String
        var entry: String
        var exit: String
        /// As the way out has it. gone: it doesn't know the device any more; moved: its address or port is another now;
        /// unknown: it couldn't be asked.
        var state: State
        var seen: Date?
        var id: String { "\(device)/\(entry)/\(exit)" }
    }
    var ways: [Way] = []

    func way(_ device: String) -> Way? { ways.first { $0.device == device } }

    /// What vpn-sync two-servers SERVER says: TWO <device> <way out> <state> <last seen>, and SECOND for the ones that come
    /// in through another server and out of this one. Nil when it isn't an answer at all.
    static func parse(_ out: String, server: String) -> TwoServers {
        var t = TwoServers()
        for f in lines(out) {
            if f[0] == "TWO", f.count >= 5 {
                t.ways.append(Way(device: f[1], entry: server, exit: f[2], state: State(rawValue: f[3]) ?? .unknown, seen: date(f[4])))
            } else if f[0] == "SECOND", f.count >= 7 { t.ways.append(Way(device: f[1], entry: f[2], exit: server, state: .ok, seen: date(f[6]))) }
        }
        return t
    }

    /// The same from what each server says itself: vpn-relay status on `server`, and vpn-relay where and status on each way
    /// out that answered.
    static func join(_ out: String, server: String, exits: [String: String]) -> TwoServers {
        var t = TwoServers(), at: [String: [String]] = [:]
        let mine = lines(out)
        for f in mine where f[0] == "RELAY" && f.count >= 5 { at[f[4]] = [f[2], f[3]] }
        for f in mine where f[0] == "FIRST" && f.count >= 3 {
            var w = Way(device: f[1], entry: server, exit: f[2], state: .unknown, seen: nil)
            if let said = exits[f[2]].map(lines) {
                let row = said.first { $0[0] == "SECOND" && $0.count >= 7 && $0[1] == f[1] }, place = said.first { $0[0] == "WHERE" && $0.count >= 3 }
                w.state = row == nil ? .gone : place.map { Array($0[1...2]) } == at[f[2]] ? .ok : .moved
                w.seen = row.flatMap { date($0[6]) }
            }
            t.ways.append(w)
        }
        return TwoServers(ways: t.ways + parse(mine.filter { $0[0] == "SECOND" }.map { $0.joined(separator: "\t") }.joined(separator: "\n"), server: server).ways)
    }
    /// vpn-relay's lines with the servers by the names they have here: they may have others in the app that set it up, or have
    /// been renamed since. The address says which is which; one that isn't found keeps its name.
    static func localNames(_ out: String, _ servers: [(name: String, addresses: [String])]) -> String {
        var to: [String: String] = [:]
        for f in lines(out) {
            guard let (name, address) = f[0] == "RELAY" && f.count >= 5 ? (f[4], f[2]) : (f[0] == "SECOND" || f[0] == "LEFT") && f.count >= 4 ? (f[2], f[3]) : nil else { continue }
            let there = servers.filter { $0.addresses.contains(address) }.map(\.name)
            if let first = there.first, !there.contains(name) { to[name] = first }
        }
        guard !to.isEmpty else { return out }
        return lines(out).map { row -> String in
            var f = row
            let at = f[0] == "RELAY" ? 4 : f[0] == "FIRST" || f[0] == "SECOND" || f[0] == "LEFT" ? 2 : Int.max
            if at < f.count, let n = to[f[at]] { f[at] = n }
            return f.joined(separator: "\t")
        }.joined(separator: "\n")
    }
    /// vpn-sync's ALSO lines, as words: devices that were removed or got new keys, and still get in to another server.
    static func also(_ out: String, _ server: String) -> [String] {
        lines(out).filter { $0.count >= 3 && $0[0] == "ALSO" }
            .map { $0[2].isEmpty ? notSaid(server, $0[1]) : alsoWords($0[1], $0[2]) }
    }
    static func alsoWords(_ device: String, _ other: String) -> String {
        String(localized: "\(device) also comes out of \(other), where its keys still work. Do the same there.")
    }
    static func notSaid(_ server: String, _ device: String) -> String {
        String(localized: "\(server) didn't say whether \(device) goes on to another server, where its keys would still work.")
    }
    /// Of these devices, the ones that were removed on the way in (its LEFT rows) or got new keys there (still in its FIRST rows),
    /// and the server each may still get in to.
    static func followed(_ out: String, _ devices: [String], rekey: Bool) -> [(device: String, exit: String)] {
        lines(out).filter { $0.count >= 3 && $0[0] == (rekey ? "FIRST" : "LEFT") && devices.contains($0[1]) }.map { ($0[1], $0[2]) }
    }
    /// The servers `out` says devices go on to: the ones to ask for join.
    static func exits(_ out: String) -> [String] { Array(Set(lines(out).filter { $0[0] == "FIRST" && $0.count >= 3 }.map { $0[2] })).sorted() }

    private static func lines(_ s: String) -> [[String]] {
        s.split(whereSeparator: \.isNewline).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    }
    private static func date(_ s: String) -> Date? { TimeInterval(s).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } }

    /// The way out to begin with: the first server in another country than the way in's, else the first other one.
    static func suggested(_ entry: String, among servers: [String], country: (String) -> String?) -> String? {
        let others = servers.filter { $0 != entry }, home = country(entry)
        return others.first { home != nil && country($0) != nil && country($0) != home } ?? others.first
    }
}

extension TwoServers.Way {
    /// It works no more until it's set up again.
    var broken: Bool { state == .gone || state == .moved }
    func say(_ now: Date = Date()) -> String {
        switch state {
        case .gone: return String(localized: "\(exit) doesn't have it any more. Set it up again.")
        case .moved: return String(localized: "\(exit) has a new address or port. Set it up again.")
        case .unknown: return String(localized: "\(exit) doesn't answer now")
        case .ok:
            guard let seen else { return String(localized: "Send the setup link to finish") }
            return now.timeIntervalSince(seen) < 180 ? String(localized: "Connected") : String(localized: "Last seen \(seen.formatted(.relative(presentation: .named)))")
        }
    }
}
