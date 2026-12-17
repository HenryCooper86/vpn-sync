// The key that signs releases for the apps' Update button (docs/updates.md). Run by packaging/sign-release.sh:
//   swift release-signing.swift new-key KEYFILE          makes a key; never writes over one
//   swift release-signing.swift public KEYFILE           prints its public half, as the apps have it
//   swift release-signing.swift sign KEYFILE FILE        prints the signature for a SHA256SUMS
//   swift release-signing.swift verify PUBLIC FILE SIG   ends with 0 when the signature is good
// It never prints the private half.
import CryptoKit
import Foundation

func die(_ s: String) -> Never { FileHandle.standardError.write(Data("release-signing: \(s)\n".utf8)); exit(1) }
func read(_ p: String) -> Data { FileManager.default.contents(atPath: p) ?? { die("can't read \(p)") }() }
func message(_ file: String) -> Data { Data("vpn-sync release\n".utf8) + read(file) }
func text(_ d: Data) -> String { String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }

func key(_ path: String) -> Curve25519.Signing.PrivateKey {
    // (a key others can read isn't used)
    guard let a = try? FileManager.default.attributesOfItem(atPath: path), let mode = (a[.posixPermissions] as? NSNumber)?.intValue else { die("there is no key at \(path)") }
    guard mode & 0o077 == 0 else { die("others can read \(path): chmod 600 it") }
    guard let raw = Data(base64Encoded: text(read(path))), let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { die("\(path) isn't a signing key") }
    return k
}

let a = Array(CommandLine.arguments.dropFirst())
switch (a.first, a.count) {
case ("new-key", 2):
    // (O_EXCL: a key that is there stays, whatever happens)
    let fd = open(a[1], O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { die("can't make \(a[1]): \(String(cString: strerror(errno)))") }
    let k = Curve25519.Signing.PrivateKey()
    let line = Data((k.rawRepresentation.base64EncodedString() + "\n").utf8)
    guard line.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == line.count, fsync(fd) == 0, close(fd) == 0 else { die("couldn't write \(a[1])") }
    print(k.publicKey.rawRepresentation.base64EncodedString())
case ("public", 2): print(key(a[1]).publicKey.rawRepresentation.base64EncodedString())
case ("sign", 3):
    guard let s = try? key(a[1]).signature(for: message(a[2])) else { die("couldn't sign") }
    print(s.base64EncodedString())
case ("verify", 4):
    guard let p = Data(base64Encoded: a[1]), let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: p), let s = Data(base64Encoded: text(read(a[3]))) else { die("not a public key, or not a signature") }
    guard pub.isValidSignature(s, for: message(a[2])) else { die("the signature isn't good") }
default: die("usage: new-key KEYFILE | public KEYFILE | sign KEYFILE FILE | verify PUBLIC FILE SIG")
}
