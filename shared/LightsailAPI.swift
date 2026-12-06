// Shared by the Mac and iPhone apps (Foundation, CryptoKit).
// AWS Signature Version 4 and the Lightsail calls VPN Sync uses: GetInstance (state and IP),
// StopInstance, StartInstance, and GetInstancePortStates / OpenInstancePublicPorts /
// CloseInstancePublicPorts (the firewall: a stopped server's VPN ports are closed). LightsailServer
// is Lightsail as CloudServer (CloudAPI.swift) has every provider.
import Foundation
import CryptoKit
import os

struct AWSKey: Codable, Hashable {
    var keyID: String
    var secret: String
}

enum SigV4 {
    static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    static func sha256(_ d: Data) -> String { hex(SHA256.hash(data: d)) }
    static func hmac(_ key: Data, _ msg: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)))
    }

    /// The Authorization header for a request. `headers` are the headers to sign (names are
    /// lower-cased here; include host and x-amz-date). `date` is yyyyMMdd'T'HHmmss'Z'.
    static func authorization(method: String, path: String, query: String, headers: [String: String],
                              body: Data, region: String, service: String, date: String, key: AWSKey) -> String {
        let h = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value.trimmingCharacters(in: .whitespaces)) })
        let names = h.keys.sorted()
        let signed = names.joined(separator: ";")
        let canonical = [method, path, query, names.map { "\($0):\(h[$0]!)\n" }.joined(), signed, sha256(body)].joined(separator: "\n")
        let day = String(date.prefix(8))
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", date, scope, sha256(Data(canonical.utf8))].joined(separator: "\n")
        var k = hmac(Data("AWS4\(key.secret)".utf8), day)
        k = hmac(k, region); k = hmac(k, service); k = hmac(k, "aws4_request")
        let signature = hex(hmac(k, toSign))
        return "AWS4-HMAC-SHA256 Credential=\(key.keyID)/\(scope), SignedHeaders=\(signed), Signature=\(signature)"
    }

    private static let dateLock = NSLock()
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    static func amzDate(_ d: Date = Date()) -> String {
        dateLock.lock(); defer { dateLock.unlock() }
        return dateFormatter.string(from: d)
    }
}

enum LightsailError: LocalizedError {
    case notAllowed(String), api(String)
    var errorDescription: String? {
        switch self {
        case .notAllowed(let perm):
            return String(localized: "This AWS key isn't allowed to call lightsail:\(perm). Add it to the key's policy (VPN Sync on the Mac: Settings → Cloud).")
        case .api(let m): return "Lightsail: \(m)"
        }
    }
}

