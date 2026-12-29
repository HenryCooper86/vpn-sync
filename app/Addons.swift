// Add-ons: extra VPNs (Hysteria2, Shadowsocks 2022, TUIC) and services (fail2ban, security updates,
// BBR, AdGuard Home, Netdata) from the catalog, or your own install script (vpn-sync addon). Plus
// the server's health (CPU, memory, disk) with an alert when it runs low.
import SwiftUI
import Charts
import UniformTypeIdentifiers

struct CatalogItem: Identifiable, Hashable {
    var id: String
    var kind: String
    var installed: Bool
    var ports: String
    var name: String
    var desc: String
}

extension Model {
    /// Memory or disk past 90%: a notification, at most once every 6 hours per server.
    func healthChanged(_ s: String, _ h: ServerHealth) {
        let w = h.warnings
        guard !w.isEmpty, notify else { return }
        let key = "healthAlert.\(s)"
        let last = UserDefaults.standard.double(forKey: key)
        guard Date().timeIntervalSince1970 - last > 6 * 3600 else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
        let memPct = Int((h.memFraction * 100).rounded())
        let diskPct = Int((h.diskFraction * 100).rounded())
        let online = watchers[s]?.onlineNames.count ?? 0
        let detail = String(localized: "RAM \(memPct)% (\(formatBytes(h.memUsed))/\(formatBytes(h.memTotal))) · Disk \(diskPct)% · CPU \(h.cpu)% · Load \(String(format: "%.2f", h.load)) · \(online) online.")
        Notifier.shared.postInfo(
            id: "\(s)/health",
            title: String(localized: "\(s) is running low"),
            subtitle: ListFormatter.localizedString(byJoining: w).capitalizedFirst,
            body: detail,
            sound: true,
            cooldown: 6 * 3600
        )
    }
}

extension String { var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() } }

