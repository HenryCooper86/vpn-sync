// vpn-sync-demo: stands in for the vpn-sync command so the Mac app can run on made-up data
// (for screenshots, or to try the app without a server). See demo/run-mac-demo.sh.
//   vpn-sync-demo setup DIR            make a demo home in DIR (configs, Desktop profiles, this command)
//   vpn-sync-demo watch SERVER [--interval N] | status SERVER | usage SERVER --raw | …
import Foundation
import AppKit
import CoreImage

let args = Array(CommandLine.arguments.dropFirst())
let out = FileHandle.standardOutput
func say(_ s: String) { out.write(Data((s + "\n").utf8)) }

func qrPNG(_ text: String) -> Data? {
    guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    f.setValue(Data(text.utf8), forKey: "inputMessage")
    f.setValue("M", forKey: "inputCorrectionLevel")
    guard let img = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
          let cg = CIContext().createCGImage(img, from: img.extent) else { return nil }
    return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
}

func setup(_ dir: String) throws {
    let fm = FileManager.default
    let home = URL(fileURLWithPath: dir)
    let cfg = home.appendingPathComponent(".config/vpn-sync"), bin = home.appendingPathComponent(".local/bin")
    try fm.createDirectory(at: cfg, withIntermediateDirectories: true)
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    // the offline country table, if this Mac has one (so flags show)
    let realGeo = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/vpn-sync/geo")
    let geo = cfg.appendingPathComponent("geo")
    if fm.fileExists(atPath: realGeo.path), !fm.fileExists(atPath: geo.path) { try fm.createSymbolicLink(at: geo, withDestinationURL: realGeo) }
    var known = ""
    for s in DemoData.servers {
        var conf = "HOST=\(s.ip)\nSSH_USER=ubuntu\nSSH_KEY=\(cfg.path)/keys/demo.pem\nSSH_PORT=22\nHOST_ALIAS=\(s.name.lowercased())\n"
        if let j = s.jump { conf += "JUMP=\(j)\nPRIVATE_IP=172.31.0.\(20 + s.name.count)\n" }
        conf += "DEST_PARENT=\(home.path)/Desktop\nLIGHTSAIL_REGION=ap-northeast-1\n"
        try conf.write(to: cfg.appendingPathComponent("\(s.name).conf"), atomically: true, encoding: .utf8)
        try s.ip.write(to: cfg.appendingPathComponent("\(s.name).last-ip"), atomically: true, encoding: .utf8)
        known += "\(s.name.lowercased()) ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoDemoDemoDemoDemoDemoDemoDemoDemoDemo\n"
        let folder = home.appendingPathComponent("Desktop/\(s.name)-\(s.ip)")
        for sub in ["OpenVPN", "WireGuard"] {
            try fm.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        for d in s.devices {
            for p in DemoData.profiles(d.name, server: s.name) {
                let ext = (p.file as NSString).pathExtension
                let sub = ext == "conf" ? "WireGuard" : "OpenVPN"
                let url = folder.appendingPathComponent("\(sub)/\(p.file)")
                try p.text.write(to: url, atomically: true, encoding: .utf8)
                if ext == "conf", let png = qrPNG(p.text) {
                    try png.write(to: folder.appendingPathComponent("WireGuard/\(d.name)-wireguard-qr.png"))
                }
            }
        }
    }
    try known.write(to: cfg.appendingPathComponent("known_hosts"), atomically: true, encoding: .utf8)
    let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let cli = bin.appendingPathComponent("vpn-sync")
    try? fm.removeItem(at: cli)
    try fm.copyItem(at: me, to: cli)
    say("demo home ready: \(home.path)")
}

func newKey(_ s: String) throws {
    let fm = FileManager.default
    let cfg = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VPNSYNC_HOME"] ?? NSTemporaryDirectory()).appendingPathComponent(".config/vpn-sync")
    let conf = cfg.appendingPathComponent("\(s).conf"), key = cfg.appendingPathComponent("keys/\(s).pem")
    var lines = try String(contentsOf: conf, encoding: .utf8).components(separatedBy: "\n")
    guard let i = lines.firstIndex(where: { $0.hasPrefix("SSH_KEY=") }) else { throw CocoaError(.fileReadCorruptFile) }
    let old = lines[i].dropFirst("SSH_KEY=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    try fm.createDirectory(at: key.deletingLastPathComponent(), withIntermediateDirectories: true)
    let made = key.appendingPathExtension("new")
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
    p.arguments = ["-q", "-t", "ed25519", "-N", "", "-C", "vpnsync-\(s)", "-f", made.path]
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    let kept = try Data(contentsOf: URL(fileURLWithPath: old))
    try kept.write(to: key.appendingPathExtension("old"))
    try? fm.removeItem(at: key)
    try fm.moveItem(at: made, to: key)
    try? fm.removeItem(at: made.appendingPathExtension("pub"))
    lines[i] = "SSH_KEY=\(key.path)"
    try lines.joined(separator: "\n").write(to: conf, atomically: true, encoding: .utf8)
    say("made a new Ed25519 key for \(s); it logs in, and this computer uses it from now on")
}

/// VPNSYNC_DEMO_DOWN=1: the first server runs but doesn't answer (for screenshots)
let demoDown = ProcessInfo.processInfo.environment["VPNSYNC_DEMO_DOWN"] != nil

func server(after i: Int) -> String? { args.count > i ? args[i] : nil }
/// Where it's remembered that a server's security updates were installed (update NAME security), so that none wait after.
func securedMark(_ s: String) -> String { (ProcessInfo.processInfo.environment["VPNSYNC_HOME"] ?? NSTemporaryDirectory()) + "/.config/vpn-sync/demo-secured-" + s }
/// A snapshot with Pocket ID in it, once it was installed here: the live view then lists it as a server's would.
func withPocketID(_ lines: [String], _ server: String) -> [String] {
    guard FileManager.default.fileExists(atPath: securedMark("pocketid-" + server)) else { return lines }
    var out = lines
    if let i = out.firstIndex(where: { $0.hasPrefix("PORT\tssh\t") }) { out.insert("PORT\tpocketid\ttcp\t8449", at: i) }
    if let i = out.firstIndex(where: { $0.hasPrefix("SNAPSHOT\t") }) { out.insert(contentsOf: ["ADDON\tpocketid\tservice\tPocket ID", "SERVICE\tpocketid\tactive\t0"], at: i + 1) }
    return out
}

switch args.first ?? "" {
case "setup":
    do { try setup(server(after: 1) ?? "demo-home") } catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1) }
case "watch":
    guard let s = server(after: 1), DemoData.server(s) != nil else { exit(1) }
    if demoDown, s == DemoData.servers[0].name { exit(1) }
    var interval: UInt32 = 3
    if let i = args.firstIndex(of: "--interval"), args.count > i + 1, let n = UInt32(args[i + 1]) { interval = max(1, n) }
    say("WATCHING\t\(s)\t\(interval)")
    var n = 0
    while true {
        let secured = FileManager.default.fileExists(atPath: securedMark(s))
        for line in withPocketID(DemoData.snapshot(s, full: n % 10 == 0), s) { say(secured && line.hasPrefix("UPKEEP\t0\t2\t") ? line.replacingOccurrences(of: "UPKEEP\t0\t2\t", with: "UPKEEP\t0\t0\t") : line) }
        n += 1
        sleep(interval)
    }
case "status":
    guard let s = server(after: 1) else { exit(1) }
    for line in withPocketID(DemoData.snapshot(s), s) { say(line) }
case "usage", "limits":
    guard let s = server(after: 1) else { exit(1) }
    for line in DemoData.usage(s) { say(line) }
case "trends":
    guard let s = server(after: 1) else { exit(1) }
    for line in DemoData.history(s, only: args.dropFirst(2).filter { !$0.hasPrefix("-") }) { say(line) }
case "report":
    guard let s = server(after: 1) else { exit(1) }
    for line in DemoData.report(s) { say(line) }
case "version":
    // (made up, and no network: the demo says a newer VPN Sync is out)
    if args.contains("--latest") {
        let page = "https://github.com/HenryCooper86/vpn-sync/releases/tag/v1.99.0"
        if args.contains("--json") { say("{\"version\": \"\(ServerTools.version)\", \"latest\": \"1.99.0\", \"newer\": true, \"url\": \"\(page)\", \"error\": null}") }
        else { say("vpn-sync \(ServerTools.version)"); say("  1.99.0 is out (this is \(ServerTools.version)): \(page)") }
    } else { say(args.contains("--json") ? "{\"version\": \"\(ServerTools.version)\"}" : "vpn-sync \(ServerTools.version)") }
case "update":
    // (security: installed, and remembered, so the next look says none wait)
    let secured = securedMark(args.count > 1 ? args[1] : "")
    if args.count > 2 && args[2] == "security" {
        FileManager.default.createFile(atPath: secured, contents: nil)
        say("  server: fetching the package lists"); say("SECURED\t2\t0"); say("REBOOT\t0"); say("  2 security updates installed on \(args[1])")
    } else {
        let done = FileManager.default.fileExists(atPath: secured)
        for line in DemoData.upkeep() { say(done && line.hasPrefix("SECURITY\t") ? "SECURITY\t0" : line) }
    }
case "reality":
    // the site is kept in the demo home as the command keeps it on the server
    let siteMark = (ProcessInfo.processInfo.environment["VPNSYNC_HOME"] ?? NSTemporaryDirectory()) + "/.config/vpn-sync/demo-site-" + (args.count > 1 ? args[1] : "")
    let site = (try? String(contentsOfFile: siteMark, encoding: .utf8)) ?? "www.microsoft.com"
    switch args.count > 2 ? args[2] : "" {
    case "status": say("REALITY\ton\t8443\t\(site)")
    case "sites":
        // (made up: a few sites, the fastest first, one that isn't good, and the one now among them)
        let list = [("www.asus.com", "ok", "38", "-"), ("www.microsoft.com", "ok", "52", "-"), ("addons.mozilla.org", "ok", "71", "-"),
                    ("www.oracle.com", "no", "64", "h2"), ("www.lovelive-anime.jp", "no", "-", "noanswer")]
        if args.contains("--json") {
            let rows = list.map { "    {\"host\": \"\($0.0)\", \"ok\": \($0.1 == "ok"), \"ms\": \($0.2 == "-" ? "null" : $0.2), \"why\": \($0.3 == "-" ? "null" : "\"\($0.3)\""), \"current\": \($0.0 == site)}" }
            say("{\n  \"name\": \"\(args[1])\",\n  \"current\": \"\(site)\",\n  \"sites\": [\n" + rows.joined(separator: ",\n") + "\n  ]\n}")
        } else {
            say("CURRENT\t\(site)")
            for l in list { say("SITE\t\(l.0)\t\(l.1)\t\(l.2)\t\(l.3)") }
        }
    case "site" where args.count > 3:
        try? args[3].write(toFile: siteMark, atomically: true, encoding: .utf8)
        // (addons.mozilla.org is changed, but the answer is lost: the app has to ask where it stands)
        if args[3] == "addons.mozilla.org" { say("vpn-sync: lost the connection to \(args[1]); see: vpn-sync reality \(args[1]) status"); exit(1) }
        say("SITE=\(args[3])")
    default: say("")
    }
