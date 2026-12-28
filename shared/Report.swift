// Shared by the Mac and iPhone apps (Foundation only).
// The 24-hour connection report: what vpn-report found on the server (connections, drops and
// their reasons, faults), in words, plus what only this device can know: which VPN ports didn't
// answer from its own network, and which ports the Lightsail firewall closes.
import Foundation

enum ReportVerdict: String {
    case good, unstable, problem, paused, unused
    var label: String {
        switch self {
        case .good: return String(localized: "Good", comment: "A device's connection over the last 24 hours")
        case .unstable: return String(localized: "Unstable", comment: "A device's connection over the last 24 hours")
        case .problem: return String(localized: "Problem", comment: "A device's connection over the last 24 hours")
        case .paused: return String(localized: "Paused")
        case .unused: return String(localized: "Not connected")
        }
    }
    /// Problems first, then what's unstable, then the rest.
    var rank: Int { [.problem: 0, .unstable: 1, .paused: 2, .good: 3, .unused: 4][self] ?? 5 }
}

struct ReportSegment: Equatable, Identifiable {
    var vpn: String
    var start: Date, end: Date
    var reason: String            // or "open": still connected
    var network: String?          // 203.0.113.0: only the network is kept
    var count = 1                 // a run of short connections (reason loop): how many
    var id: String { "\(vpn)/\(start.timeIntervalSince1970)/\(end.timeIntervalSince1970)" }
    var isOpen: Bool { reason == "open" }
    /// How it ended, or that it kept reconnecting.
    var ending: String { count > 1 ? String(localized: "kept reconnecting (\(reportTimes(count)))") : reportReason(reason) }
}

struct ReportIssue: Equatable, Identifiable {
    enum Level: String { case bad, warn, info }
    var level: Level
    var code: String
    var values: [String]
    var id: String { code + values.joined(separator: "/") }
    private var n: Int { Int(values.first ?? "") ?? 0 }

    /// "2026-12-09" (a day as the server's report gives it) in the reader's words; what isn't one stays as it is.
    private func reportDay(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: s) else { return s }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    /// What happened, in a sentence.
    var text: String {
        switch code {
        case "revoked": return String(localized: "Its OpenVPN certificate is revoked; it was refused \(reportTimes(n)).")
        case "expired": return String(localized: "Its OpenVPN certificate has expired; it was refused \(reportTimes(n)).")
        case "cert": return String(localized: "Its OpenVPN certificate was refused \(reportTimes(n)).")
        case "shared": return String(localized: "The same profile may be in use on two devices: they replaced each other \(n) times.")
        case "places": return String(localized: "In use from up to \(values.first ?? "") places at once.")
        case "loop":
            let d = Date(timeIntervalSince1970: TimeInterval(values[safe: 1] ?? "") ?? 0).formatted(date: .omitted, time: .shortened)
            return String(localized: "It was stuck reconnecting: \(n) connections lasted under a minute, and it was back within a minute (last at \(d)).")
        case "interrupted": return String(localized: "The connection was interrupted \(n) times and came back within 10 minutes.")
        case "cuts":
            return String(localized: "On its newest network \(portLabel(values.first ?? "")) connects and then goes silent (\(values[safe: 2] ?? "?") of \(values[safe: 3] ?? "?") times): it's probably blocked there.")
        case "quiet": return String(localized: "WireGuard went quiet \(n) times and came back within 10 minutes. A sleeping phone does this too.")
        case "timeouts": return String(localized: "OpenVPN timed out \(n) times: the device lost its network, or the connection was dropped on the way.")
        case "resets": return String(localized: "OpenVPN's connection was reset \(n) times, by the device or on the way.")
        case "handshake": return String(localized: "\(n) OpenVPN handshakes from this device or its network started but never finished: packets may be dropped on the way.")
        case "moved":
            let from = portLabel(values.first ?? "")
            return String(localized: "It moved from \(from) to \(portLabel(values[safe: 1] ?? "")) on \(reportDay(values[safe: 2] ?? "")): \(from) may be blocked where it is now.")
        case "server": return String(localized: "It was dropped \(reportTimes(n)) because its VPN or the server stopped.")
        case "paused":
            switch values.first ?? "" {
            case "daily": return String(localized: "It was paused at its daily limit.")
            case "monthly": return String(localized: "It was paused at its monthly limit.")
            case "expired": return String(localized: "It was paused after its last day.")
            case "hours": return String(localized: "It was outside its internet hours.")
            case "overage": return String(localized: "It was paused near the server's data allowance.")
            case "places": return String(localized: "It was paused for being in use from too many places.")
            case "devices": return String(localized: "It was paused with the other devices of its person: too many were in use at once.")
            default: return String(localized: "It was paused by hand.")
            }
        case "notrecording":
            return n > 0 ? String(localized: "The server hasn't recorded anything for \(reportSpan(Double(n))).")
                         : String(localized: "The server hasn't recorded anything yet.")
        case "since":
            let d = Date(timeIntervalSince1970: TimeInterval(n)).formatted(date: .abbreviated, time: .shortened)
            return String(localized: "Recording began \(d). Earlier than that, only OpenVPN is known, from its log.")
        case "svcdown":
            return values.count > 1 && values[1] == "failed" ? String(localized: "\(portLabel(values[0])) has failed and isn't running.")
                                                             : String(localized: "\(portLabel(values.first ?? "")) isn't running.")
        case "svcfail": return String(localized: "\(portLabel(values.first ?? "")) failed \(reportTimes(Int(values.count > 1 ? values[1] : "") ?? 0)) and was started again.")
        case "reboot":
            let d = Date(timeIntervalSince1970: TimeInterval(n)).formatted(date: .omitted, time: .shortened)
            return String(localized: "The server restarted at \(d), and nothing is known about the \(reportSpan(Double(values.count > 1 ? values[1] : "") ?? 0)) before.")
        case "oom":
            if let p = values[safe: 1], !p.isEmpty { return String(localized: "The server ran out of memory \(reportTimes(n)); \(p) was stopped most.") }
            return String(localized: "The server ran out of memory \(reportTimes(n)).")
        case "ipchange": return String(localized: "The server's IP address changed.")
        case "crl": return String(localized: "OpenVPN's revocation list has expired, so it refuses every device.")
        case "strangers": return String(localized: "Failed OpenVPN attempts from addresses that never said who they were: \(n). Most are scans.")
        case "fwclosed":
            let port = values.count > 2 ? "\(values[1].uppercased()) \(values[2])" : ""
            return String(localized: "The cloud firewall closes \(portLabel(values.first ?? "")) (\(port)).")
        default: return code
        }
    }

