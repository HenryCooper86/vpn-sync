// Shared by the Mac and iPhone apps (Foundation only).
// One-click cloud VPS provisioning across AWS Lightsail, Hetzner, DigitalOcean, and Vultr.
import Foundation

struct CloudRegionOption: Identifiable, Hashable {
    let id: String        // provider region/zone code (e.g. ap-northeast-1a, fsn1, nyc3, nrt)
    let label: String     // human-readable name ("Tokyo", "Frankfurt"…)
}

struct CloudPlanOption: Identifiable, Hashable {
    let id: String        // provider bundle/plan code
    let label: String     // e.g. "Nano (512 MB · 1 TB)"
    var regions: [String]? = nil      // the only regions it is sold in; nil: all of the ones listed here
}

struct ProvisionedServer: Equatable {
    let provider: CloudProvider
    let id: String        // instance ID or Lightsail instance name
    let region: String
    let ip: String?
    let user: String      // default SSH user ("ubuntu" or "root")
}

enum ProvisionError: LocalizedError, Equatable {
    case message(String)
    /// The request that creates the server was sent and didn't come back with a server: the provider may
    /// have made it anyway (a timeout, a dropped connection, a late error), and bills for it if it did.
    case sent(String)
    var errorDescription: String? {
        switch self { case .message(let m), .sent(let m): return m }
    }
}

enum CloudProvision {
    static func regions(for p: CloudProvider) -> [CloudRegionOption] {
        switch p {
        case .lightsail:
            return [
                CloudRegionOption(id: "ap-northeast-1a", label: "Tokyo (ap-northeast-1)"),
                CloudRegionOption(id: "ap-southeast-1a", label: "Singapore (ap-southeast-1)"),
                CloudRegionOption(id: "us-east-1a", label: "Virginia (us-east-1)"),
                CloudRegionOption(id: "us-west-2a", label: "Oregon (us-west-2)"),
                CloudRegionOption(id: "eu-central-1a", label: "Frankfurt (eu-central-1)"),
                CloudRegionOption(id: "eu-west-2a", label: "London (eu-west-2)"),
            ]
        case .hetzner:
            return [
                CloudRegionOption(id: "sin", label: "Singapore (sin)"),
                CloudRegionOption(id: "fsn1", label: "Falkenstein (fsn1)"),
                CloudRegionOption(id: "nbg1", label: "Nuremberg (nbg1)"),
                CloudRegionOption(id: "hel1", label: "Helsinki (hel1)"),
                CloudRegionOption(id: "ash", label: "Ashburn, US East (ash)"),
                CloudRegionOption(id: "hil", label: "Hillsboro, US West (hil)"),
            ]
        case .digitalocean:
            return [
                CloudRegionOption(id: "sgp1", label: "Singapore (sgp1)"),
                CloudRegionOption(id: "fra1", label: "Frankfurt (fra1)"),
                CloudRegionOption(id: "nyc3", label: "New York (nyc3)"),
                CloudRegionOption(id: "sfo3", label: "San Francisco (sfo3)"),
                CloudRegionOption(id: "lon1", label: "London (lon1)"),
                CloudRegionOption(id: "ams3", label: "Amsterdam (ams3)"),
            ]
        case .vultr:
            return [
                CloudRegionOption(id: "nrt", label: "Tokyo (nrt)"),
                CloudRegionOption(id: "sgp", label: "Singapore (sgp)"),
                CloudRegionOption(id: "fra", label: "Frankfurt (fra)"),
                CloudRegionOption(id: "ewr", label: "New Jersey (ewr)"),
                CloudRegionOption(id: "lax", label: "Los Angeles (lax)"),
                CloudRegionOption(id: "lhr", label: "London (lhr)"),
            ]
        case .tencent, .alibaba, .huawei:
            return []      // (the phone doesn't make these servers: vpn-sync on the Mac does)
        }
    }

    /// The plans one region has, the cheapest first
    static func plans(for p: CloudProvider, in region: String) -> [CloudPlanOption] {
        plans(for: p).filter { $0.regions?.contains(region) ?? true }
    }
    /// The plan to have chosen in a region: the same one where it is sold there too, else that region's cheapest
    static func plan(_ id: String, for p: CloudProvider, in region: String) -> String {
        let there = plans(for: p, in: region)
        return there.contains { $0.id == id } ? id : there.first?.id ?? ""
    }

