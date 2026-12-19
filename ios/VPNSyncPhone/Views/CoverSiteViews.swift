// Reality's cover site: the row in the Ports card, and the sheet that tries sites from the server (vpn-reality sites)
// and changes to one (vpn-reality set --sni). The phone has no other way to change the site.
import SwiftUI

/// In the Ports card: the site Reality looks like.
struct CoverSiteRow: View {
    var busy: Bool
    var open: () -> Void

    var body: some View {
        Divider().padding(.vertical, 2)
        HStack(alignment: .firstTextBaseline) {
            Text("Reality's Cover Site").font(.subheadline.weight(.medium))
            Spacer(minLength: 8)
            Button("Find a Better Site…", action: open).font(.subheadline.weight(.semibold)).disabled(busy)
        }
    }
}

struct CoverSiteSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var live: ServerLive

    @State private var result: CoverSites?
    @State private var loading = true
    @State private var error: String?
    @State private var asking: CoverSite?
    @State private var changing = false
    @State private var done: String?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        if loading {
                            HStack(spacing: 8) { ProgressView(); Text("Trying sites from \(server)…").foregroundStyle(.secondary) }
                        }
                        if let result { ForEach(result.sites) { row($0) } }
                        if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                        if let done { Text(done).font(.footnote).foregroundStyle(.green) }
                    } footer: {
                        Text("Reality looks like a visit to the site it's set to. These were tried from \(server) just now: a good one answers with TLS 1.3 and HTTP/2, and quickly. The fastest is usually best.")
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Reality's Cover Site")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(changing) } }
            .confirmationDialog("Use \(asking?.host ?? "") as Reality's cover site?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                                titleVisibility: .visible, presenting: asking) { s in
                Button("Use This") { use(s.host) }
            } message: { _ in
                Text("Reality restarts, so devices on it reconnect. Devices with a subscription get the change at their next refresh; a vless link or QR code given out by hand has to be given again.")
            }
        }
        .interactiveDismissDisabled(changing)
        .task { await load() }
    }

    private func row(_ s: CoverSite) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: s.host).font(.subheadline.monospaced()).lineLimit(1).truncationMode(.middle)
            if s.isCurrent { Text("Now").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Palette.online.opacity(0.2))).foregroundStyle(Palette.online) }
            Spacer(minLength: 8)
            if s.ok { if let t = s.time { Text(t).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() } }
            else { Text(s.reason).font(.subheadline).foregroundStyle(.orange) }
            if s.canUse { Button("Use This") { asking = s }.font(.subheadline.weight(.semibold)).buttonStyle(.borderless).disabled(changing) }
        }
    }

    private func load() async {
        loading = true; error = nil; defer { loading = false }
        do {
            // (the server tries them in parallel and is done within 30 seconds)
            let out = try await store.newTool(server, "vpn-reality", "sites", timeout: 90)
            guard !Task.isCancelled else { return }
            result = CoverSites.parse(out)
            if result == nil { error = String(localized: "The server's answer couldn't be read.") }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    /// The site the server has now (vpn-reality status: REALITY, on, port, site).
    private func siteNow() async -> String? {
        guard let r = try? await store.run(server, "/usr/local/sbin/vpn-reality status", timeout: 30), r.code == 0 else { return nil }
        let f = r.text.split(separator: "\n").last { $0.hasPrefix("REALITY\ton\t") }?.components(separatedBy: "\t") ?? []
        return f.count >= 4 ? f[3] : nil
    }

    private func use(_ host: String) {
        changing = true; error = nil; done = nil
        store.change {
            defer { changing = false }
            var failure: String?
            do { _ = try await store.newTool(server, "vpn-reality", "set", "--sni \(shellQuoted(host))", timeout: 120) }
            catch {
                failure = error.localizedDescription
                // with its answer lost, it may be done all the same: the server says so once it's done with it
                if answerLost(error) {
                    await store.waitForTools(server, seconds: 60)
                    if await siteNow() == host { failure = nil }
                }
            }
            if let failure { self.error = failure; return }
            done = String(localized: "Reality looks like \(host) now.")
            result = result?.using(host)
            await live.refreshDevices()
        }
    }
}
