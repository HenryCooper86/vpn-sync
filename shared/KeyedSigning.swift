// Shared by the Mac and iPhone apps (Foundation, CryptoKit). How a request to Tencent Cloud or Alibaba Cloud is signed
// (the same two ways as vpn-sync's KEYED_SIGN_PY), how their answers are told apart (KEYED_ANSWER_PY), and the key
// pair the apps carry as one string "KEYID:SECRET". The secret is only ever an input of the signature: what is sent
// holds the key's id and the signature, never the secret.
import Foundation
import CryptoKit

/// A key pair as the apps keep it: ONE string, "KEYID:SECRET" (split at the first colon; neither part has one).
struct KeyedKey: Equatable {
    let id: String
    let secret: String

    /// As vpn-sync's keyed_key_ok: the id is 16 to 64 letters and digits, the secret 20 to 100 of A-Z a-z 0-9 / + = _ -.
    static func parse(_ token: String) -> KeyedKey? {
        guard let colon = token.firstIndex(of: ":") else { return nil }
        let id = String(token[..<colon]), secret = String(token[token.index(after: colon)...])
        guard id.range(of: "^[A-Za-z0-9]{16,64}$", options: .regularExpression) != nil,
              secret.range(of: "^[A-Za-z0-9/+=_-]{20,100}$", options: .regularExpression) != nil else { return nil }
        return KeyedKey(id: id, secret: secret)
    }
}

/// What a signer makes: where to send it, the body (Tencent's), and every header (the signature among them).
struct SignedRequest {
    var url: URL
    var body: Data?
    var headers: [(String, String)]
}