case "ssh-port":
    say("SSHPORT\toff")
case "ddns":
    // on or off, kept in the demo home as the command keeps it on the server
    guard let s = server(after: 1), args.count > 2 else { exit(1) }
    let mark = (ProcessInfo.processInfo.environment["VPNSYNC_HOME"] ?? NSTemporaryDirectory()) + "/.config/vpn-sync/demo-ddns-" + s
    let ip = DemoData.servers.first { $0.name == s }?.ip ?? "203.0.113.10"
    switch args[2] {
    case "duckdns", "cloudflare", "own":
        guard args.count > 3 else { exit(1) }
        let n = args[2] == "duckdns" && !args[3].hasSuffix(".duckdns.org") ? args[3] + ".duckdns.org" : args[3]
        try? "\(args[2])\t\(n)".write(toFile: mark, atomically: true, encoding: .utf8)
    case "off": try? FileManager.default.removeItem(atPath: mark)
    default: break
    }
    if let f = try? String(contentsOfFile: mark, encoding: .utf8), case let p = f.components(separatedBy: "\t"), p.count == 2 {
        say("DDNS\ton\t\(p[0])\t\(p[1])\t\(ip)\t\(ip)\t\(Int(Date().timeIntervalSince1970))\t-")
    } else { say("DDNS\toff") }
