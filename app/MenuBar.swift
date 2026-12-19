// Menu bar item: a shield with the number of devices online across all servers (plus a pause
// mark with the number of paused devices, or a gauge when a device nears its limit), and a
// panel listing who is connected on each server.
import SwiftUI
import AppKit

struct MenuBarLabel: View {
    @ObservedObject var m: Model
    @ObservedObject private var lock = AppLock.shared
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        // (locked: a lock, without the number of devices or the limits' mark)
        Group {
            if lock.locked {
                Lucide.image("lock", size: 16)
                    .accessibilityLabel(Text("VPN Sync is locked"))
                    .help(Text("VPN Sync is locked"))
            } else {
                label
            }
        }
        .onAppear { let open = openWindow; lock.openMain = { showMainWindow(open) } }
    }

    @ViewBuilder private var label: some View {
        let n = m.onlineEverywhere
        let a = m.limitAttention
        let showMark = m.menuBarLimits && (a.paused > 0 || a.near > 0)
        let online = n == 1 ? String(localized: "VPN Sync: 1 device online") : String(localized: "VPN Sync: \(n) devices online")
        let help = m.limitAttentionText.map { String(localized: "\(online), \($0)") } ?? online
        Group {
            if showMark {
                // The menu bar shows only one image and one text of a label, so with the limit
                // mark the whole label is drawn as one template image.
                Image(nsImage: markedImage(n, a))
                    .accessibilityLabel(help)
            } else {
                HStack(spacing: 3) {
                    Lucide.image(icon, size: 16)
                    if m.monitoring { Text("\(n)").monospacedDigit() }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(help)
            }
        }
        .help(help)
        // this Mac's own VPNs, read before the panel first opens: read only once it was open, their card
        // came in after it and pushed the list down while it was on screen
        .task { if !isDemo { LocalVPN.known = await LocalVPN.list() } }
        .onAppear { debugNote("menubar label appeared icon=\(icon) count=\(n) paused=\(a.paused) near=\(a.near)") }
        .onChange(of: n) { debugNote("menubar count=\(n) icon=\(icon)") }
        .onChange(of: a.paused) { debugNote("menubar paused=\(a.paused) near=\(a.near)") }
        .onChange(of: a.near) { debugNote("menubar paused=\(a.paused) near=\(a.near)") }
    }

    @MainActor
    private enum MarkedImageCache {
        struct Key: Equatable {
            let icon: String
            let count: Int
            let paused: Int
            let near: Int
            let monitoring: Bool
            let scale: CGFloat
        }
        static var lastKey: Key?
        static var lastImage: NSImage?
    }

    /// Shield, count, then a pause mark with the number of paused devices (or a gauge when a
    /// device is at the warning level), as one template image the menu bar tints itself.
    private func markedImage(_ n: Int, _ a: (paused: Int, near: Int)) -> NSImage {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let key = MarkedImageCache.Key(icon: icon, count: n, paused: a.paused, near: a.near, monitoring: m.monitoring, scale: scale)
        if MarkedImageCache.lastKey == key, let cached = MarkedImageCache.lastImage { return cached }
        let content = HStack(spacing: 3) {
            Lucide.image(icon, size: 16)
            if m.monitoring { Text("\(n)") }
            if a.paused > 0 {
                Lucide.image("pause", size: 12).padding(.leading, m.monitoring ? 4 : 0)
                Text("\(a.paused)")
            } else {
                Lucide.image("gauge", size: 14).padding(.leading, m.monitoring ? 4 : 0)
            }
        }
        .font(.system(size: 13, weight: .medium)).monospacedDigit()
        .foregroundStyle(.black)
        .frame(height: 18)
        let r = ImageRenderer(content: content)
        r.scale = scale
        let img = r.nsImage ?? Lucide.nsImage(icon, size: 16) ?? NSImage()
        img.isTemplate = true
        MarkedImageCache.lastKey = key
        MarkedImageCache.lastImage = img
        if let dir = ProcessInfo.processInfo.environment["VPNSYNC_DEBUG_DIR"],
           let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir + "/menubar.png"))   // test hook
        }
        return img
    }

    /// Test hook (VPNSYNC_DEBUG_DIR): records what the menu bar item shows.
    private func debugNote(_ s: String) {
        guard let dir = ProcessInfo.processInfo.environment["VPNSYNC_DEBUG_DIR"] else { return }
        let url = URL(fileURLWithPath: dir + "/menubar.txt")
        let line = Data("\(Int(Date().timeIntervalSince1970)) \(s)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) { _ = try? h.seekToEnd(); try? h.write(contentsOf: line); try? h.close() }
        else { try? line.write(to: url) }
    }
    private var icon: String {
        if !m.monitoring { return "shield-off" }
        let anyLive = m.watchers.values.contains { $0.link == .live }
        if !anyLive { return "shield" }
        return m.onlineEverywhere > 0 ? "shield-check" : "shield"
    }
}

