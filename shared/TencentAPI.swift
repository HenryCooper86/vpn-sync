// Shared by the Mac and iPhone apps (Foundation). Tencent Cloud's Lighthouse as CloudServer (CloudAPI.swift), the calls
// the phone needs, as `vpn-sync cloud` makes them (API 2020-03-24: cloud.tencent.com/document/api/1207). Every request is
// signed by KeyedSigning (TC3-HMAC-SHA256), so the key's secret is in the signature only. The server's id is
// REGION:ID ("ap-singapore:lhins-abc12345"); the region goes in a header. Each instance has a firewall of its own.
import Foundation

struct TencentServer: CloudServer {
    /// REGION:ID
    let id: String
    let key: KeyedKey
    var transport: CloudTransport = URLSessionTransport()
    /// Seconds to wait after a rate limit (the tests make it 0).
    var retryWait: Double = 10
    var clock: () -> Int = { Int(Date().timeIntervalSince1970) }
    var provider: CloudProvider { .tencent }

    private var http: KeyedHTTP { KeyedHTTP(provider: .tencent, key: key, transport: transport, retryWait: retryWait, clock: clock) }
    private var unreadable: CloudError { .unreadable(.tencent) }
    /// The region and the instance go into the request: only of their shapes.
    private func target() throws -> (region: String, id: String) {
        guard let t = CloudProvider.keyedParts(.tencent, id) else { throw unreadable }
        return t
    }
    private func call(_ action: String, _ params: [String: Any]) async throws -> [String: Any] {
        try await http.call(action, region: try target().region, params: params)
    }

    /// DescribeInstances {"InstanceIds": [id]}: InstanceSet (InstanceState, PublicAddresses). A list with nothing in it is "not found".
    private func instance() async throws -> [String: Any] {
        let t = try target()
        guard let set = try await call("DescribeInstances", ["InstanceIds": [t.id]])["InstanceSet"] as? [[String: Any]] else { throw unreadable }
        guard let one = set.first else { throw CloudError.notFound(.tencent, "no instance \(t.id) in \(t.region)") }
        return one
    }

    /// InstanceState RUNNING, STOPPED, STOPPING, STARTING, PENDING, REBOOTING; SHUTDOWN is one returned, waiting to be terminated.
    func state() async throws -> CloudInstance {
        let i = try await instance()
        let raw = (i["InstanceState"] as? String) ?? "unknown"
        let st = ["RUNNING": "running", "STOPPED": "stopped", "STOPPING": "stopping", "STARTING": "pending", "PENDING": "pending",
                  "REBOOTING": "pending", "SHUTDOWN": "returned"][raw] ?? raw.lowercased()
        let ip = (i["PublicAddresses"] as? [Any])?.compactMap { $0 as? String }.first { KeyedFirewall.isIPv4($0) }
        return CloudInstance(state: st, ip: ip, staticIP: true)
    }

    /// StopInstances | StartInstances {"InstanceIds": [id]} (the API has no harder stop)
    func stop() async throws { _ = try await call("StopInstances", ["InstanceIds": [try target().id]]) }
    func start() async throws { _ = try await call("StartInstances", ["InstanceIds": [try target().id]]) }

    /// DescribeInstancesTrafficPackages {"InstanceIds": [id]}: InstanceTrafficPackageSet[].TrafficPackageSet[] (TrafficUsed,
    /// TrafficPackageTotal, StartTime, EndTime; bytes). The package this moment is in, else the newest; its own start and
    /// end are the month. Only data out counts. The rate is the month's data over its hours so far.
    func allowance(now: Date) async throws -> DataAllowance? {
        let j = try await call("DescribeInstancesTrafficPackages", ["InstanceIds": [try target().id]])
        guard let sets = j["InstanceTrafficPackageSet"] as? [[String: Any]] else { throw unreadable }
        let packs = sets.flatMap { ($0["TrafficPackageSet"] as? [[String: Any]]) ?? [] }
            .map { (p: $0, from: KeyedFirewall.time($0["StartTime"]), to: KeyedFirewall.time($0["EndTime"])) }.sorted { $0.from < $1.from }
        guard let k = packs.first(where: { $0.from <= now && now < $0.to }) ?? packs.last else { return nil }
        var (start, end) = DataAllowance.month(now)
        if k.from.timeIntervalSince1970 > 0, k.to > k.from { start = k.from; end = k.to }
        let gb = ((CloudJSON.num(k.p["TrafficPackageTotal"]) ?? 0) / DataAllowance.gib).rounded()
        guard gb > 0 else { return nil }
        let out = max(CloudJSON.num(k.p["TrafficUsed"]) ?? 0, 0)
        let rate = out / max(now.timeIntervalSince(start) / 3600, 1)
        return DataAllowance(allowanceGB: gb, inBytes: 0, outBytes: Int64(out), rate: Int64(rate), monthEnd: end, updated: now, outOnly: true)
    }

