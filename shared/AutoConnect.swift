// Connect Automatically: when a device's WireGuard turns itself on. The server makes a one-time setup page with a profile
// that says so (vpn-sub invite --auto); WireGuard's own app does it from then on. For iPhone, iPad and Mac; Android has its
// own switch for "always", which the same page explains.
import Foundation

enum AutoConnect {
    enum Mode: String, CaseIterable, Identifiable {
        case away, always, mobile
        var id: String { rawValue }
        var title: String {
            switch self {
            case .away: return String(localized: "Away from home")
            case .always: return String(localized: "Always")
            case .mobile: return String(localized: "Mobile data only")
            }
        }
        var about: String {
            switch self {
            case .away: return String(localized: "On mobile data and any Wi-Fi you don't trust")
            case .always: return String(localized: "On every network, all day")
            case .mobile: return String(localized: "Wi-Fi is left alone")
            }
        }
    }

    /// What a device can do: a Mac has no mobile data, and Android can't tell one Wi-Fi from another here.
    /// Empty: not at all (a TV, a PC).
    static func modes(_ kind: DeviceKind) -> [Mode] {
        switch kind {
        case .iphone, .ipad, .phone, .tablet, .unknown: return Mode.allCases
        case .mac, .laptop: return [.away, .always]
        case .androidPhone: return [.always]
        case .windows, .linux, .androidTV, .appleTV, .tv: return []
        }
    }

    // MARK: Wi-Fi names

    static let wifiMax = 20
    /// A name as it's typed, without the spaces around it.
    static func clean(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Why this can't be added, or nil. (As the server checks it: 1 to 32 bytes; upper and lower case count.)
    static func problem(_ name: String, in list: [String]) -> String? {
        let n = clean(name)
        if n.isEmpty { return nil }
        if n.utf8.count > 32 || n.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) || $0.value == 0x2028 || $0.value == 0x2029 }) {
            return String(localized: "That can't be the name of a Wi-Fi network.")
        }
        if list.contains(n) { return String(localized: "\(n) is already in the list.") }
        if list.count >= wifiMax { return String(localized: "That's as many as fit.") }
        return nil
    }

    /// Whether a link can be made.
    static func ready(_ mode: Mode, _ wifi: [String]) -> Bool { mode != .away || !wifi.isEmpty }

    // MARK: a day with the device

    struct Stop: Equatable, Identifiable {
        var place: String
        var on: Bool
        var id: String { place }
    }

    /// Four places of a day and whether the VPN is on there: the first two trusted networks stand for home and the office.
    static func day(_ mode: Mode, _ wifi: [String]) -> [Stop] {
        let home = mode == .away ? !wifi.isEmpty : false, office = mode == .away ? wifi.count > 1 : false
        return [Stop(place: String(localized: "Home"), on: mode == .always || mode == .away && !home),
                Stop(place: String(localized: "On the way"), on: true),
                Stop(place: String(localized: "Office"), on: mode == .always || mode == .away && !office),
                Stop(place: String(localized: "Café"), on: mode != .mobile)]
    }

    static func note(_ who: String, _ kind: DeviceKind) -> String {
        switch kind {
        case .androidPhone: return String(localized: "\(who) needs the free WireGuard app. On Android the VPN then stays on everywhere: it can't tell one Wi-Fi from another here.")
        case .mac, .laptop: return String(localized: "\(who) needs the free WireGuard app, then allows this once in System Settings. To change it later, send a new link.")
        default: return String(localized: "\(who) needs the free WireGuard app, then allows this once in Settings. To change it later, send a new link.")
        }
    }

    // MARK: making the link

    static let hours = 24
    /// For `vpn-sync sub SERVER`.
    static func arguments(_ device: String, _ mode: Mode, _ wifi: [String]) -> [String] {
        ["invite", device, "--auto", mode.rawValue] + (mode == .away ? wifi.flatMap { ["--trust", $0] } : [])
    }
    /// For `vpn-sub` on the server, with what goes over stdin.
    static func command(_ device: String, _ mode: Mode, _ wifi: [String]) -> (words: [String], stdin: Data?) {
        (["invite", device, "--hours", String(hours), "--auto", mode.rawValue], mode == .away ? Data(wifi.map { $0 + "\n" }.joined().utf8) : Data())
    }
}