case "ipv6":
    // on or off, kept in the demo home as the command keeps it on the server
    guard let s = server(after: 1), args.count > 2 else { exit(1) }
    let mark = (ProcessInfo.processInfo.environment["VPNSYNC_HOME"] ?? NSTemporaryDirectory()) + "/.config/vpn-sync/demo-ipv6-" + s
    switch args[2] {
    case "on": FileManager.default.createFile(atPath: mark, contents: nil)
    case "off": try? FileManager.default.removeItem(atPath: mark)
    default: break
    }
    if FileManager.default.fileExists(atPath: mark) {
        say("  IPv6 is on: 2001:db8::10"); say("IPV6\ton\t2001:db8::10\t2001:db8::10\t-")
    } else { say("IPV6\toff\t-\t2001:db8::10\t-") }
case "networks":
    for line in DemoData.networks() { say(line) }
case "sub" where args.count > 3 && args[2] == "invite":
    say(DemoData.setupLink(args[3], server: args[1]))
case "sub":
    guard let s = server(after: 1), args.count > 2 else { exit(1) }
    if args[2] == "sites" {
        // which sites use the VPN on a device: remembered, as the server would
        let kept = securedMark("sites-" + s + "-" + (args.count > 3 ? args[3] : ""))
        if args.count > 4 { try? args.dropFirst(4).joined(separator: " ").write(toFile: kept, atomically: true, encoding: .utf8); Thread.sleep(forTimeInterval: 0.6) }
        for line in DemoData.sites((try? String(contentsOfFile: kept, encoding: .utf8)) ?? "") { say(line) }
        break
    }
    // (turned off or on again: remembered, as the server would)
    let off = securedMark("sub-off-" + s)
    if args[2] == "off" { FileManager.default.createFile(atPath: off, contents: nil) }
    else if args[2] == "on" { try? FileManager.default.removeItem(atPath: off) }
    if FileManager.default.fileExists(atPath: off), args[2] == "status" { say("SUB\toff"); break }
    for line in DemoData.subscription(args[2], args.count > 3 ? args[3] : "", server: s) { say(line) }
