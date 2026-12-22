// Trends on the Traffic tab (vpn-sync trends): what follows from every day the server has kept. The sums are
// UsageHistory's (shared/); here they are read, kept for ten minutes, and drawn.
import SwiftUI
import Charts

struct TrendRead { var history: UsageHistory?, error: String?, time = Date() }

extension Model {
    /// All devices, one, or a person's.
    enum TrendScope: Hashable { case all, device(String), person(String) }
    func trendDevices(_ scope: TrendScope, _ s: String) -> [String] {
        switch scope {
        case .all: []
        case .device(let d): [d]
        case .person(let p): (usageByServer[s]?.person ?? [:]).filter { $0.value == p }.keys.sorted()
        }
    }
    func trendKey(_ s: String, _ devices: [String]) -> String { ([s] + devices).joined(separator: "\t") }

    func readTrends(_ s: String, _ devices: [String]) async {
        let key = trendKey(s, devices)
        // (a failure is only kept for a minute)
        if let r = trendReads[key], Date().timeIntervalSince(r.time) < (r.error == nil ? 600 : 60) { return }
        let (code, out) = await runCLI(["trends", s] + devices + ["--raw"], quiet: true)
        guard servers.contains(s), code != -4, !Task.isCancelled else { return }
        let h = code == 0 ? UsageHistory.parse(out) : nil
        trendReads[key] = TrendRead(history: h, error: h == nil ? toolError(s, out) : nil)
    }
}

struct TrendsCard: View {
    @EnvironmentObject var m: Model
    @Environment(\.theme) private var t
    let server: String
    @State private var scope: Model.TrendScope = .all
    @State private var hoverDay: UsageHistory.Day?
    @State private var hoverMonth: String?
    private static let weeks = 26

