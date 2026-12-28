// Shared by the Mac and iPhone apps (Foundation only).
// Data usage, limits, last days and pauses as each server reports them (vpn-usage: USAGEAT / USAGE /
// LIMIT / EXPIRY / PAUSED / PLACES / PPLACES / INUSE lines), and the limit events that follow from two reports.
import Foundation

/// The early-warning level in percent (Settings → Limits); 0 turns it off.
var usageWarnAt: Int { UserDefaults.standard.object(forKey: "usageWarnAt") as? Int ?? 80 }
/// The warning level as a fraction, or nil when it's off.
var usageWarnFraction: Double? { usageWarnAt > 0 ? Double(usageWarnAt) / 100 : nil }

struct DeviceUsage: Equatable {
    var todayDown: Int64 = 0, todayUp: Int64 = 0, monthDown: Int64 = 0, monthUp: Int64 = 0
    var today: Int64 { todayDown + todayUp }
    var month: Int64 { monthDown + monthUp }
}
struct UsageLimit: Equatable {
    var daily: Int64 = 0, monthly: Int64 = 0
    var pauses = false            // false: alert only

    /// "1.5 GB a day and 20 GB a month, pauses at 100%"
    var summary: String {
        let tail = pauses ? String(localized: "pauses at 100%") : String(localized: "alerts only")
        if daily > 0, monthly > 0 { return String(localized: "\(formatBytes(daily)) a day and \(formatBytes(monthly)) a month, \(tail)") }
        if daily > 0 { return String(localized: "\(formatBytes(daily)) a day, \(tail)") }
        if monthly > 0 { return String(localized: "\(formatBytes(monthly)) a month, \(tail)") }
        return tail
    }

    /// The limit closest to being reached: fraction used and "86% of 1.5 GB a day".
    func tightest(_ u: DeviceUsage) -> (fraction: Double, text: String)? {
        var best: (fraction: Double, text: String)?
        if daily > 0 {
            let f = Double(u.today) / Double(daily)
            best = (f, String(localized: "\(Int(min(f, 9.99) * 100))% of \(formatBytes(daily)) a day"))
        }
        if monthly > 0 {
            let f = Double(u.month) / Double(monthly)
            if best == nil || f > best!.fraction { best = (f, String(localized: "\(Int(min(f, 9.99) * 100))% of \(formatBytes(monthly)) a month")) }
        }
        return best
    }
}
struct PauseInfo: Equatable {
    var reason: String            // manual, daily, monthly, expired, places, hours, overage
    var since: String             // yyyy-mm-dd
    var person: String? = nil     // the pause is the person's, not only this device's
    var label: String {
        if let p = person {
            switch reason {
            case "daily": return String(localized: "Paused: \(p)'s daily limit is reached. Back at midnight.")
            case "monthly": return String(localized: "Paused: \(p)'s monthly limit is reached. Back on the 1st.")
            case "expired": return String(localized: "Expired with \(p)'s last day. Change it to bring it back.")
            case "overage": return String(localized: "Paused: the server is near its monthly data allowance. Back when the next month starts.")
            case "places": return String(localized: "Paused with \(p)'s devices: too many in use at once. Turn the VPN off on one.")
            default: return String(localized: "Paused with \(p)'s devices")
            }
        }
        return switch reason {
        case "hours": String(localized: "Outside its internet hours")
        case "places": String(localized: "Paused: in use from too many places. Back by itself later.")
        case "daily": String(localized: "Paused: daily limit reached. Back at midnight.")
        case "monthly": String(localized: "Paused: monthly limit reached. Back on the 1st.")
        case "expired": String(localized: "Expired. Change its last day to bring it back.")
        case "overage": String(localized: "Paused: the server is near its monthly data allowance. Back when the next month starts.")
        default: String(localized: "Paused by you")
        }
    }
}

