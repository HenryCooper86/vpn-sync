// Tests for the iPhone app's own logic that need no screen and no server:  tests/test_ios.sh
// (compiled with the iPhone sources that are Foundation only, and shared/)
import Foundation
import CryptoKit
import Network

var failed = 0
func check<T: Equatable>(_ what: String, _ a: T, _ b: T) { if a == b { print("ok   \(what)") } else { print("FAIL \(what): got \(a), expected \(b)"); failed += 1 } }

@main struct Tests {
    @MainActor static func main() {
        ports()
        remembered()
        merging()
        providers()
        order()
        toolOutput()
        profiles()
        commands()
        shortcuts()
        demo()
        care()
        reachHome()
        chooseSites()
        disguise()
        twoServers()
        backupFile()
        television()
        print(failed == 0 ? "all passed" : "\(failed) failed"); exit(failed == 0 ? 0 : 1)
    }

    // MARK: which SSH port first (PortMemory)

    static func ports() {
        check("one port", PortMemory.ports(normal: 22, alt: nil, first: nil), [22])
        check("the normal one first", PortMemory.ports(normal: 22, alt: 8447, first: nil), [22, 8447])
        check("the one that worked here first", PortMemory.ports(normal: 22, alt: 8447, first: 8447), [8447, 22])
        check("the normal one worked here", PortMemory.ports(normal: 22, alt: 8447, first: 22), [22, 8447])
        check("a remembered port the server no longer has", PortMemory.ports(normal: 22, alt: 8447, first: 9999), [22, 8447])
        check("the second port is the first one", PortMemory.ports(normal: 22, alt: 22, first: 22), [22])
        check("a second port that isn't one", [PortMemory.ports(normal: 22, alt: 0, first: 0), PortMemory.ports(normal: 22, alt: 70000, first: 70000),
                                               PortMemory.ports(normal: 22, alt: -1, first: -1)], [[22], [22], [22]])
        check("the last port", PortMemory.ports(normal: 22, alt: 65535, first: 65535), [65535, 22])
        // a server with its own port
        check("not 22", PortMemory.ports(normal: 2222, alt: 22, first: 22), [22, 2222])

        // what to do after an error: only silence is worth another port
        check("it said no to the key", [SSHError.authFailed, .hostKeyMismatch, .badPinnedKey].map(PortMemory.silence), [false, false, false])
        check("it said no, wrapped", PortMemory.silence(NotSent(error: SSHError.hostKeyMismatch)), false)
        check("cancelled", PortMemory.silence(CancellationError()), false)
        check("nothing answered", [SSHError.timeout, .closed, .command(1, "x")].map(PortMemory.silence), [true, true, true])
        check("nothing answered, wrapped", PortMemory.silence(NotSent(error: SSHError.timeout)), true)
        check("refused", PortMemory.silence(POSIXError(.ECONNREFUSED)), true)
        check("cancelled, wrapped", PortMemory.silence(NotSent(error: CancellationError())), false)

        // a change whose answer was lost may be done: only that is looked up on the server before anything is said
        check("sent, and no answer", [SSHError.timeout, SSHError.closed, POSIXError(.ECONNRESET)].map(answerLost), [true, true, true])
        check("never sent", [NotSent(error: SSHError.closed), NotSent(error: SSHError.timeout), CancellationError()].map(answerLost), [false, false, false])
        check("the server said no", [StoreError.failed("busy"), SSHError.command(1, "x"), SSHError.authFailed].map(answerLost), [false, false, false])
    }

    /// What it keeps in UserDefaults, per server and network.
    static func remembered() {
        let s = "tests-\(UUID().uuidString)", d = UserDefaults.standard
        defer { d.removeObject(forKey: PortMemory.key(s)) }
        check("nothing yet", PortMemory.port(s, "wifi"), nil)
        PortMemory.set(8447, s, "wifi")
        check("remembered", PortMemory.port(s, "wifi"), 8447)
        check("not for another network", PortMemory.port(s, "cellular"), nil)
        PortMemory.set(22, s, "cellular"); PortMemory.set(22, s, "wifi")
        check("each network has its own", [PortMemory.port(s, "wifi"), PortMemory.port(s, "cellular")], [22, 22])
        check("not for another server", PortMemory.port(s + "x", "wifi"), nil)
        PortMemory.set(8447, s, ""); check("a network with no name", PortMemory.port(s, ""), 8447)
        // the list stays short: a new network after 30 starts over, a known one never does
        for i in 0..<40 { PortMemory.set(8447, s, "net \(i)") }
        let n = (d.dictionary(forKey: PortMemory.key(s)) ?? [:]).count
        check("30 networks at most", n <= 30 && n > 0, true)
        check("the last one is kept", PortMemory.port(s, "net 39"), 8447)
        let full = "tests-\(UUID().uuidString)"
        defer { d.removeObject(forKey: PortMemory.key(full)) }
        for i in 0..<30 { PortMemory.set(8447, full, "net \(i)") }
        PortMemory.set(22, full, "net 5")
        check("a known network changes without a reset", [PortMemory.port(full, "net 5"), PortMemory.port(full, "net 0"), PortMemory.port(full, "net 29")], [22, 8447, 8447])
    }

    // MARK: importing servers (ServerList.merge)

    static func exported(_ name: String, host: String = "203.0.113.1", key: String = "ssh-ed25519 AAAA1", jump: String? = nil, instance: String? = nil, alt: Int? = nil) -> ExportedServer {
        ExportedServer(name: name, host: host, user: "ubuntu", port: 22, jump: jump, privateIP: jump == nil ? nil : "172.31.0.9", lastIP: nil,
                       hostKey: key, key: "pem", altPort: alt, region: instance == nil ? nil : "ap-northeast-1", instance: instance)
    }
    static func saved(_ e: ExportedServer, lastIP: String? = nil, alt: Int? = nil) -> ServerConfig {
        ServerConfig(name: e.name, host: e.host, user: e.user, port: e.port, jump: e.jump, privateIP: e.privateIP, lastIP: lastIP, hostKey: e.hostKey,
                     region: e.region, instance: e.instance, altPort: alt)
    }

    static func merging() {
        let tokyo = exported("Tokyo"), oregon = exported("Oregon", host: "203.0.113.2", key: "ssh-ed25519 AAAA2")
        let first = ServerList.merge([], with: [oregon, tokyo])
        check("sorted by name", first.servers.map(\.name), ["Oregon", "Tokyo"])
        check("nothing was renamed", first.renamed.isEmpty, true)
        check("what was in the file", first.servers[1], saved(tokyo))

        // the same name: replaced (new address, new key), nothing kept of the old one but the second SSH port while the key is the same
        let old = [saved(tokyo, lastIP: "198.51.100.9", alt: 8447)]
        var again = tokyo; again.host = "203.0.113.50"
        var m = ServerList.merge(old, with: [again])
        check("same name replaces", m.servers.map(\.host), ["203.0.113.50"])
        check("it isn't a rename", m.renamed.isEmpty, true)
        check("the second port is kept while the key is", m.servers[0].altPort, 8447)
        check("the last IP is the file's, not the old one", m.servers[0].lastIP, nil)
        again.hostKey = "ssh-ed25519 AAAA9"
        check("a new key forgets the second port", ServerList.merge(old, with: [again]).servers[0].altPort, nil)
        again.hostKey = tokyo.hostKey; again.altPort = 9000
        check("the file's second port wins", ServerList.merge(old, with: [again]).servers[0].altPort, 9000)

        // names that differ in capitals are two servers
        m = ServerList.merge([saved(tokyo)], with: [exported("tokyo", host: "203.0.113.7", key: "ssh-ed25519 AAAA7")])
        check("capitals make another name", m.servers.map(\.name).sorted(), ["Tokyo", "tokyo"])
        check("and nothing replaced", m.renamed.isEmpty, true)
        m = ServerList.merge([saved(exported("Tokyo 10")), saved(exported("Tokyo 2", host: "203.0.113.3", key: "ssh-ed25519 AAAA3"))], with: [])
        check("numbers sort as numbers", m.servers.map(\.name), ["Tokyo 2", "Tokyo 10"])
        check("an empty file changes nothing", m.servers.count, 2)

        // renamed on the Mac: same key and the same address
        var renamed = tokyo; renamed.name = "Tokyo 2"
        m = ServerList.merge([saved(tokyo, alt: 8447), saved(oregon)], with: [renamed])
        check("a renamed server replaces the old name", m.servers.map(\.name), ["Oregon", "Tokyo 2"])
        check("and says which", m.renamed.map { "\($0.old)>\($0.new)" }, ["Tokyo>Tokyo 2"])
        // what's kept under the old name goes to the new one, and the iPad's choice with it
        let suite = "vpnsync-tests-\(UUID().uuidString)"
        if let d = UserDefaults(suiteName: suite) {
            d.set("Tokyo", forKey: "chosenServer"); d.set([1, 2], forKey: "ports.Tokyo"); d.set("mine", forKey: "labels.Tokyo 2"); d.set("old", forKey: "labels.Tokyo")
            ServerList.moveKept(from: "Tokyo", to: "Tokyo 2", perServer: ["ports.", "labels."], in: d)
            check("rename: the iPad's chosen server follows", d.string(forKey: "chosenServer"), "Tokyo 2")
            check("rename: its keys move", [d.object(forKey: "ports.Tokyo 2") as? [Int], d.object(forKey: "ports.Tokyo") as? [Int]], [[1, 2], nil])
            check("rename: the new name's own stay", [d.string(forKey: "labels.Tokyo 2"), d.string(forKey: "labels.Tokyo")], ["mine", nil])
            d.set("Oregon", forKey: "chosenServer")
            ServerList.moveKept(from: "Tokyo 2", to: "Tokyo 3", perServer: [], in: d)
            check("rename: another chosen server stays", d.string(forKey: "chosenServer"), "Oregon")
            d.removePersistentDomain(forName: suite)
        } else { check("a UserDefaults for the test", false, true) }
        // ... or the same Lightsail instance (its address changed too)
        let a = exported("A", host: "203.0.113.1", instance: "i-1")
        var b = exported("B", host: "203.0.113.99", instance: "i-1"); b.hostKey = a.hostKey
        m = ServerList.merge([saved(a)], with: [b])
        check("the same instance, a new address", [m.servers.map(\.name), m.renamed.map(\.old)], [["B"], ["A"]])
        // ... but not when nothing but the key matches, or the key is another one
        m = ServerList.merge([saved(a)], with: [exported("B", host: "203.0.113.99", instance: "i-2")])
        check("another instance and address is another server", m.servers.map(\.name), ["A", "B"])
        m = ServerList.merge([saved(a)], with: [exported("B", host: "203.0.113.1", key: "ssh-ed25519 AAAA8")])
        check("the same address with another key is another server", m.servers.map(\.name), ["A", "B"])
        m = ServerList.merge([saved(exported("A", instance: nil))], with: [exported("B", host: "203.0.113.5", instance: nil)])
        check("no instance on either, another address", m.servers.map(\.name), ["A", "B"])
        // one machine twice in the file (two names for it): both stay
        m = ServerList.merge([], with: [exported("Tokyo"), exported("Tokyo backup")])
        check("one machine twice in the file", [m.servers.count, m.renamed.count], [2, 0])
        m = ServerList.merge([saved(exported("Tokyo"))], with: [exported("Tokyo"), exported("Tokyo backup")])
        check("and the saved one is the first of them", [m.servers.count, m.renamed.count], [2, 0])
        // the old name is in the file itself: a different server now
        m = ServerList.merge([saved(tokyo)], with: [exported("Tokyo 2"), tokyo])
        check("the old name is still in the file", m.servers.map(\.name), ["Tokyo", "Tokyo 2"])
        // the file drops a server: it stays on the phone (Remove is Settings')
        m = ServerList.merge([saved(tokyo), saved(oregon)], with: [tokyo])
        check("servers not in the file stay", m.servers.map(\.name), ["Oregon", "Tokyo"])
        // the Lightsail details come from the file
        m = ServerList.merge([saved(tokyo)], with: [exported("Tokyo", instance: "i-9")])
        check("the instance is the file's", [m.servers[0].instance, m.servers[0].region], ["i-9", "ap-northeast-1"])
        m = ServerList.merge([saved(exported("Tokyo", instance: "i-9"))], with: [tokyo])
        check("and gone when the file has none", m.servers[0].instance, nil)
    }

