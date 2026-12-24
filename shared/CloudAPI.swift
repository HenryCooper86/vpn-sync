// Shared by the Mac and iPhone apps (Foundation). The clouds a server can be on, and what the iPhone app asks of
// them itself (the Mac runs vpn-sync aws and vpn-sync cloud for the same): a server's state and address, stop and
// start, the month's data against its plan, and the firewall in front of it. Lightsail (LightsailAPI.swift),
// Hetzner Cloud (HetznerAPI.swift), DigitalOcean (DigitalOceanAPI.swift), Vultr (VultrAPI.swift), Tencent Cloud
// (TencentAPI.swift), Alibaba Cloud (AlibabaAPI.swift) and Huawei Cloud (HuaweiAPI.swift) each answer through CloudServer. A token only ever goes
// into a request's Authorization header: never into an address, a log line or an error. Tencent's and Alibaba's
// key (an id and a secret, in the apps one string "KEYID:SECRET") is only an input of the signature (KeyedSigning.swift).
import Foundation
import os

/// Where a server runs, when VPN Sync knows it.
enum CloudProvider: String, CaseIterable, Codable, Hashable {
    case lightsail, hetzner, digitalocean, vultr, tencent, alibaba, huawei

    /// The ones with an API token (Lightsail has an AWS key). Tencent, Alibaba and Huawei have a key pair, carried as one
    /// string "KEYID:SECRET" where a token is.
    static let withTokens: [CloudProvider] = [.hetzner, .digitalocean, .vultr, .tencent, .alibaba, .huawei]
    /// The ones with a key pair and a region to each server (their provider id is REGION:ID).
    var isKeyed: Bool { self == .tencent || self == .alibaba || self == .huawei }

    /// Its name as people know it (a name: not translated).
    var label: String {
        switch self {
        case .lightsail: return "Lightsail"
        case .hetzner: return "Hetzner"
        case .digitalocean: return "DigitalOcean"
        case .vultr: return "Vultr"
        case .tencent: return "Tencent Cloud"
        case .alibaba: return "Alibaba Cloud"
        case .huawei: return "Huawei Cloud"
        }
    }
    /// Every one but Lightsail keeps a server's address across a stop and start: there is no static IP to set up.
    var keepsAddress: Bool { self != .lightsail }
    /// DigitalOcean's API has no data allowance for one droplet (it pools them for the whole account).
    /// (and Huawei's Flexus L has none to read.)
    var hasAllowance: Bool { self != .digitalocean && self != .huawei }
    /// On Hetzner, Vultr, Tencent and Alibaba only data out counts against the allowance; on Lightsail data in and out both do.
    var countsOutOnly: Bool { self == .hetzner || self == .vultr || self == .tencent || self == .alibaba }

    /// As vpn-sync's prov_region_ok: a region of Tencent, Alibaba or Huawei ("ap-singapore", "cn-hangzhou"; it goes into an address).
    static func isValidKeyedRegion(_ region: String) -> Bool {
        region.range(of: "^[a-z]{2,4}-[a-z0-9]{2,20}(-[a-z0-9]{1,12}){0,2}$", options: .regularExpression) != nil
    }

    /// The region and the id in a keyed provider's REGION:ID, each of its own shape; nil when it isn't one.
    static func keyedParts(_ provider: CloudProvider, _ id: String) -> (region: String, id: String)? {
        guard provider.isKeyed, let colon = id.firstIndex(of: ":") else { return nil }
        let region = String(id[..<colon]), rest = String(id[id.index(after: colon)...])
        guard isValidKeyedRegion(region) else { return nil }
        let pattern: String
        switch provider {
        case .tencent: pattern = "^lhins-[0-9a-z]{6,16}$"
        case .alibaba: pattern = "^[0-9a-f]{32}$"
        default: pattern = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
        }
        return rest.range(of: pattern, options: .regularExpression) != nil ? (region, rest) : nil
    }

    /// As vpn-sync's prov_id_ok: Hetzner's and DigitalOcean's ids are numbers, Vultr's a UUID (they go into the API's
    /// addresses); Tencent's, Alibaba's and Huawei's are REGION:ID.
    func isValidID(_ id: String) -> Bool {
        switch self {
        case .tencent, .alibaba, .huawei:
            return Self.keyedParts(self, id) != nil
        case .hetzner, .digitalocean:
            return (1...19).contains(id.count) && id.allSatisfy { $0.isASCII && $0.isNumber }
        case .vultr:
            return id.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil
        case .lightsail:
            return !id.isEmpty
        }
    }

