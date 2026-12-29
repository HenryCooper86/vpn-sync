// Tests of what connects the Mac and the iPhone (apple/), as far as that goes without a signed extension:  tests/test_tunnel.sh
import Foundation
import NetworkExtension

var failed = 0
func check<T: Equatable>(_ what: String, _ a: T, _ b: T) { if a == b { print("ok   \(what)") } else { print("FAIL \(what): got \(a), expected \(b)"); failed += 1 } }

let keyA = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
let keyB = "ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8="
let good = """
[Interface]
# this computer
Address = 10.66.0.2/24, fd66::2/64
DNS = 10.66.0.1
PrivateKey = \(keyA)

[Peer]
PublicKey = \(keyB)
PresharedKey = \(keyA)
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = server.example:51820
PersistentKeepalive = 25

"""

func once(_ s: String, _ a: String, _ b: String) -> String { s.range(of: a).map { s.replacingCharacters(in: $0, with: b) } ?? s }
func times(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }
/// One more line in [Interface].
func with(_ line: String) -> String { once(good, "DNS =", line + "\nDNS =") }
/// Another value for a key.
func `is`(_ key: String, _ value: String) -> String {
    var l = good.components(separatedBy: "\n")
    l[l.firstIndex { $0.hasPrefix(key + " = ") }!] = "\(key) = \(value)"
    return l.joined(separator: "\n")
}
func refusal(_ text: String) -> TunnelProfile.Refused? {
    do { _ = try TunnelProfile(text); return nil } catch { return error as? TunnelProfile.Refused }
}

// MARK: profiles

