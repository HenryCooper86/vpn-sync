// This device's own tunnel, from the app's side: what LinkEngine is in the Android, Windows and Linux apps (LinkModel.kt).
// It knows nothing of servers, devices or words for the screen: the model above it does. One thing at a time: whoever calls
// `ask`, `up`, `down` or `forget` waits for the one before (LinkModel's worker does). Only in builds with VPNSYNC_TUNNEL.
import Foundation
import NetworkExtension

/// What a person chose about the tunnel.
struct TunnelOptions: Equatable {
    /// Nothing leaves outside the VPN while it's up (`includeAllNetworks`; the system lets a few things of its own past it).
    var block = false
    /// When the system connects and disconnects by itself (at the start, away from trusted Wi-Fi). Empty: only the person does.
    /// The system gets them once the tunnel is up, and they end with `down`.
    var onDemand: [NEOnDemandRule] = []
}

/// Why it couldn't.
struct TunnelFailed: Error, Equatable {
    enum Why: Equatable {
        /// The person said no, or the system doesn't let the app.
        case notAllowed
        /// The server's name wasn't found.
        case noName
        /// The profile can't be used, and why.
        case profile(TunnelProfile.Refused.Why)
        /// Mac: the part that connects waits for a yes in System Settings. After that, `ask` again.
        case approval
        /// Mac: the system only takes it from an app in the Applications folder.
        case notInApplications
        /// Mac: the computer has to be restarted first.
        case restart
        /// This build has no part that connects.
        case missing
        /// It's up, as it was asked for; only the rules for connecting by itself couldn't be saved.
        case rules
        /// `cancel` was called.
        case cancelled
        /// The system still has the profile, and with it the key.
        case profileStays
        case other
    }
    let why: Why
    /// What was there before is as it was: a tunnel that was up is still up.
    var kept = false
}

/// How far the connection is, as the apps show it.
enum TunnelState: Equatable {
    case off, connecting, connected, noAnswer

    static let patience: TimeInterval = 15
    /// WireGuard shakes hands every 2 minutes; the profiles' keepalive sees to it that there's always something to send.
    static let stale: TimeInterval = 180

    /// - began: when this tunnel was put up. An answer from before that isn't one.
    /// - was: what it was the last time.
    static func now(_ status: NEVPNStatus, stats: TunnelStats?, began: Date, was: TunnelState, at now: Date = Date()) -> TunnelState {
        switch status {
        case .invalid, .disconnected, .disconnecting: return .off
        case .connecting: return .connecting
        case .connected, .reasserting: break
        @unknown default: return .connecting
        }
        // ("connected" is only that the tunnel is there: whether the server answers, WireGuard says. A second's room: it rounds)
        if let a = stats?.answered, a >= began.addingTimeInterval(-1), now.timeIntervalSince(a) < stale { return .connected }
        return was == .connected || was == .noAnswer || now.timeIntervalSince(began) >= patience ? .noAnswer : .connecting
    }
}

@MainActor
final class TunnelEngine {
    private let system: TunnelSystem
    private let pause: (TimeInterval) async -> Void

    convenience init() { self.init(system: AppleTunnel()) }

    /// How long the Mac's installer may take to say something. (A question to the person ends the waiting: `approval`.)
    private let patience: TimeInterval

    init(system: TunnelSystem, patience: TimeInterval = 30, pause: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.system = system
        self.patience = patience
        self.pause = pause
        system.changed = { [weak self] in self?.changed() }
    }

    /// Told when `status` is another: also when the system or the person changed it elsewhere (Settings).
    var changed: () -> Void = {}

    var status: NEVPNStatus { system.status }
    var isUp: Bool { [.connected, .connecting, .reasserting].contains(status) }
    /// Whether nothing gets past the tunnel now. It ends with the tunnel.
    var blocked: Bool { isUp && setup?.block == true }
    /// Whether the system has rules of ours: it may connect by itself.
    var ruled: Bool { setup?.onDemand.isEmpty == false }

    /// What the system has kept, as it was last read or written.
    private var setup: TunnelSetup?
    /// The profile the tunnel goes with, as far as this program put it up.
    private var has: String?
    /// A start is under way; and it isn't wanted any more.
    private var starting = false, cancelled = false

    /// Whether `profile` is what is up now, with the same block: `up` would see to the rules only, and nobody notices.
    func runs(_ profile: String, block: Bool) -> Bool { (status == .connected || status == .reasserting) && has == profile && setup?.block == block }

    // MARK: whether it may

