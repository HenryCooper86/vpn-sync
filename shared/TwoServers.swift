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
