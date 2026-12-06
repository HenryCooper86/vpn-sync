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
            if let t = live.totals { totalsCard(t) }
            perDevice
            if !live.days.isEmpty { perDay }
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
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel { if let b = v.as(Int64.self) { Text(formatBytes(b)).font(.caption2) } }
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