    /// What to do about it, when the evidence says.
    var advice: String? {
        switch code {
        case "revoked", "expired", "cert": return String(localized: "Remove the device and add it again for a new profile.")
        case "shared": return String(localized: "Give each device its own profile.")
        case "places": return String(localized: "If you didn't share it, replace its keys. Otherwise give each device its own profile.")
        case "handshake", "cuts": return String(localized: "Try another VPN on that network, or OpenVPN's second port.")
        case "moved": return String(localized: "Nothing to do while it works. If other devices move off the same VPN, it's blocked on their networks: offer them another one.")
        case "svcdown", "svcfail": return String(localized: "Restart it from the services bar.")
        case "crl": return String(localized: "Open Set Up… for the server, or renew the list on it.")
        case "loop":
            return (Int(values[safe: 2] ?? "") ?? 0) > 0
                ? String(localized: "Another device from the same network range stayed connected, so the cause is probably on this one. Import its profile again, or try another VPN on it.")
                : String(localized: "Try another VPN on it. If that one stays connected, import its OpenVPN profile again.")
        case "oom" where values[safe: 1] == "fwupd":
            return String(localized: "fwupd updates hardware firmware, which a virtual server doesn't need. It can be turned off.")
        case "oom": return String(localized: "Remove an add-on, or move to a plan with more memory.")
        case "fwclosed": return String(localized: "Allow it in the server's cloud firewall.")
        case "notrecording": return String(localized: "Open Set Up… for the server to update its tools.")
        default: return nil
        }
    }
}

