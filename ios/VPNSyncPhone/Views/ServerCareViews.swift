// The "Server care" card on a server's page and the sheets it opens: privacy (PrivacyViews.swift), the security audit, the server's alerts, dynamic DNS,
// Reach Home (HomeViews.swift), AmneziaWG's disguise (DisguiseViews.swift) and an encrypted backup; and the overage guard's switch in the data allowance card. What they do is in Model/ServerCare.swift.
import SwiftUI

enum CareSheet: String, Identifiable {
    case privacy, audit, alerts, ddns, backup, home, disguise, guardKeep
    var id: String { rawValue }
}

/// The page's card: one row for each, with where it stands.
struct ServerCareCard: View {
    let server: String
    @ObservedObject var care: ServerCare
    @ObservedObject var reach: HomeCare
    @ObservedObject var disguise: DisguiseCare
    /// The server has AmneziaWG, whose disguise can be chosen.
    var amnezia: Bool
    var busy: Bool
    var open: (CareSheet) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Server care", systemImage: "cross.case").font(.subheadline.weight(.semibold))
            row(String(localized: "Privacy"), privacyText, privacyColor, care.privacy == nil ? String(localized: "Set Up…") : String(localized: "Manage…"), .privacy)
            Divider().padding(.vertical, 2)
            row(String(localized: "Security audit"), auditText, auditColor, String(localized: "Check…"), .audit)
            Divider().padding(.vertical, 2)
            row(String(localized: "Server alerts"), care.alertsNote ?? care.alerts?.summary ?? String(localized: "Messages you when something goes wrong, also while this iPhone is off."),
                care.alertsNote == nil ? .secondary : .orange, care.alerts?.isOn == true ? String(localized: "Manage…") : String(localized: "Set Up…"), .alerts)
            Divider().padding(.vertical, 2)
            row(String(localized: "Dynamic DNS"), ddnsText, care.ddnsNote == nil ? .secondary : .orange, care.ddnsNow == nil ? String(localized: "Set Up…") : String(localized: "Manage…"), .ddns)
            Divider().padding(.vertical, 2)
            row(String(localized: "Reach Home"), homeText, homeColor, reach.home.map { $0.state == .off } ?? true ? String(localized: "Set Up…") : String(localized: "Manage…"), .home)
            Divider().padding(.vertical, 2)
            if amnezia {
                row(String(localized: "Stronger Disguise"), disguiseText, disguise.note == nil ? .secondary : .orange, String(localized: "Manage…"), .disguise)
                Divider().padding(.vertical, 2)
            }
            row(String(localized: "Backup"), String(localized: "An encrypted copy of the server's keys and devices, for this iPhone's Files or another place."), .secondary, String(localized: "Back Up…"), .backup)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(18, padding: 14)
    }

    private var privacyText: String {
        if let n = care.privacyNote { return n }
        return care.privacy.map { $0.headline + ". " + $0.summary(server) } ?? String(localized: "What devices can reach, and what is kept about them.")
    }
    private var privacyColor: Color { care.privacyNote != nil || care.privacy?.allGood == false ? .orange : .secondary }

    private var auditText: String {
        if let n = care.auditNote { return n }
        return care.findings.map(SecurityAudit.summary) ?? String(localized: "Checks the server's SSH, updates, file permissions and more.")
    }
    private var auditColor: Color { care.auditNote != nil || SecurityAudit.problems(care.findings ?? []) > 0 ? .orange : .secondary }

    private var ddnsText: String {
        if let n = care.ddnsNote { return n }
        if let d = care.ddnsNow { return d.fine ? String(localized: "\(d.name) leads to this server.") : String(localized: "\(d.name) needs a look.") }
        return care.ddnsKnown ? String(localized: "Off: profiles and links have the server's IP.") : String(localized: "A name that follows the server's IP, if it changes.")
    }

    private var disguiseText: String {
        if let n = disguise.note { return n }
        if let d = disguise.disguise { return String(localized: "\(d.stronger) of \(d.devices.count) devices use the stronger one") }
        return String(localized: "Harder for a network to recognise and block.")
    }

    private var homeText: String {
        if let n = reach.note { return n }
        if let h = reach.home, h.state != .off { return h.headline }
        return String(localized: "Your files, printer and cameras, from anywhere")
    }
    private var homeColor: Color { reach.note != nil || reach.home?.state == .lost || reach.home?.problem != nil ? .orange : .secondary }

    private func row(_ title: String, _ detail: String, _ tint: Color, _ button: String, _ sheet: CareSheet) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(button) { open(sheet) }.font(.subheadline.weight(.semibold)).disabled(busy)
        }
    }
}

