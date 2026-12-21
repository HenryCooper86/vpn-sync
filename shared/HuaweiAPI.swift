// Shared by the Mac and iPhone apps (Foundation). Huawei Cloud's servers (Flexus L instances are ECS servers) as CloudServer
// (CloudAPI.swift), the calls the phone needs, as `vpn-sync cloud` makes them. Every request is signed by KeyedSigning
// (SDK-HMAC-SHA256), so the key's secret is in the signature only. The server's id is REGION:ID (a UUID); a region is a
// project of the account, whose id goes in the request's path and in X-Project-Id. A server's firewall is its security
// groups (VPC), which every Flexus L instance of a region shares by default.
import Foundation

/// The id of a region's project in a key's account, asked of IAM once and kept (it is no secret; a failure is not kept).
final class HuaweiProjects {
    static let shared = HuaweiProjects()
    private var kept: [String: String] = [:]
    private let lock = NSLock()
    func get(_ key: String) -> String? { lock.lock(); defer { lock.unlock() }; return kept[key] }
    func set(_ key: String, _ id: String) { lock.lock(); defer { lock.unlock() }; kept[key] = id }
}

struct HuaweiServer: CloudServer {
    /// REGION:ID
    let id: String
    let key: KeyedKey
    var transport: CloudTransport = URLSessionTransport()
    /// Seconds to wait after a rate limit (the tests make it 0).
    var retryWait: Double = 10
    var clock: () -> Int = { Int(Date().timeIntervalSince1970) }
    var projects: HuaweiProjects = .shared
    var provider: CloudProvider { .huawei }

    private var http: KeyedHTTP { KeyedHTTP(provider: .huawei, key: key, transport: transport, retryWait: retryWait, clock: clock) }
    private var unreadable: CloudError { .unreadable(.huawei) }
    private static let uuid = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
    private static func isUUID(_ s: String) -> Bool { s.range(of: uuid, options: .regularExpression) != nil }
    /// The region goes into a host and the server into a path: only of their shapes.
    private func target() throws -> (region: String, id: String) {
        guard let t = CloudProvider.keyedParts(.huawei, id) else { throw unreadable }
        return t
    }

