// A service with a panel (Pocket ID, AdGuard Home, Netdata), from a server's page: its address, what signs in to it and
// the server's note about it (vpn-addon info). Installing and removing add-ons is for the Mac.
import SwiftUI

/// The sign-in link and the password are secrets: asked for each time the sheet opens, and kept only while it is open.
struct ServiceSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let server: String
    let service: AddonInfo
    @State private var info: ServiceInfo?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if let info {
                        if let p = info.panel { panel(p) }
                        if let link = info.signIn { signIn(link) }
                        if info.user != nil || info.password != nil { login(info) }
                        if let n = info.note { Section { Text(n).foregroundStyle(.secondary) } }
                    } else if let error {
                        Text(error).foregroundStyle(.red)
                    } else {
                        HStack(spacing: 10) { ProgressView(); Text("Getting the address…").foregroundStyle(.secondary) }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle(service.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            guard info == nil else { return }
            do { info = ServiceInfo.parse(try await store.newTool(server, "vpn-addon", "info", service.id, timeout: 60)); error = nil }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func panel(_ address: String) -> some View {
        Section {
            Text(verbatim: address).textSelection(.enabled)
            if let u = URL(string: address) { Button("Open Panel", systemImage: "safari") { openURL(u) } }
            Button("Copy Address", systemImage: "doc.on.doc") { UIPasteboard.general.string = address; store.show(String(localized: "Copied")) }
            ShareLink(item: address) { Label("Share…", systemImage: "square.and.arrow.up") }
        } header: { Text("Panel") }
    }

    private func signIn(_ link: String) -> some View {
        Section {
            if let u = URL(string: link) { Button("Open Sign-In Link", systemImage: "safari") { openURL(u) } }
            Button("Copy Link", systemImage: "doc.on.doc") { copySecret(link); store.show(String(localized: "Copied")) }
            ShareLink(item: link) { Label("Share…", systemImage: "square.and.arrow.up") }
        } header: { Text("Sign-in link") } footer: {
            Text("Whoever opens it is signed in as the admin. Don't pass it on.")
        }
    }

    private func login(_ info: ServiceInfo) -> some View {
        Section {
            if let u = info.user { LabeledContent("User name") { Text(verbatim: u).textSelection(.enabled) } }
            if let p = info.password {
                LabeledContent("Password") { Text(verbatim: p).font(.body.monospaced()).textSelection(.enabled).privacySensitive() }
                Button("Copy the password", systemImage: "doc.on.doc") { copySecret(p); store.show(String(localized: "Copied")) }
            }
        } header: { Text("Login") }
    }
}
