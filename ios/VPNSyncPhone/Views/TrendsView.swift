// Trends (vpn-usage history): what follows from every day the server has kept, for all devices, a person's or
// one. The sums are UsageHistory's (shared/); here they are read, kept for ten minutes, and drawn.
import SwiftUI
import Charts

struct TrendRead {
    var history: UsageHistory?
    var error: String?
    var time = Date()
    /// (a server that said no is asked again after a minute)
    var isFresh: Bool { Date().timeIntervalSince(time) < (error == nil ? 600 : 60) }
}

/// Whose data.
enum TrendScope: Hashable { case all, person(String), device(String) }

/// On the Traffic tab, with a choice of whose; on a device's own page, about that one (`device`).
struct TrendsCard: View {
    @ObservedObject var live: ServerLive
    var device: String?
    @State private var picked: TrendScope = .all
    @State private var day: UsageHistory.Day?
    @State private var month: String?
    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var type

    private var people: [String] { live.usage?.people.map(\.name) ?? [] }
    private var scope: TrendScope {
        if let device { return .device(device) }
        // (a person whose last device went is gone: no names at all would be everyone's data)
        if case .person(let p) = picked, !people.contains(p) { return .all }
        return picked
    }
    private var devices: [String] {
        switch scope {
        case .all: []
        case .device(let d): [d]
        case .person(let p): (live.usage?.people.first { $0.name == p }?.devices ?? []).sorted()
        }
    }
    private var monthlyLimit: Int64 {
        switch scope {
        case .all: 0
        case .device(let d): live.usage?.limits[d]?.monthly ?? 0
        case .person(let p): live.usage?.personLimits[p]?.monthly ?? 0
        }
    }
    private var read: TrendRead? { live.trends[devices] }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // the width there is, not the one the charts below take: they are made from it
            Color.clear.frame(height: 0).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            VStack(alignment: .leading, spacing: 16) {
                if device == nil {
                    stack { Text("Trends").font(.headline) } trailing: { picker }
                }
                if let h = read?.history {
                    if h.isEmpty { note(String(localized: "Nothing counted yet. This fills up day by day.")) } else { content(h) }
                } else if let e = read?.error { note(e) }
                else { ProgressView().frame(maxWidth: .infinity, minHeight: 160) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        // once it answers, and again when the connection is back (a reading that was cut off isn't kept)
        .task(id: "\(live.link == .live)\t" + devices.joined(separator: "\t")) { if live.link == .live { await live.readTrends(devices) } }
        .onChange(of: scope) { day = nil; month = nil }
        .sensoryFeedback(.selection, trigger: day) { _, now in now != nil }
        .sensoryFeedback(.selection, trigger: month) { _, now in now != nil }
    }

    private func note(_ s: String) -> some View { Text(s).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    /// Side by side; under each other with the largest text.
    @ViewBuilder private func stack(@ViewBuilder _ leading: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        if type.isAccessibilitySize { VStack(alignment: .leading, spacing: 4) { leading(); trailing() } }
        else { HStack(alignment: .firstTextBaseline, spacing: 8) { leading(); Spacer(minLength: 0); trailing() } }
    }

    private var picker: some View {
        let names = live.allDevices.map(\.name).sorted { live.title($0).localizedStandardCompare(live.title($1)) == .orderedAscending }
        return Picker("Trends of", selection: Binding(get: { scope }, set: { picked = $0 })) {
            Text("All devices").tag(TrendScope.all)
            if !people.isEmpty { Section("People") { ForEach(people, id: \.self) { Text($0).tag(TrendScope.person($0)) } } }
            Section("Devices") { ForEach(names, id: \.self) { Text(live.title($0)).tag(TrendScope.device($0)) } }
        }
        .pickerStyle(.menu).labelsHidden()
        .padding(.horizontal, -12)             // its own padding, so that it ends where the card's text does
    }

    @ViewBuilder private func content(_ h: UsageHistory) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { amount(h) }
                VStack(alignment: .leading, spacing: 0) { amount(h) }
            }
            Group {
                if let c = h.changeText { Text(c) }
                if let b = h.weekText { Text(b).foregroundStyle(.secondary) }
                if let p = h.paceText { Text(p).foregroundStyle(.secondary) }
                if monthlyLimit > 0, let r = h.reachesText(monthlyLimit) {
                    Label(r, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
        if width > 0 {
            if width >= 620 {                  // an iPad's
                HStack(alignment: .top, spacing: 24) {
                    heat(h, width: h.week == nil ? width : width - 264)
                    if h.week != nil { week(h, width: 240) }
                }
            } else {
                heat(h, width: width)
                if h.week != nil { week(h, width: width) }
            }
            if h.monthly.count > 1 { months(h) }
        }
    }

    @ViewBuilder private func amount(_ h: UsageHistory) -> some View {
        Text(formatBytes(h.monthSoFar)).font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit()
        Text("this month").font(.callout).foregroundStyle(.secondary)
    }

    /// A small chart's name, and what it says where it's touched.
    private func caption(_ title: String, _ says: String?) -> some View {
        stack { Text(title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true) } trailing: {
            if let says { Text(says).font(.caption).foregroundStyle(.secondary).monospacedDigit().contentTransition(.identity).fixedSize(horizontal: false, vertical: true) }
        }
    }

    // MARK: the calendar

    private func heatColor(_ level: Int) -> Color {
        level == 0 ? Color.primary.opacity(0.07) : Palette.daily.opacity([0.28, 0.5, 0.74, 1][level - 1])
    }

    /// As many whole weeks as fit, the newest on the right.
    private func heat(_ h: UsageHistory, width: CGFloat) -> some View {
        let names: CGFloat = 30, gap: CGFloat = 3
        let weeks = min(26, max(12, Int((width - names + gap) / 17)))
        let step = min(26, (width - names + gap) / CGFloat(weeks)), cell = step - gap
        let columns = h.calendar(weeks: weeks), level = h.levels(weeks: weeks)
        let said = day ?? h.days.last
        return VStack(alignment: .leading, spacing: 8) {
            caption(String(localized: "Day by day"), said.map { "\(ServerDay.label($0.date)): \(formatBytes($0.total))" })
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(0..<7, id: \.self) { d in
                        Text([0, 2, 4].contains(d) ? UsageHistory.weekdayName(d, short: true) : "").font(.system(size: 10)).foregroundStyle(.secondary)
                            .frame(width: names, height: cell, alignment: .leading)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: gap) {
                        ForEach(columns.indices, id: \.self) { w in
                            VStack(spacing: gap) {
                                ForEach(0..<7, id: \.self) { d in
                                    let shape = RoundedRectangle(cornerRadius: 3, style: .continuous), at = columns[w][d]
                                    shape.fill(at.map { heatColor(level($0.total)) } ?? .clear)
                                        .overlay { if let at, at == day { shape.strokeBorder(Color.primary, lineWidth: 1.5) } }
                                        .frame(width: cell, height: cell)
                                }
                            }
                        }
                    }
                    .overlay {
                        TouchReader { p, tapped in
                            guard let p else { day = nil; return }
                            let w = min(max(Int(p.x / step), 0), weeks - 1), d = min(max(Int(p.y / step), 0), 6)
                            guard let at = columns[safe: w]?[d] else { return }
                            day = tapped && day == at ? nil : at
                        }
                    }
                    monthLabels(columns, step: step)
                }
            }
        }
        .frame(width: width, alignment: .leading)       // (next to the week, its name would get half the card)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Data used each day of the last half year")
        .accessibilityValue(h.monthly.suffix(6).map { "\(UsageHistory.monthName($0.month)): \(formatBytes($0.total))" }.joined(separator: listSep))
    }

    /// A month's name under the week its 1st is in.
    private func monthLabels(_ columns: [[UsageHistory.Day?]], step: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(columns.indices, id: \.self) { w in
                if let first = columns[w].compactMap({ $0 }).first(where: { $0.date.hasSuffix("-01") }), w < columns.count - 1 {
                    Text(UsageHistory.monthName(String(first.date.prefix(7)), short: true)).font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize().offset(x: CGFloat(w) * step)
                }
            }
        }
        .frame(width: CGFloat(columns.count) * step - 3, height: 12, alignment: .topLeading)
    }

