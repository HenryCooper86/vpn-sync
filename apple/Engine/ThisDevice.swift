// This Mac or iPhone as a device of the person's own servers: which device it is on each, and connecting as it. What
// ThisDevice and LinkModel are in the Android, Windows and Linux apps (multiplatform/…/link/). One per app, made by the app
// and not by a window, and it has no store of its own (that one can be swapped for the sample's): who needs a server hands
// it in. Only in builds with VPNSYNC_TUNNEL. Nothing here has run on a real system: it needs a signed app.
//
// What Apple differs in: the system holds the connection, its block and the rules for connecting by itself, also while the
// app is closed. So the app follows what the system says (`look`), connecting at the start and away from trusted Wi-Fi are
// rules handed to it with the profile (LinkRule), and Disconnect takes those rules away until the next Connect.
import Foundation
import NetworkExtension

/// What connecting needs of the system: TunnelEngine. The tests have a made-up one.
@MainActor
protocol LinkTunnel: AnyObject {
    var changed: () -> Void { get set }
    var status: NEVPNStatus { get }
    var isUp: Bool { get }
    var blocked: Bool { get }
    /// Whether the system has rules of ours.
    var ruled: Bool { get }
    /// Whether `up` with these would change nothing but the rules.
    func runs(_ profile: String, block: Bool) -> Bool
    func allowed() async -> Bool
    func ask() async throws
    /// `handed` is called as soon as the system has this profile in place of the one before.
    func up(_ profile: String, options: TunnelOptions, handed: () -> Void) async throws
    /// Ends an `up` that is on its way, which then throws `cancelled`.
    func cancel()
    func down() async throws
    /// `down`, and the system's copy of the profile goes.
    func forgetProfile() async throws
    /// That, and its place in the system's settings.
    func forget() async throws
    func stats() async -> TunnelStats?
}
extension TunnelEngine: LinkTunnel {}

protocol LinkPrefs {
    func string(forKey: String) -> String?
    func bool(forKey: String) -> Bool
    func stringArray(forKey: String) -> [String]?
    func set(_ value: Any?, forKey: String)
}
extension UserDefaults: LinkPrefs {}

protocol LinkSecrets {
    func get(_ account: String) -> String?
    func set(_ profile: String, for account: String) throws
    func remove(_ account: String)
}

/// What the model asks about the person's servers.
struct LinkServers {
    var exists: @MainActor (String) -> Bool
    /// The addresses and names a server is known by.
    var hosts: @MainActor (String) -> [String]
    /// A device's WireGuard profile, fresh from the server; nil: it has none. What it throws is shown.
    var profile: @MainActor (_ server: String, _ device: String) async throws -> String?
}

/// A profile on this device, without its key.
struct LinkEntry: Equatable, Hashable, Identifiable {
    let server: String, device: String
    var id: String { "\(server)/\(device)" }
    init(_ server: String, _ device: String) { self.server = server; self.device = device }
    /// (a device's name has no "/"; a server's could)
    init?(id: String) {
        guard let i = id.lastIndex(of: "/") else { return nil }
        self.init(String(id[..<i]), String(id[id.index(after: i)...]))
    }
}

/// Why it's off though it was wanted, or what else to say once.
enum LinkNote: Equatable {
    case notAllowed, noName, failed, takenOver, notReadable, cantUse, disguised, cantBlock
    case approval, notInApplications, restart, missing
    /// Disconnect didn't happen.
    case stillUp
    /// It didn't come up, and a rule keeps trying.
    case awayWaiting, waiting
    /// It's up, but what was chosen about connecting by itself couldn't be saved.
    case rulesNotSaved

    init(_ f: TunnelFailed) {
        switch f.why {
        case .notAllowed: self = .notAllowed
        case .noName: self = .noName
        case .profile(.disguised): self = .disguised
        case .profile(.cantBlock): self = .cantBlock
        case .profile: self = .cantUse
        case .approval: self = .approval
        case .notInApplications: self = .notInApplications
        case .restart: self = .restart
        case .missing: self = .missing
        case .rules: self = .rulesNotSaved
        case .cancelled, .profileStays, .other: self = .failed
        }
    }
}

