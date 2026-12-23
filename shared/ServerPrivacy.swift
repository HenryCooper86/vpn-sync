// Shared by the Mac and iPhone apps (Foundation only).
// The privacy switches of a server (vpn-privacy, and vpn-sync privacy on the Mac): one tab-separated line per switch,
// "PRIVACY <apart|dns|logs|internals> <on|off> <choice|-> <problem|->".
import Foundation

struct ServerPrivacy: Equatable {
    enum Key: String, CaseIterable, Identifiable {
        case apart, dns, logs, internals
        var id: String { rawValue }
        var title: String {
            switch self {
            case .apart: return String(localized: "Keep devices apart")
            case .dns: return String(localized: "Encrypted DNS")
            case .logs: return String(localized: "Keep fewer logs")
            case .internals: return String(localized: "Hide the server's internals")
            }
        }
        /// What it does when it's on, in a sentence.
        func about(_ server: String) -> String {
            switch self {
            case .apart: return String(localized: "A guest's phone can't reach your other devices.")
            case .dns: return String(localized: "The names of the sites you visit leave \(server) encrypted.")
            case .logs: return String(localized: "Connection logs on the server are deleted sooner.")
            case .internals: return String(localized: "Devices can't ask the cloud provider for details about \(server).")
            }
        }
    }
    struct Switch: Equatable {
        var on = false
        /// same or all (who is let through), a DNS provider or adguard, how many days
        var choice: String?
        var problem: String?
    }

    var switches: [Key: Switch] = [:]
    subscript(_ k: Key) -> Switch { switches[k] ?? Switch() }

    static let providers = [("quad9", "Quad9"), ("cloudflare", "Cloudflare"), ("mullvad", "Mullvad"), ("alidns", String(localized: "AliDNS (China)"))]
    static let dayChoices = [1, 3, 7, 14, 30]
    static func providerName(_ id: String) -> String { providers.first { $0.0 == id }?.1 ?? id }

    var onCount: Int { Key.allCases.filter { self[$0].on }.count }
    var allOn: Bool { onCount == Key.allCases.count }
    /// Each of them is on and works.
    var allGood: Bool { allOn && !Key.allCases.contains { self[$0].problem != nil } }
    /// One person's devices still reach each other.
    var samePerson: Bool { self[.apart].choice != "all" }
    /// AdGuard Home looks names up there: what it asks is set in its own panel.
    var adGuard: Bool { self[.dns].choice == "adguard" }
    var provider: String { self[.dns].choice.flatMap { c in Self.providers.contains { $0.0 == c } ? c : nil } ?? "quad9" }
    var days: Int { self[.logs].choice.flatMap(Int.init) ?? 1 }

    var headline: String {
        allOn ? String(localized: "Everything is on") : onCount == 0 ? String(localized: "Nothing is on yet") : String(localized: "\(onCount) of \(Key.allCases.count) on")
    }
    /// What is missing, the weightiest first; or that nothing is.
    func summary(_ server: String) -> String {
        if let k = Key.allCases.first(where: { self[$0].on && self[$0].problem != nil }) { return problem(k) ?? "" }
        switch Key.allCases.first(where: { !self[$0].on }) {
        case .apart: return String(localized: "Any device can reach the others.")
        case .dns: return String(localized: "Site names leave \(server) in the clear.")
        case .logs: return String(localized: "Logs stay until the server needs the space.")
        case .internals: return String(localized: "Devices can ask the cloud provider about \(server).")
        case nil: return String(localized: "Devices are kept apart, site names are encrypted, and logs don't stay long.")
        }
    }
    /// A switch's problem in the app's language (one it doesn't know: as the server put it).
    func problem(_ k: Key) -> String? {
        guard let p = self[k].problem else { return nil }
        if p.hasSuffix(" doesn't answer") { return String(localized: "\(String(p.dropLast(" doesn't answer".count))) doesn't answer right now, so sites may not open.") }
        if p == "AdGuard Home has stopped" { return String(localized: "AdGuard Home has stopped, so sites may not open.") }
        if p.hasPrefix("AdGuard Home doesn't take the names") { return String(localized: "AdGuard Home doesn't answer Reality and the add-ons here, so their site names leave in the clear.") }
        if p == "AdGuard Home isn't running" { return String(localized: "AdGuard Home isn't running, so site names leave in the clear.") }
        if p == "the resolver isn't running" { return String(localized: "The server's DNS resolver isn't running, so sites may not open.") }
        if p.hasPrefix("its rules aren't in the firewall") { return String(localized: "Its firewall rules are missing; the server puts them back within a minute.") }
        if p.hasPrefix("OpenVPN has client-to-client on") { return String(localized: "OpenVPN's own client-to-client setting is on, so devices on OpenVPN still reach each other.") }
        return p
    }

    /// Why a change was refused, in the app's language; nil: something else
    static func refusal(_ out: String) -> String? {
        guard let m = out.firstMatch(of: #/(\w+) doesn't answer this server over TLS/#) else { return nil }
        return String(localized: "\(String(m.1)) doesn't answer this server, so nothing was changed. Try another provider.")
    }

    /// The words after "vpn-privacy" (and "vpn-sync privacy SERVER") that turn a switch on or off; choice: a DNS provider or a number of days.
    static func command(_ k: Key, on: Bool, choice: String? = nil, samePerson: Bool? = nil) -> [String] {
        switch k {
        case .apart: return ["apart", on ? "on" : "off"] + (samePerson.map { ["--same-person", $0 ? "on" : "off"] } ?? [])
        case .dns: return ["dns", on ? choice ?? "quad9" : "off"]
        case .logs: return ["logs", on ? choice ?? "1" : "off"]
        case .internals: return ["internals", on ? "on" : "off"]
        }
    }

    /// nil: none of the lines
    static func parse(_ out: String) -> ServerPrivacy? {
        func field(_ s: String) -> String? { s == "-" || s.isEmpty ? nil : s }
        var p = ServerPrivacy()
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            guard f.count >= 5, f[0] == "PRIVACY", let k = Key(rawValue: f[1]), f[2] == "on" || f[2] == "off" else { continue }
            p.switches[k] = Switch(on: f[2] == "on", choice: field(f[3]), problem: field(f[4]))
        }
        return p.switches.isEmpty ? nil : p
    }
}
