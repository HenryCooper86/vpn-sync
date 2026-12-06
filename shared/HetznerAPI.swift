// Shared by the Mac and iPhone apps (Foundation). Hetzner Cloud as CloudServer (CloudAPI.swift), the calls the phone
// needs, as `vpn-sync cloud` makes them (API reference: docs.hetzner.cloud). Every request goes through CloudHTTP, so
// the token is only ever in the Authorization header.
import Foundation

/// Small readers of the providers' JSON, for Hetzner, DigitalOcean and Vultr alike.
enum CloudJSON {
    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
    /// A number, as JSON gives it (booleans aren't numbers).
    static func num(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, !isBool(n) else { return nil }
        return n.doubleValue
    }
    /// An exact 64-bit integer from JSON (without Double precision loss and excluding booleans).
    static func int64(_ v: Any?) -> Int64? {
        guard let n = v as? NSNumber, !isBool(n) else { return nil }
        let type = String(cString: n.objCType)
        if type == "d" || type == "f" {
            let d = n.doubleValue
            guard d.isFinite, d == d.rounded(), d >= Double(Int64.min), d < Double(Int64.max) else { return nil }
            return Int64(d)
        }
        return n.int64Value
    }
    /// An id as text: a number (Hetzner, DigitalOcean) or a string (Vultr).
    static func id(_ v: Any?) -> String? {
        if let s = v as? String { return s.isEmpty ? nil : s }
        if let n = int64(v) { return String(n) }
        return nil
    }
    /// A rule's ports "443", "8000-8100" or "8000:8100" as numbers; none, "0", "all" or "any" (Hetzner's word) is every port. Nil: not a port.
    static func span(_ port: Any?) -> (Int, Int)? {
        let s: String
        if port == nil || port is NSNull { s = "" }
        else if let t = port as? String { s = t.trimmingCharacters(in: .whitespaces) }
        else if let n = int64(port), (0...65535).contains(n) { s = String(n) }
        else { return nil }
        if ["", "0", "all", "any", "1-65535", "1:65535"].contains(s.lowercased()) { return (1, 65535) }
        let p = s.replacingOccurrences(of: ":", with: "-").split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let a = Int(p[0]), let b = p.count > 1 ? Int(p[1]) : a, a >= 1, a <= b, b <= 65535 else { return nil }
        return (a, b)
    }
    /// "443" or "8000-8100" (Vultr's separator is ":").
    static func portText(_ r: PortRule, separator: String = "-") -> String {
        r.fromPort == r.toPort ? String(r.fromPort) : "\(r.fromPort)\(separator)\(r.toPort)"
    }
    /// A server's name for a list of others: one line, no commas (they separate the names).
    static func name(_ v: Any?, fallback: String) -> String {
        let n = ((v as? String) ?? "").replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return n.isEmpty ? fallback : n
    }
    /// Every item of a list, page after page: `fetch` gives a page's items and where the next one is (nil at the end).
    /// At most 100 pages, and it stops when a page or cursor comes round again.
    static func pages<T: Hashable>(first: T, _ fetch: (T) async throws -> (items: [[String: Any]], next: T?)) async throws -> [[String: Any]] {
        var out: [[String: Any]] = [], seen = Set<T>(), cur: T? = first
        while let c = cur, seen.count < 100, seen.insert(c).inserted {
            let (items, next) = try await fetch(c)
            out += items; cur = next
        }
        return out
    }
}

struct HetznerServer: CloudServer {
    let id: String
    let token: String
    var transport: CloudTransport = URLSessionTransport()
    /// Seconds to wait after a 429 (the tests make it 0).
    var retryWait: Double = 2
    var provider: CloudProvider { .hetzner }

    private var http: CloudHTTP { CloudHTTP(provider: .hetzner, base: "https://api.hetzner.cloud/v1", token: token, transport: transport, retryWait: retryWait) }
    private var unreadable: CloudError { .unreadable(.hetzner) }
    /// The id goes into the API's addresses: only a number does.
    private func checkedID() throws -> String {
        guard provider.isValidID(id) else { throw unreadable }
        return id
    }

    /// GET /servers/{id}: server (status, public_net.ipv4.ip, public_net.firewalls[].id, included_traffic,
    /// outgoing_traffic, ingoing_traffic).
    private func server() async throws -> [String: Any] {
        guard let s = try await http.call("GET", "/servers/\(try checkedID())")["server"] as? [String: Any] else { throw unreadable }
        return s
    }

