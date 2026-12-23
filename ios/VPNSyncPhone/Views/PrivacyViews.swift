// The Privacy sheet of a server (vpn-privacy): four switches, each on its own, under a card that says how many are on and
// what is missing. The same as the Mac's Privacy & Protection; what it does is in Model/ServerCare.swift.
import SwiftUI

struct PrivacySheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var care: ServerCare
    @State private var changing: ServerPrivacy.Key?
    @State private var failed: (key: ServerPrivacy.Key, why: String)?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let s = care.privacy {
                        PrivacyHero(state: s, server: server)
                        VStack(spacing: 0) {
                            ForEach(ServerPrivacy.Key.allCases) { k in
                                if k != .apart { Rectangle().fill(Dusk.rim).frame(height: 1) }
                                row(k, s)
                            }
                        }
                        .card(22, padding: 0)
                        Text("Changes take a few seconds. Devices stay connected and need no new profile.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
                    } else if let n = care.privacyNote {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(n).font(.subheadline).foregroundStyle(.secondary)
                            Button("Try Again") { load() }.font(.subheadline.weight(.semibold))
                        }
                        .card()
                    } else {
                        HStack(spacing: 8) { ProgressView(); Text("Asking \(server)…").foregroundStyle(.secondary) }.card()
                    }
                }
                .padding(16)
            }
            .background(Backdrop())
            .navigationTitle("Privacy")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(changing != nil) } }
        }
        .interactiveDismissDisabled(changing != nil)
        .task { load() }
    }

    private func row(_ k: ServerPrivacy.Key, _ s: ServerPrivacy) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: k.symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Dusk.ink)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Dusk.track))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(k.title).font(.body.weight(.semibold))
                    Text(k.about(server)).font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)          // (the switch says it)
                Spacer(minLength: 4)
                if changing == k { ProgressView().frame(height: 31) }
                Toggle(isOn: Binding(get: { s[k].on }, set: { change(k, on: $0) })) { Text(k.title); Text(k.about(server)) }
                    .labelsHidden().tint(Dusk.accent)
                    .disabled(changing != nil || (k == .dns && s.adGuard))
            }
            // (under the words, and as wide as the row goes)
            Group {
                if s[k].on || (k == .dns && s.adGuard) { choice(k, s) }
                if let why = failed?.key == k ? failed?.why : s[k].on ? s.problem(k) : nil {
                    Text(why).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 46)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    @ViewBuilder private func choice(_ k: ServerPrivacy.Key, _ s: ServerPrivacy) -> some View {
        switch k {
        case .apart:
            Toggle("Allow it between one person's devices", isOn: Binding(get: { s.samePerson }, set: { change(.apart, on: true, samePerson: $0) }))
                .font(.subheadline).tint(Dusk.accent).disabled(changing != nil)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Dusk.track))
        case .dns:
            if s.adGuard {
                Text(s[.dns].on ? String(localized: "AdGuard Home does this here.") : s.problem(.dns) ?? String(localized: "AdGuard Home looks names up here, in the clear. Its panel sets that, under DNS settings."))
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                menu(ServerPrivacy.providerName(s.provider)) {
                    Picker("DNS provider", selection: Binding(get: { s.provider }, set: { change(.dns, on: true, choice: $0) })) {
                        ForEach(ServerPrivacy.providers, id: \.0) { Text(verbatim: $0.1).tag($0.0) }
                    }
                }
            }
        case .logs:
            menu(after(s.days)) {
                Picker("Delete logs", selection: Binding(get: { s.days }, set: { change(.logs, on: true, choice: String($0)) })) {
                    ForEach(ServerPrivacy.dayChoices, id: \.self) { Text(verbatim: after($0)).tag($0) }
                }
            }
        case .internals: EmptyView()
        }
    }

    private func after(_ days: Int) -> String { days == 1 ? String(localized: "After 1 day") : String(localized: "After \(days) days") }
    private func menu<C: View>(_ title: String, @ViewBuilder _ items: () -> C) -> some View {
        Menu(content: items) {
            HStack(spacing: 5) { Text(verbatim: title); Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Dusk.ink).pill()
        }
        .disabled(changing != nil)
    }

    private func load() { Task { await care.loadPrivacy(server, store) } }

    private func change(_ k: ServerPrivacy.Key, on: Bool, choice: String? = nil, samePerson: Bool? = nil) {
        guard changing == nil, let s = care.privacy else { return }
        // (a menu says its choice again when it's opened and closed)
        if on, s[k].on, choice != nil, choice == s[k].choice { return }
        changing = k; failed = nil
        store.change {
            defer { changing = nil }
            if let why = await care.setPrivacy(k, on: on, choice: choice, samePerson: samePerson, server, store) { failed = (k, why) }
        }
    }
}

extension ServerPrivacy.Key {
    var symbol: String {
        switch self {
        case .apart: return "laptopcomputer.and.iphone"
        case .dns: return "globe"
        case .logs: return "clock"
        case .internals: return "server.rack"
        }
    }
}

/// How many of the four are on: orange until all are, then green.
struct PrivacyHero: View {
    let state: ServerPrivacy
    let server: String
    var body: some View {
        let tint = state.allGood ? Palette.online : Color.orange
        HStack(spacing: 14) {
            Image(systemName: state.allGood ? "checkmark.shield" : "exclamationmark.shield").font(.system(size: 24, weight: .medium)).foregroundStyle(tint)
                .frame(width: 50, height: 50).background(Circle().fill(tint.opacity(0.18)))
            VStack(alignment: .leading, spacing: 2) {
                Text(state.headline).font(.headline)
                Text(state.summary(server)).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                ForEach(0..<ServerPrivacy.Key.allCases.count, id: \.self) { i in
                    Capsule().fill(i < state.onCount ? tint : Dusk.rim).frame(width: 6, height: 26)
                }
            }
        }
        .card()
        .animation(.snappy, value: state)
        .accessibilityElement(children: .combine)
    }
}
