// The Traffic tab: today's data in a donut, a mirrored speed chart (download above the line,
// upload below), key figures, and devices/protocols ranked by data with split bars.
import SwiftUI
import Charts

/// Download/upload colours (validated categorical slots 1–2, per appearance).
enum TrafficColor {
    // (the website's pair: download blue, upload orange)
    static func down(_ dark: Bool) -> Color { dark ? Color(hex: 0x4A86F5) : Color(hex: 0x3D7CF2) }
    static func up(_ dark: Bool) -> Color { dark ? Color(hex: 0xEE8A3C) : Color(hex: 0xE57B2A) }
    /// Devices online (categorical slot 3, aqua) and server traffic per day (slot 7, violet).
    static func online(_ dark: Bool) -> Color { dark ? Color(hex: 0x199E70) : Color(hex: 0x1BAF7A) }
    static func daily(_ dark: Bool) -> Color { dark ? Color(hex: 0x9085E9) : Color(hex: 0x6250D6) }
}

extension Model {
    var history: [TrafficPoint] { live?.history ?? [] }
    var trafficStats: TrafficStats { live?.stats ?? TrafficStats() }
    var serverTotals: ServerTotals? { live?.serverTotals }
    var serverDaily: [DayTraffic] { (live?.serverDaily.values.map { $0 } ?? []).sorted { $0.day < $1.day } }
    var healthHistory: [HealthPoint] { live?.healthHistory ?? [] }
    var linkQualityHistory: [LinkQualityPoint] { live?.linkQualityHistory ?? [] }
    func deviceHistory(_ name: String) -> [TrafficPoint] { live?.deviceHistory[name] ?? [] }

    private var pinnedSet: Set<String> {
        Set((UserDefaults.standard.string(forKey: "pinned") ?? "").split(separator: "\n").map(String.init))
    }
    func isPinned(_ device: String) -> Bool { pinnedSet.contains("\(server)/\(device)") }
    func togglePin(_ device: String) {
        var p = pinnedSet
        let k = "\(server)/\(device)"
        if p.contains(k) { p.remove(k) } else { p.insert(k) }
        UserDefaults.standard.set(p.sorted().joined(separator: "\n"), forKey: "pinned")
        objectWillChange.send()
    }
}

struct TrafficView: View {
    private enum DataScope: String, CaseIterable { case today, month, session }
    private enum UsageGroup: String, CaseIterable { case devices, people }

    @EnvironmentObject var m: Model
    @Environment(\.theme) private var t
    @AppStorage("rateUnit") private var rateUnit = "bytes"
    @State private var range: Double = 900           // seconds shown in the chart
    @State private var scope: DataScope = .today
    @State private var usageGroup: UsageGroup = .devices
    @State private var selectedDevice: String?
    @State private var hover: TrafficPoint?
    @State private var hoverOnline: TrafficPoint?
    @State private var hoverDay: DayTraffic?

