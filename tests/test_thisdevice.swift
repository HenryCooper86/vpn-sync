// Tests of this Mac or iPhone as a device of the person's servers (apple/Engine/ThisDevice.swift), against a made-up
// tunnel and made-up servers; run by tests/test_tunnel.sh. What the Kotlin tests of the other apps' model do
// (multiplatform/…/link/LinkModelTest.kt, ThisDeviceTest.kt), as far as it applies to Apple's systems.
import Foundation
import NetworkExtension

@MainActor final class MadeUpTunnel: LinkTunnel {
    var changed: () -> Void = {}
    var status = NEVPNStatus.disconnected
    var isUp: Bool { status == .connected || status == .connecting || status == .reasserting }
    var blocked = false
    var ruled: Bool { !rules.isEmpty }
    func runs(_ p: String, block: Bool) -> Bool { status == .connected && profile == p && blocked == block }
    /// Rules can't be saved; what is asked for comes up without them.
    var rulesFail = false
    var yes = true, refuses: TunnelFailed?
    /// What the next `up`s end with.
    var fails: TunnelFailed?
    var downFails = false, forgetFails = false, answers = true
    /// When the server last answered, as WireGuard keeps it.
    var answered: Date?
    var log: [String] = []
    /// Runs while the system is asked, or while it connects.
    var meanwhile: (@MainActor () async -> Void)?
    /// The profile and rules the system has.
    var place = false, profile: String?, rules: [NEOnDemandRule] = []
    var clock = Date(timeIntervalSince1970: 1_800_000_000)

    func allowed() async -> Bool { yes }
    func ask() async throws { log.append("ask"); if let m = meanwhile { meanwhile = nil; await m() }; if let refuses { throw refuses }; yes = true }
    func up(_ p: String, options: TunnelOptions, handed: () -> Void) async throws {
        let to = (try? TunnelProfile(p))?.host ?? "?"
        place = true
        if fails?.kept != true { handed() }
        if let m = meanwhile { meanwhile = nil; await m() }
        if let f = fails {
            log.append("up \(to) fails")
            if !f.kept { status = .disconnected; blocked = false; profile = p; rules = [.noName, .other].contains(f.why) ? options.onDemand : [] }
            throw f
        }
        log.append("up \(to)\(options.block ? " block" : "")\(options.onDemand.isEmpty ? "" : " rules")")
        status = .connected; blocked = options.block; if profile != p { answered = nil }; profile = p
        if rulesFail { throw TunnelFailed(why: .rules, kept: true) }
        rules = options.onDemand
    }
    func down() async throws {
        if downFails { throw TunnelFailed(why: .other, kept: true) }
        if isUp || !rules.isEmpty { log.append("down") }
        status = .disconnected; blocked = false; rules = []
    }
    func cancel() {}
    func forget() async throws {
        if forgetFails { throw TunnelFailed(why: .other) }
        try await down()
        if place { log.append("forget") }
        profile = nil; place = false
    }
    func forgetProfile() async throws {
        if forgetFails { throw TunnelFailed(why: .profileStays) }
        try await down()
        if profile != nil { log.append("forget profile") }
        profile = nil
    }
    func stats() async -> TunnelStats? {
        if answers { answered = clock }
        return isUp ? TunnelStats(received: 5, sent: 6, answered: answered) : nil
    }
    func did() -> [String] { defer { log = [] }; return log }
}

final class MemoryPrefs: LinkPrefs {
    var all: [String: Any] = [:]
    func string(forKey k: String) -> String? { all[k] as? String }
    func bool(forKey k: String) -> Bool { all[k] as? Bool ?? false }
    func stringArray(forKey k: String) -> [String]? { all[k] as? [String] }
    func set(_ v: Any?, forKey k: String) { all[k] = v }
}
final class MemorySecrets: LinkSecrets {
    var all: [String: String] = [:], full = false
    func get(_ a: String) -> String? { all[a] }
    func set(_ p: String, for a: String) throws { if full { throw NSError(domain: "disk", code: 28) }; all[a] = p }
    func remove(_ a: String) { all[a] = nil }
}

/// Two servers with two devices each; a device's keys have a number.
@MainActor final class MadeUpServers {
    var hosts = ["Tokyo": "192.0.2.1", "Paris": "192.0.2.2"]
    var keys = ["Tokyo": ["pixel": 1, "tv": 1], "Paris": ["pixel": 1]]
    /// Paris's pixel goes in through Tokyo.
    var relayed = false
    var fails: LinkProblem?, odd: String?, none = false
    var log: [String] = []
    func profile(_ s: String, _ d: String) -> String {
        let host = relayed && s == "Paris" ? hosts["Tokyo"]! : hosts[s]!
        return good.replacingOccurrences(of: "server.example", with: host) + "# \(s)/\(d) #\(keys[s]?[d] ?? 0)\n"
    }
    var access: LinkServers {
        LinkServers(exists: { self.hosts[$0] != nil }, hosts: { self.hosts[$0].map { [$0] } ?? [] }, profile: { s, d in
            if let f = self.fails { throw f }
            if self.none { return nil }
            self.log.append("fetched \(s)/\(d)")
            return self.odd ?? self.profile(s, d)
        })
    }
}

@MainActor struct Fx {
    let tunnel = MadeUpTunnel(), prefs = MemoryPrefs(), secrets = MemorySecrets(), servers = MadeUpServers()
    let d: ThisDevice
    init(phone: Bool = false) {
        let t = tunnel
        d = ThisDevice(tunnel: t, prefs: prefs, secrets: secrets, phone: phone, now: { t.clock })
    }
    /// The app opened again.
    func again(phone: Bool = false) -> ThisDevice { let t = tunnel; return ThisDevice(tunnel: t, prefs: prefs, secrets: secrets, phone: phone, now: { t.clock }) }
    func go(_ seconds: TimeInterval = 0) async { await d.settled(); tunnel.clock += seconds; await d.look(); await d.settled() }
    /// Set up as pixel on both, and connected through `server`.
    static func connected(_ server: String = "Tokyo", block: Bool = false, phone: Bool = false, relayed: Bool = false) async -> Fx {
        let f = Fx(phone: phone)
        f.servers.relayed = relayed
        try? await f.d.setUp(f.servers.access, server: "Tokyo", device: "pixel")
        try? await f.d.setUp(f.servers.access, server: "Paris", device: "pixel")
        f.d.setBlock(block)
        f.d.choose(f.d.entry(server)!); f.d.connect(); await f.go(1)
        check("connected", f.d.state, .connected)
        _ = f.tunnel.did(); f.servers.log = []
        return f
    }
    var kept: [String?] { [secrets.all["this.Tokyo"], secrets.all["this.Paris"]] }
    var tokyo: String { servers.profile("Tokyo", "pixel") }
}

