// The plan's monthly data allowance (vpn-sync aws allowance on Lightsail, vpn-sync cloud allowance on Hetzner and
// Vultr; DigitalOcean's API has none for a droplet): a card on the Traffic tab, refreshed every 30 minutes for every
// server there, with an alert once a month when a server is on course to pass 90% of it and again when it's over.
import SwiftUI

extension Model {
    /// Reads the allowance quietly; on failure keeps the last one and records why.
    func refreshAllowance(_ s: String) async {
        guard let p = provider(s), p.hasAllowance else { return }
        let (code, out) = await runCLI(p == .lightsail ? ["aws", "allowance", s] : ["cloud", "allowance", s], quiet: true)
        guard servers.contains(s) else { return }
        if code == 0, let a = DataAllowance(kv: parseKV(out)) {
            allowances[s] = a
            allowanceErrors[s] = nil
            alertAllowance(s, a)
        } else {
            let why = out.split(separator: "\n").first { $0.hasPrefix("lightsail: ") }.map { String($0.dropFirst("lightsail: ".count)) }
                ?? out.split(separator: "\n").first { $0.hasPrefix("\(p.label): ") }.map(String.init)
            allowanceErrors[s] = why ?? lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
        }
    }

    /// Every server whose provider has an allowance for it, now and every 30 minutes.
    func watchAllowances() {
        guard allowanceTask == nil else { return }
        allowanceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                for s in self.servers where self.provider(s)?.hasAllowance == true { await self.refreshAllowance(s) }
                try? await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000)
            }
        }
    }

    private func alertAllowance(_ s: String, _ a: DataAllowance) {
        guard a.level != .fine, limitAlerts else { return }
        let key = "allowanceAlert.\(s)", mark = "\(a.monthKey):\(a.level.rawValue)"
        let last = UserDefaults.standard.string(forKey: key) ?? ""
        // once a month for each level; "over" after "heading" still alerts
        if last == mark || (last == "\(a.monthKey):over") { return }
        UserDefaults.standard.set(mark, forKey: key)
        Notifier.shared.postInfo(id: "\(s)/allowance",
            title: a.level == .over ? String(localized: "\(s) is over its \(providerLabel(s)) data allowance")
                                    : String(localized: "\(s) may run over its \(providerLabel(s)) data allowance"),
            body: a.summary)
    }
}

/// "Lightsail data this month" (or Hetzner's, Vultr's): used against the allowance, with where the month is heading.
struct AllowanceCard: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var t
    let server: String

    var body: some View {
        if let p = m.provider(server), p.hasAllowance {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(p.label) data this month").font(.system(.callout, design: .rounded).weight(.semibold))
                    Spacer()
                    if let a = m.allowances[server] {
                        Text("\(formatBytes(a.used)) of \(a.allowanceText)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if let a = m.allowances[server] {
                    bar(a)
                    Text(a.summary).font(.callout).foregroundStyle(a.level == .fine ? Color.secondary : color(a))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        legend(TrafficColor.down(t.dark), a.outOnly ? String(localized: "In \(formatBytes(a.inBytes)), not counted") : String(localized: "In \(formatBytes(a.inBytes))"))
                        legend(TrafficColor.up(t.dark), String(localized: "Out \(formatBytes(a.outBytes))"))
                        legend(Color.primary.opacity(0.25), String(localized: "At this rate \(formatBytes(a.projected))"))
                    }
                    Text(a.outOnly ? String(localized: "Counted by \(p.label) for the whole server, so it includes more than VPN traffic. Only data out counts against the allowance, and only data out over it is billed.")
                         : String(localized: "Counted by Lightsail for the whole server, so it includes more than VPN traffic. Data in and out both count; only data out over the allowance is billed."))
                        .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                } else if let e = m.allowanceErrors[server] {
                    Text(p == .lightsail && (e.contains("GetInstanceMetricData") || e.contains("not allowed"))
                         ? String(localized: "The Lightsail key needs lightsail:GetInstanceMetricData to read this (Settings → Cloud shows the policy).")
                         : e)
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Reading \(server)'s data use from \(p.label)…").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(20)
            .task(id: server) { if m.allowances[server] == nil { await m.refreshAllowance(server) } }
        }
    }

    private func color(_ a: DataAllowance) -> Color { a.level == .over ? .red : .orange }

    private func bar(_ a: DataAllowance) -> some View {
        GeometryReader { g in
            let w = g.size.width
            let scale = max(1, a.projectedFraction, a.fraction)       // past 100%, the bar shrinks to fit
            let inW = w * Double(a.inBytes) / a.allowanceBytes / scale
            let outW = w * Double(a.outBytes) / a.allowanceBytes / scale
            let projW = w * a.projectedFraction / scale
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(Color.primary.opacity(0.12)).frame(width: max(projW, 0))
                HStack(spacing: 2) {
                    if !a.outOnly { Rectangle().fill(TrafficColor.down(t.dark)).frame(width: max(inW, 0)) }
                    Rectangle().fill(TrafficColor.up(t.dark)).frame(width: max(outW, 0))
                }
                .clipShape(Capsule())
                // the allowance itself, when the bar runs past it
                if scale > 1 { Rectangle().fill(Color.red.opacity(0.8)).frame(width: 2).offset(x: w / scale - 1) }
            }
        }
        .frame(height: 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(a.summary)
    }

    private func legend(_ c: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 8, height: 8)
            Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