case "alerts":
    // (on, watching Oregon, and sending a heartbeat from when one was set; the other commands only answer)
    let beating = securedMark("heartbeat-" + (args.count > 1 ? args[1] : ""))
    if args.count > 2 && args[2] == "status" {
        say("NOTIFY\ton\tntfy\t\(args[1])\t0\t-"); say("WATCH\tOregon\tup\t0\t172.31.0.26\t22")
        if FileManager.default.fileExists(atPath: beating) { say("HEARTBEAT\thc-ping.com\t0\t-") }
    } else if args.count > 2 && args[2] == "heartbeat" && args.count == 3 {
        FileManager.default.createFile(atPath: beating, contents: nil); say("heartbeat to hc-ping.com every 5 minutes")
    } else if args.count > 2 && args[2] == "heartbeat" {
        try? FileManager.default.removeItem(atPath: beating); say("heartbeat is off")
    } else { say("alerts are off") }
case "addon":
    // a catalog with one VPN and one service installed (for screenshots)
    if args.count > 2 && args[2] == "catalog" {
        for l in ["CATALOG\tadguard\tservice\t1\t\tAdGuard Home\tBlocks ads, trackers and malware for every device on the VPN, with no profile changes. Its panel opens only through the VPN.",
                  "CATALOG\tamneziawg\tvpn\t0\tudp 51821\tAmneziaWG\tWireGuard that's harder to recognise and block. A profile and QR code per device for the AmneziaWG app. Ubuntu only; needs 900 MB of memory.",
                  "CATALOG\tauto-updates\tservice\t0\t\tSecurity updates\tInstalls security updates every day on its own. The server isn't rebooted.",
                  "CATALOG\tbbr\tservice\t0\t\tTCP BBR\tA faster TCP congestion control for long, lossy links.",
                  "CATALOG\tfail2ban\tservice\t0\t\tfail2ban\tBans addresses that keep failing SSH logins for 10 minutes.",
                  "CATALOG\thysteria2\tvpn\t1\tudp 8444\tHysteria2\tQUIC with obfuscation, fast on long or lossy connections.",
                  "CATALOG\tnetdata\tservice\t0\t\tNetdata\tDetailed live charts of CPU, memory, disk, network and services.",
                  "CATALOG\tpocketid\tservice\t\(FileManager.default.fileExists(atPath: securedMark("pocketid-" + args[1])) ? 1 : 0)\ttcp 8449\tPocket ID\tSign in to your own apps with a passkey instead of a password (OpenID Connect). Needs dynamic DNS, and TCP 80 for its certificate. Uses about 70 MB of memory.",
                  "CATALOG\tshadowsocks\tvpn\t0\ttcp 8388 udp 8388\tShadowsocks 2022\tLight and widely supported; the 2022 edition resists replay and probing.",
                  "CATALOG\tswap\tservice\t0\t\tSwap file\t1 GB of disk that stands in for memory, so a server with 512 MB or 1 GB gets through its own updates. Not needed with 2 GB or more.",
                  "CATALOG\ttuic\tvpn\t0\tudp 8445\tTUIC v5\tQUIC with BBR congestion control, low latency."] { say(l) }
    } else if args.count > 3 && args[2] == "info" && args[3] == "hysteria2" {
        say("PORTS=udp 8444")
    } else if args.count > 3 && args[2] == "count" {
        // each device's data on Hysteria2: off until it's turned on
        let counting = securedMark("count-" + args[1])
        switch args[3] {
        case "on": FileManager.default.createFile(atPath: counting, contents: nil); say("each device's data on the sing-box add-ons is counted"); say("COUNT=on")
        case "off": try? FileManager.default.removeItem(atPath: counting); say("the sing-box add-ons' data isn't counted"); say("COUNT=off")
        default:
            let on = FileManager.default.fileExists(atPath: counting)
            for l in ["COUNT\t\(on ? "on" : "off")", "COUNTER\t\(on ? "active\t19300000" : "none\t0")",
                      "COUNTED\thysteria2\t\(on ? "yes\t\(Int(Date().timeIntervalSince1970) - 86400)" : "no\t0")\t0\t0"] { say(l) }
        }
    } else if args.count > 3 && args[2] == "install" && args[3] == "pocketid" {
        // (kept, so the catalog then says it's there and its sign-in link can be shown)
        FileManager.default.createFile(atPath: securedMark("pocketid-" + args[1]), contents: nil); say("INSTALLED=pocketid")
    } else if args.count > 3 && args[2] == "uninstall" && args[3] == "pocketid" {
        try? FileManager.default.removeItem(atPath: securedMark("pocketid-" + args[1]))
    } else if args.count > 3 && args[2] == "domain" && args[3] == "pocketid" {
        say("NAME=\(DemoData.pocketIDName(args[1]))")
    } else if args.count > 3 && args[2] == "info" {
        for l in DemoData.serviceInfo(args[3] == "pocketid" ? "pocketid" : "adguard", server: args[1]) { say(l) }
    }
