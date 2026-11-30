// Shared by the Mac and iPhone apps (Foundation only).
// What the 24-hour report's badges, rows and timeline show. Each app draws it: ReportMark has its
// icon and colour there.
import Foundation

/// How a verdict or an issue is marked.
enum ReportMark {
    case good, warning, problem, paused, unused, info
    /// Said for the icon next to an issue, whose text doesn't say how bad it is.
    var spoken: String? {
        switch self {
        case .problem: return String(localized: "Problem")
        case .warning: return String(localized: "Warning")
        default: return nil
        }
    }
}

extension ReportVerdict {
    var mark: ReportMark {
        switch self {
        case .good: return .good
        case .unstable: return .warning
        case .problem: return .problem
        case .paused: return .paused
        case .unused: return .unused
        }
    }
}

extension ReportIssue {
    var mark: ReportMark {
        switch level {
        case .bad: return .problem
        case .warn: return .warning
        case .info: return .info
        }
    }
}

extension ServiceReport {
    /// "running, restarted once, down for 2 min"
    var text: String {
        var t = [state == "active" ? String(localized: "running") : state == "failed" ? String(localized: "failed") : state == "inactive" ? String(localized: "not running") : String(localized: "not known")]
        if restarts > 0 { t.append(String(localized: "restarted \(reportTimes(restarts))")) }
        if failures > 0 { t.append(String(localized: "failed \(reportTimes(failures))")) }
        if down > 0 { t.append(String(localized: "down for \(reportSpan(down))")) }
        return t.joined(separator: clauseSep)
    }
}

extension ReportSegment {
    /// "9:41 – 10:05", "9:41 to now"
    var times: String {
        let a = start.formatted(date: .omitted, time: .shortened)
        return isOpen ? String(localized: "\(a) to now") : "\(a) – \(end.formatted(date: .omitted, time: .shortened))"
    }
}

/// Where the report's times are on a bar of some width.
struct TimelineScale {
    let from: Date, to: Date
    let width: Double

    func x(_ d: Date) -> Double {
        width * min(1, max(0, d.timeIntervalSince(from) / max(1, to.timeIntervalSince(from))))
    }
    /// A stretch of it, never too narrow to see.
    func span(_ a: Date, _ b: Date, atLeast: Double) -> (x: Double, width: Double) { (x(a), max(atLeast, x(b) - x(a))) }
    func span(_ s: ReportSegment) -> (x: Double, width: Double) { span(s.start, s.end, atLeast: 2) }
    func span(_ b: BlockedPeriod) -> (x: Double, width: Double) { span(b.from, b.to, atLeast: 4) }

    /// The times under the bar.
    static func axis(from: Date, to: Date) -> [String] {
        (0..<5).map { from.addingTimeInterval(to.timeIntervalSince(from) * Double($0) / 4).formatted(date: .omitted, time: .shortened) }
    }
    /// A run of short connections is drawn paler.
    static func opacity(_ s: ReportSegment) -> Double { s.count > 1 ? 0.45 : 1 }
}
