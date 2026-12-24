// Am I Protected?, in the Tools menu: one answer about this Mac, the way its traffic takes, and what leaks, with what to do
// about it. What the answers mean is in shared/Protection.swift, how they're found in shared/ProtectionCheck.swift.
import SwiftUI

struct ProtectionSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var t
    @State private var found: Protection?
    @State private var checking = false
    @State private var fixing: Protection.Key?

    var body: some View {
        VStack(spacing: 16) {
            hero
            RouteCard(found: found)
            VStack(spacing: 0) {
                ForEach(found?.rows ?? Self.waiting) { r in
                    if r.key != .address { Hairline() }
                    row(r)
                }
            }
            .glassPanel(16)
            .opacity(found == nil ? 0.5 : 1)
            HStack(spacing: 10) {
                Text(Protection.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 16)
                Button { Task { await check() } } label: { Label("Check Again", lucide: "refresh-cw", size: 13) }.disabled(checking)
                Button("Done") { dismiss() }.glassButton(prominent: true).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .glassSheet()
        .task { await check() }
    }

    private var hero: some View {
        let tint = found.map { Self.tint($0.answer, t) } ?? .secondary
        return VStack(spacing: 6) {
            ZStack {
                Circle().fill(tint.opacity(0.18))
                if checking { ProgressView().controlSize(.regular) }
                else { LucideIcon(found?.answer == .yes ? "shield-check" : found?.answer == .no ? "shield-off" : "shield-alert", size: 29).foregroundStyle(tint) }
            }
            .frame(width: 60, height: 60)
            .padding(.bottom, 4)
            Text(checking ? String(localized: "Checking…") : found?.headline ?? "").font(.system(size: 22, weight: .bold, design: .rounded))
            // (as high as its text while it's checked, so that nothing below jumps)
            Text(found?.summary ?? " ").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).opacity(checking ? 0 : 1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private static func tint(_ a: Protection.Answer, _ t: Theme) -> Color {
        switch a { case .yes: t.online; case .almost: .orange; case .no: .red; case .offline: .secondary }
    }

    private static let waiting = Protection.Key.allCases.map { k in
        Protection.Row(key: k, level: .unknown, title: k == .address ? String(localized: "Your address") : k == .names ? String(localized: "Site names") : String(localized: "Around the VPN"), text: String(localized: "Checking…"))
    }

    private func row(_ r: Protection.Row) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                LucideIcon(r.level == .good ? "circle-check" : r.level == .bad ? "triangle-alert" : "circle-help", size: 17)
                    .foregroundStyle(r.level == .good ? t.online : r.level == .bad ? Color.orange : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.title).font(.system(size: 13.5, weight: .semibold))
                    Text(r.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let found, !found.fix(r.key).isEmpty {
                    Button("Fix") { withAnimation(.snappy) { fixing = fixing == r.key ? nil : r.key } }.glassButton(prominent: fixing != r.key)
                }
            }
            if let found, fixing == r.key { steps(found.fix(r.key), r.key) }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
    }

    private func steps(_ list: [String], _ k: Protection.Key) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    if list.count > 1 { Text(verbatim: "\(i + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.brandInk).frame(width: 12) }
                    Text(s).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if list.count > 1 {
                HStack(spacing: 8) {
                    Button("Open Network Settings") { Outside.open(URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension")!) }
                    if k == .names { Button("Copy \(Protection.resolver)") { Outside.copy(Protection.resolver) } }
                }
                .controlSize(.small).padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(t.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.leading, 31)
    }

    private func check() async {
        guard !checking else { return }
        checking = true; fixing = nil
        let seen = isDemo ? await Self.demo() : await ProtectionCheck.look()
        var servers: [String: Set<String>] = [:]
        for s in m.servers {
            let last = (try? String(contentsOf: configDir.appendingPathComponent("\(s).last-ip"), encoding: .utf8)) ?? ""
            servers[s] = Set([last.trimmingCharacters(in: .whitespacesAndNewlines), configValue("HOST", server: s) ?? ""].filter { !$0.isEmpty })
        }
        withAnimation(.snappy) { found = Protection(seen, servers: isDemo ? ["Tokyo": ["198.51.100.24"]] : servers); checking = false }
    }

    /// The sample's answer: everything is fine, or (VPNSYNC_DEMO_LEAK) one thing isn't.
    private static func demo() async -> Protection.Seen {
        try? await Task.sleep(for: .milliseconds(400))
        switch ProcessInfo.processInfo.environment["VPNSYNC_DEMO_LEAK"] {
        case "names": return .init(v4: "198.51.100.24", way: .tunnel, resolvers: [.init(address: "192.168.1.1", side: .outside)])
        case "open": return .init(v4: "203.0.113.77", way: .open, resolvers: [.init(address: "192.168.1.1", side: .outside)])
        default: return .init(v4: "198.51.100.24", way: .tunnel, resolvers: [.init(address: "10.7.0.1", side: .inside)])
        }
    }
}

/// This Mac, the server, the internet, and what joins them.
private struct RouteCard: View {
    @Environment(\.theme) private var t
    let found: Protection?

    var body: some View {
        let through = found?.through == true, way = found?.seen.way
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 0) {
                RouteStop("laptop", Protection.deviceTitle, way == .tunnel ? "VPN" : way == .proxy ? String(localized: "Proxy") : way == .open ? String(localized: "No VPN") : " ", found != nil && way != .open)
                RouteLine(on: through)
                RouteStop("server", found?.server ?? String(localized: "Your server"), through ? found?.seen.v4 ?? found?.seen.v6 ?? " " : " ", through)
                RouteLine(on: through)
                RouteStop("globe", String(localized: "The internet"), found?.server.map { String(localized: "sees \($0)") } ?? (found?.answer == .no ? String(localized: "sees you") : " "), through)
            }
            if let past = found?.past {
                HStack(spacing: 9) { LucideIcon("triangle-alert", size: 14); Text(past).font(.system(size: 12.5, weight: .semibold)); Spacer(minLength: 0) }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 18)
        .glassPanel(16)
    }
}

/// One stop of a route picture: what it is, its name, and a word on what it does there. Green when the way works.
struct RouteStop: View {
    @Environment(\.theme) private var t
    let icon: String, name: String, what: String, on: Bool, width: CGFloat, broken: Bool
    init(_ icon: String, _ name: String, _ what: String, _ on: Bool, width: CGFloat = 130, broken: Bool = false) { self.broken = broken; self.icon = icon; self.name = name; self.what = what; self.on = on; self.width = width }
    var body: some View {
        VStack(spacing: 3) {
            LucideIcon(icon, size: 21)
                .frame(width: 56, height: 56)
                .background(t.track, in: Circle())
                .overlay(Circle().strokeBorder(broken ? .orange : on ? Color(hex: 0x1BAF7A) : t.rim, lineWidth: 2))
                .padding(.bottom, 5)
            Text(verbatim: name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(verbatim: what).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: width)
        .accessibilityElement(children: .combine)
    }
}
struct RouteLine: View {
    @Environment(\.theme) private var t
    let on: Bool
    var broken = false
    var body: some View {
        Capsule().fill(broken ? AnyShapeStyle(Color.orange) : on ? AnyShapeStyle(Color(hex: 0x1BAF7A)) : AnyShapeStyle(t.rim)).frame(height: 2.5).frame(maxWidth: .infinity).padding(.top, 27)
    }
}
