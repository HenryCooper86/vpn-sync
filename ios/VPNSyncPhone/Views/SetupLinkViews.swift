// A device's setup link (vpn-sub invite): a page that can be opened once, with its profiles and what to
// install. The server keeps only the link's fingerprint, so the link is shown when it's made and not again.
import SwiftUI

/// Loaded by the device's sheet, like its subscription.
@MainActor
final class DeviceSetupLink: ObservableObject {
    @Published private(set) var open: SetupLink.Invite?
    @Published private(set) var address: String?
    @Published private(set) var note: String?
    @Published private(set) var working = false
    /// The server's tools have setup links.
    @Published private(set) var known = false

    func load(_ device: String, server: String, store: Store) async {
        do { try await read(device, server, store) } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }

    private func read(_ device: String, _ server: String, _ store: Store) async throws {
        let out = try await store.newTool(server, "vpn-sub", "invites", timeout: 30)
        known = true; note = nil
        open = SetupLink.invite(in: out, for: device)
        if open == nil { address = nil }
    }

    func make(_ device: String, hours: Int, server: String, store: Store) async {
        await work {
            let out = try await store.newTool(server, "vpn-sub", "invite", "\(shellQuoted(device)) --hours \(hours)", timeout: 60)
            guard let a = SetupLink.address(in: out) else { throw StoreError.failed(String(localized: "The server made no link.")) }
            try? await self.read(device, server, store)
            self.address = a
        }
    }

    /// The page for connecting automatically. (The Wi-Fi names go over stdin.)
    func makeAuto(_ device: String, _ mode: AutoConnect.Mode, _ wifi: [String], server: String, store: Store) async {
        await work {
            let c = AutoConnect.command(shellQuoted(device), mode, wifi)
            let out = try await store.newTool(server, "vpn-sub", c.words[0], c.words.dropFirst().joined(separator: " "), stdin: c.stdin, timeout: 60)
            guard let a = SetupLink.address(in: out) else { throw StoreError.failed(String(localized: "The server made no link.")) }
            try? await self.read(device, server, store)
            self.address = a
        }
    }

    func takeBack(_ device: String, server: String, store: Store) async {
        await work {
            _ = try await store.newTool(server, "vpn-sub", "uninvite", shellQuoted(device), timeout: 60)
            self.address = nil
            try await self.read(device, server, store)
        }
    }

    private func work(_ what: () async throws -> Void) async {
        guard !working else { return }
        working = true; note = nil
        defer { working = false }
        do { try await what() } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }
}

/// Nothing while subscriptions are off: the subscription section above says so.
struct SetupLinkSection: View {
    @EnvironmentObject var store: Store
    @ObservedObject var setup: DeviceSetupLink
    @ObservedObject var sub: DeviceSubscription
    let server: String
    let device: String
    let title: String
    /// Opens Connect Automatically (nil: this device can't).
    var automatic: (() -> Void)?
    @Binding var qr: String?
    @State private var hours = 24
    @State private var confirmBack = false

