// Settings (servers, import, Face ID, warning level), the import sheet and the first-run screen.
import SwiftUI
import os
import UniformTypeIdentifiers

extension UTType {
    static let vpnSyncServers = UTType(exportedAs: "local.vpnsync.servers")
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rateUnit") private var rateUnit = "bytes"
    @State private var picking = false
    @State private var toTV = false
    @State private var removing: String?
    @State private var removingKey = false
    @State private var removingToken: CloudProvider?

    /// A page of the website, in the language the app shows.
    static func website(_ path: String) -> URL {
        let zh = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
        return URL(string: "https://vpnsync.bionicloud.net/" + (zh ? "zh/" : "") + path)!
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        ForEach(store.servers) { s in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name).font(.body.weight(.medium))
                                Text(verbatim: "\(s.user)@\(s.address)" + (s.jump.map { String(localized: ", through \($0)") } ?? "")).font(.caption).foregroundStyle(.secondary)
                            }
                            .swipeActions { Button("Remove", role: .destructive) { removing = s.name } }
                        }
                        Button("Import Servers…", systemImage: "square.and.arrow.down") { picking = true }
                        if !store.servers.isEmpty { Button("Send Servers to TV…", systemImage: "tv") { toTV = true } }
                    } header: { Text("Servers") } footer: {
                        Text("On the Mac: VPN Sync Settings → Other Devices → Export to Other Devices…, then AirDrop the file here and open it with VPN Sync. Importing again updates the servers.")
                    }
                    if store.awsKey != nil {
                        Section {
                            Button("Remove Lightsail Key…", role: .destructive) { removingKey = true }
                                .confirmationDialog("Remove the Lightsail key from this iPhone?", isPresented: $removingKey, titleVisibility: .visible) {
                                    Button("Remove Key", role: .destructive) {
                                        store.removeLightsailKey()
                                        store.show(String(localized: "Key removed from the Keychain."))
                                    }
                                } message: { Text("This iPhone can't stop and start servers or read their data allowance until you import the key again. The key itself keeps working; delete it in AWS if it shouldn't.") }
                        } header: { Text("Lightsail") } footer: {
                            Text("Imported from the Mac, for stopping and starting servers. It's in this iPhone's Keychain.")
                        }
                    }
                    ForEach(CloudProvider.withTokens.filter { store.hasToken($0) }, id: \.self) { p in
                        Section {
                            Button(p.isKeyed ? String(localized: "Remove \(p.label) Key…") : String(localized: "Remove \(p.label) Token…"), role: .destructive) { removingToken = p }
                                .confirmationDialog(p.isKeyed ? String(localized: "Remove the \(p.label) key from this iPhone?") : String(localized: "Remove the \(p.label) token from this iPhone?"), isPresented: Binding(get: { removingToken == p }, set: { if !$0 { removingToken = nil } }), titleVisibility: .visible) {
                                    Button(p.isKeyed ? String(localized: "Remove Key") : String(localized: "Remove Token"), role: .destructive) {
                                        store.removeToken(p)
                                        store.show(p.isKeyed ? String(localized: "Key removed from the Keychain.") : String(localized: "Token removed from the Keychain."))
                                    }
                                } message: {
                                    Text(p.isKeyed ? String(localized: "This iPhone can't stop and start \(p.label) servers or read their data allowance until you import the key again. The key itself keeps working; delete it at \(p.label) if it shouldn't.")
                                         : String(localized: "This iPhone can't stop and start \(p.label) servers or read their data allowance until you import the token again. The token itself keeps working; delete it at \(p.label) if it shouldn't."))
                                }
                        } header: { Text(p.label) } footer: {
                            Text("Imported from the Mac, for stopping and starting servers. It's in this iPhone's Keychain.")
                        }
                    }
                    Section {
                        Toggle("Lock with Face ID", isOn: $store.lockEnabled)
                    } footer: { Text("Asks for Face ID (or your passcode) when VPN Sync opens. Your servers' keys stay in this iPhone's Keychain either way.") }
                    Section("Usage limits") {
                        Picker("Warn at", selection: $store.warnAt) {
                            Text("Off").tag(0)
                            ForEach([50, 70, 80, 90], id: \.self) { Text("\($0)%").tag($0) }
                        }
                    }
                    Section("Display") {
                        Picker("Speed units", selection: $rateUnit) {
                            Text("MB/s").tag("bytes")
                            Text("Mbit/s").tag("bits")
                        }
                        .pickerStyle(.segmented)
                    }
                    Section {
                        // iOS keeps each app's language in the Settings app (VPN Sync → Language)
                        Button {
                            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                        } label: {
                            LabeledContent("Language") {
                                Text(Locale.current.localizedString(forIdentifier: Bundle.main.preferredLocalizations.first ?? "en") ?? "")
                            }
                        }
                    } footer: {
                        Text("Opens VPN Sync in the Settings app, where you can choose English or Simplified Chinese.")
                    }
                    Section {
                        Link("How VPN Sync Works", destination: Self.website("how-it-works/"))
                        Link("VPN Sync Website", destination: Self.website(""))
                        Link("Privacy", destination: Self.website("privacy/"))
                    }
                    Section {
                        LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    } footer: {
                        Text("Installed with a free Apple ID, VPN Sync has to be reinstalled from Xcode every 7 days.")
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $toTV) { SendToTVSheet(server: store.servers.first?.name ?? "", manage: true) }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.vpnSyncServers, .data]) { result in
                if case .success(let url) = result { store.startImport(url) }
            }
            .confirmationDialog("Remove \(removing ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                Button("Remove from This iPhone", role: .destructive) { if let r = removing { store.remove(r) }; removing = nil }
            } message: {
                Text("Only this iPhone forgets it, with its key. The server and its devices aren't touched.")
                #if VPNSYNC_TUNNEL
                    .adding(store.demo ? nil : removing.flatMap { ThisDevice.shared.blockStays(store.linkServers, server: $0) })
                #endif
            }
        }
        .toasts()
    }
}

