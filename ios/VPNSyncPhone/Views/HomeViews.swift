// Reach Home, from a server's "Server care" card: files, a printer or a camera at home, through the VPN. Setting it
// up, what's shared and with whom. What it does is in Model/HomeCare.swift.
import SwiftUI

/// A Lucide icon (Assets.xcassets/Lucide), in the colour of the text around it.
struct LucideImage: View {
    let name: String
    var size: CGFloat = 18
    init(_ name: String, size: CGFloat = 18) { self.name = name; self.size = size }
    var body: some View {
        Image("lucide-" + name).renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct HomeTile: View {
    let icon: String
    var tint = Dusk.ink
    var fill = Dusk.track
    var body: some View {
        LucideImage(icon).foregroundStyle(tint).frame(width: 34, height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
    }
}

/// The capsule buttons in a row (Open, Share).
private struct RowPill: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
            .padding(.horizontal, 14).frame(minHeight: 36)
            .background(Capsule().fill(Dusk.pill))
            .overlay(Capsule().strokeBorder(Dusk.rim, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : enabled ? 1 : 0.45)
            .contentShape(Rectangle().inset(by: -4))
    }
}

private extension ServerHome {
    /// The way's name, as it is from an iPhone: the Mac isn't this device.
    static func title(_ w: Way) -> String { w == .mac ? String(localized: "A Mac") : w.title }
    var nameHere: String { host ?? way.map(Self.title) ?? String(localized: "Home") }
}

struct HomeSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let server: String
    @ObservedObject var care: HomeCare
    @ObservedObject var live: ServerLive
    /// The server sends alerts, so it also says when home drops out.
    let alerts: Bool

    @State private var way = ServerHome.Way.linux
    @State private var network = ""
    @State private var file: URL?
    @State private var renaming: ServerHome.Thing?
    @State private var newName = ""
    @State private var askOff = false
    /// An shared folder that no app on this iPhone opens by itself: what to do with its address.
    @State private var folder: String?
    @State private var choosing = false

    private var settingUp: Bool { care.home.map { $0.state == .off || $0.state == .waiting } ?? true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).padding(.top, -12)
                        .fixedSize(horizontal: false, vertical: true)
                    if let h = care.home {
                        if h.state == .off { setup(h) } else if h.state == .waiting { waiting(h) } else { connected(h) }
                    } else if let n = care.note {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(n).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button("Try Again") { load() }.font(.subheadline.weight(.semibold))
                        }
                        .card()
                    } else {
                        HStack(spacing: 8) { ProgressView(); Text("Asking \(server)…").foregroundStyle(.secondary) }.card()
                    }
                }
                .padding(16)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationDestination(isPresented: $choosing) { HomeWhoList(server: server, care: care, live: live) }
            .background(Backdrop())
            .navigationTitle(settingUp ? String(localized: "Reach Home") : String(localized: "Home"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(care.busy != nil) } }
        }
        .toasts()
        .interactiveDismissDisabled(care.busy != nil)
        .task { care.failed = nil; load() }
        #if DEBUG
        .task {   // test hook, for screenshots: -homeWay router, -homeWho YES
            if let w = UserDefaults.standard.string(forKey: "homeWay").flatMap(ServerHome.Way.init) { way = w }
            if UserDefaults.standard.bool(forKey: "homeWho") { try? await Task.sleep(nanoseconds: 2_000_000_000); choosing = true }
        }
        #endif
        .task(id: care.home?.state) { await care.watch(server, store) }
        .onChange(of: care.home?.way, initial: true) { _, w in if let w { way = w } }
        // the router's file is made when its settings are there, and goes with this sheet (it holds home's key)
        .onChange(of: care.code, initial: true) { _, c in makeFile(c) }
        .onDisappear { discardFile() }
        .alert("Name", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save") { if let d = renaming, let n = ServerHome.name(newName) { care.share(d, on: d.on, name: n, server, store) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Devices reach it by this name with .home after it.") }
        .alert("Open it in Files", isPresented: Binding(get: { folder != nil }, set: { if !$0 { folder = nil } })) {
            Button("Copy Address") { UIPasteboard.general.string = folder; store.show(String(localized: "Copied")) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("In the Files app, tap ⋯, then Connect to Server, and enter \(folder ?? "").") }
    }

    private var subtitle: String {
        guard let h = care.home else { return String(localized: "Through \(server)") }
        switch h.state {
        case .off, .waiting: return String(localized: "Your files, printer and cameras, from anywhere")
        case .on: return String(localized: "Connected through \(server)")
        case .lost: return String(localized: "Through \(server)")
        }
    }

    private func load() { Task { await care.load(server, store) } }

    private func note(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            Text(s).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline).foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.orange.opacity(0.14)))
    }

    /// What to do, or what was done, in the provider's firewall for the port home calls.
    @ViewBuilder private var portSaid: some View {
        if let s = care.said { Text(s).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true) }
    }

    private func footnote(_ s: LocalizedStringKey) -> some View {
        Text(s).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: connected

    @ViewBuilder private func connected(_ h: ServerHome) -> some View {
        if let p = h.problemText(server) { note(p) }
        if let f = care.failed { note(f) }
        portSaid
        found(h)
        who(h)
        if h.state == .on {
            HStack(alignment: .top, spacing: 12) {
                HomeTile(icon: "house", tint: Dusk.onInk, fill: Palette.online.opacity(0.18))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(h.nameHere) is on").font(.body.weight(.semibold))
                    Text(alerts ? String(localized: "It keeps your home connected. You get an alert if it drops out.")
                                : String(localized: "It keeps your home connected. Turn on Server alerts to hear when it drops out."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .card(20, padding: 14)
            .accessibilityElement(children: .combine)
        }
        footnote("The names work while this iPhone is on the VPN.")
        Button(role: .destructive) { askOff = true } label: {
            HStack(spacing: 8) {
                if care.busy == "off" { ProgressView().controlSize(.small) }
                Text("Turn Off Reach Home…").font(.body.weight(.semibold))
            }
            .foregroundStyle(.red).frame(maxWidth: .infinity)
        }
        .card(20, padding: 14)
        .disabled(care.busy != nil)
        .confirmationDialog("Turn off Reach Home?", isPresented: $askOff, titleVisibility: .visible) {
            Button("Turn Off", role: .destructive) { care.change("off", .off, server, store) }
        } message: { Text("Nothing at home can be reached any more, and \(server) forgets its keys. To use it again you set it up again at home.") }
    }

    private func found(_ h: ServerHome) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Found at home").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if care.busy == "scan" { ProgressView().controlSize(.small) }
                Button("Look Again") { care.change("scan", .scan, server, store) }
                    .font(.subheadline.weight(.semibold)).disabled(care.busy != nil || h.state != .on)
            }
            .padding(.horizontal, 14).padding(.top, 13).padding(.bottom, 9)
            if h.things.isEmpty {
                Text("Nothing found yet. Files, printers and cameras show up here when they're on.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 14)
            }
            ForEach(h.things) { d in
                Rectangle().fill(Dusk.rim).frame(height: 1)
                row(d)
            }
        }
        .card(20, padding: 0)
    }

    private func row(_ d: ServerHome.Thing) -> some View {
        HStack(spacing: 12) {
            HomeTile(icon: d.kind.icon)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(d.kind.title).font(.body.weight(.semibold)).lineLimit(2).layoutPriority(1)
                    if let c = d.called { Text(verbatim: c).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                }
                Text(d.on ? d.domain : String(localized: "Not shared")).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            HStack(spacing: 2) {
                Group {
                    if care.busy == d.address { ProgressView() }
                    else if !d.on {
                        Button("Share") { care.share(d, on: true, server, store) }.buttonStyle(RowPill()).disabled(care.busy != nil)
                    } else if d.url != nil {
                        Button("Open") { open(d) }.buttonStyle(RowPill())
                    } else {
                        // (an app has to use it, such as printing: it's ready)
                        LucideImage("circle-check", size: 22).foregroundStyle(care.home?.state == .on ? AnyShapeStyle(Dusk.onInk) : AnyShapeStyle(.tertiary))
                            .accessibilityHidden(false).accessibilityLabel("Shared")
                    }
                }
                .frame(minWidth: 72, minHeight: 36)
                Menu {
                    if d.on, d.url != nil { Button("Open", systemImage: "arrow.up.forward.app") { open(d) } }
                    if d.on {
                        Button("Copy Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = d.domain; store.show(String(localized: "Copied")) }
                        Button("Copy Address", systemImage: "number") { UIPasteboard.general.string = d.here; store.show(String(localized: "Copied")) }
                    }
                    Button("Rename…", systemImage: "pencil") { newName = d.name; renaming = d }
                    if d.on { Button("Stop Sharing", systemImage: "eye.slash", role: .destructive) { care.share(d, on: false, server, store) } }
                    else { Button("Share", systemImage: "plus.circle") { care.share(d, on: true, server, store) } }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 30, height: 44).contentShape(Rectangle())
                }
                .disabled(care.busy != nil)
                .accessibilityLabel(String(localized: "More for \(d.name)"))
            }
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 8)
        .frame(minHeight: 62)
    }

    /// Web pages open in the browser. A shared folder may have no app that takes its address: then it says how.
    private func open(_ d: ServerHome.Thing) {
        guard let u = d.url else { return }
        openURL(u) { taken in if !taken { folder = u.absoluteString } }
    }

    // MARK: who

    private func who(_ h: ServerHome) -> some View {
        let person = live.usage?.person ?? [:]
        let mine = h.devices(live.allDevices.map(\.name)) { person[$0] }
        let names = h.who.map { $0.hasPrefix("@") ? String($0.dropFirst()) : live.title($0) }
        let known = live.usage != nil          // (before the devices are read, nothing is said about their number)
        return Button { choosing = true } label: {
            HStack(alignment: .top, spacing: 12) {
                HomeTile(icon: "user")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Who can reach them").font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                    if !names.isEmpty {
                        Text(names.count > 2 ? String(localized: "\(names[0]) and \(names.count - 1) more") : names.formatted(.list(type: .and)))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Dusk.ink)
                    }
                    if known { Text(h.whoText(mine.count)).font(.subheadline).foregroundStyle(mine.isEmpty ? Color.orange : .secondary) }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if care.busy == "who" { ProgressView() }
                    else { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                }
                .frame(height: 34)
            }
            .card(20, padding: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: setting up

    @ViewBuilder private func setup(_ h: ServerHome) -> some View {
        Text("Pick something at home that is always on").font(.subheadline.weight(.semibold)).padding(.horizontal, 6).padding(.top, 6)
        VStack(spacing: 0) {
            ForEach(ServerHome.Way.allCases) { w in
                if w != .linux { Rectangle().fill(Dusk.rim).frame(height: 1) }
                choice(w)
            }
        }
        .card(20, padding: 0)
        VStack(alignment: .leading, spacing: 8) {
            Text(stepTitle).font(.body.weight(.semibold))
            Text(stepText).font(.subheadline).foregroundStyle(.secondary)
            if way == .router {
                Text("Home's network").font(.subheadline.weight(.semibold)).padding(.top, 4)
                TextField("Home's network", text: $network, prompt: Text(verbatim: "192.168.1.0/24"))
                    .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Dusk.track))
                Text("Your router's settings show it.").font(.footnote).foregroundStyle(.secondary)
            }
            if way != .mac {
                Button { begin() } label: {
                    HStack(spacing: 8) {
                        if care.busy == "setup" { ProgressView().tint(.white) }
                        Text(way == .linux ? String(localized: "Get the Command") : String(localized: "Get the File"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(MainButtonStyle()).controlSize(.large)
                .disabled(care.busy != nil || (way == .router && !HomeCommand.isNetwork(network)))
                .padding(.top, 6)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .card(20, padding: 14)
        if let f = care.failed { note(f) }
        portSaid
        footnote("Home calls \(server), not the other way round. Your router stays as it is, with no port opened.")
    }

    private func choice(_ w: ServerHome.Way) -> some View {
        let on = way == w
        return Button { way = w; care.failed = nil } label: {
            HStack(spacing: 12) {
                HomeTile(icon: w.icon, tint: on ? Dusk.ink : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ServerHome.title(w)).font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                    Text(w == .mac ? String(localized: "Set up in VPN Sync on that Mac") : w.about).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(on ? Dusk.ink : Color.secondary.opacity(0.5))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(care.busy != nil)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var stepTitle: String {
        switch way {
        case .linux: return String(localized: "One command, once")
        case .router: return String(localized: "A file for your router")
        case .mac: return String(localized: "Set it up on that Mac")
        }
    }
    private var stepText: String {
        switch way {
        case .linux: return String(localized: "You get a command to paste into the terminal of the Raspberry Pi or Linux computer. It does the rest.")
        case .router: return String(localized: "Many routers can use WireGuard, such as GL.iNet, ASUS and OpenWrt ones. You get a file to import there.")
        case .mac: return String(localized: "In VPN Sync on the Mac that stays at home, choose Reach Home in the Tools menu.")
        }
    }

    private func begin() {
        guard way != .mac else { return }
        care.change("setup", way == .router ? .setupRouter(network: network) : .setupLinux, server, store)
    }

    // MARK: waiting

    @ViewBuilder private func waiting(_ h: ServerHome) -> some View {
        let w = h.way ?? way
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                HomeTile(icon: w.icon)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ServerHome.title(w)).font(.subheadline).foregroundStyle(.secondary)
                    Text(w == .linux ? String(localized: "Run this on it once") : w == .router ? String(localized: "Load these settings into it") : String(localized: "Set it up on that Mac"))
                        .font(.body.weight(.semibold))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if w == .mac {
                Text("It was started from a Mac. Finish it there, or start over here.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                if let code = care.code {
                    // (the command is for copying, not reading: its two ends in one line)
                    Text(verbatim: code).font(.caption.monospaced()).lineLimit(w == .linux ? 1 : 12).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Dusk.track))
                        .accessibilityLabel(w == .linux ? String(localized: "The command") : String(localized: "The router's settings"))
                    if w == .linux {
                        HStack(spacing: 10) {
                            Button { copySecret(code); store.show(String(localized: "Copied")) } label: { Label("Copy", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                                .buttonStyle(MainButtonStyle())
                            ShareLink(item: code) { Label("Share…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                                .buttonStyle(MainButtonStyle())
                        }
                    } else if let file {
                        ShareLink(item: file) { Label("Share the File…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                            .buttonStyle(MainButtonStyle()).controlSize(.large)
                    }
                } else if let n = care.note {
                    Text(n).font(.subheadline).foregroundStyle(.orange)
                } else {
                    HStack(spacing: 8) { ProgressView(); Text("Asking \(server)…").foregroundStyle(.secondary) }
                }
                Text(w == .linux ? String(localized: "Paste it into the terminal there. It installs WireGuard, and starts by itself after a power cut. It holds home's key, so don't post it anywhere.")
                                 : String(localized: "In the router's WireGuard page, import this file. It holds home's key, so don't post it anywhere."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .card(20, padding: 14)
        HStack(spacing: 14) {
            ProgressView().frame(width: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Waiting for home to connect").font(.body.weight(.semibold))
                Text("This page goes on by itself as soon as it does.").font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .card(20, padding: 14)
        .accessibilityElement(children: .combine)
        if let f = care.failed { note(f) }
        portSaid
        footnote("Home calls \(server), not the other way round. Your router stays as it is, with no port opened.")
        Button { care.change("off", .off, server, store) } label: {
            HStack(spacing: 8) {
                if care.busy == "off" { ProgressView().controlSize(.small) }
                Text("Start Over").font(.body.weight(.semibold))
            }
            .foregroundStyle(Dusk.ink).frame(maxWidth: .infinity)
        }
        .card(20, padding: 14)
        .disabled(care.busy != nil)
    }

    private func makeFile(_ code: String?) {
        discardFile()
        guard let code, care.home?.way == .router else { return }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            let url = dir.appendingPathComponent("vpn-sync-home.conf")
            try Data((code + "\n").utf8).write(to: url, options: [.atomic, .completeFileProtection])
            file = url
        } catch { care.failed = String(localized: "The file couldn't be saved there.") }
    }
    private func discardFile() {
        if let file { ServerCare.discard(file) }
        file = nil
    }
}

/// Who can reach what's shared: people, and the devices that are nobody's.
struct HomeWhoList: View {
    @EnvironmentObject var store: Store
    let server: String
    @ObservedObject var care: HomeCare
    @ObservedObject var live: ServerLive

    var body: some View {
        let person = live.usage?.person ?? [:]
        // (and who is let in already: they can be taken away, also without a device now, or as somebody's)
        let who = care.home?.who ?? []
        let people = Array(Set(person.values).union(who.filter { $0.hasPrefix("@") }.map { String($0.dropFirst()) })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let nobodys = live.allDevices.map(\.name).filter { person[$0] == nil || who.contains($0) }
        List {
            Group {
                if let f = care.failed { Section { Text(f).font(.callout).foregroundStyle(.orange) } }
                if !people.isEmpty {
                    Section { ForEach(people, id: \.self) { p in pick("@" + p, p, detail: live.usage?.people.first { $0.name == p }?.devices.map { live.title($0) }.formatted(.list(type: .and))) } }
                    header: { Text("People").textCase(nil) }
                }
                if !nobodys.isEmpty {
                    Section { ForEach(nobodys, id: \.self) { d in pick(d, live.title(d)) } } header: { Text("Devices").textCase(nil) }
                }
            }
            .listRowBackground(Dusk.panel)
        }
        .duskList()
        .navigationTitle("Who can reach them")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pick(_ key: String, _ title: String, detail: String? = nil) -> some View {
        let on = care.home?.who.contains(key) == true
        return Button { care.setWho(key, !on, server, store) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(Color.primary)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Dusk.ink : Color.secondary.opacity(0.5))
            }
        }
        .disabled(care.busy != nil)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
