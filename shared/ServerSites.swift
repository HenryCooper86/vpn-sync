// Which sites use the VPN on one device (vpn-sub sites on the server): the choice, and where a site then goes.
import Foundation

struct ServerSites: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        case everything, but, only
        var id: String { rawValue }
        var title: String {
            switch self {
            case .everything: return String(localized: "Everything")
            case .but: return String(localized: "All but some")
            case .only: return String(localized: "Only some")
            }
        }
        var about: String {
            switch self {
            case .everything: return String(localized: "All sites use the VPN")
            case .but: return String(localized: "Chosen sites go direct")
            case .only: return String(localized: "The rest goes direct")
            }
        }
    }
    enum Group: String, CaseIterable, Identifiable {
        case cn, streaming, ai, social
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cn: return String(localized: "Sites in China")
            case .streaming: return String(localized: "Streaming")
            case .ai: return String(localized: "AI apps")
            case .social: return String(localized: "Social")
            }
        }
    }
    static let most = 200       // (sites of one's own; the server takes 300 in all)

    var mode = Mode.but
    var groups: Set<Group> = []
    /// The device's own sites, in the order they were added.
    var own: [String] = []
    /// It chose for itself; otherwise this is what goes for every device of the server.
    var chosen = false
    /// The sites of each group, as the server has them.
    var known: [Group: [String]] = [:]

    var pickTitle: String { mode == .only ? String(localized: "Only these use the VPN") : String(localized: "These go direct") }
    /// All but nothing, or only nothing, isn't a choice.
    var complete: Bool { mode == .everything || !groups.isEmpty || !own.isEmpty }
    var words: [String] { mode == .everything ? [mode.rawValue] : [mode.rawValue] + Group.allCases.filter { groups.contains($0) }.map(\.rawValue) + own }
    /// The same for the server's own tool (every word is letters, digits, dots and dashes by now).
    var toolWords: [String] { mode == .everything ? [mode.rawValue] : [mode.rawValue] + Group.allCases.filter { groups.contains($0) }.map { "@" + $0.rawValue } + own }
    func same(as o: ServerSites) -> Bool { mode == o.mode && (mode == .everything || (groups == o.groups && own == o.own)) }

    /// Whether a site goes through the VPN, by the same rule as the profile; nil for what isn't a site.
    func throughVPN(_ typed: String) -> Bool? {
        guard let q = Self.site(typed) else { return nil }
        if mode == .everything { return true }
        let under = { (d: String) in q == d || q.hasSuffix("." + d) }
        let hit = own.contains(where: under) || groups.contains { (known[$0] ?? []).contains(where: under) }
        return mode == .only ? hit : !hit
    }

    /// What was typed or copied from a browser, as the site it is: example.com. Nil when it's none.
    static func site(_ typed: String) -> String? {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        s = String(s.prefix { !"/?#:".contains($0) })
        if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        while s.hasSuffix(".") { s = String(s.dropLast()) }
        // (a name in another script, as the internet has it: URLComponents does that)
        if s.contains(where: { !$0.isASCII }) { s = URLComponents(string: "https://" + s)?.encodedHost?.lowercased() ?? s }
        guard s.count <= 120, s.wholeMatch(of: #/([a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9\-]{0,61}[a-z0-9]/#) != nil else { return nil }
        return s
    }

    /// vpn-sub sites: SITES <mode> <device|server>, SITE <@group|site>, SITEGROUP <group> <sites...>
    static func parse(_ out: String) -> ServerSites? {
        var s = ServerSites(), said = false
        for l in out.split(whereSeparator: \.isNewline) {
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch f[0] {
            case "SITES" where f.count >= 3: guard let m = Mode(rawValue: f[1]) else { return nil }; s.mode = m; s.chosen = f[2] == "device"; said = true
            case "SITE" where f.count >= 2:
                if f[1].hasPrefix("@") { if let g = Group(rawValue: String(f[1].dropFirst())) { s.groups.insert(g) } }
                else if let d = site(f[1]) { s.own.append(d) }
            case "SITEGROUP" where f.count >= 3: if let g = Group(rawValue: f[1]) { s.known[g] = f[2].split(separator: " ").map(String.init) }
            default: break
            }
        }
        return said ? s : nil
    }

    static func off(_ out: String) -> Bool { out.contains("subscriptions are off") }
}
