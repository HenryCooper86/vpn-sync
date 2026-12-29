// Shared by the Mac and iPhone apps (Foundation only).
// Made-up servers, devices and traffic for screenshots and trying the apps without a server:
// the same lines vpn-status and vpn-usage print, computed from the clock so speeds move
// smoothly and some devices connect and disconnect. Names are invented; server addresses are
// from the documentation range (198.51.100.0/24) and device addresses are GeoIP test addresses.
import Foundation

enum DemoData {
    struct Device {
        let name: String
        let vpn: String            // OpenVPN, WireGuard
        let ip: String             // where it connects from
        let platform: String?      // what an OpenVPN client reports
        let app: String?
        let down: Double           // typical download, bytes/s
        let up: Double
        let phase: Double
        /// online in this many of every 6 slots of `slot` seconds (6 = always, 0 = never)
        let presence: Int
        let monthMB: Double        // data before today, this month
    }
    struct Server {
        let name: String
        let ip: String
        let jump: String?
        let devices: [Device]
        let limits: [(name: String, daily: Int64, monthly: Int64, pause: Bool)]
        let paused: [(name: String, reason: String)]
    }

    static let servers: [Server] = [
        Server(name: "Tokyo", ip: "198.51.100.24", jump: nil, devices: [
            Device(name: "macbook-pro", vpn: "WireGuard", ip: "89.160.20.112", platform: nil, app: nil, down: 2_400_000, up: 310_000, phase: 0.0, presence: 6, monthMB: 41_000),
            Device(name: "alex-iphone", vpn: "WireGuard", ip: "81.2.69.142", platform: nil, app: nil, down: 640_000, up: 90_000, phase: 1.3, presence: 6, monthMB: 12_800),
            Device(name: "pixel-8", vpn: "OpenVPN", ip: "216.160.83.56", platform: "android", app: "OpenVPN Connect 3.4.2", down: 380_000, up: 60_000, phase: 2.1, presence: 6, monthMB: 6_900),
            Device(name: "living-room-tv", vpn: "WireGuard", ip: "2.125.160.216", platform: nil, app: nil, down: 3_100_000, up: 45_000, phase: 0.7, presence: 4, monthMB: 58_000),
            Device(name: "ipad", vpn: "WireGuard", ip: "81.2.69.160", platform: nil, app: nil, down: 150_000, up: 20_000, phase: 3.0, presence: 0, monthMB: 2_100),
            Device(name: "work-laptop", vpn: "OpenVPN", ip: "89.160.20.128", platform: "win", app: "OpenVPN Connect 3.5.0", down: 0, up: 0, phase: 0, presence: 0, monthMB: 20_300),
            Device(name: "guest", vpn: "WireGuard", ip: "216.160.83.61", platform: nil, app: nil, down: 90_000, up: 12_000, phase: 4.2, presence: 2, monthMB: 650),
        ], limits: [("work-laptop", 0, 20 * 1_073_741_824, true), ("guest", 1_073_741_824, 0, false)],
           paused: [("work-laptop", "monthly")]),
        Server(name: "Frankfurt", ip: "198.51.100.77", jump: nil, devices: [
            Device(name: "office-pc", vpn: "OpenVPN", ip: "89.160.20.115", platform: "win", app: "OpenVPN Connect 3.5.0", down: 820_000, up: 240_000, phase: 0.4, presence: 6, monthMB: 22_400),
            Device(name: "nas", vpn: "WireGuard", ip: "2.125.160.218", platform: nil, app: nil, down: 120_000, up: 1_400_000, phase: 1.9, presence: 6, monthMB: 96_000),
            Device(name: "router", vpn: "WireGuard", ip: "81.2.69.150", platform: nil, app: nil, down: 0, up: 0, phase: 0, presence: 0, monthMB: 0),
        ], limits: [], paused: []),
        Server(name: "Oregon", ip: "198.51.100.140", jump: "Tokyo", devices: [
            Device(name: "dev-box", vpn: "WireGuard", ip: "216.160.83.58", platform: nil, app: nil, down: 510_000, up: 160_000, phase: 2.6, presence: 6, monthMB: 8_300),
            Device(name: "kids-tablet", vpn: "WireGuard", ip: "216.160.83.62", platform: nil, app: nil, down: 900_000, up: 40_000, phase: 1.1, presence: 5, monthMB: 6_550),
        ], limits: [("kids-tablet", 0, 8 * 1_073_741_824, true)], paused: []),
    ]

