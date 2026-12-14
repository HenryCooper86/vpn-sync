// Shared by the Mac and iPhone apps. Reachability probes: real handshakes to each VPN port, sent
// over the physical network (Wi-Fi, Ethernet or cellular), not through a VPN that's connected, so
// they show what this network lets through. A reply proves the path works both ways; a port that
// answers SSH but not the VPN is being blocked on the way (or the VPN isn't running).
//   OpenVPN    P_CONTROL_HARD_RESET_CLIENT_V2 wrapped in tls-crypt (the server only answers that)
//   WireGuard  a handshake initiation from VPN Sync's probe peer (vpn-probe-info), never a device's
//   SSH        the server's banner
import Foundation
import Network
import CryptoKit
import CommonCrypto

/// What vpn-probe-info printed: the keys the handshakes need.
struct ProbeKeys: Equatable {
    var tlsCrypt: Data?          // the OpenVPN static key file's 256 bytes
    var wgServer: Data?          // 32 bytes
    var wgProbe: Data?           // the probe peer's private key, 32 bytes
    var realitySNI: String?      // the site VLESS + Reality imitates

    init(text: String) {
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard f.count == 2 else { continue }
            switch f[0] {
            case "TLSCRYPT": tlsCrypt = Data(base64Encoded: f[1]).flatMap(ProbeKeys.staticKey)
            case "WG_SERVER": wgServer = Data(base64Encoded: f[1])
            case "WG_PROBE": wgProbe = Data(base64Encoded: f[1])
            case "REALITY_SNI": realitySNI = f[1]
            default: break
            }
        }
    }

    /// "-----BEGIN OpenVPN Static key V1-----" hex lines -> 256 bytes.
    static func staticKey(_ file: Data) -> Data? {
        guard let text = String(data: file, encoding: .utf8) else { return nil }
        let hex = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("-----") }
            .joined()
        var out = Data(); var i = hex.startIndex
        while i < hex.endIndex, let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex), let b = UInt8(hex[i..<j], radix: 16) {
            out.append(b); i = j
        }
        return out.count == 256 ? out : nil
    }
}

enum ProbeResult: Equatable {
    case answered(ms: Int)
    case noAnswer                 // sent, nothing came back
    case refused                  // TCP: the server (or something on the way) refused
    case failed(String)           // couldn't send: no network, bad keys…
    var ok: Bool { if case .answered = self { return true }; return false }
}

struct PortProbe: Equatable, Identifiable {
    var vpn: String               // openvpn, wireguard, reality, ssh or an add-on
    var proto: String             // tcp, udp
    var port: Int
    var result: ProbeResult
    var id: String { "\(vpn)/\(proto)/\(port)" }
}

struct ProbeReport: Equatable {
    var probes: [PortProbe]
    var time = Date()
    var network: String           // "Wi-Fi", "Ethernet", "cellular"
    /// Something on the server answered: it's up and its address isn't blocked from here.
    var anyAnswered: Bool { probes.contains { $0.result.ok } }
    /// VPN ports that didn't answer while another port did: blocked on the way, or that VPN is
    /// stopped. (A server reached only through another one has no public SSH to compare with.)
    var silent: [PortProbe] {
        anyAnswered ? probes.filter { p in
            guard p.vpn != "ssh" else { return false }
            switch p.result { case .noAnswer, .refused: return true; default: return false }   // "not checked" isn't blocked
        } : []
    }

    /// Lowest answered round-trip time in milliseconds (preferring VPN ports over SSH).
    var bestLatencyMs: Int? {
        let vpnTimes = probes.compactMap { p -> Int? in
            guard p.vpn != "ssh", case .answered(let ms) = p.result else { return nil }
            return ms
        }
        if let best = vpnTimes.min() { return best }
        return probes.compactMap { if case .answered(let ms) = $0.result { return ms }; return nil }.min()
    }

    /// Answered VPN probes (excluding SSH).
    var openVPNCount: Int {
        probes.filter { $0.vpn != "ssh" && $0.result.ok }.count
    }
}