/// Brings the main window forward, opening it if it was closed.
@MainActor
func showMainWindow(_ openWindow: OpenWindowAction) {
    NSApp.activate(ignoringOtherApps: true)
    if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }) {
        w.makeKeyAndOrderFront(nil)
    } else {
        openWindow(id: "main")
    }
}

struct MenuBarPanel: View {
    @ObservedObject var m: Model
    @ObservedObject private var lock = AppLock.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.theme) private var theme
    /// Server waiting for removal confirmation (inline: alerts tend to close menu bar panels).
    @State private var confirmRemove: String?
    @State private var removeError: (server: String, message: String)?
    @State private var removing = false
    @State private var renaming: String?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool
    @State private var localVPNs: [LocalVPN] = LocalVPN.known
    @State private var togglingVPN: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !localVPNs.isEmpty { localVPNCard }
            if m.servers.isEmpty {
                Text("No servers yet. Open VPN Sync to add one.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .glassPanel(16)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(m.servers, id: \.self) { s in serverCard(s) }
                        }
                        .frame(maxWidth: .infinity)
                        .id(Self.listTop)
                    }
                    .scrollIndicators(.never)
                    .defaultScrollAnchor(.top)
                    // each time the panel opens it starts at the first server, not where it was left
                    .onAppear { proxy.scrollTo(Self.listTop, anchor: .top) }
                }
                .frame(maxWidth: .infinity, maxHeight: 460)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button { showMainWindow(openWindow) } label: { Label("Open VPN Sync", lucide: "app-window") }
                    .glassButton(prominent: true)
                Spacer()
                Button { NSApp.activate(ignoringOtherApps: true); openSettings() } label: { Label("Settings", lucide: "settings") }
                    .labelStyle(.iconOnly).glassButton()
                    .help("Settings: notifications, usage limits, iPhone export, cloud keys and tokens")
                Button("Quit") { NSApp.terminate(nil) }.glassButton()
            }
        }
        .padding(16)
        .frame(width: 410)
        .lockGate(compact: true)
        // (nothing is fetched for a panel that shows the lock: once it's unlocked there)
        .task(id: lock.locked) {
            guard !lock.locked else { return }
            await m.refreshStaleUsage()
            // (not with a demo home: pictures of it must not show this Mac's own VPNs)
            if !isDemo {
                let now = await LocalVPN.list()
                LocalVPN.known = now
                if now != localVPNs { localVPNs = now }
            }
        }
    }

    private static let listTop = "panel-top"

    private var localVPNCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This Mac's VPN").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(localVPNs) { v in
                HStack(spacing: 8) {
                    Circle().fill(v.connected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
                    Text(v.name).font(.callout.weight(.medium)).lineLimit(1)
                    Spacer()
                    if togglingVPN == v.name {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button(v.connected ? String(localized: "Disconnect") : String(localized: "Connect")) {
                            Task { await toggleVPN(v) }
                        }
                        .controlSize(.small).glassButton(prominent: !v.connected)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(14)
    }

    private func toggleVPN(_ v: LocalVPN) async {
        togglingVPN = v.name
        await LocalVPN.setConnected(v.name, !v.connected)
        // a tunnel takes a few seconds to come up or go down: look again until the button can change (up to 10 s)
        for _ in 0..<16 {
            try? await Task.sleep(nanoseconds: 600_000_000)
            localVPNs = await LocalVPN.list()
            LocalVPN.known = localVPNs
            if let now = localVPNs.first(where: { $0.name == v.name }), now.connected != v.connected { break }
        }
        togglingVPN = nil
    }

    private var header: some View {
        HStack(spacing: 12) {
            SignalOrb(count: m.monitoring ? m.onlineEverywhere : nil,
                      live: m.watchers.values.contains { $0.link == .live }, size: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text("VPN Sync").font(.system(size: 18, weight: .bold, design: .rounded))
                Text(summary).font(.system(.callout, design: .rounded)).foregroundStyle(.secondary)
                if let a = m.limitAttentionText {
                    Label(a, lucide: m.limitAttention.paused > 0 ? "pause" : "gauge", size: 11)
                        .labelStyle(TightLabel())
                        .font(.system(.caption, design: .rounded).weight(.medium))
                        .foregroundStyle(.orange)
                        .help("Usage limits on all servers; each server's card lists them")
                }
            }
            Spacer()
            LiveToggle().environmentObject(m)
        }
    }

    private var summary: String {
        let n = m.servers.count
        guard m.monitoring else { return String(localized: "Live monitoring is off") }
        let o = m.onlineEverywhere
        return n == 1 ? String(localized: "\(o) online on 1 server") : String(localized: "\(o) online on \(n) servers")
    }
}

/// Lists and toggles macOS NetworkExtension / WireGuard / IKEv2 VPN tunnels via `scutil --nc`.
struct LocalVPN: Identifiable, Equatable {
    let name: String
    let connected: Bool
    var id: String { name }
    /// The last list read, so the panel opens with it already there.
    @MainActor static var known: [LocalVPN] = []

    static func list() async -> [LocalVPN] {
        await Task.detached(priority: .utility) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
            p.arguments = ["--nc", "list"]
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
            guard (try? p.run()) != nil else { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            var out: [LocalVPN] = []
            for line in text.split(separator: "\n") {
                guard let q1 = line.firstIndex(of: "\""), let q2 = line[line.index(after: q1)...].firstIndex(of: "\"") else { continue }
                let name = String(line[line.index(after: q1)..<q2])
                guard !name.isEmpty else { continue }
                let connected = line.contains("(Connected)")
                out.append(LocalVPN(name: name, connected: connected))
            }
            return out
        }.value
    }

    static func setConnected(_ name: String, _ on: Bool) async {
        await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
            p.arguments = ["--nc", on ? "start" : "stop", name]
            p.standardOutput = Pipe(); p.standardError = Pipe()
            try? p.run(); p.waitUntilExit()
        }.value
    }
}

