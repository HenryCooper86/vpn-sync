// Shared by the Mac and iPhone apps (Foundation). Vultr as CloudServer (CloudAPI.swift), the calls the phone needs,
// as `vpn-sync cloud` makes them (API reference: www.vultr.com/api). Every request goes through CloudHTTP, so the
// token is only ever in the Authorization header. Vultr's API has only a hard stop (halt).
import Foundation

struct VultrServer: CloudServer {
    let id: String
    let token: String
    var transport: CloudTransport = URLSessionTransport()
    /// Seconds to wait after a 429 (the tests make it 0).
    var retryWait: Double = 2
    var provider: CloudProvider { .vultr }

    private var http: CloudHTTP { CloudHTTP(provider: .vultr, base: "https://api.vultr.com/v2", token: token, transport: transport, retryWait: retryWait) }
    private var unreadable: CloudError { .unreadable(.vultr) }
    /// The id goes into the API's addresses: only a UUID does.
    private func checkedID() throws -> String {
        guard provider.isValidID(id) else { throw unreadable }
        return id
    }

    /// GET /instances/{id}: instance (status, power_status, main_ip, firewall_group_id, allowed_bandwidth).
    private func instance() async throws -> [String: Any] {
        guard let i = try await http.call("GET", "/instances/\(try checkedID())")["instance"] as? [String: Any] else { throw unreadable }
        return i
    }

    func state() async throws -> CloudInstance {
        let i = try await instance()
        let status = i["status"] as? String, power = i["power_status"] as? String
        let st = status == "pending" || status == "resizing" ? "pending" : power == "stopped" ? "stopped"
            : power == "running" && status == "active" ? "running" : status ?? "unknown"
        let ip = i["main_ip"] as? String
        return CloudInstance(state: st, ip: ip.flatMap { $0.isEmpty || $0 == "0.0.0.0" ? nil : $0 }, staticIP: true)
    }

    /// POST /instances/{id}/halt (a hard stop: the API has no gentler one)
    func stop() async throws { _ = try await http.call("POST", "/instances/\(try checkedID())/halt") }
    /// POST /instances/{id}/start
    func start() async throws { _ = try await http.call("POST", "/instances/\(try checkedID())/start") }

