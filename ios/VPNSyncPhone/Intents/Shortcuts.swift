// Shortcuts and Siri: who's online, pause and resume a device, open a server. They work while the app
// isn't running: each opens its own SSH connection and closes it. With the app lock on they ask for
// Face ID or the passcode first, like opening the app.
import AppIntents
import LocalAuthentication
import SwiftUI
import os

// MARK: - Servers and devices as parameters

struct ServerEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Server"
    static let defaultQuery = ServerQuery()
    let id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }
}

struct ServerQuery: EntityStringQuery {
    func entities(for ids: [String]) async throws -> [ServerEntity] { await all().filter { ids.contains($0.id) } }
    func entities(matching s: String) async throws -> [ServerEntity] { await all().filter { $0.id.localizedCaseInsensitiveContains(s) } }
    func suggestedEntities() async throws -> [ServerEntity] { await all() }
    func defaultResult() async -> ServerEntity? { let a = await all(); return a.count == 1 ? a[0] : nil }
    private func all() async -> [ServerEntity] { await ShortcutRunner.serverNames().map { ServerEntity(id: $0) } }
}

struct DeviceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Device"
    static let defaultQuery = DeviceQuery()
    let server: String
    let name: String
    let label: String?
    /// A server's name may hold anything, a device's has no slash.
    var id: String { name + "/" + server }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(label ?? name)", subtitle: label == nil ? nil : "\(name)")
    }
}

struct DeviceQuery: EntityStringQuery {
    @IntentParameterDependency<PauseDeviceIntent>(\.$server) var pausing
    @IntentParameterDependency<ResumeDeviceIntent>(\.$server) var resuming

    func entities(for ids: [String]) async throws -> [DeviceEntity] {
        await ShortcutRunner.devices(nil).filter { ids.contains($0.id) }
    }
    func entities(matching s: String) async throws -> [DeviceEntity] {
        try await suggestedEntities().filter { $0.name.localizedCaseInsensitiveContains(s) || $0.label?.localizedCaseInsensitiveContains(s) == true }
    }
    func suggestedEntities() async throws -> [DeviceEntity] {
        await ShortcutRunner.devices(pausing?.server.id ?? resuming?.server.id)
    }
}

// MARK: - What they do

struct WhosOnlineIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Who's Online"
    static let description = IntentDescription("Says which devices are connected to your VPN servers.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Server", description: "Leave it empty for every server.")
    var server: ServerEntity?

    static var parameterSummary: some ParameterSummary { Summary("Who's online on \(\.$server)") }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await ShortcutRunner.unlock(self)
        let text = try await ShortcutRunner.whosOnline(server?.id)
        return .result(value: text, dialog: "\(text)")
    }
}

struct PauseDeviceIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Pause Device"
    static let description = IntentDescription("Pauses a device's internet. It stays connected to the VPN.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Server") var server: ServerEntity
    @Parameter(title: "Device") var device: DeviceEntity

    static var parameterSummary: some ParameterSummary { Summary("Pause \(\.$device) on \(\.$server)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await ShortcutRunner.unlock(self)
        try ShortcutRunner.sameServer(device, server)
        let title = device.label ?? device.name
        let ask: IntentDialog = "Pause \(title) on \(server.id)? It stays connected, but has no internet."
        if #available(iOS 18.0, *) { try await requestConfirmation(dialog: ask) }
        else if try await !$device.requestConfirmation(for: device, dialog: ask) { throw ShortcutFailure(String(localized: "Nothing was changed.")) }
        let text = try await ShortcutRunner.setPaused(device.name, on: server.id, true, title)
        return .result(value: text, dialog: "\(text)")
    }
}

struct ResumeDeviceIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Resume Device"
    static let description = IntentDescription("Gives a paused device its internet back.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Server") var server: ServerEntity
    @Parameter(title: "Device") var device: DeviceEntity

    static var parameterSummary: some ParameterSummary { Summary("Resume \(\.$device) on \(\.$server)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await ShortcutRunner.unlock(self)
        try ShortcutRunner.sameServer(device, server)
        let text = try await ShortcutRunner.setPaused(device.name, on: server.id, false, device.label ?? device.name)
        return .result(value: text, dialog: "\(text)")
    }
}

