// Settings → Backups: encrypted backups of the servers (vpn-sync backup) into a folder, by themselves while
// VPN Sync runs, and restoring one (vpn-sync restore). The passphrase is in this Mac's Keychain and goes to
// vpn-sync over stdin: never in arguments, logs or the settings file (~/.config/vpn-sync/backups.json).
import SwiftUI
import AppKit
import Security
import os
import UniformTypeIdentifiers

// MARK: - The passphrase

enum BackupPassphrase {
    static let service = "vpn-sync-backups"
    static let shortest = 10
    private static let lock = NSLock()
    nonisolated(unsafe) private static var demo: String?      // a demo home leaves the Keychain alone

    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "passphrase",
         kSecAttrSynchronizable as String: false]             // this Mac only
    }

    /// Off the main thread: the Keychain may ask the user.
    static func load() async -> String? { await Task.detached { read() }.value }
    static func save(_ p: String) async -> Bool { await Task.detached { write(p) }.value }
    static func remove() async -> Bool { await Task.detached { delete() }.value }

    static func read(service: String = service) -> String? {
        if isDemo { lock.lock(); defer { lock.unlock() }; return demo }
        var q = query(service); q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    /// Without reading it, so the Keychain never asks.
    static func exists(service: String = service) -> Bool {
        if isDemo { lock.lock(); defer { lock.unlock() }; return demo != nil }
        return SecItemCopyMatching(query(service) as CFDictionary, nil) == errSecSuccess
    }
    static func write(_ p: String, service: String = service) -> Bool {
        if isDemo { lock.lock(); demo = p; lock.unlock(); return true }
        let d = [kSecValueData as String: Data(p.utf8)]
        let st = SecItemUpdate(query(service) as CFDictionary, d as CFDictionary)
        if st == errSecSuccess { return true }
        guard st == errSecItemNotFound else { return false }
        var q = query(service).merging(d) { a, _ in a }
        q[kSecAttrLabel as String] = "VPN Sync backups"
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    static func delete(service: String = service) -> Bool {
        if isDemo { lock.lock(); demo = nil; lock.unlock(); return true }
        let st = SecItemDelete(query(service) as CFDictionary)
        return st == errSecSuccess || st == errSecItemNotFound
    }

    /// Why a new one can't be used, or nil. It's one line on vpn-sync's stdin.
    static func problem(_ p: String, again: String) -> String? {
        if p.isEmpty { return nil }
        if p.count < shortest { return String(localized: "Use at least \(shortest) characters.") }
        if p.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) {
            return String(localized: "Use a passphrase on one line.")
        }
        return again.isEmpty || again == p ? nil : String(localized: "The two don't match.")
    }
}

// MARK: - Plan and schedule

// (struct BackupPlan, the plan and its rules, is in shared/BackupPlan.swift: tests/parity/backups.json is asked of it and of vpn-sync)