// MARK: security audit

struct SecurityAuditSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var care: ServerCare
    @State private var confirming = false
    @State private var fixing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        if care.auditing && care.findings == nil || fixing {
                            HStack(spacing: 8) { ProgressView(); Text(fixing ? "Hardening \(server)…" : "Auditing \(server)…").foregroundStyle(.secondary) }
                        }
                        if let f = care.findings, !fixing { ForEach(f) { row($0) } }
                        if let e = error ?? care.auditNote { Text(e).font(.footnote).foregroundStyle(.red) }
                    } footer: {
                        Text("Checks SSH hardening, fail2ban, automatic updates, file permissions, key age, and listening ports.")
                    }
                    if let f = care.findings, SecurityAudit.problems(f) > 0, !fixing {
                        Section {
                            Button("Apply Safe Hardening") { confirming = true }.disabled(care.auditing)
                        } footer: {
                            Text("Tightens the permissions of the secret files, turns off SSH password login (only when a key login exists) and MPTCP. Nothing is changed that could lock you out.")
                        }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Security Audit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Check Again") { check() }.disabled(care.auditing || fixing) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(fixing) }
            }
            .confirmationDialog("Apply safe hardening to \(server)?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Apply") { fix() }
            } message: {
                Text("This tightens the permissions on the server's secret files, turns off MPTCP in the kernel (no VPN here needs it; Reality and the add-ons may restart for a moment), and turns off SSH password login, but only if a key login exists. Nothing else changes.")
            }
        }
        .interactiveDismissDisabled(fixing)
        .task { if care.findings == nil { check() } }
    }

    private func row(_ f: AuditFinding) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: f.level == .ok ? "checkmark.circle.fill" : f.level == .fail ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(f.level == .ok ? Palette.online : f.level == .fail ? Color.red : .orange)
                .accessibilityLabel(f.level == .ok ? String(localized: "OK") : f.level == .fail ? String(localized: "Problem") : String(localized: "Warning"))
            Text(f.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func check() {
        error = nil
        Task { await care.audit(server, store) }
    }

    private func fix() {
        fixing = true; error = nil
        store.change {
            defer { fixing = false }
            error = await care.audit(server, store, harden: true)
        }
    }
}

// MARK: alerts