case "aws":
    if server(after: 1) == "allowance" {
        // about 1.3 TB of 2 TB used by the 29th, heading for ~1.9 TB
        let end = Calendar.current.date(byAdding: .month, value: 1, to: Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: Date()))!)!
        for l in ["ALLOWANCE_GB=2048", "IN=640000000000", "OUT=760000000000", "RATE=2100000000",
                  "MONTH_END=\(Int(end.timeIntervalSince1970))"] { say(l) }
    } else if server(after: 1) == "state", demoDown, let s = server(after: 2).flatMap(DemoData.server) {
        for l in ["STATE=running", "IP=\(s.ip)", "STATIC_IP=yes"] { say(l) }
    } else {
        // a key that was set here is remembered by its ID alone (no secret is kept), so Settings → Cloud has it as saved
        let kept = (ProcessInfo.processInfo.environment["VPNSYNC_HOME"] ?? NSTemporaryDirectory()) + "/.config/vpn-sync/demo-aws-key"
        switch server(after: 1) {
        case "set": if let id = readLine(), !id.isEmpty { try? id.write(toFile: kept, atomically: true, encoding: .utf8); say("saved") }
        case "remove": try? FileManager.default.removeItem(atPath: kept); say("removed")
        default: say("KEY=" + ((try? String(contentsOfFile: kept, encoding: .utf8)) ?? "none"))
        }
    }
case "cloud":
    // Settings → Cloud: a token set here is remembered as set (the token itself is read and dropped), and the Add
    // and Edit sheets list two made-up servers for it (documentation addresses)
    let home = (ProcessInfo.processInfo.environment["VPNSYNC_HOME"] ?? NSTemporaryDirectory()) + "/.config/vpn-sync/"
    let p = server(after: 3) ?? server(after: 2) ?? ""
    switch (server(after: 1), server(after: 2)) {
    case ("token", "set"): if let t = readLine(), !t.isEmpty { try? "saved".write(toFile: home + "demo-\(p)-token", atomically: true, encoding: .utf8); say("saved") } else { exit(1) }
    case ("token", "remove"): try? FileManager.default.removeItem(atPath: home + "demo-\(p)-token"); say("removed")
    case ("token", _):
        let aws = FileManager.default.fileExists(atPath: home + "demo-aws-key")
        say("TOKEN\tlightsail\t\(aws ? "saved" : "none")")
        for q in ["hetzner", "digitalocean", "vultr", "tencent", "alibaba", "huawei"] { say("TOKEN\t\(q)\t\(FileManager.default.fileExists(atPath: home + "demo-\(q)-token") ? "saved" : "none")") }
    case ("policy", _): say("An API token of the project or account the server is in, with read and write access (a demo).")
    case ("list", _):
        guard FileManager.default.fileExists(atPath: home + "demo-\(p)-token") else { say("vpn-sync: no token saved"); exit(1) }
        let ids = p == "vultr" ? ["1d9a7c3e-0000-4000-8000-000000000001", "1d9a7c3e-0000-4000-8000-000000000002"]
            : p == "tencent" ? ["ap-singapore:lhins-demo0001", "ap-singapore:lhins-demo0002"]
            : p == "alibaba" ? ["ap-southeast-1:" + String(repeating: "0a", count: 16), "ap-southeast-1:" + String(repeating: "0b", count: 16)]
            : p == "huawei" ? ["ap-southeast-3:1d9a7c3e-0000-4000-8000-000000000001", "ap-southeast-3:1d9a7c3e-0000-4000-8000-000000000002"] : ["1001", "1002"]
        say("SERVER\t\(ids[0])\tvpn-1\t198.51.100.21\trunning\tfsn1\t-"); say("SERVER\t\(ids[1])\tvpn-2\t198.51.100.22\tstopped\thel1\t-")
    case ("state", let srv?) where DemoData.server(srv) != nil:
        if let s = DemoData.server(srv) { for l in ["STATE=running", "IP=\(s.ip)", "STATIC_IP=yes"] { say(l) } }
    case ("allowance", let srv?) where DemoData.server(srv) != nil:
        let end = Calendar.current.date(byAdding: .month, value: 1, to: Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: Date()))!)!
        for l in ["ALLOWANCE_GB=2048", "IN=640000000000", "OUT=760000000000", "RATE=2100000000", "MONTH_END=\(Int(end.timeIntervalSince1970))"] { say(l) }
    case ("delete", let srv?) where DemoData.server(srv) != nil:
        // Servers → Delete at Lightsail…: what would go and what would stay, and then "gone" (the demo keeps its servers)
        if let s = DemoData.server(srv) {
            for l in ["PROVIDER=lightsail", "REMOTE_NAME=\(s.name)", "IP=\(s.ip)", "STATE=running", "STATIC_IP=vpnsync-\(s.name)", "SNAPSHOTS=1"] { say(l) }
            if args.contains("--dry-run") { say("nothing was deleted (--dry-run)") } else {
                say("DELETED=yes")
                if !args.contains("--snapshots") { say("SNAPSHOTS_LEFT=1") }
            }
        }
    default: say("vpn-sync: the demo servers are all on Lightsail"); exit(1)
    }