    // MARK: Hetzner, DigitalOcean and Vultr (ServerConfig, ServerList.merge)

    static func providers() {
        // a saved file from 1.6.0 has neither field
        let old = """
        [{"name":"Tokyo","host":"203.0.113.1","user":"ubuntu","port":22,"hostKey":"ssh-ed25519 AAAA1","region":"ap-northeast-1","instance":"i-1"}]
        """
        let cfg = try? JSONDecoder().decode([ServerConfig].self, from: Data(old.utf8))
        check("a 1.6.0 file still decodes", cfg?.count, 1)
        check("with no provider", [cfg?.first?.provider, cfg?.first?.providerID], [nil, nil])
        check("and still Lightsail", CloudProvider.of(provider: cfg?.first?.provider, id: cfg?.first?.providerID, region: cfg?.first?.region), .lightsail)
        // merge carries the provider and its id
        var h = exported("Helsinki", host: "203.0.113.20", key: "ssh-ed25519 AAAAH")
        h.provider = "hetzner"; h.providerID = "4711"
        var m = ServerList.merge([], with: [h])
        check("merge keeps the provider and id", [m.servers[0].provider, m.servers[0].providerID], ["hetzner", "4711"])
        check("which says Hetzner", CloudProvider.of(provider: m.servers[0].provider, id: m.servers[0].providerID, region: m.servers[0].region), .hetzner)
        // and the file's value wins, none included
        m = ServerList.merge(m.servers, with: [exported("Helsinki", host: "203.0.113.20", key: "ssh-ed25519 AAAAH")])
        check("a file without them clears them", [m.servers[0].provider, m.servers[0].providerID], [nil, nil])
        // the same provider and id under a new name and a new address: renamed
        let a = ServerList.merge([], with: [h]).servers[0]
        var b = exported("Falkenstein", host: "203.0.113.99", key: "ssh-ed25519 AAAAH")
        b.provider = "hetzner"; b.providerID = "4711"
        m = ServerList.merge([a], with: [b])
        check("the same provider id is the same server", [m.servers.map(\.name), m.renamed.map(\.old)], [["Falkenstein"], ["Helsinki"]])
        // another id, or the same id at another provider, is another server
        b.providerID = "4712"
        m = ServerList.merge([a], with: [b])
        check("another id is another server", m.servers.map(\.name), ["Falkenstein", "Helsinki"])
        b.providerID = "4711"; b.provider = "digitalocean"
        m = ServerList.merge([a], with: [b])
        check("another provider is another server", m.servers.map(\.name), ["Falkenstein", "Helsinki"])
    }

    // MARK: the order connections are tried in (ServerList.jump, ServerConfig.hosts)

    static func order() {
        func s(_ name: String, jump: String? = nil, ip: String? = nil, last: String? = nil, host: String = "203.0.113.1") -> ServerConfig {
            ServerConfig(name: name, host: host, user: "u", port: 22, jump: jump, privateIP: ip, lastIP: last, hostKey: "k")
        }
        check("the last IP, then the host", s("a", last: "198.51.100.1").hosts, ["198.51.100.1", "203.0.113.1"])
        check("the same one once", s("a", last: "203.0.113.1").hosts, ["203.0.113.1"])
        check("no last IP", s("a").hosts, ["203.0.113.1"])
        check("shown under the name", [s("a", last: "198.51.100.1").address, s("a").address], ["198.51.100.1", "203.0.113.1"])

        let list = [s("Tokyo"), s("Oregon", jump: "Tokyo", ip: "172.31.0.20")]
        check("through the jump server", ServerList.jump(for: "Oregon", in: list)?.name, "Tokyo")
        check("to its private address", ServerList.jump(for: "Oregon", in: list)?.ip, "172.31.0.20")
        check("a server without one", ServerList.jump(for: "Tokyo", in: list) == nil, true)
        check("an unknown server", ServerList.jump(for: "Nowhere", in: list) == nil, true)
        check("the jump server isn't saved (a different case)", ServerList.jump(for: "Oregon", in: [list[1], s("tokyo")]) == nil, true)
        check("no private address", ServerList.jump(for: "Oregon", in: [s("Tokyo"), s("Oregon", jump: "Tokyo")]) == nil, true)
        check("itself", ServerList.jump(for: "A", in: [s("A", jump: "A", ip: "10.0.0.1")]) == nil, true)
        let circle = [s("A", jump: "B", ip: "10.0.0.1"), s("B", jump: "A", ip: "10.0.0.2")]
        check("a circle", [ServerList.jump(for: "A", in: circle) == nil, ServerList.jump(for: "B", in: circle) == nil], [true, true])
        let three = [s("A", jump: "B", ip: "10.0.0.1"), s("B", jump: "C", ip: "10.0.0.2"), s("C", jump: "B", ip: "10.0.0.3")]
        check("a circle it isn't in", ServerList.jumpsInACircle("A", three), true)
        check("a chain is fine", ServerList.jump(for: "A", in: [s("A", jump: "B", ip: "10.0.0.1"), s("B", jump: "C", ip: "10.0.0.2"), s("C")])?.name, "B")
        check("an empty list", ServerList.jumpsInACircle("A", []), false)
    }

    // MARK: what the tools print

