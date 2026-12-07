// Shared by the Mac and iPhone apps (Foundation). DigitalOcean as CloudServer (CloudAPI.swift), the calls the phone
// needs, as `vpn-sync cloud` makes them (API reference: docs.digitalocean.com/reference/api). Every request goes
// through CloudHTTP, so the token is only ever in the Authorization header. DigitalOcean has no data allowance for
// one droplet, and its firewall rules don't say who added them.
import Foundation

struct DigitalOceanServer: CloudServer {
    let id: String
    let token: String
    var transport: CloudTransport = URLSessionTransport()
    /// Seconds to wait after a 429 (the tests make it 0).
    var retryWait: Double = 2
    var provider: CloudProvider { .digitalocean }

    private var http: CloudHTTP { CloudHTTP(provider: .digitalocean, base: "https://api.digitalocean.com/v2", token: token, transport: transport, retryWait: retryWait) }
    private var unreadable: CloudError { .unreadable(.digitalocean) }
    /// The id goes into the API's addresses: only a number does.
    private func checkedID() throws -> String {
        guard provider.isValidID(id) else { throw unreadable }
        return id
    }

    /// GET /droplets/{id}: droplet (status, networks.v4[].type/ip_address, tags).
    private func droplet() async throws -> [String: Any] {
        guard let d = try await http.call("GET", "/droplets/\(try checkedID())")["droplet"] as? [String: Any] else { throw unreadable }
        return d
    }

    func state() async throws -> CloudInstance {
        let d = try await droplet()
        let status = d["status"] as? String
        let st = ["active": "running", "off": "stopped", "new": "pending"][status ?? ""] ?? status ?? "unknown"
        let v4 = (d["networks"] as? [String: Any])?["v4"] as? [[String: Any]] ?? []
        let ip = v4.first { $0["type"] as? String == "public" }?["ip_address"] as? String
        return CloudInstance(state: st, ip: ip?.isEmpty == false ? ip : nil, staticIP: true)
    }

    /// POST /droplets/{id}/actions {"type": "shutdown"} (a graceful shutdown)
    func stop() async throws { _ = try await http.call("POST", "/droplets/\(try checkedID())/actions", body: ["type": "shutdown"]) }
    /// POST /droplets/{id}/actions {"type": "power_on"}
    func start() async throws { _ = try await http.call("POST", "/droplets/\(try checkedID())/actions", body: ["type": "power_on"]) }

    /// DigitalOcean's API has no allowance for one droplet (it pools them for the whole account).
    func allowance(now: Date) async throws -> DataAllowance? { nil }

