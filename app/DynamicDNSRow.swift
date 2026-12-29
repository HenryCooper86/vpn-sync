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
    /// Asked before a change that takes away the name Pocket ID is on
    @State private var leaving: Leaving?

    private struct Leaving { let title: String, button: String, name: String; let go: () -> Void }
    private var hasPocketID: Bool { m.watchers[server]?.addons.contains { $0.id == "pocketid" } == true }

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
                    Button("Turn Off Dynamic DNS") {
                        let off = { _ = Task { await change(["ddns", server, "off"], String(localized: "Turning off dynamic DNS…")) } }
                        if hasPocketID { leaving = Leaving(title: String(localized: "Turn off dynamic DNS?"), button: String(localized: "Turn Off"), name: d.name, go: off) }
                        else { off() }
                    }.disabled(working)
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
                    Button("Use This Name") { Task { await use() } }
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
        // (an alert of its own: Edit Server has others)
        .background(Color.clear.alert(leaving?.title ?? "", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), presenting: leaving) { l in
            Button(l.button, role: .destructive) { l.go() }
            Button("Cancel", role: .cancel) {}
        } message: { l in
            Text(DynamicDNS.pocketIDWarning(l.name))
        })
    }

    /// Turns it on with the name typed. Pocket ID keeps its own name while dynamic DNS is off: another one is asked about first.
    private func use() async {
        let typedName = name.trimmingCharacters(in: .whitespaces)
        let provider: DynamicDNS.Provider = cloudflare ? .cloudflare : .duckdns
        let on = { _ = Task { await change(["ddns", server, provider.rawValue, typedName], String(localized: "Turning on dynamic DNS…"), token) } }
        guard hasPocketID else { on(); return }
        working = true
        let (code, out) = await m.runCLI(["addon", server, "info", "pocketid"], quiet: true)
        working = false
        let new = DynamicDNS.fullName(typedName, provider)
        if code == 0, let pocket = ServiceInfo.parse(out).panelName, pocket != new {
            leaving = Leaving(title: String(localized: "Use \(new)?"), button: String(localized: "Use This Name"), name: pocket, go: on)
        } else { on() }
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