    /// DescribeFirewallRules {"InstanceId", "Offset", "Limit"}: FirewallRuleSet (Protocol TCP, UDP, ICMP or ALL; Port ALL, one,
    /// "a,b" or "a-b"; CidrBlock; Action ACCEPT or DROP; FirewallRuleDescription). One firewall, the instance's own: its id is
    /// the instance's, and no other server is in it. A rule open to 0.0.0.0/0 counts as open to IPv4 and IPv6; a DROP rule
    /// lets nothing in. Ours: one rule for exactly one protocol and one port or range, its description starting "VPN Sync";
    /// it carries as its id the rule whole as it was listed, which is how DeleteFirewallRules names it.
    func firewalls() async throws -> [CloudFirewall] {
        let t = try target()
        let raw = try await CloudJSON.pages(first: 0) { offset in
            let j = try await http.call("DescribeFirewallRules", region: t.region, params: ["InstanceId": t.id, "Offset": offset, "Limit": 100])
            guard let items = j["FirewallRuleSet"] as? [[String: Any]] else { throw unreadable }
            let total = Int(CloudJSON.num(j["TotalCount"]) ?? 0)
            return (items, offset + items.count < total && !items.isEmpty ? offset + items.count : nil)
        }
        var rules: [PortRule] = []
        for r in raw {
            guard (r["Action"] as? String ?? "ACCEPT").uppercased() == "ACCEPT" else { continue }
            let word = (r["Protocol"] as? String ?? "").uppercased()
            let protos = ["TCP": ["tcp"], "UDP": ["udp"], "ALL": ["tcp", "udp"]][word] ?? []
            if protos.isEmpty { continue }
            // (a rule for IPv6 addresses only has them in Ipv6CidrBlock, and no CidrBlock)
            let cidr = (r["CidrBlock"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (r["Ipv6CidrBlock"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "0.0.0.0/0"
            guard KeyedFirewall.isCIDR(cidr) else { throw unreadable }
            let note = r["FirewallRuleDescription"] as? String
            let ports = ((r["Port"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "ALL").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            let ours = FirewallPlan.isOurs(note) && (word == "TCP" || word == "UDP") && ports.count == 1
            let kept = ours ? [KeyedFirewall.whole(r, ["Protocol", "Port", "CidrBlock", "Action", "FirewallRuleDescription"])] : nil
            for proto in protos {
                for port in ports {
                    guard let (a, b) = CloudJSON.span(port) else { throw unreadable }
                    rules.append(KeyedFirewall.rule(proto, a, b, cidr: cidr, ours: ours, id: t.id, ids: kept))
                }
            }
        }
        return [CloudFirewall(id: t.id, name: t.id, others: [], rules: rules)]
    }

    /// CreateFirewallRules {"InstanceId", "FirewallRules": [{Protocol, Port, CidrBlock, Action ACCEPT, FirewallRuleDescription}]}:
    /// one rule for each of the rule's sources (all of IPv6 is part of 0.0.0.0/0 here), the note cut to 64 characters.
    /// A rule with no sources is everyone's. Every source is checked before anything is sent.
    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws {
        let t = try target()
        guard firewall.id == t.id, rule.protocol == "tcp" || rule.protocol == "udp" else { throw unreadable }
        let port = CloudJSON.portText(rule)
        let rules = try KeyedFirewall.sources(of: rule).map { cidr -> [String: Any] in
            ["Protocol": rule.protocol.uppercased(), "Port": port, "CidrBlock": cidr, "Action": "ACCEPT", "FirewallRuleDescription": String(note.prefix(64))]
        }
        _ = try await call("CreateFirewallRules", ["InstanceId": t.id, "FirewallRules": rules])
    }

    /// DeleteFirewallRules {"InstanceId", "FirewallRules": [the rule whole, as it was listed]}: only one VPN Sync added,
    /// for exactly the port of the rule it was asked to take away.
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws {
        let t = try target()
        guard firewall.id == t.id, rule.ours == true, let ids = rule.ids, !ids.isEmpty else { throw unreadable }
        var named: [[String: Any]] = []
        for text in ids {
            guard let r = KeyedFirewall.checkedWhole(text), (r["Action"] as? String ?? "ACCEPT") == "ACCEPT", FirewallPlan.isOurs(r["FirewallRuleDescription"] as? String),
                  (r["Protocol"] as? String)?.lowercased() == rule.protocol, let port = r["Port"] as? String,
                  let (a, b) = CloudJSON.span(port), !port.contains(","), (a, b) == (rule.fromPort, rule.toPort) else { throw unreadable }
            named.append(r)
        }
        _ = try await call("DeleteFirewallRules", ["InstanceId": t.id, "FirewallRules": named])
    }
}

/// What Tencent's and Alibaba's firewalls have in common.
enum KeyedFirewall {
    static func isIPv4(_ s: String) -> Bool {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        return p.count == 4 && p.allSatisfy { (1...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } && Int($0)! <= 255 }
    }
    /// An address with its prefix length, as either family writes it (it goes into a request).
    static func isCIDR(_ s: String) -> Bool {
        s.range(of: "^[0-9a-fA-F:.]{2,45}/[0-9]{1,3}$", options: .regularExpression) != nil && s.count <= 49
    }
    /// A time as the providers write it (ISO 8601, UTC); the epoch for anything else.
    static func time(_ v: Any?) -> Date {
        guard let s = v as? String else { return Date(timeIntervalSince1970: 0) }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? Date(timeIntervalSince1970: 0)
    }
    /// A rule of the firewall's listing as a PortRule: a CIDR of 0.0.0.0/0 is open to all of IPv4 and IPv6.
    static func rule(_ proto: String, _ a: Int, _ b: Int, cidr: String, ours: Bool, id: String, ids: [String]?) -> PortRule {
        let all = cidr == "0.0.0.0/0"
        let v6 = cidr.contains(":")
        return PortRule(fromPort: a, toPort: b, protocol: proto, cidrs: all ? ["0.0.0.0/0"] : v6 ? [] : [cidr], ipv6Cidrs: all ? ["::/0"] : v6 ? [cidr] : [],
                        firewall: id, ours: ours, ids: ids)
    }
    /// The sources to send a rule for: its own, with all of IPv6 left out beside all of IPv4 (the one rule is both); none: everyone.
    static func sources(of rule: PortRule, as provider: CloudProvider = .tencent) throws -> [String] {
        var all = (rule.cidrs ?? []) + (rule.ipv6Cidrs ?? [])
        if all.isEmpty { return ["0.0.0.0/0"] }
        if all.contains("0.0.0.0/0") { all.removeAll { $0 == "::/0" || $0 == "::0/0" } }
        var seen: [String] = []
        for c in all {
            guard isCIDR(c) else { throw CloudError.unreadable(provider) }
            if !seen.contains(c) { seen.append(c) }
        }
        return seen
    }
    /// The listed rule's own fields, as text to keep (a rule is named whole to delete it).
    static func whole(_ r: [String: Any], _ keep: [String]) -> String {
        var d: [String: Any] = [:]
        for k in keep { if let v = r[k], !(v is NSNull) { d[k] = v } }
        return (try? KeyedSigning.json(d)) ?? "{}"
    }
    /// What `whole` kept, read back: nothing but the five fields, each text of printable characters and a sensible length.
    static func checkedWhole(_ text: String) -> [String: Any]? {
        guard let d = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], d.keys.allSatisfy({ ["Protocol", "Port", "CidrBlock", "Action", "FirewallRuleDescription"].contains($0) }) else { return nil }
        guard d.values.allSatisfy({ ($0 as? String).map { $0.count <= 128 && !$0.unicodeScalars.contains { $0.properties.generalCategory == .control } } ?? false }) else { return nil }
        guard let proto = d["Protocol"] as? String, ["TCP", "UDP"].contains(proto.uppercased()), let port = d["Port"] as? String,
              port.range(of: "^[0-9]{1,5}(-[0-9]{1,5})?$", options: .regularExpression) != nil else { return nil }
        if let c = d["CidrBlock"] as? String, !isCIDR(c) { return nil }
        return d
    }
}