    static func server(_ name: String) -> Server? { servers.first { $0.name == name } }

    /// The device that's in use from several places, and their networks (of the GeoIP test addresses).
    static let placesDevice = "pixel-8"
    static let placesNetworks = ["216.160.83.0", "89.160.20.0", "81.2.69.0"]

    /// Counters start at midnight (UTC), so they only reset once a day.
    private static func origin(_ t: Double) -> Double { floor(t / 86_400) * 86_400 }

    /// Seconds a device has been online up to `t` (on a timeline where it's online `presence`
    /// of every 6 slots), so its counters stand still while it's offline.
    static func onlineClock(_ d: Device, _ t: Double) -> Double {
        if d.presence >= 6 { return t }
        if d.presence <= 0 { return origin(t) }
        let cycle = slot * 6, on = Double(d.presence) * slot
        let k = floor(t / cycle), r = t - k * cycle
        return k * on + min(r, on)
    }

    /// How long each presence slot lasts: short, so connects and disconnects show up often.
    static let slot = 50.0

    static func online(_ d: Device, at t: Double) -> Bool {
        guard d.presence > 0 else { return false }
        if d.presence >= 6 { return true }
        let n = Int(t / slot) % 6
        return n < d.presence
    }

    /// Bytes since `origin`: closed-form integral of a slow wave plus a faster one, always positive so counters only grow.
    static func counter(_ base: Double, _ phase: Double, at t: Double, from o: Double? = nil) -> Int64 {
        guard base > 0 else { return 0 }
        let o = o ?? origin(t)
        let a = base * 0.65, b = base * 0.35, c = base * 0.25
        let f = { (x: Double) in a * x - b * 37 * cos(x / 37 + phase) - c * 9.3 * cos(x / 9.3 + phase * 2) }
        return Int64(max(0, f(t) - f(o)))
    }

    /// A device's byte counter (from the server's view: up = received, down = sent), counting
    /// only while it's online.
    static func deviceCounter(_ d: Device, up: Bool, at t: Double) -> Int64 {
        counter(up ? d.up : d.down, d.phase, at: onlineClock(d, t), from: onlineClock(d, origin(t)))
    }

    /// A made-up source port for a demo device.
    static func demoPort(_ i: Int) -> Int { 49_152 + (i * 7_919) % 16_000 }

    static func vpnIP(_ s: Server, _ i: Int, _ d: Device) -> String {
        switch d.vpn {
        case "OpenVPN": return "10.8.0.\(i + 2)"
        default: return "10.7.0.\(i + 2)"
        }
    }

