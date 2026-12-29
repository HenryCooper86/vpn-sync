// What a server's page asks for besides its live stream: upkeep (vpn-update), the second SSH port
// (vpn-ssh-port) and what worked on each network (vpn-report networks). Kept by the page, not by its
// cards. Servers with older tools don't have them, and the page then leaves them out.
import SwiftUI

@MainActor
final class ServerExtras: ObservableObject {
    @Published private(set) var upkeep: ServerUpkeep?
    private(set) var upkeepTime = Date.distantPast
    @Published private(set) var upkeepNote: String?
    @Published private(set) var checking = false
    /// nil: not known (older tools, or not read yet)
    @Published private(set) var sshPort: Int??
    @Published private(set) var networks: NetworkHistory?
    @Published private(set) var networksNote: String?
    @Published private(set) var loadingNetworks = false
    /// This network, as the server calls it.
    @Published private(set) var here: String?
    /// Subscriptions are on, and the devices' own pages with them.
    @Published private(set) var pages = false

    func load(_ server: String, _ store: Store) async {
        await loadUpkeep(server, store)
        await loadSSHPort(server, store)
        await loadNetworks(server, store)
        if let r = try? await store.run(server, "/usr/local/sbin/vpn-sub status", timeout: 30) { pages = r.code == 0 && Subscription.parse(r.text)?.on == true }
    }

    // MARK: upkeep

    /// `check`: ask GitHub for newer versions now.
    func loadUpkeep(_ server: String, _ store: Store, check: Bool = false) async {
        if check { checking = true }
        defer { if check { checking = false } }
        do {
            if check { _ = try await store.newTool(server, "vpn-update", "check", "--now", timeout: 90) }
            let u = ServerUpkeep.parse(try await store.newTool(server, "vpn-update", "status", timeout: 30))
            upkeepTime = Date(); upkeep = u
            upkeepNote = nil
        } catch { if check { upkeepNote = error.localizedDescription } }
    }

    /// Returns what to say.
    func update(_ id: String, _ server: String, _ store: Store) async -> String {
        var said: String
        do {
            let out = try await store.newTool(server, "vpn-update", "apply", shellQuoted(id), timeout: id == "pocketid" ? 600 : 300)      // (a big download, and up to five minutes to start)
            let new = updatedPrograms(out).map { String(localized: "\(programName($0.id)) is now \($0.version).") }
            said = new.isEmpty ? String(localized: "Nothing newer to install.") : new.joined(separator: " ")
        } catch { said = error.localizedDescription }
        await loadUpkeep(server, store)
        return said
    }

    /// Updates every program with a newer version, one after the other. Returns what to say.
    func updateAll(_ server: String, _ store: Store) async -> String {
        var said: String
        do {
            let out = try await store.newTool(server, "vpn-update", "apply", "all", timeout: 600)
            let new = updatedPrograms(out)
            said = new.isEmpty ? String(localized: "Everything is already the newest version.") : String(localized: "Everything is now the newest version.")
        } catch { said = error.localizedDescription }
        await loadUpkeep(server, store)
        return said
    }

    /// Installs the server's security updates now. Returns what to say.
    func installSecurity(_ server: String, _ store: Store) async -> String {
        var said: String
        do {
            // (minutes on a small server; it goes on by itself when the connection is lost)
            let out = try await store.newTool(server, "vpn-update", "security", timeout: 1800)
            said = SecurityInstall.parse(out)?.text ?? String(localized: "The security updates are installed.")
        } catch { said = error.localizedDescription }
        await loadUpkeep(server, store)
        return said
    }

    private func programName(_ id: String) -> String { upkeep?.programs.first { $0.id == id }?.name ?? id }

    // MARK: the second SSH port

    func loadSSHPort(_ server: String, _ store: Store) async {
        guard let r = try? await store.run(server, "/usr/local/sbin/vpn-ssh-port status", timeout: 30), r.code == 0,
              let on = SSHPort.parse(r.text) else { return }
        sshPort = .some(on)
        store.noteAltPort(server, on)
    }