/// Ranks servers for "Best Server Right Now" from live reachability probes:
/// reachable with open VPN ports first, fewest blocked ports, then lowest latency.
struct ServerRank: Identifiable, Equatable {
    let server: String
    let latencyMs: Int?
    let openVPNs: Int
    let blocked: Int
    let reachable: Bool
    var id: String { server }

    /// `stopped(server, vpn)` says a VPN was stopped on purpose: its silent port isn't blocked.
    static func rank(_ reports: [(server: String, report: ProbeReport?)],
                     stopped: (_ server: String, _ vpn: String) -> Bool = { _, _ in false }) -> [ServerRank] {
        reports.map { item in
            guard let r = item.report else {
                return ServerRank(server: item.server, latencyMs: nil, openVPNs: 0, blocked: 0, reachable: false)
            }
            let blocked = r.silent.filter { !stopped(item.server, $0.vpn) }.count
            return ServerRank(server: item.server, latencyMs: r.bestLatencyMs, openVPNs: r.openVPNCount, blocked: blocked, reachable: r.anyAnswered)
        }.sorted { a, b in
            if a.reachable != b.reachable { return a.reachable }
            let aHasVPN = a.openVPNs > 0, bHasVPN = b.openVPNs > 0
            if aHasVPN != bHasVPN { return aHasVPN }
            if a.blocked != b.blocked { return a.blocked < b.blocked }
            let al = a.latencyMs ?? Int.max, bl = b.latencyMs ?? Int.max
            if al != bl { return al < bl }
            return a.server.localizedStandardCompare(b.server) == .orderedAscending
        }
    }
}

enum Prober {
    /// Probes each port (SSH too) of a server at `host`. `ports` as the server reports them.
    static func run(host: String, ports: [ServerPort], keys: ProbeKeys?, timeout: Double = 4) async -> ProbeReport {
        let iface = await physicalInterface()
        var out: [PortProbe] = []
        await withTaskGroup(of: PortProbe.self) { g in
            for p in ports where p.vpn != "ssh2" && !p.isRange {          // the way in for the apps, and hop ranges, aren't probed
                g.addTask {
                    let r = await probe(host: host, port: p, keys: keys, iface: iface, timeout: timeout)
                    return PortProbe(vpn: p.vpn, proto: p.proto, port: p.port, result: r)
                }
            }
            for await r in g { out.append(r) }
        }
        let order = ["ssh", "openvpn", "wireguard", "reality"]
        out.sort { (order.firstIndex(of: $0.vpn) ?? 9, $0.port) < (order.firstIndex(of: $1.vpn) ?? 9, $1.port) }
        let name: String
        switch iface?.type {
        case .wifi: name = String(localized: "Wi-Fi")
        case .wiredEthernet: name = String(localized: "Ethernet")
        case .cellular: name = String(localized: "cellular")
        default: name = String(localized: "this network")
        }
        return ProbeReport(probes: out, network: name)
    }

