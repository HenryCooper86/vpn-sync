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
        deviceKinds()
        report()
        subscriptions()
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

    static func deviceKinds() {
        for (n, p, k) in [("tv", "android", DeviceKind.androidTV), ("pixel", "android", .androidPhone), ("galaxy-tab", "android", .tablet), ("my-ipad", "ios", .ipad),
                          ("appletv", "ios", .appleTV), ("work-laptop", "win", .windows), ("nas", "linux", .linux), ("macbook-pro", "-", .mac)] {
            check("\(n) on \(p)", DeviceKind.of(n, platform: p), k)
        }
        for (n, k) in [("alex-iphone", DeviceKind.iphone), ("kids-tablet", .tablet), ("tab2", .tablet), ("stable", .unknown), ("living-room-tv", .tv), ("shield", .androidTV), ("imac", .mac),
                       ("office-pc", .windows), ("pc1", .windows), ("chromebook", .laptop), ("ubuntu-box", .linux), ("phone2", .phone), ("router", .unknown)] {
            check("\(n)", DeviceKind.of(n, platform: nil), k)
        }
        // what the Mac saved as the user's choice
        check("saved kinds", ["mac", "iphone", "ipad", "androidPhone", "androidTV", "appleTV", "windows", "linux", "laptop"].allSatisfy { DeviceKind(rawValue: $0) != nil }, true)
        check("app", prettyClientApp("net.openvpn.connect.ios_3.7.4-7008"), "OpenVPN Connect 3.7.4"); check("no app", prettyClientApp("-"), nil)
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
        check("another address isn't one", [Subscription.address(in: "https://evil.example:8446/s/" + String(repeating: "a", count: 43)) == nil,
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
}
