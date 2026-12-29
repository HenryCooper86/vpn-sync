// Data usage, limits and pausing. Each server counts every device's traffic per day (vpn-usage,
// every minute) and reports it in the live stream as USAGEAT/USAGE/LIMIT/PAUSED lines. A limit
// either only alerts, or alerts and pauses the device: its traffic is blocked on the server while
// it stays connected. Alerts fire at the warning level (80% unless changed in Settings) and at
// 100%, once per device, limit and period.
import SwiftUI

extension Model {
    var usage: UsageState? { usageByServer[server] }
    func deviceUsage(_ name: String) -> DeviceUsage? { usage?.usage[name] }
    func usageLimit(_ name: String) -> UsageLimit? { usage?.limits[name] }
    func pauseInfo(_ name: String) -> PauseInfo? { usage?.paused[name] }
    /// Every server's devices that are paused, and those at or over the warning level (not paused).
    var limitAttention: (paused: Int, near: Int) {
        var p = 0, n = 0
        for s in servers {
            guard let u = usageByServer[s] else { continue }
            let a = u.limitAttention(warn: usageWarnFraction)
            p += a.paused; n += a.near
        }
        return (p, n)
    }
    /// "1 paused, 2 at 80% or more", or nil when nothing needs attention.
    var limitAttentionText: String? {
        let a = limitAttention
        let parts = [a.paused == 0 ? nil : String(localized: "\(a.paused) paused"),
                     a.near == 0 ? nil : String(localized: "\(a.near) at \(warnAt)% or more")].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: clauseSep)
    }

    /// Menu bar panel opened with Live off: fetch reports older than 5 minutes.
    func refreshStaleUsage() async {
        guard !monitoring else { return }
        for s in servers where (usageByServer[s]?.time).map({ Date().timeIntervalSince($0) > 300 }) ?? true {
            await refreshUsage(s)
        }
    }

    /// The selected server's limit events, newest first.
    var limitEvents: [UsageEvent] { usageEvents[server] ?? [] }
    /// Connects, disconnects and limit events on the selected server.
    var activityCount: Int { events.count + limitEvents.count }

    /// A new report arrived (from the live stream or after a change).
    func setUsage(_ u: UsageState, server s: String) {
        let old = usageByServer[s]
        guard old != u else { return }
        usageByServer[s] = u
        if let old {
            let new = UsageEvent.changes(from: old, to: u)
            if !new.isEmpty {
                var list = new.reversed() + (usageEvents[s] ?? [])
                if list.count > 200 { list.removeLast(list.count - 200) }
                usageEvents[s] = list
            }
        }
        checkUsageAlerts(u, server: s)
    }

    /// Fetches the report now (after a change, or when live monitoring is off).
    /// Returns false when the server didn't answer or has no usage tracking yet.
    @discardableResult
    func refreshUsage(_ s: String? = nil) async -> Bool {
        let s = s ?? server
        guard !s.isEmpty else { return false }
        let (code, out) = await runCLI(["usage", s, "--raw"], quiet: true)
        guard code == 0, servers.contains(s), let u = UsageState.parse(out) else { return false }
        setUsage(u, server: s)
        return true
    }

    func setPaused(_ name: String, _ pause: Bool, server: String? = nil) async {
        let s = server ?? self.server
        let wasHours = usageByServer[s]?.paused[name]?.reason == "hours"
        let (code, out) = await cli([pause ? "pause" : "resume", s, name], label: pause ? String(localized: "Pausing \(name)…") : String(localized: "Resuming \(name)…"))
        if code == 0 {
            notices = [pause ? String(localized: "\(name) is paused: it stays connected but gets no internet until you resume it.")
                       : wasHours ? String(localized: "\(name) has internet until its next hours begin.")
                             : String(localized: "\(name) is back online.")]
        } else {
            setFailed(code, pause ? String(localized: "Pause failed: \(lastLines(out, 2))") : String(localized: "Resume failed: \(lastLines(out, 2))"))
        }
        await refreshUsage(s)
    }

    /// Saves a limit (nil clears it). Returns an error message, or nil.
    func saveLimit(_ name: String, server s: String, _ limit: UsageLimit?, person: Bool = false) async -> String? {
        var args = person ? ["person", s, "limit", name] : ["limit", s, name]
        if let l = limit {
            args += ["--daily", String(l.daily), "--monthly", String(l.monthly), "--action", l.pauses ? "pause" : "alert"]
        } else {
            args.append("--clear")
        }
        let (code, out) = await cli(args, label: limit == nil ? String(localized: "Removing the limit…") : String(localized: "Saving the limit…"))
        await refreshUsage(s)
        return code == 0 ? nil : toolError(s, out)
    }

    /// Sets the last day a device has internet (nil: none). Returns an error message, or nil.
    func saveExpiry(_ name: String, server s: String, _ day: String?, person: Bool = false) async -> String? {
        let (code, out) = await cli((person ? ["person", s, "expire", name] : ["expire", s, name]) + [day ?? "never"], label: String(localized: "Saving the last day…"))
        await refreshUsage(s)
        return code == 0 ? nil : toolError(s, out)
    }

    // MARK: alerts

    private static let alertKey = "usageAlertsSent"

    func checkUsageAlerts(_ u: UsageState, server s: String) {
        var sent = UserDefaults.standard.stringArray(forKey: Self.alertKey) ?? []
        let month = String(u.day.prefix(7))
        var changed = false
        // devices, then people (their devices together); no device can be called "@…"
        let subjects = u.limits.map { (id: $0.key, name: deviceTitle($0.key, server: s), limit: $0.value, used: u.usage[$0.key] ?? DeviceUsage(), person: false) }
            + u.personLimits.map { (id: "@\($0.key)", name: $0.key, limit: $0.value, used: u.usage(ofPerson: $0.key), person: true) }
        for (id, name, limit, used, person) in subjects {
            for (period, cap, value) in [("day", limit.daily, used.today), ("month", limit.monthly, used.month)] where cap > 0 {
                let pct = Double(value) / Double(cap)
                guard pct >= (usageWarnFraction ?? 1) else { continue }
                let level = pct >= 1 ? 100 : usageWarnAt
                let key = "\(s)/\(id)/\(period == "day" ? u.day : month)/\(period)/\(level)"
                guard !sent.contains(key) else { continue }
                sent.append(key); changed = true
                // 100% replaces the warning of the same period
                if level == 100, usageWarnAt > 0 { sent.append(key.dropLast("100".count) + "\(usageWarnAt)") }
                guard limitAlerts else { continue }
                let isDay = period == "day"
                let title: String, body: String
                if level == 100 {
                    title = person
                        ? (isDay ? String(localized: "\(name)'s devices reached their daily limit") : String(localized: "\(name)'s devices reached their monthly limit"))
                        : (isDay ? String(localized: "\(name) reached its daily limit") : String(localized: "\(name) reached its monthly limit"))
                    if limit.pauses, person {
                        body = isDay
                            ? String(localized: "\(formatBytes(value)) used today on \(s). They're paused until midnight; you can resume them in VPN Sync.")
                            : String(localized: "\(formatBytes(value)) used this month on \(s). They're paused until the 1st; you can resume them in VPN Sync.")
                    } else if limit.pauses {
                        body = isDay
                            ? String(localized: "\(formatBytes(value)) used today on \(s). Its internet is paused until midnight; you can resume it in VPN Sync.")
                            : String(localized: "\(formatBytes(value)) used this month on \(s). Its internet is paused until the 1st; you can resume it in VPN Sync.")
                    } else {
                        body = isDay
                            ? String(localized: "\(formatBytes(value)) of \(formatBytes(cap)) used today on \(s).")
                            : String(localized: "\(formatBytes(value)) of \(formatBytes(cap)) used this month on \(s).")
                    }
                } else {
                    let pctInt = Int(pct * 100)
                    title = person
                        ? (isDay ? String(localized: "\(name)'s devices used \(pctInt)% of their daily limit") : String(localized: "\(name)'s devices used \(pctInt)% of their monthly limit"))
                        : (isDay ? String(localized: "\(name) used \(pctInt)% of its daily limit") : String(localized: "\(name) used \(pctInt)% of its monthly limit"))
                    let base = isDay
                        ? String(localized: "\(formatBytes(value)) of \(formatBytes(cap)) today on \(s).")
                        : String(localized: "\(formatBytes(value)) of \(formatBytes(cap)) this month on \(s).")
                    body = !limit.pauses ? base : sentences(base, person ? String(localized: "They'll be paused at 100%.") : String(localized: "It will be paused at 100%."))
                }
                Notifier.shared.postInfo(id: "\(s)/usage/\(id)/\(period)", title: title, subtitle: s, body: body, sound: level == 100, cooldown: 3600)
            }
        }
        // places at once, once a day for each device or person: over its limit, or paused for it. The report doesn't say
        // how many of a person's devices are in use, so for a person only a pause is told here (vpn-notify tells both)
        func once(_ id: String) -> Bool {
            let key = "\(s)/\(id)/\(u.day)/places"
            guard !sent.contains(key) else { return false }
            sent.append(key); changed = true
            return limitAlerts
        }
        for (device, lim) in u.places {
            let n = u.inUse[device]?.count ?? 0
            let paused = u.paused[device].map { $0.reason == "places" && $0.person == nil } ?? false
            guard n > lim.max || paused, once(device) else { continue }
            let name = deviceTitle(device, server: s)
            var body = n > lim.max ? String(localized: "\(name) is in use from \(n) places at once. Its limit is \(lim.max).") : ""
            if paused { body = body.isEmpty ? String(localized: "It's paused for now.") : sentences(body, String(localized: "It's paused for now.")) }
            Notifier.shared.postInfo(id: "\(s)/places/\(device)", title: String(localized: "\(name) is in use from too many places"), subtitle: s, body: body, sound: paused, cooldown: 3600)
        }
        for p in Set(u.paused.values.filter { $0.reason == "places" }.compactMap(\.person)) where once("@\(p)") {
            let body = u.paused.values.first { $0.reason == "places" && $0.person == p }?.label ?? ""
            Notifier.shared.postInfo(id: "\(s)/places/@\(p)", title: String(localized: "\(p)'s devices: too many in use at once"), subtitle: s, body: body, sound: true, cooldown: 3600)
        }
        if changed {
            if sent.count > 300 { sent.removeFirst(sent.count - 300) }
            UserDefaults.standard.set(sent, forKey: Self.alertKey)
        }
    }
}