    static func toolOutput() {
        let list = "DEVICE\ttv\t1\t1\t0\nDEVICE\tphone\t1\t0\t0\nDEVICE\told\nsomething\n\nDEVICE\tpc\t0\t1\t0\t1\n"
        check("the device list", DeviceInfo.parse(list).map(\.name), ["tv", "phone", "pc"])
        check("a line from older tools", DeviceInfo.parse("DEVICE\ttv\t1\t1\n").isEmpty, true)
        check("an error isn't a device", DeviceInfo.parse("vpn-export-profiles: command not found").isEmpty, true)
        check("a name with a space", DeviceInfo.parse("DEVICE\tliving room\t1\t1\t0\n").map(\.name), ["living room"])

        // who is shown: profiles, anyone online, anyone with usage or a limit; online first
        var u = UsageState()
        u.usage["old"] = DeviceUsage(todayDown: 1); u.limits["capped"] = UsageLimit(daily: 10)
        let all = DeviceInfo.all([DeviceInfo(name: "Zed"), DeviceInfo(name: "tv"), DeviceInfo(name: "tv 10"), DeviceInfo(name: "tv 2")], online: ["Zed", "ghost"], usage: u)
        check("online first, then by name", all.map(\.name), ["ghost", "Zed", "capped", "old", "tv", "tv 2", "tv 10"])
        check("each once", DeviceInfo.all([DeviceInfo(name: "tv")], online: ["tv"], usage: nil).map(\.name), ["tv"])
        check("no devices", DeviceInfo.all([], online: [], usage: nil).isEmpty, true)
        check("capitals are other devices", DeviceInfo.all([DeviceInfo(name: "tv")], online: ["TV"], usage: nil).map(\.name), ["TV", "tv"])

        // vpn-endpoint-sync --dry-run
        let stale = ProfileCheck.endpoint("  trying x ok\npublic IP is 203.0.113.9; 3 file(s) need updating:\n  a.conf\nENDPOINT=203.0.113.9\n")
        check("the address and the stale files", [stale.ip, "\(stale.stale)"], ["203.0.113.9", "3"])
        let fresh = ProfileCheck.endpoint("up to date: all configs use 203.0.113.9\nENDPOINT=203.0.113.9\n")
        check("up to date", [fresh.ip, "\(fresh.stale)"], ["203.0.113.9", "0"])
        let v6 = ProfileCheck.endpoint("ENDPOINT=2001:db8::5\n")
        check("an IPv6 address", v6.ip, "2001:db8::5")
        let both = ProfileCheck.endpoint("up to date: all configs use 203.0.113.9\nIPV6=2001:db8::5\nENDPOINT=203.0.113.9\n")
        check("with IPv6, its address", [both.ip, both.ipv6, both.host], ["203.0.113.9", "2001:db8::5", nil])
        check("without IPv6, none", fresh.ipv6, nil)
        check("no answer", [ProfileCheck.endpoint("").ip, ProfileCheck.endpoint("vpn-endpoint-sync: no public IP\n").ip], [nil, nil])
        check("a count that isn't one", ProfileCheck.endpoint("public IP is 203.0.113.9; many file(s)\n").stale, 0)
        let named = ProfileCheck.endpoint("public IP is 203.0.113.9; 2 file(s) need updating:\n  a.conf\nHOST=mytokyo.duckdns.org\nENDPOINT=203.0.113.9\n")
        check("with dynamic DNS, the name too", [named.ip, named.host, String(named.stale)], ["203.0.113.9", "mytokyo.duckdns.org", "2"])
        check("and no name without it", fresh.host, nil)

        // vpn-export-profiles --hashes, and what changed between two checks
        let h = "FILE\ttv\topenvpn\taa\nFILE\ttv\twireguard\tbb\nFILE\ttv\thysteria2\tcc\nFILE\tphone\twireguard\tdd\nFILE\tshort\tx\nFILE\ttab\tx\ty\tz\nNOPE\ta\tb\tc\n"
        let now = ProfileCheck.hashes(h)
        check("fingerprints by device and VPN", now, ["tv": ["openvpn": "aa", "wireguard": "bb", "hysteria2": "cc"], "phone": ["wireguard": "dd"]])
        check("nothing", ProfileCheck.hashes("").isEmpty, true)
        let same = ProfileCheck.changes(before: now, now: now)
        check("nothing changed", [same.added.isEmpty, same.removed.isEmpty, same.updated.isEmpty], [true, true, true])
        var before = now
        before["gone 10"] = ["wireguard": "x"]; before["gone 2"] = ["wireguard": "x"]; before["tv"]?["wireguard"] = "other"; before["tv"]?["reality"] = "r"; before["phone"] = nil
        let c = ProfileCheck.changes(before: before, now: now)
        check("added", c.added, ["phone"])
        check("removed, in the order of numbers", c.removed, ["gone 2", "gone 10"])
        check("changed or gone from a device", c.updated.map { "\($0.name): \($0.vpns.joined(separator: ","))" }, ["tv: Reality,WireGuard"])
        check("the first check has nothing before it", ProfileCheck.changes(before: [:], now: now).added, ["phone", "tv"])

        // vpn-update apply
        check("updated programs", updatedPrograms("fetching\nUPDATED\txray\t26.10.2\t26.11.9\nCURRENT\tsing-box\t1.14.6\nUPDATED\tsing-box\t-\t1.15.0\n").map { "\($0.id) \($0.version)" },
              ["xray 26.11.9", "sing-box 1.15.0"])
        check("nothing newer", updatedPrograms("CURRENT\txray\t26.11.9\n").isEmpty, true)
        check("a short line", updatedPrograms("UPDATED\txray\t1\n").isEmpty, true)

        // limits worth a look
        var l = UsageState()
        l.limits["near"] = UsageLimit(daily: 100, monthly: 0, pauses: true); l.usage["near"] = DeviceUsage(todayDown: 90)
        l.limits["far"] = UsageLimit(daily: 100); l.usage["far"] = DeviceUsage(todayDown: 10)
        l.limits["stopped"] = UsageLimit(daily: 100, pauses: true); l.usage["stopped"] = DeviceUsage(todayDown: 100)
        l.paused["stopped"] = PauseInfo(reason: "daily", since: "2026-12-01")
        l.paused["night"] = PauseInfo(reason: "hours", since: "2026-12-01")
        let at = l.limitAttention(warn: 0.8)
        check("paused is counted, but not the hours", at.paused, 1)
        check("near a limit, but not one that's paused", at.near, 1)
        check("no warning level", l.limitAttention(warn: nil).near, 0)
        check("a warning at 100%", l.limitAttention(warn: 1).near, 0)
        check("a warning at 5%", l.limitAttention(warn: 0.05).near, 2)
        check("nothing known", UsageState().limitAttention(warn: 0.8).paused, 0)
        l.personLimits["Anna"] = UsageLimit(monthly: 100, pauses: false); l.person["a"] = "Anna"; l.usage["a"] = DeviceUsage(monthDown: 95)
        check("a person near a limit counts too", l.limitAttention(warn: 0.8).near, 2)
        l.personLimits["Anna"]?.pauses = true; l.paused["a"] = PauseInfo(reason: "monthly", since: "2026-12-01", person: "Anna")
        check("a person who is paused counts once", [l.limitAttention(warn: 0.8).near, l.limitAttention(warn: 0.8).paused], [1, 2])
    }

    // MARK: profile files (Tar, ProfileFile)

    /// One entry of a tar file (ustar), padded to 512-byte blocks.
    static func entry(_ name: String, _ body: String = "", type: UInt8 = UInt8(ascii: "0"), prefix: String = "", sizeField: String? = nil) -> Data {
        var h = Data(count: 512)
        func put(_ s: String, at off: Int) { for (i, b) in Array(s.utf8).enumerated() { h[off + i] = b } }
        put(name, at: 0)
        put(sizeField ?? String(format: "%011o", body.utf8.count), at: 124)
        h[156] = type
        put("ustar", at: 257); put(prefix, at: 345)
        var d = h
        d.append(Data(body.utf8)); d.append(Data(count: (512 - body.utf8.count % 512) % 512))
        return d
    }
    static func tar(_ entries: Data...) -> Data { entries.reduce(Data(), +) + Data(count: 1024) }