    /// Returns what to say.
    func setSSHPort(_ port: Int?, _ server: String, _ store: Store) async -> String {
        let old = sshPort ?? nil
        var failure: String?
        do {
            if let port { _ = try await store.newTool(server, "vpn-ssh-port", "on", String(port), timeout: 90) }
            else { _ = try await store.newTool(server, "vpn-ssh-port", "off", timeout: 60) }
        } catch { failure = error.localizedDescription }       // turning off the port in use ends this connection
        await loadSSHPort(server, store)
        guard let now = sshPort, now == port else { return failure ?? String(localized: "The server's second SSH port is unchanged.") }
        var said = [port.map { String(localized: "SSH answers on TCP \(String($0)) too. This iPhone uses it when the normal port doesn't get through.") }
                    ?? String(localized: "The second SSH port is off.")]
        if let old, old != port, let n = await store.sshFirewall(server, old, open: false) { said.append(n) }
        if let port { if let n = await store.sshFirewall(server, port, open: true) { said.append(n) } }
        return said.joined(separator: " ")
    }

    // MARK: networks

    func loadNetworks(_ server: String, _ store: Store) async {
        guard !loadingNetworks else { return }
        loadingNetworks = true; defer { loadingNetworks = false }
        do {
            // the login shell puts this iPhone's address in, as the server sees it, before sudo drops it
            let h = NetworkHistory.parse(try await store.newTool(server, "vpn-report", "networks", "--at \"${SSH_CONNECTION%% *}\"", timeout: 60))
            networks = h
            networksNote = h == nil ? String(localized: "The report couldn't be read.") : nil
            here = await store.noteHere(server, h?.here)
        } catch { if !Task.isCancelled { networksNote = error.localizedDescription } }
    }

    /// What to say about this network: the VPN it cuts, and what to use instead.
    var advice: String? { here.flatMap { networks?.advice($0) } }
}

extension Store {
    /// Opens or closes the second SSH port in the provider's firewall, like the VPN ports. Returns what
    /// happened, or nil when there was nothing to do.
    func sshFirewall(_ name: String, _ port: Int, open: Bool) async -> String? {
        await portFirewall(name, ServerPort(vpn: "ssh2", proto: "tcp", port: port), open: open)
    }

    /// The same for any one port of the server, such as the one AmneziaWG's stronger disguise listens on.
    func portFirewall(_ name: String, _ p: ServerPort, open: Bool) async -> String? {
        guard !demo, server(name) != nil else { return nil }
        let what = "\(p.proto.uppercased()) \(String(p.port))"
        let manual = String(localized: "Open \(what) in the server's cloud firewall too, if it has one.")
        guard let c = cloud(name) else { return open ? manual : nil }
        let label = c.provider.label
        do {
            let fws = try await c.firewalls()
            if open {
                switch FirewallPlan.opening(p, in: fws) {
                case .allowed, .noFirewall: return nil
                case .shared(let f): return sharedFirewallNote(c.provider, f)
                case .restricted(let f): return narrowedNote(c.provider, f, p)
                case .into(let f):
                    try await c.open(FirewallPlan.newRule(p, provider: c.provider, in: fws, into: f), in: f, note: FirewallPlan.note(p.vpn))
                    return String(localized: "\(what) is open in the \(label) firewall.")
                }
            }
            if c.provider == .digitalocean {
                return String(localized: "The DigitalOcean firewall is left as it is: close \(what) in it yourself if you want to.")
            }
            let mine = FirewallPlan.closable(p, provider: c.provider, in: fws)
            guard !mine.isEmpty else {
                if let f = sharedRule(p, c.provider, in: fws) { return sharedFirewallNote(c.provider, f) }
                return nil
            }
            for (f, r) in mine { try await c.close(r, in: f) }
            return String(localized: "\(what) is closed in the \(label) firewall.")
        } catch {
            return open ? String(localized: "Couldn't open \(what) in the \(label) firewall: \(error.localizedDescription)")
                        : String(localized: "Couldn't close \(what) in the \(label) firewall: \(error.localizedDescription)")
        }
    }

    /// The steps one after the other, each on the UDP port of `vpn`; what to say about them, if anything.
    func follow(_ steps: [PortStep], vpn: String, _ name: String) async -> String? {
        var notes: [String] = []
        for s in steps {
            if let n = await portFirewall(name, ServerPort(vpn: vpn, proto: "udp", port: s.port), open: s.open) { notes.append(n) }
        }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// The name the server has for this network. Through a VPN or a jump server it sees another one (or
    /// none), so the last one seen from this network counts then.
    func noteHere(_ name: String, _ seen: String?) async -> String? {
        guard !demo else { return seen }
        let net = await networkName(), key = "here.\(name)"
        var known = prefs.dictionary(forKey: key) as? [String: String] ?? [:]
        guard let seen, !vpnOn else { return known[net] }
        if known[net] != seen {
            if known.count >= 30 { known = [:] }
            known[net] = seen
            prefs.set(known, forKey: key)
        }
        return seen
    }
}
