// Shared by the Mac and iPhone apps (Foundation only).
// Trends: every day the server has kept (vpn-usage history: HISTORYAT / DAY / MONTH lines), and what follows
// from them: this month against the last, the busiest weekday, a calendar of the last half year, and where the
// month is heading. tests/parity/history.txt holds this and the Kotlin twin (UsageHistory.kt) to the same answers.
import Foundation

/// A calendar day as a number (days since 1970-01-01), for sums that no time zone or clock change can shift.
enum DayNumber {
    static func of(_ s: String) -> Int? {
        let p = s.split(separator: "-", omittingEmptySubsequences: false)
        guard s.utf8.count == 10, p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]),
              y > 0, (1...12).contains(m), d >= 1, d <= length(y, m) else { return nil }
        return number(y, m, d)
    }
    static func string(_ n: Int) -> String { let c = civil(n); return String(format: "%04d-%02d-%02d", c.y, c.m, c.d) }
    /// 0 = Monday
    static func weekday(_ n: Int) -> Int { ((n + 3) % 7 + 7) % 7 }
    static func length(_ y: Int, _ m: Int) -> Int {
        m == 2 ? (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) ? 29 : 28) : [4, 6, 9, 11].contains(m) ? 30 : 31
    }
    /// (the years counted from 1 March, so that the leap day is a year's last)
    static func number(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let a = m > 2 ? y : y - 1
        let dayOfYear = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1
        return a * 365 + a / 4 - a / 100 + a / 400 + dayOfYear - 719468
    }
    static func civil(_ n: Int) -> (y: Int, m: Int, d: Int) {
        let z = n + 719468
        let era = z / 146097, e = z % 146097
        let yoe = (e - e / 1460 + e / 36524 - e / 146096) / 365
        let doy = e - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let m = mp < 10 ? mp + 3 : mp - 9
        return (era * 400 + yoe + (m <= 2 ? 1 : 0), m, doy - (153 * mp + 2) / 5 + 1)
    }
}

struct UsageHistory: Equatable {
    struct Day: Equatable, Identifiable {
        var number: Int
        var down: Int64 = 0, up: Int64 = 0
        var id: Int { number }
        var date: String { DayNumber.string(number) }
        var total: Int64 { down + up }
    }
    struct Share: Equatable { var month: String, name: String, down: Int64, up: Int64; var total: Int64 { down + up } }

    /// On the server's clock, as DayNumber.
    var today: Int
    /// From the first day counted to today, without gaps: a day the server was off has nothing.
    var days: [Day]
    /// What each device used each month.
    var months: [Share]

    static func parse(_ out: String) -> UsageHistory? {
        var today: Int?
        var found: [Int: Day] = [:], months: [Share] = []
        for line in out.split(whereSeparator: \.isNewline) {
            let f = line.components(separatedBy: "\t")
            switch f[0] {
            case "HISTORYAT": today = f[safe: 2].flatMap(DayNumber.of)
            case "DAY":
                guard f.count >= 4, let n = DayNumber.of(f[1]), let d = Int64(f[2]), let u = Int64(f[3]), d >= 0, u >= 0 else { continue }
                found[n] = Day(number: n, down: d, up: u)
            case "MONTH":
                guard f.count >= 5, f[1].utf8.count == 7, DayNumber.of(f[1] + "-01") != nil, let d = Int64(f[3]), let u = Int64(f[4]), d >= 0, u >= 0 else { continue }
                months.append(Share(month: f[1], name: f[2], down: d, up: u))
            default: continue
            }
        }
        guard let today else { return nil }
        // (a file from a clock that was wrong once: not after today, and not years before)
        let kept = found.filter { $0.key <= today && $0.key > today - 500 }
        let first = kept.keys.min() ?? today
        return UsageHistory(today: today, days: (first...today).map { kept[$0] ?? Day(number: $0) }, months: months)
    }

    var isEmpty: Bool { !days.contains { $0.total > 0 } }
    private func sum(_ a: Int, _ b: Int) -> Int64 { a > b ? 0 : days.lazy.filter { $0.number >= a && $0.number <= b }.reduce(0) { $0 + $1.total } }
    private var firstOfMonth: Int { let c = DayNumber.civil(today); return DayNumber.number(c.y, c.m, 1) }
    private var lastOfMonth: Int { let c = DayNumber.civil(today); return firstOfMonth + DayNumber.length(c.y, c.m) - 1 }

    var monthSoFar: Int64 { sum(firstOfMonth, today) }

    /// This month against the same days of the last one, whole days only (today isn't over), in percent: -12 is
    /// 12% less. nil: on the 1st, or when the last month wasn't counted from its start or had nothing.
    var change: (percent: Int, days: Int)? {
        let first = firstOfMonth, whole = today - first
        let c = DayNumber.civil(first - 1), before = DayNumber.number(c.y, c.m, 1)
        guard whole >= 1, let counted = days.first?.number, counted <= before else { return nil }
        // (the 30th and 31st after a shorter month: both up to its last day)
        let n = min(whole, DayNumber.length(c.y, c.m))
        let then = sum(before, before + n - 1), now = sum(first, first + n - 1)
        guard then > 0 else { return nil }
        return (Int((Double(now - then) * 100 / Double(then)).rounded()), n)
    }