enum KeyedSigning {
    private static func hex<S: Sequence>(_ d: S) -> String where S.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
    static func sha256(_ s: String) -> String { hex(SHA256.hash(data: Data(s.utf8))) }
    private static func mac(_ key: Data, _ s: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: SymmetricKey(data: key))) }

    private static func utc(_ at: Int, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = format
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(at)))
    }

    /// JSON as compact text, keys sorted (a request's body or a parameter that is a list: what is signed is what is sent).
    static func json(_ v: Any) throws -> String {
        let d = try JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: d, as: UTF8.self)
    }

    /// Tencent Cloud, TC3-HMAC-SHA256: POST / with a JSON body; signed are content-type and host, the day, the service
    /// (the host's first word) and the body's SHA-256; the key is HMAC'd from "TC3" + secret through day, service and
    /// "tc3_request". Headers X-TC-Action, X-TC-Version, X-TC-Timestamp and X-TC-Region. `body` is signed and sent as it is.
    static func tencent(host: String, region: String, action: String, version: String = "2020-03-24", body: String,
                        key: KeyedKey, at: Int) -> SignedRequest? {
        guard let url = URL(string: "https://\(host)/") else { return nil }
        let day = utc(at, "yyyy-MM-dd"), ctype = "application/json; charset=utf-8", service = String(host.split(separator: ".").first ?? "")
        let canon = "POST\n/\n\ncontent-type:\(ctype)\nhost:\(host)\n\ncontent-type;host\n\(sha256(body))"
        let scope = "\(day)/\(service)/tc3_request"
        let k = mac(mac(mac(Data(("TC3" + key.secret).utf8), day), service), "tc3_request")
        let sig = hex(mac(k, "TC3-HMAC-SHA256\n\(at)\n\(scope)\n\(sha256(canon))"))
        var h = [("Authorization", "TC3-HMAC-SHA256 Credential=\(key.id)/\(scope), SignedHeaders=content-type;host, Signature=\(sig)"),
                 ("Content-Type", ctype), ("X-TC-Action", action), ("X-TC-Version", version), ("X-TC-Timestamp", String(at))]
        if !region.isEmpty { h.append(("X-TC-Region", region)) }
        return SignedRequest(url: url, body: Data(body.utf8), headers: h)
    }

    /// RFC 3986 as Alibaba wants it: A-Z a-z 0-9 - _ . ~ stay, every other byte of the text is %XX.
    static func encode(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            if (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a) || b == 0x2d || b == 0x5f || b == 0x2e || b == 0x7e { out.append(Character(UnicodeScalar(b))) }
            else { out += String(format: "%%%02X", b) }
        }
        return out
    }

    /// Alibaba Cloud, ACS3-HMAC-SHA256 (V3): POST /?parameters with no body; signed are the sorted parameters, host and
    /// every x-acs- header (action, version, date, a nonce, the body's SHA-256), with the secret as the HMAC key.
    static func alibaba(host: String, action: String, version: String = "2020-06-01", params: [String: String],
                        key: KeyedKey, at: Int, nonce: String) -> SignedRequest? {
        let query = params.keys.sorted().map { "\(encode($0))=\(encode(params[$0]!))" }.joined(separator: "&")
        guard let url = URL(string: "https://\(host)/" + (query.isEmpty ? "" : "?" + query)) else { return nil }
        let empty = sha256("")
        let signed = ["host": host, "x-acs-action": action, "x-acs-content-sha256": empty, "x-acs-date": utc(at, "yyyy-MM-dd'T'HH:mm:ss'Z'"),
                      "x-acs-signature-nonce": nonce, "x-acs-version": version]
        let names = signed.keys.sorted()
        let canon = "POST\n/\n\(query)\n" + names.map { "\($0):\(signed[$0]!)\n" }.joined() + "\n" + names.joined(separator: ";") + "\n" + empty
        let sig = hex(mac(Data(key.secret.utf8), "ACS3-HMAC-SHA256\n" + sha256(canon)))
        var h = [("Authorization", "ACS3-HMAC-SHA256 Credential=\(key.id),SignedHeaders=\(names.joined(separator: ";")),Signature=\(sig)")]
        h += names.filter { $0 != "host" }.map { ($0, signed[$0]!) }
        return SignedRequest(url: url, body: nil, headers: h)
    }

    /// Huawei Cloud, SDK-HMAC-SHA256: a method and a path at the service's host. Signed are content-type (application/json),
    /// host, x-sdk-date and, for a request in a project, x-project-id; the path is signed with each segment encoded and a "/" at
    /// its end, the query sorted and encoded, and the body's SHA-256 (`body` is signed and sent as it is; empty: none). The secret
    /// is the HMAC key. The address sent is the host and the path as given, then the canonical query.
    static func huawei(host: String, method: String, path: String, query: [String: String] = [:], body: String = "", project: String = "",
                       key: KeyedKey, at: Int) -> SignedRequest? {
        let pairs = query.sorted { ($0.key, $0.value) < ($1.key, $1.value) }
        let q = pairs.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&")
        guard let url = URL(string: "https://\(host)\(path)" + (q.isEmpty ? "" : "?" + q)) else { return nil }
        let uri = path.split(separator: "/", omittingEmptySubsequences: false).map { encode(String($0)) }.joined(separator: "/")
        let stamp = utc(at, "yyyyMMdd'T'HHmmss'Z'")
        var signed = ["content-type": "application/json", "host": host, "x-sdk-date": stamp]
        if !project.isEmpty { signed["x-project-id"] = project }
        let names = signed.keys.sorted()
        let canon = "\(method)\n\(uri.hasSuffix("/") ? uri : uri + "/")\n\(q)\n" + names.map { "\($0):\(signed[$0]!)\n" }.joined() + "\n" + names.joined(separator: ";") + "\n" + sha256(body)
        let sig = hex(mac(Data(key.secret.utf8), "SDK-HMAC-SHA256\n\(stamp)\n\(sha256(canon))"))
        var h = [("Authorization", "SDK-HMAC-SHA256 Access=\(key.id), SignedHeaders=\(names.joined(separator: ";")), Signature=\(sig)"),
                 ("Content-Type", "application/json"), ("X-Sdk-Date", stamp)]
        if !project.isEmpty { h.append(("X-Project-Id", project)) }
        return SignedRequest(url: url, body: body.isEmpty ? nil : Data(body.utf8), headers: h)
    }
}

/// How the two tell a refusal from an answer (vpn-sync's KEYED_ANSWER_PY).
enum KeyedAnswer {
    enum Kind: Equatable { case refused, denied, notFound, rate, busy, error }
    enum Verdict {
        case ok([String: Any])
        case failed(Kind, code: String, message: String)
        /// not JSON, or JSON that isn't an object
        case unreadable(status: Int)
    }

