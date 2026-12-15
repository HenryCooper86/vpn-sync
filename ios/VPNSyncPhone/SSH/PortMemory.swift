// Which of a server's SSH ports to try first (vpn-ssh-port gives it a second one). Some networks block
// the normal port; the one that worked last on a network goes first there, the other one after it.
import Foundation

enum PortMemory {
    static func ports(normal: Int, alt: Int?, first: Int?) -> [Int] {
        guard let alt, alt != normal, (1...65535).contains(alt) else { return [normal] }
        return first == alt ? [alt, normal] : [normal, alt]
    }

    static func key(_ server: String) -> String { "sshPort.\(server)" }

    static func port(_ server: String, _ network: String, in prefs: UserDefaults = Prefs.d) -> Int? {
        (prefs.dictionary(forKey: key(server)) as? [String: Int])?[network]
    }

    static func set(_ port: Int, _ server: String, _ network: String, in prefs: UserDefaults = Prefs.d) {
        var d = prefs.dictionary(forKey: key(server)) as? [String: Int] ?? [:]
        guard d[network] != port else { return }
        if d.count >= 30, d[network] == nil { d = [:] }
        d[network] = port
        prefs.set(d, forKey: key(server))
    }

    /// Whether another port is worth trying: nothing answered, as opposed to a server that said no.
    static func silence(_ e: Error) -> Bool {
        switch (e as? NotSent)?.error ?? e {
        case SSHError.hostKeyMismatch, SSHError.badPinnedKey, SSHError.authFailed, is CancellationError: return false
        default: return true
        }
    }
}
