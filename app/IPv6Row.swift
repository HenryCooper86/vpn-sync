import SwiftUI

/// IPv6 in Edit Server: whether the server's VPNs also answer on its IPv6 address, and turning that on or off.
struct IPv6Row: View {
    @EnvironmentObject var m: Model
    let server: String
    @State private var state: ServerIPv6?           // nil: not read yet
    @State private var working = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let s = state {
                    if s.on {
                        Text(s.address ?? "").foregroundStyle(s.matches ? .green : .orange).textSelection(.enabled)
                        Button("Stop Using IPv6") { Task { await change("off", String(localized: "Turning off IPv6…")) } }.disabled(working)
                    } else if let a = s.address {
                        Text(a).foregroundStyle(.secondary).textSelection(.enabled)
                        Button("Also Use IPv6") { Task { await change("on", String(localized: "Turning on IPv6…")) } }.disabled(working)
                    } else {
                        Text("This server has no public IPv6 address.").foregroundStyle(.secondary)
                    }
                } else if !working, error == nil {
                    Text("Not known yet").foregroundStyle(.secondary)
                }
                if working { ProgressView().controlSize(.small) }
            }
            if let p = state?.on == true ? state?.problem : nil {
                Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("OpenVPN profiles get the IPv6 address as a second address, tried after the IPv4 one; each device needs its new OpenVPN profile once. WireGuard profiles and the links stay on IPv4, unless dynamic DNS is on: its name then leads to both addresses.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .task { await load() }
    }

    private func load() async {
        working = true
        let (code, out) = await m.runCLI(["ipv6", server, "status"], quiet: true)
        working = false
        if code == 0, let s = ServerIPv6.parse(out) { state = s }
        else if code != 0 { error = m.toolError(server, out) }
    }

    private func change(_ action: String, _ label: String) async {
        working = true; error = nil
        let (code, out) = await m.cli(["ipv6", server, action], label: label)
        if code == 0, let s = ServerIPv6.parse(out) { state = s; working = false }
        else if code == 0 { await load() }
        else { working = false; error = m.toolError(server, out) }
    }
}