    /// Whether the person has said yes to everything `ask` asks. Call it once when the app starts: `status` and `blocked` are known only after it.
    func allowed() async -> Bool {
        // (what can't be read now is taken as it was)
        do { setup = try await loaded() } catch { return false }
        guard setup != nil else { return false }
        return await partInstalled()
    }

    /// The system's own questions: that the app may add a VPN; on the Mac first that it may install the part that connects.
    func ask() async throws {
        guard system.present else { throw TunnelFailed(why: .missing) }
        if await !partInstalled() { try await installPart() }
        if let s = try await loaded() { setup = s } else { try await save(TunnelSetup()) }
    }

    // MARK: up and down

    /// Connects with `profile` (a WireGuard .conf), in place of what is up. Throws TunnelFailed, and nothing else.
    /// - handed: called as soon as the system has this profile in place of the one before, whatever becomes of it. When it then
    ///   doesn't come up, and there are rules (`ruled`), the system goes on trying with it.
    func up(_ profile: String, options: TunnelOptions = TunnelOptions(), handed: () -> Void = {}) async throws {
        cancelled = false
        let p: TunnelProfile
        do { p = try TunnelProfile(profile); _ = try p.whole(block: options.block) }
        catch { throw TunnelFailed(why: .profile((error as? TunnelProfile.Refused)?.why ?? .other), kept: isUp) }
        guard let was = try await loaded() else { throw TunnelFailed(why: .notAllowed) }
        setup = was
        var s = was
        s.server = p.host; s.block = options.block; s.enabled = true

        // (the same once more would make WireGuard shake hands anew, and count from nothing)
        if runs(profile, block: options.block) { handed(); return try await saveRules(options.onDemand, s) }
        // Up already, with the same block: the tunnel goes on with the new profile, so that nothing gets out in between.
        if was.block == options.block, status == .connected || status == .reasserting, let answer = await system.send(TunnelMessage.profile(profile).data), let code = answer.first {
            if let fault = TunnelFault(rawValue: Int(code)) { throw TunnelFailed(why: Self.why(fault), kept: true) }
            _ = try handOver(profile, s)
            has = profile
            handed()
            try await saveRules(options.onDemand, s)
            return
        }
        // (asking a tunnel that doesn't answer takes a while)
        if cancelled { throw TunnelFailed(why: .cancelled, kept: isUp) }
        starting = true
        defer { starting = false }
        // No rule may start anything while it's stopped and started: that would be the profile from before, or none.
        if !was.onDemand.isEmpty { var off = was; off.onDemand = []; try await save(off) }
        do { try await end() } catch {
            if !was.onDemand.isEmpty { try? await save(was) }
            throw error
        }
        s.onDemand = []
        let start = try handOver(profile, s)
        var there = !system.partKeeps
        if there { handed() }
        do {
            // (the block is in there: it's set before the start)
            try await save(s)
            if cancelled { throw TunnelFailed(why: .cancelled) }
            do { try system.start(start) } catch { throw TunnelFailed(why: Self.why(error)) }
            if !there { there = true; handed() }
            try await started()
        } catch {
            let f = error as? TunnelFailed ?? TunnelFailed(why: .other)
            // (what may work later, a rule tries again. Not when the part that connects still has the profile from before)
            s.onDemand = options.onDemand
            if there, f.why == .noName || f.why == .other, !s.onDemand.isEmpty { try? await save(s) }
            throw f
        }
        has = profile
        starting = false
        if !options.onDemand.isEmpty { try await saveRules(options.onDemand, s) }
    }

    /// The rules of a tunnel that is up, and its name in Settings: the tunnel itself has what it needs, so it stays when they
    /// can't be saved.
    private func saveRules(_ rules: [NEOnDemandRule], _ s: TunnelSetup) async throws {
        var s = s
        s.onDemand = rules
        do { try await save(s) } catch { if ruled || !rules.isEmpty { throw TunnelFailed(why: .rules, kept: true) } }
    }

