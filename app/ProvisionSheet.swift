// One-Click Cloud Server Provisioning + Server Security Posture Audit (Mac).
import SwiftUI
import Security

/// Reads the saved Lightsail AWSKey or cloud provider token directly from macOS Keychain
/// (the same items vpn-sync saves under "vpn-sync-lightsail" / "vpn-sync-<provider>").
enum MacCloudKeychain {
    static func awsKey() -> AWSKey? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "vpn-sync-lightsail",
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let dict = out as? [String: Any],
              let id = dict[kSecAttrAccount as String] as? String,
              let data = dict[kSecValueData as String] as? Data,
              let secret = String(data: data, encoding: .utf8),
              !id.isEmpty, !secret.isEmpty else { return nil }
        return AWSKey(keyID: id, secret: secret)
    }

    static func token(for provider: CloudProvider) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "vpn-sync-\(provider.rawValue)",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let tok = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tok.isEmpty else { return nil }
        return tok
    }
}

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
    private var hasCredentials: Bool {
        provider == .lightsail ? MacCloudKeychain.awsKey() != nil : MacCloudKeychain.token(for: provider) != nil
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
                    Button("Create Server") { Task { await create() } }
                        .keyboardShortcut(.defaultAction).glassButton(prominent: true)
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
        }
    }

    private func create() async {
        let name = cleanName
        working = true; error = nil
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
            working = false; error = String(localized: "Couldn't generate SSH key."); return
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        statusLine = String(localized: "Creating \(name) on \(provider.label)…")
        do {
            let res: ProvisionedServer
            if provider == .lightsail {
                guard let key = MacCloudKeychain.awsKey() else { throw ProvisionError.message("Missing AWS Lightsail key.") }
                res = try await CloudProvision.createLightsailServer(key: key, name: name, availabilityZone: region, bundleId: plan, sshPublicKey: pubKey)
            } else {
                guard let tok = MacCloudKeychain.token(for: provider) else { throw ProvisionError.message("Missing \(provider.label) token.") }
                res = try await CloudProvision.createTokenServer(provider: provider, token: tok, name: name, region: region, plan: plan, sshPublicKey: pubKey)
            }
            keyPath = keyURL
            created = res
        } catch {
            try? FileManager.default.removeItem(at: keyURL)
            try? FileManager.default.removeItem(atPath: keyURL.path + ".pub")
            self.error = error.localizedDescription
        }
        working = false
    }
}

/// Server Security Posture Audit + Guest Pass Auto-Cleanup control sheet.
struct SecurityAuditSheet: View {
    struct Finding: Identifiable {
        let level: String      // ok, warn, fail
        let id: String
        let message: String
    }

    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss

    @State private var findings: [Finding] = []
    @State private var loading = true
    @State private var hardening = false
    @State private var error: String?
    @State private var guestCleanupDays = 0
    @State private var savingCleanup = false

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
                            Text(f.message).font(.callout).fixedSize(horizontal: false, vertical: true)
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
                        Task { await runAudit(harden: true) }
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
