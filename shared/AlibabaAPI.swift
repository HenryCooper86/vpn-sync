// Shared by the Mac and iPhone apps (Foundation). Alibaba Cloud's Simple Application Server as CloudServer (CloudAPI.swift),
// the calls the phone needs, as `vpn-sync cloud` makes them (SWAS-OPEN 2020-06-01: alibabacloud.com/help/en/simple-application-server).
// Every request is signed by KeyedSigning (ACS3-HMAC-SHA256), with its parameters in the address and no body, so the
// key's secret is in the signature only. The server's id is REGION:ID ("ap-southeast-1:" and 32 hex digits); the region
// is in the API's address. Each server has a firewall of its own.
import Foundation

struct AlibabaServer: CloudServer {
    /// REGION:ID
    let id: String
    let key: KeyedKey
    var transport: CloudTransport = URLSessionTransport()
    /// Seconds to wait after a rate limit (the tests make it 0).
    var retryWait: Double = 10
    var clock: () -> Int = { Int(Date().timeIntervalSince1970) }
    var nonce: () -> String = { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    var provider: CloudProvider { .alibaba }

    private var http: KeyedHTTP { KeyedHTTP(provider: .alibaba, key: key, transport: transport, retryWait: retryWait, clock: clock, nonce: nonce) }
    private var unreadable: CloudError { .unreadable(.alibaba) }
    /// The region goes into the API's address and the instance into the request: only of their shapes.
    private func target() throws -> (region: String, id: String) {
        guard let t = CloudProvider.keyedParts(.alibaba, id) else { throw unreadable }
        return t
    }

    /// ListInstances RegionId, InstanceIds=["id"]: Instances (Status, PublicIpAddress, CreationTime). A list with nothing in it is "not found".
    private func instance() async throws -> [String: Any] {
        let t = try target()
        guard let list = try await http.call("ListInstances", region: t.region, params: ["RegionId": t.region, "InstanceIds": [t.id]])["Instances"] as? [[String: Any]] else { throw unreadable }
        guard let one = list.first else { throw CloudError.notFound(.alibaba, "no instance \(t.id) in \(t.region)") }
        return one
    }

    /// Status Running, Stopped, Stopping, Starting, Pending (also Resetting, Upgrading, Disabled: as they are, in lower case).
    func state() async throws -> CloudInstance {
        let i = try await instance()
        let raw = (i["Status"] as? String) ?? "unknown"
        let st = ["Running": "running", "Stopped": "stopped", "Stopping": "stopping", "Starting": "pending", "Pending": "pending"][raw] ?? raw.lowercased()
        let ip = (i["PublicIpAddress"] as? String).flatMap { KeyedFirewall.isIPv4($0) ? $0 : nil }
        return CloudInstance(state: st, ip: ip, staticIP: true)
    }

    /// StopInstance | StartInstance RegionId, InstanceId (the API has no harder stop)
    func stop() async throws { let t = try target(); _ = try await http.call("StopInstance", region: t.region, params: ["RegionId": t.region, "InstanceId": t.id]) }
    func start() async throws { let t = try target(); _ = try await http.call("StartInstance", region: t.region, params: ["RegionId": t.region, "InstanceId": t.id]) }

    /// ListInstancesTrafficPackages RegionId, InstanceIds=["id"]: InstanceTrafficPackageUsages (TrafficUsed,
    /// TrafficPackageTotal; bytes, "the current monthly cycle", which it doesn't date: taken from the day of the month (and
    /// the time) the server was made on, in UTC, as ListInstances' CreationTime says). Only data out counts.
    func allowance(now: Date) async throws -> DataAllowance? {
        let t = try target()
        let made = KeyedFirewall.time(try await instance()["CreationTime"])
        guard let usages = try await http.call("ListInstancesTrafficPackages", region: t.region, params: ["RegionId": t.region, "InstanceIds": [t.id]])["InstanceTrafficPackageUsages"] as? [[String: Any]] else { throw unreadable }
        let k = usages.first ?? [:]
        var (start, end) = DataAllowance.month(now)
        if made.timeIntervalSince1970 > 0 { (start, end) = Self.cycle(from: made, now: now) }
        let gb = ((CloudJSON.num(k["TrafficPackageTotal"]) ?? 0) / DataAllowance.gib).rounded()
        guard gb > 0 else { return nil }
        let out = max(CloudJSON.num(k["TrafficUsed"]) ?? 0, 0)
        let rate = out / max(now.timeIntervalSince(start) / 3600, 1)
        return DataAllowance(allowanceGB: gb, inBytes: 0, outBytes: Int64(out), rate: Int64(rate), monthEnd: end, updated: now, outOnly: true)
    }

    /// The month that began on `made`'s day of the month (a shorter month's last day instead) and contains `now`.
    static func cycle(from made: Date, now: Date) -> (start: Date, end: Date) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let m = cal.dateComponents([.day, .hour, .minute], from: made)
        func turn(_ y: Int, _ mo: Int) -> Date {
            let first = cal.date(from: DateComponents(year: y, month: mo, day: 1))!
            let days = cal.range(of: .day, in: .month, for: first)!.count
            return cal.date(from: DateComponents(year: y, month: mo, day: min(m.day!, days), hour: m.hour, minute: m.minute))!
        }
        let n = cal.dateComponents([.year, .month], from: now)
        var s = turn(n.year!, n.month!)
        if s > now { s = n.month! == 1 ? turn(n.year! - 1, 12) : turn(n.year!, n.month! - 1) }
        let c = cal.dateComponents([.year, .month], from: s)
        return (s, c.month! == 12 ? turn(c.year! + 1, 1) : turn(c.year!, c.month! + 1))
    }