enum Lightsail {
    private static func call(_ action: String, instance: String, region: String, key: AWSKey,
                             extra: [String: Any] = [:], transport: CloudTransport = URLSessionTransport()) async throws -> [String: Any] {
        guard CloudProvider.isValidRegion(region) else { throw CloudError.unreadable(.lightsail) }
        let host = "lightsail.\(region).amazonaws.com"
        guard let url = URL(string: "https://\(host)/") else { throw CloudError.unreadable(.lightsail) }
        let body = try JSONSerialization.data(withJSONObject: extra.merging(["instanceName": instance]) { a, _ in a })
        let date = SigV4.amzDate()
        let headers = ["content-type": "application/x-amz-json-1.1", "host": host, "x-amz-date": date,
                       "x-amz-target": "Lightsail_20161128.\(action)"]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.httpBody = body; req.timeoutInterval = 20
        for (k, v) in headers where k != "host" { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue(SigV4.authorization(method: "POST", path: "/", query: "", headers: headers, body: body,
                                         region: region, service: "lightsail", date: date, key: key),
                     forHTTPHeaderField: "Authorization")
        let data: Data, resp: HTTPURLResponse
        do { (data, resp) = try await transport.send(req) } catch {
            Log.lightsail.error("\(action, privacy: .public) didn't get an answer: \(Log.kind(error), privacy: .public)")
            throw error
        }
        let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if resp.statusCode >= 300 {
            let code = resp.statusCode
            let json = parsed ?? [:]
            let msg = (json["message"] ?? json["Message"]) as? String ?? "HTTP \(code)"
            if msg.contains("not authorized") || (json["__type"] as? String ?? "").contains("AccessDenied") {
                Log.lightsail.error("\(action, privacy: .public) isn't allowed for the key (HTTP \(code, privacy: .public))")
                throw LightsailError.notAllowed(action)
            }
            // (Amazon's message isn't written: it may name an account or an instance)
            Log.lightsail.error("\(action, privacy: .public) was refused, HTTP \(code, privacy: .public)")
            throw LightsailError.api(msg)
        }
        if data.isEmpty { return [:] }
        guard let json = parsed else { throw CloudError.unreadable(.lightsail) }
        return json
    }

    static func instance(_ name: String, region: String, key: AWSKey, transport: CloudTransport = URLSessionTransport()) async throws -> CloudInstance {
        let j = try await call("GetInstance", instance: name, region: region, key: key, transport: transport)
        let i = j["instance"] as? [String: Any] ?? [:]
        let state = (i["state"] as? [String: Any])?["name"] as? String ?? "unknown"
        return CloudInstance(state: state, ip: i["publicIpAddress"] as? String, staticIP: i["isStaticIp"] as? Bool ?? false)
    }

    static func stop(_ name: String, region: String, key: AWSKey, transport: CloudTransport = URLSessionTransport()) async throws {
        _ = try await call("StopInstance", instance: name, region: region, key: key, transport: transport)
    }

    static func start(_ name: String, region: String, key: AWSKey, transport: CloudTransport = URLSessionTransport()) async throws {
        _ = try await call("StartInstance", instance: name, region: region, key: key, transport: transport)
    }

    // MARK: data allowance

    /// This month's data in and out against the plan's allowance (needs GetInstanceMetricData).
    static func allowance(_ name: String, region: String, key: AWSKey, now: Date = Date(), transport: CloudTransport = URLSessionTransport()) async throws -> DataAllowance? {
        let j = try await call("GetInstance", instance: name, region: region, key: key, transport: transport)
        let net = (j["instance"] as? [String: Any])?["networking"] as? [String: Any]
        let gb = ((net?["monthlyTransfer"] as? [String: Any])?["gbPerMonthAllocated"] as? NSNumber)?.doubleValue ?? 0
        guard gb > 0 else { return nil }
        let start = DataAllowance.month(now).start
        func points(_ metric: String) async throws -> [(Date, Double)] {
            let startEpoch = Int(start.timeIntervalSince1970)
            let endEpoch = max(Int(now.timeIntervalSince1970), startEpoch + 1)
            let r = try await call("GetInstanceMetricData", instance: name, region: region, key: key, extra: [
                "metricName": metric, "period": 3600, "unit": "Bytes", "statistics": ["Sum"],
                "startTime": startEpoch, "endTime": endEpoch], transport: transport)
            return (r["metricData"] as? [[String: Any]] ?? []).compactMap { p in
                guard let t = (p["timestamp"] as? NSNumber)?.doubleValue, let v = (p["sum"] as? NSNumber)?.doubleValue else { return nil }
                return (Date(timeIntervalSince1970: t), v)
            }
        }
        return DataAllowance.from(allowanceGB: gb, inPoints: try await points("NetworkIn"), outPoints: try await points("NetworkOut"), now: now)
    }

    // MARK: firewall

    /// The open rules of the instance's public firewall.
    static func portRules(_ name: String, region: String, key: AWSKey, transport: CloudTransport = URLSessionTransport()) async throws -> [PortRule] {
        let j = try await call("GetInstancePortStates", instance: name, region: region, key: key, transport: transport)
        // (an answer without the list isn't a firewall without rules)
        guard let states = j["portStates"] as? [[String: Any]] else { throw CloudError.unreadable(.lightsail) }
        return states.compactMap { r in
            guard (r["state"] as? String ?? "open") == "open", let f = r["fromPort"] as? Int, let t = r["toPort"] as? Int,
                  let p = r["protocol"] as? String else { return nil }
            return PortRule(fromPort: f, toPort: t, protocol: p, cidrs: r["cidrs"] as? [String],
                            ipv6Cidrs: r["ipv6Cidrs"] as? [String], cidrListAliases: r["cidrListAliases"] as? [String])
        }
    }

    static func open(_ rule: PortRule, instance: String, region: String, key: AWSKey, transport: CloudTransport = URLSessionTransport()) async throws {
        _ = try await call("OpenInstancePublicPorts", instance: instance, region: region, key: key, extra: ["portInfo": rule.json], transport: transport)
    }

    /// Removes the whole rule (every source).
    static func close(_ rule: PortRule, instance: String, region: String, key: AWSKey, transport: CloudTransport = URLSessionTransport()) async throws {
        _ = try await call("CloseInstancePublicPorts", instance: instance, region: region, key: key,
                           extra: ["portInfo": ["fromPort": rule.fromPort, "toPort": rule.toPort, "protocol": rule.protocol]], transport: transport)
    }
}

/// One rule of a Lightsail instance's firewall.
struct PortRule: Codable, Hashable {
    var fromPort: Int
    var toPort: Int
    var `protocol`: String           // tcp, udp, all, icmp
    var cidrs: [String]?
    var ipv6Cidrs: [String]?
    var cidrListAliases: [String]?
    /// Elsewhere than Lightsail: the provider's firewall it is in, whether VPN Sync added it (Hetzner and Vultr say so in
    /// the rule; nil where that isn't known), and the provider's own ids for it (Vultr's rules for IPv4 and IPv6)
    var firewall: String? = nil
    var ours: Bool? = nil
    var ids: [String]? = nil

