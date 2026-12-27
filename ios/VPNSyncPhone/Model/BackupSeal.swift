// Seals a server's backup with a passphrase into the file `vpn-sync backup` makes (the format is in shared/BackupFile.swift),
// with what the system has: CommonCrypto for the keys and AES, and Compression to look inside the tar.gz. No file is
// made that can't be opened again with the same passphrase. Foundation and the system's crypto only, so the tests can
// compile it.
import Foundation
import CommonCrypto
import Compression

enum BackupSeal {
    enum Failure: LocalizedError {
        case notWhole, notABackup, wrongPassphrase, crypto
        var errorDescription: String? {
            switch self {
            case .notWhole: return String(localized: "The server did not send a whole backup.")
            case .notABackup: return String(localized: "That is not a VPN Sync backup.")
            case .wrongPassphrase: return String(localized: "Wrong passphrase, or the file was changed or damaged.")
            case .crypto: return String(localized: "The backup couldn't be encrypted here.")
            }
        }
    }

    /// `tarGz` sealed with `passphrase`. Throws when what the server sent isn't a whole backup. `salt`: only for tests.
    static func seal(_ tarGz: Data, passphrase: String, salt: Data? = nil) throws -> Data {
        guard isWholeBackup(tarGz) else { throw Failure.notWhole }
        return try sealed(BackupFile.magic, rounds: BackupFile.rounds, tarGz, passphrase: passphrase, salt: salt)
    }

    /// The format itself, under any first line: what goes to a TV is sealed so too (TvSender.swift).
    static func sealed(_ magic: Data, rounds: Int, _ data: Data, passphrase: String, salt: Data? = nil) throws -> Data {
        let salt = salt ?? random(16)
        let (password, macKey) = try keys(passphrase, salt, rounds)
        let body = magic + salt + (try openssl(encrypt: true, password: password, data))
        return body + hmac(macKey, body)
    }

    static func opened(_ magic: Data, rounds: Int, _ file: Data, passphrase: String) throws -> Data {
        let n = magic.count, file = Data(file)
        guard file.starts(with: magic), file.count >= n + 48 else { throw Failure.notABackup }
        let body = Data(file.prefix(file.count - 32)), tag = Data(file.suffix(32))
        let (password, macKey) = try keys(passphrase, Data(body.dropFirst(n).prefix(16)), rounds)
        guard constantTime(hmac(macKey, body), tag) else { throw Failure.wrongPassphrase }
        return try openssl(encrypt: false, password: password, Data(body.dropFirst(n + 16)))
    }

    /// The tar.gz in a sealed file; throws when the passphrase is wrong or the file isn't whole.
    static func open(_ file: Data, passphrase: String) throws -> Data {
        let out = try opened(BackupFile.magic, rounds: BackupFile.rounds, file, passphrase: passphrase)
        guard isWholeBackup(out) else { throw Failure.notWhole }
        return out
    }

    // MARK: the keys, the cipher

    private static func keys(_ passphrase: String, _ salt: Data, _ rounds: Int) throws -> (password: Data, macKey: Data) {
        let k = try pbkdf2(Data(passphrase.utf8), salt, rounds: rounds, count: 64)
        return (Data(k.prefix(32).map { String(format: "%02x", $0) }.joined().utf8), Data(k.suffix(32)))
    }