/// Reads a picked or opened file (they may need security-scoped access). A file opened from AirDrop
/// or Mail arrives as a copy in the app's own folders, where nothing would ever delete it.
func readImport(_ url: URL) -> Data? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard let data = try? Data(contentsOf: url) else { return nil }
    let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path + "/"
    if url.resolvingSymlinksInPath().path.hasPrefix(home) { try? FileManager.default.removeItem(at: url) }
    return data
}

extension Store {
    /// The QR code of VPN Sync on a TV.
    func startTV(_ url: URL) {
        guard let to = TvAddress(link: url) else { show(String(localized: "That isn't the code of a TV on your network.")); return }
        guard !servers.isEmpty else { show(String(localized: "Add your server to this app first, then scan the TV's code again.")); return }
        pendingTV = to
    }

    func startImport(_ url: URL) {
        pendingImport = readImport(url)
        if pendingImport == nil {
            Log.importing.error("a file to import couldn't be read")
            show(String(localized: "Couldn't read that file."))
        }
    }
}

struct ImportSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let data: Data
    @State private var passphrase = ""
    @State private var error: String?
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        TextField("XXXX-XXXX-XXXX-XXXX", text: $passphrase)
                            .font(.system(.title3, design: .monospaced))
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .focused($focused).submitLabel(.done).onSubmit(open)
                    } header: { Text("Passphrase") } footer: {
                        Text(error ?? String(localized: "The Mac showed it when it exported the file.")).foregroundStyle(error == nil ? Color.secondary : .red)
                    }
                    if working { HStack { ProgressView(); Text("Unlocking…") } }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Import Servers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) { Button("Import", action: open).disabled(passphrase.isEmpty || working) }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(working)
    }

    private func open() {
        guard !passphrase.isEmpty else { return }
        working = true; error = nil
        let data = data, phrase = passphrase
        Task {
            // the key derivation takes a moment; keep it off the main thread
            let result = await Task.detached { Result { try ServerBundle.open(data, passphrase: phrase) } }.value
            working = false
            switch result {
            case .failure(let e):
                Log.importing.error("a servers file didn't open: \(Log.kind(e), privacy: .public)")
                error = e.localizedDescription
            case .success(let payload):
                do {
                    let n = try store.importBundle(payload)
                    Log.importing.info("imported \(n, privacy: .public) servers")
                    store.show(n == 1 ? String(localized: "Imported 1 server.") : String(localized: "Imported \(n) servers."))
                    dismiss()
                } catch {
                    Log.importing.error("the servers couldn't be taken over: \(Log.kind(error), privacy: .public)")
                    self.error = error.localizedDescription
                }
            }
        }
    }
}

struct WelcomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var session: Session
    @State private var picking = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "lock.shield").font(.system(size: 56, weight: .light)).foregroundStyle(.tint)
                Text("VPN Sync").font(.largeTitle.weight(.bold))
                #if VPNSYNC_TUNNEL
                ThisDeviceCard()          // (what is left of a connection whose servers are gone)
                #endif
                Text("See who's on your VPN servers, how much data they use, pause them, set limits, and add or remove devices, from your iPhone.")
                    .font(.body).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Get your servers from the Mac").font(.headline)
                    step(1, "Open VPN Sync on the Mac, then Settings → Other Devices.")
                    step(2, "Click Export to Other Devices… and AirDrop the file to this iPhone.")
                    step(3, "Open it with VPN Sync and type the passphrase the Mac shows.")
                }
                .card()
                Button { picking = true } label: { Label("Import Servers…", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                    .buttonStyle(MainButtonStyle()).controlSize(.large)
                if !Sample.chosen { VStack(spacing: 6) {
                    Button { session.trySample() } label: { Text("Try It With Sample Servers").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).controlSize(.large)
                    Text("Made-up servers, to look around. Your own aren't touched.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } }
            }
            .padding(24)
        }
        .sampleBar()
        .background(Backdrop())
        .fileImporter(isPresented: $picking, allowedContentTypes: [.vpnSyncServers, .data]) { result in
            if case .success(let url) = result { store.startImport(url) }
        }
    }
    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.subheadline.weight(.bold)).frame(width: 22, height: 22).background(Circle().fill(.tint.opacity(0.2)))
            Text(text).font(.subheadline)
        }
    }
}
