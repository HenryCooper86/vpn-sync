// Shared code (Foundation and CryptoKit only); the Mac app uses it, the iPhone app has no Update button. What the Update button trusts (docs/updates.md): not
// GitHub, not the network, but one Ed25519 key. A release's SHA256SUMS is signed with it: the message is the line
// "vpn-sync release" and a newline, then the file's bytes as they are; SHA256SUMS.sig is the 64-byte signature in base64 on
// one line. Here is everything about that which needs no network: the signature, the line for the app's file, the version.
import Foundation
import CryptoKit

enum SignedRelease {
    /// The public halves of the keys releases are signed with, in base64 (the key's 32 bytes). packaging/update-keys.txt
    /// has the same list, and a test checks that they agree. A new key comes here a release before an old one goes.
    static let keys = ["EI2XYyDtAK6uvdfw3Wmu74yad9IXHRRuaCQ308ovv+w="]
    /// Where the files of release v<version> are. The address is made here from the version, never taken from an answer.
    static let downloads = "https://github.com/HenryCooper86/vpn-sync/releases/download"
    /// The most that is read of each file: a SHA256SUMS, a signature, the app itself.
    static let sumsCap = 64 * 1024, sigCap = 1024
    static let downloadCap: Int64 = 300 * 1024 * 1024
    /// What comes before SHA256SUMS in the signed message, so that the key's signatures can't stand for anything else.
    static let prefix = Data("vpn-sync release\n".utf8)

    enum Problem: Error, Equatable {
        /// The signature isn't one of the keys' over this SHA256SUMS (or isn't a signature at all).
        case notSigned
        /// Signed, but without exactly one good line for the file.
        case noLine
        /// Not a version, or not newer than the app's own.
        case notNewer
    }

    /// The Mac app's file in release `version`.
    static func macFile(_ version: String) -> String { "VPN-Sync-\(version).zip" }

    /// The address of a file of release `version`; nil for a version that isn't one (it goes into the address).
    static func address(_ name: String, version: String, base: String = downloads) -> URL? {
        guard isVersion(version) else { return nil }
        return URL(string: "\(base)/v\(version)/\(name)")
    }

    /// True when `sig` (the .sig file as it was downloaded) is a good signature over `sums` by one of `keys`.
    static func signed(_ sums: Data, sig: Data, keys: [String] = keys) -> Bool {
        guard !sums.isEmpty, sums.count <= sumsCap, !sig.isEmpty, sig.count <= sigCap else { return false }
        // (one line of base64: the newline at its end is fine, anything else in it isn't base64)
        let text = String(decoding: sig, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let s = Data(base64Encoded: text), s.count == 64 else { return false }
        let message = prefix + sums
        for k in keys {
            guard let raw = Data(base64Encoded: k), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { continue }
            if key.isValidSignature(s, for: message) { return true }
        }
        return false
    }

    /// The SHA-256 (64 lowercase hex digits) SHA256SUMS gives for `name`. Nil when the file isn't the list sha256sum makes,
    /// each line "<64 lowercase hex>  <name>" (a line that isn't, anywhere in it, and nothing is taken from it: it was made by the
    /// release workflow, so anything else means something is wrong), or has no line or more than one for `name`.
    static func sha256(of name: String, in sums: Data) -> String? {
        guard !sums.isEmpty, sums.count <= sumsCap else { return nil }
        var lines = sums.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        // (the newline after the last line, as sha256sum writes it)
        if lines.last?.isEmpty == true { lines.removeLast() }
        var found: [String] = []
        for raw in lines {
            guard let line = String(data: Data(raw), encoding: .utf8), line.utf8.count > 66 else { return nil }
            let hex = line.prefix(64), rest = line.dropFirst(64)
            guard hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }), rest.hasPrefix("  ") else { return nil }
            let file = rest.dropFirst(2)
            // (no further spaces, tabs or control characters at either end, and no other line ending: what sha256sum doesn't write)
            guard !file.isEmpty, file.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f }), file.first != " ", file.last != " " else { return nil }
            if file == name { found.append(String(hex)) }
        }
        return found.count == 1 ? found[0] : nil
    }

    /// A version as the releases have them: 2 to 4 numbers with dots between them.
    static func isVersion(_ v: String) -> Bool { numbers(v) != nil }

    /// True when `a` is a newer version than `b` (1.10.0 is newer than 1.9.9; 1.13 and 1.13.0 are the same); nil when one isn't a version.
    static func isNewer(_ a: String, than b: String) -> Bool? {
        guard let x = numbers(a), let y = numbers(b) else { return nil }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    private static func numbers(_ v: String) -> [Int]? {
        let parts = v.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...4).contains(parts.count) else { return nil }
        var out: [Int] = []
        for p in parts {
            // (digits only, and not so many that they stop being a number)
            guard !p.isEmpty, p.count <= 9, p.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(p) else { return nil }
            out.append(n)
        }
        return out
    }

    /// All of it, in the order the app asks: is SHA256SUMS signed, is `version` newer than `mine`, and the one SHA-256 for `file`.
    static func check(sums: Data, sig: Data, file: String, version: String, mine: String, keys: [String] = keys) -> Result<String, Problem> {
        guard signed(sums, sig: sig, keys: keys) else { return .failure(.notSigned) }
        guard isNewer(version, than: mine) == true else { return .failure(.notNewer) }
        guard let sha = sha256(of: file, in: sums) else { return .failure(.noLine) }
        return .success(sha)
    }

    /// The SHA-256 of some bytes, as SHA256SUMS writes it.
    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
}