    static func profiles() {
        let t = tar(entry("tv/", type: UInt8(ascii: "5")), entry("tv/tv.conf", "[Interface]\n"), entry("tv/tv.ovpn", "client\n"), entry("tv/tv.png", "x"))
        let files = (try? Tar.read(t)) ?? []
        check("files from a tar", files.map(\.0), ["tv/tv.conf", "tv/tv.ovpn", "tv/tv.png"])
        check("their text", files.map { String(decoding: $0.1, as: UTF8.self) }, ["[Interface]\n", "client\n", "x"])
        check("an empty tar", ((try? Tar.read(Data(count: 1024))) ?? [("x", Data())]).isEmpty, true)
        check("no tar at all", ((try? Tar.read(Data())) ?? [("x", Data())]).isEmpty, true)
        check("a file of exactly one block", (try? Tar.read(tar(entry("a.txt", String(repeating: "x", count: 512)), entry("b.txt", "y"))))?.map(\.0), ["a.txt", "b.txt"])
        let long = String(repeating: "d", count: 150) + "/tv.conf"
        check("a long name (GNU)", (try? Tar.read(tar(entry("././@LongLink", long + "\0", type: UInt8(ascii: "L")), entry("short", "z"))))?.map(\.0), [long])
        check("a long name is for one file only", (try? Tar.read(tar(entry("././@LongLink", long + "\0", type: UInt8(ascii: "L")), entry("a", "1"), entry("b", "2"))))?.map(\.0), [long, "b"])
        check("a name with a prefix", (try? Tar.read(tar(entry("tv.conf", "z", prefix: "Links/hysteria2"))))?.map(\.0), ["Links/hysteria2/tv.conf"])
        check("a link and a pax header are not files", (try? Tar.read(tar(entry("x", "g=1\n", type: UInt8(ascii: "x")), entry("l", type: UInt8(ascii: "2")), entry("f", "1"))))?.map(\.0), ["f"])
        check("a file with the old type byte", (try? Tar.read(tar(entry("f", "1", type: 0))))?.map(\.0), ["f"])
        check("cut short", (try? Tar.read(tar(entry("f", String(repeating: "x", count: 600))).prefix(700))) == nil, true)
        check("a size that isn't a number is empty", (try? Tar.read(tar(entry("f", "abc", sizeField: "zzz"))))?.first?.1.count, 0)
        check("a size in spaces and a NUL", (try? Tar.read(tar(entry("f", "abc", sizeField: "     3\0"))))?.first?.1.count, 3)
        // Data that is a slice of a bigger one (indices don't start at 0)
        let slice = (Data(count: 5) + t).dropFirst(5)
        check("a slice of data", (try? Tar.read(slice))?.map(\.0), ["tv/tv.conf", "tv/tv.ovpn", "tv/tv.png"])

        // where each one is kept
        func place(_ p: String) -> String { let r = ProfileFile.place(p); return "\(r.addon ?? "-"): \(r.file)" }
        check("a profile", place("tv/tv.conf"), "-: tv.conf")
        check("at the top", place("tv.ovpn"), "-: tv.ovpn")
        check("an add-on's link", place("Links/hysteria2/tv.txt"), "hysteria2: hysteria2-tv.txt")
        check("inside a folder", place("tv/Links/tuic/tv.txt"), "tuic: tuic-tv.txt")
        check("the Reality link", place("tv/tv.txt"), "-: tv.txt")
        check("Links alone", place("Links/tv.txt"), "-: tv.txt")
        check("an add-on's profile", place("Links/amneziawg/tv.conf"), "amneziawg: amneziawg-tv.conf")

        func file(_ n: String, _ addon: String? = nil) -> ProfileFile { ProfileFile(url: URL(fileURLWithPath: "/tmp/\(n)"), addon: addon) }
        let sorted = ProfileFile.sorted([file("a.txt"), file("a.conf", "amneziawg"), file("a.ovpn"), file("hysteria2-a.txt", "hysteria2"), file("a.conf"), file("a.zip")])
        check("WireGuard, OpenVPN, add-on profiles, links, anything else", sorted.map(\.name), ["a.conf", "a.ovpn", "a.conf", "a.txt", "hysteria2-a.txt", "a.zip"])
        check("the add-on one is second of the .conf files", sorted.map { $0.addon ?? "-" }, ["-", "-", "amneziawg", "-", "hysteria2", "-"])
        check("labels", [file("a.conf").label, file("a.ovpn").label, file("a.conf", "amneziawg").label, file("a.zip").label], ["WireGuard", "OpenVPN", "AmneziaWG", "zip"])
    }

    // MARK: what a command says when it failed (CommandResult)

    static func result(_ code: Int, _ out: String = "", _ err: String = "") -> CommandResult { CommandResult(code: code, stdout: Data(out.utf8), stderr: err) }

    static func commands() {
        check("quoting", shellQuoted("tv"), "'tv'")
        check("a quote in a name", shellQuoted("Mum's phone"), "'Mum'\\''s phone'")
        check("spaces and a dollar", shellQuoted("a b $(x)"), "'a b $(x)'")
        check("nothing", shellQuoted(""), "''")
        let sh = Process(); sh.executableURL = URL(fileURLWithPath: "/bin/sh"); let pipe = Pipe(); sh.standardOutput = pipe
        sh.arguments = ["-c", "printf %s " + shellQuoted("it's $HOME `x` \"y\" \\ ;")]
        try? sh.run(); sh.waitUntilExit()
        check("the shell gives it back", String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "it's $HOME `x` \"y\" \\ ;")

        check("not installed", result(127, "", "sudo: vpn-update: command not found").tooOld("vpn-update", "security"), true)
        check("no such file", result(1, "", "bash: /usr/local/sbin/vpn-ssh-port: No such file or directory").tooOld("vpn-ssh-port", "on"), true)
        check("an older tool answers with its usage", result(64, "", "usage: vpn-update status|apply ID\n").tooOld("vpn-update", "security"), true)
        check("its own usage for this command isn't old", result(64, "", "usage: vpn-update security\n").tooOld("vpn-update", "security"), false)
        check("an option it doesn't know yet", result(1, "", "vpn-sub: unknown option: --auto\n").tooOld("vpn-sub", "invite"), true)
        check("another failure", result(1, "", "something broke").tooOld("vpn-update", "security"), false)
        check("success", result(0, "ok").tooOld("vpn-update", "security"), false)
        check("its last two lines, without its name", result(1, "", "a\nb\nvpn-usage: no device named x\n").reason("vpn-usage"), "b no device named x")
        check("from its output when stderr is empty", result(1, "no space left\n").reason("vpn-usage"), "no space left")
        check("a closed connection", result(-1).reason("vpn-usage"), SSHError.closed.localizedDescription)
        check("nothing said", result(3).reason("vpn-usage"), SSHError.command(3, "").localizedDescription)
        check("the text", result(0, "caf\u{e9}\n").text, "caf\u{e9}\n")
        check("what a command printed before it died", SSHError.command(1, "x\ny\nz\n").errorDescription, "y z")
    }

    // MARK: Shortcuts: who's online (onlineLabels)

    static func shortcuts() {
        func snapshot(_ lines: [String]) -> String { (["SNAPSHOT\t1800000000"] + lines + ["END"]).joined(separator: "\n") }
        let on = snapshot(["SERVICE\twireguard\tactive\t1", "WG\tphone\t203.0.113.5:51000\t10.7.0.2\t10\t20\t1800000000", "WG\tzed\t203.0.113.6:51000\t10.7.0.3\t10\t20\t1800000000",
                           "WG\told\t-\t10.7.0.4\t1\t1\t0", "OVPN\tTV 10\t198.51.100.4\t10.8.0.2\t5\t5\t1799999000", "OVPN\tTV 2\t198.51.100.5\t10.8.0.3\t5\t5\t1799999000"])
        check("who is online, sorted like numbers", onlineLabels(on, labels: [:]), ["phone", "TV 2", "TV 10", "zed"])
        check("a label instead of the name", onlineLabels(on, labels: ["phone": "Mum's phone", "zed": "Dad"]), ["Dad", "Mum's phone", "TV 2", "TV 10"])
        check("no one", onlineLabels(snapshot(["SERVICE\twireguard\tactive\t1"]), labels: [:]), [])
        check("an answer that isn't a snapshot", onlineLabels("vpn-status: command not found\n", labels: [:]) == nil, true)
        check("an empty answer", onlineLabels("", labels: [:]) == nil, true)
        check("no line break after END", onlineLabels(on, labels: [:])?.count, 4)
        let withUsage = on.replacingOccurrences(of: "\nEND", with: "\nUSAGEAT\t1\t2026-12-01\nLABEL\tzed\tFrom the server\nEND")
        check("the server's labels win over saved ones", onlineLabels(withUsage, labels: ["zed": "Saved"])?.contains("From the server"), true)
        check("a snapshot cut off before its END", onlineLabels("SNAPSHOT\t1\nWG\ta\t-\t10.7.0.2\t1\t1\t1800000000\n", labels: [:]) == nil, true)
    }

    // MARK: the made-up servers (DemoAnswers)