    private var devices: [String] { m.trendDevices(scope, server) }
    private var read: TrendRead? { m.trendReads[m.trendKey(server, devices)] }
    private var monthlyLimit: Int64 {
        let u = m.usageByServer[server]
        switch scope {
        case .all: return 0
        case .device(let d): return u?.limits[d]?.monthly ?? 0
        case .person(let p): return u?.personLimits[p]?.monthly ?? 0
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Trends").font(.system(.callout, design: .rounded).weight(.semibold))
                if read == nil { ProgressView().controlSize(.mini) }
                Spacer()
                picker
            }
            if let h = read?.history {
                if h.isEmpty { note(String(localized: "Nothing counted yet. This fills up day by day.")) } else { content(h) }
            } else if let e = read?.error { note(e) }
            else { Color.clear.frame(height: 150) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
        .task(id: m.trendKey(server, devices)) { await m.readTrends(server, devices) }
        .onChange(of: server) { scope = .all }
    }

    private func note(_ s: String) -> some View { Text(s).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    private var picker: some View {
        let u = m.usageByServer[server]
        let names = (u?.usage.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }) ?? []
        let people = Set(u?.person.values.map { $0 } ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return Picker("Trends of", selection: $scope) {
            Text("All devices").tag(Model.TrendScope.all)
            if !people.isEmpty { Section("People") { ForEach(people, id: \.self) { Text($0).tag(Model.TrendScope.person($0)) } } }
            Section("Devices") { ForEach(names, id: \.self) { Text(m.deviceTitle($0, server: server)).tag(Model.TrendScope.device($0)) } }
        }.menuInk()
        .labelsHidden().fixedSize().controlSize(.small)
        .help("Whose data the trends are about")
    }

    @ViewBuilder private func content(_ h: UsageHistory) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(formatBytes(h.monthSoFar)).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                Text("this month").font(.callout).foregroundStyle(.secondary)
            }
            if let c = h.changeText { Text(c).font(.callout) }
            if let b = h.weekText { Text(b).font(.callout).foregroundStyle(.secondary) }
            if let p = h.paceText { Text(p).font(.callout).foregroundStyle(.secondary) }
            if monthlyLimit > 0, let r = h.reachesText(monthlyLimit) {
                Label(r, lucide: "triangle-alert", size: 12).font(.callout).foregroundStyle(.orange)
            }
        }
        // the week beside the calendar, or under it when the window is too narrow for both
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                heat(h)
                if h.week != nil { week(h) }
            }
            VStack(alignment: .leading, spacing: 12) {
                heat(h)
                if h.week != nil { week(h) }
            }
        }
        if h.monthly.count > 1 { months(h) }
    }

    // MARK: the calendar

    private func heatColor(_ level: Int) -> Color {
        level == 0 ? Color.primary.opacity(0.07) : TrafficColor.daily(t.dark).opacity([0.28, 0.5, 0.74, 1][level - 1])
    }

    private func heat(_ h: UsageHistory) -> some View {
        let columns = h.calendar(weeks: Self.weeks), level = h.levels(weeks: Self.weeks)
        let cell: CGFloat = 12, gap: CGFloat = 3
        return VStack(alignment: .leading, spacing: 6) {
            caption(String(localized: "Day by day"), hoverDay.map { "\(ServerDay.label($0.date)): \(formatBytes($0.total))" })
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing, spacing: gap) {
                    ForEach(0..<7, id: \.self) { d in
                        Text([0, 2, 4].contains(d) ? UsageHistory.weekdayName(d, short: true) : "").font(.system(size: 9)).foregroundStyle(.secondary).frame(height: cell)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: gap) {
                        ForEach(columns.indices, id: \.self) { w in
                            VStack(spacing: gap) {
                                ForEach(0..<7, id: \.self) { d in
                                    let day = columns[w][d]
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                        .fill(day.map { heatColor(level($0.total)) } ?? .clear)
                                        .overlay { if let day, day == hoverDay { RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(Color.primary, lineWidth: 1.2) } }
                                        .frame(width: cell, height: cell)
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let p) = phase else { hoverDay = nil; return }
                        hoverDay = columns[safe: Int(p.x / (cell + gap))]?[safe: Int(p.y / (cell + gap))] ?? nil
                    }
                    monthLabels(columns, step: cell + gap)
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Data used each day of the last half year")
        .accessibilityValue(h.monthly.suffix(6).map { "\(UsageHistory.monthName($0.month)): \(formatBytes($0.total))" }.joined(separator: listSep))
    }

    /// A month's name under the week its 1st is in.
    private func monthLabels(_ columns: [[UsageHistory.Day?]], step: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(columns.indices, id: \.self) { w in
                if let first = columns[w].compactMap({ $0 }).first(where: { $0.date.hasSuffix("-01") }), w < columns.count - 1 {
                    Text(UsageHistory.monthName(String(first.date.prefix(7)), short: true)).font(.system(size: 9)).foregroundStyle(.secondary).fixedSize().offset(x: CGFloat(w) * step)
                }
            }
        }
        .frame(width: CGFloat(columns.count) * step, height: 11, alignment: .topLeading)
    }

    // MARK: weekdays and months

    private func week(_ h: UsageHistory) -> some View {
        let w = h.week ?? [], busiest = h.busiestWeekday
        return VStack(alignment: .leading, spacing: 6) {
            caption(String(localized: "A usual week"), nil)
            Chart {
                ForEach(w.indices, id: \.self) { i in
                    BarMark(x: .value("Day", String(i)), y: .value("Data", Double(w[i])), width: .ratio(0.62))
                        .foregroundStyle(TrafficColor.daily(t.dark).opacity(i == busiest ? 1 : 0.5))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .accessibilityLabel(UsageHistory.weekdayName(i)).accessibilityValue(formatBytes(w[i]))
                }
            }
            .chartXAxis { AxisMarks { v in AxisValueLabel { if let i = v.as(String.self).flatMap({ Int($0) }) { Text(UsageHistory.weekdayLetter(i)).font(.caption2) } } } }
            .chartYAxis { bytesAxis(w.max() ?? 0) }
            .frame(minWidth: 180, idealWidth: 180, maxWidth: .infinity).frame(height: 112)
        }
        .help("What a day of each weekday used on average over the last 12 weeks")
    }

    private func months(_ h: UsageHistory) -> some View {
        let rows = h.monthly, shown = hoverMonth ?? rows.last?.month ?? ""
        let total = rows.first { $0.month == shown }?.total ?? 0
        let top = devices.count == 1 ? "" : h.top(shown).prefix(3).map { "\(m.deviceTitle($0.name, server: server)) \(formatBytes($0.total))" }.joined(separator: listSep)
        return VStack(alignment: .leading, spacing: 6) {
            caption(String(localized: "Month by month"), "\(UsageHistory.monthName(shown)): \(formatBytes(total))" + (top.isEmpty ? "" : " · " + top))
            Chart {
                ForEach(rows, id: \.month) { r in
                    BarMark(x: .value("Month", r.month), y: .value("Data", Double(r.total)), width: .ratio(0.62))
                        .foregroundStyle(TrafficColor.daily(t.dark).opacity(r.month == shown ? 1 : 0.5))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .accessibilityLabel(UsageHistory.monthName(r.month)).accessibilityValue(formatBytes(r.total))
                }
            }
            .chartXAxis { AxisMarks { v in AxisValueLabel { if let s = v.as(String.self) { Text(UsageHistory.monthName(s, short: true)).font(.caption2) } } } }
            .chartYAxis { bytesAxis(rows.map(\.total).max() ?? 0) }
            .chartOverlay { p in
                GeometryReader { g in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                        guard case .active(let at) = phase, let frame = p.plotFrame else { hoverMonth = nil; return }
                        hoverMonth = p.value(atX: at.x - g[frame].origin.x, as: String.self)
                    }
                }
            }
            .frame(height: 96)
        }
    }

    @AxisContentBuilder private func bytesAxis(_ largest: Int64) -> some AxisContent {
        AxisMarks(position: .leading, values: byteTicks(Double(largest))) { v in
            AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
            AxisValueLabel { if let b = v.as(Double.self) { Text(formatBytes(Int64(b))).font(.caption2) } }
        }
    }

    /// A small chart's name, and what it says now (or where the pointer is).
    private func caption(_ title: String, _ says: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.caption.weight(.semibold))
            if let says { Text(says).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
        }
    }
}