struct DeviceReport: Equatable, Identifiable {
    var name: String
    var verdict: ReportVerdict
    var online: TimeInterval
    var connects: Int, drops: Int, interruptions: Int
    var longestOffline: TimeInterval
    var networks: Int
    var isOnline: Bool
    var segments: [ReportSegment] = []
    var reasons: [(code: String, count: Int)] = []
    var issues: [ReportIssue] = []
    var id: String { name }
    static func == (a: DeviceReport, b: DeviceReport) -> Bool {
        a.name == b.name && a.verdict == b.verdict && a.online == b.online && a.connects == b.connects && a.drops == b.drops
            && a.interruptions == b.interruptions && a.longestOffline == b.longestOffline && a.networks == b.networks
            && a.isOnline == b.isOnline && a.segments == b.segments && a.issues == b.issues
            && a.reasons.map(\.code) == b.reasons.map(\.code) && a.reasons.map(\.count) == b.reasons.map(\.count)
    }
    /// The VPNs it used, in the order people know them.
    var vpns: [String] { ["openvpn", "wireguard", "reality", "amneziawg"].filter { v in segments.contains { $0.vpn == v } } }
    var summary: String {
        if segments.isEmpty { return String(localized: "Not connected in this time.") }
        if connects == 0 && drops == 0 { return String(localized: "Online \(reportSpan(online)), no drops.") }
        return String(localized: "Online \(reportSpan(online)), connected \(reportTimes(connects)), dropped \(reportTimes(drops)).")
    }
}

struct ServiceReport: Equatable, Identifiable {
    var id: String
    var restarts: Int, failures: Int
    var down: TimeInterval
    var state: String
}

struct ReportEvent: Equatable, Identifiable {
    var time: Date
    var kind: String              // reboot, ipchange, oom, gap, svc, pause, resume
    var subject: String
    var detail: String
    var id: String { "\(time.timeIntervalSince1970)/\(kind)/\(subject)/\(detail)" }
    var text: String {
        switch kind {
        case "reboot": return String(localized: "The server restarted")
        case "ipchange": return String(localized: "The server's IP address changed")
        case "oom": return String(localized: "Out of memory: \(detail) was stopped")
        case "gap": return String(localized: "Nothing was recorded before this")
        case "svc":
            switch detail {
            case "start": return String(localized: "\(portLabel(subject)) started")
            case "fail": return String(localized: "\(portLabel(subject)) failed")
            default: return String(localized: "\(portLabel(subject)) stopped")
            }
        case "pause": return String(localized: "\(subject) was paused")
        case "resume": return String(localized: "\(subject) has internet again")
        default: return kind
        }
    }
}

struct ConnectionReport: Equatable {
    var now = Date(), from = Date()
    var devices: [DeviceReport] = []
    var issues: [ReportIssue] = []            // the server's
    var services: [ServiceReport] = []
    var events: [ReportEvent] = []

    /// From vpn-report show (and the FW lines vpn-sync report adds), or nil if it isn't one.
    static func parse(_ text: String) -> ConnectionReport? {
        var r = ConnectionReport(), seen = false, done = false
        var index: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            func n(_ k: Int) -> Int { Int(f[safe: k] ?? "") ?? 0 }
            func date(_ k: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(n(k))) }
            switch f.first ?? "" {
            case "REPORT" where f.count >= 5:
                r.now = date(1); r.from = date(2); seen = true
            case "DEV" where f.count >= 10:
                index[f[1]] = r.devices.count
                r.devices.append(DeviceReport(name: f[1], verdict: ReportVerdict(rawValue: f[2]) ?? .good, online: TimeInterval(n(3)), connects: n(4),
                                              drops: n(5), interruptions: n(6), longestOffline: TimeInterval(n(7)), networks: n(8), isOnline: n(9) == 1))
            case "SEG" where f.count >= 7:
                if let i = index[f[1]] {
                    r.devices[i].segments.append(ReportSegment(vpn: f[2], start: date(3), end: date(4), reason: f[5], network: f[6] == "-" ? nil : f[6],
                                                                         count: max(1, Int(f[safe: 7] ?? "") ?? 1)))
                }
            case "REASON" where f.count >= 4:
                if let i = index[f[1]] { r.devices[i].reasons.append((f[2], n(3))) }
            case "ISSUE" where f.count >= 5:
                let x = ReportIssue(level: ReportIssue.Level(rawValue: f[2]) ?? .info, code: f[3], values: Array(f[4...]))
                if f[1] == "-" { r.issues.append(x) } else if let i = index[f[1]] { r.devices[i].issues.append(x) }
            case "SVC" where f.count >= 6:
                r.services.append(ServiceReport(id: f[1], restarts: n(2), failures: n(3), down: TimeInterval(n(4)), state: f[5]))
            case "EV" where f.count >= 5:
                r.events.append(ReportEvent(time: date(1), kind: f[2], subject: f[3], detail: f[4]))
            case "FW" where f.count >= 5:
                if f[4] == "closed" { r.issues.insert(ReportIssue(level: .bad, code: "fwclosed", values: [f[1], f[2], f[3]]), at: 0) }
            case "END":
                done = true
            default: break
            }
        }
        guard seen, done else { return nil }
        r.devices.sort { ($0.verdict.rank, $0.name.lowercased()) < ($1.verdict.rank, $1.name.lowercased()) }
        return r
    }

    /// The server's own issues that also explain this device: a closed or stopped VPN it uses.
    func serverIssues(for d: DeviceReport) -> [ReportIssue] {
        issues.filter { i in
            switch i.code {
            case "svcdown", "svcfail", "fwclosed": return d.vpns.contains(i.values.first ?? "")
            case "crl": return d.vpns.contains("openvpn") || d.segments.isEmpty
            case "reboot", "ipchange", "notrecording", "since": return true
            default: return false
            }
        }
    }
}

