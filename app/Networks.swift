// What worked on each network in the last 7 days (vpn-sync networks): in the 24-hour report, and next to
// "doesn't answer from here". The server only keeps the first part of an address: its /24 (or /48).
import SwiftUI

struct NetworkRead: Equatable {
    var history: NetworkHistory?
    var error: String?
    var time = Date()
}

extension Model {
    /// Reads it again when it's older than 10 minutes.
    func readNetworks(_ s: String, always: Bool = false) async {
        // (a failure is only kept for a minute: it may have been a moment without the server)
        if !always, let r = networkReads[s], Date().timeIntervalSince(r.time) < (r.error == nil ? 600 : 60) { return }
        let (code, out) = await runCLI(["networks", s, "--raw"], quiet: true)
        guard servers.contains(s), code != -4, !Task.isCancelled else { return }     // (cut off by leaving the tab: no reading)
        let h = code == 0 ? NetworkHistory.parse(out) : nil
        networkReads[s] = NetworkRead(history: h, error: h != nil ? nil : code == 0 ? String(localized: "\(s)'s server tools are older than this. Run Set Up for \(s) once (it keeps everything), then try again.") : toolError(s, out))
    }

    func networkTitle(_ n: String) -> String {
        let shown = n.contains("/") ? n : n + (n.contains(":") ? "/48" : "/24")
        return GeoDB.shared.country(n).map { flagEmoji($0) + " " + shown } ?? shown
    }
}

/// The section in the 24-hour report.
struct NetworksSection: View {
    @EnvironmentObject var m: Model
    let server: String

    var body: some View {
        let r = m.networkReads[server]
        VStack(alignment: .leading, spacing: 8) {
            Text("Networks, last 7 days").font(.headline)
            if let h = r?.history {
                if h.rows.isEmpty { Text("No connection recorded yet.").font(.callout).foregroundStyle(.secondary) }
                ForEach(h.networks, id: \.name) { n in network(n.name, n.rows, here: n.name == h.here, h) }
                if let here = h.here, !h.rows.isEmpty, !h.rows.contains(where: { $0.network == here }) {
                    Text("Nothing recorded from the network this Mac is on (\(m.networkTitle(here))).").font(.caption).foregroundStyle(.secondary)
                }
                Text("Connections over OpenVPN, WireGuard, AmneziaWG and Reality from all devices. A network is only kept as the first part of its address, so neighbours can share one.")
                    .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            } else if let e = r?.error {
                Text(e).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading…").foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).glassPanel(16)
        .task(id: server) { await m.readNetworks(server) }
    }

    private func network(_ name: String, _ rows: [NetworkHistory.Row], here: Bool, _ h: NetworkHistory) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: m.networkTitle(name)).font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
                if here {
                    Text("this Mac's network").font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                Spacer()
                if let last = rows.map(\.last).max() { Text(last.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary) }
            }
            ForEach(rows) { r in
                HStack(spacing: 8) {
                    LucideIcon(icon(r.verdict), size: 12).foregroundStyle(color(r.verdict))
                    Text(verbatim: portLabel(r.vpn)).frame(width: 90, alignment: .leading)
                    Text(r.text).foregroundStyle(.secondary)
                    Spacer()
                    Text(reportSpan(r.online)).foregroundStyle(.secondary).help("Time connected")
                }
                .font(.callout)
            }
            if let a = h.advice(name) { Text(a).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.bottom, 4)
    }

    private func icon(_ v: NetworkHistory.Row.Verdict) -> String {
        switch v { case .works: "circle-check"; case .cuts: "triangle-alert"; case .few: "circle-dashed" }
    }
    private func color(_ v: NetworkHistory.Row.Verdict) -> Color {
        switch v { case .works: .green; case .cuts: .orange; case .few: .secondary }
    }
}

/// Under "doesn't answer from …": what the server saw on the network this Mac is on, when that helps.
struct NetworkHint: View {
    @EnvironmentObject var m: Model
    let server: String
    var body: some View {
        Group {
            if let h = m.networkReads[server]?.history, let here = h.here, let a = h.advice(here) {
                Text("In the last 7 days: \(a)").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Color.clear.frame(width: 0, height: 0)      // a view for the task to hang on
            }
        }
        .task(id: server) { await m.readNetworks(server) }
    }
}