    /// ListFirewallRules RegionId, InstanceId, PageNumber, PageSize: FirewallRules (RuleId, RuleProtocol TCP, UDP or TCP+UDP;
    /// Port one or "a/b"; SourceCidrIp; Policy accept or drop; Remark). One firewall, the server's own: its id is the
    /// instance's, and no other server is in it. A rule open to 0.0.0.0/0 counts as open to IPv4 and IPv6; a drop rule lets
    /// nothing in. Ours: one rule for exactly one protocol and one port or range, its remark starting "VPN Sync"; it
    /// carries its RuleId (32 hex digits, which go into DeleteFirewallRule).
    func firewalls() async throws -> [CloudFirewall] {
        let t = try target()
        let raw = try await CloudJSON.pages(first: 1) { page in
            let j = try await http.call("ListFirewallRules", region: t.region, params: ["RegionId": t.region, "InstanceId": t.id, "PageNumber": String(page), "PageSize": "100"])
            guard let items = j["FirewallRules"] as? [[String: Any]] else { throw unreadable }
            let total = Int(CloudJSON.num(j["TotalCount"]) ?? 0)
            return (items, (page - 1) * 100 + items.count < total && !items.isEmpty ? page + 1 : nil)
        }
        var rules: [PortRule] = []
        for r in raw {
            guard (r["Policy"] as? String ?? "accept").lowercased() == "accept" else { continue }
            let word = (r["RuleProtocol"] as? String ?? "").uppercased()
            let protos = ["TCP": ["tcp"], "UDP": ["udp"], "TCP+UDP": ["tcp", "udp"]][word] ?? []
            if protos.isEmpty { continue }
            let cidr = (r["SourceCidrIp"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "0.0.0.0/0"
            guard KeyedFirewall.isCIDR(cidr) else { throw unreadable }
            let ours = FirewallPlan.isOurs(r["Remark"] as? String) && (word == "TCP" || word == "UDP")
            let rid = r["RuleId"] as? String
            if ours, rid?.range(of: "^[0-9a-f]{32}$", options: .regularExpression) == nil { throw unreadable }
            // (the port as "a/b" or "a-b" or one; none is all of them)
            guard let (a, b) = CloudJSON.span(((r["Port"] as? String) ?? "").replacingOccurrences(of: "/", with: "-")) else { throw unreadable }
            for proto in protos {
                rules.append(KeyedFirewall.rule(proto, a, b, cidr: cidr, ours: ours, id: t.id, ids: ours ? rid.map { [$0] } : nil))
            }
        }
        return [CloudFirewall(id: t.id, name: t.id, others: [], rules: rules)]
    }

    /// CreateFirewallRules RegionId, InstanceId, FirewallRules=[{RuleProtocol, Port ("443" or "a/b"), SourceCidrIp, Remark}]:
    /// one rule for each of the rule's sources (all of IPv6 is part of 0.0.0.0/0 here), the note as Remark (64 characters
    /// at most). A rule with no sources is everyone's. Every source is checked before anything is sent.
    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws {
        let t = try target()
        guard firewall.id == t.id, rule.protocol == "tcp" || rule.protocol == "udp" else { throw unreadable }
        let port = CloudJSON.portText(rule, separator: "/")
        let rules = try KeyedFirewall.sources(of: rule, as: .alibaba).map { cidr -> [String: Any] in
            ["RuleProtocol": rule.protocol.uppercased(), "Port": port, "SourceCidrIp": cidr, "Remark": String(note.prefix(64))]
        }
        _ = try await http.call("CreateFirewallRules", region: t.region, params: ["RegionId": t.region, "InstanceId": t.id, "FirewallRules": rules])
    }

    /// DeleteFirewallRule RegionId, InstanceId, RuleId, for the rule's id: 32 hex digits, and only a rule VPN Sync added.
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws {
        let t = try target()
        guard firewall.id == t.id, rule.ours == true, let ids = rule.ids, !ids.isEmpty,
              ids.allSatisfy({ $0.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil }) else { throw unreadable }
        for rid in ids { _ = try await http.call("DeleteFirewallRule", region: t.region, params: ["RegionId": t.region, "InstanceId": t.id, "RuleId": rid]) }
    }
}