    /// One vpn-status snapshot (with TOTALS/DAY/DEVINFO/usage when `full`).
    static func snapshot(_ name: String, at now: Date = Date(), full: Bool = true) -> [String] {
        guard let s = server(name) else { return ["END"] }
        let t = now.timeIntervalSince1970, ti = Int(t)
        let up = ti - 12 * 86_400 - 3_700
        var out = ["SNAPSHOT\t\(ti)",
                   "SERVICE\topenvpn\tactive\t\(up)", "SERVICE\twireguard\tactive\t\(up)"]
        if s.name == "Tokyo" {
            out += ["SERVICE\treality\tactive\t\(up)", "ADDON\thysteria2\tvpn\tHysteria2", "SERVICE\thysteria2\tactive\t\(up)",
                    "ADDON\tadguard\tservice\tAdGuard Home", "SERVICE\tadguard\tactive\t\(up)"]
        }
        if full { out.append("UPKEEP\t0\t2\t1\t\(ServerTools.version)\t0") }
        out.append("HEALTH\t\(7 + ti % 9)\t\(412 * 1_048_576)\t\(909 * 1_048_576)\t\(Int64(7.4 * 1_073_741_824))\t\(Int64(38.6 * 1_073_741_824))\t0.14")
        let fileTime = ti - ti % 10
        out.append("OVPNTIME\t\(fileTime)")
        // TCP counters that grow with time: about 0.4% of segments sent again (Link quality)
        let segs = Int64(t * 820) % 4_000_000_000
        out.append("NETQ\t\(segs)\t\(segs / 240)\t\(18 + s.devices.filter { online($0, at: t) }.count * 3)")
        for (i, d) in s.devices.enumerated() {
            let on = online(d, at: t)
            let rx = deviceCounter(d, up: true, at: t), tx = deviceCounter(d, up: false, at: t)
            switch d.vpn {
            case "OpenVPN" where on:
                let ft = Double(fileTime)
                out.append("OVPN\t\(d.name)\t\(d.ip)\t\(vpnIP(s, i, d))\t\(deviceCounter(d, up: true, at: ft))\t\(deviceCounter(d, up: false, at: ft))\t\(ti - 5_400 - i * 600)\t\(demoPort(i))")
            case "WireGuard":
                // offline peers keep their last handshake (minutes or days ago)
                let hs = on ? ti - 20 - i * 7 : (d.presence > 0 ? ti - 200 - i * 30 : ti - 3 * 86_400 - i * 3_600)
                out.append("WG\t\(d.name)\t\(on ? d.ip : "-")\t\(vpnIP(s, i, d))\t\(rx)\t\(tx)\t\(hs)\t\(on ? String(demoPort(i)) : "-")")
            default: break
            }
        }
        if full {
            out += ["PORT\topenvpn\ttcp\t443", "PORT\twireguard\tudp\t51820"]
            if s.name == "Tokyo" { out += ["PORT\treality\ttcp\t8443", "PORT\thysteria2\tudp\t8444"] }
            out.append("PORT\tssh\ttcp\t22")
            let u = usage(name, at: now)
            out += u
            // each way through the network card: what the VPNs counted, plus the server's own (updates, DNS, other
            // services), so that Traffic shows a slice of "Other"
            var countedToday = 0.0, countedMonth = 0.0
            for l in u where l.hasPrefix("USAGE\t") {
                let f = l.components(separatedBy: "\t")
                countedToday += (Double(f[2]) ?? 0) + (Double(f[3]) ?? 0); countedMonth += (Double(f[4]) ?? 0) + (Double(f[5]) ?? 0)
            }
            let today = countedToday * 1.12, month = countedMonth * 1.12
            out.append("TOTALS\tens5\t\(Int64(today * 1.01))\t\(Int64(today))\t\(Int64(month * 1.01))\t\(Int64(month))")
            let cal = Calendar(identifier: .gregorian)
            let f = DateFormatter(); f.calendar = cal; f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
            for k in stride(from: 29, through: 0, by: -1) {
                guard let day = cal.date(byAdding: .day, value: -k, to: now) else { continue }
                // a typical day: every device's average speed over the hours it's usually on
                let typical = s.devices.reduce(0.0) { $0 + ($1.down + $1.up) * 0.65 * Double($1.presence) / 6 * 86_400 * 0.45 }
                let wave = 0.8 + 0.3 * sin(Double(k) / 2.3 + Double(name.count)) + (cal.isDateInWeekend(day) ? 0.35 : 0)
                let total = k == 0 ? today : wave * typical
                out.append("DAY\t\(f.string(from: day))\t\(Int64(total * 0.53))\t\(Int64(total * 0.47))")
            }
            for d in s.devices { if let p = d.platform, let a = d.app { out.append("DEVINFO\t\(d.name)\t\(p)\t\(a)") } }
        }
        out.append("END")
        return out
    }

