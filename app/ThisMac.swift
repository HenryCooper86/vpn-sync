// This Mac on the VPN of the person's own servers: the card above the devices, Set Up, and the sheet with what can be
// chosen. What it does is in apple/Engine/ThisDevice.swift. Only in builds with VPNSYNC_TUNNEL.
#if VPNSYNC_TUNNEL
import SwiftUI
import AppKit

extension ThisDevice {
    /// One for the app, whatever its windows do. (Never made with a demo home: it would ask the system.)
    static let shared = ThisDevice(tunnel: TunnelEngine(), prefs: UserDefaults.standard, secrets: LinkKeychain(), phone: false)

    /// At the app's start.
    static func begin() {
        guard !isDemo else { return }
        // (a connection to a server from before the tunnel went up or down is dead)
        shared.turned = { Task { await Model.shared?.resetSharedConnections() } }
        Task { await shared.run() }
    }
}

extension Model {
    /// What this Mac asks of the servers. `sync`: false while a command of ours holds the Mac's files, which it syncs itself.
    func linkServers(sync: Bool = true) -> LinkServers {
        LinkServers(
            exists: { [weak self] s in self?.servers.contains(s) ?? false },
            hosts: { s in
                let i = ServerInfo(name: s)
                return [i.host, i.lastIP].filter { !$0.isEmpty }
            },
            profile: { [weak self] server, device in
                guard let self else { return nil }
                // (the profile is the file on the Desktop, which a sync brings up to date)
                if sync {
                    let (code, out) = await self.cli([server], label: String(localized: "Getting its profile…"))
                    guard code == 0 else { throw LinkProblem(text: self.toolError(server, out)) }
                    if server == self.server { await self.reloadAsync() }
                }
                guard let f = await Self.thisMacDevices(server).first(where: { $0.name == device })?.wg else { return nil }
                return try String(contentsOf: f, encoding: .utf8)
            })
    }

