// Shared by the Mac and iPhone apps (Foundation only).
// A server's own alerts (vpn-notify): what it says about them, and what the apps send to set them up. The address
// and its secrets go to the server over stdin (never in a command line, where other programs on the server and the
// phone or Mac can see them), aren't kept by the app, and can't be read back: to change them, set them up again.
import Foundation

/// What a server says about its alerts: "NOTIFY on <kind> <label> <last sent> <last error>", then a
/// "WATCH <name> up|down …" for each server it watches and "HEARTBEAT <host> <last ok> <last error>".
struct ServerAlerts: Equatable {
    var kind = ""                 // ntfy, telegram, webhook; empty: off
    var sent: Date?
    var error: String?
    var watching: Set<String> = []
    var heartbeat: String?        // the host it fetches, never the whole address
    var heartbeatError: String?

    static func parse(_ out: String) -> ServerAlerts? {
        var found: ServerAlerts?
        var watching = Set<String>(), beat: String?, beatError: String?
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            switch f.first {
            case "NOTIFY" where found == nil:
                let t = Double(f[safe: 4] ?? "") ?? 0
                found = f[safe: 1] == "on" ? ServerAlerts(kind: f[safe: 2] ?? "", sent: t > 0 ? Date(timeIntervalSince1970: t) : nil,
                                                          error: f[safe: 5].flatMap { $0 == "-" || $0.isEmpty ? nil : $0 }) : ServerAlerts()
            case "WATCH": if let n = f[safe: 1] { watching.insert(n) }
            case "HEARTBEAT":
                beat = f[safe: 1]; beatError = f[safe: 3].flatMap { $0 == "-" || $0.isEmpty ? nil : $0 }
            default: break
            }
        }
        found?.watching = watching; found?.heartbeat = beat; found?.heartbeatError = beatError
        return found
    }
    var kindName: String {
        switch kind {
        case "ntfy": "ntfy"
        case "telegram": "Telegram"
        default: String(localized: "Webhook")
        }
    }
    var isOn: Bool { !kind.isEmpty }
    /// One line for a card: "Off", "Sent with ntfy"…
    var summary: String { isOn ? String(localized: "On, with \(kindName)") : String(localized: "Off") }
}

/// What the apps send to vpn-notify: the settings as JSON on stdin (`vpn-notify set`, `vpn-notify heartbeat set`).
enum AlertsSetup {
    enum Kind: String, CaseIterable, Identifiable {
        case ntfy, telegram, webhook
        var id: String { rawValue }
    }

    /// The language the server's messages are in: "zh-Hans" for a Chinese app, else "en" (the only two it has).
    static func language(_ preferred: String?) -> String { preferred?.hasPrefix("zh") == true ? "zh-Hans" : "en" }

    /// A typed value as one line, without the spaces and breaks a paste brings.
    static func line(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined() }

    /// Whether what's typed can be sent: an https address (ntfy, webhook), or a bot token and a chat (Telegram).
    static func ready(_ kind: Kind, address: String, token: String, chat: String) -> Bool {
        switch kind {
        case .telegram: return !line(token).isEmpty && !line(chat).isEmpty
        default: return line(address).hasPrefix("https://")
        }
    }

    /// `vpn-notify set`'s input: {"kind", "label" (the server's name), "lang"} and, by kind, "url", "token", "chat".
    /// nil: not ready.
    static func settings(_ kind: Kind, server: String, lang: String, address: String, token: String, chat: String) -> Data? {
        guard ready(kind, address: address, token: token, chat: chat) else { return nil }
        var d: [String: String] = ["kind": kind.rawValue, "label": server, "lang": lang]
        switch kind {
        case .telegram: d["token"] = line(token); d["chat"] = line(chat)
        case .ntfy: d["url"] = line(address); d["token"] = line(token)
        case .webhook: d["url"] = line(address)
        }
        return try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys])
    }

    /// Whether settings whose answer was lost are known to be saved. The server says the kind only, never the address: with
    /// the kind it had before, or one that wasn't read, nobody knows.
    static func saved(_ kind: Kind, before: ServerAlerts?, now: ServerAlerts?) -> Bool {
        guard let before, let now else { return false }
        return before.kind != kind.rawValue && now.kind == kind.rawValue
    }

    /// `vpn-notify heartbeat set`'s input: {"url"}. nil: not an https address.
    static func heartbeat(_ address: String) -> Data? {
        let a = line(address)
        guard a.hasPrefix("https://"), a.count > 8, a.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["url": a], options: [.sortedKeys])
    }
}
