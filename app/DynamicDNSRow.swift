import SwiftUI

/// Dynamic DNS in Edit Server: the name the profiles have, where it leads, and turning it on or off.
struct DynamicDNSRow: View {
    @EnvironmentObject var m: Model
    let server: String
    @State private var state: DynamicDNS??          // nil: not read yet; .some(nil): off
    @State private var cloudflare = false
    @State private var name = ""
    @State private var token = ""
    @State private var working = true
    @State private var error: String?

    private var typed: Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return n.range(of: cloudflare ? #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"# : #"^[A-Za-z0-9-]+(\.duckdns\.org)?$"#, options: .regularExpression) != nil
            && !token.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                switch state {
                case .some(.some(let d)):
                    Text(d.name).foregroundStyle(d.leadsHere && d.problem == nil ? .green : .orange).textSelection(.enabled)
                    Button("Turn Off Dynamic DNS") { Task { await change(["ddns", server, "off"], String(localized: "Turning off dynamic DNS…")) } }.disabled(working)
                case .some(.none):
                    Picker("Provider", selection: $cloudflare) {
                        Text(verbatim: "DuckDNS").tag(false)
                        Text(verbatim: "Cloudflare").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                case .none:
                    if !working, error == nil { Text("Not known yet").foregroundStyle(.secondary) }
                }
                if working { ProgressView().controlSize(.small) }
            }
            switch state {
            case .some(.some(let d)):
                if let p = d.problem { Text("The last update failed: \(p). It's tried again every 15 minutes.").font(.caption).foregroundStyle(.orange) }
                else if !d.leadsHere { Text("It doesn't lead to the server's IP \(d.ip) yet. Sync the server to move it.").font(.caption).foregroundStyle(.orange) }
                else { Text("It leads to \(d.ip), the server's IP.").font(.caption).foregroundStyle(.secondary) }
            case .some(.none):
                HStack(spacing: 8) {
                    TextField("Dynamic DNS name", text: $name, prompt: Text(verbatim: cloudflare ? "vpn.example.com" : "mytokyo")).textFieldStyle(.roundedBorder).frame(width: 170)
                        .accessibilityLabel("Dynamic DNS name")
                    SecureField("Dynamic DNS token", text: $token, prompt: Text(verbatim: "••••••••")).textFieldStyle(.roundedBorder).frame(width: 150)
                        .accessibilityLabel("Dynamic DNS token")
                    Button("Use This Name") {
                        Task { await change(["ddns", server, cloudflare ? "cloudflare" : "duckdns", name.trimmingCharacters(in: .whitespaces)], String(localized: "Turning on dynamic DNS…"), token) }
                    }
                    .disabled(working || !typed)
                }
                Text(cloudflare ? "A name in a domain of yours on Cloudflare, and an API token that may edit its DNS (Zone → DNS → Edit)."
                     : "A free name from duckdns.org, and the token of that account. On some networks in China duckdns.org names don't always resolve; a domain of your own works better.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .none: EmptyView()
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .task { await load() }
    }

    private func load() async {
        working = true
        let (code, out) = await m.runCLI(["ddns", server, "status"], quiet: true)
        working = false
        if code == 0, let s = DynamicDNS.parse(out) { state = .some(s) }
        else if code != 0 { error = m.toolError(server, out) }
    }

    private func change(_ args: [String], _ label: String, _ input: String? = nil) async {
        working = true; error = nil
        let clean = input.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined() + "\n" }
        let (code, out) = await m.cli(args, label: label, input: clean)
        token = ""
        if code == 0, let s = DynamicDNS.parse(out) { state = .some(s); working = false }
        else if code == 0 { await load() }
        else { working = false; error = m.toolError(server, out) }
    }
}
