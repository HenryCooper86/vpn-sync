// Shared by the Mac and iPhone apps (Foundation only).
// Made-up blocking checks for the demo's 24-hour report: OpenVPN was blocked for 50 minutes.
import Foundation

enum DemoReport {
    static func checks(_ server: String, now: Date = Date()) -> [ReachLog.Check] {
        guard DemoData.server(server) != nil else { return [] }
        let from = now.addingTimeInterval(-86_400)
        return stride(from: 8 * 60, to: 24 * 60, by: 5).map { m in
            let bad = server == "Tokyo" && (702...752).contains(m)
            return ReachLog.Check(time: from.addingTimeInterval(Double(m) * 60), network: String(localized: "Wi-Fi"), ports: [
                (vpn: "openvpn", proto: "tcp", port: 443, state: bad ? "silent" : "ok"),
                (vpn: "wireguard", proto: "udp", port: 51820, state: "ok")])
        }
    }
}