    func state() async throws -> CloudInstance {
        let s = try await server()
        let status = s["status"] as? String
        let st = ["running": "running", "off": "stopped", "stopping": "stopping", "starting": "pending", "initializing": "pending"][status ?? ""] ?? status ?? "unknown"
        let ip = ((s["public_net"] as? [String: Any])?["ipv4"] as? [String: Any])?["ip"] as? String
        return CloudInstance(state: st, ip: ip?.isEmpty == false ? ip : nil, staticIP: true)
    }

    /// POST /servers/{id}/actions/shutdown (the system is asked to shut down: gently)
    func stop() async throws { _ = try await http.call("POST", "/servers/\(try checkedID())/actions/shutdown") }
    /// POST /servers/{id}/actions/poweron
    func start() async throws { _ = try await http.call("POST", "/servers/\(try checkedID())/actions/poweron") }

    /// GET /servers/{id}: included_traffic, outgoing_traffic, ingoing_traffic (bytes, this billing period). Only data
    /// out counts. The rate is data out over the hours since the UTC month began (the API has no days of its own).
    func allowance(now: Date) async throws -> DataAllowance? {
        let s = try await server()
        guard let included = CloudJSON.num(s["included_traffic"]), included > 0 else { return nil }
        let out = CloudJSON.num(s["outgoing_traffic"]) ?? 0, inn = CloudJSON.num(s["ingoing_traffic"]) ?? 0
        let (start, end) = DataAllowance.month(now)
        let hours = max(now.timeIntervalSince(start) / 3600, 1)
        return DataAllowance(allowanceGB: (included / DataAllowance.gib).rounded(.toNearestOrEven), inBytes: Int64(inn), outBytes: Int64(out),
                             rate: Int64(out / hours), monthEnd: end, updated: now, outOnly: true)
    }

    /// GET /firewalls/{id}: firewall (name, rules[].direction/protocol/port/description/source_ips,
    /// applied_to[].type/server.id/applied_to_resources[].type/server.id).
    private func firewall(_ fid: String) async throws -> [String: Any] {
        guard !fid.isEmpty, fid.allSatisfy({ $0.isASCII && $0.isNumber }),
              let f = try await http.call("GET", "/firewalls/\(fid)")["firewall"] as? [String: Any] else { throw unreadable }
        return f
    }

    /// The servers a firewall is applied to, by id (named directly, or found through a label selector), and the label
    /// selectors it is applied through: such a firewall guards every server that has the label, now or later, so it
    /// counts as guarding others too. An entry this doesn't know, or a server without its id, is an answer it can't read.
    private func guarded(_ f: [String: Any]) throws -> (ids: Set<String>, selectors: [String]) {
        guard let applied = f["applied_to"] as? [[String: Any]] else { throw unreadable }
        var ids = Set<String>(), selectors: [String] = []
        func server(_ a: [String: Any]) throws -> String {
            guard let i = CloudJSON.id((a["server"] as? [String: Any])?["id"]) else { throw unreadable }
            return i
        }
        for a in applied {
            switch a["type"] as? String {
            case "server": ids.insert(try server(a))
            case "label_selector":
                selectors.append(CloudJSON.name((a["label_selector"] as? [String: Any])?["selector"], fallback: "?"))
                if let found = a["applied_to_resources"], !(found is NSNull) {
                    guard let rs = found as? [[String: Any]] else { throw unreadable }
                    for r in rs where r["type"] as? String == "server" { ids.insert(try server(r)) }
                }
            default: throw unreadable
            }
        }
        return (ids, selectors)
    }