    /// What a day of each weekday used on average over the last 12 weeks, Monday first. nil under two whole weeks.
    var week: [Int64]? {
        let past = days.filter { $0.number < today && $0.number >= today - 84 }
        guard past.count >= 14, past.contains(where: { $0.total > 0 }) else { return nil }
        return (0..<7).map { d in
            let of = past.filter { DayNumber.weekday($0.number) == d }
            return of.isEmpty ? 0 : of.reduce(0) { $0 + $1.total } / Int64(of.count)
        }
    }
    /// 0 = Monday
    var busiestWeekday: Int? { week.map { w in w.indices.max { (w[$0], -$0) < (w[$1], -$1) }! } }

    /// The last `weeks` weeks as columns from Monday to Sunday. nil: not counted yet, or still to come.
    func calendar(weeks: Int) -> [[Day?]] {
        let start = today - DayNumber.weekday(today) - 7 * (weeks - 1)
        guard let first = days.first?.number else { return [] }
        return (0..<weeks).map { w in (0..<7).map { d in
            let n = start + w * 7 + d
            return n < first || n > today ? nil : days[n - first]
        } }
    }
    /// How strongly the calendar colors a day: 0 for nothing, then 1 to 4, a quarter of the days that had any each.
    /// (By rank: one day of updates wouldn't leave every other day pale.)
    func levels(weeks: Int) -> (Int64) -> Int {
        let used = calendar(weeks: weeks).joined().compactMap { $0?.total }.filter { $0 > 0 }.sorted()
        guard !used.isEmpty else { return { _ in 0 } }
        let cuts = (1...3).map { used[min($0 * used.count / 4, used.count - 1)] }
        return { v in v <= 0 ? 0 : 1 + cuts.filter { v >= $0 && used[0] != used[used.count - 1] }.count }
    }

    /// The months that have data or lie between ones that do, the newest 12, oldest first.
    var monthly: [(month: String, total: Int64)] {
        var by: [String: Int64] = [:]
        for d in days { by[String(d.date.prefix(7)), default: 0] += d.total }
        return by.sorted { $0.key < $1.key }.suffix(12).map { ($0.key, $0.value) }
    }
    /// Who used the most in a month.
    func top(_ month: String) -> [Share] { months.filter { $0.month == month && $0.total > 0 }.sorted { ($1.total, $0.name) < ($0.total, $1.name) } }

    /// A whole day's use of late: the average of the last 7 (at least 3) whole days. nil: too little to say.
    var pace: Int64? {
        let past = days.filter { $0.number < today }.suffix(7)
        guard past.count >= 3 else { return nil }
        let p = past.reduce(0) { $0 + $1.total } / Int64(past.count)
        return p > 0 ? p : nil
    }
    /// What the month comes to if it goes on like that.
    var monthAtThisPace: Int64? {
        guard let pace, lastOfMonth > today else { return nil }
        return monthSoFar + max(0, pace - (days.last?.total ?? 0)) + pace * Int64(lastOfMonth - today)
    }
    /// The day this month on which a monthly limit is used up, at this pace. nil: not this month (or it is already).
    func reaches(_ limit: Int64) -> String? {
        guard let pace, limit > 0 else { return nil }
        var used = monthSoFar
        guard used < limit else { return nil }
        used += max(0, pace - (days.last?.total ?? 0))
        for n in today...lastOfMonth {
            if n > today { used += pace }
            if used >= limit { return DayNumber.string(n) }
        }
        return nil
    }
}

/// Trends in words, the same in both apps.
extension UsageHistory {
    var changeText: String? {
        guard let c = change else { return nil }
        if c.percent == 0 { return String(localized: "The same as in these days last month") }
        return c.percent > 0 ? String(localized: "\(c.percent)% more than in the same days last month") : String(localized: "\(-c.percent)% less than in the same days last month")
    }
    var paceText: String? { monthAtThisPace.map { String(localized: "At this pace about \(formatBytes($0)) by the end of the month") } }
    func reachesText(_ limit: Int64) -> String? { reaches(limit).map { String(localized: "At this pace its limit is used up around \(ServerDay.label($0))") } }
    /// Monday first, in the app's language.
    static func weekdayName(_ i: Int, short: Bool = false) -> String {
        let c = Calendar.current
        let names = short ? c.shortStandaloneWeekdaySymbols : c.standaloneWeekdaySymbols
        return names[(i + 1) % 7]
    }
    static func weekdayLetter(_ i: Int) -> String { Calendar.current.veryShortStandaloneWeekdaySymbols[(i + 1) % 7] }
    var weekText: String? {
        guard let w = week, let b = busiestWeekday else { return nil }
        return String(localized: "Busiest: \(Self.weekdayName(b)), \(formatBytes(w[b])) on average")
    }
    static func monthName(_ month: String, short: Bool = false) -> String {
        guard let d = ServerDay.date(month + "-15") else { return month }
        return short ? d.formatted(.dateTime.month(.abbreviated)) : d.formatted(.dateTime.month(.wide).year())
    }
}
