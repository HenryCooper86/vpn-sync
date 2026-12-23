// The cloud a server is on, in the Add and Edit sheets (Lightsail by its region; Hetzner, DigitalOcean and Vultr by
// the provider's id for it, picked from vpn-sync cloud list), and Settings → Cloud: the Lightsail key, and each other
// provider's API token (vpn-sync cloud token …). A token is typed in a secure field and handed to vpn-sync on stdin
// only: never in arguments, the environment, logs or preferences.
import SwiftUI

/// A server the provider's token reaches (vpn-sync cloud list: SERVER<TAB>id<TAB>name<TAB>ip|-<TAB>state<TAB>region<TAB>here|-).
struct CloudListed: Identifiable, Hashable {
    var id, name, ip, state, region: String
    /// The server on this Mac that already has it, if one does
    var here: String?

    static func parse(_ out: String) -> [CloudListed] {
        out.split(separator: "\n").compactMap { l in
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 7, f[0] == "SERVER" else { return nil }
            return CloudListed(id: f[1], name: f[2], ip: f[3] == "-" ? "" : f[3], state: f[4], region: f[5], here: f[6] == "-" ? nil : f[6])
        }
    }
}

extension Model {
    /// The servers the provider's token reaches, or why they can't be listed.
    func cloudList(_ p: CloudProvider) async -> (servers: [CloudListed], error: String?) {
        let (code, out) = await runCLI(["cloud", "list", p.rawValue], quiet: true)
        guard code == 0 else { return ([], lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")) }
        return (CloudListed.parse(out), nil)
    }

    /// Whether a token (the key, for Lightsail) is saved for the provider (vpn-sync cloud token status).
    func hasCloudToken(_ p: CloudProvider) async -> Bool {
        let (_, out) = await runCLI(["cloud", "token", "status", p.rawValue], quiet: true)
        return out.contains("TOKEN\t\(p.rawValue)\tsaved") || out.contains("TOKEN\t\(p.rawValue)\taws-cli")
    }
}

/// Where a server runs, for the Add and Edit sheets: on none of the clouds, on Lightsail (its region), or on Hetzner,
/// DigitalOcean or Vultr (the server picked from the provider's own list, never an id typed in).
struct CloudFields: View {
    @EnvironmentObject var m: Model
    /// "" (none of them), "lightsail", "hetzner", "digitalocean", "vultr"
    @Binding var provider: String
    @Binding var region: String
    @Binding var instance: String
    @Binding var providerID: String
    /// Filled from the server picked, when it is still empty
    @Binding var host: String
    /// The server being edited (its own entry in the provider's list is not "taken")
    var editing: String?

    @State private var listed: [CloudListed] = []
    @State private var listError: String?
    @State private var loading = false
    @State private var noToken = false

    private var p: CloudProvider? { CloudProvider(rawValue: provider) }

    var body: some View {
        FormRow(label: "Cloud") {
            VStack(alignment: .leading, spacing: 6) {
                // (another provider: the server picked at the one before isn't one of its; the Edit sheet's saved
                // provider and id come in together, not through here)
                Picker("Cloud provider", selection: Binding(get: { provider }, set: { (new: String) in
                    if new != provider { providerID = "" }
                    provider = new
                })) {
                    Text("None of these").tag("")
                    ForEach(CloudProvider.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }.menuInk()
                .labelsHidden().frame(width: 200)
                if p == .lightsail {
                    TextField("Lightsail region, e.g. ap-northeast-1", text: $region).textFieldStyle(.roundedBorder).frame(width: 280)
                    TextField("Lightsail instance name (optional)", text: $instance).textFieldStyle(.roundedBorder).frame(width: 280)
                } else if let p {
                    picker(p)
                }
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .task(id: provider) { await load() }
    }

    private var hint: String? {
        switch p {
        case .lightsail?: return String(localized: "Optional. With a Lightsail key, VPN Sync stops and starts it, finds its new IP, takes snapshots and opens its ports in the Lightsail firewall.")
        case let p? where p.isKeyed: return String(localized: "With a \(p.label) key (Settings → Cloud), VPN Sync stops and starts it and opens its ports in the \(p.label) firewall.")
        case let p?: return String(localized: "With a \(p.label) token (Settings → Cloud), VPN Sync stops and starts it, takes snapshots and opens its ports in the \(p.label) firewall.")
        case nil: return nil
        }
    }

    @ViewBuilder private func picker(_ p: CloudProvider) -> some View {
        if noToken {
            HStack(spacing: 6) {
                Text(p.isKeyed ? String(localized: "No \(p.label) key saved.") : String(localized: "No \(p.label) token saved.")).font(.callout).foregroundStyle(.secondary)
                SettingsLink { Text("Save One in Settings…") }.buttonStyle(.link).font(.callout)
                Button("Look Again") { Task { await load() } }.buttonStyle(.link).font(.callout)
            }
        } else {
            HStack {
                Picker("Server at the provider", selection: Binding(get: { providerID }, set: { pick($0) })) {
                    Text(loading ? String(localized: "Asking \(p.label)…") : String(localized: "Choose the server…")).tag("")
                    // (one saved before that the token doesn't reach any more stays choosable as it is)
                    if !providerID.isEmpty && !listed.contains(where: { $0.id == providerID }) {
                        Text("id \(providerID)").tag(providerID)
                    }
                    ForEach(listed) { s in
                        Text(label(s)).tag(s.id).disabled(s.here != nil && s.here != editing)
                    }
                }.menuInk()
                .labelsHidden().frame(width: 360)
                Button { Task { await load() } } label: { LucideIcon("refresh-cw", size: 13, label: String(localized: "List \(p.label)'s servers again")) }
                    .buttonStyle(.borderless).iconInk().disabled(loading)
            }
            if let listError { Text(listError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func label(_ s: CloudListed) -> String {
        let at = s.ip.isEmpty ? s.state : "\(s.ip), \(s.state)"
        if let h = s.here, h != editing { return String(localized: "\(s.name) (\(at)) — VPN Sync's \(h)") }
        return "\(s.name) (\(at), \(s.region))"
    }

    private func pick(_ id: String) {
        providerID = id
        if host.isEmpty, let s = listed.first(where: { $0.id == id }), !s.ip.isEmpty { host = s.ip }
    }

    private func load() async {
        listed = []; listError = nil; noToken = false; loading = false
        guard let p, p != .lightsail else { return }
        // (vpn-sync runs on after .task(id:) is cancelled: an answer for a provider that isn't chosen any more is dropped)
        let asked = provider
        var current: Bool { !Task.isCancelled && provider == asked }
        loading = true; defer { if current { loading = false } }
        let has = await m.hasCloudToken(p)
        guard current else { return }
        guard has else { noToken = true; return }
        let r = await m.cloudList(p)
        guard current else { return }
        listed = r.servers; listError = r.error
        if r.error == nil, r.servers.isEmpty { listError = p.isKeyed ? String(localized: "The key reaches no server at \(p.label).") : String(localized: "The token reaches no server at \(p.label).") }
    }
}

/// Settings → Cloud: one provider at a time. Lightsail's key as before; the others' API tokens.
struct CloudSettings: View {
    @EnvironmentObject var m: Model
    @State private var shown = CloudProvider.lightsail.rawValue

    var body: some View {
        VStack(spacing: 0) {
            Picker("Provider", selection: $shown) {
                // (seven of them in one row: "Tencent Cloud" is Tencent here; the page under it has the whole name)
                ForEach(CloudProvider.allCases, id: \.rawValue) { Text(verbatim: $0.isKeyed ? $0.label.replacingOccurrences(of: " Cloud", with: "") : $0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 22).padding(.top, 14)
            if let p = CloudProvider(rawValue: shown), p != .lightsail { CloudTokenSettings(provider: p).id(p) }
            else { LightsailSettings() }
        }
    }
}

/// A provider's API token (vpn-sync cloud token set|remove|status), what it needs (vpn-sync cloud policy), a lookup to
/// check it, and the snapshots of its servers. Tencent Cloud, Alibaba Cloud and Huawei Cloud have an access key in its
/// place: an id and a secret, which the command takes as two lines.
struct CloudTokenSettings: View {
    let provider: CloudProvider
    @EnvironmentObject var m: Model
    @State private var saved: Bool?
    @State private var token = ""
    @State private var keyID = ""
    @State private var policy = ""
    @State private var message: (text: String, ok: Bool)?
    @State private var working = false
    @State private var tests: [String: String] = [:]
    @State private var testOK: Set<String> = []
    @State private var confirmRemove = false

    private var servers: [String] { m.servers.filter { m.provider($0) == provider } }
    private var keyed: Bool { provider.isKeyed }
    /// How the provider's own keys begin, as a hint in the empty field (not a rule: the command checks the shape)
    private var idPrompt: String { provider == .tencent ? "AKID…" : provider == .alibaba ? "LTAI…" : "" }

    var body: some View {
        Form {
            Section {
                if keyed {
                    Text("With a \(provider.label) access key, VPN Sync can stop, start and restart your servers there (Power), shows when one is stopped, and opens and closes their VPN ports in the \(provider.label) firewall.")
                        .fixedSize(horizontal: false, vertical: true)
                    Text(provider == .huawei
                         ? String(localized: "Huawei Cloud's API has no snapshots and no data allowance to read for these servers, and they are bought in its console: add one here with its region and id.")
                         : String(localized: "It also takes a snapshot before it installs on a server or changes a port, shows the month's data against the plan, and buys a server for you (Tools → Create Cloud Server…)."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                Text("With a \(provider.label) API token, VPN Sync can stop, start and restart your servers there (Power), shows when one is stopped, opens and closes their VPN ports in the \(provider.label) firewall, and takes a snapshot before installs and port changes.")
                    .fixedSize(horizontal: false, vertical: true)
                if provider == .digitalocean {
                    Text("DigitalOcean has no data allowance to read for one droplet, so there is no allowance card for it.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                }
                if saved == true {
                    LabeledContent(keyed ? String(localized: "Key") : String(localized: "Token"), value: String(localized: "Saved in the Keychain"))
                    HStack {
                        Spacer()
                        if keyed { Button("Remove Key", role: .destructive) { confirmRemove = true }.disabled(working) }
                        else { Button("Remove Token", role: .destructive) { confirmRemove = true }.disabled(working) }
                    }
                } else if saved == false {
                    Text(keyed ? String(localized: "No key saved yet.") : String(localized: "No token saved yet.")).foregroundStyle(.secondary)
                }
            }
            Section(keyed ? (saved == true ? String(localized: "Replace the key") : String(localized: "Add a key"))
                          : (saved == true ? String(localized: "Replace the token") : String(localized: "Add a token"))) {
                if keyed {
                    TextField("Access key ID", text: $keyID, prompt: Text(verbatim: idPrompt))
                    SecureField("Secret access key", text: $token, prompt: Text(verbatim: "••••••••"))
                } else {
                    SecureField("\(provider.label) API token", text: $token, prompt: Text(verbatim: "••••••••"))
                }
                HStack {
                    Text("\(provider.label) is asked whether it takes it first. Stored in your login Keychain, never in a file.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if keyed {
                        Button("Save Key") { Task { await save() } }
                            .glassButton(prominent: true)
                            .disabled(working || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || keyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                    Button("Save Token") { Task { await save() } }
                        .glassButton(prominent: true)
                        .disabled(working || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            if !servers.isEmpty {
                Section("Check the lookup") {
                    ForEach(servers, id: \.self) { s in
                        HStack {
                            Text(s)
                            Spacer()
                            if let r = tests[s] { Text(r).font(.callout).foregroundStyle(testOK.contains(s) ? .green : .red) }
                            Button("Test") { Task { await test(s) } }.disabled(working || saved != true)
                        }
                    }
                }
                if saved == true, provider != .huawei { SnapshotsSection(servers: servers, provider: provider) }
            }
            if let message { Text(message.text).foregroundStyle(message.ok ? .green : .red) }
            Section(keyed ? String(localized: "How to create the key") : String(localized: "How to make the token")) {
                Text(policy.isEmpty ? String(localized: "Reading…") : policy)
                    .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(height: 520)
        .task { await refresh(); await readPolicy() }
        .alert(keyed ? String(localized: "Remove the \(provider.label) key?") : String(localized: "Remove the \(provider.label) token?"), isPresented: $confirmRemove) {
            if keyed { Button("Remove Key", role: .destructive) { Task { await remove() } } }
            else { Button("Remove Token", role: .destructive) { Task { await remove() } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(keyed ? String(localized: "VPN Sync can't stop, start or look up your \(provider.label) servers, or change their firewall, until you save a key again.")
                       : String(localized: "VPN Sync can't stop, start or look up your \(provider.label) servers, or change their firewall, until you save a token again."))
        }
    }

    private func refresh() async { saved = await m.hasCloudToken(provider) }

    private func readPolicy() async {
        let (code, out) = await m.runCLI(["cloud", "policy", provider.rawValue], quiet: true)
        policy = code == 0 ? out.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ") : lastLines(out, 1)
    }

    private func save() async {
        working = true; defer { working = false }
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines), id = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        token = ""
        // The token goes over stdin only: never in arguments, logs or history. A key is two lines: its id, then its secret.
        let (code, out) = await m.runCLI(["cloud", "token", "set", provider.rawValue], input: (keyed ? id + "\n" : "") + t + "\n", quiet: true)
        if code == 0 { keyID = "" }
        message = code == 0
            ? (String(localized: "Saved. Use Test to check it can see your servers."), true)
            : (lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: ""), false)
        await refresh()
        if code == 0 { for s in servers { await m.refreshInstanceState(s) } }
    }

    private func remove() async {
        working = true; defer { working = false }
        let (_, out) = await m.runCLI(["cloud", "token", "remove", provider.rawValue], quiet: true)
        await refresh()
        // the command exits non-zero when the Keychain delete fails: believe what's saved, not the click
        if saved == false {
            tests = [:]; testOK = []
            for s in servers { m.instanceStates[s] = nil }
            message = (keyed ? String(localized: "Key removed from the Keychain.") : String(localized: "Token removed from the Keychain."), true)
        } else {
            let why = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            message = (keyed ? String(localized: "The key is still in the Keychain. \(why)") : String(localized: "The token is still in the Keychain. \(why)"), false)
        }
    }

    private func test(_ s: String) async {
        working = true; defer { working = false }
        let (code, out) = await m.runCLI(["cloud", "state", s], quiet: true)
        let kv = parseKV(out)
        if code == 0, let st = kv["STATE"] {
            tests[s] = kv["IP"].map { String(localized: "\(st), at \($0)") } ?? st; testOK.insert(s)
        } else {
            let why = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            tests[s] = why.isEmpty ? String(localized: "Lookup failed") : why; testOK.remove(s)
        }
    }
}
