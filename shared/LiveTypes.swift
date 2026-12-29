// Shared by the Mac and iPhone apps (Foundation only).
// What a server's live stream (vpn-status) describes: connections per VPN, speeds, services,
// connect/disconnect events and traffic over time.
import Foundation

/// `port` is the device's own (source) port, as the server sees it; nil from older server tools.
struct OVPNConn: Equatable { var realIP: String; var vpnIP: String; var rx: Int64; var tx: Int64; var since: Date; var port: Int? = nil }
struct WGPeer: Equatable { var endpoint: String?; var vpnIP: String; var rx: Int64; var tx: Int64; var handshake: Date?; var port: Int? = nil }

/// A port (or port range, for Hysteria2 port hopping) the server listens on (PORT / PORTRANGE lines).
/// vpn: openvpn, wireguard, reality, an add-on or ssh.
struct ServerPort: Hashable {
    var vpn: String
    var proto: String      // tcp or udp
    var port: Int
    var toPort: Int? = nil
    var endPort: Int { toPort ?? port }
    var isRange: Bool { endPort != port }
    /// One that never answers a stranger, or isn't a VPN's (the apps' own way in): there's nothing to say when it's silent.
    /// Pocket ID's TCP 80 is one: something listens there only while its certificate is checked. The firewalls still need
    /// it open, so it stays among the ports.
    var isQuiet: Bool { ["ssh2", "home", "relay"].contains(vpn) || (vpn == "pocketid" && proto == "tcp" && port == 80) }
    var portText: String { isRange ? "\(port)-\(endPort)" : "\(port)" }

    /// Parses PORT and PORTRANGE TSV lines (as printed by vpn-status / vpn-probe-info).
    static func parse(_ text: String) -> [ServerPort] {
        text.split(separator: "\n").compactMap { l in
            let x = l.split(separator: "\t")
            if x.count >= 4, x[0] == "PORT", let n = Int(x[3]) {
                return ServerPort(vpn: String(x[1]), proto: String(x[2]), port: n)
            }
            if x.count >= 5, x[0] == "PORTRANGE", let a = Int(x[3]), let b = Int(x[4]), a <= b {
                return ServerPort(vpn: String(x[1]), proto: String(x[2]), port: a, toPort: b > a ? b : nil)
            }
            return nil
        }
    }
}

extension Array where Element == ServerPort {
    /// "TCP 443", "UDP 500, 4500", "UDP 8444, 20000-50000", or nil when the server didn't say.
    func text(_ vpn: String) -> String? {
        let mine = filter { $0.vpn == vpn }
        guard !mine.isEmpty else { return nil }
        return Dictionary(grouping: mine, by: \.proto).sorted { $0.key < $1.key }
            .map { "\($0.key.uppercased()) " + $0.value.map(\.portText).joined(separator: ", ") }
            .joined(separator: clauseSep)
    }
}

/// An add-on on a server (vpn-addon): an extra VPN (Hysteria2, TUIC…) or a service (fail2ban…).
struct AddonInfo: Hashable, Identifiable {
    var id: String
    var kind: String       // vpn or service
    var name: String
    var isVPN: Bool { kind == "vpn" }
}

/// Add-on names as servers report them, so an add-on's ports and links read "Hysteria2", not "hysteria2".
enum AddonNames {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var names: [String: String] = ["hysteria2": "Hysteria2", "shadowsocks": "Shadowsocks 2022", "tuic": "TUIC v5", "amneziawg": "AmneziaWG", "reality-xhttp": "Reality XHTTP"]
    static func set(_ id: String, _ name: String) { lock.lock(); names[id] = name; lock.unlock() }
    static func get(_ id: String) -> String? { lock.lock(); defer { lock.unlock() }; return names[id] }
}