/// The same ones as wintunnel/profile_test.go: what Windows refuses is refused here.
func hostile() -> [(String, String, String)] {
    let unused = "it has a setting that isn't used here", programs = "programs", place = "Endpoint isn't an address and a port"
    let form = "it isn't a WireGuard profile", ctrl = "it has control characters in it"
    var l: [(String, String, String)] = []
    l.append(("PostUp", with("PostUp = calc.exe"), programs))
    l.append(("PreUp", with("PreUp = calc.exe"), programs))
    l.append(("PreDown, written oddly", with("pReDoWn=calc.exe"), programs))
    l.append(("PostDown", with("PostDown = calc.exe"), programs))
    l.append(("Table", with("Table = off"), unused))
    l.append(("ListenPort", with("ListenPort = 53"), unused))
    l.append(("SaveConfig", with("SaveConfig = true"), unused))
    l.append(("FwMark", with("FwMark = 0"), unused))
    l.append(("a name nobody knows", with("Name = x"), unused))
    l.append(("a key in small letters", once(good, "PrivateKey", "privatekey"), unused))
    l.append(("a key in capitals", once(good, "Endpoint", "ENDPOINT"), unused))
    l.append(("a part in small letters", once(good, "[Peer]", "[peer]"), "it has a part that isn't [Interface] or [Peer]"))
    l.append(("a server's setting in the wrong part", with("Endpoint = 192.0.2.1:1"), unused))
    l.append(("MTU in the server's part", good + "MTU = 1400\n", unused))
    l.append(("a second [Interface]", good + "[Interface]\nPostUp = calc.exe\n", "it has two [Interface] parts"))
    l.append(("a second [Peer]", good + "[Peer]\nPublicKey = " + keyA + "\nAllowedIPs = 10.9.0.0/24\n", "it has two [Peer] parts"))
    l.append(("a part nobody knows", good + "[Script]\nRun = calc.exe\n", "it has a part that isn't [Interface] or [Peer]"))
    l.append(("a part with something after it", once(good, "[Peer]", "[Peer] PostUp = calc.exe"), "it has a part that isn't [Interface] or [Peer]"))
    l.append(("a setting before any part", "PostUp = calc.exe\n" + good, form))
    l.append(("a line without =", with("PostUp calc.exe"), form))
    l.append(("a value that is missing", with("MTU ="), "a value is missing"))
    l.append(("a value that is a comment", with("MTU = # 1400"), "a value is missing"))
    l.append(("a setting twice", good + "Endpoint = 192.0.2.1:1\n", "it says something twice"))
    l.append(("a key twice", with("PrivateKey = " + keyB), "it says something twice"))
    l.append(("a key with a program after its line", `is`("PrivateKey", keyA + "\nPostUp = calc.exe"), programs))
    l.append(("a key that is too short", `is`("PrivateKey", String(keyA.dropFirst())), "PrivateKey isn't a key"))
    l.append(("a key without its end", `is`("PrivateKey", String(keyA.dropLast())), "PrivateKey isn't a key"))
    l.append(("a key with bits too many", `is`("PublicKey", keyA.prefix(42) + "9="), "PublicKey isn't a key"))
    l.append(("a key of nothing but zeros", `is`("PublicKey", times("A", 43) + "="), "PublicKey isn't a key"))
    l.append(("a key that is a command", `is`("PublicKey", "$(calc.exe)"), "PublicKey isn't a key"))
    l.append(("a shared key that isn't one", `is`("PresharedKey", "none"), "PresharedKey isn't a key"))
    l.append(("Endpoint: a command", `is`("Endpoint", "$(calc.exe):51820"), place))
    l.append(("Endpoint: a command after a name", `is`("Endpoint", "server.example&calc.exe:51820"), place))
    l.append(("Endpoint: a file on another computer", `is`("Endpoint", #"\\server.example\share:51820"#), place))
    l.append(("Endpoint: an option", `is`("Endpoint", "-oProxy:51820"), place))
    l.append(("Endpoint: a number that isn't an address", `is`("Endpoint", "0x7f.1:51820"), place))
    l.append(("Endpoint: part of an address", `is`("Endpoint", "192.0.2:51820"), place))
    l.append(("Endpoint: zeros before a number", `is`("Endpoint", "192.0.2.010:51820"), place))
    l.append(("Endpoint: a name with an empty part", `is`("Endpoint", "server..example:51820"), place))
    l.append(("Endpoint: a name that ends with a point", `is`("Endpoint", "server.example.:51820"), place))
    l.append(("Endpoint: a part of 64 letters", `is`("Endpoint", times("a", 64) + ".example:51820"), place))
    l.append(("Endpoint: a name of 254 letters", `is`("Endpoint", times("a.", 126) + "aa:51820"), place))
    l.append(("Endpoint: letters that aren't ASCII", `is`("Endpoint", "sérver.example:51820"), place))
    l.append(("Endpoint: nothing before the port", `is`("Endpoint", ":51820"), place))
    l.append(("Endpoint: IPv6 without brackets", `is`("Endpoint", "2001:db8::1:51820"), place))
    l.append(("Endpoint: IPv4 in brackets", `is`("Endpoint", "[192.0.2.1]:51820"), place))
    l.append(("Endpoint: IPv6 with a zone", `is`("Endpoint", "[fe80::1%eth0]:51820"), place))
    l.append(("Endpoint: IPv4 inside IPv6", `is`("Endpoint", "[::ffff:127.0.0.1]:51820"), place))
    l.append(("Endpoint: IPv4 inside IPv6, in hex", `is`("Endpoint", "[::ffff:7f00:1]:51820"), place))
    l.append(("AllowedIPs: IPv4 inside IPv6, in hex", `is`("AllowedIPs", "::ffff:a00:1/128"), "AllowedIPs isn't an address"))
    l.append(("AllowedIPs: IPv4 inside IPv6", `is`("AllowedIPs", "::10.0.0.1/128"), "AllowedIPs isn't an address"))
    l.append(("Endpoint: this computer, over IPv6", `is`("Endpoint", "[::1]:51820"), place))
    l.append(("Endpoint: this computer", `is`("Endpoint", "127.0.0.1:51820"), "Endpoint isn't a server's address"))
    l.append(("Endpoint: any address", `is`("Endpoint", "0.0.0.0:51820"), "Endpoint isn't a server's address"))
    l.append(("Endpoint: everybody", `is`("Endpoint", "255.255.255.255:51820"), "Endpoint isn't a server's address"))
    l.append(("Endpoint: no port", `is`("Endpoint", "server.example"), "Endpoint has no port"))
    l.append(("Endpoint: port 0", `is`("Endpoint", "server.example:0"), "Endpoint has no port"))
    l.append(("Endpoint: no such port", `is`("Endpoint", "server.example:99999"), "Endpoint has no port"))
    l.append(("Endpoint: a port with a sign", `is`("Endpoint", "server.example:+51820"), "Endpoint has no port"))
    l.append(("Endpoint: a port with a zero before it", `is`("Endpoint", "server.example:051820"), "Endpoint has no port"))
    l.append(("Address: garbage", `is`("Address", "10.66.0.2/24, fd66:::2/64"), "Address isn't an address"))
    l.append(("Address: this computer's own", `is`("Address", "127.0.0.2/8"), "Address isn't an address"))
    l.append(("Address: a group's", `is`("Address", "ff02::1/64"), "Address isn't an address"))
    l.append(("Address: the whole internet", `is`("Address", "10.66.0.2/0"), "Address isn't an address"))
    l.append(("Address: too long a prefix", `is`("Address", "10.66.0.2/33"), "Address isn't an address"))
    l.append(("Address: a prefix with a zero before it", `is`("Address", "10.66.0.2/024"), "Address isn't an address"))
    l.append(("Address: with a zone", `is`("Address", "fe80::1%12/64"), "Address isn't an address"))
    l.append(("Address: seventeen", `is`("Address", String(times("10.66.0.2/24,", 17).dropLast())), "too many addresses in Address"))
    l.append(("AllowedIPs: garbage", `is`("AllowedIPs", "0.0.0.0/0, `calc.exe`, *"), "AllowedIPs isn't an address"))
    l.append(("AllowedIPs: an end that is missing", `is`("AllowedIPs", "0.0.0.0/0,"), "AllowedIPs isn't an address"))
    l.append(("AllowedIPs: 257", `is`("AllowedIPs", String(times("10.0.0.0/8,", 257).dropLast())), "too many addresses in AllowedIPs"))
    l.append(("AllowedIPs: 257, a line each", good + times("AllowedIPs = 10.0.0.0/8\n", 255), "too many addresses in AllowedIPs"))
    l.append(("DNS: a command", `is`("DNS", "10.66.0.1 & calc.exe"), "DNS isn't an address"))
    l.append(("DNS: a domain to search in", `is`("DNS", "10.66.0.1, corp.example"), "DNS isn't an address"))
    l.append(("DNS: this computer", `is`("DNS", "127.0.0.1"), "DNS isn't an address"))
    l.append(("MTU: a number out of this world", with("MTU = 99999999999999999999"), "MTU isn't a number from 1280 to 9000"))
    l.append(("MTU: too small", with("MTU = 576"), "MTU isn't a number from 1280 to 9000"))
    l.append(("MTU: in hex", with("MTU = 0x578"), "MTU isn't a number from 1280 to 9000"))
    l.append(("PersistentKeepalive: below zero", `is`("PersistentKeepalive", "-1"), "PersistentKeepalive isn't a number"))
    l.append(("PersistentKeepalive: too much", `is`("PersistentKeepalive", "65536"), "PersistentKeepalive isn't a number"))
    l.append(("a line of 1 MB", good + times("a", 1000000), "it's too long"))
    l.append(("a comment that is too long", good + "# " + times("a", 5000) + "\n", "a line is too long"))
    l.append(("nothing at all", "", "it has no PrivateKey"))
    l.append(("no [Peer]", String(good[..<good.range(of: "[Peer]")!.lowerBound]), "its [Peer] isn't whole"))
    l.append(("no Address", once(good, "Address =", "# Address ="), "it has no Address"))
    l.append(("no Endpoint", once(good, "Endpoint =", "# Endpoint ="), "it has no Endpoint"))
    l.append(("no AllowedIPs", once(good, "AllowedIPs =", "# AllowedIPs ="), "its [Peer] isn't whole"))
    l.append(("with a mark before it", "\u{feff}" + good, form))
    for c in (0..<0x20).filter({ $0 != 0x0a && $0 != 0x09 }) + [0x7f] { l.append(("the control character \(c)", `is`("DNS", "10.66.0.1" + String(UnicodeScalar(UInt8(c)))), ctrl)) }
    return l
}

func profiles() {
    check("the good one is taken", refusal(good), nil)
    let all = hostile()
    check("a hundred that aren't", all.count >= 100, true)
    for (name, text, why) in all {
        let r = refusal(text)
        if why == "programs" { check("refused: \(name)", r?.why, .programs) }
        else { check("refused: \(name)", r?.text, "this profile can't be used: " + why); check("  as nothing special", r?.why, .other) }
    }
    for k in ["Jc = 4", "jmin = 40", "S1 = 20", "S3 = 5", "H1 = 123", "I1 = <b 0x00>"] { check("disguised: \(k)", refusal(with(k))?.why, .disguised) }
    check("no refusal says a value", all.allSatisfy { !(refusal($0.1)?.text.contains(keyA) ?? true) }, true)

    let many = "AllowedIPs = 2001:db8:1111:2222:3333:4444:5555:0/112" + times(", 2001:db8:1111:2222:3333:4444:5555:0/112", 63) + "\n"
    let fine: [(String, String)] = [
        ("without spaces", good.replacingOccurrences(of: " = ", with: "=")),
        ("with tabs, a comment, no newline", String(good.replacingOccurrences(of: " = ", with: "\t=\t").dropLast()) + " # é家"),
        ("by address", `is`("Endpoint", "192.0.2.1:51820")), ("by IPv6 address", `is`("Endpoint", "[2001:DB8::1]:51820")), ("one word for a name", `is`("Endpoint", "server:1")),
        ("addresses without a prefix", `is`("Address", "10.66.0.2")), ("no name server", once(good, "DNS =", "# DNS =")), ("MTU", with("MTU = 1420")),
        ("keepalive off", `is`("PersistentKeepalive", "off")),
        ("256 long ways", `is`("AllowedIPs", "0.0.0.0/0") + many + many + many + once(many, ", 2001:db8:1111:2222:3333:4444:5555:0/112", "")),
    ]
    for (name, text) in fine {
        check("taken: \(name)", refusal(text), nil)
        check("  by WireGuardKit too", (try? TunnelProfile(text).configuration(block: true)) != nil, true)
    }
    check("an endpoint by IPv6", (try? TunnelProfile(`is`("Endpoint", "[2001:DB8::1]:51820")))?.endpoint, "[2001:db8::1]:51820")
    for (r, m) in [("10.66.7.9/20", "10.66.0.0/20"), ("10.66.7.9/0", "0.0.0.0/0"), ("10.66.7.9/32", "10.66.7.9/32"), ("fd66::ffff/121", "fd66::ff80/121"), ("fd66::1/64", "fd66::/64")] { check("\(r) is in", IPRange(r)?.masked.text, m) }
}

/// What WireGuardKit gets, and what it makes of it for the system and for wireguard-go.
func configurations() throws {
    let c = try TunnelProfile(good).configuration(block: false)
    check("its key", c.interface.privateKey.base64Key, keyA)
    check("its addresses, without their network", c.interface.addresses.map(\.stringRepresentation), ["10.66.0.2/32", "fd66::2/128"])
    check("its name server", c.interface.dns.map(\.stringRepresentation), ["10.66.0.1"])
    check("no MTU of its own", c.interface.mtu, nil)
    check("one server", c.peers.count, 1)
    check("the server's key", c.peers[0].publicKey.base64Key, keyB)
    check("the shared key", c.peers[0].preSharedKey?.base64Key, keyA)
    check("the server", c.peers[0].endpoint?.stringRepresentation, "server.example:51820")
    check("a name isn't taken for an address", c.peers[0].endpoint?.hasHostAsIPAddress(), false)
    check("keepalive", c.peers[0].persistentKeepAlive, 25)
    check("MTU", try TunnelProfile(with("MTU = 1420")).configuration(block: false).interface.mtu, 1420)

    // what goes through: the same rows as wintunnel's TestWays. On Apple's systems a /0 blocks nothing by itself, so there are no halves
    let whole = ["0.0.0.0/0", "::/0"]
    let ways: [(String, [String]?, [String])] = [
        ("0.0.0.0/0, ::/0", whole, whole), ("0.0.0.0/0", whole, whole), ("::/0", whole, whole), ("1.2.3.4/0", whole, whole), ("0.0.0.0/1, 128.0.0.0/1", whole, whole),
        ("8000::/1, 10.0.0.0/8, ::/1", whole, whole), ("0.0.0.0/0, 10.0.0.0/8", whole, whole),
        ("10.66.0.0/24, fd66::/64", nil, ["10.66.0.0/24", "fd66::/64"]), ("0.0.0.0/1, 8000::/1", nil, ["0.0.0.0/1", "8000::/1"]),
        ("0.0.0.0/1, 128.0.0.0/2, 192.0.2.0/24", nil, ["0.0.0.0/1", "128.0.0.0/2", "192.0.2.0/24"]),
    ]
    for (w, blocked, open) in ways {
        let p = try TunnelProfile(`is`("AllowedIPs", w))
        do {
            let got = try p.configuration(block: true).peers[0].allowedIPs.map(\.stringRepresentation)
            check("\(w), with the block", got, blocked ?? ["refused"])
        } catch { check("\(w), with the block", (error as? TunnelProfile.Refused)?.why, blocked == nil ? .cantBlock : nil) }
        check("\(w), without", try p.configuration(block: false).peers[0].allowedIPs.map(\.stringRepresentation), open)
    }

    let at = try TunnelProfile(`is`("Endpoint", "192.0.2.1:51820")).configuration(block: true)
    let made = PacketTunnelSettingsGenerator(tunnelConfiguration: at, resolvedEndpoints: at.peers.map(\.endpoint))
    let net = made.generateNetworkSettings()
    check("the system's IPv4 address", net.ipv4Settings?.addresses, ["10.66.0.2"])
    check("everything goes in", net.ipv4Settings?.includedRoutes?.contains { $0.destinationAddress == "0.0.0.0" && $0.destinationSubnetMask == "0.0.0.0" }, true)
    check("IPv6 too", net.ipv6Settings?.includedRoutes?.contains { $0.destinationAddress == "::" && $0.destinationNetworkPrefixLength == 0 }, true)
    check("every name is asked there", net.dnsSettings?.matchDomains, [""])
    let uapi = made.uapiConfiguration().0
    check("what wireguard-go is told", uapi.split(separator: "\n").map(String.init), [
        "private_key=000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "replace_peers=true",
        "public_key=202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f",
        "preshared_key=000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "endpoint=192.0.2.1:51820", "persistent_keepalive_interval=25",
        "replace_allowed_ips=true", "allowed_ip=0.0.0.0/0", "allowed_ip=::/0"])
    // (the Go part is linked, and it's the version that go.mod names)
    check("wireguard-go", WireGuardAdapter.backendVersion, "b3bc704")
}

func messages() throws {
    for m in [TunnelMessage.stats, .profile(good), .profile("")] { check("a message comes as it went", TunnelMessage(m.data), m) }
    for d in [Data(), Data([0, 1]), Data([2]), Data([1, 0xff])] { check("no message: \(d.count) bytes", TunnelMessage(d), nil) }
    let runtime = "private_key=00ff\nlisten_port=5\npublic_key=aa\nlast_handshake_time_sec=1800000000\nlast_handshake_time_nsec=5\ntx_bytes=70\nrx_bytes=900\nprotocol_version=1\n"
    let s = TunnelStats(runtime: runtime)
    check("what WireGuard counts", s, TunnelStats(received: 900, sent: 70, answered: Date(timeIntervalSince1970: 1_800_000_000)))
    check("not answered yet", TunnelStats(runtime: "last_handshake_time_sec=0\nlast_handshake_time_nsec=0\ntx_bytes=148\nrx_bytes=0\n"), TunnelStats(received: 0, sent: 148, answered: nil))
    check("over to the app", try JSONDecoder().decode(TunnelStats.self, from: JSONEncoder().encode(s)), s)
    check("no key goes over", String(data: try JSONEncoder().encode(s), encoding: .utf8)!.contains("00ff"), false)
    let e = TunnelFault.noName as NSError
    check("a fault is known by its number", TunnelFault(NSError(domain: e.domain, code: e.code)), .noName)
    check("another's isn't", TunnelFault(NSError(domain: NSPOSIXErrorDomain, code: 3)), nil)
}

func states() {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func s(_ st: NEVPNStatus, _ answered: Double?, _ now: Double, _ was: TunnelState = .connecting) -> TunnelState {
        .now(st, stats: TunnelStats(answered: answered.map(t.addingTimeInterval)), began: t, was: was, at: t.addingTimeInterval(now))
    }
    check("off", [NEVPNStatus.invalid, .disconnected, .disconnecting].map { s($0, 1, 2, .connected) }, [.off, .off, .off])
    check("coming up", s(.connecting, nil, 1), .connecting)
    check("up isn't connected yet", s(.connected, nil, 1), .connecting)
    check("answered", s(.connected, 1, 2), .connected)
    check("answered in the second it began", s(.connected, -0.9, 2), .connected)
    check("an answer to the tunnel before", s(.connected, -5, 2), .connecting)
    check("no answer after 15 seconds", s(.connected, nil, 15), .noAnswer)
    check("none for 3 minutes", s(.connected, 10, 190, .connected), .noAnswer)
    check("on another network", s(.reasserting, 10, 100, .connected), .connected)
    check("it stays without an answer", s(.connected, nil, 3, .noAnswer), .noAnswer)
    check("no word from it", TunnelState.now(.connected, stats: nil, began: t, was: .connecting, at: t.addingTimeInterval(1)), .connecting)
    check("Don't Allow", TunnelEngine.why(NSError(domain: NEVPNErrorDomain, code: NEVPNError.Code.configurationReadWriteFailed.rawValue)), .notAllowed)
    check("another of the system's", TunnelEngine.why(NSError(domain: NEVPNErrorDomain, code: NEVPNError.Code.configurationStale.rawValue)), .other)
}

// MARK: the engine

/// A system that does what it's told: one step of a connection each time it's looked at.
@MainActor final class MadeUp: TunnelSystem {
    var present = true, installed = true, changed: () -> Void = {}
    var status = NEVPNStatus.invalid
    var kept: TunnelSetup?, saveFails: Error?, loadFails = false, refusesInstall: TunnelFailed.Why?
    /// What the extension ends with, or nil: it comes up.
    var fails: Error?
    var stuck = false, answers: UInt8? = 0
    /// Rules start the tunnel whenever it's down, as the system's own do.
    var byItself = false
    /// The Mac: the profile can only be forgotten by starting the part that connects, and that may not be allowed.
    var forgetFails = false, partKeeps = false
    /// The settings while it's started for that.
    var whenForgetting: TunnelSetup?
    /// The system refuses to start it at all.
    var startThrows = false
    /// Run once: when these settings were saved, and while the tunnel is asked to go on with another profile.
    var whenSaved: ((TunnelSetup) -> Void)?, whenAsked: (() -> Void)?
    /// (the Mac's part gets the profile only with the start)
    private var offered: String?
    /// Settings that can't be written.
    var cantSave: (TunnelSetup) -> Bool = { _ in false }
    var done: [String] = []
    var profile: String?
    /// When the server last answered; a new profile begins with none, as WireGuard does.
    var answered: Date?
    private var next: [NEVPNStatus] = []
    /// Runs once, while the tunnel starts.
    var whileStarting: (() -> Void)?

    func step() {
        if status == .connecting, let w = whileStarting { whileStarting = nil; w() }
        if !next.isEmpty { status = next.removeFirst(); changed() }
        ruled()
    }
    private func ruled() {
        guard byItself, status == .disconnected, next.isEmpty, kept?.onDemand.isEmpty == false else { return }
        done.append("starts by itself"); status = .connecting; next = fails == nil ? [.connected] : [.disconnecting, .disconnected]
    }
    /// The Mac's installer never answers: when it's asked what is there, and when it's asked to install.
    var silent = (asked: false, installing: false)
    private func never() async { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
    func partInstalled() async -> Bool { if silent.asked { await never() }; return installed }
    func installPart() async throws { if silent.installing { await never() }; done.append("install"); if let w = refusesInstall { throw TunnelFailed(why: w) }; installed = true }
    func load() async throws -> TunnelSetup? { if loadFails { throw NSError(domain: "x", code: 1) }; return kept }
    func save(_ s: TunnelSetup) async throws {
        if let saveFails { throw saveFails }
        if cantSave(s) { throw NSError(domain: "x", code: 1) }
        done.append("save\(s.block ? " block" : "")\(s.onDemand.isEmpty ? "" : " rules")")
        kept = s; if status == .invalid { status = .disconnected }
        ruled()
        if let w = whenSaved { w(s) }
    }
    func remove() async throws { done.append("remove"); kept = nil; status = .invalid }
    func handOver(_ p: String, id: String) throws -> [String: NSObject] { done.append("hand over"); if partKeeps { offered = p } else { profile = p }; return [:] }
    func forgetProfile(_ id: String) async -> Bool { done.append("forget"); whenForgetting = kept; if !forgetFails { profile = nil }; return !forgetFails }
    func start(_ options: [String: NSObject]) throws {
        if startThrows { throw NSError(domain: "x", code: 2) }
        if let offered { profile = offered }
        done.append("start"); next = fails == nil ? [.connecting, .connected] : [.connecting, .disconnecting, .disconnected]
    }
    func stop() { done.append("stop"); next = stuck ? [] : [.disconnecting, .disconnected] }
    func lastError() async -> Error? { fails }
    func send(_ m: Data) async -> Data? {
        switch TunnelMessage(m) {
        case .stats: return try? JSONEncoder().encode(TunnelStats(received: 5, sent: 6, answered: answered))
        case .profile: answered = nil; done.append("go on"); if let w = whenAsked { whenAsked = nil; w() }; return answers.map { Data([$0]) }
        case nil: return nil
        }
    }
    func did() -> [String] { defer { done = [] }; return done }
}

@MainActor func engine() async {
    func made() -> (MadeUp, TunnelEngine) { let m = MadeUp(); return (m, TunnelEngine(system: m, pause: { [unowned m] _ in m.step() })) }
    func failure(_ what: () async throws -> Void) async -> TunnelFailed? { do { try await what(); return nil } catch { return error as? TunnelFailed ?? TunnelFailed(why: .noName, kept: true) } }

    do {        // the first time, and once around
        let (m, e) = made()
        check("nothing asked yet", await e.allowed(), false)
        check("not without a yes", await failure { try await e.up(good) }, TunnelFailed(why: .notAllowed))
        check("nothing was done", m.did(), [])
        check("asked", await failure { try await e.ask() }, nil)
        check("allowed", await e.allowed(), true)
        check("one question", m.did(), ["save"])
        check("up", await failure { try await e.up(good) }, nil)
        check("in this order", m.did(), ["hand over", "save", "start"])
        check("it's up", [e.isUp, e.blocked], [true, false])
        check("Settings shows the server", m.kept?.server, "server.example")
        check("counted", await e.stats(), TunnelStats(received: 5, sent: 6))
        let id = m.kept?.id
        check("another profile", await failure { try await e.up(`is`("Endpoint", "192.0.2.1:51820")) }, nil)
        check("the tunnel stays", m.did(), ["go on", "hand over", "save"])
        check("under the same name", [m.kept?.id == id, m.kept?.server == "192.0.2.1"], [true, true])
        check("with the block", await failure { try await e.up(good, options: TunnelOptions(block: true)) }, nil)
        check("that needs another start", m.did(), ["stop", "hand over", "save block", "start"])
        check("it blocks", e.blocked, true)
        check("the same again", await failure { try await e.up(good, options: TunnelOptions(block: true)) }, nil)
        check("nothing is sent to the tunnel", m.did().contains("go on"), false)
        check("another server, and the block stays", await failure { try await e.up(`is`("Endpoint", "192.0.2.1:51820"), options: TunnelOptions(block: true)) }, nil)
        check("without a gap", m.did(), ["go on", "hand over", "save block"])
        check("down", await failure { try await e.down() }, nil)
        check("only stopped", m.did(), ["stop"])
        check("nothing up, nothing blocked", [e.isUp, e.blocked], [false, false])
        check("nothing counted", await e.stats(), nil)
        check("down again", await failure { try await e.down() }, nil)
        check("does nothing", m.did(), [])
        check("forget", await failure { try await e.forget() }, nil)
        check("everything goes", m.did(), ["forget", "remove"])
        check("nothing left", [m.kept == nil, m.profile == nil], [true, true])
        check("and again", await failure { try await e.forget() }, nil)
        check("only a profile from before is looked for, as on an iPhone where the app was installed again", m.did(), ["forget"])
        m.partKeeps = true
        check("the Mac", await failure { try await e.forget() }, nil)
        check("nothing to do", m.did(), [])
    }
    do {        // rules of the system's own end with Disconnect
        let (m, e) = made()
        try? await e.ask(); try? await e.up(good, options: TunnelOptions(onDemand: [NEOnDemandRuleConnect()])); _ = m.did()
        check("down with rules", await failure { try await e.down() }, nil)
        check("they go first", m.did(), ["save", "stop"])
        try? await e.up(good, options: TunnelOptions(onDemand: [NEOnDemandRuleConnect()]))
        m.saveFails = NSError(domain: "x", code: 1)
        check("rules that stay", await failure { try await e.down() }, TunnelFailed(why: .other, kept: true))
        check("then it's still up", e.isUp, true)
    }
    do {        // the system has rules only while it's up with the new profile: it would start the old one in between
        let (m, e) = made(), always = [NEOnDemandRuleConnect()]
        m.byItself = true
        try? await e.ask(); _ = m.did()
        check("up with rules", await failure { try await e.up(good, options: TunnelOptions(onDemand: always)) }, nil)
        check("the rules last", m.did(), ["hand over", "save", "start", "save rules"])
        check("the block with rules", await failure { try await e.up(good, options: TunnelOptions(block: true, onDemand: always)) }, nil)
        check("rules off, stopped, started, rules on", m.did(), ["save", "stop", "hand over", "save block", "start", "save block rules"])
        m.answers = nil
        check("one that doesn't answer, with rules", await failure { try await e.up(`is`("Endpoint", "192.0.2.1:51820"), options: TunnelOptions(block: true, onDemand: always)) }, nil)
        check("the same", m.did(), ["go on", "save block", "stop", "hand over", "save block", "start", "save block rules"])
        try? await e.down(); _ = m.did()
        m.cantSave = { !$0.onDemand.isEmpty }
        _ = await failure { try await e.up(good, options: TunnelOptions(onDemand: always)) }
        check("rules that can't be saved: it's up all the same", [m.did() == ["hand over", "save", "start"], e.isUp, m.kept?.onDemand.isEmpty == true], [true, true, true])
    }
    do {        // only the rules change
        let (m, e) = made(), always = [NEOnDemandRuleConnect()]
        try? await e.ask(); try? await e.up(good); _ = m.did()
        try? await e.up(good, options: TunnelOptions(onDemand: always))
        check("rules for what is up: only they are saved", m.did(), ["save rules"])
        try? await e.up(good)
        check("and taken away", m.did(), ["save"])
        try? await e.down(); try? await e.up(good); _ = m.did()
        try? await e.up(good, options: TunnelOptions(onDemand: always))
        check("also after another start", m.did(), ["save rules"])
        m.answers = UInt8(TunnelFault.noName.rawValue)
        _ = await failure { try await e.up(`is`("Endpoint", "nowhere.example:51820")) }; _ = m.did(); m.answers = 0
        try? await e.up(good)
        check("a switch that failed: it's still the one before", m.did(), ["save"])
        let next = TunnelEngine(system: m, pause: { [unowned m] _ in m.step() })
        _ = await next.allowed(); try? await next.up(good)
        check("the app opened again doesn't know what is up", m.did(), ["go on", "hand over", "save"])
    }
    do {        // the Mac: it's started once more to forget the profile, which must not block, and only the VPN that is switched on starts
        let (m, e) = made()
        m.partKeeps = true
        try? await e.ask(); try? await e.up(good, options: TunnelOptions(block: true, onDemand: [NEOnDemandRuleConnect()]))
        m.kept?.enabled = false; m.installed = false; _ = m.did()
        check("forget", await failure { try await e.forget() }, nil)
        check("switched on, no block, no rules", [m.whenForgetting?.enabled, m.whenForgetting?.block, m.whenForgetting?.onDemand.isEmpty], [true, false, true])
        check("the part that does it is installed first", Array(m.did().prefix(5)), ["save block", "stop", "install", "save", "forget"])
        try? await e.ask(); try? await e.up(good); try? await e.down()
        for fails in [false, true] {
            m.kept?.enabled = false; m.forgetFails = fails; _ = await failure { try await e.forgetProfile() }
            check("afterwards the other VPN app's is the chosen one again", [m.whenForgetting?.enabled, m.kept?.enabled], [true, false])
        }
        try? await e.down()
        try? await e.ask(); try? await e.up(good); m.refusesInstall = .approval; m.installed = false; m.forgetFails = true
        check("one that isn't allowed", await failure { try await e.forget() } == nil, false)
        check("its place in the settings stays", m.kept != nil, true)
    }
    do {        // a start that fails, with rules: the system has them all the same, and tries by itself
        let (m, e) = made(), always = [NEOnDemandRuleConnect()]
        try? await e.ask(); _ = m.did()
        for f in [TunnelFault.noName, .engine] {
            m.fails = NSError(domain: TunnelFault.errorDomain, code: f.rawValue)
            _ = await failure { try await e.up(good, options: TunnelOptions(onDemand: always)) }
            check("\(f), with rules", [m.did() == ["hand over", "save", "start", "save rules"], e.ruled, e.isUp], [true, true, false])
            try? await e.down(); _ = m.did()
        }
        m.fails = NSError(domain: TunnelFault.errorDomain, code: TunnelFault.profile.rawValue)
        _ = await failure { try await e.up(good, options: TunnelOptions(onDemand: always)) }
        check("a profile that never works isn't tried again", [m.did() == ["hand over", "save", "start"], e.ruled], [true, false])
    }
    do {        // what goes wrong
        let (m, e) = made()
        try? await e.ask(); _ = m.did()
        check("a profile that is refused", await failure { try await e.up(with("PostUp = x")) }, TunnelFailed(why: .profile(.programs)))
        check("one that can't block", await failure { try await e.up(`is`("AllowedIPs", "10.66.0.0/24"), options: TunnelOptions(block: true)) }, TunnelFailed(why: .profile(.cantBlock)))
        check("nothing was touched", m.did(), [])
        for (f, w) in [(TunnelFault.noName, TunnelFailed.Why.noName), (.engine, .other), (.settings, .other), (.profile, .profile(.other))] {
            m.fails = NSError(domain: TunnelFault.errorDomain, code: f.rawValue)
            check("it ends with \(f)", await failure { try await e.up(good) }, TunnelFailed(why: w))
        }
        m.fails = nil
        try? await e.up(good); _ = m.did()
        m.answers = UInt8(TunnelFault.noName.rawValue)
        let next = `is`("Endpoint", "192.0.2.1:51820")
        check("the next server isn't found", await failure { try await e.up(next) }, TunnelFailed(why: .noName, kept: true))
        check("the tunnel is as it was", [m.did() == ["go on"], e.isUp], [true, true])
        m.answers = nil
        check("a tunnel that doesn't answer the app", await failure { try await e.up(next) }, nil)
        check("is started again", m.did(), ["go on", "stop", "hand over", "save", "start"])
        m.stuck = true
        check("one that doesn't stop", await failure { try await e.down() }, TunnelFailed(why: .other, kept: true))
        m.stuck = false; m.loadFails = true
        check("down without the settings", await failure { try await e.down() }, nil)
        check("forget needs them", await failure { try await e.forget() }, TunnelFailed(why: .other))
        check("and up", await failure { try await e.up(good) }, TunnelFailed(why: .other))
    }
    do {        // the Mac's part
        let (m, e) = made()
        m.installed = false; m.refusesInstall = .approval
        check("it waits for System Settings", await failure { try await e.ask() }, TunnelFailed(why: .approval))
        m.refusesInstall = nil
        check("asked again", await failure { try await e.ask() }, nil)
        check("installed, then the VPN", m.did(), ["install", "install", "save"])
        m.installed = false
        check("an update brings another one", await e.allowed(), false)
        m.saveFails = NSError(domain: NEVPNErrorDomain, code: NEVPNError.Code.configurationReadWriteFailed.rawValue); m.kept = nil
        check("Don't Allow", await failure { try await e.ask() }, TunnelFailed(why: .notAllowed))
        m.present = false
        check("a build without it", await failure { try await e.ask() }, TunnelFailed(why: .missing))
    }
    check("no part in this program", TunnelPart.inside() == nil, true)
    if let app = CommandLine.arguments.dropFirst().first.flatMap({ Bundle(path: $0) }) {
        let part = TunnelPart.inside(app)
        check("the part in the app", part?.id, (app.bundleIdentifier ?? "") + ".tunnel")
        // (macOS keeps the one it has when the number is the same, so every build has its own: app/build-tunnel.sh)
        let version = (part?.version ?? "").split(separator: ".")
        check("the app's version, and a number of its own", [version.first.map(String.init) == app.infoDictionary?["CFBundleVersion"] as? String, version.count == 2, version.last.flatMap { Int($0) } ?? 0 > 1_700_000_000], [true, true, true])
    }
}

/// What is written into the system's own object. It's made here and never saved: nothing on this Mac changes.
@MainActor func settings() {
    let m = NETunnelProviderManager()
    check("not one of ours", AppleTunnel.read(m), nil)
    var s = TunnelSetup(id: "one", server: "192.0.2.1")
    AppleTunnel.write(s, part: "local.vpn-sync.tunnel", to: m)
    let p = m.protocolConfiguration as? NETunnelProviderProtocol
    check("which part", p?.providerBundleIdentifier, "local.vpn-sync.tunnel")
    check("what Settings shows", [m.localizedDescription, p?.serverAddress], ["VPN Sync", "192.0.2.1"])
    check("no profile in it", p?.providerConfiguration?.keys.sorted(), ["id"])
    check("no block", [p?.includeAllNetworks, m.isOnDemandEnabled], [false, false])
    check("read again", AppleTunnel.read(m), s)
    s.block = true; s.onDemand = [NEOnDemandRuleConnect()]
    AppleTunnel.write(s, part: "local.vpn-sync.tunnel", to: m)
    let q = m.protocolConfiguration as? NETunnelProviderProtocol
    check("the block, for the home network too", [q?.includeAllNetworks, q?.excludeLocalNetworks], [true, false])
    check("rules", [m.isOnDemandEnabled, m.onDemandRules?.count == 1, AppleTunnel.read(m)?.block == true], [true, true, true])
    AppleTunnel.write(TunnelSetup(id: "one"), part: "x", to: m)
    check("a server's name is needed", (m.protocolConfiguration as? NETunnelProviderProtocol)?.serverAddress, "VPN Sync")
    check("no rules any more", m.isOnDemandEnabled, false)
}

@main struct Tests {
    static func main() async throws {
        profiles()
        try configurations()
        try messages()
        states()
        await engine()
        await MainActor.run { settings() }
        await thisDevice()
        if failed > 0 { print("\(failed) failed"); exit(1) }
        print("all passed")
    }
}
