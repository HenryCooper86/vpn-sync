// The plan's monthly data allowance (vpn-sync aws allowance on Lightsail, vpn-sync cloud allowance on Hetzner and
// Vultr; DigitalOcean's API has none for a droplet): a card on the Traffic tab, refreshed every 30 minutes for every
// server there, with an alert once a month when a server is on course to pass 90% of it and again when it's over.
import SwiftUI

extension Model {
    /// Reads the allowance quietly; on failure keeps the last one and records why.
    func refreshAllowance(_ s: String) async {
        guard let p = provider(s), p.hasAllowance else { return }
        let (code, out) = await runCLI(p == .lightsail ? ["aws", "allowance", s] : ["cloud", "allowance", s], quiet: true)
        guard servers.contains(s), code != -4, !Task.isCancelled else { return }     // (cut off: no reading, and no error)
        if code == 0, let a = DataAllowance(kv: parseKV(out)) {
            allowances[s] = a
            allowanceErrors[s] = nil
            alertAllowance(s, a)
            await followGuard(s, a)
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

    /// The overage guard is the server's own (vpn-sync guard). With each reading the server is told what the provider
    /// says is used. A server whose tools are too old for it is still guarded from here, as before 1.12.0.
    private func followGuard(_ s: String, _ a: DataAllowance) async {
        if guards[s] == nil { await readGuard(s) }
        let moved = "overageGuardMoved.\(s)", d = UserDefaults.standard
        // (only for tools that are too old: one that didn't answer just now may have its own on, or have it off on purpose)
        guard let g = guards[s] else { if guardTooOld.contains(s), !d.bool(forKey: moved) { await enforceOverageGuard(s, a) }; return }
        guard !guardChanging.contains(s) else { return }
        // who had it on in this app has it on the server from now on, once for each server
        if d.bool(forKey: "overageGuard"), !d.bool(forKey: moved) {
            // who was paused from here this month and has internet again was resumed by hand: that stays so there too
            await refreshUsage(s)
            let resumed = OverageGuard.paused(in: d.stringArray(forKey: "overageGuardPaused.\(s)") ?? [], month: a.monthKey)
                .filter { usageByServer[s]?.paused[$0] == nil }.sorted()
            if !g.on { await setGuard(s, on: true) }
            guard guards[s]?.on == true else { return }
            d.set(true, forKey: moved)
            for device in resumed where usageByServer[s]?.paused[device]?.reason == "overage" { _ = await runCLI(["resume", s, device], quiet: true) }
            if !resumed.isEmpty { await refreshUsage(s) }
        } else if g.on {
            let (code, _) = await runCLI(["guard", s, "used", String(a.used)], quiet: true)
            if code == 0 { await readGuard(s) }
        }
    }

    func readGuard(_ s: String) async {
        let (code, out) = await runCLI(["guard", s, "status", "--json"], quiet: true)
        guard servers.contains(s) else { return }
        if code == 0, let g = ServerGuard.parseJSON(out) { guards[s] = g; guardTooOld.remove(s) }
        else if out.contains("tools are too old") { guards[s] = nil; guardTooOld.insert(s) }
    }

    /// On: with the allowance as it was read here, and the pinned devices as those it never pauses (the command knows them).
    func setGuard(_ s: String, on: Bool) async {
        guard !guardChanging.contains(s) else { return }
        guardChanging.insert(s); defer { guardChanging.remove(s) }
        guardErrors[s] = nil
        let code: Int32, out: String
        if on {
            guard let a = allowances[s] else { return }
            (code, out) = await runCLI(["guard", s, "on", "--allowance", String(Int64(a.allowanceBytes)), "--counts", a.outOnly ? "out" : "both", "--used", String(a.used)], quiet: true)
        } else { (code, out) = await runCLI(["guard", s, "off"], quiet: true) }
        guard servers.contains(s) else { return }
        if code != 0 { guardErrors[s] = toolError(s, out) }
        // (turned off by hand: what this app had on before doesn't turn it on again)
        else if !on { UserDefaults.standard.set(true, forKey: "overageGuardMoved.\(s)") }
        await readGuard(s)
        if on { await refreshUsage(s) }
    }

    /// Monthly Overage Guard from this Mac, for a server whose tools are older than 1.12.0: when enabled in UserDefaults ("overageGuard"), at each reading of 95% or more it
    /// pauses every device that isn't pinned and isn't already held by a pause that lasts (OverageGuard.targets),
    /// until the next month. A device that fails is tried again at the next reading; one the owner resumed by hand
    /// after the guard paused it isn't paused again that month.
    private func enforceOverageGuard(_ s: String, _ a: DataAllowance) async {
        guard UserDefaults.standard.bool(forKey: "overageGuard"), OverageGuard.counts(a), !overageGuardRunning.contains(s) else { return }
        overageGuardRunning.insert(s); defer { overageGuardRunning.remove(s) }
        if usageByServer[s] == nil { await refreshUsage(s) }
        guard let u = usageByServer[s] else { return }
        let d = UserDefaults.standard
        let doneKey = "overageGuardPaused.\(s)"
        var done = OverageGuard.paused(in: d.stringArray(forKey: doneKey) ?? [], month: a.monthKey)
        var names = Set(u.usage.keys).union(watchers[s]?.ovpnLive.keys.map { $0 } ?? []).union(watchers[s]?.wgLive.keys.map { $0 } ?? [])
        if s == server { names.formUnion(allDeviceNames) }      // (only this server's profiles are read; a device with no traffic yet is in them)
        let pinned = Set((d.string(forKey: "pinned") ?? "").split(separator: "\n").map(String.init))
        // before 1.10.0 only the month was kept once it had paused: whoever is free again in it was resumed by hand
        let before = "overageGuardTriggered.\(s)"
        if let month = d.string(forKey: before) {
            if month == a.monthKey, d.stringArray(forKey: doneKey) == nil {
                done = names.filter { !pinned.contains("\(s)/\($0)") }
                d.set(OverageGuard.stored(done, month: a.monthKey), forKey: doneKey)
            }
            d.removeObject(forKey: before)
        }
        let targets = OverageGuard.targets(names: names, paused: u.paused, pinned: pinned, server: s, done: done)
        guard !targets.isEmpty else { return }
        var pausedCount = 0, failedCount = 0
        for device in targets {
            // lifted when the next month starts; older server tools don't know the flag, and then nothing is paused for good
            let (code, _) = await runCLI(["pause", s, device, "--until-next-month"], quiet: true)
            guard servers.contains(s) else { return }
            if code == 0 {
                pausedCount += 1
                done.insert(device)
                d.set(OverageGuard.stored(done, month: a.monthKey), forKey: doneKey)      // at once: a crash must not lose it
            } else { failedCount += 1 }
        }
        if pausedCount > 0 { await refreshUsage(s) }
        // a notice once a month for what worked and once for what failed (not every 30 minutes)
        let okKey = "overageGuardNoticeOK.\(s)", failKey = "overageGuardNoticeFailed.\(s)"
        let tellOK = pausedCount > 0 && d.string(forKey: okKey) != a.monthKey
        let tellFailed = failedCount > 0 && d.string(forKey: failKey) != a.monthKey
        guard tellOK || tellFailed else { return }
        if pausedCount > 0 { d.set(a.monthKey, forKey: okKey) }
        if failedCount > 0 { d.set(a.monthKey, forKey: failKey) }
        let title = pausedCount > 0 ? String(localized: "Overage guard paused \(pausedCount) device(s)")
                                    : String(localized: "Overage guard could not pause devices")
        let reached = String(localized: "\(s) reached \(Int((a.fraction * 100).rounded()))% of its monthly data allowance (\(a.summary)).")
        let note = failedCount > 0 ? " " + String(localized: "\(failedCount) device(s) could not be paused: the tools on \(s) probably need updating.") : ""
        Notifier.shared.postInfo(id: "\(s)/overage-guard", title: title, subtitle: s, body: reached + note, sound: true, cooldown: 3600)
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
                    guardRow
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

    /// The server's own guard; for one whose tools don't have it yet, the one from this Mac.
    @ViewBuilder private var guardRow: some View {
        if let g = m.guards[server] {
            HStack(spacing: 8) {
                Toggle("Overage guard: pause non-pinned devices at 95%", isOn: Binding(get: { g.on }, set: { on in Task { await m.setGuard(server, on: on) } }))
                    .font(.caption).toggleStyle(.switch).controlSize(.mini).disabled(m.guardChanging.contains(server))
                if m.guardChanging.contains(server) { ProgressView().controlSize(.mini) }
            }
            Text("The server does this by itself, also while this Mac is off. Pin your own devices first: pinned ones are never paused. The others resume when the next month starts.")
                .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            if g.on {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text([g.keptText, g.pausedText].compactMap { $0 }.reduce("") { $0.isEmpty ? $1 : sentences($0, $1) })
                        .font(.caption).foregroundStyle(g.kept.isEmpty || g.paused > 0 ? .orange : .secondary).fixedSize(horizontal: false, vertical: true)
                    if Set(g.kept) != pins {
                        Button("Keep the Pinned Ones") { Task { await m.setGuard(server, on: true) } }.controlSize(.mini).disabled(m.guardChanging.contains(server))
                            .help("The server goes by the devices that were pinned when the guard was turned on")
                    }
                }
            }
            if let e = m.guardErrors[server] { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        } else if m.guardTooOld.contains(server) {
            Toggle("Overage guard: pause non-pinned devices at 95%", isOn: $overageGuard)
                .font(.caption).toggleStyle(.switch).controlSize(.mini)
            Text("Pauses every device that isn't pinned, so pin your own first. They resume when the next month starts. This works while this Mac is on; with the newest server tools the server does it by itself.")
                .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var pins: Set<String> {
        Set((UserDefaults.standard.string(forKey: "pinned") ?? "").split(separator: "\n").filter { $0.hasPrefix(server + "/") }.map { String($0.dropFirst(server.count + 1)) })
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
