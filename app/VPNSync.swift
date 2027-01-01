// VPN Sync — a small macOS front end for ~/.local/bin/vpn-sync.
// Build with ./build.sh (needs Xcode or the Command Line Tools).
import SwiftUI
import Network
import AppKit
import os

// MARK: - Paths and helpers

/// The home folder: the user's own, or a demo home (VPNSYNC_HOME, see demo/run-mac-demo.sh).
let home = ProcessInfo.processInfo.environment["VPNSYNC_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? FileManager.default.homeDirectoryForCurrentUser
let configDir = home.appendingPathComponent(".config/vpn-sync")
let cliURL = home.appendingPathComponent(".local/bin/vpn-sync")
let desktopDir = home.appendingPathComponent("Desktop")
/// A demo home: the real user's saved choices and Keychain are left alone.
let isDemo = ProcessInfo.processInfo.environment["VPNSYNC_HOME"] != nil

/// What leaves the app: the clipboard, Finder, another app, a file the Mac's panel asks for, the system's question about notifications.
/// One place for each, so that tests/test_app_buttons.py can press the buttons that do these: with VPNSYNC_PREVIEW=press nothing leaves, what
/// would have is written to stderr, and a panel answers with VPNSYNC_PREVIEW_FILE (or VPNSYNC_PREVIEW_FOLDER, when it asks for a folder).
/// The website, in the language the app shows: its plain account of how VPN Sync works and its home page are in the Help menu.
enum Website {
    static func page(_ path: String) -> URL {
        let zh = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
        return URL(string: "https://vpnsync.bionicloud.net/" + (zh ? "zh/" : "") + path)!
    }
}

enum Outside {
    #if UI_TEST_HOOKS
    static let recorded = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW"] == "press"
    #else
    static let recorded = false
    #endif
    private static func note(_ what: String, _ text: String) { fputs("\(what)\t\(text.replacingOccurrences(of: "\n", with: "\\n"))\n", stderr) }

    static func copy(_ text: String) {
        if recorded { note("COPIED", text); return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
    /// A password, or a link that signs in: marked so that clipboard histories don't keep it (nspasteboard.org).
    static func copySecret(_ text: String) {
        if recorded { note("COPIED", text); return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }
    static func open(_ url: URL) {
        if recorded { note("OPENED", url.isFileURL ? url.path : url.absoluteString); return }
        NSWorkspace.shared.open(url)
    }
    static func reveal(_ files: [URL]) {
        if recorded { note("SHOWN", files.map(\.path).joined(separator: " ")); return }
        NSWorkspace.shared.activateFileViewerSelecting(files)
    }
    /// The panel's answer: what the person picked, or nil when they cancelled.
    /// AirDrop's window for these files. False when this Mac has no AirDrop to offer them with.
    @MainActor @discardableResult static func airdrop(_ files: [URL], delegate: NSSharingServiceDelegate? = nil) -> Bool {
        if recorded { note("SHARED", files.map(\.path).joined(separator: " ")); return true }
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: files) else { return false }
        service.delegate = delegate
        service.perform(withItems: files)
        return true
    }
    @MainActor static func choose(_ panel: NSOpenPanel) -> URL? {
        if recorded {
            let path = ProcessInfo.processInfo.environment[panel.canChooseFiles ? "VPNSYNC_PREVIEW_FILE" : "VPNSYNC_PREVIEW_FOLDER"]
            note("CHOSE", path ?? "nothing"); return path.map { URL(fileURLWithPath: $0) }
        }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

func isIPv4(_ s: String) -> Bool {
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    return parts.count == 4 && parts.allSatisfy { p in
        !p.isEmpty && p.count <= 3 && p.allSatisfy(\.isNumber) && (Int(p) ?? 999) <= 255
    }
}

func isDirectory(_ url: URL) -> Bool {
    var dir: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
}

/// Why a device name can't be used, or nil if it's fine.
func nameProblem(_ name: String, existing: Set<String>) -> String? {
    if name.count > 15 { return String(localized: "“\(name)” is longer than 15 characters.") }
    if !name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) {
        return String(localized: "“\(name)”: use only letters, numbers, - and _.")
    }
    if name.hasPrefix("-") { return String(localized: "“\(name)” can't start with -.") }
    // the CLI and the Desktop folders treat names that differ only in case as one
    if existing.contains(where: { $0.lowercased() == name.lowercased() }) { return String(localized: "“\(name)” already exists.") }
    return nil
}

/// In-memory cache of parsed ~/.config/vpn-sync/<server>.conf files, avoiding repeated disk reads during SwiftUI redraws.
private final class ServerConfigCache: @unchecked Sendable {
    static let shared = ServerConfigCache()
    private let lock = NSLock()
    private var entries: [String: (loadedAt: Date, values: [String: String])] = [:]
    private let ttl: TimeInterval = 5

    func value(_ key: String, server: String) -> String? {
        guard !server.isEmpty else { return nil }
        let now = Date()
        lock.lock()
        if let hit = entries[server], now.timeIntervalSince(hit.loadedAt) < ttl {
            let v = hit.values[key]
            lock.unlock()
            return v
        }
        lock.unlock()
        let url = configDir.appendingPathComponent("\(server).conf")
        var parsed: [String: String] = [:]
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let l = line.trimmingCharacters(in: .whitespaces)
                guard let eq = l.firstIndex(of: "="), !l.hasPrefix("#") else { continue }
                let k = String(l[..<eq])
                var v = String(l[l.index(after: eq)...])
                if let hash = v.range(of: " #") { v = String(v[..<hash.lowerBound]) }
                if parsed[k] == nil {
                    parsed[k] = v.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                }
            }
        }
        lock.lock()
        entries[server] = (now, parsed)
        lock.unlock()
        return parsed[key]
    }

    func invalidate(_ server: String? = nil) {
        lock.lock()
        if let server { entries.removeValue(forKey: server) } else { entries.removeAll() }
        lock.unlock()
    }
}

func invalidateConfigCache(_ server: String? = nil) { ServerConfigCache.shared.invalidate(server) }

/// Reads KEY=value from a vpn-sync server config (shell syntax, simple values only).
func configValue(_ key: String, server: String) -> String? {
    ServerConfigCache.shared.value(key, server: server)
}

/// Thread-safe handle for cancelling or timing out a running Process.
private final class ProcessGate: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var timedOut = false

    func attach(_ p: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        process = p
        return !cancelled
    }

    func cancel(timeout: Bool = false) {
        lock.lock()
        cancelled = true
        if timeout { timedOut = true }
        let p = process
        lock.unlock()
        guard let p, p.isRunning else { return }
        p.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }

    var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    var wasTimedOut: Bool { lock.lock(); defer { lock.unlock() }; return timedOut }
}

/// Thread-safe output buffer for a running process.
final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

// MARK: - Model

/// One device = an OpenVPN profile, a WireGuard profile and/or links with the same name.
struct Device: Identifiable, Hashable {
    let name: String
    var ovpn: URL?
    var wg: URL?
    var qr: URL?
    /// VLESS + Reality: a vless:// link and its QR code
    var reality: URL?
    var realityQR: URL?
    /// add-on VPN links (Links/<add-on>/<name>.txt, AmneziaWG's are .conf): add-on id, file, QR code
    var links: [(addon: String, file: URL, qr: URL?)] = []
    var id: String { name }
    static let amnezia = "amneziawg"
    var hasQR: Bool { qr != nil || realityQR != nil || links.contains { $0.qr != nil } }
    static func == (a: Device, b: Device) -> Bool {
        a.name == b.name && a.ovpn == b.ovpn && a.wg == b.wg && a.qr == b.qr
            && a.reality == b.reality && a.realityQR == b.realityQR
            && a.links.count == b.links.count
            && zip(a.links, b.links).allSatisfy { $0.addon == $1.addon && $0.file == $1.file && $0.qr == $1.qr }
    }
    func hash(into h: inout Hasher) { h.combine(name) }
}

enum SyncStatus: Equatable {
    case idle, working(String), upToDate, needsSync, unreachable, needsInstall, failed(String)
}

@MainActor
final class Model: ObservableObject {
    @Published var servers: [String] = []
    @Published var server = ""
    @Published var status: SyncStatus = .idle
    @Published var serverIP: String?
    @Published var lastIP: String?
    @Published var lastSynced: Date?
    @Published var folder: URL?
    @Published var devices: [Device] = []
    @Published var log = ""
    @Published var manualIP = ""
    @Published var notices: [String] = []
    @Published var newVersion: String?            // a newer VPN Sync than this one, when the daily look (NewVersion.swift) found one

    @Published var qrDevice: Device?
    @Published var showAddDevice = false
    @Published var showBatchAdd = false
    @Published var showGuestPass = false
    @Published var showMultiLinks = false
    @Published var showFleet = false
    @Published var showRestore = false
    @Published var showProvision = false
    @Published var showProtection = false
    @Published var showPrivacy = false
    @Published var showHome = false
    @Published var showDisguise = false
    @Published var privacyTab = PrivacyTab.privacy
    @Published var portsTarget: PortsTarget?
    @Published var addonsTarget: PortsTarget?
    @Published var reportTarget: ReportTarget?
    /// Check Setup or Command History (the Tools menu)
    @Published var toolSheet: ToolSheet?
    /// What giving a server a static IP would do at Lightsail (vpn-sync aws static-ip … --dry-run), for the question
    @Published var servicePlan: String?
    @Published var subscriptionTarget: SubscriptionTarget?
    @Published var lostDeviceTarget: SubscriptionTarget?
    /// A device's or a server's sheet: label, person, speed cap… (DeviceSettings.swift)
    @Published var deviceSheet: DeviceSheetTarget?
    @Published var confirmRekey: DevicesTarget?
    /// What each server's upkeep was when it was last read (Upkeep.swift).
    @Published var upkeepReads: [String: UpkeepRead] = [:]
    /// What worked on each network, per server (Networks.swift).
    @Published var networkReads: [String: NetworkRead] = [:]
    @Published var trendReads: [String: TrendRead] = [:]
    @Published var selecting = false
    @Published var selection: Set<String> = []
    @Published var confirmRemoval: DevicesTarget?
    /// A removal that wasn't done, or not all of it, when the server's own status can't say so.
    @Published var removalProblem: (server: String, why: String)?
    var pendingQR: Device?

    // server management
    @Published var showServers = false
    @Published var showAddServer = false
    @Published var editServer: String?
    @Published var installServer: String?
    /// Output of the command currently (or last) running; shown live in sheets.
    @Published var opLog = ""

    // live monitoring (logic in LiveMonitor.swift)
    @Published var monitoring = UserDefaults.standard.object(forKey: "monitoring") as? Bool ?? true {
        didSet { UserDefaults.standard.set(monitoring, forKey: "monitoring") }
    }
    @Published var notify = UserDefaults.standard.object(forKey: "notify") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notify, forKey: "notify") }
    }
    /// Which device connect/disconnect banners to post: "off" (server alerts only), "connect" (default), or "all".
    @Published var notifyDevices = UserDefaults.standard.string(forKey: "notifyDevices") ?? "connect" {
        didSet { UserDefaults.standard.set(notifyDevices, forKey: "notifyDevices") }
    }
    /// Per-device notification cooldown in seconds (default 15 minutes) to prevent reconnect flap spam.
    @Published var notifyCooldown = UserDefaults.standard.object(forKey: "notifyCooldown") as? Int ?? 900 {
        didSet { UserDefaults.standard.set(notifyCooldown, forKey: "notifyCooldown") }
    }
    /// One live watcher per server, so notifications cover every server, not just the selected one.
    var watchers: [String: ServerWatcher] = [:]
    @Published var confirmService: ServiceAction?
    /// The state of each server at its provider (running, stopped…), when a key or token is saved.
    @Published var instanceStates: [String: InstanceState] = [:]
    /// The plan's data allowance per server (Allowance.swift), and why it couldn't be read.
    @Published var allowances: [String: DataAllowance] = [:]
    @Published var allowanceErrors: [String: String] = [:]
    var allowanceTask: Task<Void, Never>?
    var idleClock = IdleClock()
    /// Reachability from this network per server (Reach.swift).
    @Published var reach: [String: ProbeReport] = [:]
    @Published var reachAlerted: [String: Set<String>] = [:]
    var reachMisses: [String: [String: Int]] = [:]
    var reachLastMiss: [String: [String: Date]] = [:]
    /// Ports whose "doesn't answer" notice was shown, so "answers again" follows only those
    var reachNotified: [String: Set<String>] = [:]
    /// Ports whose "doesn't answer" banner was closed: it stays closed while they stay silent on this network.
    var reachDismissed: [String: Set<String>] = [:]
    var reachAlertTime: [String: [String: Date]] = [:]
    var reachRunning: Set<String> = []
    var reachTask: Task<Void, Never>?
    var pathCheckTask: Task<Void, Never>?
    var pathMonitor: NWPathMonitor?
    var networkOnline = true
    var lastWakeAt: Date = .distantPast
    var inWakeGrace: Bool { Date().timeIntervalSince(lastWakeAt) < 45 }
    private var wakeObserver: NSObjectProtocol?
    /// Latest usage report per server (Usage.swift).
    @Published var usageByServer: [String: UsageState] = [:]
    /// Banners for usage limits (warning level and 100%), separate from connect/disconnect banners.
    @Published var limitAlerts = UserDefaults.standard.object(forKey: "limitAlerts") as? Bool ?? true {
        didSet { UserDefaults.standard.set(limitAlerts, forKey: "limitAlerts"); if limitAlerts { Notifier.shared.requestPermission() } }
    }
    /// Show paused and near-limit devices next to the count in the menu bar.
    @Published var menuBarLimits = UserDefaults.standard.object(forKey: "menuBarLimits") as? Bool ?? true {
        didSet { UserDefaults.standard.set(menuBarLimits, forKey: "menuBarLimits") }
    }
    /// Early warning at this percentage of a limit; 0 turns it off. Read elsewhere as usageWarnAt.
    @Published var warnAt = usageWarnAt {
        didSet { UserDefaults.standard.set(warnAt, forKey: "usageWarnAt") }
    }
    /// Limit events per server (reached 80%, paused, resumed…), newest first, this run only.
    @Published var usageEvents: [String: [UsageEvent]] = [:]
    @Published var limitTarget: LimitTarget?
    /// The Desktop read is taking long: probably waiting for the user to allow access.
    @Published var desktopWaiting = false
    var recovering: Set<String> = []
    /// The server turned the last addition down whole (the name is taken): what's there by that name is another device.
    private(set) var addRefused = false
    /// The servers whose background sync something waits for, the first one first.
    @Published private(set) var waitingFor: [String] = []
    var overageGuardRunning: Set<String> = []
    /// The overage guard on each server itself (Allowance.swift); none: not read yet, or its tools are too old.
    @Published var guards: [String: ServerGuard] = [:]
    @Published var guardErrors: [String: String] = [:]
    /// Servers whose tools don't have the guard yet (before 1.12.0)
    @Published var guardTooOld: Set<String> = []
    @Published var guardChanging: Set<String> = []
    var resettingConnections = false
    /// The kind of network the Mac is on (Reach.swift): a change of it is what resets the shared connections.
    var lastPathKey: String?
    var networkMoved = false
    var unreachableNotified: Set<String> = []
    var unreachableAlertTime: [String: Date] = [:]
    /// Servers whose watcher is stopped on purpose while the CLI renames or removes them.
    var parkedServers: Set<String> = []
    static weak var shared: Model?

    // live progress for add/remove
    private var progressAdding = true
    private var progressTotal = 0
    private var progressDone = 0

    var busy: Bool { if case .working = status { return true }; return false }
    /// "Waiting for Tokyo to finish syncing…". (Not `status`: that makes the app busy, and the sync waits for that to end.)
    var waitingText: String? { busy ? nil : waitingFor.first.map { String(localized: "Waiting for \($0) to finish syncing…") } }
    /// Shows a failure, unless it's only "another operation is still running" (-2 from cli()):
    /// that one belongs to the running operation's status, which stays.
    func setFailed(_ code: Int32, _ message: String) { if code != -2 { status = .failed(message) } }
    /// A command that shouldn't be cut off by quitting (background syncs have no status).
    var operationRunning: Bool { busy || !recovering.isEmpty }
    var cliInstalled: Bool { FileManager.default.isExecutableFile(atPath: cliURL.path) }
    var deviceNames: Set<String> { Set(devices.map(\.name)) }
    /// The selected server's page in its provider's console (shared/CloudAPI.swift has the addresses vpn-sync gives).
    var consoleURL: URL? {
        provider(server)?.consoleURL(id: configValue("PROVIDER_ID", server: server), region: configValue("LIGHTSAIL_REGION", server: server))
    }

    init() {
        reloadServers(select: UserDefaults.standard.string(forKey: "selectedServer"))
        Model.shared = self
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.lastWakeAt = Date()
                try? await Task.sleep(nanoseconds: 3_000_000_000)     // the network is usually back by then; a change after it resets again
                await self.resetSharedConnections()
            }
        }
        watchAllowances()
        watchReach()
        BackupKeeper.shared.watch(self)
    }

    /// Re-reads the server configs; selects `select` if given, else keeps the current one.
    func reloadServers(select: String? = nil) {
        invalidateConfigCache()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: configDir.path)) ?? []
        servers = files.filter { $0.hasSuffix(".conf") && !$0.hasPrefix(".") }
            .map { String($0.dropLast(5)) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let want = select ?? server
        let before = server
        server = servers.contains(want) ? want : (servers.first ?? "")
        if server != before {
            manualIP = ""                          // an IP typed for one server isn't another's
            devices = []; folder = nil             // not the last server's, while this one's Desktop folder is read
        }
        if !isDemo { UserDefaults.standard.set(server, forKey: "selectedServer") }
        serverIP = nil
        selecting = false
        selection = []
        reload()
        syncWatchers()
    }

    func selectServer(_ name: String) {
        guard name != server || serverIP == nil else { return }
        reloadServers(select: name)
        guard !busy else { return }       // a running operation keeps its status
        status = .idle
        notices = []
        Task { await check() }
    }

    /// Refreshes server state and the device list, without waiting.
    func reload() { Task { await reloadAsync() } }

    /// Reads the Desktop folder off the main thread: macOS can hold that read until the user
    /// answers its "access files in your Desktop folder" prompt, and the app must not freeze.
    func reloadAsync() async {
        let srv = server
        let state = configDir.appendingPathComponent("\(srv).last-ip")
        lastIP = (try? String(contentsOf: state, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        lastSynced = (try? FileManager.default.attributesOfItem(atPath: state.path))?[.modificationDate] as? Date
        let ip = lastIP
        let waiting = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { self?.desktopWaiting = true }
        }
        let (f, d) = await Task.detached(priority: .userInitiated) { () -> (URL?, [Device]) in
            let f = Model.findFolder(server: srv, lastIP: ip)
            return (f, Model.loadDevices(in: f))
        }.value
        waiting.cancel()
        desktopWaiting = false
        guard srv == server else { return }   // switched servers meanwhile
        folder = f
        devices = d
        selection = selection.intersection(allDeviceNames)      // (devices only seen live can be selected too)
    }

    /// The server's folder on the Desktop: the one named for its last address, else the newest one it has.
    /// (The last address is read from a file, so it is never made part of a path: it has to be an address, and is
    /// only compared with the names that are there.)
    nonisolated static func findFolder(server: String, lastIP: String?) -> URL? {
        let prefix = "\(server)-"
        let items = (try? FileManager.default.contentsOfDirectory(
            at: desktopDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        if let ip = lastIP, isIPv4(ip),
           let u = items.first(where: { $0.lastPathComponent.caseInsensitiveCompare(prefix + ip) == .orderedSame && isDirectory($0) }) {
            return u
        }
        return items
            .filter { $0.lastPathComponent.hasPrefix(prefix)
                && isIPv4(String($0.lastPathComponent.dropFirst(prefix.count))) && isDirectory($0) }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
    }

    nonisolated static func loadDevices(in folder: URL?) -> [Device] {
        guard let folder else { return [] }
        let fm = FileManager.default
        var byName: [String: Device] = [:]
        let ovpnDir = folder.appendingPathComponent("OpenVPN")
        for f in ((try? fm.contentsOfDirectory(at: ovpnDir, includingPropertiesForKeys: nil)) ?? [])
            where f.pathExtension == "ovpn" {
            let n = f.deletingPathExtension().lastPathComponent
            byName[n, default: Device(name: n)].ovpn = f
        }
        let wgDir = folder.appendingPathComponent("WireGuard")
        for f in ((try? fm.contentsOfDirectory(at: wgDir, includingPropertiesForKeys: nil)) ?? [])
            where f.pathExtension == "conf" {
            let n = f.deletingPathExtension().lastPathComponent
            let qr = wgDir.appendingPathComponent("\(n)-wireguard-qr.png")
            byName[n, default: Device(name: n)].wg = f
            if fm.fileExists(atPath: qr.path) { byName[n]?.qr = qr }
        }
        let rlDir = folder.appendingPathComponent("Reality")
        for f in ((try? fm.contentsOfDirectory(at: rlDir, includingPropertiesForKeys: nil)) ?? [])
            where f.pathExtension == "txt" {
            let n = f.deletingPathExtension().lastPathComponent
            byName[n, default: Device(name: n)].reality = f
            let qr = rlDir.appendingPathComponent("\(n)-reality-qr.png")
            if fm.fileExists(atPath: qr.path) { byName[n]?.realityQR = qr }
        }
        let linksDir = folder.appendingPathComponent("Links")
        for addon in ((try? fm.contentsOfDirectory(at: linksDir, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            // AmneziaWG has profiles, not links
            let kind = addon.lastPathComponent == Device.amnezia ? "conf" : "txt"
            for f in ((try? fm.contentsOfDirectory(at: addon, includingPropertiesForKeys: nil)) ?? []) where f.pathExtension == kind {
                let n = f.deletingPathExtension().lastPathComponent
                let qr = addon.appendingPathComponent("\(n)-qr.png")
                byName[n, default: Device(name: n)].links.append((addon.lastPathComponent, f, fm.fileExists(atPath: qr.path) ? qr : nil))
            }
        }
        return byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: sync

    func check() async { await run(check: true) }
    func sync() async { await run(check: false) }

    /// The IP that was typed, for the server it was typed for.
    private func ipArgs(_ s: String) -> [String] {
        guard s == server else { return [] }
        let ip = manualIP.trimmingCharacters(in: .whitespaces)
        return isIPv4(ip) ? ["--ip", ip] : []
    }

    /// Waits for a background sync of this server: two syncs would write the same Desktop folder.
    private func recovered(_ s: String) async {
        await waiting(for: recovering.contains(s) ? s : nil) {
            for _ in 0..<480 where recovering.contains(s) { try? await Task.sleep(nanoseconds: 250_000_000) }
        }
    }

    /// Says that it waits for that server's background sync, while it does.
    func waiting(for s: String?, _ wait: () async -> Void) async {
        guard let s else { await wait(); return }
        waitingFor.append(s)
        await wait()
        if let i = waitingFor.firstIndex(of: s) { waitingFor.remove(at: i) }
    }

    private func run(check: Bool) async {
        let srv = server
        await recovered(srv)
        // (another server was chosen meanwhile: that one is checked on its own, and this one has just been synced)
        guard !busy, !srv.isEmpty, srv == server else { return }
        guard cliInstalled else { status = .failed(String(localized: "vpn-sync is not installed at \(cliURL.path)")); return }
        let ip = manualIP.trimmingCharacters(in: .whitespaces)
        if !ip.isEmpty && !isIPv4(ip) { status = .failed(String(localized: "“\(ip)” is not an IPv4 address")); return }
        status = .working(check ? String(localized: "Checking…") : String(localized: "Syncing…"))
        notices = []
        let (code, output) = await runCLI((check ? ["--check"] : []) + ipArgs(srv) + [srv])
        if srv == server { await reloadAsync() }
        guard srv == server else { switchedAway(); return }
        apply(output: output, code: code, check: check)
        if case .upToDate = status, !check { manualIP = "" }
    }

    /// The user picked another server while a command ran: its result isn't for the one on screen.
    private func switchedAway() {
        status = .idle
        notices = []
        Task { await check() }
    }

    // MARK: add / remove

    /// Adds (or removes) devices on every VPN, then syncs. Returns an error message, or nil on success. The server is the
    /// one it was confirmed for: another can be chosen while a sync is waited for.
    func changeDevices(adding: Bool, _ names: [String], on srv: String) async -> String? {
        let ip = ipArgs(srv)
        await recovered(srv)
        guard !busy else { return String(localized: "Another operation is still running. Try again in a moment.") }
        guard cliInstalled else { return String(localized: "vpn-sync is not installed at \(cliURL.path)") }
        guard !names.isEmpty else { return String(localized: "No device names given.") }
        progressAdding = adding
        progressTotal = names.count
        progressDone = 0
        if names.count == 1 {
            status = .working(adding ? String(localized: "Adding \(names[0])…") : String(localized: "Removing \(names[0])…"))
        } else {
            status = .working(adding ? String(localized: "Adding 0 of \(names.count)…") : String(localized: "Removing 0 of \(names.count)…"))
        }
        notices = []
        #if VPNSYNC_TUNNEL
        let (code, output) = adding ? await runCLI(["--add", names.joined(separator: ",")] + ip + [srv])
            : await cuttingOff(srv, names, removes: true, sync: false) { await runCLI(["--remove", names.joined(separator: ",")] + ip + [srv]) }
        #else
        let (code, output) = await runCLI([adding ? "--add" : "--remove", names.joined(separator: ",")] + ip + [srv])
        #endif
        progressTotal = 0
        if srv == server { await reloadAsync() }
        let here = srv == server      // the user may have switched servers meanwhile
        if here { apply(output: output, code: code, check: false) } else { switchedAway() }

        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let marker = adding ? "added device: " : "removed device: "
        let done = lines.filter { $0.hasPrefix(marker) }.map { String($0.dropFirst(marker.count)) }
        // the server's own warnings: a step that failed, or the IKEv2 leftover that can't be revoked from here
        addRefused = adding && lines.contains("server: nothing was created")
        let warnings = lines.filter { l in l.hasPrefix("server: ") && ["failed", "couldn't", "IKEv2"].contains { l.contains($0) } }
            .map { String($0.dropFirst(8).drop { $0 == "!" || $0 == " " }) }
        if here {
            selection.subtract(done)
            if !done.isEmpty {
                notices.insert(adding ? String(localized: "Added \(done.joined(separator: listSep)).") : String(localized: "Removed \(done.joined(separator: listSep))."), at: 0)
            }
            notices += warnings + (adding ? [] : TwoServers.also(output, srv))
        }
        if code == 0 && done.count == names.count {
            if here {
                // not a green "up to date" when a step failed (the IKEv2 line is only a warning)
                if warnings.contains(where: { $0.contains("failed") || $0.contains("couldn't") }) {
                    status = .failed(String(localized: "Done, but some steps failed. See Details for the log."))
                }
            }
            return nil
        }
        if here, case .unreachable = status { return String(localized: "Couldn't reach \(srv). Press Sync Now first, or enter its IP.") }
        let keys = ["already used", "invalid", "failed", "no device named", "listed twice"]
        let reasons = lines.filter { l in l.hasPrefix("server: ") && keys.contains { l.contains($0) } }
            .map { String($0.dropFirst(8)) }
        var msg = reasons.isEmpty ? (adding ? String(localized: "Adding devices failed. See Details for the log.") : String(localized: "Removing devices failed. See Details for the log.")) : reasons.joined(separator: "\n")
        if !done.isEmpty { msg += "\n" + (adding ? String(localized: "Added anyway: \(done.joined(separator: listSep))") : String(localized: "Removed anyway: \(done.joined(separator: listSep))")) }
        if here { status = .failed(msg) }
        return msg
    }

    func removeDevices(_ names: [String], on srv: String) async {
        guard let why = await changeDevices(adding: false, names, on: srv) else {
            if srv == server, selection.isEmpty { selecting = false }
            return
        }
        // (the status says it already, unless that is another operation's or another server's)
        let said: Bool = switch status { case .failed, .unreachable: srv == server; default: false }
        if !said { removalProblem = (srv, why) }
    }

    // MARK: output handling

    /// What a sync changed, from the CLI's own line; nil for lines that aren't news.
    static func syncNotice(_ line: String) -> String? {
        func parts(_ s: Substring) -> (String, String)? {
            let p = s.components(separatedBy: " -> ")
            return p.count == 2 ? (p[0], p[1]) : nil
        }
        // "renamed A -> B"
        if line.hasPrefix("renamed "), let (a, b) = parts(line.dropFirst(8)) { return String(localized: "Renamed the folder \(a) to \(b).") }
        // "IP changed A -> B: re-import …"
        if line.hasPrefix("IP changed "), let (a, rest) = parts(line.dropFirst(11)) {
            // "IP changed A -> B: profiles have NAME, a name of your own: point it at B …" (nothing moves that one)
            if let r = rest.range(of: ": profiles have "), let e = rest.range(of: ", a name of your own") {
                return String(localized: "The IP changed from \(a) to \(String(rest[..<r.lowerBound])). Profiles have \(String(rest[r.upperBound..<e.lowerBound])), a name of your own: point it at the new IP where you keep your DNS, and devices connect again.")
            }
            // "IP changed A -> B: devices whose profiles have NAME follow by themselves; …" (dynamic DNS)
            if let r = rest.range(of: ": devices whose profiles have "), let e = rest.range(of: " follow by themselves") {
                return String(localized: "The IP changed from \(a) to \(String(rest[..<r.lowerBound])). Devices whose profiles have \(String(rest[r.upperBound..<e.lowerBound])) follow by themselves; others need their new profiles.")
            }
            return String(localized: "The IP changed from \(a) to \(rest.components(separatedBy: ":")[0]). Import the WireGuard profiles again on each device.")
        }
        // "profiles have NAME now (dynamic DNS): …" and "profiles have the IP again, not NAME: …"
        if line.hasPrefix("profiles have "), let e = line.range(of: " now (dynamic DNS)") {
            return String(localized: "Profiles have \(String(line[line.index(line.startIndex, offsetBy: 14)..<e.lowerBound])) now (dynamic DNS). Give each device its new profile once; until the IP changes, the one it has works.")
        }
        if line.hasPrefix("profiles have the IP again, not "), let e = line.range(of: ": give each") {
            return String(localized: "Profiles have the IP again, not \(String(line[line.index(line.startIndex, offsetBy: 32)..<e.lowerBound])). Give each device its new profile once.")
        }
        // "OpenVPN Connect: updated FILE (A -> B; backup in DIR)"
        if line.hasPrefix("OpenVPN Connect: updated ") {
            let file = line.dropFirst(25).components(separatedBy: " (")[0]
            return String(localized: "Updated \(file) in OpenVPN Connect.")
        }
        return nil
    }

    private func apply(output: String, code: Int32, check: Bool) {
        var ip: String?
        var needs = false
        var unreachable = false
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("current IP: ") { ip = String(line.dropFirst(12)) }
            if line.hasPrefix("server: up to date: all configs use ") { ip = line.components(separatedBy: " ").last }
            if line.hasPrefix("server: public IP is ") {
                ip = line.dropFirst(21).components(separatedBy: ";").first
                needs = true
            }
            if line.hasPrefix("would rename") || line.hasPrefix("would create") { needs = true }
            // Check compares the server's profiles with the Desktop folder
            for (prefix, text) in [("would add: ", { (l: String) in String(localized: "Sync would add \(l).") }),
                                   ("would remove: ", { (l: String) in String(localized: "Sync would remove \(l).") }),
                                   ("would update: ", { (l: String) in String(localized: "Sync would update \(l).") })] where line.hasPrefix(prefix) {
                needs = true
                if check { notices.append(text(String(line.dropFirst(prefix.count)))) }
            }
            if line.hasPrefix("! could not reach") { unreachable = true }
            if line.contains("server tools aren't installed") { status = .needsInstall; return }
            if let n = Self.syncNotice(line) { notices.append(n) }
        }
        if let ip, isIPv4(ip) { serverIP = ip }
        if code != 0 {
            if unreachable { let s = server; Task { await refreshInstanceState(s) } }     // has it moved, or does it only not answer?
            status = unreachable ? .unreachable
                : .failed(output.split(separator: "\n").last.map(String.init) ?? String(localized: "vpn-sync exited with \(code)"))
            return
        }
        if !check, let last = lastIP, isIPv4(last) { serverIP = last }     // a sync writes it; it doesn't always print it
        status = (check && needs) ? .needsSync : .upToDate
    }

    private func noteProgress(_ chunk: String) {
        guard progressTotal > 1 else { return }
        let marker = progressAdding ? "added device: " : "removed device: "
        progressDone += chunk.components(separatedBy: marker).count - 1
        let n = min(progressDone + 1, progressTotal)
        status = .working(progressAdding ? String(localized: "Adding \(n) of \(progressTotal)…") : String(localized: "Removing \(n) of \(progressTotal)…"))
    }

    private static let historyDateFormatter = ISO8601DateFormatter()

    /// Appends one line per command to ~/.config/vpn-sync/history.log.
    private func appendHistory(_ line: String) {
        let url = configDir.appendingPathComponent("history.log")
        // background commands add lines all day: past 2 MB the older half goes
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000,
           let d = try? Data(contentsOf: url) {
            let half = d.suffix(1_000_000)
            try? Data(half.drop { $0 != UInt8(ascii: "\n") }.dropFirst()).write(to: url, options: .atomic)
        }
        let stamp = Self.historyDateFormatter.string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd(); try? h.write(contentsOf: data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// Runs vpn-sync. `input` is written to its stdin (used for secrets, so they never appear in
    /// process arguments or logs). `quiet` keeps background runs out of the window's output panes. `fwOK`: the ids of
    /// the firewalls that guard other servers too that the owner said yes to (VPNSYNC_FW_OK; the app never sends
    /// --yes for those); `askFirewalls`: a firewall the run names is asked about (sharedFirewallQuestions).
    func runCLI(_ args: [String], input: String? = nil, quiet: Bool = false, fwOK: [String] = [], askFirewalls: Bool = true, timeout: TimeInterval? = nil) async -> (Int32, String) {
        guard cliKnows(args.first ?? "") else {
            Log.cli.error("the installed vpn-sync doesn't know \(args.first ?? "", privacy: .public)")
            return (-3, Self.oldCLI)
        }
        let cmd = "vpn-sync \(args.joined(separator: " "))"
        if !quiet { log = String(log.suffix(200_000)) + "$ \(cmd)\n"; opLog = "" }
        appendHistory("start \(cmd)\(quiet ? " (background)" : "")")
        defer { appendHistory("end \(cmd)") }
        let buffer = OutputBuffer()
        let gate = ProcessGate()
        let timerItem: DispatchWorkItem? = timeout.map { seconds in
            let item = DispatchWorkItem { gate.cancel(timeout: true) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
            return item
        }
        let code: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let p = Process()
                p.executableURL = cliURL
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                // Settings → General: what --no-apps and --no-snapshot do, for every command and the syncs they end with
                if UserDefaults.standard.object(forKey: "updateOpenVPNConnect") as? Bool == false { env["VPNSYNC_NO_APPS"] = "1" }
                if UserDefaults.standard.object(forKey: "snapshotFirst") as? Bool == false { env["VPNSYNC_NO_SNAPSHOT"] = "1" }
                if !VersionCheck.enabled { env["VPNSYNC_NO_LATEST"] = "1" }       // (Settings → General: no command asks GitHub for the newest version)
                env["VPNSYNC_FW_OK"] = fwOK.isEmpty ? nil : fwOK.joined(separator: " ")
                p.environment = env
                var inPipe: Pipe?
                if input != nil { inPipe = Pipe(); p.standardInput = inPipe }
                else { p.standardInput = FileHandle.nullDevice }   // no tty: vpn-sync never prompts
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                let text = UTF8Pieces()
                let ioQueue = DispatchQueue(label: "vpnsync.cli.io")
                var eof = false
                pipe.fileHandleForReading.readabilityHandler = { h in
                    ioQueue.sync {
                        guard !eof else { return }
                        let d = h.availableData
                        if d.isEmpty {
                            eof = true
                            h.readabilityHandler = nil
                            return
                        }
                        buffer.append(d)
                        guard !quiet else { return }
                        let s = text.next(d)
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated { self.log += s; self.opLog += s; self.noteProgress(s) }
                        }
                    }
                }
                p.terminationHandler = { proc in
                    timerItem?.cancel()
                    ioQueue.sync {
                        pipe.fileHandleForReading.readabilityHandler = nil
                        let tail: String
                        if !eof {
                            eof = true
                            let rest = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
                            if !rest.isEmpty { buffer.append(rest) }
                            tail = quiet ? "" : text.next(rest) + text.rest()
                        } else {
                            tail = quiet ? "" : text.rest()
                        }
                        let status: Int32 = gate.wasCancelled ? -4 : proc.terminationStatus
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                if !quiet, !tail.isEmpty { self.log += tail; self.opLog += tail }
                                cont.resume(returning: status)
                            }
                        }
                    }
                }
                guard gate.attach(p) else {
                    timerItem?.cancel()
                    pipe.fileHandleForReading.readabilityHandler = nil
                    p.terminationHandler = nil
                    cont.resume(returning: -4)
                    return
                }
                do {
                    try p.run()
                    if gate.wasCancelled { gate.cancel() }
                    if let inPipe, let input {
                        try? inPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                        try? inPipe.fileHandleForWriting.close()
                    }
                } catch {
                    timerItem?.cancel()
                    pipe.fileHandleForReading.readabilityHandler = nil
                    p.terminationHandler = nil
                    buffer.append(Data("could not start vpn-sync: \(error.localizedDescription)\n".utf8))
                    cont.resume(returning: -1)
                }
            }
        } onCancel: {
            gate.cancel()
        }
        timerItem?.cancel()
        if !quiet { log += "\n" }
        // the words and the exit code, not the output (it may hold addresses); -1: it didn't start
        // (a sync is "vpn-sync <server>": the first word is then a name, not a command)
        let word = args.first.map { cliCommands.contains($0) || $0.hasPrefix("-") ? $0 : "(a server)" } ?? ""
        if code != 0, !gate.wasCancelled || gate.wasTimedOut {
            Log.cli.error("vpn-sync \(word, privacy: .public) exited \(code, privacy: .public): \(cmd, privacy: .private)")
        }
        let text = buffer.string
        if !quiet, askFirewalls, !gate.wasCancelled, let s = serverArg(in: args), !SharedFirewall.parse(text).isEmpty {
            return await sharedFirewallQuestions(args, input: input, server: s, fwOK: fwOK, first: (code, text))
        }
        return (code, text)
    }

    /// The server argument of a vpn-sync invocation (checked at the command's own position before falling back).
    private func serverArg(in args: [String]) -> String? {
        let idx: Int
        switch args.first {
        case "ports", "server", "cloud", "aws": idx = 2
        case "addon", "sub", "reality", "ssh-port", "restore": idx = 1
        default: idx = 0
        }
        if let s = args[safe: idx], servers.contains(s) { return s }
        return args.first(where: { servers.contains($0) })
    }

    /// vpn-sync named firewalls that guard other servers too (FIREWALL_SHARED=) and left them as they were: the owner is
    /// asked about each (askSharedFirewall) and it runs again with a yes for those only, as FirewallQuestions.ask has it.
    private func sharedFirewallQuestions(_ args: [String], input: String?, server s: String, fwOK: [String], first: (Int32, String)) async -> (Int32, String) {
        let end = await FirewallQuestions.ask(args, server: s, fwOK: fwOK, first: first,
            question: { (f: SharedFirewall, opening: [String]?) async -> Bool in
                await self.askSharedFirewall(f, server: s, opening: opening)
            },
            again: { (cmd: [String], ok: [String]) async -> (Int32, String) in
                let shown = self.opLog           // (the run again starts its own output: what came first stays above it)
                let r = await self.runCLI(cmd, input: cmd == args ? input : nil, fwOK: ok, askFirewalls: false)
                self.opLog = shown + self.opLog
                return r
            })
        // (what the window says when it was a no, as the last vpn-sync line the sheets show: not the terminal's
        // "run this again with --yes")
        guard let f = end.declined.first else { return (end.code, end.out) }
        if end.code == 3 {
            let no = "vpn-sync: " + String(localized: "Nothing changed: the \(providerLabel(s)) firewall “\(f.name)” guards other servers too.") + "\n"
            opLog += no; log += no
            return (end.code, end.out + no)
        }
        var left = ""
        for f in end.declined {
            left += String(localized: "The \(providerLabel(s)) firewall “\(f.name)” is left as it is: its new ports stay closed there for \(s). Ports → Allow Them in the \(providerLabel(s)) Firewall asks again.") + "\n"
        }
        opLog += left; log += left
        return (end.code, end.out + left)
    }

    // MARK: IP changes

    /// A server's live connection keeps failing: run a background sync, which looks up its
    /// current IP (Lightsail, last IP, tunnels), rewrites its profiles and the Desktop folder.
    /// Waits for a running operation first. Returns true when the sync worked.
    @discardableResult
    func recover(_ s: String) async -> Bool {
        guard servers.contains(s), !recovering.contains(s) else { return false }
        recovering.insert(s)
        defer { recovering.remove(s) }
        for _ in 0..<240 where busy { try? await Task.sleep(nanoseconds: 250_000_000) }
        guard !busy else { return false }
        let (code, out) = await runCLI([s], quiet: true)
        if code == 0 {
            unreachableNotified.remove(s)
            if let line = out.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { $0.hasPrefix("IP changed ") }), notify {
                // "IP changed A -> B: re-import …"
                let parts = line.dropFirst("IP changed ".count).components(separatedBy: ":")[0].components(separatedBy: " -> ")
                let newIP = parts.last ?? "?", oldIP = parts.first ?? "?"
                Notifier.shared.postInfo(id: "\(s)/ip", title: String(localized: "\(s) has a new IP"),
                    subtitle: newIP,
                    // (with a name in the profiles nothing is imported again: the name follows, or is its owner's to move)
                    body: (line.contains("profiles have ") ? Self.syncNotice(line) : nil)
                        ?? String(localized: "Changed from \(oldIP) to \(newIP). Desktop profiles are updated — re-import them on phones and TVs."),
                    sound: true, cooldown: 0)
            }
            if s == server {
                await reloadAsync(); serverIP = lastIP
                if !busy { status = .upToDate }     // not over an operation started meanwhile
            }
            restartWatcher(s)
            return true
        }
        // another kind of failure (the tools, the profiles) isn't "unreachable"
        guard out.contains("! could not reach") else { return false }
        if let st = await refreshInstanceState(s), st.isDown {
            // stopped on purpose (here or in the provider's console): no "unreachable" alarm
            unreachableNotified.insert(s)
        } else if !unreachableNotified.contains(s), networkOnline, !inWakeGrace {
            // Respect a 30-minute cooldown per server so flaky networks don't spam "unreachable".
            let cooledDown = unreachableAlertTime[s].map { Date().timeIntervalSince($0) >= 1800 } ?? true
            guard cooledDown else { return false }
            unreachableNotified.insert(s)     // (only once it's really announced, so a second outage within the cooldown still is)
            // (a key or token for its provider: TOKEN<TAB>provider<TAB>saved|aws-cli|none)
            let p = provider(s)
            var hasKey = false
            if let p {
                let (_, st) = await runCLI(["cloud", "token", "status", p.rawValue], quiet: true)
                hasKey = st.contains("TOKEN\t\(p.rawValue)\tsaved") || st.contains("TOKEN\t\(p.rawValue)\taws-cli")
            }
            if notify {
                unreachableAlertTime[s] = Date()
                let ip = ServerInfo(name: s).address
                let lastSeen: String = {
                    guard let snap = watchers[s]?.lastSnapshot else { return "" }
                    let mins = max(1, Int(Date().timeIntervalSince(snap) / 60))
                    return String(localized: "Last answered \(mins)m ago.")
                }()
                let base = runsAtSameAddress(s) ? String(localized: "Running at the same address, but not answering (may be overloaded). VPN Sync keeps trying.")
                             : hasKey && p == .lightsail ? String(localized: "Lightsail didn't return a reachable address; the server may be stopped. VPN Sync keeps trying.")
                             : hasKey ? String(localized: "\(providerLabel(s)) reports it isn't running or isn't answering. VPN Sync keeps trying.")
                             : String(localized: "Its IP may have changed after a restart. Add cloud access in Settings or enter the new IP.")
                let body = lastSeen.isEmpty ? base : "\(lastSeen) \(base)"
                Notifier.shared.postInfo(id: "\(s)/down", title: String(localized: "\(s) is unreachable"),
                    subtitle: ip.isEmpty ? nil : ip, body: body, sound: true, cooldown: 1800)
            }
        }
        return false
    }

    // MARK: files

    func importOnThisMac(_ url: URL) {
        let candidates: [String] = url.pathExtension == "ovpn"
            ? ["/Applications/OpenVPN Connect/OpenVPN Connect.app", "/Applications/OpenVPN Connect.app"]
            : ["/Applications/WireGuard.app"]
        if let app = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }), !Outside.recorded {
            NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: app),
                                    configuration: NSWorkspace.OpenConfiguration())
        } else {
            Outside.open(url)
        }
    }
}

