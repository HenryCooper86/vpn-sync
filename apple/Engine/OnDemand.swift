// When the system connects and disconnects this Mac or iPhone by itself (NEOnDemandRule). The same choices, with the same
// rules, as the profile the server makes for another Apple device (server/lib/subauto.py, "Connect Automatically…");
// tests/test_tunnel.sh compares the two. Only in builds with VPNSYNC_TUNNEL.
import Foundation
import NetworkExtension

/// One rule, apart from the system's own classes: a Mac has none for mobile data, and a phone none for a cable.
struct LinkRule: Equatable {
    enum Network: String { case wifi = "WiFi", cellular = "Cellular", ethernet = "Ethernet" }
    var connect: Bool
    /// nil: on every network.
    var network: Network?
    var wifi: [String] = []

    /// What the choices of this device come to; nil: only the person connects. `atStart` alone is "Always": the system
    /// connects at the start, and again when the connection drops, until the person presses Disconnect (which takes the
    /// rules away). Away from trusted Wi-Fi does that too, so it comes first. `mobileOnly` is a phone's.
    static func mode(atStart: Bool, away: Bool, mobileOnly: Bool, phone: Bool) -> AutoConnect.Mode? {
        if away { return mobileOnly && phone ? .mobile : .away }
        return atStart ? .always : nil
    }

    static func rules(_ mode: AutoConnect.Mode?, wifi: [String], phone: Bool) -> [LinkRule] {
        let other: Network = phone ? .cellular : .ethernet
        switch mode {
        case nil: return []
        case .always: return [LinkRule(connect: true)]
        case .mobile: return [LinkRule(connect: true, network: other), LinkRule(connect: false, network: .wifi)]
        case .away:
            // (a rule for no names at all would be one for every Wi-Fi: with none trusted, none is left alone)
            let trusted = wifi.isEmpty ? [] : [LinkRule(connect: false, network: .wifi, wifi: wifi)]
            return trusted + [LinkRule(connect: true, network: .wifi), LinkRule(connect: true, network: other)]
        }
    }

    var system: NEOnDemandRule {
        let r: NEOnDemandRule = connect ? NEOnDemandRuleConnect() : NEOnDemandRuleDisconnect()
        switch network {
        case nil: r.interfaceTypeMatch = .any
        case .wifi: r.interfaceTypeMatch = .wiFi
        case .cellular:
            #if os(iOS)
            r.interfaceTypeMatch = .cellular
            #endif
        case .ethernet:
            #if os(macOS)
            r.interfaceTypeMatch = .ethernet
            #endif
        }
        if !wifi.isEmpty { r.ssidMatch = wifi }
        return r
    }
}