let tokyo = LinkEntry("Tokyo", "pixel"), paris = LinkEntry("Paris", "pixel")

@MainActor func settingUp() async {
    let f = Fx(), d = f.d, s = f.servers.access
    check("nothing yet", [d.entry("Tokyo"), d.chosen], [nil, nil])
    try? await d.setUp(s, server: "Tokyo", device: "pixel")
    check("kept", f.secrets.all["this.Tokyo"], f.tokyo)
    check("which", [d.entry("Tokyo"), d.chosen], [tokyo, tokyo])
    check("off until Connect", [d.state == .off, f.tunnel.log.isEmpty, d.fetching == nil], [true, true, true])
    check("no key in the settings", f.prefs.all.values.contains { "\($0)".contains(keyA) }, false)
    d.connect(); await f.go(1)
    check("connects", d.state, .connected)
    check("with it", f.tunnel.profile, f.tokyo)
    check("counted", d.stats, TunnelStats(received: 5, sent: 6, answered: f.tunnel.clock))
    await f.go(64); check("for how long", d.connectedFor(), 64)
    check("written", [lasted(64), lasted(3723)], ["1:04", "1:02:03"])
    try? await d.setUp(s, server: "Tokyo", device: "tv"); await f.go(1)
    check("one for each server", d.profiles, [LinkEntry("Tokyo", "tv")])
    check("up with the other", f.tunnel.profile, f.servers.profile("Tokyo", "tv"))
    try? await d.setUp(s, server: "Paris", device: "pixel"); await f.go()
    check("the first still up", [d.chosen?.server, f.tunnel.profile], ["Tokyo", f.servers.profile("Tokyo", "tv")])
    let again = f.again()
    check("all there after a new start", [again.profiles.count == 2, again.chosen == d.chosen], [true, true])

    let before = f.secrets.all["this.Tokyo"]
    func no(_ what: String, _ says: String) async {
        do { try await d.setUp(s, server: "Tokyo", device: "pixel"); check(what, "taken", "refused") }
        catch { check(what, error.localizedDescription.contains(says), true) }
        check("  as it was", [f.secrets.all["this.Tokyo"] == before, d.entry("Tokyo")?.device == "tv", d.fetching == nil], [true, true, true])
    }
    f.secrets.full = true; await no("a disk that is full", "Couldn't save the profile"); f.secrets.full = false
    f.servers.none = true; await no("no WireGuard profile", "has no WireGuard profile"); f.servers.none = false
    f.servers.odd = with("Jc = 4"); await no("the stronger disguise", "stronger disguise")
    f.servers.odd = with("PostUp = touch /tmp/x"); await no("one that would run something", "can't be used here"); f.servers.odd = nil
    f.servers.fails = LinkProblem(text: "not reached"); await no("not reached", "not reached"); f.servers.fails = nil
    f.servers.hosts["Tokyo"] = nil
    let taken = LinkServers(exists: { _ in false }, hosts: { _ in [] }, profile: { _, _ in good })
    try? await d.setUp(taken, server: "Tokyo", device: "pixel")
    check("its server was taken off meanwhile", d.entry("Tokyo")?.device, "tv")
}

@MainActor func connecting() async {
    do {
        let f = await Fx.connected(), d = f.d
        f.tunnel.answers = false
        await f.go(100); check("an answer a while ago counts", d.state, .connected)
        await f.go(100); check("then none", d.state, .noAnswer)
        check("said", d.sentence, "Tokyo isn't answering. Until it does, or you disconnect, this computer has no internet.")
        d.disconnect(); await f.go()
        check("Disconnect needs no server", [d.state == .off, f.tunnel.did() == ["down"], d.note == nil, f.prefs.all["this.on"] as? Bool == false], [true, true, true, true])
        d.press(); await d.settled()
        check("coming up", d.state, .connecting)
        await f.go(16); check("no answer after 15 seconds", d.state, .noAnswer)
        _ = f.tunnel.did()
        d.choose(paris); await f.go()
        check("another server at once", f.tunnel.did(), ["up 192.0.2.2"])
        d.press(); await f.go(); check("off", d.state, .off)
    }
    do {        // the system's questions, and what goes wrong
        let f = await Fx.connected(), d = f.d
        d.disconnect(); await f.go()
        for (why, note, says) in [(TunnelFailed.Why.notAllowed, LinkNote.notAllowed, "allow it"), (.noName, .noName, "Is this computer online?"),
                                  (.approval, .approval, "System Settings"), (.notInApplications, .notInApplications, "Applications folder"),
                                  (.restart, .restart, "Restart this Mac"), (.missing, .missing, "no part that connects"),
                                  (.profile(.programs), .cantUse, "can't use this profile"), (.profile(.disguised), .disguised, "stronger disguise"),
                                  (.profile(.cantBlock), .cantBlock, "Switch the block off"), (.other, .failed, "Try again")] {
            f.tunnel.fails = TunnelFailed(why: why); d.connect(); await f.go()
            check("\(why): off", [d.state == .off, d.note == note, f.prefs.all["this.on"] as? Bool == false], [true, true, true])
            check("\(why): said", d.sentence?.contains(says), true)
        }
        f.tunnel.fails = nil; _ = f.tunnel.did()
        f.tunnel.yes = false; f.tunnel.refuses = TunnelFailed(why: .approval); d.connect(); await f.go()
        check("asked first, and waits for System Settings", [f.tunnel.did() == ["ask"], d.note == .approval, d.state == .off], [true, true, true])
        f.tunnel.refuses = nil; d.connect(); await f.go(1)
        check("asked again, then up", [f.tunnel.did() == ["ask", "up 192.0.2.1"], d.state == .connected, d.note == nil], [true, true, true])
        f.tunnel.fails = TunnelFailed(why: .noName, kept: true)
        d.choose(paris); await f.go(1)
        check("what was up stays", [d.chosen == tokyo, d.state == .connected, d.note == .noName], [true, true, true])
        f.tunnel.fails = nil; f.tunnel.downFails = true; d.disconnect(); await f.go(1)
        check("one that doesn't disconnect is shown", [d.state == .connected, d.note == .stillUp], [true, true])
        check("said", d.sentence, "It couldn't be disconnected. Turn VPN Sync off in the VPN settings.")
        f.tunnel.downFails = false; d.disconnect(); await f.go()
        check("then it does", d.state, .off)
        f.secrets.all["this.Tokyo"] = nil; d.connect(); await f.go()
        check("a profile that is gone", [d.state == .off, d.note == .notReadable], [true, true])
    }
    do {        // while something is under way
        let f = await Fx.connected(), d = f.d
        d.disconnect(); await f.go(); _ = f.tunnel.did()
        f.tunnel.meanwhile = { await d.look(); check("a look while it comes up changes nothing", [d.state == .connecting, d.note == nil], [true, true]) }
        d.connect(); await f.go(1)
        check("a look while it comes up says nothing", [d.state == .connected, d.note == nil], [true, true])
        d.disconnect(); await f.go(); _ = f.tunnel.did()
        f.tunnel.yes = false; f.tunnel.meanwhile = { d.disconnect() }
        d.connect(); await f.go()
        check("Disconnect while the system asks: nothing is started", [f.tunnel.did() == ["ask"], d.state == .off], [true, true])
    }
    do {        // it went by itself
        let f = await Fx.connected("Tokyo", phone: true), d = f.d
        f.tunnel.status = .disconnected; await d.look()
        check("another app took over", [d.state == .off, d.note == .takenOver, f.prefs.all["this.on"] as? Bool == false], [true, true, true])
        check("said", d.sentence, "Another VPN app took over, it was turned off in Settings, or iOS ended the connection.")
    }
    do {        // the app is opened while the system has it up
        let f = await Fx.connected("Paris")
        let again = f.again(); f.tunnel.log = []
        await again.start()
        check("shown, without putting it up again", [again.state == .connected, again.chosen == paris, f.tunnel.log.isEmpty], [true, true, true])
        f.tunnel.answers = false; f.tunnel.answered = nil
        let quiet = f.again(); await quiet.start()
        check("one the server never answered says so at once", quiet.state, .noAnswer)
        f.tunnel.status = .disconnected
        let later = f.again(); await later.start()
        check("gone meanwhile", [later.state == .off, later.note == nil], [true, true])
    }
}

