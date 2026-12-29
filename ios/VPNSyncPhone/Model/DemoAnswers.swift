// What the made-up servers answer (launch argument -demo YES): from DemoData, and everything else
// just succeeds. A few switches are kept while the app runs, so turning them on shows.
import Foundation

@MainActor
enum DemoAnswers {
    private static var secondPort: [String: Int] = ["Frankfurt": SSHPort.usual]
    private static var invites: [String: [String: Date]] = [:]         // server: device: until
    private static var updated: Set<String> = []
    private static var secured: Set<String> = []
    private static var coverSite: [String: String] = [:]          // server: the site Reality looks like
    private static var flip = false
    private static var hardened: Set<String> = []                       // vpn-audit --harden was run here
    private static var privacy: [String: [String]] = [:]                 // vpn-privacy's settings, as changed here
    private static var alerts: [String: (kind: String, beat: String?)] = [:]     // only what's shown: never an address or a token
    private static var ddns: [String: (provider: String, name: String)] = [:]
    private static var guards: [String: (allowance: Int64, counts: String, used: Int64, kept: [String])] = [:]
    // Two servers in a row: the phone goes in through the first and out of the second already (launch argument
    // -demoTwo off: none; waiting: set up, not connected yet; broken: the way out doesn't have it any more)
    private struct Relay { var device: String, entry: String, exit: String, made: Bool, seen: Int }
    private static var relays: [Relay] = sampleRelays()
    private static func sampleRelays() -> [Relay] {
        let how = UserDefaults.standard.string(forKey: "demoTwo") ?? "on"
        guard how != "off", DemoData.servers.count > 1 else { return [] }
        return [Relay(device: "alex-iphone", entry: DemoData.servers[0].name, exit: DemoData.servers[1].name,
                      made: how != "broken", seen: how == "waiting" ? 0 : Int(Date().timeIntervalSince1970) - 40)]
    }
    private static func relayStatus(_ server: String) -> [String] {
        let ip = { (s: String) in DemoData.server(s)?.ip ?? "198.51.100.1" }
        let mine = relays.filter { $0.entry == server }
        return Set(mine.map(\.exit)).sorted().map { "RELAY\t51841\t\(ip($0))\t51820\t\($0)" } + mine.map { "FIRST\t\($0.device)\t\($0.exit)" }
            + relays.filter { $0.exit == server && $0.made }.map { "SECOND\t\($0.device)\t\($0.entry)\t\(ip($0.entry))\t51841\t0\t\($0.seen)" }
    }
    private static var disguises: [String: [String]] = [:]               // the devices on AmneziaWG's stronger disguise
    private static var renewed: Set<String> = []                         // …and where it was renewed
    private static func stronger(_ server: String) -> [String] { disguises[server] ?? (DemoData.server(server)?.devices.prefix(2).map(\.name) ?? []) }
    private static var sites: [String: String] = [:]                    // server/device: its choice of sites
    private static var homes: [String: (state: String, way: String, on: [Bool], names: [String], who: [String])] = [:]

    /// Back to the start: what the made-up servers remember is for one visit.
    static func reset() {
        secondPort = ["Frankfurt": SSHPort.usual]; invites = [:]; updated = []; secured = []; coverSite = [:]; flip = false
        hardened = []; privacy = [:]; alerts = [:]; ddns = [:]; guards = [:]; homes = [:]; sites = [:]; disguises = [:]; renewed = []; relays = sampleRelays()
    }

    /// The server whose tools are made too old for the care that came with 1.12.0 (the others answer it).
    static let oldTools = "Oregon"
    /// The first server's backup, as the server would send it: a tar.gz that starts with its manifest (made up).
    private static let backup = Data(base64Encoded: "H4sICKANImsC/3BsYWluLnRnegDt00EOgjAQQNGuOUUvAJnW0upxCNRAgoUAen4J7nQtRv1vM8nMcvIvVerOcV7UG8nKO7fN1fNcj14ZV1oXgrhtH0qxSovawXVeqklr9afqKVZLbLQV63Njc+OzmJpx6NKizelYlKYwIkXImnjr6qjHdkgxU/gRj7fO6qP9y0v/ByP0v4c29v1AzwAAAAAAAAAAAAAAAF/rDuUHlhsAKAAA")!

