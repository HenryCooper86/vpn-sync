// Settings (⌘,): appearance, monitoring and notifications, usage limits on every server, and
// the clouds' keys and tokens (Lightsail here, the others in Cloud.swift).
import SwiftUI
import AppKit
import os

let lightsailPolicy = """
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow",
      "Action": ["lightsail:GetInstance", "lightsail:StopInstance", "lightsail:StartInstance",
                 "lightsail:GetInstancePortStates", "lightsail:OpenInstancePublicPorts",
                 "lightsail:CloseInstancePublicPorts", "lightsail:GetInstanceMetricData",
                 "lightsail:GetStaticIp", "lightsail:AllocateStaticIp", "lightsail:AttachStaticIp",
                 "lightsail:GetInstanceSnapshots", "lightsail:CreateInstanceSnapshot",
                 "lightsail:DeleteInstanceSnapshot"],
      "Resource": "*" }
  ]
}
"""

struct SettingsView: View {
    @EnvironmentObject var m: Model
    @State private var tab = "appearance"

    var body: some View {
        TabView(selection: $tab) {
            AppearanceSettings()
                .tabItem { Label { Text("Appearance") } icon: { Lucide.image("palette", size: 18) } }
                .tag("appearance")
            GeneralSettings()
                .tabItem { Label { Text("General") } icon: { Lucide.image("settings", size: 18) } }
                .tag("general")
            LimitsSettings()
                .tabItem { Label { Text("Limits") } icon: { Lucide.image("gauge", size: 18) } }
                .tag("limits")
            AlertsSettings()
                .tabItem { Label { Text("Alerts") } icon: { Lucide.image("bell", size: 18) } }
                .tag("alerts")
            PhoneSettings()
                .tabItem { Label { Text("Other Devices") } icon: { Lucide.image("monitor-smartphone", size: 18) } }
                .tag("iphone")
            CloudSettings()
                .tabItem { Label { Text("Cloud") } icon: { Lucide.image("cloud", size: 18) } }
                .tag("lightsail")
            BackupSettings()
                .tabItem { Label { Text("Backups") } icon: { Lucide.image("archive", size: 18) } }
                .tag("backups")
        }
        .task {   // test hook: VPNSYNC_SETTINGS_TAB=general|limits|alerts|iphone|lightsail (or cloud)|backups, for screenshots
            if let t = ProcessInfo.processInfo.environment["VPNSYNC_SETTINGS_TAB"] { tab = t == "cloud" ? "lightsail" : t }
        }
        .frame(width: 560)
        .buttonStyle(PillButtonStyle())
    }
}

struct AppearanceSettings: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Appearance").font(.system(size: 16, weight: .semibold, design: .rounded))
            Text("Automatic follows your Mac's light or dark setting.")
                .font(.callout).foregroundStyle(.secondary)
            ThemePicker()
            Divider().padding(.vertical, 4)
            LanguagePicker()
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 330, alignment: .top)
    }
}

