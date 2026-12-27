// A saved server, and the choices made from the saved servers (who is jumped through, what an import
// replaces). Foundation only, so the tests can compile it.
import Foundation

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
    var provider: String? = nil    // hetzner, digitalocean, vultr, tencent, alibaba or huawei (none: Lightsail when there is a region)
    var providerID: String? = nil  // the server's id at that provider
    var id: String { name }
    /// Shown under the name: the address the phone connects to.
    var address: String { lastIP ?? host }
    /// The addresses to try, in order: the last known IP, then the configured host.
    var hosts: [String] {
        var out: [String] = []
        for h in [lastIP, host].compactMap({ $0 }) where !out.contains(h) { out.append(h) }
        return out
    }
}

enum ServerList {
    /// The jump server to go through first, and the address to ask it for: only when the server has both,
    /// the jump server is saved too, and it doesn't (through others) jump back to this one.
    static func jump(for name: String, in servers: [ServerConfig]) -> (name: String, ip: String)? {
        guard let s = servers.first(where: { $0.name == name }), let j = s.jump, j != name, let ip = s.privateIP,
              servers.contains(where: { $0.name == j }), !jumpsInACircle(name, servers) else { return nil }
        return (j, ip)
    }

    /// `names` with the servers they're reached through, in the saved order: what goes to a TV together.
    static func withJumps(_ names: Set<String>, in servers: [ServerConfig]) -> [ServerConfig] {
        var all = names, next = Array(names)
        while let n = next.popLast() {
            if let j = servers.first(where: { $0.name == n })?.jump, all.insert(j).inserted { next.append(j) }
        }
        return servers.filter { all.contains($0.name) }
    }

    /// A jump server that (through others) jumps back: each would wait for the other's connection forever.
    static func jumpsInACircle(_ name: String, _ servers: [ServerConfig]) -> Bool {
        var seen: Set<String> = [name], next = servers.first { $0.name == name }?.jump
        while let j = next {
            if seen.contains(j) { return true }
            seen.insert(j); next = servers.first { $0.name == j }?.jump
        }
        return false
    }

    /// The saved servers after an import (same name: replaced), sorted, and the old names it replaced
    /// because the Mac renamed the server.
    static func merge(_ saved: [ServerConfig], with imported: [ExportedServer]) -> (servers: [ServerConfig], renamed: [(old: String, new: String)]) {
        var servers = saved, renamed: [(old: String, new: String)] = []
        for e in imported {
            let cfg = ServerConfig(name: e.name, host: e.host, user: e.user, port: e.port, jump: e.jump,
                                   privateIP: e.privateIP, lastIP: e.lastIP, hostKey: e.hostKey,
                                   region: e.region, instance: e.instance,
                                   altPort: e.altPort ?? servers.first { $0.name == e.name && $0.hostKey == e.hostKey }?.altPort,
                                   provider: e.provider, providerID: e.providerID)
            // the same server under an old name (renamed on the Mac): same host key and the same
            // Lightsail instance, provider and provider id, or address. It's replaced, not kept next to the new name.
            // (not one that's in the file itself: one machine may be there twice)
            for old in servers where old.name != e.name && old.hostKey == e.hostKey && !imported.contains(where: { $0.name == old.name })
                && ((old.instance != nil && old.instance == e.instance)
                    || (old.provider != nil && old.provider == e.provider && old.providerID != nil && old.providerID == e.providerID)
                    || old.host == e.host) {
                renamed.append((old.name, e.name))
                servers.removeAll { $0.name == old.name }
            }
            if let i = servers.firstIndex(where: { $0.name == e.name }) { servers[i] = cfg } else { servers.append(cfg) }
        }
        servers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (servers, renamed)
    }

    /// After a rename (merge's `renamed`): what's kept about the server in UserDefaults under its name goes to its new
    /// name (each of `perServer`, "ports." and the others, unless the new name has its own already), and the server the
    /// iPad has chosen (chosenServer) follows it.
    static func moveKept(from old: String, to new: String, perServer: [String], in d: UserDefaults) {
        for k in perServer {
            if let v = d.object(forKey: k + old), d.object(forKey: k + new) == nil { d.set(v, forKey: k + new) }
            d.removeObject(forKey: k + old)
        }
        if d.string(forKey: "chosenServer") == old { d.set(new, forKey: "chosenServer") }
    }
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
        // (an option it doesn't know: this app only gives ones that some version has)
        if code != 0, all.contains("\(tool): unknown option: --") { return true }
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
