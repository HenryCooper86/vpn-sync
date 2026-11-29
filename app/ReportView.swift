// The 24-hour connection report: a summary of a server's devices, and one device in detail. The
// server records and analyses (vpn-report); this adds what only this Mac knows: which VPN ports
// didn't answer from its own network (Reach.swift), and the Lightsail firewall (vpn-sync report).
import SwiftUI

struct ReportTarget: Identifiable {
    let server: String
    var device: String?
    var id: String { "\(server)/\(device ?? "")" }
}

extension Model {
    func reachLog(_ s: String) -> ReachLog {
        ReachLog(file: configDir.appendingPathComponent("stats").appendingPathComponent("\(s).reach.tsv"))
    }

    func loadReport(_ s: String) async -> (ConnectionReport?, String?) {
        let (code, out) = await runCLI(["report", s, "--raw"], quiet: true)
        if code == 0, let r = ConnectionReport.parse(out) { return (r, nil) }
        if out.contains("server install") {
            return (nil, String(localized: "\(s)'s server tools don't record reports yet. Open Set Up… for \(s) to update them; the report fills up over the next 24 hours."))
        }
        return (nil, lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: ""))
    }
}

struct ReportSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let target: ReportTarget

    @State private var report: ConnectionReport?
    @State private var error: String?
    @State private var loading = true
    @State private var selected: String?
    @State private var checks: [ReachLog.Check] = []
    @State private var copied = false

    private var device: DeviceReport? { selected.flatMap { n in report?.devices.first { $0.name == n } } }
    private var blocked: [BlockedPeriod] { ReachLog.blocked(checks) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if loading && report == nil {
                HStack { ProgressView().controlSize(.small); Text("Reading \(target.server)'s last 24 hours…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if let error {
                Label(error, lucide: "circle-alert").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
            } else if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let selected {
                            if let device { deviceBody(device, report) } else { Text("\(selected) has no record yet.").foregroundStyle(.secondary) }
                        } else { serverBody(report) }
                    }
                    .padding(.trailing, 6)
                }
                .frame(height: 500)
            }
            HStack {
                if report != nil {
                    Button(copied ? "Copied" : "Copy Report") { copy() }.glassButton()
                }
                Button("Refresh") { Task { await load() } }.glassButton().disabled(loading)
                if loading && report != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 620)
        .glassSheet()
        .task { selected = target.device; await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        let (r, e) = await m.loadReport(target.server)
        report = r ?? report
        error = r == nil && report == nil ? e : nil
        checks = m.reachLog(target.server).checks(since: r?.from ?? Date().addingTimeInterval(-86_400))
        if checks.isEmpty, ProcessInfo.processInfo.environment["VPNSYNC_HOME"] != nil { checks = DemoReport.checks(target.server) }
    }

    private func copy() {
        guard let report else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.text(server: target.server, device: device, blocked: blocked, checked: checks.count), forType: .string)
        copied = true
        Task { try? await Task.sleep(nanoseconds: 1_600_000_000); copied = false }
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if selected != nil && target.device == nil {
                Button { selected = nil } label: { LucideIcon("chevron-right", size: 14).rotationEffect(.degrees(180)) }
                    .buttonStyle(.borderless).accessibilityLabel("All devices")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(selected ?? target.server).font(.system(size: 22, weight: .bold, design: .rounded))
                Text("Last 24 hours").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let device { VerdictBadge(verdict: device.verdict) }
        }
    }

    // MARK: one device

    @ViewBuilder private func deviceBody(_ d: DeviceReport, _ r: ConnectionReport) -> some View {
        let mine = blocked.filter { d.vpns.isEmpty || d.vpns.contains($0.vpn) }
        VStack(alignment: .leading, spacing: 8) {
            ReportTimeline(segments: d.segments, blocked: mine, from: r.from, to: r.now, height: 22)
            ReportAxis(from: r.from, to: r.now)
            if !mine.isEmpty { TimelineLegend() }
        }
        .padding(14).glassPanel(16)
        HStack(spacing: 10) {
            tile("Online", reportSpan(d.online))
            tile("Connects", "\(d.connects)")
            tile("Drops", "\(d.drops)")
            tile("Longest offline", d.longestOffline > 0 ? reportSpan(d.longestOffline) : "–")
        }
        if !d.reasons.isEmpty {
            section("Why it dropped") {
                ForEach(d.reasons, id: \.code) { x in
                    HStack {
                        Text("\(x.count)").font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit().frame(width: 44, alignment: .trailing)
                        Text(reportReason(x.code))
                        Spacer()
                    }
                    .font(.callout)
                }
            }
        }
        let issues = d.issues + r.serverIssues(for: d)
        section("What happened") {
            if issues.isEmpty { Text("Nothing unusual.").font(.callout).foregroundStyle(.secondary) }
            ForEach(issues) { IssueRow(issue: $0) }
        }
        section("From this Mac's network") { reachRows(mine) }
        section("Connections") {
            if d.segments.isEmpty { Text("None in this time.").font(.callout).foregroundStyle(.secondary) }
            ForEach(d.segments.reversed()) { s in
                HStack(spacing: 8) {
                    Text(times(s)).monospacedDigit().frame(width: 130, alignment: .leading)
                    Text(portLabel(s.vpn)).frame(width: 80, alignment: .leading)
                    Text(reportSpan(s.end.timeIntervalSince(s.start))).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                    Text(s.ending).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if let n = s.network, let cc = GeoDB.shared.country(n) { Text(flagEmoji(cc)).help(countryName(cc)) }
                }
                .font(.caption)
            }
        }
        Text("Usage of Reality and add-on VPNs isn't recorded. A WireGuard device counts as connected until 3 minutes after its last handshake, and WireGuard gives no reason when it stops.")
            .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
    }

    private func times(_ s: ReportSegment) -> String {
        let a = s.start.formatted(date: .omitted, time: .shortened)
        return s.isOpen ? String(localized: "\(a) to now") : "\(a) – \(s.end.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: the server

    @ViewBuilder private func serverBody(_ r: ConnectionReport) -> some View {
        section("Devices") {
            ForEach(r.devices) { d in
                Button { selected = d.name } label: {
                    HStack(spacing: 10) {
                        Text(d.name).font(.system(.callout, design: .rounded).weight(.semibold)).lineLimit(1).frame(width: 118, alignment: .leading)
                        ReportTimeline(segments: d.segments, blocked: [], from: r.from, to: r.now, height: 12)
                        Text("\(d.drops)").font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).frame(width: 34, alignment: .trailing)
                            .help("Times it dropped")
                        VerdictBadge(verdict: d.verdict).frame(width: 130, alignment: .leading)
                        LucideIcon("chevron-right", size: 12).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "\(d.name): \(d.verdict.label). \(d.summary)"))
            }
            HStack(spacing: 10) {
                Color.clear.frame(width: 118, height: 1)
                ReportAxis(from: r.from, to: r.now)
                Color.clear.frame(width: 34 + 130 + 12 + 20, height: 1)
            }
        }
        section("What happened") {
            if r.issues.isEmpty { Text("Nothing unusual.").font(.callout).foregroundStyle(.secondary) }
            ForEach(r.issues) { IssueRow(issue: $0) }
        }
        section("From this Mac's network") { reachRows(blocked) }
        section("Services") {
            ForEach(r.services) { s in
                HStack(spacing: 8) {
                    Circle().fill(s.state == "active" ? Color.green : s.state == "unknown" ? .secondary : .red).frame(width: 7, height: 7)
                    Text(portLabel(s.id)).frame(width: 130, alignment: .leading)
                    Text(serviceText(s)).foregroundStyle(.secondary)
                    Spacer()
                }
                .font(.callout)
            }
        }
        if !r.events.isEmpty {
            section("Server log") {
                ForEach(r.events.reversed().prefix(40)) { e in
                    HStack(spacing: 8) {
                        Text(e.time.formatted(date: .omitted, time: .shortened)).monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        Text(e.text)
                        Spacer()
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func serviceText(_ s: ServiceReport) -> String {
        var t = [s.state == "active" ? String(localized: "running") : s.state == "failed" ? String(localized: "failed") : s.state == "inactive" ? String(localized: "not running") : String(localized: "not known")]
        if s.restarts > 0 { t.append(String(localized: "restarted \(reportTimes(s.restarts))")) }
        if s.failures > 0 { t.append(String(localized: "failed \(reportTimes(s.failures))")) }
        if s.down > 0 { t.append(String(localized: "down for \(reportSpan(s.down))")) }
        return t.joined(separator: clauseSep)
    }

    // MARK: pieces

    @ViewBuilder private func reachRows(_ list: [BlockedPeriod]) -> some View {
        if checks.isEmpty {
            Text("No checks yet. VPN Sync checks every VPN port every 5 minutes while it's open.").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if list.isEmpty {
            Text("No blocked VPN port (checks: \(checks.count)).").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(list) { b in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LucideIcon("shield-alert", size: 13).foregroundStyle(.orange)
                Text(b.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func section<C: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).glassPanel(16)
    }

    private func tile(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 16, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).glassPanel(14)
    }
}

struct IssueRow: View {
    let issue: ReportIssue
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch issue.level {
            case .bad: LucideIcon("octagon-x", size: 13).foregroundStyle(.red).accessibilityLabel("Problem")
            case .warn: LucideIcon("triangle-alert", size: 13).foregroundStyle(.orange).accessibilityLabel("Warning")
            case .info: LucideIcon("circle-dashed", size: 13).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(issue.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let a = issue.advice { Text(a).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

struct VerdictBadge: View {
    let verdict: ReportVerdict
    private var look: (String, Color) {
        switch verdict {
        case .good: return ("circle-check", .green)
        case .unstable: return ("triangle-alert", .orange)
        case .problem: return ("octagon-x", .red)
        case .paused: return ("pause", .orange)
        case .unused: return ("circle-dashed", .secondary)
        }
    }
    var body: some View {
        Label(verdict.label, lucide: look.0, size: 11)
            .labelStyle(TightLabel())
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(look.1)
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(look.1.opacity(0.15), in: Capsule())
    }
}

/// 24 hours as a bar: filled while connected; a striped band below it while a port was blocked.
struct ReportTimeline: View {
    let segments: [ReportSegment]
    let blocked: [BlockedPeriod]
    let from: Date, to: Date
    let height: CGFloat
    @Environment(\.theme) private var t

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.1)).frame(height: height)
                ForEach(segments) { s in
                    let x = pos(s.start, g.size.width)
                    RoundedRectangle(cornerRadius: 3).fill(TrafficColor.online(t.dark).opacity(s.count > 1 ? 0.45 : 1))   // paler while it kept reconnecting
                        .frame(width: max(2, pos(s.end, g.size.width) - x), height: height)
                        .offset(x: x)
                        .help(tip(s))
                }
                ForEach(blocked) { b in
                    let x = pos(b.from, g.size.width)
                    RoundedRectangle(cornerRadius: 2).fill(Color.orange)
                        .frame(width: max(4, pos(b.to, g.size.width) - x), height: 5)
                        .offset(x: x, y: height + 3)
                        .help(b.text)
                }
            }
        }
        .frame(height: blocked.isEmpty ? height : height + 8)
        .accessibilityHidden(true)
    }
    private func pos(_ d: Date, _ w: CGFloat) -> CGFloat {
        let f = d.timeIntervalSince(from) / max(1, to.timeIntervalSince(from))
        return w * CGFloat(min(1, max(0, f)))
    }
    private func tip(_ s: ReportSegment) -> String {
        "\(portLabel(s.vpn)), \(s.start.formatted(date: .omitted, time: .shortened)) – \(s.end.formatted(date: .omitted, time: .shortened))\(clauseSep)\(s.ending)"
    }
}

struct ReportAxis: View {
    let from: Date, to: Date
    var body: some View {
        HStack {
            ForEach(0..<5, id: \.self) { i in
                if i > 0 { Spacer() }
                Text(from.addingTimeInterval(to.timeIntervalSince(from) * Double(i) / 4).formatted(date: .omitted, time: .shortened))
            }
        }
        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
    }
}

struct TimelineLegend: View {
    @Environment(\.theme) private var t
    var body: some View {
        HStack(spacing: 14) {
            item(TrafficColor.online(t.dark), "Connected")
            item(.orange, "A VPN port was probably blocked")
        }
        .font(.caption).foregroundStyle(.secondary)
    }
    private func item(_ c: Color, _ t: LocalizedStringKey) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 12, height: 6); Text(t) }
    }
}
