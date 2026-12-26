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
    /// Tencent Cloud's and Alibaba Cloud's regions and plans with their prices, as the provider gives them now
    /// (vpn-sync cloud regions | sizes --json): there is no list of them in the app
    @State private var liveRegions: [CloudRegionOption] = []
    @State private var livePlans: [CloudPlanOption] = []
    @State private var loadingLists = false
    /// A server the command bought and added (its address, when it has one)
    @State private var bought: (name: String, label: String, address: String?)?

    /// Where a server can be made from here: not at Huawei Cloud, whose servers are bought in its console
    private var providers: [CloudProvider] { CloudProvider.allCases.filter { $0 != .huawei } }
    private var regions: [CloudRegionOption] { provider.isKeyed ? liveRegions : CloudProvision.regions(for: provider) }
    private var plans: [CloudPlanOption] { provider.isKeyed ? livePlans : CloudProvision.plans(for: provider, in: region) }
    /// The plans this region doesn't have, and where they are: "Regular · 512 MB…: only in New Jersey (ewr)"
    private var elsewhere: [String] {
        guard !provider.isKeyed else { return [] }
        return CloudProvision.plans(for: provider).compactMap { p in
            guard let only = p.regions, !only.contains(region) else { return nil }
            let names = regions.filter { only.contains($0.id) }.map(\.label)
            return names.isEmpty ? nil : String(localized: "\(p.label): only in \(names.joined(separator: ", "))")
        }
    }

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
        let label = plans.first { $0.id == plan }?.label ?? plan
        return label.contains("$") || provider.isKeyed ? label : String(localized: "\(label) (price: see Hetzner's plan list)")
    }
    private var regionText: String { regions.first { $0.id == region }?.label ?? region }

    private func loadCredentials() async {
        let p = provider
        let has: Bool
        if p == .lightsail { has = await PhoneSettings.lightsailKey() != nil }
        else if p.isKeyed { has = await m.hasCloudToken(p) }
        else { has = await PhoneSettings.cloudToken(p) != nil }
        if p == provider { hasCredentials = has }
        if p.isKeyed, has { await loadRegions(p) }
    }

    /// One of the command's --json lists: its regions (an id and a name) or its sizes
    private struct Catalog: Decodable {
        struct Row: Decodable {
            let id: String?, label: String?, currency: String?
            let vcpus: Double?, memory_mb: Double?, disk_gb: Double?, transfer_gb: Double?, price_monthly: Double?
        }
        let regions: [Row]?, sizes: [Row]?
        init?(_ out: String) {
            guard let from = out.range(of: "{"), let to = out.range(of: "}", options: .backwards), from.lowerBound < to.lowerBound,
                  let d = try? JSONDecoder().decode(Catalog.self, from: Data(out[from.lowerBound..<to.upperBound].utf8)) else { return nil }
            self = d
        }
    }

    private func loadRegions(_ p: CloudProvider) async {
        loadingLists = true; defer { if p == provider { loadingLists = false } }
        let (code, out) = await m.runCLI(["cloud", "regions", p.rawValue, "--json"], quiet: true)
        guard p == provider else { return }
        guard code == 0, let rows = Catalog(out)?.regions else {
            error = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: ""); return
        }
        liveRegions = rows.compactMap { r in
            guard let id = r.id else { return nil }
            return CloudRegionOption(id: id, label: r.label.map { "\($0) (\(id))" } ?? id)
        }
        region = liveRegions.first?.id ?? ""      // (the region's plans are asked for when it changes: onChange below)
    }

    /// The plans of one region, the cheapest first, each with its monthly price in the account's currency
    private func loadPlans(_ p: CloudProvider, _ r: String) async {
        guard p.isKeyed, !r.isEmpty else { return }
        livePlans = []; plan = ""
        loadingLists = true; defer { if p == provider, r == region { loadingLists = false } }
        let (code, out) = await m.runCLI(["cloud", "sizes", p.rawValue, "--region", r, "--json"], quiet: true)
        guard p == provider, r == region else { return }
        guard code == 0, let rows = Catalog(out)?.sizes else {
            error = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: ""); return
        }
        func n(_ v: Double?) -> String? { v.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } }
        livePlans = rows.compactMap { row in
            guard let id = row.id else { return nil }
            var parts: [String] = []
            if let c = n(row.vcpus) { parts.append("\(c) vCPU") }
            if let mb = row.memory_mb, mb > 0 { parts.append(mb >= 1024 ? "\(n(mb / 1024) ?? "") GB" : "\(Int(mb)) MB") }
            if let d = n(row.disk_gb) { parts.append("\(d) GB SSD") }
            if let g = n(row.transfer_gb) { parts.append("\(g) GB/mo") }
            let cost = row.price_monthly.map { " (\(row.currency ?? "") \(String(format: "%.2f", $0))/mo)" } ?? ""
            return CloudPlanOption(id: id, label: (parts.isEmpty ? id : parts.joined(separator: " · ")) + cost)
        }
        plan = livePlans.first?.id ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create Cloud Server").font(.system(size: 22, weight: .bold, design: .rounded))
            if let bought {
                VStack(alignment: .leading, spacing: 10) {
                    Label("\(bought.name) bought at \(bought.label)", lucide: "circle-check", size: 15)
                        .font(.headline).foregroundStyle(.green)
                    Text(bought.address.map { String(localized: "It is at \($0), paid for a month, and added to VPN Sync with a new SSH key. Set Up… in Manage servers installs the VPNs on it.") }
                         ?? String(localized: "It is paid for a month and added to VPN Sync with a new SSH key. Set Up… in Manage servers installs the VPNs on it."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                    }
                }
            } else if let done = created {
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
                Text(provider.isKeyed
                     ? String(localized: "Buys an Ubuntu 24.04 server at \(provider.label) with a new SSH key, and adds it to VPN Sync. A month of it is paid at once, from your account there. It takes a few minutes: the server restarts once so that its key counts.")
                     : String(localized: "Spins up a fresh Ubuntu 24.04 VPS with a dedicated Ed25519 SSH key directly from your saved cloud credentials."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Provider").foregroundStyle(.secondary)
                        Picker("Provider", selection: $provider) {
                            ForEach(providers, id: \.self) { Text($0.label).tag($0) }
                        }.menuInk()
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Name").foregroundStyle(.secondary)
                        TextField("e.g. Tokyo-2", text: $serverName).textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Region").foregroundStyle(.secondary)
                        Picker("Region", selection: $region) {
                            if regions.isEmpty { Text(loadingLists ? String(localized: "Asking \(provider.label)…") : "—").tag("") }
                            ForEach(regions) { Text($0.label).tag($0.id) }
                        }.menuInk()
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Plan").foregroundStyle(.secondary)
                        Picker("Plan", selection: $plan) {
                            if plans.isEmpty { Text(loadingLists ? String(localized: "Asking \(provider.label)…") : "—").tag("") }
                            ForEach(plans) { Text($0.label).tag($0.id) }
                        }.menuInk()
                        .labelsHidden()
                    }
                }
                .disabled(working)
                ForEach(elsewhere, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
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
                    Button(provider.isKeyed ? String(localized: "Buy Server…") : String(localized: "Create Server…")) { confirming = true }
                        .glassButton(prominent: true)
                        .disabled(working || cleanName.isEmpty || nameProblem != nil || !hasCredentials || region.isEmpty || plan.isEmpty)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .glassSheet()
        .onChange(of: provider) {
            liveRegions = []; livePlans = []
            region = regions.first?.id ?? ""
            plan = provider.isKeyed ? "" : CloudProvision.plan("", for: provider, in: region)
            error = nil
            hasCredentials = false
        }
        .onChange(of: region) {
            if !provider.isKeyed { plan = CloudProvision.plan(plan, for: provider, in: region) }
            else if !working { let p = provider, r = region; Task { await loadPlans(p, r) } }
        }
        .task(id: provider) { await loadCredentials() }
        .alert(provider.isKeyed ? String(localized: "Buy \(cleanName) at \(provider.label)?") : String(localized: "Create \(cleanName) on \(provider.label)?"), isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            if provider.isKeyed { Button("Buy Server") { Task { await buy() } } }
            else { Button("Create Server") { Task { await create() } } }
        } message: {
            Text(provider.isKeyed
                 ? String(localized: "This buys a server: its first month is paid now, from your \(provider.label) account.\n\nName: \(cleanName)\nRegion: \(regionText)\nPlan: \(priceText)\n\nThe price is the one \(provider.label) gave a moment ago; what it charges is its own to say.")
                 : String(localized: "This starts a billed server.\n\nProvider: \(provider.label)\nName: \(cleanName)\nRegion: \(regionText)\nPlan: \(priceText)\n\nYou pay the provider for it until you delete it there."))
        }
    }

    /// Tencent Cloud and Alibaba Cloud: the command buys the server (vpn-sync cloud create --yes: this sheet asked), binds
    /// a new key to it, pins its host key and adds it. Its one JSON document says how far it got; when a step fails, its
    /// last line says what exists now and where to remove it.
    private func buy() async {
        guard !working else { return }
        let name = cleanName, prov = provider
        working = true; error = nil
        defer { working = false }
        statusLine = String(localized: "Buying \(name) at \(prov.label)… This takes a few minutes.")
        let (code, out) = await m.runCLI(["cloud", "create", prov.rawValue, name, "--region", region, "--size", plan, "--yes", "--json"], quiet: true)
        var doc: [String: Any] = [:]
        if let from = out.range(of: "{\n  \"provider\""), let to = out.range(of: "}", options: .backwards), from.lowerBound < to.lowerBound,
           let d = (try? JSONSerialization.jsonObject(with: Data(out[from.lowerBound..<to.upperBound].utf8))) as? [String: Any] { doc = d }
        if code == 0, doc["added_to_vpn_sync"] as? Bool == true {
            m.reloadServers(select: name)
            bought = (name, prov.label, doc["address"] as? String)
            return
        }
        let why = (doc["error"] as? String) ?? lastLines(out.components(separatedBy: "\n{\n").first ?? out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
        if doc["created"] as? Bool == true || doc["may_exist"] as? Bool == true {
            m.reloadServers()
            error = String(localized: "\(prov.label) may have the server now, and it is paid for: \(why) Look in the \(prov.label) console before trying again.")
        } else {
            error = why.isEmpty ? String(localized: "unknown error") : why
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

/// The Security side of Privacy & Protection: the security audit and its hardening, and guest passes deleted by themselves.
struct SecurityPane: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String

    @State private var findings: [AuditFinding] = []
    @State private var loading = true
    @State private var hardening = false
    @State private var error: String?
    @State private var cleanupDays: Int?           // 0: off; nil: not read
    @State private var readingCleanup = false
    @State private var savingCleanup = false
    @State private var cleanupError: String?
    @State private var confirmHarden = false

    private var hasWarnings: Bool { SecurityAudit.problems(findings) > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Checks SSH hardening, fail2ban, automatic updates, file permissions, key age, and listening ports.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Re-check") { Task { await runAudit(harden: false) } }.glassButton().disabled(loading || hardening)
            }

            if loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Auditing \(server)…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if let error {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(findings) { f in
                        HStack(alignment: .top, spacing: 10) {
                            LucideIcon(f.level == .ok ? "circle-check" : f.level == .fail ? "octagon-x" : "triangle-alert", size: 15)
                                .foregroundStyle(f.level == .ok ? .green : f.level == .fail ? .red : .orange)
                            Text(f.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel(16)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("Auto-delete expired guest passes").font(.callout)
                    Spacer()
                    if readingCleanup || savingCleanup { ProgressView().controlSize(.small) }
                    else if cleanupDays == nil { Button("Try Again") { Task { await loadCleanup() } } }
                    Picker("Auto-delete", selection: Binding(get: { cleanupDays }, set: { d in if let d, d != cleanupDays { Task { await saveCleanup(d) } } })) {
                        if cleanupDays == nil { Text(verbatim: "–").tag(Int?.none) }
                        Text("Off").tag(Int?(0)); Text("After 3 days").tag(Int?(3)); Text("After 7 days").tag(Int?(7)); Text("After 30 days").tag(Int?(30))
                        // (any number of days can be set in a terminal)
                        if let d = cleanupDays, ![0, 3, 7, 30].contains(d) { Text(d == 1 ? String(localized: "After 1 day") : String(localized: "After \(d) days")).tag(Int?(d)) }
                    }.menuInk()
                    .labelsHidden().frame(width: 140)
                    .disabled(cleanupDays == nil || readingCleanup || savingCleanup)
                }
                if let cleanupError { Text(cleanupError).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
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
                Button("Done") { dismiss() }.glassButton(prominent: !hasWarnings).keyboardShortcut(.defaultAction)
            }
        }
        .alert("Apply safe hardening to \(server)?", isPresented: $confirmHarden) {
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
        guard !server.isEmpty else { return }
        if harden { hardening = true } else { loading = true }
        error = nil
        let args = harden ? ["audit", server, "--harden"] : ["audit", server]
        let (code, out) = await m.runCLI(args, quiet: true)
        loading = false; hardening = false
        guard code == 0 else { error = m.toolError(server, out); return }
        findings = SecurityAudit.parse(out)
    }

    /// What the server has: "on 7" or "off". (`why`: what went wrong before, which stays beside it.)
    private func loadCleanup(after why: String? = nil) async {
        guard !server.isEmpty else { return }
        readingCleanup = true; cleanupError = why; defer { readingCleanup = false }
        let (code, out) = await m.runCLI(["guest-cleanup", server, "status"], quiet: true)
        let said = code == 0 ? out.split(whereSeparator: \.isNewline).last?.split(separator: " ") : nil
        if said?.first == "off" { cleanupDays = 0 }
        else if said?.first == "on", let n = said?.dropFirst().first.flatMap({ Int($0) }) { cleanupDays = n }
        else {
            cleanupDays = nil
            if why == nil { cleanupError = code == 0 ? String(localized: "The server's answer couldn't be read.") : m.toolError(server, out) }
        }
    }

    /// The server's own answer counts, not what was picked: it's read again after every change.
    private func saveCleanup(_ days: Int) async {
        savingCleanup = true; cleanupError = nil; defer { savingCleanup = false }
        let (code, out) = await m.runCLI(["guest-cleanup", server, days > 0 ? String(days) : "off"], quiet: true)
        await loadCleanup(after: code == 0 ? nil : m.toolError(server, out))
        // (its answer was lost and it was done all the same)
        if cleanupDays == days { cleanupError = nil }
    }
}