    /// What `up` is doing isn't wanted any more: a start that is under way ends now, one that hasn't begun doesn't begin, and `up`
    /// throws `cancelled`. A tunnel that is up already stays for `down`: it may have rules, which have to go first.
    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        if starting { system.stop() }
    }

    /// Everything as it was before `up`, the block and the rules too. Needs no network and no server. Throws only when the
    /// tunnel is still there (`kept`).
    func down() async throws {
        // (what can't be read now is taken as it was)
        let read = try? await loaded()
        if let s = read ?? setup {
            setup = s
            // (else the system would connect again at once)
            if !s.onDemand.isEmpty {
                var off = s
                off.onDemand = []
                do { try await save(off) } catch { throw TunnelFailed(why: .other, kept: isUp) }
            }
        }
        try await end()
    }

    /// `down`, and the system's copy of the profile is gone. Its place in the VPN settings stays. Throws `profileStays` when it isn't.
    func forgetProfile() async throws {
        try await down()
        setup = try await loaded()
        var other = false
        if system.partKeeps {
            guard var s = setup else { return }
            // (after an update, or when it was switched off, the system doesn't start it: this asks it to)
            if await !partInstalled() { try? await installPart() }
            // (only the VPN that is switched on can be started: another app's may be, and is the one again afterwards)
            other = !s.enabled
            if s.block || other { s.block = false; s.enabled = true; try await save(s) }
        }
        let gone = await system.forgetProfile(setup?.id ?? "")
        // (Mac: it was started once more to forget it)
        var stuck: Error?
        do { try await end() } catch { stuck = error }
        if other, var s = setup { s.enabled = false; try? await save(s) }
        if let stuck { throw stuck }
        if !gone { throw TunnelFailed(why: .profileStays) }
    }

    /// `forgetProfile`, and nothing else of it is left on this device either. When the profile is still there, so is its place in
    /// the settings: only that says what it's kept under.
    func forget() async throws {
        try await forgetProfile()
        guard setup != nil else { return }
        do { try await system.remove() } catch { throw TunnelFailed(why: Self.why(error)) }
        setup = nil
    }

    /// nil when no tunnel is up. One that doesn't say how it is has zeros.
    func stats() async -> TunnelStats? {
        guard isUp else { return nil }
        guard let d = await system.send(TunnelMessage.stats.data) else { return isUp ? TunnelStats() : nil }
        return (try? JSONDecoder().decode(TunnelStats.self, from: d)) ?? TunnelStats()
    }

    // MARK: -

    private func partInstalled() async -> Bool {
        await answer(within: patience) { done in Task { done(await self.system.partInstalled()) } } ?? false
    }

    private func installPart() async throws {
        let said: Result<Void, Error>? = await answer(within: patience) { done in
            Task { do { try await self.system.installPart(); done(.success(())) } catch { done(.failure(error)) } }
        }
        guard let said else { throw TunnelFailed(why: .other) }
        try said.get()
    }

    private func loaded() async throws -> TunnelSetup? {
        do { return try await system.load() } catch { throw TunnelFailed(why: Self.why(error), kept: isUp) }
    }

    private func save(_ s: TunnelSetup) async throws {
        do { try await system.save(s) } catch { throw TunnelFailed(why: Self.why(error), kept: isUp) }
        setup = s
    }

    private func handOver(_ profile: String, _ s: TunnelSetup) throws -> [String: NSObject] {
        do { return try system.handOver(profile, id: s.id) } catch { throw TunnelFailed(why: .other, kept: isUp) }
    }

    /// Waits until the extension says it's up, or why not.
    private func started() async throws {
        var waited: TimeInterval = 0, moved = false
        while waited < Self.startTime {
            if cancelled { throw TunnelFailed(why: .cancelled) }
            switch status {
            case .connected: return
            // (for a moment after the start it's still what it was)
            case .disconnected, .invalid: if moved || waited >= Self.moveTime { throw TunnelFailed(why: Self.why(await system.lastError())) }
            default: moved = true
            }
            await pause(Self.look); waited += Self.look
        }
        try? await end()
        throw TunnelFailed(why: .other)
    }

    private func end() async throws {
        var waited: TimeInterval = 0
        has = nil
        if status != .disconnected, status != .invalid { system.stop() }
        while status != .disconnected, status != .invalid {
            guard waited < Self.endTime else { throw TunnelFailed(why: .other, kept: true) }
            await pause(Self.look); waited += Self.look
        }
    }

    private static let look: TimeInterval = 0.2, moveTime: TimeInterval = 5, endTime: TimeInterval = 15
    /// (Looking a name up may take the system half a minute.)
    private static let startTime: TimeInterval = 60

    nonisolated static func why(_ e: Error?) -> TunnelFailed.Why {
        if let e = e as? TunnelFailed { return e.why }
        switch TunnelFault(e) {
        case .noName: return .noName
        case .profile: return .profile(.other)
        case .noProfile, .settings, .engine, .forgotten: return .other
        case nil: break
        }
        guard let e = e as NSError?, e.domain == NEVPNErrorDomain else { return .other }
        // (what the system says to an app whose person tapped Don't Allow)
        return e.code == NEVPNError.Code.configurationReadWriteFailed.rawValue ? .notAllowed : .other
    }
}
