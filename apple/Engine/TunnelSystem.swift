// What TunnelEngine needs of the system. AppleTunnel is the real one; the tests have a made-up one.
import Foundation
import NetworkExtension

/// The app's place in the system's VPN settings, as far as the engine looks at it.
struct TunnelSetup: Equatable {
    /// What the profile is kept under. It says nothing of the server.
    var id = UUID().uuidString
    /// The server's address or name, which Settings shows. Empty: none yet.
    var server = ""
    var block = false
    var onDemand: [NEOnDemandRule] = []
    /// Whether it's the VPN the device uses: another app's may have taken its place.
    var enabled = true
}

@MainActor
protocol TunnelSystem: AnyObject {
    /// Whether this build carries the part that connects.
    var present: Bool { get }
    var changed: () -> Void { get set }
    var status: NEVPNStatus { get }

    /// Whether the part that connects is installed in this version. On the iPhone it always is: it comes with the app.
    func partInstalled() async -> Bool
    func installPart() async throws

    /// nil: the app has no place in the settings yet.
    func load() async throws -> TunnelSetup?
    /// Asks the person the first time.
    func save(_ s: TunnelSetup) async throws
    func remove() async throws

    /// Puts the profile where the extension finds it, or gives back what it's to be started with.
    func handOver(_ profile: String, id: String) throws -> [String: NSObject]
    /// Whether the profile kept under `id` is gone. On the iPhone all of ours go: they can be from before the app was
    /// installed again, under an id nobody knows any more.
    func forgetProfile(_ id: String) async -> Bool
    /// The Mac: the part that connects keeps the profile. It gets it with the start and not before, and only it can forget it: it's
    /// started for that, so it must be installed and switched on.
    var partKeeps: Bool { get }

    func start(_ options: [String: NSObject]) throws
    func stop()
    /// Why the tunnel ended the last time.
    func lastError() async -> Error?
    /// nil: no answer.
    func send(_ message: Data) async -> Data?
}

/// The extension inside this app, by what its own Info.plist says.
struct TunnelPart {
    let id: String, version: String
    /// The keychain group it shares with the app (iPhone).
    let group: String?

    static func inside(_ app: Bundle = .main) -> TunnelPart? {
        #if os(macOS)
        let folder = app.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions")
        let name = (app.bundleIdentifier ?? "") + ".tunnel.systemextension"
        #else
        guard let folder = app.builtInPlugInsURL else { return nil }
        let name = "VPNSyncTunnel.appex"
        #endif
        guard let b = Bundle(url: folder.appendingPathComponent(name)), let id = b.bundleIdentifier else { return nil }
        return TunnelPart(id: id, version: b.infoDictionary?["CFBundleVersion"] as? String ?? "", group: b.infoDictionary?[TunnelKey.group] as? String)
    }
}

/// The real one: NETunnelProviderManager.
@MainActor
final class AppleTunnel: TunnelSystem {
    private let part = TunnelPart.inside()
    private var manager: NETunnelProviderManager?
    private var watching: NSObjectProtocol?

    init() {
        // (all of the app's connections, and there is one)
        watching = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    deinit { if let watching { NotificationCenter.default.removeObserver(watching) } }

    var changed: () -> Void = {}
    var present: Bool { part != nil }
    var status: NEVPNStatus { manager?.connection.status ?? .invalid }
    private var session: NETunnelProviderSession? { manager?.connection as? NETunnelProviderSession }

    #if os(macOS)
    private lazy var installer = MacTunnelInstaller()
    func partInstalled() async -> Bool { if let part { return await installer.installed(part) } else { return false } }
    func installPart() async throws {
        guard let part else { throw TunnelFailed(why: .missing) }
        try await installer.install(part)
    }
    #else
    func partInstalled() async -> Bool { present }
    func installPart() async throws { throw TunnelFailed(why: .missing) }
    #endif

    // MARK: its place in the settings

    func load() async throws -> TunnelSetup? {
        guard let part else { throw TunnelFailed(why: .missing) }
        manager = try await NETunnelProviderManager.loadAllFromPreferences().first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == part.id }
        return manager.flatMap(Self.read)
    }