/// "left", "timeout"… as people would say it.
func reportReason(_ code: String) -> String {
    switch code {
    case "open": return String(localized: "still connected")
    case "left": return String(localized: "disconnected by the device")
    case "closed": return String(localized: "connection closed")
    case "timeout": return String(localized: "timed out")
    case "reset": return String(localized: "connection reset")
    case "tls": return String(localized: "TLS error")
    case "replaced": return String(localized: "connected again")
    case "server": return String(localized: "the VPN or server stopped")
    case "quiet": return String(localized: "went quiet")
    case "idle": return String(localized: "not in use any more")
    case "loop": return String(localized: "kept reconnecting")
    default: return String(localized: "reason unknown")
    }
}

/// "once", "4 times"
func reportTimes(_ n: Int) -> String { n == 1 ? String(localized: "once") : String(localized: "\(n) times") }

/// "19 hr, 40 min", "52 min", "8 sec"
func reportSpan(_ s: TimeInterval) -> String {
    let f = DateComponentsFormatter()
    f.unitsStyle = .short
    f.allowedUnits = s < 60 ? [.second] : s < 3600 ? [.minute] : s < 86_400 ? [.hour, .minute] : [.day, .hour]
    f.zeroFormattingBehavior = .dropAll
    return f.string(from: max(0, s)) ?? "\(Int(s)) s"
}

// MARK: - From this device's own network

/// A time when a VPN port didn't answer from here while another port on the server did.
struct BlockedPeriod: Equatable, Identifiable {
    var vpn: String, proto: String, port: Int
    var network: String            // "Wi-Fi"
    var from: Date, to: Date
    var working: [String]          // the VPNs that answered
    var id: String { "\(vpn)/\(port)/\(from.timeIntervalSince1970)" }

    var text: String {
        let what = "\(portLabel(vpn)) (\(proto.uppercased()) \(port))"
        let a = from.formatted(date: .omitted, time: .shortened), b = to.formatted(date: .omitted, time: .shortened)
        let works = working.filter { $0 != "ssh" }.map(portLabel)
        return works.isEmpty
            ? String(localized: "\(a) to \(b): \(what) didn't answer from \(network). It was probably blocked there.")
            : String(localized: "\(a) to \(b): \(what) didn't answer from \(network). It was probably blocked there; \(works.joined(separator: listSep)) answered.")
    }
}

/// The blocking checks of the last 7 days, one line each in a file on this device:
///   <epoch> <network> <vpn,proto,port,ok|silent|stopped|unchecked;…>
struct ReachLog {
    let file: URL
    struct Check: Equatable {
        var time: Date
        var network: String
        var ports: [(vpn: String, proto: String, port: Int, state: String)]
        static func == (a: Check, b: Check) -> Bool {
            a.time == b.time && a.network == b.network
                && a.ports.count == b.ports.count
                && zip(a.ports, b.ports).allSatisfy { $0.vpn == $1.vpn && $0.proto == $1.proto && $0.port == $1.port && $0.state == $1.state }
        }
    }
    static let keep: TimeInterval = 7 * 86_400

    /// A collision-free, filesystem-safe stem for a server name.
    static func safeFileName(_ name: String) -> String {
        let allSafe = !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        if allSafe { return name }
        let prefix = String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" })
        let hex = Data(name.utf8).map { String(format: "%02x", $0) }.joined()
        return "\(prefix)-\(hex)"
    }