    /// One line of printable characters, 200 at most; none of the key's id or secret in it.
    static func clean(_ v: Any?, hiding key: KeyedKey? = nil) -> String {
        var s = ((v as? String) ?? "")
        if let key { for hidden in [key.secret, key.id] { s = s.replacingOccurrences(of: hidden, with: "…") } }
        let line = s.unicodeScalars.map { $0.properties.generalCategory == .control ? (CharacterSet.whitespacesAndNewlines.contains($0) ? " " : "") : String($0) }.joined()
        return String(line.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }

    /// Tencent: always 200; a failure is {"Response": {"Error": {"Code", "Message"}, "RequestId"}}.
    /// Alibaba: the HTTP status, and {"Code", "Message", "RequestId"}.
    static func read(_ provider: CloudProvider, status: Int, data: Data, key: KeyedKey? = nil) -> Verdict {
        guard let d = (data.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: data))) as? [String: Any] else { return .unreadable(status: status) }
        let success = (200..<300).contains(status)
        if provider == .tencent {
            let r = d["Response"] as? [String: Any] ?? [:]
            guard let e = r["Error"] as? [String: Any] else {
                if success { return .ok(r) }
                return .failed(.error, code: "HTTP \(status)", message: "")
            }
            let code = (e["Code"] as? String) ?? ""
            let kind: Kind = code.contains("UnauthorizedOperation") ? .denied : code.hasPrefix("AuthFailure") ? .refused : code.hasPrefix("ResourceNotFound") ? .notFound
                : code.hasPrefix("RequestLimitExceeded") ? .rate
                : ["UnsupportedOperation.LatestOperationUnfinished", "OperationDenied.InstanceOperationInProgress", "FailedOperation.FirewallBusy", "ResourceInUse"].contains(code) ? .busy : .error
            return .failed(kind, code: clean(code, hiding: key), message: clean(e["Message"], hiding: key))
        }
        if provider == .huawei {
            let e = d["error"] as? [String: Any] ?? [:]
            let code = (d["error_code"] as? String) ?? (e["code"] as? String) ?? (success ? "" : (d["code"] as? String) ?? "")
            if success && d["error_code"] == nil && e.isEmpty { return .ok(d) }
            let msg = d["error_msg"] ?? e["message"] ?? (success ? nil : d["message"])
            let kind: Kind = status == 401 || code == "APIGW.0301" ? .refused : status == 403 || ["APIGW.0302", "APIGW.0306", "CBC.0151"].contains(code) ? .denied
                : status == 404 || code == "CBC.99003012" ? .notFound : status == 429 || ["APIGW.0308", "HCSS.14290001"].contains(code) ? .rate : .error
            return .failed(kind, code: clean(code, hiding: key), message: clean(msg, hiding: key))
        }
        let code = (d["Code"] as? String) ?? ""
        if success && code.isEmpty { return .ok(d) }
        let kind: Kind
        if ["InvalidAccessKeyId", "SignatureDoesNotMatch", "IncompleteSignature", "InvalidAccessKeySecret", "InactiveAccessKey"].contains(where: code.hasPrefix) || code == "InvalidTimeStamp.Expired" { kind = .refused }
        else if ["Forbidden.RAM", "NoPermission", "Forbidden.Unauthorized", "Forbidden.NotSupportRAM"].contains(where: code.hasPrefix) || code == "Forbidden" { kind = .denied }
        else if code.hasSuffix(".NotFound") { kind = .notFound }
        else if code.hasPrefix("Throttling") || status == 429 { kind = .rate }
        else { kind = .error }
        return .failed(kind, code: clean(code, hiding: key), message: clean(d["Message"], hiding: key))
    }
}

