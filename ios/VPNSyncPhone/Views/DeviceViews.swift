// Devices: the list, a device's sheet (usage, limit, pause, profiles, remove), the limit
// editor, adding a device, and the WireGuard QR code.
import SwiftUI
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

struct DevicesList: View {
    @ObservedObject var live: ServerLive
    @Binding var selected: DeviceInfo?
    /// Select mode (for removing several): tapping a row ticks it instead of opening it.
    var selecting = false
    @Binding var selection: Set<String>
    var onPause: (String, Bool) -> Void = { _, _ in }
    var onRemove: ([String]) -> Void = { _ in }

    /// Devices under the person who uses them.
    @AppStorage("groupByPerson") private var grouped = false

    private var people: [(name: String, devices: [String])] { live.usage?.people ?? [] }
    private var isGrouped: Bool { grouped && !people.isEmpty && !selecting }

    private struct DeviceGroup: Identifiable {
        enum Kind: Hashable { case all, online, offline, person(String?) }
        let id: Kind
        let devices: [DeviceInfo]
    }

    /// Online, then offline; by person: everyone's devices, then those that are no one's.
    private var groups: [DeviceGroup] {
        let list = live.allDevices
        if isGrouped {
            let of = live.usage?.person ?? [:]
            return (people.map { p in DeviceGroup(id: .person(p.name), devices: list.filter { of[$0.name] == p.name }) }
                    + [DeviceGroup(id: .person(nil), devices: list.filter { of[$0.name] == nil })]).filter { !$0.devices.isEmpty }
        }
        let on = list.filter { live.isOnline($0.name) }, off = list.filter { !live.isOnline($0.name) }
        guard live.lastSnapshot != nil, !on.isEmpty, !off.isEmpty else { return [DeviceGroup(id: .all, devices: list)] }
        return [DeviceGroup(id: .online, devices: on), DeviceGroup(id: .offline, devices: off)]
    }

    var body: some View {
        if live.allDevices.isEmpty {
            Text(live.link == .live ? String(localized: "No devices on this server yet.") : String(localized: "Loading devices…"))
                .foregroundStyle(.secondary).card()
        } else {
            if !people.isEmpty, !selecting {
                Toggle("Group by person", isOn: $grouped).font(.subheadline).padding(.horizontal, 8)
            }
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: 0) {
                    switch g.id {
                    case .all: EmptyView()
                    case .online: header("Online", g.devices.count)
                    case .offline: header("Offline", g.devices.count)
                    case .person(let p): header(p)
                    }
                    rows(g.devices)
                }
                .card(22, padding: 8)
            }
        }
    }

    private func header(_ title: LocalizedStringKey, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.footnote.weight(.semibold))
            Text(verbatim: "\(count)").font(.footnote.weight(.medium)).monospacedDigit()
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func header(_ person: String?) -> some View {
        HStack(spacing: 8) {
            Text(person ?? String(localized: "No person")).font(.subheadline.weight(.semibold))
            Spacer()
            if let person, let u = live.usage {
                let sum = u.usage(ofPerson: person)
                Text("\(formatBytes(sum.month)) this month").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if let t = u.personLimits[person]?.tightest(sum) { UsageMeter(fraction: t.fraction, width: 40) }
            }
        }
        .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 4)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func rows(_ list: [DeviceInfo]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, d in
                Button {
                    if selecting {
                        if selection.contains(d.name) { selection.remove(d.name) } else { selection.insert(d.name) }
                    } else { selected = d }
                } label: {
                    HStack(spacing: 0) {
                        if selecting {
                            Image(systemName: selection.contains(d.name) ? "checkmark.circle.fill" : "circle")
                                .font(.title3).foregroundStyle(selection.contains(d.name) ? Color.accentColor : .secondary)
                                .padding(.leading, 8)
                                .accessibilityLabel(selection.contains(d.name) ? String(localized: "Selected") : String(localized: "Not selected"))
                        }
                        DeviceRow(device: d, live: live, showChevron: !selecting, showPerson: !isGrouped)
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if !selecting {
                        Button("Open", systemImage: "info.circle") { selected = d }
                        if let p = live.usage?.paused[d.name] {
                            if p.reason != "expired" {
                                Button("Resume Internet", systemImage: "play") { onPause(d.name, false) }
                            }
                        } else {
                            Button("Pause Internet", systemImage: "pause") { onPause(d.name, true) }
                        }
                        Divider()
                        Button("Remove \(d.name)…", systemImage: "trash", role: .destructive) { onRemove([d.name]) }
                    }
                }
                if i < list.count - 1 { Divider().padding(.leading, 56) }
            }
        }
    }
}

struct DeviceRow: View {
    let device: DeviceInfo
    @ObservedObject var live: ServerLive
    var showChevron = true
    var showPerson = false