// MARK: - Small views

struct StatusPill: View {
    let status: SyncStatus
    var busy = false
    var interactive = false
    @State private var hovering = false

    var body: some View {
        let showSync = interactive && hovering && !busy
        let (text, color, icon): (String, Color, String) = {
            if showSync { return (String(localized: "Sync Now"), .blue, "refresh-cw") }
            switch status {
            case .idle: return (String(localized: "Sync Now"), .blue, "refresh-cw")
            case .working(let t): return (t, .blue, "refresh-cw")
            case .upToDate: return (String(localized: "Up to date"), .green, "circle-check")
            case .needsSync: return (String(localized: "Sync needed"), .orange, "circle-alert")
            case .unreachable: return (String(localized: "Unreachable"), .red, "wifi-off")
            case .needsInstall: return (String(localized: "Setup needed"), .orange, "wrench")
            case .failed: return (String(localized: "Error"), .red, "octagon-x")
            }
        }()
        HStack(spacing: 6) {
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                LucideIcon(icon)
            }
            Text(text)
        }
        .font(.system(.callout, design: .rounded).weight(.semibold))
        .foregroundStyle(color)
        .lineLimit(1)
        .frame(minWidth: 104)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .glassCapsule(tint: color)
        .brightness(interactive && hovering ? 0.06 : 0)
        .animation(.easeInOut(duration: 0.14), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityValue(text)
    }
}

