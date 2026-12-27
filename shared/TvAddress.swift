// Where VPN Sync on a TV waits for a profile, and its code: what the TV shows and its QR code says (docs/tv-app.md). The same
// rules as the Kotlin apps' (multiplatform/…/tv/TvCode.kt) and the command's (vpn-sync to-tv).
import Foundation

struct TvAddress: Equatable {
    let host: String
    let port: UInt16
    let code: String

    /// The port the TV takes when it's free.
    static let usual: UInt16 = 47800
    static let codeLength = 12
    var at: String { "\(host):\(port)" }
    /// As the TV shows it: "7K2M-9QXA-4TBE".
    var shownCode: String {
        stride(from: 0, to: code.count, by: 4).map { String(code.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }

    init(host: String, port: UInt16, code: String) { self.host = host; self.port = port; self.code = code }

    /// What was typed. Nil unless the address is one of a home network and the code is whole.
    init?(at: String, code: String) {
        guard let place = Self.place(at), let c = Self.code(code) else { return nil }
        host = place.host; port = place.port; self.code = c
    }

    /// The TV's QR code: vpnsync://tv?at=192.168.1.20:47800&code=7K2M9QXA4TBE
    init?(link: URL) {
        guard link.scheme?.lowercased() == "vpnsync", link.host == "tv",
              let q = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let at = q.first(where: { $0.name == "at" })?.value, let code = q.first(where: { $0.name == "code" })?.value else { return nil }
        self.init(at: at, code: code)
    }

    /// Capitals or not, with spaces and dashes or without; O is 0, and I and L are 1.
    static func code(_ typed: String) -> String? {
        let c = String(typed.uppercased().filter { $0 != "-" && !$0.isWhitespace }.map { $0 == "O" ? "0" : $0 == "I" || $0 == "L" ? "1" : $0 })
        return c.count == codeLength && c.allSatisfy { "0123456789ABCDEFGHJKMNPQRSTVWXYZ".contains($0) } ? c : nil
    }

    /// "192.168.1.20" or "192.168.1.20:47800", private addresses only: a profile never goes to one on the internet.
    static func place(_ typed: String) -> (host: String, port: UInt16)? {
        let parts = typed.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count) else { return nil }
        let digits = { (s: String, most: Int) in !s.isEmpty && s.count <= most && s.allSatisfy { $0.isASCII && $0.isNumber } }
        let b = parts[0].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard b.count == 4, b.allSatisfy({ digits($0, 3) }) else { return nil }
        let n = b.compactMap { Int($0) }
        guard n.count == 4, n.allSatisfy({ $0 < 256 }),
              n[0] == 10 || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 192 && n[1] == 168) || (n[0] == 169 && n[1] == 254) else { return nil }
        var port = usual
        if parts.count == 2 { guard digits(parts[1], 5), let p = UInt16(parts[1]), p > 0 else { return nil }; port = p }
        return (n.map(String.init).joined(separator: "."), port)
    }

    /// Typed whole, and not one of a home network.
    static func isWrong(_ typed: String) -> Bool { typed.filter { $0 == "." }.count >= 3 && !typed.hasSuffix(".") && place(typed) == nil }
}

/// How it went, said the same in every app.
enum TvAnswer: Equatable {
    case sent, noTV, wrongCode, disguised, notTaken, tooOld, unknown

    /// What `vpn-sync to-tv` ended with; nil when it didn't get as far as the TV.
    init?(command out: String) {
        if out.contains("is on the TV now") { self = .sent }
        else if out.contains("no TV waits at") { self = .noTV }
        else if out.contains("that isn't the code on the TV") { self = .wrongCode }
        else if out.contains("has the stronger disguise, which the TV app") { self = .disguised }
        else if out.contains("the TV didn't take the ") { self = .notTaken }
        else if out.contains("too old to manage servers") { self = .tooOld }
        else if out.contains("lost the connection to the TV") { self = .unknown }
        else { return nil }
    }

    /// `servers`: they were sent, not a profile.
    func said(_ at: String, servers: Bool = false) -> String {
        switch self {
        case .sent: ""
        case .noTV: String(localized: "No TV answered at \(at). Its code must still be on the screen, both must be on the same network, and any other VPN app on the TV must be off.")
        case .wrongCode: String(localized: "That isn't the code on the TV. After 10 wrong ones the TV needs a new code.")
        case .disguised: String(localized: "This profile has the stronger disguise, which the TV app can't use yet.")
        case .notTaken: servers ? String(localized: "The TV didn't take the servers.") : String(localized: "The TV didn't take the profile.")
        case .tooOld: String(localized: "The TV's VPN Sync is too old for this. Update it there first.")
        case .unknown: servers ? String(localized: "The connection to the TV broke off, so it isn't known whether it has the servers. Look at the TV.") : String(localized: "The connection to the TV broke off, so it isn't known whether it has the profile. Look at the TV.")
        }
    }
}