    /// The provider of a server, from its settings as vpn-sync reads them: PROVIDER with a good PROVIDER_ID, else
    /// Lightsail when it has a region (as before there were others), else none.
    static func of(provider: String?, id: String?, region: String?) -> CloudProvider? {
        if let p = provider.flatMap(CloudProvider.init(rawValue:)), p != .lightsail, let id, p.isValidID(id) { return p }
        if let region, !region.isEmpty { return .lightsail }
        return nil
    }

    /// AWS region names are ASCII letters, digits and hyphens (e.g. "ap-northeast-1").
    static func isValidRegion(_ region: String) -> Bool {
        !region.isEmpty && region.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// The server's page in the provider's console, as vpn-sync cloud console and aws console give it.
    func consoleURL(id: String?, region: String?) -> URL? {
        switch self {
        case .lightsail:
            guard let region, Self.isValidRegion(region) else { return nil }
            return URL(string: "https://\(region).console.aws.amazon.com/lightsail/webapp/home/instances")
        case .hetzner: return URL(string: "https://console.hetzner.com/projects")
        case .digitalocean: return id.flatMap { isValidID($0) ? URL(string: "https://cloud.digitalocean.com/droplets/\($0)") : nil }
        case .vultr: return id.flatMap { isValidID($0) ? URL(string: "https://my.vultr.com/subs/?id=\($0)") : nil }
        case .tencent: return URL(string: "https://console.tencentcloud.com/lighthouse/instance/index")
        case .alibaba:
            guard let id, let (r, i) = Self.keyedParts(self, id).map({ ($0.region, $0.id) }) else { return nil }
            return URL(string: "https://swasnext.console.alibabacloud.com/servers/\(r)/\(i)")
        case .huawei:
            let mainland = id.flatMap { Self.keyedParts(self, $0) }?.region.hasPrefix("cn-") == true
            return URL(string: mainland ? "https://console.huaweicloud.com/" : "https://console-intl.huaweicloud.com/")
        }
    }
}

/// A server's state at its provider: running, stopped, stopping, pending (or the provider's own word), and its address.
struct CloudInstance: Equatable {
    var state: String
    var ip: String?
    /// Its address stays across a stop and start: a static IP on Lightsail, always on the others.
    var staticIP: Bool
    var isRunning: Bool { state == "running" }
    var isDown: Bool { state == "stopped" || state == "stopping" }
    var label: String {
        switch state {
        case "stopping": return String(localized: "stopping…")
        case "pending": return String(localized: "starting…")
        case "running": return String(localized: "running")
        case "stopped": return String(localized: "stopped")
        case "unknown": return String(localized: "unknown")
        default: return state
        }
    }
}
typealias LightsailInstance = CloudInstance

/// One firewall of the provider in front of a server.
struct CloudFirewall: Hashable {
    var id: String
    var name: String
    /// The other servers it guards (their names at the provider, else their ids). Empty: only this one.
    var others: [String]
    /// Its rules that let TCP or UDP in (each rule's `firewall` is this id).
    var rules: [PortRule]
}

/// What the iPhone app asks of a server's provider. The Mac app asks vpn-sync instead.
protocol CloudServer {
    var provider: CloudProvider { get }
    func state() async throws -> CloudInstance
    /// Shuts it down: gently where the provider can (Vultr's API has only a hard stop).
    func stop() async throws
    func start() async throws
    /// This month's data against the plan's allowance; nil when the provider has none for it.
    func allowance(now: Date) async throws -> DataAllowance?
    /// The provider's firewalls in front of it, with their rules that let TCP or UDP in. Empty: none guards it.
    func firewalls() async throws -> [CloudFirewall]
    /// Lets the rule's sources reach its port (or range) in that firewall: a rule put back after a stop as it was, a new
    /// one as FirewallPlan.newRule makes it; a rule with no sources at all, everyone. Hetzner, Vultr, Tencent and Alibaba keep `note` with
    /// the rule ("VPN Sync: WireGuard"), which is how a rule VPN Sync added is known again; Lightsail and DigitalOcean have no room for it.
    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws
    /// Takes that rule (as firewalls() gave it) away.
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws
}

extension CloudServer {
    func allowance() async throws -> DataAllowance? { try await allowance(now: Date()) }
}

enum CloudServers {
    /// The server at its provider, when there is what it takes: the provider's id for it and the provider's token (for
    /// Lightsail the region, the instance's name and the AWS key). Nil otherwise.
    static func make(_ provider: CloudProvider, id: String?, region: String?, aws: AWSKey?, token: String?,
                     transport: CloudTransport = URLSessionTransport()) -> CloudServer? {
        switch provider {
        case .lightsail:
            guard let id, !id.isEmpty, let region, CloudProvider.isValidRegion(region), let aws else { return nil }
            return LightsailServer(instance: id, region: region, key: aws, transport: transport)
        case .hetzner, .digitalocean, .vultr:
            guard let id, provider.isValidID(id), let token, !token.isEmpty else { return nil }
            switch provider {
            case .hetzner: return HetznerServer(id: id, token: token, transport: transport)
            case .digitalocean: return DigitalOceanServer(id: id, token: token, transport: transport)
            default: return VultrServer(id: id, token: token, transport: transport)
            }
        case .tencent, .alibaba:
            guard let id, provider.isValidID(id), let token, let key = KeyedKey.parse(token) else { return nil }
            return provider == .tencent ? TencentServer(id: id, key: key, transport: transport) : AlibabaServer(id: id, key: key, transport: transport)
        case .huawei:
            guard let id, provider.isValidID(id), let token, let key = KeyedKey.parse(token) else { return nil }
            return HuaweiServer(id: id, key: key, transport: transport)
        }
    }
}

// MARK: what may be changed in a firewall

/// The same care vpn-sync takes in a provider's firewall, for the iPhone: only a rule VPN Sync added is ever taken
/// away, never one in a firewall that guards other servers too (the Mac asks about those first; the phone leaves them
/// alone), and a server with no firewall at its provider gets none.
enum FirewallPlan {
    /// The rules for exactly this port that may be taken away while the server is stopped, and the firewalls they are in
    /// (a stop saves each, and a start puts each back as it was). On Lightsail the rule for exactly that port (one
    /// firewall per instance, as the iPhone always did); on Hetzner, Vultr, Tencent and Alibaba (whose one firewall guards
    /// only its server) every one VPN Sync added, in a firewall that guards no other server, and whose sources are
    /// addresses (a Vultr rule for "cloudflare" or a load balancer couldn't be put back as it was); on DigitalOcean none, as its rules don't say who added them (the Mac keeps a note
    /// of those it added; the iPhone can't see it).
    static func closable(_ p: ServerPort, provider: CloudProvider, in fws: [CloudFirewall]) -> [(firewall: CloudFirewall, rule: PortRule)] {
        switch provider {
        case .lightsail:
            for f in fws { if let r = f.rules.first(where: { $0.isExactly(p) }) { return [(f, r)] } }
            return []
        case .digitalocean:
            return []
        case .hetzner, .vultr, .tencent, .alibaba, .huawei:
            var out: [(firewall: CloudFirewall, rule: PortRule)] = []
            for f in fws where f.others.isEmpty {
                for r in f.rules where r.isExactly(p) && r.ours == true && !((r.cidrs ?? []) + (r.ipv6Cidrs ?? [])).contains(where: { $0.hasPrefix("source:") }) {
                    out.append((f, r))
                }
            }
            return out
        }
    }

