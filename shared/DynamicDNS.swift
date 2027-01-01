// Shared by the Mac and iPhone apps (Foundation only).
import Foundation

/// Dynamic DNS (vpn-ddns): a name that follows the server's IP, in every profile and link instead of the IP. Or a name of the
/// owner's own, which they keep pointed at the server themselves: nothing on the server moves that one.
/// "DDNS on <provider> <name> <IP> <where the name leads|-> <last update> <problem|->" or "DDNS off", the last
/// line of vpn-sync ddns.
struct DynamicDNS: Equatable {
    var provider = "", name = "", ip = "", leads: [String] = []
    var problem: String?
    var leadsHere: Bool { leads.contains(ip) }
    var isOwn: Bool { provider == Provider.own.rawValue }
    /// Nothing to look at. For a name of one's own the server's "problem" only says again (in English) where the name leads, so
    /// where it leads is what counts.
    var fine: Bool { leadsHere && (isOwn || problem == nil) }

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

/// Setting dynamic DNS up: what the apps check before they ask the server (which checks again), and what they send. The token
/// goes in over stdin and is in no command line, log or answer.
extension DynamicDNS {
    enum Provider: String, CaseIterable, Identifiable {
        case duckdns, cloudflare, own
        var id: String { rawValue }
        var label: String {
            switch self {
            case .duckdns: return "DuckDNS"
            case .cloudflare: return "Cloudflare"
            case .own: return String(localized: "Your own name")
            }
        }
        /// A name of one's own is never changed by the server, so there is no account to sign in to.
        var needsToken: Bool { self != .own }
    }

    /// Said under the fields for a name of one's own.
    static var ownExplanation: String {
        String(localized: "A name you keep pointed at this server yourself, at any DNS provider: give it an A record for the server's IP first. No token. The server never moves it, so it works best with a static IP, and it alerts you when the name leads elsewhere.")
    }

    /// A name the provider can have: DuckDNS's own name (with or without .duckdns.org); for Cloudflare and a name of one's own
    /// a full host name, which isn't an IP address.
    static func validName(_ name: String, _ p: Provider) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        switch p {
        case .duckdns:
            // (letters, digits and "-" only, with or without DuckDNS's own ending; no pattern, so nothing can follow it either)
            let ending = ".duckdns.org", own = n.hasSuffix(ending) ? String(n.dropLast(ending.count)) : n
            return !own.isEmpty && own.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        case .cloudflare, .own:
            return n.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil
                && n.range(of: #"^([0-9]{1,3}\.){3}[0-9]{1,3}$"#, options: .regularExpression) == nil
        }
    }

    /// The token as the server reads it from stdin: no spaces or breaks inside, one line. nil: none.
    static func tokenInput(_ token: String) -> Data? {
        let t = token.filter { !$0.isWhitespace }
        return t.isEmpty ? nil : Data((t + "\n").utf8)
    }

    /// What follows `vpn-ddns set`: "duckdns 'mytokyo'" (the name quoted for the server's shell; it's checked first).
    static func setArguments(_ p: Provider, _ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        return "\(p.rawValue) '" + n.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Where it stands, in words: it leads here, doesn't yet, or the last update failed.
    var statusText: String {
        // (a name of one's own: the server moves nothing and tries nothing again)
        if isOwn, !leadsHere { return String(localized: "It doesn't lead to the server's IP \(ip). It's a name of your own: change its record where you keep your DNS.") }
        if !isOwn, let p = problem { return String(localized: "The last update failed: \(p). It's tried again every 15 minutes.") }
        if !leadsHere { return String(localized: "It doesn't lead to the server's IP \(ip) yet. The server moves it by itself within 15 minutes.") }
        return String(localized: "It leads to \(ip), the server's IP.")
    }
    var providerName: String { Provider(rawValue: provider)?.label ?? provider }

    /// The name as the server keeps it: in small letters, and DuckDNS's with .duckdns.org.
    static func fullName(_ name: String, _ p: Provider) -> String {
        var n = name.trimmingCharacters(in: .whitespaces).lowercased()
        let end = p == .duckdns ? ".duckdns.org" : "."
        if n.hasSuffix(end) { n.removeLast(end.count) }
        return p == .duckdns ? n + end : n
    }

    /// Reads the name Pocket ID is on from its own settings, as root. (Not vpn-addon info: that makes a new sign-in link
    /// while its admin has no passkey.)
    static let pocketIDNameCommand = "sed -n 's/^name=/NAME=/p' /etc/vpn-sync/addons/pocketid/conf"

    /// The NAME= line of that, or of vpn-sync addon SERVER domain pocketid.
    static func pocketIDName(_ out: String) -> String? {
        out.split(separator: "\n").last { $0.hasPrefix("NAME=") && $0.count > 5 }.map { String($0.dropFirst(5)) }
    }

    /// Said before dynamic DNS is turned off, or to another name, on a server with Pocket ID, which is on `name`.
    static func pocketIDWarning(_ name: String) -> String {
        String(localized: "Pocket ID is on \(name). Its passkeys stop working when that name no longer leads to this server: everyone needs a new one.")
    }
}
