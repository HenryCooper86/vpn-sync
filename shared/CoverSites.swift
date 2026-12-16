// Shared by the Mac and iPhone apps (Foundation only).
// The sites Reality can look like, tried from the server (vpn-reality sites): the tab-separated lines the server
// prints, in the words the sheets use.
//   CURRENT <host>
//   SITE <host> ok <ms> -
//   SITE <host> no <ms or -> <why>        why: tls13, h2, cert, x25519, noanswer, or apple (one of Apple's: it
//                                       would work, and servers that look like them very easily get blocked)
import Foundation

struct CoverSite: Equatable, Identifiable {
    var host: String
    var ok: Bool
    var ms: Int?                 // the handshake from the server, when it answered
    var why: String              // for one that isn't ok: tls13, h2, cert, x25519, noanswer
    var isCurrent = false
    var id: String { host }

    /// Only a good one that isn't the site now can be chosen.
    var canUse: Bool { ok && !isCurrent }

    /// Why it can't be used, in words.
    var reason: String {
        switch why {
        case "tls13": return String(localized: "No TLS 1.3")
        case "h2": return String(localized: "No HTTP/2")
        case "cert": return String(localized: "Certificate not valid")
        case "x25519": return String(localized: "No X25519 key exchange")
        case "noanswer": return String(localized: "No answer")
        case "apple": return String(localized: "Apple's sites get a server blocked")
        default: return why == "-" ? String(localized: "No answer") : why
        }
    }

    /// Xray's own warning (since 26.3.27): a server that looks like one of Apple's sites very easily gets its address blocked.
    static func isApple(_ host: String) -> Bool { let h = host.lowercased(); return h.contains("apple") || h.contains("icloud") }

    /// How fast it answered.
    var time: String? { ms.map { String(localized: "\($0) ms") } }
}

struct CoverSites: Equatable {
    var current: String?
    var sites: [CoverSite]

    /// What the server said, in its own order (the good ones first, fastest first). nil: no site was listed (older tools
    /// say something else, or the answer was cut off).
    static func parse(_ out: String) -> CoverSites? {
        var current: String?
        var sites: [CoverSite] = []
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            switch f.first ?? "" {
            case "CURRENT" where f.count >= 2:
                current = f[1]
            case "SITE" where f.count >= 4:
                guard !f[1].isEmpty, !sites.contains(where: { $0.host == f[1] }) else { continue }
                sites.append(CoverSite(host: f[1], ok: f[2] == "ok", ms: Int(f[3]), why: f[safe: 4] ?? "-"))
            default: break
            }
        }
        guard !sites.isEmpty else { return nil }
        for i in sites.indices { sites[i].isCurrent = sites[i].host == current }
        return CoverSites(current: current, sites: sites)
    }

    /// `vpn-sync reality NAME sites --json` (the Mac app asks the command, which says the same in JSON): {"current", "sites": [{"host",
    /// "ok", "ms", "why"}]}. Messages the command printed before the JSON are skipped.
    static func parseJSON(_ out: String) -> CoverSites? {
        guard let a = out.firstIndex(of: "{"), let b = out.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(out[a...b].utf8)) as? [String: Any], let list = o["sites"] as? [[String: Any]] else { return nil }
        let current = o["current"] as? String
        let sites = list.compactMap { x -> CoverSite? in
            guard let host = x["host"] as? String, !host.isEmpty else { return nil }
            return CoverSite(host: host, ok: x["ok"] as? Bool ?? false, ms: x["ms"] as? Int, why: x["why"] as? String ?? "-", isCurrent: host == current)
        }
        return sites.isEmpty ? nil : CoverSites(current: current, sites: sites)
    }

    /// The same list once another site is the current one.
    func using(_ host: String) -> CoverSites {
        var c = self
        c.current = host
        for i in c.sites.indices { c.sites[i].isCurrent = c.sites[i].host == host }
        return c
    }
}