/// A calendar day as the server writes it (yyyy-mm-dd), whatever the calendar set on this device.
enum ServerDay {
    private static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }
    /// Noon, so the day stays the day across clock changes; nil when it isn't one.
    static func date(_ s: String) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, s.count == 10,
              let d = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12)) else { return nil }
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return c.year == p[0] && c.month == p[1] && c.day == p[2] ? d : nil
    }
    static func string(_ d: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    static func days(from a: String, to b: String) -> Int? {
        guard let x = date(a), let y = date(b) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: x), to: calendar.startOfDay(for: y)).day
    }
    /// "31 Dec 2026"
    static func label(_ s: String) -> String { date(s).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? s }
}

/// A usage limit's size as typed: "1.5" and GB.
enum LimitSize {
    enum Unit: String, CaseIterable, Identifiable { case mb = "MB", gb = "GB"; var id: String { rawValue } }

    /// nil when it isn't a usable number (or is under a byte, or too large to mean anything).
    static func bytes(_ text: String, _ unit: Unit) -> Int64? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let d = Double(clean), d > 0, d < 1_000_000 else { return nil }
        let b = Int64(d * (unit == .gb ? 1_073_741_824 : 1_048_576))
        return b >= 1 ? b : nil
    }
    static func split(_ b: Int64) -> (text: String, unit: Unit) {
        let gb = Double(b) / 1_073_741_824
        return gb >= 1 ? (trim(gb), .gb) : (trim(Double(b) / 1_048_576), .mb)
    }
    private static func trim(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%.2f", d).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }
}

/// Something that happened to a device's limit or pause, for the Activity list.
struct UsageEvent: Identifiable, Equatable {
    enum Kind: Equatable { case nearing, reached, paused, resumed, limitSet, limitRemoved }
    let id = UUID()
    let time: Date
    let device: String
    let kind: Kind
    let text: String              // "used 80% of its daily limit"
    let detail: String            // "1.2 GB of 1.5 GB today"