    func save(_ s: TunnelSetup) async throws {
        guard let part else { throw TunnelFailed(why: .missing) }
        let m = manager ?? NETunnelProviderManager()
        Self.write(s, part: part.id, to: m)
        try await m.saveToPreferences()
        // (without reading it again, the first start fails)
        try await m.loadFromPreferences()
        manager = m
    }

    func remove() async throws {
        try await manager?.removeFromPreferences()
        manager = nil
    }

    static func write(_ s: TunnelSetup, part: String, to m: NETunnelProviderManager) {
        let p = m.protocolConfiguration as? NETunnelProviderProtocol ?? NETunnelProviderProtocol()
        p.providerBundleIdentifier = part
        p.providerConfiguration = [TunnelKey.id: s.id]
        // (the system refuses one without it, and shows it)
        p.serverAddress = s.server.isEmpty ? "VPN Sync" : s.server
        p.includeAllNetworks = s.block
        // (printers and other devices at home too, as on the computers. What else the system leaves out stays as it is.)
        p.excludeLocalNetworks = !s.block
        m.protocolConfiguration = p
        m.localizedDescription = "VPN Sync"
        m.isEnabled = s.enabled
        m.onDemandRules = s.onDemand
        m.isOnDemandEnabled = !s.onDemand.isEmpty
    }

    static func read(_ m: NETunnelProviderManager) -> TunnelSetup? {
        guard let p = m.protocolConfiguration as? NETunnelProviderProtocol, let id = p.providerConfiguration?[TunnelKey.id] as? String else { return nil }
        return TunnelSetup(id: id, server: p.serverAddress ?? "", block: p.includeAllNetworks, onDemand: m.isOnDemandEnabled ? m.onDemandRules ?? [] : [], enabled: m.isEnabled)
    }

    // MARK: its profile

    #if os(macOS)
    func handOver(_ profile: String, id: String) throws -> [String: NSObject] { [TunnelKey.profile: profile as NSString] }

    /// Only the extension can take it out of the System keychain, so it's started for that, and ends at once.
    func forgetProfile(_ id: String) async -> Bool {
        guard (try? start([TunnelKey.forget: true as NSNumber])) != nil else { return false }
        for _ in 0..<50 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if status == .disconnected || status == .invalid { if TunnelFault(await lastError()) == .forgotten { return true } }
        }
        return false
    }
    let partKeeps = true
    #else
    private var keeper: ProfileKeeper { ProfileKeeper(group: part?.group) }
    func handOver(_ profile: String, id: String) throws -> [String: NSObject] { try keeper.keep(profile, id: id); return [:] }
    func forgetProfile(_ id: String) async -> Bool { (try? keeper.forgetAll()) != nil }
    let partKeeps = false
    #endif

    // MARK: the tunnel

    func start(_ options: [String: NSObject]) throws {
        guard let session else { throw TunnelFailed(why: .other) }
        try session.startTunnel(options: options)
    }

    func stop() { session?.stopTunnel() }

    func lastError() async -> Error? {
        guard let session else { return nil }
        return await answer { done in session.fetchLastDisconnectError { done($0) } } ?? nil
    }

    func send(_ message: Data) async -> Data? {
        guard let session else { return nil }
        return await answer { done in
            do { try session.sendProviderMessage(message) { done($0) } } catch { done(nil) }
        } ?? nil
    }
}

/// What `ask` is answered with, or nil: an extension that is ended meanwhile never answers, and nor may the system.
func answer<T>(within seconds: Double = 40, _ ask: (@escaping @Sendable (T) -> Void) -> Void) async -> T? {
    await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
        let once = FirstAnswer(c)
        ask { once.answer($0) }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.answer(nil) }
    }
}

/// The first answer counts.
private final class FirstAnswer<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<T?, Never>?
    init(_ c: CheckedContinuation<T?, Never>) { waiting = c }
    func answer(_ x: T?) { lock.lock(); let c = waiting; waiting = nil; lock.unlock(); c?.resume(returning: x) }
}
