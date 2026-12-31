// Shared by the Mac and iPhone apps (Foundation, CryptoKit).
// Reads an unencrypted OpenSSH Ed25519 private key ("-----BEGIN OPENSSH PRIVATE KEY-----"),
// which is what ssh-keygen -t ed25519 writes. Other key types and keys with a passphrase are
// reported as unsupported, by what they are when the first line tells, rather than guessed at.
import Foundation
import CryptoKit

enum SSHKeyError: LocalizedError {
    case notOpenSSH, encrypted, notEd25519(String), malformed, pkcs8, putty
    var errorDescription: String? {
        switch self {
        case .notOpenSSH: String(localized: "The key isn't in OpenSSH format.")
        case .encrypted: String(localized: "The key has a passphrase; use a key without one.")
        case .notEd25519("ssh-rsa"): String(localized: "This is an RSA key. An iPhone can't use this kind of key.")
        case .notEd25519(let t) where t.hasPrefix("ecdsa"): String(localized: "This is an ECDSA key. An iPhone can't use this kind of key.")
        case .notEd25519(let t): String(localized: "Only Ed25519 keys are supported (this one is \(t)).")
        case .pkcs8: String(localized: "This key is saved in the PKCS#8 format, which an iPhone can't read.")
        case .putty: String(localized: "This is a PuTTY key (.ppk), which an iPhone can't read.")
        case .malformed: String(localized: "The key file is damaged.")
        }
    }

    /// The key itself is one ssh can log in with, so vpn-sync server newkey can put an iPhone's kind beside it.
    var newKeyHelps: Bool {
        switch self {
        case .notEd25519, .pkcs8: true
        case .notOpenSSH, .encrypted, .malformed, .putty: false
        }
    }
}

enum OpenSSHKey {
    static func ed25519(fromPEM text: String) throws -> Curve25519.Signing.PrivateKey {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let begin = lines.firstIndex(of: "-----BEGIN OPENSSH PRIVATE KEY-----"),
              let end = lines[(begin + 1)...].firstIndex(of: "-----END OPENSSH PRIVATE KEY-----") else {
            throw otherKind(lines)
        }
        let body = lines[(begin + 1)..<end].joined()
        guard let data = Data(base64Encoded: body) else {
            throw SSHKeyError.notOpenSSH
        }
        var r = Reader(data)
        let magic = Array("openssh-key-v1".utf8) + [0]
        guard try r.bytes(magic.count) == Data(magic) else { throw SSHKeyError.notOpenSSH }
        let cipher = try r.string(), kdf = try r.string()
        _ = try r.data()                                   // kdf options
        guard cipher == "none", kdf == "none" else { throw SSHKeyError.encrypted }
        guard try r.uint32() == 1 else { throw SSHKeyError.malformed }
        _ = try r.data()                                   // public key blob
        var p = Reader(try r.data())                       // private section
        guard try p.uint32() == (try p.uint32()) else { throw SSHKeyError.malformed }   // check ints
        let type = try p.string()
        guard type == "ssh-ed25519" else { throw SSHKeyError.notEd25519(type) }
        let pub = try p.data()                             // public key (32)
        let secret = try p.data()                          // seed (32) + public key (32)
        guard pub.count == 32, secret.count == 64 else { throw SSHKeyError.malformed }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: secret.prefix(32))
        guard key.publicKey.rawRepresentation == pub, key.publicKey.rawRepresentation == secret.suffix(32) else {
            throw SSHKeyError.malformed
        }
        return key
    }

    /// What a key that isn't in OpenSSH's format is, by the line it begins with.
    private static func otherKind(_ lines: [String]) -> SSHKeyError {
        if lines.contains(where: { $0.hasPrefix("PuTTY-User-Key-File-") }) { return .putty }
        // (an old PEM key with a passphrase says so on the lines under its first one)
        if lines.contains("-----BEGIN ENCRYPTED PRIVATE KEY-----") || lines.contains(where: { $0.hasPrefix("Proc-Type:") && $0.hasSuffix("ENCRYPTED") }) { return .encrypted }
        if lines.contains("-----BEGIN RSA PRIVATE KEY-----") { return .notEd25519("ssh-rsa") }
        if lines.contains("-----BEGIN EC PRIVATE KEY-----") { return .notEd25519("ecdsa") }
        if lines.contains("-----BEGIN DSA PRIVATE KEY-----") { return .notEd25519("ssh-dss") }
        if lines.contains("-----BEGIN PRIVATE KEY-----") { return .pkcs8 }
        return .notOpenSSH
    }

    private struct Reader {
        let d: Data
        var i: Int
        init(_ d: Data) { self.d = d; self.i = d.startIndex }
        mutating func bytes(_ n: Int) throws -> Data {
            guard n >= 0, i + n <= d.endIndex else { throw SSHKeyError.malformed }
            defer { i += n }
            return d.subdata(in: i..<(i + n))
        }
        mutating func uint32() throws -> UInt32 { try bytes(4).reduce(0) { $0 << 8 | UInt32($1) } }
        mutating func data() throws -> Data { try bytes(Int(uint32())) }
        mutating func string() throws -> String { String(decoding: try data(), as: UTF8.self) }
    }
}
