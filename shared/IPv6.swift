// Shared by the Mac and iPhone apps (Foundation only).
import Foundation

/// Reaching a server over IPv6 (vpn-sync ipv6): the last line of `vpn-sync ipv6 <server> status|on|off` is
/// "IPV6 on <address in use> <address the server has now|-> <problem|->" or
/// "IPV6 off - <address it could use|-> -", tab separated.
struct ServerIPv6: Equatable {
    var on = false
    /// The address IPv6 is set up for (on), or the one the server could use (off); nil: it has none
    var address: String?
    /// The address the server has now
    var now: String?
    var problem: String?
    /// On, and the address in use is the one the server has now
    var matches: Bool { on && problem == nil && address != nil && address == now }

    /// nil: no IPV6 line
    static func parse(_ out: String) -> ServerIPv6? {
        func field(_ s: String) -> String? { s == "-" || s.isEmpty ? nil : s }
        for line in out.split(separator: "\n").reversed() {
            let f = line.components(separatedBy: "\t")
            guard f.first == "IPV6", f.count >= 5, f[1] == "on" || f[1] == "off" else { continue }
            if f[1] == "on" { return ServerIPv6(on: true, address: field(f[2]), now: field(f[3]), problem: field(f[4])) }
            return ServerIPv6(on: false, address: field(f[3]), now: field(f[3]), problem: nil)
        }
        return nil
    }
}