// MARK: - Views

/// "1.2 GB today, 8.4 GB this month", a meter for the tightest limit, under a device's name.
struct UsageLine: View {
    @EnvironmentObject var m: Model
    let name: String

    var body: some View {
        let u = m.deviceUsage(name), limit = m.usageLimit(name)
        let last = m.usage?.expiryNote(name)
        if u != nil || limit != nil || last != nil {
            let text = Text(summary(u ?? DeviceUsage())).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            if limit == nil && last == nil { text } else {
                // on one line when it fits, the limit and the last day under it otherwise
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { text; extras(u, limit, last) }
                    VStack(alignment: .leading, spacing: 4) { text; HStack(spacing: 8) { extras(u, limit, last) } }
                }
            }
        }
    }

    @ViewBuilder private func extras(_ u: DeviceUsage?, _ limit: UsageLimit?, _ last: (text: String, soon: Bool)?) -> some View {
        if let last {
            Text(last.text).font(.caption).foregroundStyle(last.soon ? Color.orange : .secondary).lineLimit(1)
        }
        if let limit, let (frac, text) = limit.tightest(u ?? DeviceUsage()) {
            UsageMeter(fraction: frac)
                .help(text)
            Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
    }

    private func summary(_ u: DeviceUsage) -> String {
        String(localized: "\(formatBytes(u.today)) today, \(formatBytes(u.month)) this month")
    }
}