    /// A list, page after page: GET path?page=N&per_page=200, items under `key`, links.pages.next (a link with page=N).
    private func pages(_ path: String, key: String) async throws -> [[String: Any]] {
        try await CloudJSON.pages(first: 1) { page in
            let j = try await http.call("GET", "\(path)?per_page=200&page=\(page)")
            guard let items = j[key] as? [[String: Any]] else { throw unreadable }
            let link = ((j["links"] as? [String: Any])?["pages"] as? [String: Any])?["next"] as? String
            let next = link.flatMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "page" }?.value }.flatMap { Int($0) }
            return (items, next)
        }
    }

    /// GET /firewalls (id, name, droplet_ids, tags, inbound_rules[].protocol/ports/action/sources.addresses) for those that
    /// name this droplet or one of its tags; and, when they guard others, GET /droplets (id, name, tags).
    /// A list in an answer: none (absent or null) is empty, one of another shape is an answer this can't read (never
    /// taken as "no droplets", "no tags" or "no rules").
    private func list<T>(_ v: Any?) throws -> [T] {
        guard let v, !(v is NSNull) else { return [] }
        guard let l = v as? [T] else { throw unreadable }
        return l
    }

    func firewalls() async throws -> [CloudFirewall] {
        let d = try await droplet()
        guard let me = Int64(id) else { throw unreadable }
        let tags = Set(try list(d["tags"]) as [String])
        func ids(_ f: [String: Any]) throws -> Set<Int64> {
            let raw: [Any] = try list(f["droplet_ids"])
            return Set(try raw.map { v in
                guard let i = CloudJSON.int64(v) else { throw unreadable }
                return i
            })
        }
        let mine = try await pages("/firewalls", key: "firewalls").filter { (f: [String: Any]) throws -> Bool in
            let ftags: [String] = try list(f["tags"])
            return try ids(f).contains(me) || !tags.isDisjoint(with: ftags)
        }
        var droplets: [[String: Any]] = []
        let elsewhere = try mine.contains { (f: [String: Any]) throws -> Bool in
            let ftags: [String] = try list(f["tags"])
            return try !ids(f).subtracting([me]).isEmpty || !ftags.isEmpty
        }
        if elsewhere {
            droplets = try await pages("/droplets", key: "droplets")
        }
        var names: [String: String] = [:]
        for v in droplets { if let i = CloudJSON.id(v["id"]) { names[i] = CloudJSON.name(v["name"], fallback: i) } }
        var out: [CloudFirewall] = []
        for f in mine {
            guard let fid = CloudJSON.id(f["id"]) else { throw unreadable }
            let ftags = Set(try list(f["tags"]) as [String])
            var others = try ids(f)
            for v in droplets {
                let vtags: [String] = try list(v["tags"])
                guard !ftags.isDisjoint(with: vtags) else { continue }
                guard let i = CloudJSON.int64(v["id"]) else { throw unreadable }
                others.insert(i)
            }
            others.remove(me)
            var rules: [PortRule] = []
            for r in try list(f["inbound_rules"]) as [[String: Any]] {
                guard let proto = r["protocol"] as? String, proto == "tcp" || proto == "udp",
                      (r["action"] as? String ?? "allow") == "allow" else { continue }
                guard let (a, b) = CloudJSON.span(r["ports"]) else { throw unreadable }
                // (a rule for droplets, tags or load balancers only has no addresses: it lets only those in)
                let src: [String] = try list((r["sources"] as? [String: Any])?["addresses"])
                // (no `ours`: nothing in a rule says who added it)
                rules.append(PortRule(fromPort: a, toPort: b, protocol: proto, cidrs: src.filter { !$0.contains(":") },
                                      ipv6Cidrs: src.filter { $0.contains(":") }, firewall: fid, ours: nil))
            }
            out.append(CloudFirewall(id: fid, name: CloudJSON.name(f["name"], fallback: fid),
                                     others: others.map { names[String($0)] ?? String($0) }.sorted(), rules: rules))
        }
        return out
    }

    private func firewallPath(_ f: CloudFirewall) throws -> String {
        guard !f.id.isEmpty, f.id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { throw unreadable }
        return "/firewalls/\(f.id)/rules"
    }

    /// POST /firewalls/{id}/rules {"inbound_rules": [{"protocol", "ports", "sources": {"addresses": [...]}}]}: the rule's
    /// own addresses, else everyone's.
    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws {
        var src = (rule.cidrs ?? []) + (rule.ipv6Cidrs ?? [])
        if src.contains(where: { $0.hasPrefix("source:") }) { throw unreadable }
        if src.isEmpty { src = ["0.0.0.0/0", "::/0"] }
        let one: [String: Any] = ["protocol": rule.protocol, "ports": CloudJSON.portText(rule), "sources": ["addresses": src]]
        _ = try await http.call("POST", try firewallPath(firewall), body: ["inbound_rules": [one]])
    }

    /// DELETE /firewalls/{id}/rules with the rule exactly as the firewall has it (protocol, ports, sources). The rule is
    /// read again for that: its ports may be written "0" or "all". One with sources other than addresses (droplets,
    /// tags, load balancers) can't be named by addresses alone, so it is left.
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws {
        let path = try firewallPath(firewall)
        guard let f = try await http.call("GET", "/firewalls/\(firewall.id)")["firewall"] as? [String: Any] else { throw unreadable }
        let wantSrc = Set((rule.cidrs ?? []) + (rule.ipv6Cidrs ?? []))
        let match = (f["inbound_rules"] as? [[String: Any]] ?? []).first { r in
            guard r["protocol"] as? String == rule.protocol, (r["action"] as? String ?? "allow") == "allow",
                  let (a, b) = CloudJSON.span(r["ports"]), a == rule.fromPort && b == rule.toPort else { return false }
            if wantSrc.isEmpty { return true }
            let addrs = (r["sources"] as? [String: Any])?["addresses"] as? [String] ?? []
            return Set(addrs) == wantSrc
        }
        guard let match else { throw CloudError.notFound(.digitalocean, "rule") }
        let sources = match["sources"] as? [String: Any] ?? [:]
        let others = sources.contains { k, v in k != "addresses" && !((v as? [Any])?.isEmpty ?? (v is NSNull)) }
        guard !others, let addresses = sources["addresses"] as? [String], !addresses.isEmpty,
              let ports = match["ports"] as? String else { throw unreadable }
        var one: [String: Any] = ["protocol": rule.protocol, "ports": ports, "sources": ["addresses": addresses]]
        if let action = match["action"] as? String { one["action"] = action }      // (as the API's own example has it)
        _ = try await http.call("DELETE", path, body: ["inbound_rules": [one]])
    }
}
