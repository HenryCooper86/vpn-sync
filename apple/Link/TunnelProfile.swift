// A WireGuard profile as the tunnel takes it: read against a short list of keys, each value checked, and written anew from
// what was read. Anything else is refused. The app looks at a profile with this before it hands it over, and the extension
// again before it connects: on the Mac that one runs as root. (The same rules as wintunnel/profile.go, which runs as SYSTEM.)
import Foundation

struct TunnelProfile: Equatable {
    /// Why a profile can't be used. `text` is for the log: it never has a value of the profile in it.
    struct Refused: Error, Equatable {
        enum Why: String {
            /// AmneziaWG's settings: a profile VPN Sync can't connect with.
            case disguised
            /// It would run programs (PostUp and the like).
            case programs
            /// It doesn't send everything through the VPN, so nothing outside it can be blocked.
            case cantBlock
            case other
        }
        let why: Why
        let text: String
    }

    var privateKey = "", publicKey = "", sharedKey: String?
    var addresses: [IPRange] = []
    var dns: [IP] = []
    var mtu: Int?
    /// An address or a name.
    var host = "", port = 0
    /// Without what is left of the prefix's end.
    var allowed: [IPRange] = []
    var keepalive: Int?

    static let maxBytes = 65_536, maxLine = 4_096, maxList = 256, maxOwn = 16

    /// "203.0.113.7:443", "[2001:db8::1]:443".
    var endpoint: String { (host.contains(":") ? "[\(host)]" : host) + ":\(port)" }

