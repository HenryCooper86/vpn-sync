// Tests for shared/ that need no app:  tests/test_shared.sh
import Foundation
import CryptoKit

var failed = 0
func check<T: Equatable>(_ what: String, _ a: T, _ b: T) { if a == b { print("ok   \(what)") } else { print("FAIL \(what): got \(a), expected \(b)"); failed += 1 } }

/// check for a list of values of several types: compared as their texts (an optional as its value, or nil)
func mixed(_ what: String, _ a: [Any?], _ b: [Any?]) {
    func text(_ x: Any) -> String { let m = Mirror(reflecting: x); return m.displayStyle == .optional ? (m.children.first.map { text($0.value) } ?? "nil") : "\(x)" }
    check(what, a.map(text), b.map(text))
}

@main struct Tests {
    static func main() {
        serverHome()
        serverSites()
        serverDisguise()
        twoServers()
        // the server's report, with a last day
        let text = "USAGEAT\t1764500000\t2026-11-30\nUSAGE\ttv\t1\t2\t3\t4\nLIMIT\ttv\t10\t0\tpause\nPAUSED\tguest\texpired\t2026-11-30\nEXPIRY\tguest\t2026-11-29\nEXPIRY\ttv\t2026-12-31\nSOMETHING\tnew\n"
        let u = UsageState.parse(text)!
        check("expiry is read", u.expiry, ["guest": "2026-11-29", "tv": "2026-12-31"])
        check("a device without one", u.expiryNote("pc") == nil, true)
        check("expired is marked", u.expiryNote("guest")!.soon, true)
        check("far away isn't soon", u.expiryNote("tv")!.soon, false)
        var v = u
        v.expiry["tv"] = "2026-11-30"; check("the last day itself", v.expiryNote("tv")!.text, "last day today")
        v.expiry["tv"] = "2026-12-03"; check("3 days is soon", v.expiryNote("tv")!.soon, true)
        v.expiry["tv"] = "2026-12-04"; check("4 isn't", v.expiryNote("tv")!.soon, false)
        v.expiry["tv"] = "soon"; check("a broken date is no date", v.expiryNote("tv") == nil, true)
        check("an older server's report", UsageState.parse("USAGEAT\t1\t2026-11-30\n")!.expiry.isEmpty, true)

        // idle auto-stop: only continuous observation counts
        do {
            var c = IdleClock()
            let t0 = Date(timeIntervalSince1970: 1_800_000_000)
            func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
            func ask(_ m: Double, use: Double? = nil, live: Double = -1, snap: Double? = nil) -> Bool {
                c.shouldStop("s", now: at(m), lastUse: use.map(at), liveSince: at(live), lastSnapshot: at(snap ?? m), hours: 2)
            }
            func every5(_ from: Double, _ to: Double, _ f: (Double) -> Bool) -> Bool { stride(from: from, through: to, by: 5).contains { f($0) } }
            check("the first look never stops", ask(0), false)
            check("idle, not long enough", every5(5, 100) { ask($0) }, false)
            check("2 hours of watching and no use", every5(105, 125) { ask($0) }, true)
            check("then the clock starts over", ask(130), false)
            check("a sleep longer than 10 minutes restarts it", ask(130 + 8 * 60, snap: 130 + 8 * 60 - 1), false)
            check("it didn't stop right after the sleep", ask(130 + 8 * 60 + 5), false)
            var d = IdleClock()
            func ask2(_ m: Double, use: Double?, live: Double = -1) -> Bool {
                d.shouldStop("s", now: at(m), lastUse: use.map(at), liveSince: at(live), lastSnapshot: at(m), hours: 1)
            }
            _ = ask2(0, use: nil)
            check("use restarts the idle time", stride(from: 5.0, through: 70, by: 5).contains { ask2($0, use: $0 >= 55 ? 55 : nil) }, false)
            check("an hour after that use", stride(from: 75.0, through: 130, by: 5).contains { ask2($0, use: 55) }, true)
            var e = IdleClock()
            _ = e.shouldStop("s", now: at(0), lastUse: nil, liveSince: at(-1), lastSnapshot: at(0), hours: 1)
            check("a link that came back in between isn't continuous", e.shouldStop("s", now: at(70), lastUse: nil, liveSince: at(65), lastSnapshot: at(70), hours: 1), false)
            _ = e.shouldStop("s", now: at(75), lastUse: nil, liveSince: at(65), lastSnapshot: at(75), hours: 1)
            e.lost("s")
            check("a lost link forgets", e.shouldStop("s", now: at(140), lastUse: nil, liveSince: at(65), lastSnapshot: at(140), hours: 1), false)
        }
        check("an overage pause is not 'by you'", PauseInfo(reason: "overage", since: "2026-12-01").label != PauseInfo(reason: "manual", since: "2026-12-01").label, true)

        // days, also where a clock change skips midnight, and with another calendar set
        check("days between", ServerDay.days(from: "2026-11-30", to: "2026-12-31"), 31)
        check("backwards", ServerDay.days(from: "2026-12-01", to: "2026-11-30"), -1)
        check("round trip", ServerDay.string(ServerDay.date("2026-09-06")!), "2026-09-06")
        check("not a day", ServerDay.date("2026-9-6") == nil, true)

        // events
        func kinds(_ a: UsageState, _ b: UsageState) -> [String] { UsageEvent.changes(from: a, to: b).map { "\($0.device) \($0.text)" } }
        var a = UsageState(); a.day = "2026-11-30"; var b = a
        b.expiry["tv"] = "2026-12-31"
        check("a last day was set", kinds(a, b).count, 1); check("and removed", kinds(b, a), ["tv has no last day now"])
        var c = b; c.expiry["tv"] = "2026-11-29"; c.paused["tv"] = PauseInfo(reason: "expired", since: "2026-11-30")
        check("it expired", kinds(b, c).contains("tv expired and was paused"), true)
        check("and came back", kinds(c, b).contains("tv has internet again"), true)
        var d = b; d.paused["tv"] = PauseInfo(reason: "daily", since: "2026-11-30")
        var e = d; e.expiry["tv"] = "2026-11-29"; e.paused["tv"] = PauseInfo(reason: "expired", since: "2026-11-30")
        check("from a limit to expired", kinds(d, e).contains("tv expired and was paused"), true)

        // sizes
        check("1.5 GB", LimitSize.bytes("1.5", .gb), 1_610_612_736); check("a comma", LimitSize.bytes("0,5", .gb), 536_870_912)
        for bad in ["", "0", "-1", "x", "9999999999", "1e30", "nan", "inf", "0.0000000001"] { check("not a size: \(bad)", LimitSize.bytes(bad, .gb) == nil, true) }
        for (b, t, un) in [(Int64(1_610_612_736), "1.5", LimitSize.Unit.gb), (107_374_182_400, "100", .gb), (524_288_000, "500", .mb), (1_127_428_915, "1.05", .gb)] {
            check("split \(b)", LimitSize.split(b).text, t); check("unit \(b)", LimitSize.split(b).unit, un)
        }
        liveState()
        sameAsTheCommand()
        deviceKinds()
        utf8Pieces()
        report()
        coverSites()
        toolReports()
        subscriptions()
        rules()
        cloudPlan()
        hetzner()
        digitalOcean()
        vultr()
        keyed()
        firewallQuestions()
        exportFile()
        openSSHKeyTests()
        lightsailAndRetryTests()
        probeTests()
        portRangeAndHelpers()
        serverCare()
        signedRelease()
        print(failed == 0 ? "all passed" : "\(failed) failed"); exit(failed == 0 ? 0 : 1)
    }

    // MARK: live view (LiveState, SnapshotParser)

    static let t0 = 1_800_000_000
    /// A snapshot `dt` seconds in, from lines ("WG phone …" with spaces for tabs).
    // Reach Home: what vpn-home says, and what is made of it
    static func serverHome() {
        let text = "HOME\ton\tlinux\traspberry-pi\t192.168.1.0/24\t1800000000\t-\nHOMEWHO\t@Alex\nHOMEWHO\ttv\n"
            + "HOMEDEV\t192.168.1.20\tfiles\tnas\tfamily-files\t10.80.77.10\ton\nHOMEDEV\t192.168.1.31\tprinter\tprinter\t-\t10.80.77.11\ton\n"
            + "HOMEDEV\t192.168.1.40\ttoaster\tcamera\t-\t10.80.77.12\toff\nSOMETHING\tnew\n"
        let h = ServerHome.parse(text)!
        check("home: the HOME line", [h.state.rawValue, h.way?.rawValue ?? "", h.host ?? "", h.network ?? "", h.problem ?? "none"], ["on", "linux", "raspberry-pi", "192.168.1.0/24", "none"])
        check("home: who", h.who, ["@Alex", "tv"])
        check("home: the things", h.things.map(\.domain), ["nas.home", "printer.home", "camera.home"])
        check("home: what it calls itself", h.things.map { $0.called ?? "-" }, ["family-files", "-", "-"])
        check("home: a kind from a newer server is a web page", h.things[2].kind == .web, true)
        check("home: shared", h.shared, 2)
        check("home: what opens", h.things.map { $0.url?.absoluteString ?? "-" }, ["smb://nas.home", "-", "http://camera.home"])
        check("home: a person's devices all count", h.devices(["mac", "phone", "tv", "guest"]) { $0 == "mac" || $0 == "phone" ? "Alex" : nil }, ["mac", "phone", "tv"])
        check("home: a device that isn't there doesn't", h.devices(["guest"]) { _ in nil }, [])
        check("home: who, in words", [h.whoText(1), h.whoText(3)], ["1 device. Everyone else sees nothing of your home.", "3 devices. Everyone else sees nothing of your home."])
        check("home: chosen, but with no device here", h.whoText(0), "Nobody yet: who you chose has no device here.")
        check("home: nobody chosen", ServerHome().whoText(0), "Nobody yet. Choose who can.")
        check("home: no HOME line", ServerHome.parse("HOMEWHO\ttv\n") == nil, true)
        let off = ServerHome.parse("HOME\toff\t-\t-\t-\t0\t-")!
        check("home: off", off.state == .off && off.way == nil && off.host == nil && off.problemText("Tokyo") == nil, true)

        var p = h
        check("home: nothing wrong", p.problemText("Tokyo") == nil, true)
        p.problem = "its rules aren't in the firewall; they're put back within a minute"
        check("home: the rules are missing", p.problemText("Tokyo"), "Its firewall rules are missing; the server puts them back within a minute.")
        p.problem = "the .home names aren't answered now"
        check("home: the names don't work", p.problemText("Tokyo"), "The .home names don't work right now. Tokyo starts them again by itself.")
        p.problem = "something new"; check("home: another problem is said as it is", p.problemText("Tokyo"), "something new")
        p.state = .lost
        check("home: not heard from", p.problemText("Tokyo"), "raspberry-pi hasn't answered for a few minutes. Is it on, and online?")

        check("home: refusals in the app's words", ["vpn-home: home isn't connected now", "home's network isn't known yet", "nas is another one's name", "not a home network: x",
                                                     "this server's system has no WireGuard of its own"].map { ServerHome.refusal($0) != nil }, [true, true, true, true, true])
        check("home: another one's name", ServerHome.refusal("vpn-home: nas is another one's name"), "Something else at home has that name.")
        check("home: anything else", ServerHome.refusal("vpn-home: couldn't look around at home") == nil, true)

        check("home: the command, without the lines around it", ServerHome.code("echo abc | sudo bash\n" + text.replacingOccurrences(of: "SOMETHING\tnew\n", with: "")), "echo abc | sudo bash")
        check("home: a router's settings", ServerHome.code("[Interface]\nAddress = 10.0.0.2/32\n\n[Peer]\nEndpoint = 1.2.3.4:51822\nHOME\twaiting\trouter\t-\t-\t0\t-\n"),
              "[Interface]\nAddress = 10.0.0.2/32\n\n[Peer]\nEndpoint = 1.2.3.4:51822")

        check("home: names as the server takes them", ["Family Files", " NAS.home ", "a__b", "--x--", "Küche 2", String(repeating: "a", count: 40)].map { ServerHome.name($0) ?? "nil" },
              ["family-files", "nas", "a-b", "x", "k-che-2", String(repeating: "a", count: 32)])
        check("home: nothing left of a name", ["", "  ", "---", "家", ".home"].map { ServerHome.name($0) ?? "nil" }, ["nil", "nil", "nil", "nil", "nil"])
    }

    // Choose Sites: what vpn-sub sites says, what's asked of it, and where a site then goes
    static func serverSites() {
        let text = "SITES\tbut\tdevice\nSITE\t@cn\nSITE\tbank.example.com\nSITE\t@nothing\nSITE\tnot a site\n"
            + "SITEGROUP\tcn\tcn baidu.com qq.com\nSITEGROUP\tstreaming\tnetflix.com\nSOMETHING\tnew\n"
        let s = ServerSites.parse(text)!
        check("sites: the choice", [s.mode.rawValue, "\(s.chosen)"], ["but", "true"])
        check("sites: groups and the device's own", s.groups.map(\.rawValue) + s.own, ["cn", "bank.example.com"])
        check("sites: what's in a group", s.known[.cn] ?? [], ["cn", "baidu.com", "qq.com"])
        check("sites: the server's choice", ServerSites.parse("SITES\teverything\tserver\n")?.chosen, false)
        check("sites: no SITES line, or a mode from a newer server", [ServerSites.parse("SITE\t@cn\n") == nil, ServerSites.parse("SITES\tsomehow\tdevice\n") == nil], [true, true])
        check("sites: subscriptions off", [ServerSites.off("vpn-sub: subscriptions are off"), ServerSites.off("vpn-sub: no device named x here")], [true, false])

        check("sites: the command's words", s.words, ["but", "cn", "bank.example.com"])
        check("sites: the server tool's words", s.toolWords, ["but", "@cn", "bank.example.com"])
        var two = s; two.groups = [.social, .cn, .ai]
        check("sites: groups in one order", two.toolWords, ["but", "@cn", "@ai", "@social", "bank.example.com"])
        var all = s; all.mode = .everything
        check("sites: everything has no words after it", [all.words, all.toolWords], [["everything"], ["everything"]])
        check("sites: everything is the same whatever was picked", all.same(as: { var o = all; o.own = []; return o }()), true)
        check("sites: another pick isn't the same", s.same(as: two), false)
        var none = s; none.groups = []; none.own = []
        check("sites: all but nothing isn't a choice", [none.complete, s.complete, all.complete], [false, true, true])

        check("sites: typed or copied", ["https://www.Example.com/a?b=1#c", " example.com. ", "example.com:8443", "http://a.b-c.example.org/", "bücher.de", "例子.中国"].map { ServerSites.site($0) ?? "nil" },
              ["example.com", "example.com", "example.com", "a.b-c.example.org", "xn--bcher-kva.de", "xn--fsqu00a.xn--fiqs8s"])
        check("sites: what isn't a site", ["", "example", "-a.com", "a-.com", "a..com", "1.2.3.4", "a b.com", "a.com;reboot", "@cn", "$(x).com", String(repeating: "a.", count: 61) + "com"].filter { ServerSites.site($0) != nil }, [])

        let went = { (s: ServerSites) in ["baidu.com", "map.baidu.com", "notbaidu.com", "https://bank.example.com/x", "example.com", "netflix.com"].map { s.throughVPN($0) == true ? "vpn" : "direct" } }
        check("sites: all but some", went(s), ["direct", "direct", "vpn", "direct", "vpn", "vpn"])
        var only = s; only.mode = .only
        check("sites: only some", went(only), ["vpn", "vpn", "direct", "vpn", "direct", "direct"])
        check("sites: everything", went(all), ["vpn", "vpn", "vpn", "vpn", "vpn", "vpn"])
        check("sites: nowhere for what isn't a site", [s.throughVPN("") == nil, all.throughVPN("hello") == nil], [true, true])
    }