struct AlertsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var care: ServerCare
    @State private var kind = AlertsSetup.Kind.ntfy
    @State private var address = ""
    @State private var token = ""
    @State private var chat = ""
    @State private var beat = ""
    @State private var lang = AlertsSetup.language(Bundle.main.preferredLocalizations.first)
    @State private var working = false
    @State private var confirmOff = false
    @State private var message: (text: String, ok: Bool)?

    private var ready: Bool { AlertsSetup.ready(kind, address: address, token: token, chat: chat) }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        if let a = care.alerts {
                            if a.isOn {
                                LabeledContent("On", value: a.kindName)
                                if let e = a.error { Text("The last message couldn't be sent: \(e)").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                                HStack {
                                    Button("Send a Test") { run { await test() } }
                                    Spacer()
                                    Button("Turn Off…", role: .destructive) { confirmOff = true }
                                }
                                .buttonStyle(.borderless)
                            } else { Text("Off").foregroundStyle(.secondary) }
                        } else if let n = care.alertsNote { Text(n).foregroundStyle(.red) }
                        else { HStack(spacing: 8) { ProgressView(); Text("Checking \(server)…").foregroundStyle(.secondary) } }
                    } footer: {
                        Text("A server can message you by itself, also while this iPhone is off: when a VPN stops working, the server restarts or gets a new IP, memory or disk passes 90%, or a device reaches its limit or last day. The messages name the server and the device, and go through the service you choose.")
                    }
                    if care.alerts != nil {
                        Section {
                            Picker("Send with", selection: $kind) {
                                Text(verbatim: "ntfy").tag(AlertsSetup.Kind.ntfy); Text(verbatim: "Telegram").tag(AlertsSetup.Kind.telegram); Text("Webhook").tag(AlertsSetup.Kind.webhook)
                            }
                            .pickerStyle(.segmented)
                            switch kind {
                            case .ntfy:
                                field("Address", $address, "https://ntfy.sh/your-topic", url: true)
                                secret("Access token (if it needs one)", $token)
                            case .telegram:
                                secret("Bot token", $token)
                                field("Chat ID", $chat, "123456789", url: false)
                            case .webhook:
                                field("Address", $address, "https://", url: true)
                            }
                            Picker("Messages in", selection: $lang) { Text(verbatim: "English").tag("en"); Text(verbatim: "简体中文").tag("zh-Hans") }
                            Button("Save and Send a Test") { run { await save() } }.disabled(!ready)
                        } header: { Text(care.alerts?.isOn == true ? "Replace" : "Set up").textCase(nil) } footer: {
                            Text(about(kind) + " " + String(localized: "Kept on the server, readable by root. It's not kept on this iPhone and can't be shown again."))
                        }
                        Section {
                            if let host = care.alerts?.heartbeat {
                                LabeledContent("Sending to", value: host)
                                if let e = care.alerts?.heartbeatError { Text("The last heartbeat couldn't be sent: \(e)").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                            }
                            field("Heartbeat address", $beat, "https://hc-ping.com/…", url: true)
                            Button(care.alerts?.heartbeat == nil ? "Start Heartbeat" : "Replace Heartbeat") { run { await startBeat() } }
                                .disabled(AlertsSetup.heartbeat(beat) == nil)
                            if care.alerts?.heartbeat != nil { Button("Stop Heartbeat", role: .destructive) { run { await stopBeat() } } }
                        } header: { Text("Heartbeat").textCase(nil) } footer: {
                            Text("\(server) fetches an address every 5 minutes. A service such as healthchecks.io, or an Uptime Kuma push monitor, tells you when the pings stop, also when \(server) is down. This works without alerts being set up.")
                        }
                    }
                    if working { HStack(spacing: 8) { ProgressView(); Text("Working on \(server)…").foregroundStyle(.secondary) } }
                    if let message { Text(message.text).font(.callout).foregroundStyle(message.ok ? Color.green : .red).fixedSize(horizontal: false, vertical: true) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .disabled(working)
            .navigationTitle("Server Alerts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(working) } }
            .confirmationDialog("Turn off alerts from \(server)?", isPresented: $confirmOff, titleVisibility: .visible) {
                Button("Turn Off", role: .destructive) { run { await off() } }
            } message: { Text("The server forgets the address. To turn them on again, enter it again.") }
        }
        .interactiveDismissDisabled(working)
        .onChange(of: kind) { token = ""; message = nil }
        .onDisappear { token = ""; address = ""; chat = ""; beat = "" }       // (none of it is kept)
        .task { if care.alerts == nil { await care.loadAlerts(server, store) } }
    }

    private func about(_ k: AlertsSetup.Kind) -> String {
        switch k {
        case .ntfy: return String(localized: "Install the ntfy app and subscribe to a topic with a name nobody can guess: anyone who knows it can read it.")
        case .telegram: return String(localized: "Make a bot with @BotFather and send it a message first, or it can't write to you.")
        case .webhook: return String(localized: "Gets a POST with JSON. Slack and Discord webhook addresses work.")
        }
    }

    private func field(_ title: LocalizedStringKey, _ text: Binding<String>, _ prompt: String, url: Bool) -> some View {
        TextField(title, text: text, prompt: Text(verbatim: prompt))
            .keyboardType(url ? .URL : .asciiCapable).textContentType(url ? .URL : nil).textInputAutocapitalization(.never).autocorrectionDisabled()
    }
    private func secret(_ title: LocalizedStringKey, _ text: Binding<String>) -> some View {
        SecureField(title, text: text).textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private func run(_ what: @escaping () async -> Void) {
        working = true; message = nil
        store.change { defer { working = false }; await what() }
    }

    private func save() async {
        let r = await care.setUpAlerts(kind, address: address, token: token, chat: chat, lang: lang, server, store)
        // (what isn't on the server for sure stays typed)
        if r.saved { token = ""; address = ""; chat = "" }
        message = (r.text, r.ok)
    }
    private func test() async { message = await care.testAlerts(server, store) }
    private func off() async { if let e = await care.turnOffAlerts(server, store) { message = (e, false) } }
    private func startBeat() async {
        if let e = await care.setHeartbeat(beat, server, store) { message = (e, false) } else { beat = "" }
    }
    private func stopBeat() async { if let e = await care.setHeartbeat(nil, server, store) { message = (e, false) } }
}

// MARK: dynamic DNS

struct DynamicDNSSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var care: ServerCare
    @ObservedObject var live: ServerLive
    @State private var provider = DynamicDNS.Provider.duckdns
    @State private var name = ""
    @State private var token = ""
    @State private var working: String?
    @State private var confirmOff = false
    @State private var error: String?
    /// Asked before a name takes the place of the one Pocket ID is on
    @State private var renaming: (new: String, pocket: String)?

    private var typed: Bool { DynamicDNS.validName(name, provider) && (!provider.needsToken || DynamicDNS.tokenInput(token) != nil) }
    private var hasPocketID: Bool { live.addons.contains { $0.id == "pocketid" } }
    private var offMessage: String {
        let said = String(localized: "Profiles and links have the server's IP again. The name is left where it points.")
        guard hasPocketID, let d = care.ddnsNow else { return said }
        return sentences(said, DynamicDNS.pocketIDWarning(d.name))
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let d = care.ddnsNow {
                        Section {
                            LabeledContent(d.providerName, value: d.name)
                            Text(d.statusText).font(.callout).foregroundStyle(d.fine ? Color.secondary : .orange).fixedSize(horizontal: false, vertical: true)
                            Button("Turn Off Dynamic DNS…", role: .destructive) { confirmOff = true }
                        } footer: {
                            // (nothing moves a name of one's own to a new address)
                            if d.isOwn { Text(DynamicDNS.ownExplanation) }
                            else { Text("Without a static IP the server gets a new address when it starts. Dynamic DNS moves \(d.name) to it, so devices whose profiles have that name follow by themselves.") }
                        }
                    } else if care.ddnsKnown {
                        Section {
                            Picker("Provider", selection: $provider) { ForEach(DynamicDNS.Provider.allCases) { Text(verbatim: $0.label).tag($0) } }.pickerStyle(.segmented)
                            TextField("Dynamic DNS name", text: $name, prompt: Text(verbatim: provider == .duckdns ? "mytokyo" : "vpn.example.com"))
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            if provider.needsToken {
                                SecureField("Dynamic DNS token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                            Button("Use This Name") { use() }.disabled(!typed)
                                .confirmationDialog(Text("Use \(renaming?.new ?? "")?"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), titleVisibility: .visible) {
                                    Button("Use This Name", role: .destructive) { set(provider) }
                                } message: { Text(DynamicDNS.pocketIDWarning(renaming?.pocket ?? "")) }
                        } header: { Text("Set up").textCase(nil) } footer: {
                            if provider.needsToken {
                                Text(provider == .cloudflare ? "A name in a domain of yours on Cloudflare, and an API token that may edit its DNS (Zone → DNS → Edit)."
                                     : "A free name from duckdns.org, and the token of that account. On some networks in China duckdns.org names don't always resolve; a domain of your own works better.")
                                + Text(" ") + Text("The token goes to \(server) and is kept there, readable by root. It's not kept on this iPhone and can't be shown again.")
                            } else { Text(DynamicDNS.ownExplanation) }
                        }
                    } else if let n = care.ddnsNote { Text(n).foregroundStyle(.red) }
                    else { HStack(spacing: 8) { ProgressView(); Text("Checking \(server)…").foregroundStyle(.secondary) } }
                    if let working { HStack(spacing: 8) { ProgressView(); Text(working).foregroundStyle(.secondary) } }
                    if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .disabled(working != nil)
            .navigationTitle("Dynamic DNS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(working != nil) } }
            .confirmationDialog("Turn off dynamic DNS?", isPresented: $confirmOff, titleVisibility: .visible) {
                Button("Turn Off", role: .destructive) { set(nil) }
            } message: { Text(offMessage) }
        }
        .interactiveDismissDisabled(working != nil)
        .onDisappear { token = "" }
        .task { if !care.ddnsKnown { await care.loadDDNS(server, store) } }
    }

    /// Pocket ID keeps its own name while dynamic DNS is off: another one is asked about first.
    private func use() {
        guard hasPocketID else { set(provider); return }
        let new = DynamicDNS.fullName(name, provider)
        working = String(localized: "Checking \(server)…")
        Task {
            let read = try? await store.run(server, DynamicDNS.pocketIDNameCommand, timeout: 60)
            working = nil
            if let pocket = DynamicDNS.pocketIDName(read?.text ?? ""), pocket != new { renaming = (new, pocket) }
            else { set(provider) }
        }
    }

    private func set(_ p: DynamicDNS.Provider?) {
        working = p == nil ? String(localized: "Turning off dynamic DNS…") : String(localized: "Turning on dynamic DNS… This can take a few minutes.")
        error = nil
        let (n, t) = (name, token)
        store.change {
            defer { working = nil }
            error = await care.setDDNS(p, name: n, token: t, server, store, live: live)
            token = ""
            if error == nil { name = "" }
        }
    }
}

// MARK: backup

struct BackupSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var care: ServerCare
    @State private var pass = ""
    @State private var again = ""
    @State private var making = false
    @State private var file: URL?
    @State private var error: String?

    private var problem: BackupFile.Problem? { BackupFile.problem(pass, again) }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let file {
                        Section {
                            Label("The backup is made.", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.online)
                            ShareLink(item: file) { Label("Save or Share the Backup…", systemImage: "square.and.arrow.up") }
                            Text(verbatim: file.lastPathComponent).font(.footnote.monospaced()).foregroundStyle(.secondary)
                        } footer: {
                            Text("Put it somewhere other than this iPhone, such as iCloud Drive in Files. This copy on the iPhone is deleted when you close this.")
                        }
                    } else {
                        Section {
                            SecureField("Passphrase", text: $pass).textInputAutocapitalization(.never).autocorrectionDisabled()
                            SecureField("Passphrase again", text: $again).textInputAutocapitalization(.never).autocorrectionDisabled()
                            if !pass.isEmpty, let p = problem, p != .empty, !again.isEmpty || p == .short {
                                Text(BackupFile.words(p)).font(.footnote).foregroundStyle(.orange)
                            }
                            Button("Make Backup") { make() }.disabled(problem != nil || making)
                        } header: { Text("Passphrase").textCase(nil) } footer: {
                            Text("Without this passphrase the file is of no use: nobody can open it, and it can't be found out. Write it down somewhere else too. It isn't kept on this iPhone or on \(server).")
                        }
                        Section {
                            if making { HStack(spacing: 8) { ProgressView(); Text("Making the backup of \(server)…").foregroundStyle(.secondary) } }
                            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                        } footer: {
                            Text("It holds the server's keys, devices, limits, people and usage, and its alerts and dynamic DNS settings, encrypted. It's the same file the vpn-sync command and the Mac make. Restoring is done on the computer: vpn-sync restore, or Restore a Backup in VPN Sync on the Mac.")
                        }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .disabled(making)
            .navigationTitle("Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(making) } }
        }
        .interactiveDismissDisabled(making)
        .onDisappear { pass = ""; again = ""; if let file { ServerCare.discard(file) } }
    }

    private func make() {
        making = true; error = nil
        let p = pass
        store.change {
            defer { making = false }
            do { file = try await care.backup(server, passphrase: p, store); pass = ""; again = "" }
            catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: the overage guard

/// In the data allowance card: the server's own guard. Turning it on asks which devices to keep.
struct GuardRow: View {
    @EnvironmentObject var store: Store
    let server: String
    var open: () -> Void
    @State private var error: String?

    var body: some View {
        if let g = store.guards[server] {
            let changing = store.guardChanging.contains(server)
            Divider().padding(.vertical, 2)
            HStack(spacing: 8) {
                Toggle("Overage guard: pause devices at 95%", isOn: Binding(get: { g.on }, set: { on in if on { open() } else { turnOff() } }))
                    .font(.subheadline).disabled(changing)
                if changing { ProgressView().controlSize(.small) }
            }
            Text("The server does this by itself, also while this iPhone is off. Devices you keep are never paused; the others resume when the next month starts.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if g.on {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text([g.keptText, g.pausedText].compactMap { $0 }.reduce("") { $0.isEmpty ? $1 : sentences($0, $1) })
                        .font(.caption).foregroundStyle(g.kept.isEmpty || g.paused > 0 ? Color.orange : .secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Change…", action: open).font(.caption.weight(.semibold)).disabled(changing)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        } else if let n = store.guardNotes[server] {
            Text(n).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func turnOff() {
        error = nil
        store.change { error = await store.setGuard(server, keep: nil) }
    }
}

/// Which devices the guard never pauses, and turning it on (or saving that).
struct GuardSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var live: ServerLive
    @State private var keep: Set<String> = []
    @State private var started = false
    @State private var working = false
    @State private var error: String?

    /// The server's devices, and those it keeps already: they stay kept while the list of devices isn't there yet.
    private var names: [String] { ServerGuard.keepable(Array(Set(live.allDevices.map(\.name)).union(store.guards[server]?.kept ?? []))) }
    private var on: Bool { store.guards[server]?.on == true }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        ForEach(names, id: \.self) { n in
                            Button { if keep.contains(n) { keep.remove(n) } else { keep.insert(n) } } label: {
                                HStack {
                                    Text(live.title(n)).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: keep.contains(n) ? "checkmark.circle.fill" : "circle").foregroundStyle(keep.contains(n) ? Color.accentColor : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(keep.contains(n) ? .isSelected : [])
                        }
                    } header: { Text("Devices to keep").textCase(nil) } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            if let a = store.allowances[server] {
                                Text("At 95% of \(a.allowanceText) a month, \(server) pauses every device but the ones you keep, until the next month. A device you resume by hand stays resumed.")
                            }
                            if keep.isEmpty { Text(ServerGuard().keptText).foregroundStyle(.orange) }
                        }
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Overage Guard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(on ? "Save" : "Turn On") { apply() }.disabled(working || store.allowances[server] == nil || names.isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(working)
        .onAppear {
            guard !started else { return }
            started = true
            keep = Set(store.guards[server]?.kept ?? [])
        }
    }

    private func apply() {
        working = true; error = nil
        let k = names.filter { keep.contains($0) }
        store.change {
            defer { working = false }
            if let e = await store.setGuard(server, keep: k) { error = e } else { dismiss() }
        }
    }
}