    static func plans(for p: CloudProvider) -> [CloudPlanOption] {
        switch p {
        case .lightsail:
            return [
                CloudPlanOption(id: "nano_3_0", label: "Nano · 512 MB · 1 TB ($5/mo)"),
                CloudPlanOption(id: "micro_3_0", label: "Micro · 1 GB · 2 TB ($7/mo)"),
                CloudPlanOption(id: "small_3_0", label: "Small · 2 GB · 3 TB ($12/mo)"),
            ]
        case .hetzner:
            return [
                CloudPlanOption(id: "cx22", label: "CX22 · 2 vCPU · 4 GB · 20 TB"),
                CloudPlanOption(id: "cpx11", label: "CPX11 · 2 vCPU · 2 GB · 20 TB"),
                CloudPlanOption(id: "cax11", label: "CAX11 (ARM) · 2 vCPU · 4 GB · 20 TB"),
            ]
        case .digitalocean:
            return [
                CloudPlanOption(id: "s-1vcpu-512mb-10gb", label: "Basic · 1 vCPU · 512 MB · 500 GB ($4/mo)"),
                CloudPlanOption(id: "s-1vcpu-1gb", label: "Basic · 1 vCPU · 1 GB · 1 TB ($6/mo)"),
                CloudPlanOption(id: "s-1vcpu-2gb", label: "Basic · 1 vCPU · 2 GB · 2 TB ($12/mo)"),
            ]
        case .vultr:
            return [
                // (one region only, as Vultr's own plan list has it; "vc2-1c-0.5gb-v6" has no IPv4 address, which the VPNs need)
                CloudPlanOption(id: "vc2-1c-0.5gb", label: "Regular · 1 vCPU · 512 MB · 0.5 TB ($3.50/mo)", regions: ["ewr"]),
                CloudPlanOption(id: "vc2-1c-1gb", label: "Regular · 1 vCPU · 1 GB · 1 TB ($5/mo)"),
                CloudPlanOption(id: "vc2-1c-2gb", label: "Regular · 1 vCPU · 2 GB · 2 TB ($10/mo)"),
            ]
        case .tencent, .alibaba, .huawei:
            return []
        }
    }

    /// Creates a new Ubuntu 24.04 server on Hetzner, DigitalOcean, or Vultr using the provider's API token.
    static func createTokenServer(provider: CloudProvider, token: String, name: String, region: String, plan: String, sshPublicKey: String) async throws -> ProvisionedServer {
        switch provider {
        case .hetzner:
            let keyName = "vpnsync-\(name)-\(Int(Date().timeIntervalSince1970))"
            let keyRes = try await jsonRequest("https://api.hetzner.cloud/v1/ssh_keys", token: token, body: ["name": keyName, "public_key": sshPublicKey])
            guard let keyId = (keyRes["ssh_key"] as? [String: Any])?["id"] as? Int else { throw ProvisionError.message("Hetzner didn't return an SSH key ID.") }
            let srvRes = try await sentRequest("https://api.hetzner.cloud/v1/servers", token: token, body: [
                "name": name, "server_type": plan, "image": "ubuntu-24.04", "location": region, "ssh_keys": [keyId]
            ])
            guard let srv = srvRes["server"] as? [String: Any], let id = srv["id"] as? Int else { throw ProvisionError.message("Hetzner didn't return a server ID.") }
            let ip = ((srv["public_net"] as? [String: Any])?["ipv4"] as? [String: Any])?["ip"] as? String
            return ProvisionedServer(provider: .hetzner, id: String(id), region: region, ip: ip, user: "root")

        case .digitalocean:
            let keyName = "vpnsync-\(name)-\(Int(Date().timeIntervalSince1970))"
            let keyRes = try await jsonRequest("https://api.digitalocean.com/v2/account/keys", token: token, body: ["name": keyName, "public_key": sshPublicKey])
            guard let keyId = (keyRes["ssh_key"] as? [String: Any])?["id"] as? Int else { throw ProvisionError.message("DigitalOcean didn't return an SSH key ID.") }
            let srvRes = try await sentRequest("https://api.digitalocean.com/v2/droplets", token: token, body: [
                "name": name, "region": region, "size": plan, "image": "ubuntu-24-04-x64", "ssh_keys": [keyId]
            ])
            guard let d = srvRes["droplet"] as? [String: Any], let id = d["id"] as? Int else { throw ProvisionError.message("DigitalOcean didn't return a droplet ID.") }
            return ProvisionedServer(provider: .digitalocean, id: String(id), region: region, ip: nil, user: "root")

        case .vultr:
            let keyName = "vpnsync-\(name)-\(Int(Date().timeIntervalSince1970))"
            let keyRes = try await jsonRequest("https://api.vultr.com/v2/ssh-keys", token: token, body: ["name": keyName, "ssh_key": sshPublicKey])
            guard let keyId = (keyRes["ssh_key"] as? [String: Any])?["id"] as? String else { throw ProvisionError.message("Vultr didn't return an SSH key ID.") }
            let srvRes = try await sentRequest("https://api.vultr.com/v2/instances", token: token, body: [
                "region": region, "plan": plan, "os_id": 2284, "label": name, "hostname": name, "sshkey_id": [keyId]
            ])
            guard let inst = srvRes["instance"] as? [String: Any], let id = inst["id"] as? String else { throw ProvisionError.message("Vultr didn't return an instance ID.") }
            let ip = (inst["main_ip"] as? String).flatMap { $0 == "0.0.0.0" || $0.isEmpty ? nil : $0 }
            return ProvisionedServer(provider: .vultr, id: id, region: region, ip: ip, user: "root")

        case .lightsail:
            throw ProvisionError.message("Use createLightsailServer for AWS Lightsail.")
        case .tencent, .alibaba, .huawei:
            throw ProvisionError.message("\(provider.label) servers are made with vpn-sync on the Mac.")
        }
    }