    /// What changed between two reports from the same server. The first report after launch
    /// has nothing to compare with, so it adds no events.
    static func changes(from old: UsageState, to new: UsageState) -> [UsageEvent] {
        var out: [UsageEvent] = []
        func add(_ n: String, _ k: Kind, _ text: String, _ detail: String = "") {
            out.append(UsageEvent(time: new.time, device: n, kind: k, text: text, detail: detail))
        }
        let sameDay = old.day == new.day, sameMonth = old.day.prefix(7) == new.day.prefix(7)
        let names = Set(old.limits.keys).union(new.limits.keys).union(old.paused.keys).union(new.paused.keys)
            .union(old.expiry.keys).union(new.expiry.keys)
        for n in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let ol = old.limits[n], nl = new.limits[n], op = old.paused[n], np = new.paused[n]
            let ou = old.usage[n] ?? DeviceUsage(), nu = new.usage[n] ?? DeviceUsage()
            if ol != nl {
                if let nl { add(n, .limitSet, ol == nil ? String(localized: "got a usage limit") : String(localized: "has a new usage limit"), nl.summary) }
                else { add(n, .limitRemoved, String(localized: "has no usage limit now")) }
            } else if let nl {
                // crossings of an unchanged limit; a pausing limit's 100% shows as the pause below
                for (what, cap, was, now, same) in [("daily", nl.daily, ou.today, nu.today, sameDay),
                                                    ("monthly", nl.monthly, ou.month, nu.month, sameMonth)] where cap > 0 {
                    let isDaily = what == "daily"
                    let a = same ? Double(was) / Double(cap) : 0, b = Double(now) / Double(cap)
                    let detail = isDaily ? String(localized: "\(formatBytes(now)) of \(formatBytes(cap)) today")
                                         : String(localized: "\(formatBytes(now)) of \(formatBytes(cap)) this month")
                    let tailPause = nl.pauses ? String(localized: ", pauses at 100%") : ""
                    if a < 1, b >= 1 {
                        if !nl.pauses { add(n, .reached, isDaily ? String(localized: "reached its daily limit") : String(localized: "reached its monthly limit"), detail + String(localized: ", alerts only")) }
                    } else if let w = usageWarnFraction, a < w, b >= w {
                        add(n, .nearing, isDaily ? String(localized: "used \(Int(b * 100))% of its daily limit") : String(localized: "used \(Int(b * 100))% of its monthly limit"), detail + tailPause)
                    }
                }
            }
            if old.expiry[n] != new.expiry[n] {
                if let d = new.expiry[n] { add(n, .limitSet, String(localized: "has internet until \(ServerDay.label(d))")) }
                else { add(n, .limitRemoved, String(localized: "has no last day now")) }
            }
            if np?.reason == "expired", op?.reason != "expired" {
                let last = np?.person.flatMap { new.personExpiry[$0] } ?? new.expiry[n]
                add(n, .paused, String(localized: "expired and was paused"), last.map { String(localized: "its last day was \(ServerDay.label($0))") } ?? "")
            } else if op?.reason == "expired", np == nil {
                add(n, .resumed, String(localized: "has internet again"), String(localized: "its last day was changed"))
            } else if op == nil, let np {
                let pu = np.person.map { new.usage(ofPerson: $0) } ?? nu
                switch np.reason {
                case "hours":
                    add(n, .paused, String(localized: "is outside its internet hours"), "")
                case "daily":
                    add(n, .paused, String(localized: "was paused at its daily limit"),
                        String(localized: "\(formatBytes(pu.today)) today, back at midnight"))
                case "monthly":
                    add(n, .paused, String(localized: "was paused at its monthly limit"),
                        String(localized: "\(formatBytes(pu.month)) this month, back on the 1st"))
                case "places":
                    add(n, .paused, np.person.map { String(localized: "was paused with \($0)'s devices: too many in use at once") } ?? String(localized: "was paused: in use from too many places"),
                        String(localized: "back by itself later"))
                case "overage":
                    add(n, .paused, String(localized: "was paused near the server's data allowance"),
                        String(localized: "back when the next month starts"))
                default:
                    add(n, .paused, String(localized: "was paused by you"), String(localized: "stays connected, no internet"))
                }
            } else if let op, np == nil {
                let lifted = (op.reason == "daily" && !sameDay) || ((op.reason == "monthly" || op.reason == "overage") && !sameMonth) || op.reason == "hours" || op.reason == "places"
                let resumedDetail: String
                if op.reason == "hours" { resumedDetail = String(localized: "its internet hours began") }
                else if op.reason == "places" { resumedDetail = "" }
                else if lifted { resumedDetail = op.reason == "daily" ? String(localized: "a new day started") : String(localized: "a new month started") }
                else if op.reason == "manual" || op.reason == "overage" { resumedDetail = "" }
                else { resumedDetail = op.reason == "daily" ? String(localized: "won't be paused again today") : String(localized: "won't be paused again this month") }
                add(n, .resumed, lifted ? String(localized: "has internet again") : String(localized: "was resumed"), resumedDetail)
            }
        }
        return out
    }
}

/// One complete report from a server.
struct UsageState: Equatable {
    var time = Date()
    var day = ""                  // the server's "today", in this Mac's time zone once a limit was set
    var usage: [String: DeviceUsage] = [:]
    var limits: [String: UsageLimit] = [:]
    var paused: [String: PauseInfo] = [:]
    var expiry: [String: String] = [:]   // the last day a device has internet, yyyy-mm-dd
    var person: [String: String] = [:]           // device -> who uses it
    var personLimits: [String: UsageLimit] = [:]
    var personExpiry: [String: String] = [:]
    var labels: [String: String] = [:]           // device -> the name shown for it
    var caps: [String: SpeedCap] = [:]
    var hours: [String: InternetHours] = [:]
    var places: [String: PlacesLimit] = [:]
    var personPlaces: [String: PlacesLimit] = [:]
    var inUse: [String: InUse] = [:]             // only devices in use from two places or more
    /// VPNs on this server whose data isn't in any of these numbers (reality, or an add-on).
    var uncounted: [String] = []
    /// Today's hourly VPN traffic buckets (0...23), from HOUR lines in vpn-usage.
    var hourly: [Int: HourTraffic] = [:]

    /// All 24 hours (0...23), filling zeroes where no traffic was recorded.
    var hourlySeries: [HourTraffic] {
        (0..<24).map { h in hourly[h] ?? HourTraffic(hour: h, down: 0, up: 0) }
    }

