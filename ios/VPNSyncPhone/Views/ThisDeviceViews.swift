// This iPhone on the VPN of the person's own servers: the card above the servers, Set Up, and the sheet with what can be
// chosen. What it does is in apple/Engine/ThisDevice.swift. Only in builds with VPNSYNC_TUNNEL; never in the sample.
#if VPNSYNC_TUNNEL
import SwiftUI

extension ThisDevice {
    /// One for the app, whatever its windows and its store do.
    static let shared = ThisDevice(tunnel: TunnelEngine(), prefs: UserDefaults.standard, secrets: LinkKeychain(), phone: true)
    private static var begun = false

    /// At the app's start. `session`: whose store is the one now.
    static func begin(_ session: Session) {
        guard !begun else { return }
        begun = true
        // (a connection to a server from before the tunnel went up or down is dead)
        shared.turned = { [weak session] in
            guard let store = session?.store, !store.demo else { return }
            for l in store.live.values { store.disconnect(l.name); l.restart() }
        }
        Task { await shared.run() }
    }
}

extension Store {
    /// What this iPhone asks of the servers.
    var linkServers: LinkServers {
        LinkServers(
            exists: { [weak self] s in self?.server(s) != nil },
            hosts: { [weak self] s in self?.server(s)?.hosts ?? [] },
            profile: { [weak self] server, device in
                guard let self else { return nil }
                return try await Profiles.wireGuard(device, server: server, store: self)
            })
    }

    /// A command that gives `devices` new keys on `server`, or removes them: see ThisDevice.around. `stays`: it was said
    /// done, and the device is there all the same. What the command throws is thrown.
    func cuttingOff<T>(_ server: String, _ devices: [String], removes: Bool, stays: @escaping (T) -> Bool = { _ in false },
                       _ command: () async throws -> T) async throws -> T {
        if demo { return try await command() }
        var result: Result<T, Error>?
        await ThisDevice.shared.around(linkServers, server: server, devices: devices, removes: removes) {
            do {
                let value = try await command()
                result = .success(value)
                return stays(value) ? .notDone : .done
            } catch {
                result = .failure(error)
                return answerLost(error) ? .unsure : .notDone
            }
        }
        guard let result else { throw CancellationError() }
        return try result.get()
    }
}

extension Text {
    /// An alert's message, with what else there is to say.
    func adding(_ more: String?) -> Text {
        guard let more else { return self }
        return self + Text(verbatim: "\n\n" + more)
    }
}

extension ServerLive {
    /// vpn-remove-client when one of them may be this iPhone's own (ThisDevice.around); what went wrong, or nil.
    func removeAround(_ names: [String], _ store: Store) async -> String? {
        var failure: String?
        _ = try? await store.cuttingOff(name, names, removes: true, stays: { (gone: Bool) in !gone }) { () async -> Bool in
            do { _ = try await store.tool(name, "/usr/local/sbin/vpn-remove-client \(names.map(shellQuoted).joined(separator: " "))", timeout: 140 + 40 * names.count) }
            catch {
                failure = error.localizedDescription
                if answerLost(error) {
                    await store.waitForTools(name, seconds: 60)
                    if await refreshDevices(), !devices.contains(where: { names.contains($0.name) }) { failure = nil }
                }
            }
            // (of several, this iPhone's own can be gone though the command failed)
            if failure != nil, let mine = ThisDevice.shared.entry(name)?.device, await refreshDevices() { return !devices.contains { $0.name == mine } }
            return failure == nil
        }
        return failure
    }
}

// MARK: the card

struct ThisDeviceCard: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if !store.demo { ThisDeviceCardContent(t: .shared) }
    }
}

private struct ThisDeviceCardContent: View {
    @EnvironmentObject var store: Store
    @ObservedObject var t: ThisDevice
    @State private var settingUp: SetUpFor?
    @State private var sheet = false
    @State private var lifting: String?