case "guard":
    // the overage guard: off until it's turned on, and remembered
    let guarding = securedMark("guard-" + (args.count > 1 ? args[1] : ""))
    if args.count > 2 && args[2] == "on" { FileManager.default.createFile(atPath: guarding, contents: nil) }
    if args.count > 2 && args[2] == "off" { try? FileManager.default.removeItem(atPath: guarding) }
    let on = FileManager.default.fileExists(atPath: guarding)
    if args.contains("--json") {
        say(on ? "{\"name\": \"\(args[1])\", \"on\": true, \"allowance_bytes\": 2199023255552, \"counts\": \"both\", \"used_bytes\": 1400000000000, \"month\": \"2026-12\", \"provider_read_at\": \(Int(Date().timeIntervalSince1970)), \"paused\": 0, \"kept\": [\"macbook-pro\"]}"
               : "{\"name\": \"\(args[1])\", \"on\": false, \"allowance_bytes\": null, \"counts\": null, \"used_bytes\": null, \"month\": null, \"provider_read_at\": null, \"paused\": 0, \"kept\": []}")
    } else { say("The overage guard is \(on ? "on" : "off") on \(args[1]).") }
case "audit":
    // Tools → Privacy & Protection… → Security: a server in good shape with one thing to look at
    guard let s = server(after: 1), DemoData.server(s) != nil else { exit(1) }
    if args.contains("--harden") { say("hardened \(s)") }
    for l in ["ok\tssh_password\tSSH password login is disabled (key-only)",
              "ok\tssh_root\tSSH root login is restricted (prohibit-password)",
              "ok\tfail2ban\tfail2ban active (214 SSH IPs banned total)",
              "ok\tauto_updates\tAutomatic security updates are enabled",
              "ok\tfile_perms\tVPN keys and secrets are readable by root only",
              "warn\tkey_age\tVPN keys are 412 days old — consider rotating keys on older devices",
              "ok\tports\tPublic TCP listening ports: 22 443 8443"] { say("AUDIT\t" + l) }
case "privacy":
    // the four switches: three are on until they're changed, and what is chosen is remembered
    guard let s = server(after: 1), DemoData.server(s) != nil else { exit(1) }
    let kept = securedMark("privacy-" + s)
    var p = ((try? String(contentsOfFile: kept, encoding: .utf8)) ?? "on same on quad9 off 1 on").split(separator: " ").map(String.init)
    if args.count > 3 {
        switch args[2] {
        case "apart": p[0] = args[3]; if args.count > 5 { p[1] = args[5] == "on" ? "same" : "all" }
        case "dns": p[2] = args[3] == "off" ? "off" : "on"; if args[3] != "off" { p[3] = args[3] }
        case "logs": p[4] = args[3] == "off" ? "off" : "on"; if args[3] != "off" { p[5] = args[3] }
        default: p[6] = args[3]
        }
        try? p.joined(separator: " ").write(toFile: kept, atomically: true, encoding: .utf8)
        Thread.sleep(forTimeInterval: 0.6)
    }
    for l in ["apart\t\(p[0])\t\(p[1])", "dns\t\(p[2])\t\(p[3])", "logs\t\(p[4])\t\(p[5])", "internals\t\(p[6])\t-"] { say("PRIVACY\t\(l)\t-") }
case "disguise":
    // AmneziaWG's stronger disguise: two devices use it, one of them without its new profile yet (VPNSYNC_DEMO_DISGUISE=old:
    // with version 2 until it's renewed; =lost: the same, and the renewal's answer is lost)
    guard let s = server(after: 1), DemoData.server(s) != nil else { exit(1) }
    let kept = securedMark("disguise-" + s)
    var on = ((try? String(contentsOfFile: kept, encoding: .utf8)) ?? DemoData.server(s)!.devices.prefix(2).map(\.name).joined(separator: " ")).split(separator: " ").map(String.init)
    if args.count > 3 {
        on.removeAll { args.dropFirst(3).contains($0) }
        if args[2] == "stronger" { on += args.dropFirst(3) }
        try? on.joined(separator: " ").write(toFile: kept, atomically: true, encoding: .utf8); Thread.sleep(forTimeInterval: 0.6)
    }
    let before = ProcessInfo.processInfo.environment["VPNSYNC_DEMO_DISGUISE"], renewed = securedMark("renewed-" + s)
    if args.count > 2, args[2] == "renew" {
        FileManager.default.createFile(atPath: renewed, contents: nil); Thread.sleep(forTimeInterval: 0.6)
        if before == "lost" { say("vpn-sync: lost the connection to \(s), so it isn't known whether that was done; when it answers: vpn-sync disguise \(s)"); exit(1) }
    }
    let new = FileManager.default.fileExists(atPath: renewed)
    DemoData.disguise(s, stronger: on, old: before != nil && !new, renewed: new).forEach { say($0) }