    init(_ text: String) throws {
        guard text.utf8.count <= Self.maxBytes else { throw Self.refuse("it's too long") }
        // (what isn't ASCII can only be in a comment: no value takes it)
        guard !text.utf8.contains(where: { $0 < 0x20 && $0 != 0x0a && $0 != 0x09 || $0 == 0x7f }) else { throw Self.refuse("it has control characters in it") }
        var at = "", seen = Set<String>()
        for whole in text.utf8.split(separator: 0x0a) {
            guard whole.count <= Self.maxLine else { throw Self.refuse("a line is too long") }
            let line = Self.trimmed(whole.prefix { $0 != UInt8(ascii: "#") })
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                guard line == "[Interface]" || line == "[Peer]" else { throw Self.refuse("it has a part that isn't [Interface] or [Peer]") }
                guard seen.insert(line).inserted else { throw Self.refuse("it has two \(line) parts") }
                at = line
                continue
            }
            guard let i = line.utf8.firstIndex(of: UInt8(ascii: "=")), !at.isEmpty else { throw Self.refuse("it isn't a WireGuard profile") }
            let k = Self.trimmed(line.utf8[..<i]), v = Self.trimmed(line.utf8[line.utf8.index(after: i)...])
            // (said before anything is wrong with the value: the app has words of its own for these)
            if at == "[Interface]", Self.disguise.contains(k.lowercased()) { throw Refused(why: .disguised, text: "this profile has AmneziaWG's settings") }
            if at == "[Interface]", Self.programs.contains(k.lowercased()) { throw Refused(why: .programs, text: "this profile has programs to run") }
            guard !v.isEmpty else { throw Self.refuse("a value is missing") }
            // (Address, DNS and AllowedIPs may come more than once, the others not)
            if !["Address", "DNS", "AllowedIPs"].contains(k), !seen.insert(k).inserted { throw Self.refuse("it says something twice") }
            switch at + k {
            case "[Interface]PrivateKey": privateKey = try Self.key(v, k)
            // (one with /0 would be a route of its own for everything)
            case "[Interface]Address": try Self.list(v, k, &addresses, most: Self.maxOwn) { IPRange($0).flatMap { $0.ip.isHost && $0.bits > 0 ? $0 : nil } }
            case "[Interface]DNS": try Self.list(v, k, &dns, most: Self.maxOwn) { IP($0).flatMap { $0.isHost ? $0 : nil } }
            case "[Interface]MTU":
                guard let n = Self.number(v, 1280...9000) else { throw Self.refuse("MTU isn't a number from 1280 to 9000") }
                mtu = n
            case "[Peer]PublicKey": publicKey = try Self.key(v, k)
            case "[Peer]PresharedKey": sharedKey = try Self.key(v, k)
            case "[Peer]PersistentKeepalive":
                guard let n = Self.number(v == "off" ? "0" : v, 0...65535) else { throw Self.refuse("PersistentKeepalive isn't a number") }
                keepalive = n
            case "[Peer]Endpoint": (host, port) = try Self.endpoint(v)
            case "[Peer]AllowedIPs": try Self.list(v, k, &allowed, most: Self.maxList) { IPRange($0)?.masked }
            default: throw Self.refuse("it has a setting that isn't used here")          // (Table, ListenPort…)
            }
        }
        if privateKey.isEmpty { throw Self.refuse("it has no PrivateKey") }
        if addresses.isEmpty { throw Self.refuse("it has no Address") }
        if publicKey.isEmpty || allowed.isEmpty { throw Self.refuse("its [Peer] isn't whole") }
        if host.isEmpty { throw Self.refuse("it has no Endpoint") }
    }

    // MARK: as it's connected with

    /// Whether all of IPv4 or all of IPv6 goes through the VPN, said in one piece or in two halves.
    var everything: Bool {
        [["0.0.0.0/0"], ["::/0"], ["0.0.0.0/1", "128.0.0.0/1"], ["::/1", "8000::/1"]].contains { $0.allSatisfy { r in allowed.contains { $0.text == r } } }
    }

    /// Where everything of one kind goes through the VPN, the other kind does too: a profile with IPv4 only would let IPv6 go
    /// past it. (There it ends, when the server has none.) With `block`, one that doesn't is refused.
    func whole(block: Bool) throws -> TunnelProfile {
        var t = self
        if everything { t.allowed = [IPRange("0.0.0.0/0")!, IPRange("::/0")!] }
        else if block { throw Refused(why: .cantBlock, text: "this profile doesn't send everything through the VPN, so nothing outside it can be blocked") }
        // (without the network they are in: what goes through the tunnel, AllowedIPs says)
        t.addresses = addresses.map { IPRange(ip: $0.ip, bits: $0.ip.bytes.count * 8) }
        return t
    }

    // MARK: values

    private static let programs: Set<String> = ["preup", "postup", "predown", "postdown"]
    private static let disguise: Set<String> = ["jc", "jmin", "jmax", "s1", "s2", "s3", "s4", "h1", "h2", "h3", "h4", "i1", "i2", "i3", "i4", "i5"]

    private static func refuse(_ what: String) -> Refused { Refused(why: .other, text: "this profile can't be used: " + what) }

    private static func trimmed<S: BidirectionalCollection>(_ s: S) -> String where S.Element == UInt8 {
        let blank: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x09 }
        guard let from = s.firstIndex(where: { !blank($0) }), let to = s.lastIndex(where: { !blank($0) }) else { return "" }
        // (it was cut at ASCII only, so it's still UTF-8. String(bytes:encoding:) would drop a mark at its beginning)
        return String(decoding: s[from...to], as: UTF8.self)
    }

    /// 32 bytes in base 64, written as WireGuard writes them, and not all zero.
    private static func key(_ v: String, _ what: String) throws -> String {
        guard v.utf8.count == 44, let d = Data(base64Encoded: v), d.count == 32, d.base64EncodedString() == v, d.contains(where: { $0 != 0 }) else { throw refuse("\(what) isn't a key") }
        return v
    }

    private static func number(_ s: String, _ range: ClosedRange<Int>) -> Int? {
        guard let n = Int(s), String(n) == s, range.contains(n) else { return nil }
        return n
    }

    private static func list<T>(_ v: String, _ what: String, _ had: inout [T], most: Int, _ read: (String) -> T?) throws {
        for s in v.utf8.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false) {
            guard let x = read(trimmed(s)) else { throw refuse("\(what) isn't an address") }
            had.append(x)
            if had.count > most { throw refuse("too many addresses in \(what)") }
        }
    }

    private static func endpoint(_ v: String) throws -> (String, Int) {
        guard let i = v.utf8.lastIndex(of: UInt8(ascii: ":")), let port = number(String(v[v.utf8.index(after: i)...]), 1...65535) else { throw refuse("Endpoint has no port") }
        let host = String(v[..<i])
        if host.hasPrefix("["), host.hasSuffix("]") {
            guard let a = IP(String(host.dropFirst().dropLast())), a.isHost, a.bytes.count == 16 else { throw refuse("Endpoint isn't an address and a port") }
            return (a.text, port)
        }
        if let a = IP(host) {
            guard a.bytes.count == 4 else { throw refuse("Endpoint isn't an address and a port") }
            guard a.isHost else { throw refuse("Endpoint isn't a server's address") }
            return (a.text, port)
        }
        guard isName(host) else { throw refuse("Endpoint isn't an address and a port") }
        return (host, port)
    }

    /// A server's name. Its last part begins with a letter: "1.2.3" and "0x7f.1" would be taken for addresses.
    private static func isName(_ s: String) -> Bool {
        let letter: (UInt8) -> Bool = { (0x61...0x7a).contains($0 | 0x20) }, digit: (UInt8) -> Bool = { (0x30...0x39).contains($0) }
        let parts = s.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        return s.utf8.count <= 253 && letter(parts.last?.first ?? 0) && parts.allSatisfy { p in
            guard let a = p.first, let b = p.last, p.count <= 63 else { return false }
            return (letter(a) || digit(a)) && (letter(b) || digit(b)) && p.allSatisfy { letter($0) || digit($0) || $0 == UInt8(ascii: "-") }
        }
    }
}

