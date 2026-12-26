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

/// The overage guard on the server itself (vpn-usage guard, server tools 1.12.0): it counts what goes through the server's
/// own network interface and pauses the devices at 95% of the allowance, with every Mac and phone switched off.
struct ServerGuard: Equatable {
    var on = false
    var allowance: Int64 = 0
    /// Only data out counts.
    var outOnly = false
    var used: Int64 = 0
    /// The month it counts, in UTC ("2026-12").
    var month: String?
    /// When the provider's own number was last passed on to it.
    var told: Date?
    /// Devices it has paused this month.
    var paused = 0
    /// Devices it never pauses.
    var kept: [String] = []

    /// "GUARD on <allowance> <both|out> <used> <month> <told|0> <paused> <kept|->" or "GUARD off"; nil: no such line (older tools).
    static func parse(_ out: String) -> ServerGuard? {
        for line in out.split(separator: "\n").reversed() {
            let f = line.components(separatedBy: "\t")
            guard f[0] == "GUARD", f.count >= 2 else { continue }
            guard f[1] == "on" else { return ServerGuard() }
            guard f.count >= 9, let a = Int64(f[2]), let u = Int64(f[4]) else { return nil }
            return ServerGuard(on: true, allowance: a, outOnly: f[3] == "out", used: u, month: f[5] == "-" ? nil : f[5],
                               told: TimeInterval(f[6]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }, paused: Int(f[7]) ?? 0,
                               kept: f[8] == "-" ? [] : f[8].split(separator: ",").map(String.init))
        }
        return nil
    }
    /// `vpn-sync guard NAME status --json`, which the Mac app asks. Messages before the JSON are skipped.
    static func parseJSON(_ out: String) -> ServerGuard? {
        guard let a = out.firstIndex(of: "{"), let b = out.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(out[a...b].utf8)) as? [String: Any], let on = o["on"] as? Bool else { return nil }
        guard on else { return ServerGuard() }
        func n(_ k: String) -> Int64? { (o[k] as? NSNumber)?.int64Value }
        return ServerGuard(on: true, allowance: n("allowance_bytes") ?? 0, outOnly: o["counts"] as? String == "out", used: n("used_bytes") ?? 0,
                           month: o["month"] as? String, told: n("provider_read_at").map { Date(timeIntervalSince1970: TimeInterval($0)) },
                           paused: Int(n("paused") ?? 0), kept: o["kept"] as? [String] ?? [])
    }
    /// The devices the server can be told to keep: its rule for a name (the ones it makes fit).
    static func keepable(_ names: [String]) -> [String] {
        names.filter { $0.range(of: #"^[A-Za-z0-9_-]{1,15}$"#, options: .regularExpression) != nil }.sorted()
    }

    /// What follows `vpn-usage guard` to turn it on: the allowance as the provider says it, what counts, what is used
    /// now (nil: the server's own count goes on), and the devices that are never paused (none: left out, as the command does).
    static func onArguments(allowance: Int64, outOnly: Bool, used: Int64?, keep: [String]) -> String {
        let k = keepable(keep)
        return "on --allowance \(allowance) --counts \(outOnly ? "out" : "both")" + (used.map { " --used \($0)" } ?? "") + (k.isEmpty ? "" : " --keep \(k.joined(separator: ","))")
    }

    /// Whether the server's guard is as it was asked for: on with these devices kept (a change that kept others isn't), or off (nil).
    func matches(keep: [String]?, allowance: Int64) -> Bool {
        guard let keep else { return !on }
        return on && Set(kept) == Set(Self.keepable(keep)) && self.allowance == allowance
    }

    /// A reading older than this is behind what the server has counted since.
    static let readingIsOld: TimeInterval = 15 * 60

    /// What the server is told is used when its guard is turned on or changed: the server puts it in place of its own count, so
    /// an old reading isn't sent to a guard that is on. For one that is off it's better than nothing, in the same month (UTC).
    static func usedToSend(_ a: DataAllowance, guardOn: Bool, now: Date = Date()) -> Int64? {
        if now.timeIntervalSince(a.updated) <= readingIsOld { return a.used }
        return !guardOn && DataAllowance.month(now).start == DataAllowance.month(a.updated).start ? a.used : nil
    }

    /// What follows `vpn-usage guard` to pass on what the provider says is used this month (UTC), as the command does.
    static func usedArguments(_ used: Int64, now: Date = Date()) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let d = c.dateComponents([.year, .month], from: now)
        return "used \(used) " + String(format: "%04d-%02d", d.year ?? 0, d.month ?? 0)
    }

    /// "Never paused: mac, phone." or, with none kept, what that means.
    var keptText: String {
        kept.isEmpty ? String(localized: "No device is kept: it would pause all of them.") : String(localized: "Never paused: \(kept.sorted().joined(separator: listSep)).")
    }
    /// "It has paused 3 devices until the next month."; nil when none.
    var pausedText: String? {
        paused == 0 ? nil : paused == 1 ? String(localized: "It has paused 1 device until the next month.") : String(localized: "It has paused \(paused) devices until the next month.")
    }
}