/// Pause/Resume and limit actions for one device (row menus in the panel and Traffic tab).
struct LimitMenuItems: View {
    @ObservedObject var m: Model
    let server: String
    let name: String
    var beforeEdit: () -> Void = {}
    /// Opens the limit sheet somewhere else (Settings) instead of in the main window.
    var onEdit: ((LimitTarget) -> Void)? = nil
    var body: some View {
        let u = m.usageByServer[server]
        if u?.paused[name]?.reason == "expired" {
            EmptyView()            // only a later last day brings it back
        } else if u?.paused[name] != nil {
            Button("Resume Internet") { Task { if let p = u?.paused[name] { await m.resume(name, p, server: server) } } }.disabled(m.busy)
        } else {
            Button("Pause Internet") { Task { await m.setPaused(name, true, server: server) } }.disabled(m.busy)
        }
        Button(u?.limits[name] == nil ? "Set Usage Limit…" : "Edit Usage Limit…") {
            open(LimitTarget(server: server, device: name))
        }
        Button(u?.expiry[name] == nil ? "Set Last Day…" : "Change Last Day…") {
            open(LimitTarget(server: server, device: name, lastDay: true))
        }
        if u?.limits[name] != nil {
            Button("Remove Limit") { Task { _ = await m.saveLimit(name, server: server, nil) } }.disabled(m.busy)
        }
    }
}

