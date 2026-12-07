// The app's state: imported servers (settings in Application Support, private keys in the
// Keychain), one SSH connection per server (reused; through the jump server when needed),
// a live view per server, the Face ID lock and a few settings.
import SwiftUI
import UIKit
import CryptoKit
import LocalAuthentication
import Network
import os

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
    /// Cloud instance state per server (when the export included its key or token).
    @Published var instances: [String: CloudInstance] = [:]
    /// The plan's data allowance per server, and why it couldn't be read.
    @Published var allowances: [String: DataAllowance] = [:]
    @Published var allowanceErrors: [String: String] = [:]

    private var connections: [String: SSHConnection] = [:]
    private var connecting: [String: Task<SSHConnection, Error>] = [:]
    private var stopPolls: [String: Task<Void, Never>] = [:]
    private var needsProtectedLoad = false
    private var protectedObserver: NSObjectProtocol?
    private var unlocking = false
    private var lockGeneration = 0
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
            if !light && !UIApplication.shared.isProtectedDataAvailable {
                needsProtectedLoad = true
                servers = []
                protectedObserver = NotificationCenter.default.addObserver(
                    forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.reloadProtectedIfNeeded() }
                }
            } else {
                servers = Self.stored()
            }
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

    private func reloadProtectedIfNeeded() {
        guard needsProtectedLoad, UIApplication.shared.isProtectedDataAvailable else { return }
        needsProtectedLoad = false
        if let obs = protectedObserver { NotificationCenter.default.removeObserver(obs); protectedObserver = nil }
        servers = Self.stored()
        for s in servers where live[s.name] == nil { live[s.name] = ServerLive(name: s.name, store: self) }
        locked = lockEnabled && !servers.isEmpty && !demo
        if !locked { for l in live.values { l.start() } }
    }

    private func save() {
        guard !demo, !light, !needsProtectedLoad else { return }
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
        // only the providers' tokens this app knows, and no empty one
        let tokens = CloudProvider.withTokens.compactMap { p in payload.tokens?[p.rawValue].flatMap { $0.isEmpty ? nil : $0 }.map { (p, $0) } }
        let tokensBefore = tokens.map { ($0.0, Keychain.token(for: $0.0)) }
        let awsBefore = Keychain.aws()
        do {
            for e in payload.servers { try Keychain.setKey(e.key, for: e.name) }
            if let k = payload.aws { try Keychain.setAWS(k) }
            for (p, t) in tokens { try Keychain.setToken(t, for: p) }
        } catch {
            for (n, k) in before {
                if let k { try? Keychain.setKey(k, for: n) } else { Keychain.deleteKey(for: n) }
            }
            if payload.aws != nil {
                if let awsBefore { try? Keychain.setAWS(awsBefore) } else { Keychain.deleteAWS() }
            }
            for (p, t) in tokensBefore {
                if let t { try? Keychain.setToken(t, for: p) } else { Keychain.deleteToken(for: p) }
            }
            throw error
        }
        let merged = ServerList.merge(servers, with: payload.servers)
        for e in payload.servers { disconnect(e.name) }
        for (old, new) in merged.renamed {
            live[old]?.stop(); live[old] = nil
            disconnect(old)
            Keychain.deleteKey(for: old)
            ServerList.moveKept(from: old, to: new, perServer: Self.perServer, in: UserDefaults.standard)
            let log = reachLog(old).file
            try? FileManager.default.moveItem(at: log, to: reachLog(new).file)
            try? FileManager.default.removeItem(at: log)
            instances[old] = nil; allowances[old] = nil; allowanceErrors[old] = nil
        }
        servers = merged.servers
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
        if servers.isEmpty { removeLightsailKey(); for p in CloudProvider.withTokens { removeToken(p) } }
        save()
        serversChanged()
    }

    /// Forgets the Lightsail key, and what it told about the Lightsail servers.
    func removeLightsailKey() {
        let names = servers.filter { provider(of: $0.name) == .lightsail }.map(\.name)
        Keychain.deleteAWS()
        for n in names { instances[n] = nil; allowances[n] = nil; allowanceErrors[n] = nil }
    }

    /// Forgets a provider's API token, and what it told about the servers on that provider.
    func removeToken(_ p: CloudProvider) {
        let names = servers.filter { provider(of: $0.name) == p }.map(\.name)
        Keychain.deleteToken(for: p)
        for n in names { instances[n] = nil; allowances[n] = nil; allowanceErrors[n] = nil }
    }

    /// Whether this iPhone has the provider's token (the Lightsail key for Lightsail). Never reads it out loud.
    func hasToken(_ p: CloudProvider) -> Bool {
        demo ? false : (p == .lightsail ? Keychain.aws() != nil : Keychain.token(for: p) != nil)
    }

    // MARK: connections

    /// The open connection to a server: through its jump server first when it has one (like the
    /// Mac: such servers usually don't answer SSH from outside), then its last known IP, then its
    /// configured host; at each of them the normal SSH port, then the second one (the one that worked
    /// last on this network first). A host key that doesn't match the pinned one stops right there.
    func connection(_ name: String) async throws -> SSHConnection {
        guard !locked, !ended else { throw SSHError.closed }
        if let c = connections[name], c.isActive { return c }
        if let t = connecting[name] {
            let c = try await Self.opened(t)
            guard !locked, !ended, c.isActive else { throw SSHError.closed }
            return c
        }
        let t = Task { try await self.open(name) }
        connecting[name] = t
        defer { if connecting[name] == t { connecting[name] = nil } }
        let c = try await Self.opened(t)
        guard !locked, !ended, connecting[name] == t else { c.close(); throw SSHError.closed }      // disconnected meanwhile
        connections[name] = c
        return c
    }

    /// A connection being made; one that was given up on (disconnect) is "closed" for whoever waited for it.
    private static func opened(_ t: Task<SSHConnection, Error>) async throws -> SSHConnection {
        do { return try await t.value } catch is CancellationError where !Task.isCancelled { throw SSHError.closed }
    }

    /// Closes a server's connection, and gives up on one still being made.
    func disconnect(_ name: String) {
        connections[name]?.close(); connections[name] = nil
        connecting[name]?.cancel(); connecting[name] = nil
    }

    private func open(_ name: String) async throws -> SSHConnection {
        guard let s = server(name) else { throw StoreError.unknownServer(name) }
        guard let pem = Keychain.key(for: name) else { throw StoreError.noKey(name) }
        let key = try OpenSSHKey.ed25519(fromPEM: pem)
        var lastError: Error = SSHError.closed
        if let (j, ip) = ServerList.jump(for: name, in: servers) {
            jumping: for again in [false, true] {
                do {
                    let via = try await connection(j)
                    do {
                        return try await dial(s, [ip], PortMemory.ports(normal: s.port, alt: s.altPort, first: nil), key, through: via)
                    } catch {
                        // the jump server's own connection may be what died: then again over a new one
                        guard !again, PortMemory.silence(error), !Task.isCancelled, await isGone(via) else { throw error }
                        await lost(j, via)
                    }
                } catch let e as SSHError {
                    switch e {
                    case .hostKeyMismatch, .authFailed, .badPinnedKey: throw e
                    default: lastError = e; break jumping      // (a plain break would only leave the switch)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch { lastError = error; break jumping }
            }
        }
        let net = await networkName()
        let hosts = s.hosts
        guard !hosts.isEmpty else { throw lastError }
        var ports = PortMemory.ports(normal: s.port, alt: s.altPort, first: PortMemory.port(name, net))
        // If no alt port is recorded yet and normal port isn't 8447, allow staggered fallback to VPN Sync's default 2nd SSH port (8447)
        // in case cellular/ISP DPI blackholes port 22 (pinned host key still verified).
        let probedDefaultAlt = s.altPort == nil && !ports.contains(8447)
        if probedDefaultAlt { ports.append(8447) }
        // When a jump server was already tried and timed out, use a tighter timeout on direct fallback so jump-only servers don't stall.
        let directTimeout: Int64 = ServerList.jump(for: name, in: servers) != nil ? 5 : 12
        let c = try await dial(s, hosts, ports, key, through: nil, timeoutSeconds: directTimeout)
        openedOn[name] = net
        if probedDefaultAlt && c.port == 8447 { noteAltPort(name, 8447) }
        if s.altPort != nil || c.port == 8447 { PortMemory.set(c.port, name, net) }
        return c
    }

    private func dial(_ s: ServerConfig, _ hosts: [String], _ ports: [Int], _ key: Curve25519.Signing.PrivateKey,
                      through jump: SSHConnection?, timeoutSeconds: Int64 = 12) async throws -> SSHConnection {
        // Build ordered (host, port) candidates: preferred host's ports first, then fallback host(s).
        let candidates: [(host: String, port: Int)] = hosts.flatMap { h in ports.map { (h, $0) } }
        guard !candidates.isEmpty else { throw SSHError.closed }
        if candidates.count == 1 {
            return try await dialOne(s, host: candidates[0].host, port: candidates[0].port, key: key, through: jump, timeoutSeconds: timeoutSeconds)
        }
        // Staggered parallel dialing (Happy-Eyeballs style): start preferred candidate immediately,
        // launch each fallback 2.5 s later if none has succeeded yet; first authenticated connection wins.
        // It answers as soon as one has logged in: the others are cancelled (which closes what they opened at
        // once) and not waited for, and one that still logs in after that is closed.
        let race = DialRace(attempts: candidates.count)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<SSHConnection, Error>) in
                race.start(cont)
                for (idx, cand) in candidates.enumerated() {
                    let delayNs = UInt64(idx) * 2_500_000_000
                    race.add(Task {
                        if delayNs > 0 {
                            do { try await Task.sleep(nanoseconds: delayNs) }
                            catch { race.failed(CancellationError()); return }
                        }
                        do {
                            race.won(try await self.dialOne(s, host: cand.host, port: cand.port, key: key, through: jump, timeoutSeconds: timeoutSeconds))
                        } catch {
                            race.failed(error)
                        }
                    })
                }
            }
        } onCancel: {
            race.cancel()
        }
    }

    private func dialOne(_ s: ServerConfig, host h: String, port p: Int, key: Curve25519.Signing.PrivateKey,
                         through jump: SSHConnection?, timeoutSeconds: Int64) async throws -> SSHConnection {
        try Task.checkCancellation()
        let e = SSHEndpoint(host: h, port: p, user: s.user, key: key, hostKey: s.hostKey)
        let way = jump != nil ? "jump" : h == s.lastIP ? "last IP" : "host"
        let which = p != s.port ? "second port" : "normal port"
        do {
            let c: SSHConnection
            if let jump { c = try await SSHConnection.connect(e, through: jump, timeout: .seconds(timeoutSeconds)) }
            else { c = try await SSHConnection.connect(e, timeout: .seconds(timeoutSeconds)) }
            Log.ssh.info("connected to \(s.name, privacy: .private) by \(way, privacy: .public), \(which, privacy: .public) \(p, privacy: .public)")
            return c
        } catch SSHError.hostKeyMismatch {
            Log.ssh.error("host key of \(s.name, privacy: .private) doesn't match the pinned one, by \(way, privacy: .public), port \(p, privacy: .public): not connecting")
            throw SSHError.hostKeyMismatch
        } catch where Task.isCancelled {
            Log.ssh.info("stopped connecting to \(s.name, privacy: .private) by \(way, privacy: .public), \(which, privacy: .public) \(p, privacy: .public): another way answered first, or it was given up on")
            throw CancellationError()
        } catch {
            Log.ssh.error("couldn't connect to \(s.name, privacy: .private) by \(way, privacy: .public), \(which, privacy: .public) \(p, privacy: .public): \(Log.kind(error), privacy: .public)")
            throw error
        }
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
            Log.ssh.notice("the connection to \(name, privacy: .private) on port \(c.port, privacy: .public) looked blocked: the other port goes first next time")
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

    // MARK: the provider (stop and start)

    var awsKey: AWSKey? { demo ? nil : Keychain.aws() }

    /// Where the server runs, when it is known: Hetzner, DigitalOcean or Vultr by its provider and id, Lightsail by its region.
    func provider(of name: String) -> CloudProvider? {
        guard let s = server(name) else { return nil }
        return CloudProvider.of(provider: s.provider, id: s.providerID, region: s.region)
    }

    /// The provider's name for texts: Lightsail when the server's provider isn't known (as before there were others).
    func providerLabel(_ name: String) -> String { (provider(of: name) ?? .lightsail).label }

    /// The server at its provider, when this iPhone has what it takes (the AWS key or the provider's token). Never in demo mode.
    func cloud(_ name: String) -> CloudServer? {
        guard !demo, let s = server(name), let p = provider(of: name) else { return nil }
        return CloudServers.make(p, id: p == .lightsail ? (s.instance ?? s.name) : s.providerID, region: s.region,
                                 aws: p == .lightsail ? Keychain.aws() : nil,
                                 token: p == .lightsail ? nil : Keychain.token(for: p))
    }
    func canPower(_ name: String) -> Bool { cloud(name) != nil }

    /// Asks the provider for the server's state; a new public IP (Lightsail without a static IP, after a
    /// stop and start) becomes the address the phone connects to.
    @discardableResult
    func refreshInstance(_ name: String) async -> CloudInstance? {
        guard let s = server(name), let c = cloud(name) else { return nil }
        guard let i = try? await c.state() else { return nil }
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
        let label = providerLabel(name)
        if let p = provider(of: name), !p.hasAllowance { return }       // DigitalOcean: its API has none for one droplet
        guard let s = server(name), let c = cloud(name) else {
            allowanceErrors[name] = (provider(of: name) ?? .lightsail) == .lightsail
                ? String(localized: "This iPhone doesn't have the Lightsail key or \(name)'s Lightsail details.")
                : String(localized: "This iPhone doesn't have the \(label) token or \(name)'s \(label) details.")
            return
        }
        allowanceErrors[name] = nil
        let instance = s.instance ?? name
        let isLightsail = c.provider == .lightsail
        do {
            // never "Reading…" forever: give up after 40 seconds and say so
            let a = try await withThrowingTaskGroup(of: DataAllowance?.self) { g in
                g.addTask { try await c.allowance() }
                g.addTask { try await Task.sleep(nanoseconds: 40_000_000_000); throw StoreError.failed(String(localized: "\(label) didn't answer within 40 seconds.")) }
                let first = try await g.next()!
                g.cancelAll()
                return first
            }
            if let a { allowances[name] = a }
            else if isLightsail { allowanceErrors[name] = String(localized: "Lightsail didn't report a data allowance for the instance \(instance).") }
            else { allowanceErrors[name] = String(localized: "\(label) didn't report a data allowance for this server.") }
        } catch { allowanceErrors[name] = error.localizedDescription }
    }

    /// Stops or starts the server at its provider; starting waits until it's running, then
    /// reconnects the live view. Stopping closes the server's VPN ports in the provider's firewall
    /// where the phone may (SSH stays open) and starting opens them again. Returns what happened in
    /// the firewall, as sentences; throws when the server isn't running in the end.
    @discardableResult
    func power(_ name: String, start: Bool) async throws -> [String] {
        guard let c = cloud(name) else { return [] }
        let label = c.provider.label
        var notes: [String] = []
        if start {
            try await c.start()
            instances[name] = CloudInstance(state: "pending", ip: nil, staticIP: instances[name]?.staticIP ?? false)
            notes = await reopenPorts(name, c)
            var running = false
            for _ in 0..<40 where !running {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                running = await refreshInstance(name)?.isRunning ?? false
            }
            guard running else {
                live[name]?.restart()
                let why = String(localized: "\(name) isn't running 3 minutes after the start. Look at it in the \(label) console.")
                throw StoreError.failed(([why] + notes).joined(separator: " "))
            }
            try? await Task.sleep(nanoseconds: 20_000_000_000)    // the VPNs and SSH need a moment
            live[name]?.restart()
        } else {
            let plan = await portsToClose(name, c, notes: &notes)
            try await c.stop()
            notes += await closePorts(plan, name, c)
            instances[name] = CloudInstance(state: "stopping", ip: nil, staticIP: instances[name]?.staticIP ?? false)
            live[name]?.stop()
            disconnect(name)
            stopPolls[name]?.cancel()
            stopPolls[name] = Task { [weak self] in
                for _ in 0..<24 {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard !Task.isCancelled, let self else { break }
                    if let i = await self.refreshInstance(name), i.state == "stopped" { break }
                }
            }
        }
        return notes
    }

    // MARK: the provider's firewall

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

    /// "The Hetzner firewall web also guards a and b. The iPhone leaves it as it is; VPN Sync on the Mac asks first."
    func sharedFirewallNote(_ p: CloudProvider, _ f: CloudFirewall) -> String {
        String(localized: "The \(p.label) firewall \(f.name) also guards \(f.others.joined(separator: listSep)). The iPhone leaves it as it is; VPN Sync on the Mac asks first.")
    }

    /// "The Vultr firewall web lets UDP 51820 in from 203.0.113.4/32 only. The iPhone leaves it as it is." (a rule for exactly
    /// that port that the owner narrowed: not widened, nor another put next to it)
    func narrowedNote(_ p: CloudProvider, _ f: CloudFirewall, _ port: ServerPort) -> String {
        let what = "\(port.proto.uppercased()) \(String(port.port))"
        if let src = f.rules.first(where: { FirewallPlan.narrowed($0, port) }).flatMap(FirewallPlan.sources) {
            return String(localized: "The \(p.label) firewall \(f.name) lets \(what) in from \(src) only. The iPhone leaves it as it is.")
        }
        return String(localized: "The \(p.label) firewall \(f.name) lets \(what) in from some sources only. The iPhone leaves it as it is.")
    }

    /// A firewall that guards other servers too and has a rule VPN Sync added for exactly this port.
    func sharedRule(_ p: ServerPort, _ provider: CloudProvider, in fws: [CloudFirewall]) -> CloudFirewall? {
        guard provider == .hetzner || provider == .vultr else { return nil }
        return fws.first { f in !f.others.isEmpty && f.rules.contains { $0.isExactly(p) && $0.ours == true } }
    }

    /// The firewall rules for exactly one VPN port each (and the firewall they are in) that may be taken away;
    /// rules wider than that, and firewalls the phone may not change, are left alone.
    private func portsToClose(_ name: String, _ c: CloudServer, notes: inout [String]) async -> [(CloudFirewall, PortRule)] {
        if c.provider == .digitalocean {
            notes.append(String(localized: "The DigitalOcean firewall is left as it is: the iPhone can't tell which of its rules VPN Sync added."))
            return []
        }
        let ports = vpnPorts(name)
        guard !ports.isEmpty else { return [] }
        do {
            let fws = try await c.firewalls()
            var plan: [(CloudFirewall, PortRule)] = []
            var shared: [CloudFirewall] = []
            for p in ports {
                let mine = FirewallPlan.closable(p, provider: c.provider, in: fws)
                for (f, r) in mine where !plan.contains(where: { $0.0.id == f.id && $0.1 == r }) { plan.append((f, r)) }
                if mine.isEmpty, let f = sharedRule(p, c.provider, in: fws), !shared.contains(where: { $0.id == f.id }) {
                    shared.append(f)
                }
            }
            for f in shared { notes.append(sharedFirewallNote(c.provider, f)) }
            return plan
        } catch {
            notes.append(String(localized: "The \(c.provider.label) firewall is left as it is: \(error.localizedDescription)"))
            return []
        }
    }

    private func closePorts(_ plan: [(CloudFirewall, PortRule)], _ name: String, _ c: CloudServer) async -> [String] {
        guard !plan.isEmpty else { return [] }
        let label = c.provider.label
        // remembered first (with its firewall): a rule closed but not remembered would stay closed after a start
        let rules = plan.map { f, r -> PortRule in var r = r; r.firewall = f.id; return r }
        let saved = closedRules(name)
        saveClosed(saved + rules.filter { !saved.contains($0) }, name)
        var closed: [String] = [], failed: [String] = []
        for (f, r) in plan {
            do { try await c.close(r, in: f); closed.append(r.label) }
            catch { failed.append(r.label) }
        }
        var notes: [String] = []
        if !closed.isEmpty { notes.append(String(localized: "Its VPN ports are closed in the \(label) firewall until it starts again: \(closed.joined(separator: listSep)). SSH stays open.")) }
        if !failed.isEmpty {
            notes.append(c.provider == .lightsail
                ? String(localized: "Couldn't close \(failed.joined(separator: listSep)) in the Lightsail firewall. Check the key's policy (VPN Sync on the Mac: Settings → Cloud).")
                : String(localized: "Couldn't close \(failed.joined(separator: listSep)) in the \(label) firewall. Check the token's permissions (VPN Sync on the Mac: Settings → Cloud)."))
        }
        return notes
    }

    /// Opens what the last stop closed; stopped elsewhere (the Mac, the provider's console), it
    /// opens the ports the server last reported instead.
    private func reopenPorts(_ name: String, _ c: CloudServer) async -> [String] {
        let label = c.provider.label
        let saved = closedRules(name)
        let help = c.provider == .lightsail
            ? String(localized: "Open them on the instance's Networking tab, or check the key's policy (VPN Sync on the Mac: Settings → Cloud).")
            : String(localized: "Open them in the firewall at \(label), or check the token's permissions (VPN Sync on the Mac: Settings → Cloud).")
        guard let fws = try? await c.firewalls() else {
            return saved.isEmpty ? [] : [String(localized: "Couldn't open \(saved.map(\.label).joined(separator: listSep)) in the \(label) firewall.") + " " + help]
        }
        let ports = vpnPorts(name)
        // what to open, and in which firewall
        var want: [(CloudFirewall, PortRule, String)] = []
        var shared: [CloudFirewall] = [], narrowed: [(CloudFirewall, ServerPort)] = []
        func plan(_ p: ServerPort) {
            switch FirewallPlan.opening(p, in: fws) {
            case .into(let f): want.append((f, FirewallPlan.newRule(p, provider: c.provider, in: fws, into: f), FirewallPlan.note(p.vpn)))
            case .shared(let f): if !shared.contains(where: { $0.id == f.id }) { shared.append(f) }
            case .restricted(let f): narrowed.append((f, p))
            case .allowed, .noFirewall: break
            }
        }
        if saved.isEmpty {
            for p in ports { plan(p) }
        } else {
            // each rule the stop took away, as it was (its own sources): what of it isn't there yet
            for r in saved {
                guard let need = FirewallPlan.missing(r, in: fws) else { continue }
                let vpn = ports.first { r.covers($0) }
                // the same firewall, when it is still there and still guards only this server (Lightsail's one always is)
                if let f = fws.first(where: { ($0.id == r.firewall || (r.firewall == nil && c.provider == .lightsail)) && $0.others.isEmpty }) {
                    want.append((f, need, FirewallPlan.note(vpn?.vpn ?? "")))
                } else if let vpn { plan(vpn) }
                else if let f = fws.first(where: { $0.others.isEmpty }) { want.append((f, need, FirewallPlan.note(""))) }
            }
        }
        var opened: [String] = [], left: [PortRule] = []
        for (f, r, note) in want {
            do { try await c.open(r, in: f, note: note); opened.append(r.label) }
            catch { left.append(r) }
        }
        var still: [PortRule] = []
        if !saved.isEmpty {
            // a saved rule is forgotten once what it describes is back, as the firewall says after the opening (a half
            // that couldn't be opened, or one left alone, is tried again at the next start)
            var after: [CloudFirewall]? = fws
            if !want.isEmpty { after = try? await c.firewalls() }
            if let after { still = saved.filter { FirewallPlan.missing($0, in: after) != nil } }
            else { still = saved.filter { r in left.contains { $0.fromPort == r.fromPort && $0.toPort == r.toPort && $0.protocol == r.protocol } } }
            saveClosed(still, name)
        }
        var notes: [String] = []
        if !opened.isEmpty { notes.append(String(localized: "Its VPN ports are open again in the \(label) firewall: \(opened.joined(separator: listSep)).")) }
        if !left.isEmpty { notes.append(String(localized: "Couldn't open \(left.map(\.label).joined(separator: listSep)) in the \(label) firewall.") + " " + help) }
        for f in shared { notes.append(sharedFirewallNote(c.provider, f)) }
        for (f, p) in narrowed { notes.append(narrowedNote(c.provider, f, p)) }
        return notes
    }

    func sudo(_ name: String) -> String { server(name)?.user == "root" ? "" : "sudo -n " }

    /// "/usr/local/sbin/vpn-usage pause 'tv'" -> "vpn-usage": a command's name without what it works on, for the log.
    private static func toolName(_ command: String) -> String { command.split(separator: " ").first?.split(separator: "/").last.map(String.init) ?? "" }

    /// Runs a tool and turns a non-zero exit into an error with its last lines.
    func tool(_ name: String, _ command: String, timeout: Int = 120) async throws -> String {
        let r = try await run(name, command, timeout: timeout)
        if r.code != 0 { Log.ssh.error("\(Self.toolName(command), privacy: .public) on \(name, privacy: .private) exited \(r.code, privacy: .public)") }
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
        // (the word after the tool is a device's name for vpn-rekey, so it is kept private like the server's)
        Log.ssh.error("\(tool, privacy: .public) \(command, privacy: .private) on \(name, privacy: .private) exited \(r.code, privacy: .public)")
        throw StoreError.failed(r.tooOld(tool, command) ? toolsTooOld(name) : r.reason(tool))
    }

    // MARK: lifecycle and lock

    func becameActive() {
        reloadProtectedIfNeeded()
        if locked, promptOnActive { unlock() }
        promptOnActive = false
        for l in live.values { l.start() }
    }

    func wentToBackground() {
        lockGeneration &+= 1
        for t in stopPolls.values { t.cancel() }
        stopPolls.removeAll()
        for l in live.values { l.stop() }
        for n in Set(connections.keys).union(connecting.keys) { disconnect(n) }
        promptOnActive = true
        if lockEnabled && !servers.isEmpty { locked = true }
    }

    func unlock() {
        if demo { locked = false; return }
        guard !unlocking else { return }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            if (err as? LAError)?.code == .passcodeNotSet { locked = false }
            return
        }
        let gen = lockGeneration
        unlocking = true
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Unlock your servers")) { [weak self] ok, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.unlocking = false
                // Face ID's callback arrives while the system sheet is dismissing (.inactive), not yet .active.
                guard ok, self.lockGeneration == gen, UIApplication.shared.applicationState != .background else { return }
                self.locked = false
                for l in self.live.values { l.start() }
            }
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