    var body: some View {
        Group {
            if let blocks = t.leftOver { leftOver(blocks) }
            else if let chosen = t.chosen { card(chosen) }
            else if !store.servers.isEmpty { offer }
        }
        .sheet(item: $settingUp) { SetUpThisDeviceSheet(t: t, server: $0.server) }
        .background(Color.clear.sheet(isPresented: $sheet) { ThisDeviceSheet(t: t) })
    }

    private func leftOver(_ blocks: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(blocks ? "VPN Sync's block is still on this phone, and no profile here goes with it: nothing leaves outside the VPN until you disconnect."
                        : "VPN Sync's connection is still on this phone, and no profile here goes with it.")
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            problem
            Button("Disconnect") { t.disconnectLeftOver() }.buttonStyle(.bordered)
        }
        .card(16, padding: 12)
    }

    private var offer: some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").font(.title3).foregroundStyle(Dusk.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text("Use the VPN on This Phone").font(.subheadline.weight(.semibold))
                Text("Connect without another app.").font(.caption).foregroundStyle(.secondary)
                problem
            }
            Spacer(minLength: 4)
            Button("Set Up…") { settingUp = SetUpFor(server: store.servers.first?.name ?? "") }
                .buttonStyle(MainButtonStyle()).controlSize(.small)
        }
        .card(16, padding: 12)
    }

    private var color: Color {
        switch t.state {
        case .connected: return Palette.online
        case .connecting: return Dusk.ink
        case .noAnswer: return .orange
        case .off: return .secondary
        }
    }

    private var icon: String {
        switch t.state {
        case .connected: return "checkmark.shield.fill"
        case .connecting: return "arrow.triangle.2.circlepath"
        case .noAnswer: return "exclamationmark.shield"
        case .off: return "power"
        }
    }

    private func card(_ chosen: LinkEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { sheet = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.title3).foregroundStyle(color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: t.title).font(.subheadline.weight(.semibold))
                        Text("\(chosen.server) as \(store.live[chosen.server]?.title(chosen.device) ?? chosen.device)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let s = t.sentence {
                Text(verbatim: s).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            problem
            if t.state == .connected, let s = t.stats {
                HStack(spacing: 14) {
                    Label(formatBytes(Int64(clamping: s.received)), systemImage: "arrow.down")
                    Label(formatBytes(Int64(clamping: s.sent)), systemImage: "arrow.up")
                    TimelineView(.periodic(from: .now, by: 1)) { _ in Label(lasted(t.connectedFor() ?? 0), systemImage: "clock") }
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(spacing: 10) {
                if t.on { Button("Disconnect") { t.press() }.buttonStyle(.bordered) }
                else { Button("Connect") { t.press() }.buttonStyle(MainButtonStyle()) }
                if t.state == .noAnswer || t.note == .notReadable {
                    Button("Get Its Profile Again") {
                        if let lifts = t.blockLifts(store.linkServers, server: chosen.server) { lifting = lifts } else { getAgain(chosen.server) }
                    }
                    .buttonStyle(MainButtonStyle()).disabled(t.fetching != nil)
                }
            }
            .buttonBorderShape(.capsule).controlSize(.small)
            if t.fetching != nil {
                HStack(spacing: 8) { ProgressView(); Text("Getting its profile…").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .card(16, padding: 12)
        .alert("Get its profile again?", isPresented: Binding(get: { lifting != nil }, set: { if !$0 { lifting = nil } }), presenting: lifting) { _ in
            Button("Get Its Profile Again") { getAgain(chosen.server) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: $0) }
    }

    @ViewBuilder private var problem: some View {
        if let p = t.problem { Text(verbatim: p).font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
    }

    private func getAgain(_ server: String) {
        store.change { await t.getAgain(store.linkServers, server: server) }
    }
}

private struct SetUpFor: Identifiable {
    let server: String
    var id: String { server }
}

// MARK: Set Up

private struct SetUpThisDeviceSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var t: ThisDevice
    @State var server: String

    var body: some View {
        NavigationStack {
            if let live = store.live[server] { SetUpThisDeviceForm(t: t, server: $server, live: live).id(server) }
        }
        .toasts()
    }
}

private struct SetUpThisDeviceForm: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var t: ThisDevice
    @Binding var server: String
    @ObservedObject var live: ServerLive
    @State private var device: String?
    @State private var working = false
    @State private var unread = false
    @State private var error: String?
    @State private var adding = false

    var body: some View {
        Form {
            Group {
                if store.servers.count > 1 {
                    Section {
                        Picker("Server", selection: $server) { ForEach(store.servers) { Text(verbatim: $0.name).tag($0.name) } }.disabled(working)
                    }
                }
                Section("Which device is this phone on \(server)?") {
                    ForEach(live.devices) { d in
                        Button { device = d.name; error = nil } label: {
                            HStack {
                                Text(verbatim: live.title(d.name)).foregroundStyle(Color.primary)
                                Spacer()
                                if d.name == device { Image(systemName: "checkmark").foregroundStyle(Dusk.ink) }
                            }
                        }
                        .disabled(working)
                        .accessibilityAddTraits(d.name == device ? .isSelected : [])
                    }
                    if live.devices.isEmpty && unread {
                        Text("Couldn't read the devices on \(server).").foregroundStyle(.orange)
                        Button("Try Again", systemImage: "arrow.clockwise") { Task { await read() } }
                    } else if live.devices.isEmpty {
                        HStack(spacing: 10) { ProgressView(); Text("Asking \(server)…").foregroundStyle(.secondary) }
                    }
                    Button("New Device…", systemImage: "plus") { adding = true }.disabled(working)
                }
                if let d = device, live.wgOnline(d) {
                    Section {
                        Text("\(live.title(d)) is connected with WireGuard right now. If that isn't this phone, choose another device or add a new one: two can't use one at the same time.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                if let error { Section { Text(verbatim: error).foregroundStyle(.red) } }
                if working { Section { HStack(spacing: 10) { ProgressView(); Text("Getting its profile…").foregroundStyle(.secondary) } } }
            }
            .listRowBackground(Dusk.panel)
        }
        .duskList()
        .navigationTitle("Set Up")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
            ToolbarItem(placement: .confirmationAction) { Button("Set Up", action: setUp).disabled(working || device == nil) }
        }
        .interactiveDismissDisabled(working)
        .sheet(isPresented: $adding) { AddDeviceSheet(server: server, live: live) }
        .task { await read() }
    }

    private func read() async {
        unread = false
        if !(await live.refreshDevices()) { unread = live.devices.isEmpty }
    }

    private func setUp() {
        guard let device, !working else { return }
        working = true; error = nil
        let s = server
        store.change {
            do {
                try await t.setUp(store.linkServers, server: s, device: device)
                // (also the one to connect through, when another server is the one now)
                if let e = t.entry(s) { t.choose(e) }
                dismiss()
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

// MARK: the sheet This Phone

private struct ThisDeviceSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var t: ThisDevice
    @State private var settingUp: SetUpFor?
    @State private var stopping = false
    @State private var probing = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    through
                    choices
                    if t.away { trusted }
                    blocking
                    if let p = t.problem { Section { Text(verbatim: p).foregroundStyle(.red) } }
                    Section {
                        Button("Stop Using the VPN on This Phone…", role: .destructive) { stopping = true }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("This Phone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $settingUp) { SetUpThisDeviceSheet(t: t, server: $0.server) }
            // (its last profile went, with its server or its device: there's nothing left to choose)
            .onChange(of: t.profiles.isEmpty) { if t.profiles.isEmpty { dismiss() } }
            .alert("Stop Using the VPN on This Phone?", isPresented: $stopping) {
                Button("Stop Using", role: .destructive) { t.stopUsing() }
                Button("Cancel", role: .cancel) {}
            } message: {
                let on = t.profiles.map(\.server).joined(separator: listSep)
                if t.profiles.count == 1 { Text("Its profile is removed from this phone. The device stays on \(on).") }
                else { Text("Its profiles are removed from this phone. The devices stay on \(on).") }
            }
        }
        .toasts()
    }

    private var through: some View {
        Section("Connect through") {
            ForEach(store.servers) { s in
                Button { go(s.name) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: s.name).foregroundStyle(Color.primary)
                            Group {
                                if let e = t.entry(s.name) { Text("as \(store.live[s.name]?.title(e.device) ?? e.device)") } else { Text("Set Up…") }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if t.chosen?.server == s.name { Image(systemName: "checkmark").foregroundStyle(Dusk.ink) }
                    }
                }
                .accessibilityAddTraits(t.chosen?.server == s.name ? .isSelected : [])
            }
            if store.servers.count > 1 {
                if probing { HStack(spacing: 10) { ProgressView(); Text("Probing…").foregroundStyle(.secondary) } }
                else { Button("Best Server Now", systemImage: "gauge.with.dots.needle.67percent") { Task { await best() } } }
            }
        }
    }

    private var choices: some View {
        Section {
            Toggle("Connect when this phone starts", isOn: Binding(get: { t.atStart }, set: { t.setAtStart($0) }))
            Toggle("Connect away from Wi-Fi you trust", isOn: Binding(get: { t.away }, set: { t.setAway($0) }))
            if t.away {
                ForEach([AutoConnect.Mode.away, .mobile]) { mode in
                    let chosen = t.mobileOnly == (mode == .mobile)
                    Button { t.setMobileOnly(mode == .mobile) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title).foregroundStyle(Color.primary)
                                Text(mode.about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if chosen { Image(systemName: "checkmark").foregroundStyle(Dusk.ink) }
                        }
                    }
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        } footer: {
            if t.atStart || t.away { Text("Disconnect also stops it connecting by itself, until you press Connect.") }
        }
    }

    private var trusted: some View {
        Section("Wi-Fi you trust") {
            ForEach(t.trusted, id: \.self) { n in
                HStack {
                    Text(verbatim: n)
                    Spacer()
                    Button { t.distrust(n) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).accessibilityLabel(Text("Stop trusting \(n)"))
                }
            }
            if t.trusted.isEmpty { Text("No Wi-Fi is trusted yet, so VPN Sync connects on all of them.").font(.footnote).foregroundStyle(.secondary) }
            HStack {
                TextField("Name of the Wi-Fi", text: $name).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.done).onSubmit(trust)
                Button("Add", action: trust).buttonStyle(.borderless)
                    .disabled(AutoConnect.clean(name).isEmpty || AutoConnect.problem(name, in: t.trusted) != nil)
            }
            if let p = AutoConnect.problem(name, in: t.trusted) { Text(verbatim: p).font(.footnote).foregroundStyle(.orange) }
            else { Text("Exactly as the device shows it, with capitals.").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var blocking: some View {
        Section {
            Toggle("Block the internet without the VPN", isOn: Binding(get: { t.block }, set: { t.setBlock($0) }))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: t.blockSays)
                Text("If the part that connects stops unexpectedly, the block ends too.")
            }
        }
    }

    private func trust() {
        let n = AutoConnect.clean(name)
        guard !n.isEmpty, AutoConnect.problem(n, in: t.trusted) == nil else { return }
        t.trust(n); name = ""
    }

    /// Through `server`: at once when this iPhone is set up there, else it's set up first.
    private func go(_ server: String) {
        if let e = t.entry(server) { t.choose(e) } else { settingUp = SetUpFor(server: server) }
    }

    private func best() async {
        // (the check would go through the VPN)
        guard !t.on else { store.show(String(localized: "Disconnect to check for blocked ports. Now the check would go through the VPN.")); return }
        probing = true
        let lives = store.servers.compactMap { store.live[$0.name] }
        await withTaskGroup(of: Void.self) { g in
            for l in lives { g.addTask { await l.checkReach() } }
        }
        probing = false
        let ranked = ServerRank.rank(store.servers.map { ($0.name, store.live[$0.name]?.reach) }) { store.live[$0]?.notRunning($1) ?? false }
        if let s = (ranked.first { $0.reachable && $0.openVPNs > 0 } ?? ranked.first { $0.reachable })?.server { go(s) }
        else { store.show(String(localized: "No server answered.")) }
    }
}
#endif