private extension LimitMenuItems {
    func open(_ t: LimitTarget) { if let onEdit { onEdit(t) } else { beforeEdit(); m.limitTarget = t } }
}

/// "Paused" capsule; the tooltip says why and until when.
struct PausedBadge: View {
    let info: PauseInfo
    var body: some View {
        Label(info.reason == "expired" ? "Expired" : info.reason == "hours" ? "Off hours" : "Paused", lucide: info.reason == "hours" ? "clock" : "pause", size: 10)
            .labelStyle(TightLabel())
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.orange)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Color.orange.opacity(0.16), in: Capsule())
            .help(info.label)
    }
}

extension UsageState {
    /// Devices with a limit, a last day or a pause: paused first, then the closest to its limit.
    var limitedNames: [String] {
        func frac(_ n: String) -> Double { limits[n]?.tightest(usage[n] ?? DeviceUsage())?.fraction ?? 0 }
        return Set(limits.keys).union(paused.keys).union(expiry.keys).sorted {
            let p0 = paused[$0] != nil, p1 = paused[$1] != nil
            if p0 != p1 { return p0 }
            if frac($0) != frac($1) { return frac($0) > frac($1) }
            return $0.localizedStandardCompare($1) == .orderedAscending
        }
    }
}

/// Menu bar panel: every device on a server that has a limit or is paused, closest to its
/// limit first, with Pause/Resume and limit actions.
struct PanelLimits: View {
    @ObservedObject var m: Model
    let server: String
    let openMain: () -> Void

    private var names: [String] { m.usageByServer[server]?.limitedNames ?? [] }