    private static func pbkdf2(_ password: Data, _ salt: Data, rounds: Int, count: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        let status = password.withUnsafeBytes { p in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.bindMemory(to: Int8.self).baseAddress, password.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(rounds), &out, count)
            }
        }
        guard status == kCCSuccess else { throw Failure.crypto }
        return out
    }

    /// What `openssl enc -aes-256-ctr -pbkdf2 -md sha256 -pass …` makes and reads: "Salted__", 8 bytes of salt, the data;
    /// the key and the counter's start from 10000 rounds of PBKDF2 over the password and that salt.
    private static func openssl(encrypt: Bool, password: Data, _ data: Data) throws -> Data {
        let mark = Data("Salted__".utf8)
        var salt = Data(), input = data
        if encrypt { salt = random(8) }
        else {
            guard data.starts(with: mark), data.count >= 16 else { throw Failure.wrongPassphrase }
            salt = data.subdata(in: 8..<16); input = data.dropFirst(16)
        }
        let kv = try pbkdf2(password, salt, rounds: 10_000, count: 48)
        var cryptor: CCCryptorRef?
        guard CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                                      Array(kv[32..<48]), Array(kv[0..<32]), 32, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor) == kCCSuccess,
              let cryptor else { throw Failure.crypto }
        defer { CCCryptorRelease(cryptor) }
        var out = [UInt8](repeating: 0, count: input.count + 16)
        var moved = 0
        let status = input.withUnsafeBytes { CCCryptorUpdate(cryptor, $0.baseAddress, input.count, &out, out.count, &moved) }
        guard status == kCCSuccess else { throw Failure.crypto }
        let text = Data(out.prefix(moved))
        return encrypt ? mark + salt + text : text
    }

    private static func hmac(_ key: Data, _ data: Data) -> Data {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        key.withUnsafeBytes { k in data.withUnsafeBytes { d in CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256), k.baseAddress, key.count, d.baseAddress, data.count, &out) } }
        return Data(out)
    }

    private static func constantTime(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func random(_ n: Int) -> Data {
        var d = Data(count: n)
        let ok = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        // (without randomness nothing is made: a fixed salt would be worse than none)
        precondition(ok == errSecSuccess, "no randomness")
        return d
    }

    // MARK: is it a backup

    /// A whole tar.gz whose first file is "manifest" (what the command checks before it seals, and after it opens): the
    /// gzip is read to its end and the tar's headers are checked, so a cut-off or damaged answer isn't sealed.
    static func isWholeBackup(_ gz: Data) -> Bool {
        guard let tar = gunzip(gz), tar.count >= 512 else { return false }
        var at = 0, first = true
        while at + 512 <= tar.count {
            let h = tar.subdata(in: at..<at + 512)
            if h.allSatisfy({ $0 == 0 }) { return !first }
            // the header's checksum is the sum of its bytes with the checksum's own 8 counted as spaces
            let sum = h.enumerated().reduce(0) { $0 + ((148..<156).contains($1.offset) ? 32 : Int($1.element)) }
            guard let stored = octal(h[148..<156]), stored == sum else { return false }
            if first {
                guard String(decoding: h.prefix(100).prefix { $0 != 0 }, as: UTF8.self) == "manifest" else { return false }
                first = false
            }
            guard let size = octal(h[124..<136]) else { return false }
            at += 512 + (size + 511) / 512 * 512
        }
        return false
    }

    private static func octal(_ b: Data) -> Int? {
        let t = String(decoding: b.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return Int(t, radix: 8)
    }

    /// The gzip's data, or nil when it's cut off or doesn't end the way its trailer says.
    private static func gunzip(_ gz: Data) -> Data? {
        let b = [UInt8](gz)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return nil }
        var at = 10
        let flags = b[3]
        if flags & 4 != 0 { guard at + 2 <= b.count else { return nil }; at += 2 + Int(b[at]) + Int(b[at + 1]) << 8 }
        for bit: UInt8 in [8, 16] where flags & bit != 0 {
            while at < b.count, b[at] != 0 { at += 1 }
            at += 1
        }
        if flags & 2 != 0 { at += 2 }
        guard at < b.count - 8 else { return nil }
        let size = (0..<4).reduce(0) { $0 | Int(b[b.count - 4 + $1]) << (8 * $1) }
        var out = Data()
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536)
        defer { buf.deallocate() }
        var ended = false
        b.withUnsafeBufferPointer { p in
            stream.pointee.src_ptr = p.baseAddress! + at
            stream.pointee.src_size = b.count - 8 - at
            stream.pointee.dst_ptr = buf
            stream.pointee.dst_size = 65536
            while true {
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(buf, count: 65536 - stream.pointee.dst_size)
                stream.pointee.dst_ptr = buf; stream.pointee.dst_size = 65536
                if status == COMPRESSION_STATUS_END { ended = true; break }
                if status != COMPRESSION_STATUS_OK { break }
            }
        }
        return ended && out.count & 0xffff_ffff == size ? out : nil
    }
}