    enum Opening: Equatable {
        /// a rule lets everyone in over IPv4 already
        case allowed
        /// no firewall of the provider guards the server: nothing to open
        case noFirewall
        /// a rule for it goes into this firewall, which guards only this server
        case into(CloudFirewall)
        /// only firewalls that guard other servers too are there: left alone (named, for the message)
        case shared(CloudFirewall)
        /// a rule in this firewall for exactly this port lets only some sources in: the owner narrowed it, so it is left
        /// as it is (not widened, nor another rule added next to it)
        case restricted(CloudFirewall)
    }

    /// Where a rule that lets the port in goes. A rule open to a few sources that covers the port as part of a wider
    /// range says nothing about this port, and one open to all of IPv6 only doesn't let IPv4 in: neither counts.
    static func opening(_ p: ServerPort, in fws: [CloudFirewall]) -> Opening {
        guard !fws.isEmpty else { return .noFirewall }
        if fws.contains(where: { f in f.rules.contains { $0.admits(p) } }) { return .allowed }
        if let f = fws.first(where: { f in f.rules.contains { narrowed($0, p) } }) { return .restricted(f) }
        if let alone = fws.first(where: { $0.others.isEmpty }) { return .into(alone) }
        return .shared(fws[0])
    }

    /// A rule for exactly that port that doesn't let all of IPv4 in, other than one for all of IPv6 and nothing of IPv4
    /// (that one only lacks its IPv4 half).
    static func narrowed(_ r: PortRule, _ p: ServerPort) -> Bool {
        guard r.isExactly(p), r.firewall != "lightsail", !r.letsAllIPv4In else { return false }
        return !((r.cidrs ?? []).isEmpty && r.letsAllIPv6In)
    }