@MainActor
final class BackupKeeper: ObservableObject {
    static let shared = BackupKeeper()
    @Published var plan = BackupPlan() { didSet { if plan != oldValue, !reading { write() } } }
    /// When the file was last read or written here: vpn-sync backups writes it too (the plan, and what it backed up).
    private var stamp: Date?
    private var reading = false
    /// The plan as it was last read or written here: what differs from it in the file, vpn-sync backups set changed.
    private var base = BackupPlan()
    private var modified: Date? { (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date }
    /// The server being backed up now.
    @Published private(set) var running: String?
    private var task: Task<Void, Never>?
    private let file = configDir.appendingPathComponent("backups.json")

    private init() { read() }

    private func load() -> BackupPlan? {
        guard let d = try? Data(contentsOf: file) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(BackupPlan.self, from: d)
    }

    private func read() {
        stamp = modified
        if let p = load() { reading = true; plan = p; reading = false; base = p }
    }

    /// One backup at a time, of the app, of vpn-sync backups in a terminal and of launchd's hourly run: a folder that
    /// only one can make (the command makes the same one). One that a program which died left is taken after an hour.
    nonisolated private static var lockURL: URL { configDir.appendingPathComponent("backups.lock") }
    nonisolated private static func lock() -> Bool {
        let fm = FileManager.default
        if (try? fm.createDirectory(at: lockURL, withIntermediateDirectories: false)) != nil { return true }
        func old(_ u: URL) -> Bool { ((try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date).map { Date().timeIntervalSince($0) > 3600 } ?? false }
        guard old(lockURL) else { return false }
        // taken by a name of its own first: of two that find it old, one renames it. And looked at again under that
        // name: it may be the new one of whoever was quicker, which goes back
        let mine = configDir.appendingPathComponent("backups.lock.old.\(ProcessInfo.processInfo.processIdentifier)")
        guard (try? fm.moveItem(at: lockURL, to: mine)) != nil else { return false }
        guard old(mine) else { try? fm.moveItem(at: mine, to: lockURL); return false }
        try? fm.removeItem(at: mine)
        return (try? fm.createDirectory(at: lockURL, withIntermediateDirectories: false)) != nil
    }
    nonisolated private static func unlock() { try? FileManager.default.removeItem(at: lockURL) }

    /// What vpn-sync backups changed since, before the plan is used or shown.
    func refresh() { if modified != stamp { read() } }

    private func write() {
        // what vpn-sync backups recorded since this was read stays: of a server's two results, the later one
        if modified != stamp, let disk = load() {
            var merged = plan
            // (and what vpn-sync backups set changed, where this change is about something else)
            if plan.folder == base.folder { merged.folder = disk.folder }
            if plan.every == base.every { merged.every = disk.every }
            if plan.keep == base.keep { merged.keep = disk.keep }
            if plan.skipped == base.skipped { merged.skipped = disk.skipped }
            for (s, theirs) in disk.results where (theirs.tried ?? .distantPast) > (plan.results[s]?.tried ?? .distantPast) { merged.results[s] = theirs }
            if merged != plan { reading = true; plan = merged; reading = false }
        }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let d = try? enc.encode(plan), isDirectory(configDir) else { return }
        try? d.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        stamp = modified; base = plan
    }

    func renamed(_ old: String, _ new: String) {
        plan.results[new] = plan.results.removeValue(forKey: old)
        plan.skipped = plan.skipped.map { $0 == old ? new : $0 }
    }
    func removed(_ s: String) { plan.results[s] = nil; plan.skipped.removeAll { $0 == s } }

    /// A minute after launch, then every hour while VPN Sync runs (looked at more often, for a Mac that slept).
    func watch(_ m: Model) {
        guard task == nil else { return }
        task = Task { @MainActor [weak m] in
            try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
            while !Task.isCancelled {
                guard let m else { return }
                await self.tick(m)
                try? await Task.sleep(nanoseconds: 900 * 1_000_000_000)
            }
        }
    }

    private func tick(_ m: Model) async {
        guard running == nil else { return }
        refresh()
        for s in m.servers where plan.due(s) {
            if m.provider(s) != nil { await m.refreshInstanceState(s) }
            if m.instanceStates[s]?.isRunning == false { continue }       // stopped: not a failure
            // never in the middle of something else: the next look gets it
            guard !m.operationRunning, m.servers.contains(s) else { return }
            await backUp(s, m)
        }
    }

    /// The chosen servers, one at a time.
    func backUpNow(_ m: Model) async {
        guard running == nil else { return }
        refresh()
        for s in m.servers where !plan.skipped.contains(s) { await backUp(s, m, byHand: true) }
    }

    private func backUp(_ s: String, _ m: Model, byHand: Bool = false) async {
        running = s
        defer { running = nil }
        // vpn-sync backups (launchd's hourly run, or in a terminal) is making one: by itself the next look gets it,
        // asked for by hand this waits
        var mine = Self.lock()
        for _ in 0..<150 where !mine && byHand {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            mine = Self.lock()
        }
        guard mine else { return }
        defer { Self.unlock() }
        refresh()
        guard byHand || plan.due(s) else { return }      // vpn-sync backups made it meanwhile
        let tried = Date()
        let folder = URL(fileURLWithPath: plan.folder, isDirectory: true)
        let name = BackupPlan.fileName(s)
        let (error, waiting) = await make(s, folder.appendingPathComponent(name), m)
        guard m.servers.contains(s), byHand || !waiting else { return }      // something else is running: the next look gets it
        refresh()                                        // (the plan as it is now, changed here in one go)
        var r = plan.results[s] ?? BackupPlan.Result()
        r.tried = tried; r.error = error
        if error == nil {
            Log.backups.info("backup of \(s, privacy: .private) made\(byHand ? " by hand" : "", privacy: .public)")
            r.made = Date(); r.file = name; r.warned = nil
        } else if !byHand, r.warned.map({ Date().timeIntervalSince($0) > 86_400 }) ?? true {
            r.warned = Date()
            Notifier.shared.postInfo(id: "\(s)/backup", title: String(localized: "The backup of \(s) failed"),
                                     subtitle: s,
                                     body: String(localized: "\(r.error ?? "")\nVPN Sync tries again in a few hours."),
                                     sound: true, cooldown: 3600)
        }
        plan.results[s] = r
        if error == nil {
            let keep = plan.keep
            await Task.detached { Self.prune(folder, s, keep, made: name) }.value
        }
    }

    /// Why no backup was made, or nil.
    private func make(_ s: String, _ to: URL, _ m: Model) async -> (why: String?, waiting: Bool) {
        guard let pass = await BackupPassphrase.load() else {
            Log.backups.error("backup of \(s, privacy: .private) not made: no passphrase in the Keychain")
            return (String(localized: "There's no passphrase in this Mac's Keychain. Set it in Settings → Backups."), false)
        }
        let dir = to.deletingLastPathComponent()
        let (there, taken) = await Task.detached { (isDirectory(dir), FileManager.default.fileExists(atPath: to.path)) }.value
        guard there else {
            Log.backups.error("backup of \(s, privacy: .private) not made: the backup folder isn't there")
            return (String(localized: "The folder for backups isn't there: \(dir.path)."), false)
        }
        guard !taken else { return (nil, false) }      // one from this minute (Back Up Now twice): that's the backup
        let (code, out) = await m.cli(["backup", s, to.path], label: String(localized: "Backing up \(s)…"), input: pass + "\n")
        if code == 0, FileManager.default.fileExists(atPath: to.path) { return (nil, false) }
        if code == -2 { return (out, true) }
        Log.backups.error("backup of \(s, privacy: .private) failed, exit \(code, privacy: .public)")
        if out.contains("! could not reach") || out.contains("can't reach") { return (String(localized: "\(s) couldn't be reached."), false) }
        return (m.toolError(s, out), false)
    }

    nonisolated private static func prune(_ folder: URL, _ s: String, _ keep: Int, made: String) {
        let fm = FileManager.default
        for n in BackupPlan.outdated((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [], server: s, keep: keep, made: made) {
            let u = folder.appendingPathComponent(n)
            guard (try? fm.attributesOfItem(atPath: u.path))?[.type] as? FileAttributeType == .typeRegular else { continue }
            try? fm.removeItem(at: u)
        }
    }
}

// MARK: - Settings

struct BackupSettings: View {
    @EnvironmentObject var m: Model
    @ObservedObject private var keeper = BackupKeeper.shared
    @State private var saved = false
    @State private var changing = false
    @State private var pass = ""
    @State private var again = ""
    @State private var message: (text: String, ok: Bool)?
    @State private var restoring = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW"] == "restore"
    @State private var confirmForget = false
    /// launchd makes the backups that are due every hour, also while the app is closed (vpn-sync backups auto)
    @State private var byItself = false
    @State private var settingAuto = false

    private var ready: Bool { saved && !keeper.plan.folder.isEmpty }
    private var chosen: [String] { m.servers.filter { !keeper.plan.skipped.contains($0) } }

    var body: some View {
        Form {
            Section {
                Text("A backup holds everything a server needs: keys, devices, limits, people and usage, encrypted with your passphrase. VPN Sync makes them while it's running, and catches up once when it was closed.")
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("Folder") {
                    HStack {
                        Text(keeper.plan.folder.isEmpty ? String(localized: "Not chosen") : (keeper.plan.folder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(keeper.plan.folder)
                        Button("Choose…") { choose() }
                    }
                }
                Picker("Back up", selection: $keeper.plan.every) {
                    Text("Off").tag(BackupPlan.Every.off); Text("Every day").tag(BackupPlan.Every.day); Text("Every week").tag(BackupPlan.Every.week)
                }.menuInk()
                if keeper.plan.every != .off, !ready {
                    Text(keeper.plan.folder.isEmpty ? "Choose a folder first." : "Set a passphrase first.").font(.caption).foregroundStyle(.orange)
                }
                if m.cliKnows("backups") {
                    Toggle("Also while VPN Sync is closed", isOn: Binding(get: { byItself }, set: { on in Task { await setAuto(on) } }))
                        .disabled(settingAuto || (!byItself && (!ready || keeper.plan.every == .off)))
                    Text("This Mac then makes the backups that are due every hour by itself. The first time, macOS may ask whether “security” may read the passphrase: choose Always Allow.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Picker("Keep of each server", selection: $keeper.plan.keep) {
                    ForEach([3, 5, 10], id: \.self) { Text("The newest \($0)").tag($0) }
                }.menuInk()
                Text("Older ones that VPN Sync made in this folder are deleted after a new one is there. Other files aren't touched.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Passphrase") {
                if saved && !changing {
                    HStack {
                        Text("Saved in this Mac's Keychain.")
                        Spacer()
                        Button("Change…") { changing = true; message = nil }
                        Button("Remove", role: .destructive) { confirmForget = true }
                    }
                } else {
                    SecureField("Passphrase", text: $pass, prompt: Text(verbatim: "••••••••"))      // (a grouped form shows no box: where to type)
                    SecureField("Repeat passphrase", text: $again, prompt: Text(verbatim: "••••••••"))
                    if let p = BackupPassphrase.problem(pass, again: again) { Text(p).font(.caption).foregroundStyle(.red) }
                    HStack {
                        Spacer()
                        if saved { Button("Cancel") { changing = false; pass = ""; again = "" } }
                        Button("Save Passphrase") { Task { await save() } }
                            .glassButton(prominent: true)
                            .disabled(pass.isEmpty || again != pass || BackupPassphrase.problem(pass, again: again) != nil)
                    }
                }
                Text("Write it down somewhere else too: without it a backup can't be opened, by anyone. Backups made before a change keep their old passphrase.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let message { Text(message.text).font(.callout).foregroundStyle(message.ok ? Color.green : .red) }
            }
            Section("Servers") {
                ForEach(m.servers, id: \.self) { s in row(s) }
                HStack {
                    Button("Restore…") { restoring = true }
                    Spacer()
                    if let r = keeper.running { ProgressView().controlSize(.small); Text("Backing up \(r)…").font(.caption).foregroundStyle(.secondary) }
                    Button("Back Up Now") { Task { await keeper.backUpNow(m) } }
                        .glassButton(prominent: true)
                        .disabled(!ready || chosen.isEmpty || keeper.running != nil || m.busy)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(height: 620)
        .task { saved = BackupPassphrase.exists(); keeper.refresh(); await readAuto() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in keeper.refresh() }
        .sheet(isPresented: $restoring) { RestoreSheet().environmentObject(m) }
        .alert("Remove the passphrase from the Keychain?", isPresented: $confirmForget) {
            Button("Remove", role: .destructive) { Task { await forget() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("No more backups are made until you set one again. The backups you have still need it.")
        }
    }

    private func row(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Toggle(s, isOn: Binding(get: { !keeper.plan.skipped.contains(s) },
                                        set: { on in keeper.plan.skipped.removeAll { $0 == s }; if !on { keeper.plan.skipped.append(s) } }))
                    .toggleStyle(.checkbox)
                let r = keeper.plan.results[s]
                if let e = r?.error {
                    Text("Failed \(when(r?.tried)): \(e)").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                Text(r?.made == nil ? String(localized: "No backup yet") : String(localized: "Last backup \(when(r?.made)): \(r?.file ?? "")"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let f = r_file(s) {
                Button { Outside.reveal([f]) } label: { LucideIcon("folder", size: 13) }
                    .help("Show in Finder").accessibilityLabel("Show \(s)'s newest backup in Finder")
            }
        }
    }

    private func r_file(_ s: String) -> URL? {
        guard let n = keeper.plan.results[s]?.file else { return nil }
        let u = URL(fileURLWithPath: keeper.plan.folder).appendingPathComponent(n)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    private func when(_ d: Date?) -> String { d?.formatted(.relative(presentation: .named)) ?? "" }

    private func readAuto() async {
        guard m.cliKnows("backups"), !isDemo else { return }
        let (code, out) = await m.runCLI(["backups", "auto", "status"], quiet: true)
        if code == 0 { byItself = out.split(separator: "\n").last?.hasPrefix("on") == true }
    }

    private func setAuto(_ on: Bool) async {
        settingAuto = true; defer { settingAuto = false }
        guard !isDemo || Outside.recorded else { byItself = on; return }      // (a demo home has no job; the test's demo command is asked, to see that it is)
        let (code, out) = await m.runCLI(["backups", "auto", on ? "on" : "off"], quiet: true)
        if code == 0 { byItself = on; message = nil } else { message = (m.toolError("", out), false) }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.message = String(localized: "Choose where backups go. A folder that's also kept somewhere else, like iCloud Drive or an external disk, survives this Mac.")
        if let u = Outside.choose(p) { keeper.plan.folder = u.path }
    }

    private func save() async {
        let ok = await BackupPassphrase.save(pass)
        message = ok ? (String(localized: "Saved."), true) : (String(localized: "The Keychain didn't take it."), false)
        if ok { pass = ""; again = ""; changing = false }
        saved = BackupPassphrase.exists()
    }

    private func forget() async {
        let ok = await BackupPassphrase.remove()
        message = ok ? nil : (String(localized: "The Keychain didn't remove it."), false)
        saved = BackupPassphrase.exists()
        if ok { changing = false }
    }
}

// MARK: - Restore

struct RestoreSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var file: URL?
    @State private var pass = ""
    @State private var replace = false
    @State private var contents = ""
    @State private var working = false
    @State private var started = false
    @State private var error: String?
    @State private var done = false
    @State private var confirm = false
    @State private var saved = false
    @State private var recentBackups: [URL] = []

    private var ready: Bool { !server.isEmpty && file != nil && (!pass.isEmpty || saved) && !working }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Restore a Backup").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Sets up a server from a backup: the same VPNs on the same ports, with the same keys and devices. Devices just reconnect if the server has the old address or their profiles have a host name; the others need their new profiles. Turn the old server off once this one works.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Server").foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Picker("Server", selection: $server) {
                            Text("Choose…").tag("")
                            ForEach(m.servers, id: \.self) { Text($0).tag($0) }
                        }.menuInk()
                        .labelsHidden().frame(width: 240)
                        Button("New Server…") { dismiss(); m.showAddServer = true }.disabled(working)
                    }
                }
                GridRow {
                    Text("Backup").foregroundStyle(.secondary)
                    HStack {
                        if !recentBackups.isEmpty {
                            Picker("Backup", selection: Binding(
                                get: { file?.path ?? "" },
                                set: { path in file = recentBackups.first { $0.path == path } ?? file; contents = ""; error = nil; done = false }
                            )) {
                                if let f = file, !recentBackups.contains(f) { Text(f.lastPathComponent).tag(f.path) }
                                ForEach(recentBackups, id: \.path) { u in Text(u.lastPathComponent).tag(u.path) }
                            }.menuInk()
                            .labelsHidden().frame(width: 240)
                        } else {
                            Text(file?.lastPathComponent ?? String(localized: "No file chosen")).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(file == nil ? .secondary : .primary)
                        }
                        Button("Choose…") { choose() }
                        if file != nil { Button("What's in It") { Task { await look() } }.disabled(working || (pass.isEmpty && !saved)) }
                    }
                }
                GridRow {
                    Text("Passphrase").foregroundStyle(.secondary)
                    SecureField(saved ? String(localized: "the one in the Keychain") : String(localized: "Passphrase"), text: $pass)
                        .textFieldStyle(.roundedBorder).frame(width: 240)
                }
            }
            .disabled(working)
            if !contents.isEmpty, !started {
                ScrollView { Text(verbatim: contents).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 100).padding(8).glassPanel(12)
            }
            Toggle("Replace what's on the server", isOn: $replace).disabled(working)
            Text(replace ? "Its devices become those in the backup: ones added since stop working, and ones removed since work again. What was there is kept in a file on the server."
                 : "A server that already has VPNs is left alone.")
                .font(.caption).foregroundStyle(replace ? Color.orange : .secondary).fixedSize(horizontal: false, vertical: true)
            if started { OutputView(text: m.opLog, height: 180) }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if done { Text("Restored. The profiles on your Desktop are the new ones.").font(.callout).foregroundStyle(.green) }
            HStack {
                if working { ProgressView().controlSize(.small); Text("Working… a few minutes for some").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(done ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                if !done {
                    Button("Restore…") { confirm = true }.glassButton(prominent: true).disabled(!ready || m.busy)
                }
            }
        }
        .padding(24)
        .frame(width: 580)
        .glassSheet()
        .task {
            saved = BackupPassphrase.exists()
            let folder = BackupKeeper.shared.plan.folder
            if !folder.isEmpty {
                let dir = URL(fileURLWithPath: folder)
                let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                recentBackups = items.filter { $0.pathExtension == "vpnbackup" }.sorted { a, b in
                    let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return da > db
                }.prefix(10).map { $0 }
                if file == nil { file = recentBackups.first }
            }
        }
        .alert("Restore this backup on \(server)?", isPresented: $confirm) {
            Button("Restore", role: replace ? .destructive : nil) { Task { await restore() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(replace ? "The VPNs on \(server) become those in the backup. If one doesn't start, the server is put back as it was."
                 : "The VPNs in the backup are installed on \(server). On Lightsail, Hetzner, DigitalOcean and Vultr a snapshot is taken first.")
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false; p.allowsMultipleSelection = false
        p.directoryURL = BackupKeeper.shared.plan.folder.isEmpty ? nil : URL(fileURLWithPath: BackupKeeper.shared.plan.folder)
        if let t = UTType(filenameExtension: "vpnbackup") { p.allowedContentTypes = [t, .data] }
        if let u = Outside.choose(p) { file = u; contents = ""; error = nil; done = false }
    }

    /// One line on vpn-sync's stdin.
    private func phrase() async -> String? {
        if !pass.isEmpty { return pass.contains(where: \.isNewline) ? nil : pass }
        return await BackupPassphrase.load()
    }

    private func reason(_ out: String) -> String {
        out.contains("wrong passphrase") ? String(localized: "Wrong passphrase, or the file was changed or damaged.") : m.toolError(server, out)
    }

    private func look() async {
        guard let file else { return }
        if !pass.isEmpty, pass.contains(where: \.isNewline) { error = String(localized: "Passphrase can't contain a line break."); return }
        guard let p = await phrase() else { error = String(localized: "There's no passphrase in this Mac's Keychain. Set it in Settings → Backups."); return }
        working = true; error = nil
        let (code, out) = await m.runCLI(["backup", "--show", file.path], input: p + "\n", quiet: true)
        working = false
        if code == 0 { contents = out.trimmingCharacters(in: .newlines) } else { contents = ""; error = reason(out) }
    }

    private func restore() async {
        guard let file else { return }
        if !pass.isEmpty, pass.contains(where: \.isNewline) { error = String(localized: "Passphrase can't contain a line break."); return }
        guard let p = await phrase() else { error = String(localized: "There's no passphrase in this Mac's Keychain. Set it in Settings → Backups."); return }
        working = true; error = nil; started = true
        let s = server
        let (code, out) = await m.cli(["restore", s, file.path] + (replace ? ["--replace"] : []), label: String(localized: "Restoring \(s)…"), input: p + "\n")
        working = false
        if code == 0 {
            done = true; pass = ""
            m.restartWatcher(s)
            if m.server == s { await m.reloadAsync() }
            await m.refreshUsage(s)
        } else {
            Log.backups.error("restore of \(s, privacy: .private) failed, exit \(code, privacy: .public)")
            error = code == -2 ? out : reason(out)
        }
    }
}