    static func run(_ name: String, _ command: String, stdin: Data? = nil) -> CommandResult {
        var lines: [String] = []
        if name == oldTools, let tool = ["vpn-privacy", "vpn-audit", "vpn-notify", "vpn-ddns", "vpn-backup", "vpn-home", "vpn-relay", "vpn-usage guard"].first(where: { command.contains($0) }) {
            return CommandResult(code: tool == "vpn-usage guard" ? 64 : 127, stdout: Data(), stderr: tool == "vpn-usage guard" ? "usage: vpn-usage report | pause | resume" : "bash: \(tool): command not found")
        }
        let ip = DemoData.server(name)?.ip ?? "198.51.100.1"
        /// The words after a tool's name, without their quotes.
        func words(_ tool: String) -> [String]? {
            guard let r = command.range(of: tool + " ") else { return nil }
            return command[r.upperBound...].split(separator: " ").map { String($0).replacingOccurrences(of: "'", with: "") }
        }
        if command.contains("vpn-backup create") { return CommandResult(code: 0, stdout: backup, stderr: "") }
        else if command.contains("vpn-audit") {
            if command.contains("--harden") { hardened.insert(name) }
            let fixed = hardened.contains(name)
            lines = [fixed ? ("ok", "ssh_password", "SSH password login is disabled (key-only)") : ("warn", "ssh_password", "SSH password login is enabled — disable it for key-only access"),
                     ("ok", "ssh_root", "SSH root login is restricted (key-only)"),
                     ("ok", "fail2ban", "fail2ban active (14 SSH IPs banned total)"),
                     ("warn", "auto_updates", "Automatic security updates are not enabled — install Security updates from Add-ons"),
                     fixed ? ("ok", "file_perms", "VPN keys, tokens and passwords are readable only by root (or the service that needs them)")
                           : ("fail", "file_perms", "Others can read secrets: /etc/vpn-sync/notify.json (644) /var/lib/vpn-sync/usage (755)"),
                     ("ok", "key_age", "VPN keys age: 41d"),
                     ("ok", "ports", "Public TCP listening ports: 22 443 8443"),
                     ("warn", "reality_port", "Reality is on TCP 8443: on another port than 443 a server's IP address is blocked more easily. Moving it gives every device a new link"),
                     ("ok", "reality_site", "Reality looks like www.microsoft.com"),
                     fixed ? ("ok", "mptcp", "MPTCP is off in the kernel") : ("warn", "mptcp", "MPTCP is on in the kernel and no VPN needs it (CVE-2026-98432): hardening turns it off")]
                .map { "AUDIT\t\($0.0)\t\($0.1)\t\($0.2)" }
        }
        else if let f = words("vpn-privacy") {
            // three are on until they're changed
            var p = privacy[name] ?? ["on", "same", "on", "quad9", "off", "1", "on"]
            if f.count > 1 {
                let on = f[1] == "off" ? "off" : "on"
                switch f[0] {
                case "apart": p[0] = on; if f.count > 3 { p[1] = f[3] == "on" ? "same" : "all" }
                case "dns": p[2] = on; if on == "on" { p[3] = f[1] }
                case "logs": p[4] = on; if on == "on" { p[5] = f[1] }
                default: p[6] = on
                }
                privacy[name] = p
            }
            lines = ["apart\t\(p[0])\t\(p[1])", "dns\t\(p[2])\t\(p[3])", "logs\t\(p[4])\t\(p[5])", "internals\t\(p[6])\t-"].map { "PRIVACY\t\($0)\t-" }
        }
        else if let f = words("vpn-notify") {
            let sent = Int(Date().timeIntervalSince1970) - 600
            switch f.first {
            case "set":
                let d = (try? JSONSerialization.jsonObject(with: stdin ?? Data())) as? [String: Any]
                alerts[name] = (d?["kind"] as? String ?? "webhook", alerts[name]?.beat)
            case "off": alerts[name] = (kind: "", beat: alerts[name]?.beat)
            case "heartbeat":
                if f.count > 1, f[1] == "set" {
                    let url = ((try? JSONSerialization.jsonObject(with: stdin ?? Data())) as? [String: Any])?["url"] as? String
                    alerts[name] = (alerts[name]?.kind ?? "", url.flatMap { URL(string: $0)?.host } ?? "hc-ping.com")
                } else { alerts[name] = (alerts[name]?.kind ?? "", nil) }
            default: break
            }
            let a = alerts[name]
            lines = [a?.kind.isEmpty == false ? "NOTIFY\ton\t\(a!.kind)\t\(name)\t\(sent)\t-" : "NOTIFY\toff"]
            if let b = a?.beat { lines.append("HEARTBEAT\t\(b)\t\(sent)\t-") }
        }
        else if let f = words("vpn-ddns") {
            switch f.first {
            case "set": if f.count > 2 { ddns[name] = (f[1], f[2]) }
            case "off": ddns[name] = nil
            default: break
            }
            lines = [ddns[name].map { "DDNS\ton\t\($0.provider)\t\($0.name)\t\(ip)\t\(ip)\t\(Int(Date().timeIntervalSince1970))\t-" } ?? "DDNS\toff"]
        }
        else if let f = words("vpn-home") {
            // connected through a Raspberry Pi, with two things shared (launch argument -demoHome off: none yet; waiting or
            // router: set up, not connected; lost: not heard from)
            let begin = UserDefaults.standard.string(forKey: "demoHome") ?? "on"
            var h = homes[name] ?? (begin == "router" ? "waiting" : begin, begin == "router" ? "router" : "linux", [true, true, false], ["nas", "printer", "camera"], ["@Alex"])
            let at = ["192.168.1.20", "192.168.1.31", "192.168.1.40"]
            switch f.first {
            case "setup": h.state = "waiting"; h.way = f[safe: 1] ?? "linux"; lines = [demoHomeCode(h.way)]
            case "code": lines = [demoHomeCode(h.way)]
            case "share":
                if let i = at.firstIndex(of: f[safe: 1] ?? "") { h.on[i] = f[safe: 2] == "on"; if let n = f[safe: 3] { h.names[i] = n } }
            case "who": h.who = f[1...].filter { $0 != "none" }
            case "off": h = ("off", "linux", [false, false, false], h.names, [])
            default: break
            }
            homes[name] = h
            if f.first == "code" { }          // (nothing but what goes there)
            else if h.state == "off" { lines.append("HOME\toff\t-\t-\t-\t0\t-") }
            else if h.state == "waiting" { lines.append("HOME\twaiting\t\(h.way)\t-\t\(h.way == "router" ? "192.168.1.0/24" : "-")\t0\t-") }
            else {
                lines.append("HOME\t\(h.state)\tlinux\traspberry-pi\t192.168.1.0/24\t\(Int(Date().timeIntervalSince1970) - 20)\t-")
                lines += h.who.map { "HOMEWHO\t\($0)" }
                lines += [("files", "family-files"), ("printer", "-"), ("camera", "front-door")].enumerated()
                    .map { "HOMEDEV\t\(at[$0])\t\($1.0)\t\(h.names[$0])\t\($1.1)\t10.80.77.\(10 + $0)\t\(h.on[$0] ? "on" : "off")" }
            }
        }
        else if let f = words("vpn-usage guard") {
            let month = ServerGuard.usedArguments(0).split(separator: " ").last ?? ""
            switch f.first {
            case "on":
                func value(_ k: String) -> String? { f.firstIndex(of: k).flatMap { f[safe: $0 + 1] } }
                guards[name] = (Int64(value("--allowance") ?? "") ?? 0, value("--counts") ?? "both", Int64(value("--used") ?? "") ?? 0,
                                (value("--keep") ?? "").split(separator: ",").map(String.init))
            case "used": if let u = f[safe: 1].flatMap({ Int64($0) }), guards[name] != nil { guards[name]?.used = u }
            case "off": guards[name] = nil
            default: break
            }
            lines = [guards[name].map { "GUARD\ton\t\($0.allowance)\t\($0.counts)\t\($0.used)\t\(month)\t\(Int(Date().timeIntervalSince1970))\t0\t\($0.kept.isEmpty ? "-" : $0.kept.joined(separator: ","))" } ?? "GUARD\toff"]
        }
        else if command.contains("vpn-export-profiles --list") { lines = DemoData.deviceList(name) }
        else if command.contains("vpn-usage report") { lines = DemoData.usage(name) }
        else if let f = words("vpn-usage history") ?? (command.hasSuffix("vpn-usage history") ? [] : nil) { lines = DemoData.history(name, only: f) }
        else if let f = words("vpn-relay") {
            let device = f[safe: 1] ?? ""
            let ip = { (s: String) in DemoData.server(s)?.ip ?? "198.51.100.1" }
            switch f.first {
            case "where": lines = ["WHERE\t\(ip(name))\t51820"]
            case "pass": relays.removeAll { $0.device == device && $0.entry == name }
                relays.append(Relay(device: device, entry: name, exit: f[safe: 2] ?? "", made: false, seen: 0))
                lines = ["PASS\t51841\t\(ip(name))"] + relayStatus(name)
            case "via": if let i = relays.firstIndex(where: { $0.device == device && $0.entry == f[safe: 2] }) { relays[i].made = true }
                lines = relayStatus(name)
            case "unpass": relays.removeAll { f.dropFirst().contains($0.device) && $0.entry == name }
                lines = relayStatus(name)
            case "unvia": for i in relays.indices where f.dropFirst().contains(relays[i].device) && relays[i].exit == name { relays[i].made = false }
                lines = relayStatus(name)
            default: lines = relayStatus(name)
            }
        }
        else if let f = words("vpn-addon"), f.first == "info" {
            lines = DemoData.serviceInfo(f[safe: 1] ?? "", server: name)
        }
        else if let f = words("vpn-addon"), f.first == "strong" {
            // (two use the stronger disguise, one of them without its new profile; launch argument -demoDisguise off: the
            // server has no AmneziaWG; old: it has version 2 until it's renewed)
            if name == oldTools { return CommandResult(code: 64, stdout: Data(), stderr: "usage: vpn-addon list | status") }
            if UserDefaults.standard.string(forKey: "demoDisguise") == "off" { return CommandResult(code: 66, stdout: Data(), stderr: "vpn-addon: AmneziaWG isn't installed") }
            var on = stronger(name)
            if f[safe: 1] == "use" || f[safe: 1] == "not" {
                let these = Array(f.dropFirst(2))
                on.removeAll { these.contains($0) }
                if f[1] == "use" { on += these }
                disguises[name] = on
            }
            if f[safe: 1] == DisguiseCommand.renew { renewed.insert(name) }
            lines = DemoData.disguise(name, stronger: on, old: UserDefaults.standard.string(forKey: "demoDisguise") == "old" && !renewed.contains(name), renewed: renewed.contains(name))
        }
        else if let f = words("vpn-sub"), f.first == "sites" {
            // (launch argument -demoSites off: subscriptions are off; "everything" or "only netflix.com …": what's chosen)
            let begin = UserDefaults.standard.string(forKey: "demoSites") ?? ""
            if name == oldTools { return CommandResult(code: 64, stdout: Data(), stderr: "usage: vpn-sub status | link NAME | rotate NAME") }
            if begin == "off" { return CommandResult(code: 66, stdout: Data(), stderr: "vpn-sub: subscriptions are off") }
            let device = name + "/" + (f[safe: 1] ?? "")
            if f.count > 2 { sites[device] = f.dropFirst(2).map { $0.replacingOccurrences(of: "@", with: "") }.joined(separator: " ") }
            lines = DemoData.sites(sites[device] ?? begin)
        }
        else if let f = words("vpn-sub") {
            let device = f[safe: 1] ?? ""
            switch f.first {
            case "invite":
                let hours = Double(f.last ?? "") ?? 24
                invites[name, default: [:]][device] = Date().addingTimeInterval(hours * 3600)
                lines = [DemoData.setupLink(device, server: name)]
            case "uninvite": invites[name]?[device] = nil
            case "invites":
                lines = (invites[name] ?? [:]).map { "INVITE\t\($0.key)\t\(Int($0.value.timeIntervalSince1970))\t0" }
            default: lines = DemoData.subscription(f.first ?? "", device, server: name)
            }
        }
        else if let f = words("vpn-update") {
            if f.first == "apply" {
                updated.insert(name)
                lines = ["UPDATED\txray\t26.10.2\t26.11.9"]
            } else if f.first == "security" {
                secured.insert(name)
                lines = ["fetching the package lists", "SECURED\t2\t0", "REBOOT\t0"]
            } else {
                lines = updated.contains(name) ? DemoData.upkeep().map { $0.replacingOccurrences(of: "26.10.2", with: "26.11.9").replacingOccurrences(of: "26.11.9\t1", with: "26.11.9\t0") }
                                               : DemoData.upkeep()
                if secured.contains(name) { lines = lines.map { $0.hasPrefix("SECURITY\t") ? "SECURITY\t0" : $0 } }
            }
        }
        else if let f = words("vpn-ssh-port") {
            switch f.first {
            case "on": secondPort[name] = f[safe: 1].flatMap { Int($0) } ?? SSHPort.usual
            case "off": secondPort[name] = nil
            default: break
            }
            lines = [secondPort[name].map { "SSHPORT\ton\t\($0)" } ?? "SSHPORT\toff"]
        }
        else if let f = words("vpn-reality") {
            let site = coverSite[name] ?? "www.microsoft.com"
            switch f.first {
            case "sites":
                // (made up: the fastest first, one that isn't good, and the one now among them)
                lines = ["CURRENT\t\(site)"] + [("www.asus.com", "ok", "38", "-"), ("www.microsoft.com", "ok", "52", "-"), ("addons.mozilla.org", "ok", "71", "-"),
                                                ("www.oracle.com", "no", "64", "h2"), ("www.lovelive-anime.jp", "no", "-", "noanswer")]
                    .map { "SITE\t\($0.0)\t\($0.1)\t\($0.2)\t\($0.3)" }
            case "set": if f.count > 2, f[1] == "--sni" { coverSite[name] = f[2] }
            default: lines = ["REALITY\ton\t8443\t\(site)\t"]
            }
        }
        else if command.hasSuffix(DynamicDNS.pocketIDNameCommand) { lines = ["NAME=\(DemoData.pocketIDName(name))"] }
        else if command.hasSuffix("/vpn-status") { lines = DemoData.snapshot(name) }
        else if let f = words("vpn-rekey") { lines = ["REKEYED=\(f.first ?? "")"] }
        else if command.contains("vpn-report networks") { lines = DemoData.networks() }
        else if command.contains("vpn-report show") { lines = DemoData.report(name) }
        else if command.contains("vpn-endpoint-sync") { lines = ["up to date: all configs use \(ip)", "ENDPOINT=\(ip)"] }
        else if command.contains("vpn-export-profiles --hashes") {
            // the first device's WireGuard profile looks changed on every other check
            let flip = Self.flip; Self.flip.toggle()
            lines = DemoData.deviceList(name).enumerated().flatMap { i, l -> [String] in
                let n = l.split(separator: "\t").dropFirst().first.map(String.init) ?? "device"
                return ["FILE\t\(n)\topenvpn\to-\(n)",
                        "FILE\t\(n)\twireguard\t\(i == 0 && flip ? "changed" : "same")\(n)"]
            }
        }
        return CommandResult(code: 0, stdout: Data(lines.joined(separator: "\n").utf8), stderr: "")
    }

