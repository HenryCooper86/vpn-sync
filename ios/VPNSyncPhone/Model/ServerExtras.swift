// What a server's page asks for besides its live stream: upkeep (vpn-update), the second SSH port
// (vpn-ssh-port) and what worked on each network (vpn-report networks). Kept by the page, not by its
// cards. Servers with older tools don't have them, and the page then leaves them out.
import SwiftUI

@MainActor
final class ServerExtras: ObservableObject {
    @Published private(set) var upkeep: ServerUpkeep?
    @Published private(set) var upkeepNote: String?
    @Published private(set) var checking = false
    /// nil: not known (older tools, or not read yet)
    @Published private(set) var sshPort: Int??
    @Published private(set) var networks: NetworkHistory?
    @Published private(set) var networksNote: String?
    @Published private(set) var loadingNetworks = false
    /// This network, as the server calls it.
    @Published private(set) var here: String?

    func load(_ server: String, _ store: Store) async {
        await loadUpkeep(server, store)
        await loadSSHPort(server, store)
        await loadNetworks(server, store)
    }

    // MARK: upkeep

    /// `check`: ask GitHub for newer versions now.
    func loadUpkeep(_ server: String, _ store: Store, check: Bool = false) async {
        if check { checking = true }
        defer { if check { checking = false } }
        do {
            if check { _ = try await store.newTool(server, "vpn-update", "check", "--now", timeout: 90) }
            upkeep = ServerUpkeep.parse(try await store.newTool(server, "vpn-update", "status", timeout: 30))
            upkeepNote = nil
        } catch { if check { upkeepNote = error.localizedDescription } }
    }

    /// Returns what to say.
    func update(_ id: String, _ server: String, _ store: Store) async -> String {
        var said: String
        do {
            let out = try await store.newTool(server, "vpn-update", "apply", shellQuoted(id), timeout: 300)
            let done = out.split(separator: "\n").map { $0.components(separatedBy: "\t") }
            let new = done.filter { $0.first == "UPDATED" && $0.count >= 4 }.map { String(localized: "\(programName($0[1])) is now \($0[3]).") }
            said = new.isEmpty ? String(localized: "Nothing newer to install.") : new.joined(separator: " ")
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
    /// Opens or closes the second SSH port in the Lightsail firewall, like the VPN ports. Returns what
    /// happened, or nil when there was nothing to do.
    func sshFirewall(_ name: String, _ port: Int, open: Bool) async -> String? {
        guard !demo, let s = server(name) else { return nil }
        let manual = String(localized: "Open TCP \(String(port)) in the server's cloud firewall too, if it has one.")
        guard let region = s.region, let key = awsKey else { return open ? manual : nil }
        let inst = s.instance ?? name, p = ServerPort(vpn: "ssh2", proto: "tcp", port: port)
        do {
            let rules = try await Lightsail.portRules(inst, region: region, key: key)
            if open {
                guard !rules.contains(where: { $0.covers(p) }) else { return nil }
                try await Lightsail.open(PortRule.opening(p, like: rules), instance: inst, region: region, key: key)
                return String(localized: "TCP \(String(port)) is open in the Lightsail firewall.")
            }
            guard let r = rules.first(where: { $0.isExactly(p) }) else { return nil }
            try await Lightsail.close(r, instance: inst, region: region, key: key)
            return String(localized: "TCP \(String(port)) is closed in the Lightsail firewall.")
        } catch {
            return open ? String(localized: "Couldn't open TCP \(String(port)) in the Lightsail firewall: \(error.localizedDescription)")
                        : String(localized: "Couldn't close TCP \(String(port)) in the Lightsail firewall: \(error.localizedDescription)")
        }
    }

    /// The name the server has for this network. Through a VPN or a jump server it sees another one (or
    /// none), so the last one seen from this network counts then.
    func noteHere(_ name: String, _ seen: String?) async -> String? {
        guard !demo else { return seen }
        let net = await networkName(), key = "here.\(name)"
        var known = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        guard let seen, !vpnOn else { return known[net] }
        if known[net] != seen {
            if known.count >= 30 { known = [:] }
            known[net] = seen
            UserDefaults.standard.set(known, forKey: key)
        }
        return seen
    }
}