case "to-tv":
    say("\(args.count > 3 ? args[2] : "tv") is on the TV now: press Connect there")
case "two-servers":
    // two servers in a row: the phone goes in through the first server and out of the second already
    guard let s = server(after: 1), DemoData.server(s) != nil else { exit(1) }
    let kept = securedMark("two-" + s)
    var ways = ((try? String(contentsOfFile: kept, encoding: .utf8)) ?? (s == DemoData.servers[0].name ? "alex-iphone \(DemoData.servers[1].name) " : "")).split(separator: "\n").map { $0.split(separator: " ").map(String.init) }.filter { $0.count >= 2 }
    if args.count > 3 {
        ways.removeAll { args.dropFirst(3).contains($0[0]) }
        if args[2] == "on", args.count > 4 { ways.append([args[3], args[4]]) }
        try? ways.map { $0.joined(separator: " ") }.joined(separator: "\n").write(toFile: kept, atomically: true, encoding: .utf8); Thread.sleep(forTimeInterval: 0.9)
    }
    DemoData.twoServers(ways, new: args.count > 3 ? args[3] : nil).forEach { say($0) }
case "at-home":
    // Reach Home: connected through a Raspberry Pi, with two things shared (VPNSYNC_DEMO_HOME=off: none yet, =waiting: set up, not connected)
    guard let s = server(after: 1), DemoData.server(s) != nil else { exit(1) }
    let kept = securedMark("home-" + s), begin = ProcessInfo.processInfo.environment["VPNSYNC_DEMO_HOME"] ?? "on"
    var p = ((try? String(contentsOfFile: kept, encoding: .utf8)) ?? "\(begin) on on off @Alex").split(separator: " ", maxSplits: 4).map(String.init)
    let names = ["nas", "printer", "camera"], at = ["192.168.1.20", "192.168.1.31", "192.168.1.40"]
    switch args.count > 2 ? args[2] : "status" {
    case "setup", "code":
        p[0] = args.contains("mac") ? "mac" : "waiting"
        if p[0] == "mac" { break }
        say(args.contains("linux") || args[2] == "code" ? "echo H4sIAAAAAAACA0tMTErmSklNy0nMS1XIL0rMTU0BALQd3BcSAAAA | base64 -d | gunzip | sudo bash" : "[Interface]\nPrivateKey = ZGVtbw==\nAddress = 10.80.77.2/32")
    case "share": if let i = at.firstIndex(of: args[3]) ?? names.firstIndex(of: args[3]) { p[i + 1] = args[4] }
    case "who": p[4] = args.dropFirst(3).joined(separator: "|"); if p[4] == "none" { p[4] = "-" }
    case "off": p = ["off", "off", "off", "off", "-"]
    default: break
    }
    if args.count > 2, args[2] != "status" { try? p.joined(separator: " ").write(toFile: kept, atomically: true, encoding: .utf8); Thread.sleep(forTimeInterval: 0.6) }
    if p[0] == "off" { say("HOME\toff\t-\t-\t-\t0\t-"); break }
    if p[0] == "mac" { say("HOME\twaiting\tmac\t-\t192.168.1.0/24\t0\t-"); break }
    if p[0] == "waiting" { say("HOME\twaiting\tlinux\t-\t-\t0\t-"); break }
    say("HOME\ton\tlinux\traspberry-pi\t192.168.1.0/24\t\(Int(Date().timeIntervalSince1970) - 20)\t-")
    for w in p[4].split(separator: "|") where w != "-" { say("HOMEWHO\t\(w)") }
    for (i, l) in ["files\tnas\tfamily-files", "printer\tprinter\t-", "camera\tcamera\tfront-door"].enumerated() { say("HOMEDEV\t\(at[i])\t\(l)\t10.80.77.\(10 + i)\t\(p[i + 1])") }
case "guest-cleanup":
    // on after 7 days until it's changed, and remembered (VPNSYNC_DEMO_CLEANUP=refused: a change fails; =unread: it can't be read)
    let kept = securedMark("cleanup-" + (server(after: 1) ?? "")), how = ProcessInfo.processInfo.environment["VPNSYNC_DEMO_CLEANUP"]
    if let d = server(after: 2), d != "status" {
        if how == "refused" { say("vpn-sync: couldn't save that on \(server(after: 1) ?? "")"); exit(1) }
        try? d.write(toFile: kept, atomically: true, encoding: .utf8)
        say(d == "off" ? "guest auto-cleanup off" : "guest auto-cleanup on: \(d) days after expiry")
    } else {
        if how == "unread" { say("vpn-sync: can't reach \(server(after: 1) ?? "")"); exit(1) }
        let d = (try? String(contentsOfFile: kept, encoding: .utf8)) ?? "7"
        say(d == "off" ? "off" : "on \(d)")
    }
