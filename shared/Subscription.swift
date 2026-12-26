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

    /// The device's own page in the output of "vpn-sub page": what it used and has left, for whoever uses it. Its
    /// secret opens the page, not the VPN.
    static func page(in out: String) -> String? {
        out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.range(of: #"^https://([0-9.]+|[a-z0-9-]+(\.[a-z0-9-]+)+):[0-9]+/u/[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil }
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

/// What the owner tells everyone: a message at the top of each device's page and setup page, and where to ask them
/// (vpn-sub notice: NOTICE <set at> <until, 0: no end> <text, \n for a new line> and CONTACT <address>).
struct PageNotice: Equatable {
    var text = ""
    var until: Date?
    var contact = ""
    static let longest = 500

    static func parse(_ out: String) -> PageNotice {
        var r = PageNotice()
        for line in out.split(whereSeparator: \.isNewline) {
            let f = line.components(separatedBy: "\t")
            if f[0] == "NOTICE", f.count >= 4 {
                r.until = Double(f[2]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                var s = "", slash = false
                for c in f[3] {
                    if slash { s.append(c == "n" ? "\n" : c); slash = false }
                    else if c == "\\" { slash = true }
                    else { s.append(c) }
                }
                r.text = s
            } else if f[0] == "CONTACT", f.count >= 2 { r.contact = f[1] }
        }
        return r
    }

    /// A contact as typed: https:// may be left out. nil: neither a web nor a mail address. (The server looks closer.)
    static func contact(_ typed: String) -> String? {
        let s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        func fits(_ p: String) -> Bool { s.utf8.count <= 200 && s.range(of: p, options: .regularExpression) != nil }
        if fits(#"^https://[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(:[0-9]{1,5})?(/[!-~]*)?$"#) { return s }
        if fits(#"^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#) { return s }
        if fits(#"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(/[!-~]*)?$"#) { return "https://" + s }
        return nil
    }
    static var about: String { String(localized: "Shown on every device's own page and on setup pages: “Moving to a new address on Sunday.” Whoever opens the page sees it.") }
}

/// Helpers for one-tap temporary guest passes (auto-named device + last day + optional data cap + setup link).
enum GuestPass {
    /// Picks the first unused `guest-1`, `guest-2`, … (case-insensitive, valid 1–15 char device name).
    static func nextName(existing: [String], prefix: String = "guest") -> String {
        let taken = Set(existing.map { $0.lowercased() })
        let base = String(prefix.prefix(11))
        for i in 1...999 {
            let candidate = "\(base)-\(i)"
            if !taken.contains(candidate.lowercased()) { return candidate }
        }
        return "\(base)-\(Int.random(in: 100...999))"
    }

    /// Inclusive last day `days` ahead of `now` (0 = today only, 7 = 7 days from today).
    static func lastDay(days: Int, from now: Date = Date()) -> String {
        let target = Calendar.current.date(byAdding: .day, value: max(days, 0), to: now) ?? now
        return ServerDay.string(target)
    }

    /// Combines per-server share URIs (`vless://`, `hysteria2://`, `ss://`, `tuic://`) into one
    /// unified multi-server list, prefixing each link's `#fragment` with its server name.
    static func combineLinks(_ perServer: [(server: String, links: [String])]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for (server, links) in perServer {
            for raw in links {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.contains("://") else { continue }
                let (base, frag): (String, String) = {
                    if let idx = trimmed.firstIndex(of: "#") {
                        let rawFrag = String(trimmed[trimmed.index(after: idx)...])
                        return (String(trimmed[..<idx]), rawFrag.removingPercentEncoding ?? rawFrag)
                    }
                    return (trimmed, "")
                }()
                let tag = frag.isEmpty ? server : (frag.hasPrefix(server) ? frag : "\(server) · \(frag)")
                let encoded = tag.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? server
                let line = "\(base)#\(encoded)"
                if seen.insert(base).inserted { out.append(line) }
            }
        }
        return out
    }
}

/// What makes a device a guest's: its last day, its data cap, and the mark that guest cleanup goes by.
enum GuestRule: CaseIterable {
    case lastDay, cap, mark

    /// What it means that it's missing.
    var missing: String {
        switch self {
        case .lastDay: String(localized: "It has no last day: its internet doesn't end by itself.")
        case .cap: String(localized: "It has no data cap.")
        case .mark: String(localized: "It isn't marked as a guest pass, so cleaning up expired guests leaves it there.")
        }
    }

    /// Those of a new guest (no cap when none was chosen).
    static func all(capGB: Int) -> [GuestRule] { allCases.filter { $0 != .cap || capGB > 0 } }

    /// What a guest still lacks of the rules that failed: what the server has now counts, not the answer that didn't come.
    static func missing(_ failed: [GuestRule], _ device: String, _ u: UsageState?, days: Int, capGB: Int) -> [GuestRule] {
        failed.filter {
            switch $0 {
            case .lastDay: u?.expiry[device] != GuestPass.lastDay(days: days)
            case .cap: u?.limits[device].map { $0.monthly == Int64(capGB) << 30 && $0.pauses } != true
            case .mark: true
            }
        }
    }
}
