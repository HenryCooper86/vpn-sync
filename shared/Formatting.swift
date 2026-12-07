// Shared by the Mac and iPhone apps (Foundation only).
import Foundation

func formatBytes(_ b: Int64) -> String {
    if b == 0 { return "0 B" }                 // ByteCountFormatter says "Zero KB"
    let f = ByteCountFormatter(); f.countStyle = .binary
    return f.string(fromByteCount: b)
}

/// A speed in bytes or bits per second, following the MB/s / Mbit/s choice in the Traffic tab.
func formatRate(_ bytesPerSec: Double) -> String {
    if UserDefaults.standard.string(forKey: "rateUnit") == "bits" {
        let b = bytesPerSec * 8
        switch b {
        case ..<1_000: return "\(Int(b)) bit/s"
        case ..<1_000_000: return String(format: "%.0f kbit/s", b / 1_000)
        case ..<1_000_000_000: return String(format: b < 10_000_000 ? "%.1f Mbit/s" : "%.0f Mbit/s", b / 1_000_000)
        default: return String(format: "%.2f Gbit/s", b / 1_000_000_000)
        }
    }
    if bytesPerSec < 1024 { return "\(Int(bytesPerSec)) B/s" }
    let f = ByteCountFormatter(); f.countStyle = .binary; f.allowedUnits = [.useKB, .useMB, .useGB]
    return f.string(fromByteCount: Int64(bytesPerSec)) + "/s"
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Between items of a list of names shown to the user ("tv, laptop"): ", " in English, "、" in Chinese.
var listSep: String { String(localized: "list-separator", defaultValue: ", ", comment: "between items of a list of names, e.g. 'tv, laptop'") }
/// Between clauses of a summary ("1 paused, 2 near a limit"): ", " in English, "，" in Chinese.
var clauseSep: String { String(localized: "clause-separator", defaultValue: ", ", comment: "between clauses, e.g. '1 paused, 2 near a limit'") }
/// Two sentences, one after the other, with a space between them where the language has one.
func sentences(_ a: String, _ b: String) -> String { a + (a.hasSuffix("。") ? "" : " ") + b }

/// The platform an OpenVPN client reports (IV_PLAT), as people know it.
func clientPlatformName(_ p: String) -> String {
    switch p.lowercased() {
    case "win": return "Windows"
    case "mac": return "macOS"
    case "ios": return "iOS"
    case "android": return "Android"
    case "linux": return "Linux"
    default: return p
    }
}

/// Splits typed device names on commas, spaces and newlines, including the Chinese
/// punctuation a Chinese keyboard types (，、；and the full-width space).
func parseNames(_ text: String) -> [String] {
    text.components(separatedBy: CharacterSet(charactersIn: ",;，、；\u{3000} \n\t")).filter { !$0.isEmpty }
}

/// Text that arrives in pieces (a pipe's reads): a character split between two pieces waits for its rest,
/// instead of turning into two � (a Chinese device name in a watcher's line, say).
final class UTF8Pieces: @unchecked Sendable {      // (locked: a pipe's last read and its end can overlap)
    private var held: [UInt8] = []
    private let lock = NSLock()
    func next(_ d: Data) -> String {
        lock.lock(); defer { lock.unlock() }
        let b = held + [UInt8](d)
        var cut = b.count
        // the last character: from its first byte (not 10xxxxxx), at most 4 bytes back
        var i = b.count - 1
        while i >= 0 && i >= b.count - 4 {
            let c = b[i]
            if c & 0xC0 != 0x80 {
                let need = c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : c >= 0xC0 ? 2 : 1
                if b.count - i < need { cut = i }
                break
            }
            i -= 1
        }
        held = Array(b[cut...])
        return String(decoding: b[..<cut], as: UTF8.self)
    }
    /// What's still held at the end (a damaged last character).
    func rest() -> String {
        lock.lock(); defer { lock.unlock() }
        defer { held = [] }
        return String(decoding: held, as: UTF8.self)
    }
}
