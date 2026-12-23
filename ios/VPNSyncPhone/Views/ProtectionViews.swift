// Am I Protected?: one answer about this iPhone, and what leaks, with what to do about it. The same as the Mac's; what the
// answers mean is in shared/Protection.swift, how they're found in shared/ProtectionCheck.swift.
import SwiftUI

struct ProtectionSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var found: Protection?
    @State private var checking = false
    @State private var fixing: Protection.Key?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    hero
                    if let found {
                        VStack(spacing: 0) {
                            ForEach(found.rows) { r in
                                if r.key != .address { Rectangle().fill(Dusk.rim).frame(height: 1) }
                                row(r, found)
                            }
                        }
                        .card(22, padding: 0)
                        .opacity(checking ? 0.5 : 1)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
            }
            .background(Backdrop())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button { Task { await check() } } label: { Text("Check Again").frame(maxWidth: .infinity) }
                        .buttonStyle(MainButtonStyle()).controlSize(.large).disabled(checking)
                    Text(Protection.note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .task { await check() }
    }

    private var hero: some View {
        let tint: Color = switch found?.answer { case .yes: Palette.online; case .almost: .orange; case .no: .red; default: .secondary }
        return VStack(spacing: 8) {
            ZStack {
                Circle().fill(tint.opacity(0.15))
                Circle().strokeBorder(tint, lineWidth: 2)
                if checking { ProgressView().controlSize(.large) }
                else { Image(systemName: found?.answer == .yes ? "checkmark.shield" : found?.answer == .no ? "shield.slash" : "exclamationmark.shield").font(.system(size: 48, weight: .medium)).foregroundStyle(tint) }
            }
            .frame(width: 120, height: 120)
            .padding(.bottom, 10)
            Text(checking ? String(localized: "Checking…") : found?.headline ?? " ").font(.title.weight(.bold)).multilineTextAlignment(.center)
            Text(found?.summary ?? " ").foregroundStyle(.secondary).multilineTextAlignment(.center).opacity(checking ? 0 : 1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func row(_ r: Protection.Row, _ p: Protection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: r.level == .good ? "checkmark.circle" : r.level == .bad ? "exclamationmark.triangle" : "questionmark.circle")
                    .font(.system(size: 20, weight: .medium)).frame(width: 24)
                    .foregroundStyle(r.level == .good ? Palette.online : r.level == .bad ? Color.orange : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.title).font(.body.weight(.semibold))
                    Text(r.text).font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !p.fix(r.key).isEmpty {
                    Button("Fix") { withAnimation(.snappy) { fixing = fixing == r.key ? nil : r.key } }
                        .buttonStyle(MainButtonStyle()).controlSize(.small)
                }
            }
            if fixing == r.key { steps(p.fix(r.key), r.key) }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private func steps(_ list: [String], _ k: Protection.Key) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if list.count > 1 { Text(verbatim: "\(i + 1)").font(.footnote.weight(.bold)).foregroundStyle(Dusk.ink) }
                    Text(s).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
            }
            if k == .names {
                Button { UIPasteboard.general.string = Protection.resolver; store.show(String(localized: "Copied")) } label: { Text("Copy \(Protection.resolver)").font(.subheadline.weight(.semibold)).foregroundStyle(Dusk.ink).pill() }
                    .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Dusk.track))
    }

    private func check() async {
        guard !checking else { return }
        withAnimation(.snappy) { checking = true; fixing = nil }
        let seen = store.demo ? await Self.sample() : await ProtectionCheck.look()
        guard !Task.isCancelled else { checking = false; return }
        let servers = Dictionary(store.servers.map { ($0.name, Set($0.hosts)) }, uniquingKeysWith: { a, _ in a })
        withAnimation(.snappy) { found = Protection(seen, servers: store.demo ? ["Tokyo": ["198.51.100.24"]] : servers); checking = false }
    }

    private static func sample() async -> Protection.Seen {
        try? await Task.sleep(for: .milliseconds(500))
        #if DEBUG
        // (test hook: -leak YES)
        if UserDefaults.standard.bool(forKey: "leak") { return .init(v4: "198.51.100.24", way: .tunnel, resolvers: [.init(address: "192.168.1.1", side: .outside)]) }
        #endif
        return .init(v4: "198.51.100.24", way: .tunnel, resolvers: [.init(address: "10.7.0.1", side: .inside)])
    }
}