    func firewalls() async throws -> [CloudFirewall] {
        let s = try await server()
        // (an answer without its list of firewalls isn't "no firewall")
        guard let net = s["public_net"] as? [String: Any], let listed = net["firewalls"] as? [[String: Any]] else { throw unreadable }
        let fids = try listed.map { f -> String in
            guard let fid = CloudJSON.id(f["id"]) else { throw unreadable }
            return fid
        }
        var raw: [[String: Any]] = []
        for fid in fids { raw.append(try await firewall(fid)) }
        let applied = try raw.map { try guarded($0) }
        // the names of the other servers they guard, when there are any: GET /servers?page=N&per_page=50
        // (servers[].id, name; meta.pagination.next_page)
        var names: [String: String] = [:]
        if applied.contains(where: { !$0.ids.subtracting([id]).isEmpty }) {
            let all = try await CloudJSON.pages(first: 1) { page in
                let j = try await http.call("GET", "/servers?per_page=50&page=\(page)")
                guard let items = j["servers"] as? [[String: Any]] else { throw unreadable }
                let next = CloudJSON.num(((j["meta"] as? [String: Any])?["pagination"] as? [String: Any])?["next_page"]).map { Int($0) }
                return (items, next)
            }
            for v in all { if let i = CloudJSON.id(v["id"]) { names[i] = CloudJSON.name(v["name"], fallback: i) } }
        }
        var out: [CloudFirewall] = []
        for ((fid, f), on) in zip(zip(fids, raw), applied) {
            guard let list = f["rules"] as? [[String: Any]] else { throw unreadable }
            var rules: [PortRule] = []
            for r in list {
                guard r["direction"] as? String == "in", let proto = r["protocol"] as? String, proto == "tcp" || proto == "udp" else { continue }
                guard let (a, b) = CloudJSON.span(r["port"]) else { throw unreadable }
                let src = r["source_ips"] as? [String] ?? []
                rules.append(PortRule(fromPort: a, toPort: b, protocol: proto, cidrs: src.filter { !$0.contains(":") },
                                      ipv6Cidrs: src.filter { $0.contains(":") }, firewall: fid,
                                      ours: FirewallPlan.isOurs(r["description"] as? String)))
            }
            let others = on.ids.subtracting([id]).map { names[$0] ?? $0 }.sorted()
                + on.selectors.map { String(localized: "any server labelled \($0)") }
            out.append(CloudFirewall(id: fid, name: CloudJSON.name(f["name"], fallback: fid), others: others, rules: rules))
        }
        return out
    }

    /// The fields of a rule, as set_rules takes them back.
    private static let ruleFields: Set<String> = ["description", "direction", "source_ips", "destination_ips", "protocol", "port"]

    /// POST /firewalls/{id}/actions/set_rules {"rules": [...]} sets all the rules at once, so the firewall is read fresh
    /// and every other rule is sent back as it was (without its empty fields). An answer without its list of rules, or
    /// a rule with a field this doesn't know (one Hetzner added since), is never written back: what can't be read would
    /// be lost from the firewall, SSH's rule with it.
    private func setRules(_ fid: String, change: ([[String: Any]]) -> [[String: Any]]) async throws {
        let f = try await firewall(fid)
        guard let list = f["rules"] as? [[String: Any]] else { throw unreadable }
        var rules: [[String: Any]] = []
        for r in list {
            if r.contains(where: { k, v in !Self.ruleFields.contains(k) && !(v is NSNull) }) { throw unreadable }
            rules.append(r.filter { _, v in !(v is NSNull) && (v as? [Any])?.isEmpty != true })
        }
        _ = try await http.call("POST", "/firewalls/\(fid)/actions/set_rules", body: ["rules": change(rules)])
    }

    /// A rule's sources: its own (a rule put back as it was after a stop), else everyone.
    private func sources(_ rule: PortRule) throws -> [String] {
        let src = (rule.cidrs ?? []) + (rule.ipv6Cidrs ?? [])
        if src.contains(where: { $0.hasPrefix("source:") }) { throw unreadable }
        return src.isEmpty ? ["0.0.0.0/0", "::/0"] : src
    }

    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws {
        let port = CloudJSON.portText(rule), src = try sources(rule)
        try await setRules(firewall.id) { $0 + [["description": note, "direction": "in", "protocol": rule.protocol, "port": port,
                                                 "source_ips": src]] }
    }

    /// Takes away the rules VPN Sync added for exactly that protocol and port, and no other; when the rule names its
    /// sources (as firewalls() gives it), only those with the same sources (a stop saves each rule it takes away).
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws {
        let src = Set((rule.cidrs ?? []) + (rule.ipv6Cidrs ?? []))
        try await setRules(firewall.id) { rules in
            rules.filter { r in
                guard FirewallPlan.isOurs(r["description"] as? String), r["direction"] as? String == "in",
                      r["protocol"] as? String == rule.protocol,
                      let (a, b) = CloudJSON.span(r["port"]), a == rule.fromPort && b == rule.toPort else { return true }
                return !(src.isEmpty || Set(r["source_ips"] as? [String] ?? []) == src)
            }
        }
    }
}
