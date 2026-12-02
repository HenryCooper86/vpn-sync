// The app's state: imported servers (settings in Application Support, private keys in the
// Keychain), one SSH connection per server (reused; through the jump server when needed),
// a live view per server, the Face ID lock and a few settings.
import SwiftUI
import CryptoKit
import LocalAuthentication
import Network

struct ServerConfig: Codable, Identifiable, Hashable {
    var name: String
    var host: String
    var user: String
    var port: Int
    var jump: String?
    var privateIP: String?
    var lastIP: String?
    var hostKey: String
    var region: String? = nil      // Lightsail, for Start/Stop Server
    var instance: String? = nil
    var altPort: Int? = nil        // SSH's second port (vpn-ssh-port)
    var id: String { name }
    /// Shown under the name: the address the phone connects to.
    var address: String { lastIP ?? host }
}

enum StoreError: LocalizedError {
    case unknownServer(String), noKey(String), failed(String)
    var errorDescription: String? {
        switch self {
        case .unknownServer(let s): return String(localized: "No server named \(s).")
        case .noKey(let s): return String(localized: "The key for \(s) is missing; import the servers again.")
        case .failed(let m): return m
        }
    }
}

/// A name as one word of a remote command, whatever is in it.
func shellQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

extension CommandResult {
    /// The tool isn't on the server, or is older than this command of it and answered with its own usage.
    func tooOld(_ tool: String, _ command: String) -> Bool {
        let all = stderr + "\n" + text
        if code == 127 || all.contains("command not found") || all.contains("/usr/local/sbin/\(tool): No such file") { return true }
        return code == 64 && all.contains(tool + " ") && !all.contains("\(tool) \(command)")
    }
    /// What a tool said when it failed, without its own name in front.
    func reason(_ tool: String) -> String {
        let t = (stderr.isEmpty ? text : stderr).split(separator: "\n").suffix(2).joined(separator: " ")
        return code < 0 ? SSHError.closed.localizedDescription
            : t.isEmpty ? String(localized: "The server said no (exit \(code)).") : t.replacingOccurrences(of: "\(tool): ", with: "")
    }
}

func toolsTooOld(_ server: String) -> String { String(localized: "\(server)'s tools are too old for this. Run Set Up for it on the Mac.") }

@MainActor
final class Store: ObservableObject {
    @Published var servers: [ServerConfig] = []
    @Published private(set) var live: [String: ServerLive] = [:]
    @Published var locked = false
    /// Ask for Face ID by itself at launch and after the background, not after its own Cancel.
    private var promptOnActive = true
    @Published var lockEnabled = UserDefaults.standard.object(forKey: "lockEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(lockEnabled, forKey: "lockEnabled") }
    }
    /// Early warning at this percentage of a limit (0 = off); shared code reads it as usageWarnAt.
    @Published var warnAt = usageWarnAt { didSet { UserDefaults.standard.set(warnAt, forKey: "usageWarnAt") } }
    /// A .vpnsync file waiting for its passphrase.
    @Published var pendingImport: Data?
    /// A one-line message at the bottom of the screen ("tv is paused.").
    @Published var toast: String?
    /// Lightsail instance state per server (when the export included a Lightsail key).
    @Published var instances: [String: LightsailInstance] = [:]
    /// The Lightsail plan's data allowance per server, and why it couldn't be read.
    @Published var allowances: [String: DataAllowance] = [:]
    @Published var allowanceErrors: [String: String] = [:]

    private var connections: [String: SSHConnection] = [:]
    private var connecting: [String: Task<SSHConnection, Error>] = [:]
    /// The network each connection was opened on.
    private var openedOn: [String: String] = [:]
    /// The app's store; nil while only a shortcut is running.
    static weak var current: Store?
    /// For one shortcut: no live views, and nothing is saved (the app's own store may be there too).
    let light: Bool

    /// Made-up servers and devices instead of SSH (launch argument -demo YES; for screenshots).
    let demo = UserDefaults.standard.bool(forKey: "demo")