struct OpenServerIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Server"
    static let description = IntentDescription("Opens a server's page in VPN Sync.")
    static let openAppWhenRun = true

    @Parameter(title: "Server") var server: ServerEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$server)") }

    init() {}

    /// The app's own lock covers the page until it's unlocked.
    @MainActor
    func perform() async throws -> some IntentResult {
        guard ShortcutRunner.serverNames().contains(server.id) else { throw ShortcutFailure(StoreError.unknownServer(server.id)) }
        Router.shared.server = server.id
        return .result()
    }
}

struct BestServerIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Best VPN Server"
    static let description = IntentDescription("Probes all of your VPN servers from this network and picks the fastest reachable one.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await ShortcutRunner.unlock(self)
        let text = try await ShortcutRunner.bestServer()
        return .result(value: text, dialog: "\(text)")
    }
}

struct CreateGuestPassIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Create Guest Pass"
    static let description = IntentDescription("Creates a temporary guest device with an automatic last day, data cap, and setup link.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Server") var server: ServerEntity
    @Parameter(title: "Days", default: 7) var days: Int
    @Parameter(title: "Data Cap (GB)", default: 10) var capGB: Int

    static var parameterSummary: some ParameterSummary { Summary("Create a \(\.$days)-day guest pass on \(\.$server)") }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await ShortcutRunner.unlock(self)
        let days = max(0, min(days, 90)), capGB = max(0, min(capGB, 500))
        let ask: IntentDialog = "\(ShortcutRunner.guestPassQuestion(on: server.id, days: days, capGB: capGB))"
        if #available(iOS 18.0, *) { try await requestConfirmation(dialog: ask) }
        else if try await !$server.requestConfirmation(for: server, dialog: ask) { throw ShortcutFailure(String(localized: "Nothing was changed.")) }
        let (value, spoken) = try await ShortcutRunner.createGuestPass(on: server.id, days: days, capGB: capGB)
        return .result(value: value, dialog: "\(spoken)")
    }
}

enum ServerPowerChoice: String, AppEnum {
    case start, stop
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Power Action"
    static let caseDisplayRepresentations: [ServerPowerChoice: DisplayRepresentation] = [
        .start: "Start",
        .stop: "Stop",
    ]
}

struct ServerPowerIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Start or Stop Server"
    static let description = IntentDescription("Starts or stops a cloud VPN server using your saved provider credentials.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Action") var action: ServerPowerChoice
    @Parameter(title: "Server") var server: ServerEntity

    static var parameterSummary: some ParameterSummary { Summary("\(\.$action) \(\.$server)") }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await ShortcutRunner.unlock(self)
        if action == .stop {
            let ask: IntentDialog = "Stop \(server.id)? Every connected device will be disconnected until you start it again."
            if #available(iOS 18.0, *) { try await requestConfirmation(dialog: ask) }
            else if try await !$server.requestConfirmation(for: server, dialog: ask) { throw ShortcutFailure(String(localized: "Nothing was changed.")) }
        }
        let text = try await ShortcutRunner.setPower(server.id, start: action == .start)
        return .result(value: text, dialog: "\(text)")
    }
}

struct VPNSyncShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WhosOnlineIntent(), phrases: [
            "Who's online in \(.applicationName)",
            "Who's online on \(\.$server) in \(.applicationName)",
        ], shortTitle: "Who's Online", systemImageName: "person.2.wave.2")
        AppShortcut(intent: BestServerIntent(), phrases: [
            "Which server is fastest in \(.applicationName)",
            "Best server in \(.applicationName)",
        ], shortTitle: "Best Server", systemImageName: "gauge.with.dots.needle.67percent")
        AppShortcut(intent: CreateGuestPassIntent(), phrases: [
            "Create a guest pass in \(.applicationName)",
            "Create a guest pass on \(\.$server) in \(.applicationName)",
        ], shortTitle: "Guest Pass", systemImageName: "person.badge.clock")
        AppShortcut(intent: ServerPowerIntent(), phrases: [
            "Start or stop a server in \(.applicationName)",
            "Start or stop \(\.$server) in \(.applicationName)",
        ], shortTitle: "Server Power", systemImageName: "power")
        AppShortcut(intent: PauseDeviceIntent(), phrases: [
            "Pause a device in \(.applicationName)",
            "Pause a device on \(\.$server) in \(.applicationName)",
        ], shortTitle: "Pause Device", systemImageName: "pause.circle")
        AppShortcut(intent: ResumeDeviceIntent(), phrases: [
            "Resume a device in \(.applicationName)",
            "Resume a device on \(\.$server) in \(.applicationName)",
        ], shortTitle: "Resume Device", systemImageName: "play.circle")
        AppShortcut(intent: OpenServerIntent(), phrases: [
            "Open a server in \(.applicationName)",
            "Open \(\.$server) in \(.applicationName)",
        ], shortTitle: "Open Server", systemImageName: "server.rack")
    }
}