    /// The vpn-usage report: today = a base plus a slice of the live counters (so it grows, but
    /// at a believable pace all day), month = today + monthMB.
    static func usage(_ name: String, at now: Date = Date()) -> [String] {
        guard let s = server(name) else { return [] }
        let t = now.timeIntervalSince1970
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        var out = ["USAGEAT\t\(Int(t))\t\(f.string(from: now))"]
        for d in s.devices where d.monthMB > 0 || d.presence > 0 {
            let base = d.monthMB * 1_048_576 / 22
            let down = Int64(base * 0.9) + deviceCounter(d, up: false, at: t) / 12
            let up = Int64(base * 0.1) + deviceCounter(d, up: true, at: t) / 12
            let mDown = down + Int64(d.monthMB * 1_048_576 * 0.9), mUp = up + Int64(d.monthMB * 1_048_576 * 0.1)
            out.append("USAGE\t\(d.name)\t\(down)\t\(up)\t\(mDown)\t\(mUp)")
        }
        for l in s.limits { out.append("LIMIT\t\(l.name)\t\(l.daily)\t\(l.monthly)\t\(l.pause ? "pause" : "alert")") }
        for p in s.paused { out.append("PAUSED\t\(p.name)\t\(p.reason)\t\(f.string(from: now))") }
        // the last device is a guest's
        if s.devices.count >= 4 {
            // two of them belong to one person, with a limit together; one has a label, a cap and hours
            let a = s.devices[0].name, b = s.devices[1].name, c = s.devices[3].name
            out += ["PERSON\t\(a)\tAlex", "PERSON\t\(b)\tAlex", "PLIMIT\tAlex\t0\t\(107_374_182_400)\talert",
                    "LABEL\t\(c)\tLiving room", "CAP\t\(c)\t20000\t5000", "HOURS\t\(c)\t1-5 07:00-22:00;6-7 08:00-23:30",
                    "PPLACES\tAlex\t2\talert"]
            // one is in use from three places, within a limit that would pause it at a fourth
            if let d = s.devices.first(where: { $0.name == placesDevice }) {
                out += ["PLACES\t\(d.name)\t3\tpause", "INUSE\t\(d.name)\t3\t\(placesNetworks.joined(separator: ","))"]
            }
        }
        // today by the hour, quiet at night and busiest in the evening (Traffic by hour)
        let hourNow = Calendar.current.component(.hour, from: now)
        for h in 0...hourNow {
            let shape = [0.18, 0.1, 0.06, 0.05, 0.05, 0.08, 0.22, 0.45, 0.6, 0.52, 0.48, 0.5, 0.62, 0.55, 0.5, 0.52,
                         0.6, 0.72, 0.88, 1.0, 0.97, 0.85, 0.62, 0.35][h]
            let mb = shape * (90 + 25 * sin(Double(h) * 1.7 + Double(name.count))) * Double(max(1, s.devices.count)) / 4
            out.append(String(format: "HOUR\t%02d\t%.0f\t%.0f", h, mb * 0.88 * 1_048_576, mb * 0.12 * 1_048_576))
        }
        if !s.paused.isEmpty, let d = s.devices.last { out.append("EXPIRY\t\(d.name)\t\(f.string(from: now.addingTimeInterval(12 * 86_400)))") }
        return out
    }