    static func probe(host: String, port p: ServerPort, keys: ProbeKeys?, iface: NWInterface?, timeout: Double) async -> ProbeResult {
        switch (p.vpn, p.proto) {
        case ("ssh", _):
            return await tcp(host, p.port, iface, timeout, send: nil) { $0.starts(with: Data("SSH-".utf8)) }
        case ("openvpn", let proto):
            guard let k = keys?.tlsCrypt else {
                // without the key only the TCP connection itself can be checked
                return proto == "tcp" ? await tcp(host, p.port, iface, timeout, send: nil, connectOnly: true) { _ in true } : .failed(String(localized: "no key"))
            }
            if proto == "tcp" {
                let pkt = OpenVPNProbe.hardReset(key: k)
                var framed = Data([UInt8(pkt.count >> 8), UInt8(pkt.count & 0xff)]); framed.append(pkt)
                return await tcp(host, p.port, iface, timeout, send: framed) { $0.count >= 3 }
            }
            return await udp(host, p.port, iface, timeout, send: { OpenVPNProbe.hardReset(key: k) }) { !$0.isEmpty }
        case ("wireguard", _):
            guard let s = keys?.wgServer, let c = keys?.wgProbe, (try? WireGuardProbe.initiation(serverPublic: s, probePrivate: c)) != nil else {
                return .failed(String(localized: "no key"))
            }
            // a new one each time: the server ignores an initiation it has seen
            return await udp(host, p.port, iface, timeout, send: { try? WireGuardProbe.initiation(serverPublic: s, probePrivate: c) }) { $0.first == 2 || $0.first == 3 }
        case ("reality", _):
            // a handshake record, or an alert: refusing this hello is an answer too
            return await tcp(host, p.port, iface, timeout, send: TLSProbe.clientHello(sni: keys?.realitySNI ?? "www.microsoft.com")) { $0.first == 0x16 || $0.first == 0x15 }
        default:
            // add-ons: TCP ones are checked by connecting; QUIC/UDP ones have no handshake check here
            return p.proto == "tcp" ? await tcp(host, p.port, iface, timeout, send: nil, connectOnly: true) { _ in true }
                                    : .failed(String(localized: "no check for this VPN"))
        }
    }

    // MARK: transport

    /// The Wi-Fi, Ethernet or cellular interface in use (not a VPN's utun).
    static func physicalInterface() async -> NWInterface? {
        let m = NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])
        let once = Once()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<NWInterface?, Never>) in
                let q = DispatchQueue(label: "probe.path")
                m.pathUpdateHandler = { path in
                    once.run { m.cancel(); c.resume(returning: path.availableInterfaces.first { [.wifi, .wiredEthernet, .cellular].contains($0.type) }) }
                }
                m.start(queue: q)
                q.asyncAfter(deadline: .now() + 2) { once.run { m.cancel(); c.resume(returning: nil) } }
                if Task.isCancelled { once.run { m.cancel(); c.resume(returning: nil) } }
            }
        } onCancel: {
            m.cancel()
        }
    }

    private static func params(_ tcp: Bool, _ iface: NWInterface?, timeout: Double = 4) -> NWParameters {
        let p: NWParameters
        if tcp {
            let t = NWProtocolTCP.Options(); t.connectionTimeout = max(1, Int(timeout.rounded(.up))); t.noDelay = true
            p = NWParameters(tls: nil, tcp: t)
        } else { p = .udp }
        if let iface { p.requiredInterface = iface }
        p.prohibitedInterfaceTypes = [.other]
        p.preferNoProxies = true
        return p
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var fired = false
        var done: Bool { lock.lock(); defer { lock.unlock() }; return fired }
        func run(_ f: () -> Void) { lock.lock(); defer { lock.unlock() }; if !fired { fired = true; f() } }
    }

    private static func tcp(_ host: String, _ port: Int, _ iface: NWInterface?, _ timeout: Double, send: Data?,
                            connectOnly: Bool = false, accept: @escaping @Sendable (Data) -> Bool) async -> ProbeResult {
        await exchange(host, port, params(true, iface, timeout: timeout), timeout, send: send.map { d in { @Sendable in d } }, connectOnly: connectOnly, accept: accept)
    }

    /// Sent again after 1 and 2 seconds: one lost packet isn't a blocked port.
    private static func udp(_ host: String, _ port: Int, _ iface: NWInterface?, _ timeout: Double, send: @escaping @Sendable () -> Data?,
                            accept: @escaping @Sendable (Data) -> Bool) async -> ProbeResult {
        await exchange(host, port, params(false, iface, timeout: timeout), timeout, send: send, again: [1, 2], connectOnly: false, accept: accept)
    }

    private static func exchange(_ host: String, _ port: Int, _ params: NWParameters, _ timeout: Double, send: (@Sendable () -> Data?)?,
                                 again: [Double] = [], connectOnly: Bool, accept: @escaping @Sendable (Data) -> Bool) async -> ProbeResult {
        guard let rawPort = UInt16(exactly: port), rawPort > 0, let nwPort = NWEndpoint.Port(rawValue: rawPort) else { return .failed("port") }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let q = DispatchQueue(label: "probe.\(port)")
        let isTCP = again.isEmpty
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<ProbeResult, Never>) in
                let once = Once()
                final class ExchangeState: @unchecked Sendable { var start = Date(); var buf = Data() }
                let state = ExchangeState()      // mutated exclusively on serial queue q
                @Sendable func finish(_ r: ProbeResult) { once.run { conn.cancel(); c.resume(returning: r) } }
                @Sendable func ms() -> Int { Int(Date().timeIntervalSince(state.start) * 1000) }
                @Sendable func receive() {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, err in
                        if let data, !data.isEmpty {
                            if isTCP {
                                state.buf.append(data)
                                if accept(state.buf) { finish(.answered(ms: ms())); return }
                                if isComplete || err != nil || state.buf.count >= 4096 { finish(.noAnswer) } else { receive() }
                                return
                            }
                            finish(accept(data) ? .answered(ms: ms()) : .noAnswer); return
                        }
                        if err != nil || isComplete { finish(.noAnswer) } else { receive() }
                    }
                }
                @Sendable func transmit() {
                    guard let data = send?() else { return }
                    conn.send(content: data, completion: .contentProcessed { e in if let e { finish(.failed(e.localizedDescription)) } })
                }
                conn.stateUpdateHandler = { st in
                    switch st {
                    case .ready:
                        if connectOnly { finish(.answered(ms: ms())); return }
                        transmit()
                        receive()
                        for s in again { q.asyncAfter(deadline: .now() + s) { if !once.done { state.start = Date(); transmit() } } }
                    case .waiting(let e), .failed(let e):
                        if case .posix(let code) = e, code == .ECONNREFUSED { finish(.refused) }
                        else if case .posix(let code) = e, code == .ENETUNREACH || code == .ENETDOWN { finish(.failed(String(localized: "no network"))) }
                        else { finish(.noAnswer) }
                    case .cancelled:
                        finish(.noAnswer)
                    default: break
                    }
                }
                conn.start(queue: q)
                q.asyncAfter(deadline: .now() + timeout) { finish(.noAnswer) }
                if Task.isCancelled { finish(.noAnswer) }
            }
        } onCancel: {
            conn.cancel()
        }
    }
}

