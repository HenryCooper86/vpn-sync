// A device's profile files as they come from the server (a plain tar), and where each is kept.
// Foundation only, so the tests can compile it.
import Foundation

struct ProfileFile: Identifiable, Hashable {
    let url: URL
    /// the add-on a Links/<add-on>/… file belongs to
    var addon: String? = nil
    /// An AmneziaWG profile for the stronger disguise, which only newer apps can read.
    var stronger = false
    var id: URL { url }
    var name: String { url.lastPathComponent }
    /// "WireGuard", "OpenVPN", "Hysteria2 link"…
    var label: String {
        switch url.pathExtension {
        case "conf": return addon.map(portLabel) ?? "WireGuard"
        case "ovpn": return "OpenVPN"
        case "txt": return addon.map { String(localized: "\(portLabel($0)) link") } ?? String(localized: "VLESS + Reality link")
        default: return url.pathExtension
        }
    }
    var isWireGuard: Bool { url.pathExtension == "conf" && addon == nil }
    var symbol: String {
        switch url.pathExtension {
        case "conf": return "bolt.horizontal.circle"
        case "ovpn": return "lock.shield"
        case "txt": return "link"
        default: return "doc"
        }
    }
}

extension ProfileFile {
    /// Where a tar entry goes: Links/<name>.txt files are kept apart per add-on (they share the device's name).
    static func place(_ path: String) -> (addon: String?, file: String) {
        let parts = path.split(separator: "/").map(String.init)
        let addon = parts.count >= 3 && parts[parts.count - 3] == "Links" ? parts[parts.count - 2] : nil
        let raw = addon.map { "\($0)-\(parts.last!)" } ?? (path as NSString).lastPathComponent
        let file = (raw.isEmpty || raw == "." || raw == "..") ? "" : raw
        return (addon, file)
    }

    /// WireGuard, OpenVPN, the add-ons' profiles (AmneziaWG), then the links
    static func sorted(_ files: [ProfileFile]) -> [ProfileFile] {
        func rank(_ f: ProfileFile) -> Int { ["conf", "ovpn", "", "txt"].firstIndex(of: f.addon != nil && f.url.pathExtension == "conf" ? "" : f.url.pathExtension) ?? 9 }
        return files.sorted { rank($0) < rank($1) }
    }
}

enum Tar {
    /// Minimal tar reader (ustar and GNU long names): regular files only.
    static func read(_ d: Data) throws -> [(String, Data)] {
        var out: [(String, Data)] = []
        var i = d.startIndex
        var longName: String?
        func field(_ off: Int, _ len: Int) -> String {
            let b = d[(i + off)..<(i + off + len)]
            return String(decoding: b.prefix { $0 != 0 }, as: UTF8.self)
        }
        while i + 512 <= d.endIndex {
            if d[i..<(i + 512)].allSatisfy({ $0 == 0 }) { break }
            var name = field(0, 100)
            let prefix = field(345, 155)
            if !prefix.isEmpty && field(257, 5) == "ustar" { name = prefix + "/" + name }
            let size = Int(field(124, 12).trimmingCharacters(in: .whitespaces), radix: 8) ?? 0
            let type = d[i + 156]
            guard size >= 0 else { throw StoreError.failed(String(localized: "The profiles came back incomplete.")) }
            let start = i + 512, end = start + size
            guard end >= start, end <= d.endIndex else { throw StoreError.failed(String(localized: "The profiles came back incomplete.")) }
            let body = d.subdata(in: start..<end)
            switch type {
            case UInt8(ascii: "L"): longName = String(decoding: body.prefix { $0 != 0 }, as: UTF8.self)
            case UInt8(ascii: "0"), 0:
                out.append((longName ?? name, body)); longName = nil
            default: longName = nil      // directories, pax headers
            }
            i = start + ((size + 511) / 512) * 512
        }
        return out
    }
}
