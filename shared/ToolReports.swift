// Shared by the Mac and iPhone apps (Foundation only).
// What vpn-sync doctor and vpn-sync history print, read into values.
import Foundation

/// One line of vpn-sync doctor: "This Mac" and each server's name are headings; under them a line for each
/// thing checked: "  ok  …", "  !!  …" (to fix; it ends with the command that does) and "  --  …" (advice).
struct DoctorLine: Equatable {
    enum Kind: Equatable { case heading, ok, fix, advice }
    var kind: Kind
    var text: String
}

struct DoctorReport: Equatable {
    var lines: [DoctorLine] = []
    /// How many lines are marked !!
    var toFix: Int { lines.filter { $0.kind == .fix }.count }

    /// Nil when that isn't a doctor's answer: an older vpn-sync, or one that didn't run.
    static func parse(_ out: String) -> DoctorReport? {
        var r = DoctorReport()
        for l in out.components(separatedBy: "\n") {
            if l.hasPrefix("  ok  ") { r.lines.append(DoctorLine(kind: .ok, text: String(l.dropFirst(6)))) }
            else if l.hasPrefix("  !!  ") { r.lines.append(DoctorLine(kind: .fix, text: String(l.dropFirst(6)))) }
            else if l.hasPrefix("  --  ") { r.lines.append(DoctorLine(kind: .advice, text: String(l.dropFirst(6)))) }
            else if l.isEmpty || l.hasPrefix(" ") || l.hasPrefix("vpn-sync: ") { continue }
            // its last line counts them ("Nothing to fix.", "2 things to fix: the lines marked !!"): the marks say that already
            else if l == "Nothing to fix." || l.contains(" to fix: the line") { continue }
            else { r.lines.append(DoctorLine(kind: .heading, text: l)) }
        }
        return r.lines.contains { $0.kind != .heading } ? r : nil
    }
}

/// One line of vpn-sync history: "2026-12-01 08:00  vpn-sync label tokyo phone Mum".
struct HistoryLine: Equatable {
    var when: String
    var command: String

    static func parse(_ out: String) -> [HistoryLine] {
        out.components(separatedBy: "\n").compactMap { l in
            guard let cut = l.range(of: "  vpn-sync"), l.first?.isNumber == true else { return nil }
            return HistoryLine(when: String(l[..<cut.lowerBound]), command: String(l[cut.lowerBound...].dropFirst(2)))
        }
    }
}