// MARK: - BLAKE2s (RFC 7693), for WireGuard

struct BLAKE2s {
    private static let iv: [UInt32] = [0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19]
    private static let sigma: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15], [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4], [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13], [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11], [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5], [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0]]

    static func hash(_ data: Data, key: Data = Data(), outLen: Int = 32) -> Data {
        var h = iv
        h[0] ^= 0x01010000 ^ (UInt32(key.count) << 8) ^ UInt32(outLen)
        var buf = [UInt8]()
        if !key.isEmpty { buf = [UInt8](key) + [UInt8](repeating: 0, count: 64 - key.count) }
        buf += [UInt8](data)
        var t: UInt64 = 0
        if buf.isEmpty { buf = [UInt8](repeating: 0, count: 64) }
        let blocks = (buf.count + 63) / 64
        let totalLen = UInt64(buf.count)
        buf += [UInt8](repeating: 0, count: blocks * 64 - buf.count)
        for b in 0..<blocks {
            let last = b == blocks - 1
            t = last ? totalLen : t + 64
            if (key.isEmpty && data.isEmpty) { t = 0 }
            compress(&h, Array(buf[(b * 64)..<(b * 64 + 64)]), t, last)
        }
        var out = Data()
        for w in h { withUnsafeBytes(of: w.littleEndian) { out.append(contentsOf: $0) } }
        return out.prefix(outLen)
    }

    private static func compress(_ h: inout [UInt32], _ block: [UInt8], _ t: UInt64, _ last: Bool) {
        var m = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 { m[i] = UInt32(block[i*4]) | UInt32(block[i*4+1]) << 8 | UInt32(block[i*4+2]) << 16 | UInt32(block[i*4+3]) << 24 }
        var v = h + iv
        v[12] ^= UInt32(truncatingIfNeeded: t); v[13] ^= UInt32(truncatingIfNeeded: t >> 32)
        if last { v[14] = ~v[14] }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
            v[a] = v[a] &+ v[b] &+ x; v[d] = rotr(v[d] ^ v[a], 16)
            v[c] = v[c] &+ v[d]; v[b] = rotr(v[b] ^ v[c], 12)
            v[a] = v[a] &+ v[b] &+ y; v[d] = rotr(v[d] ^ v[a], 8)
            v[c] = v[c] &+ v[d]; v[b] = rotr(v[b] ^ v[c], 7)
        }
        for r in 0..<10 {
            let s = sigma[r]
            g(0, 4, 8, 12, m[s[0]], m[s[1]]); g(1, 5, 9, 13, m[s[2]], m[s[3]])
            g(2, 6, 10, 14, m[s[4]], m[s[5]]); g(3, 7, 11, 15, m[s[6]], m[s[7]])
            g(0, 5, 10, 15, m[s[8]], m[s[9]]); g(1, 6, 11, 12, m[s[10]], m[s[11]])
            g(2, 7, 8, 13, m[s[12]], m[s[13]]); g(3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
    }

    /// HMAC with BLAKE2s-256 (block 64 bytes), as WireGuard's KDF uses it.
    static func hmac(_ key: Data, _ msg: Data) -> Data {
        var k = key.count > 64 ? hash(key) : key
        k += Data(count: 64 - k.count)
        let ipad = Data(k.map { $0 ^ 0x36 }), opad = Data(k.map { $0 ^ 0x5c })
        return hash(opad + hash(ipad + msg))
    }
}

