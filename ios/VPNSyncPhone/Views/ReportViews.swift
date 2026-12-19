// The 24-hour connection report: every device on a server, and one device in detail. The server
// records and analyses (vpn-report); this adds the blocking checks this iPhone made and, with a
// Lightsail key, ports its firewall closes.
import SwiftUI

extension Store {
    func reachLog(_ name: String) -> ReachLog {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("reach")
        return ReachLog(file: dir.appendingPathComponent(ReachLog.safeFileName(name) + ".tsv"))
    }

    func loadReport(_ name: String, ports: [ServerPort], hours: Int = 24) async throws -> ConnectionReport {
        let text: String
        do { text = try await tool(name, "/usr/local/sbin/vpn-report show --hours \(hours)", timeout: 60) }
        catch {
            // sudo or the shell says so when the tool isn't there
            if error.localizedDescription.localizedCaseInsensitiveContains("not found") || error.localizedDescription.contains("No such file") {
                throw StoreError.failed(String(localized: "\(name)'s server tools are older than this app. On the Mac, open Set Up… for \(name) to update them."))
            }
            throw error
        }
        guard var r = ConnectionReport.parse(text) else { throw StoreError.failed(String(localized: "The report couldn't be read.")) }
        if let c = cloud(name), let fws = try? await c.firewalls() {
            for p in ports where p.vpn != "ssh" && p.vpn != "ssh2" && FirewallPlan.isClosed(p, in: fws) {
                // (a rule the owner narrowed to some sources is theirs, not a closed port: the Mac's report doesn't count it either)
                if case .restricted = FirewallPlan.opening(p, in: fws) { continue }
                r.issues.insert(ReportIssue(level: .bad, code: "fwclosed", values: [p.vpn, p.proto, p.portText]), at: 0)
            }
        }
        return r
    }
}

@MainActor
final class ReportLoader: ObservableObject {
    @Published var report: ConnectionReport?
    @Published var error: String?
    @Published var loading = false
    @Published var checks: [ReachLog.Check] = []

    func load(_ store: Store, _ server: String, ports: [ServerPort], hours: Int = 24) async {
        loading = true; defer { loading = false }
        do { report = try await store.loadReport(server, ports: ports, hours: hours); error = nil }
        catch { if !Task.isCancelled, report == nil { self.error = error.localizedDescription } }
        checks = store.demo ? DemoReport.checks(server) : store.reachLog(server).checks(since: Date().addingTimeInterval(-Double(hours) * 3600))
    }
}

/// Every device on a server.
struct ServerReportSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var live: ServerLive
    @StateObject private var loader = ReportLoader()
    @State private var hours = 24

    private var title: String {
        switch hours {
        case 24: return String(localized: "Last 24 Hours")
        case 72: return String(localized: "Last 3 Days")
        default: return String(localized: "Last 7 Days")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        Picker("Range", selection: $hours) {
                            Text("24 hours").tag(24)
                            Text("3 days").tag(72)
                            Text("7 days").tag(168)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    }
                    if let r = loader.report {
                        Section("Devices") {
                            ForEach(r.devices) { d in
                                NavigationLink { DeviceReportView(server: server, name: d.name, loader: loader) } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack { Text(live.title(d.name)).font(.body.weight(.medium)); Spacer(); VerdictBadge(verdict: d.verdict) }
                                        ReportTimeline(segments: d.segments, blocked: [], from: r.from, to: r.now, height: 10)
                                        Text(d.summary).font(.caption).foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 2)
                                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                                }
                            }
                        }
                        Section("What happened") {
                            if r.issues.isEmpty { Text("Nothing unusual.").foregroundStyle(.secondary) }
                            ForEach(r.issues) { IssueRow(issue: $0) }
                        }
                        ReachSection(blocked: ReachLog.blocked(loader.checks), checks: loader.checks.count)
                        Section("Services") {
                            ForEach(r.services) { s in
                                HStack {
                                    StatusDot(color: s.state == "active" ? Palette.online : s.state == "unknown" ? .secondary : .red, on: s.state == "active")
                                    Text(portLabel(s.id))
                                    Spacer()
                                    Text(s.text).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else if let e = loader.error {
                        Text(e).foregroundStyle(.secondary)
                    } else {
                        HStack { ProgressView(); Text("Reading \(server)'s last 24 hours…").foregroundStyle(.secondary) }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if let r = loader.report {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: r.text(server: server, device: nil, blocked: ReachLog.blocked(loader.checks), checked: loader.checks.count))
                    }
                }
            }
            .refreshable { await loader.load(store, server, ports: live.ports, hours: hours) }
        }
        .task(id: hours) { await loader.load(store, server, ports: live.ports, hours: hours) }
    }
}

