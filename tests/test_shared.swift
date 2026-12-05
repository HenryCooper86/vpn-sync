// Tests for shared/ that need no app:  tests/test_shared.sh
import Foundation

var failed = 0
func check<T: Equatable>(_ what: String, _ a: T, _ b: T) { if a == b { print("ok   \(what)") } else { print("FAIL \(what): got \(a), expected \(b)"); failed += 1 } }

@main struct Tests {
    static func main() {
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
        toolReports()
        subscriptions()
        rules()
        print(failed == 0 ? "all passed" : "\(failed) failed"); exit(failed == 0 ? 0 : 1)
    }

    // MARK: live view (LiveState, SnapshotParser)

    static let t0 = 1_800_000_000
    /// A snapshot `dt` seconds in, from lines ("WG phone …" with spaces for tabs).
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
        check("the swap file has a name here", [AddonText.name("swap", "x"), AddonText.name("mine", "Mine")], [String(localized: "Swap file"), "Mine"])
        check("live upkeep", ServerUpkeep.live(["UPKEEP", "0", "3", "1"]), ServerUpkeep(reboot: false, security: 3, updates: 1, tools: ""))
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
}