    /// vpn-report show: an ordinary day, with one unstable device.
    static func report(_ name: String, at now: Date = Date()) -> [String] {
        guard let s = server(name) else { return [] }
        let t = Int(now.timeIntervalSince1970), from = t - 86_400
        var out = ["REPORT\t\(t)\t\(from)\t\(t - 5 * 86_400)\t\(t - 20)"]
        for (i, d) in s.devices.enumerated() {
            let v = d.vpn.lowercased(), net = d.ip.split(separator: ".").dropLast().joined(separator: ".") + ".0"
            // (start, end, why it ended) in minutes from the start of the day shown
            var segs: [(Int, Int, String)]
            var verdict = "good", issues: [String] = [], networks = 1
            switch (d.presence, d.vpn) {
            case _ where paused(s, d): segs = [(0, 412, "left")]; verdict = "paused"; issues = ["info\tpaused\tmonthly"]
            case (0, _): segs = []; verdict = "unused"
            case (6, "OpenVPN") where s.name == "Tokyo":
                segs = [(0, 203, "timeout"), (207, 391, "timeout"), (394, 640, "server"), (641, 702, "timeout"), (754, 931, "reset"),
                        (936, 1_120, "timeout"), (1_123, 1_440, "open")]
                verdict = "unstable"; networks = 3
                issues = ["warn\tinterrupted\t4", "warn\ttimeouts\t4", "info\tserver\t1"]
                if d.name == placesDevice { issues.append("warn\tplaces\t3") }
            case (6, "WireGuard"): segs = i % 2 == 0 ? [(0, 1_440, "open")] : [(0, 488, "quiet"), (521, 1_440, "open")]; networks = 2 - i % 2
            case (6, _): segs = [(0, 640, "server"), (641, 1_440, "open")]; issues = ["info\tserver\t1"]
            default: segs = [(0, 95, "quiet"), (610, 702, "quiet"), (1_090, 1_440, online(d, at: Double(t)) ? "open" : "quiet")]
                if segs[2].2 == "quiet" { segs[2].1 = 1_434 }
            }
            let online = segs.reduce(0) { $0 + ($1.1 - $1.0) * 60 }
            let gaps = zip(segs, segs.dropFirst()).map { ($1.0 - $0.1) * 60 }
            let drops = segs.filter { $0.2 != "open" }
            out.append("DEV\t\(d.name)\t\(verdict)\t\(online)\t\(max(0, segs.count - 1))\t\(drops.count)\t\(gaps.filter { $0 <= 600 }.count)\t\(gaps.max() ?? 0)\t\(segs.isEmpty ? 0 : networks)\t\(segs.last?.2 == "open" ? 1 : 0)")
            for g in segs { out.append("SEG\t\(d.name)\t\(v)\t\(from + g.0 * 60)\t\(from + g.1 * 60)\t\(g.2)\t\(net)") }
            for (r, n) in Dictionary(grouping: drops, by: \.2).mapValues(\.count).sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) { out.append("REASON\t\(d.name)\t\(r)\t\(n)") }
            for x in issues { out.append("ISSUE\t\(d.name)\t\(x)") }
        }
        out += ["ISSUE\t-\tinfo\tstrangers\t214", "SVC\topenvpn\t1\t0\t41\tactive", "SVC\twireguard\t0\t0\t0\tactive"]
        if s.name == "Tokyo" { out += ["SVC\treality\t0\t0\t0\tactive", "SVC\thysteria2\t0\t0\t0\tactive"] }
        out += ["EV\t\(from + 640 * 60)\tsvc\topenvpn\tstop", "EV\t\(from + 640 * 60 + 41)\tsvc\topenvpn\tstart"]
        for p in s.paused { out.append("EV\t\(from + 412 * 60)\tpause\t\(p.name)\t\(p.reason)") }
        return out + ["END"]
    }
    private static func paused(_ s: Server, _ d: Device) -> Bool { s.paused.contains { $0.name == d.name } }

    /// vpn-update's answers.
    static func upkeep() -> [String] {
        ["REBOOT\t0", "SECURITY\t2", "UPTIME\t\(9 * 86_400)", "TOOLS\t\(ServerTools.version)", "UPDATE\txray\tXray (Reality)\t26.10.2\t26.11.9\t1", "UPDATE\tsing-box\tsing-box (Hysteria2)\t1.14.6\t1.14.6\t0"]
    }
    /// vpn-report networks: one network that cuts WireGuard.
    static func networks(now: Date = Date()) -> [String] {
        let t = Int(now.timeIntervalSince1970)
        return ["HERE\t203.0.113.0", "NET\t203.0.113.0\twireguard\t5\t4\t900\t\(t - 600)\tcuts", "NET\t203.0.113.0\topenvpn\t3\t0\t14000\t\(t - 4000)\tworks",
                "NET\t203.0.113.0\treality\t9\t0\t21000\t\(t - 1200)\tworks",
                "NET\t198.51.100.0\twireguard\t12\t0\t86000\t\(t - 90000)\tworks", "END"]
    }
    /// vpn-sub invite's answer.
    static func setupLink(_ device: String, server: String) -> String {
        "https://\(DemoData.server(server)?.ip ?? "198.51.100.1"):8446/p/" + String((device + "-setup-demo-demo-demo-demo-demo-demo-demo-demo-demo").filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(43))
    }

    /// What vpn-addon strong status says: these devices use the stronger disguise. The first of the sample's own is there with
    /// it, every other one waits for its new profile. `old`: with AmneziaWG 2 still; `renewed`: just given 3.1, so that every one waits.
    static func disguise(_ server: String, stronger: [String], old: Bool = false, renewed: Bool = false) -> [String] {
        let now = Int(Date().timeIntervalSince1970), all = self.server(server)?.devices ?? [], first = all.first?.name
        return ["STRONG\t\(stronger.isEmpty ? "off" : "51831")" + (old && !stronger.isEmpty ? "\told" : "")] + all.map { d in
            let standard = d.presence > 0 ? now - (d.presence > 4 ? 20 : 26 * 3600) : 0, on = stronger.contains(d.name)
            return "DEVICE\t\(d.name)\t\(on ? "stronger" : "standard")\t\(standard)\t\(on && d.name == first && !renewed ? now - 30 : 0)\t\(on ? now - (renewed ? 0 : d.name.contains("tv") ? 200_000 : 3600) : 0)"
        }
    }
    /// What vpn-sub sites says for a choice ("but cn bank.example.com"); without one, the sample's own.
    static func sites(_ choice: String) -> [String] {
        var w = choice.split(separator: " ").map(String.init)
        if w.isEmpty || w == ["server"] { w = ["but", "cn", "bank.example.com", "work.example.com"] }
        let groups = ["cn", "streaming", "ai", "social"]
        return ["SITES\t\(w[0])\tdevice"] + w.dropFirst().map { "SITE\t" + (groups.contains($0) ? "@" : "") + $0 }
            + ["SITEGROUP\tcn\tcn baidu.com bilibili.com jd.com qq.com taobao.com weibo.com zhihu.com", "SITEGROUP\tstreaming\tnetflix.com youtube.com disneyplus.com spotify.com twitch.tv",
               "SITEGROUP\tai\tchatgpt.com openai.com claude.ai gemini.google.com perplexity.ai", "SITEGROUP\tsocial\tinstagram.com x.com facebook.com whatsapp.com reddit.com tiktok.com"]
    }
    /// What vpn-sync two-servers says: these devices ("alex-iphone Frankfurt" each) go in through `server`. The sample's own is
    /// connected, one that was just set up waits for its profile.
    static func twoServers(_ ways: [[String]], new: String? = nil) -> [String] {
        let now = Int(Date().timeIntervalSince1970), exits = Array(Set(ways.map { $0[1] })).sorted()
        return ways.map { "TWO\t\($0[0])\t\($0[1])\tok\t\($0[0] == new ? 0 : now - 40)" }
            + exits.enumerated().map { "RELAY\t\(51841 + $0)\t\(self.server($1)?.ip ?? "198.51.100.1")\t51820\t\($1)" } + ways.map { "FIRST\t\($0[0])\t\($0[1])" }
    }
    /// vpn-addon info's answers for the services with a panel. Pocket ID's admin has no passkey yet.
    static func pocketIDName(_ server: String) -> String { server.lowercased() + ".example.org" }
    static func serviceInfo(_ id: String, server: String) -> [String] {
        switch id {
        case "adguard": return ["PANEL=http://10.7.0.1", "USER=admin", "PASSWORD=demo-password", "NOTE=Open the panel while connected to this server's VPN."]
        case "pocketid":
            let name = pocketIDName(server)
            return ["PANEL=https://\(name):8449", "SIGNIN=https://\(name):8449/lc/demoSignInLink",
                    "NOTE=Open the sign-in link and add a passkey within 10 minutes. It signs you in as admin, works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown."]
        default: return []
        }
    }
    /// vpn-sub's answers: subscriptions are on, and every device has an address.
    static func subscription(_ what: String, _ device: String, server: String) -> [String] {
        let ip = DemoData.server(server)?.ip ?? "198.51.100.1"
        if what == "status" { return ["SUB\ton\t8446\t\(ip)\t\(Int(Date().timeIntervalSince1970) + 5 * 86400)"] }
        if what == "page" { return ["https://\(ip):8446/u/" + String((device + "-page-demo-demo-demo-demo-demo-demo-demo-demo").filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(43))] }
        if what == "notice" { return ["NOTICE\t\(Int(Date().timeIntervalSince1970) - 86400)\t0\tThe server restarts on Sunday at 4:00. It takes a minute.", "CONTACT\thttps://t.me/example"] }
        let mark = (device + "-" + what + "-demo-demo-demo-demo-demo-demo-demo-demo-demo").filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return ["https://\(ip):8446/s/" + String(mark.prefix(43))]
    }

    /// vpn-usage history: seven months, with a rhythm (weekends are busier), of all devices or only some.
    static func history(_ name: String, only: [String] = [], now: Date = Date()) -> [String] {
        guard let s = server(name) else { return [] }
        let usage = DemoData.usage(name).compactMap { l -> (String, Int64, Int64)? in
            let f = l.components(separatedBy: "\t")
            return f[0] == "USAGE" && f.count > 3 ? (f[1], Int64(f[2]) ?? 0, Int64(f[3]) ?? 0) : nil
        }
        let todayName = ServerDay.string(now)
        guard let today = DayNumber.of(todayName) else { return [] }
        var out = ["HISTORYAT\t\(Int(now.timeIntervalSince1970))\t\(todayName)"]
        var months: [String: [String: (Int64, Int64)]] = [:]
        /// How busy a day was for the i-th device.
        func busy(_ n: Int, _ i: Int) -> Double {
            var h = UInt64(n &* 31 &+ i &* 7919) &* 6364136223846793005; h ^= h >> 29
            let chance = Double(h % 1000) / 1000
            let weekend = DayNumber.weekday(n) == 5 ? 1.9 : DayNumber.weekday(n) == 6 ? 1.6 : DayNumber.weekday(n) == 4 ? 1.2 : 0.8
            return chance < 0.06 ? 0 : weekend * (0.55 + 0.45 * Double(n - today + 205) / 205) * (0.5 + chance)
        }
        // (so that this month's days come to what usage() says of it)
        let first = today - (Int(todayName.suffix(2)) ?? 1) + 1
        let sums = s.devices.indices.map { i in (first..<today).reduce(0.0) { $0 + busy($1, i) } }
        for n in (today - 205)...today {
            var down: Int64 = 0, up: Int64 = 0
            for (i, d) in s.devices.enumerated() where only.isEmpty || only.contains(d.name) {
                var a: Int64, b: Int64
                if n == today { let u = usage.first { $0.0 == d.name }; a = u?.1 ?? 0; b = u?.2 ?? 0 }
                else {
                    let mb = d.monthMB / (sums[i] > 0 ? sums[i] : 22) * busy(n, i)
                    a = Int64(mb * 0.9 * 1_048_576); b = Int64(mb * 0.1 * 1_048_576)
                }
                down += a; up += b
                let m = String(DayNumber.string(n).prefix(7)), was = months[m]?[d.name] ?? (0, 0)
                months[m, default: [:]][d.name] = (was.0 + a, was.1 + b)
            }
            out.append("DAY\t\(DayNumber.string(n))\t\(down)\t\(up)")
        }
        for (m, by) in months.sorted(by: { $0.key < $1.key }) { for (n, v) in by.sorted(by: { $0.key < $1.key }) { out.append("MONTH\t\(m)\t\(n)\t\(v.0)\t\(v.1)") } }
        return out
    }

    /// vpn-export-profiles --list
    static func deviceList(_ name: String) -> [String] {
        guard let s = server(name) else { return [] }
        return s.devices.map { "DEVICE\t\($0.name)\t1\t1\t0" }
    }

    /// Fake profile files for a device (no real keys); also one added in the demo (vpn-sync --add).
    static func profiles(_ device: String, server name: String) -> [(file: String, text: String)] {
        guard let s = server(name) else { return [] }
        let i = s.devices.firstIndex(where: { $0.name == device }) ?? s.devices.count
        func key(_ seed: String) -> String {
            var h: UInt64 = 1469598103934665603
            for b in (seed + device + name).utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
            var bytes: [UInt8] = []
            for _ in 0..<32 { h = h &* 6364136223846793005 &+ 1442695040888963407; bytes.append(UInt8(truncatingIfNeeded: h >> 33)) }
            return Data(bytes).base64EncodedString()
        }
        let out: [(String, String)] = [
            ("\(device).conf", """
            [Interface]
            Address = 10.7.0.\(i + 2)/24, fddd:2c4:2c4:2c4::\(i + 2)/64
            DNS = 1.1.1.1, 1.0.0.1
            PrivateKey = \(key("wg-priv"))

            [Peer]
            PublicKey = \(key("wg-server"))
            PresharedKey = \(key("wg-psk"))
            AllowedIPs = 0.0.0.0/0, ::/0
            Endpoint = \(s.ip):443
            PersistentKeepalive = 25

            """),
            ("\(device).ovpn", """
            client
            dev tun
            proto tcp
            remote \(s.ip) 443
            resolv-retry infinite
            nobind
            persist-key
            persist-tun
            remote-cert-tls server
            cipher AES-256-GCM
            # demo profile for \(device): certificates and keys left out

            """),
        ]
        return out
    }
}
