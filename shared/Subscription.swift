// Shared by the Mac and iPhone apps (Foundation only).
// Subscriptions (vpn-sub on the server): one https address per device with its Reality, Hysteria2,
// Shadowsocks and TUIC servers, which a VPN app reads again by itself.
import Foundation

struct Subscription: Equatable {
    var on = false
    /// nil: it has no certificate
    var certificateEnds: Date?

    /// "SUB on <port> <ip> <certificate end epoch>" or "SUB off", among other lines.
    static func parse(_ out: String) -> Subscription? {
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            guard f.first == "SUB" else { continue }
            guard f[safe: 1] == "on" else { return f[safe: 1] == "off" ? Subscription() : nil }
            let end = Double(f[safe: 4] ?? "") ?? 0
            return Subscription(on: true, certificateEnds: end > 0 ? Date(timeIntervalSince1970: end) : nil)
        }
        return nil
    }

    /// A device's address in the output of "vpn-sub link" or "rotate". It's a secret: whoever has it
    /// can use the VPN as that device.
    static func address(in out: String) -> String? {
        out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.range(of: #"^https://([0-9.]+|[a-z0-9-]+(\.[a-z0-9-]+)+):[0-9]+/s/[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil }      // (a name: dynamic DNS)
    }

    /// Apps refuse the address without a good certificate. The server renews it days ahead.
    func certificateProblem(now: Date = Date()) -> String? {
        guard on else { return nil }
        guard let end = certificateEnds, end > now else {
            return String(localized: "The certificate has ended, so apps can't update from the address. The server tries again every 6 hours; TCP 80 has to be open.")
        }
        return end.timeIntervalSince(now) < 86400
            ? String(localized: "The certificate ends within a day and hasn't been renewed. TCP 80 has to be open.") : nil
    }

    /// vpn-sub link's exit code for a device with no link to put in it.
    static let noLinks = 66
    static func noLinksText(_ device: String, _ server: String) -> String {
        String(localized: "\(device) has no Reality, Hysteria2, Shadowsocks or TUIC link on \(server), so there's nothing to put in its address. Install one of them on \(server) first.")
    }
    static let about = sentences(
        String(localized: "One address with the device's Reality, Hysteria2, Shadowsocks and TUIC servers. Add it as a subscription in Shadowrocket, Stash, Hiddify, Streisand or V2Box: the app picks up new and changed servers by itself. The address has this server's IP in it, so a new IP means a new address."),
        String(localized: "With dynamic DNS on, it has the name instead, and stays the same when the IP changes."))
    static let secret = String(localized: "Anyone with this address can use the VPN as this device. Send it only to whoever uses the device.")
}