    /// The sing-box add-ons: counted once counting is switched on for the server (vpn-addon count).
    static let countable: Set<String> = ["hysteria2", "shadowsocks", "tuic"]
    /// "Data on Reality isn't counted here. Data on Hysteria2 is counted when counting is switched on."; nil when all is.
    var uncountedNote: String? {
        let later = uncounted.filter { Self.countable.contains($0) }, never = uncounted.filter { !Self.countable.contains($0) }
        let list = { (ids: [String]) in ListFormatter.localizedString(byJoining: ids.map(portLabel)) }
        let notes = (never.isEmpty ? [] : [String(localized: "Data on \(list(never)) isn't counted here.")])
            + (later.isEmpty ? [] : [String(localized: "Data on \(list(later)) is counted when counting is switched on.")])
        if notes.isEmpty { return nil }
        return notes.count == 2 ? sentences(notes[0], notes[1]) : notes[0]
    }

    /// Paused devices (not counting internet hours, which are scheduled) and devices or people at or past `warn`.
    func limitAttention(warn: Double?) -> (paused: Int, near: Int) {
        let p = paused.values.filter { $0.reason != "hours" }.count
        guard let warn else { return (p, 0) }
        var n = 0
        for (name, lim) in limits where paused[name] == nil {
            if let t = lim.tightest(usage[name] ?? DeviceUsage()), t.fraction >= warn { n += 1 }
        }
        for (who, lim) in personLimits where !lim.pauses || !paused.values.contains(where: { $0.person == who }) {
            if let t = lim.tightest(usage(ofPerson: who)), t.fraction >= warn { n += 1 }
        }
        return (p, n)
    }