@MainActor func choices() async {
    do {
        let f = await Fx.connected(), d = f.d
        d.setBlock(true); await f.go(1)
        check("the block, at once", [f.tunnel.did() == ["up 192.0.2.1 block"], d.blocks], [true, true])
        check("said in the sheet", d.blockSays.contains("Apple still lets past"), true)
        d.setAtStart(true); await f.go()
        check("connect at the start is a rule that always connects", [f.tunnel.rules.count == 1, f.tunnel.rules.first is NEOnDemandRuleConnect, d.armed], [true, true, true])
        check("what is connected stays as shown", d.state, .connected)
        d.disconnect(); await f.go()
        check("Disconnect takes the rules away", [f.tunnel.rules.isEmpty, d.armed], [true, false])
        d.setAtStart(false); d.setBlock(false); await f.go()
        check("off stays off", d.state, .off)
    }
    do {        // away from trusted Wi-Fi
        let f = await Fx.connected(), d = f.d
        d.disconnect(); await f.go(); _ = f.tunnel.did()
        d.setAway(true); await f.go(1)
        check("switched on, it connects and hands the rules over", [f.tunnel.did() == ["up 192.0.2.1 rules"], d.armed, d.state == .connected], [true, true, true])
        check("nothing trusted: every network", f.tunnel.rules.allSatisfy { $0 is NEOnDemandRuleConnect }, true)
        d.trust(" Home "); d.trust("Home"); d.trust(""); d.trust(String(repeating: "a", count: 33)); await f.go()
        check("trusted", d.trusted, ["Home"])
        check("the rules are the new ones", f.tunnel.rules.map { $0.ssidMatch ?? [] }.first, ["Home"])
        // on the trusted Wi-Fi the system takes it down, by the rule
        f.tunnel.status = .disconnected; await d.look()
        check("quietly off", [d.state == .off, d.note == nil, d.armed], [true, true, true])
        check("and said why", d.sentence, "VPN Sync connects away from Wi-Fi you trust.")
        f.tunnel.status = .connected; await d.look()
        check("the system connects by itself, and it's shown", [d.state == .connected || d.state == .connecting, d.chosen == tokyo], [true, true])
        f.tunnel.status = .disconnected; await d.look(); _ = f.tunnel.did()
        d.choose(paris); await f.go()
        check("another server while the rules stand: it gets that profile", f.tunnel.did(), ["up 192.0.2.2 rules"])
        f.tunnel.status = .disconnected; await d.look(); _ = f.tunnel.did()
        d.setAway(false); await f.go()
        check("switched off while down: the rules go", [f.tunnel.rules.isEmpty, d.armed, d.state == .off], [true, false, true])
        // a start that the rule ends at once
        f.tunnel.fails = TunnelFailed(why: .other); d.setAway(true); await f.go()
        check("on a trusted Wi-Fi it doesn't stay up", [d.state == .off, d.note == .awayWaiting, d.armed, f.tunnel.rules.count == 3], [true, true, true, true])
        check("said", d.sentence?.hasPrefix("It didn't connect just now."), true)
        f.tunnel.fails = nil; f.tunnel.status = .connected; await d.look()
        check("elsewhere the system connects", [d.state == .connected, d.note == nil], [true, true])
        d.distrust("Home"); await f.go()
        check("none trusted any more", [d.trusted.isEmpty, f.tunnel.rules.count == 2], [true, true])
    }
    do {        // a start that fails while a rule is chosen: the switches and the system say the same
        for (why, away) in [(TunnelFailed.Why.noName, true), (.noName, false), (.other, false)] {
            let f = await Fx.connected(), d = f.d
            if away { d.setAway(true) } else { d.setAtStart(true) }
            await f.go(1); d.disconnect(); await f.go()
            f.tunnel.fails = TunnelFailed(why: why); d.connect(); await f.go()
            check("\(why), away \(away): the rules stay", [d.state == .off, d.armed, f.tunnel.ruled], [true, true, true])
            check("said", d.sentence?.hasPrefix("It didn't connect just now."), true)
            check("of trusted Wi-Fi only when it's about that", d.sentence?.contains("Wi-Fi you trust"), away)
            f.tunnel.fails = nil; f.tunnel.status = .connected; await d.look()
            check("the system connects, and it's shown", [d.state == .connected, d.note == nil, d.leftOver == nil], [true, true, true])
        }
        let f = await Fx.connected(), d = f.d
        d.setAtStart(true); await f.go(1); d.disconnect(); await f.go()
        f.tunnel.fails = TunnelFailed(why: .profile(.other)); d.connect(); await f.go()
        check("a profile that can't be used: no rules", [d.armed, f.tunnel.ruled, d.note == .cantUse], [false, false, true])
    }
    do {        // up, but the system didn't take the rules
        let f = await Fx.connected(), d = f.d
        f.tunnel.rulesFail = true; d.setAtStart(true); await f.go(1)
        check("it stays up, and that is said", [d.state == .connected, d.note == .rulesNotSaved, d.armed, d.sentence?.contains("by itself couldn't be saved") == true], [true, true, false, true])
        f.tunnel.rulesFail = false; d.disconnect(); await f.go(); d.connect(); await f.go(1)
        check("connected again, they are saved", [d.state == .connected, d.note == nil, d.armed], [true, true, true])
    }
    do {        // switched on for the first time on a trusted Wi-Fi
        let f = Fx(), d = f.d
        try? await d.setUp(f.servers.access, server: "Tokyo", device: "pixel")
        f.tunnel.fails = TunnelFailed(why: .other); d.setAway(true); await f.go()
        check("waits", d.note, .awayWaiting)
        f.tunnel.fails = nil; f.tunnel.status = .connected; await d.look()
        check("and what the system then connects is known", [d.on, d.leftOver == nil, d.chosen == tokyo], [true, true, true])
    }
    do {        // only a rule changes: the server isn't asked again, and the time goes on
        let m = MadeUp(), e = TunnelEngine(system: m, pause: { [unowned m] _ in m.step() }), s = MadeUpServers()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let d = ThisDevice(tunnel: e, prefs: MemoryPrefs(), secrets: MemorySecrets(), phone: false, now: { clock })
        try? await d.setUp(s.access, server: "Tokyo", device: "pixel")
        d.setAway(true); await d.settled()
        m.answered = clock; await d.look(); clock += 50; await d.look()
        check("connected", [d.state == .connected, d.connectedFor() == 50], [true, true])
        _ = m.did(); d.trust("Home"); await d.settled(); await d.look()
        check("a Wi-Fi trusted: only the rules go to the system", [m.did() == ["save rules"], m.kept?.onDemand.count == 3], [true, true])
        check("connected as before", [d.state == .connected, d.connectedFor() == 50], [true, true])
        d.setBlock(true); await d.settled()
        check("the block is another start", m.did().contains("start"), true)
    }
    do {        // a phone: mobile data only
        let f = await Fx.connected("Tokyo", phone: true), d = f.d
        d.setAway(true); d.setMobileOnly(true); await f.go()
        check("Wi-Fi is left alone", d.rules, [LinkRule(connect: true, network: .cellular), LinkRule(connect: false, network: .wifi)])
        f.tunnel.status = .disconnected; await d.look()
        check("said", d.sentence, "VPN Sync connects on mobile data.")
        check("a Mac has none", LinkRule.mode(atStart: false, away: true, mobileOnly: true, phone: false), .away)
    }
}