struct AddonsSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String

    @State private var catalog: [CatalogItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var working: String?
    @State private var ports: [String: String] = [:]
    @State private var hopRange = "20000-20199"
    @State private var info: [String: [String: String]] = [:]
    @State private var confirmRemove: CatalogItem?
    @State private var custom = false
    @State private var disguise = false
    @State private var done: String?
    /// counting each device's data on the sing-box add-ons (vpn-addon count status): COUNT, COUNTER
    @State private var count: [String: [String]] = [:]
    // Pocket ID: its passkeys belong to a name (dynamic DNS), and its certificate is Let's Encrypt's
    @State private var ddnsOff = false
    @State private var editServer = false
    @State private var askTerms: CatalogItem?
    private static let pocketID = "pocketid"

    private var vpns: [CatalogItem] { catalog.filter { $0.kind == "vpn" } }
    private var services: [CatalogItem] { catalog.filter { $0.kind == "service" } }
    /// installed add-ons that aren't in the catalog: custom scripts
    private var customs: [AddonInfo] { m.watchers[server]?.addons.filter { a in !catalog.contains { $0.id == a.id } } ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a VPN or service").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Installs on \(server) next to what's there. VPNs get a link and QR code for every device; on Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud and Huawei Cloud their ports are opened for you, after a snapshot (Huawei Cloud has none).")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if loading {
                HStack { ProgressView().controlSize(.small); Text("Reading \(server)'s catalog…").foregroundStyle(.secondary) }
            } else if catalog.isEmpty, let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            section("VPNs", vpns)
                            countRow
                            SubscriptionSwitch(server: server)
                            section("Services", services)
                            customSection
                        }
                    }
                    .frame(maxHeight: 440)
                    // (its sign-in link is what's next, and its row is far down)
                    .onChange(of: info[Self.pocketID]?["SIGNIN"]) { if done != nil { withAnimation { scroll.scrollTo(Self.pocketID) } } }
                }
            }
            if working != nil || (!m.opLog.isEmpty && (error != nil || done != nil)) { OutputView(text: m.opLog, height: 140) }
            if let error, !catalog.isEmpty { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let done { Text(done).font(.callout).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working != nil { ProgressView().controlSize(.small); Text("Working… a few minutes for some").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working != nil)
            }
        }
        .padding(24)
        .frame(width: 600)
        .glassSheet()
        .task { await load() }
        .sheet(isPresented: $disguise) { DisguiseSheet(server: server).environmentObject(m) }
        .sheet(isPresented: $custom) { CustomScriptSheet(server: server) { Task { await load() } }.environmentObject(m) }
        .sheet(isPresented: $editServer, onDismiss: { Task { await loadDDNS() } }) { EditServerSheet(name: server).environmentObject(m) }
        // (the terms subscriptions ask for, asked the same way; with those on they have been accepted)
        .background(Color.clear.alert(String(localized: "Install Pocket ID on \(server)?"), isPresented: Binding(get: { askTerms != nil }, set: { if !$0 { askTerms = nil } }), presenting: askTerms) { a in
            Button("Accept and Install") { Task { await install(a, acceptTerms: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The server makes a Let's Encrypt account, which accepts their terms (letsencrypt.org/repository), and gets a certificate for its dynamic DNS name. It needs TCP 80 and 8449: on Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud and Huawei Cloud they're opened for you, elsewhere allow them in the provider's firewall first.")
        })
        .alert("Remove \(confirmRemove?.name ?? "")?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }), presenting: confirmRemove) { a in
            Button("Remove", role: .destructive) { Task { await remove(a.id, a.name) } }
            Button("Cancel", role: .cancel) {}
        } message: { a in
            Text(a.id == Self.pocketID ? String(localized: "Pocket ID is removed, with its users, their passkeys and the apps they signed in to.")
                 : a.kind == "vpn" ? String(localized: "Devices using \(a.name) lose it, and its ports are closed. The other VPNs aren't touched.")
                                   : String(localized: "\(a.name) is removed and the server goes back to how it was before."))
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ items: [CatalogItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(.callout, design: .rounded).weight(.semibold)).foregroundStyle(.secondary)
                ForEach(items) { row($0) }
            }
        }
    }

    /// The port field's text: what was typed, else the add-on's default.
    private func portText(_ a: CatalogItem) -> String { ports[a.id] ?? String(a.ports.split(separator: " ").dropFirst().first ?? "") }
    /// A VPN's port field holds something that isn't a port.
    private func portBad(_ a: CatalogItem) -> Bool {
        a.kind == "vpn" && !a.ports.isEmpty && !(Int(portText(a)).map { (1...65535).contains($0) } ?? false)
    }
    /// What already listens on the port typed, as the live view last saw it (the server checks again).
    private func portUser(_ a: CatalogItem) -> String? {
        guard a.kind == "vpn", let proto = a.ports.split(separator: " ").first.map({ $0.lowercased() }), let p = Int(portText(a)) else { return nil }
        return m.watchers[server]?.ports.first { $0.proto == proto && $0.port <= p && p <= $0.endPort }.map { portLabel($0.vpn) }
    }

    private func row(_ a: CatalogItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(a.name).font(.system(.body, design: .rounded).weight(.semibold))
                        if a.installed {
                            let stColor = stateColor(a.id)
                            Text(stateText(a.id)).font(.caption.weight(.medium)).foregroundStyle(stColor)
                                .padding(.horizontal, 6).padding(.vertical, 1).background(stColor.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(a.desc).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                if a.installed {
                    Button("Remove") { confirmRemove = a }.disabled(working != nil)
                } else {
                    if a.kind == "vpn", let proto = a.ports.split(separator: " ").first {
                        Text(proto.uppercased()).font(.caption).foregroundStyle(.secondary)
                        TextField("Port", text: Binding(get: { portText(a) }, set: { ports[a.id] = $0 }))
                            .textFieldStyle(.roundedBorder).frame(width: 70)
                    }
                    Button(working == a.id ? "Installing…" : "Install") { Task { if a.id == Self.pocketID { await installPocketID(a) } else { await install(a) } } }
                        .glassButton(prominent: true).disabled(working != nil || portBad(a) || portUser(a) != nil || (a.id == Self.pocketID && ddnsOff))
                        .accessibilityLabel(working == a.id ? String(localized: "Installing…") : String(localized: "Install \(a.name)"))
                }
            }
            if !a.installed && a.id == Self.pocketID && ddnsOff {
                HStack(spacing: 8) {
                    Text("It needs dynamic DNS on this server first: a passkey belongs to a name.").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 10)
                    Button("Set Up Dynamic DNS…") { editServer = true }.disabled(working != nil)
                }
            }
            if !a.installed && portBad(a) { Text("The port must be 1–65535.").font(.caption).foregroundStyle(.red) }
            else if !a.installed, let u = portUser(a) { Text("\(u) uses this port already.").font(.caption).foregroundStyle(.red) }
            if a.installed, a.id == "hysteria2" { hopRow }
            else if a.installed, a.id == Device.amnezia {
                HStack(spacing: 8) {
                    Text("A stronger disguise runs beside it, for the devices you choose.").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 10)
                    Button("Stronger Disguise…") { disguise = true }.disabled(working != nil)
                }
            }
            else if a.installed, let i = info[a.id], !i.isEmpty { infoBlock(i) }
            else if a.installed, a.id == Self.pocketID, info[a.id] == nil {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Getting the address…").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .padding(12)
        .glassPanel(14)
        .id(a.id)
        .task(id: a.installed) { if a.installed && (a.kind == "service" || a.id == "hysteria2") { await loadInfo(a.id) } }
    }

    /// Hysteria2's port hopping: off, or the range.
    @ViewBuilder private var hopRow: some View {
        if let i = info["hysteria2"] {
            let on = i["HOP"]
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Port hopping").font(.callout)
                    Text("A range of UDP ports that all lead to it, named in its links, for networks that slow one port down. Devices need their new link to use it; the old one keeps working.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                if let on {
                    Text("UDP \(on)").font(.caption).foregroundStyle(.green).monospacedDigit()
                    Button("Turn Off") { Task { await hop(nil) } }.disabled(working != nil)
                } else {
                    TextField("Ports", text: $hopRange).textFieldStyle(.roundedBorder).frame(width: 110).accessibilityLabel("Range of UDP ports")
                    Button("Turn On") { Task { await hop(hopRange) } }.disabled(working != nil || !hopValid)
                }
            }
            if on == nil, !hopValid { Text("A range of 10 to 1000 ports from 1024 up, like 20000-20199.").font(.caption).foregroundStyle(.red) }
        }
    }
    private var hopValid: Bool {
        let p = hopRange.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard p.count == 2, let a = p[0], let b = p[1] else { return false }
        return a >= 1024 && b <= 65535 && (9...999).contains(b - a)
    }
    private func hop(_ range: String?) async {
        working = "hop"; error = nil; done = nil
        let args = ["addon", server, "hop", "hysteria2"] + (range.map { ["on", $0] } ?? ["off"])
        let (code, out) = await m.cli(args, label: range == nil ? String(localized: "Turning off port hopping on \(server)…") : String(localized: "Turning on port hopping on \(server)…"))
        working = nil
        if code == 0 {
            done = range.map { String(localized: "Hysteria2 hops between UDP \($0). Give each device its new link.") } ?? String(localized: "Port hopping is off. Give each device its new link.")
            m.restartWatcher(server)
            await m.reloadAsync()
        } else { error = m.toolError(server, out) }
        await loadInfo("hysteria2")
    }

    /// Each device's data on Hysteria2, Shadowsocks and TUIC: counted by a small program on the server, or not.
    @ViewBuilder private var countRow: some View {
        if vpns.contains(where: { $0.installed && UsageState.countable.contains($0.id) }), let on = count["COUNT"]?.first {
            let counter = count["COUNTER"] ?? []
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Each device's data").font(.callout)
                    Text("Counted on Hysteria2, Shadowsocks and TUIC like on the other VPNs, for usage, limits, pauses and alerts. A small program on the server counts it (about 20 MB of memory); they start again for a moment when it's turned on or off.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if on == "on", counter.first == "failed" {
                        Text("The counter has stopped. Turn counting off and on again.").font(.caption).foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 10)
                if on == "on" {
                    if counter.first == "active", let mem = counter.dropFirst().first.flatMap({ Int64($0) }), mem > 0 {
                        Text("On · the counter uses \(formatBytes(mem))").font(.caption).foregroundStyle(.green).monospacedDigit()
                    }
                    Button("Stop Counting") { Task { await setCount(false) } }.disabled(working != nil)
                } else {
                    Button("Count Data") { Task { await setCount(true) } }.disabled(working != nil)
                }
            }
            .padding(12)
            .glassPanel(14)
        }
    }
    private func loadCount() async {
        let (code, out) = await m.runCLI(["addon", server, "count", "status"], quiet: true)
        guard code == 0 else { count = [:]; return }
        var c: [String: [String]] = [:]
        for l in out.split(separator: "\n") {
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if f.count >= 2, f[0] == "COUNT" || f[0] == "COUNTER" { c[f[0]] = Array(f.dropFirst()) }
        }
        count = c
    }
    private func setCount(_ on: Bool) async {
        working = "count"; error = nil; done = nil
        let (code, out) = await m.cli(["addon", server, "count", on ? "on" : "off"],
                                      label: on ? String(localized: "Turning on counting on \(server)…") : String(localized: "Turning off counting on \(server)…"))
        working = nil
        if code == 0 {
            done = on ? String(localized: "Each device's data on Hysteria2, Shadowsocks and TUIC is counted from now on.")
                      : String(localized: "Data on Hysteria2, Shadowsocks and TUIC isn't counted any more.")
            await m.reloadAsync()
        } else { error = m.toolError(server, out) }
        await loadCount()
    }

    /// The panel address and login of a service (AdGuard Home, Netdata, Pocket ID). Pocket ID's sign-in link is a secret:
    /// it isn't written out, and each time this is read the server makes a new one.
    private func infoBlock(_ i: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let p = i["PANEL"], let u = URL(string: p) {
                HStack(spacing: 6) { Text("Panel").foregroundStyle(.secondary); Link(p, destination: u) }
            }
            if let p = i["SIGNIN"], p.hasPrefix("https://"), let u = URL(string: p) {
                HStack(spacing: 8) {
                    Text("Sign-in link").foregroundStyle(.secondary)
                    Button("Open Sign-In Link") { Outside.open(u) }.controlSize(.small)
                    Button { Outside.copySecret(p) } label: { LucideIcon("copy", size: 12, label: String(localized: "Copy the sign-in link")) }
                        .buttonStyle(.borderless).iconInk().help("Copy the sign-in link")
                }
            }
            if let u = i["USER"], let pw = i["PASSWORD"] {
                HStack(spacing: 6) {
                    Text("Login").foregroundStyle(.secondary)
                    Text("\(u) / \(pw)").textSelection(.enabled).font(.system(.callout, design: .monospaced))
                    Button { Outside.copySecret(pw) } label: { LucideIcon("copy", size: 12, label: String(localized: "Copy the password")) }
                        .buttonStyle(.borderless).iconInk().help("Copy the password")
                }
            }
            if let n = i["NOTE"] { Text(AddonText.note(n)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let b = i["BANNED"] { Text("Addresses banned right now: \(b.isEmpty ? "0" : b)").foregroundStyle(.secondary) }
            if let c = i["CONGESTION"] { Text("TCP congestion control: \(c)").foregroundStyle(.secondary) }
            if let size = i["SWAP_SIZE"].flatMap({ Int64($0) }), let used = i["SWAP_USED"].flatMap({ Int64($0) }) {
                Text("\(formatBytes(size)) of swap, \(formatBytes(used)) in use").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    @ViewBuilder private var customSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your own").font(.system(.callout, design: .rounded).weight(.semibold)).foregroundStyle(.secondary)
            ForEach(customs) { a in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.name).font(.system(.body, design: .rounded).weight(.semibold))
                        Text(a.isVPN ? String(localized: "VPN from your script, \(stateText(a.id))") : String(localized: "Service from your script, \(stateText(a.id))"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { confirmRemove = CatalogItem(id: a.id, kind: a.kind, installed: true, ports: "", name: a.name, desc: "") }
                        .disabled(working != nil)
                }
                .padding(12).glassPanel(14)
            }
            HStack(alignment: .top) {
                Text("Run your own install script on \(server): a VPN or service VPN Sync doesn't know. You see the script before it runs; afterwards its services and ports show here like the others.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Custom Script…") { custom = true }.disabled(working != nil)
            }
            .padding(12).glassPanel(14)
        }
    }

    private func stateColor(_ id: String) -> Color {
        switch m.watchers[server]?.services[id]?.state {
        case "failed": return .red
        case "inactive": return .orange
        default: return .green
        }
    }

    private func stateText(_ id: String) -> String {
        switch m.watchers[server]?.services[id]?.state {
        case "active": return String(localized: "running")
        case "failed": return String(localized: "failed")
        case "inactive": return String(localized: "stopped")
        default: return String(localized: "installed")
        }
    }

    private func load() async {
        loading = catalog.isEmpty
        let (code, out) = await m.runCLI(["addon", server, "catalog"], quiet: true)
        loading = false
        guard code == 0 else {
            error = out.contains("can't install add-ons yet")
                ? String(localized: "\(server)'s server tools are older than this. Run Set Up for \(server) once (it keeps everything), then try again.")
                : lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: "")
            return
        }
        catalog = out.split(separator: "\n").compactMap { l in
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 7, f[0] == "CATALOG" else { return nil }
            return CatalogItem(id: f[1], kind: f[2], installed: f[3] == "1", ports: f[4], name: AddonText.name(f[1], f[5]), desc: AddonText.about(f[1], f[6]))
        }
        if catalog.contains(where: { $0.installed && UsageState.countable.contains($0.id) }) { await loadCount() }
        await loadDDNS()
    }

    /// Said under Pocket ID before Install is pressed; when it can't be read, the server says so itself.
    private func loadDDNS() async {
        guard catalog.contains(where: { $0.id == Self.pocketID && !$0.installed }) else { ddnsOff = false; return }
        let (code, out) = await m.runCLI(["ddns", server, "status"], quiet: true)
        if code == 0, let d = DynamicDNS.parse(out) { ddnsOff = d == nil } else { ddnsOff = false }
    }

    /// Asks for Let's Encrypt's terms first, unless subscriptions are on (read now: the switch above may have changed it).
    private func installPocketID(_ a: CatalogItem) async {
        working = a.id; error = nil; done = nil
        let on = await m.subscription(server).state?.on == true
        working = nil
        if on { await install(a) } else { askTerms = a }
    }

    private func loadInfo(_ id: String) async {
        let (code, out) = await m.runCLI(["addon", server, "info", id], quiet: true)
        if code == 0 { info[id] = parseKV(out) }
        else if id == Self.pocketID { info[id] = [:]; error = m.toolError(server, out) }        // (no spinner that never ends)
    }

    private func install(_ a: CatalogItem, acceptTerms: Bool = false) async {
        working = a.id; error = nil; done = nil
        var args = ["addon", server, "install", a.id]
        if acceptTerms { args.append("--accept-tos") }
        if ports[a.id] != nil, !portBad(a) { args += ["--port", portText(a)] }
        let (code, out) = await m.cli(args, label: String(localized: "Installing \(a.name) on \(server)…"))
        working = nil
        if code == 0 {
            info[a.id] = nil
            done = a.id == Self.pocketID ? String(localized: "Pocket ID is running. Open its sign-in link below and add a passkey.")
                : a.id == Device.amnezia ? String(localized: "\(a.name) is running. Every device has a profile and QR code for it (the QR button on each device).")
                : a.kind == "vpn" ? String(localized: "\(a.name) is running. Every device has a link and QR code for it (the QR button on each device).")
                                   : String(localized: "\(a.name) is running.")
            m.restartWatcher(server)
            await m.reloadAsync()
        } else {
            // (Pocket ID's refusals are sentences of its own, above vpn-sync's last word)
            let why = (a.id == Self.pocketID ? AddonText.pocketIDRefusal(out) : nil) ?? lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            error = String(localized: "\(a.name) wasn't installed: \(why)")
        }
        await load()
    }

    private func remove(_ id: String, _ name: String) async {
        working = id; error = nil; done = nil
        let (code, out) = await m.cli(["addon", server, "uninstall", id], label: String(localized: "Removing \(name) from \(server)…"))
        working = nil
        if code == 0 { done = String(localized: "\(name) is removed."); m.restartWatcher(server); await m.reloadAsync() }
        else { error = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "") }
        info[id] = nil
        await load()
    }
}

