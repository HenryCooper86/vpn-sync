// Shared by the Mac and iPhone apps. A plan's monthly data allowance, per UTC calendar month. On Lightsail
// data in and out both count against it (only data out over it is billed); on Hetzner and Vultr only data out
// counts (outOnly).
import Foundation

struct DataAllowance: Equatable {
    var allowanceGB: Double
    var inBytes: Int64
    var outBytes: Int64
    /// Bytes an hour over the last 7 days (or since the month began).
    var rate: Int64
    var monthEnd: Date
    var updated = Date()
    /// Only data out counts (Hetzner, Vultr: vpn-sync cloud allowance says COUNTS=out).
    var outOnly = false

    static let gib = 1_073_741_824.0
    var used: Int64 { outOnly ? outBytes : inBytes + outBytes }
    var allowanceBytes: Double { allowanceGB * Self.gib }
    /// Even daily pace across the UTC billing month (bytes/day).
    var dailyBudget: Double {
        let (start, end) = Self.month(updated)
        let days = max(end.timeIntervalSince(start) / 86400, 1)
        return allowanceBytes / days
    }
    /// Where the month ends up at the current rate.
    var projected: Int64 { used + Int64(Double(rate) * max(monthEnd.timeIntervalSince(updated), 0) / 3600) }
    var fraction: Double { allowanceBytes > 0 ? Double(used) / allowanceBytes : 0 }
    var projectedFraction: Double { allowanceBytes > 0 ? Double(projected) / allowanceBytes : 0 }

    /// Normalized bar segments (0...1) for rendering usage and projection against the allowance.
    struct BarMetrics: Equatable {
        let scale: Double
        let usedFraction: Double
        let inFraction: Double
        let outFraction: Double
        let projectedFraction: Double
    }

    var barMetrics: BarMetrics {
        let scale = max(1, projectedFraction, fraction)
        let denom = allowanceBytes * scale
        guard denom > 0 else {
            return BarMetrics(scale: 1, usedFraction: 0, inFraction: 0, outFraction: 0, projectedFraction: 0)
        }
        return BarMetrics(
            scale: scale,
            usedFraction: max(0, fraction / scale),
            inFraction: max(0, Double(inBytes) / denom),
            outFraction: max(0, Double(outBytes) / denom),
            projectedFraction: max(0, projectedFraction / scale)
        )
    }

    enum Level: String { case fine, heading, over }
    /// over: past the allowance; heading: on course to pass 90% of it by the month's end.
    var level: Level { fraction >= 1 ? .over : projectedFraction >= 0.9 ? .heading : .fine }

    var allowanceText: String { formatBytes(Int64(allowanceBytes)) }
    /// "Dec 1" (in UTC, matching the server's billing month)
    var endText: String {
        monthEnd.formatted(Date.FormatStyle(timeZone: TimeZone(identifier: "UTC")!).month(.abbreviated).day())
    }

    var summary: String {
        let pct = Int((fraction * 100).rounded())
        let head = String(localized: "\(formatBytes(used)) of \(allowanceText) used this month (\(pct)%).")
        switch level {
        case .over: return sentences(head, String(localized: "Data out over the allowance is billed per GB until \(endText)."))
        default: return sentences(head, String(localized: "At this rate about \(formatBytes(projected)) by \(endText)."))
        }
    }

    /// From `vpn-sync aws allowance` or `vpn-sync cloud allowance` (key=value lines).
    init?(kv: [String: String], now: Date = Date()) {
        guard let gb = kv["ALLOWANCE_GB"].flatMap(Double.init), gb > 0,
              let i = kv["IN"].flatMap(Int64.init), let o = kv["OUT"].flatMap(Int64.init),
              let r = kv["RATE"].flatMap(Int64.init), let end = kv["MONTH_END"].flatMap(TimeInterval.init) else { return nil }
        self.init(allowanceGB: gb, inBytes: i, outBytes: o, rate: r, monthEnd: Date(timeIntervalSince1970: end), updated: now,
                  outOnly: kv["COUNTS"] == "out")
    }

    init(allowanceGB: Double, inBytes: Int64, outBytes: Int64, rate: Int64, monthEnd: Date, updated: Date = Date(), outOnly: Bool = false) {
        self.allowanceGB = allowanceGB; self.inBytes = inBytes; self.outBytes = outBytes
        self.rate = rate; self.monthEnd = monthEnd; self.updated = updated; self.outOnly = outOnly
    }

    /// The month this allowance is for, "2026-11" (alerts are once a month): the one that ends at `monthEnd`, also when
    /// the answer only came after that.
    var monthKey: String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let d = c.dateComponents([.year, .month], from: monthEnd.addingTimeInterval(-1))
        return String(format: "%04d-%02d", d.year ?? 0, d.month ?? 0)
    }

    /// The UTC calendar month around `now`.
    static func month(_ now: Date = Date()) -> (start: Date, end: Date) {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let start = c.date(from: c.dateComponents([.year, .month], from: now))!
        return (start, c.date(byAdding: .month, value: 1, to: start)!)
    }

    /// From hourly sums of data in and out (Lightsail's NetworkIn and NetworkOut).
    static func from(allowanceGB: Double, inPoints: [(Date, Double)], outPoints: [(Date, Double)], now: Date = Date()) -> DataAllowance {
        let (start, end) = month(now)
        let since = max(start, now.addingTimeInterval(-7 * 86400))
        let recent = (inPoints + outPoints).filter { $0.0 >= since }.reduce(0) { $0 + $1.1 }
        let hours = max(now.timeIntervalSince(since) / 3600, 1)
        return DataAllowance(allowanceGB: allowanceGB, inBytes: Int64(inPoints.reduce(0) { $0 + $1.1 }),
                             outBytes: Int64(outPoints.reduce(0) { $0 + $1.1 }), rate: Int64(recent / hours),
                             monthEnd: end, updated: now)
    }
}

/// What the Overage Guard pauses, apart from the part that talks to the server.
enum OverageGuard {
    /// Whether a reading is one to pause devices by: not one of a month that's over, and not in the first hours of a
    /// new one, when a provider's counter may still say last month's data (95% of a month isn't used up in two hours).
    static func counts(_ a: DataAllowance) -> Bool {
        a.fraction >= 0.95 && a.updated < a.monthEnd && a.updated >= DataAllowance.month(a.monthEnd.addingTimeInterval(-1)).start.addingTimeInterval(2 * 3600)
    }

    /// Pauses that last or are the owner's own: the guard leaves these devices as they are (a pause for hours
    /// or for the day is replaced, as the server's `pause --until-next-month` does).
    static let keeps: Set<String> = ["manual", "overage", "expired", "monthly"]

    /// The devices to pause now: not pinned, not held by a pause in `keeps`, and not one the guard already
    /// paused this month (if it's unpaused now, the owner resumed it by hand).
    static func targets(names: Set<String>, paused: [String: PauseInfo], pinned: Set<String>, server: String, done: Set<String>) -> [String] {
        names.filter { n in
            !pinned.contains("\(server)/\(n)") && !done.contains(n) && !keeps.contains(paused[n]?.reason ?? "")
        }.sorted()
    }

    /// What's kept in UserDefaults: the month, then the devices the guard has paused in it.
    static func stored(_ done: Set<String>, month: String) -> [String] { [month] + done.sorted() }
    static func paused(in stored: [String], month: String) -> Set<String> {
        stored.first == month ? Set(stored.dropFirst()) : []
    }
}