    /// The rule opening(…) puts into `f` for the port: on Lightsail open to the same kinds of sources as its other rules
    /// (as before); elsewhere to all of IPv4 and IPv6, but IPv4 only where a rule already lets all of IPv6 in to it.
    static func newRule(_ p: ServerPort, provider: CloudProvider, in fws: [CloudFirewall], into f: CloudFirewall) -> PortRule {
        if provider == .lightsail { return PortRule.opening(p, like: f.rules) }
        // (Tencent's and Alibaba's rule for 0.0.0.0/0 is for every address family: both halves are one rule there)
        if provider == .tencent || provider == .alibaba {
            return PortRule(fromPort: p.port, toPort: p.endPort, protocol: p.proto, cidrs: ["0.0.0.0/0"], ipv6Cidrs: ["::/0"])
        }
        let v6 = fws.contains { $0.rules.contains { $0.covers(p) && $0.letsAllIPv6In } }
        return PortRule(fromPort: p.port, toPort: p.endPort, protocol: p.proto, cidrs: ["0.0.0.0/0"], ipv6Cidrs: v6 ? [] : ["::/0"])
    }

    /// What of a rule a stop took away (as it was saved) the firewalls don't let in yet: nil when all of it is back, or
    /// when no firewall guards the server any more; else the rule with only its sources that are still missing (a stop
    /// that took away a Vultr rule's IPv4 half and not its IPv6 half: the IPv4 half).
    static func missing(_ saved: PortRule, in fws: [CloudFirewall]) -> PortRule? {
        guard !fws.isEmpty else { return nil }
        let covering = fws.flatMap { $0.rules }.filter { r in
            (r.protocol == saved.protocol || r.protocol == "all") && r.fromPort <= saved.fromPort && saved.toPort <= r.toPort
        }
        let v4 = saved.cidrs ?? [], v6 = saved.ipv6Cidrs ?? []
        if v4.isEmpty && v6.isEmpty { return covering.isEmpty ? saved : nil }
        let lack4 = v4.filter { s in !covering.contains { r in r.letsAllIPv4In || (r.cidrs ?? []).contains(s) } }
        let lack6 = v6.filter { s in !covering.contains { r in r.letsAllIPv6In || (r.ipv6Cidrs ?? []).contains(s) } }
        if lack4.isEmpty && lack6.isEmpty { return nil }
        var r = saved
        r.cidrs = lack4; r.ipv6Cidrs = lack6
        return r
    }

    /// The port can't get in from everyone: a firewall guards the server and none of its rules lets all of IPv4 in to it.
    static func isClosed(_ p: ServerPort, in fws: [CloudFirewall]) -> Bool {
        !fws.isEmpty && !fws.contains { f in f.rules.contains { $0.admits(p) } }
    }

    /// The sources a rule lets in, as the iPhone names them ("203.0.113.4/32, cloudflare"); nil when there are more
    /// than three, or none it can name (a DigitalOcean rule for tags or droplets).
    static func sources(_ r: PortRule) -> String? {
        let all = ((r.cidrs ?? []) + (r.ipv6Cidrs ?? [])).map { $0.hasPrefix("source:") ? String($0.dropFirst(7)) : $0 }
        return all.isEmpty || all.count > 3 ? nil : all.joined(separator: listSep)
    }

    /// "VPN Sync: WireGuard": what a rule VPN Sync adds says about itself (as vpn-sync's fw_vpn_label).
    static func note(_ vpn: String) -> String {
        let name: String
        switch vpn {
        case "openvpn": name = "OpenVPN"
        case "wireguard": name = "WireGuard"
        case "reality": name = "Reality"
        case "ssh2": name = "second SSH port"
        case "home": name = "Reach Home"
        case "relay": name = "Two Servers"
        default: name = AddonNames.get(vpn) ?? vpn
        }
        return "VPN Sync: \(name)"
    }

