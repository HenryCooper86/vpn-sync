// One server: services (start/stop/restart, reboot), then Devices, Traffic or Activity.
import SwiftUI
import Charts

struct ServerView: View {
    @EnvironmentObject var store: Store
    let name: String
    @ObservedObject var live: ServerLive

    enum Tab: String, CaseIterable {
        case devices = "Devices", traffic = "Traffic", activity = "Activity"   // raw values are the -tab launch argument
        var title: String {
            switch self {
            case .devices: return String(localized: "Devices", comment: "Tab name")
            case .traffic: return String(localized: "Traffic", comment: "Tab name")
            case .activity: return String(localized: "Activity", comment: "Tab name")
            }
        }
    }
    @State private var tab: Tab = .devices
    @State private var selected: DeviceInfo?
    @State private var adding = false
    @State private var guestPass = false
    @State private var confirm: ServiceAction?
    @State private var busy: String?
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var removing: [String]?
    @State private var powerHelp = false
    @State private var reporting = false
    @State private var confirmUpdate = false
    @State private var people = false
    @State private var networks = false
    @State private var notice = false
    @State private var sites = false
    @State private var careSheet: CareSheet?
    @State private var service: AddonInfo?
    @StateObject private var extras = ServerExtras()
    @StateObject private var care = ServerCare()
    @StateObject private var reach = HomeCare()
    @StateObject private var disguise = DisguiseCare()
    /// (the made-up servers always show it)
    private var amnezia: Bool { store.demo || live.addons.contains { $0.id == "amneziawg" } }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                stoppedBanner
                servicesRow
                NetworkAdviceCard(extras: extras) { networks = true }
                UpkeepCard(server: name, live: live, extras: extras, busy: $busy) { confirm = ServiceAction(server: name, vpn: "reboot", action: "reboot") }
                ServerCareCard(server: name, care: care, reach: reach, disguise: disguise, amnezia: amnezia, busy: busy != nil) { careSheet = $0 }
                checkCard
                portsCard
                allowanceCard
                healthCard
                speedCard
                Picker("Section", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { t in
                        Text(t == .activity && activityCount > 0 ? String(localized: "Activity (\(activityCount))") : t.title).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .id("sections")
                switch tab {
                case .devices:
                    DevicesList(live: live, selected: $selected, selecting: selecting, selection: $selection,
                                onPause: { n, p in store.change { await live.setPaused(n, p) } }, onRemove: { removing = $0 })
                case .traffic: TrafficSection(live: live)
                case .activity: ActivitySection(live: live)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
            .frame(maxWidth: 820)               // a wide window (iPad) doesn't stretch the cards
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        #if DEBUG
        .task {   // test hook: with -tab, the sections start at the top of the screen (for screenshots)
            guard UserDefaults.standard.string(forKey: "tab") != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            withAnimation { proxy.scrollTo("sections", anchor: .top) }
        }
        #endif
        }
        .background(Backdrop())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if selecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { selecting = false; selection = [] }
                }
            } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add Devices")
            }
            ToolbarItem(placement: .topBarTrailing) {
                // its own view, redrawn only when what it shows changes: rebuilt with every live update,
                // an open menu was put up again each time
                ServerActionsMenu(canPower: store.canPower(name), power: store.instances[name]?.state, checking: live.checking, pages: extras.pages) { menuAction($0) }
                    .equatable()
            }
            }
        }
        .safeAreaInset(edge: .bottom) {
            // in the safe area, not over it: the last cards can be scrolled up clear of it
            if let busy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.subheadline).lineLimit(2)
                }
                .banner()
                .padding(.horizontal, 16).padding(.bottom, 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if selecting {
                HStack {
                    Button(selection.count == live.allDevices.count ? String(localized: "Select None") : String(localized: "Select All")) {
                        selection = selection.count == live.allDevices.count ? [] : Set(live.allDevices.map(\.name))
                    }
                    Spacer()
                    Button(role: .destructive) { removing = live.allDevices.map(\.name).filter { selection.contains($0) } } label: {
                        Label("Remove \(selection.count)…", systemImage: "trash")
                    }
                    .buttonStyle(MainButtonStyle(danger: true))
                    .disabled(selection.isEmpty)
                }
                .card(22, padding: 12).padding(.horizontal, 16).padding(.bottom, 4)
            }
        }
        .confirmationDialog(removeTitle, isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            if let r = removing {
                Button(r.count == 1 ? String(localized: "Remove \(r[0])") : String(localized: "Remove \(r.count) Devices"), role: .destructive) { remove(r) }
            }
        } message: {
            Text("Their OpenVPN certificates are revoked, WireGuard peers removed. Their profiles stop working. This can't be undone.")
            #if VPNSYNC_TUNNEL
                .adding(store.demo ? nil : ThisDevice.shared.blockStays(store.linkServers, server: name, devices: removing ?? []))
            #endif
        }
        .refreshable { live.restart() }
        // the import sheet is next: it can't be shown while one of these is
        .onChange(of: store.pendingImport) { _, d in
            guard d != nil else { return }
            selected = nil; adding = false; guestPass = false; reporting = false; people = false; networks = false; notice = false; sites = false; careSheet = nil; service = nil; removing = nil; confirm = nil; powerHelp = false; confirmUpdate = false
        }
        .screenSheet(item: $selected) { d in DeviceSheet(server: name, device: d, live: live) }
        .sheet(isPresented: $adding) { AddDeviceSheet(server: name, live: live) }
        .sheet(isPresented: $guestPass) { GuestPassSheet(server: name, live: live) }
        .sheet(isPresented: $reporting) { ServerReportSheet(server: name, live: live) }
        .screenSheet(isPresented: $people) { PeopleSheet(server: name, live: live) }
        .screenSheet(isPresented: $networks) { NetworksSheet(server: name, extras: extras) }
        .screenSheet(isPresented: $notice) { NoticeSheet(server: name) }
        .screenSheet(isPresented: $sites) { CoverSiteSheet(server: name, live: live) }
        .screenSheet(item: $service) { s in ServiceSheet(server: name, service: s) }
        .screenSheet(item: $careSheet) { s in
            switch s {
            case .privacy: PrivacySheet(server: name, care: care)
            case .audit: SecurityAuditSheet(server: name, care: care)
            case .alerts: AlertsSheet(server: name, care: care)
            case .ddns: DynamicDNSSheet(server: name, care: care, live: live)
            case .backup: BackupSheet(server: name, care: care)
            case .disguise: DisguiseSheet(server: name, care: disguise, live: live)
            case .home: HomeSheet(server: name, care: reach, live: live, alerts: care.alerts?.isOn == true)
            case .guardKeep: GuardSheet(server: name, live: live)
            }
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            if let a = confirm {
                Button(confirmButtonTitle(a), role: .destructive) { run(a) }
            }
        } message: {
            Text(confirmMessage)
        }
        .animation(.snappy, value: busy)
        .alert(store.provider(of: name).map { $0 == .lightsail } ?? true
               ? String(localized: "Stopping and starting needs the Lightsail key")
               : (store.provider(of: name)?.isKeyed == true
                  ? String(localized: "Stopping and starting needs the \(store.providerLabel(name)) key")
                  : String(localized: "Stopping and starting needs the \(store.providerLabel(name)) token")), isPresented: $powerHelp) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(powerHelpText)
        }
        .onAppear { openRequestedTab() }
        // like the Mac at launch: check once when the server is first opened
        .task { if live.lastCheck == nil && !live.checking && live.checkError == nil { runCheck() } }
        // a first check that failed (just after waking, say): again once the connection is back
        .onChange(of: live.link) { _, link in
            if link == .live && live.lastCheck == nil && !live.checking && live.checkError != nil { runCheck() }
        }
        .confirmationDialog("Update \(name)'s profiles?", isPresented: $confirmUpdate, titleVisibility: .visible) {
            Button("Update Profiles") { updateProfiles() }
        } message: {
            Text(updateMessage)
        }
        .task { await store.refreshInstance(name) }
        // once it answers, again on another network, and when its stream says something else
        .task(id: "\(live.link == .live)/\(live.recheck)/\(live.upkeep?.summary ?? "")") { if live.link == .live { await extras.load(name, store); await care.load(name, store); await reach.load(name, store) } }
        .task(id: live.link == .live && amnezia) { if live.link == .live && amnezia { await disguise.load(name, store) } }
    }

    private func menuAction(_ a: ServerActionsMenu.Action) {
        switch a {
        case .add: adding = true
        case .guestPass: guestPass = true
        case .select: tab = .devices; selecting = true
        case .refresh: live.restart()
        case .check: runCheck()
        case .report: reporting = true
        case .people: people = true
        case .networks: networks = true
        case .notice: notice = true
        case .restartAll: confirm = ServiceAction(server: name, vpn: "all", action: "restart")
        case .reboot: confirm = ServiceAction(server: name, vpn: "reboot", action: "reboot")
        case .stop: confirm = ServiceAction(server: name, vpn: "instance", action: "stop")
        case .start: run(ServiceAction(server: name, vpn: "instance", action: "start"))
        case .powerHelp: powerHelp = true
        }
    }

    private var activityCount: Int { live.events.count + live.usageEvents.count }

    private var header: some View {
        let s = store.server(name)
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(s?.address ?? "").font(.system(.body, design: .monospaced))
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text("\(live.onlineNames.count)").font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("online", comment: "Under a number of devices that are connected right now").font(.caption).foregroundStyle(.secondary)
            }
        }
        .card()
    }

    private var statusText: String {
        switch live.link {
        case .off: return String(localized: "Not connected")
        case .connecting: return String(localized: "Connecting…")
        case .live: return live.lastSnapshot.map { String(localized: "Updated \($0.formatted(date: .omitted, time: .standard))") } ?? String(localized: "Live")
        case .retrying(let why): return String(localized: "\(why) Retrying…")
        }
    }

    private var servicesRow: some View {
        ScrollView(.horizontal) {
        HStack(spacing: 8) {
            Group {
                ForEach(live.vpns, id: \.key) { key, label in
                    if let s = live.services[key] {
                        ServicePillMenu(label: label, state: s.state) { action in
                            if action == "start" { run(ServiceAction(server: name, vpn: key, action: action)) }
                            else { confirm = ServiceAction(server: name, vpn: key, action: action) }
                        }
                        .equatable()
                    }
                }
            }
        }
        .padding(.vertical, 2)
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()          // the buttons' shadows reach past the row
    }

    /// The result of Check Profiles: up to date, or what changed since the last check.
    @ViewBuilder private var checkCard: some View {
        if live.checking && live.lastCheck == nil {
            HStack(spacing: 10) { ProgressView(); Text("Checking profiles…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, alignment: .leading).card(18, padding: 14)
        } else if let e = live.checkError {
            VStack(alignment: .leading, spacing: 4) {
                Label("Couldn't check the profiles", systemImage: "exclamationmark.triangle").font(.subheadline.weight(.semibold))
                Text(e).font(.footnote).foregroundStyle(.secondary)
                Button("Check again", systemImage: "arrow.clockwise") { runCheck() }.font(.footnote).disabled(live.checking)
            }
            .frame(maxWidth: .infinity, alignment: .leading).card(18, padding: 14)
        } else if let c = live.lastCheck {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(c.changed ? (c.staleFiles > 0 ? String(localized: "Profiles need updating") : String(localized: "Changed since your last check")) : String(localized: "Profiles up to date"),
                          systemImage: c.changed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.changed ? .orange : Palette.online)
                    Spacer()
                    if live.checking { ProgressView().controlSize(.small) }
                    else {
                        Button { runCheck() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).accessibilityLabel("Check again")
                    }
                }
                if c.staleFiles > 0 {
                    Text(staleText(c))
                        .font(.footnote)
                    Button("Update Profiles…", systemImage: "arrow.triangle.2.circlepath") { confirmUpdate = true }
                        .buttonStyle(MainButtonStyle()).controlSize(.small)
                }
                if !c.added.isEmpty { line(String(localized: "Added"), c.added.joined(separator: listSep)) }
                if !c.removed.isEmpty { line(String(localized: "Removed"), c.removed.joined(separator: listSep)) }
                if !c.updated.isEmpty {
                    line(String(localized: "New profiles"), c.updated.map { "\($0.name) (\($0.vpns.joined(separator: listSep)))" }.joined(separator: listSep))
                    Text("Those devices need their new profile: open the device and share it, or scan its QR code.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !c.changed {
                    Text(unchangedText(c))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let v6 = c.ipv6 {
                    Text(ipv6Text(c, v6)).font(.footnote).foregroundStyle(.secondary)
                }
                Text("Checked \(c.time.formatted(date: .omitted, time: .shortened))").font(.caption2).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(18, padding: 14)
        }
    }

    private func line(_ title: String, _ value: String) -> some View {
        (Text("\(title): ").fontWeight(.semibold) + Text(value)).font(.footnote)
    }

    private func runCheck() {
        Task {
            do { try await live.check() }
            catch {
                let msg = error.localizedDescription
                live.checkError = msg.contains("--hashes") || msg.contains("usage: vpn-export-profiles")
                    ? String(localized: "\(name)'s server tools are older than this app. On the Mac, open Set Up… for \(name) to update them.")
                    : msg
            }
        }
    }

    private func updateProfiles() {
        busy = String(localized: "Updating profiles…")
        store.change {
            defer { busy = nil }
            do {
                try await live.updateProfiles()
                store.show(String(localized: "Profiles updated."))
            } catch { store.show(error.localizedDescription) }
        }
    }

    /// What the server listens on: the ports its cloud firewall has to allow.
    @ViewBuilder private var portsCard: some View {
        let vpns = (["openvpn", "wireguard", "reality"] + live.addons.map(\.id) + ["home", "relay", "ssh", "ssh2"]).filter { live.ports.text($0) != nil }
        if !vpns.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Ports", systemImage: "network").font(.subheadline.weight(.semibold))
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 6) {
                    ForEach(vpns, id: \.self) { v in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(portLabel(v)).font(.caption).foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Text(live.ports.text(v) ?? "").font(.subheadline.weight(.medium)).monospacedDigit()
                                reachDot(v)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                reachLine
                SecondPortRow(server: name, extras: extras, busy: $busy)
                if live.ports.text("reality") != nil { CoverSiteRow(busy: busy != nil) { sites = true } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(18, padding: 14)
            .contextMenu {
                Button("Copy Ports", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = vpns.map { "\(portLabel($0)): \(live.ports.text($0) ?? "")" }.joined(separator: "\n")
                }
            }
        }
    }

    /// CPU, memory and disk, from the live stream; add-on services listed underneath.
    @ViewBuilder private var healthCard: some View {
        if let h = live.health {
            let pts = live.healthHistory
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Server health", systemImage: "cpu").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("load \(String(format: "%.2f", h.load))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                HStack(spacing: 12) {
                    healthMeter("CPU", Double(h.cpu) / 100, "\(h.cpu)%", series: pts.map { ($0.time, Double($0.cpu) / 100) })
                    healthMeter("Memory", h.memFraction, "\(Int(h.memFraction * 100))%", series: pts.map { ($0.time, $0.memFraction) })
                    healthMeter("Disk", h.diskFraction, "\(Int(h.diskFraction * 100))%", series: [])
                }
                if !h.warnings.isEmpty {
                    Text(String(localized: "Running low: \(ListFormatter.localizedString(byJoining: h.warnings)).")).font(.footnote).foregroundStyle(.orange)
                }
                let svc = live.addons.filter { !$0.isVPN }
                if !svc.isEmpty {
                    Text(svc.map { a in "\(a.name) \(live.services[a.id]?.state == "active" ? "✓" : "·")" }.joined(separator: "   "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                // those with an address to open, and Pocket ID's sign-in link
                ForEach(svc.filter { ServiceInfo.shown.contains($0.id) }) { a in
                    Divider()
                    HStack {
                        Text(verbatim: a.name).font(.subheadline)
                        Spacer()
                        Button("Show…") { service = a }.font(.subheadline.weight(.semibold))
                            .accessibilityLabel(String(localized: "Show \(a.name)"))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(18, padding: 14)
        }
    }

    private func healthMeter(_ title: LocalizedStringKey, _ f: Double, _ value: String, series: [(Date, Double)]) -> some View {
        let tint: Color = f >= 0.9 ? .red : f >= 0.75 ? .orange : Palette.download
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(value).font(.caption.weight(.medium)).monospacedDigit()
            }
            Gauge(value: min(max(f, 0), 1)) { EmptyView() }.gaugeStyle(.accessoryLinearCapacity)
                .tint(tint)
            if series.count >= 2 {
                Chart {
                    ForEach(Array(series.enumerated()), id: \.offset) { _, p in
                        AreaMark(x: .value("Time", p.0), y: .value("Used", min(max(p.1, 0), 1)))
                            .foregroundStyle(tint.opacity(0.18))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.0), y: .value("Used", min(max(p.1, 0), 1)))
                            .foregroundStyle(tint)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: 0...1)
                .frame(height: 20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Latency, download and upload between this iPhone and the server (over SSH).
    @ViewBuilder private var speedCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Speed test", systemImage: "speedometer").font(.subheadline.weight(.semibold))
                Spacer()
                if live.speedRunning { ProgressView().controlSize(.small) }
                Button(live.speed == nil ? "Run" : "Again") { Task { await live.runSpeed() } }
                    .font(.subheadline.weight(.semibold)).disabled(live.speedRunning)
            }
            if let sp = live.speed {
                HStack(spacing: 0) {
                    speedFigure("Latency", "\(sp.rtt) ms")
                    speedFigure("Download", String(format: "%.0f Mbit/s", sp.down * 8 / 1_000_000))
                    speedFigure("Upload", String(format: "%.0f Mbit/s", sp.up * 8 / 1_000_000))
                }
            }
            Text(live.speedError ?? (live.speed == nil
                 ? String(localized: "From this iPhone to \(name) over its current connection (through the VPN if one is on). Uses about 10 MB down and 5 MB up.")
                 : String(localized: "Over one SSH connection, so a VPN app can do somewhat better.")))
                .font(.caption).foregroundStyle(live.speedError == nil ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(18, padding: 14)
    }

    private func speedFigure(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The plan's data allowance this month (with the Lightsail key or the provider's token). DigitalOcean's API has
    /// none for one droplet, so there is no card for it.
    @ViewBuilder private var allowanceCard: some View {
        if store.provider(of: name)?.hasAllowance ?? true { allowanceBox }
    }

    private var allowanceBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(store.provider(of: name).map { $0 == .lightsail } ?? true
                      ? String(localized: "Lightsail data this month")
                      : String(localized: "\(store.providerLabel(name)) data this month"), systemImage: "chart.bar.xaxis").font(.subheadline.weight(.semibold))
                Spacer()
                if let a = store.allowances[name] {
                    Text("\(formatBytes(a.used)) of \(a.allowanceText)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let a = store.allowances[name] {
                let m = a.barMetrics
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(Color.primary.opacity(0.14)).frame(width: g.size.width * m.projectedFraction)
                        Capsule().fill(a.level == .over ? Color.red : a.level == .heading ? Color.orange : Palette.download)
                            .frame(width: g.size.width * m.usedFraction)
                    }
                }
                .frame(height: 8)
                Text(a.summary).font(.footnote).foregroundStyle(a.level == .fine ? Color.secondary : (a.level == .over ? .red : .orange))
                    .fixedSize(horizontal: false, vertical: true)
                if a.outOnly {
                    Text("Only data out counts against the \(store.providerLabel(name)) allowance; data in is free.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                GuardRow(server: name) { careSheet = .guardKeep }
            } else if !store.canPower(name) && !store.demo {
                // without the key or token (or the server's provider details) say how to get it
                Text(powerHelpText).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let e = store.allowanceErrors[name] {
                HStack(alignment: .top) {
                    Text(e).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Try Again") { Task { await store.refreshAllowance(name) } }.font(.footnote.weight(.semibold))
                }
            } else {
                Text("Reading from \(store.providerLabel(name))…").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(18, padding: 14)
        .accessibilityElement(children: .contain)
        .task(id: "\(name)/\(store.canPower(name))") { await store.refreshAllowance(name) }
    }

    /// Green: every port of this VPN answered from here. Orange: one didn't. Grey: not running, or
    /// one couldn't be checked.
    @ViewBuilder private func reachDot(_ vpn: String) -> some View {
        let probes = live.reach?.probes.filter { $0.vpn == vpn } ?? []
        if !probes.isEmpty {
            let ok = probes.allSatisfy { $0.result.ok }
            let off = vpn != "ssh" && live.notRunning(vpn)
            let silent = probes.contains { $0.result == .noAnswer || $0.result == .refused }
            Circle().fill(ok ? Color.green : off || !silent ? Color.gray : Color.orange).frame(width: 7, height: 7)
                .accessibilityLabel(ok ? String(localized: "answers from this network") : off ? String(localized: "not running")
                                    : silent ? String(localized: "no answer from this network") : String(localized: "Not checked"))
        }
    }

    /// "Checked from Wi-Fi: WireGuard doesn't answer…"
    @ViewBuilder private var reachLine: some View {
        HStack(alignment: .top, spacing: 8) {
            if live.reaching { ProgressView().controlSize(.mini) }
            Text(reachText).font(.caption).foregroundStyle(reachBlocked.isEmpty ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(live.reach == nil ? "Check" : "Again") { Task { await live.checkReach() } }
                .font(.caption.weight(.semibold)).disabled(live.reaching)
        }
        .padding(.top, 4)
        // each time the server is opened, and again on another network
        .task(id: "\(live.recheck)/\(live.ports.isEmpty)") { if !live.ports.isEmpty { await live.checkReach() } }
    }

    private var reachBlocked: [PortProbe] { (live.reach?.silent ?? []).filter { !live.notRunning($0.vpn) } }

    private var reachText: String {
        guard let r = live.reach else {
            return live.reaching ? String(localized: "Checking each VPN from this network…") : String(localized: "Check whether each VPN gets through from this network.")
        }
        let blocked = reachBlocked
        // ports with no check (or no key for it): nothing is known about them
        let unchecked = r.probes.filter { p in
            if case .failed = p.result { return p.vpn != "ssh" && !live.notRunning(p.vpn) }
            return false
        }
        if blocked.isEmpty, !unchecked.isEmpty {
            let list = ListFormatter.localizedString(byJoining: unchecked.map { "\(portLabel($0.vpn)) \($0.proto.uppercased()) \($0.port)" })
            if r.probes.contains(where: { $0.vpn != "ssh" && $0.result.ok }) {
                return String(localized: "Every VPN that could be checked answers from \(r.network). Not checked: \(list).")
            }
            if r.anyAnswered || r.probes.allSatisfy({ if case .failed = $0.result { return true }; return false }) {
                return String(localized: "Not checked from \(r.network): \(list).")
            }
        }
        if blocked.isEmpty {
            return r.anyAnswered ? String(localized: "Every running VPN answers from \(r.network).")
                                 : String(localized: "Nothing on \(name) answers from \(r.network). The server may be down, or its address blocked here.")
        }
        let names = ListFormatter.localizedString(byJoining: blocked.map { "\(portLabel($0.vpn)) \($0.proto.uppercased()) \($0.port)" })
        // a VPN that has another port blocked is named with the port that works
        let partly = Set(blocked.map(\.vpn))
        let working = r.probes.filter { $0.vpn != "ssh" && $0.result.ok }.map {
            partly.contains($0.vpn) ? "\(portLabel($0.vpn)) \($0.proto.uppercased()) \($0.port)" : portLabel($0.vpn)
        }
        let ok = Array(Set(working)).sorted()
        let head = String(localized: "\(names) doesn't answer from \(r.network); this network may be blocking it.")
        if ok.isEmpty { return head }
        let list = ListFormatter.localizedString(byJoining: ok)
        return head + " " + (ok.count == 1 ? String(localized: "\(list) gets through.") : String(localized: "\(list) get through."))
    }

    private var powerHelpText: String {
        let s = store.server(name)
        if store.demo { return String(localized: "Not available with the made-up demo servers.") }
        let p = store.provider(of: name)
        if let p, p != .lightsail {
            let steps = p.isKeyed
                ? String(localized: "On the Mac, open VPN Sync → Settings → Other Devices, tick Include the \(p.label) key, click Export to Other Devices…, AirDrop the file to this iPhone and open it with VPN Sync.")
                : String(localized: "On the Mac, open VPN Sync → Settings → Other Devices, tick Include the \(p.label) token, click Export to Other Devices…, AirDrop the file to this iPhone and open it with VPN Sync.")
            return p.isKeyed
                ? String(localized: "This iPhone doesn't have the \(p.label) key yet. \(steps)")
                : String(localized: "This iPhone doesn't have the \(p.label) token yet. \(steps)")
        }
        let steps = String(localized: "On the Mac, open VPN Sync → Settings → Other Devices, tick Include the Lightsail key, click Export to Other Devices…, AirDrop the file to this iPhone and open it with VPN Sync.")
        if s?.region == nil && store.awsKey == nil {
            return String(localized: "This iPhone doesn't know \(name)'s Lightsail details or have the Lightsail key yet. \(steps)")
        }
        if s?.region == nil {
            return String(localized: "This iPhone doesn't know \(name)'s Lightsail details yet (it was imported before they were included). \(steps)")
        }
        return String(localized: "This iPhone doesn't have the Lightsail key yet. \(steps)")
    }

    private func confirmButtonTitle(_ a: ServiceAction) -> String {
        if a.vpn == "instance" { return String(localized: "Stop Server") }
        switch a.action {
        case "reboot": return String(localized: "Reboot")
        case "stop": return String(localized: "Stop")
        default: return String(localized: "Restart")
        }
    }

    private var confirmMessage: String {
        if confirm?.vpn == "instance" {
            let p = store.provider(of: name) ?? .lightsail
            let label = p.label
            // (with dynamic DNS, devices whose profiles have the name follow a new address)
            let down = p == .lightsail
                ? String(localized: "The Lightsail instance shuts down: every device is disconnected until you start it again.")
                : String(localized: "The \(label) server shuts down: every device is disconnected until you start it again.")
            if p.keepsAddress { return down }
            return store.instances[name]?.staticIP == true || live.lastCheck?.host != nil
                ? down
                : String(localized: "The Lightsail instance shuts down: every device is disconnected until you start it again. Without a static IP it gets a new address when it starts; phones and TVs then need their WireGuard profiles again.")
        }
        return confirm?.action == "reboot" ? String(localized: "Every device is disconnected for about a minute.")
            : confirm?.action == "stop" ? String(localized: "Devices on it are disconnected and can't connect until you start it again.")
            : String(localized: "Devices on it reconnect on their own.")
    }

    private var updateMessage: String {
        let ip = live.lastCheck?.host ?? live.lastCheck?.ip ?? String(localized: "its current IP")
        return String(localized: "The server rewrites its profiles for \(ip). Every device then needs its new profile: open it here and share it, or scan its QR code.")
    }

    private func staleText(_ c: ServerLive.CheckResult) -> String {
        if let host = c.host {          // dynamic DNS: what they should have is the name
            return c.staleFiles == 1 ? String(localized: "1 profile file on the server doesn't have \(host) yet.")
                : String(localized: "\(c.staleFiles) profile files on the server don't have \(host) yet.")
        }
        let ip = c.ip ?? String(localized: "on a new IP")
        return c.staleFiles == 1
            ? String(localized: "1 profile file on the server still uses an old address; the server is now \(ip).")
            : String(localized: "\(c.staleFiles) profile files on the server still use an old address; the server is now \(ip).")
    }

    private func ipv6Text(_ c: ServerLive.CheckResult, _ v6: String) -> String {
        if let host = c.host { return String(localized: "Also reachable over IPv6 at \(v6): \(host) leads to both addresses.") }
        return String(localized: "Also reachable over IPv6 at \(v6): OpenVPN profiles have it as a second address; WireGuard and the links stay on IPv4.")
    }

    private func unchangedText(_ c: ServerLive.CheckResult) -> String {
        if let host = c.host {          // dynamic DNS
            let now = c.ip ?? String(localized: "the server's address")
            return c.firstCheck
                ? String(localized: "Every profile uses \(host), the server's name instead of its IP (now \(now)). From the next check on, devices added, removed or given new profiles are listed here.")
                : String(localized: "Every profile uses \(host), the server's name instead of its IP (now \(now)); no device was added, removed or given a new profile since your last check.")
        }
        let ip = c.ip ?? String(localized: "the server's address")
        return c.firstCheck
            ? String(localized: "Every profile uses \(ip). From the next check on, devices added, removed or given new profiles are listed here.")
            : String(localized: "Every profile uses \(ip); no device was added, removed or given a new profile since your last check.")
    }

    private var removeTitle: String {
        guard let r = removing else { return "" }
        let list = r.prefix(6).joined(separator: listSep) + (r.count > 6 ? "…" : "")
        return r.count == 1 ? String(localized: "Remove \(r[0])?") : String(localized: "Remove \(r.count) devices: \(list)?")
    }

    private func remove(_ names: [String]) {
        removing = nil
        busy = names.count == 1 ? String(localized: "Removing \(names[0])…") : String(localized: "Removing \(names.count) devices…")
        store.change {
            defer { busy = nil }
            if await live.remove(names) { selecting = false; selection = [] }
        }
    }

    private var confirmTitle: String {
        guard let a = confirm else { return "" }
        if a.action == "reboot" { return String(localized: "Reboot \(name)?") }
        if a.vpn == "instance" { return String(localized: "Stop the server \(name)?") }
        switch a.action {
        case "stop": return String(localized: "Stop \(a.vpnLabel) on \(name)?")
        default: return String(localized: "Restart \(a.vpnLabel) on \(name)?")
        }
    }

    /// "Tokyo is stopped" with a Start button, when its provider says so.
    @ViewBuilder private var stoppedBanner: some View {
        if let st = store.instances[name], !st.isRunning {
            HStack(spacing: 12) {
                Image(systemName: st.state == "pending" ? "arrow.clockwise.circle" : "power.circle").font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "\(name) is \(st.label)")).font(.subheadline.weight(.semibold))
                    Text(st.state == "pending" ? String(localized: "It's booting; this reconnects when it's ready.") : String(localized: "No device can connect while it's stopped."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if st.state == "stopped", store.canPower(name) {
                    Button("Start") { run(ServiceAction(server: name, vpn: "instance", action: "start")) }
                        .buttonStyle(MainButtonStyle()).disabled(busy != nil)
                } else if st.state != "stopped" {
                    ProgressView()
                }
            }
            .card()
        }
    }

    private func run(_ a: ServiceAction) {
        if a.vpn == "instance" {
            confirm = nil
            busy = a.action == "start" ? String(localized: "Starting \(name)… this takes a minute or two.") : String(localized: "Stopping \(name)…")
            Task {
                defer { busy = nil }
                do {
                    let notes = try await store.power(name, start: a.action == "start")
                    store.show(([a.action == "start" ? String(localized: "\(name) is running again.") : String(localized: "\(name) is stopping.")] + notes).joined(separator: " "))
                } catch { store.show(error.localizedDescription) }
            }
            return
        }
        confirm = nil
        switch a.action {
        case "reboot": busy = String(localized: "Rebooting…")
        case "start": busy = String(localized: "Starting \(a.vpnLabel)…")
        case "stop": busy = String(localized: "Stopping \(a.vpnLabel)…")
        default: busy = String(localized: "Restarting \(a.vpnLabel)…")
        }
        store.change {
            defer { busy = nil }
            do {
                if a.action == "reboot" {
                    _ = try await store.tool(name, "/usr/local/sbin/vpn-service reboot", timeout: 30)
                    store.show(String(localized: "\(name) is rebooting. It's usually back within a minute."))
                } else {
                    _ = try await store.tool(name, "/usr/local/sbin/vpn-service \(shellQuoted(a.vpn)) \(a.action)", timeout: 90)
                    store.show(a.action == "stop" ? String(localized: "\(a.vpnLabel): stopped.") : a.action == "start" ? String(localized: "\(a.vpnLabel): started.") : String(localized: "\(a.vpnLabel): restarted."))
                }
            } catch { store.show(error.localizedDescription) }
        }
    }

    /// Test hook (DEBUG): -tab traffic|activity, -device NAME, -report YES.
    private func openRequestedTab() {
        #if DEBUG
        if let x = UserDefaults.standard.string(forKey: "open") {        // -open people|networks|message|sites|audit|alerts|ddns|backup|home|disguise|guardKeep
            Task { try? await Task.sleep(nanoseconds: 2_500_000_000); people = x == "people"; networks = x == "networks"; notice = x == "message"; sites = x == "sites"; careSheet = CareSheet(rawValue: x) }
        }
        if UserDefaults.standard.bool(forKey: "report") { Task { try? await Task.sleep(nanoseconds: 2_500_000_000); reporting = true } }
        if let t = UserDefaults.standard.string(forKey: "tab"), let v = Tab(rawValue: t.capitalized) { tab = v }
        if let d = UserDefaults.standard.string(forKey: "device"), selected == nil {
            Task { try? await Task.sleep(nanoseconds: 2_500_000_000); selected = live.allDevices.first { $0.name == d } }
        }
        #endif
    }
}

extension View {
    /// Test hook (DEBUG): with -fullScreenSheets YES these sheets cover the whole screen, for
    /// screenshots: a sheet's rounded bottom corners show the screen behind it.
    @ViewBuilder func screenSheet<C: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> C) -> some View {
        if fullScreenSheets { fullScreenCover(isPresented: isPresented, content: content) } else { sheet(isPresented: isPresented, content: content) }
    }

    @ViewBuilder func screenSheet<Item: Identifiable, C: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> C) -> some View {
        if fullScreenSheets { fullScreenCover(item: item, content: content) } else { sheet(item: item, content: content) }
    }
}

private var fullScreenSheets: Bool {
    #if DEBUG
    UserDefaults.standard.bool(forKey: "fullScreenSheets")
    #else
    false
    #endif
}

/// The server's "…" menu. Equatable on what it shows (not the action), so the server's live updates
/// don't rebuild it while it's open. It has to fit the screen: iOS 27 doesn't scroll a menu that is taller
/// (a drag only stretches it), so the device actions share one row and the power actions one submenu
/// (the Mac calls the same group Power).
struct ServerActionsMenu: View, Equatable {
    enum Action { case add, guestPass, select, refresh, check, report, people, networks, notice, restartAll, reboot, stop, start, powerHelp }
    let canPower: Bool
    let power: String?          // the cloud instance's state, when known
    let checking: Bool
    let pages: Bool            // its devices have pages of their own (subscriptions are on)
    let act: (Action) -> Void

    static func == (a: Self, b: Self) -> Bool { a.canPower == b.canPower && a.power == b.power && a.checking == b.checking && a.pages == b.pages }

    var body: some View {
        Menu {
            // (a row of icons; the titles are what VoiceOver reads)
            ControlGroup {
                Button("Add Devices…", systemImage: "plus") { act(.add) }
                Button("Guest Pass…", systemImage: "person.badge.clock") { act(.guestPass) }
                Button("Select Devices to Remove…", systemImage: "minus.circle") { act(.select) }
            }
            .controlGroupStyle(.compactMenu)
            Divider()
            Button("Refresh", systemImage: "arrow.clockwise") { act(.refresh) }
            Button("Check Profiles", systemImage: "checklist") { act(.check) }.disabled(checking)
            Button("Last 24 Hours", systemImage: "chart.bar.doc.horizontal") { act(.report) }
            Button("People", systemImage: "person.2") { act(.people) }
            Button("Networks", systemImage: "wifi") { act(.networks) }
            if pages { Button("Message…", systemImage: "megaphone") { act(.notice) } }
            Divider()
            Menu {
                Button("Restart All VPNs…", systemImage: "arrow.triangle.2.circlepath") { act(.restartAll) }
                Button("Reboot Server…", systemImage: "power", role: .destructive) { act(.reboot) }
                Divider()
                if canPower {
                    Button("Stop Server…", systemImage: "stop.circle", role: .destructive) { act(.stop) }
                        .disabled(power == "stopped" || power == "stopping" || power == "pending")
                    Button("Start Server", systemImage: "play.circle") { act(.start) }
                        .disabled(power == "running" || power == "pending" || power == "stopping")
                } else {
                    // not set up yet: say what's missing instead of hiding the actions
                    Button("Stop Server…", systemImage: "stop.circle") { act(.powerHelp) }
                    Button("Start Server", systemImage: "play.circle") { act(.powerHelp) }
                }
            } label: { Label("Power", systemImage: "power") }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("Server actions")
    }
}

/// A VPN's pill: a tap gives its start, stop and restart. A plain button, not a Menu: a Menu takes the finger
/// as soon as it touches, so swiping the row of pills pulled at a menu instead of scrolling. Equatable on what it
/// shows, so the server's live updates don't rebuild it while its choices are open.
struct ServicePillMenu: View, Equatable {
    let label: String
    let state: String
    let act: (String) -> Void          // start, stop or restart
    @State private var choosing = false

    static func == (a: Self, b: Self) -> Bool { a.label == b.label && a.state == b.state }

    var body: some View {
        Button { choosing = true } label: {
            HStack(spacing: 6) {
                StatusDot(color: state == "active" ? Palette.online : state == "failed" ? .red : .secondary, on: state == "active")
                Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                if state != "active" {
                    Text(serviceStateLabel(state)).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .pill(state == "failed" ? .red : nil)
        }
        .buttonStyle(.plain)
        .confirmationDialog(label, isPresented: $choosing, titleVisibility: .visible) {
            if state == "active" {
                Button("Restart \(label)…") { later("restart") }
                Button("Stop \(label)…", role: .destructive) { later("stop") }
            } else {
                Button("Start \(label)") { act("start") }
            }
            Button("Cancel", role: .cancel) {}
        }
        .accessibilityLabel("\(label), \(state == "active" ? String(localized: "running") : serviceStateLabel(state))")
    }

    /// Restart and stop are asked again on the server's page, once this dialog has gone: two at once and
    /// the second isn't shown.
    private func later(_ action: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { act(action) }
    }
}

/// A VPN service's state in words.
func serviceStateLabel(_ state: String) -> String {
    switch state {
    case "inactive": return String(localized: "stopped")
    case "failed": return String(localized: "failed")
    case "active": return String(localized: "running")
    case "activating": return String(localized: "starting…")
    case "deactivating": return String(localized: "stopping…")
    case "unknown": return String(localized: "unknown")
    default: return state
    }
}
