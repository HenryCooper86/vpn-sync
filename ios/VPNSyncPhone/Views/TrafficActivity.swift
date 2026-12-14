// Traffic (speed, data this month per device, the server per day) and Activity (connects,
// disconnects and limit events while the app is open).
import SwiftUI
import Charts

struct TrafficSection: View {
    private enum Period: String, CaseIterable { case today, month }
    private enum GroupMode: String, CaseIterable { case devices, people }

    @EnvironmentObject var store: Store
    @ObservedObject var live: ServerLive
    @State private var period: Period = .month
    @State private var groupMode: GroupMode = .devices
    @State private var selectedDevice: String?
    @State private var selectedDay: Date?

    var body: some View {
        VStack(spacing: 14) {
            speed
            linkQualityCard
            if let t = live.totals { totalsCard(t) }
            hourlyCard
            perDevice
            TrendsCard(live: live)
            if !live.days.isEmpty { perDay }
            exportCard
        }
        .onChange(of: live.name) { selectedDevice = nil; selectedDay = nil }
    }

    private var speedPoints: [TrafficPoint] {
        if let dev = selectedDevice { return live.deviceHistory[dev] ?? [] }
        return live.history
    }

    private var speed: some View {
        let pts = speedPoints
        let last = pts.last
        let top = max(pts.map { max($0.down, $0.up) }.max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Speed").font(.headline)
                if let dev = selectedDevice {
                    Button { selectedDevice = nil } label: {
                        HStack(spacing: 4) {
                            Text(live.title(dev)).lineLimit(1)
                            Image(systemName: "xmark.circle.fill").font(.caption2)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("last 15 minutes").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                legend(Palette.download, String(localized: "Download"), last.map { formatRate($0.down) } ?? "–")
                legend(Palette.upload, String(localized: "Upload"), last.map { formatRate($0.up) } ?? "–")
            }
            if pts.count > 1 {
                Chart {
                    ForEach(pts) { p in
                        AreaMark(x: .value("Time", p.time), y: .value("Speed", p.down), series: .value("Direction", "Download"), stacking: .unstacked)
                            .foregroundStyle(Palette.download.opacity(0.25)).interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.time), y: .value("Speed", p.down), series: .value("Direction", "Download"))
                            .foregroundStyle(Palette.download).lineStyle(StrokeStyle(lineWidth: 2)).interpolationMethod(.monotone)
                        AreaMark(x: .value("Time", p.time), y: .value("Speed", -p.up), series: .value("Direction", "Upload"), stacking: .unstacked)
                            .foregroundStyle(Palette.upload.opacity(0.25)).interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.time), y: .value("Speed", -p.up), series: .value("Direction", "Upload"))
                            .foregroundStyle(Palette.upload).lineStyle(StrokeStyle(lineWidth: 2)).interpolationMethod(.monotone)
                    }
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(.secondary.opacity(0.3)).lineStyle(StrokeStyle(lineWidth: 0.5))
                }
                .chartYScale(domain: -top...top)
                .chartYAxis {
                    AxisMarks(values: [-top, 0, top]) { v in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(formatRate(abs(d))).font(.caption2) } }
                    }
                }
                .chartXAxis { AxisMarks(values: .stride(by: .minute, count: 5)) { _ in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.1))
                    AxisValueLabel(format: .dateTime.hour().minute())
                } }
                .frame(height: 170)
                .accessibilityLabel("Speed over the last 15 minutes; download above the line, upload below")
            } else {
                Text(selectedDevice != nil ? String(localized: "No live speed samples for this device yet.") : String(localized: "Collecting…"))
                    .font(.caption).foregroundStyle(.secondary).frame(height: 60)
            }
        }
        .card()
    }

    private func legend(_ c: Color, _ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(c).frame(width: 12, height: 4)
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold)).monospacedDigit()
        }
    }

    @ViewBuilder private var linkQualityCard: some View {
        let q = live.linkQualityHistory
        let reach = live.reach
        let blocked = (reach?.silent ?? []).filter { !live.notRunning($0.vpn) }
        if !q.isEmpty || reach != nil {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Link quality", systemImage: "waveform.path.ecg").font(.subheadline.weight(.semibold))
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
                        AxisMarks(values: [0, top]) { v in
                            AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                            AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))%").font(.caption2) } }
                        }
                    }
                    .chartYScale(domain: 0...top)
                    .frame(height: 54)
                }
                if !blocked.isEmpty {
                    let names = ListFormatter.localizedString(byJoining: blocked.map { "\(portLabel($0.vpn)) \($0.proto.uppercased()) \($0.port)" })
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Blocked on this network: \(names). Try Reality, AmneziaWG, or another server.")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .card()
        }
    }

    @ViewBuilder private var hourlyCard: some View {
        if let u = live.usage, !u.hourly.isEmpty {
            let series = u.hourlySeries
            let peak = series.max { $0.total < $1.total }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Traffic by hour (today)").font(.headline)
                    Spacer()
                    if let p = peak, p.total > 0 {
                        Text("Peak \(p.label): \(formatBytes(p.total))")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Chart {
                    ForEach(series) { h in
                        BarMark(x: .value("Hour", h.hour), y: .value("Data", h.down))
                            .foregroundStyle(Palette.download.opacity(0.85))
                        BarMark(x: .value("Hour", h.hour), y: .value("Data", h.up))
                            .foregroundStyle(Palette.upload.opacity(0.85))
                            .cornerRadius(2)
                    }
                }
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis {
                    AxisMarks(values: [0, 6, 12, 18, 23]) { v in
                        AxisValueLabel { if let h = v.as(Int.self) { Text(String(format: "%02d", h)).font(.caption2) } }
                    }
                }
                .chartYAxis {
                    AxisMarks(values: byteTicks(Double(peak?.total ?? 0))) { v in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                        AxisValueLabel { if let b = v.as(Double.self) { Text(formatBytes(Int64(b))).font(.caption2) } }
                    }
                }
                .frame(height: 110)
            }
            .card()
        }
    }

    private var exportCard: some View {
        let csv = TrafficExport.csv(server: live.name, days: live.days, usage: live.usage)
        return HStack {
            Text("Export traffic & usage").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            ShareLink(item: csv, subject: Text("\(live.name) Traffic Report")) {
                Label("Share CSV", systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold))
            }
        }
        .card(16, padding: 12)
    }

    private func totalsCard(_ t: ServerTotals) -> some View {
        let total = live.usage?.totalUsage ?? DeviceUsage()
        let uncounted = UsageState.uncountedBytes(
            serverRx: period == .month ? t.monthRx : t.todayRx,
            serverTx: period == .month ? t.monthTx : t.todayTx,
            countedVPN: period == .month ? total.month : total.today
        )
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Server today").font(.caption).foregroundStyle(.secondary)
                    Text(formatBytes(t.todayRx + t.todayTx)).font(.title3.weight(.semibold)).monospacedDigit()
                    Text("In \(formatBytes(t.todayRx)) · Out \(formatBytes(t.todayTx))").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("This month").font(.caption).foregroundStyle(.secondary)
                    Text(formatBytes(t.monthRx + t.monthTx)).font(.title3.weight(.semibold)).monospacedDigit()
                    Text("In \(formatBytes(t.monthRx)) · Out \(formatBytes(t.monthTx))").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if uncounted > 0 {
                HStack(spacing: 6) {
                    Circle().fill(Palette.other).frame(width: 7, height: 7)
                    Text(period == .month
                         ? String(localized: "Other / uncounted this month: ~\(formatBytes(uncounted))")
                         : String(localized: "Other / uncounted today: ~\(formatBytes(uncounted))"))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .card()
    }

    /// Each device's (or person's) data today or this month, split down/up, on one scale.
    private var perDevice: some View {
        let byMonth = period == .month
        let hasPeople = !(live.usage?.people.isEmpty ?? true)
        let showPeople = hasPeople && groupMode == .people
        let deviceRows = (live.usage?.usage ?? [:]).filter { byMonth ? $0.value.month > 0 : $0.value.today > 0 }
            .sorted { byMonth ? $0.value.month > $1.value.month : $0.value.today > $1.value.today }
        let peopleRows = showPeople ? (live.usage?.personRows(byMonth: byMonth) ?? []) : []
        let top = max(showPeople
                      ? (peopleRows.map { byMonth ? $0.usage.month : $0.usage.today }.max() ?? 1)
                      : (deviceRows.first.map { byMonth ? $0.value.month : $0.value.today } ?? 1), 1)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(byMonth ? String(localized: "Data this month") : String(localized: "Data today")).font(.headline)
                Spacer()
                Picker("Period", selection: $period) {
                    Text("Today").tag(Period.today)
                    Text("Month").tag(Period.month)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if hasPeople {
                Picker("Group", selection: $groupMode) {
                    Text("Devices").tag(GroupMode.devices)
                    Text("People").tag(GroupMode.people)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if showPeople {
                if peopleRows.isEmpty {
                    Text(byMonth ? String(localized: "No data yet this month.") : String(localized: "No data yet today."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(peopleRows) { row in
                    let total = byMonth ? row.usage.month : row.usage.today
                    let down = byMonth ? row.usage.monthDown : row.usage.todayDown
                    let up = byMonth ? row.usage.monthUp : row.usage.todayUp
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: row.name == nil ? "rectangle.stack" : "person.fill").font(.caption).foregroundStyle(.secondary)
                            Text(row.name ?? String(localized: "Other devices")).font(.subheadline.weight(.medium))
                            Text(row.deviceCount == 1 ? String(localized: "1 device") : String(localized: "\(row.deviceCount) devices"))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(formatBytes(total)).font(.subheadline).monospacedDigit()
                        }
                        usageSplitBar(down: down, up: up, total: total, top: top)
                        if let l = row.limit, let t = l.tightest(row.usage) {
                            HStack { UsageMeter(fraction: t.fraction, width: 70); Text(t.text).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                if deviceRows.isEmpty {
                    Text(live.usage == nil ? String(localized: "Waiting for the server's usage report…")
                         : byMonth ? String(localized: "No data yet this month.") : String(localized: "No data yet today."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(deviceRows, id: \.key) { n, u in
                    let total = byMonth ? u.month : u.today
                    let down = byMonth ? u.monthDown : u.todayDown
                    let up = byMonth ? u.monthUp : u.todayUp
                    let isSelected = selectedDevice == n
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(live.title(n)).font(.subheadline.weight(.medium))
                            if live.usage?.paused[n] != nil { Image(systemName: "pause.circle.fill").foregroundStyle(.orange).font(.caption) }
                            Spacer()
                            Text(formatBytes(total)).font(.subheadline).monospacedDigit()
                        }
                        usageSplitBar(down: down, up: up, total: total, top: top)
                        if let l = live.usage?.limits[n], let t = l.tightest(u) {
                            HStack { UsageMeter(fraction: t.fraction, width: 70); Text(t.text).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture { selectedDevice = isSelected ? nil : n }
                    .accessibilityElement(children: .combine)
                }
            }
            if let note = live.usage?.uncountedNote {
                Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
    }

    private func usageSplitBar(down: Int64, up: Int64, total: Int64, top: Int64) -> some View {
        GeometryReader { g in
            let w = g.size.width * CGFloat(Double(total) / Double(top))
            let downW = total > 0 ? w * CGFloat(Double(down) / Double(total)) : 0
            HStack(spacing: 2) {
                Capsule().fill(Palette.download).frame(width: max(downW, down > 0 ? 3 : 0))
                Capsule().fill(Palette.upload).frame(width: max(w - downW - 2, up > 0 ? 3 : 0))
            }
        }
        .frame(height: 6)
    }

    private var pickedDay: DayTraffic? {
        guard let selectedDay else { return nil }
        let key = ServerDay.string(selectedDay)
        return live.days.first { $0.day == key }
    }

    private var perDay: some View {
        let allowance = store.allowances[live.name]
        let budget = (allowance != nil && !(allowance!.outOnly)) ? allowance!.dailyBudget : nil
        let shown = pickedDay ?? live.days.last
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Server traffic per day").font(.headline)
                Spacer()
                if let d = shown {
                    Text("\(d.date.formatted(.dateTime.month(.abbreviated).day())): \(formatBytes(d.total))")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let d = shown {
                HStack(spacing: 10) {
                    Text("In \(formatBytes(d.rx))").font(.caption2).foregroundStyle(Palette.download).monospacedDigit()
                    Text("Out \(formatBytes(d.tx))").font(.caption2).foregroundStyle(Palette.upload).monospacedDigit()
                    Spacer()
                    if let budget {
                        Text("Pace \(formatBytes(Int64(budget)))/day").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            Chart {
                ForEach(live.days) { d in
                    let dim: Double = pickedDay == nil || pickedDay == d ? 0.9 : 0.4
                    BarMark(x: .value("Day", d.date, unit: .day), y: .value("Data", d.rx))
                        .foregroundStyle(Palette.download.opacity(dim))
                    BarMark(x: .value("Day", d.date, unit: .day), y: .value("Data", d.tx))
                        .foregroundStyle(Palette.upload.opacity(dim))
                        .cornerRadius(3)
                }
                if let budget, budget > 0 {
                    RuleMark(y: .value("Pace", budget))
                        .foregroundStyle(.secondary.opacity(0.65))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .chartXSelection(value: $selectedDay)
            .chartYAxis { AxisMarks(values: byteTicks(max(live.days.map { Double($0.total) }.max() ?? 0, budget ?? 0))) { v in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel { if let b = v.as(Double.self) { Text(formatBytes(Int64(b))).font(.caption2) } }
            } }
            .frame(height: 140)
        }
        .card()
    }
}

struct ActivitySection: View {
    @ObservedObject var live: ServerLive

    private enum Item: Identifiable {
        case conn(LiveEvent), limit(UsageEvent)
        var id: UUID { switch self { case .conn(let e): return e.id; case .limit(let e): return e.id } }
        var time: Date { switch self { case .conn(let e): return e.time; case .limit(let e): return e.time } }
    }

    var body: some View {
        let items = (live.events.map(Item.conn) + live.usageEvents.map(Item.limit)).sorted { $0.time > $1.time }
        if items.isEmpty {
            Text("Connects, disconnects and usage-limit events show up here while the app is open.")
                .font(.callout).foregroundStyle(.secondary).card()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    row(item).padding(.vertical, 8)
                    Divider()
                }
            }
            .card(22, padding: 14)
        }
    }

    @ViewBuilder private func row(_ item: Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(item.time.formatted(date: .omitted, time: .shortened)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            switch item {
            case .conn(let e):
                StatusDot(color: e.connected ? Palette.online : .secondary, on: e.connected, size: 7)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Text(live.title(e.device)).bold()) \(e.connected ? String(localized: "connected") : String(localized: "disconnected"))")
                    Text(e.ip == "-" ? e.vpn : String(localized: "\(e.vpn) from \(e.ip)")).font(.caption).foregroundStyle(.secondary)
                }
            case .limit(let e):
                Image(systemName: icon(e.kind)).font(.caption).foregroundStyle(color(e.kind))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Text(live.title(e.device)).bold()) \(e.text)")
                    if !e.detail.isEmpty { Text(e.detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .font(.subheadline)
    }

    private func icon(_ k: UsageEvent.Kind) -> String {
        switch k {
        case .nearing, .reached, .limitSet, .limitRemoved: return "gauge.with.dots.needle.67percent"
        case .paused: return "pause.fill"
        case .resumed: return "checkmark.circle.fill"
        }
    }
    private func color(_ k: UsageEvent.Kind) -> Color {
        switch k {
        case .nearing, .paused: return .orange
        case .reached: return .red
        case .resumed: return Palette.online
        case .limitSet, .limitRemoved: return .secondary
        }
    }
}