    /// GET iam /v3/projects?name=REGION: projects (id, name, enabled); the one named for the region, its id 32 hex digits.
    private func project(_ region: String) async throws -> String {
        let k = "\(key.id) \(region)"
        if let p = projects.get(k) { return p }
        guard let list = try await http.huawei("GET", service: "iam", region: region, path: "/v3/projects", query: ["name": region])["projects"] as? [[String: Any]] else { throw unreadable }
        let ids = list.filter { $0["name"] as? String == region && $0["enabled"] as? Bool != false }.compactMap { $0["id"] as? String }
        guard ids.count == 1, ids[0].range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else {
            throw CloudError.notFound(.huawei, "this key's account has no project for the region \(region)")
        }
        projects.set(k, ids[0])
        return ids[0]
    }
    private func call(_ method: String, _ service: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> [String: Any] {
        let t = try target()
        return try await http.huawei(method, service: service, region: t.region, path: "/" + (service == "ecs" ? "v1" : "v3") + "/" + (try await project(t.region)) + path,
                                     query: query, body: body, project: try await project(t.region))
    }

    /// GET ecs /v1/{project}/cloudservers/{id}: server (status, OS-EXT-STS:task_state, addresses, security_groups).
    private func server() async throws -> [String: Any] {
        guard let s = try await call("GET", "ecs", "/cloudservers/\(try target().id)")["server"] as? [String: Any] else { throw unreadable }
        return s
    }

    /// status ACTIVE running, SHUTOFF stopped; powering off is stopping, powering on or a reboot pending. The address is the
    /// IPv4 of type floating.
    func state() async throws -> CloudInstance {
        let s = try await server()
        let raw = (s["status"] as? String) ?? "unknown", task = (s["OS-EXT-STS:task_state"] as? String) ?? ""
        let st = task == "powering-off" ? "stopping" : ["powering-on", "rebooting", "reboot_started"].contains(task) ? "pending"
            : ["ACTIVE": "running", "SHUTOFF": "stopped", "BUILD": "pending", "REBOOT": "pending", "HARD_REBOOT": "pending", "REBUILD": "pending"][raw] ?? raw.lowercased()
        let nets = ((s["addresses"] as? [String: Any]) ?? [:]).values.flatMap { ($0 as? [[String: Any]]) ?? [] }
        let ip = nets.first { $0["OS-EXT-IPS:type"] as? String == "floating" && "\($0["version"] ?? "")" == "4" }.flatMap { $0["addr"] as? String }.flatMap { KeyedFirewall.isIPv4($0) ? $0 : nil }
        return CloudInstance(state: st, ip: ip, staticIP: true)
    }

    /// POST ecs /v1/{project}/cloudservers/action {"os-stop": {"type": "SOFT", "servers": [{"id"}]}} | {"os-start": {…}}
    func stop() async throws { _ = try await call("POST", "ecs", "/cloudservers/action", body: ["os-stop": ["type": "SOFT", "servers": [["id": try target().id]]]]) }
    func start() async throws { _ = try await call("POST", "ecs", "/cloudservers/action", body: ["os-start": ["servers": [["id": try target().id]]]]) }

    /// (its API has no data allowance to read)
    func allowance(now: Date) async throws -> DataAllowance? { nil }

    /// Each security group of the server is one firewall (its id is the group's): GET vpc /v3/{project}/vpc/security-group-rules
    /// ?security_group_id&limit=2000 (direction, action, protocol (none: both), multiport (none: every port; "22", "80,443",
    /// "1-65535"), ethertype, remote_ip_prefix, remote_group_id, remote_address_group_id, description); and the others in it are
    /// the region's other servers that have the group (GET ecs /v1/{project}/cloudservers/detail?limit=1000). Only rules that let
    /// TCP or UDP in count. A rule whose source is a group of servers or a list of addresses is for those only: its source is
    /// kept as "source:…". Ours: one protocol and one port or range, a description starting "VPN Sync", and no such source;
    /// it carries the rule's id (a UUID).
    func firewalls() async throws -> [CloudFirewall] {
        let t = try target()
        guard let groups = try await server()["security_groups"] as? [[String: Any]] else { throw unreadable }
        var found: [(id: String, name: String, rules: [PortRule])] = []
        for g in groups {
            guard let gid = g["id"] as? String, Self.isUUID(gid) else { throw unreadable }
            let j = try await call("GET", "vpc", "/vpc/security-group-rules", query: ["security_group_id": gid, "limit": "2000"])
            guard let raw = j["security_group_rules"] as? [[String: Any]] else { throw unreadable }
            var rules: [PortRule] = []
            for r in raw where r["security_group_id"] as? String == gid && r["direction"] as? String == "ingress" && ((r["action"] as? String) ?? "allow") == "allow" && r["enabled"] as? Bool != false {
                let word = ((r["protocol"] as? String) ?? "").lowercased()
                let protos = ["", "any", "all"].contains(word) ? ["tcp", "udp"] : word == "tcp" || word == "udp" ? [word] : []
                let six = ((r["ethertype"] as? String) ?? "IPv4").lowercased() == "ipv6"
                let named = (r["remote_group_id"] as? String).flatMap { $0.isEmpty ? nil : "a security group" } ?? (r["remote_address_group_id"] as? String).flatMap { $0.isEmpty ? nil : "an address group" }
                var prefix = ((r["remote_ip_prefix"] as? String).flatMap { $0.isEmpty ? nil : $0 }) ?? (six ? "::/0" : "0.0.0.0/0")
                if named != nil { prefix = "source:\(named!)" } else if !KeyedFirewall.isCIDR(prefix) { throw unreadable }
                let ports = ((r["multiport"] as? String) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let each = ports.isEmpty ? [""] : ports
                let ours = FirewallPlan.isOurs(r["description"] as? String) && protos.count == 1 && each.count == 1 && named == nil
                var ids: [String]? = nil
                if ours { guard let rid = r["id"] as? String, Self.isUUID(rid) else { throw unreadable }; ids = [rid] }
                for proto in protos {
                    for port in each {
                        guard let (a, b) = CloudJSON.span(port) else { throw unreadable }
                        let v6 = prefix.contains(":") && named == nil
                        rules.append(PortRule(fromPort: a, toPort: b, protocol: proto, cidrs: v6 ? [] : [prefix], ipv6Cidrs: v6 ? [prefix] : [], firewall: gid, ours: ours, ids: ids))
                    }
                }
            }
            found.append((gid, CloudJSON.name(g["name"], fallback: gid), rules))
        }
        var others: [String: [String]] = [:]
        if !found.isEmpty {
            guard let all = try await call("GET", "ecs", "/cloudservers/detail", query: ["limit": "1000"])["servers"] as? [[String: Any]] else { throw unreadable }
            for f in found {
                // (a full page: there are more servers than were listed, and who of them has the group isn't known)
                let more = all.count >= 1000 ? ["more servers than could be listed"] : []
                others[f.id] = more + all.filter { s in
                    s["id"] as? String != t.id && ((s["security_groups"] as? [[String: Any]]) ?? []).contains { $0["id"] as? String == f.id }
                }.map { CloudJSON.name($0["name"], fallback: CloudJSON.id($0["id"]) ?? "?") }.sorted()
            }
        }
        return found.map { CloudFirewall(id: $0.id, name: $0.name, others: others[$0.id] ?? [], rules: $0.rules) }
    }

    /// POST vpc /v3/{project}/vpc/security-group-rules {"security_group_rule": {security_group_id, direction "ingress", ethertype,
    /// protocol, multiport, remote_ip_prefix, action "allow", priority 1, description}}: one for each source of the rule (IPv4 or
    /// IPv6 by the source; none: all of both). Every source is checked before the first is sent.
    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws {
        guard Self.isUUID(firewall.id), rule.protocol == "tcp" || rule.protocol == "udp" else { throw unreadable }
        var sources = (rule.cidrs ?? []) + (rule.ipv6Cidrs ?? [])
        if sources.isEmpty { sources = ["0.0.0.0/0", "::/0"] }
        guard sources.allSatisfy(KeyedFirewall.isCIDR) else { throw unreadable }
        let text = String(note.filter { $0 != "<" && $0 != ">" }.prefix(255))
        let port = CloudJSON.portText(rule)
        for c in sources {
            let body: [String: Any] = ["security_group_rule": ["security_group_id": firewall.id, "direction": "ingress", "ethertype": c.contains(":") ? "IPv6" : "IPv4", "protocol": rule.protocol,
                                                               "multiport": port, "remote_ip_prefix": c, "action": "allow", "priority": 1, "description": text]]
            _ = try await call("POST", "vpc", "/vpc/security-group-rules", body: body)
        }
    }

    /// DELETE vpc /v3/{project}/vpc/security-group-rules/{rule id} for each id of the rule (answered 204): only a rule that is
    /// ours, by an id that is a UUID.
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws {
        guard Self.isUUID(firewall.id), rule.ours == true, let ids = rule.ids, !ids.isEmpty, ids.allSatisfy(Self.isUUID) else { throw unreadable }
        for rid in ids { _ = try await call("DELETE", "vpc", "/vpc/security-group-rules/\(rid)") }
    }
}
