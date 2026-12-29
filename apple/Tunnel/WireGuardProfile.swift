// A profile that was read and checked (TunnelProfile), as WireGuardKit takes it.
import Foundation

extension TunnelProfile {
    /// What the tunnel is brought up with. Throws `Refused`: nothing outside can be blocked with this one, or WireGuardKit reads a value another way.
    func configuration(block: Bool) throws -> TunnelConfiguration {
        let p = try whole(block: block)
        func need<T>(_ x: T?) throws -> T {
            guard let x else { throw Refused(why: .other, text: "this profile can't be used: WireGuardKit doesn't take one of its values") }
            return x
        }
        var i = InterfaceConfiguration(privateKey: try need(PrivateKey(base64Key: p.privateKey)))
        i.addresses = try p.addresses.map { try need(IPAddressRange(from: $0.text)) }
        i.dns = try p.dns.map { try need(DNSServer(from: $0.text)) }
        i.mtu = p.mtu.map(UInt16.init)
        var peer = PeerConfiguration(publicKey: try need(PublicKey(base64Key: p.publicKey)))
        peer.preSharedKey = try p.sharedKey.map { try need(PreSharedKey(base64Key: $0)) }
        peer.allowedIPs = try p.allowed.map { try need(IPAddressRange(from: $0.text)) }
        peer.endpoint = try need(Endpoint(from: p.endpoint))
        peer.persistentKeepAlive = p.keepalive.map(UInt16.init)
        return TunnelConfiguration(name: nil, interface: i, peers: [peer])
    }
}
