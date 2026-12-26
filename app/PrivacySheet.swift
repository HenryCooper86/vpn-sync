// Privacy & Protection, one sheet for each server: what devices can reach and what is kept about them (vpn-sync
// privacy), and how the server itself is secured (the security audit, SecurityPane in ProvisionSheet.swift).
import SwiftUI

enum PrivacyTab: String { case privacy, security }

struct PrivacySheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Privacy & Protection").font(.system(size: 20, weight: .bold, design: .rounded))
                    Text(verbatim: server).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                PillTabs(items: [(PrivacyTab.privacy, String(localized: "Privacy")), (.security, String(localized: "Security"))], selection: $m.privacyTab)
            }
            if m.privacyTab == .privacy { PrivacyPane(server: server) } else { SecurityPane(server: server) }
        }
        .padding(24)
        .frame(width: 560)
        .glassSheet()
    }
}

/// The four switches, under a card that says how many are on and what is missing.
struct PrivacyPane: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var t
    let server: String

    @State private var state: ServerPrivacy?
    @State private var changing: ServerPrivacy.Key?
    @State private var error: String?               // the server couldn't be read
    @State private var failed: (key: ServerPrivacy.Key, why: String)?
    @State private var needsTools = false

    var body: some View {
        if let state {
            PrivacyHero(state: state, server: server)
            VStack(spacing: 0) {
                ForEach(ServerPrivacy.Key.allCases) { k in
                    if k != .apart { Hairline() }
                    row(k, state)
                }
            }
            .glassPanel(16)
        } else {
            waiting
        }
        HStack(spacing: 12) {
            Text("Changes take a few seconds. Devices stay connected and need no new profile.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .opacity(state == nil ? 0 : 1)
            Spacer()
            Button("Done") { dismiss() }.glassButton(prominent: true).keyboardShortcut(.defaultAction)
        }
        .task { await load() }
    }

    private var waiting: some View {
        VStack(spacing: 12) {
            if let error {
                Text(error).font(.callout).foregroundStyle(needsTools ? Color.secondary : .red)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                if needsTools { Button("Set Up…") { dismiss(); m.installServer = server } }
                else { Button("Try Again") { Task { await load() } } }
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking \(server)…").foregroundStyle(.secondary) }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 300)
        .glassPanel(16)
    }

    private func row(_ k: ServerPrivacy.Key, _ s: ServerPrivacy) -> some View {
        HStack(alignment: .top, spacing: 12) {
            LucideIcon(k.icon, size: 17).foregroundStyle(Color.brandInk)
                .frame(width: 34, height: 34)
                .background(t.track, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(k.title).font(.system(size: 13.5, weight: .semibold))
                    Text(k.about(server)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityHidden(true)          // (the switch says it)
                if s[k].on || (k == .dns && s.adGuard) { choice(k, s) }
                if let why = failed?.key == k ? failed?.why : s[k].on ? s.problem(k) : nil {
                    Text(why).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if changing == k { ProgressView().controlSize(.small).frame(height: 22) }
            Toggle(isOn: Binding(get: { s[k].on }, set: { on in change(k, on: on) })) { Text(k.title); Text(k.about(server)) }
                .labelsHidden().toggleStyle(.switch)
                .disabled(changing != nil || (k == .dns && s.adGuard))
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
    }

    @ViewBuilder private func choice(_ k: ServerPrivacy.Key, _ s: ServerPrivacy) -> some View {
        switch k {
        case .apart:
            HStack {
                Text("Allow it between one person's devices").font(.callout)
                Spacer()
                Toggle("Allow it between one person's devices", isOn: Binding(get: { s.samePerson }, set: { change(.apart, on: true, samePerson: $0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(changing != nil)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(t.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .dns:
            if s.adGuard {
                Text(s[.dns].on ? String(localized: "AdGuard Home does this here.") : s.problem(.dns) ?? String(localized: "AdGuard Home looks names up here, in the clear. Its panel sets that, under DNS settings."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                menu(ServerPrivacy.providerName(s.provider), String(localized: "DNS provider")) {
                    ForEach(ServerPrivacy.providers, id: \.0) { p in pick(p.1, p.0 == s.provider) { change(.dns, on: true, choice: p.0) } }
                }
            }
        case .logs:
            menu(Self.after(s.days), String(localized: "Delete logs")) {
                ForEach(ServerPrivacy.dayChoices, id: \.self) { n in pick(Self.after(n), n == s.days) { change(.logs, on: true, choice: String(n)) } }
            }
        case .internals: EmptyView()
        }
    }

    static func after(_ days: Int) -> String { days == 1 ? String(localized: "After 1 day") : String(localized: "After \(days) days") }

    private func menu<C: View>(_ title: String, _ what: String, @ViewBuilder _ items: () -> C) -> some View {
        Menu(content: items) {
            HStack(spacing: 6) { Text(title); LucideIcon("chevron-down", size: 12) }.foregroundStyle(Color.brandInk)
        }
        .pillMenu().disabled(changing != nil)
        .help(what).accessibilityLabel(what).accessibilityValue(title)
    }
    private func pick(_ title: String, _ chosen: Bool, _ act: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { chosen }, set: { if $0 { act() } }))
    }

    private func load() async {
        error = nil; needsTools = false
        guard !server.isEmpty else { return }
        let (code, out) = await m.runCLI(["privacy", server, "status"], quiet: true)
        if code == 0, let s = ServerPrivacy.parse(out) { state = s; return }
        needsTools = out.contains("tools are too old")
        error = m.toolError(server, out)
    }

    /// The switch moves at once, and back when the server didn't do it.
    private func change(_ k: ServerPrivacy.Key, on: Bool, choice: String? = nil, samePerson: Bool? = nil) {
        guard changing == nil, let was = state else { return }
        changing = k; failed = nil
        var now = was[k]
        now.on = on; now.problem = nil
        if let choice { now.choice = choice }
        if let samePerson { now.choice = samePerson ? "same" : "all" }
        state?.switches[k] = now
        let words = ServerPrivacy.command(k, on: on, choice: choice ?? (k == .dns ? was.provider : k == .logs ? String(was.days) : nil), samePerson: samePerson)
        Task {
            let (code, out) = await m.runCLI(["privacy", server] + words, quiet: true)
            if code == 0, let s = ServerPrivacy.parse(out) { state = s }
            else { state = was; failed = (k, ServerPrivacy.refusal(out) ?? m.toolError(server, out)) }
            changing = nil
        }
    }
}

extension ServerPrivacy.Key {
    var icon: String {
        switch self {
        case .apart: return "monitor-smartphone"
        case .dns: return "globe"
        case .logs: return "clock"
        case .internals: return "server"
        }
    }
}

/// How many of the four are on: orange until all are, then green.
struct PrivacyHero: View {
    @Environment(\.theme) private var t
    let state: ServerPrivacy
    let server: String
    var body: some View {
        let tint = state.allGood ? t.online : Color.orange
        HStack(spacing: 16) {
            LucideIcon(state.allGood ? "shield-check" : "shield-alert", size: 26).foregroundStyle(tint)
                .frame(width: 54, height: 54)
                .background(tint.opacity(0.18), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(state.headline).font(.system(size: 17, weight: .semibold, design: .rounded))
                Text(state.summary(server)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                ForEach(0..<ServerPrivacy.Key.allCases.count, id: \.self) { i in
                    Capsule().fill(i < state.onCount ? AnyShapeStyle(tint) : AnyShapeStyle(t.rim)).frame(width: 6, height: 26)
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .glassPanel(16)
        .animation(.snappy, value: state)
        .accessibilityElement(children: .combine)
    }
}