/// Which VPN a device has a profile for.
struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
    }
}

struct DeviceRow: View {
    @EnvironmentObject var m: Model
    let device: Device
    /// A wide list: Pause (or Resume) and Limit as buttons on the row, as on the website's demo.
    var roomy = false
    @State private var hovering = false

    /// "iPhone, OpenVPN Connect 3.7.4" / "TV (guessed from the name)"
    private var kindLine: String {
        let k = m.deviceKind(device.name)
        if let app = m.deviceApp(device.name), !m.deviceKindIsManual(device.name) { return String(localized: "\(k.label), \(app)") }
        if m.deviceKindIsManual(device.name) { return k.label }
        if k == .unknown { return String(localized: "Device type unknown") }
        return m.live?.devInfo[device.name] == nil ? String(localized: "\(k.label) (guessed from the name)") : k.label
    }

    /// Most devices have a profile for every VPN on the server; only the exceptions get a badge:
    /// "OpenVPN only", "no WireGuard", "no profile file".
    private var profileBadge: (text: String, color: Color)? {
        let has = [("OpenVPN", device.ovpn != nil), ("WireGuard", device.wg != nil)]
        // the VPNs this server offers: any device has a profile for it
        let offered = has.filter { kind in m.devices.contains { d in
            kind.0 == "OpenVPN" ? d.ovpn != nil : d.wg != nil } }
        let present = offered.filter { $0.1 }
        if present.isEmpty { return (String(localized: "no profile file"), .secondary) }
        if present.count == offered.count { return nil }
        if present.count == 1 { return (String(localized: "\(present[0].0) only"), .secondary) }
        let missing = offered.filter { !$0.1 }.map(\.0).joined(separator: listSep)
        return (String(localized: "no \(missing)"), .secondary)
    }

