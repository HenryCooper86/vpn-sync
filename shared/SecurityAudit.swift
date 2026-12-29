// Shared by the Mac and iPhone apps (Foundation only).
// vpn-audit's answer: one tab-separated line per check, "AUDIT <ok|warn|fail> <id> <message>". The apps word the
// ones they know in their own language, from the id and the level, with the figures the server gave; anything else
// is shown as the server put it.
import Foundation

struct AuditFinding: Identifiable, Equatable {
    enum Level: String { case ok, warn, fail }
    let level: Level
    let id: String
    let message: String

    var isOK: Bool { level == .ok }

    /// The finding in the app's language.
    var text: String {
        func first(_ pattern: String) -> String? {
            (try? Regex(pattern)).flatMap { message.firstMatch(of: $0) }.flatMap { $0.output[1].substring.map(String.init) }
        }
        switch (id, level) {
        case ("ssh_password", .ok) where message.contains("disabled"): return String(localized: "SSH password login is off (key only)")
        case ("ssh_password", .warn): return String(localized: "SSH password login is on: turn it off so only keys work")
        case ("ssh_root", .ok):
            if let v = first(#"\((.+)\)"#) { return String(localized: "SSH root login is restricted (\(v))") }
            return String(localized: "SSH root login is restricted")
        case ("ssh_root", .warn): return String(localized: "SSH lets root log in with a password")
        case ("fail2ban", .ok):
            if let n = first(#"\((\d+)"#).flatMap({ Int($0) }) { return String(localized: "fail2ban is running (\(n) SSH addresses banned so far)") }
            return String(localized: "fail2ban is running")
        case ("fail2ban", .warn): return String(localized: "fail2ban isn't running: add it from Add-ons to block SSH password guessing")
        case ("auto_updates", .ok): return String(localized: "Security updates install automatically")
        case ("auto_updates", .warn): return String(localized: "Security updates don't install automatically: add Security updates from Add-ons")
        case ("file_perms", .ok): return String(localized: "VPN keys, tokens and passwords are readable only by root or the service that needs them")
        case ("key_age", .warn):
            if let n = first(#"(\d+) days"#).flatMap({ Int($0) }) { return String(localized: "VPN keys are \(n) days old: consider new keys for older devices") }
        case ("ports", .ok):
            if let v = first(#": (.+)$"#) { return v == "none" ? String(localized: "No public TCP ports are listening") : String(localized: "Public TCP ports listening: \(v)") }
        case ("reality_port", .ok): return String(localized: "Reality is on TCP 443")
        case ("reality_port", .warn):
            if let p = first(#"TCP (\d+)"#) { return String(localized: "Reality is on TCP \(p): on another port than 443 a server's address is blocked more easily") }
        case ("reality_site", .ok):
            if let s = first(#"looks like (.+)$"#) { return String(localized: "Reality looks like \(s)") }
        case ("reality_site", .warn):
            if let s = first(#"looks like (\S+):"#) { return String(localized: "Reality looks like \(s): looking like one of Apple's sites gets a server's address blocked") }
        case ("pocketid", .ok): return String(localized: "Pocket ID is running")
        case ("pocketid", .warn) where message.contains("isn't running"): return String(localized: "Pocket ID isn't running, and its port is open: start it, or remove it")
        case ("pocketid", .warn) where message.contains("no passkey"): return String(localized: "Pocket ID's admin still has no passkey: open its one-time sign-in link and add one")
        case ("mptcp", .ok): return String(localized: "MPTCP is off in the kernel")
        case ("mptcp", .warn): return String(localized: "MPTCP is on in the kernel and no VPN here needs it (CVE-2026-98432)")
        default: break
        }
        return message
    }
}

enum SecurityAudit {
    /// What vpn-audit printed (also after --harden, which prints the audit again): its AUDIT lines, in its order.
    static func parse(_ out: String) -> [AuditFinding] {
        out.split(separator: "\n").compactMap { line in
            let f = line.components(separatedBy: "\t")
            guard f.count >= 4, f[0] == "AUDIT" else { return nil }
            return AuditFinding(level: AuditFinding.Level(rawValue: f[1]) ?? .warn, id: f[2], message: f[3])
        }
    }

    /// Findings that aren't ok.
    static func problems(_ findings: [AuditFinding]) -> Int { findings.filter { !$0.isOK }.count }

    /// One line for a card: "All 9 checks passed", "2 need a look"…
    static func summary(_ findings: [AuditFinding]) -> String {
        let n = problems(findings)
        if findings.isEmpty { return String(localized: "Nothing was checked.") }
        if n == 0 { return String(localized: "All \(findings.count) checks passed.") }
        return n == 1 ? String(localized: "1 check needs a look.") : String(localized: "\(n) checks need a look.")
    }
}