@MainActor func changesOnTheServer() async {
    func rekey(_ f: Fx, _ s: String = "Tokyo", _ name: String = "pixel", then r: KeysChange = .done) async {
        await f.d.around(f.servers.access, server: s, devices: [name], removes: false) {
            f.servers.log.append("new keys, VPN \(f.tunnel.isUp ? "on" : "off")")
            if r != .notDone { f.servers.keys[s]![name]! += 1 }
            return r
        }
        await f.go(1)
    }
    func remove(_ f: Fx, _ s: String, _ names: [String], then r: KeysChange = .done) async {
        await f.d.around(f.servers.access, server: s, devices: names, removes: true) {
            f.servers.log.append("removed, VPN \(f.tunnel.isUp ? "on" : "off")")
            if r != .notDone { for n in names { f.servers.keys[s]![n] = nil } }
            return r
        }
        await f.go(1)
    }
    do {
        let f = await Fx.connected()
        await rekey(f)
        check("off, new keys, fetched", f.servers.log, ["new keys, VPN off", "fetched Tokyo/pixel"])
        check("off, then on again", f.tunnel.did(), ["down", "up 192.0.2.1"])
        check("on again, with them", [true, f.tunnel.profile!.contains("#2"), f.d.state == .connected, f.d.problem == nil], [true, true, true, true])
        await rekey(f, then: .notDone)
        check("refused: on as before", [f.tunnel.profile!.contains("#2"), f.d.state == .connected], [true, true])
        _ = f.tunnel.did(); f.servers.log = []
        await rekey(f, "Tokyo", "tv")
        check("another's keys are nothing to this one", [f.servers.log == ["new keys, VPN on"], f.tunnel.did().isEmpty], [true, true])
        await rekey(f, "Tokyo", "pixel", then: .unsure)
        check("an answer that was lost: what the server has counts", f.tunnel.profile!.contains("#3"), true)
    }
    do {
        let f = await Fx.connected("Paris")
        await rekey(f)
        check("through Paris, which stays", [f.servers.log == ["new keys, VPN on", "fetched Tokyo/pixel"], f.tunnel.did().isEmpty, f.kept[0]!.contains("#2")], [true, true, true])
    }
    do {
        let f = await Fx.connected()
        await remove(f, "Tokyo", ["tv", "pixel"])
        check("off first", f.servers.log.first, "removed, VPN off")
        check("off", [f.d.state == .off, f.d.note == nil, f.d.problem == nil], [true, true, true])
        check("forgotten", [f.kept[0] == nil, f.d.entry("Tokyo") == nil], [true, true])
        check("Paris is next, not on", [f.d.chosen == paris, f.prefs.all["this.on"] as? Bool == false], [true, true])
    }
    do {
        let f = await Fx.connected()
        await remove(f, "Tokyo", ["pixel"], then: .notDone)
        check("a removal that was refused", [f.d.state == .connected, f.d.entry("Tokyo") == tokyo, f.d.problem == nil], [true, true, true])
        check("its profile isn't fetched again", f.servers.log, ["removed, VPN off"])
    }
    do {
        let f = await Fx.connected()
        f.servers.fails = LinkProblem(text: "no answer")
        await rekey(f)
        check("new keys, no new profile: off, not on with dead keys", [f.d.state == .off, f.tunnel.isUp, f.prefs.all["this.on"] as? Bool == false], [true, false, true])
        check("says why", f.d.problem, "The keys were replaced, but the new profile didn't get here. no answer")
        f.d.connect(); check("said once", f.d.problem, nil); await f.go(); f.d.disconnect(); await f.go()
        f.servers.fails = nil
        check("got", await f.d.getAgain(f.servers.access, server: "Tokyo"), true)
        await f.go()
        check("and stays off", [f.d.problem == nil, f.d.state == .off], [true, true])
    }
    do {        // Get Its Profile Again
        let f = await Fx.connected()
        f.servers.keys["Tokyo"]!["pixel"] = 5
        f.tunnel.answers = false; await f.go(200); check("no answer", f.d.state, .noAnswer)
        f.tunnel.answers = true; _ = f.tunnel.did()
        check("got", await f.d.getAgain(f.servers.access, server: "Tokyo"), true); await f.go(1)
        check("disconnected for the fetching", f.tunnel.did(), ["down", "up 192.0.2.1"])
        check("connected with it", [f.d.state == .connected, f.tunnel.profile!.contains("#5")], [true, true])
        f.servers.fails = LinkProblem(text: "no answer")
        check("not to be had", await f.d.getAgain(f.servers.access, server: "Tokyo"), false); await f.go(1)
        check("on as it was, and why", [f.tunnel.profile!.contains("#5"), f.d.state == .connected, f.d.problem == "no answer"], [true, true, true])
        check("one it doesn't have", await f.d.getAgain(f.servers.access, server: "Berlin"), false)
    }
    do {        // the block
        let f = await Fx.connected("Tokyo", block: true), s = f.servers.access
        check("lifting it is said before", [f.d.blockLifts(s, server: "Tokyo") != nil, f.d.blockLifts(s, server: "Paris") == nil], [true, true])
        check("got", await f.d.getAgain(s, server: "Tokyo"), true); await f.go(1)
        check("on again with it", [f.d.state == .connected, f.tunnel.blocked, f.d.problem == nil], [true, true, true])
        f.servers.fails = LinkProblem(text: "no answer")
        await rekey(f)
        check("new keys that don't get here: the old one stays up for the block's sake", [f.tunnel.blocked, f.tunnel.isUp], [true, true])
        check("says why", f.d.problem?.hasPrefix("The keys were replaced"), true)
        f.servers.fails = nil; _ = await f.d.getAgain(s, server: "Tokyo"); await f.go(1)
        f.servers.fails = LinkProblem(text: "no answer"); f.tunnel.fails = TunnelFailed(why: .other)
        await rekey(f)
        check("a block that couldn't be put back is said", f.d.problem?.hasSuffix("The block couldn't be put back: until you connect, this computer can use the internet outside the VPN."), true)
    }
    do {
        let f = await Fx.connected("Tokyo", block: true, phone: true), s = f.servers.access
        check("removing this device: it stays, said before", [f.d.blockStays(s, server: "Tokyo", devices: ["pixel"])?.contains("this iPhone") == true, f.d.blockStays(s, server: "Tokyo", devices: ["tv"]) == nil], [true, true])
        await remove(f, "Tokyo", ["pixel"])
        check("forgotten, not lifted", [f.d.entry("Tokyo") == nil, f.tunnel.did().isEmpty, f.tunnel.blocked, f.d.state == .off], [true, true, true, true])
        check("what is left is shown", f.d.leftOver, true)
        let again = f.again(); await again.start()
        check("also after a new start", again.leftOver, true)
        f.d.disconnectLeftOver(); await f.go()
        check("Disconnect ends it", [f.tunnel.isUp, f.d.leftOver == nil], [false, true])
    }
    do {
        let f = await Fx.connected("Tokyo", block: true)
        f.d.forget("Tokyo"); await f.go()
        check("forgetting a server keeps the block", [f.tunnel.did().isEmpty, f.tunnel.blocked, f.d.entry("Tokyo") == nil], [true, true, true])
    }
    do {        // two servers in a row
        let f = await Fx.connected("Paris", relayed: true)
        await rekey(f)
        check("in through Tokyo: off for Tokyo's keys too", f.servers.log.first, "new keys, VPN off")
    }
    do {        // pressed meanwhile
        let f = await Fx.connected()
        await f.d.around(f.servers.access, server: "Tokyo", devices: ["pixel"], removes: false) { f.d.disconnect(); return .done }
        await f.go()
        check("Disconnect holds", [f.d.state == .off, f.tunnel.isUp], [true, false])
        f.d.connect(); await f.go(1)
        await f.d.around(f.servers.access, server: "Tokyo", devices: ["pixel"], removes: false) { f.d.choose(paris); return .done }
        await f.go(1)
        check("another server holds", [f.tunnel.profile!.contains("Paris/pixel"), f.d.state == .connected], [true, true])
    }
}