    static func line(_ r: ProbeReport, stopped: (String) -> Bool) -> String {
        let net = r.network.components(separatedBy: CharacterSet(charactersIn: "\t\n;,")).joined(separator: " ")
        let ports = r.probes.map { p -> String in
            let s: String
            switch p.result {
            case .answered: s = "ok"
            case .failed: s = "unchecked"
            case .noAnswer, .refused: s = p.vpn != "ssh" && stopped(p.vpn) ? "stopped" : "silent"
            }
            return "\(p.vpn),\(p.proto),\(p.port),\(s)"
        }
        return "\(Int(r.time.timeIntervalSince1970))\t\(net)\t\(ports.joined(separator: ";"))"
    }

    static func parse(_ line: Substring) -> Check? {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count == 3, let t = TimeInterval(f[0]) else { return nil }
        let ports = f[2].split(separator: ";").compactMap { p -> (String, String, Int, String)? in
            let x = p.split(separator: ",")
            guard x.count == 4, let n = Int(x[2]) else { return nil }
            return (String(x[0]), String(x[1]), n, String(x[3]))
        }
        return Check(time: Date(timeIntervalSince1970: t), network: String(f[1]), ports: ports.map { (vpn: $0.0, proto: $0.1, port: $0.2, state: $0.3) })
    }

    func append(_ r: ProbeReport, stopped: (String) -> Bool) {
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var lines = (try? String(contentsOf: file, encoding: .utf8)).map { $0.split(separator: "\n").map(String.init) } ?? []
        let cut = Date().addingTimeInterval(-Self.keep).timeIntervalSince1970
        lines.removeAll { (TimeInterval($0.prefix { $0 != "\t" }) ?? 0) < cut }
        lines.append(Self.line(r, stopped: stopped))
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func checks(since: Date) -> [Check] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap(Self.parse).filter { $0.time >= since }.sorted { $0.time < $1.time }
    }

    /// Silent in two checks in a row, at most 15 minutes apart on the same network, while something
    /// else on the server answered: what the blocking alerts call blocked.
    static func blocked(_ checks: [Check]) -> [BlockedPeriod] {
        var out: [BlockedPeriod] = []
        var open: [String: (p: BlockedPeriod, n: Int)] = [:]
        func close(_ k: String) { if let o = open.removeValue(forKey: k), o.n >= 2 { out.append(o.p) } }
        for c in checks {
            let ok = c.ports.filter { $0.state == "ok" }.map(\.vpn)
            for p in c.ports where p.vpn != "ssh" {
                let k = "\(p.vpn)/\(p.proto)/\(p.port)"
                if let o = open[k], o.p.network != c.network || c.time.timeIntervalSince(o.p.to) > 900 { close(k) }
                if p.state == "silent", !ok.isEmpty {
                    if var o = open[k] {
                        o.p.to = c.time; o.n += 1
                        o.p.working = o.p.working.filter(ok.contains)
                        open[k] = o
                    } else {
                        open[k] = (BlockedPeriod(vpn: p.vpn, proto: p.proto, port: p.port, network: c.network, from: c.time, to: c.time,
                                                 working: Array(Set(ok)).sorted()), 1)
                    }
                } else if p.state == "ok" || p.state == "stopped" { close(k) }
            }
        }
        for k in Array(open.keys) { close(k) }
        return out.sorted { $0.from < $1.from }
    }
}

// MARK: - As text, to copy or share

extension ConnectionReport {
    func text(server: String, device: DeviceReport?, blocked: [BlockedPeriod], checked: Int) -> String {
        var l: [String] = []
        let range = "\(from.formatted(date: .abbreviated, time: .shortened)) – \(now.formatted(date: .abbreviated, time: .shortened))"
        func add(_ i: ReportIssue) { l.append("- " + (i.advice.map { sentences(i.text, $0) } ?? i.text)) }
        if let d = device {
            l.append(String(localized: "\(d.name) on \(server): \(d.verdict.label)"))
            l.append(range)
            l.append(d.summary)
            if !d.reasons.isEmpty { l.append(d.reasons.map { "\(reportReason($0.code)): \($0.count)" }.joined(separator: clauseSep)) }
            (d.issues + serverIssues(for: d)).forEach(add)
        } else {
            l.append(server)
            l.append(range)
            issues.forEach(add)
            for d in devices { l.append("\(d.name): \(d.verdict.label). \(d.summary)") }
        }
        let mine = blocked.filter { b in device.map { $0.vpns.isEmpty || $0.vpns.contains(b.vpn) } ?? true }
        mine.forEach { l.append("- " + $0.text) }
        if checked > 0 && mine.isEmpty { l.append(String(localized: "No blocked VPN port was seen from this device's network.")) }
        return l.joined(separator: "\n")
    }
}