/// One device.
struct DeviceReportView: View {
    let server: String
    let name: String
    @ObservedObject var loader: ReportLoader

    var body: some View {
        List {
            Group {
                if let r = loader.report, let d = r.devices.first(where: { $0.name == name }) {
                    let blocked = ReachLog.blocked(loader.checks).filter { d.vpns.isEmpty || d.vpns.contains($0.vpn) }
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack { VerdictBadge(verdict: d.verdict); Spacer() }
                            ReportTimeline(segments: d.segments, blocked: blocked, from: r.from, to: r.now, height: 20)
                            ReportAxis(from: r.from, to: r.now)
                            Text(d.summary).font(.subheadline)
                        }
                        .padding(.vertical, 4)
                        if d.longestOffline > 0 { LabeledContent("Longest offline", value: reportSpan(d.longestOffline)) }
                        if d.interruptions > 0 { LabeledContent("Interruptions", value: "\(d.interruptions)") }
                        if d.networks > 0 { LabeledContent("Networks used", value: "\(d.networks)") }
                    }
                    if !d.reasons.isEmpty {
                        Section("Why it dropped") {
                            ForEach(d.reasons, id: \.code) { x in LabeledContent(reportReason(x.code), value: "\(x.count)") }
                        }
                    }
                    Section("What happened") {
                        let issues = d.issues + r.serverIssues(for: d)
                        if issues.isEmpty { Text("Nothing unusual.").foregroundStyle(.secondary) }
                        ForEach(issues) { IssueRow(issue: $0) }
                    }
                    ReachSection(blocked: blocked, checks: loader.checks.count)
                    Section {
                        if d.segments.isEmpty { Text("None in this time.").foregroundStyle(.secondary) }
                        ForEach(d.segments.reversed()) { s in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(s.times).monospacedDigit()
                                    Spacer()
                                    Text(portLabel(s.vpn)).foregroundStyle(.secondary)
                                }
                                .font(.subheadline)
                                Text(verbatim: "\(reportSpan(s.end.timeIntervalSince(s.start)))\(clauseSep)\(s.ending)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } header: { Text("Connections") } footer: {
                        Text("A WireGuard or AmneziaWG device counts as connected until 3 minutes after its last handshake, and neither gives a reason when it stops. Reality only shows while it's in use. The other add-on VPNs aren't recorded.")
                    }
                } else if let e = loader.error {
                    Text(e).foregroundStyle(.secondary)
                } else if loader.report != nil {
                    Text("\(name) has no record yet.").foregroundStyle(.secondary)
                } else {
                    HStack { ProgressView(); Text("Reading \(server)'s last 24 hours…").foregroundStyle(.secondary) }
                }
            }
            .listRowBackground(Dusk.panel)
        }
        .duskList()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let r = loader.report, let d = r.devices.first(where: { $0.name == name }) {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: r.text(server: server, device: d, blocked: ReachLog.blocked(loader.checks), checked: loader.checks.count))
                }
            }
        }
    }
}

/// On a device's page: its verdict and timeline, and the way into the report.
struct DeviceReportSection: View {
    @EnvironmentObject var store: Store
    let server: String
    let name: String
    @ObservedObject var live: ServerLive
    @StateObject private var loader = ReportLoader()