case "backup":
    // what a backup holds, or a backup of a demo server: a small file where it was asked for (the app looks for it there)
    if server(after: 1) == "--show" {
        for l in ["Made today on this Mac", "OpenVPN on TCP 443, WireGuard on UDP 51820, Reality on TCP 8443", "7 devices, their limits and people"] { say(l) }
    } else if let s = server(after: 1), DemoData.server(s) != nil, let f = server(after: 2) {
        guard FileManager.default.createFile(atPath: f, contents: Data("a demo backup of \(s)\n".utf8)) else { say("! can't write \(f)"); exit(1) }
        say("backed up \(s)")
    }
case "restore":
    guard let s = server(after: 1), DemoData.server(s) != nil else { exit(1) }
    say("restored \(s)")
case "server":
    if server(after: 1) == "list" { for s in DemoData.servers { say("\(s.name)\t\(s.ip)") } }
    // Make a New Key…: the demo server's key becomes a new Ed25519 one, the one before kept beside it
    if server(after: 1) == "newkey", let s = server(after: 2), DemoData.server(s) != nil {
        do { try newKey(s) } catch { say("vpn-sync: couldn't make a new key, so nothing was changed"); exit(1) }
    }
    // (a new server's key, for the Add Server sheet's second step)
    if server(after: 1) == "hostkey" {
        say("HOSTKEY=ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoDemoDemoDemoDemoDemoDemoDemoDemoDemo")
        say("FINGERPRINT=SHA256:DemoDemoDemoDemoDemoDemoDemoDemoDemoDemoDem")
    }
    if server(after: 1) == "probe", server(after: 2).flatMap(DemoData.server) != nil {
        for l in ["SUDO=ok", "OS=Ubuntu 24.04 LTS", "PKG=apt", "OPENVPN=tcp 443", "WIREGUARD=udp 51820",
                  "TOOLS=installed"] { say(l) }
    }
default:
    // a sync or check: report the server as up to date
    let names = args.filter { a in DemoData.server(a) != nil }
    for s in names.isEmpty ? DemoData.servers.map(\.name) : names {
        guard let d = DemoData.server(s) else { continue }
        say("== \(s)")
        if demoDown, s == DemoData.servers[0].name {
            say("  trying \(d.ip)    no answer")
            say("! could not reach \(s)")
            exit(1)
        }
        say("  trying \(d.ip)    ok")
        say("  server: up to date: all configs use \(d.ip)")
        // VPNSYNC_DEMO_CHANGES=1: Check finds profiles the Desktop doesn't have yet (for screenshots)
        if args.contains("--check") {
            if ProcessInfo.processInfo.environment["VPNSYNC_DEMO_CHANGES"] != nil, let a = d.devices.first, let b = d.devices.last {
                say("  current IP: \(d.ip)")
                say("  would add: kitchen-ipad")
                say("  would update: \(a.name) (WireGuard), \(b.name) (OpenVPN)")
            } else {
                say("  up to date: the profiles in \(s)-\(d.ip) match the server")
            }
            continue
        }
        // --add / --remove: the profiles in the Desktop folder come and go, as with the real thing
        let home = ProcessInfo.processInfo.environment["VPNSYNC_HOME"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = home.appendingPathComponent("Desktop/\(s)-\(d.ip)")
        for (flag, adding) in [("--add", true), ("--remove", false)] {
            guard let at = args.firstIndex(of: flag), at + 1 < args.count else { continue }
            for n in args[at + 1].split(separator: ",").map(String.init) {
                if adding {
                    for p in DemoData.profiles(n, server: s) {
                        let wg = p.file.hasSuffix(".conf")
                        try? p.text.write(to: folder.appendingPathComponent("\(wg ? "WireGuard" : "OpenVPN")/\(p.file)"), atomically: true, encoding: .utf8)
                        if wg, let png = qrPNG(p.text) { try? png.write(to: folder.appendingPathComponent("WireGuard/\(n)-wireguard-qr.png")) }
                    }
                } else {
                    for f in ["OpenVPN/\(n).ovpn", "WireGuard/\(n).conf", "WireGuard/\(n)-wireguard-qr.png"] {
                        try? FileManager.default.removeItem(at: folder.appendingPathComponent(f))
                    }
                }
                say("  \(adding ? "added" : "removed") device: \(n)")
            }
        }
        say("  profiles: \(d.devices.count) OpenVPN, \(d.devices.count) WireGuard")
        // like vpn-sync: the time of the last sync is this file's ("Synced … ago"); only a sync's
        // ("vpn-sync Tokyo", "vpn-sync --apps Tokyo"), not "service Tokyo …"
        guard let w = args.first, w.hasPrefix("-") || DemoData.server(w) != nil else { continue }
        try? d.ip.write(to: home.appendingPathComponent(".config/vpn-sync/\(s).last-ip"), atomically: true, encoding: .utf8)
    }
}
