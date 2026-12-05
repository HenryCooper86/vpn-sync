// Shared by the Mac and iPhone apps (Foundation). DigitalOcean as CloudServer (CloudAPI.swift). A SKELETON, TO BE WRITTEN.
import Foundation

struct DigitalOceanServer: CloudServer {
    let id: String
    let token: String
    var transport: CloudTransport = URLSessionTransport()
    var provider: CloudProvider { .digitalocean }

    func state() async throws -> CloudInstance { throw CloudError.unreadable(provider) }
    func stop() async throws { throw CloudError.unreadable(provider) }
    func start() async throws { throw CloudError.unreadable(provider) }
    func allowance(now: Date) async throws -> DataAllowance? { nil }
    func firewalls() async throws -> [CloudFirewall] { [] }
    func open(_ rule: PortRule, in firewall: CloudFirewall, note: String) async throws { throw CloudError.unreadable(provider) }
    func close(_ rule: PortRule, in firewall: CloudFirewall) async throws { throw CloudError.unreadable(provider) }
}
