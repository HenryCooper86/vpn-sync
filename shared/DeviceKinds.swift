// Shared by the Mac and iPhone apps (Foundation only).
// What kind of device a VPN profile is used on: what the OpenVPN client reported (IV_PLAT /
// IV_GUI_VER, via vpn-status DEVINFO), else a guess from the name. WireGuard clients report nothing,
// so a WireGuard-only device is guessed from its name. Each app has its own icons, and the Mac lets
// the user choose the kind (the raw values are what it saves).
import Foundation

enum DeviceKind: String, CaseIterable, Identifiable {
    case mac, iphone, ipad, androidPhone, androidTV, appleTV, windows, linux, phone, tablet, tv, laptop, unknown
    var id: String { rawValue }

    /// The OpenVPN report, else the name.
    static func of(_ name: String, platform: String?) -> DeviceKind {
        platform.flatMap { from(platform: $0, name: name) } ?? guess(name: name)
    }

    /// From the OpenVPN client's report, refined by the name (Android doesn't say phone, tablet or TV).
    static func from(platform: String, name: String) -> DeviceKind? {
        let n = name.lowercased()
        switch platform.lowercased() {
        case "ios": return n.contains("ipad") ? .ipad : (isTV(n) ? .appleTV : .iphone)
        case "android": return isTV(n) ? .androidTV : (isTablet(n) ? .tablet : .androidPhone)
        case "mac": return .mac
        case "win", "windows": return .windows
        case "linux": return isTV(n) ? .tv : .linux
        default: return nil
        }
    }

    /// A guess from the device name alone.
    static func guess(name: String) -> DeviceKind {
        let n = name.lowercased()
        func has(_ words: String...) -> Bool { words.contains { n.contains($0) } }
        if has("ipad") { return .ipad }
        if has("iphone") { return .iphone }
        if has("appletv", "apple-tv", "apple_tv") { return .appleTV }
        if has("androidtv", "android-tv", "android_tv", "firetv", "fire-tv", "shield") { return .androidTV }
        if isTV(n) { return .tv }
        if isTablet(n) { return .tablet }
        if isMac(n) { return .mac }
        if has("android", "pixel", "galaxy", "samsung", "xiaomi", "huawei", "oneplus") { return .androidPhone }
        if has("windows", "win10", "win11", "desktop") || words(n).contains("pc") { return .windows }
        if has("linux", "ubuntu") { return .linux }
        if has("laptop", "book") { return .laptop }
        if has("phone", "mobile") { return .phone }
        return .unknown
    }

    /// "tab" only as a word ("galaxy-tab", "tab2"): it's in "stable" and "table" too.
    private static func isTablet(_ n: String) -> Bool { n.contains("tablet") || n.contains("galaxytab") || words(n).contains("tab") }
    /// "tv" at a word's start or end ("living-room-tv", "tv2", "samsungtv", "tvroom", "mitvbox"): not inside
    /// a name ("matvey"), nor the names that start with it ("tvrtko", "tvrdy").
    private static func isTV(_ n: String) -> Bool {
        words(n).contains { w in w.hasSuffix("tv") || w.hasPrefix("tv") && !w.hasPrefix("tvrt") && !w.hasPrefix("tvrd") || ["tvbox", "tvstick", "mitv"].contains { w.contains($0) } }
    }
    /// "mac" at a word's end ("henrys-mac", "workmac"), or a Mac's own name ("macbookair", "imacpro", "macvm"):
    /// not a name that only starts with it ("mackenzie").
    private static func isMac(_ n: String) -> Bool {
        words(n).contains { w in
            w.hasSuffix("mac") || w.hasPrefix("imac") || ["macbook", "macmini", "macpro", "macstudio", "macair", "macos"].contains { w.contains($0) } || w == "macvm"
        }
    }
    private static func words(_ n: String) -> Set<Substring> { Set(n.split { !$0.isLetter }) }
}

/// "net.openvpn.connect.ios_3.7.4-7008" / "OCmacOS_3.8.1-5790" → "OpenVPN Connect 3.7.4"; nil when not reported
func prettyClientApp(_ raw: String) -> String? {
    guard raw != "-", !raw.isEmpty else { return nil }
    let version = raw.firstIndex(of: "_").map {
        String(raw[raw.index(after: $0)...].split(separator: "-").first ?? "")
    } ?? ""
    let lower = raw.lowercased()
    if lower.contains("openvpn.connect") || lower.hasPrefix("ocmacos") || lower.hasPrefix("ocwindows") {
        return version.isEmpty ? "OpenVPN Connect" : "OpenVPN Connect \(version)"
    }
    return raw
}