@MainActor func theEnd() async {
    do {
        let f = await Fx.connected("Tokyo")
        f.d.setAtStart(true); await f.go()
        f.tunnel.forgetFails = true; f.d.stopUsing(); await f.go()
        check("nothing is removed when the system's part stays", [f.d.profiles.count == 2, f.d.problem == "Nothing was removed.", f.kept[0] != nil], [true, true, true])
        f.tunnel.forgetFails = false; _ = f.tunnel.did()
        f.d.stopUsing(); await f.go()
        check("Stop Using: down and out of the system first", f.tunnel.did(), ["down", "forget"])
        check("everything goes", [f.d.profiles.isEmpty, f.secrets.all.isEmpty, f.d.state == .off, f.d.atStart, f.d.armed, f.d.chosen == nil], [true, true, true, false, false, true])
        let again = f.again(); await again.start()
        check("also after a new start", again.profiles.isEmpty, true)
    }
    do {
        let f = await Fx.connected()
        f.d.setAtStart(true); await f.go(); _ = f.tunnel.did()
        f.d.forget("Tokyo"); await f.go()
        check("forgetting the one in use disconnects", [f.tunnel.did() == ["down", "forget profile"], f.d.profiles == [paris], f.d.atStart], [true, true, true])
        f.d.forget("Paris"); await f.go()
        check("with the last profile, its choices and the system's entry go", [f.tunnel.did() == ["forget"], f.d.atStart, f.d.profiles.isEmpty], [true, false, true])
    }
    do {
        let f = await Fx.connected()
        f.servers.hosts["Osaka"] = "192.0.2.1"; f.servers.hosts["Tokyo"] = nil
        f.d.renamed("Tokyo", "Osaka"); await f.go(1)
        check("a server's new name takes its profile along", [f.d.entry("Osaka") == LinkEntry("Osaka", "pixel"), f.d.chosen == LinkEntry("Osaka", "pixel"), f.secrets.all["this.Osaka"] != nil, f.secrets.all["this.Tokyo"] == nil], [true, true, true, true])
        check("and stays up", [f.d.state == .connected, f.tunnel.did().isEmpty], [true, true])
        let again = f.again(); await again.start()
        check("also after a new start", [again.state == .connected, again.chosen == LinkEntry("Osaka", "pixel")], [true, true])
    }
}

