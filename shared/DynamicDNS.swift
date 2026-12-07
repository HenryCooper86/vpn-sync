// Shared by the Mac and iPhone apps (Foundation only).
import Foundation

/// Dynamic DNS (vpn-ddns): a name that follows the server's IP, in every profile and link instead of the IP.
/// "DDNS on <provider> <name> <IP> <where the name leads|-> <last update> <problem|->" or "DDNS off", the last
/// line of vpn-sync ddns.
struct DynamicDNS: Equatable {
    var provider = "", name = "", ip = "", leads: [String] = []
    var problem: String?
    var leadsHere: Bool { leads.contains(ip) }

    /// nil: neither; .some(nil): off
    static func parse(_ out: String) -> DynamicDNS?? {
        for line in out.split(separator: "\n").reversed() {
            let f = line.components(separatedBy: "\t")
            guard f.first == "DDNS" else { continue }
            if f[safe: 1] == "off" { return .some(nil) }
            guard f[safe: 1] == "on", f.count >= 8 else { continue }
            return .some(DynamicDNS(provider: f[2], name: f[3], ip: f[4],
                                    leads: f[5] == "-" || f[5].isEmpty ? [] : f[5].components(separatedBy: ","),
                                    problem: f[7] == "-" || f[7].isEmpty ? nil : f[7]))
        }
        return nil
    }
}