    /// Creates a new Ubuntu 24.04 instance on AWS Lightsail using SigV4.
    static func createLightsailServer(key: AWSKey, name: String, availabilityZone: String, bundleId: String, sshPublicKey: String) async throws -> ProvisionedServer {
        let region = availabilityZone.last?.isLetter == true ? String(availabilityZone.dropLast()) : availabilityZone
        let pairName = "vpnsync-\(name)-\(Int(Date().timeIntervalSince1970))"
        _ = try await lightsailCall(key: key, region: region, target: "ImportKeyPair", body: [
            "keyPairName": pairName, "publicKeyBase64": sshPublicKey
        ])
        do {
            _ = try await lightsailCall(key: key, region: region, target: "CreateInstances", body: [
                "instanceNames": [name],
                "availabilityZone": availabilityZone,
                "blueprintId": "ubuntu_24_04",
                "bundleId": bundleId,
                "keyPairName": pairName,
            ])
        } catch { throw ProvisionError.sent(error.localizedDescription) }
        return ProvisionedServer(provider: .lightsail, id: name, region: region, ip: nil, user: "ubuntu")
    }

    /// A POST that creates a server: whatever goes wrong with it afterwards, it may have been made.
    private static func sentRequest(_ urlString: String, token: String, body: [String: Any]) async throws -> [String: Any] {
        do { return try await jsonRequest(urlString, token: token, body: body) }
        catch { throw ProvisionError.sent(error.localizedDescription) }
    }

    /// Whether the provider already has a server with this name (a failed or timed-out create may have made one).
    /// Throws when it can't tell: better not to create than to create twice.
    static func serverExists(provider: CloudProvider, name: String, region: String, token: String? = nil, key: AWSKey? = nil) async throws -> Bool {
        func get(_ url: String) async throws -> [String: Any] {
            guard let token, let u = URL(string: url) else { throw ProvisionError.message("Missing \(provider.label) token.") }
            var req = URLRequest(url: u)
            req.timeoutInterval = 30
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw ProvisionError.message("Couldn't check whether \(provider.label) already has a server named \(name) (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)).")
            }
            return obj
        }
        let q = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        func named(_ list: Any?, _ field: String) -> Bool {
            (list as? [[String: Any]] ?? []).contains { ($0[field] as? String)?.lowercased() == name.lowercased() }
        }
        switch provider {
        case .hetzner: return named(try await get("https://api.hetzner.cloud/v1/servers?name=\(q)")["servers"], "name")
        case .digitalocean: return named(try await get("https://api.digitalocean.com/v2/droplets?name=\(q)&per_page=200")["droplets"], "name")
        case .vultr: return named(try await get("https://api.vultr.com/v2/instances?label=\(q)&per_page=500")["instances"], "label")
        case .tencent, .alibaba, .huawei: throw ProvisionError.message("\(provider.label) servers are made with vpn-sync on the Mac.")
        case .lightsail:
            guard let key else { throw ProvisionError.message("Missing AWS Lightsail key.") }
            let reg = region.last?.isLetter == true ? String(region.dropLast()) : region
            let (status, obj) = try await lightsailRaw(key: key, region: reg, target: "GetInstance", body: ["instanceName": name])
            if (200..<300).contains(status) { return true }
            if status == 400, ((obj["__type"] as? String) ?? "").contains("NotFoundException") { return false }
            throw ProvisionError.message("Couldn't check whether Lightsail already has a server named \(name): \((obj["message"] as? String) ?? "HTTP \(status)").")
        }
    }

    private static func lightsailCall(key: AWSKey, region: String, target: String, body: [String: Any]) async throws -> [String: Any] {
        let (status, obj) = try await lightsailRaw(key: key, region: region, target: target, body: body)
        guard (200..<300).contains(status) else {
            let msg = (obj["message"] as? String) ?? (obj["__type"] as? String) ?? "Lightsail error"
            throw ProvisionError.message(msg)
        }
        return obj
    }

    private static func lightsailRaw(key: AWSKey, region: String, target: String, body: [String: Any]) async throws -> (Int, [String: Any]) {
        let host = "lightsail.\(region).amazonaws.com"
        let payload = try JSONSerialization.data(withJSONObject: body)
        let date = SigV4.amzDate()
        let amzTarget = "Lightsail_20161128.\(target)"
        let headers = ["host": host, "content-type": "application/x-amz-json-1.1", "x-amz-date": date, "x-amz-target": amzTarget]
        let auth = SigV4.authorization(method: "POST", path: "/", query: "", headers: headers, body: payload, region: region, service: "lightsail", date: date, key: key)
        var req = URLRequest(url: URL(string: "https://\(host)/")!)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, obj)
    }

    private static func jsonRequest(_ urlString: String, token: String, body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: urlString)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let err = (obj["error"] as? [String: Any])?["message"] as? String ?? (obj["message"] as? String) ?? (obj["error"] as? String) ?? "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"
            throw ProvisionError.message(err)
        }
        return obj
    }
}