/// What became of a change to a device on its server.
enum KeysChange { case done, notDone, unsure }

/// What a profile couldn't be set up with, as it's to be shown.
struct LinkProblem: LocalizedError, Equatable {
    let text: String
    var errorDescription: String? { text }
}

@MainActor
final class ThisDevice: ObservableObject {
    @Published private(set) var profiles: [LinkEntry] = []
    @Published private(set) var chosen: LinkEntry?
    @Published private(set) var state = TunnelState.off
    @Published private(set) var note: LinkNote?
    @Published private(set) var stats: TunnelStats?
    /// Since when it's connected.
    @Published private(set) var since: Date?
    /// Whether the block holds now.
    @Published private(set) var blocks = false
    /// The server whose profile is being fetched, or nil.
    @Published private(set) var fetching: String?
    /// What went wrong with a profile, as it's to be shown; nil when nothing did.
    @Published private(set) var problem: String?
    /// nil: nothing. Else there is a connection of ours that no profile here goes with, and whether it blocks.
    @Published private(set) var leftOver: Bool?
    @Published private(set) var atStart = false
    @Published private(set) var away = false
    /// A phone's "Mobile data only": every Wi-Fi is left alone.
    @Published private(set) var mobileOnly = false
    @Published private(set) var trusted: [String] = []
    @Published private(set) var block = false

    /// An iPhone (or iPad), not a Mac.
    let phone: Bool
    /// Told when the connection goes up or down: a connection to a server from before that is dead.
    var turned: () -> Void = {}

    private let tunnel: LinkTunnel
    private let prefs: LinkPrefs
    private let secrets: LinkSecrets
    private let now: () -> Date

    /// What is to be up; `state` says how far that is.
    private(set) var wanted: LinkEntry?
    /// Whose profile the system has.
    private var running: LinkEntry?
    /// Whose is being brought up right now. A new name of its server changes it on the way.
    private var bringing: LinkEntry?
    /// The system has rules of ours: it may connect by itself.
    private(set) var armed = false
    private var began = Date.distantPast
    /// Where the running profile goes.
    private var host: String?
    /// How many changes to the server run with the tunnel down now.
    private var holds = 0
    private var disconnects = 0
    private var tail: Task<Void, Never>?
    private var pending = 0
    private var up = false

    init(tunnel: LinkTunnel, prefs: LinkPrefs, secrets: LinkSecrets, phone: Bool, now: @escaping () -> Date = Date.init) {
        self.tunnel = tunnel; self.prefs = prefs; self.secrets = secrets; self.phone = phone; self.now = now
        profiles = (prefs.stringArray(forKey: Key.profiles) ?? []).compactMap(LinkEntry.init(id:))
        chosen = profiles.first { $0.id == prefs.string(forKey: Key.chosen) } ?? profiles.first
        running = prefs.string(forKey: Key.running).flatMap(LinkEntry.init(id:))
        atStart = prefs.bool(forKey: Key.atStart)
        away = prefs.bool(forKey: Key.away)
        mobileOnly = prefs.bool(forKey: Key.mobileOnly)
        trusted = prefs.stringArray(forKey: Key.trusted) ?? []
        block = prefs.bool(forKey: Key.block)
        armed = prefs.bool(forKey: Key.armed)
        tunnel.changed = { [weak self] in Task { [weak self] in await self?.look() } }
    }

    var on: Bool { state != .off }
    /// Nothing is on its way up or down.
    var atRest: Bool { pending == 0 && holds == 0 }
    /// The choices, as rules.
    var rules: [LinkRule] { LinkRule.rules(LinkRule.mode(atStart: atStart, away: away, mobileOnly: mobileOnly, phone: phone), wifi: trusted, phone: phone) }
    /// Which device this one is on `server`, or nil when it isn't set up there.
    func entry(_ server: String) -> LinkEntry? { profiles.first { $0.server == server } }
    /// For how many seconds it has been connected, or nil when it isn't.
    func connectedFor() -> Int? { since.map { max(0, Int(now().timeIntervalSince($0))) } }

    /// (one for each server, whatever the device is called there)
    private func account(_ server: String) -> String { "this." + server }

    // MARK: what the system says

