// Shared by the Mac and iPhone apps, and the demo command (Foundation only).
import Foundation

/// The server tools that belong to this version of the apps (server/lib/VERSION; a test compares them).
enum ServerTools {
    static let version = "1.2.0"
    enum State: Equatable { case current, older, newer }

    /// `theirs` as the server says it; "": it doesn't, so they're from before 1.2.0.
    static func state(_ theirs: String, mine: String = version) -> State {
        let a = parts(theirs), b = parts(mine)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? .older : .newer }
        }
        return .current
    }
    private static func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
}
