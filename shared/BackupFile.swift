// Shared by the Mac and iPhone apps (Foundation only).
// A backup made on the phone is the file `vpn-sync backup` makes, so the command and the Mac restore it. What the
// server sends (vpn-backup create: a tar.gz that starts with a "manifest" file) is sealed with a passphrase:
//
//   "VPNSYNC-BACKUP 1\n" · salt (16 random bytes) · the tar.gz encrypted as `openssl enc -e -aes-256-ctr -pbkdf2 -md sha256`
//   does it (its own "Salted__" and 8 bytes of salt, then the data; the password is the hex of the first 32 bytes
//   below, as 64 characters; 10000 rounds, as openssl's default) · HMAC-SHA256 of everything before it
//
//   k = PBKDF2-HMAC-SHA256(passphrase as typed in UTF-8, salt, 600000 rounds, 64 bytes); the encryption's password is k[0..<32]
//   in hex, the HMAC's key is k[32..<64]. Nothing is decrypted before the HMAC is right.
//
// The encryption itself is the app's (it needs the system's crypto); this is what's the same everywhere.
import Foundation

enum BackupFile {
    static let magic = Data("VPNSYNC-BACKUP 1\n".utf8)
    static let rounds = 600_000
    /// What the command asks of a new passphrase.
    static let shortest = 10

    enum Problem: Equatable { case empty, short, differ }

    /// Why a new passphrase typed twice can't be used, or nil.
    static func problem(_ pass: String, _ again: String) -> Problem? {
        if pass.isEmpty { return .empty }
        if pass.count < shortest { return .short }
        return pass == again ? nil : .differ
    }

    static func words(_ p: Problem) -> String {
        switch p {
        case .empty: return String(localized: "Type a passphrase.")
        case .short: return String(localized: "Use a passphrase of at least \(shortest) characters.")
        case .differ: return String(localized: "The two passphrases differ.")
        }
    }

    /// The file's name, as the Mac and `vpn-sync backups` name theirs.
    static func fileName(_ server: String, at d: Date = Date()) -> String { BackupPlan.fileName(server, at: d) }
}
