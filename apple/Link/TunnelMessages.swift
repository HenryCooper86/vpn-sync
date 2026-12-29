// What the app and the tunnel extension say to each other.
import Foundation

/// How the tunnel does: bytes since it's up, and when the server last answered (nil: not yet).
struct TunnelStats: Codable, Equatable {
    var received: UInt64 = 0, sent: UInt64 = 0
    var answered: Date?

    /// From what WireGuard says about itself. That has the keys in it too, so it stays in the extension; only this leaves it.
    init(runtime: String) {
        for l in runtime.split(separator: "\n") {
            let v = l.split(separator: "=", maxSplits: 1)
            guard v.count == 2, let n = UInt64(v[1]) else { continue }
            switch v[0] {
            case "rx_bytes": received &+= n
            case "tx_bytes": sent &+= n
            case "last_handshake_time_sec" where n > 0: answered = max(answered ?? .distantPast, Date(timeIntervalSince1970: TimeInterval(n)))
            default: break
            }
        }
    }

    init(received: UInt64 = 0, sent: UInt64 = 0, answered: Date? = nil) { self.received = received; self.sent = sent; self.answered = answered }
}

/// What the app asks a tunnel that is up.
enum TunnelMessage: Equatable {
    /// Answered with a TunnelStats in JSON.
    case stats
    /// Go on with this profile, in place of the one it has: the tunnel stays, and so does the block. Answered with one byte, 0 or a TunnelFault.
    case profile(String)

    var data: Data {
        switch self {
        case .stats: return Data([0])
        case .profile(let p): return Data([1]) + Data(p.utf8)
        }
    }

    init?(_ d: Data) {
        switch d.first {
        case 0 where d.count == 1: self = .stats
        case 1: guard let p = String(data: d.dropFirst(), encoding: .utf8) else { return nil }; self = .profile(p)
        default: return nil
        }
    }
}

/// Why the extension couldn't. The system carries it to the app as an NSError.
enum TunnelFault: Int, Error, CustomNSError {
    /// The profile is refused (TunnelProfile).
    case profile = 1
    /// It has none: the system started it, and the app has to hand one over first.
    case noProfile = 2
    /// The server's name wasn't found.
    case noName = 3
    /// The system didn't take the addresses and routes.
    case settings = 4
    /// WireGuard didn't start.
    case engine = 5
    /// Nothing went wrong: it was started only to forget its profile (Mac).
    case forgotten = 6

    static let errorDomain = "local.vpnsync.tunnel"
    var errorCode: Int { rawValue }

    init?(_ e: Error?) {
        guard let e = e as NSError?, e.domain == Self.errorDomain else { return nil }
        self.init(rawValue: e.code)
    }
}

/// The names both sides use in what the app hands over.
enum TunnelKey {
    /// In the connection's settings: what its profile is kept under.
    static let id = "id"
    /// In what the Mac's extension is started with: the profile, or that it's to forget the one it kept.
    static let profile = "profile", forget = "forget"
    /// In the iPhone extension's Info.plist: the keychain group it shares with the app.
    static let group = "VPNSyncKeychainGroup"
}