    @AppStorage("groupByPerson") private var groupByPerson = false
    private var offline: Bool { m.lastSnapshot != nil && !m.isOnline(device.name) }

    /// What Automatic would pick, ignoring the user's choice.
    private var autoKind: DeviceKind { DeviceKind.of(device.name, platform: m.live?.devInfo[device.name]?.platform) }

    var body: some View {
        HStack(spacing: 12) {
            if m.selecting {
                Toggle(isOn: Binding(
                    get: { m.selection.contains(device.name) },
                    set: { on in if on { m.selection.insert(device.name) } else { m.selection.remove(device.name) } })) {
                    Text(verbatim: device.name)        // (hidden; what VoiceOver says)
                }
                .toggleStyle(.checkbox).labelsHidden()
            }
            DeviceAvatar(name: device.name, online: m.lastSnapshot == nil ? nil : m.isOnline(device.name),
                         kind: m.deviceKind(device.name))
                .opacity(offline ? 0.6 : 1)
                .help(kindLine)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    DeviceTitle(name: device.name, label: m.deviceLabel(device.name), size: 14)
                        .opacity(offline ? 0.85 : 1)
                        .help(kindLine)
                        .accessibilityValue(kindLine)
                    // Most devices have both; only the exceptions are worth a badge.
                    if let b = profileBadge { Badge(text: b.text, color: b.color) }
                    if m.isPinned(device.name) { LucideIcon("star", size: 11, label: String(localized: "Pinned")).foregroundStyle(.yellow).help("Pinned") }
                    if let p = m.pauseInfo(device.name) { PausedBadge(info: p) }
                }
                LiveLine(name: device.name)
                if RulesLine.shown(device.name, m.usage, grouped: groupByPerson) {
                    // on one line when they fit, and never cut off
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { UsageLine(name: device.name); RulesLine(name: device.name) }
                        VStack(alignment: .leading, spacing: 4) { UsageLine(name: device.name); RulesLine(name: device.name) }
                    }
                } else {
                    UsageLine(name: device.name)
                }
                if let inUse = m.usage?.inUse[device.name] {
                    Text(inUse.label).font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                if let p = m.pauseInfo(device.name) {
                    HStack(spacing: 8) {
                        Text(p.label).font(.caption).foregroundStyle(.orange).lineLimit(1)
                        if p.reason != "expired", !roomy {       // only a later last day brings it back; (roomy: at the right)
                            Button("Resume") { Task { await m.resume(device.name, p) } }
                                .controlSize(.small).glassButton()
                                .disabled(m.busy)
                                .help(p.reason == "hours" ? "Give \(device.name) internet until its next hours begin" : "Give \(device.name) its internet back")
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            if m.isOnline(device.name) {
                // last 15 minutes: download above the line, upload below (same as Traffic and menu bar)
                Sparkline(history: m.deviceHistory(device.name), name: device.name, width: 88, height: 24)
                    .frame(width: 88)
                VStack(alignment: .trailing, spacing: 1) {
                    if let r = m.rates[device.name] {
                        Label(formatRate(r.down), lucide: "arrow-down", size: 10)
                        Label(formatRate(r.up), lucide: "arrow-up", size: 10).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .labelStyle(TightLabel())
                .lineLimit(1)
                .frame(width: 82, alignment: .trailing)     // the same columns in every row
                .help("Download and upload speed of this device")
            }
            if roomy && !m.selecting {
                HStack(spacing: 6) {
                    if let p = m.pauseInfo(device.name) {
                        if p.reason != "expired" {
                            Button("Resume") { Task { await m.resume(device.name, p) } }
                                .buttonStyle(ResumeButtonStyle())
                                .help(p.reason == "hours" ? "Give \(device.name) internet until its next hours begin" : "Give \(device.name) its internet back")
                        }
                    } else {
                        Button("Pause") { Task { await m.setPaused(device.name, true, server: m.server) } }
                            .glassButton()
                            .help("Cut \(device.name)'s internet on every VPN until you resume it")
                    }
                    Button("Limit") { m.limitTarget = LimitTarget(server: m.server, device: device.name) }
                        .glassButton()
                        .help("A daily or monthly data limit for \(device.name)")
                }
                .controlSize(.small)
                .disabled(m.busy)
                .frame(width: 128, alignment: .trailing)
            }
            if device.hasQR && !m.selecting {
                Button { m.qrDevice = device } label: {
                    LucideIcon("qr-code").foregroundStyle(hovering ? .primary : .secondary).frame(width: 28, height: 24).contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .help(device.realityQR != nil ? "Show the WireGuard and Reality QR codes to scan on a phone or TV" : "Show the WireGuard QR code to scan on a phone or TV")
                    .accessibilityLabel("Show QR code for \(device.name)")
            } else if !m.selecting {
                Color.clear.frame(width: 28, height: 24)
            }
            if !m.selecting {
                Menu {
                    if let u = device.ovpn { Button("Import OpenVPN Profile on This Mac") { m.importOnThisMac(u) } }
                    if let u = device.wg { Button("Import WireGuard Profile on This Mac") { m.importOnThisMac(u) } }
                    if let u = device.reality {
                        Button("Copy Reality Link") {
                            if let link = try? String(contentsOf: u, encoding: .utf8) {
                                Outside.copy(link.trimmingCharacters(in: .whitespacesAndNewlines))
                            }
                        }
                    }
                    ForEach(device.links, id: \.file) { l in
                        if l.addon == Device.amnezia {
                            Button("Show AmneziaWG Profile in Finder") { Outside.reveal([l.file]) }
                        } else {
                            Button("Copy \(portLabel(l.addon)) Link") {
                                if let link = try? String(contentsOf: l.file, encoding: .utf8) {
                                    Outside.copy(link.trimmingCharacters(in: .whitespacesAndNewlines))
                                }
                            }
                        }
                    }
                    Button("Subscription Address…") { m.subscriptionTarget = SubscriptionTarget(server: m.server, device: device.name) }
                    Button("One-Time Setup Link…") { m.open(.setupLink, device.name) }
                    if device.wg != nil, !AutoConnect.modes(m.deviceKind(device.name)).isEmpty {
                        Button("Connect Automatically…") { m.open(.auto, device.name) }
                    }
                    Button("Lost Device — Revoke & Re-issue…", role: .destructive) {
                        m.lostDeviceTarget = SubscriptionTarget(server: m.server, device: device.name)
                    }
                    if device.ovpn != nil || device.wg != nil {
                        Button("Make China-Direct Profiles…") { m.open(.split, device.name) }
                    }
                    Divider()
                    Button("Label…") { m.open(.label, device.name) }
                    Button("Person…") { m.open(.person, device.name) }
                    Menu("Device Type") {
                        Toggle("Automatic (\(autoKind.label))", isOn: Binding(
                            get: { !m.deviceKindIsManual(device.name) },
                            set: { if $0 { m.setDeviceKind(device.name, nil) } }))
                        Divider()
                        ForEach(DeviceKind.choices) { k in
                            Toggle(k.label, isOn: Binding(
                                get: { m.deviceKindIsManual(device.name) && m.deviceKind(device.name) == k },
                                set: { if $0 { m.setDeviceKind(device.name, k) } }))
                        }
                    }
                    Button(m.isPinned(device.name) ? "Unpin" : "Pin to Top") { m.togglePin(device.name) }
                    Divider()
                    LimitMenuItems(m: m, server: m.server, name: device.name)
                    Button("Speed Cap…") { m.open(.cap, device.name) }
                    Button("Internet Hours…") { m.open(.hours, device.name) }
                    Button("Places at Once…") { m.open(.places, device.name) }
                    Button("Choose Sites…") { m.open(.sites, device.name) }
                    Button("Two Servers in a Row…") { m.open(.two, device.name) }
                    if device.wg != nil { Button("Send to TV…") { m.open(.tv, device.name) } }
                    Divider()
                    Button("Last 24 Hours…") { m.reportTarget = ReportTarget(server: m.server, device: device.name) }
                    Button("Show in Finder") {
                        Outside.reveal([device.ovpn, device.wg, device.reality].compactMap { $0 } + device.links.map(\.file))
                    }
                    Divider()
                    Button("Replace Keys…") { m.confirmRekey = DevicesTarget(server: m.server, names: [device.name]) }
                        .disabled(m.busy)
                    Button("Remove Device…", role: .destructive) { m.confirmRemoval = DevicesTarget(server: m.server, names: [device.name]) }
                        .disabled(m.busy)
                } label: { LucideIcon("ellipsis", label: String(localized: "More for \(device.name)")).foregroundStyle(.secondary).frame(width: 22, height: 22) }
                    .fullLabelMenu()
                    .accessibilityLabel("More for \(device.name)")
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(Color.primary.opacity(hovering ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottom) { Hairline().padding(.horizontal, 6) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard m.selecting else { return }
            if m.selection.contains(device.name) { m.selection.remove(device.name) } else { m.selection.insert(device.name) }
        }
    }
}

struct QRSheet: View {
    let device: Device
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var pick = ""

    /// Every QR code the device has: WireGuard, Reality, then each add-on VPN.
    private var codes: [(key: String, label: String, qr: URL)] {
        var c: [(String, String, URL)] = []
        if let q = device.qr { c.append(("wireguard", "WireGuard", q)) }
        if let q = device.realityQR { c.append(("reality", "Reality", q)) }
        for l in device.links { if let q = l.qr { c.append((l.addon, portLabel(l.addon), q)) } }
        return c
    }
    private var current: (key: String, label: String, qr: URL)? { codes.first { $0.key == pick } ?? codes.first }
    /// Its AmneziaWG profile is for the stronger disguise, which only newer apps know.
    private var stronger: Bool { device.links.first { $0.addon == Device.amnezia }.map { ServerDisguise.isStronger(profile: (try? String(contentsOf: $0.file, encoding: .utf8)) ?? "") } ?? false }

    var body: some View {
        VStack(spacing: 14) {
            if codes.count > 1 {
                Picker("", selection: Binding(get: { current?.key ?? "" }, set: { pick = $0 })) {
                    ForEach(codes, id: \.key) { Text($0.label).tag($0.key) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 520)
            }
            Text(current?.key == "wireguard" ? String(localized: "Scan with the WireGuard app")
                 : current?.key == Device.amnezia ? (stronger ? String(localized: "Scan with \(ServerDisguise.app) or later") : String(localized: "Scan with the AmneziaWG app")) : String(localized: "Scan with V2Box, Streisand or Shadowrocket")).font(.system(.headline, design: .rounded))
            DeviceTitle(name: device.name, label: m.deviceLabel(device.name), size: 24, weight: .bold)
            if let qr = current?.qr, let img = NSImage(contentsOf: qr) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 320, height: 320)
                    .padding(14)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(10)
                    .glassPanel(24)
            }
            Text(current?.key == "wireguard" ? String(localized: "In WireGuard tap + → Create from QR code.\nThis code contains the device's private key; don't share it.")
                 : current?.key == Device.amnezia && stronger ? String(localized: "In AmneziaVPN tap + and scan the QR code.\nThis code contains the device's private key; don't share it.")
                 : current?.key == Device.amnezia ? String(localized: "In AmneziaWG tap + → Create from QR code.\nThis code contains the device's private key; don't share it.")
                 : current?.key == "reality" ? String(localized: "In V2Box or Streisand tap + → Scan QR code (VLESS + Reality).\nThis code lets anyone use the VPN as this device; don't share it.")
                 : String(localized: "In Shadowrocket, Streisand, V2Box or Hiddify tap + → Scan QR code (\(current?.label ?? "")).\nThis code lets anyone use the VPN as this device; don't share it."))
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).glassButton(prominent: true)
        }
        .padding(24)
        .glassSheet()
    }
}

// MARK: - Sheets

/// The devices a question is about, and the server they're on: another one can be chosen in the menu bar before it's answered.
struct DevicesTarget: Equatable { let server: String; let names: [String] }

/// A sheet about the server that was chosen when it opened, whichever is chosen while it's open.
struct OnServer<Sheet: View>: View {
    @State private var server: String
    private let sheet: (String) -> Sheet
    init(_ server: String, @ViewBuilder _ sheet: @escaping (String) -> Sheet) { _server = State(initialValue: server); self.sheet = sheet }
    var body: some View { sheet(server) }
}

struct AddDeviceSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    @State private var name = ""
    @State private var error: String?
    @State private var working = false

    private var problem: String? { name.isEmpty ? nil : nameProblem(name, existing: m.server == server ? m.deviceNames : []) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Device").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Creates a profile for every VPN on \(server) for one device, copies them to your Desktop and shows the WireGuard QR code.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Device name, e.g. laptop", text: $name)
                .textFieldStyle(.roundedBorder)
                .disabled(working)
                .onSubmit(create)
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working {
                    ProgressView().controlSize(.small)
                    Text(m.waitingText ?? String(localized: "Creating… about 10 seconds")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .glassButton(prominent: true)
                    .disabled(working || name.isEmpty || problem != nil)
            }
        }
        .padding(24)
        .frame(width: 440)
        .glassSheet()
    }

    private func create() {
        guard !working, !name.isEmpty, problem == nil else { return }
        working = true
        error = nil
        Task {
            let err = await m.changeDevices(adding: true, [name], on: server)
            working = false
            if let err { error = err } else {
                // only this sheet's own add shows the new device's QR code (a guest pass or a batch of one doesn't)
                if m.server == server { m.pendingQR = m.devices.first { $0.name == name && $0.hasQR } }
                dismiss()
            }
        }
    }
}

struct BatchAddSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    @State private var text = ""
    @State private var prefix = "device"
    @State private var start = 1
    @State private var count = 5
    @State private var error: String?
    @State private var working = false

    private var names: [String] { parseNames(text) }
    private var problems: [String] {
        var seen = Set<String>(), out: [String] = []
        for n in names {
            if seen.contains(n.lowercased()) { out.append(String(localized: "“\(n)” is listed twice.")) }
            seen.insert(n.lowercased())
            if let p = nameProblem(n, existing: m.server == server ? m.deviceNames : []) { out.append(p) }
        }
        if names.count > 50 { out.append(String(localized: "At most 50 devices at a time.")) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Batch Add Devices").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("One name per line, or separated by commas or spaces. Each device gets a profile for every VPN on \(server).")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Generate").font(.callout)
                    TextField("prefix", text: $prefix).textFieldStyle(.roundedBorder).frame(width: 110)
                    Text("from").font(.callout)
                    TextField("", value: $start, format: .number).textFieldStyle(.roundedBorder).frame(width: 50)
                    Text("count").font(.callout)
                    Stepper(value: $count, in: 1...50) { Text("\(count)").monospacedDigit().frame(width: 24) }
                    Spacer()
                    Button("Fill") { fill() }.disabled(working || prefix.isEmpty)
                }
                .disabled(working)
                Text(previewOfGenerator).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .glassPanel(16)

            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(height: 150)
                .scrollContentBackground(.hidden)
                .padding(8)
                .glassPanel(14)
                .disabled(working)

            VStack(alignment: .leading, spacing: 3) {
                Text(namesSummary)
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(Array(problems.prefix(4).enumerated()), id: \.offset) { _, p in
                    Text(p).font(.caption).foregroundStyle(.red)
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }

            HStack {
                if working, let t = m.waitingText {
                    ProgressView().controlSize(.small)
                    Text(t).font(.caption).foregroundStyle(.secondary)
                } else if working, case .working(let t) = m.status {
                    ProgressView().controlSize(.small)
                    Text("\(t) (~10 s each)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button(names.count == 1 ? String(localized: "Create 1 Device") : String(localized: "Create \(names.count) Devices"), action: create)
                    .keyboardShortcut(.defaultAction)
                    .glassButton(prominent: true)
                    .disabled(working || names.isEmpty || !problems.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .glassSheet()
    }

    private var namesSummary: String {
        if names.isEmpty { return String(localized: "No names yet.") }
        let list = names.prefix(12).joined(separator: listSep) + (names.count > 12 ? ", …" : "")
        return names.count == 1 ? String(localized: "1 device: \(list)") : String(localized: "\(names.count) devices: \(list)")
    }

    private var generated: [String] {
        let first = min(max(start, 0), 999_999)       // (any number can be typed; a name has 15 characters)
        return (0..<count).map { "\(prefix)\(first + $0)" }
    }
    private var previewOfGenerator: String {
        let g = generated
        return g.count <= 3 ? g.joined(separator: listSep) : "\(g[0]), \(g[1]), … \(g[g.count - 1])"
    }

    private func fill() {
        let existing = names
        let add = generated.filter { !existing.contains($0) }
        text = (existing + add).joined(separator: "\n")
    }

    private func create() {
        guard !working, !names.isEmpty, problems.isEmpty else { return }
        working = true
        error = nil
        let list = names
        Task {
            let err = await m.changeDevices(adding: true, list, on: server)
            working = false
            if let err { error = err } else { dismiss() }
        }
    }
}

// MARK: - Main window

enum MainTab: Hashable { case devices, traffic, activity }

struct ContentView: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var theme
    /// Devices tab: show only devices with a usage limit or a pause.
    @State private var limitedOnly = ProcessInfo.processInfo.environment["VPNSYNC_LIMITED_ONLY"] != nil
    /// Starting tab (test hook VPNSYNC_TAB=traffic|activity, for screenshots).
    @State private var tab: MainTab = {
        switch ProcessInfo.processInfo.environment["VPNSYNC_TAB"] {
        case "traffic": return .traffic
        case "activity": return .activity
        default: return .devices
        }
    }()
    @State private var showDetails = false
    /// How tall the rows of a short device list are, as last measured (the list is made that tall).
    @State private var rowsHeight: CGFloat = 0
    @AppStorage("groupByPerson") private var groupByPerson = false
    @ObservedObject private var lock = AppLock.shared
    /// The window's width: what is laid out beside what follows it.
    @State private var width: CGFloat = 700

    static let sideWidth: CGFloat = 280
    /// Activity in a column beside the devices when the window has the room (its own tab stays, with more in it).
    private var sideActivity: Bool { width >= 980 && tab == .devices && !m.server.isEmpty }
    /// Pause and Limit on every row when the list is wide enough for them.
    private var roomyRows: Bool { width - (sideActivity ? Self.sideWidth + 1 : 0) >= 800 }

    /// The window under its title bar: the server, then the tabs and what the chosen one shows, with Activity in a
    /// column at the right when there is room.
    private var layout: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            VStack(alignment: .leading, spacing: 14) {
                header
                hints
                #if VPNSYNC_TUNNEL
                ThisMacCard()
                #endif
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Hairline()
            // (the Activity column is laid over room kept for it at the right, not a stack's second child: a stack measures each
            // child several times to share its width out, which the list with its own stacks inside is slow to answer)
            VStack(alignment: .leading, spacing: 12) {
                devicesSection
                DisclosureGroup(isExpanded: $showDetails) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            Text(m.log.isEmpty ? String(localized: "No output yet.") : m.log)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .id("log")
                        }
                        .frame(height: 130)
                        .glassPanel(14)
                        .onChange(of: m.log) { proxy.scrollTo("log", anchor: .bottom) }
                    }
                } label: {
                    Text("Command output").font(.system(.callout, design: .rounded).weight(.medium)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 16)
            .padding(.trailing, sideActivity ? Self.sideWidth + 1 : 0)
            .overlay(alignment: .trailing) {
                if sideActivity {
                    HStack(spacing: 0) {
                        Hairline(vertical: true)
                        ActivityView(side: true).frame(width: Self.sideWidth)
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder private var titleBar: some ToolbarContent {
        // (not while locked: what's in the title bar isn't under the lock's cover)
        if !lock.locked {
            if #available(macOS 26.0, *) {
                // (macOS 26 puts glass behind toolbar items and packs them at the left: neither here)
                ToolbarItem(placement: .navigation) { serverPills }.sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.flexible)
                ToolbarItem(placement: .primaryAction) { HStack(spacing: 10) { titleBarActions } }.sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) { serverPills }
                ToolbarItem(placement: .primaryAction) { HStack(spacing: 10) { titleBarActions } }
            }
        }
    }

    /// The window with its title bar and the devices' sheets. (The window's modifiers are in two parts, here and in
    /// `body`: as one chain, Xcode 26's compiler gives up on type-checking it.)
    private var windowWithSheets: some View {
        layout
        .frame(minWidth: 660, minHeight: 720)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; LayoutTrace.width($0) }
        .toolbar { titleBar }
        .task {
            // test hook VPNSYNC_TAB: apply again once the window is up (the initial value isn't always used)
            switch ProcessInfo.processInfo.environment["VPNSYNC_TAB"] {
            case "traffic": tab = .traffic
            case "activity": tab = .activity
            default: break
            }
            if m.server.isEmpty { m.showAddServer = true; return }
            await m.check()
            if m.monitoring { m.startMonitoring() }
        }
        .sheet(item: $m.qrDevice) { QRSheet(device: $0).environmentObject(m) }
        .sheet(item: $m.subscriptionTarget) { SubscriptionSheet(target: $0).environmentObject(m) }
        .sheet(item: $m.lostDeviceTarget) { LostDeviceSheet(server: $0.server, device: $0.device).environmentObject(m) }
        // on its own view: many .sheet modifiers on one view don't all present
        .background(Color.clear.sheet(item: $m.limitTarget) { LimitSheet(target: $0).environmentObject(m) })
        .background(Color.clear.sheet(item: $m.portsTarget) { ChangePortsSheet(server: $0.server).environmentObject(m) })
        .background(Color.clear.sheet(item: $m.addonsTarget) { AddonsSheet(server: $0.server).environmentObject(m) })
        .background(Color.clear.sheet(item: $m.reportTarget) { ReportSheet(target: $0).environmentObject(m) })
        .background(Color.clear.sheet(item: $m.deviceSheet) { DeviceSheet(target: $0).environmentObject(m) })
        .background(Color.clear.sheet(item: $m.toolSheet) { sheet in
            switch sheet {
            case .doctor: DoctorSheet().environmentObject(m)
            case .history: HistorySheet().environmentObject(m)
            case .reference: ReferenceSheet().environmentObject(m)
            }
        })
    }

    var body: some View {
        let _ = LayoutTrace.body()
        windowWithSheets
        .background(Color.clear.alert("Replace the keys of “\(m.confirmRekey.map { m.fullTitle($0.names[0], server: $0.server) } ?? "")”?", isPresented: Binding(
            get: { m.confirmRekey != nil }, set: { if !$0 { m.confirmRekey = nil } }), presenting: m.confirmRekey) { t in
            Button("Replace Keys", role: .destructive) { Task { await m.rekey(t.names[0], on: t.server) } }
            Button("Cancel", role: .cancel) {}
        } message: { t in
            Text("\(t.names[0]) gets new keys on every VPN on \(t.server). Its old profile, links, subscription address and setup link stop working at once, everywhere, and can't be brought back. The device is offline until it gets its new profile. Its data, limits and other settings stay.")
                #if VPNSYNC_TUNNEL
                .adding(isDemo ? nil : ThisDevice.shared.blockLifts(m.linkServers(), server: t.server, devices: t.names))
                #endif
        })
        .background(Color.clear.alert(m.removalProblem?.server ?? "", isPresented: Binding(
            get: { m.removalProblem != nil }, set: { if !$0 { m.removalProblem = nil } }), presenting: m.removalProblem) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0.why) })
        // demo mode only (VPNSYNC_HOME): switch tabs from outside, for screenshots without clicking
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("local.vpnsync.demo.tab"))) { n in
            guard isDemo, let t = n.object as? String else { return }
            switch t { case "traffic": tab = .traffic; case "activity": tab = .activity; default: tab = .devices }
        }
        .alert(serviceTitle, isPresented: Binding(
            get: { m.confirmService != nil },
            set: { if !$0 { m.confirmService = nil } }), presenting: m.confirmService) { a in
            Button(serviceButton(a), role: .destructive) {
                Task { await m.runService(a) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { a in
            Text(serviceMessage(a))
        }
        // One sheet slot for the server sheets: several .sheet modifiers on one view aren't all
        // presented reliably on macOS.
        .sheet(item: serverSheet) { sheet in
            switch sheet {
            case .servers: ServerListSheet(roomy: width >= 780).environmentObject(m)
            case .addServer: AddServerSheet().environmentObject(m)
            case .edit(let n): EditServerSheet(name: n).environmentObject(m)
            case .install(let n): InstallSheet(name: n).environmentObject(m)
            }
        }
        .alert(removalTitle, isPresented: Binding(
            get: { m.confirmRemoval != nil },
            set: { if !$0 { m.confirmRemoval = nil } }), presenting: m.confirmRemoval) { t in
            Button(t.names.count == 1 ? "Remove" : "Remove \(t.names.count) Devices", role: .destructive) {
                Task { await m.removeDevices(t.names, on: t.server) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { t in
            Text("\(t.names.joined(separator: listSep)) will stop working right away on every VPN. Revoking the OpenVPN certificate can't be undone; the profile files are kept in a backup on the server.")
                #if VPNSYNC_TUNNEL
                .adding(isDemo ? nil : ThisDevice.shared.blockStays(m.linkServers(), server: t.server, devices: t.names))
                #endif
        }
    }

    /// What the button that goes ahead with a service action says.
    private func serviceButton(_ a: ServiceAction) -> LocalizedStringKey {
        if a.vpn == "staticip" { return "Make IP Static" }
        if a.vpn == "instance" { return a.action == "restart" ? "Restart Server" : "Stop Server" }
        return a.action == "reboot" ? "Reboot" : a.action == "stop" ? "Stop" : "Restart"
    }

    enum ServerSheet: Identifiable {
        case servers, addServer, edit(String), install(String)
        var id: String {
            switch self {
            case .servers: return "servers"
            case .addServer: return "add"
            case .edit(let n): return "edit/\(n)"
            case .install(let n): return "install/\(n)"
            }
        }
    }

    private var serverSheet: Binding<ServerSheet?> {
        Binding(get: {
            if m.showServers { return .servers }
            if m.showAddServer { return .addServer }
            if let n = m.editServer { return .edit(n) }
            if let n = m.installServer { return .install(n) }
            return nil
        }, set: { new in
            if new == nil { m.showServers = false; m.showAddServer = false; m.editServer = nil; m.installServer = nil }
        })
    }

    private var serviceTitle: String {
        guard let a = m.confirmService else { return "" }
        if a.action == "reboot" { return String(localized: "Reboot \(a.server)?") }
        if a.vpn == "instance", a.action == "restart" { return String(localized: "Restart the server \(a.server)?") }
        if a.vpn == "instance" { return String(localized: "Stop the server \(a.server)?") }
        if a.vpn == "staticip" { return String(localized: "Give \(a.server) a static IP?") }
        return a.action == "stop" ? String(localized: "Stop \(a.vpnLabel) on \(a.server)?") : String(localized: "Restart \(a.vpnLabel) on \(a.server)?")
    }

    private func serviceMessage(_ a: ServiceAction) -> String {
        let text = serviceText(a)
        guard a.vpn == "staticip", let plan = m.servicePlan else { return text }
        return text + "\n\n" + String(localized: "Asked of \(m.providerLabel(a.server)) just now: \(plan).")
    }

    /// What a new address after a start means for the devices: with dynamic DNS (vpn-sync keeps its name next to the
    /// server's settings), those whose profiles have the name follow it.
    private func newAddressText(_ s: String) -> String {
        // (the file has the name, and " own" after it when it is a name of the owner's own, which nothing moves)
        let kept = ((try? String(contentsOf: configDir.appendingPathComponent("\(s).ddns-host"), encoding: .utf8)) ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if let host = kept.first, kept.dropFirst().first == "own" {
            return String(localized: "Without a static IP it gets a new address when it starts. \(host) is a name of your own: point it at the new address where you keep your DNS, and devices connect again.")
        }
        if let host = kept.first {
            return String(localized: "Without a static IP it gets a new address when it starts. Dynamic DNS moves \(host) to it, so devices whose profiles have that name follow by themselves.")
        }
        return String(localized: "Without a static IP it gets a new address when it starts: VPN Sync finds it and updates the profiles, but phones and TVs need their WireGuard profiles again. A Lightsail static IP avoids this.")
    }

    private func serviceText(_ a: ServiceAction) -> String {
        let mac = String(localized: "If this Mac is connected through it, it loses internet until the VPN is back (or you disconnect the VPN app).")
        if a.vpn == "staticip" {
            return String(localized: "Lightsail attaches a static IP to \(a.server). Its address changes once, now, and then stays the same when the server is stopped and started. A static IP is free while it's attached. Every device is disconnected until it gets its new profile: VPN Sync updates the Desktop folder and OpenVPN Connect, phones and TVs need the new QR code or file.") + " " + mac
        }
        if a.vpn == "instance", a.action == "restart", !m.isLightsail(a.server) {
            return String(localized: "\(m.providerLabel(a.server)) shuts it down and starts it again; when it hasn't stopped within 2 minutes, its power is cut. Every device on it is disconnected for a few minutes, and an update that is being installed is interrupted. Keep VPN Sync open until it's back. Its address stays the same. \(mac)")
        }
        if a.vpn == "instance", !m.isLightsail(a.server) {
            let label = m.providerLabel(a.server)
            return String(localized: "The \(label) server is shut down: every device is disconnected, and nothing reconnects until you start it again (Power → Start Server). Its address stays the same. \(mac)")
        }
        if a.vpn == "instance", a.action == "restart" {
            let ip = m.instanceStates[a.server]?.staticIP == true
                ? String(localized: "Its static IP stays the same.")
                : newAddressText(a.server)
            return String(localized: "Lightsail stops it and starts it again. Every device on it is disconnected for a few minutes, and an update that is being installed is interrupted. Keep VPN Sync open until it's back. \(ip) \(mac)")
        }
        if a.vpn == "instance" {
            let st = m.instanceStates[a.server]
            let ip = st?.staticIP == true
                ? String(localized: "Its static IP stays the same.")
                : newAddressText(a.server)
            return String(localized: "The Lightsail instance is shut down: every device is disconnected, and nothing reconnects until you start it again (Power → Start Server). \(ip) \(mac)")
        }
        if m.addons.contains(where: { $0.id == a.vpn && !$0.isVPN }) {
            return a.action == "stop" ? String(localized: "\(a.vpnLabel) stops until you start it again, or the server reboots. The VPNs go on.")
                                      : String(localized: "\(a.vpnLabel) is stopped and started again. The VPNs go on.")
        }
        switch a.action {
        case "reboot":
            return String(localized: "Every device on \(a.server) is disconnected for about a minute while it restarts. The IP address stays the same. \(mac)")
        case "stop":
            return String(localized: "Every device connected through \(a.vpnLabel) is disconnected and can't reconnect until you start it again. It also starts again automatically if the server reboots. \(mac)")
        default:
            return String(localized: "Devices connected through \(a.vpnLabel) drop for a few seconds and then reconnect on their own.")
        }
    }

    private var removalTitle: String {
        guard let t = m.confirmRemoval else { return "" }
        let names = t.names
        return names.count == 1 ? String(localized: "Remove “\(m.fullTitle(names[0], server: t.server))”?") : String(localized: "Remove \(names.count) devices?")
    }

    /// The servers, in the title bar beside the window's buttons: a pill each while they fit there, else the chosen
    /// one with the others in its menu. (One server needs neither: its name is right below.)
    @ViewBuilder private var serverPills: some View {
        if m.servers.count > 1 {
            let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let need = m.servers.reduce(CGFloat(6)) { $0 + ($1 as NSString).size(withAttributes: [.font: font]).width + 28 }
            if need <= width - 470 {
                PillTabs(items: m.servers.map { (id: $0, title: $0) },
                         selection: Binding(get: { m.server }, set: { if $0 != m.server { m.selectServer($0) } }))
                    .disabled(m.busy)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Servers")
            } else {
                Menu {
                    ForEach(m.servers, id: \.self) { s in
                        Toggle(s, isOn: Binding(get: { s == m.server }, set: { if $0 { m.selectServer(s) } }))
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(m.server).lineLimit(1)
                        LucideIcon("chevron-down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    }
                }
                .pillMenu()
                .disabled(m.busy)
                .help("Switch server")
            }
        }
    }

    /// The right of the title bar: Settings, the state of the profiles (press it to sync), Add Device.
    @ViewBuilder private var titleBarActions: some View {
        SettingsButton()
        Button { Task { await m.sync() } } label: {
            StatusPill(status: m.waitingText.map(SyncStatus.working) ?? m.status, busy: m.busy || m.waitingText != nil, interactive: !m.busy && !m.server.isEmpty)
        }
        .buttonStyle(.plain)
        .disabled(m.busy || m.server.isEmpty)
        .keyboardShortcut("r", modifiers: .command)
        .help("Updates the profiles for a new IP on the server, then copies every profile to your Desktop and updates OpenVPN Connect.")
        .accessibilityLabel("Sync Now")
        .contextMenu {
            Button("Sync Now") { Task { await m.sync() } }
            Button("Check") { Task { await m.check() } }
        }
        Button { m.showAddDevice = true } label: { Label("Add Device", lucide: "plus").labelStyle(.titleAndIcon).fixedSize() }
            .glassButton(prominent: true)
            .disabled(m.server.isEmpty || m.busy || m.selecting)
    }

    /// Who is online, the server's name with the button for the list of servers (the servers themselves are in the title
    /// bar), and its address.
    private var identity: some View {
        HStack(alignment: .center, spacing: 16) {
            SignalOrb(count: m.lastSnapshot == nil ? nil : m.onlineCount, live: m.liveState == .live, size: 66)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    if m.servers.isEmpty {
                        Text("No servers yet").font(.system(size: 22, weight: .bold))
                    } else {
                        Text(m.server).font(.system(size: 22, weight: .bold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Button { m.showServers = true } label: { LucideIcon("server", label: String(localized: "Manage servers")) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Manage servers")
                        .accessibilityLabel("Manage servers")
                    UpkeepBadge(server: m.server) { tab = .traffic }
                }
                HStack(spacing: 6) {
                    Text(m.serverIP ?? m.lastIP ?? String(localized: "No address yet"))
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if let ip = m.serverIP ?? m.lastIP {
                        Button {
                            Outside.copy(ip)
                        } label: { LucideIcon("copy", label: String(localized: "Copy IP")).font(.caption) }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Copy IP")
                    }
                    if let d = m.lastSynced {
                        Text("Synced \(d.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                            .padding(.leading, 4)
                    }
                }
            }
        }
    }

    /// Flat on the backdrop: the server at the left and, when there's room for them beside it, its VPNs at the right
    /// (as on the website's demo); in a narrower window they go under it.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 24) {
                identity
                Spacer(minLength: 0)
                if !m.server.isEmpty { ServicesBar(inline: true) }
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 0) { identity; Spacer(minLength: 0) }
                if !m.server.isEmpty { ServicesBar() }
            }
        }
    }

    /// Asks for an address only when the server can't be found on its own.
    private var manualIPField: some View {
        HStack(spacing: 8) {
            TextField("Current IP, e.g. 203.0.113.10", text: $m.manualIP)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .onSubmit { Task { await m.sync() } }
            Button("Sync with This IP") { Task { await m.sync() } }
                .glassButton(prominent: true)
                .disabled(m.busy || !isIPv4(m.manualIP.trimmingCharacters(in: .whitespaces)))
        }
    }

    @ViewBuilder private var hints: some View {
        StoppedBanner(server: m.server)
        ReachBanner(server: m.server)
        switch m.status {
        case .unreachable where m.instanceStates[m.server]?.isRunning == false:
            EmptyView()          // the banner above says that it's stopped
        case .unreachable where m.runsAtSameAddress(m.server):
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(m.server) is running but doesn't answer.")
                        .font(.system(.callout, design: .rounded).weight(.semibold))
                    Text("Its address is the same, so no profile has to change. It may be overloaded or still starting, or this network blocks SSH. VPN Sync keeps trying. If nobody can use it after some minutes, restart it.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Restart Server…") { m.confirmService = ServiceAction(server: m.server, vpn: "instance", action: "restart") }
                    .glassButton().disabled(m.busy)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(16, tint: .orange)
        case .unreachable:
            VStack(alignment: .leading, spacing: 8) {
                Text("Can't reach \(m.server). Its IP has probably changed.")
                    .font(.system(.callout, design: .rounded).weight(.semibold))
                Text(m.provider(m.server).map { $0 != .lightsail } == true
                     ? String(localized: "Enter its current public IP from \(m.providerLabel(m.server))'s console. With its \(m.providerLabel(m.server)) token or key saved (Settings → Cloud), VPN Sync asks for it on its own. If this Mac is connected to \(m.server)'s VPN, disconnect it first.")
                     : String(localized: "Enter its current public IP from your provider's console. With Lightsail access set up, VPN Sync finds new IPs on its own. If this Mac is connected to \(m.server)'s VPN, disconnect it first."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                manualIPField
                HStack(spacing: 14) {
                    if let url = m.consoleURL {
                        Link(m.isLightsail(m.server) ? String(localized: "Open Lightsail console") : String(localized: "Open \(m.providerLabel(m.server)) console"), destination: url)
                    }
                    Button("Edit Server…") { m.editServer = m.server }.buttonStyle(.link)
                    if m.consoleURL != nil {
                        SettingsLink { Text(m.isLightsail(m.server) ? String(localized: "Set Up Lightsail Access…") : String(localized: "Set Up \(m.providerLabel(m.server)) Access…")) }.buttonStyle(.link)
                    }
                }
                .font(.callout)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(16, tint: .red)
        case .needsInstall:
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(m.server) isn't set up for VPN Sync yet.").font(.system(.callout, design: .rounded).weight(.semibold))
                    Text("Installs the server tools, plus OpenVPN and WireGuard if they're missing. Existing setups are kept.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Set Up…") { m.installServer = m.server }.glassButton(prominent: true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(16, tint: .orange)
        case .needsSync:
            VStack(alignment: .leading, spacing: 4) {
                Text(m.notices.isEmpty ? "The server's IP changed. Sync to update the profiles on your Desktop."
                                       : "The profiles on your Desktop are out of date. Sync to update them.")
                    .font(.callout.weight(.semibold))
                ForEach(m.notices, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
            }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel(16, tint: .orange)
        case .failed(let msg):
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(msg).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    ForEach(m.notices, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
                CloseNoticeButton { m.status = .idle; m.notices = [] }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(16, tint: .red)
        default:
            if !m.notices.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(m.notices, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer(minLength: 0)
                    CloseNoticeButton { m.notices = [] }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel(16, tint: theme.online)
            }
        }
    }

    @ViewBuilder private var deviceToolbar: some View {
        HStack(spacing: 8) {
            if m.selecting {
                // the hint on one line when there's room, else none (the buttons are never squeezed;
                // Remove says how many)
                ViewThatFits(in: .horizontal) {
                    Text(m.selection.isEmpty ? "Select devices to remove" : "\(m.selection.count) selected")
                        .font(.callout.weight(.medium)).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                // (every row has a box: devices only seen live too)
                Button(m.selection.count == rows.count ? "Select None" : "Select All") {
                    m.selection = m.selection.count == rows.count ? [] : Set(rows.map(\.name))
                }
                .fixedSize()
                .glassButton()
                Button("Cancel") { m.selecting = false; m.selection = [] }
                    .fixedSize()
                    .glassButton()
                Button(role: .destructive) {
                    m.confirmRemoval = DevicesTarget(server: m.server, names: rows.map(\.name).filter { m.selection.contains($0) })
                } label: {
                    Label("Remove \(m.selection.count)…", lucide: "trash-2").fixedSize()
                }
                .glassButton(prominent: true, danger: true)
                .disabled(m.selection.isEmpty || m.busy)
            } else {
                moreMenu        // (Add Device is in the title bar)
            }
        }
        .disabled(m.server.isEmpty || (m.busy && !m.selecting))
    }

    /// Devices with profile files, plus devices only seen live; online ones first.
    private var rows: [Device] {
        let known = Set(m.devices.map(\.name))
        let extra = m.allDeviceNames.filter { !known.contains($0) }.map { Device(name: $0) }
        let all = m.devices + extra
        let pinned = all.filter { m.isPinned($0.name) }, rest = all.filter { !m.isPinned($0.name) }
        guard m.lastSnapshot != nil else { return pinned + rest }
        return pinned + rest.filter { m.isOnline($0.name) } + rest.filter { !m.isOnline($0.name) }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                PillTabs(items: [(id: MainTab.devices, title: String(localized: "Devices")),
                                 (id: MainTab.traffic, title: String(localized: "Traffic")),
                                 (id: MainTab.activity, title: m.activityCount == 0 ? String(localized: "Activity") : String(localized: "Activity (\(m.activityCount))"))],
                         selection: $tab)
                    .fixedSize()
                Spacer()
                LiveToggle()
                if tab == .devices { deviceToolbar }
            }
            switch tab {
            case .traffic:
                TrafficView().frame(maxHeight: .infinity)
            case .activity:
                ActivityView(tall: true)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .devices:
                devicesList
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $m.showAddDevice, onDismiss: {
            if let p = m.pendingQR { m.pendingQR = nil; m.qrDevice = p }
        }) { OnServer(m.server) { AddDeviceSheet(server: $0) }.environmentObject(m) }
        .sheet(isPresented: $m.showBatchAdd) { OnServer(m.server) { BatchAddSheet(server: $0) }.environmentObject(m) }
        .sheet(isPresented: $m.showGuestPass) { OnServer(m.server) { GuestPassSheet(server: $0) }.environmentObject(m) }
        .sheet(isPresented: $m.showMultiLinks) { MultiServerLinksSheet().environmentObject(m) }
        .sheet(isPresented: $m.showFleet) { FleetSheet().environmentObject(m) }
        .sheet(isPresented: $m.showRestore) { RestoreSheet().environmentObject(m) }
        .sheet(isPresented: $m.showProvision) { ProvisionSheet().environmentObject(m) }
        .sheet(isPresented: $m.showProtection) { ProtectionSheet().environmentObject(m) }
        .sheet(isPresented: $m.showPrivacy) { OnServer(m.server) { PrivacySheet(server: $0) }.environmentObject(m) }
        .sheet(isPresented: $m.showHome) { OnServer(m.server) { HomeSheet(server: $0) }.environmentObject(m) }
        .sheet(isPresented: $m.showDisguise) { OnServer(m.server) { DisguiseSheet(server: $0) }.environmentObject(m) }
    }

    /// Devices on the selected server with a usage limit or a pause.
    private var limitNames: Set<String> {
        guard let u = m.usage else { return [] }
        return Set(u.limits.keys).union(u.paused.keys)
    }

    /// The list as shown: everything, or only limited and paused devices.
    private var visibleRows: [Device] {
        let names = limitNames
        guard limitedOnly, !names.isEmpty else { return rows }
        return rows.filter { names.contains($0.name) }
    }

    /// "2 usage limits, 1 paused, 1 at 80% or more" (the warning level) over the device list, with a filter.
    @ViewBuilder private var limitBar: some View {
        if let u = m.usage, !limitNames.isEmpty, !m.selecting {
            let attn = u.limitAttention(warn: usageWarnFraction)
            let totalLimits = u.limits.count + u.personLimits.count
            let parts = [totalLimits == 0 ? nil : (totalLimits == 1 ? String(localized: "1 usage limit") : String(localized: "\(totalLimits) usage limits")),
                         attn.paused == 0 ? nil : String(localized: "\(attn.paused) paused"),
                         attn.near == 0 ? nil : String(localized: "\(attn.near) at \(m.warnAt)% or more")].compactMap { $0 }
            HStack(spacing: 8) {
                LucideIcon("gauge", size: 13)
                    .foregroundStyle(attn.paused == 0 && attn.near == 0 ? Color.secondary : Color.orange)
                Text(parts.joined(separator: clauseSep)).font(.callout).monospacedDigit()
                Spacer(minLength: 8)
                Button(limitedOnly ? "Show All Devices" : "Show Only These") {
                    withAnimation(.snappy) { limitedOnly.toggle() }
                }
                .controlSize(.small).glassButton()
                .help(limitedOnly ? "Show every device on \(m.server)" : "Show only devices with a usage limit or a pause")
            }
            .padding(.horizontal, 6).padding(.top, 4).padding(.bottom, 4)
        }
    }

    /// The rows, under their people when they're grouped (each person's in the list's own order).
    @ViewBuilder private var deviceRows: some View {
        if groupByPerson, let u = m.usage, !u.person.isEmpty {
            ForEach(u.people, id: \.name) { p in
                let mine = visibleRows.filter { u.person[$0.name] == p.name }
                if !mine.isEmpty {
                    PersonHeader(person: p.name)
                    ForEach(mine) { d in DeviceRow(device: d, roomy: roomyRows) }
                }
            }
            let others = visibleRows.filter { u.person[$0.name] == nil }
            if !others.isEmpty {
                PersonHeader(person: nil)
                ForEach(others) { d in DeviceRow(device: d, roomy: roomyRows) }
            }
        } else {
            let list = visibleRows
            let pinned = list.filter { m.isPinned($0.name) }, rest = list.filter { !m.isPinned($0.name) }
            let groups: [(id: String, title: LocalizedStringKey, rows: [Device])] =
                [("pinned", "Pinned", pinned), ("online", "Online", rest.filter { m.isOnline($0.name) }),
                 ("offline", "Offline", rest.filter { !m.isOnline($0.name) })].filter { !$0.2.isEmpty }
            if m.lastSnapshot == nil || groups.count < 2 {
                ForEach(list) { d in DeviceRow(device: d, roomy: roomyRows) }
            } else {
                ForEach(groups, id: \.id) { g in
                    RowsHeader(title: g.title, count: g.rows.count)
                    ForEach(g.rows) { d in DeviceRow(device: d, roomy: roomyRows) }
                }
            }
        }
    }

    /// The rarer things: several devices at once, guest pass, people, the folder.
    private var moreMenu: some View {
        Menu {
            Button("Guest Pass…") { m.showGuestPass = true }
            Button("Batch Add…") { m.showBatchAdd = true }
            Button("Batch Remove…") { m.selection = []; m.selecting = true }
                .disabled(rows.isEmpty)
            Divider()
            PeopleMenuItems()
            if let f = m.folder {
                Divider()
                Button("Open Folder") { Outside.open(f) }
            }
        } label: { LucideIcon("ellipsis", label: String(localized: "More")) }
            .pillMenu()
            .help("Add or remove several devices, people, the profiles' folder")
            .accessibilityLabel("More")
    }

    @ViewBuilder private var devicesList: some View {
        VStack(spacing: 0) {
            limitBar
            Group {
                if m.desktopWaiting {
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for permission to read your Desktop folder.").font(.callout.weight(.medium))
                        Text("Click Allow in the macOS prompt, or turn it on in System Settings → Privacy & Security → Files and Folders → VPN Sync.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, minHeight: 140)
                } else if rows.isEmpty {
                    VStack(spacing: 10) {
                        Text(m.folder == nil ? "No profiles on your Desktop yet." : "No devices on \(m.server) yet.")
                            .font(.system(.body, design: .rounded).weight(.medium))
                        Button(m.folder == nil ? "Sync Now" : "Add a Device") {
                            if m.folder == nil { Task { await m.sync() } } else { m.showAddDevice = true }
                        }
                        .glassButton(prominent: true)
                        .disabled(m.server.isEmpty || m.busy)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)
                } else if visibleRows.count <= 7 {
                    // A short list hugs its rows, and scrolls when it doesn't fit (a banner above, or a short window). (It is as tall
                    // as its rows were last measured, not "whichever fits": for that the rows were all measured again every time a
                    // stack above asked how tall the list could be, and on macOS 26 the window stopped answering.)
                    ScrollView {
                        VStack(spacing: 0) { deviceRows }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { rowsHeight = $0 }
                    }
                    .scrollFade()
                    .frame(maxHeight: rowsHeight > 0 ? rowsHeight : .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) { deviceRows }
                    }
                    .scrollFade()
                    .frame(maxHeight: .infinity)
                }
            }
        }
    }
}

/// "Online 4" over a part of the device list.
struct RowsHeader: View {
    let title: LocalizedStringKey
    let count: Int
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Text(verbatim: "\(count)").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.top, 14).padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Stay running in the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            lookActiveIfRequested()
            AppLock.shared.start()           // (locked from the start when the lock is on)
            #if VPNSYNC_TUNNEL
            ThisDevice.begin()
            #endif
            Notifier.shared.setup()
            // Device locations: load the offline country table; fetch it once if it's missing.
            GeoDB.shared.load { Model.shared?.objectWillChange.send() }
            if let m = Model.shared { GeoDB.shared.keepFresh(m); m.keepVersionFresh() }   // monthly, automatically; and a look for a newer VPN Sync once a day
            if Model.shared?.notify ?? true { Notifier.shared.requestPermission() }  // macOS asks only once
            if let m = Model.shared { openPanelPreviewIfRequested(m); openSheetPreviewIfRequested(m) }
        }
    }
    @MainActor static var relaunchOnTerminate = false
    /// Quitting mid-operation would cut a sync, add or remove off halfway: ask first. This covers
    /// ⌘Q, the menu bar's Quit and Settings' language restart.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard MainActor.assumeIsolated({ Model.shared?.operationRunning ?? false }) else { return .terminateNow }
        let a = NSAlert()
        a.messageText = String(localized: "Quit while VPN Sync is working?")
        a.informativeText = String(localized: "A command is still running on a server. Quitting now stops it halfway, which can leave profiles or the server half-changed.")
        a.addButton(withTitle: String(localized: "Keep Working"))
        a.addButton(withTitle: String(localized: "Quit Anyway"))
        if a.runModal() == .alertSecondButtonReturn { return .terminateNow }
        MainActor.assumeIsolated { Self.relaunchOnTerminate = false }
        return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            Model.shared?.stopMonitoring()   // don't leave the SSH watcher running
            if Self.relaunchOnTerminate {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
                try? p.run()
            }
        }
    }
}

/// Where the program starts: the app, unless vpn-sync asked this program for something without a window (Headless.swift).
@main
enum Main {
    static func main() { Headless.runIfAsked(); SelfInstall.run(); VPNSyncApp.main() }
}

struct VPNSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    var body: some Scene {
        // WindowGroup (not Window) so the window also appears when launched in the
        // background or reopened from the Dock; New Window is removed to keep one window.
        WindowGroup("VPN Sync", id: "main") {
            Themed { ContentView().environmentObject(model).modifier(SettingsOpener()).lockGate() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1100, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appSettings) { LockNowButton() }
            CommandMenu("Tools") { ToolsMenu(m: model) }
            CommandGroup(replacing: .help) {
                Button("How VPN Sync Works") { Outside.open(Website.page("how-it-works/")) }
                Button("VPN Sync Website") { Outside.open(Website.page("")) }
            }
        }

        // Menu bar: devices online across all servers. Keeps monitoring and notifications
        // running after the window is closed; quit from here or with ⌘Q.
        Settings {
            Themed { SettingsView().environmentObject(model).lockGate() }
        }

        MenuBarExtra {
            Themed { MenuBarPanel(m: model).environmentObject(model) }
        } label: {
            MenuBarLabel(m: model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// For the button test, when the app stops answering there (tests/test_app_buttons.py prints these with the failure): how often
/// the window's layout is worked out again and what width it is told, so a layout that goes round in circles shows.
enum LayoutTrace {
    nonisolated(unsafe) private static var bodies = 0, widths = 0
    static func body() {
        #if UI_TEST_HOOKS
        bodies += 1
        if bodies % 50 == 0 { fputs("TRACE\tthe window's layout made \(bodies) times\n", stderr) }
        #endif
    }
    static func width(_ w: CGFloat) {
        #if UI_TEST_HOOKS
        widths += 1
        if widths <= 12 || widths % 50 == 0 { fputs("TRACE\twidth \(Int(w)), told \(widths) times; screen \(Int(NSScreen.main?.frame.width ?? 0))x\(Int(NSScreen.main?.frame.height ?? 0))\n", stderr) }
        #endif
    }
}

