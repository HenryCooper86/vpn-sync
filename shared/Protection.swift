// Am I protected?: one answer from what the internet and this device say. Which address do public services see, over IPv4
// and IPv6; does each DNS server lie on the VPN's side; is the VPN a tunnel, or a proxy that some programs use and others
// don't. The asking is in ProtectionCheck.swift; here is what it means.
import Foundation
#if os(iOS)
import UIKit
#endif

struct Protection: Equatable {
    /// How traffic leaves: through a VPN's interface, a proxy set in the system, or neither.
    enum Way: Equatable { case tunnel, proxy, open }
    struct Resolver: Equatable {
        enum Side: Equatable { case inside, outside, own }          // through the tunnel; around it; a program on this device
        var address: String
        var side: Side
    }
    /// What was found. (nil: nobody answered)
    struct Seen: Equatable {
        var v4: String?
        var v6: String?
        var way: Way
        /// IPv6 leaves around the tunnel.
        var v6Outside = false
        var resolvers: [Resolver] = []
        /// Some addresses leave around the tunnel, as a China Direct profile has it.
        var split = false
    }

    enum Key: String, CaseIterable, Identifiable { case address, names, around; var id: String { rawValue } }
    enum Level: Equatable { case good, bad, unknown }
    struct Row: Equatable, Identifiable {
        var key: Key
        var level: Level
        var title: String
        var text: String
        var id: String { key.rawValue }
    }

    let seen: Seen
    /// The server the internet sees in this device's place.
    let server: String?
    /// "this Mac", in the middle of a sentence.
    let here: String

    /// servers: each one's addresses.
    init(_ seen: Seen, servers: [String: Set<String>], here: String = Protection.thisDevice) {
        self.seen = seen; self.here = here
        // (IPv4 counts when there is some: ours over IPv6 alone hides only half)
        let a = (seen.v4 ?? seen.v6).map(Self.plain)
        server = servers.filter { s in s.value.contains { Self.plain($0) == a } }.keys.sorted().first
    }