    @MainActor static func demo() {
        func run(_ s: String, _ c: String) -> String { DemoAnswers.run(s, c).text }
        let usage = DemoAnswers.run("Tokyo", "sudo -n /usr/local/sbin/vpn-usage report")
        check("a usage report", [usage.code == 0, UsageState.parse(usage.text) != nil], [true, true])
        check("the device list", DeviceInfo.parse(run("Tokyo", "/usr/local/sbin/vpn-export-profiles --list")).count, DemoData.server("Tokyo")!.devices.count)
        check("an unknown server has none", DeviceInfo.parse(run("Nowhere", "/usr/local/sbin/vpn-export-profiles --list")).isEmpty, true)
        let all = UsageHistory.parse(run("Tokyo", "sudo -n /usr/local/sbin/vpn-usage history")), ofOne = UsageHistory.parse(run("Tokyo", "sudo -n /usr/local/sbin/vpn-usage history 'work-laptop'"))
        check("trends of everything and of one device", [(all?.monthSoFar ?? 0) > (ofOne?.monthSoFar ?? 0), (ofOne?.monthSoFar ?? 0) > 0], [true, true])
        check("a device's own page", Subscription.page(in: run("Tokyo", "/usr/local/sbin/vpn-sub page 'ipad'"))?.hasPrefix("https://"), true)
        check("the message on the pages", PageNotice.parse(run("Tokyo", "/usr/local/sbin/vpn-sub notice")).text.isEmpty, false)
        let pocket = ServiceInfo.parse(run("Tokyo", "/usr/local/sbin/vpn-addon info pocketid"))
        check("Pocket ID's made-up sign-in link", [pocket.signIn?.hasPrefix("https://"), pocket.panel != nil], [true, true])
        check("Pocket ID's made-up name", DynamicDNS.pocketIDName(run("Tokyo", "sudo -n " + DynamicDNS.pocketIDNameCommand)), "tokyo.example.org")
        check("on the sign-in link and the panel", [pocket.panelName, pocket.signIn.flatMap { URL(string: $0)?.host }], ["tokyo.example.org", "tokyo.example.org"])
        check("AdGuard Home's made-up login", ServiceInfo.parse(run("Tokyo", "/usr/local/sbin/vpn-addon info adguard")).user, "admin")
        check("an unknown command just succeeds", [DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-nothing x").code == 0, run("Tokyo", "/usr/local/sbin/vpn-nothing x").isEmpty], [true, true])
        check("a snapshot", onlineLabels(run("Tokyo", "/usr/local/sbin/vpn-status"), labels: [:]) != nil, true)
        check("an unknown server's address", ProfileCheck.endpoint(run("Nowhere", "vpn-endpoint-sync --dry-run")).ip, "198.51.100.1")
        check("the server's address", ProfileCheck.endpoint(run("Tokyo", "vpn-endpoint-sync --dry-run")).ip, DemoData.server("Tokyo")!.ip)

        // the second SSH port: on and off are kept, per server
        check("Frankfurt has one", SSHPort.parse(run("Frankfurt", "vpn-ssh-port status")), .some(SSHPort.usual))
        check("Tokyo has none", SSHPort.parse(run("Tokyo", "vpn-ssh-port status")), .some(nil))
        check("turned on", SSHPort.parse(run("Tokyo", "/usr/local/sbin/vpn-ssh-port on 2222")), .some(2222))
        check("and it stays", SSHPort.parse(run("Tokyo", "vpn-ssh-port status")), .some(2222))
        check("not on another server", SSHPort.parse(run("Oregon", "vpn-ssh-port status")), .some(nil))
        check("turned off", SSHPort.parse(run("Tokyo", "vpn-ssh-port off")), .some(nil))
        check("on without a port", SSHPort.parse(run("Tokyo", "vpn-ssh-port on")), .some(SSHPort.usual))
        _ = run("Tokyo", "vpn-ssh-port off")

        // updates: applying one is remembered, and so is the security install
        let before = ServerUpkeep.parse(run("Oregon", "vpn-update status"))!
        check("something to update", [before.updates, before.security], [1, 2])
        check("what was updated", updatedPrograms(run("Oregon", "vpn-update apply 'xray'")).map(\.id), ["xray"])
        let after = ServerUpkeep.parse(run("Oregon", "vpn-update status"))!
        check("nothing left", after.updates, 0)
        check("the version is now the new one", after.programs.first { $0.id == "xray" }?.installed, "26.11.9")
        check("another server still has it", ServerUpkeep.parse(run("Frankfurt", "vpn-update status"))!.updates, 1)
        let sec = SecurityInstall.parse(run("Oregon", "vpn-update security"))
        check("security updates installed", sec, SecurityInstall(installed: 2, left: 0, reboot: false))
        check("none left", ServerUpkeep.parse(run("Oregon", "vpn-update status"))!.security, 0)
        check("the other server still has them", ServerUpkeep.parse(run("Frankfurt", "vpn-update status"))!.security, 2)

        // setup links: invited until some hours from now
        check("an invitation", SetupLink.address(in: run("Tokyo", "vpn-sub invite 'tv' --hours 2")) != nil, true)
        let invites = run("Tokyo", "vpn-sub invites").split(separator: "\n").map { $0.components(separatedBy: "\t") }
        check("it is listed", "\(invites.count) \(invites.first?[0] ?? "") \(invites.first?[1] ?? "")", "1 INVITE tv")
        let until = Double(invites.first?[2] ?? "") ?? 0
        check("for two hours", abs(until - Date().addingTimeInterval(7200).timeIntervalSince1970) < 5, true)
        check("not on another server", run("Frankfurt", "vpn-sub invites"), "")
        _ = run("Tokyo", "vpn-sub uninvite 'tv'")
        check("withdrawn", run("Tokyo", "vpn-sub invites"), "")
        check("a link", Subscription.address(in: run("Tokyo", "vpn-sub link 'tv'")) != nil, true)

        // changed profiles show on every other check
        UserDefaults.standard.removeObject(forKey: "demoFlip")
        func hashes() -> [String: [String: String]] { ProfileCheck.hashes(run("Tokyo", "vpn-export-profiles --hashes")) }
        let one = hashes(), two = hashes(), three = hashes()
        let first = DemoData.server("Tokyo")!.devices[0].name
        check("every device has two profiles", one.values.map(\.count), Array(repeating: 2, count: one.count))
        check("the first one's WireGuard changes", [ProfileCheck.changes(before: one, now: two).updated.map(\.name), ProfileCheck.changes(before: two, now: three).updated.map(\.name)],
              [[first], [first]])
        check("and is the same when nothing flipped", ProfileCheck.changes(before: one, now: three).updated.isEmpty, true)
        UserDefaults.standard.removeObject(forKey: "demoFlip")

        check("a rekey", run("Tokyo", "vpn-rekey 'tv' x"), "REKEYED=tv")
        check("only the first server has an AmneziaWG profile", [DemoAnswers.profiles("tv", server: "Tokyo").count, DemoAnswers.profiles("tv", server: "Oregon").count], [1, 0])
        let awg = DemoAnswers.profiles("tv", server: "Tokyo")[0]
        check("its place", ProfileFile.place(awg.file).file, "amneziawg-tv.conf")
        check("with its own keys and no WireGuard address", [awg.text.contains("Jc = 5"), awg.text.contains("10.7.0.")], [true, false])
        // Tar negative size rejection & ProfileFile.place traversal safety
        var negHdr = Data(count: 1024)
        negHdr.replaceSubrange(0..<4, with: Data("a.ov".utf8))
        negHdr.replaceSubrange(124..<126, with: Data("-1".utf8))
        negHdr[156] = UInt8(ascii: "0")
        check("Tar rejects negative size", (try? Tar.read(negHdr)) == nil, true)
        check("ProfileFile.place sanitizes traversal", [ProfileFile.place("../etc/passwd").file, ProfileFile.place("..").file, ProfileFile.place(".").file, ProfileFile.place("").file], ["passwd", "", "", ""])
    }
    // MARK: Reach Home (what's asked of vpn-home, and the sample's answers)

    @MainActor static func reachHome() {
        func line(_ c: HomeCommand) -> String { let w = c.words; return ([w.command] + w.args).joined(separator: " ") }
        check("home: the plain commands", [HomeCommand.status, .code, .scan, .off].map(line), ["status", "code", "scan", "off"])
        check("home: setting up", [line(.setupLinux), line(.setupRouter(network: "192.168.1.0/24"))], ["setup linux", "setup router --lan '192.168.1.0/24'"])
        check("home: sharing", [line(.share(address: "192.168.1.40", on: true, name: nil)), line(.share(address: "192.168.1.20", on: false, name: "family-files"))],
              ["share '192.168.1.40' on", "share '192.168.1.20' off 'family-files'"])
        check("home: who", [line(.who(["@Mary Ann", "tv"])), line(.who([]))], ["who '@Mary Ann' 'tv'", "who none"])
        check("home: a name from the server stays one word", line(.who(["@O'Brien; reboot"])), "who '@O'\\''Brien; reboot'")
        check("home: networks", ["192.168.1.0/24", "10.0.0.0/22", "172.16.5.0/29", "8.8.8.0/24", "192.168.1.0", "192.168.1.0/16", "192.168.1.0/24; reboot", ""].map(HomeCommand.isNetwork),
              [true, true, true, false, false, false, false, false])
        check("home: setting up may take long", HomeCommand.setupLinux.timeout >= 600 && HomeCommand.status.timeout <= 30, true)

        DemoAnswers.reset()
        func run(_ c: HomeCommand, _ server: String = "Tokyo") -> String { DemoAnswers.run(server, "/usr/local/sbin/vpn-home " + line(c)).text }
        let first = ServerHome.parse(run(.status))!
        check("home: the sample's is connected", [first.state.rawValue, first.host ?? ""], ["on", "raspberry-pi"])
        check("home: with two things shared", first.things.map(\.on), [true, true, false])
        let usage = UsageState.parse(DemoData.usage("Tokyo").joined(separator: "\n"))!
        check("home: for a person the sample has", first.devices(DemoData.server("Tokyo")!.devices.map(\.name)) { usage.person[$0] }, ["macbook-pro", "alex-iphone"])
        _ = run(.share(address: "192.168.1.40", on: true, name: "door"))
        let shared = ServerHome.parse(run(.status))!
        check("home: shared and renamed", [shared.things[2].domain, "\(shared.things[2].on)"], ["door.home", "true"])
        check("home: nobody", ServerHome.parse(run(.who([])))!.who, [])
        check("home: a device", ServerHome.parse(run(.who(["guest"])))!.who, ["guest"])
        check("home: off", ServerHome.parse(run(.off))!.state == .off, true)
        let setup = run(.setupLinux)
        check("home: set up, and waiting", ServerHome.parse(setup)?.state == .waiting, true)
        check("home: with a command to run", ServerHome.code(setup).hasPrefix("echo ") && ServerHome.code(setup).hasSuffix("sudo bash"), true)
        check("home: the same again", ServerHome.code(run(.code)), ServerHome.code(setup))
        let router = run(.setupRouter(network: "192.168.1.0/24"))
        check("home: a router", [ServerHome.parse(router)?.way?.rawValue ?? "", String(ServerHome.code(router).prefix(11))], ["router", "[Interface]"])
        check("home: not on the other server", ServerHome.parse(run(.status, "Frankfurt"))?.state == .on, true)
        check("home: too old on \(DemoAnswers.oldTools)", DemoAnswers.run(DemoAnswers.oldTools, "/usr/local/sbin/vpn-home status").tooOld("vpn-home", "status"), true)
        DemoAnswers.reset()
    }

    // MARK: Choose Sites (what's asked of vpn-sub, and the sample's answers)

    @MainActor static func chooseSites() {
        check("sites: asking", sitesArguments("alex-iphone"), "'alex-iphone'")
        var choice = ServerSites(); choice.mode = .only; choice.groups = [.ai, .cn]; choice.own = ["bank.example.com"]
        check("sites: choosing", sitesArguments("alex-iphone", choice), "'alex-iphone' 'only' '@cn' '@ai' 'bank.example.com'")
        check("sites: a name stays one word", sitesArguments("a'; reboot"), "'a'\\''; reboot'")

        DemoAnswers.reset()
        func run(_ args: String, _ server: String = "Tokyo") -> CommandResult { DemoAnswers.run(server, "/usr/local/sbin/vpn-sub sites " + args) }
        let first = ServerSites.parse(run(sitesArguments("alex-iphone")).text)!
        check("sites: the sample's choice", [first.mode.rawValue] + first.groups.map(\.rawValue) + first.own, ["but", "cn", "bank.example.com", "work.example.com"])
        let saved = ServerSites.parse(run(sitesArguments("alex-iphone", choice)).text)!
        check("sites: saved, and remembered", saved.same(as: choice) && ServerSites.parse(run(sitesArguments("alex-iphone")).text)!.same(as: choice), true)
        check("sites: not for another device", ServerSites.parse(run(sitesArguments("guest")).text)?.mode == .but, true)
        choice.mode = .everything
        check("sites: everything", ServerSites.parse(run(sitesArguments("alex-iphone", choice)).text)?.mode == .everything, true)
        let old = run(sitesArguments("alex-iphone"), DemoAnswers.oldTools)
        check("sites: too old on \(DemoAnswers.oldTools)", old.code != 0 && old.tooOld("vpn-sub", "sites"), true)
        DemoAnswers.reset()
    }

    // MARK: Stronger Disguise (what's asked of vpn-addon, and the sample's answers)

    @MainActor static func disguise() {
        check("disguise: changing", [DisguiseCommand.change("tv", stronger: true), DisguiseCommand.change("a'; reboot", stronger: false)], ["use 'tv'", "not 'a'\\''; reboot'"])
        check("disguise: its port", [DisguiseCommand.port("STRONG\t51831\n"), DisguiseCommand.port("STRONG\toff\n"), DisguiseCommand.port("")], [51831, nil, nil])

        DemoAnswers.reset()
        func run(_ args: String, _ server: String = "Tokyo") -> CommandResult { DemoAnswers.run(server, "/usr/local/sbin/vpn-addon strong " + args) }
        let first = ServerDisguise.parse(run("status").text)!
        check("disguise: the sample's two", [first.stronger, first.pending.count], [2, 1])
        check("disguise: one more", ServerDisguise.parse(run(DisguiseCommand.change("guest", stronger: true)).text)?.stronger, 3)
        check("disguise: its profile is the stronger one", DemoAnswers.profiles("guest", server: "Tokyo").map { ServerDisguise.isStronger(profile: $0.text) }, [true])
        _ = run(DisguiseCommand.change("guest", stronger: false))
        check("disguise: and back, remembered", ServerDisguise.parse(run("status").text)?.stronger, 2)
        check("disguise: with the standard profile again", DemoAnswers.profiles("guest", server: "Tokyo").map { ServerDisguise.isStronger(profile: $0.text) }, [false])
        // renewed: everyone on it waits for a new profile, the same devices as before
        check("disguise: the sample isn't old", first.old, false)
        let renewed = ServerDisguise.parse(run(DisguiseCommand.renew).text)!
        check("disguise: renewed", [renewed.stronger, renewed.pending.count], [2, 2])
        check("disguise: and that is remembered", ServerDisguise.parse(run("status").text)?.pending.count, 2)
        check("disguise: the port of an old one", DisguiseCommand.port("STRONG\t51831\told\n"), 51831)
        // the ports that follow a change in the provider's firewall
        func steps(_ s: [PortStep]) -> [String] { s.map { "\($0.open ? "open" : "close") \($0.port)" } }
        check("ports: the stronger one's comes and goes", [steps(PortStep.moved(was: nil, now: 51831)), steps(PortStep.moved(was: 51831, now: nil)), steps(PortStep.moved(was: 51831, now: 51831)), steps(PortStep.moved(was: 51831, now: 51832))],
              [["open 51831"], ["close 51831"], [], ["close 51831", "open 51832"]])
        let status = "PORT\topenvpn\ttcp\t443\nPORT\trelay\tudp\t51900\nPORT\thome\tudp\t51822\n"
        check("ports: home's", [PortStep.homePort(status), PortStep.homePort("PORT\twireguard\tudp\t51820\n")], [51822, nil])
        check("ports: setting home up opens it", [steps(PortStep.home(.setupLinux, off: false, port: 51822)), steps(PortStep.home(.setupRouter(network: "192.168.1.0/24"), off: false, port: 51822)), steps(PortStep.home(.setupLinux, off: true, port: 51822))],
              [["open 51822"], ["open 51822"], []])
        check("ports: turning it off closes it", [steps(PortStep.home(.off, off: true, port: 51822)), steps(PortStep.home(.off, off: false, port: 51822)), steps(PortStep.home(.off, off: true, port: nil)), steps(PortStep.home(.scan, off: false, port: 51822))],
              [["close 51822"], [], [], []])
        check("ports: which changes move one", [HomeCommand.setupLinux, .off, .scan, .status].map(\.movesPort), [true, true, false, false])

        let old = run("status", DemoAnswers.oldTools)
        check("disguise: too old on \(DemoAnswers.oldTools)", old.tooOld("vpn-addon", "strong"), true)
        DemoAnswers.reset()
    }

    // MARK: Two Servers in a Row (what's asked of vpn-relay, its ports, and the sample's answers)

    @MainActor static func twoServers() {
        check("two: passing on", TwoCommand.pass("phone", exit: "Frankfurt", host: "198.51.100.77", port: 51820), "'phone' 'Frankfurt' '198.51.100.77' 51820")
        check("two: quoted", TwoCommand.via("a'; reboot", entry: "$(id)", address: "x y", port: 1), "'a'\\''; reboot' '$(id)' 'x y' 1")
        check("two: where it is", [TwoCommand.place("WHERE\t198.51.100.77\t51820\n")?.host, TwoCommand.place("nothing")?.host], ["198.51.100.77", nil])
        let passed = TwoCommand.passed("PASS\t51841\t198.51.100.24\nRELAY\t51841\t198.51.100.77\t51820\tFrankfurt\nFIRST\tphone\tFrankfurt\n")
        check("two: passed on", [passed.map { "\($0.port) \($0.address)" }], ["51841 198.51.100.24"])
        let status = "RELAY\t51841\ta\t1\tFrankfurt\nRELAY\t51842\tb\t1\tOslo\nFIRST\tphone\tFrankfurt\n"
        check("two: its ports", TwoCommand.ports(status), [51841, 51842])
        check("two: gone that way already", [TwoCommand.has(status, "phone", exit: "Frankfurt"), TwoCommand.has(status, "phone", exit: "Oslo"), TwoCommand.has(status, "tv", exit: "Frankfurt")], [true, false, false])
        func steps(_ s: [PortStep]) -> [String] { s.map { "\($0.open ? "open" : "close") \($0.port)" } }
        check("two: a new port is opened", [steps(PortStep.passing(51841, before: [], provider: false)), steps(PortStep.passing(51841, before: [51841], provider: false)), steps(PortStep.passing(51841, before: [51841], provider: true))],
              [["open 51841"], [], ["open 51841"]])
        check("two: an unused one is closed", [steps(PortStep.unused([51841, 51842], now: [51842])), steps(PortStep.unused([51841], now: [51841]))], [["close 51841"], []])

        DemoAnswers.reset()
        func run(_ server: String, _ args: String) -> CommandResult { DemoAnswers.run(server, "/usr/local/sbin/vpn-relay " + args) }
        func read() -> TwoServers {
            let out = run("Tokyo", "status").text
            return TwoServers.join(out, server: "Tokyo", exits: Dictionary(uniqueKeysWithValues: TwoServers.exits(out).map { ($0, run($0, "where").text + "\n" + run($0, "status").text) }))
        }
        check("two: the sample's phone is connected", read().ways.map { "\($0.device) \($0.exit) \($0.say())" }, ["alex-iphone Frankfurt Connected"])
        _ = run("Tokyo", "pass " + TwoCommand.pass("ipad", exit: "Frankfurt", host: "198.51.100.77", port: 51820))
        check("two: passed on, not made there yet", read().way("ipad")?.state, .gone)
        _ = run("Frankfurt", "via " + TwoCommand.via("ipad", entry: "Tokyo", address: "198.51.100.24", port: 51841))
        check("two: made, waiting for its profile", [read().way("ipad")?.state.rawValue, read().way("ipad")?.seen == nil ? "new" : "seen"], ["ok", "new"])
        _ = run("Frankfurt", "unvia 'ipad'"); _ = run("Tokyo", "unpass 'ipad'")
        check("two: and back", read().ways.map(\.device), ["alex-iphone"])
        check("two: too old on \(DemoAnswers.oldTools)", run(DemoAnswers.oldTools, "status").tooOld("vpn-relay", "status"), true)
        DemoAnswers.reset()
    }

    // MARK: server care on the sample servers

    @MainActor static func care() {
        DemoAnswers.reset()
        func run(_ server: String, _ command: String, _ stdin: String? = nil) -> CommandResult { DemoAnswers.run(server, "/usr/local/sbin/" + command, stdin: stdin.map { Data($0.utf8) }) }
        // the audit: warnings first, and fewer after "--harden"
        let before = SecurityAudit.parse(run("Tokyo", "vpn-audit").text)
        let after = SecurityAudit.parse(run("Tokyo", "vpn-audit --harden").text)
        check("the sample's audit has things to fix", SecurityAudit.problems(before), 5)
        check("and fewer after it was fixed", SecurityAudit.problems(after), 2)
        check("it stays fixed", SecurityAudit.problems(SecurityAudit.parse(run("Tokyo", "vpn-audit").text)), 2)
        check("not on the other server", SecurityAudit.problems(SecurityAudit.parse(run("Frankfurt", "vpn-audit").text)), 5)

        // privacy: three of four, and what is changed stays
        check("the sample's privacy", ServerPrivacy.parse(run("Tokyo", "vpn-privacy status").text)?.headline, "3 of 4 on")
        for c in [ServerPrivacy.command(.logs, on: true, choice: "7"), ServerPrivacy.command(.dns, on: true, choice: "mullvad"), ServerPrivacy.command(.apart, on: true, samePerson: false)] { _ = run("Tokyo", "vpn-privacy " + c.joined(separator: " ")) }
        let p = ServerPrivacy.parse(run("Tokyo", "vpn-privacy status").text)!
        check("and after changes", "\(p.headline) \(p.days) \(p.provider) \(p.samePerson)", "Everything is on 7 mullvad false")
        _ = run("Tokyo", "vpn-privacy internals off")
        check("one off again", ServerPrivacy.parse(run("Tokyo", "vpn-privacy status").text)?.summary("Tokyo"), "Devices can ask the cloud provider about Tokyo.")

        // alerts: only the kind is kept, never what was sent
        check("alerts are off", ServerAlerts.parse(run("Tokyo", "vpn-notify status").text)?.isOn, false)
        let set = AlertsSetup.settings(.telegram, server: "Tokyo", lang: "en", address: "", token: "123456:SECRET-TOKEN-VALUE-123456", chat: "42")
        _ = DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-notify set", stdin: set)
        let on = run("Tokyo", "vpn-notify status")
        check("alerts are on with Telegram", ServerAlerts.parse(on.text)?.kind, "telegram")
        check("and nothing of the token is in the answer", on.text.contains("SECRET"), false)
        _ = DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-notify heartbeat set", stdin: AlertsSetup.heartbeat("https://hc-ping.com/secret-uuid"))
        let beat = ServerAlerts.parse(run("Tokyo", "vpn-notify status").text)
        check("the heartbeat says only its host", "\(beat?.heartbeat ?? "") \(run("Tokyo", "vpn-notify status").text.contains("secret-uuid"))", "hc-ping.com false")
        _ = run("Tokyo", "vpn-notify heartbeat off"); _ = run("Tokyo", "vpn-notify off")
        check("off again", ServerAlerts.parse(run("Tokyo", "vpn-notify status").text)?.isOn, false)

        // dynamic DNS
        check("no dynamic DNS", DynamicDNS.parse(run("Tokyo", "vpn-ddns status").text) == .some(nil), true)
        _ = run("Tokyo", "vpn-ddns set \(DynamicDNS.setArguments(.duckdns, "mytokyo"))", "tok\n")
        let d = DynamicDNS.parse(run("Tokyo", "vpn-ddns status").text)!!
        check("dynamic DNS on", [d.provider, d.name, "\(d.leadsHere)"], ["duckdns", "mytokyo", "true"])
        _ = run("Tokyo", "vpn-ddns off")
        _ = run("Tokyo", "vpn-ddns set \(DynamicDNS.setArguments(.own, "vpn.example.com"))")
        let mine = DynamicDNS.parse(run("Tokyo", "vpn-ddns status").text)!!
        check("dynamic DNS with a name of one's own", [mine.provider, mine.name, "\(mine.fine)"], ["own", "vpn.example.com", "true"])
        _ = run("Tokyo", "vpn-ddns off")
        check("and off", DynamicDNS.parse(run("Tokyo", "vpn-ddns status").text) == .some(nil), true)

        // the guard: what it was told is what it says
        check("the guard is off", ServerGuard.parse(run("Tokyo", "vpn-usage guard status").text)?.on, false)
        _ = run("Tokyo", "vpn-usage guard " + ServerGuard.onArguments(allowance: 2_000_000_000_000, outOnly: true, used: 1_000_000_000_000, keep: ["alex-iphone", "pixel-8"]))
        _ = run("Tokyo", "vpn-usage guard " + ServerGuard.usedArguments(1_500_000_000_000))
        let g = ServerGuard.parse(run("Tokyo", "vpn-usage guard status").text)!
        check("the guard is on", "\(g.on) \(g.allowance) \(g.outOnly) \(g.used) \(g.kept.joined(separator: ","))", "true 2000000000000 true 1500000000000 alex-iphone,pixel-8")
        _ = run("Tokyo", "vpn-usage guard off")
        check("and off", ServerGuard.parse(run("Tokyo", "vpn-usage guard status").text)?.on, false)

        // the server with older tools says so, as the app does everywhere
        for (tool, command) in [("vpn-privacy", "vpn-privacy status"), ("vpn-audit", "vpn-audit"), ("vpn-notify", "vpn-notify status"), ("vpn-ddns", "vpn-ddns status"), ("vpn-backup", "vpn-backup create"), ("vpn-usage", "vpn-usage guard status")] {
            let r = run(DemoAnswers.oldTools, command)
            check("\(tool) is too old on \(DemoAnswers.oldTools)", r.tooOld(tool, command.split(separator: " ").dropFirst().first.map(String.init) ?? ""), true)
        }
        check("its wording", toolsTooOld("Oregon"), "Oregon's tools are too old for this. Run Set Up for it on the Mac.")
    }

    // MARK: Send to TV

    /// A message to a TV made with Python and openssl, as the command makes them.
    static let toTV = "VlBOU1lOQy1UViAxCgABAgMEBQYHCAkKCwwNDg9TYWx0ZWRfXx3LyGL2uY+4olSluZq9ucK9WChMMqTGRyWD9fOdxHQHCFgy5gA3rxKEGSEZWOXU/seS/Jvztv6ixRMrMUgS8F6BlJUEq6M/e/kCzeqozPUOY080fiibZqBY2hLUZcvE8Ob0AHs="

    /// A TV that takes one request and answers as told, on this computer.
    static func tv(_ answer: @escaping (Data) -> Data) -> (NWListener, UInt16) {
        let l = try! NWListener(using: .tcp, on: .any), up = DispatchSemaphore(value: 0)
        l.newConnectionHandler = { c in
            c.start(queue: .global())
            func more(_ got: Data) {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, over, _ in
                    let all = got + (d ?? Data())
                    // (a request is told whole as an answer is: by its Content-Length)
                    if let end = all.range(of: Data("\r\n\r\n".utf8)), let n = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "Content-Length: ").last?.components(separatedBy: "\r\n").first.flatMap({ Int($0) }), all[end.upperBound...].count >= n {
                        c.send(content: answer(Data(all[end.upperBound...])), completion: .contentProcessed { _ in c.cancel() })
                    } else if !over { more(all) }
                }
            }
            more(Data())
        }
        l.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        l.start(queue: .global()); up.wait()
        return (l, l.port!.rawValue)
    }