/// Whose tunnel it is, when something comes in between.
@MainActor func whoseItIs() async {
    let osaka = LinkEntry("Osaka", "pixel")
    do {        // a new name while it comes up
        let f = await Fx.connected(); f.d.disconnect(); await f.go()
        f.tunnel.meanwhile = { f.servers.hosts["Osaka"] = "192.0.2.1"; f.d.renamed("Tokyo", "Osaka") }
        f.d.connect(); await f.go(1)
        check("up under the new name", [f.d.state == .connected, f.d.chosen == osaka, f.d.wanted == osaka], [true, true, true])
        let again = f.again(); await again.start()
        check("also when the app is opened again", [again.state == .connected, again.leftOver == nil, again.chosen == osaka], [true, true, true])
    }
    do {        // the app ends before it's up: the new name is there all the same
        let f = await Fx.connected(); f.d.disconnect(); await f.go()
        let left = MemoryPrefs(), kept = MemorySecrets()
        f.tunnel.meanwhile = { f.d.renamed("Tokyo", "Osaka"); left.all = f.prefs.all; kept.all = f.secrets.all }
        f.d.connect(); await f.go(1)
        let again = ThisDevice(tunnel: f.tunnel, prefs: left, secrets: kept, phone: false, now: { f.tunnel.clock })
        await again.start()
        check("ended in the middle, the new name stays", [again.entry("Osaka") == osaka, again.entry("Tokyo") == nil, again.leftOver == nil, again.state == .connected, kept.all["this.Osaka"] != nil], [true, true, true, true, true])
    }
    do {        // a new name, and then that server is removed, while it comes up
        let f = await Fx.connected(); f.d.disconnect(); await f.go()
        f.tunnel.meanwhile = { f.d.renamed("Tokyo", "Osaka"); f.d.forget("Osaka") }
        f.d.connect(); await f.go(1)
        check("removed under its new name", [f.d.profiles == [paris], f.secrets.all.count == 1, f.tunnel.isUp, f.tunnel.profile == nil], [true, true, false, true])
    }
    do {        // and when it then doesn't come up
        let f = await Fx.connected(); f.d.disconnect(); await f.go()
        f.tunnel.fails = TunnelFailed(why: .other)
        f.tunnel.meanwhile = { f.d.renamed("Tokyo", "Osaka") }
        f.d.connect(); await f.go(1)
        check("off, not coming up for ever", [f.d.state == .off, f.d.note == .failed, f.d.chosen == osaka], [true, true, true])
    }
    do {        // the app is ended while it comes up
        let f = Fx(), d = f.d
        try? await d.setUp(f.servers.access, server: "Tokyo", device: "pixel"); try? await d.setUp(f.servers.access, server: "Paris", device: "pixel")
        d.setAtStart(true); d.choose(paris)
        let left = MemoryPrefs()
        f.tunnel.meanwhile = { left.all = f.prefs.all }
        d.connect(); await f.go(1)
        f.tunnel.rules = []             // (these come last: it was ended before)
        let again = ThisDevice(tunnel: f.tunnel, prefs: left, secrets: f.secrets, phone: false, now: { f.tunnel.clock })
        await again.start(); await again.settled(); await again.look()
        check("opened again, it's known whose it is", [again.state == .connected, again.leftOver == nil, again.chosen == paris], [true, true, true])
        check("and the rules get there", [f.tunnel.ruled, again.armed], [true, true])
    }
    do {        // ended after the rules went off and before anything came up
        func at(_ then: @escaping (Fx) -> Void) async -> (Fx, ThisDevice) {
            let f = await Fx.connected(); f.d.setAtStart(true); await f.go(1)
            let left = MemoryPrefs(), kept = MemorySecrets()
            f.tunnel.meanwhile = { then(f); left.all = f.prefs.all; kept.all = f.secrets.all }
            f.d.setBlock(true); await f.go(1)
            f.tunnel.rules = []; f.tunnel.status = .disconnected; f.tunnel.blocked = false
            let again = ThisDevice(tunnel: f.tunnel, prefs: left, secrets: kept, phone: false, now: { f.tunnel.clock })
            await again.start(); f.tunnel.clock += 1; await again.look()
            return (f, again)
        }
        let (f, again) = await at { _ in }
        check("it was to connect by itself: opened again, it does", [again.state == .connected, again.armed, f.tunnel.ruled], [true, true, true])
        for (what, then) in [("Disconnect", { (f: Fx) in f.d.disconnect() }), ("Stop Using", { $0.d.stopUsing() })] {
            let (f, again) = await at(then)
            check("not after \(what)", [again.state == .off, f.tunnel.isUp, f.tunnel.ruled], [true, false, false])
        }
        let g = await Fx.connected(); g.d.setAtStart(true); await g.go(1)
        g.tunnel.rules = []; g.tunnel.status = .disconnected          // (in Settings, also Connect On Demand)
        let later = g.again(); await later.start()
        check("nor when it was turned off in Settings", [later.state == .off, g.tunnel.isUp], [true, false])
    }
    do {        // another server that isn't found: what was up is still what it was
        let f = await Fx.connected()
        f.tunnel.fails = TunnelFailed(why: .noName, kept: true); f.d.choose(paris); await f.go(1)
        let again = f.again(); await again.start()
        check("the one before", [again.state == .connected, again.chosen == tokyo], [true, true])
    }
}

