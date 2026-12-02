// Menu bar item: a shield with the number of devices online across all servers (plus a pause
// mark with the number of paused devices, or a gauge when a device nears its limit), and a
// panel listing who is connected on each server.
import SwiftUI
import AppKit

struct MenuBarLabel: View {
    @ObservedObject var m: Model
    var body: some View {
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
            }
        }
        .help(help)
        .onAppear { debugNote("menubar label appeared icon=\(icon) count=\(n) paused=\(a.paused) near=\(a.near)") }
        .onChange(of: n) { debugNote("menubar count=\(n) icon=\(icon)") }
        .onChange(of: a.paused) { debugNote("menubar paused=\(a.paused) near=\(a.near)") }
        .onChange(of: a.near) { debugNote("menubar paused=\(a.paused) near=\(a.near)") }
    }

    /// Shield, count, then a pause mark with the number of paused devices (or a gauge when a
    /// device is at the warning level), as one template image the menu bar tints itself.
    private func markedImage(_ n: Int, _ a: (paused: Int, near: Int)) -> NSImage {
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
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        let img = r.nsImage ?? Lucide.nsImage(icon, size: 16) ?? NSImage()
        img.isTemplate = true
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
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if m.servers.isEmpty {
                Text("No servers yet. Open VPN Sync to add one.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .glassPanel(16)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(m.servers, id: \.self) { s in serverCard(s) }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 460)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button { showMainWindow(openWindow) } label: { Label("Open VPN Sync", lucide: "app-window") }
                    .glassButton(prominent: true)
                Spacer()
                Button { NSApp.activate(ignoringOtherApps: true); openSettings() } label: { Label("Settings", lucide: "settings") }
                    .labelStyle(.iconOnly).glassButton()
                    .help("Settings: notifications, usage limits, iPhone export, Lightsail")
                Button("Quit") { NSApp.terminate(nil) }.glassButton()
            }
        }
        .padding(16)
        .frame(width: 410)
        .task { await m.refreshStaleUsage() }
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
                        .help("Start the Lightsail instance \(s)")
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
                            .tint(.red).glassButton(prominent: true).disabled(removing || m.busy)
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
                                DeviceAvatar(name: d.name, online: true, size: 26, kind: m.deviceKind(d.name))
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

/// A server's listening ports on its menu bar card: small chips, wrapping to a second line if needed.
struct PanelPorts: View {
    let ports: [ServerPort]
    let server: String
    private var items: [(String, String)] {
        ports.listed.compactMap { v in ports.text(v).map { (portLabel(v), $0) } }
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) { ForEach(items.prefix(2), id: \.0) { chip($0.0, $0.1) } }
                HStack(spacing: 6) { ForEach(items.dropFirst(2), id: \.0) { chip($0.0, $0.1) } }
            }
        }
        .help("Ports \(server) listens on; its firewall must allow them. Each device line shows the device's own address and port.")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Ports: \(items.map { "\($0.0) \($0.1)" }.joined(separator: clauseSep))"))
    }
    @ViewBuilder private var chips: some View { ForEach(items, id: \.0) { chip($0.0, $0.1) } }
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

/// Test hook: with VPNSYNC_PANEL_PREVIEW set, also show the menu bar panel in an ordinary
/// window so it can be screenshotted without clicking the menu bar.
@MainActor
func openPanelPreviewIfRequested(_ m: Model) {
    guard ProcessInfo.processInfo.environment["VPNSYNC_PANEL_PREVIEW"] != nil else { return }
    let host = NSHostingView(rootView: Themed { MenuBarPanel(m: m).environmentObject(m) })
    let w = NSWindow(contentRect: NSRect(x: 80, y: 120, width: 410, height: 520),
                     styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = "Menu bar panel preview"
    w.titlebarAppearsTransparent = true
    w.contentView = host
    w.isReleasedWhenClosed = false
    w.makeKeyAndOrderFront(nil)
    panelPreviewWindow = w
}
@MainActor var panelPreviewWindow: NSWindow?

/// Test hook: VPNSYNC_PREVIEW=settings|servers|addserver|edit|add|batch|qr|limit|report|subscription|people|label|person|cap|hours|
/// setuplink|split|rekey|backups|restore opens that window or sheet a few seconds after launch, for screenshots without clicking.
@MainActor
func openSheetPreviewIfRequested(_ m: Model) {
    guard let what = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW"] else { return }
    Task { @MainActor in
        try? await Task.sleep(nanoseconds: 7_000_000_000)
        switch what {
        case "settings":
            NotificationCenter.default.post(name: .vpnSyncOpenSettings, object: nil)
        case "servers": m.showServers = true
        case "addserver": m.showAddServer = true
        case "edit": m.editServer = m.server
        case "add": m.showAddDevice = true
        case "batch": m.showBatchAdd = true
        case "qr": m.qrDevice = m.devices.first { $0.hasQR }
        case "ports": m.portsTarget = PortsTarget(server: m.server)
        case "install": m.installServer = m.server
        case "subscription":
            if let d = m.devices.first?.name { m.subscriptionTarget = SubscriptionTarget(server: m.server, device: d) }
        case "label", "person", "cap", "hours", "setuplink", "split":
            let kinds: [String: DeviceSheetTarget.Kind] = ["label": .label, "person": .person, "cap": .cap, "hours": .hours, "setuplink": .setupLink, "split": .split]
            if let d = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_DEVICE"] ?? m.devices.first?.name { m.open(kinds[what] ?? .label, d) }
        case "people": m.open(.people)
        case "rekey": m.confirmRekey = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_DEVICE"] ?? m.devices.first?.name
        case "backups", "restore":      // with VPNSYNC_SETTINGS_TAB=backups
            NotificationCenter.default.post(name: .vpnSyncOpenSettings, object: nil)
        case "addons": m.addonsTarget = PortsTarget(server: m.server)
        case "report": m.reportTarget = ReportTarget(server: m.server, device: ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_DEVICE"])
        case "limit":
            if let d = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_DEVICE"] ?? m.devices.first?.name {
                m.limitTarget = LimitTarget(server: m.server, device: d)
            }
        default: break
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
            .help("Settings (⌘,): notifications, usage limits, iPhone export, Lightsail")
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