    var body: some View {
        let n = device.name, online = live.isOnline(n)
        let dimmed = !online && live.lastSnapshot != nil
        HStack(spacing: 12) {
            DeviceAvatar(kind: live.kind(n), online: online, name: n)
                .opacity(dimmed ? 0.6 : 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(live.title(n)).font(.body.weight(.semibold)).lineLimit(1).layoutPriority(1).opacity(dimmed ? 0.85 : 1)
                    if live.title(n) != n { Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    if let p = live.usage?.paused[n] { PausedBadge(info: p) }
                }
                Text(live.via(n) ?? live.lastSeen(n).map { String(localized: "Last seen \(relative($0))") } ?? String(localized: "Not connected"))
                    .font(.caption).foregroundStyle(online ? .primary : .secondary).lineLimit(1).minimumScaleFactor(0.8)
                usageLine(n)
                rulesLine(n)
            }
            Spacer(minLength: 6)
            if online, let r = live.rates[n] {
                VStack(alignment: .trailing, spacing: 1) {
                    speed(r.down, "arrow.down").foregroundStyle(.primary)
                    speed(r.up, "arrow.up").foregroundStyle(.secondary)
                }
                .font(.caption2.weight(.medium)).monospacedDigit()
                .lineLimit(1).fixedSize()
                .frame(minWidth: 62, alignment: .trailing)
            }
            if showChevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.vertical, 8).padding(.horizontal, 8)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func usageLine(_ n: String) -> some View {
        let u = live.usage?.usage[n], l = live.usage?.limits[n]
        if u != nil || l != nil {
            HStack(spacing: 6) {
                Text("\(formatBytes(u?.today ?? 0)) today, \(formatBytes(u?.month ?? 0)) this month")
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                if let l, let t = l.tightest(u ?? DeviceUsage()) { UsageMeter(fraction: t.fraction, width: 40) }
            }
            if let last = live.usage?.expiryNote(n) {
                Text(last.text).font(.caption2).foregroundStyle(last.soon ? Color.orange : .secondary)
            }
        }
    }
}

extension DeviceRow {
    /// Who uses it, its speed cap, its internet hours, its limit of places, and from how many it's in use now.
    private func speed(_ rate: Double, _ symbol: String) -> some View {
        HStack(spacing: 2) { Image(systemName: symbol).imageScale(.small); Text(formatRate(rate)) }
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func rulesLine(_ n: String) -> some View {
        let person = showPerson ? live.usage?.person[n] : nil, cap = live.usage?.caps[n], hours = live.usage?.hours[n]
        if person != nil || cap != nil {
            HStack(spacing: 10) {
                if let person { small(person, "person") }
                if let cap { small(cap.summary, "speedometer") }
            }
        }
        if let hours { small(hours.summary, "clock") }
        if let places = live.usage?.places[n] { small(places.summary, "mappin.and.ellipse") }
        if let inUse = live.usage?.inUse[n] { Text(inUse.label).font(.caption2).foregroundStyle(.orange) }
    }

    private func small(_ text: String, _ symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) { Image(systemName: symbol); Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
            .font(.caption2).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
    }
}

// MARK: - Device sheet

struct DeviceSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let server: String
    let device: DeviceInfo
    @ObservedObject var live: ServerLive

    @State private var files: [ProfileFile] = []
    @State private var loadingFiles = false
    @State private var filesError: String?
    @State private var editingLimit = false
    @State private var editingLastDay = false
    @State private var confirmRemove = false
    @State private var confirmClear = false
    @State private var qr: String?
    @State private var busy = false
    @State private var editing: DeviceRule?
    @State private var confirmRekey = false
    @State private var lostDevice = false
    @State private var automatic = false
    @State private var choosingSites = false
    @State private var twoServers = false
    @State private var toTV = false
    @State private var rekeying = false
    @State private var problem: String?
    /// Only when that's certain: the keys are still the old ones.
    @State private var notReplaced = false
    @StateObject private var sub = DeviceSubscription()
    @StateObject private var setup = DeviceSetupLink()

