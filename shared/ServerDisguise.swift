// AmneziaWG's two disguises (vpn-addon strong on the server): which one each device uses, and whether it got there.
import Foundation

struct ServerDisguise: Equatable {
    struct Device: Equatable, Identifiable {
        var name: String
        var stronger: Bool
        /// When it was last there: on the one it uses, and on the standard one.
        var seen: Date?
        var seenStandard: Date?
        /// Since when it's meant to use the stronger one.
        var since: Date?
        var id: String { name }
    }
    /// The least app version that knows the stronger one.
    static let app = "AmneziaVPN 5.0.1.5 or AmneziaWG 3.1"

    var devices: [Device] = []
    /// Made with AmneziaWG 2, which networks have learned to block: renewing gives it 3.1, and its devices new profiles.
    var old = false
    /// Worth saying: a device uses the old one.
    var outdated: Bool { old && stronger > 0 }
    var stronger: Int { devices.filter(\.stronger).count }
    /// The ones that wait for their new profile.
    var pending: [Device] { devices.filter { $0.stronger && $0.seen == nil } }

    static func parse(_ out: String) -> ServerDisguise? {
        var d = ServerDisguise(), found = false
        for line in out.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if f[0] == "STRONG", f.count >= 2 { found = true; d.old = f[safe: 2] == "old" }
            guard f[0] == "DEVICE", f.count >= 6 else { continue }
            let at = { (s: String) -> Date? in TimeInterval(s).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } }
            let strong = f[2] == "stronger"
            d.devices.append(Device(name: f[1], stronger: strong, seen: at(f[strong ? 4 : 3]), seenStandard: at(f[3]), since: at(f[5])))
        }
        return found ? d : nil
    }
    /// The server has no AmneziaWG.
    static func missing(_ out: String) -> Bool { out.contains("AmneziaWG isn't installed") }
    /// A profile for the stronger one: it has a setting the standard one doesn't.
    static func isStronger(profile: String) -> Bool { profile.contains("\nS3 = ") }
}

extension ServerDisguise.Device {
    enum State { case connected, seen(Date), send, old, never }
    /// A connection says nothing for up to 3 minutes; a profile that isn't in use after a day may be for an app that can't read it.
    func state(_ now: Date = Date()) -> State {
        if let seen { return now.timeIntervalSince(seen) < 180 ? .connected : .seen(seen) }
        guard stronger else { return .never }
        return now.timeIntervalSince(since ?? now) < 86_400 ? .send : .old
    }
    /// It needs something from its owner.
    var waits: Bool { stronger && seen == nil }
    func say(_ now: Date = Date()) -> String {
        switch state(now) {
        case .connected: return String(localized: "Connected")
        case .seen(let d): return String(localized: "Last seen \(d.formatted(.relative(presentation: .named)))")
        case .send: return String(localized: "Send the new profile to finish")
        case .old: return String(localized: "Not connected yet. Its app may be too old.")
        case .never: return String(localized: "Not connected yet")
        }
    }
}