    /// What to call a device: its label, else its name.
    func title(_ device: String) -> String { labels[device] ?? device }
    /// Everyone with a device here, with their devices.
    var people: [(name: String, devices: [String])] {
        Dictionary(grouping: person.keys, by: { person[$0] ?? "" })
            .map { (name: $0.key, devices: $0.value.sorted { $0.localizedStandardCompare($1) == .orderedAscending }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// A person's data: that of their devices together.
    func usage(ofPerson p: String) -> DeviceUsage {
        person.filter { $0.value == p }.keys.reduce(into: DeviceUsage()) { sum, d in
            let u = usage[d] ?? DeviceUsage()
            sum.todayDown += u.todayDown; sum.todayUp += u.todayUp; sum.monthDown += u.monthDown; sum.monthUp += u.monthUp
        }
    }

    /// Total counted VPN usage across every device.
    var totalUsage: DeviceUsage {
        usage.values.reduce(into: DeviceUsage()) { sum, u in
            sum.todayDown += u.todayDown; sum.todayUp += u.todayUp
            sum.monthDown += u.monthDown; sum.monthUp += u.monthUp
        }
    }

    /// Usage rolled up by person, plus an unassigned bucket (person == nil) when any ungrouped device has usage.
    struct PersonUsageRow: Identifiable, Equatable {
        let name: String?          // nil = unassigned devices
        let deviceCount: Int
        let usage: DeviceUsage
        let limit: UsageLimit?
        let paused: Bool
        var id: String { name ?? "\0unassigned" }
    }

    func personRows(byMonth: Bool) -> [PersonUsageRow] {
        var rows: [PersonUsageRow] = []
        for p in people {
            let u = usage(ofPerson: p.name)
            let lim = personLimits[p.name]
            let isPaused = p.devices.contains { paused[$0] != nil }
            let amount = byMonth ? u.month : u.today
            if amount > 0 || lim != nil || isPaused {
                rows.append(PersonUsageRow(name: p.name, deviceCount: p.devices.count, usage: u, limit: lim, paused: isPaused))
            }
        }
        let assigned = Set(person.keys)
        let unassignedNames = Set(usage.keys).union(limits.keys).union(paused.keys).subtracting(assigned)
        let unassignedUsage = unassignedNames.reduce(into: DeviceUsage()) { sum, d in
            let u = usage[d] ?? DeviceUsage()
            sum.todayDown += u.todayDown; sum.todayUp += u.todayUp
            sum.monthDown += u.monthDown; sum.monthUp += u.monthUp
        }
        let unassignedAmount = byMonth ? unassignedUsage.month : unassignedUsage.today
        if unassignedAmount > 0 {
            let count = unassignedNames.filter { (byMonth ? (usage[$0]?.month ?? 0) : (usage[$0]?.today ?? 0)) > 0 }.count
            rows.append(PersonUsageRow(name: nil, deviceCount: count, usage: unassignedUsage, limit: nil, paused: false))
        }
        return rows.sorted { a, b in
            if a.paused != b.paused { return a.paused }
            let av = byMonth ? a.usage.month : a.usage.today
            let bv = byMonth ? b.usage.month : b.usage.today
            if av != bv { return av > bv }
            switch (a.name, b.name) {
            case (let x?, let y?): return x.localizedStandardCompare(y) == .orderedAscending
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return false
            }
        }
    }

    /// Estimates uncounted / non-VPN server traffic by comparing one-way NIC traffic (`max(rx, tx)`)
    /// against counted VPN bytes. VPN encapsulation adds ~5-8% overhead, so only excess above 10%
    /// (and at least 1 MB) is surfaced as uncounted traffic.
    static func uncountedBytes(serverRx: Int64, serverTx: Int64, countedVPN: Int64) -> Int64 {
        let oneWay = max(serverRx, serverTx)
        guard oneWay > countedVPN else { return 0 }
        let excess = oneWay - countedVPN
        let threshold = max(Int64(1_048_576), oneWay / 10)
        return excess >= threshold ? excess : 0
    }
    /// "until 31 Dec 2026" for a person's last day.
    func expiryNote(ofPerson p: String) -> (text: String, soon: Bool)? { personExpiry[p].flatMap(dayNote) }

    /// "until 31 Dec 2026", "last day today", "expired"; nil when it has no last day. Soon: 3 days or fewer.
    func expiryNote(_ name: String) -> (text: String, soon: Bool)? {
        // its own last day or its person's, whichever comes first
        [expiry[name], person[name].flatMap { personExpiry[$0] }].compactMap { $0 }.min().flatMap(dayNote)
    }
    private func dayNote(_ last: String) -> (text: String, soon: Bool)? {
        guard let left = ServerDay.days(from: day, to: last) else { return nil }
        if left < 0 { return (String(localized: "expired after \(ServerDay.label(last))"), true) }
        if left == 0 { return (String(localized: "last day today"), true) }
        return (String(localized: "until \(ServerDay.label(last))"), left <= 3)
    }

    /// Feeds one report line; returns false for lines that aren't part of a report.
    mutating func apply(_ f: [String]) -> Bool {
        func n(_ i: Int) -> Int64 { Int64(f[safe: i] ?? "") ?? 0 }
        switch f.first ?? "" {
        case "USAGEAT":
            if n(1) > 0 { time = Date(timeIntervalSince1970: TimeInterval(n(1))) }; day = f[safe: 2] ?? ""
        case "USAGE" where f.count >= 6:
            usage[f[1]] = DeviceUsage(todayDown: n(2), todayUp: n(3), monthDown: n(4), monthUp: n(5))
        case "LIMIT" where f.count >= 5:
            limits[f[1]] = UsageLimit(daily: n(2), monthly: n(3), pauses: f[4] == "pause")
        case "PAUSED" where f.count >= 4:
            paused[f[1]] = PauseInfo(reason: f[2], since: f[3], person: f[safe: 4].flatMap { $0.isEmpty ? nil : $0 })
        case "EXPIRY" where f.count >= 3:
            expiry[f[1]] = f[2]
        case "PERSON" where f.count >= 3:
            person[f[1]] = f[2]
        case "PLIMIT" where f.count >= 5:
            personLimits[f[1]] = UsageLimit(daily: n(2), monthly: n(3), pauses: f[4] == "pause")
        case "PEXPIRY" where f.count >= 3:
            personExpiry[f[1]] = f[2]
        case "LABEL" where f.count >= 3:
            labels[f[1]] = f[2]
        case "CAP" where f.count >= 4:
            caps[f[1]] = SpeedCap(down: Int(n(2)), up: Int(n(3)))
        case "HOURS" where f.count >= 3:
            if let h = InternetHours(spec: f[2]) { hours[f[1]] = h }
        case "PLACES" where f.count >= 4:
            if n(2) > 0 { places[f[1]] = PlacesLimit(max: Int(n(2)), pauses: f[3] == "pause") }
        case "PPLACES" where f.count >= 4:
            if n(2) > 0 { personPlaces[f[1]] = PlacesLimit(max: Int(n(2)), pauses: f[3] == "pause") }
        case "INUSE" where f.count >= 4:
            if n(2) >= 2 { inUse[f[1]] = InUse(count: Int(n(2)), networks: f[3].split(separator: ",").map(String.init)) }
        case "UNCOUNTED" where f.count >= 2:
            uncounted.append(f[1])
        case "HOUR" where f.count >= 4:
            if let h = Int(f[1]), (0...23).contains(h) {
                hourly[h] = HourTraffic(hour: h, down: n(2), up: n(3))
            }
        default:
            return false
        }
        return true
    }

    static func parse(_ text: String) -> UsageState? {
        var u = UsageState(), seen = false
        for line in text.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            if f.first == "USAGEAT" { seen = true }
            if seen { _ = u.apply(f) }
        }
        return seen ? u : nil
    }
}

/// CSV / JSON exporter for traffic & usage reports (30-day daily traffic, hourly buckets, and per-device usage).
enum TrafficExport {
    private static func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    static func csv(server: String, days: [DayTraffic], usage: UsageState?) -> String {
        var lines: [String] = ["# VPN Sync Traffic Report — \(server)"]
        if let u = usage, !u.usage.isEmpty {
            lines.append("")
            lines.append("# Device Usage (bytes)")
            lines.append("device,person,today_down,today_up,today_total,month_down,month_up,month_total")
            for (name, du) in u.usage.sorted(by: { $0.value.month > $1.value.month }) {
                let person = u.person[name] ?? ""
                lines.append("\(csvEscape(name)),\(csvEscape(person)),\(du.todayDown),\(du.todayUp),\(du.today),\(du.monthDown),\(du.monthUp),\(du.month)")
            }
        }
        if let u = usage, !u.hourly.isEmpty {
            lines.append("")
            lines.append("# Hourly Traffic Today (bytes)")
            lines.append("hour,down,up,total")
            for h in u.hourlySeries {
                lines.append("\(h.label),\(h.down),\(h.up),\(h.total)")
            }
        }
        if !days.isEmpty {
            lines.append("")
            lines.append("# Server Traffic Per Day (bytes)")
            lines.append("day,in_bytes,out_bytes,total_bytes")
            for d in days.sorted(by: { $0.day < $1.day }) {
                lines.append("\(d.day),\(d.rx),\(d.tx),\(d.total)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func json(server: String, days: [DayTraffic], usage: UsageState?) -> String {
        var root: [String: Any] = ["server": server, "exported_at": ISO8601DateFormatter().string(from: Date())]
        if let u = usage {
            root["day"] = u.day
            root["devices"] = u.usage.sorted(by: { $0.value.month > $1.value.month }).map { name, du -> [String: Any] in
                ["name": name, "person": u.person[name] ?? "", "today_down": du.todayDown, "today_up": du.todayUp,
                 "month_down": du.monthDown, "month_up": du.monthUp]
            }
            if !u.hourly.isEmpty {
                root["hourly"] = u.hourlySeries.map { ["hour": $0.label, "down": $0.down, "up": $0.up, "total": $0.total] as [String: Any] }
            }
        }
        root["daily"] = days.sorted(by: { $0.day < $1.day }).map { ["day": $0.day, "in": $0.rx, "out": $0.tx, "total": $0.total] as [String: Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return "{}\n" }
        return str + "\n"
    }
}