/// The app's own language, like System Settings → General → Language & Region → Applications:
/// "System" follows the Mac; English or Simplified Chinese overrides it for VPN Sync only.
/// macOS reads it at launch, so changing it offers a restart.
struct LanguagePicker: View {
    @State private var choice = LanguagePicker.current()
    @State private var changed = false
    private static let key = "AppleLanguages"
    static func current() -> String {
        let own = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key] as? [String]
        switch own?.first {
        case let l? where l.hasPrefix("zh"): return "zh-Hans"
        case let l? where l.hasPrefix("en"): return "en"
        default: return "system"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Language", selection: $choice) {
                Text("System").tag("system")
                Text(verbatim: "English").tag("en")
                Text(verbatim: "简体中文").tag("zh-Hans")
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .onChange(of: choice) { _, v in
                if v == "system" { UserDefaults.standard.removeObject(forKey: Self.key) }
                else { UserDefaults.standard.set([v], forKey: Self.key) }
                changed = true
            }
            if changed {
                HStack(spacing: 10) {
                    Text("Restart VPN Sync to use the new language.").font(.callout).foregroundStyle(.secondary)
                    Button("Restart Now") { relaunch() }
                }
            }
        }
    }
    private func relaunch() {
        AppDelegate.relaunchOnTerminate = true
        NSApp.terminate(nil)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var m: Model
    @State private var geoStatus = ""
    @State private var updating = false
    @State private var lookup = ""
    @AppStorage("updateOpenVPNConnect") private var updateOpenVPNConnect = true
    @AppStorage("snapshotFirst") private var snapshotFirst = true
    @AppStorage("checkNewVersions") private var checkNewVersions = true
    /// Where the address typed under Device locations is.
    private var lookedUp: String? {
        let ip = lookup.trimmingCharacters(in: .whitespaces)
        guard isIPv4(ip) else { return ip.isEmpty ? nil : String(localized: "An IPv4 address, like 203.0.113.5") }
        guard GeoDB.shared.available else { return String(localized: "Download the table first.") }
        guard let cc = GeoDB.shared.country(ip) else { return String(localized: "Not in the table: a private address, or one nobody has yet.") }
        return "\(flagEmoji(cc)) \(countryName(cc))"
    }
    var body: some View {
        Form {
            Section { LockSettings() }
            Section("Device locations") {
                Text("Flags show which country each device connects from. The lookup uses a local table (ip-location-db, public domain, updated daily upstream), so no address is sent anywhere. VPN Sync fetches a fresh copy automatically every month.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(geoStatus.isEmpty ? (GeoDB.shared.available ? String(localized: "Table installed") : String(localized: "Table not downloaded yet")) : geoStatus)
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if updating { ProgressView().controlSize(.small) }
                    Button(GeoDB.shared.available ? "Update Table" : "Download Table") {
                        updating = true
                        Task {
                            let (code, out) = await m.runCLI(["geo", "update"], quiet: true)
                            updating = false
                            geoStatus = code == 0 ? String(localized: "Updated") : lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
                            if code == 0 { GeoDB.shared.load { m.objectWillChange.send() } }
                        }
                    }
                    .disabled(updating)
                }
                TextField("Look up an address", text: $lookup, prompt: Text(verbatim: "203.0.113.5"))
                if let lookedUp { Text(lookedUp).font(.callout).foregroundStyle(.secondary) }
            }
            Section("Changes") {
                Toggle("Update OpenVPN Connect on this Mac", isOn: $updateOpenVPNConnect)
                Text("When a server's address changes, the profiles saved in OpenVPN Connect get the new one.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Snapshot before installs and port changes", isOn: $snapshotFirst)
                Text("On Lightsail, Hetzner, DigitalOcean and Vultr, a snapshot to go back to is taken first. Only the newest is kept; the provider charges for them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Check for new versions", isOn: $checkNewVersions)
                    .onChange(of: checkNewVersions) { Task { await m.checkLatest() } }
                Text("Once a day, while VPN Sync is open, it asks GitHub for the number of the newest release. Nothing else is sent. Off: it never asks.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                NewVersionNote()
            }
            Section {
                Toggle("Live monitoring", isOn: Binding(get: { m.monitoring }, set: { m.setMonitoring($0) }))
                Text("Keeps one SSH connection open to each server to show who is connected.")
                    .font(.caption).foregroundStyle(.secondary)
                if m.monitoring {
                    ForEach(m.servers, id: \.self) { name in MonitoredServerRow(name: name) }
                }
                Toggle("Notifications", isOn: Binding(get: { m.notify }, set: { m.setNotify($0) }))
                    .disabled(!m.monitoring)
                if m.monitoring && m.notify {
                    Picker("Device activity", selection: $m.notifyDevices) {
                        Text("Server alerts only").tag("off")
                        Text("Connects only").tag("connect")
                        Text("Connects & disconnects").tag("all")
                    }.menuInk()
                    Picker("Repeat cooldown", selection: $m.notifyCooldown) {
                        Text("Off").tag(0)
                        Text("5 minutes").tag(300)
                        Text("15 minutes").tag(900)
                        Text("1 hour").tag(3600)
                    }.menuInk()
                }
                Text("Banners include owner, IP, today's usage, and latency. Brief reconnects (<15s), wake-from-sleep blips, and repeats inside the cooldown window are suppressed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(height: 520)
    }
}

/// Usage-limit alerts, the warning level, and every limit and pause on every server.
struct LimitsSettings: View {
    @EnvironmentObject var m: Model
    @State private var loading: Set<String> = []
    @State private var failed: Set<String> = []
    @State private var editing: LimitTarget?

    var body: some View {
        Form {
            Section("Alerts") {
                Toggle("Usage-limit notifications", isOn: $m.limitAlerts)
                Text("A banner when a device reaches the warning level or its limit, on any server, or a Lightsail server its data allowance. Separate from the banners in General.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Show in the menu bar", isOn: $m.menuBarLimits)
                Text("Next to the device count: a pause mark with how many devices are paused, or a gauge when one is at the warning level.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Warn at", selection: $m.warnAt) {
                    Text("Off").tag(0)
                    ForEach([50, 70, 80, 90], id: \.self) { Text("\($0)%").tag($0) }
                }.menuInk()
                Text(m.warnAt == 0
                     ? "No early warning: only 100% notifies you. Meters turn red at 100%."
                     : "At \(m.warnAt)% of a limit you get a banner, an Activity entry, and the device's meter turns orange.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(m.servers, id: \.self) { s in serverSection(s) }
            Section("How limits work") {
                Text("Each server counts every device's data every minute, even while this Mac is off. A pausing limit blocks the device's traffic on the server until midnight (daily) or the 1st (monthly); the device stays connected and nothing is revoked. Days follow this Mac's time zone (\(TimeZone.current.identifier)), which is sent to the server when you save a limit.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(height: 520)
        .task { await loadAll() }
        .sheet(item: $editing) { LimitSheet(target: $0).environmentObject(m) }
    }

    private func loadAll() async {
        await withTaskGroup(of: Void.self) { g in
            for s in m.servers {
                loading.insert(s)
                g.addTask { @MainActor in
                    let ok = await m.refreshUsage(s)
                    loading.remove(s)
                    if ok { failed.remove(s) } else { failed.insert(s) }
                }
            }
        }
    }

    /// Devices that could get a limit: every device the server reported, plus the selected
    /// server's own device list.
    private func candidates(_ s: String, _ u: UsageState) -> [String] {
        var names = Set(u.usage.keys)
        if s == m.server { names.formUnion(m.allDeviceNames) }
        return names.subtracting(u.limits.keys).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    @ViewBuilder private func serverSection(_ s: String) -> some View {
        Section {
            if let u = m.usageByServer[s] {
                let list = u.limitedNames
                if list.isEmpty {
                    Text("No limits on \(s).").foregroundStyle(.secondary)
                }
                ForEach(list, id: \.self) { n in row(s, n, u) }
            } else if loading.contains(s) {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking \(s)…").foregroundStyle(.secondary) }
            } else if failed.contains(s) {
                Text("Couldn't read usage from \(s). If it's reachable, run Set Up for it (Servers…) to install usage tracking.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            HStack {
                Text(s)
                Spacer()
                if let u = m.usageByServer[s] {
                    let c = candidates(s, u)
                    Menu("Add a Limit") {
                        ForEach(c, id: \.self) { n in
                            Button(u.labels[n].map { "\($0) (\(n))" } ?? n) { editing = LimitTarget(server: s, device: n) }
                        }
                    }
                    .menuInk().fixedSize()
                    .disabled(c.isEmpty || m.busy)
                    .help(c.isEmpty ? "Every device on \(s) already has a limit" : "Set a usage limit for a device on \(s)")
                }
            }
        }
    }

    @ViewBuilder private func row(_ s: String, _ n: String, _ u: UsageState) -> some View {
        let used = u.usage[n] ?? DeviceUsage()
        let limit = u.limits[n]
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    DeviceTitle(name: n, label: u.labels[n], size: 13)
                    if let p = u.paused[n] { PausedBadge(info: p) }
                }
                Text(limit?.summary ?? u.paused[n]?.label ?? u.expiryNote(n)?.text ?? String(localized: "No limit, paused by you"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let (f, text) = limit?.tightest(used) {
                Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                UsageMeter(fraction: f, width: 54)
            } else {
                Text("\(formatBytes(used.today)) today").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Menu {
                LimitMenuItems(m: m, server: s, name: n, onEdit: { editing = $0 })
            } label: { LucideIcon("ellipsis", size: 13, label: String(localized: "Limit options for \(n) on \(s)")).foregroundStyle(.secondary).frame(width: 18, height: 18) }
                .fullLabelMenu()
                .disabled(m.busy)
                .accessibilityLabel("Limit options for \(n) on \(s)")
        }
        .help("\(formatBytes(used.today)) today, \(formatBytes(used.month)) this month")
    }
}

/// Exports the servers (address, login, pinned host key, private key) for the iPhone, Android, Windows or Linux app, in a
/// file encrypted with a passphrase shown here once.
struct PhoneSettings: View {
    @EnvironmentObject var m: Model
    @State private var chosen: Set<String> = []
    @State private var problems: [String: String] = [:]
    /// The servers whose problem is a key that a new one would solve, and the one that is being asked about
    @State private var keyProblems: Set<String> = []
    @State private var newKeyFor: String?
    @State private var makingKey = false
    @State private var passphrase: String?
    @State private var file: URL?
    @State private var error: String?
    /// What became of Copy to Android Phone: copying now, or what to say about it
    @State private var copying = false
    @State private var copied: String?
    @State private var includeAWS = false
    @State private var hasAWS = false
    @State private var toTV = false
    /// The providers whose token is saved on this Mac (vpn-sync cloud token set), and those ticked for the file
    @State private var hasToken: Set<CloudProvider> = []
    @State private var includeTokens: Set<CloudProvider> = []
    /// The other clouds the chosen servers are on (Hetzner, DigitalOcean, Vultr)
    private var chosenProviders: [CloudProvider] {
        CloudProvider.withTokens.filter { p in chosen.contains { m.provider($0) == p } }
    }

    var body: some View {
        // (what the buttons say comes under them, below the window's edge: it scrolls there)
        ScrollViewReader { proxy in
            form
                .onChange(of: file) { if file != nil { withAnimation { proxy.scrollTo("end", anchor: .bottom) } } }
                .onChange(of: copied) { if copied != nil { withAnimation { proxy.scrollTo("end", anchor: .bottom) } } }
                .onChange(of: error) { if error != nil { withAnimation { proxy.scrollTo("error", anchor: .bottom) } } }
        }
    }

    private var form: some View {
        Form {
            Section {
                Text("The VPN Sync apps for iPhone, iPad, Android, Windows and Linux connect to your servers over SSH themselves, so they need their addresses and keys. Export them to an encrypted file, send it to the other device, open it there with VPN Sync and type the passphrase.")
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(m.servers, id: \.self) { s in
                    // why it can't go, or its jump server, under the name: the switches stay in one column
                    Toggle(isOn: Binding(get: { chosen.contains(s) }, set: { if $0 { chosen.insert(s) } else { chosen.remove(s) } })) {
                        Text(s)
                        if let p = problems[s] { Text(p).foregroundStyle(.red) }
                        else if let j = configValue("JUMP", server: s), !j.isEmpty { Text("through \(j)") }
                    }
                    .disabled(problems[s] != nil)
                    if keyProblems.contains(s) {
                        HStack {
                            Spacer()
                            Button("Make a New Key…") { newKeyFor = s }.glassButton().disabled(makingKey)
                        }
                    }
                }
                Toggle("Include the Lightsail key", isOn: $includeAWS)
                    .disabled(!hasAWS)
                Text(hasAWS ? "Lets the other device stop and start your Lightsail servers. The key goes into the encrypted file and then that device's own secure storage."
                            : "Save a Lightsail key in the Cloud tab first to stop and start servers from another device.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // each other cloud a chosen server is on: its token goes along only when ticked here
                ForEach(chosenProviders, id: \.self) { p in
                    Toggle(p.isKeyed ? String(localized: "Include the \(p.label) key") : String(localized: "Include the \(p.label) token"), isOn: Binding(get: { includeTokens.contains(p) },
                                                                                       set: { if $0 { includeTokens.insert(p) } else { includeTokens.remove(p) } }))
                        .disabled(!hasToken.contains(p))
                    Text(hasToken.contains(p) ? (p.isKeyed ? String(localized: "Lets the other device stop and start your \(p.label) servers. The key goes into the encrypted file and then that device's own secure storage.")
                                                           : String(localized: "Lets the other device stop and start your \(p.label) servers. The token goes into the encrypted file and then that device's own secure storage."))
                                              : (p.isKeyed ? String(localized: "Save a \(p.label) key in the Cloud tab first to stop and start servers there from another device.")
                                                           : String(localized: "Save a \(p.label) token in the Cloud tab first to stop and start servers there from another device.")))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("Includes each server's private key. Anyone with the file and the passphrase can log in to these servers.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Export to Other Devices…") { Task { await export() } }
                        .glassButton(prominent: true)
                        .disabled(chosen.isEmpty)
                }
            }
            if let passphrase, let file {
                Section("Passphrase") {
                    HStack {
                        Text(passphrase).font(.system(size: 22, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                        Spacer()
                        Button("Copy") { Outside.copy(passphrase) }
                    }
                    Text("Type it on the other device when VPN Sync asks. It isn't saved anywhere; export again for a new one.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text(file.lastPathComponent).font(.callout)
                        Spacer()
                        Button("Show in Finder") { Outside.reveal([file]) }
                        Button("Copy to Android Phone") { Task { await copyToAndroid(file) } }.disabled(copying)
                        Button("AirDrop…") { Outside.airdrop([file]) }
                            .glassButton(prominent: true)
                    }
                    if copying { Text("Copying to the phone…").font(.callout).foregroundStyle(.secondary) }
                    else if let copied { Text(copied).font(.callout).fixedSize(horizontal: false, vertical: true) }
                    Text("For an iPhone or iPad, AirDrop it. For an Android phone, connect it with a cable and copy it. For a Windows or Linux computer, or to send it another way, show it in Finder and use any app you like.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Delete the file after importing it.").font(.caption).foregroundStyle(.secondary).id("end")
                }
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).id("error") }
            Section("Android TV and Google TV") {
                HStack {
                    Text("VPN Sync on your TV can show how your servers are, and with a PIN pause devices, restart and update.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Send Servers to TV…") { toTV = true }.glassButton().disabled(m.servers.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(height: 460)
        .sheet(isPresented: $toTV) { SendToTVSheet(manage: true) }
        .onAppear { check() }
        .confirmationDialog("Make a new key for \(newKeyFor ?? "")?", isPresented: Binding(get: { newKeyFor != nil }, set: { if !$0 { newKeyFor = nil } }), presenting: newKeyFor) { s in
            Button("Make New Key") { Task { await makeKey(s) } }
        } message: { _ in
            Text("A new key is added to the server beside the present one, and this Mac uses it from now on. The present key keeps working.")
        }
        .task {
            hasAWS = await PhoneSettings.lightsailKey() != nil
            for p in CloudProvider.withTokens where await m.hasCloudToken(p) { hasToken.insert(p) }
        }
    }

    /// The Lightsail key the vpn-sync command saved in the Keychain (read with /usr/bin/security,
    /// which created the item, so macOS doesn't ask). Read off the main thread; a demo home has none.
    static func lightsailKey() async -> AWSKey? {
        guard !isDemo else { return nil }
        return await Task.detached { readLightsailKey() }.value
    }

    nonisolated private static func readLightsailKey() -> AWSKey? {
        func run(_ args: [String]) -> String? {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/security"); p.arguments = args
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return p.terminationStatus == 0 ? String(decoding: d, as: UTF8.self) : nil
        }
        guard let info = run(["find-generic-password", "-s", "vpn-sync-lightsail"]),
              let r = info.range(of: #""acct"<blob>="([^"]+)""#, options: .regularExpression),
              let secret = run(["find-generic-password", "-s", "vpn-sync-lightsail", "-w"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              !secret.isEmpty else { return nil }
        let id = String(info[r]).replacingOccurrences(of: #""acct"<blob>=""#, with: "").replacingOccurrences(of: "\"", with: "")
        return AWSKey(keyID: id, secret: secret)
    }

    /// A provider's API token as the vpn-sync command saved it in the Keychain (service vpn-sync-<provider>, read
    /// with /usr/bin/security like the Lightsail key). Never logged; a demo home has none. For Tencent Cloud, Alibaba
    /// Cloud and Huawei Cloud, whose key is an id (the Keychain item's account) and a secret, it is the one text the
    /// apps carry: "KEYID:SECRET", and nil unless it is one.
    static func cloudToken(_ p: CloudProvider) async -> String? {
        guard !isDemo, p != .lightsail else { return nil }
        return await Task.detached { () -> String? in
            func security(_ more: [String]) -> String? {
                let proc = Process(); proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
                proc.arguments = ["find-generic-password", "-s", "vpn-sync-\(p.rawValue)"] + more
                let out = Pipe(); proc.standardOutput = out; proc.standardError = FileHandle.nullDevice
                guard (try? proc.run()) != nil else { return nil }
                let d = out.fileHandleForReading.readDataToEndOfFile(); proc.waitUntilExit()
                return proc.terminationStatus == 0 ? String(decoding: d, as: UTF8.self) : nil
            }
            guard let t = security(["-w"])?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            guard p.isKeyed else { return t }
            guard let info = security([]), let r = info.range(of: #""acct"<blob>="([A-Za-z0-9]+)""#, options: .regularExpression) else { return nil }
            let pair = String(info[r].dropFirst(14).dropLast()) + ":" + t
            return KeyedKey.parse(pair) != nil ? pair : nil
        }.value
    }

    /// Which servers can be exported (an Ed25519 OpenSSH key and an Ed25519 pinned host key).
    private func check() {
        problems = [:]; keyProblems = []
        for s in m.servers {
            do { _ = try exportedServer(s) } catch {
                problems[s] = error.localizedDescription
                if (error as? SSHKeyError)?.newKeyHelps == true { keyProblems.insert(s) }
            }
        }
        chosen = Set(m.servers.filter { problems[$0] == nil })
    }

    /// vpn-sync server newkey, then the check again: the server can then be ticked (and is)
    private func makeKey(_ s: String) async {
        error = nil; makingKey = true
        let (code, out) = await m.cli(["server", "newkey", s], label: String(localized: "Making a new key for \(s)…"))
        makingKey = false
        if code != 0 { error = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: ""); return }
        let before = chosen, able = Set(m.servers.filter { problems[$0] == nil })
        check()
        chosen = chosen.subtracting(able.subtracting(before))     // (what was unticked by hand stays so)
    }

    /// The file to the Downloads of the Android phone on the cable (vpn-sync has adb do it, and says what is missing)
    private func copyToAndroid(_ file: URL) async {
        error = nil; copied = nil; copying = true
        let (code, out) = await m.cli(["iphone", "--send", file.path], label: String(localized: "Copying to the phone…"))
        copying = false
        if code == 0 { copied = String(localized: "Copied to the phone's Downloads. In VPN Sync there, tap Import Servers… and pick it.") }
        else { error = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "") }
    }

    private func export() async {
        error = nil; copied = nil
        let aws = includeAWS ? await PhoneSettings.lightsailKey() : nil
        if includeAWS, aws == nil, !isDemo {
            Log.importing.error("export for the iPhone: the Lightsail key couldn't be read from the Keychain")
            error = String(localized: "The Lightsail key couldn't be read from this Mac's Keychain. Export without it, or add it again in Settings → Cloud.")
            return
        }
        var tokens: [String: String] = [:]
        for p in chosenProviders where includeTokens.contains(p) {
            guard let t = await PhoneSettings.cloudToken(p) else {
                if isDemo { continue }
                Log.importing.error("export for the iPhone: a provider's token couldn't be read from the Keychain")
                error = p.isKeyed ? String(localized: "The \(p.label) key couldn't be read from this Mac's Keychain. Export without it, or save it again in Settings → Cloud.")
                                  : String(localized: "The \(p.label) token couldn't be read from this Mac's Keychain. Export without it, or save it again in Settings → Cloud.")
                return
            }
            tokens[p.rawValue] = t
        }
        do {
            // jump servers travel with the servers that need them (transitive)
            var names = chosen, queue = Array(chosen)
            while let s = queue.popLast() {
                if let j = configValue("JUMP", server: s), !j.isEmpty, names.insert(j).inserted { queue.append(j) }
            }
            let list = try m.servers.filter { names.contains($0) }.map(exportedServer)
            let phrase = ServerBundle.makePassphrase()
            let data = try ServerBundle.seal(list, aws: aws, tokens: tokens.isEmpty ? nil : tokens, passphrase: phrase)
            let url = desktopDir.appendingPathComponent("VPN Sync servers.vpnsync")
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            passphrase = phrase; file = url
            Log.importing.info("exported \(list.count, privacy: .public) servers for the iPhone")
        } catch {
            Log.importing.error("export for the iPhone failed: \(Log.kind(error), privacy: .public)")
            self.error = String(localized: "Not exported: \(error.localizedDescription)")
        }
    }
}

struct LightsailSettings: View {
    @EnvironmentObject var m: Model
    @State private var savedKey: String?
    @State private var keyID = ""
    @State private var secret = ""
    @State private var message: (text: String, ok: Bool)?
    @State private var working = false
    @State private var tests: [String: String] = [:]
    @State private var testOK: Set<String> = []
    @State private var confirmRemove = false

    private var lightsailServers: [String] {
        m.servers.filter { !(configValue("LIGHTSAIL_REGION", server: $0) ?? "").isEmpty }
    }

    var body: some View {
        Form {
            Section {
                Text("With an AWS key for Lightsail, VPN Sync can stop and start your servers (Power → Stop Server / Start Server, and Start in the menu bar), shows when one is stopped, and finds a server's new IP after a stop and start: it reconnects and updates the profiles on your Desktop on its own.")
                    .fixedSize(horizontal: false, vertical: true)
                if let savedKey {
                    LabeledContent("Saved key", value: savedKey)
                    HStack {
                        Spacer()
                        Button("Remove Key", role: .destructive) { confirmRemove = true }.disabled(working)
                    }
                } else {
                    Text("No key saved yet.").foregroundStyle(.secondary)
                }
            }
            Section(savedKey == nil ? "Add a key" : "Replace the key") {
                TextField("Access key ID", text: $keyID, prompt: Text("AKIA…"))
                SecureField("Secret access key", text: $secret, prompt: Text(verbatim: "••••••••"))
                HStack {
                    Text("Stored in your login Keychain, never in a file.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save Key") { Task { await saveKey() } }
                        .glassButton(prominent: true)
                        .disabled(working || keyID.isEmpty || secret.isEmpty)
                }
            }
            if !lightsailServers.isEmpty {
                Section("Check the lookup") {
                    ForEach(lightsailServers, id: \.self) { s in
                        HStack {
                            Text(s)
                            Spacer()
                            if let r = tests[s] { Text(r).font(.callout).foregroundStyle(testOK.contains(s) ? .green : .red) }
                            Button("Test") { Task { await test(s) } }.disabled(working || savedKey == nil)
                        }
                    }
                }
            }
            if !lightsailServers.isEmpty && savedKey != nil {
                SnapshotsSection(servers: lightsailServers, provider: .lightsail)
            }
            if let message {
                Text(message.text).foregroundStyle(message.ok ? .green : .red)
            }
            Section("How to create the key") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. In the AWS console open IAM → Users → Create user (e.g. vpn-sync), without console access.")
                    Text("2. Permissions: Attach policies directly → Create policy → JSON, paste the policy below, and attach it.")
                    Text("3. Open the user → Security credentials → Create access key → \"Other\", then paste the two values above.")
                    Text("The key can read instance details and data use, stop and start instances, open and close their firewall ports, attach a static IP, and take and delete snapshots; it can't create or delete instances. To limit it to your VPN servers, replace * with their instance ARNs. Without the other permissions, only the IP lookup works.")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top) {
                    Text(lightsailPolicy).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    Button("Copy Policy") {
                        Outside.copy(lightsailPolicy)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(height: 560)
        .task { await refresh() }
        .alert("Remove the Lightsail key?", isPresented: $confirmRemove) {
            Button("Remove Key", role: .destructive) { Task { await removeKey() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("VPN Sync can't stop, start or look up your Lightsail servers until you save a key again.")
        }
    }

    private func refresh() async {
        let (_, out) = await m.runCLI(["aws", "status"], quiet: true)
        let k = parseKV(out)["KEY"]
        savedKey = (k == nil || k == "none") ? nil : k
    }

    private func saveKey() async {
        working = true; defer { working = false }
        let id = keyID.trimmingCharacters(in: .whitespaces)
        let sec = secret.trimmingCharacters(in: .whitespaces)
        // The secret goes over stdin only: never in arguments, logs or history.
        let (code, out) = await m.runCLI(["aws", "set"], input: "\(id)\n\(sec)\n", quiet: true)
        secret = ""
        if code == 0 {
            keyID = ""
            message = (String(localized: "Saved. Use Test to check it can see your servers."), true)
        } else {
            message = (lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: ""), false)
        }
        await refresh()
    }

    private func removeKey() async {
        working = true; defer { working = false }
        let (_, out) = await m.runCLI(["aws", "remove"], quiet: true)
        await refresh()
        // the CLI exits non-zero when the Keychain delete fails: believe what's saved, not the click
        if savedKey == nil {
            tests = [:]; testOK = []
            message = (String(localized: "Key removed from the Keychain."), true)
        } else {
            let why = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            message = (String(localized: "The key is still in the Keychain. \(why)"), false)
        }
    }

    private func test(_ s: String) async {
        working = true; defer { working = false }
        let (code, out) = await m.runCLI(["aws", "ip", s], quiet: true)
        if code == 0, let ip = parseKV(out)["IP"] {
            tests[s] = String(localized: "Current IP \(ip)"); testOK.insert(s)
        } else {
            let reason = out.split(separator: "\n").first { $0.hasPrefix("lightsail:") }
                .map { String($0.dropFirst("lightsail: ".count)) } ?? lastLines(out, 1)
            tests[s] = reason.isEmpty ? String(localized: "Lookup failed") : reason; testOK.remove(s)
        }
    }
}

/// One monitored server: connection state, its total speed over the last 15 minutes, online count.
struct MonitoredServerRow: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var t
    let name: String
    var body: some View {
        let w = m.watchers[name]
        let link = w?.link ?? .off
        HStack(spacing: 8) {
            Circle().fill(link == .live ? t.online : (link == .off ? Color.secondary : Color.orange)).frame(width: 7, height: 7)
            Text(name).font(.system(.callout, design: .rounded))
            Spacer()
            if let w, link == .live {
                let cutoff = (w.history.last?.time ?? Date()).addingTimeInterval(-900)
                Sparkline(history: w.history.filter { $0.time >= cutoff }, name: name, width: 80, height: 22)
                Text("\(w.onlineDevices.count) online").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .frame(width: 56, alignment: .trailing)
            } else {
                Text(link == .off ? "not monitored" : link == .connecting ? "connecting…" : "can't reach, retrying")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// VPN Sync's snapshots at the provider (vpn-sync aws|cloud snapshots): one is taken before each install and port
/// change, and only the newest finished one is kept.
struct SnapshotsSection: View {
    @EnvironmentObject var m: Model
    let servers: [String]
    var provider: CloudProvider = .lightsail
    private var word: String { provider == .lightsail ? "aws" : "cloud" }
    @State private var snaps: [String: [Snap]] = [:]
    @State private var errors: [String: String] = [:]
    @State private var taking: Set<String> = []

    struct Snap: Hashable { var name, state, reason: String; var created: Date; var sizeGB: String }

    var body: some View {
        Section {
            ForEach(servers, id: \.self) { s in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s)
                        Text(line(s)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(taking.contains(s) ? "Taking…" : "Take Snapshot") { Task { await take(s) } }
                        .disabled(taking.contains(s))
                }
            }
            Text(provider == .lightsail
                 ? String(localized: "VPN Sync takes a snapshot before it installs on a server or changes a port, and keeps only the newest finished one (Lightsail bills about $0.05 per GB a month). To roll back: in the Lightsail console open Snapshots, choose Create new instance from the snapshot, move the static IP to the new instance (or update the server's address in VPN Sync), then delete the old instance.")
                 : String(localized: "VPN Sync takes a snapshot before it installs on a server or changes a port, and keeps only the newest finished one (\(provider.label) bills for its size each month). To roll back: in the \(provider.label) console, rebuild the server from the snapshot or create a new one from it (then update the server's address and id in VPN Sync)."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } header: { Text("Snapshots") }
        .task { for s in servers { await load(s) } }
    }

    private func line(_ s: String) -> String {
        if let e = errors[s] { return e }
        guard let list = snaps[s] else { return String(localized: "Reading…") }
        guard let n = list.first else { return String(localized: "No snapshot yet") }
        let when = n.created.formatted(.relative(presentation: .named))
        let why = n.reason == "install" ? String(localized: "before an install") : n.reason == "ports" ? String(localized: "before a port change") : String(localized: "taken by hand")
        return n.state == "available"
            ? String(localized: "Newest: \(when), \(why), \(n.sizeGB) GB disk")
            : String(localized: "Newest: \(when), \(why), still being made")
    }

    private func load(_ s: String) async {
        let (code, out) = await m.runCLI([word, "snapshots", s], quiet: true)
        guard code == 0 else {
            errors[s] = provider == .lightsail && (out.contains("not allowed") || out.contains("GetInstanceSnapshots"))
                ? String(localized: "The key needs the snapshot permissions (the policy below has them).")
                : lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            return
        }
        errors[s] = nil
        snaps[s] = out.split(separator: "\n").compactMap { l in
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 6, f[0] == "SNAPSHOT", let t = TimeInterval(f[3]) else { return nil }
            return Snap(name: f[1], state: f[2], reason: f[5], created: Date(timeIntervalSince1970: t), sizeGB: f[4])
        }
    }

    private func take(_ s: String) async {
        taking.insert(s)
        let (code, out) = await m.runCLI([word, "snapshot", s, "manual"], quiet: true)
        await load(s)       // clears the error, so the failure is set after
        if code != 0 { errors[s] = lastLines(out, 1).replacingOccurrences(of: "  ! ", with: "") }
        taking.remove(s)
    }
}

struct ExportError: LocalizedError { let errorDescription: String? }

/// A server as the iPhone app gets it: its address, its key and its pinned host key.
func exportedServer(_ s: String) throws -> ExportedServer {
    func v(_ k: String) -> String? { configValue(k, server: s).flatMap { $0.isEmpty ? nil : $0 } }
    guard let host = v("HOST"), let keyPath = v("SSH_KEY") else { throw ExportError(errorDescription: String(localized: "incomplete settings")) }
    var path = keyPath.replacingOccurrences(of: "$HOME", with: home.path)
    if path.hasPrefix("~/") { path = home.path + path.dropFirst() }
    guard let key = try? String(contentsOfFile: path, encoding: .utf8) else { throw ExportError(errorDescription: String(localized: "key file not found")) }
    _ = try OpenSSHKey.ed25519(fromPEM: key)      // (thrown as it is: the export sheet offers a new key for some)
    let alias = v("HOST_ALIAS") ?? s.lowercased()
    let known = (try? String(contentsOf: configDir.appendingPathComponent("known_hosts"), encoding: .utf8)) ?? ""
    let pin = known.split(separator: "\n").compactMap { line -> String? in
        let f = line.split(separator: " ")
        guard f.count >= 3, f[1] == "ssh-ed25519" else { return nil }
        let names = f[0].split(separator: ",").map { $0.replacingOccurrences(of: "[", with: "").components(separatedBy: "]:")[0] }
        return names.contains(alias) ? "\(f[1]) \(f[2])" : nil
    }.first
    guard let pin else { throw ExportError(errorDescription: String(localized: "no Ed25519 host key pinned")) }
    // its cloud as vpn-sync reads it: a provider named with its id wins over a Lightsail region
    let cloud = CloudProvider.of(provider: v("PROVIDER"), id: v("PROVIDER_ID"), region: v("LIGHTSAIL_REGION"))
    let last = (try? String(contentsOf: configDir.appendingPathComponent("\(s).last-ip"), encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return ExportedServer(name: s, host: host, user: v("SSH_USER") ?? "ubuntu", port: Int(v("SSH_PORT") ?? "22") ?? 22,
                          jump: v("JUMP"), privateIP: v("PRIVATE_IP"), lastIP: last, hostKey: pin, key: key,
                          altPort: v("ALT_PORT").flatMap { Int($0) }.flatMap { (1...65535).contains($0) ? $0 : nil },
                          region: cloud == .lightsail ? v("LIGHTSAIL_REGION") : nil, instance: cloud == .lightsail ? (v("LIGHTSAIL_INSTANCE") ?? s) : nil,
                          // (Hetzner, DigitalOcean, Vultr: an app before 1.7.0 doesn't read these, and has the server on none)
                          provider: cloud == .lightsail ? nil : cloud?.rawValue, providerID: cloud == .lightsail || cloud == nil ? nil : v("PROVIDER_ID"))
}
