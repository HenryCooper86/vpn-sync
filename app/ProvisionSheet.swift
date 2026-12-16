// One-Click Cloud Server Provisioning + Server Security Posture Audit (Mac).
import SwiftUI
import Security

struct ProvisionSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss

    @State private var provider: CloudProvider = .lightsail
    @State private var region = CloudProvision.regions(for: .lightsail).first?.id ?? "ap-northeast-1a"
    @State private var plan = CloudProvision.plans(for: .lightsail).first?.id ?? "nano_3_0"
    @State private var serverName = ""
    @State private var working = false
    @State private var statusLine = ""
    @State private var error: String?
    @State private var created: ProvisionedServer?
    @State private var keyPath: URL?
    @State private var confirming = false
    /// Whether a key or token is saved for the chosen provider, read once per provider (not on every redraw)
    @State private var hasCredentials = false

    private var cleanName: String { serverName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nameProblem: String? {
        if cleanName.isEmpty { return nil }
        if cleanName.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_-]{0,30}$"#, options: .regularExpression) == nil {
            return String(localized: "Use letters, digits, - or _, not starting with -.")
        }
        if m.servers.contains(where: { $0.lowercased() == cleanName.lowercased() }) {
            return String(localized: "\(cleanName) already exists.")
        }
        return nil
    }
    /// The plan as shown, with its monthly price where the plan list has one (Hetzner's depends on the location)
    private var priceText: String {
        let label = CloudProvision.plans(for: provider).first { $0.id == plan }?.label ?? plan
        return label.contains("$") ? label : String(localized: "\(label) (price: see Hetzner's plan list)")
    }
    private var regionText: String { CloudProvision.regions(for: provider).first { $0.id == region }?.label ?? region }

    private func loadCredentials() async {
        let p = provider
        let has = p == .lightsail ? await PhoneSettings.lightsailKey() != nil : await PhoneSettings.cloudToken(p) != nil
        if p == provider { hasCredentials = has }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create Cloud Server").font(.system(size: 22, weight: .bold, design: .rounded))
            if let done = created {
                VStack(alignment: .leading, spacing: 10) {
                    Label("\(cleanName) created on \(done.provider.label)", lucide: "circle-check", size: 15)
                        .font(.headline).foregroundStyle(.green)
                    Text("Region: \(done.region) · ID: \(done.id)\(done.ip.map { " · IP: \($0)" } ?? "")")
                        .font(.callout).foregroundStyle(.secondary)
                    if let kp = keyPath {
                        Text("SSH key saved to \(kp.path). Once the server finishes booting (~30 s), click Add Server and paste its IP + key (or use vpn-sync cloud list \(done.provider.rawValue) to check its IP).")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        if let kp = keyPath {
                            Button("Reveal SSH Key") { Outside.reveal([kp]) }.glassButton()
                        }
                        Spacer()
                        Button("Add Server…") { dismiss(); m.showAddServer = true }.glassButton(prominent: true)
                        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                    }
                }
            } else {
                Text("Spins up a fresh Ubuntu 24.04 VPS with a dedicated Ed25519 SSH key directly from your saved cloud credentials.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Provider").foregroundStyle(.secondary)
                        Picker("Provider", selection: $provider) {
                            ForEach(CloudProvider.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                    GridRow {
                        Text("Name").foregroundStyle(.secondary)
                        TextField("e.g. Tokyo-2", text: $serverName).textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Region").foregroundStyle(.secondary)
                        Picker("Region", selection: $region) {
                            ForEach(CloudProvision.regions(for: provider)) { Text($0.label).tag($0.id) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Plan").foregroundStyle(.secondary)
                        Picker("Plan", selection: $plan) {
                            ForEach(CloudProvision.plans(for: provider)) { Text($0.label).tag($0.id) }
                        }
                        .labelsHidden()
                    }
                }
                .disabled(working)
                if let p = nameProblem { Text(p).font(.caption).foregroundStyle(.red) }
                if !hasCredentials {
                    Text("No \(provider.label) key/token saved yet. Add one in Settings → Cloud first.")
                        .font(.callout).foregroundStyle(.orange)
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    if working { ProgressView().controlSize(.small); Text(statusLine).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                    Button("Create Server…") { confirming = true }
                        .glassButton(prominent: true)
                        .disabled(working || cleanName.isEmpty || nameProblem != nil || !hasCredentials)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .glassSheet()
        .onChange(of: provider) {
            region = CloudProvision.regions(for: provider).first?.id ?? ""
            plan = CloudProvision.plans(for: provider).first?.id ?? ""
            error = nil
            hasCredentials = false
        }
        .task(id: provider) { await loadCredentials() }
        .alert("Create \(cleanName) on \(provider.label)?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Create Server") { Task { await create() } }
        } message: {
            Text("This starts a billed server.\n\nProvider: \(provider.label)\nName: \(cleanName)\nRegion: \(regionText)\nPlan: \(priceText)\n\nYou pay the provider for it until you delete it there.")
        }
    }

    private func create() async {
        guard !working else { return }
        let name = cleanName, prov = provider
        working = true; error = nil
        defer { working = false }
        // nothing is created before these: the provider's key or token, and no server of this name there yet
        let awsKey = prov == .lightsail ? await PhoneSettings.lightsailKey() : nil
        let token = prov == .lightsail ? nil : await PhoneSettings.cloudToken(prov)
        guard awsKey != nil || token != nil else {
            error = String(localized: "No \(prov.label) key/token saved yet. Add one in Settings → Cloud first."); return
        }
        statusLine = String(localized: "Checking \(prov.label) for a server named \(name)…")
        do {
            if try await CloudProvision.serverExists(provider: prov, name: name, region: region, token: token, key: awsKey) {
                error = String(localized: "\(prov.label) already has a server named \(name) (maybe from an earlier try that timed out). Nothing was created. Check the \(prov.label) console, then delete it or pick another name.")
                return
            }
        } catch {
            self.error = error.localizedDescription; return
        }
        statusLine = String(localized: "Generating Ed25519 SSH key…")
        let keysDir = configDir.appendingPathComponent("keys", isDirectory: true)
        try? FileManager.default.createDirectory(at: keysDir, withIntermediateDirectories: true)
        let keyURL = keysDir.appendingPathComponent("\(name)-\(Int(Date().timeIntervalSince1970)).pem")
        let genOK = await Task.detached(priority: .userInitiated) { () -> Bool in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
            p.arguments = ["-q", "-t", "ed25519", "-N", "", "-C", "vpnsync-\(name)", "-f", keyURL.path]
            p.standardOutput = Pipe(); p.standardError = Pipe()
            guard (try? p.run()) != nil else { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }.value
        guard genOK,
              let pubKey = try? String(contentsOf: URL(fileURLWithPath: keyURL.path + ".pub"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines) else {
            error = String(localized: "Couldn't generate SSH key."); return
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        statusLine = String(localized: "Creating \(name) on \(prov.label)…")
        do {
            let res: ProvisionedServer
            if let awsKey {
                res = try await CloudProvision.createLightsailServer(key: awsKey, name: name, availabilityZone: region, bundleId: plan, sshPublicKey: pubKey)
            } else if let token {
                res = try await CloudProvision.createTokenServer(provider: prov, token: token, name: name, region: region, plan: plan, sshPublicKey: pubKey)
            } else { return }
            keyPath = keyURL
            created = res
        } catch ProvisionError.sent(let why) {
            // the create request went out: the server may exist and be billed, and this key is the only way in
            error = String(localized: "\(prov.label) didn't confirm the new server (\(why)). It may have been created anyway: check the \(prov.label) console before trying again, and delete it there if you don't want it. The SSH key is kept at \(keyURL.path); \(prov.label) may also hold a key named vpnsync-\(name)-… under its SSH keys.")
        } catch {
            try? FileManager.default.removeItem(at: keyURL)
            try? FileManager.default.removeItem(atPath: keyURL.path + ".pub")
            self.error = error.localizedDescription
        }
    }
}

/// Server Security Posture Audit + Guest Pass Auto-Cleanup control sheet.
struct SecurityAuditSheet: View {
    struct Finding: Identifiable {
        let level: String      // ok, warn, fail
        let id: String
        let message: String

        /// The finding in the app's language: the ones vpn-audit prints worded here from their id and level, with the
        /// figures it gave; anything else as the server put it.
        var text: String {
            func first(_ pattern: String) -> String? {
                (try? Regex(pattern)).flatMap { message.firstMatch(of: $0) }.flatMap { $0.output[1].substring.map(String.init) }
            }
            switch (id, level) {
            case ("ssh_password", "ok") where message.contains("disabled"): return String(localized: "SSH password login is off (key only)")
            case ("ssh_password", "warn"): return String(localized: "SSH password login is on: turn it off so only keys work")
            case ("ssh_root", "ok"):
                if let v = first(#"\((.+)\)"#) { return String(localized: "SSH root login is restricted (\(v))") }
                return String(localized: "SSH root login is restricted")
            case ("ssh_root", "warn"): return String(localized: "SSH lets root log in with a password")
            case ("fail2ban", "ok"):
                if let n = first(#"\((\d+)"#).flatMap({ Int($0) }) { return String(localized: "fail2ban is running (\(n) SSH addresses banned so far)") }
                return String(localized: "fail2ban is running")
            case ("fail2ban", "warn"): return String(localized: "fail2ban isn't running: add it from Add-ons to block SSH password guessing")
            case ("auto_updates", "ok"): return String(localized: "Security updates install automatically")
            case ("auto_updates", "warn"): return String(localized: "Security updates don't install automatically: add Security updates from Add-ons")
            case ("file_perms", "ok"): return String(localized: "VPN keys, tokens and passwords are readable only by root or the service that needs them")
            case ("key_age", "warn"):
                if let n = first(#"(\d+) days"#).flatMap({ Int($0) }) { return String(localized: "VPN keys are \(n) days old: consider new keys for older devices") }
            case ("ports", "ok"):
                if let v = first(#": (.+)$"#) { return v == "none" ? String(localized: "No public TCP ports are listening") : String(localized: "Public TCP ports listening: \(v)") }
            default: break
            }
            return message
        }
    }

    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss

    @State private var findings: [Finding] = []
    @State private var loading = true
    @State private var hardening = false
    @State private var error: String?
    @State private var guestCleanupDays = 0
    @State private var savingCleanup = false
    @State private var confirmHarden = false

    private var hasWarnings: Bool { findings.contains { $0.level != "ok" } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Security Audit: \(m.server)").font(.system(size: 20, weight: .bold, design: .rounded))
                    Text("Checks SSH hardening, fail2ban, automatic updates, file permissions, key age, and listening ports.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Re-check") { Task { await runAudit(harden: false) } }.glassButton().disabled(loading || hardening)
            }

            if loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Auditing \(m.server)…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if let error {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(findings) { f in
                        HStack(alignment: .top, spacing: 10) {
                            LucideIcon(f.level == "ok" ? "circle-check" : f.level == "fail" ? "octagon-x" : "triangle-alert", size: 15)
                                .foregroundStyle(f.level == "ok" ? .green : f.level == "fail" ? .red : .orange)
                            Text(f.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel(16)
            }

            HStack(spacing: 10) {
                Text("Auto-delete expired guest passes").font(.callout)
                Spacer()
                Picker("Auto-delete", selection: $guestCleanupDays) {
                    Text("Off").tag(0); Text("After 3 days").tag(3); Text("After 7 days").tag(7); Text("After 30 days").tag(30)
                }
                .labelsHidden().frame(width: 140)
                .disabled(savingCleanup)
                .onChange(of: guestCleanupDays) { Task { await saveCleanup() } }
            }
            .padding(12)
            .glassPanel(14)

            HStack {
                if hasWarnings {
                    Button(hardening ? String(localized: "Hardening…") : String(localized: "Apply Safe Hardening")) {
                        confirmHarden = true
                    }
                    .glassButton(prominent: true).disabled(loading || hardening)
                    .help("Restricts key/state file permissions and disables SSH password login (only when SSH keys are verified).")
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .glassSheet()
        .alert("Apply safe hardening to \(m.server)?", isPresented: $confirmHarden) {
            Button("Cancel", role: .cancel) {}
            Button("Apply") { Task { await runAudit(harden: true) } }
        } message: {
            Text("This tightens the permissions on the server's secret files, turns off MPTCP in the kernel (no VPN here needs it; Reality and the add-ons may restart for a moment), and turns off SSH password login, but only if a key login exists. Nothing else changes.")
        }
        .task {
            await runAudit(harden: false)
            await loadCleanup()
        }
    }

    private func runAudit(harden: Bool) async {
        let server = m.server
        guard !server.isEmpty else { return }
        if harden { hardening = true } else { loading = true }
        error = nil
        let args = harden ? ["audit", server, "--harden"] : ["audit", server]
        let (code, out) = await m.runCLI(args, quiet: true)
        loading = false; hardening = false
        guard code == 0 else { error = m.toolError(server, out); return }
        var list: [Finding] = []
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            if f.count >= 4, f[0] == "AUDIT" {
                list.append(Finding(level: f[1], id: f[2], message: f[3]))
            }
        }
        findings = list
    }

    private func loadCleanup() async {
        let server = m.server
        guard !server.isEmpty else { return }
        let (code, out) = await m.runCLI(["guest-cleanup", server, "status"], quiet: true)
        if code == 0 {
            let parts = out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
            if parts.first == "on", let n = parts.dropFirst().first.flatMap({ Int($0) }) { guestCleanupDays = n }
        }
    }

    private func saveCleanup() async {
        let server = m.server
        guard !server.isEmpty else { return }
        savingCleanup = true
        let what = guestCleanupDays > 0 ? String(guestCleanupDays) : "off"
        _ = await m.runCLI(["guest-cleanup", server, what], quiet: true)
        savingCleanup = false
    }
}