    var body: some View {
        Section("Last 24 Hours") {
            if let r = loader.report, let d = r.devices.first(where: { $0.name == name }) {
                NavigationLink { DeviceReportView(server: server, name: name, loader: loader) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        VerdictBadge(verdict: d.verdict)
                        ReportTimeline(segments: d.segments, blocked: [], from: r.from, to: r.now, height: 12)
                        Text(d.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            } else if let e = loader.error {
                Text(e).font(.footnote).foregroundStyle(.secondary)
            } else if loader.report != nil {
                Text("\(name) has no record yet.").foregroundStyle(.secondary)
            } else {
                HStack { ProgressView(); Text("Reading…").foregroundStyle(.secondary) }
            }
        }
        .task { await loader.load(store, server, ports: live.ports) }
    }
}

struct ReachSection: View {
    let blocked: [BlockedPeriod]
    let checks: Int
    var body: some View {
        Section {
            if checks == 0 { Text("No checks yet.").foregroundStyle(.secondary) }
            else if blocked.isEmpty { Text("No blocked VPN port (checks: \(checks)).").foregroundStyle(.secondary) }
            ForEach(blocked) { b in Label(b.text, systemImage: "exclamationmark.shield").foregroundStyle(.orange).font(.subheadline) }
        } header: { Text("From this iPhone's network") } footer: {
            Text("This iPhone checks when you open a server. The Mac checks every 5 minutes.")
        }
    }
}

struct IssueRow: View {
    let issue: ReportIssue
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.text).font(.subheadline)
                if let a = issue.advice { Text(a).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: {
            if let said = issue.mark.spoken {
                Image(systemName: issue.mark.icon).foregroundStyle(issue.mark.color).accessibilityLabel(said)
            } else {
                Image(systemName: issue.mark.icon).foregroundStyle(issue.mark.color)
            }
        }
    }
}

extension ReportMark {
    var icon: String {
        switch self {
        case .good: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .problem: return "xmark.octagon.fill"
        case .paused: return "pause.fill"
        case .unused: return "circle.dashed"
        case .info: return "info.circle"
        }
    }
    var color: Color {
        switch self {
        case .good: return Palette.online
        case .warning, .paused: return .orange
        case .problem: return .red
        case .unused, .info: return .secondary
        }
    }
}

struct VerdictBadge: View {
    let verdict: ReportVerdict
    var body: some View {
        HStack(spacing: 4) { Image(systemName: verdict.mark.icon); Text(verdict.label) }     // a Label in a List spreads out
            .font(.caption.weight(.semibold)).foregroundStyle(verdict.mark.color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(verdict.mark.color.opacity(0.15), in: Capsule())
    }
}

/// 24 hours as a bar: filled while connected; a band below it while a port was blocked.
struct ReportTimeline: View {
    let segments: [ReportSegment]
    let blocked: [BlockedPeriod]
    let from: Date, to: Date
    let height: CGFloat

    var body: some View {
        GeometryReader { g in
            let scale = TimelineScale(from: from, to: to, width: g.size.width)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.1)).frame(height: height)
                ForEach(segments) { s in
                    let p = scale.span(s)
                    RoundedRectangle(cornerRadius: 3).fill(Palette.online.opacity(TimelineScale.opacity(s)))
                        .frame(width: p.width, height: height).offset(x: p.x)
                }
                ForEach(blocked) { b in
                    let p = scale.span(b)
                    RoundedRectangle(cornerRadius: 2).fill(Color.orange)
                        .frame(width: p.width, height: 5).offset(x: p.x, y: height + 3)
                }
            }
        }
        .frame(height: blocked.isEmpty ? height : height + 8)
        .accessibilityHidden(true)
    }
}

struct ReportAxis: View {
    let from: Date, to: Date
    var body: some View {
        let all = TimelineScale.axis(from: from, to: to)
        // every other time when all five don't fit on a line
        ViewThatFits(in: .horizontal) {
            row(all)
            row(all.enumerated().filter { $0.offset % 2 == 0 }.map(\.element))
        }
        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
    }
    private func row(_ times: [String]) -> some View {
        HStack {
            ForEach(Array(times.enumerated()), id: \.offset) { i, time in
                if i > 0 { Spacer(minLength: 6) }
                Text(time).lineLimit(1).fixedSize()
            }
        }
    }
}
