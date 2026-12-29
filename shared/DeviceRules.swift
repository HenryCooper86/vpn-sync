// Shared by the Mac and iPhone apps (Foundation only).
// A device's speed cap and internet hours (vpn-usage cap / hours).
import Foundation

/// kbit/s; 0: no cap in that direction.
struct SpeedCap: Equatable {
    var down = 0, up = 0
    /// "20 Mbit/s down, 5 Mbit/s up"
    var summary: String {
        let parts = [down > 0 ? String(localized: "\(Self.mbit(down)) Mbit/s down") : nil, up > 0 ? String(localized: "\(Self.mbit(up)) Mbit/s up") : nil]
        return parts.compactMap { $0 }.joined(separator: clauseSep)
    }
    static func mbit(_ kbit: Int) -> String {
        let m = Double(kbit) / 1000
        return m == m.rounded() ? String(Int(m)) : String(format: "%.1f", m)
    }
    /// What's typed, as an argument for "--down" and "--up"; nil when it isn't a speed. Empty: none.
    static func argument(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if t.isEmpty { return "0" }
        guard let d = Double(t), (0.1...10000).contains(d) else { return nil }
        return String(format: "%.1f", d).replacingOccurrences(of: ".0", with: "")
    }
}

/// When a device has internet: "1-5 07:00-22:00;6-7 08:00-23:30" (1 = Monday). An end that isn't after its
/// start runs past midnight.
struct InternetHours: Equatable {
    struct Rule: Equatable, Identifiable {
        var id = UUID()
        var from = 1, to = 7                 // days
        var start = 7 * 60, end = 22 * 60    // minutes
        static func == (a: Rule, b: Rule) -> Bool { a.spec == b.spec }
        var spec: String { (from == to ? "\(from)" : "\(from)-\(to)") + " " + Self.clock(start) + "-" + Self.clock(end) }
        static func clock(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }
    }
    var rules: [Rule]
    static let most = 7

    init(rules: [Rule]) { self.rules = rules }
    init?(spec: String) {
        var out: [Rule] = []
        for part in spec.split(separator: ";", omittingEmptySubsequences: false) {
            guard part.range(of: #"^[1-7](-[1-7])? [0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
            let halves = part.split(separator: " "), days = halves[0].split(separator: "-").compactMap { Int($0) }
            let t = halves[1].split(whereSeparator: { $0 == ":" || $0 == "-" }).compactMap { Int($0) }
            let from = days[0], to = days[safe: 1] ?? days[0], s = t[0] * 60 + t[1], e = t[2] * 60 + t[3]
            guard from <= to, t[1] < 60, t[3] < 60, s < 1440, e <= 1440 else { return nil }
            out.append(Rule(from: from, to: to, start: s, end: e))
        }
        guard !out.isEmpty, out.count <= Self.most else { return nil }
        rules = out
    }
    var spec: String { rules.map(\.spec).joined(separator: ";") }

    /// Monday first, in the app's language.
    static func day(_ d: Int) -> String {
        let s = Calendar.current.shortWeekdaySymbols          // Sunday first
        return s[safe: d % 7] ?? "\(d)"
    }
    static func days(_ r: Rule) -> String {
        r.from == 1 && r.to == 7 ? String(localized: "Every day") : r.from == r.to ? day(r.from) : "\(day(r.from))–\(day(r.to))"
    }
    /// "Mon–Fri 07:00–22:00, Sat–Sun 08:00–23:30"
    var summary: String {
        rules.map { "\(Self.days($0)) \(Rule.clock($0.start))–\(Rule.clock($0.end))" }.joined(separator: clauseSep)
    }
}

/// A label or a person's name as the server takes it: 1 to 40 characters on one line, not starting with - or @.
enum ServerText {
    static func clean(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 40, !t.hasPrefix("-"), !t.hasPrefix("@"), t.lowercased() != "none",
              !t.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else { return nil }
        return t
    }
}

/// How many places at once a device may be in use from, or how many of a person's devices at once (vpn-usage places /
/// person-places). A place is a network, so people behind one router are one.
struct PlacesLimit: Equatable {
    static let most = 20
    var max: Int
    var pauses = false            // false: tell only

    /// "At most 2, pauses"
    var summary: String {
        pauses ? String(localized: "At most \(max), pauses") : String(localized: "At most \(max), tells you")
    }
}

/// From how many places a device is in use now (two or more), and their networks (/24 or /48).
struct InUse: Equatable {
    var count: Int
    var networks: [String]

    /// "In use from 3 places"
    var label: String { String(localized: "In use from \(count) places") }
}