    /// What goes on the computer at home, or into the router: made up, no key in it.
    private static func demoHomeCode(_ way: String) -> String {
        way == "router" ? "[Interface]\nPrivateKey = ZGVtbw==\nAddress = 10.80.77.2/32\n\n[Peer]\nPublicKey = ZGVtbw==\nEndpoint = 198.51.100.24:51822\nAllowedIPs = 10.80.77.1/32\nPersistentKeepalive = 25"
            : "echo H4sIAAAAAAACA0tMTErmSklNy0nMS1XIL0rMTU0BALQd3BcSAAAA | base64 -d | gunzip | sudo bash"
    }

    /// An AmneziaWG profile on the first server, made from the WireGuard one.
    static func profiles(_ device: String, server: String) -> [(file: String, text: String)] {
        guard server == "Tokyo", let wg = DemoData.profiles(device, server: server).first(where: { $0.file.hasSuffix(".conf") }) else { return [] }
        let text = wg.text.replacingOccurrences(of: "10.7.0.", with: "10.66.0.").replacingOccurrences(of: ":443", with: ":51821")
            .replacingOccurrences(of: "[Peer]", with: "Jc = 5\nJmin = 50\nJmax = 120\nS1 = 71\nS2 = 33\nH1 = 1148210391\nH2 = 730229114\nH3 = 1893221077\nH4 = 402117663\n\n[Peer]")
        // (the stronger disguise has a few settings more)
        return [("Links/amneziawg/\(device).conf", stronger(server).contains(device) ? text.replacingOccurrences(of: "H1 = ", with: "S3 = 24\nS4 = 12\nH1 = ") : text)]
    }
}