/// The server's CPU, memory and disk (HEALTH lines).
struct ServerHealth: Equatable {
    var cpu: Int
    var memUsed: Int64, memTotal: Int64
    var diskUsed: Int64, diskTotal: Int64
    var load: Double
    var memFraction: Double { memTotal > 0 ? Double(memUsed) / Double(memTotal) : 0 }
    var diskFraction: Double { diskTotal > 0 ? Double(diskUsed) / Double(diskTotal) : 0 }
    /// What's running low, if anything: memory or disk past 90%.
    var warnings: [String] {
        var w: [String] = []
        if memFraction >= 0.9 { w.append(String(localized: "memory is \(Int(memFraction * 100))% used")) }
        if diskFraction >= 0.9 { w.append(String(localized: "the disk is \(Int(diskFraction * 100))% full")) }
        return w
    }
}

/// The name people know a PORT line's vpn by.
func portLabel(_ vpn: String) -> String {
    switch vpn {
    case "openvpn": return "OpenVPN"
    case "wireguard": return "WireGuard"
    case "reality": return "Reality"
    case "ssh": return "SSH"
    case "ssh2": return String(localized: "SSH's second port")
    case "home": return String(localized: "Reach Home")
    case "relay": return String(localized: "Two Servers in a Row")
    default: return AddonNames.get(vpn) ?? vpn
    }
}

/// "203.0.113.5:51234", "[2001:db8::5]:51234", or the address alone without a port.
func addressWithPort(_ ip: String, _ port: Int?) -> String {
    guard let port else { return ip }
    return ip.contains(":") ? "[\(ip)]:\(port)" : "\(ip):\(port)"
}

/// The 8th field of an OVPN / WG line: the device's port, or nil ("-" or older tools).
func portField(_ f: [String]) -> Int? { f.count > 7 ? Int(f[7]) : nil }
/// Bytes per second as seen from the device: down = server→device, up = device→server.
struct Rate: Equatable { var down: Double; var up: Double }
struct ServiceState: Equatable { var state: String; var since: Date? }   // state: active, inactive, failed, missing…
struct LiveEvent: Identifiable, Equatable {
    let id = UUID()
    let time: Date
    let device: String
    let vpn: String        // "OpenVPN" / "WireGuard"
    let connected: Bool
    let ip: String
}

/// A service action waiting for confirmation. vpn: "openvpn", "wireguard", "reality", an add-on, "all" or "reboot".
struct ServiceAction: Identifiable, Equatable {
    let server: String
    let vpn: String
    let action: String     // start, stop, restart, reboot
    var id: String { "\(server)/\(vpn)/\(action)" }
    var vpnLabel: String {
        switch vpn {
        case "all", "reboot": return String(localized: "all VPNs")
        default: return portLabel(vpn)          // an add-on by its name
        }
    }
}

/// A WireGuard peer counts as connected while its last handshake is this recent
/// (clients send keepalives, so connected peers re-handshake every 2 minutes).
let wgOnlineWindow: TimeInterval = 180
let watchInterval = 3

struct TrafficPoint: Identifiable, Equatable {
    let time: Date
    let down: Double      // bytes/s, all devices
    let up: Double
    var online: Int = 0   // devices connected at that moment
    var id: Date { time }
}

/// One CPU/memory/load reading over time (buffered from HEALTH lines in the live stream).
struct HealthPoint: Identifiable, Equatable {
    let time: Date
    let cpu: Int
    let memFraction: Double
    let load: Double
    var id: Date { time }
}

/// Raw kernel TCP counters from /proc/net/snmp (NETQ lines in vpn-status).
struct NetCounters: Equatable {
    let outSegs: Int64
    let retransSegs: Int64
    let currEstab: Int
}

/// Live link quality sample computed between two NETQ snapshots.
struct LinkQualityPoint: Identifiable, Equatable {
    let time: Date
    let retransmitPct: Double   // 0...100
    let currEstab: Int
    var id: Date { time }

