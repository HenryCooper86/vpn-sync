// Shared by the Mac and iPhone apps (Foundation, CryptoKit, CommonCrypto).
// The file the Mac exports for the iPhone ("VPN Sync servers.vpnsync"): each server's address,
// SSH login, pinned host key and private key, encrypted with a passphrase the Mac shows once.
//
//   { "format": "vpnsync-servers", "version": 1, "kdf": "pbkdf2-sha256", "rounds": 600000,
//     "salt": base64(16 random bytes), "box": base64(AES-GCM sealed box, nonce+ciphertext+tag) }
//
// The sealed JSON is ServerBundle.Payload. The key is PBKDF2-SHA256(passphrase, salt, rounds).
// What 1.7.0 added (a server's provider and id there, the providers' tokens) are optional fields an older app
// leaves aside, so the version stays 1: a 1.7.0 file opens in 1.6.0, and a 1.6.0 file in 1.7.0.
import Foundation
import CryptoKit
import CommonCrypto

struct ExportedServer: Codable, Hashable {
    var name: String
    var host: String
    var user: String
    var port: Int
    var jump: String?          // another exported server's name
    var privateIP: String?     // this server's address as seen from the jump server
    var lastIP: String?
    var hostKey: String        // "ssh-ed25519 AAAA…"
    var key: String            // OpenSSH private key (PEM text)
    var altPort: Int? = nil    // SSH's second port (vpn-ssh-port)
    var region: String? = nil  // Lightsail region and instance name, for Start/Stop Server
    var instance: String? = nil
    var provider: String? = nil    // hetzner, digitalocean or vultr, and the provider's id for it (1.7.0)
    var providerID: String? = nil
}

enum ServerBundleError: LocalizedError {
    case notABundle, wrongPassphrase, newerVersion
    var errorDescription: String? {
        switch self {
        case .notABundle: String(localized: "This isn't a VPN Sync servers file.")
        case .wrongPassphrase: String(localized: "That passphrase doesn't open this file.")
        case .newerVersion: String(localized: "This file is from a newer VPN Sync; update the app.")
        }
    }
}

enum ServerBundle {
    struct Payload: Codable {
        var exported: Date
        var servers: [ExportedServer]
        /// The Lightsail key, only when the export included it (Start/Stop Server on the iPhone).
        var aws: AWSKey? = nil
        /// The API tokens of Hetzner, DigitalOcean and Vultr, by the provider's raw value, only those the export was
        /// asked to include (1.7.0).
        var tokens: [String: String]? = nil
    }
    private struct Envelope: Codable { var format: String; var version: Int; var kdf: String; var rounds: Int; var salt: String; var box: String }

    static let rounds = 600_000
    /// What a file may ask for: fewer would be weak, and a made-up huge number would never finish.
    private static let roundsAllowed = 100_000...5_000_000

    static func seal(_ servers: [ExportedServer], aws: AWSKey? = nil, tokens: [String: String]? = nil, passphrase: String) throws -> Data {
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let plain = try enc.encode(Payload(exported: Date(), servers: servers, aws: aws, tokens: tokens?.isEmpty == true ? nil : tokens))
        let box = try AES.GCM.seal(plain, using: try key(passphrase, salt: salt, rounds: rounds))
        let env = Envelope(format: "vpnsync-servers", version: 1, kdf: "pbkdf2-sha256", rounds: rounds,
                           salt: salt.base64EncodedString(), box: box.combined!.base64EncodedString())
        let out = JSONEncoder(); out.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try out.encode(env)
    }

    static func open(_ data: Data, passphrase: String) throws -> Payload {
        // the version first: a newer file may not have the rest
        struct Header: Codable { var format: String; var version: Int }
        guard let h = try? JSONDecoder().decode(Header.self, from: data), h.format == "vpnsync-servers" else { throw ServerBundleError.notABundle }
        guard h.version <= 1 else { throw ServerBundleError.newerVersion }
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data), env.kdf == "pbkdf2-sha256",
              roundsAllowed.contains(env.rounds), let salt = Data(base64Encoded: env.salt), let box = Data(base64Encoded: env.box)
        else { throw ServerBundleError.notABundle }
        let plain: Data
        do {
            plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: box), using: try key(passphrase, salt: salt, rounds: env.rounds))
        } catch { throw ServerBundleError.wrongPassphrase }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(Payload.self, from: plain)
    }

    /// A passphrase people can type: 4 groups of 4 letters/digits without look-alikes (~80 bits).
    static func makePassphrase() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var groups: [String] = []
        for _ in 0..<4 {
            var g = ""
            for _ in 0..<4 { g.append(chars[Int.random(in: 0..<chars.count, using: &secureRNG)]) }
            groups.append(g)
        }
        return groups.joined(separator: "-")
    }

    /// Passphrases are compared without case, spaces or dashes, so typing on a phone is forgiving.
    static func normalized(_ p: String) -> String {
        p.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func key(_ passphrase: String, salt: Data, rounds: Int) throws -> SymmetricKey {
        let pw = Array(normalized(passphrase).utf8)
        var out = [UInt8](repeating: 0, count: 32)
        let st = salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                 s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &out, out.count)
        }
        guard st == kCCSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }     // never a key of zeros
        return SymmetricKey(data: out)
    }

    private static var secureRNG = SecureRNG()
    private struct SecureRNG: RandomNumberGenerator {
        mutating func next() -> UInt64 {
            var v: UInt64 = 0
            _ = withUnsafeMutableBytes(of: &v) { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
            return v
        }
    }
}
