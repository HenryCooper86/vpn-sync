// Send to TV: a device's WireGuard profile, or servers to manage there, to VPN Sync on a TV that shows its address and code.
// From the device's page, from Settings, or from the TV's QR code, which the Camera opens the app with. Nothing is sent before Send.
import SwiftUI

struct SendToTVSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var server: String
    /// Nil: chosen here (the TV's QR code doesn't say whose it is).
    @State var device: String?
    private let choosing: Bool
    /// Servers to manage from the TV go, not a profile.
    @State private var manage: Bool
    @State private var picked: Set<String> = []
    @State private var at: String
    @State private var code: String
    @State private var working = false
    @State private var sent = false
    @State private var error: String?

    init(server: String, device: String? = nil, to: TvAddress? = nil, manage: Bool = false) {
        _server = State(initialValue: server); _device = State(initialValue: device); choosing = device == nil && !manage
        _manage = State(initialValue: manage)
        _at = State(initialValue: to?.at ?? ""); _code = State(initialValue: to?.shownCode ?? "")
    }

    private var live: ServerLive? { store.live[server] }
    private var title: String { device.map { live?.title($0) ?? $0 } ?? "" }
    private var to: TvAddress? { TvAddress(at: at, code: code) }
    private var going: [ServerConfig] { ServerList.withJumps(picked, in: store.servers) }
    private var ready: Bool { to != nil && (manage ? !picked.isEmpty : device != nil) }

    var body: some View {
        NavigationStack {
            Form { Group { if sent { done } else { form } }.listRowBackground(Dusk.panel) }
                .duskList()
                .navigationTitle("Send to TV")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if sent { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                    else {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                        ToolbarItem(placement: .confirmationAction) { Button("Send") { send() }.disabled(!ready) }
                    }
                }
                .disabled(working)
                .overlay { if working { ProgressView() } }
        }
        .toasts()
        .interactiveDismissDisabled(working)
        .task(id: server) { if choosing { if live?.devices.isEmpty == true { _ = await live?.refreshDevices() }; suggest() } }
        .onAppear { if picked.isEmpty { picked = Set(store.servers.map(\.name)) } }
        .onChange(of: store.pendingImport) { _, d in if d != nil { dismiss() } }
    }

    @ViewBuilder private var done: some View {
        Section {
            Label { (manage ? Text("Your servers are on the TV") : Text("\(title) is on the TV")).font(.headline) } icon: { Image(systemName: "checkmark.circle").foregroundStyle(.green) }
            (manage ? Text("Choose a PIN on the TV now. Anyone can look at the servers there; changing something asks for it.")
                : Text("Press Connect on the TV. The first time, Android asks there whether VPN Sync may set up a VPN.")).font(.subheadline).foregroundStyle(.secondary)
        } footer: { manage ? Text("To take them off again, choose Manage Servers there.") : Text("The TV has its own copy now. Nothing was kept on this device.") }
    }

    @ViewBuilder private var form: some View {
        if choosing {
            Section("What to send") {
                Picker("Send", selection: $manage) { Text("A device's profile").tag(false); Text("Servers to manage").tag(true) }
            }
        }
        if manage {
            Section {
                ForEach(store.servers) { s in
                    Toggle(isOn: Binding(get: { going.contains(s) }, set: { if $0 { picked.insert(s.name) } else { picked.remove(s.name) } })) {
                        Text(s.name)
                        if let j = s.jump, !j.isEmpty { Text("through \(j)") }
                    }
                }
            } header: { Text("Servers") } footer: {
                Text("The TV gets their keys, to show how they are and to pause devices, restart and update. They take the place of the servers that are on it. One that's reached through another brings that one along.")
            }
        }
        if choosing, !manage {
            Section("Whose profile") {
                if store.servers.count > 1 {
                    Picker("Server", selection: Binding(get: { server }, set: { if $0 != server { server = $0; device = nil } })) { ForEach(store.servers.map(\.name), id: \.self) { Text($0) } }
                }
                if let live { DevicePick(live: live, device: $device) }
            }
        }
        Section {
            TextField("Address, like \("192.168.1.20:47800")", text: $at).keyboardType(.numbersAndPunctuation).accessibilityLabel("Address on the TV")
            if TvAddress.isWrong(at) { Text("That isn't an address on a home network.").font(.footnote).foregroundStyle(.orange) }
            TextField("Code, like \("7K2M-9QXA-4TBE")", text: $code).textInputAutocapitalization(.characters).keyboardType(.asciiCapable).accessibilityLabel("Code on the TV")
        } header: { if choosing || manage { Text("The TV") } else { Text("\(title) on \(server)") } } footer: {
            manage ? Text("On the TV, open VPN Sync and choose Add from Phone or Computer. It shows both. Send only to your own TV: whoever has these keys controls your servers.")
                : Text("On the TV, open VPN Sync and choose Add from Phone or Computer. It shows both. Send only to your own TV: the profile is a key to your VPN.")
        }
        .autocorrectionDisabled()
        if !manage, let device, live?.wgOnline(device) == true {
            Text("\(title) is connected with WireGuard right now. If that isn't this TV, send another device's profile: two can't use one at the same time.").font(.footnote).foregroundStyle(.orange)
        }
        if let error { Text(error).foregroundStyle(.red) }
    }

    /// The device that is a TV, when there is just one.
    private func suggest() {
        guard device == nil, let live else { return }
        let tvs = live.devices.map(\.name).filter { [.tv, .androidTV].contains(live.kind($0)) }
        if tvs.count == 1 { device = tvs[0] }
    }

    private func send() {
        if manage { sendServers(); return }
        guard let to, let device, !working else { return }
        working = true; error = nil
        let server = server
        store.change {
            defer { working = false }
            do {
                guard let conf = try await Profiles.wireGuard(device, server: server, store: store) else {
                    error = String(localized: "\(title) has no WireGuard profile, which is what the TV connects with."); return
                }
                ended(store.demo ? .answer(.sent) : try await TvSender.send(to, server: server, device: device, conf: conf), to)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func sendServers() {
        guard let to, ready, !working else { return }
        working = true; error = nil
        let list = going
        store.change {
            defer { working = false }
            do {
                if store.demo { ended(.answer(.sent), to); return }
                // (what it connects with, and nothing of their cloud)
                let out = try list.map { s in
                    guard let key = Keychain.key(for: s.name) else { throw StoreError.noKey(s.name) }
                    return ExportedServer(name: s.name, host: s.host, user: s.user, port: s.port, jump: s.jump, privateIP: s.privateIP, lastIP: s.lastIP,
                                          hostKey: s.hostKey, key: key, altPort: s.altPort)
                }
                ended(try await TvSender.send(to, servers: out), to)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func ended(_ o: TvSender.Outcome, _ to: TvAddress) {
        switch o {
        case .answer(.sent): sent = true; code = ""
        case .answer(let a): error = a.said(to.at, servers: manage)
        case .notAllowed: error = String(localized: "VPN Sync may not use your local network, where the TV is. Allow it in Settings → Privacy & Security → Local Network, then send again.")
        }
    }
}

/// (its own view, so it follows the server's list as it comes)
private struct DevicePick: View {
    @ObservedObject var live: ServerLive
    @Binding var device: String?
    var body: some View {
        if live.devices.isEmpty { HStack { ProgressView(); Text("Asking \(live.name)…").foregroundStyle(.secondary) } }
        else {
            Picker("Device", selection: $device) {
                if device == nil { Text("Choose…").tag(String?.none) }
                ForEach(live.devices.map(\.name), id: \.self) { Text(live.title($0)).tag(String?.some($0)) }
            }
        }
    }
}