    var label: String { "\(`protocol`.uppercased()) \(fromPort == toPort ? String(fromPort) : "\(fromPort)-\(toPort)")" }
    var json: [String: Any] {
        var d: [String: Any] = ["fromPort": fromPort, "toPort": toPort, "protocol": `protocol`]
        if let cidrs, !cidrs.isEmpty { d["cidrs"] = cidrs }
        if let ipv6Cidrs, !ipv6Cidrs.isEmpty { d["ipv6Cidrs"] = ipv6Cidrs }
        if let cidrListAliases, !cidrListAliases.isEmpty { d["cidrListAliases"] = cidrListAliases }
        return d
    }
    func isExactly(_ p: ServerPort) -> Bool { `protocol` == p.proto && fromPort == p.port && toPort == p.endPort }
    func covers(_ p: ServerPort) -> Bool { (`protocol` == p.proto || `protocol` == "all") && fromPort <= p.port && p.endPort <= toPort }
    /// Its sources are all of IPv4 (0.0.0.0/0) or all of IPv6 (::/0).
    var letsAllIPv4In: Bool { (cidrs ?? []).contains("0.0.0.0/0") }
    var letsAllIPv6In: Bool { (ipv6Cidrs ?? []).contains { $0 == "::/0" || $0 == "::0/0" } }
    /// It lets everyone reach the port over IPv4 (profiles lead with the server's IPv4 address: a rule for all of IPv6
    /// alone doesn't, nor does one open to a few addresses only). Lightsail's rules as before: one that covers the port.
    func admits(_ p: ServerPort) -> Bool { covers(p) && (firewall == "lightsail" || letsAllIPv4In) }
    /// A rule for one port (or range), open to the same kinds of sources as `others` (everyone, IPv4 and IPv6).
    static func opening(_ p: ServerPort, like others: [PortRule]) -> PortRule {
        let v6 = others.contains { !($0.ipv6Cidrs ?? []).isEmpty }
        return PortRule(fromPort: p.port, toPort: p.endPort, protocol: p.proto, cidrs: ["0.0.0.0/0"], ipv6Cidrs: v6 ? ["::/0"] : nil)
    }
}

/// One Lightsail instance, as CloudServer asks it. Lightsail has one firewall per instance, which guards only it.
struct LightsailServer: CloudServer {
    let instance: String
    let region: String
    let key: AWSKey
    var transport: CloudTransport = URLSessionTransport()
    var provider: CloudProvider { .lightsail }

    func state() async throws -> CloudInstance { try await Lightsail.instance(instance, region: region, key: key, transport: transport) }
    func stop() async throws { try await Lightsail.stop(instance, region: region, key: key, transport: transport) }
    func start() async throws { try await Lightsail.start(instance, region: region, key: key, transport: transport) }
    func allowance(now: Date) async throws -> DataAllowance? { try await Lightsail.allowance(instance, region: region, key: key, now: now, transport: transport) }
    func firewalls() async throws -> [CloudFirewall] {
        let rules = try await Lightsail.portRules(instance, region: region, key: key, transport: transport).map { r -> PortRule in var r = r; r.firewall = "lightsail"; return r }
        return [CloudFirewall(id: "lightsail", name: "Lightsail", others: [], rules: rules)]
    }
    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws {
        try await Lightsail.open(rule, instance: instance, region: region, key: key, transport: transport)
    }
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws {
        try await Lightsail.close(rule, instance: instance, region: region, key: key, transport: transport)
    }
}
