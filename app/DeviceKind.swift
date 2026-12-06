// How the Mac shows the kinds of device (the rules are in shared/DeviceKinds.swift): names, icons and
// the user's own choice, which comes before what the OpenVPN client reported and the device's name.
import SwiftUI

extension DeviceKind {
    var label: String {
        switch self {
        case .mac: return "Mac"
        case .iphone: return "iPhone"
        case .ipad: return "iPad"
        case .androidPhone: return String(localized: "Android phone")
        case .androidTV: return String(localized: "Android TV")
        case .appleTV: return "Apple TV"
        case .windows: return String(localized: "Windows PC")
        case .linux: return "Linux"
        case .phone: return String(localized: "Phone")
        case .tablet: return String(localized: "Tablet")
        case .tv: return String(localized: "TV")
        case .laptop: return String(localized: "Laptop")
        case .unknown: return String(localized: "Unknown device")
        }
    }

    var icon: String {
        switch self {
        case .mac, .laptop: return "laptop"
        case .iphone, .androidPhone, .phone: return "smartphone"
        case .ipad, .tablet: return "tablet"
        case .androidTV, .appleTV, .tv: return "tv"
        case .windows, .linux: return "monitor"
        case .unknown: return "circle-help"
        }
    }

    /// Choices offered in the Device Type menu.
    static let choices: [DeviceKind] = [.mac, .iphone, .ipad, .androidPhone, .androidTV, .appleTV, .windows, .linux, .laptop]
}

extension Model {
    private var kindOverrides: [String: String] {
        (UserDefaults.standard.dictionary(forKey: "deviceKinds") as? [String: String]) ?? [:]
    }

    /// The user's choice, else the OpenVPN report, else a guess from the name.
    func deviceKind(_ name: String, server s: String? = nil) -> DeviceKind {
        let srv = s ?? server
        if let raw = kindOverrides["\(srv)/\(name)"], let k = DeviceKind(rawValue: raw) { return k }
        return DeviceKind.of(name, platform: watchers[srv]?.devInfo[name]?.platform)
    }

    func deviceKindIsManual(_ name: String) -> Bool { kindOverrides["\(server)/\(name)"] != nil }

    /// The VPN app the device reported, if any ("OpenVPN Connect 3.7.4").
    func deviceApp(_ name: String) -> String? { live?.devInfo[name].flatMap { prettyClientApp($0.app) } }

    func setDeviceKind(_ name: String, _ kind: DeviceKind?) {
        var o = kindOverrides
        o["\(server)/\(name)"] = kind?.rawValue
        UserDefaults.standard.set(o, forKey: "deviceKinds")
        objectWillChange.send()
    }
}