    #if os(macOS)
    static let thisDevice = String(localized: "this Mac")
    static let deviceTitle = String(localized: "This Mac")
    #else
    static let thisDevice = UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "this iPad") : String(localized: "this iPhone")
    static let deviceTitle = UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "This iPad") : String(localized: "This iPhone")
    #endif

    /// An address as one spelling, so that two can be compared.
    static func plain(_ a: String) -> String {
        let a = a.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n"))
        var six = in6_addr(), out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_pton(AF_INET6, a, &six) == 1, inet_ntop(AF_INET6, &six, &out, socklen_t(INET6_ADDRSTRLEN)) != nil else { return a }
        return String(cString: out)
    }

    /// No VPN on this device, and still a server's address: it's on the server's own network, or behind a router that uses the VPN.
    var bare: Bool { server != nil && seen.way == .open }
    /// This device's own VPN leads to the server.
    var through: Bool { server != nil && !bare }

    // MARK: the answer

    enum Answer: Equatable { case yes, almost, no, offline }
    var answer: Answer {
        if seen.v4 == nil && seen.v6 == nil { return .offline }
        guard server != nil else { return .no }
        return bare || rows.contains { $0.level == .bad } ? .almost : .yes
    }

    var headline: String {
        switch answer {
        case .yes: return String(localized: "You're protected")
        case .no: return String(localized: "You're not protected")
        case .offline: return String(localized: "Nobody answered")
        case .almost where bare: return String(localized: "No VPN on \(here)")
        case .almost:
            return row(.names).level == .bad ? String(localized: "Almost: site names are leaking")
                : seen.way == .proxy ? String(localized: "Almost: some programs go around the VPN")
                : String(localized: "Almost: IPv6 goes around the VPN")
        }
    }

    var summary: String {
        let s = server ?? ""
        switch answer {
        case .yes where seen.split: return String(localized: "Your traffic goes through \(s), except to sites the VPN's profile sends directly.")
        case .almost where bare: return String(localized: "Websites see \(s)'s address all the same: the network you're on is \(s)'s own, or goes through it.")
        case .yes: return row(.names).level == .unknown ? String(localized: "Your traffic goes through \(s).") : String(localized: "Everything from \(here) goes through \(s).")
        case .almost:
            return row(.names).level == .bad ? String(localized: "Your traffic goes through \(s), but your local network can see which sites you open.")
                : seen.way == .proxy ? String(localized: "\(s) carries the programs that use the proxy set on \(here), and no others.")
                : String(localized: "Your traffic goes through \(s), except to sites that are reached over IPv6.")
        case .no:
            return seen.way == .open ? String(localized: "The internet sees \(here) as it is. Connect the VPN, then check again.")
                : seen.way == .proxy ? String(localized: "A proxy is on, but the internet doesn't see one of your servers.")
                : String(localized: "A VPN is on, but the internet doesn't see one of your servers.")
        case .offline: return String(localized: "Is \(here) online? Check again in a moment.")
        }
    }

    var rows: [Row] { Key.allCases.map(row) }

    func row(_ k: Key) -> Row {
        let s = server ?? ""
        func r(_ l: Level, _ t: String, _ x: String) -> Row { Row(key: k, level: l, title: t, text: x) }
        let unknown = String(localized: "Not known: nobody answered.")
        switch k {
        case .address:
            guard let a = seen.v4 ?? seen.v6 else { return r(.unknown, String(localized: "Your address"), unknown) }
            if bare { return r(.unknown, String(localized: "Websites see \(s)'s address"), String(localized: "It's this network's, not hidden by a VPN on \(here).")) }
            // (what is seen over IPv4 counts; IPv6 has its own row)
            if let server { return r(.good, String(localized: "Your address is hidden"), String(localized: "Websites see \(server)'s address, not yours.")) }
            return r(.bad, seen.way == .open ? String(localized: "Your address is visible") : String(localized: "Another address than your servers'"), String(localized: "Websites see \(a)."))
        case .names:
            let good = String(localized: "Site names stay private"), bad = String(localized: "Site names are visible")
            if seen.way == .proxy, server != nil { return r(.good, good, String(localized: "\(s) looks them up for the programs that use the proxy.")) }
            if let x = seen.resolvers.first(where: { $0.side == .outside }) {
                if bare { return r(.unknown, String(localized: "Site names"), String(localized: "\(here.first!.uppercased() + here.dropFirst()) asks \(x.address) for them.")) }
                return r(.bad, bad, String(localized: "\(here.first!.uppercased() + here.dropFirst()) asks \(x.address) for them, outside the VPN."))
            }
            if seen.resolvers.isEmpty || seen.resolvers.contains(where: { $0.side == .own }) {
                return r(.unknown, String(localized: "Site names"), seen.resolvers.isEmpty ? String(localized: "It isn't known who looks them up.") : String(localized: "A program on \(here) looks them up; where it asks can't be seen from here."))
            }
            return r(.good, good, server == nil ? String(localized: "They are looked up through the VPN.") : String(localized: "They are looked up through \(s)."))
        case .around:
            let good = String(localized: "Nothing slips around the VPN")
            if seen.v4 == nil && seen.v6 == nil { return r(.unknown, String(localized: "Around the VPN"), unknown) }
            if bare { return r(.unknown, String(localized: "Around the VPN"), String(localized: "No VPN is on.")) }
            if seen.way == .open { return r(.bad, String(localized: "Everything goes around it"), String(localized: "No VPN is on.")) }
            if seen.way == .proxy { return r(.bad, String(localized: "Some programs go around the VPN"), String(localized: "Those that don't use the proxy connect directly.")) }
            if let a = seen.v6, seen.v6Outside { return r(.bad, String(localized: "IPv6 goes around the VPN"), String(localized: "Websites can also see \(a), which is yours.")) }
            if seen.split { return r(.unknown, String(localized: "Some sites go directly"), String(localized: "The VPN's profile leaves them out, as China Direct does for Chinese sites.")) }
            if seen.v6 != nil {
                return r(.good, good, server == nil ? String(localized: "IPv6 goes through the VPN too.") : String(localized: "IPv6 goes through \(s) too."))
            }
            return r(.good, good, String(localized: "There is no IPv6 here that could."))
        }
    }

    // MARK: what helps

    /// What to do about a row that isn't good, in steps; the DNS server to copy, when one is set by hand.
    static let resolver = "9.9.9.9"
    func fix(_ k: Key) -> [String] {
        guard row(k).level == .bad, answer == .almost else { return [] }
        #if os(macOS)
        let settings = String(localized: "Still so? In System Settings, open Network, your Wi-Fi or Ethernet, then Details.")
        #else
        let settings = String(localized: "Still so? In Settings, open Wi-Fi, then the ⓘ next to your network.")
        #endif
        switch k {
        case .address: return []
        case .names:
            return [String(localized: "Turn the VPN off and on again, then check again. Most times that does it."), settings,
                    String(localized: "Under DNS, remove what is there and add \(Self.resolver). It is then asked through the VPN.")]
        case .around where seen.way == .proxy:
            return [String(localized: "In your VPN app, turn on TUN or VPN mode in place of the system proxy. Then every program goes through it.")]
        case .around:
            #if os(macOS)
            return [String(localized: "Connect with WireGuard in place of OpenVPN: it takes IPv6 along."), settings,
                    String(localized: "Under TCP/IP, set Configure IPv6 to Link-Local Only.")]
            #else
            return [String(localized: "Connect with WireGuard in place of OpenVPN: it takes IPv6 along."),
                    String(localized: "Or use mobile data or another Wi-Fi: this one gives IPv6 addresses.")]
            #endif
        }
    }

    /// Under the picture of the route: what goes past the server.
    var past: String? {
        guard answer == .almost, !bare else { return nil }
        if row(.names).level == .bad, let x = seen.resolvers.first(where: { $0.side == .outside }) { return String(localized: "Site names go straight from \(here) to \(x.address)") }
        return seen.way == .proxy ? String(localized: "Programs without the proxy go straight to the internet") : String(localized: "IPv6 goes straight from \(here) to the internet")
    }

    static let note = String(localized: "Asks public services which address they see. Nothing about you or your servers is sent.")
}
