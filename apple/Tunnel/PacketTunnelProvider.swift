// The tunnel itself, in an extension the system starts: WireGuardKit with the profile the app handed over.
// iPhone: an app extension. Mac: a system extension, which runs as root and outside the person's session.
import Foundation
import NetworkExtension
import os

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private static let log = Logger(subsystem: "local.vpnsync.tunnel", category: "tunnel")

    // (names of servers and their addresses are private in the system's log)
    private lazy var adapter = WireGuardAdapter(with: self) { level, message in
        if level == .error { Self.log.error("\(message, privacy: .private)") } else { Self.log.debug("\(message, privacy: .private)") }
    }

    private let keeper = ProfileKeeper(group: Bundle.main.object(forInfoDictionaryKey: TunnelKey.group) as? String)

    private var settings: NETunnelProviderProtocol? { protocolConfiguration as? NETunnelProviderProtocol }
    private var id: String { settings?.providerConfiguration?[TunnelKey.id] as? String ?? "" }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        do {
            #if os(macOS)
            if options?[TunnelKey.forget] != nil {
                try keeper.forget(id: id)
                throw TunnelFault.forgotten
            }
            #endif
            let handed = options?[TunnelKey.profile] as? String
            guard let text = handed ?? keeper.read(id: id) else { throw TunnelFault.noProfile }
            let conf = try configuration(text)
            #if os(macOS)
            // (without it the tunnel still comes up; only the system couldn't start it again without the app)
            if let handed { do { try keeper.keep(handed, id: id) } catch { Self.log.error("the profile couldn't be kept: \(error, privacy: .public)") } }
            #endif
            adapter.start(tunnelConfiguration: conf) { completionHandler($0.map(Self.fault)) }
        } catch {
            Self.log.error("not started: \(error, privacy: .public)")
            completionHandler(error is TunnelFault ? error : TunnelFault.engine)
        }
    }

    // (Upstream ends the whole process here on the Mac, against a fault of 2017 in app extensions. This is a system
    // extension, and not known to need it: something to look at when it runs for the first time.)
    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        Self.log.info("stopped, reason \(reason.rawValue)")
        adapter.stop { _ in completionHandler() }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let answer = completionHandler ?? { _ in }
        switch TunnelMessage(messageData) {
        case .stats: adapter.getRuntimeConfiguration { answer($0.flatMap { try? JSONEncoder().encode(TunnelStats(runtime: $0)) }) }
        case .profile(let text):
            do {
                adapter.update(tunnelConfiguration: try configuration(text)) { [keeper, id] e in
                    #if os(macOS)
                    if e == nil { do { try keeper.keep(text, id: id) } catch { Self.log.error("the profile couldn't be kept: \(error, privacy: .public)") } }
                    #endif
                    answer(Data([UInt8(e.map(Self.fault)?.rawValue ?? 0)]))
                }
            } catch { answer(Data([UInt8((error as? TunnelFault ?? .engine).rawValue)])) }
        case nil: answer(nil)
        }
    }

    private func configuration(_ text: String) throws -> TunnelConfiguration {
        do { return try TunnelProfile(text).configuration(block: settings?.includeAllNetworks ?? false) }
        catch let e as TunnelProfile.Refused { Self.log.error("\(e.text, privacy: .public)"); throw TunnelFault.profile }
    }

    private static func fault(_ e: WireGuardAdapterError) -> TunnelFault {
        switch e {
        case .dnsResolution: return .noName
        case .setNetworkSettings: return .settings
        case .cannotLocateTunnelFileDescriptor, .invalidState, .startWireGuardBackend: return .engine
        }
    }
}