    var body: some View {
        if sub.state?.on == true, setup.known || setup.note != nil {
            Section {
                if let a = setup.address {
                    HStack {
                        Label("Setup link", systemImage: "wand.and.stars")
                        Spacer()
                        Button { qr = a } label: { Image(systemName: "qrcode") }.buttonStyle(.borderless)
                            .accessibilityLabel("QR code of the setup link")
                        Button { copySecret(a); store.show(String(localized: "Setup link copied")) } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).accessibilityLabel("Copy Setup Link")
                        ShareLink(item: a) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                            .accessibilityLabel("Share the setup link")
                    }
                }
                if let o = setup.open {
                    Text(o.opened.map { String(localized: "Opened \(relative($0)). It's gone 15 minutes after that.") }
                         ?? String(localized: "Can be opened until \(o.ends.formatted(date: .abbreviated, time: .shortened)).")).font(.footnote).foregroundStyle(.secondary)
                    Button("Take It Back", systemImage: "xmark.circle", role: .destructive) { confirmBack = true }.disabled(setup.working)
                        .confirmationDialog("Take back \(title)'s setup link?", isPresented: $confirmBack, titleVisibility: .visible) {
                            Button("Take It Back", role: .destructive) { store.change { await setup.takeBack(device, server: server, store: store) } }
                        } message: { Text("The link stops working at once. Profiles that were already downloaded keep working.") }
                }
                if setup.known {
                    Picker("Can be opened for", selection: $hours) {
                        ForEach([1, 6, 24, 72, 168], id: \.self) { h in Text(span(h)).tag(h) }
                    }
                    Button(setup.open == nil ? String(localized: "Make Setup Link") : String(localized: "Make a New One"), systemImage: "wand.and.stars") {
                        store.change { await setup.make(device, hours: hours, server: server, store: store) }
                    }
                    .disabled(setup.working)
                }
                if setup.known, let automatic { Button("Connect Automatically…", systemImage: "wifi", action: automatic).disabled(setup.working) }
                if setup.working { HStack { ProgressView(); Text("One moment…").foregroundStyle(.secondary) } }
                if let n = setup.note { Text(n).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Setup link") } footer: {
                if setup.known { Text(setup.open == nil ? SetupLink.about : SetupLink.about + " " + String(localized: "A new link replaces the one before.")) }
            }
        }
    }

    private func span(_ h: Int) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = h < 48 ? [.hours] : [.days]
        return Duration.seconds(h * 3600).formatted(.units(allowed: units, width: .wide))
    }
}

/// What makes a device a guest's: its last day, its data cap, and the mark that guest cleanup goes by.
enum GuestRule: CaseIterable {
    case lastDay, cap, mark

    /// What it means that it's missing.
    var missing: String {
        switch self {
        case .lastDay: String(localized: "It has no last day: its internet doesn't end by itself.")
        case .cap: String(localized: "It has no data cap.")
        case .mark: String(localized: "It isn't marked as a guest pass, so cleaning up expired guests leaves it there.")
        }
    }
}

extension Store {
    /// Sets them on a guest's new device. What fails is tried once more, over a new connection when the first one is
    /// gone. Returns what is still missing then, and why.
    func setGuestRules(_ dev: String, on server: String, _ rules: [GuestRule] = GuestRule.allCases, days: Int, capGB: Int,
                       timeout: Int = 30, step: (GuestRule) -> Void = { _ in }) async -> (missing: [GuestRule], why: String?) {
        var left = rules.filter { $0 != .cap || capGB > 0 }, why: String?
        for again in [false, true] where !left.isEmpty {
            if again { await dropIfGone(server) }
            why = nil
            var failed: [GuestRule] = [], unreachable = false
            for r in left {
                if unreachable { failed.append(r); continue }
                step(r)
                do {
                    switch r {
                    case .lastDay: _ = try await newTool(server, "vpn-usage", "expire", "\(shellQuoted(dev)) \(GuestPass.lastDay(days: days))\(timeZoneArg)", timeout: timeout)
                    case .cap: _ = try await newTool(server, "vpn-usage", "limit", "\(shellQuoted(dev)) --monthly \(capGB)G --action pause\(timeZoneArg)", timeout: timeout)
                    case .mark: _ = try await newTool(server, "vpn-usage", "guest", shellQuoted(dev), timeout: timeout)
                    }
                } catch {
                    // (older servers don't know the mark, nor the cleanup that goes by it)
                    if r == .mark, error.localizedDescription == toolsTooOld(server) { continue }
                    failed.append(r); why = why ?? error.localizedDescription
                    unreachable = error is NotSent
                }
            }
            left = failed
        }
        return (left, left.isEmpty ? nil : why)
    }
}