/// An IPv4 or IPv6 address, written plainly: no zone, and no IPv4 address inside an IPv6 one.
struct IP: Equatable {
    let bytes: [UInt8]

    init?(_ s: String) {
        let six = s.utf8.contains(UInt8(ascii: ":"))
        guard s.utf8.count <= 45, s.utf8.allSatisfy({ six ? $0 == UInt8(ascii: ":") || UnicodeScalar($0).properties.isASCIIHexDigit : $0 == UInt8(ascii: ".") || (0x30...0x39).contains($0) }) else { return nil }
        var b = [UInt8](repeating: 0, count: six ? 16 : 4)
        guard inet_pton(six ? AF_INET6 : AF_INET, s, &b) == 1 else { return nil }
        if six, b[..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return nil }
        bytes = b
        // (010 is 8 to some and 10 to others)
        if !six, text != s { return nil }
    }

    fileprivate init(bytes: [UInt8]) { self.bytes = bytes }

    var text: String {
        var out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return inet_ntop(bytes.count == 4 ? AF_INET : AF_INET6, bytes, &out, socklen_t(out.count)) == nil ? "" : String(cString: out)
    }

    /// One that a computer can have: not "any", not this device's own, not a group's.
    var isHost: Bool {
        if bytes.count == 4 { return bytes[0] != 0 && bytes[0] != 127 && bytes[0] < 224 }
        return bytes[0] != 0xff && !(bytes[..<15].allSatisfy { $0 == 0 } && bytes[15] <= 1)
    }
}

struct IPRange: Equatable {
    let ip: IP, bits: Int

    init(ip: IP, bits: Int) { self.ip = ip; self.bits = bits }

    /// "10.8.0.2/24"; without a "/", the one address.
    init?(_ s: String) {
        let parts = s.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let a = IP(parts[0]) else { return nil }
        ip = a
        guard parts.count == 2 else { bits = a.bytes.count * 8; return }
        guard let n = Int(parts[1]), String(n) == parts[1], (0...a.bytes.count * 8).contains(n) else { return nil }
        bits = n
    }

    var masked: IPRange {
        IPRange(ip: IP(bytes: ip.bytes.enumerated().map { i, b in b & (bits >= i * 8 + 8 ? 0xff : bits <= i * 8 ? 0 : UInt8(truncatingIfNeeded: 0xff00 >> (bits - i * 8))) }), bits: bits)
    }

    var text: String { "\(ip.text)/\(bits)" }
}