/// Your own install script: from a file or an https:// address, shown before it runs.
struct CustomScriptSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    let onDone: () -> Void

    @State private var url = ""
    @State private var script = ""
    @State private var name = ""
    @State private var kind = "vpn"
    @State private var portsText = ""
    @State private var units = ""
    @State private var fetching = false
    @State private var running = false
    @State private var error: String?
    @State private var finished = false
    @State private var reviewed = false

    private var id: String {
        let base = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        let s = base.first?.isLetter == true ? base : "x-" + base
        return String(String(s.prefix(24)).trimmingSuffix("-"))
    }
    private var portsValid: Bool {
        let trimmed = portsText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return true }
        let parts = trimmed.split(separator: " ")
        guard parts.count % 2 == 0 else { return false }
        for i in stride(from: 0, to: parts.count, by: 2) {
            guard (parts[i] == "tcp" || parts[i] == "udp"),
                  parts[i + 1].allSatisfy(\.isNumber),
                  let n = Int(parts[i + 1]), (1...65535).contains(n) else { return false }
        }
        return true
    }
    private var problem: String? {
        if script.isEmpty { return String(localized: "Choose a script file or download one first.") }
        if name.trimmingCharacters(in: .whitespaces).isEmpty || name.count > 40 { return String(localized: "Give it a name (up to 40 characters).") }
        if name.range(of: #"^[A-Za-z0-9 ._+()-]+$"#, options: .regularExpression) == nil { return String(localized: "The name can have letters, digits, spaces and . _ + ( ) -") }
        if id.count < 2 || name.filter({ $0.isLetter || $0.isNumber }).count < 2 { return String(localized: "Give it a longer name.") }
        // what the server keeps for itself (vpn-addon)
        if ["openvpn", "wireguard", "reality", "reality-xhttp", "all", "ssh", "ssh2", "reboot"].contains(id) { return String(localized: "“\(name)” means something else here; pick another name.") }
        if !portsValid { return String(localized: "Ports look like: udp 51820 tcp 8080") }
        if !reviewed { return String(localized: "Read the script, then tick that you have.") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom script").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("It runs on \(server) as root, so only use a script you trust. At a cloud provider VPN Sync takes a snapshot first.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("https://… address of the script", text: $url).textFieldStyle(.roundedBorder)
                Button(fetching ? "Getting…" : "Get") { Task { await fetch() } }.disabled(fetching || !url.hasPrefix("https://"))
                Text("or").foregroundStyle(.secondary)
                Button("Choose File…") { choose() }
            }
            if !script.isEmpty {
                ScrollView { Text(script).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 170).padding(8).background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                Toggle("I've read this script and want it to run on \(server)", isOn: $reviewed)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("e.g. Outline", text: $name).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("It's a").foregroundStyle(.secondary)
                    Picker("", selection: $kind) { Text("VPN").tag("vpn"); Text("Service").tag("service") }.pickerStyle(.segmented).labelsHidden().frame(width: 200)
                }
                GridRow {
                    Text("Ports").foregroundStyle(.secondary)
                    TextField("udp 51820 tcp 8080 (opened at your cloud provider)", text: $portsText).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Service").foregroundStyle(.secondary)
                    TextField("its systemd unit, e.g. outline.service (found on its own if empty)", text: $units).textFieldStyle(.roundedBorder)
                }
            }
            if running || (!m.opLog.isEmpty && (error != nil || finished)) { OutputView(text: m.opLog, height: 140) }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if finished { Text("Done. It shows in Add a VPN or service, and in the services bar if it's a VPN.").font(.callout).foregroundStyle(.green) }
            HStack {
                if let problem, !running, !finished { Text(problem).font(.caption).foregroundStyle(.secondary) }
                if running { ProgressView().controlSize(.small); Text("Running the script…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(finished ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(running)
                if !finished {
                    Button("Run on \(server)") { Task { await run() } }
                        .keyboardShortcut(.defaultAction).glassButton(prominent: true)
                        .disabled(problem != nil || running)
                }
            }
        }
        .padding(24)
        .frame(width: 620)
        .glassSheet()
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false; p.canChooseDirectories = false
        p.allowedContentTypes = [.shellScript, .plainText, .text, .data]
        guard let u = Outside.choose(p), let text = try? String(contentsOf: u, encoding: .utf8) else { return }
        script = text; reviewed = false; error = nil
        if name.isEmpty { name = u.deletingPathExtension().lastPathComponent }
    }

    private func fetch() async {
        guard let u = URL(string: url), u.scheme == "https" else { return }
        fetching = true; error = nil; defer { fetching = false }
        do {
            let (d, r) = try await URLSession.shared.data(from: u)
            guard (r as? HTTPURLResponse)?.statusCode == 200, let text = String(data: d, encoding: .utf8) else {
                error = String(localized: "Couldn't download a text script from that address."); return
            }
            script = text; reviewed = false
            if name.isEmpty { name = (u.deletingPathExtension().lastPathComponent).replacingOccurrences(of: "-", with: " ") }
        } catch { self.error = error.localizedDescription }
    }

    private func run() async {
        running = true; error = nil
        // the reviewed text is what runs: written to a private temporary file, not fetched again
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vpn-sync-custom-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do { try script.write(to: tmp, atomically: true, encoding: .utf8) } catch { self.error = error.localizedDescription; running = false; return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        var args = ["addon", server, "custom", id, "--name", name.trimmingCharacters(in: .whitespaces), "--kind", kind, "--file", tmp.path]
        if !portsText.isEmpty { args += ["--ports", portsText.trimmingCharacters(in: .whitespaces)] }
        for u in units.split(separator: " ") where !u.isEmpty { args += ["--unit", String(u)] }
        let (code, out) = await m.cli(args, label: String(localized: "Running \(name) on \(server)…"))
        running = false
        if code == 0 { finished = true; m.restartWatcher(server); onDone() }
        else { error = lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: "") }
    }
}