    /// Computes TCP retransmission % from two consecutive kernel counter readings.
    static func between(_ prev: NetCounters, _ cur: NetCounters, at time: Date) -> LinkQualityPoint? {
        let dOut = cur.outSegs - prev.outSegs
        let dRet = cur.retransSegs - prev.retransSegs
        guard dOut >= 0, dRet >= 0 else { return nil }
        let pct = dOut > 0 ? min(100, max(0, Double(dRet) / Double(dOut) * 100)) : 0
        return LinkQualityPoint(time: time, retransmitPct: pct, currEstab: cur.currEstab)
    }
}

/// Today's VPN traffic for one clock hour (0...23), from HOUR lines in vpn-usage.
struct HourTraffic: Identifiable, Equatable {
    let hour: Int          // 0...23
    let down: Int64
    let up: Int64
    var id: Int { hour }
    var total: Int64 { down + up }
    var label: String { String(format: "%02d:00", hour) }
}

/// Server traffic for one day (vnstat; in = received, out = sent).
struct DayTraffic: Identifiable, Equatable {
    private static let dateLock = NSLock()
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd HH"; f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    let day: String       // yyyy-mm-dd
    let rx: Int64
    let tx: Int64
    var id: String { day }
    var total: Int64 { rx + tx }
    var date: Date {
        Self.dateLock.lock()
        let parsed = Self.dateFormatter.date(from: day + " 12")
        Self.dateLock.unlock()
        // by way of noon: where summer time starts at midnight, that day has no 00:00
        return parsed.map { Calendar.current.startOfDay(for: $0) } ?? Date()
    }
}

struct ServerTotals: Equatable {
    let iface: String
    let todayRx: Int64, todayTx: Int64, monthRx: Int64, monthTx: Int64
}

/// An add-on's name and description in the app's language. The server's own words (English) are for
/// add-ons this app doesn't know: newer ones, and your own scripts.
enum AddonText {
    static func name(_ id: String, _ given: String) -> String {
        switch id {
        case "auto-updates": String(localized: "Security updates")
        case "swap": String(localized: "Swap file")
        default: given
        }
    }
    static func about(_ id: String, _ given: String) -> String {
        switch id {
        case "amneziawg": String(localized: "WireGuard that's harder to recognise and block. A profile and QR code per device for the AmneziaWG app. Ubuntu only; needs 900 MB of memory.")
        case "adguard": String(localized: "Blocks ads, trackers and malware for every device on the VPN, with no profile changes. Its panel opens only through the VPN.")
        case "auto-updates": String(localized: "Installs security updates every day on its own. The server isn't rebooted; VPN Sync's Reboot does that when you choose.")
        case "bbr": String(localized: "A faster TCP congestion control for long, lossy links: helps OpenVPN over TCP and Reality. Takes effect at once.")
        case "fail2ban": String(localized: "Bans addresses that keep failing SSH logins for 10 minutes. VPN Sync's own connections use keys and aren't affected.")
        case "hysteria2": String(localized: "QUIC with obfuscation, fast on long or lossy connections. A link per device for Shadowrocket, Streisand, V2Box or Hiddify.")
        case "netdata": String(localized: "Detailed live charts of CPU, memory, disk, network and services. The dashboard opens only through the VPN. Uses 100-200 MB of memory.")
        case "pocketid": String(localized: "Sign in to your own apps with a passkey instead of a password (OpenID Connect). Needs dynamic DNS, and TCP 80 for its certificate. Uses about 70 MB of memory.")
        case "shadowsocks": String(localized: "Light and widely supported; the 2022 edition resists replay and probing. A link per device for Shadowrocket, Streisand, V2Box or Outline-style apps.")
        case "swap": String(localized: "1 GB of disk that stands in for memory, so a server with 512 MB or 1 GB gets through its own updates. Not needed with 2 GB or more.")
        case "tuic": String(localized: "QUIC with BBR congestion control, low latency. A link per device for Shadowrocket, Streisand, V2Box or Hiddify.")
        default: given
        }
    }