    var body: some View {
        let list = names
        if !list.isEmpty, let u = m.usageByServer[server] {
            VStack(alignment: .leading, spacing: 6) {
                Text("Limits").font(.system(.caption, design: .rounded).weight(.semibold)).foregroundStyle(.secondary)
                ForEach(list, id: \.self) { n in row(n, u) }
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder private func row(_ n: String, _ u: UsageState) -> some View {
        let used = u.usage[n] ?? DeviceUsage()
        let limit = u.limits[n]
        HStack(spacing: 8) {
            DeviceTitle(name: n, label: u.labels[n], size: 12)
            if let p = u.paused[n] { PausedBadge(info: p) }
            Spacer(minLength: 6)
            if let (f, text) = limit?.tightest(used) {
                Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                UsageMeter(fraction: f, width: 44)
            } else if let last = u.expiryNote(n) {
                Text(last.text).font(.caption).foregroundStyle(last.soon ? Color.orange : .secondary).lineLimit(1)
            } else {
                Text("\(formatBytes(used.today)) today").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Menu {
                LimitMenuItems(m: m, server: server, name: n, beforeEdit: openMain)
            } label: { LucideIcon("ellipsis", size: 13, label: String(localized: "Limit options for \(n)")).foregroundStyle(.secondary).frame(width: 18, height: 18) }
                .fullLabelMenu()
                .disabled(m.busy)
                .accessibilityLabel("Limit options for \(n)")
        }
        .help("\(formatBytes(used.today)) today, \(formatBytes(used.month)) this month")
    }
}

/// A small capsule meter: download blue below the warning level, orange from it, red at 100%.
struct UsageMeter: View {
    let fraction: Double
    var width: CGFloat = 54
    var body: some View {
        let f = max(0, min(1, fraction))
        let color: Color = fraction >= 1 ? .red : fraction >= (usageWarnFraction ?? 1) ? .orange : Color(hex: 0x3D7CF2)
        ZStack(alignment: .leading) {
            Capsule().fill(.primary.opacity(0.12))
            Capsule().fill(color).frame(width: max(f > 0 ? 4 : 0, width * f))
        }
        .frame(width: width, height: 5)
        .accessibilityElement()
        .accessibilityLabel("Usage")
        .accessibilityValue("\(Int(fraction * 100)) percent of the limit")
    }
}

struct LimitTarget: Identifiable {
    let server: String
    let device: String
    var lastDay = false           // the sheet for its last day instead of its data limit
    var person = false            // "device" is a person: their devices together
    var places = false            // a person's sheet for how many devices at once
    var id: String { "\(server)/\(device)/\(lastDay)/\(person)/\(places)" }
}

struct LimitSheet: View {
    let target: LimitTarget
    var body: some View {
        if target.places { PlacesSheet(server: target.server, device: target.device, person: true) }
        else if target.lastDay { LastDaySheet(target: target) } else { DataLimitSheet(target: target) }
    }
}

/// The last day a device has internet (vpn-usage expire).
struct LastDaySheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let target: LimitTarget
    @State private var day = Date()
    @State private var working = false
    @State private var error: String?

    private var current: String? {
        let u = m.usageByServer[target.server]
        return target.person ? u?.personExpiry[target.device] : u?.expiry[target.device]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Last Day for \(target.person ? target.device : m.fullTitle(target.device, server: target.server))").font(.system(size: 22, weight: .bold, design: .rounded))
            Text(target.person ? "All of \(target.device)'s devices have internet through this day. After that they're paused on every VPN on \(target.server) until you change the day. A device with an earlier last day of its own keeps that one."
                 : "It has internet through this day. After that it's paused on every VPN on \(target.server) until you change the day. Nothing is revoked, and its profiles stay the same.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DatePicker("Last day", selection: $day, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
                .frame(maxWidth: .infinity)
                .padding(10).glassPanel(16)
            HStack(spacing: 8) {
                ForEach([7, 30, 90], id: \.self) { n in
                    Button("\(n) days") { day = Calendar.current.date(byAdding: .day, value: n, to: Date()) ?? day }
                }
            }
            Text("Days follow this Mac's time zone.").font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if current != nil {
                    Button("No Last Day", role: .destructive) { save(nil) }.glassButton().disabled(working)
                }
                if working { ProgressView().controlSize(.small).padding(.leading, 4) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Save") { save(ServerDay.string(day)) }
                    .keyboardShortcut(.defaultAction).glassButton(prominent: true).disabled(working)
            }
        }
        .padding(24)
        .frame(width: 420)
        .glassSheet()
        .onAppear {
            let month = Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
            day = max(current.flatMap(ServerDay.date) ?? month, Calendar.current.startOfDay(for: Date()))
        }
    }

    private func save(_ d: String?) {
        guard !working else { return }
        working = true; error = nil
        Task {
            error = await m.saveExpiry(target.device, server: target.server, d, person: target.person)
            working = false
            if error == nil { dismiss() }
        }
    }
}

struct DataLimitSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let target: LimitTarget

    typealias Unit = LimitSize.Unit

    private var alertText: String {
        guard m.limitAlerts else { return String(localized: "Notifications for limits are off (Settings → Limits).") }
        return m.warnAt > 0 ? String(localized: "You're notified at \(m.warnAt)% and 100%.") : String(localized: "You're notified at 100%.")
    }

    @State private var dailyOn = false
    @State private var dailyValue = "2"
    @State private var dailyUnit = Unit.gb
    @State private var monthlyOn = false
    @State private var monthlyValue = "50"
    @State private var monthlyUnit = Unit.gb
    @State private var pauses = false
    @State private var working = false
    @State private var error: String?
    @State private var loaded = false

    private var existing: UsageLimit? {
        let u = m.usageByServer[target.server]
        return target.person ? u?.personLimits[target.device] : u?.limits[target.device]
    }
    private var used: DeviceUsage {
        let u = m.usageByServer[target.server]
        return (target.person ? u?.usage(ofPerson: target.device) : u?.usage[target.device]) ?? DeviceUsage()
    }

    private func bytes(_ v: String, _ u: Unit) -> Int64? { LimitSize.bytes(v, u) }
    private var problem: String? {
        if !dailyOn && !monthlyOn { return String(localized: "Turn on a daily or a monthly limit.") }
        if dailyOn && bytes(dailyValue, dailyUnit) == nil { return String(localized: "Enter the daily limit as a number, e.g. 2 or 1.5.") }
        if monthlyOn && bytes(monthlyValue, monthlyUnit) == nil { return String(localized: "Enter the monthly limit as a number, e.g. 50.") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                LucideIcon("gauge", size: 20).foregroundStyle(.secondary)
                Text("Usage Limit for \(target.person ? target.device : m.fullTitle(target.device, server: target.server))").font(.system(size: 22, weight: .bold, design: .rounded))
            }
            Text("\(formatBytes(used.today)) used today, \(formatBytes(used.month)) this month on \(target.server). Counted on the server every minute, in both directions.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                limitRow(String(localized: "Daily limit"), on: $dailyOn, value: $dailyValue, unit: $dailyUnit, used: used.today)
                limitRow(String(localized: "Monthly limit"), on: $monthlyOn, value: $monthlyValue, unit: $monthlyUnit, used: used.month)
            }
            .padding(14)
            .glassPanel(16)
            if let note = m.usageByServer[target.server]?.uncountedNote {
                Label(note, lucide: "circle-alert", size: 13)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("When it reaches the limit").font(.headline)
                Picker("When it reaches the limit", selection: $pauses) {
                    Text("Notify me").tag(false)
                    Text(target.person ? "Notify me and pause all their devices" : "Notify me and pause its internet").tag(true)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(target.person ? "\(alertText) Their devices count together. When they're paused they stay connected but get no internet until midnight (daily) or the 1st (monthly). Days follow this Mac's time zone."
                     : "\(alertText) A paused device stays connected but gets no internet until midnight (daily) or the 1st (monthly); you can resume it early from its menu. Days follow this Mac's time zone.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let p = (problem != nil && (dailyOn || monthlyOn)) ? problem : nil {
                Text(p).font(.caption).foregroundStyle(.red)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }

            HStack {
                if existing != nil {
                    Button("Remove Limit", role: .destructive) { save(nil) }
                        .glassButton()
                        .disabled(working)
                }
                if working { ProgressView().controlSize(.small).padding(.leading, 4) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Save Limit") {
                    save(UsageLimit(daily: dailyOn ? bytes(dailyValue, dailyUnit) ?? 0 : 0,
                                    monthly: monthlyOn ? bytes(monthlyValue, monthlyUnit) ?? 0 : 0,
                                    pauses: pauses))
                }
                .keyboardShortcut(.defaultAction)
                .glassButton(prominent: true)
                .disabled(working || problem != nil)
            }
        }
        .padding(24)
        .frame(width: 480)
        .glassSheet()
        .onAppear(perform: load)
        .task { await m.refreshUsage(target.server); if !loaded { load() } }
    }

    @ViewBuilder
    private func limitRow(_ title: String, on: Binding<Bool>, value: Binding<String>, unit: Binding<Unit>, used: Int64) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 104, alignment: .leading)
            Toggle(title, isOn: on).toggleStyle(.switch).controlSize(.small).labelsHidden()
            TextField("", text: value)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 70)
                .disabled(!on.wrappedValue)
                .accessibilityLabel("\(title) amount")
            Picker("", selection: unit) { ForEach(Unit.allCases) { Text($0.rawValue).tag($0) } }.menuInk()
                .labelsHidden().frame(width: 70)
                .disabled(!on.wrappedValue)
                .accessibilityLabel("\(title) unit")
            Spacer()
            if on.wrappedValue, let cap = bytes(value.wrappedValue, unit.wrappedValue) {
                UsageMeter(fraction: Double(used) / Double(cap), width: 60)
            }
        }
    }

    private func load() {
        guard let l = existing else { return }
        loaded = true
        if l.daily > 0 { dailyOn = true; (dailyValue, dailyUnit) = LimitSize.split(l.daily) }
        if l.monthly > 0 { monthlyOn = true; (monthlyValue, monthlyUnit) = LimitSize.split(l.monthly) }
        pauses = l.pauses
    }

    private func save(_ l: UsageLimit?) {
        guard !working else { return }
        working = true; error = nil
        Task {
            let err = await m.saveLimit(target.device, server: target.server, l, person: target.person)
            working = false
            if let err { error = err } else { dismiss() }
        }
    }
}
