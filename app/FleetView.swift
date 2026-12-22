// All-Servers Fleet Dashboard & "Best Server Right Now" check.
// Summarizes every configured server side by side (online count, live throughput, CPU/RAM health,
// monthly allowance, and reachability latency) and probes all servers in parallel to pick the best one.
import SwiftUI

struct FleetSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("idleStopHours") private var idleStopHours = 0
    @State private var probing = false

    private var totalOnline: Int {
        m.servers.reduce(0) { $0 + (m.watchers[$1]?.onlineNames.count ?? 0) }
    }
    private var combinedRates: (down: Double, up: Double) {
        m.servers.reduce((0.0, 0.0)) { acc, s in
            let r = m.watchers[s]?.rates.values ?? Dictionary<String, Rate>().values
            return (acc.0 + r.reduce(0) { $0 + $1.down }, acc.1 + r.reduce(0) { $0 + $1.up })
        }
    }
    private var ranked: [ServerRank] {
        ServerRank.rank(m.servers.map { ($0, m.reach[$0]) }, stopped: m.reachStopped)
    }
    private var bestServer: ServerRank? {
        ranked.first { $0.reachable && $0.openVPNs > 0 } ?? ranked.first { $0.reachable }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Servers Overview").font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("\(totalOnline == 1 ? String(localized: "1 device") : String(localized: "\(totalOnline) devices")) online · ↓ \(formatRate(combinedRates.down)) · ↑ \(formatRate(combinedRates.up))")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button { Task { await probeAll() } } label: {
                    HStack(spacing: 6) {
                        if probing { ProgressView().controlSize(.small) }
                        else { LucideIcon("gauge", size: 13) }
                        Text(probing ? String(localized: "Probing…") : String(localized: "Best Server Now"))
                    }
                }
                .glassButton(prominent: true)
                .disabled(probing || m.servers.isEmpty)
            }

            if let best = bestServer {
                HStack(spacing: 10) {
                    LucideIcon("circle-check", size: 15).foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Best right now: \(best.server)").font(.callout.weight(.semibold))
                        Text(rankDetail(best)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if best.server != m.server {
                        Button("Switch") { m.selectServer(best.server); dismiss() }.glassButton()
                    }
                }
                .padding(12)
                .glassPanel(14)
            }

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(ranked) { item in
                        serverRow(item)
                    }
                }
                .padding(2)
            }
            .frame(maxHeight: 380)

            HStack {
                if m.servers.count >= 2 {
                    Button("Multi-Server Links…") { dismiss(); m.showMultiLinks = true }.glassButton()
                    Spacer()
                    HStack(spacing: 6) {
                        Text("Idle auto-stop").font(.caption).foregroundStyle(.secondary)
                        Picker("Idle auto-stop", selection: $idleStopHours) {
                            Text("Off").tag(0); Text("2 h").tag(2); Text("4 h").tag(4); Text("8 h").tag(8); Text("24 h").tag(24)
                        }.menuInk()
                        .labelsHidden().controlSize(.small).frame(width: 72)
                    }
                    .help("Stops the other servers after this many hours with no sign of use.")
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if m.servers.count >= 2 {
                Text("Idle auto-stop stops servers other than the selected one after this many hours in a row with no device connected and no traffic, counted only while this Mac is watching. Providers still bill a stopped server (Lightsail, Hetzner, DigitalOcean, Vultr). A Lightsail server without a static IP gets a new address when started again, unless dynamic DNS is on.")
                    .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(width: 620)
        .glassSheet()
    }

    private func serverRow(_ rank: ServerRank) -> some View {
        let s = rank.server
        let w = m.watchers[s]
        let online = w?.onlineNames.count ?? 0
        let down = w?.rates.values.reduce(0) { $0 + $1.down } ?? 0
        let up = w?.rates.values.reduce(0) { $0 + $1.up } ?? 0
        let isBest = bestServer?.server == s
        let allowance = m.allowances[s]
        let health = w?.health
        return Button {
            m.selectServer(s)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(w?.link == .live ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                    Text(s).font(.system(.body, design: .rounded).weight(.semibold))
                    if s == m.server {
                        Text("Current").font(.caption2.weight(.semibold)).foregroundStyle(Color.brandInk)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.brandInk.opacity(0.14), in: Capsule())
                    }
                    if isBest {        // (not "fastest": open ports count before speed, as in "Best right now")
                        Text("Best").font(.caption2.weight(.semibold)).foregroundStyle(.green)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    if rank.reachable || m.reach[s] != nil {
                        Text(rankDetail(rank))
                            .font(.caption).foregroundStyle(rank.blocked > 0 ? .orange : (rank.reachable ? .green : .red))
                            .monospacedDigit()
                    }
                }
                HStack(spacing: 16) {
                    Text("\(online) online").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Text("↓ \(formatRate(down)) · ↑ \(formatRate(up))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if let h = health {
                        Text("CPU \(h.cpu)% · RAM \(Int(h.memFraction * 100))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer()
                    if let a = allowance {
                        Text("\(Int((a.fraction * 100).rounded()))% of \(a.allowanceText)")
                            .font(.caption).foregroundStyle(a.level == .over ? .red : a.level == .heading ? .orange : .secondary)
                            .monospacedDigit()
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(14)
        }
        .buttonStyle(.plain)
    }

    private func rankDetail(_ r: ServerRank) -> String {
        guard r.reachable else { return String(localized: "Unreachable from this network") }
        let ms = r.latencyMs.map { "\($0) ms" } ?? "–"
        if r.blocked > 0 { return String(localized: "\(ms) · \(r.blocked) port blocked") }
        return String(localized: "\(ms) · all ports open")
    }

    private func probeAll() async {
        probing = true
        let list = m.servers
        await withTaskGroup(of: Void.self) { g in
            for s in list { g.addTask { await m.checkReach(s) } }
        }
        probing = false
    }
}