    /// Once, when the app starts: a connection that is there already (made by a rule, or left from before) is shown.
    func start() async {
        serial { [weak self] in
            guard let self else { return }
            let known = await self.tunnel.allowed()
            self.blocks = self.tunnel.blocked
            if self.tunnel.isUp { self.adopt() } else if let e = self.running, !self.profiles.contains(e) { await self.clear() }
            guard known else { return }
            self.setArmed(self.tunnel.ruled)
            // (they are off while it's brought up, and come last: the app was ended in between)
            guard !self.rules.isEmpty, !self.armed else { return }
            if self.on { self.begin() } else if !self.tunnel.isUp, self.prefs.bool(forKey: Key.halfway), let e = self.chosen { self.want(e) }
        }
        await settled()
        await look()
    }

    /// For as long as the app runs.
    func run() async {
        await start()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await look()
        }
    }

    /// Every second while the app is open, and when the system says that something changed.
    func look() async {
        guard atRest else { return }
        guard tunnel.isUp else {
            if on { wentDown() }
            leftOver = nil; blocks = false
            return
        }
        if state == .off { adopt() }
        guard on else { return }
        let s = await tunnel.stats()
        guard atRest, on, tunnel.isUp else { return }
        stats = s
        state = TunnelState.now(tunnel.status, stats: s, began: began, was: state, at: now())
        since = state == .connected ? since ?? now() : nil
        blocks = tunnel.blocked
    }

    /// The system has a connection up that was not put up just now.
    private func adopt() {
        blocks = tunnel.blocked
        guard let e = running, profiles.contains(e) else { leftOver = tunnel.blocked; return }
        keep(e, nil)
    }

    /// `e` is what is there: shown as connecting until the server is seen to answer. An answer from a while ago counts.
    private func keep(_ e: LinkEntry, _ why: LinkNote?) {
        wanted = e; choice(e)
        prefs.set(true, forKey: Key.on)
        state = .connecting; since = nil; stats = nil; note = why; leftOver = nil
        began = now().addingTimeInterval(-TunnelState.stale)
        if host == nil, let conf = secrets.get(account(e.server)) { host = (try? TunnelProfile(conf))?.host }
        went(true)
    }

    /// It went by itself: a rule's doing when there are rules, else another VPN app, or the system.
    private func wentDown() {
        wanted = nil; state = .off; stats = nil; since = nil; blocks = false
        went(false)
        if armed, !rules.isEmpty { return }
        note = .takenOver
        prefs.set(false, forKey: Key.on)
    }

    private func went(_ isUp: Bool) { if up != isUp { up = isUp; turned() } }

    // MARK: connecting

    func press() { if on { disconnect() } else { connect() } }

    func connect() {
        guard let p = chosen else { return }
        quiet()
        want(p)
    }

    func disconnect() {
        quiet()
        disconnects += 1
        want(nil)
    }

    private func quiet() { note = nil; problem = nil }

    /// Connect through another server: at once when connected, or when a rule may connect.
    func choose(_ e: LinkEntry) {
        guard profiles.contains(e) else { return }
        choice(e)
        if (on && wanted != e) || (armed && !on && running != e) { quiet(); want(e) }
    }

    private func choice(_ e: LinkEntry?) { chosen = e; prefs.set(e?.id, forKey: Key.chosen) }

    private func want(_ p: LinkEntry?) {
        wanted = p
        prefs.set(p != nil, forKey: Key.on)
        // (a start can take a minute, and may block meanwhile)
        if p == nil { blocks = false; prefs.set(false, forKey: Key.halfway); tunnel.cancel() }
        begin()
    }

    /// Queues bringing the tunnel to what is wanted.
    private func begin() {
        if wanted == nil { state = .off; since = nil; stats = nil }
        else if wanted != running || !tunnel.isUp || holds > 0 { state = .connecting; since = nil; stats = nil }
        leftOver = nil
        serial { [weak self] in await self?.bring() }
    }

    /// One thing at a time: the engine takes one call at a time.
    private func serial(_ what: @escaping @MainActor () async -> Void) {
        let before = tail
        pending += 1
        tail = Task { @MainActor [weak self] in
            await before?.value
            await what()
            self?.pending -= 1
        }
    }

    /// Waits until the tunnel is as it was wanted.
    func settled() async {
        while let t = tail {
            await t.value
            if t == tail { return }
        }
    }

    private var due: Bool { wanted == bringing && holds == 0 }

    private func bring() async {
        guard let p = wanted, holds == 0 else { return await takeDown() }
        bringing = p
        defer { bringing = nil }
        guard let conf = secrets.get(account(p.server)) else { return await gaveUp(.notReadable, kept: tunnel.isUp) }
        do {
            // (the system's questions, the first time)
            if !(await tunnel.allowed()) { try await tunnel.ask() }
        } catch { return await gaveUp(LinkNote(error as? TunnelFailed ?? TunnelFailed(why: .other)), kept: tunnel.isUp) }
        guard due else { return }
        let rules = rules
        let options = TunnelOptions(block: block, onDemand: rules.map(\.system))
        // (only the rules change: what is connected stays as it is shown)
        if !tunnel.runs(conf, block: block) { state = .connecting; since = nil; stats = nil; began = now() }
        // (for the next start of the app, should this one be ended in the middle. Whose it is is written down as soon as the
        // system has it: the tunnel comes up without the app too)
        prefs.set(!rules.isEmpty, forKey: Key.halfway)
        defer { prefs.set(false, forKey: Key.halfway) }
        var handed = false
        do { try await tunnel.up(conf, options: options) { handed = true; holding(bringing) } }
        catch {
            let f = error as? TunnelFailed ?? TunnelFailed(why: .other)
            guard f.why == .rules else {
                // (what is wanted now is next in line, also when it's this one again)
                if f.why == .cancelled { return }
                return await gaveUp(LinkNote(f), kept: f.kept, waits: handed && tunnel.ruled)
            }
            if due { note = .rulesNotSaved }
        }
        setArmed(tunnel.ruled)
        host = (try? TunnelProfile(conf))?.host
        blocks = tunnel.blocked
        went(true)
    }

    private func holding(_ e: LinkEntry?) { running = e; prefs.set(e?.id, forKey: Key.running) }
    private func setArmed(_ yes: Bool) { armed = yes; prefs.set(yes, forKey: Key.armed) }

    /// Down, the rules too: because it isn't wanted, or for a moment while a server is changed.
    private func takeDown() async {
        do { try await tunnel.down() }
        catch {
            // (what is still there is still shown)
            if tunnel.isUp, wanted == nil, holds == 0 {
                if let e = running, profiles.contains(e) { keep(e, .stillUp) } else { note = .stillUp; leftOver = tunnel.blocked }
                setArmed(tunnel.ruled)
                return
            }
            // (nothing is up, but the rules couldn't be taken off: it may still connect by itself)
            if tunnel.ruled, wanted == nil, holds == 0 { note = .stillUp }
        }
        setArmed(tunnel.ruled)
        blocks = tunnel.blocked
        if !tunnel.isUp { went(false) }
    }

    /// Off, and why; not when something else is wanted by now.
    private func gaveUp(_ why: LinkNote, kept: Bool, waits: Bool = false) async {
        guard due, let p = bringing else { return }
        // what was up stays, and so does a block that holds, until Disconnect
        if tunnel.isUp, kept || tunnel.blocked {
            keep(running.flatMap { profiles.contains($0) ? $0 : nil } ?? p, why)
            return
        }
        // (the system has the rules and goes on trying: on another network, or when there is one)
        if waits {
            setArmed(true)
            wanted = nil; state = .off; since = nil; stats = nil; note = away ? .awayWaiting : .waiting; blocks = false
            went(false)
            return
        }
        try? await tunnel.down()
        setArmed(tunnel.ruled)
        guard due else { return }
        wanted = nil; prefs.set(false, forKey: Key.on)
        state = .off; since = nil; stats = nil; note = armed ? .stillUp : why; blocks = tunnel.blocked
        went(false)
    }

    // MARK: choices

    func setAtStart(_ yes: Bool) { atStart = yes; prefs.set(yes, forKey: Key.atStart); choicesChanged() }
    func setAway(_ yes: Bool) { away = yes; prefs.set(yes, forKey: Key.away); choicesChanged(connect: yes) }
    func setMobileOnly(_ yes: Bool) { mobileOnly = yes; prefs.set(yes, forKey: Key.mobileOnly); choicesChanged() }
    func setBlock(_ yes: Bool) { block = yes; prefs.set(yes, forKey: Key.block); choicesChanged() }
    func trust(_ name: String) {
        let n = AutoConnect.clean(name)
        guard !n.isEmpty, AutoConnect.problem(n, in: trusted) == nil else { return }
        keepTrusted(trusted + [n])
    }
    func distrust(_ name: String) { keepTrusted(trusted.filter { $0 != name }) }
    private func keepTrusted(_ names: [String]) {
        trusted = names.sorted(); prefs.set(trusted, forKey: Key.trusted)
        if away { choicesChanged() }
    }

    /// What is up is put up again with the choices as they are; rules the system has while nothing is up are renewed or
    /// taken away. With `connect` (away from trusted Wi-Fi switched on) it connects, which hands the rules over.
    private func choicesChanged(connect: Bool = false) {
        if on, wanted != nil {
            if holds == 0 { quiet(); begin() }
        } else if armed, let e = running ?? chosen {
            quiet(); want(rules.isEmpty ? nil : e)
        } else if connect {
            self.connect()
        }
    }

    // MARK: its profile

    /// This device is `device` on `server` from now on: its profile is fetched and kept. Throws what to show; then nothing changed.
    func setUp(_ servers: LinkServers, server: String, device: String) async throws {
        problem = nil
        try await take(servers, LinkEntry(server, device), again: false)
    }

    /// Get Its Profile Again: when it's to be connected through `server`, disconnected first (a tunnel that doesn't answer
    /// lets nothing else out), then fetched, then connected again. False when it couldn't be, and `problem` says why.
    @discardableResult
    func getAgain(_ servers: LinkServers, server: String) async -> Bool {
        guard let e = entry(server) else { return false }
        problem = nil; note = nil
        return await direct(wanted == e) {
            do { try await self.take(servers, e, again: true); return true }
            catch { self.problem = error.localizedDescription; return false }
        }
    }

    private func take(_ servers: LinkServers, _ e: LinkEntry, again: Bool) async throws {
        func gone() -> Bool { !servers.exists(e.server) || again && entry(e.server) != e }
        let conf = try await fetch(servers, e)
        if gone() { return }
        do { try secrets.set(conf, for: account(e.server)) }
        catch { throw LinkProblem(text: String(localized: "Couldn't save the profile: \(error.localizedDescription)")) }
        took(e)
    }

    private func fetch(_ servers: LinkServers, _ e: LinkEntry) async throws -> String {
        fetching = e.server
        defer { fetching = nil }
        guard let conf = try await servers.profile(e.server, e.device) else {
            throw LinkProblem(text: String(localized: "\(e.device) has no WireGuard profile, which is what VPN Sync connects with."))
        }
        do { _ = try TunnelProfile(conf) }
        catch {
            if (error as? TunnelProfile.Refused)?.why == .disguised { throw LinkProblem(text: String(localized: "This profile has the stronger disguise, which VPN Sync can't connect with yet.")) }
            throw LinkProblem(text: String(localized: "\(e.device)'s profile on \(e.server) can't be used here."))
        }
        return conf
    }

    /// `e`'s profile is kept now, in place of one that was there: it's in the list, and what is up gets it.
    private func took(_ e: LinkEntry) {
        let i = profiles.firstIndex { $0.server == e.server }
        let old = i.map { profiles[$0] }
        if let i { profiles[i] = e } else { profiles.append(e) }
        write()
        note = nil
        if chosen == nil || chosen == old || !on { choice(e) }
        // (its new keys)
        if (on && wanted?.server == e.server) || (armed && !on && running?.server == e.server) { want(e) }
    }

    private func write() { prefs.set(profiles.map(\.id), forKey: Key.profiles) }

    // MARK: forgetting

    /// This device doesn't use `server`'s VPN any more: disconnected if it does now, and its profile is gone from here. A
    /// block that holds stays until Disconnect. The device stays on the server.
    func forget(_ server: String) {
        guard let e = entry(server) else { return }
        problem = nil; note = nil
        if tunnel.blocked, running == e {
            wanted = nil; state = .off; since = nil; stats = nil; leftOver = true
            prefs.set(false, forKey: Key.on); prefs.set(false, forKey: Key.halfway)
        } else if wanted == e || (armed && running == e) {
            want(nil)
        }
        profiles.removeAll { $0 == e }
        write()
        secrets.remove(account(server))
        if chosen == e { choice(profiles.first) }
        // (with the last profile there's nothing left to connect with: what went with it goes off)
        if profiles.isEmpty { clearChoices() }
        serial { [weak self] in await self?.clear() }
    }

    /// The system's copy of a profile that isn't here any more goes, and with the last profile its place in the system's
    /// settings too. Not while it's up: a block that holds. One that can't be removed is tried again when the app starts.
    /// - unknown: also when it isn't known whose it is.
    private func clear(unknown: Bool = false) async {
        guard !tunnel.isUp else { return }
        let gone = running.map { !profiles.contains($0) } ?? unknown
        guard gone || profiles.isEmpty else { return }
        do {
            if profiles.isEmpty { try await tunnel.forget() } else { try await tunnel.forgetProfile() }
            holding(nil)
        } catch {
            problem = running == nil ? String(localized: "Nothing was removed.")
                : String(localized: "The profile the system keeps couldn't be removed. VPN Sync tries again the next time you open it.")
        }
        setArmed(tunnel.ruled)
    }

    private func clearChoices() {
        atStart = false; away = false; mobileOnly = false; block = false
        for k in [Key.atStart, Key.away, Key.mobileOnly, Key.block] { prefs.set(false, forKey: k) }
    }

    /// Stop Using the VPN on This …: everything the system has of it goes first, then every profile. Nothing is removed
    /// when the system's part couldn't be.
    func stopUsing() {
        quiet()
        disconnects += 1
        prefs.set(false, forKey: Key.halfway)
        serial { [weak self] in
            guard let self else { return }
            do { try await self.tunnel.forget() }
            catch {
                let none = String(localized: "Nothing was removed.")
                self.problem = self.phone || (error as? TunnelFailed)?.why != .profileStays ? none
                    : sentences(none, String(localized: "Check that VPN Sync is allowed in System Settings, then try again."))
                // (it was disconnected for that)
                if !self.tunnel.isUp { self.isOff() }
                return
            }
            for e in self.profiles { self.secrets.remove(self.account(e.server)) }
            self.profiles = []; self.write(); self.choice(nil)
            self.clearChoices()
            self.holding(nil); self.leftOver = nil
            self.isOff()
        }
    }

    private func isOff() {
        wanted = nil; prefs.set(false, forKey: Key.on)
        state = .off; since = nil; stats = nil; blocks = false
        setArmed(tunnel.ruled)
        went(false)
    }

    func disconnectLeftOver() {
        problem = nil
        serial { [weak self] in
            guard let self else { return }
            do { try await self.tunnel.down() } catch { self.problem = Self.stillUpText; return }
            self.leftOver = nil; self.note = nil
            self.isOff()
            await self.clear(unknown: true)
        }
    }

    /// A server has another name now (an import, or renamed here): the same server, so its profile goes along, also while it's
    /// brought up.
    func renamed(_ old: String, _ new: String) {
        guard let e = entry(old) else { return }
        if entry(new) == nil, let conf = secrets.get(account(old)) {
            let n = LinkEntry(new, e.device)
            do { try secrets.set(conf, for: account(new)) } catch { return }
            secrets.remove(account(old))
            profiles = profiles.map { $0 == e ? n : $0 }
            write()
            if running == e { holding(n) }
            if wanted == e { wanted = n }
            if bringing == e { bringing = n }
            if chosen == e { choice(n) }
        } else {
            forget(old)
        }
    }

    // MARK: changes on the server that cut this device off

    /// Whether the change `around` makes for these has to do with a block that holds: what the person is told before it.
    private func inTheWay(_ servers: LinkServers, _ server: String, _ devices: [String]) -> Bool {
        guard tunnel.blocked, let w = wanted, devices.contains(w.device) else { return false }
        return w.server == server || goesInThrough(servers, server)
    }

    /// Before Get Its Profile Again, or new keys: it's lifted for a moment. nil when none is in the way.
    func blockLifts(_ servers: LinkServers, server: String, devices: [String]? = nil) -> String? {
        inTheWay(servers, server, devices ?? [entry(server)?.device].compactMap { $0 })
            ? String(localized: "“Block the internet without the VPN” is lifted for a moment while the new profile is fetched, and is put back afterwards.") : nil
    }

    /// Before the device or the server is removed: the block stays. nil when none is in the way.
    func blockStays(_ servers: LinkServers, server: String, devices: [String]? = nil) -> String? {
        guard inTheWay(servers, server, devices ?? [entry(server)?.device].compactMap { $0 }) else { return nil }
        return phone ? String(localized: "“Block the internet without the VPN” stays on: this iPhone will have no internet until you disconnect.")
            : String(localized: "“Block the internet without the VPN” stays on: this computer will have no internet until you disconnect.")
    }

    /// Whether the connection goes in through `server` (two servers in a row: one server's profile, the other's address).
    private func goesInThrough(_ servers: LinkServers, _ server: String) -> Bool {
        guard let host else { return false }
        return servers.hosts(server).contains { $0.caseInsensitiveCompare(host) == .orderedSame }
    }

    /// Runs `change`, which gives `devices` new keys on `server` or `removes` them. If this device is one of them and
    /// connected through that server, the command would cut off its own way there: so it's disconnected first, then the
    /// change is made, then the new profile is fetched and it's connected again; or the profile is forgotten. When it isn't
    /// connected, only the profile is seen to.
    func around(_ servers: LinkServers, server: String, devices: [String], removes: Bool, change: () async -> KeysChange) async {
        let mine = entry(server).flatMap { devices.contains($0.device) ? $0 : nil }
        // (with two servers in a row the profile is one server's and goes in through the other)
        let cut = wanted.map { devices.contains($0.device) && ($0.server == server || goesInThrough(servers, server)) } ?? false
        // (a block stays when this device is removed: the change goes through the tunnel then, which it may cut itself)
        let held = tunnel.blocked
        await direct(cut && !(held && removes)) {
            let r = await change()
            guard let mine, self.entry(server) == mine, r != .notDone else { return }
            if r == .done, removes { self.forget(server); return }
            do { try await self.take(servers, mine, again: true) }
            catch {
                // the one it has is good for nothing now; not known for sure, it's tried
                if r == .done {
                    // (with a block the old one is put up again, so that the block is)
                    if self.wanted == mine, !held { self.disconnect() }
                    self.problem = sentences(String(localized: "The keys were replaced, but the new profile didn't get here."), error.localizedDescription)
                }
            }
        }
    }

    /// Runs `what` with the tunnel down when `needed`, and waits for it to be up again: what comes next goes through it.
    /// Meanwhile it stays wanted. A press of Disconnect meanwhile is how it is then.
    private func direct<T>(_ needed: Bool, _ what: () async -> T) async -> T {
        guard needed else { return await what() }
        let held = tunnel.blocked, pressed = disconnects
        holds += 1
        begin()
        await settled()
        let r = await what()
        // (what was asked for meanwhile is done while it's still held down, so it goes up once)
        await settled()
        holds -= 1
        if holds == 0, wanted != nil { begin() }
        await settled()
        if held, holds == 0, !tunnel.blocked, pressed == disconnects, wanted == nil {
            let gone = phone ? String(localized: "The block couldn't be put back: until you connect, this iPhone can use the internet outside the VPN.")
                : String(localized: "The block couldn't be put back: until you connect, this computer can use the internet outside the VPN.")
            problem = problem.map { sentences($0, gone) } ?? gone
        }
        return r
    }

    // MARK: words

    var title: String {
        switch state {
        case .connected: return String(localized: "Connected")
        case .connecting: return String(localized: "Connecting…")
        case .noAnswer: return String(localized: "No Answer")
        case .off: return String(localized: "Not connected")
        }
    }

    private static var stillUpText: String { String(localized: "It couldn't be disconnected. Turn VPN Sync off in the VPN settings.") }

    /// What else there is to say about how it is: why it's off though it was wanted, or what no answer means.
    var sentence: String? {
        if let note {
            let t = text(note)
            // (what was there stayed: said with what went wrong)
            return on && blocks ? sentences(t, phone ? String(localized: "Nothing leaves this iPhone outside the VPN until you disconnect.")
                                                  : String(localized: "Nothing leaves this computer outside the VPN until you disconnect.")) : t
        }
        if state == .noAnswer, let server = chosen?.server {
            return phone ? String(localized: "\(server) isn't answering. Until it does, or you disconnect, this phone has no internet.")
                : String(localized: "\(server) isn't answering. Until it does, or you disconnect, this computer has no internet.")
        }
        guard state == .off, armed, away else { return nil }
        return mobileOnly && phone ? String(localized: "VPN Sync connects on mobile data.") : String(localized: "VPN Sync connects away from Wi-Fi you trust.")
    }

    private func text(_ n: LinkNote) -> String {
        switch n {
        case .notAllowed: return String(localized: "VPN Sync wasn't allowed to connect. Press Connect and allow it.")
        case .noName: return phone ? String(localized: "The server's name wasn't found. Is this phone online?") : String(localized: "The server's name wasn't found. Is this computer online?")
        case .takenOver: return phone ? String(localized: "Another VPN app took over, it was turned off in Settings, or iOS ended the connection.") : String(localized: "Another VPN app took over, it was turned off in System Settings, or the Mac ended the connection.")
        case .notReadable: return String(localized: "This profile can't be read any more. Get its profile again.")
        case .cantUse: return phone ? String(localized: "This iPhone can't use this profile. Get its profile again.") : String(localized: "This computer can't use this profile. Get its profile again.")
        case .disguised: return String(localized: "This profile has the stronger disguise, which VPN Sync can't connect with yet.")
        case .cantBlock: return String(localized: "This profile doesn't send everything through the VPN, so nothing outside it can be blocked. Switch the block off.")
        case .failed: return String(localized: "The connection couldn't be started. Try again.")
        case .approval: return String(localized: "macOS asks you to allow the part that connects. Allow VPN Sync in System Settings, then press Connect again.")
        case .notInApplications: return String(localized: "Move VPN Sync to the Applications folder, open it from there, then press Connect.")
        case .restart: return String(localized: "Restart this Mac, then press Connect.")
        case .missing: return String(localized: "This copy of VPN Sync has no part that connects.")
        case .stillUp: return Self.stillUpText
        case .rulesNotSaved: return String(localized: "It's connected, but what you chose about connecting by itself couldn't be saved. Disconnect, then connect again.")
        case .waiting: return String(localized: "It didn't connect just now. The system keeps trying.")
        case .awayWaiting: return String(localized: "It didn't connect just now. On a Wi-Fi you trust it stays off; elsewhere the system keeps trying.")
        }
    }

    /// What the block says in the sheet: what Apple still lets past it.
    var blockSays: String {
        phone ? String(localized: "While you're connected, nothing leaves this iPhone outside the VPN, except what Apple still lets past: getting an address from the network, public Wi-Fi sign-in pages, Apple's push notifications, your carrier's calls and messages, and an Apple Watch. Printers and other devices at home can't be reached.")
            : String(localized: "While you're connected, nothing leaves this Mac outside the VPN, except what Apple still lets past: getting an address from the network, public Wi-Fi sign-in pages, Apple's push notifications and your other Apple devices paired with this Mac. Printers and other devices at home can't be reached.")
    }

    private enum Key {
        static let profiles = "this.profiles", chosen = "this.chosen", running = "this.running", on = "this.on", armed = "this.armed"
        /// It's being brought up, and the rules come after that.
        static let halfway = "this.halfway"
        static let atStart = "this.atStart", away = "this.away", trusted = "this.away.names", mobileOnly = "this.away.mobile", block = "this.block"
    }
}

/// "1:05", "2:03:09".
func lasted(_ seconds: Int) -> String {
    seconds < 3600 ? String(format: "%d:%02d", seconds / 60, seconds % 60) : String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
}