    /// A rule written by VPN Sync says so at its start.
    static func isOurs(_ note: String?) -> Bool { (note ?? "").hasPrefix("VPN Sync") }
}

// MARK: errors

enum CloudError: LocalizedError, Equatable {
    /// 401: a wrong token or a deleted one (Vultr: or this device's address isn't in the key's access control)
    case refused(CloudProvider)
    /// 403: the token may not do this
    case notAllowed(CloudProvider, String)
    case notFound(CloudProvider, String)
    /// 429, still after waiting
    case rateLimited(CloudProvider)
    /// anything else: the provider's message, or the HTTP status
    case api(CloudProvider, String)
    /// an answer that isn't what the provider's documentation says
    case unreadable(CloudProvider)

    var errorDescription: String? {
        switch self {
        case .refused(.vultr):
            return String(localized: "Vultr refused the API key: a wrong key, or this device's address isn't in the key's access control.")
        case .refused(let p):
            return p.isKeyed ? String(localized: "\(p.label) refused the key: a wrong one, or deleted.")
                : String(localized: "\(p.label) refused the token: a wrong one, or deleted.")
        case .notAllowed(let p, let m):
            return p.isKeyed ? String(localized: "\(p.label): the key isn't allowed to do this (\(m)). VPN Sync on the Mac says what it needs: Settings → Cloud.")
                : String(localized: "\(p.label): the token isn't allowed to do this (\(m)). VPN Sync on the Mac says what it needs: Settings → Cloud.")
        case .notFound(let p, let m):
            return String(localized: "\(p.label): not found (\(m)).")
        case .rateLimited(let p):
            return String(localized: "\(p.label) is busy (its rate limit was reached). Try again in a few minutes.")
        case .api(let p, let m):
            return "\(p.label): \(m)"
        case .unreadable(let p):
            return String(localized: "\(p.label) answered in a way VPN Sync doesn't understand.")
        }
    }
}

// MARK: requests

/// How a request is sent: URLSession in the apps, a stand-in in the tests.
protocol CloudTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: CloudTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (d, r) = try await URLSession.shared.data(for: request)
        guard let h = r as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (d, h)
    }
}

/// One JSON API of a provider, with a bearer token (Hetzner, DigitalOcean and Vultr all take one).
struct CloudHTTP {
    let provider: CloudProvider
    let base: String
    let token: String
    let transport: CloudTransport
    /// Seconds to wait before asking again after a 429 (twice: this, then twice this). The tests make it 0.
    var retryWait: Double = 2

    /// The answer's JSON (an empty object for an empty answer). `path` begins with / and may have a query.
    func call(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let url = URL(string: base + path) else { throw CloudError.unreadable(provider) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        // (the path, not the address: a query never holds a token, but it's kept short in the log)
        let what = "\(method) \(path.split(separator: "?").first.map(String.init) ?? path)"
        var tries = 0
        while true {
            let data: Data, resp: HTTPURLResponse
            do { (data, resp) = try await transport.send(req) } catch {
                Log.cloud.error("\(provider.rawValue, privacy: .public) \(what, privacy: .private) got no answer: \(Log.kind(error), privacy: .public)")
                throw error
            }
            let code = resp.statusCode
            if (200..<300).contains(code) {
                if data.isEmpty { return [:] }
                guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CloudError.unreadable(provider) }
                return j
            }
            if code == 429, tries < 2 {
                tries += 1
                if retryWait > 0 {
                    let delay = Self.retryAfter(resp) ?? (retryWait * Double(tries))
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                continue
            }
            Log.cloud.error("\(provider.rawValue, privacy: .public) \(what, privacy: .private) was answered with HTTP \(code, privacy: .public)")
            let msg = Self.message(data) ?? "HTTP \(code)"
            switch code {
            case 401: throw CloudError.refused(provider)
            case 403: throw CloudError.notAllowed(provider, msg)
            case 404: throw CloudError.notFound(provider, msg)
            case 429: throw CloudError.rateLimited(provider)
            default: throw CloudError.api(provider, msg)
            }
        }
    }

    /// Parses an integer Retry-After header (seconds), clamped to 1...60 s.
    static func retryAfter(_ resp: HTTPURLResponse) -> Double? {
        guard let raw = resp.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              let secs = Double(raw), secs >= 0 else { return nil }
        return min(max(secs, 0), 60)
    }

    /// The error's message in each provider's way: Hetzner {"error": {"message"}}, Vultr {"error": "…"},
    /// DigitalOcean {"message"}. One line, 200 characters at most.
    static func message(_ data: Data) -> String? {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let m: String?
        if let e = j["error"] as? [String: Any] { m = e["message"] as? String }
        else if let e = j["error"] as? String { m = e }
        else { m = j["message"] as? String }
        guard let m else { return nil }
        let line = m.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(200))
    }
}