/// The attempts of one staggered dial. The first to log in answers; the others are cancelled then. One that
/// still logs in after the answer (or after the dial was given up on) is closed, so no session is left open.
/// A host key or key that's refused answers at once too.
private final class DialRace: @unchecked Sendable {
    typealias Answer = CheckedContinuation<SSHConnection, Error>
    private struct State {
        var answer: Answer?
        var attempts: [Task<Void, Never>] = []
        var over = false
        var left: Int
        var error: Error?
    }
    private let state: OSAllocatedUnfairLock<State>

    init(attempts: Int) { state = OSAllocatedUnfairLock(uncheckedState: State(left: attempts)) }

    func start(_ c: Answer) {
        let cancelled = state.withLockUnchecked { s in
            if s.over { return true }
            s.answer = c
            return false
        }
        if cancelled { c.resume(throwing: CancellationError()) }
    }

    func add(_ t: Task<Void, Never>) {
        let over = state.withLockUnchecked { s in
            if !s.over { s.attempts.append(t) }
            return s.over
        }
        if over { t.cancel() }
    }

    func won(_ c: SSHConnection) {
        let (answer, others) = state.withLockUnchecked { s -> (Answer?, [Task<Void, Never>]) in
            s.left -= 1
            return s.over ? (nil, []) : Self.finish(&s)
        }
        guard let answer else { c.close(); return }      // too late: another one answered, or the dial was given up on
        for t in others { t.cancel() }
        answer.resume(returning: c)
    }

    func failed(_ e: Error) {
        let refused: Bool
        switch e {
        case SSHError.hostKeyMismatch, SSHError.authFailed, SSHError.badPinnedKey: refused = true
        default: refused = false
        }
        let (answer, others, error) = state.withLockUnchecked { s -> (Answer?, [Task<Void, Never>], Error) in
            s.left -= 1
            if s.over { return (nil, [], e) }
            if !refused, !(e is CancellationError), s.error == nil { s.error = e }
            guard refused || s.left == 0 else { return (nil, [], e) }
            let (a, o) = Self.finish(&s)
            return (a, o, refused ? e : s.error ?? SSHError.closed)
        }
        for t in others { t.cancel() }
        answer?.resume(throwing: error)
    }

    /// The dial itself was cancelled.
    func cancel() {
        let (answer, others) = state.withLockUnchecked { s -> (Answer?, [Task<Void, Never>]) in
            s.over ? (nil, []) : Self.finish(&s)
        }
        for t in others { t.cancel() }
        answer?.resume(throwing: CancellationError())
    }

    private static func finish(_ s: inout State) -> (Answer?, [Task<Void, Never>]) {
        s.over = true
        defer { s.answer = nil; s.attempts = [] }
        return (s.answer, s.attempts)
    }
}
