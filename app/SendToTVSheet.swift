// Send to TV: a device's WireGuard profile (from its menu), or servers to manage there (Settings → Other Devices), to VPN Sync
// on a TV that shows an address and a code (vpn-sync to-tv).
import SwiftUI

struct SendToTVSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    var server = ""
    var device = ""
    /// Not empty: these servers go, and not a device's profile.
    var servers: [String] = []
    @State private var at = ""
    @State private var code = ""
    @State private var working = false
    @State private var sent = false
    @State private var error: String?
    @FocusState private var first: Bool

    private var to: TvAddress? { TvAddress(at: at, code: code) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Send to TV").font(.system(size: 20, weight: .bold, design: .rounded))
                (servers.isEmpty ? Text("\(m.fullTitle(device, server: server)) on \(server)") : Text(verbatim: servers.formatted(.list(type: .and)))).font(.callout).foregroundStyle(.secondary)
            }
            if sent { done } else { form }
        }
        .padding(24)
        .frame(width: 460)
        .glassSheet()
        .interactiveDismissDisabled(working)
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    LucideIcon("circle-check", size: 18).foregroundStyle(.green)
                    (servers.isEmpty ? Text("\(m.deviceTitle(device, server: server)) is on the TV") : Text("Your servers are on the TV")).font(.headline)
                }
                (servers.isEmpty ? Text("Press Connect on the TV. The first time, Android asks there whether VPN Sync may set up a VPN.")
                 : Text("Choose a PIN on the TV now. Anyone can look at the servers there; changing something asks for it."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).glassPanel(16)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).glassButton(prominent: true) }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            (servers.isEmpty ? Text("On the TV, open VPN Sync and choose Add from Phone or Computer. It shows both. Send only to your own TV: the profile is a key to your VPN.")
             : Text("On the TV, open VPN Sync and choose Add from Phone or Computer. It shows both. Send only to your own TV: whoever has these keys controls your servers."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                TextField("Address, like \("192.168.1.20:47800")", text: $at).accessibilityLabel("Address on the TV").focused($first)
                if TvAddress.isWrong(at) { Text("That isn't an address on a home network.").font(.caption).foregroundStyle(.orange) }
                TextField("Code, like \("7K2M-9QXA-4TBE")", text: $code).accessibilityLabel("Code on the TV")
            }
            .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)).disabled(working)
            .padding(14).glassPanel(16)
            if servers.isEmpty, m.server == server, m.wgOnline(device) {
                Text("\(m.deviceTitle(device, server: server)) is connected with WireGuard right now. If that isn't this TV, send another device's profile: two can't use one at the same time.")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Send") { send() }.keyboardShortcut(.defaultAction).glassButton(prominent: true).disabled(working || to == nil)
            }
        }
        .onAppear { first = true }
    }

    private func send() {
        guard let to, !working else { return }
        working = true; error = nil
        Task {
            // (the code goes in on stdin: a command's words can be read by other programs, and are in the history)
            let (rc, out) = await servers.isEmpty
                ? m.runCLI(["to-tv", server, device, to.at], input: to.code + "\n", quiet: true, timeout: 180)
                : m.runCLI(["to-tv", "--servers"] + servers, input: to.at + "\n" + to.code + "\n", quiet: true, timeout: 180)
            working = false
            if rc == 0 { sent = true; code = "" }
            else { error = TvAnswer(command: out)?.said(to.at, servers: !servers.isEmpty) ?? m.toolError(server, out) }
        }
    }
}
