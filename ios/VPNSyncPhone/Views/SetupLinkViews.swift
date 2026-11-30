// A device's setup link (vpn-sub invite): a page that can be opened once, with its profiles and what to
// install. The server keeps only the link's fingerprint, so the link is shown when it's made and not again.
import SwiftUI

/// Loaded by the device's sheet, like its subscription.
@MainActor
final class DeviceSetupLink: ObservableObject {
    struct Open: Equatable { var until: Date; var opened: Date? }
    @Published private(set) var open: Open?
    @Published private(set) var address: String?
    @Published private(set) var note: String?
    @Published private(set) var working = false
    /// The server's tools have setup links.
    @Published private(set) var known = false

    func load(_ device: String, server: String, store: Store) async {
        do { try await read(device, server, store) } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }

    private func read(_ device: String, _ server: String, _ store: Store) async throws {
        let out = try await store.newTool(server, "vpn-sub", "invites", timeout: 30)
        known = true; note = nil
        let mine = out.split(separator: "\n").map { $0.components(separatedBy: "\t") }.last { $0.first == "INVITE" && $0.count >= 4 && $0[1] == device }
        open = mine.flatMap { f in
            TimeInterval(f[2]).map { Open(until: Date(timeIntervalSince1970: $0), opened: TimeInterval(f[3]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }) }
        }
        if open == nil { address = nil }
    }

    func make(_ device: String, hours: Int, server: String, store: Store) async {
        await work {
            let out = try await store.newTool(server, "vpn-sub", "invite", "\(shellQuoted(device)) --hours \(hours)", timeout: 60)
            guard let a = SetupLink.address(in: out) else { throw StoreError.failed(String(localized: "The server made no link.")) }
            try? await self.read(device, server, store)
            self.address = a
        }
    }

    func takeBack(_ device: String, server: String, store: Store) async {
        await work {
            _ = try await store.newTool(server, "vpn-sub", "uninvite", shellQuoted(device), timeout: 60)
            self.address = nil
            try await self.read(device, server, store)
        }
    }

    private func work(_ what: () async throws -> Void) async {
        guard !working else { return }
        working = true; note = nil
        defer { working = false }
        do { try await what() } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }
}

/// Nothing while subscriptions are off: the subscription section above says so.
struct SetupLinkSection: View {
    @EnvironmentObject var store: Store
    @ObservedObject var setup: DeviceSetupLink
    @ObservedObject var sub: DeviceSubscription
    let server: String
    let device: String
    let title: String
    @Binding var qr: String?
    @State private var hours = 24
    @State private var confirmBack = false

    var body: some View {
        if sub.state?.on == true, setup.known || setup.note != nil {
            Section {
                if let a = setup.address {
                    HStack {
                        Label("Setup link", systemImage: "wand.and.stars")
                        Spacer()
                        Button { qr = a } label: { Image(systemName: "qrcode") }.buttonStyle(.borderless)
                            .accessibilityLabel("QR code of the setup link")
                        Button { copySecret(a); store.show(String(localized: "Setup link copied")) } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).accessibilityLabel("Copy Setup Link")
                        ShareLink(item: a) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                            .accessibilityLabel("Share the setup link")
                    }
                }
                if let o = setup.open {
                    Text(o.opened.map { String(localized: "Opened \(relative($0)). It's gone 15 minutes after that.") }
                         ?? String(localized: "Can be opened until \(o.until.formatted(date: .abbreviated, time: .shortened)).")).font(.footnote).foregroundStyle(.secondary)
                    Button("Take It Back", systemImage: "xmark.circle", role: .destructive) { confirmBack = true }.disabled(setup.working)
                        .confirmationDialog("Take back \(title)'s setup link?", isPresented: $confirmBack, titleVisibility: .visible) {
                            Button("Take It Back", role: .destructive) { Task { await setup.takeBack(device, server: server, store: store) } }
                        } message: { Text("The link stops working at once. Profiles that were already downloaded keep working.") }
                }
                if setup.known {
                    Picker("Can be opened for", selection: $hours) {
                        ForEach([1, 6, 24, 72, 168], id: \.self) { h in Text(span(h)).tag(h) }
                    }
                    Button(setup.open == nil ? String(localized: "Make Setup Link") : String(localized: "Make a New One"), systemImage: "wand.and.stars") {
                        Task { await setup.make(device, hours: hours, server: server, store: store) }
                    }
                    .disabled(setup.working)
                }
                if setup.working { HStack { ProgressView(); Text("One moment…").foregroundStyle(.secondary) } }
                if let n = setup.note { Text(n).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Setup link") } footer: {
                if setup.known { Text(setup.open == nil ? SetupLink.about : SetupLink.about + " " + String(localized: "A new link replaces the one before.")) }
            }
        }
    }

    private func span(_ h: Int) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = h < 48 ? [.hours] : [.days]
        return Duration.seconds(h * 3600).formatted(.units(allowed: units, width: .wide))
    }
}
