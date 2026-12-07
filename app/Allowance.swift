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
            await enforceOverageGuard(s, a)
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
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                if tick % 6 == 0 {
                    for s in self.servers where self.provider(s)?.hasAllowance == true { await self.refreshAllowance(s) }
                }
                await self.checkIdleServers()
                tick += 1
                try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
            }
        }
    }

    /// Monthly Overage Guard: when enabled in UserDefaults ("overageGuard"), pauses non-pinned devices
    /// once a server reaches 95% of its monthly allowance (once per billing month).
    private func enforceOverageGuard(_ s: String, _ a: DataAllowance) async {
        guard UserDefaults.standard.bool(forKey: "overageGuard"), a.fraction >= 0.95 else { return }
        let key = "overageGuardTriggered.\(s)"
        guard UserDefaults.standard.string(forKey: key) != a.monthKey else { return }
        guard let u = usageByServer[s] else { return }
        let pinned = Set((UserDefaults.standard.string(forKey: "pinned") ?? "").split(separator: "\n").map(String.init))
        let targets = u.usage.keys.filter { u.paused[$0] == nil && !pinned.contains("\(s)/\($0)") }.sorted()
        guard !targets.isEmpty else { return }
        UserDefaults.standard.set(a.monthKey, forKey: key)
        var pausedCount = 0, failedCount = 0
        for device in targets {
            // lifted when the next month starts; older server tools don't know the flag, and then nothing is paused for good
            let (code, _) = await runCLI(["pause", s, device, "--until-next-month"], quiet: true)
            if code == 0 { pausedCount += 1 } else { failedCount += 1 }
        }
        if pausedCount > 0 { await refreshUsage(s) }
        if pausedCount > 0 || failedCount > 0 {
            let title = pausedCount > 0 ? String(localized: "Overage guard paused \(pausedCount) device(s)")
                                        : String(localized: "Overage guard could not pause devices")
            let reached = String(localized: "\(s) reached \(Int((a.fraction * 100).rounded()))% of its monthly data allowance (\(a.summary)).")
            let note = failedCount > 0 ? " " + String(localized: "\(failedCount) device(s) could not be paused: the tools on \(s) probably need updating.") : ""
            Notifier.shared.postInfo(id: "\(s)/overage-guard", title: title, subtitle: s, body: reached + note, sound: true, cooldown: 3600)
        }
    }

    /// Idle Auto-Stop: when enabled ("idleStopHours" > 0) and there are multiple servers, stops any other
    /// cloud server that this Mac has watched live, without a gap, for that many hours with no sign of use
    /// (no device on any VPN, no traffic; see ServerWatcher.lastUse). Time while the Mac slept or the link
    /// was down doesn't count: the clock starts again.
    private func checkIdleServers() async {
        let hours = UserDefaults.standard.integer(forKey: "idleStopHours")
        guard hours > 0, servers.count >= 2 else { return }
        let now = Date()
        for s in servers {
            guard s != server, let p = provider(s), let w = watchers[s], w.link == .live else { idleClock.lost(s); continue }
            guard idleClock.shouldStop(s, now: now, lastUse: w.lastUse, liveSince: w.liveSince, lastSnapshot: w.lastArrival, hours: hours) else { continue }
            // keep the ports open, so starting it again brings the VPNs back
            let (code, _) = await runCLI(p == .lightsail ? ["aws", "stop", s, "--keep-ports"] : ["cloud", "stop", s, "--keep-ports"], quiet: true)
            if code == 0 {
                Notifier.shared.postInfo(id: "\(s)/idle-stop",
                    title: String(localized: "Stopped idle server \(s)"),
                    subtitle: providerLabel(s),
                    body: String(localized: "VPN Sync saw no use of \(s) for \(hours) hours. Start it anytime in VPN Sync; \(providerLabel(s)) still bills a stopped server."),
                    sound: true, cooldown: 3600)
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
            subtitle: s,
            body: a.summary,
            sound: a.level == .over, cooldown: 3600)
    }
}

/// "Lightsail data this month" (or Hetzner's, Vultr's): used against the allowance, with where the month is heading.
struct AllowanceCard: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var t
    @AppStorage("overageGuard") private var overageGuard = false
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
                    Toggle("Overage guard: pause non-pinned devices at 95%", isOn: $overageGuard)
                        .font(.caption).toggleStyle(.switch).controlSize(.mini)
                    Text("Pauses every device that isn't pinned, so pin your own first. They resume when the next month starts.")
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
        let m = a.barMetrics
        return GeometryReader { g in
            let w = g.size.width
            let inW = w * m.inFraction
            let outW = w * m.outFraction
            let projW = w * m.projectedFraction
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(Color.primary.opacity(0.12)).frame(width: projW)
                HStack(spacing: 2) {
                    if !a.outOnly { Rectangle().fill(TrafficColor.down(t.dark)).frame(width: inW) }
                    Rectangle().fill(TrafficColor.up(t.dark)).frame(width: outW)
                }
                .clipShape(Capsule())
                // the allowance itself, when the bar runs past it
                if m.scale > 1 { Rectangle().fill(Color.red.opacity(0.8)).frame(width: 2).offset(x: w / m.scale - 1) }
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