    /// The devices of a server as this Mac has their files.
    nonisolated static func thisMacDevices(_ server: String) async -> [Device] {
        await Task.detached(priority: .userInitiated) {
            let ip = (try? String(contentsOf: configDir.appendingPathComponent("\(server).last-ip"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return loadDevices(in: findFolder(server: server, lastIP: ip))
        }.value
    }

    /// A command that gives `devices` new keys on `server`, or removes them: see ThisDevice.around. `stays`: it was said
    /// done, and the device is there all the same.
    func cuttingOff(_ server: String, _ devices: [String], removes: Bool, sync: Bool = true, stays: (() async -> Bool)? = nil,
                    _ command: () async -> (Int32, String)) async -> (Int32, String) {
        guard !isDemo else { return await command() }
        var r: (Int32, String) = (-2, "")
        await ThisDevice.shared.around(linkServers(sync: sync), server: server, devices: devices, removes: removes) {
            await resetSharedConnections()
            r = await command()
            // (-2: another operation was running, and nothing was sent)
            guard r.0 == 0 else { return r.0 == -2 || r.0 == -3 ? .notDone : .unsure }
            if let stays, await stays() { return .notDone }
            return .done
        }
        // (two servers in a row: vpn-sync does the same where the device comes out, and says so)
        for e in ThisDevice.shared.profiles where e.server != server && devices.contains(e.device) {
            if r.1.contains("\(e.device) has new keys on \(e.server) too") { await ThisDevice.shared.getAgain(linkServers(), server: e.server) }
            else if r.1.contains("\(e.device) doesn't come out of \(e.server) any more either") { ThisDevice.shared.forget(e.server) }
        }
        return r
    }

    /// vpn-sync two-servers … off: the server the device came out of doesn't have it any more (unless it was there for itself).
    func twoServersOff(_ device: String, out exit: String, _ command: () async -> (Int32, String)) async -> (Int32, String) {
        await cuttingOff(exit, [device], removes: true, stays: { await Self.thisMacDevices(exit).contains { $0.name == device && $0.wg != nil } }, command)
    }
}

extension Text {
    /// An alert's message, with what else there is to say.
    func adding(_ more: String?) -> Text {
        guard let more else { return self }
        return self + Text(verbatim: "\n\n" + more)
    }
}

// MARK: the card

struct ThisMacCard: View {
    var body: some View {
        if !isDemo { ThisMacCardContent(t: .shared) }
    }
}

private struct ThisMacCardContent: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var theme
    @ObservedObject var t: ThisDevice
    @State private var settingUp: SetUpFor?
    @State private var sheet = false
    @State private var lifting: String?

    var body: some View {
        Group {
            if let blocks = t.leftOver { leftOver(blocks) }
            else if let chosen = t.chosen { card(chosen) }
            else if !m.servers.isEmpty { offer }
        }
        .sheet(item: $settingUp) { SetUpThisMacSheet(t: t, server: $0.server).environmentObject(m) }
        .background(Color.clear.sheet(isPresented: $sheet) { ThisMacSheet(t: t).environmentObject(m) })
    }

    private func leftOver(_ blocks: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(blocks ? "VPN Sync's block is still on this computer, and no profile here goes with it: nothing leaves outside the VPN until you disconnect."
                        : "VPN Sync's connection is still on this computer, and no profile here goes with it.")
                .fixedSize(horizontal: false, vertical: true)
            problem
            Button("Disconnect") { t.disconnectLeftOver() }.glassButton()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassPanel(16, tint: .orange)
    }

    private var offer: some View {
        HStack(spacing: 12) {
            LucideIcon("laptop", size: 22).foregroundStyle(theme.accentInk)
            VStack(alignment: .leading, spacing: 2) {
                Text("Use the VPN on This Computer").font(.system(size: 13.5, weight: .semibold))
                Text("Connect without another app.").font(.callout).foregroundStyle(.secondary)
                problem
            }
            Spacer(minLength: 8)
            Button("Set Up…") { settingUp = SetUpFor(server: m.server) }.glassButton(prominent: true)
        }
        .padding(14)
        .glassPanel(16)
    }

    private var color: Color {
        switch t.state {
        case .connected: return theme.online
        case .connecting: return theme.accentInk
        case .noAnswer: return .orange
        case .off: return .secondary
        }
    }

    private var icon: String {
        switch t.state {
        case .connected: return "shield-check"
        case .connecting: return "refresh-cw"
        case .noAnswer: return "shield-alert"
        case .off: return "power"
        }
    }

    private func card(_ chosen: LinkEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                LucideIcon(icon, size: 22).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: t.title).font(.system(size: 13.5, weight: .semibold))
                    Text("\(chosen.server) as \(m.deviceTitle(chosen.device, server: chosen.server))").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if t.state == .connected, let s = t.stats { amounts(s) }
                if t.fetching != nil {
                    ProgressView().controlSize(.small)
                    Text("Getting its profile…").font(.callout).foregroundStyle(.secondary)
                }
                if t.state == .noAnswer || t.note == .notReadable {
                    Button("Get Its Profile Again") {
                        if let lifts = t.blockLifts(m.linkServers(), server: chosen.server) { lifting = lifts } else { getAgain(chosen.server) }
                    }
                    .glassButton(prominent: true).disabled(t.fetching != nil)
                }
                if t.note == .approval {
                    Button("Open System Settings") { Outside.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!) }.glassButton()
                }
                Button(t.on ? "Disconnect" : "Connect") { t.press() }.glassButton(prominent: !t.on)
                Button { sheet = true } label: { LucideIcon("settings", size: 15, label: String(localized: "This Computer")) }
                    .buttonStyle(.borderless).iconInk().help("This Computer")
            }
            if let s = t.sentence {
                Text(verbatim: s).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            problem
        }
        .padding(14)
        .glassPanel(16)
        .alert("Get its profile again?", isPresented: Binding(get: { lifting != nil }, set: { if !$0 { lifting = nil } }), presenting: lifting) { _ in
            Button("Get Its Profile Again") { getAgain(chosen.server) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: $0) }
    }

    @ViewBuilder private var problem: some View {
        if let p = t.problem { Text(verbatim: p).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
    }

    private func getAgain(_ server: String) {
        Task { await t.getAgain(m.linkServers(), server: server) }
    }

    private func amounts(_ s: TunnelStats) -> some View {
        HStack(spacing: 12) {
            amount("arrow-down", formatBytes(Int64(clamping: s.received)))
            amount("arrow-up", formatBytes(Int64(clamping: s.sent)))
            TimelineView(.periodic(from: .now, by: 1)) { _ in amount("clock", lasted(t.connectedFor() ?? 0)) }
        }
        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
    }

    private func amount(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) { LucideIcon(icon, size: 12); Text(verbatim: text) }
    }
}

private struct SetUpFor: Identifiable {
    let server: String
    var id: String { server }
}

// MARK: Set Up