    init(light: Bool = false) {
        self.light = light
        if !light { Profiles.clear() }          // what a killed app left
        if demo {
            servers = DemoData.servers.map {
                ServerConfig(name: $0.name, host: $0.ip, user: "ubuntu", port: 22, jump: $0.jump,
                             privateIP: $0.jump == nil ? nil : "172.31.0.20", lastIP: $0.ip, hostKey: "")
            }
        } else {
            servers = Self.stored()
        }
        if !light {
            locked = lockEnabled && !servers.isEmpty && !demo
            for s in servers { live[s.name] = ServerLive(name: s.name, store: self) }
            Self.current = self
        }
        if !demo { watchNetwork() }
    }

    /// Closes everything a light store opened.
    /// Ended (a shortcut's own store, when it's done or out of time): no connection is made any more.
    private(set) var ended = false
    func end() {
        ended = true
        for n in Set(connections.keys).union(connecting.keys) { disconnect(n) }
        pathMonitor.cancel(); vpnMonitor.cancel()
    }

    // MARK: this iPhone's network

    private let pathMonitor = NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])     // not a VPN's
    private var network: String?
    /// All interfaces, a VPN's too.
    private let vpnMonitor = NWPathMonitor()
    var vpnOn: Bool { vpnMonitor.currentPath.usesInterfaceType(.other) }

    /// What a blocking check found holds for one network: another Wi-Fi, or cellular, means checking again.
    private func watchNetwork() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let now = "\(path.status) \(path.availableInterfaces.first?.name ?? "") \(path.gateways.first.map { "\($0)" } ?? "")"
            Task { @MainActor in
                guard let self, self.network != now else { return }
                let known = self.network != nil
                self.network = now
                if known { for l in self.live.values { l.networkChanged() } }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "store.path"))
        vpnMonitor.start(queue: DispatchQueue(label: "store.vpn"))
    }

    /// This network, as what's remembered about it is kept by; the first answer takes a moment.
    func networkName() async -> String {
        for _ in 0..<20 where network == nil && !demo { try? await Task.sleep(nanoseconds: 25_000_000) }
        return network ?? ""
    }

    // MARK: persistence

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("servers.json")
    }

    /// The servers as they were saved last.
    static func stored() -> [ServerConfig] {
        guard let d = try? Data(contentsOf: fileURL), let s = try? JSONDecoder().decode([ServerConfig].self, from: d) else { return [] }
        return s
    }

    private func save() {
        guard !demo, !light else { return }
        if let d = try? JSONEncoder().encode(servers) {
            try? d.write(to: Self.fileURL, options: [.atomic, .completeFileProtection])
        }
    }

    func server(_ name: String) -> ServerConfig? { servers.first { $0.name == name } }

    /// What's kept about each server in UserDefaults.
    private static let perServer = ["profileHashes.", "ports.", "closedPorts.", "sshPort.", "here.", "devices.", "labels."]

    // MARK: import

    /// Takes over an exported file's servers, all or none; returns how many were added or updated.
    @discardableResult
    func importBundle(_ payload: ServerBundle.Payload) throws -> Int {
        for e in payload.servers { _ = try OpenSSHKey.ed25519(fromPEM: e.key) }     // refuse keys the phone can't use
        let before = payload.servers.map { ($0.name, Keychain.key(for: $0.name)) }
        do {
            for e in payload.servers { try Keychain.setKey(e.key, for: e.name) }
            if let k = payload.aws { try Keychain.setAWS(k) }
        } catch {
            for (n, k) in before {
                if let k { try? Keychain.setKey(k, for: n) } else { Keychain.deleteKey(for: n) }
            }
            throw error
        }
        for e in payload.servers {
            let cfg = ServerConfig(name: e.name, host: e.host, user: e.user, port: e.port, jump: e.jump,
                                   privateIP: e.privateIP, lastIP: e.lastIP, hostKey: e.hostKey,
                                   region: e.region, instance: e.instance,
                                   altPort: e.altPort ?? servers.first { $0.name == e.name && $0.hostKey == e.hostKey }?.altPort)
            disconnect(e.name)
            // the same server under an old name (renamed on the Mac): same host key and the same
            // Lightsail instance or address. It's replaced, not kept next to the new name.
            // (not one that's in the file itself: one machine may be there twice)
            for old in servers where old.name != e.name && old.hostKey == e.hostKey && !payload.servers.contains(where: { $0.name == old.name })
                && ((old.instance != nil && old.instance == e.instance) || old.host == e.host) {
                live[old.name]?.stop(); live[old.name] = nil
                disconnect(old.name)
                Keychain.deleteKey(for: old.name)
                for k in Self.perServer {
                    let d = UserDefaults.standard
                    if let v = d.object(forKey: k + old.name), d.object(forKey: k + e.name) == nil { d.set(v, forKey: k + e.name) }
                    d.removeObject(forKey: k + old.name)
                }
                let log = reachLog(old.name).file
                try? FileManager.default.moveItem(at: log, to: reachLog(e.name).file)
                try? FileManager.default.removeItem(at: log)
                instances[old.name] = nil; allowances[old.name] = nil; allowanceErrors[old.name] = nil
                servers.removeAll { $0.name == old.name }
            }
            if let i = servers.firstIndex(where: { $0.name == e.name }) { servers[i] = cfg } else { servers.append(cfg) }
        }
        servers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        save()
        for s in servers where live[s.name] == nil { live[s.name] = ServerLive(name: s.name, store: self) }
        for s in payload.servers { live[s.name]?.restart() }
        serversChanged()
        return payload.servers.count
    }

    func remove(_ name: String) {
        live[name]?.stop(); live[name] = nil
        disconnect(name)
        servers.removeAll { $0.name == name }
        Keychain.deleteKey(for: name)
        for k in Self.perServer { UserDefaults.standard.removeObject(forKey: k + name) }
        try? FileManager.default.removeItem(at: reachLog(name).file)
        instances[name] = nil; allowances[name] = nil; allowanceErrors[name] = nil
        if servers.isEmpty { removeLightsailKey() }
        save()
        serversChanged()
    }

    /// Forgets the Lightsail key, and what it told about the servers.
    func removeLightsailKey() {
        Keychain.deleteAWS()
        instances = [:]; allowances = [:]; allowanceErrors = [:]
    }

    // MARK: connections

    /// The open connection to a server: through its jump server first when it has one (like the
    /// Mac: such servers usually don't answer SSH from outside), then its last known IP, then its
    /// configured host; at each of them the normal SSH port, then the second one (the one that worked
    /// last on this network first). A host key that doesn't match the pinned one stops right there.
    func connection(_ name: String) async throws -> SSHConnection {
        guard !locked, !ended else { throw SSHError.closed }
        if let c = connections[name], c.isActive { return c }
        if let t = connecting[name] { return try await t.value }
        let t = Task { try await self.open(name) }
        connecting[name] = t
        defer { if connecting[name] == t { connecting[name] = nil } }
        let c = try await t.value
        guard connecting[name] == t else { c.close(); throw SSHError.closed }      // disconnected meanwhile
        connections[name] = c
        return c
    }

    /// Closes a server's connection, and gives up on one still being made.
    func disconnect(_ name: String) {
        connections[name]?.close(); connections[name] = nil
        connecting[name]?.cancel(); connecting[name] = nil
    }

    /// A jump server that (through others) jumps back: each would wait for the other's connection forever.
    private func jumpsInACircle(_ name: String) -> Bool {
        var seen: Set<String> = [name], next = server(name)?.jump
        while let j = next {
            if seen.contains(j) { return true }
            seen.insert(j); next = server(j)?.jump
        }
        return false
    }

    private func open(_ name: String) async throws -> SSHConnection {
        guard let s = server(name) else { throw StoreError.unknownServer(name) }
        guard let pem = Keychain.key(for: name) else { throw StoreError.noKey(name) }
        let key = try OpenSSHKey.ed25519(fromPEM: pem)
        var lastError: Error = SSHError.closed
        if let j = s.jump, j != name, let ip = s.privateIP, server(j) != nil, !jumpsInACircle(name) {
            for again in [false, true] {
                do {
                    let via = try await connection(j)
                    do {
                        return try await dial(s, [ip], PortMemory.ports(normal: s.port, alt: s.altPort, first: nil), key, through: via)
                    } catch {
                        // the jump server's own connection may be what died: then again over a new one
                        guard !again, PortMemory.silence(error), !Task.isCancelled, await isGone(via) else { throw error }
                        await lost(j, via)
                    }
                } catch SSHError.hostKeyMismatch {
                    throw SSHError.hostKeyMismatch
                } catch { lastError = error; break }
            }
        }
        let net = await networkName()
        var hosts: [String] = []
        for h in [s.lastIP, s.host].compactMap({ $0 }) where !hosts.contains(h) { hosts.append(h) }
        guard !hosts.isEmpty else { throw lastError }
        let c = try await dial(s, hosts, PortMemory.ports(normal: s.port, alt: s.altPort, first: PortMemory.port(name, net)), key, through: nil)
        openedOn[name] = net
        if s.altPort != nil { PortMemory.set(c.port, name, net) }
        return c
    }

    private func dial(_ s: ServerConfig, _ hosts: [String], _ ports: [Int], _ key: Curve25519.Signing.PrivateKey,
                      through jump: SSHConnection?) async throws -> SSHConnection {
        var lastError: Error = SSHError.closed
        hosts: for h in hosts {
            for p in ports {
                try Task.checkCancellation()
                let e = SSHEndpoint(host: h, port: p, user: s.user, key: key, hostKey: s.hostKey)
                do {
                    if let jump { return try await SSHConnection.connect(e, through: jump) }
                    return try await SSHConnection.connect(e)
                } catch SSHError.hostKeyMismatch {
                    throw SSHError.hostKeyMismatch
                } catch {
                    lastError = error
                    // it answered and said no: so would its other port
                    if !PortMemory.silence(error) { continue hosts }
                }
            }
        }
        throw lastError
    }

    private func isGone(_ c: SSHConnection) async -> Bool {
        guard c.isActive else { return true }
        return (try? await c.run("true", timeout: .seconds(5))) == nil
    }

    /// A connection went silent or was cut off. When that's what a network blocking its port looks like,
    /// the next one tries the other port first.
    func lost(_ name: String, _ c: SSHConnection) async {
        if let via = c.jump, let j = server(name)?.jump {
            if await isGone(via) { await lost(j, via) }
        } else if c.lookedBlocked, let s = server(name), let alt = s.altPort, openedOn[name] == network {
            PortMemory.set(c.port == alt ? s.port : alt, name, network ?? "")
        }
        c.close()
        if connections[name] === c { connections[name] = nil }
    }

    /// The port the open connection to a server uses.
    func portInUse(_ name: String) -> Int? { connections[name].flatMap { $0.isActive && $0.jump == nil ? $0.port : nil } }

    /// The server's second SSH port, as it or a check reported it; nil: it has none.
    func noteAltPort(_ name: String, _ port: Int?) {
        guard !light, let i = servers.firstIndex(where: { $0.name == name }), servers[i].altPort != port else { return }
        servers[i].altPort = port
        if port == nil { UserDefaults.standard.removeObject(forKey: PortMemory.key(name)) }
        save()
    }

    /// Runs one of the server tools (as root via sudo unless the login is root). A dropped
    /// connection is reopened once, but only while the command hasn't been sent: once it may have
    /// run (a timeout, a reboot), running it again would do it twice.
    /// `root: false` for what needs no rights (a speed test shouldn't time sudo).
    func run(_ name: String, _ command: String, stdin: Data? = nil, timeout: Int = 120, root: Bool = true) async throws -> CommandResult {
        if demo { return DemoAnswers.run(name, command) }
        let line = root ? sudo(name) + command : command
        let c = try await connection(name)
        do {
            return try await c.run(line, stdin: stdin, timeout: .seconds(Int64(timeout)))
        } catch let e as NotSent {
            guard !c.isActive else { throw e }       // refused, not dropped; the live view still uses it
            await lost(name, c)
            return try await connection(name).run(line, stdin: stdin, timeout: .seconds(Int64(timeout)))
        }
    }

    /// The server reported its current public IP: connect there next time.
    func noteIP(_ name: String, _ ip: String) {
        guard !light, let i = servers.firstIndex(where: { $0.name == name }), servers[i].lastIP != ip else { return }
        servers[i].lastIP = ip
        save()
    }

    // MARK: Lightsail (stop and start)

    var awsKey: AWSKey? { demo ? nil : Keychain.aws() }
    func canPower(_ name: String) -> Bool { server(name)?.region != nil && awsKey != nil }

    /// Asks Lightsail for the instance's state; a new public IP (after a stop and start without a
    /// static IP) becomes the address the phone connects to.
    @discardableResult
    func refreshInstance(_ name: String) async -> LightsailInstance? {
        guard let s = server(name), let region = s.region, let key = awsKey else { return nil }
        guard let i = try? await Lightsail.instance(s.instance ?? name, region: region, key: key) else { return nil }
        instances[name] = i
        if i.isRunning, let ip = i.ip, ip != s.lastIP, let idx = servers.firstIndex(where: { $0.name == name }) {
            servers[idx].lastIP = ip
            save()
            disconnect(name)
        }
        return i
    }

    /// Reads the plan's data allowance and how much of it is used.
    func refreshAllowance(_ name: String) async {
        if demo {
            allowances[name] = DataAllowance(allowanceGB: 2048, inBytes: 640_000_000_000, outBytes: 760_000_000_000,
                                             rate: 2_100_000_000, monthEnd: DataAllowance.month().end)
            return
        }
        guard let s = server(name), let region = s.region, let key = awsKey else {
            allowanceErrors[name] = String(localized: "This iPhone doesn't have the Lightsail key or \(name)'s Lightsail details.")
            return
        }
        allowanceErrors[name] = nil
        let instance = s.instance ?? name
        do {
            // never "Reading…" forever: give up after 40 seconds and say so
            let a = try await withThrowingTaskGroup(of: DataAllowance?.self) { g in
                g.addTask { try await Lightsail.allowance(instance, region: region, key: key) }
                g.addTask { try await Task.sleep(nanoseconds: 40_000_000_000); throw StoreError.failed(String(localized: "Lightsail didn't answer within 40 seconds.")) }
                let first = try await g.next()!
                g.cancelAll()
                return first
            }
            if let a { allowances[name] = a }
            else { allowanceErrors[name] = String(localized: "Lightsail didn't report a data allowance for the instance \(instance).") }
        } catch { allowanceErrors[name] = error.localizedDescription }
    }

    /// Stops or starts the server's Lightsail instance; starting waits until it's running, then
    /// reconnects the live view. Stopping closes the server's VPN ports in the Lightsail firewall
    /// (SSH stays open) and starting opens them again. Returns what happened in the firewall, as
    /// sentences; throws when the instance isn't running in the end.
    @discardableResult
    func power(_ name: String, start: Bool) async throws -> [String] {
        guard let s = server(name), let region = s.region, let key = awsKey else { return [] }
        let inst = s.instance ?? name
        var notes: [String] = []
        if start {
            try await Lightsail.start(inst, region: region, key: key)
            instances[name] = LightsailInstance(state: "pending", ip: nil, staticIP: instances[name]?.staticIP ?? false)
            notes = await reopenPorts(name, instance: inst, region: region, key: key)
            var running = false
            for _ in 0..<40 where !running {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                running = await refreshInstance(name)?.isRunning ?? false
            }
            guard running else {
                live[name]?.restart()
                let why = String(localized: "\(name) isn't running 3 minutes after the start. Look at it in the Lightsail console.")
                throw StoreError.failed(([why] + notes).joined(separator: " "))
            }
            try? await Task.sleep(nanoseconds: 20_000_000_000)    // the VPNs and SSH need a moment
            live[name]?.restart()
        } else {
            let plan = await portsToClose(name, instance: inst, region: region, key: key, notes: &notes)
            try await Lightsail.stop(inst, region: region, key: key)
            notes += await closePorts(plan, name, instance: inst, region: region, key: key)
            instances[name] = LightsailInstance(state: "stopping", ip: nil, staticIP: instances[name]?.staticIP ?? false)
            live[name]?.stop()
            disconnect(name)
            Task {
                for _ in 0..<24 {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if let i = await self.refreshInstance(name), i.state == "stopped" { break }
                }
            }
        }
        return notes
    }

    // MARK: Lightsail firewall

    private func closedKey(_ name: String) -> String { "closedPorts.\(name)" }
    /// The rules the last stop closed (on this phone), to open again on start.
    private func closedRules(_ name: String) -> [PortRule] {
        guard let d = UserDefaults.standard.data(forKey: closedKey(name)) else { return [] }
        return (try? JSONDecoder().decode([PortRule].self, from: d)) ?? []
    }
    private func saveClosed(_ rules: [PortRule], _ name: String) {
        if rules.isEmpty { UserDefaults.standard.removeObject(forKey: closedKey(name)) }
        else if let d = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(d, forKey: closedKey(name)) }
    }

    /// The server's VPN ports (not SSH's): live, else the last ones it reported to this phone.
    private func vpnPorts(_ name: String) -> [ServerPort] {
        let p = live[name]?.ports ?? []
        return (p.isEmpty ? ServerLive.cachedPorts(name) : p).filter { $0.vpn != "ssh" && $0.vpn != "ssh2" }
    }

    /// The firewall rules for exactly one VPN port each; rules wider than that are left alone.
    private func portsToClose(_ name: String, instance: String, region: String, key: AWSKey, notes: inout [String]) async -> [PortRule] {
        let ports = vpnPorts(name)
        guard !ports.isEmpty else { return [] }
        do {
            let rules = try await Lightsail.portRules(instance, region: region, key: key)
            var plan: [PortRule] = []
            for p in ports { if let r = rules.first(where: { $0.isExactly(p) }), !plan.contains(r) { plan.append(r) } }
            return plan
        } catch {
            notes.append(String(localized: "The Lightsail firewall is left as it is: \(error.localizedDescription)"))
            return []
        }
    }

    private func closePorts(_ plan: [PortRule], _ name: String, instance: String, region: String, key: AWSKey) async -> [String] {
        guard !plan.isEmpty else { return [] }
        // remembered first: a rule closed but not remembered would stay closed after a start
        let saved = closedRules(name)
        saveClosed(saved + plan.filter { !saved.contains($0) }, name)
        var closed: [String] = [], failed: [String] = []
        for r in plan {
            do { try await Lightsail.close(r, instance: instance, region: region, key: key); closed.append(r.label) }
            catch { failed.append(r.label) }
        }
        var notes: [String] = []
        if !closed.isEmpty { notes.append(String(localized: "Its VPN ports are closed in the Lightsail firewall until it starts again: \(closed.joined(separator: listSep)). SSH stays open.")) }
        if !failed.isEmpty { notes.append(String(localized: "Couldn't close \(failed.joined(separator: listSep)) in the Lightsail firewall. Check the key's policy (VPN Sync on the Mac: Settings → Lightsail).")) }
        return notes
    }

    /// Opens what the last stop closed; stopped elsewhere (the Mac, the Lightsail console), it
    /// opens the ports the server last reported instead.
    private func reopenPorts(_ name: String, instance: String, region: String, key: AWSKey) async -> [String] {
        let saved = closedRules(name)
        guard let rules = try? await Lightsail.portRules(instance, region: region, key: key) else {
            return saved.isEmpty ? [] : [String(localized: "Couldn't open \(saved.map(\.label).joined(separator: listSep)) in the Lightsail firewall. Open them on the instance's Networking tab, or check the key's policy (VPN Sync on the Mac: Settings → Lightsail).")]
        }
        let want = saved.isEmpty
            ? vpnPorts(name).filter { p in !rules.contains { $0.covers(p) } }.map { PortRule.opening($0, like: rules) }
            : saved.filter { r in !rules.contains { $0.fromPort == r.fromPort && $0.toPort == r.toPort && $0.protocol == r.protocol } }
        var opened: [String] = [], left: [PortRule] = []
        for r in want {
            do { try await Lightsail.open(r, instance: instance, region: region, key: key); opened.append(r.label) }
            catch { left.append(r) }
        }
        if !saved.isEmpty { saveClosed(saved.filter { left.contains($0) }, name) }
        var notes: [String] = []
        if !opened.isEmpty { notes.append(String(localized: "Its VPN ports are open again in the Lightsail firewall: \(opened.joined(separator: listSep)).")) }
        if !left.isEmpty { notes.append(String(localized: "Couldn't open \(left.map(\.label).joined(separator: listSep)) in the Lightsail firewall. Open them on the instance's Networking tab, or check the key's policy (VPN Sync on the Mac: Settings → Lightsail).")) }
        return notes
    }

    func sudo(_ name: String) -> String { server(name)?.user == "root" ? "" : "sudo -n " }

    /// Runs a tool and turns a non-zero exit into an error with its last lines.
    func tool(_ name: String, _ command: String, timeout: Int = 120) async throws -> String {
        let r = try await run(name, command, timeout: timeout)
        guard r.code >= 0 else { throw SSHError.closed }       // it ended without saying how
        guard r.code == 0 else {
            let msg = (r.stderr.isEmpty ? r.text : r.stderr).split(separator: "\n").suffix(2).joined(separator: " ")
            throw StoreError.failed(msg.isEmpty ? String(localized: "The server said no (exit \(r.code)).") : msg)
        }
        return r.text
    }

    /// The same for a command that older server tools don't have: it says so then.
    func newTool(_ name: String, _ tool: String, _ command: String, _ args: String = "", timeout: Int = 120) async throws -> String {
        let r = try await run(name, "/usr/local/sbin/\(tool) " + [command, args].filter { !$0.isEmpty }.joined(separator: " "), timeout: timeout)
        guard r.code >= 0 else { throw SSHError.closed }
        guard r.code != 0 else { return r.text }
        throw StoreError.failed(r.tooOld(tool, command) ? toolsTooOld(name) : r.reason(tool))
    }

    // MARK: lifecycle and lock

    func becameActive() {
        if locked, promptOnActive { unlock() }
        promptOnActive = false
        for l in live.values { l.start() }
    }

    func wentToBackground() {
        for l in live.values { l.stop() }
        for n in Set(connections.keys).union(connecting.keys) { disconnect(n) }
        promptOnActive = true
        if lockEnabled && !servers.isEmpty { locked = true }
    }

    func unlock() {
        if demo { locked = false; return }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { locked = false; return }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Unlock your servers")) { ok, _ in
            Task { @MainActor in if ok { self.locked = false; for l in self.live.values { l.start() } } }
        }
    }

    func show(_ message: String) {
        toast = message
        let seconds = max(3.5, Double(message.count) / 18)     // long enough to read
        Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); if toast == message { toast = nil } }
    }

    // MARK: everything at once

    var onlineEverywhere: Int { live.values.reduce(0) { $0 + $1.onlineNames.count } }
    var limitAttention: (paused: Int, near: Int) {
        live.values.reduce((0, 0)) { acc, l in
            let a = l.limitAttention
            return (acc.0 + a.paused, acc.1 + a.near)
        }
    }
}