/// One signed call to Tencent Cloud's or Alibaba Cloud's API. The key is in the signature only.
struct KeyedHTTP {
    let provider: CloudProvider
    let key: KeyedKey
    let transport: CloudTransport
    /// Seconds to wait before asking again after a rate limit or a "still at something" (twice: this, then twice this).
    var retryWait: Double = 10
    /// The time and nonce of a request; the tests fix them.
    var clock: () -> Int = { Int(Date().timeIntervalSince1970) }
    var nonce: () -> String = { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    /// Tencent's API address (the region goes in a header); Alibaba's has the region in it.
    static func host(_ provider: CloudProvider, region: String) -> String? {
        switch provider {
        case .tencent: return "lighthouse.tencentcloudapi.com"
        case .alibaba: return CloudProvider.isValidKeyedRegion(region) ? "swas.\(region).aliyuncs.com" : nil
        default: return nil
        }
    }

    /// The answer's content (Tencent: what is inside "Response"). `params`: Tencent's JSON body, or Alibaba's parameters
    /// (a list or object as its compact JSON). A request is signed again each time it is sent.
    func call(_ action: String, region: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        guard CloudProvider.isValidKeyedRegion(region), action.range(of: "^[A-Za-z]{3,60}$", options: .regularExpression) != nil,
              let host = Self.host(provider, region: region) else { throw CloudError.unreadable(provider) }
        return try await perform(action) { at in
            if provider == .tencent {
                return KeyedSigning.tencent(host: host, region: region, action: action, body: try KeyedSigning.json(params), key: key, at: at)
            }
            var q: [String: String] = [:]
            for (k, v) in params { if let s = v as? String { q[k] = s } else { q[k] = try KeyedSigning.json(v) } }
            return KeyedSigning.alibaba(host: host, action: action, params: q, key: key, at: at, nonce: nonce())
        }
    }

    /// Huawei Cloud: `service` (ecs, vpc or iam) at the region's address, a method and a path (of safe characters) with its
    /// query, a JSON body, and the region's project (32 hex digits) when the request is for one.
    func huawei(_ method: String, service: String, region: String, path: String, query: [String: String] = [:], body: [String: Any]? = nil, project: String = "") async throws -> [String: Any] {
        guard provider == .huawei, ["GET", "POST", "DELETE"].contains(method), ["ecs", "vpc", "iam"].contains(service), CloudProvider.isValidKeyedRegion(region),
              path.range(of: "^/[A-Za-z0-9/_.-]{1,300}$", options: .regularExpression) != nil,
              project.isEmpty || project.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else { throw CloudError.unreadable(provider) }
        let text = try body.map { try KeyedSigning.json($0) } ?? ""
        return try await perform("\(method) \(path)", method: method) { at in
            KeyedSigning.huawei(host: "\(service).\(region).myhuaweicloud.com", method: method, path: path, query: query, body: text, project: project, key: key, at: at)
        }
    }

    private func perform(_ action: String, method: String = "POST", _ sign: (Int) throws -> SignedRequest?) async throws -> [String: Any] {
        var tries = 0
        while true {
            guard let signed = try sign(clock()) else { throw CloudError.unreadable(provider) }
            var req = URLRequest(url: signed.url)
            req.httpMethod = method
            req.timeoutInterval = 30
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            for (k, v) in signed.headers { req.setValue(v, forHTTPHeaderField: k) }
            req.httpBody = signed.body
            let data: Data, resp: HTTPURLResponse
            do { (data, resp) = try await transport.send(req) } catch {
                Log.cloud.error("\(provider.rawValue, privacy: .public) \(action, privacy: .private) got no answer: \(Log.kind(error), privacy: .public)")
                throw error
            }
            let verdict = KeyedAnswer.read(provider, status: resp.statusCode, data: data, key: key)
            switch verdict {
            case .ok(let j): return j
            case .unreadable(let status):
                if (200..<300).contains(status) { throw CloudError.unreadable(provider) }
                Log.cloud.error("\(provider.rawValue, privacy: .public) \(action, privacy: .private) was answered with HTTP \(status, privacy: .public)")
                throw CloudError.api(provider, "HTTP \(status)")
            case .failed(let kind, let code, let message):
                if (kind == .rate || kind == .busy), tries < 2 {
                    tries += 1
                    if retryWait > 0 { try await Task.sleep(nanoseconds: UInt64(retryWait * Double(tries) * 1_000_000_000)) }
                    continue
                }
                Log.cloud.error("\(provider.rawValue, privacy: .public) \(action, privacy: .private) was answered with \(code, privacy: .private)")
                let said = code.isEmpty ? message : message.isEmpty ? code : "\(code): \(message)"
                switch kind {
                case .refused: throw CloudError.refused(provider)
                case .denied: throw CloudError.notAllowed(provider, said)
                case .notFound: throw CloudError.notFound(provider, said)
                case .rate: throw CloudError.rateLimited(provider)
                case .busy, .error: throw CloudError.api(provider, said.isEmpty ? "HTTP \(resp.statusCode)" : said)
                }
            }
        }
    }
}