/// CPU, memory and disk of the server, from the live stream.
struct HealthCard: View {
    @EnvironmentObject var m: Model
    var body: some View {
        if let h = m.health {
            let pts = m.healthHistory
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Server health").font(.system(.callout, design: .rounded).weight(.semibold))
                    Spacer()
                    Text("load \(String(format: "%.2f", h.load))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                HStack(spacing: 14) {
                    meter("CPU", Double(h.cpu) / 100, "\(h.cpu)%", series: pts.map { ($0.time, Double($0.cpu) / 100) })
                    meter("Memory", h.memFraction, "\(formatBytes(h.memUsed)) of \(formatBytes(h.memTotal))", series: pts.map { ($0.time, $0.memFraction) })
                    meter("Disk", h.diskFraction, "\(formatBytes(h.diskUsed)) of \(formatBytes(h.diskTotal))", series: [])
                }
                if !h.warnings.isEmpty {
                    Label(String(localized: "Running low: \(ListFormatter.localizedString(byJoining: h.warnings)). Remove what you don't need, or move to a bigger plan at your provider."),
                          lucide: "triangle-alert", size: 13)
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(20)
        }
    }

    private func meter(_ title: LocalizedStringKey, _ f: Double, _ value: String, series: [(Date, Double)]) -> some View {
        let tint: Color = f >= 0.9 ? .red : f >= 0.75 ? .orange : Color(hex: 0x3D7CF2)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(value).font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            }
            Gauge(value: min(max(f, 0), 1)) { EmptyView() }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(tint)
            if series.count >= 2 {
                Chart {
                    ForEach(Array(series.enumerated()), id: \.offset) { _, p in
                        AreaMark(x: .value("Time", p.0), y: .value("Used", min(max(p.1, 0), 1)))
                            .foregroundStyle(tint.opacity(0.18))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.0), y: .value("Used", min(max(p.1, 0), 1)))
                            .foregroundStyle(tint)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: 0...1)
                .frame(height: 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension String {
    func trimmingSuffix(_ c: Character) -> Substring {
        var t = Substring(self)
        while t.last == c { t = t.dropLast() }
        return t
    }
}