// MARK: - WireGuard handshake initiation (Noise_IKpsk2)

enum WireGuardProbe {
    static func initiation(serverPublic: Data, probePrivate: Data) throws -> Data {
        let construction = Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8)
        let identifier = Data("WireGuard v1 zx2c4 Jason@zx2c4.com".utf8)
        let sPriv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: probePrivate)
        let rPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverPublic)
        let ePriv = Curve25519.KeyAgreement.PrivateKey()
        let ePub = ePriv.publicKey.rawRepresentation

        var ck = BLAKE2s.hash(construction)
        var h = BLAKE2s.hash(ck + identifier)
        h = BLAKE2s.hash(h + serverPublic)
        // ephemeral
        ck = kdf(ck, ePub, 1)[0]
        h = BLAKE2s.hash(h + ePub)
        // static
        var k = kdf(ck, dh(ePriv, rPub), 2); ck = k[0]
        let encStatic = try aead(k[1], sPriv.publicKey.rawRepresentation, h)
        h = BLAKE2s.hash(h + encStatic)
        // timestamp
        k = kdf(ck, dh(sPriv, rPub), 2); ck = k[0]
        let encTime = try aead(k[1], tai64n(), h)

        var msg = Data([1, 0, 0, 0])
        var sender = UInt32.random(in: 1...UInt32.max).littleEndian
        msg.append(Data(bytes: &sender, count: 4))
        msg += ePub + encStatic + encTime
        let mac1Key = BLAKE2s.hash(Data("mac1----".utf8) + serverPublic)
        msg += BLAKE2s.hash(msg, key: mac1Key, outLen: 16)
        msg += Data(count: 16)                       // mac2: no cookie
        return msg
    }

    private static func dh(_ a: Curve25519.KeyAgreement.PrivateKey, _ b: Curve25519.KeyAgreement.PublicKey) -> Data {
        guard let s = try? a.sharedSecretFromKeyAgreement(with: b) else { return Data(count: 32) }
        return s.withUnsafeBytes { Data($0) }
    }

    private static func kdf(_ key: Data, _ input: Data, _ n: Int) -> [Data] {
        let t0 = BLAKE2s.hmac(key, input)
        let t1 = BLAKE2s.hmac(t0, Data([1]))
        if n == 1 { return [t1] }
        return [t1, BLAKE2s.hmac(t0, t1 + Data([2]))]
    }

    private static func aead(_ key: Data, _ plain: Data, _ ad: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plain, using: SymmetricKey(data: key), nonce: ChaChaPoly.Nonce(data: Data(count: 12)), authenticating: ad)
        return box.ciphertext + box.tag
    }

    private static func tai64n() -> Data {
        let now = Date().timeIntervalSince1970
        var secs = (UInt64(0x400000000000000a) + UInt64(now)).bigEndian
        var nanos = UInt32((now - floor(now)) * 1e9).bigEndian
        return Data(bytes: &secs, count: 8) + Data(bytes: &nanos, count: 4)
    }
}