    // MARK: weekdays and months

    /// Not wider than a finger, however few there are.
    private func bar(_ width: CGFloat, _ count: Int) -> MarkDimension { .fixed(min(30, max(4, (width - 60) / CGFloat(max(count, 1)) * 0.6))) }

    private func week(_ h: UsageHistory, width: CGFloat) -> some View {
        let w = h.week ?? [], busiest = h.busiestWeekday
        return VStack(alignment: .leading, spacing: 8) {
            caption(String(localized: "A usual week"), nil)
            Chart {
                ForEach(w.indices, id: \.self) { i in
                    BarMark(x: .value("Day", String(i)), y: .value("Data", Double(w[i])), width: bar(width, 7))
                        .foregroundStyle(Palette.daily.opacity(i == busiest ? 1 : 0.5))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .accessibilityLabel(UsageHistory.weekdayName(i)).accessibilityValue(formatBytes(w[i]))
                }
            }
            .chartXAxis { AxisMarks { v in AxisValueLabel { if let i = v.as(String.self).flatMap({ Int($0) }) { Text(UsageHistory.weekdayLetter(i)).font(.caption2) } } } }
            .chartYAxis { bytesAxis(w.max() ?? 0) }
            .frame(height: 130)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)        // (an axis has no room for more; the words above say the same)
        }
    }

    private func months(_ h: UsageHistory) -> some View {
        let rows = h.monthly, shown = month ?? rows.last?.month ?? ""
        let total = rows.first { $0.month == shown }?.total ?? 0
        let top = devices.count == 1 ? "" : h.top(shown).prefix(3).map { "\(live.title($0.name)) \(formatBytes($0.total))" }.joined(separator: listSep)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                caption(String(localized: "Month by month"), "\(UsageHistory.monthName(shown)): \(formatBytes(total))")
                if devices.count != 1 { Text(top).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(type.isAccessibilitySize ? nil : 2) }
            }
            Chart {
                ForEach(rows, id: \.month) { r in
                    BarMark(x: .value("Month", r.month), y: .value("Data", Double(r.total)), width: bar(width, rows.count))
                        .foregroundStyle(Palette.daily.opacity(r.month == shown ? 1 : 0.5))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .accessibilityLabel(UsageHistory.monthName(r.month)).accessibilityValue(formatBytes(r.total))
                }
            }
            .chartXAxis { AxisMarks { v in AxisValueLabel { if let s = v.as(String.self) { Text(UsageHistory.monthName(s, short: true)).font(.caption2) } } } }
            .chartYAxis { bytesAxis(rows.map(\.total).max() ?? 0) }
            .chartOverlay { p in
                GeometryReader { g in
                    TouchReader { at, tapped in
                        guard let at, let frame = p.plotFrame else { month = nil; return }
                        let f = g[frame]
                        guard let m = p.value(atX: min(max(at.x - f.minX, 0), f.width - 1), as: String.self) else { return }
                        month = tapped && month == m ? nil : m
                    }
                }
            }
            .frame(height: 130)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }

    private func bytesAxis(_ largest: Int64) -> some AxisContent {
        AxisMarks(position: .leading, values: byteTicks(Double(largest))) { v in
            AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
            AxisValueLabel { if let b = v.as(Double.self) { Text(formatBytes(Int64(b))).font(.caption2) } }
        }
    }
}