    /// A NOTE= line of vpn-addon info. The names in it (the admin, the addresses) are the server's.
    static func note(_ given: String) -> String {
        switch given {
        case "Open the panel while connected to this server's VPN.": return String(localized: "Open the panel while connected to this server's VPN.")
        case "Open the dashboard while connected to this server's VPN.": return String(localized: "Open the dashboard while connected to this server's VPN.")
        case "Pocket ID isn't running.": return String(localized: "Pocket ID isn't running.")
        default: break
        }
        if let m = given.wholeMatch(of: #/Open the sign-in link and add a passkey within 10 minutes\. It signs you in as (.+?), works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown\./#) {
            return String(localized: "Open the sign-in link and add a passkey within 10 minutes. It signs you in as \(String(m.1)), works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown.")
        }
        if let m = given.wholeMatch(of: #/Dynamic DNS is off\. Pocket ID and its passkeys work only while (\S+) still leads to this server: turn dynamic DNS on again with that name\./#) {
            return String(localized: "Dynamic DNS is off. Pocket ID and its passkeys work only while \(String(m.1)) still leads to this server: turn dynamic DNS on again with that name.")
        }
        if let m = given.wholeMatch(of: #/Pocket ID moves to (\S+) once there is a certificate for it\. The passkeys made for (\S+) stop working then\./#) {
            return String(localized: "Pocket ID moves to \(String(m.1)) once there is a certificate for it. The passkeys made for \(String(m.2)) stop working then.")
        }
        return given
    }

    /// Why the server didn't install Pocket ID, from what vpn-sync printed: the server's own sentence, in the app's
    /// language when it's one of the known ones. nil: vpn-addon didn't get to refuse (no connection, say).
    static func pocketIDRefusal(_ out: String) -> String? {
        // (without dynamic DNS vpn-sync says it itself, before anything on the server is asked to change)
        if out.contains("vpn-sync: Pocket ID needs dynamic DNS on this server first") {
            return String(localized: "Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one")
        }
        let said = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("server: ") }.map { String($0.dropFirst("server: ".count)) }
        guard let end = said.last(where: { $0.hasPrefix("vpn-addon: ") }) else { return nil }
        let why = said.last { !$0.hasPrefix("vpn-addon: ") } ?? String(end.dropFirst("vpn-addon: ".count))
        if why.hasPrefix("Pocket ID needs dynamic DNS on this server first") {
            return String(localized: "Pocket ID needs dynamic DNS on this server first: a passkey belongs to a name, and an IP address can't have one")
        }
        if why.hasPrefix("AdGuard Home's panel has TCP 80") {
            return String(localized: "AdGuard Home's panel has TCP 80, which the certificate checks need: remove AdGuard Home and install it again after this (its panel then uses 3001)")
        }
        if let m = why.wholeMatch(of: #/Let's Encrypt didn't give a certificate for (\S+) \(is TCP 80 open\?\)/#) {
            return String(localized: "Let's Encrypt didn't give a certificate for \(String(m.1)) (is TCP 80 open?)")
        }
        return why
    }
}

/// What vpn-addon info says about a service with a panel (Pocket ID, AdGuard Home, Netdata). The sign-in link and the
/// password are secrets: asked for when they're shown, and kept nowhere.
struct ServiceInfo: Equatable {
    var panel: String?
    /// Pocket ID's one-time link, which signs its admin in; only while the admin has no passkey.
    var signIn: String?
    var user: String?, password: String?
    var note: String?

    /// The add-ons that have something to show.
    static let shown: Set<String> = ["adguard", "netdata", "pocketid"]

    /// The name in the panel's address: Pocket ID's is the one its passkeys belong to.
    var panelName: String? { panel.flatMap { URL(string: $0)?.host } }

    static func parse(_ out: String) -> ServiceInfo {
        var i = ServiceInfo()
        for line in out.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            switch line[..<eq] {
            case "PANEL": if value.hasPrefix("https://") || value.hasPrefix("http://") { i.panel = value }
            case "SIGNIN": if value.hasPrefix("https://") { i.signIn = value }
            case "USER": i.user = value
            case "PASSWORD": i.password = value
            case "NOTE": i.note = AddonText.note(value)
            default: break
            }
        }
        return i
    }
}