/// One-tap temporary guest pass: creates a device, sets its last day and optional data cap,
/// and makes a 24-hour one-time setup link ready to share or scan.
struct GuestPassSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var live: ServerLive

    @State private var name = ""
    @State private var days = 7
    @State private var capGB = 10
    @State private var working = false
    @State private var stepText = ""
    @State private var error: String?
    @State private var createdName: String?
    /// What the device that was made still lacks.
    @State private var missing: [GuestRule] = []
    @State private var setupLink: String?

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var problem: String? {
        if cleanName.isEmpty { return nil }
        if cleanName.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}$"#, options: .regularExpression) == nil {
            return String(localized: "Use 1–15 letters, numbers, - or _, not starting with -.")
        }
        if live.allDevices.contains(where: { $0.name.lowercased() == cleanName.lowercased() }) {
            return String(localized: "\(cleanName) already exists.")
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let dev = createdName {
                        if missing.isEmpty {
                            Section {
                                Label("\(dev) is ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                                Text("Expires after \(ServerDay.label(GuestPass.lastDay(days: days)))\(capGB > 0 ? String(localized: " · \(capGB) GB cap") : "").")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        } else {
                            Section {
                                Label("\(dev) was made, but isn't set up as a guest", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                ForEach(missing, id: \.self) { Text($0.missing).font(.subheadline) }
                                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                                if working { HStack(spacing: 10) { ProgressView(); Text(stepText).foregroundStyle(.secondary) } }
                                Button("Set Again", systemImage: "arrow.clockwise") { working = true; store.change { await finish(dev, missing) } }.disabled(working)
                                Button("Remove \(dev)", systemImage: "trash", role: .destructive) { working = true; store.change { await remove(dev) } }.disabled(working)
                            }
                        }
                        if let link = setupLink {
                            Section("One-Time Setup Link") {
                                if let img = QRView.image(link) {
                                    Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                                        .frame(maxWidth: 220).padding(10)
                                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                                        .frame(maxWidth: .infinity)
                                }
                                Button("Copy Setup Link", systemImage: "doc.on.doc") { copySecret(link); store.show(String(localized: "Setup link copied")) }
                                ShareLink(item: link) { Label("Share Setup Link", systemImage: "square.and.arrow.up") }
                            }
                        } else if missing.isEmpty {
                            Section {
                                Text("Open \(dev) from the Devices list to share its WireGuard QR code or turn on Subscriptions for one-time setup links.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Section {
                            TextField("guest-1", text: $name)
                                .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Picker("Duration", selection: $days) {
                                Text("Today").tag(0); Text("3 days").tag(3); Text("7 days").tag(7); Text("30 days").tag(30)
                            }
                            Picker("Data cap", selection: $capGB) {
                                Text("None").tag(0); Text("5 GB").tag(5); Text("10 GB").tag(10); Text("25 GB").tag(25); Text("50 GB").tag(50)
                            }
                        } footer: {
                            if let p = problem { Text(p).foregroundStyle(.red) }
                            else { Text("Pauses automatically after \(ServerDay.label(GuestPass.lastDay(days: days)))\(capGB > 0 ? String(localized: " or at \(capGB) GB") : "").") }
                        }
                        if working {
                            Section { HStack(spacing: 10) { ProgressView(); Text(stepText).foregroundStyle(.secondary) } }
                        }
                        if let error { Section { Text(error).foregroundStyle(.red) } }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Guest Pass")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(createdName == nil ? "Cancel" : "Done") { dismiss() }.disabled(working) }
                if createdName == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        // (working from the tap on: a second tap before the task starts doesn't make a second device)
                        Button("Create") { working = true; store.change { await create() } }
                            .disabled(working || cleanName.isEmpty || problem != nil)
                    }
                }
            }
            .onAppear { if name.isEmpty { name = GuestPass.nextName(existing: live.allDevices.map(\.name)) } }
        }
        .toasts()
        .interactiveDismissDisabled(working)
    }

    private func create() async {
        let dev = cleanName
        working = true; error = nil
        defer { working = false }
        stepText = String(localized: "Creating \(dev)…")
        await live.refreshDevices()             // made elsewhere meanwhile: that one isn't this guest's
        guard problem == nil else { return }
        do {
            _ = try await store.tool(server, "/usr/local/sbin/vpn-add-client \(shellQuoted(dev))", timeout: 140)
        } catch {
            // with its answer lost, the device may be there all the same: the server says so once it's done with it
            if answerLost(error) { await store.waitForTools(server, seconds: 60) }
            let read = await live.refreshDevices()
            guard live.devices.contains(where: { $0.name == dev }) else {
                self.error = answerLost(error) && !read
                    ? String(localized: "\(error.localizedDescription) \(dev) may have been made on \(server) all the same: check its devices in VPN Sync before trying again.")
                    : error.localizedDescription
                return
            }
            guard answerLost(error) else {       // one of its VPNs failed: whether to keep it is yours to say
                missing = GuestRule.allCases.filter { $0 != .cap || capGB > 0 }
                self.error = error.localizedDescription
                createdName = dev
                return
            }
        }
        await finish(dev, GuestRule.allCases)
    }

    /// The last day, the cap and the mark; then the setup link, for a guest that has its limits.
    private func finish(_ dev: String, _ rules: [GuestRule]) async {
        working = true
        defer { working = false }
        let r = await store.setGuestRules(dev, on: server, rules, days: days, capGB: capGB) {
            stepText = $0 == .cap ? String(localized: "Setting data cap…") : String(localized: "Setting last day…")
        }
        await live.refreshDevices()
        await live.refreshUsage()
        // what the server has now counts, not the answer that didn't come
        let u = live.usage
        missing = r.missing.filter {
            switch $0 {
            case .lastDay: u?.expiry[dev] != GuestPass.lastDay(days: days)
            case .cap: u?.limits[dev].map { $0.monthly == Int64(capGB) << 30 && $0.pauses } != true
            case .mark: true
            }
        }
        error = missing.isEmpty ? nil : r.why
        if !missing.contains(.lastDay), !missing.contains(.cap) {
            stepText = String(localized: "Making setup link…")
            if let out = try? await store.newTool(server, "vpn-sub", "invite", "\(shellQuoted(dev)) --hours 24", timeout: 60),
               let addr = SetupLink.address(in: out) {
                setupLink = addr
            }
        }
        createdName = dev
    }

    private func remove(_ dev: String) async {
        stepText = String(localized: "Removing \(dev)…")
        defer { working = false }
        if await live.remove([dev]) { dismiss() }
    }
}

/// Combines one device's Reality / add-on share links across every server on this iPhone.
struct MultiServerLinksSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var picked = ""
    @State private var loading = false
    @State private var links: [String] = []
    @State private var matchedServers = 0
    @State private var error: String?

    private var candidateDevices: [String] {
        var counts: [String: Int] = [:]
        for s in store.servers {
            for d in store.live[s.name]?.allDevices ?? [] { counts[d.name, default: 0] += 1 }
        }
        return counts.keys.sorted { a, b in
            if counts[a] != counts[b] { return (counts[a] ?? 0) > (counts[b] ?? 0) }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if candidateDevices.isEmpty {
                        Text("No devices loaded yet. Open a server first.").foregroundStyle(.secondary)
                    } else {
                        Section {
                            Picker("Device", selection: $picked) {
                                ForEach(candidateDevices, id: \.self) { Text($0).tag($0) }
                            }
                            Button("Gather Links", systemImage: "arrow.down.circle") { Task { await gather() } }
                                .disabled(loading || picked.isEmpty)
                        } footer: {
                            Text("Fetches \(picked.isEmpty ? "the device" : picked)'s Reality, Hysteria2, Shadowsocks and TUIC links across all \(store.servers.count) servers so you can import them together.")
                        }
                        if loading { Section { HStack(spacing: 10) { ProgressView(); Text("Fetching links from servers…").foregroundStyle(.secondary) } } }
                        if let error { Section { Text(error).foregroundStyle(.red) } }
                        if !links.isEmpty {
                            Section {
                                Text(String(localized: "\(links.count) links across \(matchedServers == 1 ? String(localized: "1 server") : String(localized: "\(matchedServers) servers"))"))
                                    .font(.subheadline.weight(.medium))
                                Button("Copy All Links", systemImage: "doc.on.doc") {
                                    copySecret(links.joined(separator: "\n"))
                                    store.show(String(localized: "Copied \(links.count) links"))
                                }
                                ShareLink(item: links.joined(separator: "\n")) { Label("Share Links", systemImage: "square.and.arrow.up") }
                            }
                        }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Multi-Server Links")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { if picked.isEmpty { picked = candidateDevices.first ?? "" } }
            .onChange(of: picked) { links = []; error = nil }
        }
    }

    private func gather() async {
        let dev = picked
        guard !dev.isEmpty else { return }
        loading = true; error = nil; links = []; matchedServers = 0
        var collected: [(server: String, links: [String])] = []
        for s in store.servers {
            guard let files = try? await Profiles.fetch(dev, server: s.name, store: store) else { continue }
            let uris = files.filter { $0.url.pathExtension == "txt" }.flatMap {
                ((try? String(contentsOf: $0.url, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init)
            }
            if !uris.isEmpty { collected.append((s.name, uris)) }
        }
        Profiles.clear()
        matchedServers = collected.count
        links = GuestPass.combineLinks(collected)
        if links.isEmpty { error = String(localized: "No Reality or add-on links found for \(dev) on any server.") }
        loading = false
    }
}

/// Lost-Device Panic Button on iPhone: revokes old keys/certs, rotates subscription token, and
/// issues a fresh 24-hour one-time setup link for the replacement device.
struct LostDeviceSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    let device: String
    @ObservedObject var live: ServerLive

    @State private var working = false
    @State private var stepText = ""
    @State private var done = false
    @State private var newLink: String?
    @State private var error: String?
    /// Another server it still gets in to.
    @State private var also: String?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if done {
                        Section {
                            Label("Old keys revoked & new keys ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Text("The lost device can no longer connect to \(server).")
                                .font(.footnote).foregroundStyle(.secondary)
                            if let also { Text(also).font(.footnote).foregroundStyle(.orange) }
                        }
                        if let link = newLink {
                            Section("New One-Time Setup Link") {
                                if let img = QRView.image(link) {
                                    Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                                        .frame(maxWidth: 220).padding(10)
                                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                                        .frame(maxWidth: .infinity)
                                }
                                Button("Copy New Setup Link", systemImage: "doc.on.doc") { copySecret(link); store.show(String(localized: "Setup link copied")) }
                                ShareLink(item: link) { Label("Share Setup Link", systemImage: "square.and.arrow.up") }
                            }
                        } else {
                            Section {
                                Text("Open \(device) again to share its new WireGuard QR code or turn on Subscriptions for one-time setup links.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Section {
                            Text("Immediately revokes \(live.title(device))'s OpenVPN certificate, replaces its WireGuard, Reality and add-on keys, rotates its subscription link, and creates a fresh setup link for the replacement device.")
                                .font(.subheadline)
                        } footer: {
                            Text("The lost device will be disconnected immediately and its old profiles will stop working permanently.").foregroundStyle(.red)
                        }
                        if working { Section { HStack(spacing: 10) { ProgressView(); Text(stepText).foregroundStyle(.secondary) } } }
                        if let error { Section { Text(error).foregroundStyle(.red) } }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Lost Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(done ? "Done" : "Cancel") { dismiss() }.disabled(working) }
                if !done {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Revoke & Re-issue", role: .destructive) { store.change { await execute() } }.disabled(working)
                    }
                }
            }
        }
    }

    private func execute() async {
        working = true; error = nil
        do {
            stepText = String(localized: "Revoking old keys…")
            _ = try await store.newTool(server, "vpn-rekey", shellQuoted(device), timeout: 180)
            also = await store.alsoThere(server, [device], rekey: true)
            stepText = String(localized: "Rotating subscription…")
            _ = try? await store.newTool(server, "vpn-sub", "rotate", shellQuoted(device), timeout: 40)
            stepText = String(localized: "Creating new setup link…")
            if let out = try? await store.newTool(server, "vpn-sub", "invite", "\(shellQuoted(device)) --hours 24", timeout: 60),
               let addr = SetupLink.address(in: out) {
                newLink = addr
            }
            await live.refreshDevices()
            done = true
        } catch {
            let said = await store.rekeyProblem(error, live.title(device), on: server)
            let there = error is NotSent ? nil : await store.alsoThere(server, [device], rekey: true, only: true)
            self.error = [said, there].compactMap { $0 }.joined(separator: " ")
            await live.refreshDevices()
        }
        working = false
    }
}
