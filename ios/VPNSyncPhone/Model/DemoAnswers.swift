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

    /// Back to the start: what the made-up servers remember is for one visit.
    static func reset() {
        secondPort = ["Frankfurt": SSHPort.usual]; invites = [:]; updated = []; secured = []; coverSite = [:]; flip = false
    }

    static func run(_ name: String, _ command: String) -> CommandResult {
        var lines: [String] = []
        let ip = DemoData.server(name)?.ip ?? "198.51.100.1"
        /// The words after a tool's name, without their quotes.
        func words(_ tool: String) -> [String]? {
            guard let r = command.range(of: tool + " ") else { return nil }
            return command[r.upperBound...].split(separator: " ").map { String($0).replacingOccurrences(of: "'", with: "") }
        }
        if command.contains("vpn-export-profiles --list") { lines = DemoData.deviceList(name) }
        else if command.contains("vpn-usage report") { lines = DemoData.usage(name) }
        else if let f = words("vpn-usage history") ?? (command.hasSuffix("vpn-usage history") ? [] : nil) { lines = DemoData.history(name, only: f) }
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
                lines = ["CURRENT\t\(site)"] + [("www.apple.com", "ok", "38", "-"), ("www.microsoft.com", "ok", "52", "-"), ("addons.mozilla.org", "ok", "71", "-"),
                                                ("www.oracle.com", "no", "64", "h2"), ("www.lovelive-anime.jp", "no", "-", "noanswer")]
                    .map { "SITE\t\($0.0)\t\($0.1)\t\($0.2)\t\($0.3)" }
            case "set": if f.count > 2, f[1] == "--sni" { coverSite[name] = f[2] }
            default: lines = ["REALITY\ton\t8443\t\(site)\t"]
            }
        }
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

    /// An AmneziaWG profile on the first server, made from the WireGuard one.
    static func profiles(_ device: String, server: String) -> [(file: String, text: String)] {
        guard server == "Tokyo", let wg = DemoData.profiles(device, server: server).first(where: { $0.file.hasSuffix(".conf") }) else { return [] }
        let text = wg.text.replacingOccurrences(of: "10.7.0.", with: "10.66.0.").replacingOccurrences(of: ":443", with: ":51821")
            .replacingOccurrences(of: "[Peer]", with: "Jc = 5\nJmin = 50\nJmax = 120\nS1 = 71\nS2 = 33\nH1 = 1148210391\nH2 = 730229114\nH3 = 1893221077\nH4 = 402117663\n\n[Peer]")
        return [("Links/amneziawg/\(device).conf", text)]
    }
}