/// The server a shortcut asked for; the home screen opens it.
@MainActor
final class Router: ObservableObject {
    static let shared = Router()
    @Published var server: String?
}

/// Plain words for Siri and Shortcuts.
struct ShortcutFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ e: Error) { message = e.localizedDescription }
    init(_ m: String) { message = m }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

// MARK: - Running them

/// Whichever of the work and the time limit is first answers the shortcut (once).
@MainActor private final class FirstOnly {
    private var taken = false
    var timer: Task<Void, Never>?
    func claim() -> Bool { defer { taken = true }; return !taken }
}

@MainActor
enum ShortcutRunner {
    /// Siri gives up after half a minute.
    static var patience: UInt64 = 24

    /// A saved shortcut keeps its device when its server is changed: a device of the same name on the
    /// other server isn't the one that was chosen.
    static func sameServer(_ device: DeviceEntity, _ server: ServerEntity) throws {
        guard device.server == server.id else {
            throw ShortcutFailure(String(localized: "\(device.name) was chosen from \(device.server), not \(server.id). Choose the device again."))
        }
    }

    static func serverNames() -> [String] {
        if let s = Store.current { return s.servers.map(\.name) }
        return UserDefaults.standard.bool(forKey: "demo") ? DemoData.servers.map(\.name) : Store.stored().map(\.name)
    }

    /// The devices the app saw last; nil: on every server.
    static func devices(_ server: String?) -> [DeviceEntity] {
        let demo = UserDefaults.standard.bool(forKey: "demo")
        return serverNames().filter { server == nil || $0 == server }.flatMap { s -> [DeviceEntity] in
            let names = demo ? DemoData.server(s)?.devices.map(\.name) ?? [] : UserDefaults.standard.stringArray(forKey: "devices.\(s)") ?? []
            let labels = labels(s)
            return names.map { DeviceEntity(server: s, name: $0, label: labels[$0]) }
        }
    }

    private static func labels(_ s: String) -> [String: String] {
        UserDefaults.standard.bool(forKey: "demo") ? UsageState.parse(DemoData.usage(s).joined(separator: "\n"))?.labels ?? [:]
            : UserDefaults.standard.dictionary(forKey: "labels.\(s)") as? [String: String] ?? [:]
    }

