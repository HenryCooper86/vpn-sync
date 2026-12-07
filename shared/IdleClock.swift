// Shared (Foundation only). Idle auto-stop: how long a server has been seen live and unused.
// It only counts time this Mac watched without a gap, so a night of sleep or a lost link
// never adds up to "idle"; the clock starts again instead. No I/O.
import Foundation

struct IdleClock {
    /// Where idle time is counted from, per server
    private var since: [String: Date] = [:]
    /// When each server was last checked while live
    private var seen: [String: Date] = [:]
    /// More than this between two checks (sleep, network change) and the clock starts over.
    static let maxGap: TimeInterval = 600
    /// Interface traffic above this many bytes per second between two snapshots counts as use
    /// (the watch connection itself is about 1 KB/s).
    static let useRate: Double = 10_000

    /// The server isn't being watched live: nothing is known about it.
    mutating func lost(_ s: String) { since[s] = nil; seen[s] = nil }

    /// Call at every check of a live server. `lastUse`: the last time the watcher saw use (nil: never);
    /// `liveSince`: when its live link began; `lastSnapshot`: when the last snapshot arrived (this Mac's clock).
    /// Returns true when the server has had no use for `hours` of continuous observation
    /// (the clock then starts over).
    mutating func shouldStop(_ s: String, now: Date, lastUse: Date?, liveSince: Date?, lastSnapshot: Date?, hours: Int) -> Bool {
        defer { seen[s] = now }
        let fresh = lastSnapshot.map { now.timeIntervalSince($0) <= Self.maxGap } ?? false
        let continuous = seen[s].map { now.timeIntervalSince($0) <= Self.maxGap && (liveSince ?? now) <= $0 } ?? false
        guard fresh, continuous, let start = since[s] else {
            since[s] = now       // a gap in watching: count from here
            return false
        }
        let idleFrom = max(start, lastUse ?? .distantPast)
        since[s] = idleFrom
        if now.timeIntervalSince(idleFrom) >= Double(hours) * 3600 { since[s] = nil; seen[s] = nil; return true }
        return false
    }
}
