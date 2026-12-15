// Find a Better Site…: the sites Reality could look like, tried from the server (`vpn-sync reality NAME sites`),
// fastest first, and a button to change to one (`vpn-sync reality NAME site HOST`, the step Change Ports takes too).
import SwiftUI

struct CoverSiteSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    /// The site Reality has now, as the server said; called with the new one once it was changed.
    var onChanged: (String) -> Void = { _ in }

    @State private var result: CoverSites?
    @State private var loading = true
    @State private var error: String?
    @State private var asking: CoverSite?
    @State private var changing: String?
    @State private var done: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reality's Cover Site").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Reality looks like a visit to the site it's set to. These were tried from \(server) just now: a good one answers with TLS 1.3 and HTTP/2, and quickly. The fastest is usually best.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Trying sites from \(server)…").font(.callout).foregroundStyle(.secondary) }
            }
            if let result {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(result.sites) { s in
                            row(s)
                            if s.id != result.sites.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let done { Text(done).font(.callout).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true) }

            HStack {
                if changing != nil { ProgressView().controlSize(.small); Text("Changing Reality on \(server)…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(changing != nil)
            }
        }
        .padding(24)
        .frame(width: 520)
        .glassSheet()
        .task { await load() }
        .alert("Use \(asking?.host ?? "") as Reality's cover site?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { s in
            Button("Use This") { use(s.host) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Reality restarts, so devices on it reconnect. Devices with a subscription get the change at their next refresh; a vless link or QR code given out by hand has to be given again.")
        }
    }

    private func row(_ s: CoverSite) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: s.host).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            if s.isCurrent { Text("Now").font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(.green.opacity(0.2))).foregroundStyle(.green) }
            Spacer(minLength: 8)
            if s.ok { if let t = s.time { Text(t).font(.callout).foregroundStyle(.secondary).monospacedDigit() } }
            else { Text(s.reason).font(.callout).foregroundStyle(.orange) }
            if s.canUse { Button("Use This") { asking = s }.disabled(changing != nil) }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private func load() async {
        loading = true; error = nil; defer { loading = false }
        // (the server tries them in parallel and is done in about ten seconds; --json is the command's answer for programs)
        let (code, out) = await m.runCLI(["reality", server, "sites", "--json"], quiet: true, timeout: 90)
        guard !Task.isCancelled else { return }
        if code == 0, let r = CoverSites.parseJSON(out) { result = r }
        else { error = code == 0 ? String(localized: "The server's answer couldn't be read.") : m.toolError(server, out) }
    }

    private func use(_ host: String) {
        changing = host; error = nil; done = nil
        Task {
            let (code, out) = await m.cli(["reality", server, "site", host], label: String(localized: "Changing Reality on \(server)…"))
            changing = nil
            // a lost connection says nothing of whether it was done: the server's own word decides
            var now = host
            if code != 0 {
                let (c, st) = await m.runCLI(["reality", server, "status"], quiet: true)
                let f = st.split(separator: "\n").last { $0.hasPrefix("REALITY\ton\t") }?.components(separatedBy: "\t") ?? []
                if c == 0, f.count >= 4, f[3] == host { now = f[3] }
                else { error = m.toolError(server, out); return }
            }
            done = String(localized: "Reality looks like \(code == 0 ? parseKV(out)["SITE"] ?? now : now) now.")
            result = result?.using(host)
            onChanged(host)
            m.restartWatcher(server)
            if m.server == server { await m.check() }
            m.notices = [done ?? "", String(localized: "Give each device its new profile from the Desktop folder or QR code.")]
        }
    }
}
