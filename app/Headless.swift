// What the command line borrows from the app: the things that are Swift here. vpn-sync reach sends the same
// handshakes to each VPN port as the app does by itself (shared/Probe.swift), and vpn-sync iphone makes the same
// export (shared/ServerBundle.swift). vpn-sync runs this program with --probe or --export: no window opens, and
// the answer is lines on stdout for it to read. With --airdrop FILE the one window is AirDrop's own, as the app's
// AirDrop… button opens it. --running and --quit are about the app itself, when it is running next to this.
import AppKit

enum Headless {
    /// Runs what the arguments ask for and exits; returns when they ask for nothing of this.
    static func runIfAsked() {
        let a = Array(CommandLine.arguments.dropFirst())
        guard let mode = a.first, ["--probe", "--export", "--airdrop", "--running", "--quit"].contains(mode) else { return }
        let rest = Array(a.dropFirst())
        if mode == "--running" || mode == "--quit" { exit(others(quit: mode == "--quit")) }
        if mode == "--airdrop" { MainActor.assumeIsolated { airdrop(rest) } }
        Task.detached {
            let code = mode == "--probe" ? await probe(rest) : await export(rest)
            exit(code)
        }
        dispatchMain()
    }

    private static func say(_ fields: String...) { print(fields.joined(separator: "\t")) }

    /// --running: RUNNING when the app itself is (another of this program, with windows), else NONE. --quit: it is asked to quit as its
    /// Quit button asks: QUIT when it has, ASKED when it is still there after a while (it may be asking something), NONE when it wasn't running.
    private static func others(quit: Bool) -> Int32 {
        guard let id = Bundle.main.bundleIdentifier else { return fail("this program isn't in its app") }
        let me = ProcessInfo.processInfo.processIdentifier
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != me }
        guard !apps.isEmpty else { say("NONE"); return 0 }
        guard quit else { say("RUNNING"); return 0 }
        for a in apps { a.terminate() }
        // (that it has ended is told on the run loop)
        for _ in 0..<80 where !apps.allSatisfy(\.isTerminated) { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        say(apps.allSatisfy(\.isTerminated) ? "QUIT" : "ASKED")
        return 0
    }

    /// --airdrop FILE: AirDrop's window for the file; SENT when it went, CANCELLED when the window was closed without sending.
    @MainActor private static func airdrop(_ a: [String]) -> Never {
        guard let path = a.first, FileManager.default.fileExists(atPath: path) else { exit(fail("usage: --airdrop FILE")) }
        let app = NSApplication.shared
        let waiting = Sent()
        guard Outside.airdrop([URL(fileURLWithPath: path)], delegate: waiting) else { exit(fail("AirDrop isn't there on this Mac")) }
        if Outside.recorded { say("SENT"); exit(0) }
        app.setActivationPolicy(.accessory); app.activate(ignoringOtherApps: true)
        withExtendedLifetime(waiting) { app.run() }
        exit(0)
    }
    private final class Sent: NSObject, NSSharingServiceDelegate {
        func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { print("SENT"); exit(0) }
        func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
            if (error as NSError).code == NSUserCancelledError { print("CANCELLED"); exit(0) }
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1)
        }
    }
    private static func fail(_ why: String) -> Int32 { FileHandle.standardError.write(Data((why + "\n").utf8)); return 1 }

    /// --probe HOST FILE [--no-ssh]: FILE is what vpn-sync probe-info wrote (the keys, and a PORT line for each port).
    /// NETWORK <name>, then PROBE <vpn> <proto> <port> ok <ms> | none | refused | failed <why>.
    private static func probe(_ a: [String]) async -> Int32 {
        guard a.count >= 2, let text = try? String(contentsOfFile: a[1], encoding: .utf8) else { return fail("usage: --probe HOST FILE [--no-ssh]") }
        var ports: [ServerPort] = text.split(separator: "\n").compactMap { l in
            let x = l.split(separator: "\t")
            guard x.count == 4, x[0] == "PORT", let n = Int(x[3]) else { return nil }
            return ServerPort(vpn: String(x[1]), proto: String(x[2]), port: n)
        }
        ports.removeAll { $0.vpn == "ssh2" }
        if a.contains("--no-ssh") { ports.removeAll { $0.vpn == "ssh" } }
        guard !ports.isEmpty else { return fail("no ports to check") }
        let r = await Prober.run(host: a[0], ports: ports, keys: ProbeKeys(text: text))
        say("NETWORK", r.network)
        for p in r.probes {
            let port = String(p.port)
            switch p.result {
            case .answered(let ms): say("PROBE", p.vpn, p.proto, port, "ok", String(ms))
            case .noAnswer: say("PROBE", p.vpn, p.proto, port, "none")
            case .refused: say("PROBE", p.vpn, p.proto, port, "refused")
            case .failed(let why): say("PROBE", p.vpn, p.proto, port, "failed", why.replacingOccurrences(of: "\t", with: " "))
            }
        }
        return 0
    }

    /// --export FILE [--key] [--token PROVIDER]... SERVER...: the servers (and the jump servers they need), sealed for
    /// the iPhone app, with the Lightsail key and the tokens of the providers named (Hetzner, DigitalOcean, Vultr).
    /// PASSPHRASE <the passphrase the iPhone asks for>.
    private static func export(_ a: [String]) async -> Int32 {
        var rest = Array(a.dropFirst()), names: [String] = [], providers: [CloudProvider] = []
        while !rest.isEmpty {
            let w = rest.removeFirst()
            if w == "--key" { continue }
            if w == "--token" {
                guard let p = rest.first.flatMap(CloudProvider.init(rawValue:)), p != .lightsail else { return fail("--token: hetzner, digitalocean or vultr") }
                rest.removeFirst(); providers.append(p); continue
            }
            names.append(w)
        }
        guard let to = a.first, !names.isEmpty else { return fail("usage: --export FILE [--key] [--token PROVIDER]... SERVER...") }
        for s in names { if let j = configValue("JUMP", server: s), !j.isEmpty, !names.contains(j) { names.append(j) } }
        var aws: AWSKey?
        if a.contains("--key") {
            aws = await PhoneSettings.lightsailKey()
            guard aws != nil else { return fail("the Lightsail key couldn't be read from this Mac's Keychain") }
        }
        var tokens: [String: String] = [:]
        for p in providers {
            guard let t = await PhoneSettings.cloudToken(p) else { return fail("the \(p.label) token couldn't be read from this Mac's Keychain") }
            tokens[p.rawValue] = t
        }
        do {
            let list = try names.map { s -> ExportedServer in
                do { return try exportedServer(s) } catch { throw ExportError(errorDescription: "\(s): \(error.localizedDescription)") }
            }
            let phrase = ServerBundle.makePassphrase()
            let data = try ServerBundle.seal(list, aws: aws, tokens: tokens.isEmpty ? nil : tokens, passphrase: phrase)
            let url = URL(fileURLWithPath: to)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            say("PASSPHRASE", phrase)
            return 0
        } catch { return fail(error.localizedDescription) }
    }
}