/// With the engine itself, against the made-up system of test_tunnel.swift.
@MainActor func withTheEngine() async {
    let m = MadeUp(), e = TunnelEngine(system: m, pause: { [unowned m] _ in m.step() })
    let servers = MadeUpServers()
    let d = ThisDevice(tunnel: e, prefs: MemoryPrefs(), secrets: MemorySecrets(), phone: false)
    try? await d.setUp(servers.access, server: "Tokyo", device: "pixel")
    d.setAtStart(true); d.connect(); await d.settled()
    check("the engine's order", m.did(), ["save", "hand over", "save", "start", "save rules"])
    d.disconnect(); await d.settled()
    check("rules off, then down", m.did(), ["save", "stop"])
    d.stopUsing(); await d.settled()
    check("gone", [m.kept == nil, m.profile == nil], [true, true])
}

/// Set up on Tokyo and Paris, with the engine and a system whose settings can fail to be written.
@MainActor func whatTheSystemKeeps() async {
    func made(phone: Bool = false) async -> (MadeUp, ThisDevice, MadeUpServers, MemoryPrefs, MemorySecrets) {
        let m = MadeUp(), e = TunnelEngine(system: m, pause: { [unowned m] _ in m.step() }), s = MadeUpServers(), p = MemoryPrefs(), k = MemorySecrets()
        let d = ThisDevice(tunnel: e, prefs: p, secrets: k, phone: phone)
        try? await d.setUp(s.access, server: "Tokyo", device: "pixel"); try? await d.setUp(s.access, server: "Paris", device: "pixel")
        return (m, d, s, p, k)
    }
    do {        // the rules can't be taken off while nothing is up
        let (m, d, _, _, _) = await made()
        d.setAway(true); await d.settled()
        m.status = .disconnected; await d.look()
        m.saveFails = NSError(domain: "x", code: 1); d.setAway(false); await d.settled()
        check("rules that stay aren't taken for gone", [m.kept?.onDemand.isEmpty == false, d.armed, d.note == .stillUp, d.state == .off], [true, true, true, true])
        await d.look(); check("still said", d.note, .stillUp)
        m.saveFails = nil; d.setAway(true); await d.settled(); d.setAway(false); await d.settled()
        check("the next time they go", [m.kept?.onDemand.isEmpty == true, d.armed, d.note == nil], [true, false, true])
    }
    do {        // Disconnect while it starts
        let (m, d, _, _, _) = await made()
        m.byItself = true; d.setAtStart(true); await d.settled(); _ = m.did()
        var then: [String] = []
        m.whileStarting = { d.disconnect(); then = m.did() }
        d.connect(); await d.settled()
        check("Disconnect during a start stops it right away", then, ["save", "hand over", "save", "start", "stop"])
        check("and nothing starts it again", [m.did().contains { $0.contains("start") || $0.contains("rules") }, d.armed, m.status == .disconnected, d.state == .off, d.note == nil], [false, false, true, true, true])
        m.whileStarting = { d.disconnect(); d.connect() }
        d.connect(); await d.settled()
        check("Disconnect, then Connect: it's up", [m.status == .connected, d.note == nil, d.wanted == d.chosen, d.armed], [true, true, true, true])
        d.disconnect(); await d.settled()
        check("rules off before a tunnel that is up is stopped", Array(m.did().suffix(2)), ["save", "stop"])
    }
    for way in ["the settings can't be saved", "the start is refused", "Disconnect before the start"] {        // the Mac: it never got the new profile
        let (m, d, _, p, _) = await made()
        m.partKeeps = true
        d.setAtStart(true); d.choose(tokyo); d.connect(); await d.settled(); d.disconnect(); await d.settled()
        switch way {
        case "the settings can't be saved": m.cantSave = { $0.server == "192.0.2.2" }
        case "the start is refused": m.startThrows = true
        default: m.whenSaved = { if $0.server == "192.0.2.2", $0.onDemand.isEmpty { m.whenSaved = nil; d.disconnect() } }
        }
        d.choose(paris); d.connect(); await d.settled()
        check("\(way): it has the one from before", [m.profile?.contains("Tokyo/pixel") == true, p.all["this.running"] as? String == "Tokyo/pixel"], [true, true])
        check("\(way): no rule connects with that", [m.kept?.onDemand.isEmpty == true, d.armed, d.state == .off, d.note == .waiting], [true, false, true, false])
        m.cantSave = { _ in false }; m.startThrows = false; m.whenSaved = nil
        d.forget("Tokyo"); await d.settled()
        check("\(way): forgetting that server removes its key", [m.profile == nil, d.problem == nil], [true, true])
    }
    do {        // the iPhone: it's in the keychain before the start
        let (m, d, _, p, _) = await made(phone: true)
        d.setAtStart(true); d.choose(tokyo); d.connect(); await d.settled(); d.disconnect(); await d.settled()
        m.startThrows = true; d.choose(paris); d.connect(); await d.settled()
        check("the iPhone has the new one, and the rules", [m.profile?.contains("Paris/pixel") == true, p.all["this.running"] as? String == "Paris/pixel", d.armed, d.note == .waiting], [true, true, true, true])
    }
    do {        // Disconnect while a tunnel that doesn't answer is asked to go on with another server
        let (m, d, _, _, _) = await made()
        d.setBlock(true); d.choose(tokyo); d.connect(); await d.settled(); _ = m.did()
        m.answers = nil; m.whenAsked = { d.disconnect() }
        d.choose(paris); await d.settled()
        check("Disconnect while it's asked: it isn't started again", m.did(), ["go on", "stop"])
        check("off", [d.state == .off, d.note == nil, m.status == .disconnected], [true, true, true])
        d.connect(); await d.settled()
        check("Connect works after it", m.status == .connected, true)
        m.whenAsked = { d.disconnect(); d.connect() }; d.choose(tokyo); await d.settled()
        check("Disconnect, then Connect", [m.status == .connected, d.wanted == tokyo], [true, true])
    }
    for asked in [true, false] {        // the Mac's installer never answers
        let m = MadeUp(), e = TunnelEngine(system: m, patience: 0.2, pause: { [unowned m] _ in m.step() })
        let d = ThisDevice(tunnel: e, prefs: MemoryPrefs(), secrets: MemorySecrets(), phone: false)
        try? await d.setUp(MadeUpServers().access, server: "Tokyo", device: "pixel")
        m.kept = TunnelSetup(); m.status = .disconnected; m.installed = false; m.silent = (asked, true)
        d.connect()
        for _ in 0..<40 where !d.atRest { try? await Task.sleep(nanoseconds: 50_000_000) }
        check("an installer that never answers doesn't hold the card up", [d.atRest, d.state == .off, d.note == .failed], [true, true, true])
        guard d.atRest else { continue }
        m.silent = (false, false); d.connect(); await d.settled()
        check("the next time it does", [m.status == .connected, d.note == nil], [true, true])
    }
    do {        // one of two servers forgotten: the system's copy of its profile goes too
        for phone in [false, true] {
            let (m, d, _, p, k) = await made(phone: phone)
            m.partKeeps = !phone
            d.choose(tokyo); d.connect(); await d.settled(); _ = m.did()
            d.forget("Paris"); await d.settled()
            check("the other one's is nothing to it", [m.did().isEmpty, m.profile?.contains("Tokyo/pixel") == true], [true, true])
            try? await d.setUp(MadeUpServers().access, server: "Paris", device: "pixel")
            d.forget("Tokyo"); await d.settled()
            check("not in the system any more", [m.profile == nil, m.kept != nil, d.problem == nil, d.state == .off, d.profiles == [paris]], [true, true, true, true, true])
            d.connect(); await d.settled()
            check("and the other one connects", [m.profile?.contains("Paris/pixel") == true, m.status == .connected], [true, true])
            // the system doesn't let go of it
            try? await d.setUp(MadeUpServers().access, server: "Tokyo", device: "pixel")
            m.forgetFails = true; d.forget("Paris"); await d.settled()
            check("that is said", d.problem, "The profile the system keeps couldn't be removed. VPN Sync tries again the next time you open it.")
            let e = TunnelEngine(system: m, pause: { [unowned m] _ in m.step() })
            var again = ThisDevice(tunnel: e, prefs: p, secrets: k, phone: phone)
            await again.start()
            check("opened again, still not", [m.profile != nil, again.problem != nil], [true, true])
            m.forgetFails = false
            again = ThisDevice(tunnel: e, prefs: p, secrets: k, phone: phone)
            await again.start()
            check("then it is", [m.profile == nil, m.kept != nil, again.problem == nil], [true, true, true])
            _ = m.did(); again = ThisDevice(tunnel: e, prefs: p, secrets: k, phone: phone); await again.start()
            check("once", m.did(), [])
        }
    }
    do {        // the last one, and Stop Using
        for phone in [false, true] {
            let (m, d, _, _, k) = await made(phone: phone)
            m.partKeeps = !phone
            d.setBlock(true); d.connect(); await d.settled()
            m.forgetFails = true; d.stopUsing(); await d.settled()
            check("Stop Using, but the key stays: so does everything", [m.kept != nil, m.profile != nil, d.profiles.count == 2, k.all.count == 2, d.state == .off], [true, true, true, true, true])
            check("said", d.problem, phone ? "Nothing was removed." : "Nothing was removed. Check that VPN Sync is allowed in System Settings, then try again.")
            m.forgetFails = false; d.stopUsing(); await d.settled()
            check("then everything goes", [m.kept == nil, m.profile == nil, d.profiles.isEmpty, d.problem == nil], [true, true, true, true])
        }
        let (m, d, _, _, _) = await made()
        d.connect(); await d.settled(); m.forgetFails = true
        d.forget("Tokyo"); d.forget("Paris"); await d.settled()
        check("the last server: its place in the settings stays, since only that says what the key is kept under", [m.kept != nil, d.problem != nil], [true, true])
    }
    do {        // nor after a profile that can't be used
        let (m, d, _, _, k) = await made()
        d.setAway(true); await d.settled()
        m.status = .disconnected; await d.look()
        k.all["this.Tokyo"] = nil; m.cantSave = { $0.onDemand.isEmpty }
        d.connect(); await d.settled()
        check("given up, but the rules are still there", [d.armed, d.note == .stillUp, d.state == .off], [true, true, true])
    }
}

