// The plan for backups (~/.config/vpn-sync/backups.json), which the Mac app and vpn-sync backups both read and write:
// when a server's backup is due, what a backup is called, and which older ones go. Foundation only, so that
// tests/test_shared.swift can ask it the same as tests/test_cli.py asks vpn-sync (tests/parity/backups.json).
import Foundation

struct BackupPlan: Codable, Equatable {
    enum Every: String, Codable, CaseIterable { case off, day, week }
    struct Result: Codable, Equatable {
        var tried: Date?, made: Date?
        var file: String?           // the newest backup, by name
        var error: String?          // of the last try; nil: it worked
        var warned: Date?           // last notification
    }
    var folder = ""
    var every = Every.off
    var skipped: [String] = []      // servers left out; a new server is in
    var keep = 5
    var results: [String: Result] = [:]

    init() {}
    /// A file from another version keeps what can be read of it.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        folder = (try? c.decode(String.self, forKey: .folder)) ?? ""
        every = (try? c.decode(Every.self, forKey: .every)) ?? .off
        skipped = (try? c.decode([String].self, forKey: .skipped)) ?? []
        keep = max(1, (try? c.decode(Int.self, forKey: .keep)) ?? 5)
        results = (try? c.decode([String: Result].self, forKey: .results)) ?? [:]
    }

    /// Whether a server's backup is overdue. One that failed is tried again after 3 hours.
    func due(_ s: String, now: Date = Date()) -> Bool {
        guard every != .off, !folder.isEmpty, !skipped.contains(s) else { return false }
        let r = results[s] ?? Result()
        if r.error != nil, let t = r.tried, t <= now, now.timeIntervalSince(t) < 3 * 3600 { return false }
        guard let made = r.made, made <= now else { return true }
        return now.timeIntervalSince(made) >= (every == .day ? 86_400 : 7 * 86_400) - 900
    }

    static func fileName(_ s: String, at d: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd-HHmm"
        return "VPNSync-\(s)-\(f.string(from: d)).vpnbackup"
    }

    /// Of the names in a folder, a server's backups past the newest `keep`: only names this feature makes.
    /// The one just made always stays: after a journey its name may come before an older one's.
    static func outdated(_ names: [String], server s: String, keep: Int, made: String? = nil) -> [String] {
        let pattern = "^VPNSync-\(NSRegularExpression.escapedPattern(for: s))-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}\\.vpnbackup$"
        let mine = names.filter { $0.range(of: pattern, options: .regularExpression) != nil }.sorted(by: >)
        guard let made, mine.contains(made) else { return Array(mine.dropFirst(max(1, keep))) }
        return Array(mine.filter { $0 != made }.dropFirst(max(1, keep) - 1))
    }
}