// MARK: - OpenVPN tls-crypt hard reset

enum OpenVPNProbe {
    /// P_CONTROL_HARD_RESET_CLIENT_V2 wrapped with the client's half of the tls-crypt key.
    static func hardReset(key: Data) -> Data {
        // the static key is two halves of (cipher 64, hmac 64); the client sends with the second
        let base = 128
        let ke = key.subdata(in: base..<(base + 32))
        let ka = key.subdata(in: (base + 64)..<(base + 96))
        var header = Data([7 << 3])                               // opcode 7, key id 0
        header += Data((0..<8).map { _ in UInt8.random(in: 0...255) })   // session id
        var pid = UInt32(1).bigEndian, time = UInt32(Date().timeIntervalSince1970).bigEndian
        header += Data(bytes: &pid, count: 4) + Data(bytes: &time, count: 4)
        let plain = Data([0, 0, 0, 0, 0])                         // no acks, message packet id 0
        let tag = Data(HMAC<SHA256>.authenticationCode(for: header + plain, using: SymmetricKey(data: ka)))
        return header + tag + aesCTR(ke, iv: tag.prefix(16), plain)
    }

    private static func aesCTR(_ key: Data, iv: Data, _ data: Data) -> Data {
        var ref: CCCryptorRef?
        let st = key.withUnsafeBytes { k in iv.withUnsafeBytes { i in
            CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                                    i.baseAddress, k.baseAddress, key.count, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &ref)
        } }
        guard st == kCCSuccess, let ref else { return Data(count: data.count) }
        defer { CCCryptorRelease(ref) }
        var out = Data(count: data.count); var moved = 0
        _ = out.withUnsafeMutableBytes { o in data.withUnsafeBytes { d in
            CCCryptorUpdate(ref, d.baseAddress, data.count, o.baseAddress, data.count, &moved)
        } }
        return out
    }
}

// MARK: - TLS ClientHello (VLESS + Reality looks like a TLS server)

enum TLSProbe {
    /// A TLS 1.3 ClientHello for `sni`; a server that answers with a handshake record is reachable.
    static func clientHello(sni: String) -> Data {
        func u16(_ v: Int) -> Data { Data([UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]) }
        func ext(_ type: Int, _ body: Data) -> Data { u16(type) + u16(body.count) + body }
        let name = Data(sni.utf8)
        let sniExt = ext(0, u16(name.count + 3) + Data([0]) + u16(name.count) + name)
        let groups = ext(10, u16(2) + u16(0x001d))
        let sigs = ext(13, u16(8) + u16(0x0403) + u16(0x0804) + u16(0x0401) + u16(0x0807))
        let versions = ext(43, Data([2]) + u16(0x0304))
        let keyShare = ext(51, u16(36) + u16(0x001d) + u16(32) + Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        let alpn = ext(16, u16(9) + Data([8]) + Data("http/1.1".utf8))
        let exts = sniExt + groups + sigs + versions + keyShare + alpn
        var hello = u16(0x0303) + Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        hello += Data([32]) + Data((0..<32).map { _ in UInt8.random(in: 0...255) })    // session id
        hello += u16(6) + u16(0x1301) + u16(0x1302) + u16(0x1303) + Data([1, 0])         // suites, no compression
        hello += u16(exts.count) + exts
        let hs = Data([1]) + Data([0]) + u16(hello.count) + hello
        return Data([0x16, 0x03, 0x01]) + u16(hs.count) + hs
    }
}