    /// GET /instances/{id}: allowed_bandwidth (GB a month); GET /instances/{id}/bandwidth: bandwidth, a day
    /// "YYYY-MM-DD" to incoming_bytes and outgoing_bytes. Only data out counts. The rate is the last 7 days' data out
    /// (a day starts at midnight, so one day more is looked at, and the hours count it) over the hours since.
    func allowance(now: Date) async throws -> DataAllowance? {
        let gb = CloudJSON.num(try await instance()["allowed_bandwidth"]) ?? 0
        guard gb > 0 else { return nil }
        guard let bw = try await http.call("GET", "/instances/\(try checkedID())/bandwidth")["bandwidth"] as? [String: Any] else { throw unreadable }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let (start, end) = DataAllowance.month(now)
        let since = max(start, now.addingTimeInterval(-7 * 86400))
        var inn = 0.0, out = 0.0, recent = 0.0
        for (key, v) in bw {
            let p = key.split(separator: "-").compactMap { Int($0) }
            guard p.count == 3, key.count == 10, let day = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2])),
                  let d = v as? [String: Any] else { throw unreadable }
            let i = CloudJSON.num(d["incoming_bytes"]) ?? 0, o = CloudJSON.num(d["outgoing_bytes"]) ?? 0
            if day >= start { inn += i; out += o }
            if day >= since.addingTimeInterval(-86400) && day < now { recent += o }
        }
        let rate = recent / max(now.timeIntervalSince(since) / 3600 + 24, 1)
        return DataAllowance(allowanceGB: gb, inBytes: Int64(inn), outBytes: Int64(out), rate: Int64(rate), monthEnd: end, updated: now, outOnly: true)
    }

    /// A list, page after page: GET path?per_page=500&cursor=C, items under `key`, meta.links.next (the next cursor).
    private func pages(_ path: String, key: String) async throws -> [[String: Any]] {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return try await CloudJSON.pages(first: "") { cursor in
            let c = cursor.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
            let j = try await http.call("GET", "\(path)?per_page=500" + (c.isEmpty ? "" : "&cursor=\(c)"))
            guard let items = j[key] as? [[String: Any]] else { throw unreadable }
            let next = ((j["meta"] as? [String: Any])?["links"] as? [String: Any])?["next"] as? String
            return (items, next?.isEmpty == false ? next : nil)
        }
    }

    /// The firewall group is one id; it is in the API's addresses.
    private func groupOK(_ g: String) throws -> String {
        guard !g.isEmpty, g.count <= 64, g.allSatisfy({ $0.isASCII && ($0.isNumber || ($0 >= "a" && $0 <= "f") || $0 == "-") }) else { throw unreadable }
        return g
    }

    /// The instance's firewall_group_id (none: no firewall), GET /firewalls/{group}: firewall_group (id, description,
    /// instance_count), GET /firewalls/{group}/rules: firewall_rules (id, ip_type, protocol, action, port, subnet,
    /// subnet_size, source, notes); and when other instances share the group, GET /instances (id, label, hostname,
    /// firewall_group_id). A rule for IPv4 and its pair for IPv6 are one PortRule with both ids. A rule whose source is
    /// "cloudflare" or a load balancer lets only those in: its source is kept as "source:…" in place of an address.
    /// An answer without the group's id or its number of instances is one this can't read, not "no firewall" or "no others".
    func firewalls() async throws -> [CloudFirewall] {
        guard let any = try await instance()["firewall_group_id"] else { throw unreadable }
        if any is NSNull { return [] }
        guard let group = any as? String else { throw unreadable }
        if group.isEmpty { return [] }
        let g = try groupOK(group)
        guard let fg = try await http.call("GET", "/firewalls/\(g)")["firewall_group"] as? [String: Any],
              let n = CloudJSON.num(fg["instance_count"]) else { throw unreadable }
        let count = Int(n)
        var rules: [PortRule] = []
        for r in try await pages("/firewalls/\(g)/rules", key: "firewall_rules") {
            guard let proto = (r["protocol"] as? String)?.lowercased(), proto == "tcp" || proto == "udp",
                  (r["action"] as? String ?? "accept") == "accept" else { continue }
            guard let (a, b) = CloudJSON.span(r["port"]), let rid = CloudJSON.id(r["id"]) else { throw unreadable }
            let ours = FirewallPlan.isOurs(r["notes"] as? String)
            var cidr: String? = nil
            if let src = r["source"] as? String, !src.isEmpty { cidr = "source:\(src)" }
            else if let s = r["subnet"] as? String, !s.isEmpty { cidr = "\(s)/\(Int(CloudJSON.num(r["subnet_size"]) ?? 0))" }
            let v6 = r["ip_type"] as? String == "v6"
            let isNamedSource = cidr?.hasPrefix("source:") == true
            if let n = rules.firstIndex(where: { r in
                let existingHasSource = ((r.cidrs ?? []) + (r.ipv6Cidrs ?? [])).contains { $0.hasPrefix("source:") }
                return r.protocol == proto && r.fromPort == a && r.toPort == b && r.ours == ours
                    && existingHasSource == isNamedSource
                    && (v6 ? (r.ipv6Cidrs ?? []).isEmpty : (r.cidrs ?? []).isEmpty)
            }) {
                rules[n].ids = (rules[n].ids ?? []) + [rid]
                if let cidr { if v6 { rules[n].ipv6Cidrs = [cidr] } else { rules[n].cidrs = [cidr] } }
            } else {
                rules.append(PortRule(fromPort: a, toPort: b, protocol: proto, cidrs: v6 ? [] : cidr.map { [$0] } ?? [],
                                      ipv6Cidrs: v6 ? cidr.map { [$0] } ?? [] : [], firewall: g, ours: ours, ids: [rid]))
            }
        }
        var others: [String] = []
        if count > 1 {
            others = try await pages("/instances", key: "instances").compactMap { i -> String? in
                guard i["firewall_group_id"] as? String == group, let iid = CloudJSON.id(i["id"]), iid != id else { return nil }
                let label = CloudJSON.name(i["label"], fallback: "")
                return label.isEmpty ? CloudJSON.name(i["hostname"], fallback: iid) : label
            }.sorted()
            if others.count < count - 1 { others.append(String(localized: "\(count - 1 - others.count) more")) }
        }
        return [CloudFirewall(id: g, name: CloudJSON.name(fg["description"], fallback: g), others: others, rules: rules)]
    }

    /// POST /firewalls/{group}/rules for each of the rule's sources, IPv4's and IPv6's (Vultr's rules are for one
    /// address each): ip_type, protocol, subnet, subnet_size, port ("443" or "a:b") and notes. A rule with no sources
    /// is everyone's: 0.0.0.0/0 and ::/0. Every source is checked before the first is sent.
    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws {
        let path = "/firewalls/\(try groupOK(firewall.id))/rules"
        let port = CloudJSON.portText(rule, separator: ":")
        var v4 = rule.cidrs ?? [], v6 = rule.ipv6Cidrs ?? []
        if v4.isEmpty && v6.isEmpty { v4 = ["0.0.0.0/0"]; v6 = ["::/0"] }
        var bodies: [[String: Any]] = []
        for (type, list) in [("v4", v4), ("v6", v6)] {
            for c in list {
                let parts = c.split(separator: "/")
                guard !c.hasPrefix("source:"), parts.count == 2, let size = Int(parts[1]) else { throw unreadable }
                bodies.append(["ip_type": type, "protocol": rule.protocol, "subnet": String(parts[0]), "subnet_size": size, "port": port, "notes": note])
            }
        }
        for b in bodies { _ = try await http.call("POST", path, body: b) }
    }

    /// DELETE /firewalls/{group}/rules/{rule} for each of the rule's ids (its IPv4 and its IPv6 rule).
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws {
        let path = "/firewalls/\(try groupOK(firewall.id))/rules"
        guard let ids = rule.ids, !ids.isEmpty, ids.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { throw unreadable }
        for i in ids { _ = try await http.call("DELETE", "\(path)/\(i)") }
    }
}