/// The rules of this device are those of the profile the server makes for another one (server/lib/subauto.py):
/// tests/test_tunnel.sh passes what that says, for every mode, to this.
@MainActor func rulesAsTheServerMakesThem() {
    struct Said: Decodable { let kind, mode: String; let wifi: [String]; let rules: [[String: Value]] }
    enum Value: Decodable, Equatable {
        case one(String), many([String])
        init(from d: Decoder) throws { let c = try d.singleValueContainer(); if let s = try? c.decode(String.self) { self = .one(s) } else { self = .many(try c.decode([String].self)) } }
    }
    func written(_ r: LinkRule) -> [String: Value] {
        var d: [String: Value] = ["Action": .one(r.connect ? "Connect" : "Disconnect")]
        if let n = r.network { d["InterfaceTypeMatch"] = .one(n.rawValue) }
        if !r.wifi.isEmpty { d["SSIDMatch"] = .many(r.wifi) }
        return d
    }
    guard let json = ProcessInfo.processInfo.environment["VPNSYNC_RULES"], let said = try? JSONDecoder().decode([Said].self, from: Data(json.utf8)) else {
        check("the server's rules were handed to the test", false, true); return
    }
    var seen = Set<String>()
    for s in said {
        guard let mode = AutoConnect.Mode(rawValue: s.mode) else { check("a mode the apps don't have: \(s.mode)", false, true); continue }
        seen.insert("\(s.kind) \(s.mode)")
        check("\(s.kind), \(s.mode), \(s.wifi)", LinkRule.rules(mode, wifi: s.wifi, phone: s.kind == "iphone").map(written), s.rules)
    }
    for (kind, device) in [("iphone", DeviceKind.iphone), ("mac", .mac)] {
        check("every mode a \(kind) is offered was compared", AutoConnect.modes(device).filter { !seen.contains("\(kind) \($0.rawValue)") }, [])
    }
    // as the system takes them
    let away = LinkRule.rules(.away, wifi: ["Home"], phone: false).map(\.system)
    check("for the system", away.map { $0 is NEOnDemandRuleDisconnect }, [true, false, false])
    check("by network", away.map(\.interfaceTypeMatch), [.wiFi, .wiFi, .ethernet])
    check("by name", away.map { $0.ssidMatch ?? [] }, [["Home"], [], []])
    check("always", LinkRule.rules(.always, wifi: [], phone: false).map(\.system).map(\.interfaceTypeMatch), [.any])
}

@MainActor func thisDevice() async {
    await settingUp()
    await connecting()
    await choices()
    await changesOnTheServer()
    await theEnd()
    await whoseItIs()
    await withTheEngine()
    await whatTheSystemKeeps()
    rulesAsTheServerMakesThem()
}