    var body: some View {
        let n = device.name
        NavigationStack {
            List {
                Group {
                    Section {
                        HStack(spacing: 14) {
                            DeviceAvatar(kind: live.kind(n), online: live.isOnline(n), size: 52, name: n)
                            VStack(alignment: .leading, spacing: 4) {
                                if live.title(n) != n { Text(n).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                                Text(live.via(n) ?? String(localized: "Not connected")).font(.subheadline)
                                if let info = live.devInfo[n] { Text(clientLine(info.platform, info.app)).font(.caption).foregroundStyle(.secondary) }
                                if live.isOnline(n), let r = live.rates[n] {
                                    Text("↓ \(formatRate(r.down))   ↑ \(formatRate(r.up))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    connectionSection(n)
                    inUseSection(n)
                    usageSection(n)
                    DeviceRulesSection(device: n, live: live, editing: $editing) { choosingSites = true } twoServers: { twoServers = true }
                    DeviceReportSection(server: server, name: n, live: live)
                    profilesSection
                    SubscriptionSection(sub: sub, server: server, device: n, qr: $qr)
                    SetupLinkSection(setup: setup, sub: sub, server: server, device: n, title: live.title(n),
                                     automatic: files.contains(where: \.isWireGuard) && !AutoConnect.modes(live.kind(n)).isEmpty ? { automatic = true } : nil, qr: $qr)
                    Section {
                        if rekeying { HStack { ProgressView(); Text("Replacing the keys… this takes up to 3 minutes.").foregroundStyle(.secondary) } }
                        Button("Replace Keys…", systemImage: "key", role: .destructive) { confirmRekey = true }
                            .confirmationDialog("Replace the keys of \(live.title(n))?", isPresented: $confirmRekey, titleVisibility: .visible) {
                                Button("Replace Keys", role: .destructive) { rekey() }
                            } message: {
                                Text("Its profiles, links, subscription address and setup link stop working at once, on every VPN. The device has no VPN until it gets its new profile. Its usage, limits and settings stay. This can't be undone.")
                                #if VPNSYNC_TUNNEL
                                    .adding(store.demo ? nil : ThisDevice.shared.blockLifts(store.linkServers, server: server, devices: [device.name]))
                                #endif
                            }
                        Button("Lost Device — Revoke & Re-issue…", systemImage: "exclamationmark.shield", role: .destructive) { lostDevice = true }
                    } footer: {
                        Text("For a lost device or a profile that got out: new keys on every VPN, with the same name and settings.")
                    }
                    Section {
                        Button("Remove Device…", role: .destructive) { confirmRemove = true }
                    } footer: {
                        Text("Revokes its OpenVPN certificate, removes its WireGuard peer on \(server). This can't be undone.")
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle(live.title(n))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(rekeying) } }
            .navigationDestination(isPresented: $choosingSites) { SitesPage(server: server, device: n) }
            .navigationDestination(isPresented: $twoServers) {
                TwoServersPage(server: server, device: n, live: live, done: { dismiss() }) { Task { await loadFiles(); await setup.load(n, server: server, store: store) } }
            }
            .disabled(busy || rekeying)
            .interactiveDismissDisabled(rekeying)
            .overlay { if busy { ProgressView() } }
            .sheet(isPresented: $editingLimit) { LimitSheet(server: server, target: .device(n), live: live) }
            .sheet(isPresented: $editingLastDay) { LastDaySheet(server: server, target: .device(n), live: live) }
            .sheet(item: $editing) { DeviceRuleSheet(rule: $0, server: server, device: n, live: live) }
            .sheet(isPresented: $automatic) { AutoConnectSheet(server: server, device: n, title: live.title(n), kind: live.kind(n), person: live.usage?.person[n], setup: setup) }
            .sheet(isPresented: $toTV) { SendToTVSheet(server: server, device: n) }
            .sheet(isPresented: $lostDevice) { LostDeviceSheet(server: server, device: n, live: live) }
            .alert(notReplaced ? String(localized: "The keys weren't replaced") : String(localized: "Replace Keys"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
            .fullScreenCover(item: Binding(get: { qr.map(QRText.init) }, set: { qr = $0?.text })) { QRView(name: n, text: $0.text) }
            .confirmationDialog("Remove \(n)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove \(n)", role: .destructive) { remove() }
            } message: {
                Text("Its profiles stop working on every VPN.")
                #if VPNSYNC_TUNNEL
                    .adding(store.demo ? nil : ThisDevice.shared.blockStays(store.linkServers, server: server, devices: [device.name]))
                #endif
            }
            .task { await loadFiles() }
            .task {
                await sub.load(device.name, server: server, store: store)
                if sub.state?.on == true { await setup.load(device.name, server: server, store: store) }
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "automatic") { automatic = true }          // (test hook: -device NAME -automatic YES)
                #endif
            }
            .task { openRequestedRule() }
            #if DEBUG
            .task {   // test hook: -device NAME -chooseSites YES, -twoServers YES, -toTV YES
                if UserDefaults.standard.bool(forKey: "toTV") { try? await Task.sleep(nanoseconds: 1_500_000_000); toTV = true }
                if UserDefaults.standard.bool(forKey: "twoServers") { try? await Task.sleep(nanoseconds: 1_500_000_000); twoServers = true }
                if UserDefaults.standard.bool(forKey: "chooseSites") { try? await Task.sleep(nanoseconds: 1_500_000_000); choosingSites = true }
            }
            #endif
            // the files are deleted in the background (they hold private keys)
            .onChange(of: phase == .active && !store.locked) { _, ready in
                if ready, !rekeying, !loadingFiles, !files.allSatisfy({ FileManager.default.fileExists(atPath: $0.url.path) }) || files.isEmpty { Task { await loadFiles() } }
            }
            .onChange(of: store.pendingImport) { _, d in if d != nil { editingLimit = false; editingLastDay = false; editing = nil; qr = nil } }
            .onDisappear { Profiles.clear() }
        }
        .toasts()
        .presentationDetents([.large])
    }

    /// Each VPN it's connected on: the server port it reaches and its own address and port.
    @ViewBuilder private func connectionSection(_ n: String) -> some View {
        let conns = live.connections(n)
        if !conns.isEmpty {
            Section {
                ForEach(conns, id: \.vpn) { c in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(c.vpn).font(.subheadline.weight(.semibold))
                            Spacer()
                            if let s = c.server { Text("server \(s)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                        }
                        Text("From \(c.from)").font(.subheadline).monospacedDigit().textSelection(.enabled)
                        if let ip = c.vpnIP { Text("VPN address \(ip)").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            } header: { Text("Connection") } footer: {
                Text("“From” is the device's own address and port as the server sees it; behind a router or mobile network that's the router's.")
            }
        }
    }

    /// In use from several places at once: how many, and their networks.
    @ViewBuilder private func inUseSection(_ n: String) -> some View {
        if let inUse = live.usage?.inUse[n] {
            Section {
                Label(inUse.label, systemImage: "mappin.and.ellipse").foregroundStyle(.orange)
                ForEach(inUse.networks, id: \.self) { Text(verbatim: $0).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).textSelection(.enabled) }
            }
        }
    }

    @ViewBuilder private func usageSection(_ n: String) -> some View {
        let u = live.usage?.usage[n] ?? DeviceUsage(), limit = live.usage?.limits[n], pause = live.usage?.paused[n]
        Section("Data") {
            LabeledContent("Today", value: formatBytes(u.today))
            LabeledContent("This month", value: formatBytes(u.month))
            NavigationLink { DeviceTrendsView(device: n, live: live) } label: { Label("Trends", systemImage: "chart.bar.xaxis") }
            if let limit {
                VStack(alignment: .leading, spacing: 6) {
                    Text(limit.summary).font(.subheadline)
                    if let t = limit.tightest(u) {
                        HStack { UsageMeter(fraction: t.fraction, width: 120); Text(t.text).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            if let pause { Label(pause.label, systemImage: "pause.circle.fill").foregroundStyle(.orange) }
            if let last = live.usage?.expiryNote(n) { LabeledContent("Internet", value: last.text) }
            if pause?.reason != "expired" {        // only a later last day brings that one back
                Button(pause == nil ? String(localized: "Pause Internet") : String(localized: "Resume Internet"), systemImage: pause == nil ? "pause" : "play") { setPaused(pause == nil) }
            }
            Button(live.usage?.expiry[n] == nil ? String(localized: "Set Last Day…") : String(localized: "Change Last Day…"), systemImage: "calendar") { editingLastDay = true }
            Button(limit == nil ? String(localized: "Set Usage Limit…") : String(localized: "Edit Usage Limit…"), systemImage: "gauge.with.dots.needle.50percent") { editingLimit = true }
            if limit != nil {
                Button("Remove Limit", systemImage: "xmark.circle", role: .destructive) { confirmClear = true }
                    .confirmationDialog("Remove the usage limit for \(n)?", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("Remove Limit", role: .destructive) { clearLimit() }
                    } message: { Text("Its data use isn't limited any more. If this limit paused it, it gets internet again.") }
            }
        }
    }

    @ViewBuilder private var profilesSection: some View {
        Section {
            if loadingFiles { HStack { ProgressView(); Text("Getting profiles…").foregroundStyle(.secondary) } }
            if let filesError { Text(filesError).foregroundStyle(.red).font(.footnote) }
            ForEach(files) { f in
                HStack {
                    Label {
                        Text(f.label)
                        if f.stronger { Text("Needs \(ServerDisguise.app) or later").font(.footnote).foregroundStyle(.orange) }
                    } icon: { Image(systemName: f.symbol) }
                    Spacer()
                    // (read when tapped, not on every redraw: the files hold the keys)
                    if f.url.pathExtension == "conf" {
                        Button { qr = Self.text(f) } label: { Image(systemName: "qrcode") }.buttonStyle(.borderless)
                            .accessibilityLabel(f.addon.map { String(localized: "Show \(portLabel($0)) QR code") } ?? String(localized: "Show WireGuard QR code"))
                    }
                    if f.url.pathExtension == "txt" {
                        Button { qr = Self.text(f) } label: { Image(systemName: "qrcode") }.buttonStyle(.borderless)
                            .accessibilityLabel(f.addon.map { String(localized: "Show \(portLabel($0)) QR code") } ?? String(localized: "Show Reality QR code"))
                        Button { guard let link = Self.text(f) else { return }; copySecret(link); store.show(f.addon.map { String(localized: "\(portLabel($0)) link copied") } ?? String(localized: "Reality link copied")) } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).accessibilityLabel(f.addon.map { String(localized: "Copy \(portLabel($0)) link") } ?? String(localized: "Copy Reality link"))
                    }
                    ShareLink(item: f.url) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                        .accessibilityLabel("Share \(f.name)")
                }
            }
            if files.contains(where: \.isWireGuard) { Button("Send to TV…", systemImage: "tv") { toTV = true } }
        } header: { Text("Profiles") } footer: {
            Text("Share a profile to the device that uses it. The WireGuard QR code is for the WireGuard app; the Reality link or QR code is for V2Box, Streisand, FoXray or Shadowrocket.")
        }
    }

    /// "iOS, OpenVPN Connect 3.7.4", as far as the OpenVPN client said.
    private func clientLine(_ platform: String, _ app: String) -> String {
        [platform == "-" || platform.isEmpty ? nil : clientPlatformName(platform), prettyClientApp(app)].compactMap { $0 }.joined(separator: clauseSep)
    }

    /// A profile's text; a link without the line break around it.
    private static func text(_ f: ProfileFile) -> String? {
        guard let t = try? String(contentsOf: f.url, encoding: .utf8) else { return nil }
        return f.url.pathExtension == "txt" ? t.trimmingCharacters(in: .whitespacesAndNewlines) : t
    }

    private func loadFiles() async {
        loadingFiles = true; filesError = nil
        defer { loadingFiles = false }
        do { files = try await Profiles.fetch(device.name, server: server, store: store) }
        catch { filesError = error.localizedDescription }
    }

    private func setPaused(_ pause: Bool) {
        busy = true
        store.change {
            defer { busy = false }
            await live.setPaused(device.name, pause)
        }
    }

    private func clearLimit() {
        busy = true
        store.change {
            defer { busy = false }
            do {
                _ = try await store.newTool(server, "vpn-usage", "limit", "\(shellQuoted(device.name)) --clear")
                await live.refreshUsage()
                store.show(String(localized: "\(live.title(device.name)) has no usage limit now."))
            } catch {
                if answerLost(error) { await live.refreshUsage() }
                store.show(error.localizedDescription)
            }
        }
    }

    private func rekey() {
        rekeying = true
        store.change {
            defer { rekeying = false }
            do {
                #if VPNSYNC_TUNNEL
                _ = try await store.cuttingOff(server, [device.name], removes: false) { try await store.newTool(server, "vpn-rekey", shellQuoted(device.name), timeout: 180) }
                #else
                _ = try await store.newTool(server, "vpn-rekey", shellQuoted(device.name), timeout: 180)
                #endif
                let also = await store.alsoThere(server, [device.name], rekey: true)
                store.show([String(localized: "\(live.title(device.name)) has new keys. Give it its new profile."), also].compactMap { $0 }.joined(separator: " "))
            } catch {
                notReplaced = error is NotSent
                problem = await store.rekeyProblem(error, live.title(device.name), on: server)
                if !notReplaced, let also = await store.alsoThere(server, [device.name], rekey: true, only: true) { problem = [problem, also].compactMap { $0 }.joined(separator: " ") }
            }
            // what's there now, whichever way it went
            await live.refreshDevices()
            await live.refreshUsage()
            files = []
            // (no keys in files while the app is locked or in the background: they're fetched when it's back)
            if !store.locked, UIApplication.shared.applicationState != .background { await loadFiles() }
            await sub.load(device.name, server: server, store: store)
            if sub.state?.on == true { await setup.load(device.name, server: server, store: store) }
        }
    }

    /// Test hook (DEBUG): -rule label|person|cap|hours|places opens that editor.
    private func openRequestedRule() {
        #if DEBUG
        if let x = UserDefaults.standard.string(forKey: "rule").flatMap(DeviceRule.init) {
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); editing = x }
        }
        #endif
    }

    private func remove() {
        busy = true
        store.change {
            defer { busy = false }
            if await live.remove([device.name]) { dismiss() }
        }
    }
}

extension Store {
    /// What to say when vpn-rekey failed. It goes through to the end whoever still listens, so with its answer lost
    /// nobody knows yet what became of the keys: this waits for the server first, so that what's read next is the result.
    func rekeyProblem(_ e: Error, _ device: String, on server: String) async -> String {
        guard answerLost(e) else { return e.localizedDescription }
        await waitForTools(server, seconds: 180)
        return String(localized: "\(e.localizedDescription) The server finishes replacing the keys by itself, within 3 minutes. The old profile of \(device) probably no longer works: look at the device then, and give it its new profile.")
    }
}

/// A link holds the device's key: it stays off the other devices' clipboards, and goes after 2 minutes.
func copySecret(_ text: String) {
    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
}

/// The device's subscription address (vpn-sub), or why it has none. Loaded by the sheet, not by its
/// section: a list's rows come and go as it scrolls.
@MainActor
final class DeviceSubscription: ObservableObject {
    @Published private(set) var state: Subscription?
    @Published private(set) var address: String?
    /// The device's own page. Its secret opens the page, not the VPN.
    @Published private(set) var page: String?
    @Published private(set) var note: String?
    @Published private(set) var loading = false

    func load(_ device: String, server: String, store: Store) async {
        await work {
            let r = try await store.run(server, "/usr/local/sbin/vpn-sub status", timeout: 30)
            guard r.code == 0, let s = Subscription.parse(r.text) else {
                self.note = r.tooOld("vpn-sub", "status") ? toolsTooOld(server) : r.reason("vpn-sub")
                return
            }
            self.state = s
            guard s.on else {
                self.note = String(localized: "Subscriptions are off on \(server). Turn them on in VPN Sync on the Mac: the + next to its services.")
                return
            }
            try await self.fetch("link", device, server, store)
        }
    }

    /// A new address; the old one stops working.
    func rotate(_ device: String, server: String, store: Store) async {
        await work { try await self.fetch("rotate", device, server, store) }
    }

    private func work(_ what: () async throws -> Void) async {
        guard !loading else { return }
        loading = true; note = nil
        defer { loading = false }
        do { try await what() } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }

    private func fetch(_ what: String, _ device: String, _ server: String, _ store: Store) async throws {
        let r = try await store.run(server, "/usr/local/sbin/vpn-sub \(what) \(shellQuoted(device))", timeout: 60)
        if r.code == 0, let a = Subscription.address(in: r.text) {
            if a != address { page = nil }          // a new address has a new page
            address = a
            // (older tools have none)
            if let p = try? await store.newTool(server, "vpn-sub", "page", shellQuoted(device), timeout: 60) { page = Subscription.page(in: p) }
        }
        else if r.code == Subscription.noLinks { address = nil; page = nil; note = Subscription.noLinksText(device, server) }
        else { note = r.reason("vpn-sub") }
    }
}

/// Turning subscriptions on is for the Mac.
struct SubscriptionSection: View {
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var type
    @ObservedObject var sub: DeviceSubscription
    let server: String
    let device: String
    @Binding var qr: String?
    @State private var confirmNew = false

    var body: some View {
        Section {
            if sub.loading { HStack { ProgressView(); Text("Getting the address…").foregroundStyle(.secondary) } }
            if let address = sub.address {
                HStack {
                    Label("Subscription address", systemImage: "link.badge.plus")
                    Spacer()
                    Button { qr = address } label: { Image(systemName: "qrcode") }.buttonStyle(.borderless)
                        .accessibilityLabel("QR code of the subscription address")
                    Button { copySecret(address); store.show(String(localized: "Subscription address copied")) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).accessibilityLabel("Copy Address")
                    ShareLink(item: address) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                        .accessibilityLabel("Share the subscription address")
                }
                Button("New Address…", systemImage: "arrow.triangle.2.circlepath") { confirmNew = true }.disabled(sub.loading)
                    .confirmationDialog("Make a new address for \(device)?", isPresented: $confirmNew, titleVisibility: .visible) {
                        Button("Make New Address", role: .destructive) { store.change { await sub.rotate(device, server: server, store: store) } }
                    } message: { Text("The old address stops working at once. Apps that use it need the new one; what they already loaded keeps working.") }
            }
            if sub.address != nil, let page = sub.page {
                let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
                row {
                    Label("Its own page shows what it used and has left.", systemImage: "person.text.rectangle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 14) {
                        Button { if let u = URL(string: page) { openURL(u) } } label: { Image(systemName: "safari") }.buttonStyle(.borderless)
                            .accessibilityLabel("Open the device's page")
                        Button { copySecret(page); store.show(String(localized: "Copied")) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless)
                            .accessibilityLabel("Copy the link to the device's page")
                        ShareLink(item: page) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                            .accessibilityLabel("Share the link to the device's page")
                    }
                }
            }
            if let p = sub.state?.certificateProblem() { Text(p).font(.footnote).foregroundStyle(.orange) }
            if let note = sub.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Subscription") } footer: {
            if sub.address != nil { Text(Subscription.about + "\n" + Subscription.secret) }
        }
    }
}

private struct QRText: Identifiable { let text: String; var id: String { text } }

/// A full-screen QR code of a profile, a link or an address, bright for scanning.
struct QRView: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let text: String
    @Environment(\.scenePhase) private var phase
    @State private var before: CGFloat?
    var body: some View {
        VStack(spacing: 20) {
            Text(text.hasPrefix("[Interface]") ? (ServerDisguise.isStronger(profile: text) ? "Scan with \(ServerDisguise.app) or later" : isAmnezia ? "Scan with the AmneziaWG app" : "Scan with the WireGuard app")
                 : isSetup ? "Scan with the device's camera"
                 : text.hasPrefix("https://") ? "Scan to add the subscription" : "Scan with Shadowrocket, Streisand or V2Box").font(.headline)
            Text(name).font(.largeTitle.weight(.bold))
            if let img = Self.image(text) {
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                    .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 24)
            }
            Text(isSetup ? "Whoever opens this first gets the device's profiles. Show it only to whoever uses the device."
                 : text.hasPrefix("https://") ? "Anyone with this code can use the VPN as this device. Don't share it."
                 : "This code holds the device's private key. Don't share it.").font(.footnote).foregroundStyle(.secondary)
            Button("Done") { dismiss() }.buttonStyle(MainButtonStyle())
        }
        .padding()
        .onAppear { bright(true) }
        .onDisappear { bright(false) }
        .onChange(of: phase) { _, p in bright(p == .active) }      // the brightness is the iPhone's, not the app's
    }

    /// AmneziaWG's files are WireGuard's with the junk-packet settings added.
    private var isAmnezia: Bool { text.range(of: #"(?m)^Jc\s*="#, options: .regularExpression) != nil }
    private var isSetup: Bool { SetupLink.address(in: text) != nil }

    private func bright(_ on: Bool) {
        if on, before == nil {
            before = UIScreen.main.brightness
            UIScreen.main.brightness = max(UIScreen.main.brightness, 0.9)
        } else if !on, let b = before {
            UIScreen.main.brightness = b
            before = nil
        }
    }

    static func image(_ s: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8); f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Limit editor

/// " --tz Area/City" for vpn-usage, so days follow this iPhone; empty when its name is odd.
var timeZoneArg: String {
    let tz = TimeZone.current.identifier
    return tz.range(of: #"^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$"#, options: .regularExpression) != nil ? " --tz \(tz)" : ""
}

/// What a limit or a last day is for: one device, or all of a person's together.
enum UsageTarget: Hashable {
    case device(String), person(String)
    @MainActor func title(_ live: ServerLive) -> String {
        switch self { case .device(let n): live.title(n); case .person(let p): p }
    }
    var arg: String { switch self { case .device(let n): shellQuoted(n); case .person(let p): shellQuoted(p) } }
    func command(_ c: String) -> String { if case .person = self { "person-" + c } else { c } }
}

/// The last day a device or a person has internet (vpn-usage expire, person-expire).
struct LastDaySheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    let target: UsageTarget
    @ObservedObject var live: ServerLive
    @State private var day = Date()
    @State private var working = false
    @State private var error: String?

    private var device: String { target.title(live) }
    private var current: String? {
        switch target {
        case .device(let n): live.usage?.expiry[n]
        case .person(let p): live.usage?.personExpiry[p]
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        DatePicker("Last day", selection: $day, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date)
                            .datePickerStyle(.graphical).labelsHidden()
                        ForEach([7, 30, 90], id: \.self) { n in
                            Button("\(n) days") { day = Calendar.current.date(byAdding: .day, value: n, to: Date()) ?? day }
                        }
                    } footer: {
                        if case .person = target {
                            Text("All of \(device)'s devices have internet through this day. After that they're paused on every VPN on \(server) until you change the day.")
                        } else {
                            Text("It has internet through this day. After that it's paused on every VPN on \(server) until you change the day. Nothing is revoked, and its profiles stay the same.")
                        }
                    }
                    if current != nil {
                        Button("No Last Day", role: .destructive) { save(nil) }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Last Day for \(device)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else { Button("Save") { save(ServerDay.string(day)) } }
                }
            }
            .disabled(working)
            .interactiveDismissDisabled(working)
            .onAppear {
                let month = Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
                day = max(current.flatMap(ServerDay.date) ?? month, Calendar.current.startOfDay(for: Date()))
            }
        }
        .presentationDetents([.large])
    }

    private func save(_ d: String?) {
        working = true; error = nil
        store.change {
            defer { working = false }
            do {
                _ = try await store.newTool(server, "vpn-usage", target.command("expire"), "\(target.arg) \(d ?? "never")\(d == nil ? "" : timeZoneArg)")
                await live.refreshUsage()
                store.show(d.map { String(localized: "\(device) has internet until \(ServerDay.label($0)).") } ?? String(localized: "\(device) has no last day now."))
                dismiss()
            } catch {
                if answerLost(error) { await live.refreshUsage() }       // it may be set all the same
                self.error = error.localizedDescription
            }
        }
    }
}

struct LimitSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    let target: UsageTarget
    @ObservedObject var live: ServerLive
    private var device: String { target.title(live) }

    typealias Unit = LimitSize.Unit
    @State private var dailyOn = false
    @State private var dailyValue = "2"
    @State private var dailyUnit = Unit.gb
    @State private var monthlyOn = false
    @State private var monthlyValue = "50"
    @State private var monthlyUnit = Unit.gb
    @State private var pauses = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        limitRow("Daily", on: $dailyOn, value: $dailyValue, unit: $dailyUnit)
                        limitRow("Monthly", on: $monthlyOn, value: $monthlyValue, unit: $monthlyUnit)
                    } footer: {
                        let days = String(localized: "Days follow this iPhone's time zone (\(TimeZone.current.identifier)).")
                        Text(verbatim: live.usage?.uncountedNote.map { sentences(days, $0) } ?? days)
                    }
                    Section {
                        Picker("Action", selection: $pauses) {
                            Text("Alert only").tag(false)
                            Text("Pause its internet").tag(true)
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } header: { Text("When it reaches the limit") } footer: {
                        Text("Alerts appear on your Mac, and where the server sends its own alerts. A paused device stays connected but gets no internet until midnight (daily) or the 1st (monthly); you can resume it early.")
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Limit for \(device)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Save") { save() }.disabled(working || (!dailyOn && !monthlyOn) || bytes(dailyOn, dailyValue, dailyUnit) == nil || bytes(monthlyOn, monthlyValue, monthlyUnit) == nil)
                    }
                }
            }
            .disabled(working)
            .interactiveDismissDisabled(working)
            .onAppear(perform: load)
        }
        .presentationDetents([.medium, .large])
    }

    private func limitRow(_ title: LocalizedStringKey, on: Binding<Bool>, value: Binding<String>, unit: Binding<Unit>) -> some View {
        HStack {
            Text(title).frame(width: 78, alignment: .leading)
            Toggle(title, isOn: on).labelsHidden()
            Spacer()
            TextField("0", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 70).disabled(!on.wrappedValue)
            Picker("", selection: unit) { ForEach(Unit.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).frame(width: 96).disabled(!on.wrappedValue)
        }
    }

    /// 0 when off, nil when the number isn't valid.
    private func bytes(_ on: Bool, _ v: String, _ u: Unit) -> Int64? {
        on ? LimitSize.bytes(v, u) : 0
    }

    private func load() {
        let current = switch target {
        case .device(let n): live.usage?.limits[n]
        case .person(let p): live.usage?.personLimits[p]
        }
        guard let l = current else { return }
        if l.daily > 0 { dailyOn = true; (dailyValue, dailyUnit) = LimitSize.split(l.daily) }
        if l.monthly > 0 { monthlyOn = true; (monthlyValue, monthlyUnit) = LimitSize.split(l.monthly) }
        pauses = l.pauses
    }

    private func save() {
        guard let d = bytes(dailyOn, dailyValue, dailyUnit), let m = bytes(monthlyOn, monthlyValue, monthlyUnit) else { return }
        working = true; error = nil
        store.change {
            defer { working = false }
            do {
                _ = try await store.newTool(server, "vpn-usage", target.command("limit"), "\(target.arg) --daily \(d) --monthly \(m) --action \(pauses ? "pause" : "alert")\(timeZoneArg)")
                await live.refreshUsage()
                store.show(String(localized: "Saved the limit for \(device)."))
                dismiss()
            } catch {
                if answerLost(error) { await live.refreshUsage() }       // it may be set all the same
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Add devices

/// One name, several (commas, spaces or new lines), or a generated series (phone1…phone5).
struct AddDeviceSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var live: ServerLive
    @State private var text = ""
    @State private var prefix = "device"
    @State private var start = 1
    @State private var count = 5
    @State private var working = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var names: [String] { parseNames(text) }

    private var problems: [String] {
        // names that differ only in case are one (as for vpn-sync and the Desktop folders)
        let existing = Set(live.allDevices.map { $0.name.lowercased() })
        var seen = Set<String>(), out: [String] = []
        for n in names {
            if seen.contains(n.lowercased()) { out.append(String(localized: "\(n) is listed twice.")) }
            seen.insert(n.lowercased())
            if n.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}$"#, options: .regularExpression) == nil { out.append(String(localized: "\(n): use 1–15 letters, numbers, - or _, not starting with -.")) }
            else if existing.contains(n.lowercased()) { out.append(String(localized: "\(n) already exists.")) }
        }
        if names.count > 50 { out.append(String(localized: "At most 50 devices at a time.")) }
        return out
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        TextField("Names, e.g. phone2, tv, laptop", text: $text, axis: .vertical)
                            .lineLimit(1...6)
                            // names are ASCII only; a Chinese (Pinyin) keyboard would hold letters for conversion
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($focused)
                    } footer: {
                        if let p = problems.first { Text(p).foregroundStyle(.red) }
                        else { Text("One or more names, separated by commas, spaces or new lines. Each device gets a profile for every VPN on \(server): \(ListFormatter.localizedString(byJoining: (live.vpns.isEmpty ? [("", "OpenVPN"), ("", "WireGuard")] : live.vpns).map(\.label))).") }
                    }
                    Section {
                        TextField("Prefix", text: $prefix).keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Stepper("From \(start)", value: $start, in: 0...999)
                        Stepper(count == 1 ? String(localized: "1 device") : String(localized: "\(count) devices"), value: $count, in: 1...50)
                        Button("Fill In \(prefix)\(start)…\(prefix)\(start + count - 1)") {
                            text = (start..<(start + count)).map { "\(prefix)\($0)" }.joined(separator: ", ")
                        }
                        .disabled(prefix.isEmpty)
                    } header: { Text("Or generate names") }
                    if working {
                        HStack { ProgressView(); Text(names.count == 1 ? String(localized: "Creating 1 device… about 10 seconds each.") : String(localized: "Creating \(names.count) devices… about 10 seconds each.")) }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle(names.count > 1 ? String(localized: "Add \(names.count) Devices") : String(localized: "Add Device"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) { Button("Add") { add() }.disabled(working || names.isEmpty || !problems.isEmpty) }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(working)
        .onAppear { focused = true }
    }

    private func add() {
        let list = names
        working = true; error = nil
        store.change {
            defer { working = false }
            do {
                _ = try await store.tool(server, "/usr/local/sbin/vpn-add-client \(list.map(shellQuoted).joined(separator: " "))", timeout: 120 + 60 * list.count)
                await live.refreshDevices()
                created(list)
            } catch {
                // (cut off, the server still finishes the device it's at, and makes no more)
                if answerLost(error) { await store.waitForTools(server, seconds: 60) }
                let read = await live.refreshDevices()        // some may have been created before the failure
                let there = Set(live.devices.map(\.name)), left = list.filter { !there.contains($0) }
                if answerLost(error), read, left.isEmpty { created(list); return }
                self.error = error.localizedDescription
                focused = false            // the keyboard would cover it
                if answerLost(error), read, left.count < list.count {
                    let made = list.filter(there.contains).joined(separator: listSep)
                    self.error = String(localized: "\(error.localizedDescription) Created: \(made). Not created: \(left.joined(separator: listSep)). Tap Add to create the rest.")
                    text = left.joined(separator: ", ")
                }
            }
        }
    }

    private func created(_ list: [String]) {
        store.show(list.count == 1 ? String(localized: "Created \(list[0]). Sync on the Mac to copy its profiles to the Desktop.")
                                   : String(localized: "Created \(list.count) devices. Sync on the Mac to copy their profiles to the Desktop."))
        dismiss()
    }
}
