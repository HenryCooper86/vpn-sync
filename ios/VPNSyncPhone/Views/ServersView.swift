// Home: every server as a card (services, who's online, speed, limits), then the server.
import SwiftUI

/// The iPhone's navigation: a stack, the server pushed over the list. (The iPad's is ServersSplit.)
struct ServersStack: View {
    @EnvironmentObject var store: Store
    @State private var path = NavigationPath()
    @State private var settings = false
    @State private var multiLinks = false
    @State private var protection = false
    @State private var probing = false
    @ObservedObject private var router = Router.shared

    private var ranked: [ServerRank] {
        ServerRank.rank(store.servers.map { ($0.name, store.live[$0.name]?.reach) }) { store.live[$0]?.notRunning($1) ?? false }
    }
    private var bestServer: ServerRank? {
        ranked.first { $0.reachable && $0.openVPNs > 0 } ?? ranked.first { $0.reachable }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ServersSummary()
                    #if VPNSYNC_TUNNEL
                    ThisDeviceCard()
                    #endif
                    if let best = bestServer, store.servers.count >= 2 {
                        Button { path.append(best.server) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Best right now: \(best.server)").font(.subheadline.weight(.semibold))
                                    Text(best.blocked > 0
                                         ? String(localized: "\(best.latencyMs.map { "\($0) ms" } ?? "–") · \(best.blocked) port blocked")
                                         : String(localized: "\(best.latencyMs.map { "\($0) ms" } ?? "–") · all ports open"))
                                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .card(16, padding: 12)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(store.servers) { s in
                        if let live = store.live[s.name] {
                            NavigationLink(value: s.name) { ServerCard(server: s, live: live) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .sampleBar()
            .scrollIndicators(.never)
            .background(Backdrop())
            .navigationTitle("VPN Sync")
            .navigationBarTitleDisplayMode(Sample.chosen ? .inline : .automatic)      // the sample bar sits right below
            .toolbar {
                if store.servers.count >= 2 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button(probing ? String(localized: "Probing…") : String(localized: "Best Server Now"), systemImage: "gauge.with.dots.needle.67percent") {
                                Task { await probeAll() }
                            }
                            .disabled(probing)
                            Button("Multi-Server Links…", systemImage: "link.badge.plus") { multiLinks = true }
                        } label: {
                            if probing { ProgressView().controlSize(.small) }
                            else { Image(systemName: "ellipsis.circle") }
                        }
                        .accessibilityLabel("All-server tools")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { protection = true } label: { Image(systemName: "checkmark.shield") }
                        .accessibilityLabel("Am I Protected?")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { settings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            .navigationDestination(for: String.self) { name in
                if let live = store.live[name] { ServerView(name: name, live: live) }
                else { GoneView() }          // removed, or renamed by an import, while it was open
            }
            .sheet(isPresented: $settings) { SettingsView() }
            .sheet(isPresented: $protection) { ProtectionSheet() }
            .sheet(isPresented: $multiLinks) { MultiServerLinksSheet() }
            .onChange(of: store.pendingImport) { _, d in if d != nil { settings = false; multiLinks = false; protection = false } }     // the import sheet is next
            .refreshable { for l in store.live.values { l.restart() } }
            .onAppear { openRequestedScreen() }
            .onChange(of: router.server, initial: true) { _, name in
                guard let name else { return }
                router.server = nil
                guard store.server(name) != nil else { return }
                settings = false; multiLinks = false; protection = false
                path = NavigationPath(); path.append(name)
            }
        }
    }

    private func probeAll() async {
        probing = true
        let lives = store.servers.compactMap { store.live[$0.name] }
        await withTaskGroup(of: Void.self) { g in
            for l in lives { g.addTask { await l.checkReach() } }
        }
        probing = false
    }

    /// Test hook (DEBUG): -screen ServerName opens that server at launch, -screen settings opens
    /// Settings, for screenshots.
    private func openRequestedScreen() {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "screen") == "settings" { settings = true }
        if UserDefaults.standard.string(forKey: "screen") == "protected" { protection = true }
        if let s = UserDefaults.standard.string(forKey: "screen"), store.server(s) != nil, path.isEmpty { path.append(s) }
        #endif
    }
}

/// "3 devices online on 2 servers", and what is paused or near a limit.
struct ServersSummary: View {
    @EnvironmentObject var store: Store

    fileprivate func devicesPhrase(_ n: Int) -> String {
        n == 1 ? String(localized: "1 device") : String(localized: "\(n) devices")
    }
    fileprivate func serversPhrase(_ n: Int) -> String {
        n == 1 ? String(localized: "1 server") : String(localized: "\(n) servers")
    }

    var body: some View {
        let n = store.onlineEverywhere, a = store.limitAttention
        let down = store.live.values.reduce(0.0) { $0 + $1.rates.values.reduce(0) { $0 + $1.down } }
        let up = store.live.values.reduce(0.0) { $0 + $1.rates.values.reduce(0) { $0 + $1.up } }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(String(localized: "\(devicesPhrase(n)) online on \(serversPhrase(store.servers.count))"))
                    .font(.subheadline).foregroundStyle(.secondary)
                if down > 0 || up > 0 {
                    Spacer()
                    Text("↓ \(formatRate(down)) · ↑ \(formatRate(up))")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if a.paused + a.near > 0 {
                Label([a.paused > 0 ? String(localized: "\(a.paused) paused") : nil, a.near > 0 ? String(localized: "\(a.near) at \(store.warnAt)% or more") : nil]
                        .compactMap { $0 }.joined(separator: clauseSep), systemImage: a.paused > 0 ? "pause.circle.fill" : "gauge.with.dots.needle.67percent")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 4)
    }
}

struct ServerCard: View {
    @EnvironmentObject var store: Store
    let server: ServerConfig
    @ObservedObject var live: ServerLive

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(server.name).font(.title3.weight(.semibold))
                        if let ms = live.reach?.bestLatencyMs {
                            Text("\(ms) ms")
                                .font(.caption2.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(latencyColor)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(latencyColor.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(linkText).font(.caption).foregroundStyle(linkColor)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(live.onlineNames.count)").font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("online", comment: "Under a number of devices that are connected right now").font(.caption).foregroundStyle(.secondary)
                }
            }
            ServicesStrip(live: live)
            if live.history.count > 2 {
                if live.history.contains(where: { $0.down > 0 || $0.up > 0 }) { Sparkline(points: live.history) }
                else { Text("No traffic in the last 15 minutes").font(.caption).foregroundStyle(.tertiary) }
            }
            let names = live.onlineNames.sorted()
            if !names.isEmpty {
                // as many names as fit on the line (up to 4), and how many more: never "and 1…"
                ViewThatFits(in: .horizontal) {
                    ForEach((1...min(4, names.count)).reversed(), id: \.self) { n in
                        Text(names.prefix(n).map(live.title).joined(separator: listSep) + (names.count > n ? String(localized: " and \(names.count - n) more") : ""))
                            .fixedSize()
                    }
                    Text(names.map(live.title).joined(separator: listSep)).lineLimit(1)
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            let a = live.limitAttention
            if a.paused + a.near > 0 {
                Text([a.paused > 0 ? String(localized: "\(a.paused) paused") : nil, a.near > 0 ? String(localized: "\(a.near) near a limit") : nil].compactMap { $0 }.joined(separator: clauseSep))
                    .font(.footnote.weight(.medium)).foregroundStyle(.orange)
            }
            if let k = live.upkeep?.summary {
                Label(k, systemImage: "wrench.and.screwdriver.fill").font(.footnote.weight(.medium)).foregroundStyle(.orange)
            }
        }
        .card()
        .contentShape(Rectangle())
    }

    /// Orange: a VPN that runs doesn't answer from here. One that's stopped isn't blocked.
    private var latencyColor: Color { (live.reach?.silent ?? []).contains { !live.notRunning($0.vpn) } ? .orange : .green }

    private var linkText: String {
        if let st = store.instances[server.name], !st.isRunning { return String(localized: "Server \(st.label)") }
        switch live.link {
        case .off: return server.address
        case .connecting: return String(localized: "Connecting to \(server.address)…")
        case .live: return String(localized: "Live, \(server.address)")
        case .retrying(let why): return why
        }
    }
    private var linkColor: Color {
        switch live.link { case .live: return .secondary; case .retrying: return .orange; default: return .secondary }
    }
}

/// OpenVPN · WireGuard · Reality dots, then the add-on VPNs (Hysteria2…): "+2" for those that don't fit.
struct ServicesStrip: View {
    @ObservedObject var live: ServerLive
    var body: some View {
        let all = live.vpns
        ViewThatFits(in: .horizontal) {
            ForEach((0...max(0, all.count - 1)).reversed(), id: \.self) { shown in
                HStack(spacing: 12) {
                    ForEach(all.prefix(shown + 1), id: \.key) { dot($0.key, $0.label) }
                    if shown + 1 < all.count { Text(verbatim: "+\(all.count - shown - 1)").font(.caption.weight(.medium)).foregroundStyle(.secondary) }
                }
                .fixedSize()
            }
        }
    }
    private func dot(_ key: String, _ label: String) -> some View {
        let s = live.services[key]
        return HStack(spacing: 5) {
            StatusDot(color: s?.state == "active" ? Palette.online : s?.state == "failed" ? .red : .secondary,
                      on: s?.state == "active", size: 7)
            Text(label).font(.caption.weight(.medium))
        }
    }
}

extension ServerLive {
    /// The VPNs this server has (installed, running or not): OpenVPN, WireGuard, Reality, then the add-ons.
    var vpns: [(key: String, label: String)] {
        ([("openvpn", "OpenVPN"), ("wireguard", "WireGuard"), ("reality", "Reality")] + addons.filter(\.isVPN).map { ($0.id, $0.name) })
            .filter { services[$0.0].map { $0.state != "missing" } ?? false }
    }
}

private struct GoneView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Color.clear.onAppear { dismiss() } }
}
