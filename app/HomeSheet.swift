// Reach Home, in the Tools menu: files, a printer or a camera at home, through the VPN (vpn-sync at-home). Something at home
// that's always on calls the server; this sets that up, and says what's shared and with whom.
import SwiftUI
import UniformTypeIdentifiers

struct HomeSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var t
    let server: String

    @State private var home: ServerHome?
    @State private var error: String?               // the server couldn't be read
    @State private var needsTools = false
    @State private var busy: String?                // what is changing: a thing's address, "scan", "who", "setup" or "off"
    @State private var failed: String?
    @State private var way = ServerHome.Way.linux
    @State private var network = ""
    @State private var code: String?
    @State private var renaming: ServerHome.Thing?
    @State private var newName = ""
    @State private var askOff = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reach Home").font(.system(size: 20, weight: .bold, design: .rounded))
                    Text(home.map { $0.state == .off || $0.state == .waiting } == true ? String(localized: "Your files, printer and cameras, from anywhere") : String(localized: "Through \(server)"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let home, home.state == .on || home.state == .lost { pill(home) }
            }
            if let home {
                if home.state == .off || home.state == .waiting { setup(home) } else { connected(home) }
            } else { asking }
        }
        .padding(24)
        .frame(width: 600)
        .glassSheet()
        .task { await load() }
        .task(id: home?.state) { await wait() }
        .alert("Name", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") { if let d = renaming, let n = ServerHome.name(newName) { change(d.address, ["share", d.address, d.on ? "on" : "off", n]) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Devices reach it by this name with .home after it.") }
        .confirmationDialog("Turn off Reach Home?", isPresented: $askOff) {
            Button("Turn Off", role: .destructive) { change("off", ["off"]) }
        } message: { Text("Nothing at home can be reached any more, and \(server) forgets its keys. To use it again you set it up again at home.") }
    }

    private func pill(_ h: ServerHome) -> some View {
        let tint = h.state == .on && h.problem == nil ? t.online : Color.orange
        return HStack(spacing: 7) { LucideIcon(h.state == .on ? "circle-check" : "triangle-alert", size: 14); Text(h.headline).font(.system(size: 12.5, weight: .semibold)) }
            .foregroundStyle(tint).padding(.horizontal, 12).frame(height: 28)
            .background(tint.opacity(0.18), in: Capsule())
            .accessibilityElement(children: .combine)
    }

    private var asking: some View {
        VStack(spacing: 12) {
            if let error {
                Text(error).font(.callout).foregroundStyle(needsTools ? Color.secondary : .red).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Done") { dismiss() }
                    if needsTools { Button("Set Up…") { dismiss(); m.installServer = server }.glassButton(prominent: true) }
                    else { Button("Try Again") { Task { await load() } }.glassButton(prominent: true) }
                }
            } else { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking \(server)…").foregroundStyle(.secondary) } }
        }
        .padding(24).frame(maxWidth: .infinity, minHeight: 300).glassPanel(16)
    }

    // MARK: connected

    @ViewBuilder private func connected(_ h: ServerHome) -> some View {
        let on = h.state == .on
        HStack(alignment: .top, spacing: 0) {
            RouteStop("smartphone", String(localized: "Your devices"), String(localized: "anywhere"), on)
            RouteLine(on: on)
            RouteStop("server", server, String(localized: "passes it on"), on)
            RouteLine(on: on)
            RouteStop("house", String(localized: "Home"), h.homeName, on)
        }
        .padding(18).glassPanel(16)
        if let p = h.problemText(server) { note(p) }
        found(h)
        who(h)
        if let failed { note(failed) }
        HStack(spacing: 10) {
            Text("Nothing at home is opened to the internet.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if busy == "off" { ProgressView().controlSize(.small) }
            Button("Turn Off…") { askOff = true }.disabled(busy != nil)
            Button("Done") { dismiss() }.glassButton(prominent: true).keyboardShortcut(.defaultAction)
        }
    }

    private func note(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) { LucideIcon("triangle-alert", size: 14); Text(s).font(.callout).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0) }
            .foregroundStyle(.orange).padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func found(_ h: ServerHome) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Found at home").font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if busy == "scan" { ProgressView().controlSize(.small) }
                Button("Look Again") { change("scan", ["scan"]) }.buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.brandInk)
                    .disabled(busy != nil || h.state != .on)
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 9)
            if h.things.isEmpty {
                Text(h.way == .mac ? "Nothing found yet. If macOS was told not to let VPN Sync onto the local network, allow it in System Settings, under Privacy & Security, Local Network."
                     : "Nothing found yet. Files, printers and cameras show up here when they're on.").font(.callout).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 14)
            } else {
                // (a home with many of them scrolls; one with a few is as high as they are)
                ScrollView {
                    VStack(spacing: 0) { ForEach(h.things) { d in Hairline(); row(d) } }
                }
                .frame(height: min(CGFloat(h.things.count) * 57, 285)).scrollFade()
            }
        }
        .glassPanel(16)
    }

    private func row(_ d: ServerHome.Thing) -> some View {
        HStack(spacing: 12) {
            LucideIcon(d.kind.icon, size: 17).foregroundStyle(Color.brandInk)
                .frame(width: 34, height: 34).background(t.track, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(d.kind.title).font(.system(size: 13.5, weight: .semibold))
                    if let c = d.called { Text(verbatim: c).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Text(verbatim: d.on ? d.domain : d.address).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if busy == d.address { ProgressView().controlSize(.small) }
            Menu {
                if d.on, let u = d.url { Button("Open") { Outside.open(u) } }
                if d.on { Button("Copy Name") { Outside.copy(d.domain) }; Button("Copy Address") { Outside.copy(d.here) } }
                Button("Rename…") { newName = d.name; renaming = d }
            } label: { LucideIcon("ellipsis", size: 15, label: String(localized: "More for \(d.name)")) }
                .fullLabelMenu().foregroundStyle(.secondary).disabled(busy != nil)
            Toggle(isOn: Binding(get: { d.on }, set: { on in
                if let i = home?.things.firstIndex(where: { $0.id == d.id }) { home?.things[i].on = on }
                change(d.address, ["share", d.address, on ? "on" : "off"])
            })) { Text("\(d.kind.title), \(d.name), can be reached") }
                .labelsHidden().toggleStyle(.switch).disabled(busy != nil)
        }
        .padding(.horizontal, 16).frame(height: 56)
    }

    private var devices: [String] { m.server == server ? m.devices.map(\.name) : (m.usageByServer[server]?.usage.keys.sorted() ?? []) }
    /// (and who is let in already: they can be taken away, also without a device now)
    private var people: [String] { Array(Set((m.usageByServer[server]?.person ?? [:]).values).union((home?.who ?? []).filter { $0.hasPrefix("@") }.map { String($0.dropFirst()) })).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    private func who(_ h: ServerHome) -> some View {
        let mine = h.devices(devices) { m.usageByServer[server]?.person[$0] }
        let nobodys = devices.filter { m.usageByServer[server]?.person[$0] == nil || h.who.contains($0) }
        let names = h.who.map { $0.hasPrefix("@") ? String($0.dropFirst()) : m.deviceTitle($0, server: server) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Who can reach them").font(.system(size: 13.5, weight: .semibold))
                Text(h.whoText(mine.count)).font(.callout).foregroundStyle(mine.isEmpty ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if busy == "who" { ProgressView().controlSize(.small) }
            Menu {
                if !people.isEmpty { Section("People") { ForEach(people, id: \.self) { p in pick(h, "@" + p, p) } } }
                if !nobodys.isEmpty { Section("Devices") { ForEach(nobodys, id: \.self) { d in pick(h, d, m.deviceTitle(d, server: server)) } } }
            } label: {
                HStack(spacing: 6) { Text(names.isEmpty ? String(localized: "Choose") : names.count > 2 ? String(localized: "\(names[0]) and \(names.count - 1) more") : names.formatted(.list(type: .and))).lineLimit(1); LucideIcon("chevron-down", size: 12) }
                    .foregroundStyle(Color.brandInk)
            }
            .pillMenu().disabled(busy != nil).accessibilityLabel("Who can reach them")
        }
        .padding(.horizontal, 16).padding(.vertical, 13).glassPanel(16)
    }
    private func pick(_ h: ServerHome, _ key: String, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { h.who.contains(key) }, set: { on in
            let now = on ? h.who + [key] : h.who.filter { $0 != key }
            home?.who = now
            change("who", ["who"] + (now.isEmpty ? ["none"] : now))
        }))
    }

    // MARK: setting up

    @ViewBuilder private func setup(_ h: ServerHome) -> some View {
        let waiting = h.state == .waiting
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick something at home that is always on").font(.system(size: 13.5, weight: .semibold))
            HStack(spacing: 10) { ForEach(ServerHome.Way.allCases) { w in card(w, waiting) } }
        }
        VStack(alignment: .leading, spacing: 10) {
            if waiting {
                Text(way == .linux ? "Run this on it once" : way == .mac ? "This Mac connects your home" : "Load these settings into it").font(.system(size: 13.5, weight: .semibold))
                if let code, way != .mac {
                    HStack(spacing: 10) {
                        Text(verbatim: code).font(.system(size: 11.5, design: .monospaced)).lineLimit(way == .linux ? 2 : 5).truncationMode(.middle).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if way == .linux { Button("Copy") { Outside.copy(code) }.glassButton(prominent: true) }
                        else { Button("Save the File…") { save(code) }.glassButton(prominent: true) }
                    }
                    .padding(12).background(t.track, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                Text(way == .linux ? "Paste it into the terminal there. It installs WireGuard, and starts by itself after a power cut. It holds home's key, so don't post it anywhere."
                     : way == .mac ? "It calls \(server) by itself from now on. If macOS asks whether VPN Sync may find devices on local networks, choose Allow."
                     : "In the router's WireGuard page, import this file. It holds home's key, so don't post it anywhere.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Waiting for home to connect").font(.system(size: 13, weight: .semibold))
                        Text("This page goes on by itself as soon as it does.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4).accessibilityElement(children: .combine)
            } else {
                Text(stepTitle).font(.system(size: 13.5, weight: .semibold))
                Text(stepText).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if way == .router {
                    HStack { Text("Home's network"); TextField("192.168.1.0/24", text: $network).textFieldStyle(.roundedBorder).frame(width: 170) }.font(.callout)
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).glassPanel(16)
        if let failed { note(failed) }
        HStack(spacing: 10) {
            Text("Home calls \(server), not the other way round. Your router stays as it is, with no port opened.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if busy != nil { ProgressView().controlSize(.small) }
            if waiting {
                Button("Start Over") { change("off", ["off"]) }.disabled(busy != nil)
                Button("Done") { dismiss() }.glassButton(prominent: true)
            } else {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(way == .linux ? "Get the Command" : way == .mac ? "Use This Mac" : "Get the File") { begin() }
                    .glassButton(prominent: true).keyboardShortcut(.defaultAction).disabled(busy != nil || (way == .router && !Self.isNetwork(network)))
            }
        }
    }
    private var stepTitle: String {
        way == .linux ? String(localized: "One command, once") : way == .mac ? String(localized: "This Mac connects your home") : String(localized: "A file for your router")
    }
    private var stepText: String {
        switch way {
        case .linux: return String(localized: "You get a command to paste into the terminal of the Raspberry Pi or Linux computer. It does the rest.")
        case .mac: return String(localized: "It has to stay at home, logged in and plugged in. VPN Sync keeps it awake for this.")
        case .router: return String(localized: "Many routers can use WireGuard, such as GL.iNet, ASUS and OpenWrt ones. You get a file to import there.")
        }
    }
    private func card(_ w: ServerHome.Way, _ waiting: Bool) -> some View {
        let on = way == w
        return Button { way = w; failed = nil } label: {
            VStack(alignment: .leading, spacing: 8) {
                LucideIcon(w.icon, size: 20).foregroundStyle(on ? Color.brandInk : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(w.title).font(.system(size: 13, weight: .semibold))
                    Text(w.about).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
            .background(t.track, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(on ? AnyShapeStyle(Color.brandInk) : AnyShapeStyle(t.rim), lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(busy != nil || (waiting && !on)).opacity(waiting && !on ? 0.45 : 1)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
    static func isNetwork(_ s: String) -> Bool { s.wholeMatch(of: #/(10|172|192)(\.\d{1,3}){3}\/(2[2-9])/#) != nil }

    private func save(_ text: String) {
        let p = NSSavePanel(); p.nameFieldStringValue = "vpn-sync-home.conf"; p.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .plainText]
        guard p.runModal() == .OK, let u = p.url else { return }
        // (it holds a key: only this user reads it)
        if !FileManager.default.createFile(atPath: u.path, contents: Data((text + "\n").utf8), attributes: [.posixPermissions: 0o600]) { failed = String(localized: "The file couldn't be saved there.") }
    }

    // MARK: asking and changing

    private func begin() {
        guard busy == nil else { return }
        busy = "setup"; failed = nil
        let words = ["at-home", server, "setup", way.rawValue] + (way == .router ? ["--lan", network] : [])
        Task {
            let (rc, out) = await m.runCLI(words, quiet: true)
            if rc == 0, let h = ServerHome.parse(out) { code = ServerHome.code(out); withAnimation(.snappy) { home = h } }
            else { failed = ServerHome.refusal(out) ?? m.toolError(server, out) }
            busy = nil
        }
    }

    private func load() async {
        error = nil; needsTools = false
        guard !server.isEmpty else { return }
        if network.isEmpty { network = Self.ownNetwork() ?? "" }
        let (rc, out) = await m.runCLI(["at-home", server, "status"], quiet: true)
        guard rc == 0, let h = ServerHome.parse(out) else { needsTools = out.contains("tools are too old"); error = m.toolError(server, out); return }
        if let w = h.way { way = w }
        home = h
        if h.state == .waiting, h.way != .mac, code == nil {
            let (rc, out) = await m.runCLI(["at-home", server, "code"], quiet: true)
            if rc == 0 { code = ServerHome.code(out) }
        }
    }
    /// While home hasn't connected yet it's asked every few seconds; afterwards once in a while, as long as this is open.
    private func wait() async {
        while !Task.isCancelled, let s = home?.state, s != .off {
            try? await Task.sleep(for: .seconds(s == .waiting ? 5 : 30))
            guard !Task.isCancelled, busy == nil, renaming == nil else { continue }
            let (rc, out) = await m.runCLI(["at-home", server, "status"], quiet: true)
            if rc == 0, busy == nil, let h = ServerHome.parse(out), h != home { withAnimation(.snappy) { home = h } }
        }
    }

    private func change(_ what: String, _ words: [String]) {
        guard busy == nil else { return }
        busy = what; failed = nil
        Task {
            let (rc, out) = await m.runCLI(["at-home", server] + words, quiet: true)
            if rc == 0, let h = ServerHome.parse(out) { withAnimation(.snappy) { home = h }; if h.state == .off { code = nil } }
            else { let why = ServerHome.refusal(out) ?? m.toolError(server, out); await load(); failed = why }
            busy = nil
        }
    }

    /// The network this Mac is in, as a guess at home's: the private one on Wi-Fi or a cable.
    static func ownNetwork() -> String? {
        if isDemo { return "192.168.1.0/24" }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for p in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0 }) {
            guard let a = p.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), let n = p.pointee.ifa_netmask, String(cString: p.pointee.ifa_name).hasPrefix("en") else { continue }
            let ip = UInt32(bigEndian: a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr })
            let mask = UInt32(bigEndian: n.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr })
            let net = ip & mask, text = "\(net >> 24).\(net >> 16 & 255).\(net >> 8 & 255).\(net & 255)/\(mask.nonzeroBitCount)"
            if isNetwork(text) { return text }
        }
        return nil
    }
}