    /// With the app lock on: Face ID or the passcode, as for the app. Where those can't be asked for
    /// from the background, the app comes to the front and asks itself.
    static func unlock(_ intent: some ForegroundContinuableIntent) async throws {
        let d = UserDefaults.standard
        guard d.object(forKey: "lockEnabled") as? Bool ?? true, !d.bool(forKey: "demo"), !serverNames().isEmpty else { return }
        if let s = Store.current, !s.locked, UIApplication.shared.applicationState == .active { return }
        let ctx = LAContext()
        do {
            if try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Unlock your servers")) { return }
        } catch let e as LAError {
            switch e.code {
            case .passcodeNotSet: return                  // the app can't ask either
            case .notInteractive, .systemCancel, .appCancel, .invalidContext: break
            default:
                Log.app.error("a Shortcuts action was refused: the app is locked (LAError \(e.code.rawValue, privacy: .public))")
                throw ShortcutFailure(String(localized: "VPN Sync is locked"))
            }
        }
        try await intent.requestToContinueInForeground("VPN Sync is locked. Continue in the app?")
        for _ in 0..<240 {
            if let s = Store.current, !s.locked { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        Log.app.error("a Shortcuts action gave up: the app stayed locked")
        throw ShortcutFailure(String(localized: "VPN Sync is locked"))
    }

    /// Runs with connections of its own, which are closed whatever happens. When the time is up it answers
    /// at once: a connection still being made doesn't stop for that, and Siri wouldn't wait for it.
    /// `patience`: seconds, for what may take longer than Siri waits and mustn't be cut off halfway.
    private static func with<T: Sendable>(patience seconds: UInt64? = nil, _ what: @escaping @MainActor (Store) async throws -> T) async throws -> T {
        let store = Store(light: true)
        let patience = seconds ?? patience
        let first = FirstOnly()
        var workTask: Task<Void, Never>?
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
                    Task { @MainActor in
                        let work = Task { @MainActor in
                            let r: Result<T, Error>
                            do { r = .success(try await what(store)) } catch { r = .failure(error) }
                            store.end()          // also when the time ran out first: nothing more goes to the server
                            first.timer?.cancel()
                            if first.claim() { cont.resume(with: r) }
                        }
                        workTask = work
                        first.timer = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: patience * 1_000_000_000)
                            guard !Task.isCancelled, first.claim() else { return }
                            work.cancel(); store.end()        // (ended: it can't connect again either)
                            cont.resume(throwing: SSHError.timeout)
                        }
                    }
                }
            } onCancel: {
                Task { @MainActor in
                    first.timer?.cancel()
                    workTask?.cancel()
                    store.end()
                }
            }
        } catch {
            Log.app.error("a Shortcuts action failed: \(Log.kind(error), privacy: .public)")
            throw ShortcutFailure(error)
        }
    }

    static func whosOnline(_ server: String?) async throws -> String {
        let names = server.map { [$0] } ?? serverNames()
        guard !names.isEmpty else { throw ShortcutFailure(String(localized: "There are no servers on this iPhone yet. Open VPN Sync to import them.")) }
        let perServer = names.count > 1 ? 12 : 20
        return try await with { store in
            var out: [String: Result<String, Error>] = [:]
            await withTaskGroup(of: (String, Result<String, Error>).self) { g in
                for n in names {
                    g.addTask { do { return (n, .success(try await online(n, store, timeout: perServer))) } catch { return (n, .failure(error)) } }
                }
                for await (n, r) in g { out[n] = r }
            }
            if names.count == 1, case .failure(let e) = out[names[0]]! { throw e }
            return names.map { n in
                switch out[n]! {
                case .success(let t): t
                case .failure(let e): String(localized: "\(n): \(e.localizedDescription)")
                }
            }.joined(separator: "\n")
        }
    }

    private static func online(_ name: String, _ store: Store, timeout: Int = 20) async throws -> String {
        let out = try await store.tool(name, "/usr/local/sbin/vpn-status", timeout: timeout)
        guard let who = onlineLabels(out, labels: labels(name)) else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
        return who.isEmpty ? String(localized: "\(name): no one is online.") : String(localized: "\(name): \(ListFormatter.localizedString(byJoining: who)).")
    }

    static func setPaused(_ device: String, on server: String, _ pause: Bool, _ title: String) async throws -> String {
        try await with { store in
            _ = try await store.newTool(server, "vpn-usage", pause ? "pause" : "resume", shellQuoted(device), timeout: 20)
        }
        if let l = Store.current?.live[server], l.link == .live { Task { await l.refreshUsage() } }
        return pause ? String(localized: "\(title) is paused: connected, but no internet.") : String(localized: "\(title) is back online.")
    }

    static func bestServer() async throws -> String {
        let configs = Store.current?.servers ?? Store.stored()
        guard !configs.isEmpty else { throw ShortcutFailure(String(localized: "There are no servers on this iPhone yet.")) }
        var reports: [(String, ProbeReport?)] = []
        await withTaskGroup(of: (String, ProbeReport?).self) { g in
            for s in configs {
                let host = s.lastIP ?? s.host
                guard !host.isEmpty else { continue }
                let cached = ServerLive.cachedPorts(s.name)
                let ports = cached.isEmpty ? [ServerPort(vpn: "ssh", proto: "tcp", port: s.port)] : cached
                g.addTask { (s.name, await Prober.run(host: host, ports: ports, keys: nil, timeout: 4)) }
            }
            for await r in g { reports.append(r) }
        }
        // (only the app itself, when it's there too, knows which VPNs are stopped)
        let ranked = ServerRank.rank(reports) { Store.current?.live[$0]?.notRunning($1) ?? false }
        guard let best = ranked.first(where: { $0.reachable }) else {
            return String(localized: "None of your servers answered from this network.")
        }
        let ms = best.latencyMs.map { "\($0) ms" } ?? "–"
        return best.blocked > 0
            ? String(localized: "Best right now is \(best.server) (\(ms), \(best.blocked) port blocked).")
            : String(localized: "Best right now is \(best.server) (\(ms), all ports open).")
    }

    /// What Create Guest Pass asks before it makes anything.
    static func guestPassQuestion(on server: String, days: Int, capGB: Int) -> String {
        let last = ServerDay.label(GuestPass.lastDay(days: days))
        let span = days == 0 ? String(localized: "for today only")
            : days == 1 ? String(localized: "for 1 day, until \(last)") : String(localized: "for \(days) days, until \(last)")
        let cap = capGB > 0 ? String(localized: "with a \(capGB) GB data cap") : String(localized: "with no data cap")
        return String(localized: "Create a guest device on \(server) \(span), \(cap)?")
    }

    /// vpn-add-client gets what the app's Add Device gives one device (120 s, and 60 s a device).
    private static let addTimeout = 180

    static func createGuestPass(on server: String, days: Int, capGB: Int) async throws -> (value: String, spoken: String) {
        // every step's own time limit, and connecting twice: what's begun is finished (a guest without its last day
        // would stay), and a stuck step still ends; the guest's three rules are tried twice
        let patience = UInt64(30 + addTimeout + 45 + 30 + 2 * 3 * 20 + 30 + 90)
        return try await with(patience: patience) { store in
            @MainActor func devices() async throws -> [String] {
                let names = DeviceInfo.parse(try await store.tool(server, "/usr/local/sbin/vpn-export-profiles --list", timeout: 30)).map(\.name)
                if !store.demo { UserDefaults.standard.set(names, forKey: "devices.\(server)") }     // for shortcuts
                return names
            }
            // the name comes from the server's list now: what this iPhone saw last may be out of date
            let dev = GuestPass.nextName(existing: try await devices())
            do {
                _ = try await store.tool(server, "/usr/local/sbin/vpn-add-client \(shellQuoted(dev))", timeout: addTimeout)
            } catch let e where answerLost(e) {
                // it may have gone on without an answer: when the device is there, it was made, and isn't made twice
                await store.waitForTools(server, seconds: 30)
                guard (try? await devices())?.contains(dev) == true else {
                    throw StoreError.failed(String(localized: "\(e.localizedDescription) \(dev) may have been made on \(server) all the same: check its devices in VPN Sync before trying again."))
                }
                Log.app.notice("a guest pass's device was there after vpn-add-client didn't answer: going on")
            }
            let (missing, why) = await store.setGuestRules(dev, on: server, days: days, capGB: capGB, timeout: 20)
            let lacks = missing.map(\.missing).joined(separator: " ")
            if missing.contains(.lastDay) || missing.contains(.cap) {
                if let l = Store.current?.live[server] { Task { await l.refreshDevices(); await l.refreshUsage() } }
                throw StoreError.failed(String(localized: "\(dev) was made on \(server), but isn't set up as a guest. \(lacks) Open it in VPN Sync to set that, or remove it there. (\(why ?? ""))"))
            }
            let link = (try? await store.newTool(server, "vpn-sub", "invite", "\(shellQuoted(dev)) --hours 24", timeout: 30)).flatMap(SetupLink.address(in:))
            if let l = Store.current?.live[server] { Task { await l.refreshDevices(); await l.refreshUsage() } }
            let said = link != nil ? String(localized: "Created \(dev) on \(server). Setup link is ready.")
                : String(localized: "Created \(dev) on \(server) (expires after \(ServerDay.label(GuestPass.lastDay(days: days)))).")
            return (link ?? dev, missing.isEmpty ? said : sentences(said, lacks))
        }
    }

    static func setPower(_ server: String, start: Bool) async throws -> String {
        let store = Store.current ?? Store(light: true)
        defer { if store.light { store.end() } }
        guard store.canPower(server) else { throw ShortcutFailure(String(localized: "No cloud key or token is saved for \(server).")) }
        let notes = try await store.power(server, start: start, wait: false)       // (Siri doesn't wait until it runs)
        let base = start ? String(localized: "Starting \(server).") : String(localized: "Stopping \(server).")
        return notes.isEmpty ? base : "\(base) \(notes.joined(separator: " "))"
    }
}

extension Store {
    /// Shortcuts' phrases and choices name the servers.
    func serversChanged() { if !light { VPNSyncShortcuts.updateAppShortcutParameters() } }
}