private struct SetUpThisMacSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var t: ThisDevice
    @State var server: String
    @State private var devices: [String]?
    @State private var device: String?
    @State private var working = false
    @State private var error: String?
    @State private var adding = false
    @State private var asked = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Up").font(.system(size: 22, weight: .bold, design: .rounded))
            if m.servers.count > 1 {
                Picker("Server", selection: $server) { ForEach(m.servers, id: \.self) { Text(verbatim: $0).tag($0) } }
                    .menuInk().disabled(working)
            }
            Text("Which device is this computer on \(server)?").foregroundStyle(.secondary)
            list
            Button { adding = true } label: { Label("New Device…", lucide: "plus", size: 13) }.disabled(working)
            if let d = device, server == m.server, m.wgOnline(d) {
                Text("\(m.deviceTitle(d, server: server)) is connected with WireGuard right now. If that isn't this computer, choose another device or add a new one: two can't use one at the same time.")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(verbatim: error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Set Up", action: setUp).keyboardShortcut(.defaultAction).glassButton(prominent: true)
                    .disabled(working || device == nil)
            }
        }
        .padding(24)
        .frame(width: 440)
        .glassSheet()
        .task(id: "\(server)/\(asked)") { await read() }
        .onChange(of: server) { device = nil; error = nil; devices = nil }
        .sheet(isPresented: $adding, onDismiss: { asked += 1 }) { AddDeviceSheet(server: server).environmentObject(m) }
    }

    @ViewBuilder private var list: some View {
        if let devices, !devices.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(devices, id: \.self) { name in
                        Button { device = name; error = nil } label: {
                            HStack(spacing: 10) {
                                LucideIcon(name == device ? "circle-check" : "circle-dashed", size: 15).foregroundStyle(name == device ? Color.brandInk : .secondary)
                                Text(verbatim: m.deviceTitle(name, server: server))
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 6).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(working)
                        .accessibilityAddTraits(name == device ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            .frame(height: min(CGFloat(devices.count) * 28 + 12, 220))
            .glassPanel(14)
        } else if devices != nil {
            HStack(spacing: 10) {
                Text("Couldn't read the devices on \(server).").foregroundStyle(.orange)
                Button("Try Again") { devices = nil; asked += 1 }.controlSize(.small)
            }
        } else {
            HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Asking \(server)…").foregroundStyle(.secondary) }
        }
    }

    /// The devices with a WireGuard profile: from this Mac's files, which are synced first when there are none.
    private func read() async {
        let s = server
        func here() async -> [String] { await Model.thisMacDevices(s).filter { $0.wg != nil }.map(\.name) }
        var names = await here()
        if names.isEmpty {
            _ = await m.cli([s], label: String(localized: "Getting its profile…"))
            names = await here()
        }
        if s == server { devices = names }
    }

    private func setUp() {
        guard let device, !working else { return }
        working = true; error = nil
        let s = server
        Task {
            do {
                try await t.setUp(m.linkServers(), server: s, device: device)
                // (also the one to connect through, when another server is the one now)
                if let e = t.entry(s) { t.choose(e) }
                dismiss()
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

// MARK: the sheet This Computer

private struct ThisMacSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var t: ThisDevice
    @State private var settingUp: SetUpFor?
    @State private var stopping = false
    @State private var probing = false
    @State private var said: String?
    @State private var adding = false
    @State private var known: [String] = []
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("This Computer").font(.system(size: 20, weight: .bold, design: .rounded))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    through
                    choices
                }
            }
            .frame(minHeight: 320, idealHeight: 540, maxHeight: 560)
            if let p = t.problem { Text(verbatim: p).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Stop Using the VPN on This Computer…", role: .destructive) { stopping = true }.glassButton(danger: true)
                Spacer()
                Button("Done") { dismiss() }.glassButton(prominent: true).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .glassSheet()
        .sheet(item: $settingUp) { SetUpThisMacSheet(t: t, server: $0.server).environmentObject(m) }
        // (its last profile went, with its server or its device: there's nothing left to choose)
        .onChange(of: t.profiles.isEmpty) { if t.profiles.isEmpty { dismiss() } }
        .task { known = await KnownWiFi.names() }
        .alert("Stop Using the VPN on This Computer?", isPresented: $stopping) {
            Button("Stop Using", role: .destructive) { t.stopUsing() }
            Button("Cancel", role: .cancel) {}
        } message: {
            let on = t.profiles.map(\.server).joined(separator: listSep)
            if t.profiles.count == 1 { Text("Its profile is removed from this computer. The device stays on \(on).") }
            else { Text("Its profiles are removed from this computer. The devices stay on \(on).") }
        }
    }

    private var through: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connect through").font(.system(size: 13.5, weight: .semibold))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(m.servers, id: \.self) { s in
                    Button { go(s) } label: {
                        HStack(spacing: 10) {
                            LucideIcon(t.chosen?.server == s ? "circle-check" : "circle-dashed", size: 15)
                                .foregroundStyle(t.chosen?.server == s ? Color.brandInk : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: s)
                                Group {
                                    if let e = t.entry(s) { Text("as \(m.deviceTitle(e.device, server: s))") } else { Text("Set Up…") }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(t.chosen?.server == s ? .isSelected : [])
                }
                if m.servers.count > 1 {
                    HStack(spacing: 8) {
                        Button { Task { await best() } } label: { Label("Best Server Now", lucide: "gauge", size: 13) }.disabled(probing)
                        if probing { ProgressView().controlSize(.small); Text("Probing…").foregroundStyle(.secondary) }
                    }
                    .padding(.top, 6)
                    if let said { Text(verbatim: said).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(14)
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("Connect when this computer starts", Binding(get: { t.atStart }, set: { t.setAtStart($0) }))
            Hairline()
            row("Connect away from Wi-Fi you trust", Binding(get: { t.away }, set: { t.setAway($0) }))
            if t.away { trusted }
            if t.atStart || t.away {
                Text("Disconnect also stops it connecting by itself, until you press Connect.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Hairline()
            row("Block the internet without the VPN", Binding(get: { t.block }, set: { t.setBlock($0) }))
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: t.blockSays)
                Text("If the part that connects stops unexpectedly, the block ends too.")
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(14)
    }

    /// A switch at the right of what it switches.
    private func row(_ title: LocalizedStringKey, _ on: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            Toggle(title, isOn: on).toggleStyle(.switch).labelsHidden()
        }
    }

    private var trusted: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Wi-Fi you trust").font(.system(size: 13, weight: .semibold))
            ForEach(t.trusted, id: \.self) { n in
                HStack(spacing: 8) {
                    LucideIcon("wifi", size: 13).foregroundStyle(Color.brandInk)
                    Text(verbatim: n).lineLimit(1)
                    Spacer(minLength: 0)
                    Button { t.distrust(n) } label: { LucideIcon("trash-2", size: 13, label: String(localized: "Stop trusting \(n)")) }
                        .buttonStyle(.borderless).iconInk()
                }
            }
            if t.trusted.isEmpty {
                Text("No Wi-Fi is trusted yet, so VPN Sync connects on all of them.").font(.caption).foregroundStyle(.secondary)
            }
            Button { adding = true } label: { Label("Add Wi-Fi", lucide: "plus", size: 12) }
                .popover(isPresented: $adding, arrowEdge: .bottom) { addWiFi }
        }
        .padding(.leading, 8)
    }

    private var addWiFi: some View {
        let problem = AutoConnect.problem(name, in: t.trusted)
        let offered = known.filter { !t.trusted.contains($0) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Name of the Wi-Fi", text: $name).textFieldStyle(.roundedBorder).onSubmit { trust(name) }
                Button("Add") { trust(name) }.glassButton(prominent: true).disabled(AutoConnect.clean(name).isEmpty || problem != nil)
            }
            if let problem { Text(verbatim: problem).font(.caption).foregroundStyle(.orange) }
            else { Text("Exactly as the device shows it, with capitals.").font(.caption).foregroundStyle(.secondary) }
            if !offered.isEmpty {
                Text("Known to this Mac").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(offered, id: \.self) { n in
                            Button { trust(n) } label: {
                                HStack(spacing: 8) { LucideIcon("wifi", size: 13).foregroundStyle(Color.brandInk); Text(verbatim: n).lineLimit(1); Spacer(minLength: 0) }
                                    .padding(.vertical, 5).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: min(CGFloat(offered.count) * 27, 170))
            }
        }
        .padding(14)
        .frame(width: 270)
    }

    private func trust(_ n: String) {
        let n = AutoConnect.clean(n)
        guard !n.isEmpty, AutoConnect.problem(n, in: t.trusted) == nil else { return }
        t.trust(n); name = ""; adding = false
    }

    /// Through `server`: at once when this Mac is set up there, else it's set up first.
    private func go(_ server: String) {
        if let e = t.entry(server) { t.choose(e) } else { settingUp = SetUpFor(server: server) }
    }

    private func best() async {
        said = nil
        // (the check would go through the VPN)
        guard !t.on else { said = String(localized: "Disconnect to check for blocked ports. Now the check would go through the VPN."); return }
        probing = true
        for s in m.servers { await m.checkReach(s) }
        probing = false
        let ranked = ServerRank.rank(m.servers.map { ($0, m.reach[$0]) }, stopped: m.reachStopped)
        if let s = (ranked.first { $0.reachable && $0.openVPNs > 0 } ?? ranked.first { $0.reachable })?.server { go(s) }
        else { said = String(localized: "No server answered.") }
    }
}
#endif