private extension MenuBarPanel {

    @ViewBuilder private func serverCard(_ s: String) -> some View {
        let w = m.watchers[s]
        let online = w?.onlineDevices ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(linkColor(w?.link ?? .off)).frame(width: 8, height: 8)
                    .shadow(color: w?.link == .live ? theme.online.opacity(0.8) : .clear, radius: 3)
                Button {
                    m.selectServer(s)
                    showMainWindow(openWindow)
                } label: { Text(s).font(.system(size: 15, weight: .semibold, design: .rounded)) }
                    .buttonStyle(.plain)
                    .help("Open \(s) in VPN Sync")
                if m.monitoring {
                    Text(linkText(w, count: online.count))
                        .font(.system(.caption, design: .rounded)).foregroundStyle(.secondary)
                }
                UpkeepBadge(server: s, size: 12) { m.selectServer(s); showMainWindow(openWindow) }
                Spacer()
                if m.instanceStates[s]?.state == "stopped" {
                    Button("Start") { Task { await m.powerServer(s, start: true) } }
                        .glassButton(prominent: true)
                        .controlSize(.small)
                        .disabled(m.busy)
                        .help(m.isLightsail(s) ? String(localized: "Start the Lightsail instance \(s)") : String(localized: "Start \(s) at \(m.providerLabel(s))"))
                }
                Button {
                    removeError = nil; confirmRemove = nil
                    if renaming == s { renaming = nil } else { renaming = s; newName = s; nameFocused = true }
                } label: { LucideIcon("pencil", label: String(localized: "Rename \(s)")) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .disabled(removing || m.busy)
                    .help("Rename \(s)")
                    .accessibilityLabel("Rename \(s)")
                Button {
                    removeError = nil; renaming = nil
                    confirmRemove = (confirmRemove == s ? nil : s)
                } label: { LucideIcon("trash-2", label: String(localized: "Remove \(s) from VPN Sync")) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .disabled(removing || m.busy)
                    .help("Remove \(s) from VPN Sync")
                    .accessibilityLabel("Remove \(s)")
            }
            if let ports = w?.ports, !ports.isEmpty { PanelPorts(ports: ports, server: s) }
            if renaming == s {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        TextField("New name", text: $newName)
                            .textFieldStyle(.roundedBorder)
                            .focused($nameFocused)
                            .onSubmit { rename(s) }
                            .disabled(removing)
                        Button("Cancel") { renaming = nil }.glassButton().disabled(removing)
                        Button("Rename") { rename(s) }
                            .glassButton(prominent: true)
                            .disabled(removing || m.busy || renameProblem(s) != nil || newName == s)
                    }
                    if let p = renameProblem(s), !newName.isEmpty {
                        Text(p).font(.caption).foregroundStyle(.red)
                    } else {
                        Text("Its Desktop folder is renamed too. Devices and the server itself aren't affected.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .glassPanel(14)
            }
            if confirmRemove == s {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Remove \(s) from VPN Sync?").font(.system(.callout, design: .rounded).weight(.semibold))
                    Text("Deletes its settings, the copy of its key and its pinned host key on this Mac. The server keeps running, its devices keep working, and its Desktop folder is kept.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if removing { ProgressView().controlSize(.small) }
                        Spacer()
                        Button("Cancel") { confirmRemove = nil }.glassButton().disabled(removing)
                        Button("Remove", role: .destructive) { remove(s) }
                            .glassButton(prominent: true, danger: true).disabled(removing || m.busy)
                    }
                }
                .padding(10)
                .glassPanel(14, tint: .red)
            }
            if let e = removeError, e.server == s {
                Text(e.message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if m.monitoring && w?.link == .live {
                if online.isEmpty {
                    Text("No devices online").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 8) {
                        ForEach(online, id: \.name) { d in
                            HStack(spacing: 10) {
                                DeviceAvatar(name: d.name, online: true, size: 26, kind: m.deviceKind(d.name, server: s))
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        DeviceTitle(name: d.name, label: m.deviceLabel(d.name, server: s), size: 13)
                                        if let p = m.usageByServer[s]?.paused[d.name] { PausedBadge(info: p) }
                                    }
                                    // "WireGuard from 🇬🇧 1.2.3.4:5678" when it fits, else the flag and address
                                    // (shortened in the middle, so the device's port at the end stays visible)
                                    ViewThatFits(in: .horizontal) {
                                        Text(d.via).lineLimit(1).fixedSize()
                                        Text(d.from).lineLimit(1).truncationMode(.middle)
                                    }
                                    .font(.caption).foregroundStyle(.secondary).help(d.via)
                                }
                                Spacer(minLength: 6)
                                Sparkline(history: w?.deviceHistory[d.name] ?? [], name: d.name, width: 56, height: 20)
                                if let r = d.rate {
                                    VStack(alignment: .trailing, spacing: 0) {
                                        Label(formatRate(r.down), lucide: "arrow-down", size: 10)
                                        Label(formatRate(r.up), lucide: "arrow-up", size: 10).foregroundStyle(.secondary)
                                    }
                                    .font(.system(size: 10, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .labelStyle(TightLabel())
                                    .frame(minWidth: 58, alignment: .trailing)   // (the graphs line up)
                                }
                            }
                        }
                    }
                }
            } else if m.monitoring && (w?.link == .retrying) {
                Text("Can't reach it right now. Retrying.").font(.callout).foregroundStyle(.secondary)
            }
            PanelLimits(m: m, server: s) { showMainWindow(openWindow) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassPanel(16)
    }

    private func renameProblem(_ s: String) -> String? { serverRenameProblem(s, to: newName, servers: m.servers) }

    private func rename(_ s: String) {
        guard renameProblem(s) == nil, newName != s, !removing else { return }
        removing = true
        let to = newName
        Task {
            let err = await m.renameServer(s, to: to)
            removing = false
            renaming = nil
            if let err { removeError = (s, err) }
        }
    }

    private func remove(_ s: String) {
        removing = true
        Task {
            let err = await m.removeServer(s)
            removing = false
            confirmRemove = nil
            if let err { removeError = (s, String(localized: "Not removed: \(err).")) }
        }
    }

    private func linkColor(_ l: LiveLink) -> Color {
        switch l {
        case .live: return theme.online
        case .connecting, .retrying: return .orange
        case .off: return .secondary
        }
    }
    private func linkText(_ w: ServerWatcher?, count: Int) -> String {
        if let s = w?.server, let st = m.instanceStates[s], !st.isRunning { return st.label }
        switch w?.link ?? .off {
        case .live:
            let paused = w.flatMap { m.usageByServer[$0.server]?.paused.count } ?? 0
            return paused > 0 ? String(localized: "\(count) online, \(paused) paused") : String(localized: "\(count) online")
        case .connecting: return String(localized: "connecting…")
        case .retrying: return String(localized: "unreachable")
        case .off: return String(localized: "not monitored")
        }
    }
}

/// A server's listening ports on its menu bar card: small chips, wrapping across as many lines as needed.
struct PanelPorts: View {
    let ports: [ServerPort]
    let server: String
    private var items: [(String, String)] {
        ports.listed.compactMap { v in ports.text(v).map { (portLabel(v), $0) } }
    }
    var body: some View {
        ChipFlowLayout(spacing: 6, lineSpacing: 4) {
            ForEach(items, id: \.0) { chip($0.0, $0.1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("Ports \(server) listens on; its firewall must allow them. Each device line shows the device's own address and port.")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Ports: \(items.map { "\($0.0) \($0.1)" }.joined(separator: clauseSep))"))
    }
    private func chip(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .font(.system(size: 10.5, design: .rounded))
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(.secondary.opacity(0.12), in: Capsule())
    }
}

/// Horizontal wrapping layout so any number of port chips stay strictly within the panel width.
private struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, usedW: CGFloat = 0
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW {
                x = 0; y += rowH + lineSpacing; rowH = 0
            }
            usedW = max(usedW, x + s.width)
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
        let width = maxW.isFinite ? min(maxW, usedW) : usedW
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX {
                x = bounds.minX; y += rowH + lineSpacing; rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

extension Notification.Name {
    static let vpnSyncOpenSettings = Notification.Name("vpnSyncOpenSettings")
}

/// A gear that opens Settings (⌘,) and brings it to the front.
struct SettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button { NSApp.activate(ignoringOtherApps: true); openSettings() } label: { LucideIcon("settings", label: String(localized: "Settings")) }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Settings (⌘,): notifications, usage limits, iPhone export, cloud keys and tokens")
            .accessibilityLabel("Settings")
    }
}

/// Opens Settings when asked (test hook), using SwiftUI's own openSettings action.
struct SettingsOpener: ViewModifier {
    @Environment(\.openSettings) private var openSettings
    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .vpnSyncOpenSettings)) { _ in openSettings() }
    }
}