    static func television() {
        let code = "7K2M9QXA4TBE"
        // what is typed, and what the QR code says
        check("a code as typed", ["7k2m-9qxa-4tbe", " 7K2M 9QXA 4TBE ", "7K2M9QXA4TB", "7K2M9QXA4TBU", ""].map(TvAddress.code), [code, code, nil, nil, nil])
        check("O is 0, I and L are 1", TvAddress.code("oOiI-lL00-1111"), "001111001111")
        check("home networks only", ["192.168.1.20", "10.0.0.7:5000", "172.16.0.1", "172.31.9.9", "169.254.3.4", " 192.168.1.20:47800 "].map { TvAddress(at: $0, code: code)?.at },
              ["192.168.1.20:47800", "10.0.0.7:5000", "172.16.0.1:47800", "172.31.9.9:47800", "169.254.3.4:47800", "192.168.1.20:47800"])
        for bad in ["8.8.8.8", "203.0.113.9:47800", "172.32.0.1", "172.15.0.1", "127.0.0.1", "192.168.1.300", "192.168.1", "192.168.1.20:0", "192.168.1.20:70000", "192.168.1.20:", "192.168.1.20:1:2", "tv.local", "", "192.168.1.-1", "::1", "192.168.1.٢"] {
            check("not to \(bad)", TvAddress(at: bad, code: code)?.at, nil)
        }
        check("typed whole and wrong", ["8.8.8.8", "192.168.1.", "192.168", "192.168.1.20"].map(TvAddress.isWrong), [true, false, false, false])
        let link = { TvAddress(link: URL(string: $0)!) }
        check("the QR code", link("vpnsync://tv?at=192.168.1.20:47800&code=7K2M9QXA4TBE"), TvAddress(host: "192.168.1.20", port: 47800, code: code))
        check("shown as on the TV", link("VPNSYNC://tv?at=192.168.1.20:47800&code=7K2M9QXA4TBE")?.shownCode, "7K2M-9QXA-4TBE")
        check("another's link", ["https://tv?at=192.168.1.20&code=7K2M9QXA4TBE", "vpnsync://other?at=192.168.1.20&code=7K2M9QXA4TBE", "vpnsync://tv?at=8.8.8.8&code=7K2M9QXA4TBE", "vpnsync://tv?at=192.168.1.20", "vpnsync://tv"].map { link($0) == nil }, [true, true, true, true, true])
        // the seal
        let made = Data(base64Encoded: toTV)!
        let plain = (try? BackupSeal.opened(TvSeal.ask, rounds: TvSeal.rounds, made, passphrase: code)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
        check("the command's message opens", plain, ["server": "Tokyo", "device": "tv", "conf": "[Interface]\n"])
        check("not with another code", (try? BackupSeal.opened(TvSeal.ask, rounds: TvSeal.rounds, made, passphrase: "7K2M9QXA4TBF")) == nil, true)
        let conf = "[Interface]\nPrivateKey = SECRETKEY\n"
        let m = try! TvSeal.seal(server: "Tokyo", device: "tv", conf: conf, code: code)
        check("nothing of it can be read", m.range(of: Data("SECRETKEY".utf8)) == nil && m.starts(with: TvSeal.ask), true)
        let reply = { (m: Data, said: String, code: String) in try! BackupSeal.sealed(TvSeal.reply, rounds: TvSeal.rounds, Data((SHA256.hash(data: m).map { String(format: "%02x", $0) }.joined() + " " + said).utf8), passphrase: code) }
        check("its answers", ["ok", "Disguised", "NotWhole"].map { TvSeal.answer(200, reply(m, $0, code), to: m, code: code) }, [.sent, .disguised, .notTaken])
        check("not to another message, nor from who hasn't the code, nor nothing", [reply(made, "ok", code), reply(m, "ok", "AAAAAAAAAAAA"), Data("ok".utf8), Data()].map { TvSeal.answer(200, $0, to: m, code: code) }, [.unknown, .unknown, .unknown, .unknown])
        check("by its number", [403, 404, 500].map { TvSeal.answer($0, Data(), to: m, code: code) }, [.wrongCode, .noTV, .noTV])
        // what the command says, for the Mac
        // servers, as the TV reads them: what isn't there is left out
        let keys = ExportedServer(name: "Tokyo", host: "203.0.113.1", user: "ubuntu", port: 22, jump: nil, privateIP: nil, lastIP: nil, hostKey: "ssh-ed25519 AAAA", key: "SECRETKEY", altPort: 2222)
        let ms = try! TvSeal.seal(servers: [keys], code: code)
        let sent = (try? BackupSeal.opened(TvSeal.ask, rounds: TvSeal.rounds, ms, passphrase: code)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [[String: Any]]] }
        check("servers for a TV", (sent?["servers"]?.first?.keys.sorted() ?? []), ["altPort", "host", "hostKey", "key", "name", "port", "user"])
        check("an older TV", TvSeal.answer(200, reply(ms, "NotAProfile", code), to: ms, code: code), .tooOld)
        check("the command's words about servers", ["vpn-sync: the TV's VPN Sync is too old to manage servers; update it there first", "vpn-sync: the TV didn't take the servers (a key)"].map { TvAnswer(command: $0) }, [.tooOld, .notTaken])
        let cfg = { (n: String, j: String?) in ServerConfig(name: n, host: "h", user: "u", port: 22, jump: j, privateIP: nil, lastIP: nil, hostKey: "k") }
        let four = [cfg("A", "B"), cfg("B", "C"), cfg("C", "A"), cfg("D", nil)]
        check("those they're reached through go along", [["A"], ["D"], []].map { ServerList.withJumps(Set($0), in: four).map(\.name) }, [["A", "B", "C"], ["D"], []])
        check("the command's words", ["tv is on the TV now: press Connect there", "vpn-sync: that isn't the code on the TV; look again", "vpn-sync: no TV waits at 192.168.1.20", "vpn-sync: lost the connection to the TV; it", "vpn-sync: this profile has the stronger disguise, which the TV app can't use yet", "vpn-sync: can't reach Tokyo"].map { TvAnswer(command: $0) }, [.sent, .wrongCode, .noTV, .unknown, .disguised, nil])
        // over the network
        let http = { (status: String, body: Data) in Data("HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\ncontent-length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body }
        func send(_ port: UInt16, wait: TimeInterval = 5) -> TvSender.Outcome? {
            let done = DispatchSemaphore(value: 0); nonisolated(unsafe) var o: TvSender.Outcome?
            Task.detached { o = try? await TvSender.send(TvAddress(host: "127.0.0.1", port: port, code: code), server: "Tokyo", device: "tv", conf: conf, connect: 3, answer: wait); done.signal() }
            done.wait(); return o
        }
        nonisolated(unsafe) var got: [String: String]?
        var t = tv { m in got = (try? BackupSeal.opened(TvSeal.ask, rounds: TvSeal.rounds, m, passphrase: code)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }; return http("200 OK", reply(m, "ok", code)) }
        check("sent", send(t.1), .answer(.sent)); check("and what", got, ["server": "Tokyo", "device": "tv", "conf": conf]); t.0.cancel()
        t = tv { _ in http("403 Forbidden", Data()) }; check("a wrong code", send(t.1), .answer(.wrongCode)); t.0.cancel()
        t = tv { m in Data(http("200 OK", reply(m, "ok", code)).dropLast(5)) }; check("an answer that breaks off", send(t.1), .answer(.unknown)); t.0.cancel()
        t = tv { _ in Data() }; check("none", send(t.1, wait: 1), .answer(.unknown)); let gone = t.1; t.0.cancel(); usleep(200_000)
        check("nobody there", send(gone), .answer(.noTV))
    }

    // MARK: the backup file

    /// A backup made by `vpn-sync backup` itself (its BACKUP_PY, with the passphrase below) from the tar.gz of the next line.
    static let command = "VlBOU1lOQy1CQUNLVVAgMQqy1P1t/CgZ3LLPnNCinwpHU2FsdGVkX18bMuOXrkftEhyXN2lrtyLspnpOOl0m9dzCbhOWLj7Kxm2c+1jtlV28GziE55VH6fRNQmAH49RvMtjiuM4bipX6PeOIcmnqPTzQrYVDvntWnDkIT9HoSl35v0F3oan+QmlDnvevYCayWpRanrNAMfhYHLUGBN8IVYXVzOYFmD2N+aLPLEkwsucvgkblp3eUb1JKYWDckUWOrrgmYvMB/VRolq1MVoQHlClrXT4AMVOmUYhts43FKKIGntjB8yNgKNKZaSBXI4Nnmg312+hrwAiN+Q5DQj3mlaMl6Dpe"
    static let plain = "H4sICKANImsC/3BsYWluLnRnegDt00EOgjAQQNGuOUUvAJnW0upxCNRAgoUAen4J7nQtRv1vM8nMcvIvVerOcV7UG8nKO7fN1fNcj14ZV1oXgrhtH0qxSovawXVeqklr9afqKVZLbLQV63Njc+OzmJpx6NKizelYlKYwIkXImnjr6qjHdkgxU/gRj7fO6qP9y0v/ByP0v4c29v1AzwAAAAAAAAAAAAAAAF/rDuUHlhsAKAAA"

    @MainActor static func backupFile() {
        let file = Data(base64Encoded: command)!, tgz = Data(base64Encoded: plain)!
        check("the command's own backup is a whole backup", BackupSeal.isWholeBackup(tgz), true)
        check("it opens with the passphrase, as the command sealed it", (try? BackupSeal.open(file, passphrase: "correct horse battery")) == tgz, true)
        check("not with another", (try? BackupSeal.open(file, passphrase: "correct horse batterY")) == nil, true)
        var bent = file; bent[40] ^= 1
        check("nor when it was changed", (try? BackupSeal.open(bent, passphrase: "correct horse battery")) == nil, true)
        check("nor when it's cut", (try? BackupSeal.open(file.dropLast(), passphrase: "correct horse battery")) == nil, true)
        check("nor something else", (try? BackupSeal.open(Data("hello".utf8), passphrase: "x")) == nil, true)
        // sealed here: the command opens that too (checked with its own BACKUP_PY), and here it opens again
        let sealed = try? BackupSeal.seal(tgz, passphrase: "pässword with spaces 口令")
        check("sealed here", sealed.map { $0.starts(with: BackupFile.magic) && $0.count > BackupFile.magic.count + 48 }, true)
        check("and opened again", sealed.flatMap { try? BackupSeal.open($0, passphrase: "pässword with spaces 口令") } == tgz, true)
        check("two backups of the same differ (a salt each)", (try? BackupSeal.seal(tgz, passphrase: "pässword with spaces 口令")) != sealed, true)
        check("the plain data isn't in it", sealed.map { $0.range(of: Data("198.51.100.7".utf8)) == nil }, true)
        // what isn't a backup isn't sealed
        check("a cut tar.gz isn't sealed", (try? BackupSeal.seal(tgz.prefix(60), passphrase: "long enough pass")) == nil, true)
        check("nor something that isn't a tar.gz", (try? BackupSeal.seal(Data("hello, not a backup, but long enough".utf8), passphrase: "long enough pass")) == nil, true)
        check("the sample's backup is whole", BackupSeal.isWholeBackup(DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-backup create").stdout), true)
    }
}
