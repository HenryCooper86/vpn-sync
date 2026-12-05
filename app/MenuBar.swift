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
                    .help("Settings: notifications, usage limits, iPhone export, cloud keys and tokens")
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
    openPanelPreview(m)
}

@MainActor
func openPanelPreview(_ m: Model) {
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
/// setuplink|split|rekey|backups|restore|doctor|history|reference|stop|static|completion opens that window or sheet (or asks that question, or
/// does what that Tools item does) a few seconds after launch, for screenshots without clicking. VPNSYNC_PREVIEW_SECOND=PORT: Change Ports… with
/// a second OpenVPN port as if typed. VPNSYNC_PREVIEW=menu with VPNSYNC_PREVIEW_MENU="Tools>Command Reference…": that item of the menu bar
/// is chosen as a click chooses it, and the menu's items are written to stderr. VPNSYNC_PREVIEW=press with VPNSYNC_PREVIEW_PRESS="Check;Sync Now":
/// each named control of the app's windows is pressed in turn, as a click presses it (through the app's own accessibility, so nothing else on the
/// Mac is touched); the controls there are written to stderr first, and again after each press. A step "choose:Item" (or "choose:Submenu > Item")
/// chooses that item of the menu the press before it opened, "bar:Tools > Item" one of the menu bar, "panel" opens what the app's item in the menu bar shows in a window of its own, "Field=text" types into a field, and "Name#2" is the second control of that name. tests/test_app_buttons.py runs on this.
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
        case "doctor", "history", "reference": m.toolSheet = ToolSheet(rawValue: what)
        case "stop": await m.askWithPlan(ServiceAction(server: m.server, vpn: "instance", action: "stop"))
        case "static": await m.askWithPlan(ServiceAction(server: m.server, vpn: "staticip", action: "static"))
        case "completion": await m.setUpCompletion()
        case "press":
            // (what a screen reader sets on an app it reads; asked by name, as the old call for it is on its way out)
            @MainActor func enhanced(_ on: Bool) { _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on), with: "AXEnhancedUserInterface") }
            @MainActor func children(_ e: AnyObject) -> [AnyObject] {
                guard e.responds(to: NSSelectorFromString("accessibilityChildren")) else { return [] }
                return (e.perform(NSSelectorFromString("accessibilityChildren"))?.takeUnretainedValue() as? [AnyObject]) ?? []
            }
            @MainActor func text(_ e: AnyObject, _ what: String) -> String {
                guard e.responds(to: NSSelectorFromString(what)) else { return "" }
                return (e.perform(NSSelectorFromString(what))?.takeUnretainedValue() as? String) ?? ""
            }
            // (what is on top first, a question over a sheet over its window, and each in the order it is on screen; a menu button that
            // (or a choice, switch or field) that doesn't say its name here has the words written before it, or is "Menu after" the control before it)
            @MainActor func controls() -> [(name: String, role: String, element: AnyObject)] {
                func above(_ w: NSWindow) -> Int { var n = 0, p = w.sheetParent; while let q = p { n += 1; p = q.sheetParent }; return n }
                let windows = NSApp.windows.filter { $0.isVisible }.sorted { above($0) > above($1) }
                var out: [(String, String, AnyObject)] = [], stack: [(AnyObject, Int)] = windows.reversed().map { ($0, 0) }, said = ""
                while let (e, depth) = stack.popLast(), out.count < 4000 {
                    if depth > 0, e is NSWindow { continue }
                    let role = text(e, "accessibilityRole")
                    var name = [text(e, "accessibilityLabel"), text(e, "accessibilityTitle"), text(e, "accessibilityPlaceholderValue"), text(e, "accessibilityHelp")].first { !$0.isEmpty } ?? ""
                    // (a menu button says what it is for where it has that: its own name is there on some versions of macOS only)
                    if role == "AXMenuButton", !text(e, "accessibilityHelp").isEmpty { name = text(e, "accessibilityHelp") }
                    let unnamed = ["AXMenuButton": "Menu", "AXPopUpButton": "Choice", "AXCheckBox": "Switch", "AXTextField": "Field", "AXIncrementor": "Stepper"]
                    if role == "AXStaticText" { said = [text(e, "accessibilityValue"), text(e, "accessibilityLabel")].first { !$0.isEmpty } ?? "" }
                    if name.isEmpty, let kind = unnamed[role] {
                        if !said.isEmpty { name = said } else if let before = out.last { name = kind + " after " + before.0 }
                    }
                    if ["AXButton", "AXMenuButton", "AXCheckBox", "AXPopUpButton", "AXRadioButton", "AXMenuItem", "AXTextField", "AXDisclosureTriangle", "AXIncrementor"].contains(role), !name.isEmpty { out.append((name, role, e)); said = "" }
                    if depth < 60 { stack += children(e).reversed().map { ($0, depth + 1) } }
                }
                return out
            }
            // (a window taller than the screen, as on the small one of a Mac nobody sits at, has its foot where nothing can be clicked: it is
            // made to fit, and what it then has out of view is scrolled to. VPNSYNC_PREVIEW_HEIGHT=500: as if the screen were that tall)
            @MainActor func fit() {
                for w in NSApp.windows where w.isVisible && w.sheetParent == nil && w.styleMask.contains(.titled) {
                    guard let room = w.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { continue }
                    let tall = min(Double(ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_HEIGHT"] ?? "") ?? room.height, room.height)
                    var f = w.frame
                    if f.height > tall { f.origin.y += f.height - tall; f.size.height = tall }
                    if f.minY < room.minY { f.origin.y = room.minY }
                    if f.maxY > room.maxY { f.origin.y = room.maxY - f.height }
                    if f != w.frame { w.setFrame(f, display: true) }
                }
            }
            fit()
            // (the app's own accessibility, asked from inside it: SwiftUI builds its part once this is set)
            enhanced(true)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            // (a menu that opens, a button's or a row's: kept, so its items can be listed and chosen as a click chooses them)
            final class Opened { var menu: NSMenu? }
            let opened = Opened()
            final class PressOpens { var yes = true }
            let pressOpens = PressOpens()
            // (told at once, where the menu opens: one opened by a click holds everything queued for later until it is closed)
            let watching = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
                guard let m = n.object as? NSMenu, m !== NSApp.mainMenu else { return }
                opened.menu = m
            }
            defer { NotificationCenter.default.removeObserver(watching) }
            @MainActor func items(_ m: NSMenu, _ under: String = "") -> [(name: String, menu: NSMenu, at: Int)] {
                m.update()
                var out: [(String, NSMenu, Int)] = []
                for (i, item) in m.items.enumerated() where !item.isSeparatorItem && !item.title.isEmpty {
                    if let sub = item.submenu { out += items(sub, under + item.title + " > ") }
                    else { out.append((under + item.title + (item.isEnabled ? "" : " (off)"), m, i)) }
                }
                return out
            }
            @MainActor func list() { fputs("CONTROLS\t" + controls().map { "\($0.name.replacingOccurrences(of: "\n", with: " ")) [\($0.role.dropFirst(2))]" }.joined(separator: "\t") + "\n", stderr) }
            @MainActor func settle() async {
                try? await Task.sleep(nanoseconds: 1_700_000_000)
                fit()
                try? await Task.sleep(nanoseconds: 300_000_000)
                // (a window that opened since: asked for its part too)
                enhanced(false)
                enhanced(true)
                try? await Task.sleep(nanoseconds: 700_000_000)
                if let m = opened.menu { fputs("ITEMS\t" + items(m).map(\.name).joined(separator: "\t") + "\n", stderr) }
                list()
            }
            list()
            // (what a step names may be on its way, a sheet that is opening or a row a command is still filling: looked for again for a while)
            @MainActor func awaited<T>(_ find: () -> T?) async -> T? {
                for _ in 0..<12 {
                    if let found = find() { return found }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    enhanced(false); enhanced(true)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                return find()
            }
            // (a control further down a list than the window shows is scrolled to first, as a person scrolls to it: true when something moved)
            @MainActor func reveal(_ e: AnyObject) async -> Bool {
                guard e.responds(to: NSSelectorFromString("accessibilityFrame")), let f = ((e as? NSObject)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue, f.width > 0 else { return false }
                func scrolls(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
                var moved = false
                for w in NSApp.windows where w.isVisible {
                    for area in w.contentView.map(scrolls) ?? [] {
                        guard let doc = area.documentView else { continue }
                        let shown = w.convertToScreen(area.convert(area.bounds, to: nil)), there = doc.convert(w.convertFromScreen(f), from: nil)
                        guard shown.minX <= f.midX, f.midX <= shown.maxX, doc.bounds.intersects(there), !area.documentVisibleRect.contains(there) else { continue }
                        doc.scrollToVisible(there.insetBy(dx: 0, dy: -14)); moved = true
                    }
                }
                if moved { try? await Task.sleep(nanoseconds: 700_000_000); enhanced(false); enhanced(true); try? await Task.sleep(nanoseconds: 400_000_000) }
                return moved
            }
            for step in (ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_PRESS"] ?? "").components(separatedBy: ";") where !step.isEmpty {
                // "choose:Item" or "choose:Submenu > Item": that item of the menu the last press opened
                if step.hasPrefix("choose:") {
                    let want = String(step.dropFirst(7))
                    if let it = await awaited({ opened.menu.flatMap { m in items(m).first { $0.name == want } } }), let m = opened.menu {
                        m.cancelTrackingWithoutAnimation(); try? await Task.sleep(nanoseconds: 300_000_000)
                        it.menu.performActionForItem(at: it.at); fputs("CHOSEN\t\(want)\n", stderr)
                    } else { opened.menu?.cancelTrackingWithoutAnimation(); fputs("NOITEM\t\(want)\n", stderr) }
                    opened.menu = nil
                    await settle(); continue
                }
                // "panel": what the app's item in the menu bar shows, in a window of its own (the item itself answers only the real mouse)
                if step == "panel" { openPanelPreview(m); fputs("PRESSED\tpanel\n", stderr); await settle(); continue }
                // "bar:Tools > Check Setup…": that item of the menu bar
                if step.hasPrefix("bar:") {
                    let path = step.dropFirst(4).components(separatedBy: " > ")
                    if path.count == 2, let menu = NSApp.mainMenu?.items.first(where: { $0.title == path[0] })?.submenu {
                        menu.update()
                        if let i = menu.items.firstIndex(where: { $0.title == path[1] }) { menu.performActionForItem(at: i); fputs("CHOSEN\t\(path[1])\n", stderr) }
                        else { fputs("NOITEM\t\(path[1])\n", stderr) }
                    } else { fputs("NOMENU\t\(step)\n", stderr) }
                    await settle(); continue
                }
                // "Field=text": typed into that field
                // (and "Name#2": the second control of that name)
                // (and "This|That": whichever of the names is there, as a control goes by one name on one version of macOS and another on the next)
                let typed = step.components(separatedBy: "="), name = typed[0]
                let names: [(name: String, nth: Int)] = name.components(separatedBy: "|").map { a in
                    let n = a.components(separatedBy: "#"); return n.count == 2 ? (n[0], max((Int(n[1]) ?? 1) - 1, 0)) : (a, 0)
                }
                if typed.count == 2 {
                    if let c = await awaited({ () -> (name: String, role: String, element: AnyObject)? in
                        let all = controls().filter { $0.role == "AXTextField" }
                        return names.lazy.compactMap { n in all.filter { $0.name == n.name }.dropFirst(n.nth).first }.first
                    }) {
                        // (as typing does it: the field takes the keyboard, what is in it is selected, the text goes in)
                        if let field = (c.element as? NSCell)?.controlView as? NSTextField, let w = field.window, w.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView {
                            editor.selectAll(nil); editor.insertText(typed[1], replacementRange: editor.selectedRange())
                        } else { (c.element as? NSObject)?.setValue(typed[1], forKey: "accessibilityValue") }
                        fputs("TYPED\t\(name)\t\(typed[1])\n", stderr)
                    } else { fputs("NOFIELD\t\(name)\n", stderr) }
                    try? await Task.sleep(nanoseconds: 800_000_000); continue
                }
                @MainActor func look() async -> (name: String, role: String, element: AnyObject)? { await awaited { () -> (name: String, role: String, element: AnyObject)? in
                    // (one that is greyed out is waited for, as a person waits)
                    let all = controls().filter { $0.role != "AXTextField" && $0.element.responds(to: NSSelectorFromString("accessibilityPerformPress"))
                        && (!$0.element.responds(to: NSSelectorFromString("isAccessibilityEnabled")) || (($0.element as? NSObject)?.value(forKey: "accessibilityEnabled") as? Bool ?? true)) }
                    return names.lazy.compactMap { n in all.filter { $0.name == n.name }.dropFirst(n.nth).first ?? all.filter { $0.name.hasPrefix(n.name) }.dropFirst(n.nth).first }.first
                } }
                var found = await look()
                if let c = found, await reveal(c.element) { fputs("PRESSED\t\(name)\tscrolled to\n", stderr); found = await look() }
                if let c = found {
                    let how = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_OPEN"] ?? "press"       // (show, click: a menu is opened that way from the start)
                    let menu = c.role == "AXMenuButton"
                    if menu { opened.menu = nil }
                    // (where the menu is the control's own, as AppKit's are, it is there without being opened)
                    if menu, how == "press" {
                        let view = (c.element as? NSView) ?? (c.element as? NSCell)?.controlView
                        if let own = (c.element as? NSPopUpButtonCell)?.menu ?? (view as? NSPopUpButton)?.menu ?? view?.menu, !items(own).isEmpty {
                            opened.menu = own; fputs("PRESSED\t\(name)\tits menu, as \(type(of: c.element)) has it\n", stderr)
                        }
                    }
                    @MainActor func there(_ seconds: Double) async -> Bool {
                        for _ in 0..<Int(seconds * 10) where opened.menu == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                        return opened.menu != nil
                    }
                    // (where a press has not opened a menu before, in this run, the next menu is asked for at once)
                    let pressed = !menu || (how == "press" && opened.menu == nil && pressOpens.yes)
                    if pressed { _ = c.element.perform(NSSelectorFromString("accessibilityPerformPress")); fputs("PRESSED\t\(name)\n", stderr) }
                    // (a menu that a press doesn't open, as some don't on macOS 26: asked for as a screen reader asks, then clicked where it is,
                    // with a click made here, so the Mac's own pointer stays where it was)
                    var c = c
                    if menu, !(await there(pressed ? 2.5 : 0)), !NSApp.isActive {
                        // (such a menu opens for the app in front: one that is behind, as the copy sometimes is on a Mac nobody sits at, is
                        // brought forward first, and the control is looked for again where it then is)
                        NSApp.activate(ignoringOtherApps: true)
                        NSApp.windows.first { $0.isVisible && $0.canBecomeKey && $0.sheetParent == nil && $0.attachedSheet == nil }?.makeKeyAndOrderFront(nil)
                        for _ in 0..<40 where !NSApp.isActive { try? await Task.sleep(nanoseconds: 200_000_000) }
                        fputs("PRESSED\t\(name)\tthe app brought to the front\(NSApp.isActive ? "" : ", which it didn't come to")\n", stderr)
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if let fresh = await look() { c = fresh; if await reveal(fresh.element), let again = await look() { c = again } }
                    }
                    if menu, opened.menu == nil, how != "click", c.element.responds(to: NSSelectorFromString("accessibilityPerformShowMenu")) {
                        if pressed { pressOpens.yes = false }
                        // (a menu opened this way holds the app until it closes, and on a Mac nobody sits at nothing closes it: while it is held,
                        // it is told to close, with something for the loop it is held in to wake to)
                        let closing = Timer(timeInterval: 0.25, repeats: true) { _ in
                            guard let m = opened.menu else { return }
                            m.cancelTrackingWithoutAnimation()
                            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(wake, atStart: true) }
                        }
                        RunLoop.main.add(closing, forMode: .common)
                        let began = Date()
                        _ = c.element.perform(NSSelectorFromString("accessibilityPerformShowMenu"))
                        closing.invalidate()
                        fputs("PRESSED\t\(name)\tasked for its menu, held \(String(format: "%.1f", Date().timeIntervalSince(began))) s\n", stderr)
                    }
                    // (and that as many as three times, the control looked for afresh each time and its window brought to the front: a list that
                    // has just been drawn again has moved it, and a window that isn't the front one takes the first click for itself)
                    if menu, !(await there(how == "click" ? 0 : 2.5)) {
                        var target = c
                        for attempt in 1...3 where opened.menu == nil {
                            if attempt > 1, let fresh = await look() { target = fresh; if await reveal(fresh.element), let again = await look() { target = again } }
                            guard target.element.responds(to: NSSelectorFromString("accessibilityFrame")),
                                  let frame = ((target.element as? NSObject)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue, frame.width > 0 else { break }
                            let at = NSPoint(x: frame.midX, y: frame.midY)
                            guard let w = NSApp.windows.filter({ $0.isVisible && $0.frame.contains(at) }).max(by: { $0.orderedIndex > $1.orderedIndex }) else { break }
                            let front = "\(NSApp.isActive ? "the app in front" : "the app behind"), \(w.isKeyWindow ? "its window the one typed in" : "its window not the one typed in")"
                            if !NSApp.isActive || !w.isKeyWindow {
                                NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
                                for _ in 0..<25 where !(NSApp.isActive && w.isKeyWindow) { try? await Task.sleep(nanoseconds: 200_000_000) }
                                try? await Task.sleep(nanoseconds: 400_000_000)
                            }
                            func mouse(_ kind: NSEvent.EventType) -> NSEvent? {
                                NSEvent.mouseEvent(with: kind, location: w.convertPoint(fromScreen: at), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)
                            }
                            // (a menu opened by a click holds the app until it closes, and on a Mac nobody sits at it waits for a mouse: while
                            // the click is held, the menu is told to close, the button is let go and Esc is pressed, again and again)
                            let again = Timer(timeInterval: 0.3, repeats: true) { _ in
                                opened.menu?.cancelTrackingWithoutAnimation()
                                if let up = mouse(.leftMouseUp) { NSApp.postEvent(up, atStart: true) }
                                if opened.menu != nil, let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                                                  context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { NSApp.postEvent(esc, atStart: true) }
                            }
                            RunLoop.main.add(again, forMode: .common)
                            let began = Date()
                            if let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp) { NSApp.postEvent(up, atStart: false); w.sendEvent(down) }
                            again.invalidate()
                            let came = await there(3)
                            let screen = w.screen?.frame ?? .zero
                            fputs("PRESSED\t\(name)\tclick \(attempt) on a \(type(of: target.element)) at \(Int(at.x)),\(Int(at.y)) of a screen \(Int(screen.width))x\(Int(screen.height)), \(front), held \(String(format: "%.1f", Date().timeIntervalSince(began))) s: \(came ? "its menu opened" : "no menu")\n", stderr)
                        }
                    }
                } else { fputs("NOCONTROL\t\(name)\n", stderr) }
                await settle()
            }
            opened.menu?.cancelTrackingWithoutAnimation()
            // (what the window shows of the commands it ran, to compare with what they printed)
            fputs("LOG\t" + m.log.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t") + "\n", stderr)
            fputs("DONE\n", stderr)
        case "menu":
            let path = (ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_MENU"] ?? "").components(separatedBy: ">")
            if let menu = NSApp.mainMenu?.items.first(where: { $0.title == path[0] })?.submenu {
                menu.update()
                fputs("MENU\t" + menu.items.map { $0.isSeparatorItem ? "-" : $0.title + ($0.isEnabled ? "" : " (off)") }.joined(separator: "\t") + "\n", stderr)
                if path.count > 1, let i = menu.items.firstIndex(where: { $0.title == path[1] }) { menu.performActionForItem(at: i); fputs("CHOSEN\t\(path[1])\n", stderr) }
                else if path.count > 1 { fputs("NOITEM\t\(path[1])\n", stderr) }
            } else { fputs("NOMENU\t" + (NSApp.mainMenu?.items.map(\.title).joined(separator: ", ") ?? "no menu bar") + "\n", stderr) }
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