    /// Effective scope: falls back to live session until the server's first usage report arrives.
    private var activeScope: DataScope { m.usage == nil ? .session : scope }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    donut
                    chart
                }
                figures
                AllowanceCard(server: m.server)
                linkQualityCard
                HealthCard()
                UpkeepCard(server: m.server)
                hourlyChart
                HStack(alignment: .top, spacing: 12) {
                    onlineChart
                    dailyChart
                }
                HStack(alignment: .top, spacing: 12) {
                    ranked(title: rankedDeviceTitle, rows: rankedDeviceRows, pinnable: true)
                    ranked(title: "By protocol", rows: m.trafficStats.protocols, pinnable: false)
                        .frame(width: 230)
                }
                usageSection
                TrendsCard(server: m.server)
                SpeedCard(server: m.server)
                exportRow
                Text("Live session speeds and protocol counts start when VPN Sync watches \(m.server). Today, month, server totals, and limits come from the server itself.")
                    .font(.caption).foregroundStyle(.secondary)
                    .id("bottom")
            }
            .padding(2)
        }
        .scrollIndicators(.never)
        .onChange(of: m.server) { selectedDevice = nil }
        .onAppear {   // test hook: VPNSYNC_TRAFFIC_SCROLL=bottom, for screenshots
            if ProcessInfo.processInfo.environment["VPNSYNC_TRAFFIC_SCROLL"] == "bottom" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .onChange(of: m.usage) {   // the usage section arrives later and makes the page taller
            if ProcessInfo.processInfo.environment["VPNSYNC_TRAFFIC_SCROLL"] == "bottom" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        }
    }

    // MARK: donut

    private var donutTotals: (down: Int64, up: Int64, uncounted: Int64, subtitle: LocalizedStringKey) {
        switch activeScope {
        case .today:
            let u = m.usage?.totalUsage ?? DeviceUsage()
            let other = m.serverTotals.map { UsageState.uncountedBytes(serverRx: $0.todayRx, serverTx: $0.todayTx, countedVPN: u.today) } ?? 0
            return (u.todayDown, u.todayUp, other, "today")
        case .month:
            let u = m.usage?.totalUsage ?? DeviceUsage()
            let other = m.serverTotals.map { UsageState.uncountedBytes(serverRx: $0.monthRx, serverTx: $0.monthTx, countedVPN: u.month) } ?? 0
            return (u.monthDown, u.monthUp, other, "this month")
        case .session:
            let c = m.trafficStats.total
            return (c.down, c.up, 0, "live session")
        }
    }

    private var rankedDeviceTitle: LocalizedStringKey {
        switch activeScope {
        case .today: return "By device (today)"
        case .month: return "By device (month)"
        case .session: return "By device"
        }
    }

    private var rankedDeviceRows: [String: ByteCount] {
        switch activeScope {
        case .session:
            return m.trafficStats.devices
        case .today:
            var out: [String: ByteCount] = [:]
            for (n, u) in m.usage?.usage ?? [:] where u.today > 0 {
                out[n] = ByteCount(down: u.todayDown, up: u.todayUp)
            }
            return out
        case .month:
            var out: [String: ByteCount] = [:]
            for (n, u) in m.usage?.usage ?? [:] where u.month > 0 {
                out[n] = ByteCount(down: u.monthDown, up: u.monthUp)
            }
            return out
        }
    }

    private var donut: some View {
        let d = donutTotals
        let grand = d.down + d.up + d.uncounted
        let downEnd = grand > 0 ? Double(d.down) / Double(grand) : 0
        let upEnd = grand > 0 ? Double(d.down + d.up) / Double(grand) : 0
        let gap = 0.004
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("VPN data").font(.system(.callout, design: .rounded).weight(.semibold)).fixedSize()
                Spacer(minLength: 4)
            }
            if m.usage != nil {
                Picker("Scope", selection: $scope) {
                    Text("Today").tag(DataScope.today)
                    Text("Month").tag(DataScope.month)
                    Text("Live").tag(DataScope.session)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.mini)
            }
            ZStack {
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: 12)
                if grand > 0 {
                    if d.down > 0 {
                        Circle().trim(from: 0, to: max(0, downEnd - gap))
                            .stroke(TrafficColor.down(t.dark), style: StrokeStyle(lineWidth: 12, lineCap: .butt))
                            .rotationEffect(.degrees(-90))
                    }
                    if d.up > 0 {
                        Circle().trim(from: min(1, downEnd + gap), to: max(downEnd + gap, upEnd - (d.uncounted > 0 ? gap : 0)))
                            .stroke(TrafficColor.up(t.dark), style: StrokeStyle(lineWidth: 12, lineCap: .butt))
                            .rotationEffect(.degrees(-90))
                    }
                    if d.uncounted > 0 {
                        Circle().trim(from: min(1, upEnd + gap), to: 1)
                            .stroke(TrafficColor.daily(t.dark), style: StrokeStyle(lineWidth: 12, lineCap: .butt))
                            .rotationEffect(.degrees(-90))
                    }
                }
                VStack(spacing: 0) {
                    Text(formatBytes(grand)).font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(d.subtitle).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 114, height: 114)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("VPN data \(formatBytes(grand)): download \(formatBytes(d.down)), upload \(formatBytes(d.up))")
            VStack(alignment: .leading, spacing: 4) {
                legendRow(color: TrafficColor.down(t.dark), label: "Download", value: formatBytes(d.down))
                legendRow(color: TrafficColor.up(t.dark), label: "Upload", value: formatBytes(d.up))
                if d.uncounted > 0 {
                    legendRow(color: TrafficColor.daily(t.dark), label: "Other", value: formatBytes(d.uncounted))
                        .help(m.usage?.uncountedNote ?? String(localized: "Server traffic outside counted VPNs (such as Reality, uncounted add-ons, or system updates)."))
                }
            }
        }
        .padding(14)
        .frame(width: 204)
        .glassPanel(20)
    }

    private func legendRow(color: Color, label: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 12, height: 4)
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).font(.system(.caption, design: .rounded).weight(.medium)).monospacedDigit()
        }
    }

    // MARK: chart

    private var speedSource: [TrafficPoint] {
        if let dev = selectedDevice { return m.deviceHistory(dev) }
        return m.history
    }

    private var visible: [TrafficPoint] {
        guard let last = m.history.last?.time else { return [] }
        return m.history.filter { $0.time >= last.addingTimeInterval(-range) }
    }

    private var visibleSpeed: [TrafficPoint] {
        let src = speedSource
        guard let last = src.last?.time else { return [] }
        let span = selectedDevice == nil ? range : min(range, 900)
        return src.filter { $0.time >= last.addingTimeInterval(-span) }
    }

    private var chart: some View {
        let pts = visibleSpeed
        let span = selectedDevice == nil ? range : min(range, 900)
        let maxV = max(pts.map { max($0.down, $0.up) }.max() ?? 0, 1024)
        let now = pts.last
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Speed").font(.system(.callout, design: .rounded).weight(.semibold)).fixedSize()
                if let dev = selectedDevice {
                    Button { selectedDevice = nil } label: {
                        HStack(spacing: 4) {
                            Text(m.deviceLabel(dev) ?? dev).lineLimit(1)
                            LucideIcon("x", size: 10)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.brandInk)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Color.brandInk.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Show all devices on the Speed chart")
                }
                Spacer()
                Picker("Range", selection: $range) {
                    Text("5 min").tag(300.0); Text("15 min").tag(900.0); Text("1 h").tag(3600.0)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            // legend + live readout (direct labels for the two series); in a narrow window the two stack, so
            // that the card (beside the donut) isn't wider than the window
            let down = legendChip(TrafficColor.down(t.dark), "Download", now.map { formatRate($0.down) } ?? "–")
            let up = legendChip(TrafficColor.up(t.dark), "Upload", now.map { formatRate($0.up) } ?? "–")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { down; up; Spacer(); unitsPicker }
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) { down; up }
                    Spacer(minLength: 8)
                    unitsPicker
                }
            }
            if pts.count < 2 {
                Text(selectedDevice != nil
                     ? String(localized: "No live speed samples for this device yet.")
                     : (m.monitoring ? String(localized: "Collecting speed samples…") : String(localized: "Turn on Live to record speeds.")))
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                Chart {
                    ForEach(pts) { p in
                        AreaMark(x: .value("Time", p.time), y: .value("Speed", p.down), series: .value("Direction", "Download"))
                            .foregroundStyle(TrafficColor.down(t.dark).opacity(0.22))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.time), y: .value("Speed", p.down), series: .value("Direction", "Download"))
                            .foregroundStyle(TrafficColor.down(t.dark))
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.monotone)
                        AreaMark(x: .value("Time", p.time), y: .value("Speed", -p.up), series: .value("Direction", "Upload"))
                            .foregroundStyle(TrafficColor.up(t.dark).opacity(0.22))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.time), y: .value("Speed", -p.up), series: .value("Direction", "Upload"))
                            .foregroundStyle(TrafficColor.up(t.dark))
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.monotone)
                    }
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.primary.opacity(0.25)).lineStyle(StrokeStyle(lineWidth: 1))
                    if let h = hover {
                        RuleMark(x: .value("Time", h.time))
                            .foregroundStyle(Color.primary.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                            .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h.time.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
                                    legendRow(color: TrafficColor.down(t.dark), label: "Download", value: formatRate(h.down))
                                    legendRow(color: TrafficColor.up(t.dark), label: "Upload", value: formatRate(h.up))
                                }
                                .padding(8)
                                .frame(width: 170)
                                .glassPanel(10)
                            }
                    }
                }
                .chartYScale(domain: -maxV * 1.1 ... maxV * 1.1)
                .chartXScale(domain: (pts.last!.time.addingTimeInterval(-span))...pts.last!.time)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [-maxV, -maxV / 2, 0, maxV / 2, maxV]) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(formatRate(abs(d))).font(.caption2) } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
                        AxisValueLabel(format: .dateTime.hour().minute()).font(.caption2)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let loc):
                                    guard let plot = proxy.plotFrame else { return }
                                    let x = loc.x - geo[plot].origin.x
                                    if let date: Date = proxy.value(atX: x) {
                                        hover = pts.min { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }
                                    }
                                case .ended: hover = nil
                                }
                            }
                    }
                }
                .frame(minHeight: 150)
                .accessibilityLabel("Speed over the last \(Int(range / 60)) minutes. Download above the line, upload below.")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .glassPanel(20)
    }

    private var unitsPicker: some View {
        Picker("Units", selection: $rateUnit) { Text("MB/s").tag("bytes"); Text("Mbit/s").tag("bits") }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .controlSize(.small)
            .help("Show speeds in bytes or bits per second")
    }

    private func legendChip(_ color: Color, _ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(color).frame(width: 12, height: 4)
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.caption, design: .rounded).weight(.semibold)).monospacedDigit()
        }
        .fixedSize()
    }

    // MARK: link quality & blocked-port fix

    @ViewBuilder private var linkQualityCard: some View {
        let q = m.linkQualityHistory
        let reach = m.reach[m.server]
        let blocked = (reach?.silent ?? []).filter { !m.reachStopped(m.server, $0.vpn) }
        if !q.isEmpty || reach != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Link quality").font(.system(.callout, design: .rounded).weight(.semibold))
                    Spacer()
                    if let ms = reach?.bestLatencyMs {
                        Text("\(ms) ms").font(.caption.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    if let last = q.last {
                        let color: Color = last.retransmitPct >= 3 ? .red : last.retransmitPct >= 1 ? .orange : .green
                        Text(String(format: NSLocalizedString("%.1f%% retransmits", comment: "link quality"), last.retransmitPct))
                            .font(.caption.weight(.semibold)).foregroundStyle(color).monospacedDigit()
                    }
                }
                if q.count >= 2 {
                    let top = max(q.map(\.retransmitPct).max() ?? 1, 5)
                    let lastPct = q.last?.retransmitPct ?? 0
                    let tint: Color = lastPct >= 3 ? .red : lastPct >= 1 ? .orange : .green
                    Chart {
                        ForEach(q) { p in
                            AreaMark(x: .value("Time", p.time), y: .value("Retransmits", p.retransmitPct))
                                .foregroundStyle(tint.opacity(0.18)).interpolationMethod(.monotone)
                            LineMark(x: .value("Time", p.time), y: .value("Retransmits", p.retransmitPct))
                                .foregroundStyle(tint).lineStyle(StrokeStyle(lineWidth: 1.5)).interpolationMethod(.monotone)
                        }
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: [0, top]) { v in
                            AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                            AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))%").font(.caption2) } }
                        }
                    }
                    .chartYScale(domain: 0...top)
                    .frame(height: 54)
                    .help("Kernel TCP segment retransmission rate on \(m.server) over the last 15 minutes. Above 3% usually indicates ISP congestion or throttling.")
                }
                if !blocked.isEmpty {
                    let names = ListFormatter.localizedString(byJoining: blocked.map { "\(portLabel($0.vpn)) \($0.proto.uppercased()) \($0.port)" })
                    HStack(spacing: 10) {
                        LucideIcon("triangle-alert", size: 14).foregroundStyle(.orange)
                        Text("Blocked on this network: \(names).")
                            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Change Ports…") { m.portsTarget = PortsTarget(server: m.server) }
                            .glassButton().disabled(m.busy)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(20)
        }
    }

    // MARK: hourly traffic (24h peak-hour chart)

    @ViewBuilder private var hourlyChart: some View {
        if let u = m.usage, !u.hourly.isEmpty {
            let series = u.hourlySeries
            let peak = series.max { $0.total < $1.total }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Traffic by hour (today)").font(.system(.callout, design: .rounded).weight(.semibold))
                    Spacer()
                    if let p = peak, p.total > 0 {
                        Text("Peak \(p.label): \(formatBytes(p.total))")
                            .font(.system(.caption, design: .rounded).weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Chart {
                    ForEach(series) { h in
                        BarMark(x: .value("Hour", h.hour), y: .value("Data", Double(h.down)))
                            .foregroundStyle(TrafficColor.down(t.dark).opacity(0.85))
                        BarMark(x: .value("Hour", h.hour), y: .value("Data", Double(h.up)))
                            .foregroundStyle(TrafficColor.up(t.dark).opacity(0.85))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
                    }
                }
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis {
                    AxisMarks(values: [0, 6, 12, 18, 23]) { v in
                        AxisValueLabel { if let h = v.as(Int.self) { Text(String(format: "%02d:00", h)).font(.caption2) } }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: byteTicks(Double(series.map(\.total).max() ?? 0))) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel { if let b = v.as(Double.self) { Text(formatBytes(Int64(b))).font(.caption2) } }
                    }
                }
                .frame(height: 96)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(20)
        }
    }

    // MARK: CSV / JSON export

    private var exportRow: some View {
        HStack(spacing: 10) {
            Text("Export traffic & usage report").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Export CSV…") { saveExport(json: false) }.glassButton()
            Button("Export JSON…") { saveExport(json: true) }.glassButton()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassPanel(16)
    }

    private func saveExport(json: Bool) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(m.server)-traffic-\(TrafficStats.today()).\(json ? "json" : "csv")"
        guard p.runModal() == .OK, let url = p.url else { return }
        let content = json
            ? TrafficExport.json(server: m.server, days: m.serverDaily, usage: m.usage)
            : TrafficExport.csv(server: m.server, days: m.serverDaily, usage: m.usage)
        try? content.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: devices online

    private var onlineChart: some View {
        let pts = visible
        let now = pts.last
        let top = max(pts.map(\.online).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Devices online").font(.system(.callout, design: .rounded).weight(.semibold))
                Spacer()
                Text(now.map { String(localized: "\($0.online) now") } ?? "–")
                    .font(.system(.caption, design: .rounded).weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if pts.count < 2 {
                Text("Collecting…").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 110)
            } else {
                Chart {
                    ForEach(pts) { p in
                        AreaMark(x: .value("Time", p.time), y: .value("Devices", p.online))
                            .foregroundStyle(TrafficColor.online(t.dark).opacity(0.22))
                            .interpolationMethod(.stepEnd)
                        LineMark(x: .value("Time", p.time), y: .value("Devices", p.online))
                            .foregroundStyle(TrafficColor.online(t.dark))
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.stepEnd)
                    }
                    if let h = hoverOnline {
                        RuleMark(x: .value("Time", h.time))
                            .foregroundStyle(Color.primary.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: 1))
                            .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                                Text("\(h.time.formatted(date: .omitted, time: .shortened)): \(h.online) online")
                                    .font(.caption).padding(6).glassPanel(8)
                            }
                    }
                }
                .chartXScale(domain: (pts.last!.time.addingTimeInterval(-range))...pts.last!.time)
                .chartYScale(domain: 0...(Double(top) + 0.5))
                .chartYAxis {
                    AxisMarks(position: .leading, values: Array(stride(from: 0, through: top, by: max(1, top / 3)))) { _ in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel().font(.caption2)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                        AxisValueLabel(format: .dateTime.hour().minute()).font(.caption2)
                    }
                }
                .chartOverlay { proxy in hoverLayer(proxy) { date in
                    hoverOnline = date.flatMap { d in pts.min { abs($0.time.timeIntervalSince(d)) < abs($1.time.timeIntervalSince(d)) } }
                } }
                .frame(height: 110)
                .accessibilityLabel("Devices online over the last \(Int(range / 60)) minutes, \(now?.online ?? 0) now")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .glassPanel(20)
    }

    // MARK: server traffic per day

    private var dailyChart: some View {
        let days = m.serverDaily
        let today = TrafficStats.today()
        let allowance = m.allowances[m.server]
        let budget = (allowance != nil && !(allowance!.outOnly)) ? allowance!.dailyBudget : nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Server traffic per day").font(.system(.callout, design: .rounded).weight(.semibold))
                Spacer()
                if let d = hoverDay ?? days.last {
                    let dayLabel = d.day == today ? String(localized: "Today") : d.date.formatted(.dateTime.month(.abbreviated).day())
                    Text("\(dayLabel): \(formatBytes(d.total))")
                        .font(.system(.caption, design: .rounded).weight(.semibold)).monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            if let d = hoverDay ?? days.last {
                HStack(spacing: 10) {
                    Text("In \(formatBytes(d.rx))").font(.caption2).foregroundStyle(TrafficColor.down(t.dark)).monospacedDigit()
                    Text("Out \(formatBytes(d.tx))").font(.caption2).foregroundStyle(TrafficColor.up(t.dark)).monospacedDigit()
                    Spacer()
                    if let budget {
                        Text("Pace \(formatBytes(Int64(budget)))/day").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            if days.isEmpty {
                Text("Builds up day by day from the server's own counter.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 110)
            } else {
                Chart {
                    ForEach(days) { d in
                        let dim: Double = hoverDay == nil || hoverDay == d ? 0.9 : 0.4
                        BarMark(x: .value("Day", d.date, unit: .day), y: .value("Traffic", Double(d.rx)), width: .ratio(0.7))
                            .foregroundStyle(TrafficColor.down(t.dark).opacity(dim))
                        BarMark(x: .value("Day", d.date, unit: .day), y: .value("Traffic", Double(d.tx)), width: .ratio(0.7))
                            .foregroundStyle(TrafficColor.up(t.dark).opacity(dim))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                    }
                    if let budget, budget > 0 {
                        RuleMark(y: .value("Pace", budget))
                            .foregroundStyle(Color.secondary.opacity(0.65))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartXScale(domain: Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: Date()))!
                             ... Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!)
                .chartYAxis {
                    AxisMarks(position: .leading, values: byteTicks(max(days.map { Double($0.rx + $0.tx) }.max() ?? 0, budget ?? 0))) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel { if let b = v.as(Double.self) { Text(formatBytes(Int64(b))).font(.caption2) } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(.caption2)
                    }
                }
                .chartOverlay { proxy in hoverLayer(proxy) { date in
                    guard let date else { hoverDay = nil; return }
                    let key = TrafficStats.dayString(date)
                    hoverDay = days.first { $0.day == key }
                } }
                .frame(height: 110)
                .help(hoverDay.map { String(localized: "In \(formatBytes($0.rx)), out \(formatBytes($0.tx))") } ?? String(localized: "All network traffic of the server per day, counted by vnstat"))
                .accessibilityLabel("Server traffic per day for the last 30 days")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .glassPanel(20)
    }

    /// Hover tracking over a chart: reports the date under the pointer (nil when it leaves).
    private func hoverLayer(_ proxy: ChartProxy, _ onDate: @escaping (Date?) -> Void) -> some View {
        GeometryReader { geo in
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        guard let plot = proxy.plotFrame else { return }
                        onDate(proxy.value(atX: loc.x - geo[plot].origin.x))
                    case .ended: onDate(nil)
                    }
                }
        }
    }

    // MARK: sparkline

    @ViewBuilder private func sparkline(_ name: String) -> some View {
        Sparkline(history: m.deviceHistory(name), name: name)
    }

    // MARK: figures

    private var figures: some View {
        let s = m.trafficStats
        return HStack(spacing: 10) {
            figure("Peak speed today", formatRate(s.peakDown), "download")
            figure("Connections today", "\(s.connections)", s.connections == 1 ? "connect" : "connects")
            figure("Most online at once", "\(s.maxOnline)", s.maxOnline == 1 ? "device" : "devices")
            if let st = m.serverTotals {
                figure("Server this month", formatBytes(st.monthRx + st.monthTx), "today \(formatBytes(st.todayRx + st.todayTx))")
                    .help("All network traffic of \(m.server) (\(st.iface)), counted by vnstat: in \(formatBytes(st.monthRx)), out \(formatBytes(st.monthTx)) this month")
            } else {
                figure("Server this month", "–", "counting starts after a few minutes")
            }
        }
    }

    private func figure(_ title: LocalizedStringKey, _ value: String, _ note: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(note).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(16)
    }

    // MARK: usage and limits (counted by the server every minute)

    /// Devices with usage this month, a limit or a pause: paused first, then by this month's data.
    private var usageRows: [(name: String, usage: DeviceUsage)] {
        guard let u = m.usage else { return [] }
        let names = Set(u.usage.filter { $0.value.month > 0 }.keys).union(u.limits.keys).union(u.paused.keys)
        return names.map { ($0, u.usage[$0] ?? DeviceUsage()) }.sorted { a, b in
            let pa = u.paused[a.name] != nil, pb = u.paused[b.name] != nil
            if pa != pb { return pa }
            if a.usage.month != b.usage.month { return a.usage.month > b.usage.month }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private var usageSection: some View {
        let rows = usageRows
        let hasPeople = !(m.usage?.people.isEmpty ?? true)
        let showPeople = hasPeople && usageGroup == .people
        let peopleRows = showPeople ? (m.usage?.personRows(byMonth: true) ?? []) : []
        let top = max(showPeople ? (peopleRows.map(\.usage.month).max() ?? 1) : (rows.map(\.usage.month).max() ?? 1), 1)
        let monthTotal = rows.reduce(Int64(0)) { $0 + $1.usage.month }
        let limited = m.usage?.limits.count ?? 0, paused = m.usage?.paused.count ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text("Usage and limits").font(.system(.callout, design: .rounded).weight(.semibold))
                if hasPeople {
                    Picker("Group", selection: $usageGroup) {
                        Text("Devices").tag(UsageGroup.devices)
                        Text("People").tag(UsageGroup.people)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                }
                Spacer()
                if m.usage != nil {
                    let limitText = limited == 1 ? String(localized: "\(limited) limit") : String(localized: "\(limited) limits")
                    let monthText = String(localized: "\(formatBytes(monthTotal)) this month, \(limitText)")
                    Text(paused > 0 ? String(localized: "\(monthText), \(paused) paused") : monthText)
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if m.usage == nil {
                Text(m.monitoring ? "Waiting for \(m.server)'s usage report. If it doesn't arrive, run Set Up for \(m.server) to install usage tracking."
                                  : "Turn on Live to see each device's data and limits.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if rows.isEmpty {
                Text("No data counted this month yet. Set a limit from a device's menu on the Devices tab.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if showPeople {
                ForEach(peopleRows) { row in personUsageRow(row, top: top) }
            } else {
                ForEach(rows, id: \.name) { row in usageRow(row.name, row.usage, top: top) }
            }
            if !rows.isEmpty {
                HStack(spacing: 14) {
                    legendDot(TrafficColor.down(t.dark), "Download this month")
                    legendDot(TrafficColor.up(t.dark), "Upload this month")
                }
                .padding(.top, 2)
            }
            if let note = m.usage?.uncountedNote {
                Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
    }

    private func personUsageRow(_ row: UsageState.PersonUsageRow, top: Int64) -> some View {
        let label = row.name ?? String(localized: "Other devices")
        let countText = row.deviceCount == 1 ? String(localized: "1 device") : String(localized: "\(row.deviceCount) devices")
        return HStack(alignment: .top, spacing: 10) {
            LucideIcon(row.name == nil ? "smartphone" : "user", size: 14)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.07), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(label).font(.system(size: 13, weight: .medium))
                    Text(countText).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(formatBytes(row.usage.today)) today").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Text(formatBytes(row.usage.month)).font(.system(.caption, design: .rounded).weight(.medium)).monospacedDigit()
                        .frame(minWidth: 62, alignment: .trailing)
                }
                splitBar(ByteCount(down: row.usage.monthDown, up: row.usage.monthUp), top: top)
                if let limit = row.limit, let (f, text) = limit.tightest(row.usage) {
                    HStack(spacing: 8) {
                        UsageMeter(fraction: f, width: 70)
                        Text(f >= 1 ? String(localized: "\(text), reached") : limit.pauses ? String(localized: "\(text), pauses at 100%") : String(localized: "\(text), alerts only"))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                }
            }
        }
        .help("This month: download \(formatBytes(row.usage.monthDown)), upload \(formatBytes(row.usage.monthUp)). Today: \(formatBytes(row.usage.today)).")
    }

    private func usageRow(_ name: String, _ u: DeviceUsage, top: Int64) -> some View {
        let limit = m.usageLimit(name), pause = m.pauseInfo(name)
        let isSelected = selectedDevice == name
        return HStack(alignment: .top, spacing: 10) {
            DeviceAvatar(name: name, online: m.lastSnapshot == nil ? nil : m.isOnline(name), size: 24, kind: m.deviceKind(name))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    DeviceTitle(name: name, label: m.deviceLabel(name), size: 13, weight: .medium)
                    if let pause { PausedBadge(info: pause) }
                    Spacer()
                    Text("\(formatBytes(u.today)) today").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Text(formatBytes(u.month)).font(.system(.caption, design: .rounded).weight(.medium)).monospacedDigit()
                        .frame(minWidth: 62, alignment: .trailing)
                }
                splitBar(ByteCount(down: u.monthDown, up: u.monthUp), top: top)
                if let limit, let (f, text) = limit.tightest(u) {
                    HStack(spacing: 8) {
                        UsageMeter(fraction: f, width: 70)
                        Text(f >= 1 ? String(localized: "\(text), reached") : limit.pauses ? String(localized: "\(text), pauses at 100%") : String(localized: "\(text), alerts only"))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                }
            }
            Menu { LimitMenuItems(m: m, server: m.server, name: name) } label: {
                LucideIcon("ellipsis", size: 13, label: String(localized: "Limit options for \(name)")).foregroundStyle(.secondary).frame(width: 20, height: 20)
            }
            .fullLabelMenu()
            .disabled(m.busy)
            .accessibilityLabel("Limit options for \(name)")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(isSelected ? Color.brandInk.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { selectedDevice = isSelected ? nil : name }
        .help("This month: download \(formatBytes(u.monthDown)), upload \(formatBytes(u.monthUp)). Today: \(formatBytes(u.today)). Click to filter Speed.")
    }

    private func legendDot(_ c: Color, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(c).frame(width: 10, height: 5)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: ranked lists

    private func ranked(title: LocalizedStringKey, rows: [String: ByteCount], pinnable: Bool) -> some View {
        let sorted = rows.sorted { a, b in
            let pa = pinnable && m.isPinned(a.key), pb = pinnable && m.isPinned(b.key)
            if pa != pb { return pa }
            return a.value.total > b.value.total
        }
        let top = max(sorted.map(\.value.total).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(.callout, design: .rounded).weight(.semibold))
            if sorted.isEmpty {
                Text("No traffic counted yet today.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(sorted, id: \.key) { row in
                let isSelected = pinnable && selectedDevice == row.key
                HStack(spacing: 10) {
                    if pinnable {
                        Button { m.togglePin(row.key) } label: {
                            LucideIcon("star", size: 13).foregroundStyle(m.isPinned(row.key) ? Color.yellow : Color.secondary.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .help(m.isPinned(row.key) ? "Unpin" : "Pin to the top")
                        .accessibilityLabel(m.isPinned(row.key) ? "Unpin \(row.key)" : "Pin \(row.key)")
                        DeviceAvatar(name: row.key, online: nil, size: 24, kind: m.deviceKind(row.key))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            DeviceTitle(name: row.key, label: pinnable ? m.deviceLabel(row.key) : nil, size: 13, weight: .medium)
                            Spacer()
                            if pinnable { sparkline(row.key) }
                            Text(formatBytes(row.value.total)).font(.system(.caption, design: .rounded).weight(.medium)).monospacedDigit()
                        }
                        splitBar(row.value, top: top)
                    }
                }
                .padding(.horizontal, pinnable ? 6 : 0).padding(.vertical, pinnable ? 3 : 0)
                .background(isSelected ? Color.brandInk.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { if pinnable { selectedDevice = isSelected ? nil : row.key } }
                .help(pinnable
                      ? String(localized: "Download \(formatBytes(row.value.down)), upload \(formatBytes(row.value.up)). Click to filter Speed.")
                      : String(localized: "Download \(formatBytes(row.value.down)), upload \(formatBytes(row.value.up))"))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
    }

    /// Bar length = share of the top row; split into download then upload with a 2 px gap.
    private func splitBar(_ c: ByteCount, top: Int64) -> some View {
        GeometryReader { g in
            let w = g.size.width * CGFloat(Double(c.total) / Double(top))
            let dw = c.total > 0 ? w * CGFloat(Double(c.down) / Double(c.total)) : 0
            HStack(spacing: 2) {
                if c.down > 0 { Capsule().fill(TrafficColor.down(t.dark)).frame(width: max(dw - 1, 3)) }
                if c.up > 0 { Capsule().fill(TrafficColor.up(t.dark)).frame(width: max(w - dw - 1, 3)) }
            }
        }
        .frame(height: 5)
    }
}

/// A device's speed over the last 15 minutes, mirrored like the main chart: download (blue)
/// above a faint centre line, upload (orange) below, on one scale. Used in the Traffic tab and
/// the menu bar panel.
struct Sparkline: View {
    @Environment(\.theme) private var t
    let history: [TrafficPoint]
    let name: String
    var width: CGFloat = 70
    var height: CGFloat = 22

    var body: some View {
        if history.count >= 2 && !history.contains(where: { $0.down > 0 || $0.up > 0 }) {
            // connected but no traffic in the window: say so instead of drawing flat lines
            Text("idle").font(.caption2).foregroundStyle(.tertiary)
                .frame(width: width, height: height)
                .help("No traffic in the last 15 minutes")
        } else if history.count >= 2 {
            let top = max(history.map { max($0.down, $0.up) }.max() ?? 1, 1)
            Chart {
                ForEach(history) { p in
                    LineMark(x: .value("Time", p.time), y: .value("Speed", p.down), series: .value("Direction", "Download"))
                        .foregroundStyle(TrafficColor.down(t.dark))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Time", p.time), y: .value("Speed", -p.up), series: .value("Direction", "Upload"))
                        .foregroundStyle(TrafficColor.up(t.dark))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .interpolationMethod(.monotone)
                }
                RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.primary.opacity(0.15)).lineStyle(StrokeStyle(lineWidth: 0.5))
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: -top...top)
            .frame(width: width, height: height)
            .help(helpText)
            .accessibilityLabel("Speed of \(name), last 15 minutes: download above the line, upload below")
        }
    }

    private var helpText: String {
        let d = history.map(\.down).max() ?? 0, u = history.map(\.up).max() ?? 0
        return String(localized: "Last 15 minutes. Download (blue, above) peak \(formatRate(d)); upload (orange, below) peak \(formatRate(u)).")
    }
}