    // Stronger Disguise: what vpn-addon strong says, and where each device stands
    static func serverDisguise() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), t = 1_800_000_000
        let text = "STRONG\t51831\nDEVICE\tphone\tstronger\t\(t - 9000)\t\(t - 30)\t\(t - 4000)\nDEVICE\tlaptop\tstronger\t\(t - 60)\t0\t\(t - 3600)\n"
            + "DEVICE\ttv\tstandard\t\(t - 400)\t0\t0\nDEVICE\tnew\tstandard\t0\t0\t0\nDEVICE\tshort\tstandard\nSOMETHING\telse\n"
        let s = ServerDisguise.parse(text)!
        check("disguise: the devices", s.devices.map(\.name), ["phone", "laptop", "tv", "new"])
        check("disguise: on the stronger one", [s.stronger, s.devices.count], [2, 4])
        check("disguise: seen on the one it uses", s.devices.map { $0.seen.map { "\(Int(now.timeIntervalSince($0)))" } ?? "-" }, ["30", "-", "400", "-"])
        check("disguise: and on the standard one", s.devices[1].seenStandard, now.addingTimeInterval(-60))
        check("disguise: waiting for its new profile", [s.pending.map(\.name), s.devices.filter(\.waits).map(\.name)], [["laptop"], ["laptop"]])
        check("disguise: nobody uses it", ServerDisguise.parse("STRONG\toff\n")?.devices.count, 0)
        // made with AmneziaWG 2: the third field, which a newer server or one renewed since doesn't have
        let old = ["STRONG\t51831\told\nDEVICE\tphone\tstronger\t0\t\(t)\t\(t)\n", "STRONG\t51831\told\nDEVICE\tphone\tstandard\t0\t0\t0\n", "STRONG\t51831\nDEVICE\tphone\tstronger\t0\t0\t0\n",
                   "STRONG\t51831\t\nDEVICE\tphone\tstronger\t0\t0\t0\n", "STRONG\toff\n"].map { ServerDisguise.parse($0)! }
        check("disguise: made with version 2", old.map(\.old), [true, true, false, false, false])
        check("disguise: worth saying while a device uses it", old.map(\.outdated), [true, false, false, false, false])
        check("disguise: the sample's isn't old, and can be", [DemoData.disguise("Tokyo", stronger: ["alex-iphone"]), DemoData.disguise("Tokyo", stronger: ["alex-iphone"], old: true)].map { ServerDisguise.parse($0.joined(separator: "\n"))!.outdated }, [false, true])
        check("disguise: no STRONG line", ServerDisguise.parse("DEVICE\tphone\tstandard\t0\t0\t0\n") == nil, true)
        check("disguise: no AmneziaWG", [ServerDisguise.missing("vpn-addon: AmneziaWG isn't installed"), ServerDisguise.missing("vpn-addon: which devices?")], [true, false])

        func state(_ stronger: Bool, seen: TimeInterval? = nil, since: TimeInterval? = nil) -> String {
            let d = ServerDisguise.Device(name: "d", stronger: stronger, seen: seen.map { now.addingTimeInterval(-$0) }, since: since.map { now.addingTimeInterval(-$0) })
            switch d.state(now) {
            case .connected: return "connected"
            case .seen: return "seen"
            case .send: return "send"
            case .old: return "old"
            case .never: return "never"
            }
        }
        check("disguise: connected for 3 minutes", [state(true, seen: 0), state(false, seen: 179), state(true, seen: 180), state(false, seen: 90_000)], ["connected", "connected", "seen", "seen"])
        check("disguise: a day to send the profile", [state(true, since: 0), state(true, since: 86_399), state(true, since: 86_400), state(true)], ["send", "send", "old", "send"])
        check("disguise: never there, on the standard one", state(false, since: 100_000), "never")
        check("disguise: in words", [s.devices[0].say(now), s.devices[1].say(now), s.devices[3].say(now)], ["Connected", "Send the new profile to finish", "Not connected yet"])

        check("disguise: a stronger profile", [ServerDisguise.isStronger(profile: "[Interface]\nS1 = 1\nS2 = 2\nS3 = 3\n"), ServerDisguise.isStronger(profile: "[Interface]\nS1 = 1\nS2 = 2\n"),
                                               ServerDisguise.isStronger(profile: "[Interface]\nPrivateKey = abcS3 = \n")], [true, false, false])
    }

    // Two Servers in a Row: what each server says, put together
    static func twoServers() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), t = 1_800_000_000
        let p = TwoServers.parse("TWO\tphone\tFrankfurt\tok\t\(t - 40)\nTWO\tipad\tFrankfurt\tmoved\t0\nTWO\ttv\tOslo\tnonsense\t0\nSECOND\tlaptop\tOregon\t203.0.113.5\t51841\t0\t0\nTWO\tshort\n", server: "Tokyo")
        check("two: parsed", p.ways.map { "\($0.device) \($0.entry) \($0.exit) \($0.state.rawValue)" },
              ["phone Tokyo Frankfurt ok", "ipad Tokyo Frankfurt moved", "tv Tokyo Oslo unknown", "laptop Oregon Tokyo ok"])
        check("two: last seen", p.ways.map { $0.seen.map { Int(now.timeIntervalSince($0)) } ?? -1 }, [40, -1, -1, -1])
        let named = "RELAY\t51841\t203.0.113.7\t51820\tMain\nFIRST\tphone\tMain\nSECOND\ttv\tOld\t203.0.113.1\t51841\t1\t0"
        check("two: servers by their names here", TwoServers.localNames(named, [("Tokyo", ["203.0.113.1"]), ("Frankfurt", ["10.0.0.7", "203.0.113.7"])]),
              "RELAY\t51841\t203.0.113.7\t51820\tFrankfurt\nFIRST\tphone\tFrankfurt\nSECOND\ttv\tTokyo\t203.0.113.1\t51841\t1\t0")
        check("two: a name that's right, and one nobody knows, stay", TwoServers.localNames(named, [("Oslo", ["203.0.113.7"]), ("Main", ["203.0.113.7"])]), named)
        check("two: still in on another", TwoServers.also("REKEYED=phone\nALSO\tphone\tFrankfurt\nALSO\ttv\t\n", "Tokyo").count, 2)
        check("two: who to follow", TwoServers.followed(TwoServers.localNames("LEFT\tphone\tMain\t203.0.113.7\nFIRST\ttv\tOslo", [("Frankfurt", ["203.0.113.7"])]), ["phone", "tv"], rekey: false).map { $0.device + $0.exit }, ["phoneFrankfurt"])
        check("two: nothing left", TwoServers.also("REKEYED=phone\n", "Tokyo").count, 0)
        check("two: not an answer", TwoServers.parse("bash: command not found", server: "Tokyo").ways.count, 0)

        let mine = "RELAY\t51841\t198.51.100.77\t51820\tFrankfurt\nRELAY\t51842\t198.51.100.90\t51820\tOslo\nFIRST\tphone\tFrankfurt\nFIRST\tipad\tFrankfurt\nFIRST\ttv\tOslo\nFIRST\tpc\tParis\nSECOND\tlaptop\tOregon\t203.0.113.5\t51841\t0\t\(t - 9)\n"
        check("two: the ways out to ask", TwoServers.exits(mine), ["Frankfurt", "Oslo", "Paris"])
        let there = ["Frankfurt": "WHERE\t198.51.100.77\t51820\nSECOND\tphone\tTokyo\t198.51.100.24\t51841\t0\t\(t - 30)\n",
                     "Oslo": "WHERE\t198.51.100.91\t51820\nSECOND\ttv\tTokyo\t198.51.100.24\t51842\t0\t0\n"]
        let j = TwoServers.join(mine, server: "Tokyo", exits: there)
        check("two: each state", j.ways.map { "\($0.device) \($0.state.rawValue)" }, ["phone ok", "ipad gone", "tv moved", "pc unknown", "laptop ok"])
        check("two: the one that comes in by another", [j.way("laptop")?.entry, j.way("laptop")?.exit, j.way("nobody")?.entry], ["Oregon", "Tokyo", nil])
        check("two: seen there", [j.way("phone")?.seen, j.way("tv")?.seen], [now.addingTimeInterval(-30), nil])
        check("two: broken", j.ways.filter(\.broken).map(\.device), ["ipad", "tv"])

        let places = ["Tokyo": "JP", "Osaka": "JP", "Frankfurt": "DE"]
        check("two: suggests another country", TwoServers.suggested("Tokyo", among: ["Tokyo", "Osaka", "Frankfurt"]) { places[$0] }, "Frankfurt")
        check("two: else another server", [TwoServers.suggested("Tokyo", among: ["Tokyo", "Osaka", "Frankfurt"]) { _ in nil }, TwoServers.suggested("Tokyo", among: ["Tokyo", "Osaka"]) { places[$0] }, TwoServers.suggested("Tokyo", among: ["Tokyo"]) { places[$0] }],
              ["Osaka", "Osaka", nil])

        func say(_ state: TwoServers.State, _ ago: TimeInterval?) -> String {
            TwoServers.Way(device: "d", entry: "Tokyo", exit: "Frankfurt", state: state, seen: ago.map { now.addingTimeInterval(-$0) }).say(now)
        }
        check("two: connected for 3 minutes", [say(.ok, 0), say(.ok, 179), String(say(.ok, 180).hasPrefix("Last seen ")), say(.ok, nil)], ["Connected", "Connected", "true", "Send the setup link to finish"])
        check("two: what's wrong", [say(.gone, 0), say(.moved, nil), say(.unknown, nil)],
              ["Frankfurt doesn't have it any more. Set it up again.", "Frankfurt has a new address or port. Set it up again.", "Frankfurt doesn't answer now"])
    }

    static func snap(_ dt: Int, _ lines: [String] = []) -> ServerSnapshot {
        var p = SnapshotParser(), out: ServerSnapshot?
        for l in ["SNAPSHOT \(t0 + dt)"] + lines + ["END"] { if let s = p.feed(l.replacingOccurrences(of: " ", with: "\t")) { out = s } }
        return out!
    }
    static func wg(_ n: String, _ down: Int, hs: Int) -> String { "WG \(n) 1.2.3.4 10.7.0.2 0 \(down) \(t0 + hs) 5000" }
    static func ovpn(_ n: String, _ down: Int, up: Int = 0) -> String { "OVPN \(n) 5.6.7.8 10.8.0.2 \(up) \(down) \(t0) 6000" }
    static func file(_ dt: Int) -> String { "OVPNTIME \(t0 + dt)" }
    static func words(_ e: [LiveEvent]) -> [String] { e.map { "\($0.device) \($0.vpn) \($0.connected ? "connected" : "disconnected")" } }

    /// One stream of snapshots, and what it adds up to, asked of the apps here and of vpn-sync events and vpn-sync live
    /// in tests/test_cli.py: who connected and disconnected, and who is connected after each snapshot.
    static func sameAsTheCommand() {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("parity")
        guard let stream = try? String(contentsOf: dir.appendingPathComponent("live.txt"), encoding: .utf8),
              let expected = try? String(contentsOf: dir.appendingPathComponent("live-expected.txt"), encoding: .utf8) else { check("tests/parity is there", false, true); return }
        var p = SnapshotParser(), s = LiveState(), said = ["events"], online = ["online"]
        for l in stream.split(separator: "\n") {
            guard let snap = p.feed(String(l)) else { continue }
            said += s.apply(snap).map { "\($0.device) \($0.connected ? "connected" : "disconnected") \($0.vpn)" }
            online.append(s.onlineNames.sorted().joined(separator: " "))
        }
        check("the same as vpn-sync events and live", said + online, expected.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("#") })

        // a speed as text, in both units; and what a device is, from what its OpenVPN app said and its name
        func lines(_ n: String) -> [[String]] {
            ((try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8)) ?? "").split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.components(separatedBy: "\t") }
        }
        let rates = lines("rates.txt")
        check("tests/parity/rates.txt is there", rates.count > 30, true)
        for (unit, column) in [("bytes", 1), ("bits", 2)] {
            UserDefaults.standard.register(defaults: ["rateUnit": unit])       // (for this run only: nothing is saved)
            check("speeds in \(unit), the same as vpn-sync live", rates.map { formatRate(Double($0[0]) ?? -1) }, rates.map { $0[column] })
        }
        UserDefaults.standard.register(defaults: ["rateUnit": "bytes"])
        let kinds = lines("kinds.txt")
        check("tests/parity/kinds.txt is there", kinds.count > 40, true)
        // when a backup is due, and which older ones go once a new one is there
        if let data = try? Data(contentsOf: dir.appendingPathComponent("backups.json")), let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            for (i, c) in ((j["due"] as? [[String: Any]]) ?? []).enumerated() {
                var plan = BackupPlan()
                plan.folder = (c["folder"] as? Bool) == true ? "/somewhere" : ""
                plan.every = BackupPlan.Every(rawValue: c["every"] as? String ?? "") ?? .off
                plan.skipped = c["skipped"] as? [String] ?? []
                for (s, r) in (c["results"] as? [String: [String: Any]]) ?? [:] {
                    var x = BackupPlan.Result()
                    if let a = r["made"] as? Int { x.made = now.addingTimeInterval(TimeInterval(-a)) }
                    if let a = r["tried"] as? Int { x.tried = now.addingTimeInterval(TimeInterval(-a)) }
                    x.error = r["error"] as? String
                    plan.results[s] = x
                }
                check("backups that are due, case \(i + 1), the same as vpn-sync", (c["servers"] as? [String] ?? []).filter { plan.due($0, now: now) }.sorted(), (c["due"] as? [String] ?? ["?"]).sorted())
            }
            for (i, c) in ((j["prune"] as? [[String: Any]]) ?? []).enumerated() {
                let made = BackupPlan.fileName("tokyo")
                check("older backups that go, case \(i + 1), the same as vpn-sync",
                      BackupPlan.outdated((c["names"] as? [String] ?? []) + [made], server: "tokyo", keep: c["keep"] as? Int ?? 0, made: made).sorted(), c["deleted"] as? [String] ?? ["?"])
            }
            check("tests/parity/backups.json has its cases", (j["due"] as? [Any])?.count ?? 0 >= 4 && (j["prune"] as? [Any])?.count ?? 0 >= 5, true)
        } else { check("tests/parity/backups.json is there", false, true) }
        check("what a device is, the same as vpn-sync", kinds.map { DeviceKind.of($0[0], platform: $0[1] == "-" ? nil : $0[1]).rawValue }, lines("kinds-expected.txt").map { $0[0] })
    }

    static func liveState() {
        // on both VPNs: WireGuard's speed is live, OpenVPN's only moves with its file and is kept between
        var s = LiveState()
        check("the first snapshot is no event", s.apply(snap(0, [file(0), ovpn("phone", 1000), wg("phone", 0, hs: 0)])).count, 0)
        check("no speed from one snapshot", s.rates["phone"]?.down, nil)
        _ = s.apply(snap(3, [file(0), ovpn("phone", 1000), wg("phone", 3000, hs: 0)]))
        check("WireGuard alone", s.rates["phone"]?.down, 1000)
        _ = s.apply(snap(60, [file(60), ovpn("phone", 7000), wg("phone", 60_000, hs: 0)]))
        check("both added up", s.rates["phone"]?.down, 1000 + 100)
        for i in 1...5 {
            _ = s.apply(snap(60 + 3 * i, [file(60), ovpn("phone", 7000), wg("phone", 60_000 + 3000 * i, hs: 60)]))
            check("and not again each time \(i)", s.rates["phone"]?.down, 1000 + 100)
        }
        _ = s.apply(snap(78, [file(60), wg("phone", 78_000, hs: 60)]))
        check("gone from OpenVPN", s.rates["phone"]?.down, 1000)
        var x = LiveState()
        _ = x.apply(snap(0, [file(0), ovpn("tv", 0, up: 0)])); _ = x.apply(snap(60, [file(60), ovpn("tv", 0, up: 600)]))
        check("upload is what the server received", x.rates["tv"]?.up, 10)
        _ = s.apply(snap(81, [file(60), wg("phone", 10, hs: 60)]))
        check("a counter that starts over has no speed", s.rates["phone"] == nil, true)

        // WireGuard ageing out
        s = LiveState()
        var seen = s.apply(snap(0, [wg("phone", 0, hs: -1000)]))
        seen += s.apply(snap(3, [wg("phone", 0, hs: 2)]))
        for dt in stride(from: 6, to: 400, by: 3) { seen += s.apply(snap(dt, [wg("phone", 0, hs: 2)])) }
        check("connects and ages out", words(seen), ["phone WireGuard connected", "phone WireGuard disconnected"])
        check("offline then", s.onlineNames.isEmpty, true)
        check("after 3 minutes", seen.last?.time, Date(timeIntervalSince1970: TimeInterval(t0 + 183)))

        // the app was in the background: what changed meanwhile is no event and no speed
        s = LiveState()
        _ = s.apply(snap(0, [file(0), ovpn("tv", 0), wg("phone", 0, hs: 0)]))
        _ = s.apply(snap(3, [file(0), ovpn("tv", 0), wg("phone", 3000, hs: 0), "EVENT \(t0 + 3) openvpn tv disconnected 5.6.7.8"]))
        check("the log is ahead of the file", s.ovpn.isEmpty, true)
        s.newBaseline()
        check("shown until the next one", s.isOnline("phone"), true)
        check("no event after it", s.apply(snap(4000, [file(3990), ovpn("tv", 9000), wg("laptop", 5_000_000, hs: 3990)])).count, 0)
        check("no speed after it", s.rates.isEmpty, true)
        check("the file counts again", s.onlineNames, ["tv", "laptop"])
        check("events go on from there", words(s.apply(snap(4003, [file(3990), wg("laptop", 5_000_300, hs: 3990), wg("phone", 1, hs: 4002)]))), ["phone WireGuard connected"])
        check("and speeds", s.rates["laptop"]?.down, 100)
        s = LiveState(); _ = s.apply(snap(0, [file(0), "EVENT \(t0) openvpn tv connected 5.6.7.8"])); s.newBaseline()
        check("a short pause keeps what the log said", { var y = s; _ = y.apply(snap(6, [file(0)])); return y.isOnline("tv") }(), true)
        // without one (a dropped stream), a device that left meanwhile is reported
        s = LiveState(); _ = s.apply(snap(0, [wg("phone", 0, hs: 0)]))
        check("a gap alone isn't a baseline", words(s.apply(snap(600, [wg("phone", 0, hs: 0)]))), ["phone WireGuard disconnected"])

        // OpenVPN's log: instant, once, until the file is newer
        s = LiveState(); _ = s.apply(snap(0, [file(0)]))
        check("logged twice, told once", words(s.apply(snap(3, [file(0), "EVENT \(t0 + 2) openvpn tv connected 5.6.7.8", "EVENT \(t0 + 3) openvpn tv connected 5.6.7.8"]))), ["tv OpenVPN connected"])
        check("online before the file says so", s.ovpn["tv"]?.realIP, "5.6.7.8")
        _ = s.apply(snap(63, [file(60)]))
        check("the newer file wins", s.isOnline("tv"), false)

        // the parser
        let r = snap(1, ["USAGEAT \(t0) 2026-11-30", "EXPIRY tv 2026-12-31", "ADDON hysteria2 vpn Hysteria2", "HEALTH 5 1 2 3 4 0.5", "PORT ssh tcp 22", "DEVINFO tv android -", "DAY 2026-11-30 1 2", "TOTALS eth0 1 2 3 4"])
        check("expiry in the stream", r.usage?.expiry, ["tv": "2026-12-31"])
        check("the rest", [r.addons.count, r.health?.cpu ?? 0, r.ports.count, r.devInfo.count, r.days.count, Int(r.totals?.monthTx ?? 0)], [1, 5, 1, 1, 1, 4])
        check("no time in the line: now", abs(snap(-t0).time.timeIntervalSinceNow) < 60, true)
    }

    // MARK: kinds of device

    static func utf8Pieces() {
        let text = "WG 客厅-tv 😀 ok\n", bytes = Array(text.utf8)
        for cut in 0...bytes.count {          // split anywhere, even inside a character
            let p = UTF8Pieces()
            check("split at \(cut)", p.next(Data(bytes[..<cut])) + p.next(Data(bytes[cut...])) + p.rest(), text)
        }
        let p = UTF8Pieces()
        check("one byte at a time", bytes.map { p.next(Data([$0])) }.joined() + p.rest(), text)
        check("a damaged end", p.next(Data([0x61, 0xE5, 0xAE])) + p.rest(), "a\u{FFFD}")
    }

    static func deviceKinds() {
        for (n, p, k) in [("tv", "android", DeviceKind.androidTV), ("pixel", "android", .androidPhone), ("galaxy-tab", "android", .tablet), ("my-ipad", "ios", .ipad),
                          ("appletv", "ios", .appleTV), ("work-laptop", "win", .windows), ("nas", "linux", .linux), ("macbook-pro", "-", .mac),
                          ("Matvey-android", "android", .androidPhone), ("Matvey-iphone", "ios", .iphone), ("SamsungTV", "android", .androidTV)] {
            check("\(n) on \(p)", DeviceKind.of(n, platform: p), k)
        }
        for (n, k) in [("alex-iphone", DeviceKind.iphone), ("kids-tablet", .tablet), ("tab2", .tablet), ("stable", .unknown), ("living-room-tv", .tv), ("shield", .androidTV), ("imac", .mac),
                       ("office-pc", .windows), ("pc1", .windows), ("chromebook", .laptop), ("ubuntu-box", .linux), ("phone2", .phone), ("router", .unknown),
                       ("Tvrtko-phone", .phone), ("Matvey-laptop", .laptop), ("Mackenzie-phone", .phone), ("henrys-mac", .mac), ("MacBookAir", .mac), ("tv2", .tv),
                       ("workmac", .mac), ("mymac", .mac), ("macair", .mac), ("imacpro", .mac), ("macvm", .mac), ("mymacbook", .mac), ("mac-mini", .mac),
                       ("tvroom", .tv), ("tvstick", .tv), ("mitvbox", .tv), ("TVBedroom", .tv), ("tvos", .tv), ("LGTV", .tv), ("samsung-tv", .tv)] {
            check("\(n)", DeviceKind.of(n, platform: nil), k)
        }
        // what the Mac saved as the user's choice
        check("saved kinds", ["mac", "iphone", "ipad", "androidPhone", "androidTV", "appleTV", "windows", "linux", "laptop"].allSatisfy { DeviceKind(rawValue: $0) != nil }, true)
        check("app", prettyClientApp("net.openvpn.connect.ios_3.7.4-7008"), "OpenVPN Connect 3.7.4"); check("no app", prettyClientApp("-"), nil)
    }

    // MARK: people, labels, caps, hours, upkeep, networks

    static func rules() {
        let t = "USAGEAT\t1764500000\t2026-11-30\nUSAGE\ta\t1\t2\t3\t4\nUSAGE\tb\t10\t20\t30\t40\nPERSON\ta\tAnna B.\nPERSON\tb\tAnna B.\nPLIMIT\tAnna B.\t100\t0\tpause\nPEXPIRY\tAnna B.\t2026-12-02\nEXPIRY\ta\t2026-12-31\nLABEL\ta\t客厅\nCAP\ta\t20000\t0\nHOURS\ta\t1-5 07:00-22:00;6 22:00-02:00\nPAUSED\tb\tdaily\t2026-11-30\tAnna B.\nPAUSED\ta\thours\t2026-11-30\n"
        let u = UsageState.parse(t)!
        check("people", u.people.map { "\($0.name): \($0.devices.joined(separator: " "))" }, ["Anna B.: a b"])
        check("their data together", u.usage(ofPerson: "Anna B."), DeviceUsage(todayDown: 11, todayUp: 22, monthDown: 33, monthUp: 44))
        check("the earlier last day counts", u.expiryNote("a")!.soon, true)
        check("a device without its own", u.expiryNote("b") != nil, true)
        check("label", [u.title("a"), u.title("b")], ["客厅", "b"])
        check("cap", u.caps["a"], SpeedCap(down: 20000, up: 0))
        check("paused with the person", u.paused["b"]?.person, "Anna B.")
        check("outside its hours", u.paused["a"]?.person == nil && u.paused["a"]?.reason == "hours", true)
        check("an old pause line", UsageState.parse("USAGEAT\t1\t2026-11-30\nPAUSED\tx\tmanual\t2026-11-30")!.paused["x"], PauseInfo(reason: "manual", since: "2026-11-30"))
        check("hours round trip", u.hours["a"]?.spec, "1-5 07:00-22:00;6 22:00-02:00")
        places()
        for bad in ["", "8 07:00-22:00", "5-1 07:00-22:00", "1 7:00-22:00", "1 07:60-22:00", "1 24:00-24:00", "1 07:00-24:01", "1 07:00-22:00;", String(repeating: "1 07:00-22:00;", count: 7) + "1 07:00-22:00"] {
            check("not hours: \(bad.prefix(16))", InternetHours(spec: bad) == nil, true)
        }
        check("until midnight", InternetHours(spec: "1-7 00:00-24:00")?.spec, "1-7 00:00-24:00")
        check("speeds", ["", "20", "0,5", "abc", "0.01", "20000"].map(SpeedCap.argument), ["0", "20", "0.5", nil, nil, nil])
        check("ten stays ten", SpeedCap.argument("10"), "10")
        check("texts", ["  Anna ", "-x", "@x", "none", "", "a\tb", String(repeating: "x", count: 41)].map(ServerText.clean), ["Anna", nil, nil, nil, nil, nil, nil])
        let k = ServerUpkeep.parse("REBOOT\t1\nSECURITY\t-\nUPTIME\t60\nUPDATE\txray\tXray\t1\t2\t1\nUPDATE\tsing-box\tsing-box\t1\t-\t0\n")!
        check("upkeep", [k.reboot, k.security == nil, k.updates == 1, k.programs[1].latest == nil, k.wantsAttention], [true, true, true, true, true])
        check("upkeep from older tools", ServerUpkeep.parse("vpn-update: command not found") == nil, true)
        let sec = SecurityInstall.parse("  server: fetching the package lists\nSECURED\t3\t1\nREBOOT\t1\n  3 security updates installed on tokyo\n")
        check("security updates installed", sec, SecurityInstall(installed: 3, left: 1, reboot: true))
        check("in words", [sec?.text, SecurityInstall.parse("SECURED\t0\t0\nREBOOT\t0\n")?.text, SecurityInstall.parse("SECURED\t-\t-\n")?.text, SecurityInstall.parse("SECURED\t0\t2\n")?.text],
              ["3 security updates installed. 1 still waits. The server needs a restart to finish.", "No security updates to install.", "The security updates are installed.", "No security update was installed. 2 still wait."])
        check("nothing said, nothing known", SecurityInstall.parse("vpn-update: the system is installing packages itself right now") == nil, true)
        let small = ServerUpkeep.parse("REBOOT\t0\nTOOLS\t\(ServerTools.version)\nMEMORY\t431104000\t0\n")!
        check("a small server without swap", [small.shortOfMemory, small.memoryText?.contains("411") == true, small.wantsAttention], [true, true, false])
        check("with swap, or enough memory, or tools that don't say", [ServerUpkeep.parse("REBOOT\t0\nMEMORY\t431104000\t1073737728\n")!.shortOfMemory,
            ServerUpkeep.parse("REBOOT\t0\nMEMORY\t2032041984\t0\n")!.shortOfMemory, ServerUpkeep.parse("REBOOT\t0\n")!.shortOfMemory,
            ServerUpkeep.parse("REBOOT\t0\nMEMORY\t-\t-\n")!.memoryText == nil], [false, false, false, true])
        let live = ServerUpkeep.live(["UPKEEP", "0", "-", "0", ServerTools.version])!
        check("the live numbers keep what a reading said of the memory", [live.shortOfMemory, live.with(reading: small).shortOfMemory, live.with(reading: small).memoryText == small.memoryText, live.with(reading: nil).shortOfMemory], [false, true, true, false])
        // the stream still says what was there before Install; the reading after it says it's done, and a restart
        let stale = ServerUpkeep.live(["UPKEEP", "0", "1", "0", ServerTools.version])!, after = ServerUpkeep.parse("REBOOT\t1\nSECURITY\t0\nUPTIME\t60\n")!
        let t0 = Date(timeIntervalSince1970: 1000), t1 = t0.addingTimeInterval(5)
        let shown = [ServerUpkeep.newest(live: stale, at: t0, reading: after, at: t1), ServerUpkeep.newest(live: stale, at: t1, reading: after, at: t0),
                     ServerUpkeep.newest(live: nil, at: .distantPast, reading: after, at: t0), ServerUpkeep.newest(live: stale, at: t0, reading: nil, at: .distantPast)]
        check("after Install, the reading until the stream says it again", shown.map { [$0?.security, $0?.reboot == true ? 1 : 0, $0?.uptime.map { Int($0) }] },
              [[0, 1, 60], [1, 0, 60], [0, 1, 60], [1, 0, nil]])
        check("the swap file has a name here", [AddonText.name("swap", "x"), AddonText.name("mine", "Mine")], [String(localized: "Swap file"), "Mine"])
        // Pocket ID: what vpn-addon info says, and why an install was refused
        let signInNote = "Open the sign-in link and add a passkey within 10 minutes. It signs you in as boss, works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown."
        let pocket = ServiceInfo.parse("PANEL=https://me.duckdns.org:8449\nSIGNIN=https://me.duckdns.org:8449/lc/AbC123\nNOTE=\(signInNote)\n")
        check("the panel and the sign-in link", [pocket.panel, pocket.signIn, pocket.user, pocket.note],
              ["https://me.duckdns.org:8449", "https://me.duckdns.org:8449/lc/AbC123", nil, signInNote])
        check("only web addresses are opened", [ServiceInfo.parse("PANEL=file:///etc\nSIGNIN=http://x/lc/1\n").panel, ServiceInfo.parse("SIGNIN=http://x/lc/1\n").signIn], [nil, nil])
        check("AdGuard Home's login", [ServiceInfo.parse("PANEL=http://10.7.0.1\nUSER=admin\nPASSWORD=a=b\n").password], ["a=b"])
        check("the notes keep their names", ["Dynamic DNS is off. Pocket ID and its passkeys work only while a.example.com still leads to this server: turn dynamic DNS on again with that name.",
            "Pocket ID moves to b.example.com once there is a certificate for it. The passkeys made for a.example.com stop working then.", "Something newer."].map(AddonText.note),
            ["Dynamic DNS is off. Pocket ID and its passkeys work only while a.example.com still leads to this server: turn dynamic DNS on again with that name.",
             "Pocket ID moves to b.example.com once there is a certificate for it. The passkeys made for a.example.com stop working then.", "Something newer."])
        let refused = "== Add-on ==\n  server: Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one\n  server: vpn-addon: Pocket ID didn't install\nvpn-sync: pocketid wasn't installed on Tokyo\n"
        check("vpn-sync's own refusal", AddonText.pocketIDRefusal("vpn-sync: Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one\n"), "Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one")
        check("DuckDNS's whole name", DynamicDNS.fullName(" MyTokyo ", .duckdns), "mytokyo.duckdns.org")
        check("DuckDNS's given whole", DynamicDNS.fullName("mytokyo.duckdns.org", .duckdns), "mytokyo.duckdns.org")
        check("Cloudflare's", DynamicDNS.fullName("VPN.Example.com.", .cloudflare), "vpn.example.com")
        check("Pocket ID's name, as it keeps it", [DynamicDNS.pocketIDName("  trying 203.0.113.1 ok\nNAME=me.duckdns.org\n"), DynamicDNS.pocketIDName("NAME=\n"),
              DynamicDNS.pocketIDName("vpn-sync: unknown: domain\n")], ["me.duckdns.org", nil, nil])
        check("read without asking for a sign-in link", [DynamicDNS.pocketIDNameCommand.contains("addons/pocketid/conf"), DynamicDNS.pocketIDNameCommand.contains("vpn-addon")], [true, false])
        check("Pocket ID's name", ServiceInfo.parse("PANEL=https://tokyo.duckdns.org:8449\n").panelName, "tokyo.duckdns.org")
        check("the server's own reason", AddonText.pocketIDRefusal(refused), "Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one")
        check("vpn-addon's, when that's all", AddonText.pocketIDRefusal("  server: vpn-addon: port 8449 is in use\nvpn-sync: no\n"), "port 8449 is in use")
        check("no connection isn't a refusal", AddonText.pocketIDRefusal("  server: installed Pocket ID v2.1.0\nvpn-sync: lost the connection to Tokyo\n"), nil)
        check("Pocket ID in the audit", SecurityAudit.parse("AUDIT\twarn\tpocketid\tPocket ID's admin still has no passkey: open its one-time sign-in link and add one\nAUDIT\tok\tpocketid\tPocket ID is running\n").map(\.text),
              ["Pocket ID's admin still has no passkey: open its one-time sign-in link and add one", "Pocket ID is running"])
        check("live upkeep", ServerUpkeep.live(["UPKEEP", "0", "3", "1"]), ServerUpkeep(reboot: false, security: 3, updates: 1, tools: ""))
        // one that fixes a security hole (server tools from 1.12.0 on say which)
        let hole = ServerUpkeep.parse("REBOOT\t0\nTOOLS\t\(ServerTools.version)\nUPDATE\txray\tXray\t26.10.2\t26.10.31\t1\turgent\nUPDATE\tsing-box\tsing-box\t1\t2\t1\nUPDATE\tx\tX\t2\t2\t0\turgent\n")!
        check("an urgent update", [hole.programs.map(\.urgent) == [true, false, false], hole.urgent == 1, hole.updates == 2, hole.summary == "Urgent update, 1 newer version"], [true, true, true, true])
        check("an urgent update, live", ["1", "0", "-"].map { ServerUpkeep.live(["UPKEEP", "0", "-", "1", ServerTools.version, $0])!.summary }, ["Urgent update", "1 newer version", "1 newer version"])
        check("with the tools' version", ServerUpkeep.live(["UPKEEP", "0", "-", "0", ServerTools.version])!.wantsAttention, false)
        check("older tools want attention", ServerUpkeep.live(["UPKEEP", "0", "-", "0", "1.1.9"])!.toolsState, .older)
        check("tools that don't say are older", [ServerUpkeep.live(["UPKEEP", "0", "-", "0", "-"])!.toolsState, ServerUpkeep.parse("REBOOT\t0\n")!.toolsState], [.older, .older])
        check("not asked, not said", ServerUpkeep.parse("UPDATE\txray\tXray\t1\t2\t1\n")!.tools == nil, true)
        check("asked", ServerUpkeep.parse("REBOOT\t0\nTOOLS\t\(ServerTools.version)\n")!.toolsText == nil, true)
        for (a, b, want) in [("1.2", "1.2.0", ServerTools.State.current), ("1.10.0", "1.9.9", .newer), ("1.9.9", "1.10", .older), ("", "0.1", .older), ("2", "1.9", .newer)] {
            check("\(a) against \(b)", ServerTools.state(a, mine: b), want)
        }
        check("newer tools ask for the app", ServerUpkeep.live(["UPKEEP", "0", "-", "0", "99.0"])!.toolsText?.contains("99.0"), true)
        let un = UsageState.parse("USAGEAT\t1\t2026-11-30\nUNCOUNTED\treality\nUNCOUNTED\thysteria2\n")!
        check("what isn't counted is named", un.uncountedNote, "Data on Reality isn't counted here. Data on Hysteria2 is counted when counting is switched on.")
        check("and what is when counting is on", UsageState.parse("USAGEAT\t1\t2026-11-30\nUNCOUNTED\ttuic\nUNCOUNTED\tshadowsocks\n")!.uncountedNote,
              "Data on TUIC v5 and Shadowsocks 2022 is counted when counting is switched on.")
        check("nothing to name", UsageState.parse("USAGEAT\t1\t2026-11-30\n")!.uncountedNote == nil, true)
        let d = DynamicDNS.parse("x\nDDNS\ton\tduckdns\ttokyo.duckdns.org\t203.0.113.9\t203.0.113.9\t1700000000\t-\n")
        check("dynamic DNS", [d??.name == "tokyo.duckdns.org", d??.leadsHere == true, d??.problem == nil], [true, true, true])
        check("dynamic DNS that failed", DynamicDNS.parse("DDNS\ton\tcloudflare\tvpn.example.com\t203.0.113.9\t-\t0\tno answer from Cloudflare")??.problem, "no answer from Cloudflare")
        check("dynamic DNS off, or neither", [DynamicDNS.parse("DDNS\toff") == .some(nil), DynamicDNS.parse("vpn-sync: can't reach tokyo") == nil], [true, true])
        let v6 = ServerIPv6.parse("  IPv6 is on: 2001:db8::5\nIPV6\ton\t2001:db8::5\t2001:db8::5\t-\n")
        check("IPv6 on", [v6?.on == true, v6?.address == "2001:db8::5", v6?.matches == true], [true, true, true])
        let v6x = ServerIPv6.parse("IPV6\ton\t2001:db8::5\t2001:db8::9\tthe server has 2001:db8::9 now, not 2001:db8::5")
        check("IPv6 that no longer matches", ["\(v6x?.matches == false)", v6x?.problem ?? ""], ["true", "the server has 2001:db8::9 now, not 2001:db8::5"])
        check("IPv6 on, address changed, no problem text", ServerIPv6.parse("IPV6\ton\t2001:db8::5\t2001:db8::9\t-")?.matches == false, true)
        check("IPv6 off with an address", [ServerIPv6.parse("IPV6\toff\t-\t2001:db8::5\t-")?.address ?? "", "\(ServerIPv6.parse("IPV6\toff\t-\t2001:db8::5\t-")?.on == false)"], ["2001:db8::5", "true"])
        check("IPv6 off without one, or no line", [ServerIPv6.parse("IPV6\toff\t-\t-\t-")?.address == nil, ServerIPv6.parse("IPV6\toff\t-\t-\t-") != nil, ServerIPv6.parse("vpn-sync: can't reach tokyo") == nil], [true, true, true])
        check("ssh port", [SSHPort.parse("x\nSSHPORT\ton\t8447") == .some(8447), SSHPort.parse("SSHPORT\toff") == .some(nil), SSHPort.parse("no") == nil], [true, true, true])
        let h = NetworkHistory.parse("HERE\t203.0.113.0\nNET\t203.0.113.0\twireguard\t5\t4\t900\t100\tcuts\nNET\t203.0.113.0\topenvpn\t3\t0\t900\t90\tworks\nNET\t198.51.100.0\twireguard\t1\t0\t9\t200\tfew\nNET\tx\ty\t1\t1\t1\t1\tnew\nEND\n")!
        check("networks, newest first", h.networks.map(\.name), ["198.51.100.0", "203.0.113.0"])
        check("advice only where one is cut", [h.advice("203.0.113.0") != nil, h.advice("198.51.100.0") == nil], [true, true])
        check("half an answer", NetworkHistory.parse("HERE\t-\nNET\ta\tb\t1\t1\t1\t1\tworks\n") == nil, true)
        check("setup links", [SetupLink.address(in: "  trying x ok\n" + DemoData.setupLink("tv", server: "Tokyo")) != nil, SetupLink.address(in: "https://1.2.3.4:8446/s/" + String(repeating: "a", count: 43)) == nil], [true, true])
        check("the demo's answers", [ServerUpkeep.parse(DemoData.upkeep().joined(separator: "\n")) != nil, NetworkHistory.parse(DemoData.networks().joined(separator: "\n")) != nil], [true, true])
    }

    // MARK: subscriptions

    static func subscriptions() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let on = Subscription.parse("  trying 203.0.113.1  ok\nSUB\ton\t8446\t203.0.113.1\t1600000\n")!
        check("on", [on.on, on.certificateProblem(now: now) == nil], [true, true])
        check("off", Subscription.parse("SUB\toff\n"), Subscription())
        check("neither", Subscription.parse("vpn-sync: can't reach tokyo\n") == nil, true)
        check("no certificate", Subscription.parse("SUB\ton\t8446\t203.0.113.1\t0")!.certificateProblem(now: now) != nil, true)
        check("ended", Subscription(on: true, certificateEnds: now).certificateProblem(now: now) != nil, true)
        check("ends soon", Subscription(on: true, certificateEnds: now.addingTimeInterval(3600)).certificateProblem(now: now) != nil, true)
        check("off has no problem", Subscription().certificateProblem(now: now) == nil, true)
        let a = "https://203.0.113.1:8446/s/" + String(repeating: "aB3_-x9", count: 6) + "z"
        check("address", Subscription.address(in: "  trying 203.0.113.1  ok\n\(a)\n"), a)
        check("with dynamic DNS, a name", Subscription.address(in: "https://tokyo.duckdns.org:8446/s/" + String(repeating: "a", count: 43)) != nil, true)
        check("another address isn't one", [Subscription.address(in: "https://evil@example:8446/s/" + String(repeating: "a", count: 43)) == nil,
                                            Subscription.address(in: "https://203.0.113.1:8446/s/short") == nil, Subscription.address(in: "see \(a)") == nil], [true, true, true])
        check("the demo's are addresses", Subscription.address(in: DemoData.subscription("link", "tv", server: "Tokyo").joined()) != nil, true)
        check("and change", DemoData.subscription("link", "tv", server: "Tokyo") == DemoData.subscription("rotate", "tv", server: "Tokyo"), false)
    }

    // MARK: the report's timeline

    static func report() {
        let a = Date(timeIntervalSince1970: 0), z = Date(timeIntervalSince1970: 100)
        let s = TimelineScale(from: a, to: z, width: 200)
        check("half way", s.x(Date(timeIntervalSince1970: 50)), 100)
        check("clamped", [s.x(Date(timeIntervalSince1970: -5)), s.x(Date(timeIntervalSince1970: 500))], [0, 200])
        check("never invisible", s.span(a, a, atLeast: 2).width, 2)
        check("no range", TimelineScale(from: a, to: a, width: 200).x(a), 0)
        check("axis", TimelineScale.axis(from: a, to: z).count, 5)
        check("marks", [ReportVerdict.unstable.mark, ReportIssue(level: .bad, code: "x", values: []).mark], [.warning, .problem])
        // a device that moved to another VPN: the sentence names both, and says which may be blocked
        let moved = ReportIssue(level: .warn, code: "moved", values: ["openvpn", "reality", "2026-12-09"])
        check("moved, in words", [moved.text.hasPrefix("It moved from OpenVPN to Reality on "), moved.text.contains("2026"), moved.text.hasSuffix(": OpenVPN may be blocked where it is now.")], [true, true, true])
        check("moved, its advice", moved.advice?.hasPrefix("Nothing to do while it works."), true)
        check("moved, a day that isn't one", ReportIssue(level: .warn, code: "moved", values: ["wireguard", "openvpn", "soon"]).text, "It moved from WireGuard to OpenVPN on soon: WireGuard may be blocked where it is now.")
        let r = ConnectionReport.parse("REPORT\t1000\t900\t100\t990\nDEV\tphone\tgood\t0\t0\t0\t0\t0\t1\t0\nISSUE\tphone\twarn\tmoved\topenvpn\treality\t2026-12-09\nEND\n")
        check("moved, read from the report", r?.devices.first?.issues.map { [$0.code] + $0.values }, [["moved", "openvpn", "reality", "2026-12-09"]])
    }

    // MARK: places at once

    static func places() {
        let t = "USAGEAT\t1\t2026-11-30\nPERSON\ta\tAnn\nPLACES\ta\t2\tpause\nPLACES\tb\t20\talert\nPPLACES\tAnn\t3\talert\nINUSE\ta\t3\t81.2.69.0,2001:db8:1::\nINUSE\tc\t1\t81.2.69.0\nPAUSED\ta\tplaces\t2026-11-30\nPAUSED\tb\tplaces\t2026-11-30\tAnn\n"
        let u = UsageState.parse(t)!
        check("places: the limits", [u.places["a"], u.places["b"], u.personPlaces["Ann"]], [PlacesLimit(max: 2, pauses: true), PlacesLimit(max: 20), PlacesLimit(max: 3)])
        check("places: in use", u.inUse, ["a": InUse(count: 3, networks: ["81.2.69.0", "2001:db8:1::"])])
        check("places: in words", [u.places["a"]!.summary, u.personPlaces["Ann"]!.summary, u.inUse["a"]!.label], ["At most 2, pauses", "At most 3, tells you", "In use from 3 places"])
        check("places: the pause", [u.paused["a"]!.label, u.paused["b"]!.label], ["Paused: in use from too many places. Back by itself later.", "Paused with Ann's devices: too many in use at once. Turn the VPN off on one."])
        var p = SnapshotParser()
        _ = p.feed("SNAPSHOT\t1")
        for line in t.split(separator: "\n") { _ = p.feed(String(line)) }
        check("places: in the live stream", p.feed("END")?.usage?.inUse["a"]?.count, 3)
        var before = UsageState(); before.day = "2026-11-30"
        var after = before; after.paused["a"] = PauseInfo(reason: "places", since: "2026-11-30")
        check("places: paused, then back", [UsageEvent.changes(from: before, to: after).map(\.text), UsageEvent.changes(from: after, to: before).map { $0.text + "/" + $0.detail }],
              [["was paused: in use from too many places"], ["has internet again/"]])
        after.paused["a"]?.person = "Ann"
        check("places: paused with a person's devices", UsageEvent.changes(from: before, to: after).map { $0.text + "/" + $0.detail }, ["was paused with Ann's devices: too many in use at once/back by itself later"])
        let r = ConnectionReport.parse("REPORT\t1000\t900\t100\t990\nDEV\tphone\tgood\t0\t0\t0\t0\t0\t1\t0\nISSUE\tphone\twarn\tplaces\t3\nISSUE\tphone\tinfo\tpaused\tplaces\nISSUE\tphone\tinfo\tpaused\tdevices\nEND\n")
        check("places: the report", r?.devices.first?.issues.map(\.text), ["In use from up to 3 places at once.", "It was paused for being in use from too many places.", "It was paused with the other devices of its person: too many were in use at once."])
        check("places: its advice", r?.devices.first?.issues.first?.advice, "If you didn't share it, replace its keys. Otherwise give each device its own profile.")
        let demo = UsageState.parse(DemoData.usage("Tokyo").joined(separator: "\n"))!
        check("places: the demo", [demo.inUse["pixel-8"]?.count, demo.places["pixel-8"]?.max, demo.personPlaces["Alex"]?.max], [3, 3, 2])
    }

    // MARK: the sites Reality could look like

    static func coverSites() {
        let out = "CURRENT\twww.microsoft.com\nSITE\twww.apple.com\tok\t38\t-\nSITE\twww.microsoft.com\tok\t52\t-\nSITE\twww.oracle.com\tno\t64\th2\nSITE\twww.sony.com\tno\t-\tnoanswer\nSITE\twww.lg.com\tno\t-\tx25519\n"
        let r = CoverSites.parse(out)
        check("sites, in the server's order", r?.sites.map(\.host), ["www.apple.com", "www.microsoft.com", "www.oracle.com", "www.sony.com", "www.lg.com"])
        check("sites, the one now", r?.sites.filter(\.isCurrent).map(\.host), ["www.microsoft.com"])
        check("sites, what can be chosen", r?.sites.map(\.canUse), [true, false, false, false, false])
        check("sites, how fast", r?.sites.map { $0.time }, ["38 ms", "52 ms", "64 ms", nil, nil])
        check("sites, why not", r?.sites.dropFirst(2).map(\.reason), ["No HTTP/2", "No answer", "No X25519 key exchange"])
        check("sites, another one now", r?.using("www.apple.com").sites.map(\.isCurrent), [true, false, false, false, false])
        check("sites, none listed", [CoverSites.parse(""), CoverSites.parse("CURRENT\twww.apple.com\n"), CoverSites.parse("a table\nwith words\n")], [nil, nil, nil])
        let j = CoverSites.parseJSON("trying\n{\n  \"name\": \"Tokyo\",\n  \"current\": \"www.microsoft.com\",\n  \"sites\": [\n    {\"host\": \"www.apple.com\", \"ok\": true, \"ms\": 38, \"why\": null, \"current\": false},\n    {\"host\": \"www.microsoft.com\", \"ok\": true, \"ms\": 52, \"why\": null, \"current\": true},\n    {\"host\": \"www.sony.com\", \"ok\": false, \"ms\": null, \"why\": \"noanswer\", \"current\": false}\n  ]\n}\n")
        check("sites, from the command's JSON", j?.sites.map(\.host), ["www.apple.com", "www.microsoft.com", "www.sony.com"])
        check("sites, JSON: what can be chosen", j?.sites.map(\.canUse), [true, false, false])
        check("sites, JSON: how fast", j?.sites.map { $0.time }, ["38 ms", "52 ms", nil])
        check("sites, JSON: why not", j?.sites.last?.reason, "No answer")
        check("sites, JSON that isn't", [CoverSites.parseJSON("usage: nope"), CoverSites.parseJSON("{\"sites\": []}")], [nil, nil])
        check("sites, one of Apple's", CoverSites.parse("SITE\twww.icloud.com\tno\t35\tapple\n")?.sites.first?.reason, "Apple's sites get a server blocked")
        check("Apple's sites by their names", ["www.apple.com", "Gateway.iCloud.com", "www.microsoft.com"].map(CoverSite.isApple), [true, true, false])
        check("sites, a reason it doesn't know", CoverSites.parse("SITE\ta.example.com\tno\t-\tweird\n")?.sites.first?.reason, "weird")
    }

    // MARK: vpn-sync doctor and history

    static func toolReports() {
        let out = "This Mac\n  ok  vpn-sync 1.4.0\n  !!  no SSH key for tokyo: vpn-sync server add tokyo\n\ntokyo\n  trying 203.0.113.1      ok\n  --  512 MB of memory and no swap\n\n1 thing to fix: the line marked !!\n"
        let r = DoctorReport.parse(out)
        check("doctor", r?.lines.map(\.kind), [.heading, .ok, .fix, .heading, .advice])
        check("its words", r?.lines.map(\.text), ["This Mac", "vpn-sync 1.4.0", "no SSH key for tokyo: vpn-sync server add tokyo", "tokyo", "512 MB of memory and no swap"])
        check("to fix", r?.toFix, 1)
        check("nothing to fix", DoctorReport.parse("This Mac\n  ok  vpn-sync 1.4.0\n\nNothing to fix.\n")?.toFix, 0)
        check("an older vpn-sync", DoctorReport.parse("vpn-sync: unknown command: doctor (see: vpn-sync help)\n") == nil, true)
        check("nothing", DoctorReport.parse("") == nil, true)
        let h = HistoryLine.parse("2026-12-01 08:00  vpn-sync label tokyo phone Mum\n2026-12-01 08:05  vpn-sync status tokyo  (background)\nNothing has been run yet.\n")
        check("history", h, [HistoryLine(when: "2026-12-01 08:00", command: "vpn-sync label tokyo phone Mum"),
                             HistoryLine(when: "2026-12-01 08:05", command: "vpn-sync status tokyo  (background)")])
        check("no history", HistoryLine.parse("vpn-sync: unknown command: history\n"), [])
    }

    // MARK: the clouds (Hetzner, DigitalOcean, Vultr)

    /// A stand-in for the network: answers from a table by "METHOD /path?query" (the API's version left off), a
    /// path asked again gets the next answer (the last one stays), and every request is written down.
    final class Stub: CloudTransport {
        struct Req { var method: String; var path: String; var auth: String?; var body: String? }
        var table: [String: [(Int, String)]]
        var reqs: [Req] = []
        let token: String
        /// across all stubs: requests with the token anywhere but in the Authorization header, with another
        /// Authorization header, or that no table had an answer for
        static var tokenLeaks = 0, wrongAuth = 0, unexpected = 0, total = 0
        init(_ table: [String: [(Int, String)]], token: String) { self.table = table; self.token = token }
        var lines: [String] { reqs.map { "\($0.method) \($0.path)" } }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!
            let parts = url.path.split(separator: "/").dropFirst()
            var path = "/" + parts.joined(separator: "/")
            if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery { path += "?" + q }
            let method = request.httpMethod ?? "GET"
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let body = request.httpBody.map { canon(String(decoding: $0, as: UTF8.self)) }
            reqs.append(Req(method: method, path: path, auth: auth, body: body))
            Stub.total += 1
            if url.absoluteString.contains(token) || (body ?? "").contains(token) { Stub.tokenLeaks += 1 }
            if auth != "Bearer \(token)" { Stub.wrongAuth += 1 }
            var answer = (404, "{\"message\":\"no stub\"}")
            if let seq = table["\(method) \(path)"], let first = seq.first {
                answer = first
                if seq.count > 1 { table["\(method) \(path)"] = Array(seq.dropFirst()) }
            } else { Stub.unexpected += 1; print("     (no answer for \(method) \(path))") }
            return (Data(answer.1.utf8), HTTPURLResponse(url: url, statusCode: answer.0, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
    }

    /// JSON text in a fixed form (sorted keys), for comparing a body with what was expected.
    static func canon(_ text: String) -> String {
        guard let d = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed),
              let out = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys, .fragmentsAllowed]) else { return "?" + text }
        return String(decoding: out, as: UTF8.self)
    }
    static func j(_ x: Any) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: x, options: .sortedKeys)) ?? Data(), as: UTF8.self) }

    final class Box<T> { var v: Result<T, Error>? }
    /// An async call from this synchronous main.
    static func run<T>(_ f: @escaping () async throws -> T) -> Result<T, Error> {
        let sem = DispatchSemaphore(value: 0), box = Box<T>()
        Task { do { box.v = .success(try await f()) } catch { box.v = .failure(error) }; sem.signal() }
        sem.wait()
        return box.v!
    }
    static func ok<T>(_ r: Result<T, Error>) -> T? { if case .success(let v) = r { return v }; return nil }
    /// (for a call that may answer nil, like allowance)
    static func ok<T>(_ r: Result<T?, Error>) -> T? { if case .success(let v) = r { return v }; return nil }
    static func err<T>(_ r: Result<T, Error>) -> CloudError? { if case .failure(let e) = r { return e as? CloudError }; return nil }
    static let now = ISO8601DateFormatter().date(from: "2026-12-10T12:00:00Z")!
    static let world = ["0.0.0.0/0", "::/0"]

    /// What every provider does with an answer that is an error, a 429, or not as documented: asked with state().
    static func errors(_ name: String, _ p: CloudProvider, token: String, getKey: String, good: String,
                       error: (String) -> String, make: @escaping (Stub) -> CloudServer) {
        func state(_ answers: [(Int, String)]) -> (Result<CloudInstance, Error>, Stub) {
            let s = Stub([getKey: answers], token: token); let c = make(s)
            return (run { try await c.state() }, s)
        }
        check("\(name): 401 is refused", err(state([(401, error("bad token"))]).0), .refused(p))
        check("\(name): 403 says why", err(state([(403, error("no write\nnow"))]).0), .notAllowed(p, "no write now"))
        check("\(name): 404", err(state([(404, error("gone"))]).0), .notFound(p, "gone"))
        check("\(name): 500 in its own format", err(state([(500, error("boom"))]).0), .api(p, "boom"))
        check("\(name): 500 with no message", err(state([(502, "<html>")]).0), .api(p, "HTTP 502"))
        let (r, s) = state([(429, error("slow")), (200, good)])
        check("\(name): 429 then 200 is retried", ok(r)?.state, "running"); check("\(name): asked twice", s.reqs.count, 2)
        let (r3, s3) = state([(429, error("slow"))])
        check("\(name): 429 three times", err(r3), .rateLimited(p)); check("\(name): asked three times", s3.reqs.count, 3)
        check("\(name): an answer of another shape", err(state([(200, "[]")]).0), .unreadable(p))
        check("\(name): and an object without it", err(state([(200, "{}")]).0), .unreadable(p))
        check("\(name): the message is shown", CloudError.api(p, "boom").errorDescription, "\(p.label): boom")
    }

    // MARK: providers, ids and what may be changed

    static func cloudPlan() {
        for (p, good, bad) in [(CloudProvider.hetzner, "42", "x1"), (.digitalocean, "1234567890123456789", "12345678901234567890"), (.vultr, "cb676a46-66fd-4dfb-b839-443f2e6c0b60", "CB676A46-66fd-4dfb-b839-443f2e6c0b60")] {
            check("\(p.label): an id", p.isValidID(good), true); check("\(p.label): not an id", p.isValidID(bad), false)
            check("\(p.label): no id", p.isValidID(""), false); check("\(p.label): a path isn't one", p.isValidID("1/../2"), false)
        }
        check("Lightsail: any name", CloudProvider.lightsail.isValidID("tokyo-1"), true)
        check("of: hetzner", CloudProvider.of(provider: "hetzner", id: "42", region: nil), .hetzner)
        check("of: a bad id isn't it", CloudProvider.of(provider: "hetzner", id: "x", region: nil), nil)
        check("of: bad id, a region", CloudProvider.of(provider: "vultr", id: "x", region: "ap-northeast-1"), .lightsail)
        check("of: no id", CloudProvider.of(provider: "digitalocean", id: nil, region: nil), nil)
        check("of: a region is Lightsail", CloudProvider.of(provider: nil, id: nil, region: "ap-northeast-1"), .lightsail)
        check("of: lightsail named", CloudProvider.of(provider: "lightsail", id: "x", region: nil), nil)
        check("of: unknown provider", CloudProvider.of(provider: "linode", id: "42", region: ""), nil)
        check("of: nothing", CloudProvider.of(provider: nil, id: nil, region: ""), nil)
        check("out only", CloudProvider.allCases.filter(\.countsOutOnly), [.hetzner, .vultr, .tencent, .alibaba])
        check("no allowance", CloudProvider.allCases.filter { !$0.hasAllowance }, [.digitalocean, .huawei])

        let tcp = ServerPort(vpn: "reality", proto: "tcp", port: 443), udp = ServerPort(vpn: "wireguard", proto: "udp", port: 51820)
        func rule(_ proto: String, _ a: Int, _ b: Int? = nil, ours: Bool? = nil, v4: [String] = ["0.0.0.0/0"], v6: [String] = ["::/0"], in f: String = "f") -> PortRule {
            PortRule(fromPort: a, toPort: b ?? a, protocol: proto, cidrs: v4, ipv6Cidrs: v6, firewall: f, ours: ours)
        }
        func fw(_ others: [String], _ rules: [PortRule], id: String = "f") -> CloudFirewall { CloudFirewall(id: id, name: id, others: others, rules: rules) }
        func closable(_ p: ServerPort, _ provider: CloudProvider, _ fws: [CloudFirewall]) -> [PortRule] { FirewallPlan.closable(p, provider: provider, in: fws).map(\.rule) }
        let mine = fw([], [rule("udp", 51820, ours: true), rule("tcp", 22)])
        let shared = fw(["osaka"], [rule("udp", 51820, ours: true)])
        let theirs = fw([], [rule("udp", 51820, ours: false)])
        check("closable: Lightsail any exact rule", closable(udp, .lightsail, [theirs]), [theirs.rules[0]])
        check("closable: Lightsail, shared too", closable(udp, .lightsail, [shared]).count, 1)
        check("closable: Hetzner ours", closable(udp, .hetzner, [mine]), [mine.rules[0]])
        check("closable: Vultr ours", FirewallPlan.closable(udp, provider: .vultr, in: [mine]).map(\.firewall), [mine])
        check("closable: not ours", closable(udp, .hetzner, [theirs]), [])
        check("closable: shared firewall", closable(udp, .vultr, [shared]), [])
        check("closable: shared, another alone", FirewallPlan.closable(udp, provider: .hetzner, in: [shared, mine]).map(\.firewall), [mine])
        check("closable: DigitalOcean never", closable(udp, .digitalocean, [mine]), [])
        check("closable: another port", closable(tcp, .hetzner, [mine]), [])
        check("closable: a wider rule isn't exact", closable(udp, .lightsail, [fw([], [rule("udp", 50000, 52000)])]), [])
        let two = fw([], [rule("udp", 51820, ours: true, v4: ["203.0.113.4/32"], v6: []), rule("udp", 51820, ours: true, v4: [], v6: ["::/0"])])
        check("closable: every rule of ours for the port, each to be saved", closable(udp, .hetzner, [two]), two.rules)
        check("closable: not a Vultr rule for cloudflare (it couldn't be put back)", closable(udp, .vultr, [fw([], [rule("udp", 51820, ours: true, v4: ["source:cloudflare"], v6: [])])]), [])
        check("opening: none", FirewallPlan.opening(udp, in: []), .noFirewall)
        check("opening: allowed", FirewallPlan.opening(udp, in: [mine]), .allowed)
        check("opening: allowed by a wider one", FirewallPlan.opening(udp, in: [fw(["x"], [rule("udp", 50000, 52000)])]), .allowed)
        check("opening: into", FirewallPlan.opening(tcp, in: [shared, mine]), .into(mine))
        check("opening: shared only", FirewallPlan.opening(tcp, in: [shared]), .shared(shared))
        check("opening: tcp isn't udp", FirewallPlan.opening(tcp, in: [fw([], [rule("udp", 443)])]), .into(fw([], [rule("udp", 443)])))
        // a rule open to a few sources: for exactly the port, the owner narrowed it (left as it is); as part of a wider
        // range, it says nothing about the port; one for all of IPv6 only lacks IPv4
        let office = fw([], [rule("udp", 51820, ours: true, v4: ["203.0.113.4/32"], v6: [])])
        check("opening: narrowed for exactly the port", FirewallPlan.opening(udp, in: [office]), .restricted(office))
        let officeAndV6 = fw([], [rule("udp", 51820, v4: ["203.0.113.4/32"], v6: ["::/0"])])
        check("opening: narrowed IPv4, all of IPv6", FirewallPlan.opening(udp, in: [officeAndV6]), .restricted(officeAndV6))
        let tagged = fw([], [rule("udp", 51820, v4: [], v6: [])])
        check("opening: only for tags or droplets (DigitalOcean)", FirewallPlan.opening(udp, in: [tagged]), .restricted(tagged))
        let lan = fw([], [rule("udp", 1, 65535, v4: ["10.0.0.0/16"], v6: [])])
        check("opening: a narrow wider range doesn't count", FirewallPlan.opening(udp, in: [lan]), .into(lan))
        check("opening: and doesn't make a shared firewall changeable", FirewallPlan.opening(udp, in: [fw(["x"], lan.rules)]), .shared(fw(["x"], lan.rules)))
        let v6only = fw([], [rule("udp", 51820, ours: true, v4: [], v6: ["::/0"])])
        check("opening: all of IPv6 alone isn't allowed", FirewallPlan.opening(udp, in: [v6only]), .into(v6only))
        check("new rule: IPv4 only beside one for all of IPv6", FirewallPlan.newRule(udp, provider: .vultr, in: [v6only], into: v6only).json["cidrs"] as? [String], ["0.0.0.0/0"])
        check("new rule: no IPv6 then", FirewallPlan.newRule(udp, provider: .vultr, in: [v6only], into: v6only).ipv6Cidrs, [])
        // (Huawei's IPv4 and IPv6 rules are separate, as Vultr's are: a second one for all of IPv6 would be refused as a duplicate)
        check("new rule: Huawei too", FirewallPlan.newRule(udp, provider: .huawei, in: [v6only], into: v6only).ipv6Cidrs, [])
        check("new rule: both elsewhere", [FirewallPlan.newRule(tcp, provider: .hetzner, in: [mine], into: mine).cidrs ?? [], FirewallPlan.newRule(tcp, provider: .hetzner, in: [mine], into: mine).ipv6Cidrs ?? []], [["0.0.0.0/0"], ["::/0"]])
        check("new rule: Lightsail as before", FirewallPlan.newRule(tcp, provider: .lightsail, in: [lan], into: lan), PortRule.opening(tcp, like: lan.rules))
        let lightsailNarrow = fw([], [rule("udp", 51820, v4: ["203.0.113.4/32"], v6: [], in: "lightsail")], id: "lightsail")
        check("opening: Lightsail's rules as before", FirewallPlan.opening(udp, in: [lightsailNarrow]), .allowed)
        check("closed: no firewall", FirewallPlan.isClosed(tcp, in: []), false)
        check("closed: no rule", FirewallPlan.isClosed(tcp, in: [mine]), true)
        check("closed: a rule", FirewallPlan.isClosed(udp, in: [mine]), false)
        check("closed: narrowed, or IPv6 only", [FirewallPlan.isClosed(udp, in: [office]), FirewallPlan.isClosed(udp, in: [v6only]), FirewallPlan.isClosed(udp, in: [lan])], [true, true, true])
        // what a start puts back of what a stop saved
        let saved = rule("udp", 51820, ours: true)
        check("missing: the IPv4 half a stop took away (its IPv6 half stayed)", FirewallPlan.missing(saved, in: [v6only]).map { [$0.cidrs ?? [], $0.ipv6Cidrs ?? []] }, [["0.0.0.0/0"], []])
        let v4only = fw([], [rule("udp", 51820, ours: true, v6: [])])
        check("missing: the IPv6 half an open didn't add", FirewallPlan.missing(saved, in: [v4only]).map { [$0.cidrs ?? [], $0.ipv6Cidrs ?? []] }, [[], ["::/0"]])
        check("missing: all of it back", FirewallPlan.missing(saved, in: [mine]) == nil, true)
        check("missing: no firewall any more", FirewallPlan.missing(saved, in: []) == nil, true)
        let narrow = rule("udp", 51820, ours: true, v4: ["203.0.113.4/32"], v6: [])
        check("missing: a narrowed rule, as it was", FirewallPlan.missing(narrow, in: [fw([], [rule("tcp", 22)])]), narrow)
        check("missing: a narrowed rule is back", FirewallPlan.missing(narrow, in: [office]) == nil, true)
        check("missing: a rule saved without sources, covered", FirewallPlan.missing(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp"), in: [lan]) == nil, true)
        check("sources", [FirewallPlan.sources(narrow), FirewallPlan.sources(rule("tcp", 1, v4: ["source:cloudflare"], v6: [])), FirewallPlan.sources(tagged.rules[0])], ["203.0.113.4/32", "cloudflare", nil])
        check("note", FirewallPlan.note("wireguard"), "VPN Sync: WireGuard"); check("ours", [FirewallPlan.isOurs("VPN Sync: x"), FirewallPlan.isOurs("mine"), FirewallPlan.isOurs(nil)], [true, false, false])
        check("the clients", CloudServers.make(.hetzner, id: "42", region: nil, aws: nil, token: "t") is HetznerServer, true)
        check("no token, no client", CloudServers.make(.vultr, id: "cb676a46-66fd-4dfb-b839-443f2e6c0b60", region: nil, aws: nil, token: nil) == nil, true)
        check("a bad id, no client", CloudServers.make(.digitalocean, id: "../x", region: nil, aws: nil, token: "t") == nil, true)

        // lists: a page that comes round again, and a list that never ends
        var asked: [Int] = []
        _ = ok(run { try await CloudJSON.pages(first: 1) { n in asked.append(n); return ([["n": n]], n == 3 ? 1 : n + 1) } })
        check("pages stop at a page they had", asked, [1, 2, 3])
        var count = 0
        let many = ok(run { try await CloudJSON.pages(first: 1) { n in count += 1; return ([["n": n]], n + 1) } })
        check("at most 100 pages", [count, many?.count ?? 0], [100, 100])
        check("ports", [CloudJSON.span("443")?.1, CloudJSON.span("8000-8100")?.0, CloudJSON.span("8000:8100")?.1, CloudJSON.span(nil)?.1, CloudJSON.span("0")?.1, CloudJSON.span("all")?.0, CloudJSON.span("any")?.1],
              [443, 8000, 8100, 65535, 65535, 1, 65535])
        check("not ports", [CloudJSON.span("x") == nil, CloudJSON.span("9-3") == nil, CloudJSON.span("70000") == nil], [true, true, true])
    }

    // MARK: Hetzner

    static func hetzner() {
        let T = "hz_SECRET_token_0123456789abcdef"
        func make(_ s: Stub) -> HetznerServer { HetznerServer(id: "123", token: T, transport: s, retryWait: 0) }
        func server(_ status: String = "running", ip: Any = "203.0.113.5", fws: [Int] = [7], included: Any = 21_474_836_480) -> String {
            j(["server": ["id": 123, "status": status, "included_traffic": included, "outgoing_traffic": 2_281_701_376, "ingoing_traffic": 1000,
                          "public_net": ["ipv4": ["ip": ip, "blocked": false], "firewalls": fws.map { ["id": $0, "status": "applied"] }]]])
        }
        func rule(_ dir: String, _ proto: String, _ port: String?, desc: String? = nil) -> [String: Any] {
            ["description": desc ?? NSNull(), "direction": dir, "protocol": proto, "port": port ?? NSNull(),
             "source_ips": dir == "in" ? world : [], "destination_ips": dir == "in" ? [] : ["0.0.0.0/0"]]
        }
        func fwj(_ id: Int, _ name: String, _ rules: [[String: Any]], applied: [[String: Any]]) -> String {
            j(["firewall": ["id": id, "name": name, "rules": rules, "applied_to": applied]])
        }
        let me: [String: Any] = ["type": "server", "server": ["id": 123]]
        let sel: [String: Any] = ["type": "label_selector", "label_selector": ["selector": "vpn"],
                                  "applied_to_resources": [["type": "server", "server": ["id": 456]], ["type": "server", "server": ["id": 123]]]]
        let f7 = fwj(7, "web", [rule("in", "tcp", "22"), rule("in", "udp", "51820", desc: "VPN Sync: WireGuard"), rule("in", "tcp", "8000-8100", desc: "mine"),
                                rule("in", "tcp", nil), rule("out", "tcp", "443"), rule("in", "icmp", nil)], applied: [me, sel])
        let f8rules = [rule("in", "tcp", "22"), rule("in", "udp", "51820", desc: "VPN Sync: WireGuard"), rule("in", "tcp", "51820", desc: "VPN Sync: other"), rule("out", "tcp", "443")]
        let f8 = fwj(8, "alone", f8rules, applied: [me])
        func listed(_ page: Int, _ next: Any, _ servers: [[String: Any]]) -> (String, (Int, String)) {
            ("GET /servers?per_page=50&page=\(page)", (200, j(["servers": servers, "meta": ["pagination": ["page": page, "per_page": 50, "next_page": next]]])))
        }
        let p1 = listed(1, 2, [["id": 123, "name": "tokyo"]]), p2 = listed(2, NSNull(), [["id": 456, "name": "osaka"]])

        errors("Hetzner", .hetzner, token: T, getKey: "GET /servers/123", good: server(),
               error: { j(["error": ["code": "x", "message": $0]]) }, make: make)

        // state
        var s = Stub(["GET /servers/123": [(200, server())]], token: T)
        var st = ok(run { try await make(s).state() })
        check("Hetzner state: request", s.lines, ["GET /servers/123"])
        check("Hetzner state: running", st, CloudInstance(state: "running", ip: "203.0.113.5", staticIP: true))
        for (api, word) in [("off", "stopped"), ("stopping", "stopping"), ("starting", "pending"), ("initializing", "pending"), ("migrating", "migrating")] {
            s = Stub(["GET /servers/123": [(200, server(api))]], token: T)
            check("Hetzner state: \(api)", ok(run { try await make(s).state() })?.state, word)
        }
        s = Stub(["GET /servers/123": [(200, server("running", ip: NSNull()))]], token: T)
        st = ok(run { try await make(s).state() }); check("Hetzner state: no address", st?.ip, nil)
        s = Stub(["GET /servers/123": [(200, j(["server": [:]]))]], token: T)
        check("Hetzner state: no status", ok(run { try await make(s).state() })?.state, "unknown")
        check("Hetzner: a bad id is never sent", err(run { try await HetznerServer(id: "1/../2", token: T, transport: s).state() }), .unreadable(.hetzner))

        // stop, start
        s = Stub(["POST /servers/123/actions/shutdown": [(201, j(["action": ["id": 1]]))], "POST /servers/123/actions/poweron": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).stop() }); _ = ok(run { try await make(s).start() })
        check("Hetzner stop and start", s.lines, ["POST /servers/123/actions/shutdown", "POST /servers/123/actions/poweron"])
        check("Hetzner stop has no body", s.reqs.map(\.body), [nil, nil])

        // allowance
        s = Stub(["GET /servers/123": [(200, server())]], token: T)
        let a = ok(run { try await make(s).allowance(now: now) })!
        check("Hetzner allowance: request", s.lines, ["GET /servers/123"])
        check("Hetzner allowance: numbers", [a.allowanceGB, Double(a.inBytes), Double(a.outBytes), Double(a.rate)], [20, 1000, 2_281_701_376, Double(Int64(2_281_701_376.0 / 228))])
        check("Hetzner allowance: only out", [a.outOnly, a.used == 2_281_701_376], [true, true])
        check("Hetzner allowance: the month", [a.monthEnd, a.updated], [DataAllowance.month(now).end, now])
        for (name, v) in [("none", 0), ("null", -1)] {
            s = Stub(["GET /servers/123": [(200, server(included: v == 0 ? 0 : NSNull()))]], token: T)
            check("Hetzner allowance: \(name) included", ok(run { try await make(s).allowance(now: now) }) == nil, true)
        }
        s = Stub(["GET /servers/123": [(200, server())]], token: T)
        check("Hetzner allowance: the first hour", ok(run { try await make(s).allowance(now: DataAllowance.month(now).start) })?.rate, 2_281_701_376)

        // firewalls
        s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(200, f7)], p1.0: [p1.1], p2.0: [p2.1]], token: T)
        let fws = ok(run { try await make(s).firewalls() })!
        check("Hetzner firewalls: requests", s.lines, ["GET /servers/123", "GET /firewalls/7", "GET /servers?per_page=50&page=1", "GET /servers?per_page=50&page=2"])
        check("Hetzner firewalls: one", "\(fws.count) \(fws.first?.id ?? "") \(fws.first?.name ?? "")", "1 7 web")
        check("Hetzner firewalls: the other server, named over two pages, and the label it is applied through", fws.first?.others, ["osaka", "any server labelled vpn"])
        let rs = fws.first?.rules ?? []
        check("Hetzner firewalls: rules in tcp or udp only", rs.map { "\($0.protocol) \($0.fromPort)-\($0.toPort)" }, ["tcp 22-22", "udp 51820-51820", "tcp 8000-8100", "tcp 1-65535"])
        check("Hetzner firewalls: ours", rs.map(\.ours), [false, true, false, false])
        check("Hetzner firewalls: firewall id", rs.map(\.firewall), ["7", "7", "7", "7"])
        check("Hetzner firewalls: addresses", [rs[0].cidrs ?? [], rs[0].ipv6Cidrs ?? []], [["0.0.0.0/0"], ["::/0"]])
        s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(200, f8)]], token: T)
        let alone = ok(run { try await make(s).firewalls() })
        check("Hetzner firewalls: guarding only this one asks for no names", [s.lines.count, alone?.first?.others.count ?? -1], [2, 0])
        s = Stub(["GET /servers/123": [(200, server(fws: []))]], token: T)
        check("Hetzner firewalls: none", ok(run { try await make(s).firewalls() })?.count, 0)
        s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(200, f7)], p1.0: [p1.1], p2.0: [(200, j(["servers": [], "meta": ["pagination": ["next_page": NSNull()]]]))]], token: T)
        check("Hetzner firewalls: a server not listed has its id", ok(run { try await make(s).firewalls() })?.first?.others, ["456", "any server labelled vpn"])
        // a label selector guards every server with the label, now or later: shared, even when it finds only this one,
        // or when the answer has no list of what it found
        let onlyMe: [String: Any] = ["type": "label_selector", "label_selector": ["selector": "env=vpn,role=x"], "applied_to_resources": [["type": "server", "server": ["id": 123]]]]
        let noList: [String: Any] = ["type": "label_selector", "label_selector": ["selector": "env=vpn"]]
        for (what, a) in [("finds only this one", onlyMe), ("has no list of what it found", noList)] {
            s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(200, fwj(7, "w", [rule("in", "tcp", "22")], applied: [me, a]))]], token: T)
            let sel = ok(run { try await make(s).firewalls() })?.first
            check("Hetzner firewalls: a label selector that \(what) is shared", sel?.others.count, 1)
            check("Hetzner firewalls: and named (\(what))", sel?.others.first?.hasPrefix("any server labelled env=vpn") ?? false, true)
            check("Hetzner firewalls: no list of servers asked (\(what))", s.reqs.count, 2)
            check("Hetzner firewalls: the phone leaves it (\(what))", sel.map { FirewallPlan.opening(ServerPort(vpn: "wireguard", proto: "udp", port: 51820), in: [$0]) }, sel.map { .shared($0) })
        }
        // what can't be read isn't "nobody else" or "no firewall"
        for (what, f) in [("no applied_to", j(["firewall": ["id": 7, "name": "w", "rules": []]])),
                          ("an application of another kind", fwj(7, "w", [], applied: [me, ["type": "something_new"]])),
                          ("a server without its id", fwj(7, "w", [], applied: [me, ["type": "server", "server": [:]]])),
                          ("found servers of another shape", fwj(7, "w", [], applied: [me, ["type": "label_selector", "label_selector": ["selector": "x"], "applied_to_resources": 3]])),
                          ("no rules", j(["firewall": ["id": 7, "name": "w", "applied_to": [me]]]))] {
            s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(200, f)]], token: T)
            check("Hetzner firewalls: \(what) is unreadable", err(run { try await make(s).firewalls() }), .unreadable(.hetzner))
        }
        s = Stub(["GET /servers/123": [(200, j(["server": ["id": 123, "status": "running", "public_net": ["ipv4": ["ip": "203.0.113.5"]]]]))]], token: T)
        check("Hetzner firewalls: no list of them is unreadable, not none", err(run { try await make(s).firewalls() }), .unreadable(.hetzner))
        s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(404, j(["error": ["message": "firewall not found"]]))]], token: T)
        check("Hetzner firewalls: one not found", err(run { try await make(s).firewalls() }), .notFound(.hetzner, "firewall not found"))
        s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(200, fwj(7, "w", [rule("in", "tcp", "x")], applied: [me]))]], token: T)
        check("Hetzner firewalls: a port that isn't one", err(run { try await make(s).firewalls() }), .unreadable(.hetzner))
        s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(200, "{\"firewall\": 3}")]], token: T)
        check("Hetzner firewalls: a firewall of another shape", err(run { try await make(s).firewalls() }), .unreadable(.hetzner))

        // open and close
        let fw8 = CloudFirewall(id: "8", name: "alone", others: [], rules: [])
        let kept = #"{"direction":"in","protocol":"tcp","port":"22","source_ips":["0.0.0.0/0","::/0"]}"#
        let wg = #"{"description":"VPN Sync: WireGuard","direction":"in","protocol":"udp","port":"51820","source_ips":["0.0.0.0/0","::/0"]}"#
        let tcpOther = #"{"description":"VPN Sync: other","direction":"in","protocol":"tcp","port":"51820","source_ips":["0.0.0.0/0","::/0"]}"#
        let out = #"{"direction":"out","protocol":"tcp","port":"443","destination_ips":["0.0.0.0/0"]}"#
        s = Stub(["GET /firewalls/8": [(200, f8)], "POST /firewalls/8/actions/set_rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 8000, toPort: 8100, protocol: "udp"), in: fw8, note: "VPN Sync: Reality") })
        check("Hetzner open: requests", s.lines, ["GET /firewalls/8", "POST /firewalls/8/actions/set_rules"])
        let added = #"{"description":"VPN Sync: Reality","direction":"in","protocol":"udp","port":"8000-8100","source_ips":["0.0.0.0/0","::/0"]}"#
        check("Hetzner open: every rule is kept, the new one added", s.reqs[1].body, canon("{\"rules\":[\(kept),\(wg),\(tcpOther),\(out),\(added)]}"))
        s = Stub(["GET /firewalls/8": [(200, f8)], "POST /firewalls/8/actions/set_rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 443, toPort: 443, protocol: "tcp"), in: fw8, note: "VPN Sync: Reality") })
        check("Hetzner open: one port", s.reqs[1].body?.contains("\"port\":\"443\",\"protocol\":\"tcp\"") ?? false, true)
        s = Stub(["GET /firewalls/8": [(200, f8)], "POST /firewalls/8/actions/set_rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).close(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", ours: true), in: fw8) })
        check("Hetzner close: requests", s.lines, ["GET /firewalls/8", "POST /firewalls/8/actions/set_rules"])
        check("Hetzner close: only our rule for that protocol and port goes", s.reqs[1].body, canon("{\"rules\":[\(kept),\(tcpOther),\(out)]}"))
        s = Stub(["GET /firewalls/8": [(200, f8)], "POST /firewalls/8/actions/set_rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).close(PortRule(fromPort: 22, toPort: 22, protocol: "tcp"), in: fw8) })
        check("Hetzner close: a rule that isn't ours stays", s.reqs[1].body, canon("{\"rules\":[\(kept),\(wg),\(tcpOther),\(out)]}"))
        s = Stub(["GET /firewalls/8": [(200, f8)], "POST /firewalls/8/actions/set_rules": [(422, j(["error": ["message": "too many rules"]]))]], token: T)
        check("Hetzner open: the API's reason", err(run { try await make(s).open(PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), in: fw8, note: "x") }), .api(.hetzner, "too many rules"))
        check("Hetzner open: a firewall id that isn't a number", err(run { try await make(s).close(PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), in: CloudFirewall(id: "8/x", name: "", others: [], rules: [])) }), .unreadable(.hetzner))
        check("Hetzner: the header and no token elsewhere", [s.reqs.allSatisfy { $0.auth == "Bearer \(T)" }], [true])

        // set_rules has every other rule back as it was: icmp, esp, gre, a rule out, SSH's
        let fw9 = CloudFirewall(id: "9", name: "odd", others: [], rules: [])
        let odd: [[String: Any]] = [
            ["direction": "in", "protocol": "icmp", "port": NSNull(), "source_ips": ["0.0.0.0/0", "::/0"], "destination_ips": [], "description": "ping"],
            ["direction": "in", "protocol": "esp", "port": NSNull(), "source_ips": ["198.51.100.0/24"], "destination_ips": [], "description": NSNull()],
            ["direction": "in", "protocol": "gre", "port": NSNull(), "source_ips": ["198.51.100.7/32"], "destination_ips": [], "description": NSNull()],
            ["direction": "out", "protocol": "udp", "port": "53", "source_ips": [], "destination_ips": ["9.9.9.9/32", "2620:fe::fe/128"], "description": "dns"],
            ["direction": "in", "protocol": "tcp", "port": "22", "source_ips": ["0.0.0.0/0", "::/0"], "destination_ips": [], "description": NSNull()]]
        let oddBack = [#"{"description":"ping","direction":"in","protocol":"icmp","source_ips":["0.0.0.0/0","::/0"]}"#,
                       #"{"direction":"in","protocol":"esp","source_ips":["198.51.100.0/24"]}"#,
                       #"{"direction":"in","protocol":"gre","source_ips":["198.51.100.7/32"]}"#,
                       #"{"description":"dns","destination_ips":["9.9.9.9/32","2620:fe::fe/128"],"direction":"out","port":"53","protocol":"udp"}"#,
                       #"{"direction":"in","port":"22","protocol":"tcp","source_ips":["0.0.0.0/0","::/0"]}"#].joined(separator: ",")
        let wgAdded = #"{"description":"VPN Sync: WireGuard","direction":"in","port":"51820","protocol":"udp","source_ips":["0.0.0.0/0","::/0"]}"#
        s = Stub(["GET /firewalls/9": [(200, fwj(9, "odd", odd, applied: [me]))], "POST /firewalls/9/actions/set_rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp"), in: fw9, note: "VPN Sync: WireGuard") })
        check("Hetzner open: icmp, esp, gre and a rule out come back as they were", s.reqs.last?.body, canon("{\"rules\":[\(oddBack),\(wgAdded)]}"))
        // a field this doesn't know (one Hetzner added since) isn't dropped from every rule: nothing is written
        let unknown = odd + [["direction": "in", "protocol": "tcp", "port": "80", "source_ips": ["0.0.0.0/0"], "destination_ips": [], "description": NSNull(), "new_field": "x"]]
        let unknownNull = odd + [["direction": "in", "protocol": "tcp", "port": "80", "source_ips": ["0.0.0.0/0"], "destination_ips": [], "description": NSNull(), "new_field": NSNull()]]
        for (what, f, writes) in [("a field it doesn't know", fwj(9, "odd", unknown, applied: [me]), false),
                                  ("no list of rules", j(["firewall": ["id": 9, "name": "odd", "applied_to": [me]]]), false),
                                  ("rules of another shape", j(["firewall": ["id": 9, "name": "odd", "rules": [1, 2], "applied_to": [me]]]), false),
                                  ("a field it doesn't know, but empty", fwj(9, "odd", unknownNull, applied: [me]), true)] {
            for change in ["open", "close"] {
                s = Stub(["GET /firewalls/9": [(200, f)], "POST /firewalls/9/actions/set_rules": [(201, "{}")]], token: T)
                let r: Result<Void, Error> = change == "open"
                    ? run { try await make(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp"), in: fw9, note: "VPN Sync: WireGuard") }
                    : run { try await make(s).close(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp"), in: fw9) }
                check("Hetzner \(change): \(what)", [err(r) == .unreadable(.hetzner), s.lines.contains("POST /firewalls/9/actions/set_rules")], [!writes, writes])
            }
        }
        // a rule put back after a stop has its own sources; a close takes away only the rule with the sources it names
        s = Stub(["GET /firewalls/8": [(200, f8)], "POST /firewalls/8/actions/set_rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["203.0.113.4/32"], ipv6Cidrs: [], firewall: "8", ours: true), in: fw8, note: "VPN Sync: WireGuard") })
        check("Hetzner open: a narrowed rule as it was", s.reqs[1].body?.contains(canon(#"{"description":"VPN Sync: WireGuard","direction":"in","port":"51820","protocol":"udp","source_ips":["203.0.113.4/32"]}"#) + "]") ?? false, true)
        let narrowWG = #"{"description":"VPN Sync: WireGuard","direction":"in","protocol":"udp","port":"51820","source_ips":["203.0.113.4/32"]}"#
        let f8b = fwj(8, "alone", f8rules + [["description": "VPN Sync: WireGuard", "direction": "in", "protocol": "udp", "port": "51820", "source_ips": ["203.0.113.4/32"], "destination_ips": []]], applied: [me])
        s = Stub(["GET /firewalls/8": [(200, f8b)], "POST /firewalls/8/actions/set_rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).close(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["203.0.113.4/32"], ipv6Cidrs: [], firewall: "8", ours: true), in: fw8) })
        check("Hetzner close: only the rule with those sources", s.reqs[1].body, canon("{\"rules\":[\(kept),\(wg),\(tcpOther),\(out)]}"))
        s = Stub(["GET /firewalls/8": [(200, f8b)], "POST /firewalls/8/actions/set_rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).close(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["0.0.0.0/0"], ipv6Cidrs: ["::/0"], firewall: "8", ours: true), in: fw8) })
        check("Hetzner close: and the other one", s.reqs[1].body, canon("{\"rules\":[\(kept),\(tcpOther),\(out),\(narrowWG)]}"))
        s = Stub(["GET /servers/123": [(200, server())], "GET /firewalls/7": [(200, f8b)]], token: T)
        let both = ok(run { try await make(s).firewalls() })
        check("Hetzner: a stop saves both of ours for the port", both.map { FirewallPlan.closable(ServerPort(vpn: "wireguard", proto: "udp", port: 51820), provider: .hetzner, in: $0).map { $0.rule.cidrs ?? [] } },
              [["0.0.0.0/0"], ["203.0.113.4/32"]])
    }

    // MARK: DigitalOcean

    static func digitalOcean() {
        let T = "do_SECRET_token_0123456789abcdef"
        func make(_ s: Stub) -> DigitalOceanServer { DigitalOceanServer(id: "111", token: T, transport: s, retryWait: 0) }
        func droplet(_ status: String = "active", tags: [String] = ["vpn"]) -> String {
            j(["droplet": ["id": 111, "name": "d1", "status": status, "tags": tags,
                           "networks": ["v4": [["type": "private", "ip_address": "10.0.0.2"], ["type": "public", "ip_address": "198.51.100.7"]], "v6": []]]])
        }
        func rule(_ proto: String, _ ports: String, _ addr: [String] = world, action: String? = nil, extra: [String: Any] = [:]) -> [String: Any] {
            var s: [String: Any] = ["addresses": addr]; for (k, v) in extra { s[k] = v }
            var r: [String: Any] = ["protocol": proto, "ports": ports, "sources": s]
            if let action { r["action"] = action }
            return r
        }
        func fw(_ id: String, _ name: String, ids: [Int], tags: [String], _ rules: [[String: Any]]) -> [String: Any] {
            ["id": id, "name": name, "droplet_ids": ids, "tags": tags, "inbound_rules": rules, "outbound_rules": []]
        }
        let a = fw("aaa-1", "alone", ids: [111], tags: [], [rule("tcp", "443"), rule("tcp", "22", ["203.0.113.0/24"]), rule("udp", "8000-9000", action: "deny"),
                                                           rule("icmp", "0"), rule("tcp", "0", ["0.0.0.0/0"])])
        let b = fw("bbb-2", "tagged", ids: [], tags: ["vpn"], [rule("udp", "51820", ["0.0.0.0/0"])])
        let c = fw("ccc-3", "other", ids: [999], tags: [], [rule("tcp", "80")])
        let page2 = "https://api.digitalocean.com/v2/firewalls?page=2&per_page=200"
        let fl1 = j(["firewalls": [a], "links": ["pages": ["next": page2, "last": page2]]]), fl2 = j(["firewalls": [b, c], "links": ["pages": [:]]])
        let dl1 = j(["droplets": [["id": 111, "name": "d1", "tags": ["vpn"]], ["id": 222, "name": "d2", "tags": ["vpn", "x"]]], "links": ["pages": ["next": "https://api.digitalocean.com/v2/droplets?page=2&per_page=200"]]])
        let dl2 = j(["droplets": [["id": 333, "name": "d3", "tags": []]], "links": [:]])

        errors("DigitalOcean", .digitalocean, token: T, getKey: "GET /droplets/111", good: droplet(),
               error: { j(["id": "x", "message": $0]) }, make: make)

        var s = Stub(["GET /droplets/111": [(200, droplet())]], token: T)
        check("DigitalOcean state", ok(run { try await make(s).state() }), CloudInstance(state: "running", ip: "198.51.100.7", staticIP: true))
        check("DigitalOcean state: request", s.lines, ["GET /droplets/111"])
        for (api, word) in [("off", "stopped"), ("new", "pending"), ("archive", "archive")] {
            s = Stub(["GET /droplets/111": [(200, droplet(api))]], token: T)
            check("DigitalOcean state: \(api)", ok(run { try await make(s).state() })?.state, word)
        }
        s = Stub(["GET /droplets/111": [(200, j(["droplet": ["status": "new", "networks": ["v4": [["type": "private", "ip_address": "10.0.0.2"]]]]]))]], token: T)
        check("DigitalOcean state: no public address", ok(run { try await make(s).state() })?.ip, nil)
        check("DigitalOcean: a bad id is never sent", err(run { try await DigitalOceanServer(id: "a", token: T, transport: s).state() }), .unreadable(.digitalocean))

        s = Stub(["POST /droplets/111/actions": [(201, j(["action": ["id": 1]])), (201, "{}")]], token: T)
        _ = ok(run { try await make(s).stop() }); _ = ok(run { try await make(s).start() })
        check("DigitalOcean stop and start", s.lines, ["POST /droplets/111/actions", "POST /droplets/111/actions"])
        check("DigitalOcean stop and start: bodies", s.reqs.map(\.body), [canon(#"{"type":"shutdown"}"#), canon(#"{"type":"power_on"}"#)])

        s = Stub([:], token: T)
        check("DigitalOcean allowance: none, and no request", [ok(run { try await make(s).allowance(now: now) }) == nil, s.reqs.isEmpty], [true, true])

        s = Stub(["GET /droplets/111": [(200, droplet())], "GET /firewalls?per_page=200&page=1": [(200, fl1)], "GET /firewalls?per_page=200&page=2": [(200, fl2)],
                  "GET /droplets?per_page=200&page=1": [(200, dl1)], "GET /droplets?per_page=200&page=2": [(200, dl2)]], token: T)
        let fws = ok(run { try await make(s).firewalls() })!
        check("DigitalOcean firewalls: requests", s.lines, ["GET /droplets/111", "GET /firewalls?per_page=200&page=1", "GET /firewalls?per_page=200&page=2",
                                                            "GET /droplets?per_page=200&page=1", "GET /droplets?per_page=200&page=2"])
        check("DigitalOcean firewalls: those that guard it, by id or by tag", fws.map(\.id), ["aaa-1", "bbb-2"])
        check("DigitalOcean firewalls: others", fws.map(\.others), [[], ["d2"]])
        check("DigitalOcean firewalls: names", fws.map(\.name), ["alone", "tagged"])
        check("DigitalOcean firewalls: rules (tcp and udp, allowed)", fws[0].rules.map { "\($0.protocol) \($0.fromPort)-\($0.toPort)" }, ["tcp 443-443", "tcp 22-22", "tcp 1-65535"])
        check("DigitalOcean firewalls: never ours", fws.flatMap { $0.rules.map(\.ours) }, [nil, nil, nil, nil])
        check("DigitalOcean firewalls: firewall id", fws[1].rules.map(\.firewall), ["bbb-2"])
        check("DigitalOcean firewalls: addresses", [fws[0].rules[0].cidrs ?? [], fws[0].rules[0].ipv6Cidrs ?? [], fws[0].rules[1].cidrs ?? []], [["0.0.0.0/0"], ["::/0"], ["203.0.113.0/24"]])
        s = Stub(["GET /droplets/111": [(200, droplet(tags: []))], "GET /firewalls?per_page=200&page=1": [(200, j(["firewalls": [a, c], "links": [:]]))]], token: T)
        let one = ok(run { try await make(s).firewalls() })
        check("DigitalOcean firewalls: only itself, no list of droplets", [one?.count ?? 0, s.reqs.count, one?.first?.others.count ?? -1], [1, 2, 0])
        s = Stub(["GET /droplets/111": [(200, droplet(tags: []))], "GET /firewalls?per_page=200&page=1": [(200, j(["firewalls": [c], "links": [:]]))]], token: T)
        check("DigitalOcean firewalls: none", ok(run { try await make(s).firewalls() })?.count, 0)
        s = Stub(["GET /droplets/111": [(200, droplet(tags: []))], "GET /firewalls?per_page=200&page=1": [(200, j(["firewalls": [fw("z", "z", ids: [111, 5], tags: [], [])], "links": [:]]))],
                  "GET /droplets?per_page=200&page=1": [(200, dl2)]], token: T)
        check("DigitalOcean firewalls: a droplet not listed has its id", ok(run { try await make(s).firewalls() })?.first?.others, ["5"])
        s = Stub(["GET /droplets/111": [(200, droplet())], "GET /firewalls?per_page=200&page=1": [(200, j(["links": [:]]))]], token: T)
        check("DigitalOcean firewalls: a list of another shape", err(run { try await make(s).firewalls() }), .unreadable(.digitalocean))
        // droplets, tags or rules that can't be read aren't "none"
        for (what, f) in [("droplet ids", ["id": "z", "name": "z", "droplet_ids": "111", "tags": [], "inbound_rules": []] as [String: Any]),
                          ("tags", ["id": "z", "name": "z", "droplet_ids": [111], "tags": 3, "inbound_rules": []]),
                          ("rules", ["id": "z", "name": "z", "droplet_ids": [111], "tags": [], "inbound_rules": ["x"]])] {
            s = Stub(["GET /droplets/111": [(200, droplet(tags: []))], "GET /firewalls?per_page=200&page=1": [(200, j(["firewalls": [f], "links": [:]]))],
                      "GET /droplets?per_page=200&page=1": [(200, dl2)]], token: T)
            check("DigitalOcean firewalls: \(what) of another shape", err(run { try await make(s).firewalls() }), .unreadable(.digitalocean))
        }
        s = Stub(["GET /droplets/111": [(200, droplet(tags: []))], "GET /firewalls?per_page=200&page=1": [(200, j(["firewalls": [fw("z", "z", ids: [111], tags: [], [rule("udp", "51820", [], extra: ["tags": ["office"]])])], "links": [:]]))]], token: T)
        let tagOnly = ok(run { try await make(s).firewalls() })
        check("DigitalOcean firewalls: a rule only for a tag lets nobody else in", tagOnly.map { FirewallPlan.opening(ServerPort(vpn: "wireguard", proto: "udp", port: 51820), in: $0) }, tagOnly.map { .restricted($0[0]) })

        // open and close
        let f = CloudFirewall(id: "aaa-1", name: "alone", others: [], rules: [])
        s = Stub(["POST /firewalls/aaa-1/rules": [(204, ""), (204, "")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp"), in: f, note: "VPN Sync: WireGuard") })
        _ = ok(run { try await make(s).open(PortRule(fromPort: 8000, toPort: 8100, protocol: "tcp"), in: f, note: "VPN Sync: Reality") })
        check("DigitalOcean open: requests", s.lines, ["POST /firewalls/aaa-1/rules", "POST /firewalls/aaa-1/rules"])
        check("DigitalOcean open: bodies, no note (it has no room)", s.reqs.map(\.body), [
            canon(#"{"inbound_rules":[{"protocol":"udp","ports":"51820","sources":{"addresses":["0.0.0.0/0","::/0"]}}]}"#),
            canon(#"{"inbound_rules":[{"protocol":"tcp","ports":"8000-8100","sources":{"addresses":["0.0.0.0/0","::/0"]}}]}"#)])
        s = Stub(["POST /firewalls/aaa-1/rules": [(204, "")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["0.0.0.0/0"], ipv6Cidrs: []), in: f, note: "VPN Sync: WireGuard") })
        check("DigitalOcean open: the rule's own sources (IPv4 only, beside a rule for all of IPv6)", s.reqs.map(\.body),
              [canon(#"{"inbound_rules":[{"protocol":"udp","ports":"51820","sources":{"addresses":["0.0.0.0/0"]}}]}"#)])
        let d = fw("ddd-4", "d", ids: [111], tags: [], [rule("tcp", "443"), rule("tcp", "0", action: "allow"), rule("tcp", "8080", [], extra: ["droplet_ids": [5]]), rule("tcp", "9090", [], extra: ["tags": ["web"]])])
        s = Stub(["GET /firewalls/ddd-4": [(200, j(["firewall": d]))], "DELETE /firewalls/ddd-4/rules": [(204, "")]], token: T)
        let fd = CloudFirewall(id: "ddd-4", name: "d", others: [], rules: [])
        _ = ok(run { try await make(s).close(PortRule(fromPort: 443, toPort: 443, protocol: "tcp"), in: fd) })
        check("DigitalOcean close: the rule as the firewall has it", s.lines, ["GET /firewalls/ddd-4", "DELETE /firewalls/ddd-4/rules"])
        check("DigitalOcean close: body", s.reqs[1].body, canon(#"{"inbound_rules":[{"protocol":"tcp","ports":"443","sources":{"addresses":["0.0.0.0/0","::/0"]}}]}"#))
        s = Stub(["GET /firewalls/ddd-4": [(200, j(["firewall": d]))], "DELETE /firewalls/ddd-4/rules": [(204, "")]], token: T)
        _ = ok(run { try await make(s).close(PortRule(fromPort: 1, toPort: 65535, protocol: "tcp"), in: fd) })
        check("DigitalOcean close: all ports as the API wrote them, with its action", s.reqs[1].body,
              canon(#"{"inbound_rules":[{"protocol":"tcp","ports":"0","action":"allow","sources":{"addresses":["0.0.0.0/0","::/0"]}}]}"#))
        for port in [8080, 9090] {
            s = Stub(["GET /firewalls/ddd-4": [(200, j(["firewall": d]))], "DELETE /firewalls/ddd-4/rules": [(204, "")]], token: T)
            check("DigitalOcean close: sources that aren't addresses (\(port)) can't be named", err(run { try await make(s).close(PortRule(fromPort: port, toPort: port, protocol: "tcp"), in: fd) }), .unreadable(.digitalocean))
            check("DigitalOcean close: and nothing is deleted (\(port))", s.lines, ["GET /firewalls/ddd-4"])
        }
        s = Stub(["GET /firewalls/ddd-4": [(200, j(["firewall": d]))]], token: T)
        check("DigitalOcean close: a rule that is gone", err(run { try await make(s).close(PortRule(fromPort: 2222, toPort: 2222, protocol: "tcp"), in: fd) }), .notFound(.digitalocean, "rule"))
        check("DigitalOcean close: a firewall id with a slash", err(run { try await make(s).close(PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), in: CloudFirewall(id: "a/b", name: "", others: [], rules: [])) }), .unreadable(.digitalocean))
    }

    // MARK: Vultr

    static func vultr() {
        let T = "vu_SECRET_token_0123456789ABCDEF"
        let id = "cb676a46-66fd-4dfb-b839-443f2e6c0b60", other = "11111111-2222-4333-8444-555555555555", third = "66666666-7777-4888-8999-000000000000"
        let grp = "1b4f2c3d-0000-4000-8000-000000000001"
        func make(_ s: Stub) -> VultrServer { VultrServer(id: id, token: T, transport: s, retryWait: 0) }
        func inst(_ status: String = "active", power: String = "running", ip: String = "192.0.2.9", group: String = grp, gb: Int = 1000) -> String {
            j(["instance": ["id": id, "status": status, "power_status": power, "server_status": "ok", "main_ip": ip, "firewall_group_id": group, "allowed_bandwidth": gb, "label": "me"]])
        }
        func r(_ rid: Int, _ type: String, _ proto: String, _ port: String, notes: String = "", action: String = "accept") -> [String: Any] {
            ["id": rid, "ip_type": type, "protocol": proto, "port": port, "subnet": type == "v4" ? "0.0.0.0" : "::", "subnet_size": 0, "source": "", "action": action, "notes": notes]
        }
        let rules1 = j(["firewall_rules": [r(1, "v4", "tcp", "22"), r(2, "v6", "tcp", "22"), r(3, "v4", "udp", "51820", notes: "VPN Sync: WireGuard")],
                        "meta": ["total": 7, "links": ["next": "NEXT==", "prev": ""]]])
        let rules2 = j(["firewall_rules": [r(4, "v6", "udp", "51820", notes: "VPN Sync: WireGuard"), r(5, "v4", "TCP", "8000:8100"), r(6, "v4", "icmp", ""),
                                           r(7, "v4", "tcp", "9", action: "drop")], "meta": ["links": ["next": "", "prev": "x"]]])
        let rkey1 = "GET /firewalls/\(grp)/rules?per_page=500", rkey2 = "GET /firewalls/\(grp)/rules?per_page=500&cursor=NEXT%3D%3D"
        let group = j(["firewall_group": ["id": grp, "description": "vpn group", "instance_count": 3]])
        let list = j(["instances": [["id": id, "label": "me", "firewall_group_id": grp], ["id": other, "label": "osaka", "firewall_group_id": grp],
                                    ["id": third, "label": "", "hostname": "x", "firewall_group_id": "elsewhere"]], "meta": ["links": ["next": ""]]])

        errors("Vultr", .vultr, token: T, getKey: "GET /instances/\(id)", good: inst(), error: { j(["error": $0, "status": 500]) }, make: make)

        var s = Stub(["GET /instances/\(id)": [(200, inst())]], token: T)
        check("Vultr state", ok(run { try await make(s).state() }), CloudInstance(state: "running", ip: "192.0.2.9", staticIP: true))
        check("Vultr state: request", s.lines, ["GET /instances/\(id)"])
        for (status, power, word) in [("pending", "running", "pending"), ("resizing", "running", "pending"), ("active", "stopped", "stopped"),
                                      ("installingbooting", "running", "installingbooting"), ("active", "starting", "active")] {
            s = Stub(["GET /instances/\(id)": [(200, inst(status, power: power))]], token: T)
            check("Vultr state: \(status) \(power)", ok(run { try await make(s).state() })?.state, word)
        }
        s = Stub(["GET /instances/\(id)": [(200, inst(ip: "0.0.0.0"))]], token: T)
        check("Vultr state: no address yet", ok(run { try await make(s).state() })?.ip, nil)
        check("Vultr: a bad id is never sent", err(run { try await VultrServer(id: "x/../y", token: T, transport: s).state() }), .unreadable(.vultr))

        s = Stub(["POST /instances/\(id)/halt": [(204, "")], "POST /instances/\(id)/start": [(204, "")]], token: T)
        _ = ok(run { try await make(s).stop() }); _ = ok(run { try await make(s).start() })
        check("Vultr stop and start", s.lines, ["POST /instances/\(id)/halt", "POST /instances/\(id)/start"])

        // allowance: bytes a day
        func day(_ i: Int, _ o: Int) -> [String: Any] { ["incoming_bytes": i, "outgoing_bytes": o] }
        let bw = j(["bandwidth": ["2026-11-29": day(5, 100), "2026-12-01": day(10, 1000), "2026-12-08": day(20, 2000), "2026-12-09": day(30, 3000), "2026-12-10": day(40, 4000)]])
        s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /instances/\(id)/bandwidth": [(200, bw)]], token: T)
        let a = ok(run { try await make(s).allowance(now: now) })!
        check("Vultr allowance: requests", s.lines, ["GET /instances/\(id)", "GET /instances/\(id)/bandwidth"])
        check("Vultr allowance: month's data (not November's)", [a.allowanceGB, Double(a.inBytes), Double(a.outBytes)], [1000, 100, 10000])
        check("Vultr allowance: rate over the last days", a.rate, 46)      // 9000 B out since Dec 2 12:00, over 7 days and a day
        check("Vultr allowance: only out, the month", [a.outOnly, a.monthEnd == DataAllowance.month(now).end, a.updated == now], [true, true, true])
        s = Stub(["GET /instances/\(id)": [(200, inst(gb: 0))]], token: T)
        check("Vultr allowance: none, no bandwidth asked", "\(ok(run { try await make(s).allowance(now: now) }) == nil) \(s.reqs.count)", "true 1")
        s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /instances/\(id)/bandwidth": [(200, j(["bandwidth": ["soon": day(1, 1)]]))]], token: T)
        check("Vultr allowance: a day that isn't one", err(run { try await make(s).allowance(now: now) }), .unreadable(.vultr))
        s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /instances/\(id)/bandwidth": [(200, "{}")]], token: T)
        check("Vultr allowance: no bandwidth", err(run { try await make(s).allowance(now: now) }), .unreadable(.vultr))

        // firewalls
        s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /firewalls/\(grp)": [(200, group)], rkey1: [(200, rules1)], rkey2: [(200, rules2)],
                  "GET /instances?per_page=500": [(200, list)]], token: T)
        let fws = ok(run { try await make(s).firewalls() })!
        check("Vultr firewalls: requests", s.lines, ["GET /instances/\(id)", "GET /firewalls/\(grp)", "GET /firewalls/\(grp)/rules?per_page=500",
                                                     "GET /firewalls/\(grp)/rules?per_page=500&cursor=NEXT%3D%3D", "GET /instances?per_page=500"])
        check("Vultr firewalls: the group", "\(fws.count) \(fws.first?.id ?? "") \(fws.first?.name ?? "")", "1 \(grp) vpn group")
        check("Vultr firewalls: others, and how many weren't found", fws.first?.others, ["osaka", "1 more"])
        let rs = fws.first?.rules ?? []
        check("Vultr firewalls: IPv4 and IPv6 are one rule", rs.map { "\($0.protocol) \($0.fromPort)-\($0.toPort)" }, ["tcp 22-22", "udp 51820-51820", "tcp 8000-8100"])
        check("Vultr firewalls: both ids", rs.map(\.ids), [["1", "2"], ["3", "4"], ["5"]])
        check("Vultr firewalls: ours", rs.map(\.ours), [false, true, false])
        check("Vultr firewalls: firewall id", rs.map(\.firewall), [grp, grp, grp])
        check("Vultr firewalls: sources", [rs[0].cidrs ?? [], rs[0].ipv6Cidrs ?? [], rs[2].ipv6Cidrs ?? []], [["0.0.0.0/0"], ["::/0"], []])
        s = Stub(["GET /instances/\(id)": [(200, inst(group: ""))]], token: T)
        check("Vultr firewalls: none", [ok(run { try await make(s).firewalls() })?.count, s.reqs.count], [0, 1])
        s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /firewalls/\(grp)": [(200, j(["firewall_group": ["id": grp, "description": "", "instance_count": 1]]))],
                  rkey1: [(200, rules2)]], token: T)
        let single = ok(run { try await make(s).firewalls() })?.first
        check("Vultr firewalls: alone, no list of instances", "\(s.reqs.count) \(single?.others.count ?? -1) \(single?.name == grp)", "3 0 true")
        s = Stub(["GET /instances/\(id)": [(200, inst(group: "../x"))]], token: T)
        check("Vultr firewalls: an odd group id", err(run { try await make(s).firewalls() }), .unreadable(.vultr))
        s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /firewalls/\(grp)": [(200, group)], rkey1: [(200, j(["firewall_rules": [r(1, "v4", "tcp", "x")], "meta": [:]]))]], token: T)
        check("Vultr firewalls: a port that isn't one", err(run { try await make(s).firewalls() }), .unreadable(.vultr))
        s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /firewalls/\(grp)": [(200, group)], rkey1: [(200, j(["firewall_rules": [r(1, "v4", "tcp", "22")], "meta": ["links": ["next": "SAME"]]]))],
                  "GET /firewalls/\(grp)/rules?per_page=500&cursor=SAME": [(200, j(["firewall_rules": [r(2, "v6", "tcp", "22")], "meta": ["links": ["next": "SAME"]]]))],
                  "GET /instances?per_page=500": [(200, list)]], token: T)
        check("Vultr firewalls: a cursor that comes round again ends the list", [ok(run { try await make(s).firewalls() })?.first?.rules.count, s.reqs.count], [1, 5])
        // how many instances share the group, unread, isn't "only this one"
        for (what, count) in [("missing", nil), ("null", NSNull() as Any)] as [(String, Any?)] {
            var g: [String: Any] = ["id": grp, "description": "vpn group"]
            if let count { g["instance_count"] = count }
            s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /firewalls/\(grp)": [(200, j(["firewall_group": g]))], rkey1: [(200, rules2)]], token: T)
            check("Vultr firewalls: instance_count \(what) is unreadable", err(run { try await make(s).firewalls() }), .unreadable(.vultr))
        }
        s = Stub(["GET /instances/\(id)": [(200, j(["instance": ["id": id, "status": "active"]]))]], token: T)
        check("Vultr firewalls: no firewall_group_id is unreadable, not none", err(run { try await make(s).firewalls() }), .unreadable(.vultr))
        s = Stub(["GET /instances/\(id)": [(200, j(["instance": ["id": id, "firewall_group_id": NSNull()]]))]], token: T)
        check("Vultr firewalls: a null group is none", ok(run { try await make(s).firewalls() })?.count, 0)
        // a rule for "cloudflare" (or a load balancer) lets only those in
        var cf = r(9, "v4", "udp", "51820", notes: "VPN Sync: WireGuard"); cf["source"] = "cloudflare"; cf["subnet"] = ""; cf["subnet_size"] = 0
        s = Stub(["GET /instances/\(id)": [(200, inst())], "GET /firewalls/\(grp)": [(200, j(["firewall_group": ["id": grp, "description": "", "instance_count": 1]]))],
                  rkey1: [(200, j(["firewall_rules": [cf], "meta": [:]]))]], token: T)
        let cfw = ok(run { try await make(s).firewalls() })
        check("Vultr firewalls: its source is kept", cfw?.first?.rules.first?.cidrs, ["source:cloudflare"])
        check("Vultr firewalls: and it is the owner's narrowing", cfw.map { FirewallPlan.opening(ServerPort(vpn: "wireguard", proto: "udp", port: 51820), in: $0) }, cfw.map { .restricted($0[0]) })
        check("Vultr firewalls: and isn't taken away", cfw.map { FirewallPlan.closable(ServerPort(vpn: "wireguard", proto: "udp", port: 51820), provider: .vultr, in: $0).count }, 0)

        // open and close
        let f = CloudFirewall(id: grp, name: "vpn group", others: [], rules: [])
        s = Stub(["POST /firewalls/\(grp)/rules": [(201, j(["firewall_rule": ["id": 8]])), (201, j(["firewall_rule": ["id": 9]]))]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp"), in: f, note: "VPN Sync: WireGuard") })
        check("Vultr open: one rule for IPv4, one for IPv6", s.lines, ["POST /firewalls/\(grp)/rules", "POST /firewalls/\(grp)/rules"])
        check("Vultr open: bodies", s.reqs.map(\.body), [
            canon(#"{"ip_type":"v4","protocol":"udp","subnet":"0.0.0.0","subnet_size":0,"port":"51820","notes":"VPN Sync: WireGuard"}"#),
            canon(#"{"ip_type":"v6","protocol":"udp","subnet":"::","subnet_size":0,"port":"51820","notes":"VPN Sync: WireGuard"}"#)])
        s = Stub(["POST /firewalls/\(grp)/rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 8000, toPort: 8100, protocol: "tcp"), in: f, note: "VPN Sync: Reality") })
        check("Vultr open: a range has a colon", s.reqs.map { $0.body?.contains("\"port\":\"8000:8100\"") ?? false }, [true, true])
        s = Stub(["POST /firewalls/\(grp)/rules": [(201, "{}"), (400, j(["error": "Invalid subnet", "status": 400]))]], token: T)
        check("Vultr open: IPv6 that fails is told", err(run { try await make(s).open(PortRule(fromPort: 22, toPort: 22, protocol: "tcp"), in: f, note: "x") }), .api(.vultr, "Invalid subnet"))
        // a rule put back as it was (an office's address), the half that is missing only, never "source:…"
        s = Stub(["POST /firewalls/\(grp)/rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["203.0.113.4/32"], ipv6Cidrs: ["2001:db8::/48"], ours: true), in: f, note: "VPN Sync: WireGuard") })
        check("Vultr open: a narrowed rule with its own sources", s.reqs.map(\.body), [
            canon(#"{"ip_type":"v4","protocol":"udp","subnet":"203.0.113.4","subnet_size":32,"port":"51820","notes":"VPN Sync: WireGuard"}"#),
            canon(#"{"ip_type":"v6","protocol":"udp","subnet":"2001:db8::","subnet_size":48,"port":"51820","notes":"VPN Sync: WireGuard"}"#)])
        s = Stub(["POST /firewalls/\(grp)/rules": [(201, "{}")]], token: T)
        _ = ok(run { try await make(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["0.0.0.0/0"], ipv6Cidrs: []), in: f, note: "VPN Sync: WireGuard") })
        check("Vultr open: IPv4 only, where IPv6 is open already", s.reqs.map(\.body), [canon(#"{"ip_type":"v4","protocol":"udp","subnet":"0.0.0.0","subnet_size":0,"port":"51820","notes":"VPN Sync: WireGuard"}"#)])
        s = Stub(["POST /firewalls/\(grp)/rules": [(201, "{}")]], token: T)
        check("Vultr open: a source it can't write", err(run { try await make(s).open(PortRule(fromPort: 1, toPort: 1, protocol: "udp", cidrs: ["0.0.0.0/0", "source:cloudflare"]), in: f, note: "x") }), .unreadable(.vultr))
        check("Vultr open: and nothing was sent", s.reqs.count, 0)
        s = Stub(["DELETE /firewalls/\(grp)/rules/3": [(204, "")], "DELETE /firewalls/\(grp)/rules/4": [(204, "")]], token: T)
        _ = ok(run { try await make(s).close(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", firewall: grp, ours: true, ids: ["3", "4"]), in: f) })
        check("Vultr close: each id", s.lines, ["DELETE /firewalls/\(grp)/rules/3", "DELETE /firewalls/\(grp)/rules/4"])
        check("Vultr close: no ids", err(run { try await make(s).close(PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), in: f) }), .unreadable(.vultr))
        check("Vultr close: an id that isn't a number", err(run { try await make(s).close(PortRule(fromPort: 1, toPort: 1, protocol: "tcp", ids: ["3/../x"]), in: f) }), .unreadable(.vultr))
        check("Vultr close: a group that isn't one", err(run { try await make(s).close(PortRule(fromPort: 1, toPort: 1, protocol: "tcp", ids: ["3"]), in: CloudFirewall(id: "../x", name: "", others: [], rules: [])) }), .unreadable(.vultr))
        check("the token was only in Authorization headers", [Stub.tokenLeaks, Stub.wrongAuth, Stub.unexpected, Stub.total > 0 ? 1 : 0], [0, 0, 0, 1])
    }

    // MARK: Tencent Cloud and Alibaba Cloud (a key pair, signed requests)

    /// A stand-in for their APIs: answers by the action in the request's header (X-TC-Action, x-acs-action), a repeated
    /// action gets the next answer (the last one stays), every request is written down, and each is checked: the key's
    /// secret in no address, header or body, the key's id in the Authorization header, and that header the one the signer
    /// makes for what was sent (the time and the nonce are fixed).
    final class KeyedStub: CloudTransport {
        struct Req { var action: String; var url: URL; var headers: [String: String]; var body: String?; var json: [String: Any]; var query: [String: String] }
        var table: [String: [(Int, String)]]
        var reqs: [Req] = []
        let provider: CloudProvider, key: KeyedKey
        static var secretLeaks = 0, badSignature = 0, unexpected = 0, total = 0
        static let at = 1_800_000_000, nonce = "00112233445566778899aabbccddeeff"
        init(_ p: CloudProvider, _ table: [String: [(Int, String)]], key: KeyedKey) { provider = p; self.table = table; self.key = key }
        var actions: [String] { reqs.map(\.action) }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!, h = request.allHTTPHeaderFields ?? [:]
            let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
            let action = provider == .huawei ? "\(request.httpMethod ?? "?") \(url.path)" : (provider == .tencent ? h["X-TC-Action"] : h["x-acs-action"]) ?? "?"
            var query: [String: String] = [:]
            for i in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { query[i.name] = i.value ?? "" }
            let json = (body.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]) ?? [:]
            reqs.append(Req(action: action, url: url, headers: h, body: body, json: json, query: query))
            KeyedStub.total += 1
            if (url.absoluteString + (body ?? "") + h.values.joined(separator: "\n")).contains(key.secret) { KeyedStub.secretLeaks += 1 }
            var again: SignedRequest?
            if provider == .tencent, let b = body {
                again = KeyedSigning.tencent(host: url.host!, region: h["X-TC-Region"] ?? "", action: action, body: b, key: key, at: Int(h["X-TC-Timestamp"] ?? "") ?? 0)
            } else if provider == .alibaba {
                again = KeyedSigning.alibaba(host: url.host!, action: action, params: query, key: key, at: KeyedStub.at, nonce: KeyedStub.nonce)
                if body != nil || h["Content-Type"] != nil || request.httpMethod != "POST" { KeyedStub.badSignature += 1 }
            }
            if provider == .huawei {
                again = KeyedSigning.huawei(host: url.host!, method: request.httpMethod ?? "", path: url.path, query: query, body: body ?? "", project: h["X-Project-Id"] ?? "", key: key, at: KeyedStub.at)
                if h["X-Sdk-Date"] == nil || h["Content-Type"] != "application/json" { KeyedStub.badSignature += 1 }
            }
            if again?.headers.first(where: { $0.0 == "Authorization" })?.1 != h["Authorization"] || !(h["Authorization"] ?? "").contains(key.id) { KeyedStub.badSignature += 1 }
            var answer = (404, "{\"Code\":\"NoStub\"}")
            if let seq = table[action], let first = seq.first {
                answer = first
                if seq.count > 1 { table[action] = Array(seq.dropFirst()) }
            } else { KeyedStub.unexpected += 1; print("     (no answer for \(action))") }
            return (Data(answer.1.utf8), HTTPURLResponse(url: url, statusCode: answer.0, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
    }

    static func keyed() {
        // the providers' own published examples (the same two as tests/test_cli.py's; Tencent's with a key of ours, as its
        // page's key is taken for a real one by GitHub's secret scanning: its published signature was reproduced with it)
        let tcBody = "{\"Limit\": 1, \"Filters\": [{\"Values\": [\"\\u672a\\u547d\\u540d\"], \"Name\": \"instance-name\"}]}"
        let tc = KeyedSigning.tencent(host: "cvm.tencentcloudapi.com", region: "ap-guangzhou", action: "DescribeInstances", body: tcBody,
                                      key: KeyedKey(id: "VPNSYNCTESTKEYID0000000001", secret: "TestSecretKey0000000000000000000001"), at: 1551113065)
        let auth = { (r: SignedRequest?) in r?.headers.first { $0.0 == "Authorization" }?.1 }
        check("Tencent: the signature of its page's request", auth(tc), "TC3-HMAC-SHA256 Credential=VPNSYNCTESTKEYID0000000001/2019-02-25/cvm/tc3_request, SignedHeaders=content-type;host, Signature=8d299437e29f0f85bf51e77173304d2d90c89560c5cc0b19635547364fc4cab0")
        check("Tencent: where, what, and the headers", [tc?.url.absoluteString, tc.flatMap { $0.body.map { String(decoding: $0, as: UTF8.self) } }], ["https://cvm.tencentcloudapi.com/", tcBody])
        check("Tencent: the headers", tc?.headers.filter { $0.0 != "Authorization" }.map { "\($0.0): \($0.1)" },
              ["Content-Type: application/json; charset=utf-8", "X-TC-Action: DescribeInstances", "X-TC-Version: 2020-03-24", "X-TC-Timestamp: 1551113065", "X-TC-Region: ap-guangzhou"])
        let al = KeyedSigning.alibaba(host: "ecs.cn-shanghai.aliyuncs.com", action: "RunInstances", version: "2014-05-26",
                                      params: ["RegionId": "cn-shanghai", "ImageId": "win2019_1809_x64_dtc_zh-cn_40G_alibase_20230811.vhd"],
                                      key: KeyedKey(id: "YourAccessKeyId", secret: "YourAccessKeySecret"), at: 1698315752, nonce: "3156853299f313e23d1673dc12e1703d")
        check("Alibaba's published signature", auth(al), "ACS3-HMAC-SHA256 Credential=YourAccessKeyId,SignedHeaders=host;x-acs-action;x-acs-content-sha256;x-acs-date;x-acs-signature-nonce;x-acs-version,Signature=06563a9e1b43f5dfe96b81484da74bceab24a1d853912eee15083a6f0f3283c0")
        check("Alibaba: the address, no body", [al?.url.absoluteString, al?.body == nil ? "none" : "a body"], ["https://ecs.cn-shanghai.aliyuncs.com/?ImageId=win2019_1809_x64_dtc_zh-cn_40G_alibase_20230811.vhd&RegionId=cn-shanghai", "none"])
        check("Alibaba: no Content-Type", al?.headers.contains { $0.0.lowercased() == "content-type" }, false)
        check("neither secret is in what the signers make", [tc, al].allSatisfy { r in
            !(r!.url.absoluteString + r!.headers.map(\.1).joined() + (r!.body.map { String(decoding: $0, as: UTF8.self) } ?? "")).contains("SecretKey") && !r!.headers.map(\.1).joined().contains("TestSecretKey0000000000000000000001")
                && !r!.headers.map(\.1).joined().contains("YourAccessKeySecret") }, true)
        check("encoding: reserved characters and UTF-8", [KeyedSigning.encode("a b*c~d-e_f.g/h"), KeyedSigning.encode("é")], ["a%20b%2Ac~d-e_f.g%2Fh", "%C3%A9"])

        // the key as one string
        let kid = "TESTtencentexample0001", ksecret = "SECRETtencent0123456789abcdef"
        check("a key: split at the first colon", KeyedKey.parse("\(kid):\(ksecret)"), KeyedKey(id: kid, secret: ksecret))
        for (what, t) in [("no colon", kid + ksecret), ("a short id", "short:\(ksecret)"), ("a short secret", "\(kid):short"), ("a colon in the secret", "\(kid):\(ksecret):x"),
                          ("a space", "\(kid):\(ksecret) "), ("nothing", ""), ("an id with a dash", "AKID-tencentexample0001:\(ksecret)"), ("a long secret", "\(kid):" + String(repeating: "a", count: 101))] {
            check("not a key: \(what)", KeyedKey.parse(t) == nil, true)
        }

        // providers, ids, regions
        let tid = "ap-singapore:lhins-abc12345", aid = "ap-southeast-1:0123456789abcdef0123456789abcdef", hid = "ap-southeast-1:cb676a46-66fd-4dfb-b839-443f2e6c0b60"
        for (p, good, bad) in [(CloudProvider.tencent, tid, "lhins-abc12345"), (.alibaba, aid, "0123456789abcdef0123456789abcdef"), (.huawei, hid, "cb676a46-66fd-4dfb-b839-443f2e6c0b60")] {
            check("\(p.label): an id", p.isValidID(good), true); check("\(p.label): an id with no region", p.isValidID(bad), false)
            check("\(p.label): a bad region", p.isValidID("Ap-singapore:" + good.split(separator: ":")[1]), false)
            check("\(p.label): a path in the region", p.isValidID("ap-x/../y:" + good.split(separator: ":")[1]), false)
            check("\(p.label): a path in the id", p.isValidID(good + "/../x"), false)
            check("\(p.label): another provider's id", p.isValidID("ap-singapore:42"), false)
            check("\(p.label): keyed", p.isKeyed, true)
            check("of: \(p.label)", CloudProvider.of(provider: p.rawValue, id: good, region: nil), p)
            check("of: \(p.label) with a bad id", CloudProvider.of(provider: p.rawValue, id: bad, region: nil), nil)
        }
        check("the others are not keyed", CloudProvider.allCases.filter { !$0.isKeyed }, [.lightsail, .hetzner, .digitalocean, .vultr])
        check("a region of the shapes", ["ap-singapore", "cn-hangzhou", "us-west-1", "ap-southeast-1", "na-siliconvalley", "eu-central-1"].map(CloudProvider.isValidKeyedRegion), Array(repeating: true, count: 6))
        check("not regions", ["", "x", "AP-singapore", "ap_singapore", "ap-", "ap-singapore\n", "ap-sing.apore", "ap-a-b-c-d", "abcde-sg"].map(CloudProvider.isValidKeyedRegion), Array(repeating: false, count: 9))
        check("labels", [CloudProvider.tencent, .alibaba, .huawei].map(\.label), ["Tencent Cloud", "Alibaba Cloud", "Huawei Cloud"])
        check("keeps its address", [CloudProvider.tencent, .alibaba, .huawei].map(\.keepsAddress), [true, true, true])
        check("an allowance", [CloudProvider.tencent, .alibaba, .huawei].map(\.hasAllowance), [true, true, false])
        check("data out only", [CloudProvider.tencent, .alibaba, .huawei].map(\.countsOutOnly), [true, true, false])
        check("tokens", CloudProvider.withTokens, [.hetzner, .digitalocean, .vultr, .tencent, .alibaba, .huawei])
        check("console: Tencent", CloudProvider.tencent.consoleURL(id: tid, region: nil)?.absoluteString, "https://console.tencentcloud.com/lighthouse/instance/index")
        check("console: Alibaba", CloudProvider.alibaba.consoleURL(id: aid, region: nil)?.absoluteString, "https://swasnext.console.alibabacloud.com/servers/ap-southeast-1/0123456789abcdef0123456789abcdef")
        check("console: Alibaba, a bad id", CloudProvider.alibaba.consoleURL(id: "../x", region: nil) == nil, true)
        check("console: Huawei", CloudProvider.huawei.consoleURL(id: hid, region: nil)?.absoluteString, "https://console-intl.huaweicloud.com/")
        let akey = "TESTalibabaexample01", asecret = "AlibabaSecret0123456789abcdefgh"
        check("the clients", [CloudServers.make(.tencent, id: tid, region: nil, aws: nil, token: "\(kid):\(ksecret)") is TencentServer,
                              CloudServers.make(.alibaba, id: aid, region: nil, aws: nil, token: "\(akey):\(asecret)") is AlibabaServer], [true, true])
        check("a client for Huawei", CloudServers.make(.huawei, id: hid, region: nil, aws: nil, token: "\(kid):\(ksecret)") is HuaweiServer, true)
        check("no client: a token that isn't a key", [CloudServers.make(.tencent, id: tid, region: nil, aws: nil, token: ksecret) == nil, CloudServers.make(.tencent, id: tid, region: nil, aws: nil, token: nil) == nil,
                                                    CloudServers.make(.alibaba, id: aid, region: nil, aws: nil, token: "short:short") == nil], [true, true, true])
        check("no client: a bad id", [CloudServers.make(.tencent, id: "lhins-abc12345", region: nil, aws: nil, token: "\(kid):\(ksecret)") == nil, CloudServers.make(.alibaba, id: "ap-southeast-1:../x", region: nil, aws: nil, token: "\(akey):\(asecret)") == nil], [true, true])
        // an older app: a bundle with these providers' entries
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let server = ExportedServer(name: "tokyo", host: "203.0.113.5", user: "ubuntu", port: 22, jump: nil, privateIP: nil, lastIP: nil, hostKey: "ssh-ed25519 AAAA", key: "KEY", provider: "tencent", providerID: tid)
        let tokens = ["tencent": "\(kid):\(ksecret)", "hetzner": "hz-token", "linode": "future-token"]
        let sealed = try? ServerBundle.seal([server], tokens: tokens, passphrase: "ABCD-EFGH-JKLM-NPQR")
        let opened = sealed.flatMap { try? ServerBundle.open($0, passphrase: "ABCD-EFGH-JKLM-NPQR") }
        check("a bundle with a Tencent token and server opens", [opened?.servers.first?.provider, opened?.servers.first?.providerID, opened?.tokens?["tencent"]], ["tencent", tid, "\(kid):\(ksecret)"])
        check("and the format is as it was", (sealed.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["version"] as? Int, 1)
        check("the apps take the providers they know, from the tokens", CloudProvider.withTokens.compactMap { p in opened?.tokens?[p.rawValue].map { _ in p } }, [.hetzner, .tencent])
        check("a provider it doesn't know is no provider, with an id or without", [CloudProvider.of(provider: "linode", id: "42", region: nil), CloudProvider.of(provider: "linode", id: tid, region: nil), CloudProvider(rawValue: "linode")], [nil, nil, nil])
        // (an older app: the server's provider is a word it doesn't know, the tokens are a map it reads by the words it knows)
        let old = try? dec.decode(OldPayload.self, from: enc.encode(ServerBundle.Payload(exported: date, servers: [server], aws: nil, tokens: tokens)))
        check("an older app reads the file with those entries", [old?.servers.first?.name, old?.servers.first?.host], ["tokyo", "203.0.113.5"])
        let oldWords = ["lightsail", "hetzner", "digitalocean", "vultr"]
        mixed("and it knows no Tencent: it ignores it, as it does any word it doesn't know", [server.provider.map { oldWords.contains($0) }, tokens.keys.filter { oldWords.contains($0) }.sorted()], [false, ["hetzner"]])
        let future = #"{"exported":"2027-01-01T00:00:00Z","servers":[{"name":"x","host":"h","user":"u","port":22,"hostKey":"k","key":"K","provider":"somethingnew","providerID":"abc"}],"tokens":{"somethingnew":"t","tencent":"a:b"}}"#
        let fut = try? dec.decode(ServerBundle.Payload.self, from: Data(future.utf8))
        mixed("a bundle with a provider word nobody here knows still decodes", [fut?.servers.count, fut?.servers.first?.provider], [1, "somethingnew"])
        check("and that word is no provider", [CloudProvider(rawValue: fut?.servers.first?.provider ?? ""), CloudProvider.of(provider: fut?.servers.first?.provider, id: "abc", region: nil)], [nil, nil])

        // ---- Tencent
        let T = KeyedKey(id: kid, secret: ksecret)
        func tcMake(_ s: KeyedStub, _ id: String = tid) -> TencentServer { TencentServer(id: id, key: T, transport: s, retryWait: 0, clock: { KeyedStub.at }) }
        func tcStub(_ t: [String: [(Int, String)]]) -> KeyedStub { KeyedStub(.tencent, t, key: T) }
        func resp(_ x: [String: Any]) -> String { j(["Response": x.merging(["RequestId": "r-1"]) { a, _ in a }]) }
        func fail(_ code: String, _ msg: String = "no") -> String { resp(["Error": ["Code": code, "Message": msg]]) }
        func inst(_ state: String = "RUNNING", ip: Any = ["203.0.113.7"]) -> String { resp(["TotalCount": 1, "InstanceSet": [["InstanceId": "lhins-abc12345", "InstanceName": "tokyo", "InstanceState": state, "PublicAddresses": ip, "Zone": "ap-singapore-1"]]]) }
        var thrown: [Error] = []
        func tcErr<V>(_ r: Result<V, Error>) -> CloudError? { if case .failure(let e) = r { thrown.append(e); return e as? CloudError }; return nil }
        var s = tcStub(["DescribeInstances": [(200, inst())]])
        var st = ok(run { try await tcMake(s).state() })
        check("Tencent state: running, its address", st, CloudInstance(state: "running", ip: "203.0.113.7", staticIP: true))
        mixed("Tencent state: the request", [s.actions, s.reqs.first?.headers["X-TC-Region"], s.reqs.first?.headers["X-TC-Version"], s.reqs.first?.url.absoluteString], [["DescribeInstances"], "ap-singapore", "2020-03-24", "https://lighthouse.tencentcloudapi.com/"])
        check("Tencent state: the instance asked for", [s.reqs.first?.body.map(canon), s.reqs.first?.headers["Content-Type"]], [canon(#"{"InstanceIds":["lhins-abc12345"]}"#), "application/json; charset=utf-8"])
        for (word, api) in [("running", "RUNNING"), ("stopped", "STOPPED"), ("stopping", "STOPPING"), ("pending", "STARTING"), ("pending", "PENDING"), ("pending", "REBOOTING"), ("returned", "SHUTDOWN"), ("terminating", "TERMINATING")] {
            s = tcStub(["DescribeInstances": [(200, inst(api))]])
            check("Tencent state: \(api)", ok(run { try await tcMake(s).state() })?.state, word)
        }
        for (what, ip) in [("none", NSNull() as Any), ("an empty list", [] as [String]), ("not an address", ["<script>"]), ("an address of IPv6", ["2001:db8::1"])] {
            s = tcStub(["DescribeInstances": [(200, inst(ip: ip))]])
            check("Tencent state: \(what) is no address", ok(run { try await tcMake(s).state() })?.ip, nil)
        }
        s = tcStub(["DescribeInstances": [(200, resp(["TotalCount": 0, "InstanceSet": []]))]])
        check("Tencent state: none there is not found", tcErr(run { try await tcMake(s).state() }), .notFound(.tencent, "no instance lhins-abc12345 in ap-singapore"))
        s = tcStub(["DescribeInstances": [(200, resp([:]))]])
        check("Tencent state: an answer without the list", tcErr(run { try await tcMake(s).state() }), .unreadable(.tencent))
        for (what, code, want) in [("a wrong key", "AuthFailure.SecretIdNotFound", CloudError.refused(.tencent)), ("a bad signature", "AuthFailure.SignatureFailure", .refused(.tencent)),
                                   ("no permission", "UnauthorizedOperation.NoPermission", .notAllowed(.tencent, "UnauthorizedOperation.NoPermission: no")),
                                   ("CAM says no", "AuthFailure.UnauthorizedOperation", .notAllowed(.tencent, "AuthFailure.UnauthorizedOperation: no")),
                                   ("not found", "ResourceNotFound.InstanceIdNotFound", .notFound(.tencent, "ResourceNotFound.InstanceIdNotFound: no")),
                                   ("another error", "InvalidParameterValue", .api(.tencent, "InvalidParameterValue: no"))] {
            s = tcStub(["DescribeInstances": [(200, fail(code))]])
            check("Tencent: \(what)", tcErr(run { try await tcMake(s).state() }), want); check("Tencent: \(what) is asked once", s.reqs.count, 1)
        }
        s = tcStub(["DescribeInstances": [(200, fail("RequestLimitExceeded")), (200, inst())]])
        check("Tencent: the rate limit, then an answer", [ok(run { try await tcMake(s).state() })?.state, "\(s.reqs.count)"], ["running", "2"])
        s = tcStub(["DescribeInstances": [(200, fail("RequestLimitExceeded.UinLimitExceeded"))]])
        check("Tencent: the rate limit three times", [tcErr(run { try await tcMake(s).state() }) == .rateLimited(.tencent), s.reqs.count == 3], [true, true])
        s = tcStub(["StopInstances": [(200, fail("UnsupportedOperation.LatestOperationUnfinished", "busy")), (200, resp([:]))]])
        mixed("Tencent stop: busy, asked again", [ok(run { try await tcMake(s).stop() }) != nil, s.reqs.count], [true, 2])
        s = tcStub(["StopInstances": [(200, fail("UnsupportedOperation.LatestOperationUnfinished", "busy"))]])
        mixed("Tencent stop: still busy", [tcErr(run { try await tcMake(s).stop() }) == .api(.tencent, "UnsupportedOperation.LatestOperationUnfinished: busy"), s.reqs.count], [true, 3])
        s = tcStub(["DescribeInstances": [(502, "<html>")]])
        check("Tencent: an answer that isn't JSON", tcErr(run { try await tcMake(s).state() }), .api(.tencent, "HTTP 502"))
        s = tcStub(["DescribeInstances": [(200, "[]")]])
        check("Tencent: JSON of another shape", tcErr(run { try await tcMake(s).state() }), .unreadable(.tencent))
        s = tcStub(["DescribeInstances": [(200, fail("InternalError", "the key \(ksecret) and \(kid) is wrong\nreally"))]])
        let leaky = tcErr(run { try await tcMake(s).state() })
        check("Tencent: the key in a provider's message is not repeated", [leaky?.errorDescription?.contains(ksecret), leaky?.errorDescription?.contains(kid), leaky?.errorDescription?.contains("\n")], [false, false, false])
        s = tcStub(["StopInstances": [(200, resp([:]))], "StartInstances": [(200, resp([:]))]])
        _ = ok(run { try await tcMake(s).stop() }); _ = ok(run { try await tcMake(s).start() })
        check("Tencent stop and start", [s.actions, s.reqs.map { $0.body.map(canon) ?? "" }], [["StopInstances", "StartInstances"], Array(repeating: canon(#"{"InstanceIds":["lhins-abc12345"]}"#), count: 2)])
        for (what, id) in [("a bad region", "AP:lhins-abc12345"), ("a path", "ap-singapore:lhins-abc12345/../x"), ("no region", "lhins-abc12345"), ("an Alibaba id", aid)] {
            s = tcStub([:])
            mixed("Tencent: \(what) is never sent", [tcErr(run { try await tcMake(s, id).state() }) == .unreadable(.tencent), tcErr(run { try await tcMake(s, id).stop() }) == .unreadable(.tencent), tcErr(run { try await tcMake(s, id).firewalls() }) == .unreadable(.tencent), s.reqs.count], [true, true, true, 0])
        }
        // the allowance
        let G = 1_073_741_824.0
        func pack(_ total: Double, _ used: Double, _ from: String, _ to: String) -> [String: Any] {
            ["TrafficPackageId": "p", "TrafficUsed": used, "TrafficPackageTotal": total, "TrafficPackageRemaining": total - used, "TrafficOverflow": 0, "StartTime": from, "EndTime": to, "Status": "NETWORK_NORMAL"]
        }
        func traffic(_ packs: [[String: Any]]) -> String { resp(["TotalCount": 1, "InstanceTrafficPackageSet": [["InstanceId": "lhins-abc12345", "TrafficPackageSet": packs]]]) }
        s = tcStub(["DescribeInstancesTrafficPackages": [(200, traffic([pack(1024 * G, 100 * G, "2026-12-01T00:00:00Z", "2026-12-31T00:00:00Z")]))]])
        var a = ok(run { try await tcMake(s).allowance(now: now) })
        mixed("Tencent allowance: the request", [s.actions, s.reqs.first?.body.map(canon)], [["DescribeInstancesTrafficPackages"], canon(#"{"InstanceIds":["lhins-abc12345"]}"#)])
        check("Tencent allowance: numbers", [a?.allowanceGB, Double(a?.inBytes ?? -1), Double(a?.outBytes ?? -1), Double(a?.rate ?? -1)], [1024, 0, 100 * G, Double(Int64(100 * G / 228))])
        check("Tencent allowance: only out, and the package's own month", [a?.outOnly, a?.used == Int64(100 * G), a?.monthEnd == ISO8601DateFormatter().date(from: "2026-12-31T00:00:00Z"), a?.updated == now], [true, true, true, true])
        s = tcStub(["DescribeInstancesTrafficPackages": [(200, traffic([pack(500 * G, 400 * G, "2026-11-01T00:00:00Z", "2026-12-01T00:00:00Z"), pack(1024 * G, 1 * G, "2026-12-05T00:00:00Z", "2027-01-04T00:00:00Z")]))]])
        a = ok(run { try await tcMake(s).allowance(now: now) })
        mixed("Tencent allowance: the package this moment is in", [a?.allowanceGB, a?.outBytes], [1024.0, Int64(G)])
        s = tcStub(["DescribeInstancesTrafficPackages": [(200, traffic([pack(500 * G, 400 * G, "2026-11-01T00:00:00Z", "2026-12-01T00:00:00Z")]))]])
        check("Tencent allowance: else the newest", ok(run { try await tcMake(s).allowance(now: now) })?.allowanceGB, 500)
        s = tcStub(["DescribeInstancesTrafficPackages": [(200, traffic([pack(1024 * G, 100 * G, "soon", "never")]))]])
        a = ok(run { try await tcMake(s).allowance(now: now) })
        check("Tencent allowance: no dates is the month", [a?.monthEnd == DataAllowance.month(now).end], [true])
        for (what, body) in [("no packages", traffic([])), ("none of them with a size", traffic([pack(0, 0, "2026-12-01T00:00:00Z", "2026-12-31T00:00:00Z")])), ("no set", resp(["InstanceTrafficPackageSet": [[:]]]))] {
            s = tcStub(["DescribeInstancesTrafficPackages": [(200, body)]])
            check("Tencent allowance: \(what) is none", [ok(run { try await tcMake(s).allowance(now: now) }) == nil, tcErr(run { try await tcMake(s).allowance(now: now) }) == nil], [true, true])
        }
        s = tcStub(["DescribeInstancesTrafficPackages": [(200, resp([:]))]])
        check("Tencent allowance: an answer without the list", tcErr(run { try await tcMake(s).allowance(now: now) }), .unreadable(.tencent))
        s = tcStub(["DescribeInstancesTrafficPackages": [(200, traffic([pack(1024 * G, 100 * G, "2026-12-01T00:00:00Z", "2026-12-31T00:00:00Z")]))]])
        check("Tencent allowance: the first hour", ok(run { try await tcMake(s).allowance(now: ISO8601DateFormatter().date(from: "2026-12-01T00:10:00Z")!) })?.rate, Int64(100 * G))
        // the firewall
        func trule(_ proto: String, _ port: String, _ cidr: String? = "0.0.0.0/0", action: String = "ACCEPT", note: String? = "") -> [String: Any] {
            var r: [String: Any] = ["Protocol": proto, "Port": port, "Action": action, "FirewallRuleDescription": note ?? "", "AppType": "Custom"]
            if let cidr { r["CidrBlock"] = cidr }
            return r
        }
        let wgRule = trule("UDP", "51820", note: "VPN Sync: WireGuard"), narrowRule = trule("TCP", "8000-8100", "203.0.113.4/32", note: "VPN Sync: Reality")
        let listed = [trule("TCP", "22"), trule("TCP", "80,443", note: "VPN Sync: two at once"), wgRule, trule("ALL", "ALL", "10.0.0.0/8"), trule("TCP", "3306", action: "DROP"), trule("ICMP", "ALL"), narrowRule,
                      trule("TCP", "2222", "2001:db8::/32"), trule("UDP", "5000", nil, note: "someone else's")]
        func rulesAnswer(_ items: [[String: Any]], total: Int? = nil) -> String { resp(["TotalCount": total ?? items.count, "FirewallRuleSet": items, "FirewallVersion": 3]) }
        s = tcStub(["DescribeFirewallRules": [(200, rulesAnswer(listed))]])
        let fws = ok(run { try await tcMake(s).firewalls() }) ?? []
        mixed("Tencent firewalls: the request", [s.actions, s.reqs.first?.body.map(canon)], [["DescribeFirewallRules"], canon(#"{"InstanceId":"lhins-abc12345","Limit":100,"Offset":0}"#)])
        check("Tencent firewalls: exactly one, the instance's own", fws.map { [$0.id, "\($0.others.count)"] }, [["lhins-abc12345", "0"]])
        let rs = fws.first?.rules ?? []
        check("Tencent firewalls: the rules that let TCP or UDP in", rs.map { "\($0.protocol) \($0.fromPort)-\($0.toPort)" },
              ["tcp 22-22", "tcp 80-80", "tcp 443-443", "udp 51820-51820", "tcp 1-65535", "udp 1-65535", "tcp 8000-8100", "tcp 2222-2222", "udp 5000-5000"])
        check("Tencent firewalls: ours is one rule for one port or range", rs.map { $0.ours ?? false }, [false, false, false, true, false, false, true, false, false])
        check("Tencent firewalls: 0.0.0.0/0 is IPv4 and IPv6", [rs[0].cidrs ?? [], rs[0].ipv6Cidrs ?? [], rs[0].letsAllIPv4In ? ["v4"] : [], rs[0].letsAllIPv6In ? ["v6"] : []], [["0.0.0.0/0"], ["::/0"], ["v4"], ["v6"]])
        check("Tencent firewalls: no CidrBlock is everyone", [rs[8].cidrs ?? [], rs[8].ipv6Cidrs ?? []], [["0.0.0.0/0"], ["::/0"]])
        check("Tencent firewalls: one address, and one of IPv6", [rs[4].cidrs ?? [], rs[4].ipv6Cidrs ?? [], rs[7].cidrs ?? [], rs[7].ipv6Cidrs ?? []], [["10.0.0.0/8"], [], [], ["2001:db8::/32"]])
        check("Tencent firewalls: each rule's firewall", Set(rs.map(\.firewall)), ["lhins-abc12345"])
        check("Tencent firewalls: a rule that lets nobody in isn't one (DROP, ICMP)", rs.contains { $0.fromPort == 3306 }, false)
        check("Tencent firewalls: opening", FirewallPlan.opening(ServerPort(vpn: "ssh", proto: "tcp", port: 22), in: fws), .allowed)
        check("Tencent firewalls: narrowed", FirewallPlan.opening(ServerPort(vpn: "reality", proto: "tcp", port: 8000, toPort: 8100), in: [CloudFirewall(id: "x", name: "x", others: [], rules: [rs[6]])]) == .restricted(CloudFirewall(id: "x", name: "x", others: [], rules: [rs[6]])), true)
        let udp = ServerPort(vpn: "wireguard", proto: "udp", port: 51820)
        check("Tencent: a stop closes ours, in the firewall", FirewallPlan.closable(udp, provider: .tencent, in: fws).map { [$0.firewall.id, $0.rule.label] }, [["lhins-abc12345", "UDP 51820"]])
        check("Tencent: and never someone else's", FirewallPlan.closable(ServerPort(vpn: "x", proto: "udp", port: 5000), provider: .tencent, in: fws).count, 0)
        check("Tencent: and not one that says it is of a list of ports", FirewallPlan.closable(ServerPort(vpn: "x", proto: "tcp", port: 443), provider: .tencent, in: fws).count, 0)
        check("Tencent: a new rule is for IPv4 and IPv6", FirewallPlan.newRule(udp, provider: .tencent, in: fws, into: fws[0]), PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["0.0.0.0/0"], ipv6Cidrs: ["::/0"]))
        s = tcStub(["DescribeFirewallRules": [(200, rulesAnswer(Array(listed[0..<2]), total: 3)), (200, rulesAnswer([listed[2]], total: 3))]])
        mixed("Tencent firewalls: more than a page", [ok(run { try await tcMake(s).firewalls() })?.first?.rules.count, s.reqs.map { ($0.json["Offset"] as? Int) ?? -1 }], [4, [0, 2]])
        s = tcStub(["DescribeFirewallRules": [(200, rulesAnswer([]))]])
        check("Tencent firewalls: none there is a firewall with no rules", ok(run { try await tcMake(s).firewalls() })?.first?.rules.count, 0)
        for (what, body) in [("no list", resp([:])), ("a port that isn't one", rulesAnswer([trule("TCP", "x")])), ("an address that isn't one", rulesAnswer([trule("TCP", "22", "../x")])), ("a list of another shape", resp(["FirewallRuleSet": 3]))] {
            s = tcStub(["DescribeFirewallRules": [(200, body)]])
            check("Tencent firewalls: \(what) is unreadable", tcErr(run { try await tcMake(s).firewalls() }), .unreadable(.tencent))
        }
        // open
        let fw0 = fws.first ?? CloudFirewall(id: "", name: "", others: [], rules: [])
        s = tcStub(["CreateFirewallRules": [(200, resp([:]))]])
        _ = ok(run { try await tcMake(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["0.0.0.0/0"], ipv6Cidrs: ["::/0"]), in: fw0, note: "VPN Sync: WireGuard") })
        check("Tencent open: one rule for IPv4 and IPv6", s.reqs.first?.body.map(canon), canon(#"{"InstanceId":"lhins-abc12345","FirewallRules":[{"Protocol":"UDP","Port":"51820","CidrBlock":"0.0.0.0/0","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync: WireGuard"}]}"#))
        s = tcStub(["CreateFirewallRules": [(200, resp([:]))]])
        _ = ok(run { try await tcMake(s).open(PortRule(fromPort: 8000, toPort: 8100, protocol: "tcp", cidrs: ["203.0.113.4/32"], ipv6Cidrs: ["2001:db8::/32"]), in: fw0, note: String(repeating: "N", count: 100)) })
        check("Tencent open: a range, each of its sources, the note cut to 64", s.reqs.first?.body.map(canon),
              canon("{\"InstanceId\":\"lhins-abc12345\",\"FirewallRules\":[{\"Protocol\":\"TCP\",\"Port\":\"8000-8100\",\"CidrBlock\":\"203.0.113.4/32\",\"Action\":\"ACCEPT\",\"FirewallRuleDescription\":\"\(String(repeating: "N", count: 64))\"},{\"Protocol\":\"TCP\",\"Port\":\"8000-8100\",\"CidrBlock\":\"2001:db8::/32\",\"Action\":\"ACCEPT\",\"FirewallRuleDescription\":\"\(String(repeating: "N", count: 64))\"}]}"))
        s = tcStub(["CreateFirewallRules": [(200, resp([:]))]])
        _ = ok(run { try await tcMake(s).open(PortRule(fromPort: 443, toPort: 443, protocol: "tcp"), in: fw0, note: "VPN Sync: Reality") })
        check("Tencent open: no sources is everyone", ((s.reqs.first?.json["FirewallRules"] as? [[String: Any]])?.first?["CidrBlock"]) as? String, "0.0.0.0/0")
        for (what, rule, f) in [("a source that isn't an address", PortRule(fromPort: 1, toPort: 1, protocol: "tcp", cidrs: ["source:cloudflare"]), fw0), ("a path as a source", PortRule(fromPort: 1, toPort: 1, protocol: "tcp", cidrs: ["0/../x/9"]), fw0),
                                ("a protocol that is no TCP or UDP", PortRule(fromPort: 1, toPort: 1, protocol: "all"), fw0),
                                ("another instance's firewall", PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), CloudFirewall(id: "lhins-other111", name: "", others: [], rules: [])),
                                ("a firewall id that isn't one", PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), CloudFirewall(id: "../x", name: "", others: [], rules: []))] {
            s = tcStub(["CreateFirewallRules": [(200, resp([:]))]])
            mixed("Tencent open: \(what)", [tcErr(run { try await tcMake(s).open(rule, in: f, note: "x") }) == .unreadable(.tencent), s.reqs.count], [true, 0])
        }
        s = tcStub(["CreateFirewallRules": [(200, fail("FailedOperation.FirewallRulesLimitExceeded", "too many")), ]])
        check("Tencent open: the API's reason", tcErr(run { try await tcMake(s).open(PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), in: fw0, note: "x") }), .api(.tencent, "FailedOperation.FirewallRulesLimitExceeded: too many"))
        // close
        let ours = rs[3], narrow = rs[6]
        s = tcStub(["DeleteFirewallRules": [(200, resp([:]))]])
        _ = ok(run { try await tcMake(s).close(ours, in: fw0) })
        check("Tencent close: the rule whole, as it was listed", s.reqs.first?.body.map(canon),
              canon(#"{"InstanceId":"lhins-abc12345","FirewallRules":[{"Protocol":"UDP","Port":"51820","CidrBlock":"0.0.0.0/0","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync: WireGuard"}]}"#))
        s = tcStub(["DeleteFirewallRules": [(200, resp([:]))]])
        _ = ok(run { try await tcMake(s).close(narrow, in: fw0) })
        check("Tencent close: a narrowed one with its address", s.reqs.first?.body.map(canon),
              canon(#"{"InstanceId":"lhins-abc12345","FirewallRules":[{"Protocol":"TCP","Port":"8000-8100","CidrBlock":"203.0.113.4/32","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync: Reality"}]}"#))
        var other = ours; other.ours = false
        var wrongPort = ours; wrongPort.fromPort = 51821
        var extra = ours; extra.ids = [#"{"Protocol":"UDP","Port":"51820","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync: x","Evil":"1"}"#]
        var notOurs = ours; notOurs.ids = [#"{"Protocol":"UDP","Port":"51820","Action":"ACCEPT","FirewallRuleDescription":"mine"}"#]
        var list = ours; list.ids = [#"{"Protocol":"TCP","Port":"22,443","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync: x"}"#]; list.protocol = "tcp"
        var drop = ours; drop.ids = [#"{"Protocol":"UDP","Port":"51820","Action":"DROP","FirewallRuleDescription":"VPN Sync: x"}"#]
        for (what, rule) in [("a rule that isn't ours", other), ("a rule with no whole rule", PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", ours: true)), ("another port than the rule's", wrongPort),
                             ("a field that isn't one of the five", extra), ("a description that isn't ours", notOurs), ("a list of ports", list), ("a drop rule", drop)] {
            s = tcStub(["DeleteFirewallRules": [(200, resp([:]))]])
            mixed("Tencent close: \(what) is never sent", [tcErr(run { try await tcMake(s).close(rule, in: fw0) }) == .unreadable(.tencent), s.reqs.count], [true, 0])
        }
        s = tcStub(["DeleteFirewallRules": [(200, resp([:]))]])
        mixed("Tencent close: another firewall", [tcErr(run { try await tcMake(s).close(ours, in: CloudFirewall(id: "lhins-other111", name: "", others: [], rules: [])) }) == .unreadable(.tencent), s.reqs.count], [true, 0])
        let savedOnPhone = (try? JSONDecoder().decode(PortRule.self, from: JSONEncoder().encode(ours)))
        check("Tencent: a rule kept on the phone and read again is the same", savedOnPhone, ours)

        // ---- Alibaba
        let A = KeyedKey(id: akey, secret: asecret)
        func alMake(_ s: KeyedStub, _ id: String = aid) -> AlibabaServer { AlibabaServer(id: id, key: A, transport: s, retryWait: 0, clock: { KeyedStub.at }, nonce: { KeyedStub.nonce }) }
        func alStub(_ t: [String: [(Int, String)]]) -> KeyedStub { KeyedStub(.alibaba, t, key: A) }
        let region = "ap-southeast-1", iid = "0123456789abcdef0123456789abcdef"
        func ainst(_ status: String = "Running", ip: Any = "203.0.113.8", created: String = "2026-06-20T08:30:15Z") -> String {
            j(["RequestId": "r", "TotalCount": 1, "Instances": [["InstanceId": iid, "InstanceName": "tokyo", "Status": status, "PublicIpAddress": ip, "CreationTime": created, "RegionId": region]]])
        }
        func afail(_ code: String, _ msg: String = "no") -> String { j(["Code": code, "Message": msg, "RequestId": "r"]) }
        s = alStub(["ListInstances": [(200, ainst())]])
        st = ok(run { try await alMake(s).state() })
        check("Alibaba state: running, its address", st, CloudInstance(state: "running", ip: "203.0.113.8", staticIP: true))
        mixed("Alibaba state: the request is in the address, no body", [s.actions, s.reqs.first?.url.host, s.reqs.first?.body == nil, s.reqs.first?.headers["Content-Type"] == nil, s.reqs.first?.url.path],
              [["ListInstances"], "swas.ap-southeast-1.aliyuncs.com", true, true, "/"])
        check("Alibaba state: the parameters", [s.reqs.first?.query["RegionId"], s.reqs.first?.query["InstanceIds"], s.reqs.first?.headers["x-acs-version"], s.reqs.first?.headers["x-acs-signature-nonce"]],
              [region, "[\"\(iid)\"]", "2020-06-01", KeyedStub.nonce])
        check("Alibaba state: the secret is no parameter", s.reqs.first?.query.keys.sorted(), ["InstanceIds", "RegionId"])
        for (word, api) in [("running", "Running"), ("stopped", "Stopped"), ("stopping", "Stopping"), ("pending", "Starting"), ("pending", "Pending"), ("upgrading", "Upgrading"), ("disabled", "Disabled")] {
            s = alStub(["ListInstances": [(200, ainst(api))]])
            check("Alibaba state: \(api)", ok(run { try await alMake(s).state() })?.state, word)
        }
        for (what, ip) in [("none", NSNull() as Any), ("an empty one", ""), ("not an address", "<x>")] {
            s = alStub(["ListInstances": [(200, ainst(ip: ip))]])
            check("Alibaba state: \(what) is no address", ok(run { try await alMake(s).state() })?.ip, nil)
        }
        s = alStub(["ListInstances": [(200, j(["Instances": [], "TotalCount": 0]))]])
        check("Alibaba state: none there is not found", tcErr(run { try await alMake(s).state() }), .notFound(.alibaba, "no instance \(iid) in \(region)"))
        s = alStub(["ListInstances": [(200, "{}")]])
        check("Alibaba state: an answer without the list", tcErr(run { try await alMake(s).state() }), .unreadable(.alibaba))
        for (what, status, code, want) in [("a wrong key", 404, "InvalidAccessKeyId.NotFound", CloudError.refused(.alibaba)), ("a bad signature", 400, "SignatureDoesNotMatch", .refused(.alibaba)),
                                           ("no permission", 403, "Forbidden.RAM", .notAllowed(.alibaba, "Forbidden.RAM: no")), ("not found", 404, "InvalidInstanceId.NotFound", .notFound(.alibaba, "InvalidInstanceId.NotFound: no")),
                                           ("another error", 400, "InvalidParam", .api(.alibaba, "InvalidParam: no"))] {
            s = alStub(["ListInstances": [(status, afail(code))]])
            check("Alibaba: \(what)", tcErr(run { try await alMake(s).state() }), want); check("Alibaba: \(what) is asked once", s.reqs.count, 1)
        }
        s = alStub(["ListInstances": [(429, afail("Throttling.User")), (200, ainst())]])
        check("Alibaba: the rate limit, then an answer", [ok(run { try await alMake(s).state() })?.state, "\(s.reqs.count)"], ["running", "2"])
        s = alStub(["ListInstances": [(400, afail("Throttling.User"))]])
        check("Alibaba: the rate limit three times", [tcErr(run { try await alMake(s).state() }) == .rateLimited(.alibaba), s.reqs.count == 3], [true, true])
        s = alStub(["ListInstances": [(502, "<html>")]])
        check("Alibaba: an answer that isn't JSON", tcErr(run { try await alMake(s).state() }), .api(.alibaba, "HTTP 502"))
        s = alStub(["ListInstances": [(200, "<html>")]])
        check("Alibaba: a success that isn't JSON", tcErr(run { try await alMake(s).state() }), .unreadable(.alibaba))
        s = alStub(["ListInstances": [(400, afail("InvalidParam", "the secret \(asecret) is bad"))]])
        check("Alibaba: the secret in a provider's message is not repeated", tcErr(run { try await alMake(s).state() })?.errorDescription?.contains(asecret), false)
        s = alStub(["StopInstance": [(200, j(["RequestId": "r"]))], "StartInstance": [(200, j(["RequestId": "r"]))]])
        _ = ok(run { try await alMake(s).stop() }); _ = ok(run { try await alMake(s).start() })
        check("Alibaba stop and start", [s.actions, s.reqs.map { $0.query["RegionId"] ?? "" }, s.reqs.map { $0.query["InstanceId"] ?? "" }], [["StopInstance", "StartInstance"], [region, region], [iid, iid]])
        for (what, id) in [("a bad region", "AP:" + iid), ("a path", "ap-southeast-1:../x"), ("an id of 31 digits", "ap-southeast-1:" + iid.dropLast()), ("an uppercase id", "ap-southeast-1:" + iid.uppercased()), ("a Tencent id", tid)] {
            s = alStub([:])
            mixed("Alibaba: \(what) is never sent", [tcErr(run { try await alMake(s, id).state() }) == .unreadable(.alibaba), tcErr(run { try await alMake(s, id).start() }) == .unreadable(.alibaba), tcErr(run { try await alMake(s, id).firewalls() }) == .unreadable(.alibaba), s.reqs.count], [true, true, true, 0])
        }
        // the allowance: the month it began on the day it was made
        func atraffic(_ total: Double, _ used: Double) -> String { j(["RequestId": "r", "InstanceTrafficPackageUsages": [["InstanceId": iid, "TrafficUsed": used, "TrafficPackageTotal": total, "TrafficPackageRemaining": total - used, "TrafficOverflow": 0]]]) }
        s = alStub(["ListInstances": [(200, ainst())], "ListInstancesTrafficPackages": [(200, atraffic(1024 * G, 100 * G))]])
        a = ok(run { try await alMake(s).allowance(now: now) })
        let from = ISO8601DateFormatter().date(from: "2026-11-20T08:30:00Z")!, to = ISO8601DateFormatter().date(from: "2026-12-20T08:30:00Z")!
        mixed("Alibaba allowance: the requests", [s.actions, s.reqs.last?.query["InstanceIds"], s.reqs.last?.query["RegionId"]], [["ListInstances", "ListInstancesTrafficPackages"], "[\"\(iid)\"]", region])
        check("Alibaba allowance: numbers", [a?.allowanceGB, Double(a?.inBytes ?? -1), Double(a?.outBytes ?? -1), Double(a?.rate ?? -1)], [1024, 0, 100 * G, Double(Int64(100 * G / (now.timeIntervalSince(from) / 3600)))])
        check("Alibaba allowance: only out, the month from the day it was made", [a?.outOnly, a?.monthEnd == to], [true, true])
        check("cycle: later in the month", [AlibabaServer.cycle(from: ISO8601DateFormatter().date(from: "2026-06-20T08:30:15Z")!, now: ISO8601DateFormatter().date(from: "2026-12-25T00:00:00Z")!)].map { [$0.start, $0.end] },
              [[ISO8601DateFormatter().date(from: "2026-12-20T08:30:00Z")!, ISO8601DateFormatter().date(from: "2027-01-20T08:30:00Z")!]])
        check("cycle: a day that month doesn't have", [AlibabaServer.cycle(from: ISO8601DateFormatter().date(from: "2026-01-31T10:00:00Z")!, now: ISO8601DateFormatter().date(from: "2026-03-01T00:00:00Z")!)].map { [$0.start, $0.end] },
              [[ISO8601DateFormatter().date(from: "2026-02-28T10:00:00Z")!, ISO8601DateFormatter().date(from: "2026-03-31T10:00:00Z")!]])
        check("cycle: in the year's first month", [AlibabaServer.cycle(from: ISO8601DateFormatter().date(from: "2026-06-20T08:30:15Z")!, now: ISO8601DateFormatter().date(from: "2027-01-05T00:00:00Z")!)].map { [$0.start, $0.end] },
              [[ISO8601DateFormatter().date(from: "2026-12-20T08:30:00Z")!, ISO8601DateFormatter().date(from: "2027-01-20T08:30:00Z")!]])
        s = alStub(["ListInstances": [(200, ainst(created: "n/a"))], "ListInstancesTrafficPackages": [(200, atraffic(1024 * G, 100 * G))]])
        check("Alibaba allowance: no date of making is the calendar month", ok(run { try await alMake(s).allowance(now: now) })?.monthEnd == DataAllowance.month(now).end, true)
        for (what, body) in [("no usage", j(["InstanceTrafficPackageUsages": []])), ("none with a size", atraffic(0, 0))] {
            s = alStub(["ListInstances": [(200, ainst())], "ListInstancesTrafficPackages": [(200, body)]])
            check("Alibaba allowance: \(what) is none", ok(run { try await alMake(s).allowance(now: now) }) == nil, true)
        }
        s = alStub(["ListInstances": [(200, ainst())], "ListInstancesTrafficPackages": [(200, "{}")]])
        check("Alibaba allowance: an answer without the list", tcErr(run { try await alMake(s).allowance(now: now) }), .unreadable(.alibaba))
        // the firewall
        func arule(_ id: String, _ proto: String, _ port: String, _ cidr: String? = "0.0.0.0/0", policy: String = "accept", remark: String? = "") -> [String: Any] {
            var r: [String: Any] = ["RuleId": id, "RuleProtocol": proto, "Port": port, "Policy": policy, "Remark": remark ?? "", "InstanceId": iid]
            if let cidr { r["SourceCidrIp"] = cidr }
            return r
        }
        let rid1 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1", rid2 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa2", rid3 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3", rid4 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa4", rid5 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa5"
        let alisted = [arule(rid1, "TCP", "22/22"), arule(rid2, "UDP", "51820", remark: "VPN Sync: WireGuard"), arule(rid3, "TCP+UDP", "1024/1055", "10.0.0.0/8"), arule(rid4, "TCP", "3306", policy: "drop"),
                       arule("x", "ICMP", "-1/-1"), arule(rid5, "TCP", "8000/8100", "203.0.113.4/32", remark: "VPN Sync: Reality"), arule("short", "TCP", "443", remark: "someone else's"), arule("y", "TCP", "9", "2001:db8::/32")]
        func arules(_ items: [[String: Any]], total: Int? = nil) -> String { j(["RequestId": "r", "TotalCount": total ?? items.count, "FirewallRules": items]) }
        s = alStub(["ListFirewallRules": [(200, arules(alisted))]])
        let afws = ok(run { try await alMake(s).firewalls() }) ?? []
        mixed("Alibaba firewalls: the request", [s.actions, s.reqs.first?.query["RegionId"], s.reqs.first?.query["InstanceId"], s.reqs.first?.query["PageNumber"], s.reqs.first?.query["PageSize"]], [["ListFirewallRules"], region, iid, "1", "100"])
        check("Alibaba firewalls: exactly one, the instance's own", afws.map { [$0.id, "\($0.others.count)"] }, [[iid, "0"]])
        let ars = afws.first?.rules ?? []
        check("Alibaba firewalls: the rules that let TCP or UDP in", ars.map { "\($0.protocol) \($0.fromPort)-\($0.toPort)" },
              ["tcp 22-22", "udp 51820-51820", "tcp 1024-1055", "udp 1024-1055", "tcp 8000-8100", "tcp 443-443", "tcp 9-9"])
        check("Alibaba firewalls: ours", ars.map { $0.ours ?? false }, [false, true, false, false, true, false, false])
        check("Alibaba firewalls: and its RuleId", ars.map { $0.ids ?? [] }, [[], [rid2], [], [], [rid5], [], []])
        check("Alibaba firewalls: 0.0.0.0/0 is IPv4 and IPv6", [ars[0].cidrs ?? [], ars[0].ipv6Cidrs ?? []], [["0.0.0.0/0"], ["::/0"]])
        check("Alibaba firewalls: one address, and one of IPv6", [ars[2].cidrs ?? [], ars[2].ipv6Cidrs ?? [], ars[6].cidrs ?? [], ars[6].ipv6Cidrs ?? []], [["10.0.0.0/8"], [], [], ["2001:db8::/32"]])
        check("Alibaba firewalls: a drop rule lets nothing in", ars.contains { $0.fromPort == 3306 }, false)
        check("Alibaba: a stop closes ours", FirewallPlan.closable(udp, provider: .alibaba, in: afws).map { [$0.firewall.id, $0.rule.label] }, [[iid, "UDP 51820"]])
        check("Alibaba: and never someone else's", FirewallPlan.closable(ServerPort(vpn: "x", proto: "tcp", port: 443), provider: .alibaba, in: afws).count, 0)
        s = alStub(["ListFirewallRules": [(200, arules(Array(alisted[0..<2]), total: 3)), (200, arules([alisted[2]], total: 3))]])
        mixed("Alibaba firewalls: more than a page", [ok(run { try await alMake(s).firewalls() })?.first?.rules.count, s.reqs.map { $0.query["PageNumber"] ?? "" }], [4, ["1", "2"]])
        for (what, body) in [("no list", "{}"), ("a port that isn't one", arules([arule(rid1, "TCP", "x")])), ("an address that isn't one", arules([arule(rid1, "TCP", "22", "../x")])),
                             ("a rule of ours with no good RuleId", arules([arule("../x", "TCP", "22", remark: "VPN Sync: x")]))] {
            s = alStub(["ListFirewallRules": [(200, body)]])
            check("Alibaba firewalls: \(what) is unreadable", tcErr(run { try await alMake(s).firewalls() }), .unreadable(.alibaba))
        }
        let afw0 = afws.first ?? CloudFirewall(id: "", name: "", others: [], rules: [])
        s = alStub(["CreateFirewallRules": [(200, j(["RequestId": "r", "FirewallRuleIds": [rid1]]))]])
        _ = ok(run { try await alMake(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["0.0.0.0/0"], ipv6Cidrs: ["::/0"]), in: afw0, note: "VPN Sync: WireGuard") })
        check("Alibaba open: one rule for IPv4 and IPv6", [s.reqs.first?.query["FirewallRules"].map(canon), s.reqs.first?.query["InstanceId"], s.reqs.first?.query["RegionId"]],
              [canon(#"[{"RuleProtocol":"UDP","Port":"51820","SourceCidrIp":"0.0.0.0/0","Remark":"VPN Sync: WireGuard"}]"#), iid, region])
        s = alStub(["CreateFirewallRules": [(200, "{}")]])
        _ = ok(run { try await alMake(s).open(PortRule(fromPort: 8000, toPort: 8100, protocol: "tcp", cidrs: ["203.0.113.4/32", "198.51.100.0/24"]), in: afw0, note: String(repeating: "N", count: 100)) })
        check("Alibaba open: a range as a/b, each source, the remark cut to 64", s.reqs.first?.query["FirewallRules"].map(canon),
              canon("[{\"RuleProtocol\":\"TCP\",\"Port\":\"8000/8100\",\"SourceCidrIp\":\"203.0.113.4/32\",\"Remark\":\"\(String(repeating: "N", count: 64))\"},{\"RuleProtocol\":\"TCP\",\"Port\":\"8000/8100\",\"SourceCidrIp\":\"198.51.100.0/24\",\"Remark\":\"\(String(repeating: "N", count: 64))\"}]"))
        s = alStub(["CreateFirewallRules": [(200, "{}")]])
        _ = ok(run { try await alMake(s).open(PortRule(fromPort: 443, toPort: 443, protocol: "tcp"), in: afw0, note: "VPN Sync: Reality") })
        check("Alibaba open: no sources is everyone", s.reqs.first?.query["FirewallRules"].map(canon), canon(#"[{"RuleProtocol":"TCP","Port":"443","SourceCidrIp":"0.0.0.0/0","Remark":"VPN Sync: Reality"}]"#))
        for (what, rule, f) in [("a source that isn't an address", PortRule(fromPort: 1, toPort: 1, protocol: "tcp", cidrs: ["source:x"]), afw0), ("a protocol that is no TCP or UDP", PortRule(fromPort: 1, toPort: 1, protocol: "icmp"), afw0),
                                ("another server's firewall", PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), CloudFirewall(id: String(iid.reversed()), name: "", others: [], rules: []))] {
            s = alStub(["CreateFirewallRules": [(200, "{}")]])
            mixed("Alibaba open: \(what)", [tcErr(run { try await alMake(s).open(rule, in: f, note: "x") }) == .unreadable(.alibaba), s.reqs.count], [true, 0])
        }
        s = alStub(["DeleteFirewallRule": [(200, "{}")]])
        _ = ok(run { try await alMake(s).close(ars[1], in: afw0) })
        mixed("Alibaba close: DeleteFirewallRule with the rule's RuleId", [s.actions, s.reqs.first?.query["RuleId"], s.reqs.first?.query["InstanceId"], s.reqs.first?.query["RegionId"]], [["DeleteFirewallRule"], rid2, iid, region])
        var aother = ars[1]; aother.ours = false
        var abad = ars[1]; abad.ids = ["../x"]
        var apair = ars[1]; apair.ids = [rid2, rid5]
        for (what, rule) in [("a rule that isn't ours", aother), ("no id", PortRule(fromPort: 1, toPort: 1, protocol: "udp", ours: true)), ("an id that isn't 32 hex digits", abad), ("an upper-case id", { var r = ars[1]; r.ids = [rid2.uppercased()]; return r }())] {
            s = alStub(["DeleteFirewallRule": [(200, "{}")]])
            mixed("Alibaba close: \(what) is never sent", [tcErr(run { try await alMake(s).close(rule, in: afw0) }) == .unreadable(.alibaba), s.reqs.count], [true, 0])
        }
        s = alStub(["DeleteFirewallRule": [(200, "{}")]])
        _ = ok(run { try await alMake(s).close(apair, in: afw0) })
        check("Alibaba close: each id", s.reqs.map { $0.query["RuleId"] ?? "" }, [rid2, rid5])

        // ---- Huawei
        let hkid = "HWAKtestexample00001", hsecret = "HuaweiSecret0123456789abcdefgh"
        let H = KeyedKey(id: hkid, secret: hsecret)
        let hregion = "ap-southeast-3", huuid = "cb676a46-66fd-4dfb-b839-443f2e6c0b60", hproj = "9f8e7d6c5b4a39281706f5e4d3c2b1a0", hsg = "b88fdd7e-fe03-4e3f-ab64-1e5e1f8de0d9"
        let hfull = "\(hregion):\(huuid)"
        func hwMake(_ s: KeyedStub, _ id: String = hfull, projects: HuaweiProjects = HuaweiProjects()) -> HuaweiServer { HuaweiServer(id: id, key: H, transport: s, retryWait: 0, clock: { KeyedStub.at }, projects: projects) }
        func hwStub(_ t: [String: [(Int, String)]]) -> KeyedStub { KeyedStub(.huawei, t, key: H) }
        let PROJ = "GET /v3/projects", ONE = "GET /v1/\(hproj)/cloudservers/\(huuid)", ACT = "POST /v1/\(hproj)/cloudservers/action", RULES = "GET /v3/\(hproj)/vpc/security-group-rules"
        let ALLS = "GET /v1/\(hproj)/cloudservers/detail", ADD = "POST /v3/\(hproj)/vpc/security-group-rules"
        let projects = j(["projects": [["id": hproj, "name": hregion, "enabled": true], ["id": String(repeating: "f", count: 32), "name": "MOS", "enabled": true]]])
        func hserver(_ status: String = "ACTIVE", ip: String? = "203.0.113.7", task: Any = NSNull()) -> String {
            var nets: [[String: Any]] = [["version": "4", "addr": "172.31.0.9", "OS-EXT-IPS:type": "fixed"]]
            if let ip { nets.append(["version": "4", "addr": ip, "OS-EXT-IPS:type": "floating"]) }
            return j(["server": ["id": huuid, "name": "tokyo-1", "status": status, "addresses": ["vpc-1": nets], "OS-EXT-STS:task_state": task, "security_groups": [["id": hsg, "name": "sg-default-smb"]]]])
        }
        // the two vectors of the signing page (its key is masked there: the signature is the one the SDK's own signer gives for a test key)
        let hk = KeyedKey(id: "TESTACCESSKEY00000001", secret: "TestSecretKey0000000000000000000000000001"), hat = 1573789015
        let hp = "77b6a44cba5143ab91d13ab9a8ff44fd"
        let v1 = KeyedSigning.huawei(host: "service.region.example.com", method: "GET", path: "/v1/\(hp)/vpcs", query: ["marker": "13551d6b-755d-4757-b956-536f674975c0", "limit": "2"], key: hk, at: hat)
        check("Huawei's signature: a GET", auth(v1), "SDK-HMAC-SHA256 Access=TESTACCESSKEY00000001, SignedHeaders=content-type;host;x-sdk-date, Signature=9be3940e2133eaac13dec84ebe15fd05d2c264c32241635d9095e888b6d4f894")
        mixed("Huawei's signature: the address, no body, the date", [v1?.url.absoluteString, v1?.body == nil, v1?.headers.first { $0.0 == "X-Sdk-Date" }?.1],
              ["https://service.region.example.com/v1/\(hp)/vpcs?limit=2&marker=13551d6b-755d-4757-b956-536f674975c0", true, "20191115T033655Z"])
        let v2 = KeyedSigning.huawei(host: "ecs.ap-southeast-3.myhuaweicloud.com", method: "POST", path: "/v1/\(hp)/cloudservers/action",
                                     body: #"{"os-stop":{"servers":[{"id":"72a270de-665a-4f46-8d64-24ad6edccdd1"}]}}"#, project: hp, key: hk, at: hat)
        check("Huawei's signature: a POST in a project", auth(v2), "SDK-HMAC-SHA256 Access=TESTACCESSKEY00000001, SignedHeaders=content-type;host;x-project-id;x-sdk-date, Signature=afb25f2dea860f9536ab32e0cca23ee7a37380eba6233b8fb777994008d7d254")
        mixed("Huawei's signature: the project header and the body as signed", [v2?.headers.first { $0.0 == "X-Project-Id" }?.1, v2?.body.map { String(decoding: $0, as: UTF8.self) }],
              [hp, #"{"os-stop":{"servers":[{"id":"72a270de-665a-4f46-8d64-24ad6edccdd1"}]}}"#])
        check("neither test secret is in what the Huawei signer makes", [v1, v2].allSatisfy { !($0!.url.absoluteString + $0!.headers.map(\.1).joined()).contains("TestSecretKey") }, true)

        check("Huawei: console, a region of mainland China and another", [CloudProvider.huawei.consoleURL(id: "cn-north-4:" + huuid, region: nil)?.absoluteString, CloudProvider.huawei.consoleURL(id: hfull, region: nil)?.absoluteString, CloudProvider.huawei.consoleURL(id: nil, region: nil)?.absoluteString],
              ["https://console.huaweicloud.com/", "https://console-intl.huaweicloud.com/", "https://console-intl.huaweicloud.com/"])
        check("Huawei: the client", CloudServers.make(.huawei, id: hfull, region: nil, aws: nil, token: "\(hkid):\(hsecret)") is HuaweiServer, true)
        check("Huawei: no client for a bad id or key", [CloudServers.make(.huawei, id: huuid, region: nil, aws: nil, token: "\(hkid):\(hsecret)") == nil, CloudServers.make(.huawei, id: hfull, region: nil, aws: nil, token: hsecret) == nil], [true, true])

        s = hwStub([PROJ: [(200, projects)], ONE: [(200, hserver())], ACT: [(200, "{}")]])
        let kept = HuaweiProjects(), hs = hwMake(s, projects: kept)
        st = ok(run { try await hs.state() })
        check("Huawei state: running, the floating address", st, CloudInstance(state: "running", ip: "203.0.113.7", staticIP: true))
        mixed("Huawei state: the project is asked for first, with no project header", [s.reqs.map { "\($0.action)" }, s.reqs[0].query["name"], s.reqs[0].headers["X-Project-Id"], s.reqs[0].url.host, s.reqs[1].url.host, s.reqs[1].headers["X-Project-Id"]],
              [[PROJ, ONE], hregion, nil, "iam.\(hregion).myhuaweicloud.com", "ecs.\(hregion).myhuaweicloud.com", hproj])
        mixed("Huawei state: no body, a content type", [s.reqs[1].body, s.reqs[1].headers["Content-Type"], s.reqs[1].url.absoluteString], [nil, "application/json", "https://ecs.\(hregion).myhuaweicloud.com/v1/\(hproj)/cloudservers/\(huuid)"])
        _ = ok(run { try await hs.state() }); _ = ok(run { try await hs.stop() })
        check("Huawei: the project is asked for once for a key and region", s.reqs.filter { $0.action == PROJ }.count, 1)
        for (what, status, task, word) in [("active", "ACTIVE", NSNull() as Any, "running"), ("shut off", "SHUTOFF", NSNull(), "stopped"), ("powering off", "ACTIVE", "powering-off", "stopping"), ("powering on", "SHUTOFF", "powering-on", "pending"),
                                           ("building", "BUILD", NSNull(), "pending"), ("an error", "ERROR", NSNull(), "error")] {
            s = hwStub([PROJ: [(200, projects)], ONE: [(200, hserver(status, task: task))]])
            check("Huawei state: \(what)", ok(run { try await hwMake(s).state() })?.state, word)
        }
        s = hwStub([PROJ: [(200, projects)], ONE: [(200, hserver(ip: nil))]])
        check("Huawei state: no floating address is none", ok(run { try await hwMake(s).state() })?.ip, nil)
        var thrown2: [Error] = []
        func hErr<V>(_ r: Result<V, Error>) -> CloudError? { if case .failure(let e) = r { thrown2.append(e); return e as? CloudError }; return nil }
        s = hwStub([PROJ: [(200, projects)], ONE: [(200, "{}")]])
        check("Huawei state: an answer without the server", hErr(run { try await hwMake(s).state() }), .unreadable(.huawei))
        s = hwStub([PROJ: [(200, j(["projects": []]))]])
        check("Huawei: an account with no project for the region", hErr(run { try await hwMake(s).state() }), .notFound(.huawei, "this key's account has no project for the region \(hregion)"))
        check("Huawei: and nothing else was asked", s.reqs.count, 1)
        for (what, body) in [("two of them", j(["projects": [["id": hproj, "name": hregion], ["id": String(repeating: "e", count: 32), "name": hregion]]])), ("one that is not enabled", j(["projects": [["id": hproj, "name": hregion, "enabled": false]]])),
                             ("an id that is no id", j(["projects": [["id": "../x", "name": hregion]]]))] {
            s = hwStub([PROJ: [(200, body)]])
            check("Huawei project: \(what)", hErr(run { try await hwMake(s).state() }) != nil, true); check("Huawei project: \(what), no further request", s.reqs.count, 1)
        }
        s = hwStub([PROJ: [(200, projects)], ACT: [(200, j(["job_id": "j"]))]])
        let h2 = hwMake(s)
        _ = ok(run { try await h2.stop() }); _ = ok(run { try await h2.start() })
        check("Huawei stop and start", s.reqs.filter { $0.action == ACT }.map { canon($0.body ?? "") },
              [canon(#"{"os-stop":{"type":"SOFT","servers":[{"id":"\#(huuid)"}]}}"#), canon(#"{"os-start":{"servers":[{"id":"\#(huuid)"}]}}"#)])
        s = hwStub([PROJ: [(200, projects)], ONE: [(200, hserver())]])
        mixed("Huawei: no allowance to read", [ok(run { try await hwMake(s).allowance(now: now) }) == nil, s.reqs.count], [true, 0])
        for (what, id) in [("a bad region", "AP:" + huuid), ("a path", hregion + ":../x"), ("an id that isn't a UUID", hregion + ":42"), ("a Tencent id", tid)] {
            s = hwStub([:])
            mixed("Huawei: \(what) is never sent", [hErr(run { try await hwMake(s, id).state() }) == .unreadable(.huawei), hErr(run { try await hwMake(s, id).stop() }) == .unreadable(.huawei), hErr(run { try await hwMake(s, id).firewalls() }) == .unreadable(.huawei), s.reqs.count], [true, true, true, 0])
        }
        // the errors
        for (what, status, body, want) in [("401", 401, j(["error_code": "APIGW.0301", "error_msg": "verify aksk signature fail"]), CloudError.refused(.huawei)),
                                           ("a refused code", 400, j(["error_code": "APIGW.0301", "error_msg": "x"]), .refused(.huawei)),
                                           ("403", 403, j(["error_code": "APIGW.0302", "error_msg": "not allowed"]), .notAllowed(.huawei, "APIGW.0302: not allowed")),
                                           ("a code that denies", 400, j(["error": ["code": "APIGW.0306", "message": "no"]]), .notAllowed(.huawei, "APIGW.0306: no")),
                                           ("404", 404, j(["error_code": "Ecs.0114", "error_msg": "Instance could not be found"]), .notFound(.huawei, "Ecs.0114: Instance could not be found")),
                                           ("another error", 400, j(["code": "VPC.0001", "message": "bad"]), .api(.huawei, "VPC.0001: bad")),
                                           ("a bare 500", 500, "<html>", .api(.huawei, "HTTP 500"))] {
            s = hwStub([PROJ: [(200, projects)], ONE: [(status, body)]])
            check("Huawei: \(what)", hErr(run { try await hwMake(s).state() }), want); check("Huawei: \(what) is asked once", s.reqs.filter { $0.action == ONE }.count, 1)
        }
        s = hwStub([PROJ: [(200, projects)], ONE: [(429, j(["error_code": "APIGW.0308", "error_msg": "slow"])), (200, hserver())]])
        check("Huawei: the rate limit, then an answer", [ok(run { try await hwMake(s).state() })?.state, "\(s.reqs.filter { $0.action == ONE }.count)"], ["running", "2"])
        s = hwStub([PROJ: [(200, projects)], ONE: [(400, j(["error_code": "APIGW.0308", "error_msg": "slow"]))]])
        check("Huawei: the rate limit three times", [hErr(run { try await hwMake(s).state() }) == .rateLimited(.huawei), s.reqs.filter { $0.action == ONE }.count == 3], [true, true])
        s = hwStub([PROJ: [(200, projects)], ONE: [(200, "[]")]])
        check("Huawei: JSON of another shape", hErr(run { try await hwMake(s).state() }), .unreadable(.huawei))
        s = hwStub([PROJ: [(200, projects)], ONE: [(400, j(["error_code": "X", "error_msg": "key \(hsecret) and \(hkid) are wrong\nreally"]))]])
        let hleak = hErr(run { try await hwMake(s).state() })
        mixed("Huawei: the key in a provider's message is not repeated", [hleak?.errorDescription?.contains(hsecret), hleak?.errorDescription?.contains(hkid), hleak?.errorDescription?.contains("\n")], [false, false, false])
        // the firewall: the group, a shared one, and what is ours
        func hrule(_ n: Int, _ proto: String?, _ ports: String?, _ note: String = "", _ prefix: String? = "0.0.0.0/0", more: [String: Any] = [:]) -> [String: Any] {
            var r: [String: Any] = ["id": String(format: "%08d-0000-4000-8000-000000000000", n), "security_group_id": hsg, "direction": "ingress", "ethertype": (prefix ?? "").contains(":") ? "IPv6" : "IPv4",
                                    "action": "allow", "priority": 1, "description": note, "enabled": true]
            if let proto { r["protocol"] = proto }
            if let ports { r["multiport"] = ports }
            if let prefix { r["remote_ip_prefix"] = prefix }
            return r.merging(more) { _, b in b }
        }
        let hrules = [hrule(1, "tcp", "22"), hrule(2, nil, nil, "the group itself", nil, more: ["remote_group_id": hsg]), hrule(3, "udp", "51820", "VPN Sync: WireGuard"), hrule(4, "udp", "51820", "VPN Sync: WireGuard", "::/0"),
                      hrule(5, "tcp", "80,443", "web"), hrule(6, "udp", "1-65535", "out", more: ["direction": "egress"]), hrule(7, "icmp", nil), hrule(8, "tcp", "9", "x", more: ["action": "deny"]),
                      hrule(9, nil, "5000", "VPN Sync: both protocols"), hrule(10, "tcp", "8000-8100", "VPN Sync: Reality", "203.0.113.4/32"), hrule(11, "tcp", "7", "ag", nil, more: ["remote_address_group_id": "g"])]
        func hall(_ others: [[String: Any]]) -> String { j(["count": others.count + 1, "servers": [["id": huuid, "name": "tokyo-1", "security_groups": [["id": hsg, "name": "sg-default-smb"]]]] + others]) }
        let seoul: [String: Any] = ["id": "11111111-2222-4333-8444-555555555555", "name": "seoul-1", "security_groups": [["id": hsg, "name": "sg-default-smb"]]]
        let apart: [String: Any] = ["id": "11111111-2222-4333-8444-555555555556", "name": "apart", "security_groups": [["id": "c1c1c1c1-2222-4333-8444-555555555555", "name": "other"]]]
        let hfw = { (others: [[String: Any]], rules: [[String: Any]]) -> (KeyedStub, [CloudFirewall]) in
            let st = hwStub([PROJ: [(200, projects)], ONE: [(200, hserver())], RULES: [(200, j(["security_group_rules": rules]))], ALLS: [(200, hall(others))]])
            return (st, ok(run { try await hwMake(st).firewalls() }) ?? [])
        }
        var (hst, hfws) = hfw([], hrules)
        mixed("Huawei firewalls: the requests", [hst.reqs.map(\.action), hst.reqs[2].query["security_group_id"], hst.reqs[2].query["limit"], hst.reqs[3].query["limit"]], [[PROJ, ONE, RULES, ALLS], hsg, "2000", "1000"])
        mixed("Huawei firewalls: one for the group", [hfws.count, hfws.first?.id, hfws.first?.name, hfws.first?.others.count], [1, hsg, "sg-default-smb", 0])
        let hrs = hfws.first?.rules ?? []
        check("Huawei firewalls: the rules that let TCP or UDP in (none: both, none: every port)", hrs.map { "\($0.protocol) \($0.fromPort)-\($0.toPort) \(($0.cidrs ?? []) + ($0.ipv6Cidrs ?? []))" },
              ["tcp 22-22 [\"0.0.0.0/0\"]", "tcp 1-65535 [\"source:a security group\"]", "udp 1-65535 [\"source:a security group\"]", "udp 51820-51820 [\"0.0.0.0/0\"]", "udp 51820-51820 [\"::/0\"]", "tcp 80-80 [\"0.0.0.0/0\"]", "tcp 443-443 [\"0.0.0.0/0\"]",
               "tcp 5000-5000 [\"0.0.0.0/0\"]", "udp 5000-5000 [\"0.0.0.0/0\"]", "tcp 8000-8100 [\"203.0.113.4/32\"]", "tcp 7-7 [\"source:an address group\"]"])
        check("Huawei firewalls: ours is one protocol and one port, with the rule's id", hrs.map { ($0.ours ?? false) ? ($0.ids ?? []).joined() : "-" },
              ["-", "-", "-", "00000003-0000-4000-8000-000000000000", "00000004-0000-4000-8000-000000000000", "-", "-", "-", "-", "00000010-0000-4000-8000-000000000000", "-"])
        check("Huawei firewalls: each rule's firewall", Set(hrs.map(\.firewall)), [hsg])
        let hudp = ServerPort(vpn: "wireguard", proto: "udp", port: 51820)
        check("Huawei: a stop closes both of ours (IPv4 and IPv6)", FirewallPlan.closable(hudp, provider: .huawei, in: hfws).map { $0.rule.ids?.first ?? "" }, ["00000003-0000-4000-8000-000000000000", "00000004-0000-4000-8000-000000000000"])
        mixed("Huawei: a rule for a group of servers is a narrowed one: left as it is, nor ours to close", [FirewallPlan.opening(ServerPort(vpn: "x", proto: "tcp", port: 7), in: hfws) == .restricted(hfws[0]), FirewallPlan.closable(ServerPort(vpn: "x", proto: "tcp", port: 7), provider: .huawei, in: hfws).count], [true, 0])
        // a group other servers have too (every Flexus L instance of a region has the same one): named, and nothing is closable there
        (hst, hfws) = hfw([apart, seoul], hrules)
        mixed("Huawei firewalls: a shared group names the others in it", [hfws.first?.others, hst.reqs.last?.action], [["seoul-1"], ALLS])
        check("Huawei: nothing is closable in a shared group", FirewallPlan.closable(hudp, provider: .huawei, in: hfws).count, 0)
        check("Huawei: the phone leaves a shared group, closing and opening", [FirewallPlan.opening(ServerPort(vpn: "x", proto: "udp", port: 6000), in: hfws) == .shared(hfws[0]), hfws[0].rules.contains { $0.isExactly(hudp) && $0.ours == true }], [true, true])
        // more than one group
        let sg2 = "c1c1c1c1-2222-4333-8444-555555555555"
        s = hwStub([PROJ: [(200, projects)], ONE: [(200, j(["server": ["id": huuid, "security_groups": [["id": hsg, "name": "a"], ["id": sg2]]]]))],
                    RULES: [(200, j(["security_group_rules": [hrule(1, "tcp", "22")]])), (200, j(["security_group_rules": []]))], ALLS: [(200, hall([]))]])
        let two = ok(run { try await hwMake(s).firewalls() }) ?? []
        check("Huawei firewalls: each group is a firewall (a name that is none is its id)", two.map { "\($0.id) \($0.name) \($0.rules.count)" }, ["\(hsg) a 1", "\(sg2) \(sg2) 0"])
        s = hwStub([PROJ: [(200, projects)], ONE: [(200, j(["server": ["id": huuid, "security_groups": []]]))]])
        check("Huawei firewalls: none guards it", [ok(run { try await hwMake(s).firewalls() })?.count, s.reqs.count], [0, 2])
        for (what, server, rules) in [("a server without its groups", j(["server": ["id": huuid]]), j(["security_group_rules": []])), ("a group id that isn't one", j(["server": ["id": huuid, "security_groups": [["id": "../x"]]]]), "{}"),
                                      ("no rules list", hserver(), "{}"), ("a port that isn't one", hserver(), j(["security_group_rules": [hrule(1, "tcp", "x")]])),
                                      ("an address that isn't one", hserver(), j(["security_group_rules": [hrule(1, "tcp", "22", "", "../x")]])), ("a rule of ours with no UUID", hserver(), j(["security_group_rules": [hrule(1, "tcp", "22", "VPN Sync: x", more: ["id": "../x"])]]))] {
            s = hwStub([PROJ: [(200, projects)], ONE: [(200, server)], RULES: [(200, rules)], ALLS: [(200, hall([]))]])
            check("Huawei firewalls: \(what) is unreadable", hErr(run { try await hwMake(s).firewalls() }), .unreadable(.huawei))
        }
        // open: one request for each source, the family by the source
        (hst, hfws) = hfw([], hrules)
        let hf = hfws[0]
        s = hwStub([PROJ: [(200, projects)], ADD: [(201, j(["security_group_rule": ["id": "99999999-0000-4000-8000-000000000000"]]))]])
        _ = ok(run { try await hwMake(s).open(PortRule(fromPort: 51820, toPort: 51820, protocol: "udp", cidrs: ["0.0.0.0/0"], ipv6Cidrs: ["::/0"]), in: hf, note: "VPN Sync: WireGuard") })
        check("Huawei open: an IPv4 and an IPv6 source, a request each", s.reqs.filter { $0.action == ADD }.map { canon($0.body ?? "") },
              [canon("{\"security_group_rule\":{\"security_group_id\":\"\(hsg)\",\"direction\":\"ingress\",\"ethertype\":\"IPv4\",\"protocol\":\"udp\",\"multiport\":\"51820\",\"remote_ip_prefix\":\"0.0.0.0/0\",\"action\":\"allow\",\"priority\":1,\"description\":\"VPN Sync: WireGuard\"}}"),
               canon("{\"security_group_rule\":{\"security_group_id\":\"\(hsg)\",\"direction\":\"ingress\",\"ethertype\":\"IPv6\",\"protocol\":\"udp\",\"multiport\":\"51820\",\"remote_ip_prefix\":\"::/0\",\"action\":\"allow\",\"priority\":1,\"description\":\"VPN Sync: WireGuard\"}}")])
        s = hwStub([PROJ: [(200, projects)], ADD: [(201, "{}")]])
        _ = ok(run { try await hwMake(s).open(PortRule(fromPort: 8000, toPort: 8100, protocol: "tcp"), in: hf, note: "VPN Sync: Reality <b>") })
        let last = s.reqs.last?.json["security_group_rule"] as? [String: Any]
        mixed("Huawei open: no sources is everyone; a range as a-b; no < or > in the description", [s.reqs.filter { $0.action == ADD }.count, last?["multiport"] as? String, last?["description"] as? String], [2, "8000-8100", "VPN Sync: Reality b"])
        for (what, rule, f) in [("a source that isn't an address", PortRule(fromPort: 1, toPort: 1, protocol: "tcp", cidrs: ["0.0.0.0/0", "source:a security group"]), hf), ("a protocol that is no TCP or UDP", PortRule(fromPort: 1, toPort: 1, protocol: "icmp"), hf),
                                ("a group that isn't one", PortRule(fromPort: 1, toPort: 1, protocol: "tcp"), CloudFirewall(id: "../x", name: "", others: [], rules: []))] {
            s = hwStub([PROJ: [(200, projects)], ADD: [(201, "{}")]])
            mixed("Huawei open: \(what)", [hErr(run { try await hwMake(s).open(rule, in: f, note: "x") }) == .unreadable(.huawei), s.reqs.count], [true, 0])
        }
        s = hwStub([PROJ: [(200, projects)], ADD: [(201, "{}"), (400, j(["error_code": "VPC.0603", "error_msg": "too many rules"]))]])
        check("Huawei open: the second source fails with the API's reason", hErr(run { try await hwMake(s).open(PortRule(fromPort: 1, toPort: 1, protocol: "tcp", cidrs: ["0.0.0.0/0"], ipv6Cidrs: ["::/0"]), in: hf, note: "x") }), .api(.huawei, "VPC.0603: too many rules"))
        // close: by the rule's id, answered with nothing
        let hours = hrs.filter { $0.ours == true && $0.protocol == "udp" }
        let DEL = "DELETE /v3/\(hproj)/vpc/security-group-rules/"
        s = hwStub([PROJ: [(200, projects)], DEL + "00000003-0000-4000-8000-000000000000": [(204, "")], DEL + "00000004-0000-4000-8000-000000000000": [(204, "")]])
        let hs3 = hwMake(s)
        for r in hours { _ = ok(run { try await hs3.close(r, in: hf) }) }
        mixed("Huawei close: each rule by its id, no body", [s.reqs.filter { $0.action.hasPrefix("DELETE") }.map(\.action), s.reqs.allSatisfy { $0.body == nil }], [[DEL + "00000003-0000-4000-8000-000000000000", DEL + "00000004-0000-4000-8000-000000000000"], true])
        var hother = hours[0]; hother.ours = false
        var hbad = hours[0]; hbad.ids = ["../x"]
        for (what, rule, f) in [("a rule that isn't ours", hother, hf), ("no id", PortRule(fromPort: 1, toPort: 1, protocol: "udp", ours: true), hf), ("an id that isn't a UUID", hbad, hf), ("a group that isn't one", hours[0], CloudFirewall(id: "../x", name: "", others: [], rules: []))] {
            s = hwStub([PROJ: [(200, projects)]])
            mixed("Huawei close: \(what) is never sent", [hErr(run { try await hwMake(s).close(rule, in: f) }) == .unreadable(.huawei), s.reqs.count], [true, 0])
        }
        let said2 = thrown2.flatMap { e -> [String] in [e.localizedDescription, String(describing: e), "\(e)"] }.joined(separator: "\n")
        check("no Huawei error says a secret or a key's id", [said2.contains(hsecret), said2.contains(hkid)], [false, false])

        // what was thrown never has the key in it, and the key was only in the signatures
        let said = thrown.flatMap { e -> [String] in [e.localizedDescription, String(describing: e), "\(e)"] }.joined(separator: "\n")
        check("no error says a secret or a key's id", [said.contains(ksecret), said.contains(asecret), said.contains(kid), said.contains(akey)], [false, false, false, false])
        check("the secrets were only in the signing, and the signatures were right", [KeyedStub.secretLeaks, KeyedStub.badSignature, KeyedStub.unexpected, KeyedStub.total > 0 ? 1 : 0], [0, 0, 0, 1])
    }

    // MARK: the Mac's questions about firewalls that guard other servers too

    final class Asked { var questions: [String] = []; var runs: [String] = [] }

    /// FirewallQuestions.ask with stand-ins: `yes` the ids said yes to; `answers` what each run again prints and exits
    /// with, in turn. What was asked (an id, with the ports when the yes opens them all) and what ran ("cmd | ids").
    static func questions(_ args: [String], first: (Int32, String), yes: Set<String>, answers: [(Int32, String)], fwOK: [String] = [])
        -> (end: (code: Int32, out: String, declined: [SharedFirewall])?, asked: Asked) {
        let asked = Asked()
        var left = answers
        let end = ok(run { () async -> (code: Int32, out: String, declined: [SharedFirewall]) in
            await FirewallQuestions.ask(args, server: "tokyo", fwOK: fwOK, first: first,
                question: { (f: SharedFirewall, opening: [String]?) async -> Bool in
                    asked.questions.append(f.id + (opening.map { " opens " + $0.joined(separator: ",") } ?? ""))
                    return yes.contains(f.id)
                },
                again: { (cmd: [String], ok: [String]) async -> (Int32, String) in
                    asked.runs.append(cmd.joined(separator: " ") + " | " + ok.joined(separator: " "))
                    return left.isEmpty ? (0, "") : left.removeFirst()
                })
        })
        return (end, asked)
    }

    static func firewallQuestions() {
        let a = "FIREWALL_SHARED=7\tweb\tosaka (not on this Mac)\n", b = "FIREWALL_SHARED=8\tlab\tlab-1 (not on this Mac)\n"
        let change = ["ports", "set", "tokyo", "wireguard", "51999"]
        // a port change names them one at a time: each is asked about, and the run again has a yes for those only
        var (end, asked) = questions(change, first: (3, a), yes: ["7", "8"], answers: [(3, b), (0, "CHANGED=wireguard udp 51999\n")])
        check("questions: each firewall, one at a time", asked.questions, ["7", "8"])
        check("questions: runs again with the ids given a yes, never --yes", asked.runs, ["ports set tokyo wireguard 51999 | 7", "ports set tokyo wireguard 51999 | 7 8"])
        check("questions: the last run's answer", [end?.code == 0, end?.out == "CHANGED=wireguard udp 51999\n", end?.declined.isEmpty == true], [true, true, true])
        // a no to the second: no run again for it, and it is said
        (end, asked) = questions(change, first: (3, a), yes: ["7"], answers: [(3, b)])
        check("questions: a no", [asked.runs.count, Int(end?.code ?? 0)], [1, 3])
        check("questions: the no is told", end?.declined.map(\.id), ["8"])
        // one named again isn't asked about twice
        (end, asked) = questions(change, first: (3, a), yes: ["7"], answers: [(3, a)])
        check("questions: never twice", [asked.questions.count, asked.runs.count], [1, 1])
        // a no to the first: nothing runs again
        (end, asked) = questions(change, first: (3, a + b), yes: ["8"], answers: [(3, a)])
        check("questions: two named at once, each asked", asked.questions, ["7", "8"])
        check("questions: the run again has only the yes", asked.runs, ["ports set tokyo wireguard 51999 | 8"])
        (end, asked) = questions(change, first: (3, a), yes: [], answers: [])
        check("questions: a no, nothing again", [asked.runs.count, end?.declined.count ?? 0], [0, 1])
        // after an install: vpn-sync ports open, which opens every VPN port of the server there; the question says which
        let install = "  Hetzner firewall left as it is: allow UDP 51820 in the Hetzner console, or run this again with --yes\n" +
            "  Hetzner firewall left as it is: allow TCP 443 in the Hetzner console, or run this again with --yes\n" + a
        (end, asked) = questions(["server", "install", "tokyo"], first: (0, install), yes: ["7"], answers: [(0, "opened\n")])
        check("questions: an install's question names the ports a yes opens", asked.questions, ["7 opens UDP 51820,TCP 443"])
        check("questions: and runs vpn-sync ports open", asked.runs, ["ports open tokyo | 7"])
        check("questions: the install's own code, both outputs", [end?.code == 0, end?.out == install + "opened\n"], [true, true])
        (end, asked) = questions(["server", "install", "tokyo"], first: (0, install), yes: ["7"], answers: [(1, "failed\n")])
        check("questions: a run again that fails", end?.code, 1)
        // a start after Stop and Close Ports for All: the ports it closed in that firewall stay closed without a yes, so it asks
        (end, asked) = questions(["cloud", "start", "tokyo", "--wait"], first: (0, "  ! couldn't open UDP 51820 in the Hetzner firewall\n" + a),
                                 yes: ["7"], answers: [(0, "opened\n")])
        check("questions: a start asks, and runs vpn-sync ports open", [asked.questions, asked.runs], [["7 opens "], ["ports open tokyo | 7"]])
        // what asks nothing: a stop (its ports stay open there), an uninstall, a failed command; one given a yes before
        for args in [["cloud", "stop", "tokyo"], ["server", "uninstall", "tokyo", "--yes"]] {
            (end, asked) = questions(args, first: (0, a), yes: ["7"], answers: [])
            check("questions: none for \(args[0]) \(args[1])", [asked.questions.count, asked.runs.count], [0, 0])
        }
        (end, asked) = questions(["ports", "open", "tokyo"], first: (1, a), yes: ["7"], answers: [])
        check("questions: ports open asks even when it failed elsewhere", asked.questions, ["7 opens "])
        (end, asked) = questions(["addon", "tokyo", "install", "tuic"], first: (1, a), yes: ["7"], answers: [])
        check("questions: none after a failed install", asked.questions.count, 0)
        (end, asked) = questions(["cloud", "stop", "tokyo"], first: (0, a + b), yes: [], answers: [], fwOK: ["7"])
        check("questions: a stop with its yes asks nothing more", asked.questions.count, 0)
        (end, asked) = questions(change, first: (3, a + b), yes: ["8"], answers: [], fwOK: ["7"])
        check("questions: one given a yes before isn't asked about", [asked.questions, asked.runs], [["8"], ["ports set tokyo wireguard 51999 | 7 8"]])
        check("ports left open", FirewallQuestions.portsLeftOpen("  Hetzner firewall: TCP 8446 left open (run this again with --yes to close it for the others too)\n  Vultr firewall: UDP 20000-20100 left open (x)\n"),
              ["TCP 8446", "UDP 20000-20100"])
    }

    // MARK: the file the Mac exports

    /// ServerBundle.swift as 1.6.0 had it: no provider, no provider id, no tokens.
    struct OldExportedServer: Codable, Hashable {
        var name: String; var host: String; var user: String; var port: Int
        var jump: String?; var privateIP: String?; var lastIP: String?
        var hostKey: String; var key: String
        var altPort: Int? = nil; var region: String? = nil; var instance: String? = nil
    }
    struct OldPayload: Codable { var exported: Date; var servers: [OldExportedServer]; var aws: AWSKey? = nil }

    static func exportFile() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let tokens = ["hetzner": "hz-token", "vultr": "vu-token"]
        let new = ExportedServer(name: "tokyo", host: "203.0.113.5", user: "root", port: 22, jump: nil, privateIP: nil, lastIP: "203.0.113.5",
                                 hostKey: "ssh-ed25519 AAAA", key: "KEY", altPort: 2222, region: nil, instance: nil, provider: "hetzner", providerID: "42")
        let old = try? dec.decode(OldPayload.self, from: enc.encode(ServerBundle.Payload(exported: date, servers: [new], aws: AWSKey(keyID: "AK", secret: "S"), tokens: tokens)))
        check("1.7.0 file in 1.6.0: the server", old?.servers, [OldExportedServer(name: "tokyo", host: "203.0.113.5", user: "root", port: 22, jump: nil, privateIP: nil,
                                                                                  lastIP: "203.0.113.5", hostKey: "ssh-ed25519 AAAA", key: "KEY", altPort: 2222)])
        check("1.7.0 file in 1.6.0: the rest", [old?.exported == date, old?.aws == AWSKey(keyID: "AK", secret: "S")], [true, true])
        let older = OldPayload(exported: date, servers: [OldExportedServer(name: "osaka", host: "h", user: "u", port: 22, jump: "tokyo", privateIP: "10.0.0.2", lastIP: nil,
                                                                           hostKey: "k", key: "K", altPort: nil, region: "ap-northeast-1", instance: "osaka-1")], aws: nil)
        let now = try? dec.decode(ServerBundle.Payload.self, from: enc.encode(older))
        check("1.6.0 file in 1.7.0: the server", [now?.servers.first?.name, now?.servers.first?.region, now?.servers.first?.instance, now?.servers.first?.jump], ["osaka", "ap-northeast-1", "osaka-1", "tokyo"])
        check("1.6.0 file in 1.7.0: no provider, no tokens", [now?.servers.first?.provider, now?.servers.first?.providerID, now?.tokens?.keys.first], [nil, nil, nil])
        check("1.6.0 file in 1.7.0: no key", now?.aws == nil, true)
        // sealed and opened
        let sealed = try? ServerBundle.seal([new], tokens: tokens, passphrase: "ABCD-EFGH-JKLM-NPQR")
        let opened = sealed.flatMap { try? ServerBundle.open($0, passphrase: "abcd efgh jklm npqr") }
        check("sealed: the tokens", opened?.tokens, tokens)
        check("sealed: the provider and its id", [opened?.servers.first?.provider, opened?.servers.first?.providerID], ["hetzner", "42"])
        let plain = try? ServerBundle.seal([new], tokens: [:], passphrase: "ABCD-EFGH-JKLM-NPQR")
        check("sealed: no tokens is none", plain.flatMap { try? ServerBundle.open($0, passphrase: "ABCD-EFGH-JKLM-NPQR") }?.tokens == nil, true)
        check("sealed: the version stays 1", (sealed.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["version"] as? Int, 1)
        check("sealed: a wrong passphrase", sealed.flatMap { try? ServerBundle.open($0, passphrase: "WXYZ") } == nil, true)
        // regression checks for audit fixes
        let badVer = Data(#"{"format":"vpnsync-servers","version":0,"kdf":"pbkdf2-sha256","rounds":600000,"salt":"AAAA","box":"AAAA"}"#.utf8)
        do { _ = try ServerBundle.open(badVer, passphrase: "ABCD"); check("version 0 rejected", false, true) }
        catch ServerBundleError.notABundle { check("version 0 rejected", true, true) }
        catch { check("version 0 rejected", false, true) }
        let shortBox = Data(#"{"format":"vpnsync-servers","version":1,"kdf":"pbkdf2-sha256","rounds":600000,"salt":"AAAAAAAAAAAAAAAAAAAAAA==","box":"AAAA"}"#.utf8)
        do { _ = try ServerBundle.open(shortBox, passphrase: "ABCD"); check("short box is notABundle", false, true) }
        catch ServerBundleError.notABundle { check("short box is notABundle", true, true) }
        catch { check("short box is notABundle", false, true) }
        check("lightsail bad region rejected", CloudServers.make(.lightsail, id: "tokyo", region: "evil.com#", aws: AWSKey(keyID: "k", secret: "s"), token: nil) == nil, true)
        check("lightsail empty id rejected", CloudServers.make(.lightsail, id: "", region: "ap-northeast-1", aws: AWSKey(keyID: "k", secret: "s"), token: nil) == nil, true)
        check("CloudJSON.span rejects dict/bool/huge", [CloudJSON.span(["a": 1]) == nil, CloudJSON.span(false) == nil, CloudJSON.span(true) == nil, CloudJSON.span(1e30) == nil], [true, true, true, true])
        check("CloudJSON.int64 exact 64-bit", CloudJSON.int64(NSNumber(value: Int64(1234567890123456789))), Int64(1234567890123456789))
        check("CloudJSON.num rejects bool", [CloudJSON.num(NSNumber(value: true)) == nil, CloudJSON.num(NSNumber(value: false)) == nil], [true, true])
        // UTC month end stays Jan 1 across all timezones (including America/Santiago)
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let jan1 = utc.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0))!
        let allow = DataAllowance(allowanceGB: 1000, inBytes: 0, outBytes: 0, rate: 0, monthEnd: jan1, updated: jan1.addingTimeInterval(-86400))
        check("endText is UTC day", allow.endText.contains("1") && !allow.endText.contains("31"), true)
        check("ServerDay rejects rolled-over date", ServerDay.date("2026-02-31") == nil, true)
        check("prettyClientApp without underscore", prettyClientApp("net.openvpn.connect.ios"), "OpenVPN Connect")
        check("LimitSize trims whitespace", LimitSize.bytes(" 20 ", .gb), 20 * 1_073_741_824)
        check("FirewallQuestions positional check", FirewallQuestions.stepAgain(["addon", "on", "uninstall", "custom"], code: 0, server: "on") == nil, true)
        var ua = UsageState(); ua.day = "2026-11-30"
        ua.person = ["d1": "Pat"]; ua.usage["d1"] = DeviceUsage(todayDown: 90, todayUp: 0, monthDown: 90, monthUp: 0)
        ua.personLimits["Pat"] = UsageLimit(daily: 100, monthly: 0, pauses: false)
        ua.paused["d2"] = PauseInfo(reason: "hours", since: "2026-11-30")
        let attn = ua.limitAttention(warn: 0.8)
        check("limitAttention counts personLimits and ignores hours", [attn.paused, attn.near], [0, 1])
    }

    // MARK: OpenSSHKey, Lightsail/SigV4, Probe, PORTRANGE & deduplicated helpers

    static func openSSHKeyTests() {
        func sshStr(_ d: Data) -> Data {
            var n = UInt32(d.count).bigEndian
            return Data(bytes: &n, count: 4) + d
        }
        func makePEM(seed: Data, pubInField: Data, pubInSecret: Data, cipher: String = "none", type: String = "ssh-ed25519") -> String {
            var priv = Data([0x11, 0x22, 0x33, 0x44, 0x11, 0x22, 0x33, 0x44])
            priv += sshStr(Data(type.utf8))
            priv += sshStr(pubInField)
            priv += sshStr(seed + pubInSecret)
            priv += sshStr(Data("test".utf8))
            var body = Data("openssh-key-v1".utf8) + Data([0])
            body += sshStr(Data(cipher.utf8)) + sshStr(Data("none".utf8)) + sshStr(Data())
            var count = UInt32(1).bigEndian
            body += Data(bytes: &count, count: 4)
            body += sshStr(sshStr(Data(type.utf8)) + sshStr(pubInField))
            body += sshStr(priv)
            return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(body.base64EncodedString())\n-----END OPENSSH PRIVATE KEY-----\n"
        }
        let k = Curve25519.Signing.PrivateKey()
        let seed = k.rawRepresentation, pub = k.publicKey.rawRepresentation
        let valid = makePEM(seed: seed, pubInField: pub, pubInSecret: pub)
        check("OpenSSHKey valid Ed25519", (try? OpenSSHKey.ed25519(fromPEM: valid))?.rawRepresentation, seed)
        let wrapped = "note before key\n  " + valid.replacingOccurrences(of: "\n", with: "\n  ") + "\ntrailing text\n"
        check("OpenSSHKey strips surrounding prose & indentation", (try? OpenSSHKey.ed25519(fromPEM: wrapped))?.rawRepresentation, seed)
        let badPub = makePEM(seed: seed, pubInField: Data(repeating: 0, count: 32), pubInSecret: pub)
        do { _ = try OpenSSHKey.ed25519(fromPEM: badPub); check("OpenSSHKey rejects pubkey mismatch", false, true) }
        catch SSHKeyError.malformed { check("OpenSSHKey rejects pubkey mismatch", true, true) }
        catch { check("OpenSSHKey rejects pubkey mismatch", false, true) }
        let enc = makePEM(seed: seed, pubInField: pub, pubInSecret: pub, cipher: "aes256-ctr")
        do { _ = try OpenSSHKey.ed25519(fromPEM: enc); check("OpenSSHKey rejects encrypted", false, true) }
        catch SSHKeyError.encrypted { check("OpenSSHKey rejects encrypted", true, true) }
        catch { check("OpenSSHKey rejects encrypted", false, true) }
        let rsa = makePEM(seed: seed, pubInField: pub, pubInSecret: pub, type: "ssh-rsa")
        do { _ = try OpenSSHKey.ed25519(fromPEM: rsa); check("OpenSSHKey rejects non-ed25519", false, true) }
        catch SSHKeyError.notEd25519("ssh-rsa") { check("OpenSSHKey rejects non-ed25519", true, true) }
        catch { check("OpenSSHKey rejects non-ed25519", false, true) }
        do { _ = try OpenSSHKey.ed25519(fromPEM: "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n"); check("OpenSSHKey requires END marker", false, true) }
        catch SSHKeyError.notOpenSSH { check("OpenSSHKey requires END marker", true, true) }
        catch { check("OpenSSHKey requires END marker", false, true) }

        // what a key that can't be used IS, with keys made here and thrown away
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vpnsync-keys-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func made(_ name: String, _ args: [String]) -> String {
            let file = dir.appendingPathComponent(name)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
            p.arguments = ["-q", "-C", "test", "-f", file.path] + args
            p.standardOutput = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
            return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        }
        func why(_ pem: String) -> (String, Bool) {
            do { _ = try OpenSSHKey.ed25519(fromPEM: pem); return ("usable", false) }
            catch let e as SSHKeyError { return (e.errorDescription ?? "", e.newKeyHelps) }
            catch { return ("\(error)", false) }
        }
        func said(_ name: String, _ pem: String, _ sentence: String, newKey: Bool) {
            let w = why(pem)
            check("OpenSSHKey says what \(name) is", w.0, sentence)
            check("OpenSSHKey: a new key \(newKey ? "helps" : "doesn't help") with \(name)", w.1, newKey)
        }
        let isRSA = "This is an RSA key. An iPhone can't use this kind of key."
        let isECDSA = "This is an ECDSA key. An iPhone can't use this kind of key."
        said("an old RSA key", made("rsa", ["-t", "rsa", "-b", "2048", "-m", "PEM", "-N", ""]), isRSA, newKey: true)
        said("an RSA key in OpenSSH's format", made("rsa2", ["-t", "rsa", "-b", "2048", "-N", ""]), isRSA, newKey: true)
        said("an old ECDSA key", made("ec", ["-t", "ecdsa", "-m", "PEM", "-N", ""]), isECDSA, newKey: true)
        said("an ECDSA key in OpenSSH's format", made("ec2", ["-t", "ecdsa", "-N", ""]), isECDSA, newKey: true)
        said("a PKCS#8 key", made("p8", ["-t", "rsa", "-b", "2048", "-m", "PKCS8", "-N", ""]),
             "This key is saved in the PKCS#8 format, which an iPhone can't read.", newKey: true)
        let locked = "The key has a passphrase; use a key without one."
        said("an old key with a passphrase", made("rsa3", ["-t", "rsa", "-b", "2048", "-m", "PEM", "-N", "secret123"]), locked, newKey: false)
        said("a PKCS#8 key with a passphrase", made("p83", ["-t", "rsa", "-b", "2048", "-m", "PKCS8", "-N", "secret123"]), locked, newKey: false)
        said("an OpenSSH key with a passphrase", made("ed3", ["-t", "ed25519", "-N", "secret123"]), locked, newKey: false)
        said("a PuTTY key", "PuTTY-User-Key-File-3: ssh-ed25519\nEncryption: none\n", "This is a PuTTY key (.ppk), which an iPhone can't read.", newKey: false)
        said("something else", "hello\n", "The key isn't in OpenSSH format.", newKey: false)
        check("OpenSSHKey takes what ssh-keygen -t ed25519 writes", why(made("ed", ["-t", "ed25519", "-N", ""])).0, "usable")
    }

    final class LightsailStub: CloudTransport {
        var responses: [String: (Int, String)]
        var targets: [String] = []
        var auths: [String] = []
        init(_ responses: [String: (Int, String)]) { self.responses = responses }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let target = request.value(forHTTPHeaderField: "x-amz-target") ?? ""
            targets.append(target)
            auths.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            let (code, body) = responses[target] ?? (404, "{}")
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    static func lightsailAndRetryTests() {
        let key = AWSKey(keyID: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        check("SigV4 amzDate UTC format", SigV4.amzDate(d), "20231114T221320Z")
        let auth = SigV4.authorization(method: "POST", path: "/", query: "", headers: ["host": "lightsail.ap-northeast-1.amazonaws.com", "x-amz-date": "20231114T221320Z"],
                                       body: Data("{}".utf8), region: "ap-northeast-1", service: "lightsail", date: "20231114T221320Z", key: key)
        check("SigV4 auth header format", auth.hasPrefix("AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20231114/ap-northeast-1/lightsail/aws4_request, SignedHeaders=host;x-amz-date, Signature="), true)

        let stub = LightsailStub([
            "Lightsail_20161128.GetInstance": (200, #"{"instance":{"state":{"name":"running"},"publicIpAddress":"203.0.113.5","isStaticIp":true,"networking":{"monthlyTransfer":{"gbPerMonthAllocated":1000}}}}"#),
            "Lightsail_20161128.GetInstancePortStates": (200, #"{"portStates":[{"fromPort":443,"toPort":443,"protocol":"tcp","state":"open","cidrs":["0.0.0.0/0"]},{"fromPort":20000,"toPort":50000,"protocol":"udp","state":"open","cidrs":["0.0.0.0/0"]}]}"#),
            "Lightsail_20161128.StopInstance": (200, "{}"),
            "Lightsail_20161128.StartInstance": (200, "{}"),
            "Lightsail_20161128.OpenInstancePublicPorts": (200, "{}"),
            "Lightsail_20161128.CloseInstancePublicPorts": (200, "{}"),
            "Lightsail_20161128.GetInstanceMetricData": (200, #"{"metricData":[{"timestamp":1700000000,"sum":1073741824}]}"#)
        ])
        let srv = CloudServers.make(.lightsail, id: "tokyo", region: "ap-northeast-1", aws: key, token: nil, transport: stub)!
        let inst = ok(run { try await srv.state() })
        check("LightsailServer state via transport", inst, CloudInstance(state: "running", ip: "203.0.113.5", staticIP: true))
        let fws = ok(run { try await srv.firewalls() }) ?? []
        check("LightsailServer firewalls count", fws.first?.rules.count, 2)
        let allow = ok(run { try await srv.allowance(now: d) }) ?? nil
        check("LightsailServer allowance GB & used", [Int(allow?.allowanceGB ?? 0), Int(allow?.used ?? 0)], [1000, 2 * 1_073_741_824])
        _ = ok(run { try await srv.stop(); try await srv.start() })
        check("LightsailServer signed all requests", stub.auths.allSatisfy { $0.hasPrefix("AWS4-HMAC-SHA256 ") }, true)

        let denied = LightsailStub(["Lightsail_20161128.StopInstance": (400, #"{"__type":"AccessDeniedException","message":"User is not authorized"}"#)])
        let deniedSrv = CloudServers.make(.lightsail, id: "tokyo", region: "ap-northeast-1", aws: key, token: nil, transport: denied)!
        var gotDenied = false
        _ = run { do { try await deniedSrv.stop() } catch LightsailError.notAllowed("StopInstance") { gotDenied = true } catch {} }
        check("LightsailServer AccessDenied maps to notAllowed", gotDenied, true)

        // CloudHTTP Retry-After parsing
        let url = URL(string: "https://example.test/")!
        let r1 = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "12"])!
        let r2 = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "999"])!
        let r3 = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "soon"])!
        check("CloudHTTP.retryAfter parses and clamps", [CloudHTTP.retryAfter(r1), CloudHTTP.retryAfter(r2), CloudHTTP.retryAfter(r3)], [12.0, 60.0, nil])
    }

    static func probeTests() {
        // RFC 7693 BLAKE2s-256("abc")
        let h = SigV4.hex(BLAKE2s.hash(Data("abc".utf8)))
        check("BLAKE2s RFC 7693 vector", h, "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982")
        let sPriv = Curve25519.KeyAgreement.PrivateKey(), pPriv = Curve25519.KeyAgreement.PrivateKey()
        let wgInit = try? WireGuardProbe.initiation(serverPublic: sPriv.publicKey.rawRepresentation, probePrivate: pPriv.rawRepresentation)
        check("WireGuardProbe initiation is 148 bytes type 1", [wgInit?.count ?? 0, Int(wgInit?.first ?? 0)], [148, 1])
        let ovpn = OpenVPNProbe.hardReset(key: Data(repeating: 0xAB, count: 256))
        check("OpenVPNProbe hardReset length & opcode", [ovpn.count, Int(ovpn.first ?? 0)], [54, 7 << 3])
        let hello = TLSProbe.clientHello(sni: "www.example.com")
        check("TLSProbe ClientHello record header & SNI", [Array(hello.prefix(3)) == [0x16, 0x03, 0x01], hello.range(of: Data("www.example.com".utf8)) != nil], [true, true])
        // ProbeKeys & staticKey CRLF parsing
        let hexKey = String(repeating: "01", count: 256)
        let keyFile = "-----BEGIN OpenVPN Static key V1-----\r\n\(hexKey)\r\n-----END OpenVPN Static key V1-----\r\n"
        let probeText = "REALITY_SNI example.com\nWG_SERVER \(sPriv.publicKey.rawRepresentation.base64EncodedString())\nTLSCRYPT \(Data(keyFile.utf8).base64EncodedString())\n"
        let pk = ProbeKeys(text: probeText)
        check("ProbeKeys parses CRLF staticKey", [pk.realitySNI == "example.com", pk.wgServer == sPriv.publicKey.rawRepresentation, pk.tlsCrypt?.count == 256], [true, true, true])
        let rep = ProbeReport(probes: [
            PortProbe(vpn: "ssh", proto: "tcp", port: 22, result: .answered(ms: 10)),
            PortProbe(vpn: "wireguard", proto: "udp", port: 51820, result: .noAnswer),
            PortProbe(vpn: "openvpn", proto: "tcp", port: 443, result: .failed("no key"))
        ], network: "Wi-Fi")
        check("ProbeReport silent excludes ssh and failed", rep.silent.map(\.vpn), ["wireguard"])
    }

    static func portRangeAndHelpers() {
        var sp = SnapshotParser()
        var snap: ServerSnapshot?
        for line in ["SNAPSHOT\t1000", "PORT\thysteria2\tudp\t8444", "PORTRANGE\thysteria2\tudp\t20000\t50000", "END"] {
            if let s = sp.feed(line) { snap = s }
        }
        let ports = snap?.ports ?? []
        check("SnapshotParser parses PORTRANGE", ports.count, 2)
        check("ServerPort.text formats port + range", ports.text("hysteria2"), "UDP 8444, 20000-50000")
        check("ServerPort.parse matches SnapshotParser", ServerPort.parse("PORT\thysteria2\tudp\t8444\nPORTRANGE\thysteria2\tudp\t20000\t50000\n"), ports)
        // Pocket ID's TCP 80 has a listener only during a certificate check: kept among the ports, and not probed
        let pocketPorts = ServerPort.parse("PORT\tpocketid\ttcp\t8449\nPORT\tpocketid\ttcp\t80\nPORT\tmine\ttcp\t80\n")
        check("Pocket ID's TCP 80 stays among the ports", pocketPorts.text("pocketid"), "TCP 8449, 80")
        check("and isn't probed, another's TCP 80 is", pocketPorts.filter { !$0.isQuiet }.map { "\($0.vpn) \($0.port)" }, ["pocketid 8449", "mine 80"])
        let hop = ports[1]
        let fw = CloudFirewall(id: "lightsail", name: "Lightsail", others: [], rules: [PortRule(fromPort: 20000, toPort: 50000, protocol: "udp", cidrs: ["0.0.0.0/0"], firewall: "lightsail")])
        check("FirewallPlan handles PORTRANGE closable/open/closed", [
            FirewallPlan.closable(hop, provider: .lightsail, in: [fw]).count == 1,
            FirewallPlan.opening(hop, in: [fw]) == .allowed,
            FirewallPlan.isClosed(hop, in: [fw]) == false,
            FirewallPlan.newRule(hop, provider: .hetzner, in: [], into: fw).toPort == 50000
        ], [true, true, true, true])
        check("ReachLog.safeFileName", [ReachLog.safeFileName("Tokyo-1") == "Tokyo-1", !ReachLog.safeFileName("../a/b").contains("/")], [true, true])
        check("SetupLink.invite", SetupLink.invite(in: "INVITE\tphone\t1800000000\t0\n", for: "phone")?.opened == nil, true)
        check("ServerUpkeep.updatedPrograms", ServerUpkeep.updatedPrograms("server: UPDATED\txray\t1.0\t2.0\n").map(\.new), ["2.0"])
        let allowOver = DataAllowance(kv: ["ALLOWANCE_GB": "100", "IN": "60000000000", "OUT": "80000000000", "RATE": "1000", "MONTH_END": "1800000000"], now: Date(timeIntervalSince1970: 1_799_000_000))!
        check("DataAllowance barMetrics scales over 100%", allowOver.barMetrics.scale > 1.0 && allowOver.barMetrics.usedFraction <= 1.0, true)
        // Daily budget pace (Dec has 31 days -> 310 GiB / 31 == 10 GiB/day)
        let dec = Date(timeIntervalSince1970: 1_796_515_200) // 2026-12-06 UTC
        let allowDec = DataAllowance(allowanceGB: 310, inBytes: 0, outBytes: 0, rate: 0, monthEnd: DataAllowance.month(dec).end, updated: dec)
        // the overage guard goes by the month of the reading: not one that's over by the time it's there, nor a new month's first hours
        let (decStart, decEnd) = DataAllowance.month(dec)
        let nearly = { (at: Date) in DataAllowance(allowanceGB: 100, inBytes: 0, outBytes: 96 << 30, rate: 0, monthEnd: decEnd, updated: at) }
        check("the month of a reading that came late", [nearly(dec).monthKey, nearly(decEnd.addingTimeInterval(5)).monthKey], ["2026-12", "2026-12"])
        check("the readings the guard goes by", [dec, decEnd.addingTimeInterval(5), decStart.addingTimeInterval(600), decStart.addingTimeInterval(7200)].map { OverageGuard.counts(nearly($0)) }, [true, false, false, true])
        let g = ServerGuard.parse("that isn't this month\nGUARD\ton\t2199023255552\tout\t1400000000000\t2026-12\t1765800000\t2\ttv,mac\n")
        check("the server's guard", g, ServerGuard(on: true, allowance: 2_199_023_255_552, outOnly: true, used: 1_400_000_000_000, month: "2026-12", told: Date(timeIntervalSince1970: 1_765_800_000), paused: 2, kept: ["tv", "mac"]))
        check("its words", [g?.keptText, g?.pausedText], ["Never paused: mac, tv.", "It has paused 2 devices until the next month."])
        let g0 = ServerGuard.parse("GUARD\ton\t1000\tboth\t0\t-\t0\t0\t-\n")
        check("a new one", [g0?.on == true, g0?.month == nil, g0?.told == nil, g0?.kept == [], g0?.pausedText == nil, g0?.keptText == "No device is kept: it would pause all of them."], [true, true, true, true, true, true])
        check("off, and none", [ServerGuard.parse("GUARD\toff\n"), ServerGuard.parse("usage: vpn-usage\n"), ServerGuard.parse("GUARD\ton\t5\n")], [ServerGuard(), nil, nil])
        check("the guard, in JSON", [ServerGuard.parseJSON("connected\n{\"on\": true, \"allowance_bytes\": 2199023255552, \"counts\": \"out\", \"used_bytes\": 1400000000000, \"month\": \"2026-12\", \"provider_read_at\": 1765800000, \"paused\": 2, \"kept\": [\"tv\", \"mac\"]}"),
                                     ServerGuard.parseJSON("{\"on\": false, \"kept\": []}"), ServerGuard.parseJSON("vpn-sync: no")], [g, ServerGuard(), nil])
        check("under 95%: not", OverageGuard.counts(DataAllowance(allowanceGB: 100, inBytes: 0, outBytes: 94 << 30, rate: 0, monthEnd: decEnd, updated: dec)), false)
        check("DataAllowance.dailyBudget divides by month days", Int64(allowDec.dailyBudget.rounded()), Int64(10 * DataAllowance.gib))
        // Uncounted traffic estimation (ignores ~5-8% VPN overhead, surfaces >10% excess & one-way server traffic)
        let gb: Int64 = 1_073_741_824
        check("uncountedBytes ignores 6% VPN encapsulation overhead", UsageState.uncountedBytes(serverRx: Int64(10.6 * Double(gb)), serverTx: Int64(10.6 * Double(gb)), countedVPN: 10 * gb), 0)
        check("uncountedBytes detects uncounted Reality/add-on traffic", UsageState.uncountedBytes(serverRx: 16 * gb, serverTx: 16 * gb, countedVPN: 10 * gb), 6 * gb)
        check("uncountedBytes detects one-way server updates", UsageState.uncountedBytes(serverRx: 2 * gb, serverTx: 50_000_000, countedVPN: 0), 2 * gb)
        // UsageState.totalUsage and personRows rollup (including unassigned bucket)
        var us = UsageState()
        us.usage["tv"] = DeviceUsage(todayDown: 100, todayUp: 50, monthDown: 1000, monthUp: 200)
        us.usage["phone"] = DeviceUsage(todayDown: 40, todayUp: 10, monthDown: 300, monthUp: 100)
        us.usage["guest"] = DeviceUsage(todayDown: 20, todayUp: 5, monthDown: 500, monthUp: 50)
        us.person["tv"] = "Alex"; us.person["phone"] = "Alex"
        check("UsageState.totalUsage sums devices", [us.totalUsage.today, us.totalUsage.month], [225, 2150])
        let pMonth = us.personRows(byMonth: true)
        check("UsageState.personRows groups person + unassigned", pMonth.map { "\($0.name ?? "other"):\($0.deviceCount):\($0.usage.month)" }, ["Alex:2:1600", "other:1:550"])
        // GuestPass helpers & Multi-Server link combiner
        check("GuestPass.nextName picks first free", GuestPass.nextName(existing: ["Guest-1", "guest-2", "tv"]), "guest-3")
        let combined = GuestPass.combineLinks([
            ("Tokyo", ["vless://u@1.2.3.4:443#phone-reality"]),
            ("USA", ["hysteria2://p@5.6.7.8:8444#phone-hy2", "vless://u@1.2.3.4:443#Tokyo%20%C2%B7%20phone-reality"])
        ])
        check("GuestPass.combineLinks prefixes server and dedupes", combined.count, 2)
        check("GuestPass.combineLinks tags Tokyo and USA", [combined[0].contains("Tokyo"), combined[1].contains("USA")], [true, true])
        // what a guest still lacks: the server's own numbers count, not an answer that didn't come
        var gu = UsageState(); gu.expiry["guest-1"] = GuestPass.lastDay(days: 7); gu.limits["guest-1"] = UsageLimit(daily: 0, monthly: 10 << 30, pauses: true)
        check("a guest's rules", [GuestRule.all(capGB: 10), GuestRule.all(capGB: 0)], [[.lastDay, .cap, .mark], [.lastDay, .mark]])
        check("a guest that has them after all, but for the mark", GuestRule.missing([.lastDay, .cap, .mark], "guest-1", gu, days: 7, capGB: 10), [.mark])
        check("a guest with others", GuestRule.missing([.lastDay, .cap], "guest-1", gu, days: 3, capGB: 5), [.lastDay, .cap])
        check("a guest nobody knows about", [GuestRule.missing([.lastDay, .cap], "guest-1", nil, days: 7, capGB: 10), GuestRule.missing([], "guest-1", nil, days: 7, capGB: 10)], [[.lastDay, .cap], []])
        trends()
        let G = 1_073_741_824.0
        check("round lines on a chart of data", [byteTicks(0), byteTicks(350 * G).map { $0 / G }, byteTicks(13.2 * G).map { $0 / G }, byteTicks(1.2 * G).map { $0 / G }, byteTicks(900 * G).map { $0 / G }], [[0], [0, 100, 200, 300], [0, 5, 10], [0, 0.5, 1], [0, 256, 512, 768]])
        check("never more than four", stride(from: 1.0, to: 60, by: 0.37).allSatisfy { let t = byteTicks(pow(2, $0)); return t.count <= 4 && t.count >= 2 && t.last! <= pow(2, $0) * 2 }, true)
        // what the owner tells everyone, and a device's own page
        let note = PageNotice.parse("NOTICE\t5\t0\tMoving\\non Sunday \\\\o/\nCONTACT\thttps://t.me/me\n")
        check("a message, with its lines", [note.text, note.contact, note.until == nil ? "no end" : ""], ["Moving\non Sunday \\o/", "https://t.me/me", "no end"])
        check("none", PageNotice.parse("\n"), PageNotice())
        check("contacts as typed", ["https://t.me/me", " t.me/me ", "me@example.com", "http://x.example", "me", "javascript:x"].map { PageNotice.contact($0) }, ["https://t.me/me", "https://t.me/me", "me@example.com", nil, nil, nil])
        check("a device's page", [Subscription.page(in: "x\nhttps://vpn.example.org:8446/u/abc_-9\n"), Subscription.page(in: "https://1.2.3.4:8446/s/abc")], ["https://vpn.example.org:8446/u/abc_-9", nil])
        check("the demo's history", UsageHistory.parse(DemoData.history("Tokyo").joined(separator: "\n")).map { [$0.days.count, $0.busiestWeekday ?? -1] }, [206, 5])
        // the overage guard: whom it pauses, and whom never twice in a month
        let held = ["tv": "hours", "phone": "manual", "pad": "monthly", "old": "expired", "mac": "daily", "pc": "overage"].mapValues { PauseInfo(reason: $0, since: "2026-12-01") }
        let guarded = OverageGuard.targets(names: ["tv", "phone", "pad", "old", "mac", "pc", "new", "pinned", "back"], paused: held, pinned: ["tokyo/pinned", "osaka/new"], server: "tokyo", done: ["back"])
        check("the overage guard's devices", guarded, ["mac", "new", "tv"])
        let noted = OverageGuard.stored(["b", "a"], month: "2026-12")
        check("what it has paused is kept for the month", [OverageGuard.paused(in: noted, month: "2026-12"), OverageGuard.paused(in: noted, month: "2027-01"), OverageGuard.paused(in: [], month: "2026-12")], [["a", "b"], [], []])
        // ProbeReport.bestLatencyMs & ServerRank
        let rFast = ProbeReport(probes: [PortProbe(vpn: "ssh", proto: "tcp", port: 22, result: .answered(ms: 15)), PortProbe(vpn: "wireguard", proto: "udp", port: 51820, result: .answered(ms: 22))], network: "Wi-Fi")
        let rBlocked = ProbeReport(probes: [PortProbe(vpn: "ssh", proto: "tcp", port: 22, result: .answered(ms: 10)), PortProbe(vpn: "wireguard", proto: "udp", port: 51820, result: .noAnswer), PortProbe(vpn: "reality", proto: "tcp", port: 443, result: .answered(ms: 12))], network: "Wi-Fi")
        check("ServerRank prefers zero-blocked over lower-latency blocked", ServerRank.rank([("SlowClean", rFast), ("FastBlocked", rBlocked), ("Down", nil)]).map(\.server), ["SlowClean", "FastBlocked", "Down"])
        check("a VPN you stopped isn't blocked", [ServerRank.rank([("b", rBlocked)])[0].blocked, ServerRank.rank([("b", rBlocked)], stopped: { $0 == "b" && $1 == "wireguard" })[0].blocked], [1, 0])
        // LinkQualityPoint + NETQ + HOUR SnapshotParser + TrafficExport
        var sp2 = SnapshotParser()
        var snap2: ServerSnapshot?
        for line in ["SNAPSHOT\t2000", "NETQ\t1000\t25\t4", "USAGEAT\t2000\t2026-12-06", "USAGE\ttv\t500\t200\t5000\t2000", "HOUR\t21\t400\t100", "END"] {
            if let s = sp2.feed(line) { snap2 = s }
        }
        check("SnapshotParser parses NETQ", snap2?.netCounters, NetCounters(outSegs: 1000, retransSegs: 25, currEstab: 4))
        let lq = LinkQualityPoint.between(NetCounters(outSegs: 1000, retransSegs: 25, currEstab: 4), NetCounters(outSegs: 1500, retransSegs: 35, currEstab: 5), at: Date())
        check("LinkQualityPoint computes 2.0% retransmits", lq?.retransmitPct, 2.0)
        check("UsageState parses HOUR bucket 21", snap2?.usage?.hourly[21]?.total, 500)
        let csvOut = TrafficExport.csv(server: "Tokyo", days: [DayTraffic(day: "2026-12-06", rx: 1000, tx: 500)], usage: snap2?.usage)
        check("TrafficExport.csv includes device, hour, and day", [csvOut.contains("tv,,500,200,700"), csvOut.contains("21:00,400,100,500"), csvOut.contains("2026-12-06,1000,500,1500")], [true, true, true])
        let jsonOut = TrafficExport.json(server: "Tokyo", days: [DayTraffic(day: "2026-12-06", rx: 1000, tx: 500)], usage: snap2?.usage)
        check("TrafficExport.json is valid JSON", (try? JSONSerialization.jsonObject(with: Data(jsonOut.utf8))) != nil, true)
    }

    /// Trends (UsageHistory): the same answers as the Kotlin app's, from tests/parity/history.txt, and the edges.
    static func trends() {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("parity")
        guard let text = try? String(contentsOf: dir.appendingPathComponent("history.txt"), encoding: .utf8), let h = UsageHistory.parse(text) else { check("tests/parity/history.txt is there", false, true); return }
        var got = ["days \(h.days.count) \(h.days[0].date) \(h.days.last!.date)", "month \(h.monthSoFar)", "change \(h.change.map { "\($0.percent) \($0.days)" } ?? "-")",
                   "week \((h.week ?? []).map(String.init).joined(separator: " ")) busiest \(h.busiestWeekday ?? -1)", "pace \(h.pace ?? -1) \(h.monthAtThisPace ?? -1)",
                   "reaches \([30, 40, 60, 100].map { h.reaches($0 << 30) ?? "-" }.joined(separator: " "))"]
        got += h.monthly.map { m in "monthly \(m.month) \(m.total) " + h.top(m.month).map { "\($0.name)=\($0.total)" }.joined(separator: ",") }
        let level = h.levels(weeks: 26)
        got += h.calendar(weeks: 26).map { w in "week " + w.map { $0.map { String(level($0.total)) } ?? "." }.joined() }
        let expected = (try? String(contentsOf: dir.appendingPathComponent("history-expected.txt"), encoding: .utf8)) ?? ""
        if ProcessInfo.processInfo.environment["WRITE_PARITY"] != nil { try? (got.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("history-expected.txt"), atomically: true, encoding: .utf8) }
        else { check("trends match history-expected.txt", got, expected.split(separator: "\n").map(String.init)) }

        for s in ["1970-01-01", "2000-02-29", "2026-12-31", "2100-02-28"] { check("DayNumber \(s)", DayNumber.of(s).map(DayNumber.string), s) }
        check("1970-01-01 is day 0, a Thursday", [DayNumber.of("1970-01-01")!, DayNumber.weekday(0), DayNumber.weekday(DayNumber.of("2026-12-14")!)], [0, 3, 0])
        check("what isn't a day", ["2026-02-29", "2100-02-29", "2026-13-01", "2026-1-01", "x", "2026-12-00"].compactMap(DayNumber.of), [])
        func made(_ today: String, _ from: String, _ each: (Int) -> Int64) -> UsageHistory {
            let a = DayNumber.of(from)!, b = DayNumber.of(today)!
            return UsageHistory.parse("HISTORYAT\t1\t\(today)\n" + (a...b).map { "DAY\t\(DayNumber.string($0))\t\(each($0))\t0" }.joined(separator: "\n"))!
        }
        check("no history yet", UsageHistory.parse("HISTORYAT\t1\t2026-12-14\n")!.isEmpty, true)
        check("not a history", UsageHistory.parse("vpn-usage: usage") == nil, true)
        check("nothing to compare on the 1st", made("2026-12-01", "2026-10-01") { _ in 100 }.change == nil, true)
        check("nor with a month that wasn't counted from its start", made("2026-12-14", "2026-11-02") { _ in 100 }.change == nil, true)
        let march = made("2026-03-31", "2026-02-01") { _ in 100 }          // 30 whole days against February's 28
        check("against a shorter month", march.change.map { [$0.percent, $0.days] }, [0, 28])
        let steady = made("2026-12-14", "2026-12-01") { $0 == DayNumber.of("2026-12-14")! ? 40 : 100 }
        check("at this pace: today fills up first", steady.monthAtThisPace, 3100)
        check("a limit's day", [steady.reaches(1400), steady.reaches(1401), steady.reaches(3100), steady.reaches(3101), steady.reaches(1340)], ["2026-12-14", "2026-12-15", "2026-12-31", nil, nil])
        check("too little to say", made("2026-12-14", "2026-12-12") { _ in 100 }.pace == nil, true)
        let even = made("2026-12-14", "2026-12-01") { _ in 100 }
        check("every day the same is one shade", Set(even.days.map { even.levels(weeks: 26)($0.total) }), [1])
        check("change in words", made("2026-12-14", "2026-11-01") { $0 < DayNumber.of("2026-12-01")! ? 100 : 88 }.changeText, "12% less than in the same days last month")
        check("Monday first", [UsageHistory.weekdayName(0), UsageHistory.weekdayName(6)], ["Monday", "Sunday"])
    }
    // MARK: server care: the audit, alerts, dynamic DNS, backup and overage guard

    static func serverCare() {
        // the audit, as vpn-audit prints it
        let out = "AUDIT\tok\tssh_password\tSSH password login is disabled (key-only)\nAUDIT\twarn\tauto_updates\tAutomatic security updates are not enabled — x\n"
            + "AUDIT\tfail\tfile_perms\tOthers can read secrets: /etc/vpn-sync/notify.json (644)\nAUDIT\tok\tfail2ban\tfail2ban active (14 SSH IPs banned total)\n"
            + "AUDIT\tok\tports\tPublic TCP listening ports: 22 443\nAUDIT\twarn\treality_port\tReality is on TCP 8443 (and 8444): on another port\n"
            + "AUDIT\twarn\treality_site\tReality looks like www.apple.com: looking like one of Apple's sites gets a server's IP address blocked. Find a better site\n"
            + "AUDIT\tok\tmptcp\tMPTCP is off in the kernel\nAUDIT\tweird\tsomething\tNew thing\nnoise\nAUDIT\tok\n"
        let found = SecurityAudit.parse(out)
        check("every AUDIT line, and no other", found.map(\.id), ["ssh_password", "auto_updates", "file_perms", "fail2ban", "ports", "reality_port", "reality_site", "mptcp", "something"])
        check("levels, an unknown one is a warning", found.map(\.level.rawValue), ["ok", "warn", "fail", "ok", "ok", "warn", "warn", "ok", "warn"])
        check("worded: ssh", found[0].text, "SSH password login is off (key only)")
        check("worded: fail2ban's figure", found[3].text, "fail2ban is running (14 SSH addresses banned so far)")
        check("worded: ports", found[4].text, "Public TCP ports listening: 22 443")
        check("worded: Reality's port", found[5].text, "Reality is on TCP 8443: on another port than 443 a server's address is blocked more easily")
        check("worded: Reality's site", found[6].text, "Reality looks like www.apple.com: looking like one of Apple's sites gets a server's address blocked")
        check("worded: MPTCP", found[7].text, "MPTCP is off in the kernel")
        check("an unknown one as the server put it", [found[2].text, found[8].text], ["Others can read secrets: /etc/vpn-sync/notify.json (644)", "New thing"])
        check("how many need a look", SecurityAudit.problems(found), 5)
        check("summary", [SecurityAudit.summary(found), SecurityAudit.summary(Array(found.prefix(1))), SecurityAudit.summary([])], ["5 checks need a look.", "All 1 checks passed.", "Nothing was checked."])
        check("not an audit", SecurityAudit.parse("vpn-audit: usage").isEmpty, true)

        // the privacy switches, as vpn-privacy prints them
        // Am I protected?
        typealias R = Protection.Resolver
        let own: [String: Set<String>] = ["Tokyo": ["198.51.100.24", "2001:DB8:0::7"], "Oregon": ["203.0.113.5"]]
        func said(_ s: Protection.Seen) -> String { let p = Protection(s, servers: own, here: "this Mac"); return ([p.headline] + p.rows.map { $0.level == .good ? "+" : $0.level == .bad ? "-" : "?" } + [p.server ?? "none"]).joined(separator: " ") }
        let within = [R(address: "10.7.0.1", side: .inside)], router = [R(address: "10.7.0.1", side: .inside), R(address: "192.168.1.1", side: .outside)]
        check("protected: all through it", said(.init(v4: "198.51.100.24", v6: "2001:db8::7", way: .tunnel, resolvers: within)), "You're protected + + + Tokyo")
        check("protected: no IPv6 here", said(.init(v4: "203.0.113.5", way: .tunnel, resolvers: within)), "You're protected + + + Oregon")
        check("protected: the router looks names up", said(.init(v4: "198.51.100.24", way: .tunnel, resolvers: router)), "Almost: site names are leaking + - + Tokyo")
        check("protected: IPv6 goes around", said(.init(v4: "198.51.100.24", v6: "2001:db8:9::1", way: .tunnel, v6Outside: true, resolvers: within)), "Almost: IPv6 goes around the VPN + + - Tokyo")
        check("protected: a proxy", said(.init(v4: "198.51.100.24", way: .proxy, resolvers: router)), "Almost: some programs go around the VPN + + - Tokyo")
        check("protected: a resolver of its own", said(.init(v4: "198.51.100.24", way: .tunnel, resolvers: [R(address: "127.0.0.1", side: .own)])), "You're protected + ? + Tokyo")
        check("not protected: nothing is on", said(.init(v4: "192.0.2.1", way: .open, resolvers: router)), "You're not protected - - - none")
        check("not protected: someone else's VPN", said(.init(v4: "192.0.2.1", way: .tunnel, resolvers: within)), "You're not protected - + + none")
        check("not protected: ours over IPv6 only, open over IPv4", said(.init(v4: "192.0.2.1", v6: "2001:db8::7", way: .tunnel, resolvers: within)), "You're not protected - + + none")
        check("no VPN here, on the server's own network", said(.init(v4: "198.51.100.24", way: .open, resolvers: router)), "No VPN on this Mac ? ? ? Tokyo")
        check("  nothing to fix there, and nothing drawn as led through it", [Protection(.init(v4: "198.51.100.24", way: .open, resolvers: router), servers: own)].map { "\($0.answer) \($0.through) \($0.past ?? "-") \($0.fix(.names).count)" }, ["almost false - 0"])
        let split = Protection(.init(v4: "198.51.100.24", way: .tunnel, resolvers: within, split: true), servers: own, here: "this Mac")
        check("protected, with some sites sent directly", [said(split.seen), split.summary], ["You're protected + + ? Tokyo", "Your traffic goes through Tokyo, except to sites the VPN's profile sends directly."])
        check("someone else's proxy", Protection(.init(v4: "192.0.2.1", way: .proxy, resolvers: router), servers: own).summary, "A proxy is on, but the internet doesn't see one of your servers.")
        check("nobody answered", said(.init(way: .open, resolvers: router)), "Nobody answered ? - ? none")
        check("what helps, only for what leaks", Protection.Key.allCases.map { Protection(.init(v4: "198.51.100.24", way: .tunnel, resolvers: router), servers: own).fix($0).count }, [0, 3, 0])
        check("a service's answer", [ProtectionCheck.address(in: "fl=1\nip=192.0.2.9\nts=2\n", v6: false), ProtectionCheck.address(in: "192.0.2.9\n", v6: false), ProtectionCheck.address(in: "<html>\n192.0.2.9", v6: false), ProtectionCheck.address(in: "192.0.2.9", v6: true), ProtectionCheck.address(in: "ip=2001:db8::1", v6: true)], ["192.0.2.9", "192.0.2.9", nil, nil, "2001:db8::1"])
        check("loopback is this Mac's own", "\(ProtectionCheck.side("127.0.0.1"))", "own")
        // Connect Automatically
        check("auto: what each device can do", [DeviceKind.iphone, .mac, .androidPhone, .appleTV].map { AutoConnect.modes($0).map(\.rawValue).joined(separator: ",") }, ["away,always,mobile", "away,always", "always", ""])
        check("auto: a day away from home", AutoConnect.day(.away, ["Home", "Office-5G"]).map(\.on), [false, true, false, true])
        check("auto: a day with one trusted", AutoConnect.day(.away, ["Home"]).map(\.on), [false, true, true, true])
        check("auto: always, and on mobile data", [AutoConnect.day(.always, ["Home"]).map(\.on), AutoConnect.day(.mobile, []).map(\.on)], [[true, true, true, true], [false, true, false, false]])
        check("auto: away needs a Wi-Fi", [AutoConnect.ready(.away, []), AutoConnect.ready(.away, ["Home"]), AutoConnect.ready(.always, [])], [false, true, true])
        check("auto: names that go", ["Home", " Café 5G ", "a'b\"$c", "", String(repeating: "a", count: 32)].map { AutoConnect.problem($0, in: ["home"]) == nil }, [true, true, true, true, true])
        check("auto: names that don't", ["home ", "a\tb", String(repeating: "咖", count: 11)].map { AutoConnect.problem($0, in: ["home"]) == nil }, [false, false, false])
        check("auto: no more than fit", AutoConnect.problem("x", in: (0..<20).map(String.init)) == nil, false)
        check("auto: the command", AutoConnect.arguments("pad", .away, ["Home", "Office 5G"]), ["invite", "pad", "--auto", "away", "--trust", "Home", "--trust", "Office 5G"])
        let auto = AutoConnect.command("pad", .away, ["Home", "Office 5G"])
        check("auto: on the server, the names over stdin", auto.words.joined(separator: " ") + "|" + String(decoding: auto.stdin ?? Data(), as: UTF8.self), "invite pad --hours 24 --auto away|Home\nOffice 5G\n")
        let three = ServerPrivacy.parse("PRIVACY\tapart\ton\tsame\t-\nPRIVACY\tdns\ton\tcloudflare\t-\nnoise\nPRIVACY\tlogs\toff\t7\t-\nPRIVACY\tinternals\ton\t-\t-\nPRIVACY\tnew\ton\t-\t-\n")!
        check("privacy: three of four", "\(three.onCount) \(three.headline) \(three.allGood) \(three.samePerson) \(three.provider) \(three.days)", "3 3 of 4 on false true cloudflare 7")
        check("privacy: what's missing", three.summary("Tokyo"), "Logs stay until the server needs the space.")
        let full = ServerPrivacy.parse("PRIVACY\tapart\ton\tall\t-\nPRIVACY\tdns\ton\tquad9\tQuad9 doesn't answer\nPRIVACY\tlogs\ton\t1\t-\nPRIVACY\tinternals\ton\t-\t-\n")!
        check("privacy: all on, and one doesn't work", "\(full.allOn) \(full.allGood) \(full.samePerson) \(full.summary("Tokyo"))", "true false false Quad9 doesn't answer right now, so sites may not open.")
        check("privacy: AdGuard Home's", ServerPrivacy.parse("PRIVACY\tdns\toff\tadguard\t-\n").map { "\($0.adGuard) \($0.provider) \($0.onCount) \($0.headline)" }, "true quad9 0 Nothing is on yet")
        check("privacy: not an answer", ServerPrivacy.parse("vpn-privacy: usage\nPRIVACY\tapart\tmaybe\t-\t-\n") == nil, true)
        check("privacy: the words for each change", [ServerPrivacy.command(.apart, on: true), ServerPrivacy.command(.apart, on: true, samePerson: false), ServerPrivacy.command(.dns, on: true, choice: "mullvad"), ServerPrivacy.command(.dns, on: false, choice: "mullvad"),
            ServerPrivacy.command(.logs, on: true, choice: "3"), ServerPrivacy.command(.logs, on: false), ServerPrivacy.command(.internals, on: true)].map { $0.joined(separator: " ") },
            ["apart on", "apart on --same-person off", "dns mullvad", "dns off", "logs 3", "logs off", "internals on"])
        check("privacy: a refusal", ServerPrivacy.refusal("  server: Quad9 doesn't answer this server over TLS (port 853); everything is as it was"), "Quad9 doesn't answer this server, so nothing was changed. Try another provider.")
        check("privacy: another refusal", ServerPrivacy.refusal("vpn-sync: lost the connection") == nil, true)

        // the alerts
        let al = ServerAlerts.parse("NOTIFY\ton\tntfy\tTokyo\t1765000000\t-\nWATCH\tOregon\tup\t0\t1.2.3.4\t22\nHEARTBEAT\thc-ping.com\t0\tthe service answered 404\n")!
        check("alerts on", "\(al.kind) \(al.isOn) \(al.watching.count) \(al.heartbeat ?? "") \(al.heartbeatError ?? "") \(al.error == nil)", "ntfy true 1 hc-ping.com the service answered 404 true")
        check("alerts off", ServerAlerts.parse("NOTIFY\toff\n")!.isOn, false)
        check("not alerts", ServerAlerts.parse("usage: vpn-notify") == nil, true)
        check("the alerts' words", [al.summary, ServerAlerts().summary, ServerAlerts(kind: "telegram").kindName], ["On, with ntfy", "Off", "Telegram"])
        func json(_ d: Data?) -> [String: String]? { d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } }
        check("ntfy's settings", json(AlertsSetup.settings(.ntfy, server: "Tokyo", lang: "en", address: " https://ntfy.sh/topic\n", token: " tk_abc\n", chat: "")),
              ["kind": "ntfy", "label": "Tokyo", "lang": "en", "url": "https://ntfy.sh/topic", "token": "tk_abc"])
        check("Telegram's settings", json(AlertsSetup.settings(.telegram, server: "Tokyo", lang: "zh-Hans", address: "", token: "123456:ABC", chat: "42")),
              ["kind": "telegram", "label": "Tokyo", "lang": "zh-Hans", "token": "123456:ABC", "chat": "42"])
        check("the webhook's settings", json(AlertsSetup.settings(.webhook, server: "Tokyo", lang: "en", address: "https://example.com/x", token: "ignored", chat: "ignored")),
              ["kind": "webhook", "label": "Tokyo", "lang": "en", "url": "https://example.com/x"])
        let kinds = ["", "ntfy", "webhook"].map { ServerAlerts(kind: $0) }
        check("alerts, the answer lost: saved when the kind is another now", [AlertsSetup.saved(.ntfy, before: kinds[0], now: kinds[1]), AlertsSetup.saved(.webhook, before: kinds[1], now: kinds[2])], [true, true])
        check("alerts, the answer lost: not known with the same kind, or one that wasn't read", [AlertsSetup.saved(.ntfy, before: kinds[1], now: kinds[1]), AlertsSetup.saved(.ntfy, before: nil, now: kinds[1]),
              AlertsSetup.saved(.ntfy, before: kinds[0], now: nil), AlertsSetup.saved(.ntfy, before: kinds[2], now: kinds[2])], [false, false, false, false])
        check("not ready: http, nothing, a bot without its chat", [AlertsSetup.settings(.webhook, server: "T", lang: "en", address: "http://x", token: "", chat: "") == nil,
              AlertsSetup.settings(.ntfy, server: "T", lang: "en", address: "", token: "", chat: "") == nil, AlertsSetup.settings(.telegram, server: "T", lang: "en", address: "", token: "1:x", chat: " ") == nil], [true, true, true])
        check("a secret with a quote in it stays one value", json(AlertsSetup.settings(.telegram, server: "T", lang: "en", address: "", token: "a\"b'c", chat: "1"))?["token"], "a\"b'c")
        check("language", [AlertsSetup.language("zh-Hans"), AlertsSetup.language("zh-Hant"), AlertsSetup.language("en"), AlertsSetup.language(nil)], ["zh-Hans", "zh-Hans", "en", "en"])
        check("the heartbeat", [json(AlertsSetup.heartbeat(" https://hc-ping.com/abc \n")), json(AlertsSetup.heartbeat("http://hc-ping.com/abc")), json(AlertsSetup.heartbeat("https://")), json(AlertsSetup.heartbeat("https://a b"))].map { $0?["url"] ?? "" },
              ["https://hc-ping.com/abc", "", "", ""])

        // dynamic DNS
        check("DuckDNS names", ["mytokyo", "mytokyo.duckdns.org", "my-tokyo", "a.b.c", "x'y", "", "a b", "$(id)"].map { DynamicDNS.validName($0, .duckdns) }, [true, true, true, false, false, false, false, false])
        check("DuckDNS names that only look like one", ["mytokyo\n", ".duckdns.org", "a.duckdns.org.duckdns.org", "my.duckdns.org.example.com", "mytokyo.DUCKDNS.org", "tokyo٣", " mytokyo "].map { DynamicDNS.validName($0, .duckdns) }, [false, false, false, false, false, false, true])
        check("Cloudflare names", ["vpn.example.com", "vpn", "1.2.3.4", "a.b-c.d", "a..b", "a.b;ls", "vpn.example.com "].map { DynamicDNS.validName($0, .cloudflare) }, [true, false, false, true, false, false, true])
        check("the token as one line", [String(decoding: DynamicDNS.tokenInput(" ab cd\n ef\t")!, as: UTF8.self), DynamicDNS.tokenInput(" \n") == nil ? "none" : "some"], ["abcdef\n", "none"])
        check("the arguments", [DynamicDNS.setArguments(.duckdns, " mytokyo "), DynamicDNS.setArguments(.cloudflare, "vpn.example.com")], ["duckdns 'mytokyo'", "cloudflare 'vpn.example.com'"])
        check("a name is quoted whatever is in it", DynamicDNS.setArguments(.duckdns, "a'b"), "duckdns 'a'\\''b'")
        let dd = DynamicDNS.parse("DDNS\ton\tduckdns\tmytokyo.duckdns.org\t198.51.100.24\t198.51.100.24\t0\t-\n")!!
        check("it leads here", [dd.statusText, dd.providerName], ["It leads to 198.51.100.24, the server's IP.", "DuckDNS"])
        var off = dd; off.leads = []
        check("it doesn't yet", off.statusText, "It doesn't lead to the server's IP 198.51.100.24 yet. The server moves it by itself within 15 minutes.")
        off.problem = "token refused"
        check("the last update failed", off.statusText, "The last update failed: token refused. It's tried again every 15 minutes.")

        // a name of one's own
        check("own names", ["vpn.example.com", "vpn", "1.2.3.4", "a.b-c.d", "a..b", "a.b;ls", "vpn.example.com "].map { DynamicDNS.validName($0, .own) }, [true, false, false, true, false, false, true])
        check("own name, whole", DynamicDNS.fullName(" VPN.Example.com.", .own), "vpn.example.com")
        check("own arguments", DynamicDNS.setArguments(.own, " vpn.example.com "), "own 'vpn.example.com'")
        check("only a name of one's own takes no token", DynamicDNS.Provider.allCases.filter { !$0.needsToken }, [.own])
        let ownHere = DynamicDNS.parse("DDNS\ton\town\tvpn.example.com\t198.51.100.24\t198.51.100.24\t0\t-\n")!!
        check("own name that leads here", [ownHere.statusText, ownHere.providerName, "\(ownHere.isOwn) \(ownHere.fine) \(dd.isOwn)"],
              ["It leads to 198.51.100.24, the server's IP.", "Your own name", "true true false"])
        let ownAway = DynamicDNS.parse("DDNS\ton\town\tvpn.example.com\t198.51.100.24\t192.0.2.7\t0\t-\n")!!
        let ownElsewhere = "It doesn't lead to the server's IP 198.51.100.24. It's a name of your own: change its record where you keep your DNS."
        check("own name that leads elsewhere", [ownAway.statusText, "\(ownAway.fine)"], [ownElsewhere, "false"])
        var ownTold = ownAway; ownTold.problem = "it leads to 192.0.2.7, not to this server's IP 198.51.100.24"
        check("own name: the server's problem isn't repeated", ownTold.statusText, ownElsewhere)
        var ownMoved = ownHere; ownMoved.problem = "it leads to 192.0.2.7, not to this server's IP 198.51.100.24"
        check("own name: where it leads is what counts", [ownMoved.statusText, "\(ownMoved.fine)"], ["It leads to 198.51.100.24, the server's IP.", "true"])

        // the backup's passphrase
        check("a passphrase", [BackupFile.problem("", ""), BackupFile.problem("short", "short"), BackupFile.problem("long enough pass", "long enough pasz"), BackupFile.problem("long enough pass", "long enough pass")],
              [.empty, .short, .differ, nil])
        check("ten characters, not bytes", [BackupFile.problem("口令口令口令口令口令", "口令口令口令口令口令"), BackupFile.problem("口令口令口令口令口", "口令口令口令口令口")], [nil, .short])
        check("the passphrase's words", [BackupFile.words(.short), BackupFile.words(.differ)], ["Use a passphrase of at least 10 characters.", "The two passphrases differ."])
        let bn = BackupFile.fileName("Tokyo", at: Date(timeIntervalSince1970: 0))
        check("the file's name is the command's", bn.hasPrefix("VPNSync-Tokyo-19") && bn.hasSuffix(".vpnbackup") || bn.hasPrefix("VPNSync-Tokyo-") && bn.hasSuffix(".vpnbackup"), true)

        // the overage guard
        check("guard on", ServerGuard.onArguments(allowance: 2_199_023_255_552, outOnly: false, used: 1_400_000_000_000, keep: ["pixel-8", "alex-iphone"]),
              "on --allowance 2199023255552 --counts both --used 1400000000000 --keep alex-iphone,pixel-8")
        check("guard on, only data out, none kept", ServerGuard.onArguments(allowance: 1000, outOnly: true, used: 5, keep: []), "on --allowance 1000 --counts out --used 5")
        check("guard on, the server's own count goes on", ServerGuard.onArguments(allowance: 1000, outOnly: false, used: nil, keep: []), "on --allowance 1000 --counts both")
        let noon = Date(timeIntervalSince1970: 1_766_923_200)           // 28 December 2025, 12:00 UTC
        let reading = DataAllowance(allowanceGB: 1, inBytes: 3, outBytes: 4, rate: 0, monthEnd: DataAllowance.month(noon).end, updated: noon)
        func told(_ after: TimeInterval, on: Bool) -> Int64? { ServerGuard.usedToSend(reading, guardOn: on, now: noon.addingTimeInterval(after)) }
        check("a fresh reading is told", [told(0, on: true), told(900, on: true), told(900, on: false)], [7, 7, 7])
        check("an old one not to a guard that has counted since", told(901, on: true), nil)
        check("but to one that is off, in the same month", [told(7200, on: false), told(5 * 86400, on: false)], [7, nil])
        check("names the server can't keep are left out", ServerGuard.keepable(["ok_1", "a b", "x;y", "this-name-is-too-long", "", "a,b", "Zed"]), ["Zed", "ok_1"])
        check("guard used, the UTC month", [ServerGuard.usedArguments(100, now: Date(timeIntervalSince1970: 1_767_225_599)), ServerGuard.usedArguments(100, now: Date(timeIntervalSince1970: 1_767_225_600))],
              ["used 100 2025-12", "used 100 2026-01"])
        let g = ServerGuard.parse("GUARD\ton\t2199023255552\tout\t1400\t2026-12\t1765000000\t2\talex-iphone,pixel-8\n")!
        check("guard status", "\(g.on) \(g.outOnly) \(g.kept.count) \(g.paused)", "true true 2 2")
        check("guard off", ServerGuard.parse("GUARD\toff\n")?.on, false)
        // a change whose answer was lost, or couldn't be read, is done only when the server has just that
        let a: Int64 = 2_199_023_255_552
        check("guard: on as asked for", [g.matches(keep: ["pixel-8", "alex-iphone"], allowance: a), g.matches(keep: ["pixel-8", "a b", "alex-iphone"], allowance: a)], [true, true])
        check("guard: on, and not as asked for", [g.matches(keep: ["pixel-8"], allowance: a), g.matches(keep: [], allowance: a), g.matches(keep: ["pixel-8", "alex-iphone"], allowance: 5), g.matches(keep: nil, allowance: a)], [false, false, false, false])
        check("guard: off", [ServerGuard().matches(keep: nil, allowance: a), ServerGuard().matches(keep: [], allowance: a)], [true, false])
        check("an older vpn-usage has no GUARD line", ServerGuard.parse("usage: vpn-usage report") == nil, true)
    }
    // MARK: the Update button's signed release (SignedRelease, docs/updates.md)

    /// The files in tests/updates, which the Kotlin app and a shell script check too, and lists signed here with keys made for the run.
    static func signedRelease() {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("updates")
        func file(_ n: String) -> Data { (try? Data(contentsOf: dir.appendingPathComponent(n))) ?? Data() }
        let sums = file("SHA256SUMS"), sig = file("SHA256SUMS.sig"), noPrefix = file("SHA256SUMS.no-prefix.sig")
        let testKey = String(decoding: file("test-public.txt"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        check("tests/updates is there", !sums.isEmpty && !sig.isEmpty && !noPrefix.isEmpty && testKey.count == 44, true)
        let zip = "83bf7fcd913e81d35f0d0e94ed1ec0611e8e3b4909c23b00ef9f076f205e67c6"
        func mac(_ s: Data = sums, _ g: Data = sig, keys: [String] = [testKey], version: String = "1.15.0", mine: String = "1.13.0", file: String = "VPN-Sync-1.15.0.zip") -> Result<String, SignedRelease.Problem> {
            SignedRelease.check(sums: s, sig: g, file: file, version: version, mine: mine, keys: keys)
        }
        check("the signed list gives the zip's SHA-256", mac(), .success(zip))
        check("and the APK's", SignedRelease.sha256(of: "VPN-Sync-1.15.0.apk", in: sums), "fe7f1034d4a63dde9192739732fb553a720788f422c5723ec7ca1c683280837e")
        check("the test key isn't one the app trusts", SignedRelease.keys.contains(testKey), false)
        check("so the app itself refuses the test files", mac(keys: SignedRelease.keys), .failure(.notSigned))
        check("the same list as packaging/update-keys.txt", SignedRelease.keys,
              String(decoding: (try? Data(contentsOf: dir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("packaging/update-keys.txt"))) ?? Data(), as: UTF8.self)
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") })
        check("every trusted key is a key", SignedRelease.keys.allSatisfy { Data(base64Encoded: $0).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } != nil }, true)

        // what has to be refused
        check("a signature over the file without the prefix line", mac(sums, noPrefix), .failure(.notSigned))
        for i in [0, 40, 70, sums.count - 1] {
            var changed = sums; changed[i] ^= 0x01
            check("one byte of SHA256SUMS changed (\(i))", mac(changed), .failure(.notSigned))
        }
        check("a byte more", mac(sums + Data("\n".utf8)), .failure(.notSigned))
        let other = Curve25519.Signing.PrivateKey()
        check("another key", mac(keys: [other.publicKey.rawRepresentation.base64EncodedString()]), .failure(.notSigned))
        check("the right one among others", mac(keys: [other.publicKey.rawRepresentation.base64EncodedString(), "not a key", testKey]), .success(zip))
        let good = String(decoding: sig, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = Data(base64Encoded: good)!
        var flipped = raw; flipped[10] ^= 0x80
        let bad: [(String, Data)] = [
            ("an empty signature", Data()),
            ("a newline only", Data("\n".utf8)),
            ("garbage", Data("this is not a signature at all\n".utf8)),
            ("a signature in two lines", Data((String(good.prefix(40)) + "\n" + String(good.dropFirst(40)) + "\n").utf8)),
            ("a signature with a byte changed", Data((flipped.base64EncodedString() + "\n").utf8)),
            ("63 bytes of it", Data(raw.prefix(63).base64EncodedString().utf8)),
            ("65 bytes", Data((raw + Data([0])).base64EncodedString().utf8)),
            ("the signature twice", Data((raw + raw).base64EncodedString().utf8)),
            ("more than 1 KB", Data((good + String(repeating: " ", count: 1100)).utf8)),
            ("the raw 64 bytes, not base64", raw),
        ]
        for (what, s) in bad { check(what, mac(sums, s), .failure(.notSigned)) }
        check("the signature with no newline at its end", mac(sums, Data(good.utf8)), .success(zip))
        check("or with CRLF", mac(sums, Data((good + "\r\n").utf8)), .success(zip))
        check("an empty SHA256SUMS", mac(Data()), .failure(.notSigned))

        // the version
        check("the same version as the app's", mac(mine: "1.15.0"), .failure(.notNewer))
        check("an older one than the app's", mac(mine: "1.16.0"), .failure(.notNewer))
        check("older, the numbers' way", mac(mine: "1.15.10"), .failure(.notNewer))
        check("1.15.0 is newer than 1.9.9", mac(mine: "1.9.9"), .success(zip))
        check("not a version", mac(version: "1.15.0-beta"), .failure(.notNewer))
        check("versions", [SignedRelease.isNewer("1.10.0", than: "1.9.0"), SignedRelease.isNewer("1.13", than: "1.13.0"), SignedRelease.isNewer("1.13.0.1", than: "1.13"),
                           SignedRelease.isNewer("2.0", than: "10.0"), SignedRelease.isNewer("1.2.3", than: "x")], [true, false, true, false, nil])
        check("not versions", ["", "1", "1.", ".1", "1..2", "1.2.3.4.5", "1.2a", "v1.2", "1.2 ", "1.-2", "1.1234567890", "１.２"].filter(SignedRelease.isVersion), [])
        check("the address of a file", SignedRelease.address(SignedRelease.macFile("1.15.0"), version: "1.15.0")?.absoluteString,
              "https://github.com/HenryCooper86/vpn-sync/releases/download/v1.15.0/VPN-Sync-1.15.0.zip")
        check("none for what isn't a version", SignedRelease.address("x", version: "1.15/../../evil"), nil)

        // the line for the app's file: lists signed here, so that only what is in them is refused
        let key = Curve25519.Signing.PrivateKey(), pub = key.publicKey.rawRepresentation.base64EncodedString()
        func signedList(_ text: String) -> Result<String, SignedRelease.Problem> {
            let d = Data(text.utf8)
            let s = Data(((try? key.signature(for: SignedRelease.prefix + d))!.base64EncodedString() + "\n").utf8)
            return mac(d, s, keys: [pub])
        }
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        check("a list signed here", signedList("\(a)  VPN-Sync-1.15.0.zip\n\(b)  VPN-Sync-1.15.0.apk\n"), .success(a))
        check("with no newline at its end", signedList("\(b)  VPN-Sync-1.15.0.apk\n\(a)  VPN-Sync-1.15.0.zip"), .success(a))
        check("the zip's line missing", mac(file: "VPN-Sync-1.15.0.dmg"), .failure(.noLine))
        check("another version's zip only", signedList("\(a)  VPN-Sync-1.14.0.zip\n"), .failure(.noLine))
        check("the zip twice", signedList("\(a)  VPN-Sync-1.15.0.zip\n\(b)  VPN-Sync-1.15.0.apk\n\(a)  VPN-Sync-1.15.0.zip\n"), .failure(.noLine))
        check("the zip twice, two SHA-256s", signedList("\(a)  VPN-Sync-1.15.0.zip\n\(b)  VPN-Sync-1.15.0.zip\n"), .failure(.noLine))
        let malformed = [
            ("capital hex", "\(a.uppercased())  VPN-Sync-1.15.0.zip\n"),
            ("63 hex digits", "\(a.dropFirst())  VPN-Sync-1.15.0.zip\n"),
            ("65", "\(a)a  VPN-Sync-1.15.0.zip\n"),
            ("not hex", "\(String(repeating: "g", count: 64))  VPN-Sync-1.15.0.zip\n"),
            ("one space", "\(a) VPN-Sync-1.15.0.zip\n"),
            ("three spaces", "\(a)   VPN-Sync-1.15.0.zip\n"),
            ("a tab", "\(a)\tVPN-Sync-1.15.0.zip\n"),
            ("binary mode's star", "\(a) *VPN-Sync-1.15.0.zip\n"),
            ("CRLF", "\(a)  VPN-Sync-1.15.0.zip\r\n"),
            ("a space after the name", "\(a)  VPN-Sync-1.15.0.zip \n"),
            ("an empty line between", "\(b)  VPN-Sync-1.15.0.apk\n\n\(a)  VPN-Sync-1.15.0.zip\n"),
            ("a bad line for another file", "\(a)  VPN-Sync-1.15.0.zip\n\(b)VPN-Sync-1.15.0.apk\n"),
            ("a hash without a name", "\(a)  VPN-Sync-1.15.0.zip\n\(b)  \n"),
            ("a comment", "# made by the release\n\(a)  VPN-Sync-1.15.0.zip\n"),
        ]
        for (what, text) in malformed { check("a list with \(what) is refused", SignedRelease.sha256(of: "VPN-Sync-1.15.0.zip", in: Data(text.utf8)), nil) }
        // (a name in Latin-1, which isn't UTF-8)
        check("a list that isn't UTF-8 is refused", SignedRelease.sha256(of: "VPN-Sync-1.15.0.zip", in: Data("\(a)  VPN-Sync-1.15.0.zip\n\(b)  caf".utf8) + Data([0xe9, 0x0a])), nil)
        check("and signed, too", signedList("\(a.uppercased())  VPN-Sync-1.15.0.zip\n"), .failure(.noLine))
        check("a list longer than 64 KB", signedList(String(repeating: "\(b)  VPN-Sync-1.15.0.apk\n", count: 1000) + "\(a)  VPN-Sync-1.15.0.zip\n"), .failure(.notSigned))
        check("a long list under it", signedList(String(repeating: "\(b)  VPN-Sync-1.15.0.apk\n", count: 600) + "\(a)  VPN-Sync-1.15.0.zip\n"), .success(a))
        // the plans of a region: Vultr's small one is sold in one only
        let ids = { (p: CloudProvider, r: String) in CloudProvision.plans(for: p, in: r).map(\.id) }
        check("DigitalOcean's 512 MB in every region", CloudProvision.regions(for: .digitalocean).allSatisfy { ids(.digitalocean, $0.id).first == "s-1vcpu-512mb-10gb" }, true)
        check("Vultr's 512 MB in New Jersey only", CloudProvision.regions(for: .vultr).map(\.id).filter { ids(.vultr, $0).contains("vc2-1c-0.5gb") }, ["ewr"])
        check("another region: a plan it has", CloudProvision.plan("vc2-1c-0.5gb", for: .vultr, in: "nrt"), "vc2-1c-1gb")
        check("the chosen plan stays where it is sold too", CloudProvision.plan("vc2-1c-2gb", for: .vultr, in: "ewr"), "vc2-1c-2gb")
        check("every region has a plan, and every plan a region", CloudProvider.allCases.allSatisfy { p in
            let r = CloudProvision.regions(for: p).map(\.id)
            return r.allSatisfy { !ids(p, $0).isEmpty } && CloudProvision.plans(for: p).allSatisfy { $0.regions?.allSatisfy(r.contains) ?? true }
        }, true)
        check("SHA-256 as hex", SignedRelease.hex(SHA256.hash(data: Data("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