/// A device's trends, from its sheet.
struct DeviceTrendsView: View {
    let device: String
    @ObservedObject var live: ServerLive

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(live.title(device)).font(.title2.weight(.semibold)).padding(.horizontal, 4)
                TrendsCard(live: live, device: device)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        .background(Backdrop())
        .navigationTitle("Trends").navigationBarTitleDisplayMode(.inline)
    }
}

/// Says where it's touched: a tap, a finger drawn along it, or a pointer over it (nil: the pointer left). A drag that
/// starts up or down isn't taken, so the page still scrolls from here; SwiftUI's own drag would hold it.
private struct TouchReader: UIViewRepresentable {
    let at: (_ p: CGPoint?, _ tapped: Bool) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView(), c = context.coordinator
        v.isAccessibilityElement = false
        v.addGestureRecognizer(UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap)))
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1; pan.delegate = c
        v.addGestureRecognizer(pan)
        v.addGestureRecognizer(UIHoverGestureRecognizer(target: c, action: #selector(Coordinator.hover)))
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.at = at }
    func makeCoordinator() -> Coordinator { Coordinator(at) }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var at: (CGPoint?, Bool) -> Void
        init(_ at: @escaping (CGPoint?, Bool) -> Void) { self.at = at }

        @objc func tap(_ g: UITapGestureRecognizer) { at(g.location(in: g.view), true) }
        @objc func pan(_ g: UIPanGestureRecognizer) { if g.state == .began || g.state == .changed { at(g.location(in: g.view), false) } }
        @objc func hover(_ g: UIHoverGestureRecognizer) { at(g.state == .ended || g.state == .cancelled ? nil : g.location(in: g.view), false) }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let v = (g as? UIPanGestureRecognizer)?.velocity(in: g.view) else { return true }
            return abs(v.x) > abs(v.y)
        }
        /// The page's scrolling and the swipe back wait until it's clear that this isn't one along the chart.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }
    }
}
