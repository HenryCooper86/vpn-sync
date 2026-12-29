// Server management: list, add (with host-key check), edit, remove, and set up/install.
import SwiftUI
import AppKit

struct ServerRef: Identifiable { let name: String; var id: String { name } }

/// Settings of one server, read from ~/.config/vpn-sync/<name>.conf.
struct ServerInfo {
    var host = "", user = "ubuntu", key = "", port = "22", jump = "", privateIP = "", region = "", instance = "", lastIP = ""
    /// The cloud it is on: "lightsail" (by its region), "hetzner", "digitalocean", "vultr" (with the provider's id), or ""
    var provider = "", providerID = ""
    init() {}
    init(name: String) {
        host = configValue("HOST", server: name) ?? ""
        user = configValue("SSH_USER", server: name) ?? "ubuntu"
        key = configValue("SSH_KEY", server: name) ?? ""
        port = configValue("SSH_PORT", server: name) ?? "22"
        jump = configValue("JUMP", server: name) ?? ""
        privateIP = configValue("PRIVATE_IP", server: name) ?? ""
        region = configValue("LIGHTSAIL_REGION", server: name) ?? ""
        let inst = configValue("LIGHTSAIL_INSTANCE", server: name) ?? ""
        instance = inst == name ? "" : inst
        providerID = configValue("PROVIDER_ID", server: name) ?? ""
        provider = CloudProvider.of(provider: configValue("PROVIDER", server: name), id: providerID, region: region)?.rawValue ?? ""
        lastIP = ((try? String(contentsOf: configDir.appendingPathComponent("\(name).last-ip"), encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var address: String { lastIP.isEmpty ? host : lastIP }
}

func parseKV(_ text: String) -> [String: String] {
    var out: [String: String] = [:]
    for line in text.split(separator: "\n") {
        guard let eq = line.firstIndex(of: "="), line.first?.isUppercase == true else { continue }
        out[String(line[..<eq])] = String(line[line.index(after: eq)...])
    }
    return out
}

func lastLines(_ text: String, _ n: Int = 3) -> String {
    text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("trying ") }.suffix(n).joined(separator: "\n")
}

/// What vpn-sync takes: no leading "-", and none of its own commands.
/// Why a server can't be renamed to `new` (the Servers sheet and the menu bar), or nil.
func serverRenameProblem(_ old: String, to new: String, servers: [String]) -> String? {
    if new.isEmpty { return String(localized: "Enter a name.") }
    if cliCommands.contains(new) { return String(localized: "“\(new)” is a vpn-sync command; pick another name.") }
    if !isValidServerName(new) { return String(localized: "Use letters, numbers, - and _ (no spaces), up to 40.") }
    if new != old && servers.contains(where: { $0 != old && $0.lowercased() == new.lowercased() }) { return String(localized: "“\(new)” already exists.") }
    return nil
}
func isValidServerName(_ s: String) -> Bool {
    !s.isEmpty && s.count <= 40 && !s.hasPrefix("-") && !cliCommands.contains(s)
        && !["set", "open", "fallback"].contains(s)
        && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
}
/// COMMANDS in vpn-sync: "vpn-sync status" can't also mean a server named status.
let cliCommands: Set<String> = ["help", "version", "doctor", "audit", "guest", "guest-cleanup", "guest-pass", "overview", "best", "idle", "web", "completion", "prefs", "tui", "live", "events", "online", "reach", "iphone", "app", "traffic", "trends", "show", "history", "backups", "addon", "alerts", "backup", "restore", "sub", "reality", "speed", "probe-info", "report", "status", "watch", "ports", "update", "ssh-port", "rekey",
                                "usage", "limits", "limit", "expire", "pause", "resume", "guard", "label", "person", "cap", "hours", "places", "networks", "split",
                                "service", "aws", "cloud", "geo", "reboot", "server", "ddns", "ipv6", "privacy", "at-home", "disguise", "two-servers", "to-tv"]
func isValidHost(_ s: String) -> Bool {
    !s.isEmpty && s.count <= 253 && !s.hasPrefix("-") && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
}

@MainActor func chooseKeyFile() -> String? {
    let panel = NSOpenPanel()
    panel.title = String(localized: "Choose the server's private key")
    panel.message = String(localized: "Pick the SSH private key for this server (for Lightsail: the default key .pem you downloaded).")
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.showsHiddenFiles = true
    panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    return Outside.choose(panel)?.path
}

extension Model {
    /// Runs a vpn-sync command for a sheet, waiting for any running operation first.
    func cli(_ args: [String], label: String, input: String? = nil, fwOK: [String] = []) async -> (Int32, String) {
        // (a background sync of the same server counts)
        await waiting(for: args.first(where: recovering.contains)) {
            for _ in 0..<240 where busy || args.contains(where: recovering.contains) { try? await Task.sleep(nanoseconds: 250_000_000) }
        }
        guard !busy else { return (-2, String(localized: "Another operation is still running.")) }
        let before = status, srv = server
        status = .working(label)
        let r = await runCLI(args, input: input, fwOK: fwOK)
        if server != srv {
            // another server was chosen meanwhile (the menu bar can): what was known is the old one's
            status = .idle; notices = []
            Task { await check() }
        } else if case .working = status {
            // what's known of the server stays: pausing a device doesn't make an unreachable one up to date
            if case .failed = before, r.0 == 0 { status = .idle } else { status = before }
        }
        return r
    }

    /// Renames a server (the Servers sheet and the menu bar share this). The CLI moves its stats
    /// files, so its watcher is saved and stopped first; the Mac's own per-server settings follow
    /// the new name. Returns an error message, or nil.
    func renameServer(_ old: String, to new: String) async -> String? {
        let w = watchers[old]
        w?.stop(); watchers[old] = nil; parkedServers.insert(old)
        let (code, out) = await cli(["server", "rename", old, new], label: String(localized: "Renaming \(old)…"))
        parkedServers.remove(old)
        guard code == 0 else {
            if let w { watchers[old] = w; if monitoring { w.start() } }
            return String(localized: "Not renamed: \(lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: ""))")
        }
        let d = UserDefaults.standard
        func move(_ key: String) { if let v = d.object(forKey: "\(key)\(old)") { d.set(v, forKey: "\(key)\(new)"); d.removeObject(forKey: "\(key)\(old)") } }
        move("allowanceAlert."); move("healthAlert.")
        // "server/…" keys: pinned devices, chosen device types, usage alerts already sent
        func renamed(_ k: String) -> String { k.hasPrefix("\(old)/") ? "\(new)/" + k.dropFirst(old.count + 1) : k }
        if let pinned = d.string(forKey: "pinned") {
            d.set(pinned.split(separator: "\n").map { renamed(String($0)) }.joined(separator: "\n"), forKey: "pinned")
        }
        if let kinds = d.dictionary(forKey: "deviceKinds") as? [String: String] {
            d.set(Dictionary(kinds.map { (renamed($0.key), $0.value) }, uniquingKeysWith: { a, _ in a }), forKey: "deviceKinds")
        }
        if let sent = d.stringArray(forKey: "usageAlertsSent") { d.set(sent.map(renamed), forKey: "usageAlertsSent") }
        BackupKeeper.shared.renamed(old, new)
        #if VPNSYNC_TUNNEL
        if !isDemo { ThisDevice.shared.renamed(old, new) }
        #endif
        forget(old)      // it's read again under the new name
        reloadServers(select: server == old ? new : nil)
        return nil
    }

    /// Takes VPN Sync's tools off a server (vpn-sync server uninstall --yes): its VPNs keep running, and its entry and
    /// profiles stay on this Mac. Returns why it didn't, or nil.
    func uninstallServer(_ s: String, withAddons: Bool) async -> String? {
        let w = watchers[s]
        w?.stop(); watchers[s] = nil; parkedServers.insert(s)       // (what it reads is going: its stats are saved first)
        let (code, out) = await cli(["server", "uninstall", s, "--yes"] + (withAddons ? ["--with-addons"] : []), label: String(localized: "Taking VPN Sync off \(s)…"))
        parkedServers.remove(s)
        if let w { watchers[s] = w; if monitoring { w.start() } }
        guard code == 0 else {
            let why = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            return String(localized: "Not taken off: \(why.isEmpty ? String(localized: "unknown error") : why)")
        }
        forget(s)
        notices.append(String(localized: "VPN Sync is off \(s). Its entry and profiles stay on this Mac; Set Up… puts the tools back."))
        // (its --yes answers its own question only: a firewall that guards other servers too keeps the ports VPN Sync
        // opened for it, and vpn-sync names that firewall)
        let open = FirewallQuestions.portsLeftOpen(out), label = providerLabel(s)
        for f in SharedFirewall.parse(out) {
            notices.append(open.isEmpty
                ? String(localized: "The \(label) firewall “\(f.name)” guards other servers too (\(f.others)), so the ports VPN Sync opened there for \(s) stay open. Close them in \(label)'s console if nothing else uses them.")
                : String(localized: "The \(label) firewall “\(f.name)” guards other servers too (\(f.others)), so \(open.joined(separator: listSep)) stay open there. Close them in \(label)'s console if nothing else uses them."))
        }
        if server == s { await check() }
        return nil
    }

    /// Drops what's held in memory about a server.
    private func forget(_ s: String) {
        instanceStates[s] = nil; allowances[s] = nil; allowanceErrors[s] = nil; guards[s] = nil; guardErrors[s] = nil; guardTooOld.remove(s); reach[s] = nil
        reachAlerted[s] = nil; reachDismissed[s] = nil; reachMisses[s] = nil; reachLastMiss[s] = nil; reachAlertTime[s] = nil
        usageByServer[s] = nil; usageEvents[s] = nil
        unreachableNotified.remove(s); unreachableAlertTime[s] = nil
        upkeepReads[s] = nil; networkReads[s] = nil; trendReads = trendReads.filter { $0.key.split(separator: "\t").first != Substring(s) }
    }

    /// Removes a server from VPN Sync (the Servers sheet and the menu bar share this). Returns why
    /// the CLI refused, or nil.
    func removeServer(_ s: String) async -> String? {
        let w = watchers[s]
        w?.stop(); watchers[s] = nil; parkedServers.insert(s)       // its stats are saved before the files go
        let (code, out) = await cli(["server", "remove", s], label: String(localized: "Removing \(s)…"))
        parkedServers.remove(s)
        guard code == 0 else {
            if let w { watchers[s] = w; if monitoring { w.start() } }
            // e.g. "edge-2 connects through edge-1; change that first"
            let why = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            return why.isEmpty ? String(localized: "unknown error") : why
        }
        await dropped(s)
        return nil
    }

    /// What this Mac kept about a server that is no longer in its list goes too.
    private func dropped(_ s: String) async {
        let wasSelected = server == s
        forget(s)
        // a server added later under this name starts anew (pinned devices and their types are the user's own choices)
        let d = UserDefaults.standard
        d.removeObject(forKey: "allowanceAlert.\(s)"); d.removeObject(forKey: "healthAlert.\(s)")
        if let sent = d.stringArray(forKey: "usageAlertsSent") { d.set(sent.filter { !$0.hasPrefix("\(s)/") }, forKey: "usageAlertsSent") }
        BackupKeeper.shared.removed(s)
        #if VPNSYNC_TUNNEL
        if !isDemo { ThisDevice.shared.forget(s) }
        #endif
        reloadServers()
        if wasSelected && !server.isEmpty { await check() }
    }

    /// What vpn-sync cloud delete left at the provider, and whether the key or token may delete at all.
    struct DeleteResult {
        var error: String?
        var denied = false
        /// The provider's answer to the delete never came, and it couldn't say afterwards whether the server is gone.
        var unknown = false
        /// The Lightsail static IP that wasn't released ("unnamed": one this key can't look up), and how many of VPN Sync's
        /// snapshots stayed (nil: they couldn't be listed).
        var staticIPLeft: String?
        var snapshotsLeft: Int? = 0
        /// The server is deleted, and something after that failed: what the command said last.
        var after: String?
        /// Tencent Cloud took the server back but didn't terminate it: it waits in the console's recycle bin.
        var returnedOnly = false
    }

    /// Deletes a server at its provider, for good, and then removes it from this Mac as Remove does (vpn-sync cloud
    /// delete --confirm: the sheet had its name typed). The command deletes the server before anything else of it, so
    /// one that may not be deleted loses nothing, and stays in the list.
    func deleteServer(_ s: String, snapshots: Bool) async -> DeleteResult {
        let label = providerLabel(s)
        let w = watchers[s]
        w?.stop(); watchers[s] = nil; parkedServers.insert(s)       // its stats are saved before the files go
        let (code, out) = await cli(["cloud", "delete", s] + (snapshots ? ["--snapshots"] : []) + ["--confirm", s], label: String(localized: "Deleting \(s) at \(label)…"))
        parkedServers.remove(s)
        let kv = parseKV(out)
        let left: Int? = kv["SNAPSHOTS_LEFT"].map { Int($0) } ?? 0       // ("?": they couldn't be listed, so nil)
        let why = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
        // (deleted at the provider, and the command failed after that: it is gone all the same, and said so with what stayed)
        if code != 0 && kv["DELETED"] == "yes" {
            // (its entry here went too, or it is still listed: then Remove takes it off, as the sheet says)
            if !FileManager.default.fileExists(atPath: configDir.appendingPathComponent("\(s).conf").path) { await dropped(s) }
            return DeleteResult(staticIPLeft: kv["STATIC_IP_LEFT"], snapshotsLeft: left,
                                after: why.isEmpty ? String(localized: "unknown error") : why)
        }
        guard code == 0 else {
            if let w { watchers[s] = w; if monitoring { w.start() } }
            // (a key or token that may not delete: said in the app's own words, with the console beside it. The policy
            // with the permissions is the command's to print: vpn-sync aws policy --delete)
            if kv["DENIED"] == "delete" {
                return DeleteResult(error: isLightsail(s)
                    ? String(localized: "this Lightsail key isn't allowed to delete a server, so nothing was changed. Add lightsail:DeleteInstance and lightsail:ReleaseStaticIp to its policy in AWS IAM, or delete the server in the Lightsail console.")
                    : provider(s)?.isKeyed == true
                    ? String(localized: "this \(label) key isn't allowed to delete a server, so nothing was changed. Allow it at \(label), or delete the server in its console.")
                    : String(localized: "this \(label) token isn't allowed to delete a server, so nothing was changed. Allow it at \(label), or delete the server in its console."), denied: true)
            }
            return DeleteResult(error: why.isEmpty ? String(localized: "unknown error") : why, unknown: kv["DELETED"] == "unknown")
        }
        await dropped(s)
        return DeleteResult(staticIPLeft: kv["STATIC_IP_LEFT"], snapshotsLeft: left, returnedOnly: kv["RETURNED_ONLY"] == "yes")
    }
}

/// Live command output, for sheets.
struct OutputView: View {
    let text: String
    var height: CGFloat = 160
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? " " : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .id("out")
            }
            .frame(height: height)
            .glassPanel(14)
            .onChange(of: text) { proxy.scrollTo("out", anchor: .bottom) }
        }
    }
}

struct FormRow<Content: View>: View {
    let label: LocalizedStringKey
    var hint: LocalizedStringKey? = nil
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).frame(width: 120, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                content
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

// MARK: - Server list

struct ServerListSheet: View {
    @EnvironmentObject var m: Model
    /// Whether the window is wide enough for the wider sheet, which has each server's speeds and devices online.
    var roomy = true
    @Environment(\.dismiss) private var dismiss
    private enum ActiveSheet: Identifiable {
        case add, edit(String), install(String), delete(String, at: String)
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let s): return "edit:\(s)"
            case .install(let s): return "install:\(s)"
            case .delete(let s, _): return "delete:\(s)"
            }
        }
    }
    private enum ConfirmAction {
        case remove(String), uninstall(String)
        var name: String { switch self { case .remove(let s), .uninstall(let s): return s } }
    }
    @State private var sheet: ActiveSheet?
    @State private var confirm: ConfirmAction?
    @State private var error: String?
    @State private var renaming: String?
    @State private var newName = ""
    @State private var renameBusy = false
    @FocusState private var nameFocused: Bool

    private func renameProblem(_ old: String) -> String? { serverRenameProblem(old, to: newName, servers: m.servers) }

    /// Whether any server is being watched live: the rows then keep a column for its speeds and devices online.
    private var anyLive: Bool { roomy && m.servers.contains { m.watchers[$0]?.link == .live } }

    /// The server's total speed over the last 15 minutes (all devices; download above the line,
    /// upload below) and how many devices are online, when live monitoring is on.
    @ViewBuilder private func serverActivity(_ name: String) -> some View {
        if let w = m.watchers[name], w.link == .live {
            let cutoff = (w.history.last?.time ?? Date()).addingTimeInterval(-900)
            HStack(spacing: 8) {
                Sparkline(history: w.history.filter { $0.time >= cutoff }, name: name, width: 64, height: 22)
                    .frame(width: 64, height: 22)      // (it draws nothing in its first seconds: the count keeps its place)
                Text("\(w.onlineDevices.count) online")
                    .font(.system(.caption, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .leading)
            }
            .help("All devices on \(name), last 15 minutes")
        }
    }

    private func rename(_ old: String) {
        guard renameProblem(old) == nil, newName != old, !renameBusy else { return }
        renameBusy = true
        let to = newName
        Task {
            let err = await m.renameServer(old, to: to)
            renameBusy = false
            if err == nil { renaming = nil }
            error = err
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Servers").font(.system(size: 22, weight: .bold, design: .rounded))
            if m.servers.isEmpty {
                Text("No servers yet. Add one to get started.").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(m.servers, id: \.self) { name in
                    let info = ServerInfo(name: name)
                    HStack(spacing: 10) {
                        LucideIcon(name == m.server ? "circle-check" : "server", size: 16)
                            .foregroundStyle(name == m.server ? Color.brandInk : .secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            if renaming == name {
                                HStack(spacing: 6) {
                                    TextField("New name", text: $newName)
                                        .textFieldStyle(.roundedBorder).frame(width: 200)
                                        .focused($nameFocused)
                                        .onSubmit { rename(name) }
                                    Button("Save") { rename(name) }
                                        .glassButton(prominent: true)
                                        .disabled(renameBusy || newName == name || renameProblem(name) != nil)
                                    Button("Cancel") { renaming = nil }.disabled(renameBusy)
                                }
                                Text(renameProblem(name) ?? String(localized: "Its Desktop folder is renamed too."))
                                    .font(.caption)
                                    .foregroundStyle(renameProblem(name) == nil ? Color.secondary : Color.red)
                            } else {
                                HStack(spacing: 6) {
                                    Text(name).font(.system(.body, design: .rounded).weight(.semibold))
                                        .lineLimit(1).truncationMode(.middle)
                                    UpkeepBadge(server: name, size: 13)
                                }
                                Text(info.jump.isEmpty ? "\(info.user)@\(info.address.isEmpty ? "?" : info.address)"
                                     : String(localized: "\(info.user)@\(info.address.isEmpty ? "?" : info.address), through \(info.jump) at \(info.privateIP)"))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                                    .help(info.jump.isEmpty ? "\(info.user)@\(info.address)"
                                           : String(localized: "\(info.user)@\(info.address), through \(info.jump) at \(info.privateIP)"))
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(-1)      // the buttons keep their width; a long name or address gives way
                        if renaming != name {
                            if anyLive { serverActivity(name).frame(width: 124, alignment: .leading) }
                            // (the server in use keeps the button's place, so the columns line up)
                            Button("Use") { m.selectServer(name); dismiss() }
                                .opacity(name == m.server ? 0 : 1).disabled(name == m.server)
                                .accessibilityHidden(name == m.server)
                            Button("Rename…") { renaming = name; newName = name; error = nil; nameFocused = true }
                        }
                        Button("Edit…") { sheet = .edit(name) }
                        Button("Set Up…") { sheet = .install(name) }
                            .help("Install or repair OpenVPN, WireGuard and the server tools")
                        Menu {
                            Button("Take VPN Sync Off…") { confirm = .uninstall(name) }
                            // (only where VPN Sync knows the server's cloud: the provider is asked for it by name or id)
                            if let p = m.provider(name) {
                                Button("Delete at \(p.label)…") { error = nil; sheet = .delete(name, at: p.label) }
                            }
                        } label: { LucideIcon("ellipsis", size: 13, label: String(localized: "More for \(name)")).foregroundStyle(.secondary).frame(width: 20, height: 18) }
                            .fullLabelMenu().accessibilityLabel("More for \(name)")
                        Button { confirm = .remove(name) } label: { LucideIcon("trash-2", label: String(localized: "Remove \(name) from VPN Sync")) }
                            .help("Remove from VPN Sync")
                    }
                    .controlSize(.small)
                    .padding(.vertical, 10).padding(.horizontal, 12)
                    .glassPanel(16)
                    .padding(.bottom, 8)
                }
            }
            .disabled(m.busy)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Button { sheet = .add } label: { Label("Add Server…", lucide: "plus") }
                if m.servers.count > 1 {
                    Button { dismiss(); m.showFleet = true } label: { Label("All Servers Overview…", lucide: "gauge") }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).glassButton(prominent: true)
            }
        }
        .padding(24)
        .frame(width: roomy ? 760 : 650)
        .glassSheet()
        .sheet(item: $sheet) { active in
            switch active {
            case .add: AddServerSheet().environmentObject(m)
            case .edit(let name): EditServerSheet(name: name).environmentObject(m)
            case .install(let name): InstallSheet(name: name).environmentObject(m)
            case .delete(let name, let label): DeleteServerSheet(server: name, label: label).environmentObject(m)
            }
        }
        .alert(confirm.map {
            switch $0 {
            case .remove(let n): return String(localized: "Remove “\(n)” from VPN Sync?")
            case .uninstall(let n): return String(localized: "Take VPN Sync off “\(n)”?")
            }
        } ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { action in
            switch action {
            case .remove(let n):
                Button("Remove", role: .destructive) { Task { error = await m.removeServer(n) } }
                Button("Cancel", role: .cancel) {}
            case .uninstall(let n):
                Button("Take Off", role: .destructive) { Task { error = await m.uninstallServer(n, withAddons: false) } }
                Button("Also Remove Reality and Add-ons", role: .destructive) { Task { error = await m.uninstallServer(n, withAddons: true) } }
                Button("Cancel", role: .cancel) {}
            }
        } message: { action in
            switch action {
            case .remove:
                Text("This only removes it from this Mac: its settings, the copy of its key and its pinned host key. The server keeps running and its Desktop folder is kept.")
                    #if VPNSYNC_TUNNEL
                    .adding(isDemo ? nil : { if case .remove(let n) = action { return ThisDevice.shared.blockStays(m.linkServers(), server: n) }; return nil }())
                    #endif
            case .uninstall:
                Text("Its tools, timers, counters, limits and report data go, with the second SSH port, subscriptions and alerts. Paused and capped devices are free again, and every subscription address stops working. OpenVPN and WireGuard are never touched; Reality and the add-ons keep running as they are unless you remove them too. This Mac keeps the server's entry and its profiles.")
            }
        }
    }
}

// MARK: - Delete at the provider

/// Deletes a server at its provider, for good, and removes it from this Mac (vpn-sync cloud delete). What would go and
/// what would stay is read first (--dry-run), and nothing is deleted before the server's name is typed. VPN Sync's
/// snapshots of it stay unless the box is ticked; what stayed and is billed is said at the end.
struct DeleteServerSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    /// The provider's name, kept from before: once the server is gone, its settings no longer say.
    let label: String
    @State private var plan: [String: String]?
    @State private var planError: String?
    @State private var typed = ""
    @State private var withSnapshots = false
    @State private var working = false
    @State private var result: Model.DeleteResult?

    private var snapshots: Int { Int(plan?["SNAPSHOTS"] ?? "") ?? 0 }
    private var deleted: Bool { result != nil && result?.error == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete “\(server)” at \(label)").font(.system(size: 22, weight: .bold, design: .rounded))
            if deleted { done } else { asking }
        }
        .padding(24)
        .frame(width: 540)
        .glassSheet()
        .task { await read() }
    }

    @ViewBuilder private var asking: some View {
        Text("This deletes the server itself at \(label), with its disk and everything on it, and then removes it from this Mac. It can't be undone: every device loses this VPN, and its profiles stop working.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let plan {
            VStack(alignment: .leading, spacing: 8) {
                line("trash-2", goes(plan))
                if plan["PROVIDER"] == "tencent" || plan["PROVIDER"] == "huawei" {
                    line("archive", String(localized: "It was paid for ahead: \(label) takes it back and refunds the days not used by its own rules."))
                }
                if let here = plan["LOCAL_IP"], here != "unknown", let there = plan["IP"] {
                    line("triangle-alert", String(localized: "At \(label) its address is \(there), and this Mac has \(here). Make sure it is the right server."), warn: true)
                } else if plan["LOCAL_IP"] != nil {
                    line("triangle-alert", String(localized: "Its address at \(label) can't be compared with the one this Mac has. Make sure it is the right server."), warn: true)
                }
                if let ip = plan["STATIC_IP"] {
                    if ip == "unnamed" {
                        line("triangle-alert", String(localized: "Its static IP isn't one VPN Sync made, and this key may not look up its name. Release it in the Lightsail console afterwards: one attached to nothing is billed."), warn: true)
                    } else {
                        line("trash-2", String(localized: "To be released too: its static IP \(ip). One attached to nothing is billed."))
                    }
                }
                if plan["SNAPSHOTS"] == "?" {
                    line("archive", String(localized: "Stays: any snapshots of it (they couldn't be listed). \(label) goes on charging for them."))
                } else if snapshots > 0 {
                    Toggle(isOn: $withSnapshots) { Text("Also delete the snapshots VPN Sync took of it (\(snapshots))") }
                    Text("If they stay, \(label) bills them until you delete them in its console. With one you can make the server again there.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                line("archive", String(localized: "Stays: anything else of it at \(label), like more disks, other snapshots or a reserved address."))
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).glassPanel(16)
            FormRow(label: "Server name", hint: "Type \(server) to confirm.") {
                TextField("Server name", text: $typed).textFieldStyle(.roundedBorder).onSubmit { if typed == server { delete() } }
            }
        } else if let planError {
            Text(planError).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking \(label)…").foregroundStyle(.secondary) }
        }
        if let why = result?.error {
            // (an answer that never came: the command's own words say what isn't known, and how to find out)
            Text(result?.unknown == true ? why.prefix(1).uppercased() + why.dropFirst() : String(localized: "Not deleted: \(why)"))
                .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            if planError != nil || result?.denied == true || result?.unknown == true {
                Button("Open the \(label) Console") { Task { await m.openConsole(server) } }
            }
            if working { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            Button("Delete Server") { delete() }
                .glassButton(prominent: true, danger: true).disabled(working || plan == nil || typed != server)
        }
    }

    @ViewBuilder private var done: some View {
        if let after = result?.after {
            Text("“\(server)” is deleted at \(label).").fixedSize(horizontal: false, vertical: true)
            line("triangle-alert", String(localized: "What comes after that didn't finish: \(after). If “\(server)” is still listed, Remove takes it off this Mac; look in the \(label) console for what of it is left and billed."), warn: true)
        } else {
            Text("“\(server)” is deleted at \(label) and removed from this Mac. Its Desktop folder is kept.")
                .fixedSize(horizontal: false, vertical: true)
        }
        if result?.returnedOnly == true {
            line("triangle-alert", String(localized: "\(label) took it back but didn't terminate it: it waits in the console's recycle bin, which \(label) clears by itself."), warn: true)
        }
        if let ip = result?.staticIPLeft {
            line("triangle-alert", ip == "unnamed" ? String(localized: "Its static IP is still there, attached to nothing, and billed. Release it in the Lightsail console.")
                 : String(localized: "Its static IP \(ip) wasn't released, and is billed while it is attached to nothing. Release it in the Lightsail console."), warn: true)
        }
        if let r = result, r.snapshotsLeft == nil, r.after == nil {
            line("triangle-alert", String(localized: "Its snapshots couldn't be listed, so none was deleted: \(label) bills any there are until you delete them in its console."), warn: true)
        } else if let n = result?.snapshotsLeft, n > 0 {
            line("archive", String(localized: "VPN Sync's snapshots of it are still at \(label) (\(n)), and billed until you delete them in its console."))
        }
        HStack {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).glassButton(prominent: true)
        }
    }

    /// What is deleted, by the provider's name for it and its address there.
    private func goes(_ plan: [String: String]) -> String {
        let there = plan["REMOTE_NAME"] ?? server
        if let ip = plan["IP"] { return String(localized: "To be deleted: \(there), at \(ip)") }
        return String(localized: "To be deleted: \(there)")
    }

    private func line(_ icon: String, _ text: String, warn: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            LucideIcon(icon, size: 13).foregroundStyle(warn ? Color.orange : .secondary).frame(width: 16)
            Text(text).font(.callout).foregroundStyle(warn ? Color.orange : .primary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func read() async {
        let (code, out) = await m.runCLI(["cloud", "delete", server, "--dry-run"], quiet: true)
        if code == 0 { plan = parseKV(out) }
        else if parseKV(out)["UNSUPPORTED"] == "delete" {
            // (Alibaba Cloud: its API has nothing that deletes or gives back a server)
            planError = String(localized: "\(label)'s API has no way to delete a server, so VPN Sync can't. Unsubscribe from it in the \(label) console; after that, Remove takes it off this Mac.")
        } else {
            let why = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            planError = String(localized: "\(label) couldn't be asked about \(server): \(why.isEmpty ? String(localized: "unknown error") : why)")
        }
    }

    private func delete() {
        guard typed == server, plan != nil, !working else { return }
        working = true; result = nil
        Task {
            result = await m.deleteServer(server, snapshots: withSnapshots)
            working = false
        }
    }
}

// MARK: - Add server

struct AddServerSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss

    enum Step { case details, verify, setup }
    @State private var step: Step = .details
    @State private var name = ""
    @State private var host = ""
    @State private var user = "ubuntu"
    @State private var port = "22"
    @State private var keyPath = ""
    @State private var useJump = false
    @State private var jump = ""
    @State private var privateIP = ""
    @State private var region = ""
    @State private var instance = ""
    @State private var provider = ""
    @State private var providerID = ""
    @State private var hostKey = ""
    @State private var fingerprint = ""
    @State private var error: String?
    @State private var working = false

    private var problem: String? {
        if cliCommands.contains(name) { return String(localized: "“\(name)” is a vpn-sync command; pick another name.") }
        if !name.isEmpty && !isValidServerName(name) { return String(localized: "Name: use letters, numbers, - and _ (no spaces).") }
        if m.servers.contains(where: { $0.lowercased() == name.lowercased() }) { return String(localized: "A server named “\(name)” already exists. Set Up… and Edit… in Manage servers finish or change it; to start over, remove it there.") }
        if !host.isEmpty && !isValidHost(host) { return String(localized: "Address: an IP address or hostname.") }
        if Int(port).map({ !(1...65535).contains($0) }) ?? true { return String(localized: "SSH port must be 1–65535.") }
        if useJump && !privateIP.isEmpty && !isIPv4(privateIP) { return String(localized: "Private IP must be an IPv4 address.") }
        return nil
    }
    private var ready: Bool {
        !name.isEmpty && !host.isEmpty && !user.isEmpty && !keyPath.isEmpty && problem == nil
            && (!useJump || (!jump.isEmpty && isIPv4(privateIP)))
            && (provider.isEmpty || provider == "lightsail" || !providerID.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(step == .setup ? String(localized: "Set Up \(name)") : String(localized: "Add Server")).font(.system(size: 22, weight: .bold, design: .rounded))
            switch step {
            case .details: details
            case .verify: verify
            case .setup: InstallPanel(name: name, onDone: { dismiss() }, onStartOver: { await startOver() })
            }
        }
        .padding(24)
        .frame(width: 600)
        .glassSheet()
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Any Ubuntu, Debian, AlmaLinux, Rocky, CentOS or Fedora server you can SSH into with a key. Fresh servers get OpenVPN and WireGuard installed in the next step.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            FormRow(label: "Name", hint: "Shown in VPN Sync and used for the Desktop folder, e.g. Tokyo-1.") {
                TextField("MyServer", text: $name).textFieldStyle(.roundedBorder)
            }
            FormRow(label: "Address", hint: "The server's public IP or hostname.") {
                TextField("203.0.113.10", text: $host).textFieldStyle(.roundedBorder)
            }
            FormRow(label: "SSH user", hint: "ubuntu on Lightsail/EC2 Ubuntu, admin on Debian, root on most other VPS.") {
                HStack {
                    TextField("ubuntu", text: $user).textFieldStyle(.roundedBorder).frame(width: 160)
                    Text("Port").foregroundStyle(.secondary)
                    TextField("22", text: $port).textFieldStyle(.roundedBorder).frame(width: 60)
                }
            }
            FormRow(label: "Private key", hint: "Lightsail: Account → SSH keys → download the default key for the region (.pem). A copy is kept in ~/.config/vpn-sync/keys.") {
                HStack {
                    Text(keyPath.isEmpty ? String(localized: "No key chosen") : (keyPath as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(keyPath.isEmpty ? .secondary : .primary)
                    Spacer()
                    Button("Choose…") { if let p = chooseKeyFile() { keyPath = p } }
                }
            }
            CloudFields(provider: $provider, region: $region, instance: $instance, providerID: $providerID, host: $host)
            if !m.servers.isEmpty {
                FormRow(label: "", hint: useJump ? "Use when SSH is closed to the internet but this server shares a private network with another one (e.g. Lightsail servers in the same region)." : nil) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Connect through another server", isOn: $useJump)
                        if useJump {
                            HStack {
                                Picker("Via", selection: $jump) {
                                    Text("Choose…").tag("")
                                    ForEach(m.servers, id: \.self) { Text($0).tag($0) }
                                }.menuInk()
                                .frame(width: 220)
                                TextField("private IP, e.g. 172.26.0.10", text: $privateIP)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small); Text("Contacting server…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Next") { Task { await fetchHostKey() } }
                    .keyboardShortcut(.defaultAction).glassButton(prominent: true)
                    .disabled(!ready || working)
            }
        }
    }

    private var verify: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Check the server's identity").font(.headline)
            Text("This is the fingerprint of \(useJump ? privateIP : host)'s SSH host key. VPN Sync will only ever talk to a server with this key. On a server you just created it's normally fine to accept; to be sure, compare it with the output of `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the server.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(fingerprint)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel(14)
            if !m.opLog.isEmpty && working { OutputView(text: m.opLog, height: 90) }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small); Text("Adding and logging in…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Back") { step = .details; error = nil }.disabled(working)
                Button("Trust and Add") { Task { await addServer() } }
                    .keyboardShortcut(.defaultAction).glassButton(prominent: true).disabled(working)
            }
        }
    }

    private func fetchHostKey() async {
        working = true; error = nil
        defer { working = false }
        var args = ["server", "hostkey", "--port", port]
        if useJump { args += ["--jump", jump, "--private-ip", privateIP] } else { args += ["--host", host] }
        let (code, out) = await m.cli(args, label: String(localized: "Contacting \(host)…"))
        let kv = parseKV(out)
        guard code == 0, let hk = kv["HOSTKEY"], let fp = kv["FINGERPRINT"] else {
            error = String(localized: "Couldn't get the server's SSH key. \(lastLines(out, 2))\nCheck the address and that port \(port) is open in the server's firewall.")
            return
        }
        hostKey = hk; fingerprint = fp; step = .verify
    }

    private func addServer() async {
        working = true; error = nil
        defer { working = false }
        var args = ["server", "add", name, "--host", host, "--user", user, "--port", port,
                    "--key", keyPath, "--hostkey-line", hostKey]
        if useJump { args += ["--jump", jump, "--private-ip", privateIP] }
        if provider == "lightsail" {
            if !region.isEmpty { args += ["--region", region] }
            let inst = instance.trimmingCharacters(in: .whitespaces)
            if !inst.isEmpty { args += ["--instance", inst] }
        }
        else if !provider.isEmpty { args += ["--provider", provider, "--provider-id", providerID] }
        let (code, out) = await m.cli(args, label: String(localized: "Adding \(name)…"))
        // (nothing is saved then: the name stays free, and Trust and Add or Back tries again)
        guard code == 0 else {
            let why = lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "")
            error = String(localized: "Not added: \(why.isEmpty ? String(localized: "unknown error") : why)")
            return
        }
        m.reloadServers(select: name)
        step = .setup
    }

    /// Setup failed, and what was typed is to be changed: the entry goes (not the server), so its name is free again,
    /// and the form comes back as it was filled in. Returns why it couldn't, or nil.
    private func startOver() async -> String? {
        if let why = await m.removeServer(name) { return why }
        error = nil; step = .details
        return nil
    }
}

// MARK: - Edit server

struct EditServerSheet: View {
    let name: String
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var info = ServerInfo()
    @State private var newKey = ""
    @State private var useJump = false
    @State private var error: String?
    @State private var working = false
    @State private var newHostKey = ""
    @State private var newFingerprint = ""

    private var problem: String? {
        if !isValidHost(info.host) { return String(localized: "Address: an IP address or hostname.") }
        if info.user.isEmpty { return String(localized: "SSH user is required.") }
        if Int(info.port).map({ !(1...65535).contains($0) }) ?? true { return String(localized: "SSH port must be 1–65535.") }
        if useJump && (info.jump.isEmpty || !isIPv4(info.privateIP)) { return String(localized: "Choose a server to go through and its private IPv4.") }
        if !info.provider.isEmpty, info.provider != "lightsail", info.providerID.isEmpty { return String(localized: "Choose the server at \(CloudProvider(rawValue: info.provider)?.label ?? info.provider).") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Edit \(name)").font(.system(size: 22, weight: .bold, design: .rounded))
            FormRow(label: "Address", hint: info.lastIP.isEmpty || info.lastIP == info.host ? "Public IP or hostname. Change it here when the server's IP changes." : "Last seen at \(info.lastIP). Change it here when the server's IP changes.") {
                TextField("IP or hostname", text: $info.host).textFieldStyle(.roundedBorder)
            }
            FormRow(label: "SSH user") {
                HStack {
                    TextField("ubuntu", text: $info.user).textFieldStyle(.roundedBorder).frame(width: 160)
                    Text("Port").foregroundStyle(.secondary)
                    TextField("22", text: $info.port).textFieldStyle(.roundedBorder).frame(width: 60)
                }
            }
            FormRow(label: "Private key") {
                HStack {
                    Text(((newKey.isEmpty ? info.key : newKey) as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                    if !newKey.isEmpty { Text("(new)").font(.caption).foregroundStyle(.orange) }
                    Spacer()
                    Button("Choose…") { if let p = chooseKeyFile() { newKey = p } }
                }
            }
            CloudFields(provider: $info.provider, region: $info.region, instance: $info.instance, providerID: $info.providerID, host: $info.host, editing: name)
            FormRow(label: "") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Connect through another server", isOn: $useJump)
                    if useJump {
                        HStack {
                            Picker("Via", selection: $info.jump) {
                                Text("Choose…").tag("")
                                ForEach(m.servers.filter { $0 != name }, id: \.self) { Text($0).tag($0) }
                            }.menuInk()
                            .frame(width: 220)
                            TextField("private IP", text: $info.privateIP).textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }
            Divider()
            FormRow(label: "Host key", hint: newFingerprint.isEmpty ? "If the server was rebuilt it has a new SSH key and VPN Sync will refuse to connect. Fetch and trust the new one here." : "New fingerprint: \(newFingerprint). It's saved when you press Save.") {
                Button("Fetch New Host Key…") { Task { await fetchHostKey() } }.disabled(working)
            }
            FormRow(label: "Second SSH port", hint: "Another way in for VPN Sync when a network blocks the usual SSH port. Keys only, next to the server's own SSH, which isn't changed. VPN Sync tries it when the first doesn't answer.") {
                SSHPortRow(server: name)
            }
            FormRow(label: "Dynamic DNS", hint: "Profiles and links get a name that follows the server's IP, so devices keep working after the IP changes. Each device needs its new profile once; until the IP changes, the one it has works.") {
                DynamicDNSRow(server: name)
            }
            FormRow(label: "IPv6", hint: "Lets devices reach the server's VPNs over IPv6 as well, on the server's public IPv6 address. Off by default.") {
                IPv6Row(server: name)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction).glassButton(prominent: true)
                    .disabled(working || problem != nil)
            }
        }
        .padding(24)
        .frame(width: 600)
        .glassSheet()
        .onAppear {
            info = ServerInfo(name: name)
            if info.host.isEmpty { info.host = info.lastIP }
            useJump = !info.jump.isEmpty
        }
    }

    private func fetchHostKey() async {
        working = true; error = nil
        defer { working = false }
        var args = ["server", "hostkey", "--port", info.port]
        if useJump { args += ["--jump", info.jump, "--private-ip", info.privateIP] } else { args += ["--host", info.host] }
        let (code, out) = await m.cli(args, label: String(localized: "Fetching host key…"))
        let kv = parseKV(out)
        guard code == 0, let hk = kv["HOSTKEY"], let fp = kv["FINGERPRINT"] else {
            error = String(localized: "Couldn't get the host key: \(lastLines(out, 2))"); return
        }
        newHostKey = hk; newFingerprint = fp
    }

    private func save() async {
        working = true; error = nil
        defer { working = false }
        var args = ["server", "edit", name, "--host", info.host, "--user", info.user, "--port", info.port,
                    "--jump", useJump ? info.jump : "none"]
        if useJump { args += ["--private-ip", info.privateIP] }
        // one cloud at a time: Lightsail by its region (none clears it, the word the menus take too), the others by the provider's id;
        // none clears both
        let prev = ServerInfo(name: name)
        let was = prev.provider
        if info.provider.isEmpty || info.provider == "lightsail" {
            let region = info.provider.isEmpty ? "" : info.region.trimmingCharacters(in: .whitespaces)
            args += ["--region", region.isEmpty ? "none" : region]
            let inst = info.provider.isEmpty ? "" : info.instance.trimmingCharacters(in: .whitespaces)
            if inst != prev.instance {
                args += ["--instance", inst.isEmpty ? "none" : inst]
            }
            if !was.isEmpty && was != "lightsail" { args += ["--provider", "none"] }
        } else {
            args += ["--provider", info.provider, "--provider-id", info.providerID]
        }
        if !newKey.isEmpty { args += ["--key", newKey] }
        if !newHostKey.isEmpty { args += ["--hostkey-line", newHostKey] }
        let (code, out) = await m.cli(args, label: String(localized: "Saving \(name)…"))
        guard code == 0 else { error = lastLines(out, 2); return }
        m.reloadServers(select: m.server == name ? name : nil)
        if m.server == name { m.manualIP = "" ; Task { await m.check() } }
        dismiss()
    }
}

// MARK: - Install / set up

struct InstallSheet: View {
    let name: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set Up \(name)").font(.system(size: 22, weight: .bold, design: .rounded))
            InstallPanel(name: name, onDone: { dismiss() })
        }
        .padding(24)
        .frame(width: 600)
        .glassSheet()
    }
}

struct InstallPanel: View {
    let name: String
    let onDone: () -> Void
    /// Only while the server is being added: back to its details after a failure (returns why it couldn't, or nil)
    var onStartOver: (() async -> String?)?
    @EnvironmentObject var m: Model

    enum Phase { case probing, ready, installing, finished, failed }
    @State private var phase: Phase = .probing
    @State private var probe: [String: String] = [:]
    @State private var error: String?
    @State private var installOVPN = true
    @State private var ovpnProto = "tcp"
    @State private var ovpnPort = "443"
    @State private var installWG = true
    @State private var wgPort = "443"
    @State private var dns = 3
    @State private var installReality = false
    @State private var realityPort = "443"
    @State private var client = "client"
    // ports of VPNs that are already installed (from the probe); changed after setup if edited
    @State private var curOVPNProto = "tcp"
    @State private var curOVPNPort = ""
    @State private var curWGPort = ""
    @State private var portNotes: [String] = []
    /// The install itself went well (what failed is a port moved after it): there is nothing to start over
    @State private var installed = false
    @State private var leaving = false

    private let dnsChoices = [(1, String(localized: "System resolvers")), (2, "Google"), (3, "Cloudflare 1.1.1.1"), (4, "OpenDNS"),
                              (5, "Quad9"), (6, "Gcore"), (7, "AdGuard")]
    private var hasOVPN: Bool { (probe["OPENVPN"] ?? "none") != "none" }
    private var hasWG: Bool { (probe["WIREGUARD"] ?? "none") != "none" }
    /// nil when the server's tools are too old to report it
    private var hasReality: Bool { (probe["REALITY"] ?? "none") != "none" }
    private var willInstallReality: Bool { !hasReality && installReality && probe["REALITY"] != nil }
    private var hasTools: Bool { probe["TOOLS"] == "installed" }
    private var willInstallVPN: Bool { (!hasOVPN && installOVPN) || (!hasWG && installWG) }

    /// The installed VPNs' ports as the probe found them ("tcp 443").
    private func probed(_ key: String) -> (proto: String, port: String)? {
        guard let v = probe[key], v != "none" else { return nil }
        let p = v.split(separator: " ").map(String.init)
        return p.count == 2 ? (p[0].hasPrefix("tcp") ? "tcp" : "udp", p[1]) : nil
    }
    private var ovpnPortChanged: Bool {
        guard let c = probed("OPENVPN") else { return false }
        return c.port != curOVPNPort || c.proto != curOVPNProto
    }
    private var wgPortChanged: Bool { probed("WIREGUARD").map { $0.port != curWGPort } ?? false }
    /// What OpenVPN and WireGuard will use after setup.
    private var finalOVPN: (proto: String, port: String)? {
        hasOVPN ? (curOVPNProto, curOVPNPort) : (installOVPN ? (ovpnProto, ovpnPort) : nil)
    }
    private var finalWG: String? { hasWG ? curWGPort : (installWG ? wgPort : nil) }

    private var problem: String? {
        func ok(_ s: String) -> Bool { Int(s).map { (1...65535).contains($0) } ?? false }
        if let o = finalOVPN, !ok(o.port) { return String(localized: "OpenVPN port must be 1–65535.") }
        if let w = finalWG, !ok(w) { return String(localized: "WireGuard port must be 1–65535.") }
        if let o = finalOVPN, let w = finalWG, o.proto == "udp", o.port == w {
            return String(localized: "OpenVPN (UDP) and WireGuard can't share a UDP port.")
        }
        if let o = finalOVPN, o.proto == "tcp", o.port == "22" { return String(localized: "TCP 22 is SSH's port.") }
        if willInstallReality {
            if !ok(realityPort) { return String(localized: "Reality port must be 1–65535.") }
            if realityPort == "22" { return String(localized: "TCP 22 is SSH's port.") }
            if let o = finalOVPN, o.proto == "tcp", o.port == realityPort { return String(localized: "OpenVPN already uses TCP \(realityPort); pick another Reality port.") }
        }
        if willInstallVPN && (client.isEmpty || nameProblem(client, existing: []) != nil) { return String(localized: "First device name: 1–15 letters, numbers, - or _.") }
        if !hasOVPN && !hasWG && !installOVPN && !installWG { return String(localized: "Choose at least one VPN to install.") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch phase {
            case .probing:
                HStack { ProgressView().controlSize(.small); Text("Checking what's installed on \(name)…") }
                OutputView(text: m.opLog, height: 80)
            case .ready:
                options
            case .installing:
                Text(willInstallVPN || willInstallReality ? "Installing… a fresh OpenVPN install takes a few minutes. Keep this window open." : "Setting up…")
                    .font(.callout)
                OutputView(text: m.opLog, height: 260)
            case .finished:
                Label(String(localized: "\(name) is ready."), lucide: "circle-check").foregroundStyle(.green).font(.headline)
                Text(m.isLightsail(name)
                     ? String(localized: "Its profiles were copied to your Desktop. VPN Sync opened its ports in the Lightsail firewall where the key allows it (\(portSummary)); the output says if any need opening by hand.")
                     : m.provider(name).map { String(localized: "Its profiles were copied to your Desktop. VPN Sync opened its ports in the \($0.label) firewall where its token or key allows it (\(portSummary)); the output says if any need opening by hand.") }
                     ?? String(localized: "Its profiles were copied to your Desktop. Make sure the VPN ports are open in the server's firewall (\(portSummary))."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(portNotes, id: \.self) { Label($0, lucide: "circle-check", size: 13).labelStyle(TightLabel()).font(.callout) }
                OutputView(text: m.opLog, height: 160)
                HStack { Spacer(); Button("Done") { m.selectServer(name); onDone() }.keyboardShortcut(.defaultAction).glassButton(prominent: true) }
            case .failed:
                Label(String(localized: "Setup didn't finish."), lucide: "octagon-x").foregroundStyle(.red).font(.headline)
                if let error { Text(error).font(.callout).fixedSize(horizontal: false, vertical: true) }
                OutputView(text: m.opLog, height: 200)
                HStack {
                    Spacer()
                    Button("Close") { onDone() }.disabled(leaving)
                    if let onStartOver, !installed {
                        Button("Change Details…") { Task { leaving = true; if let why = await onStartOver() { error = why }; leaving = false } }
                            .help("Takes \(name) off this Mac's list and goes back to its address, user and key. The server itself isn't touched.")
                            .disabled(leaving)
                    }
                    Button("Check Again") { Task { await runProbe() } }.glassButton(prominent: true).disabled(leaving)
                }
            }
        }
        .task { await runProbe() }
    }

    private var portSummary: String {
        var parts: [String] = []
        if let o = finalOVPN { parts.append("\(o.proto.uppercased()) \(o.port)") }
        if let w = finalWG { parts.append("UDP \(w)") }
        if hasReality, let p = probe["REALITY"]?.split(separator: " ").last { parts.append(String(localized: "TCP \(String(p)) for Reality")) }
        else if willInstallReality { parts.append(String(localized: "TCP \(realityPort) for Reality")) }
        return parts.joined(separator: clauseSep)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow { Text("System").foregroundStyle(.secondary); Text(probe["OS"] ?? String(localized: "unknown")) }
                GridRow { Text("OpenVPN").foregroundStyle(.secondary); Text(hasOVPN ? "installed (\(probe["OPENVPN"]!.uppercased())), devices kept" : "not installed") }
                GridRow { Text("WireGuard").foregroundStyle(.secondary); Text(hasWG ? "installed (\(probe["WIREGUARD"]!.uppercased())), devices kept" : "not installed") }
                if probe["REALITY"] != nil {
                    GridRow { Text("VLESS + Reality").foregroundStyle(.secondary); Text(hasReality ? "installed (\(probe["REALITY"]!.uppercased())), will be kept" : "not installed") }
                }
                GridRow { Text("Server tools").foregroundStyle(.secondary); Text(hasTools ? "installed (will be updated)" : "will be installed") }
            }
            .font(.callout)
            if probe["PKG"] == "unsupported" {
                Text("This system isn't supported (needs apt or dnf).").foregroundStyle(.red)
            }
            if hasOVPN || hasWG {
                VStack(alignment: .leading, spacing: 8) {
                    if hasOVPN {
                        HStack {
                            Text("OpenVPN port").frame(width: 170, alignment: .leading)
                            Picker("", selection: $curOVPNProto) { Text("TCP").tag("tcp"); Text("UDP").tag("udp") }
                                .pickerStyle(.segmented).frame(width: 110).labelsHidden()
                            Text("port").foregroundStyle(.secondary)
                            TextField("443", text: $curOVPNPort).textFieldStyle(.roundedBorder).frame(width: 70)
                        }
                    }
                    if hasWG {
                        HStack {
                            Text("WireGuard port").frame(width: 170, alignment: .leading)
                            Text("UDP").foregroundStyle(.secondary).frame(width: 110)
                            Text("port").foregroundStyle(.secondary)
                            TextField("443", text: $curWGPort).textFieldStyle(.roundedBorder).frame(width: 70)
                        }
                    }
                    Text(ovpnPortChanged || wgPortChanged
                         ? (m.provider(name) != nil
                            ? String(localized: "After setup, VPN Sync moves the VPN to the new port and updates every profile and the \(m.providerLabel(name)) firewall. Devices on it need their new profile.")
                            : String(localized: "After setup, VPN Sync moves the VPN to the new port and updates every profile. Devices on it need their new profile."))
                         : String(localized: "Installed VPNs keep their port. Change it here to move them; every profile is updated."))
                        .font(.caption).foregroundStyle(ovpnPortChanged || wgPortChanged ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .glassPanel(16)
            }
            if !hasOVPN || !hasWG {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !hasOVPN {
                            HStack {
                                Toggle("Install OpenVPN", isOn: $installOVPN).frame(width: 170, alignment: .leading)
                                Picker("", selection: $ovpnProto) { Text("TCP").tag("tcp"); Text("UDP").tag("udp") }
                                    .pickerStyle(.segmented).frame(width: 110).labelsHidden().disabled(!installOVPN)
                                Text("port").foregroundStyle(.secondary)
                                TextField("443", text: $ovpnPort).textFieldStyle(.roundedBorder).frame(width: 70).disabled(!installOVPN)
                            }
                        }
                        if !hasWG {
                            HStack {
                                Toggle("Install WireGuard", isOn: $installWG).frame(width: 170, alignment: .leading)
                                Text("UDP port").foregroundStyle(.secondary)
                                TextField("443", text: $wgPort).textFieldStyle(.roundedBorder).frame(width: 70).disabled(!installWG)
                            }
                        }
                        HStack {
                            Text("DNS for devices").frame(width: 170, alignment: .leading)
                            Picker("", selection: $dns) { ForEach(dnsChoices, id: \.0) { Text($0.1).tag($0.0) } }.menuInk()
                                .labelsHidden().frame(width: 200)
                        }
                        HStack {
                            Text("First device name").frame(width: 170, alignment: .leading)
                            TextField("client", text: $client).textFieldStyle(.roundedBorder).frame(width: 140)
                        }
                        Text(m.provider(name) != nil
                             ? String(localized: "WireGuard is the fastest. OpenVPN gets through most networks on TCP 443, as long as Reality doesn't need that port. VPN Sync opens the ports in the \(m.providerLabel(name)) firewall (the key or token needs the port permissions; Settings → Cloud).")
                             : String(localized: "WireGuard is the fastest. OpenVPN gets through most networks on TCP 443, as long as Reality doesn't need that port. Open the same ports in the server's firewall."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                }
                .glassPanel(16)
            }
            if hasOVPN && hasWG {
                Text(hasTools ? "Everything is installed. Running setup again updates the server tools and keeps all VPN settings and devices."
                              : "Both VPNs are installed. Setup adds the server tools and keeps all VPN settings and devices.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if probe["REALITY"] != nil && !hasReality {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Toggle("Also install VLESS + Reality", isOn: $installReality).onChange(of: installReality) { placeOpenVPN() }
                        if installReality {
                            Text("TCP").foregroundStyle(.secondary)
                            TextField("Port", text: $realityPort).textFieldStyle(.roundedBorder).frame(width: 80)
                        }
                    }
                    Text("Looks like a visit to an ordinary HTTPS site, which makes it hard to block. Uses Xray; every device gets a vless:// link and QR code for V2Box, Streisand, FoXray or Shadowrocket. It belongs on TCP 443: on another port a server is blocked much more easily.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .glassPanel(16)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { onDone() }.keyboardShortcut(.cancelAction)
                Button(willInstallVPN || willInstallReality ? "Install" : (ovpnPortChanged || wgPortChanged) ? "Set Up and Move" : (hasTools ? "Update Tools" : "Set Up")) { Task { await install() } }
                    .keyboardShortcut(.defaultAction).glassButton(prominent: true)
                    .disabled(problem != nil || probe["PKG"] == "unsupported")
            }
        }
    }

    /// Reality belongs on TCP 443, so OpenVPN leaves it that port and takes UDP 1194, unless its port was typed. (When
    /// an installed OpenVPN is on TCP 443, Reality goes to 8443 until that one is moved.)
    private func placeOpenVPN() {
        if hasOVPN {
            if realityPort == "443" || realityPort == "8443" { realityPort = curOVPNProto == "tcp" && curOVPNPort == "443" ? "8443" : "443" }
        } else if installReality, ovpnProto == "tcp", ovpnPort == "443" { ovpnProto = "udp"; ovpnPort = "1194" }
        else if !installReality, ovpnProto == "udp", ovpnPort == "1194" { ovpnProto = "tcp"; ovpnPort = "443" }
    }

    private func runProbe() async {
        phase = .probing; error = nil
        let (code, out) = await m.cli(["server", "probe", name], label: String(localized: "Checking \(name)…"))
        probe = parseKV(out)
        guard code == 0, probe["OS"] != nil else {
            error = probe["SUDO"] == "no" ? String(localized: "The SSH user can't run sudo without a password. Use root or a user with passwordless sudo.")
                                          : String(localized: "Couldn't reach \(name): \(lastLines(out, 2))")
            phase = .failed; return
        }
        if let o = probed("OPENVPN") { installOVPN = false; curOVPNProto = o.proto; curOVPNPort = o.port }
        if let w = probed("WIREGUARD") { installWG = false; curWGPort = w.port }
        // a new server gets Reality too, unless it's unticked: it's what still gets through where the other two are blocked
        if !hasOVPN, !hasWG, probe["REALITY"] == "none" { installReality = true }
        placeOpenVPN()
        phase = .ready
    }

    private func install() async {
        phase = .installing
        var args = ["server", "install", name]
        // (both only for a VPN that is installed now: the server keeps the DNS it has)
        if (!hasOVPN && installOVPN) || (!hasWG && installWG) { args += ["--dns", String(dns), "--client", client] }
        if !hasOVPN {
            if installOVPN { args += ["--openvpn-proto", ovpnProto, "--openvpn-port", ovpnPort] } else { args.append("--no-openvpn") }
        }
        if !hasWG {
            if installWG { args += ["--wireguard-port", wgPort] } else { args.append("--no-wireguard") }
        }
        if willInstallReality { args += ["--reality", "--reality-port", realityPort] }
        let (code, out) = await m.cli(args, label: String(localized: "Setting up \(name)…"))
        if code == 0 && out.contains("install finished") {
            installed = true
            // then move installed VPNs whose port was changed here
            var log = m.opLog
            portNotes = []
            var steps: [[String]] = []
            if ovpnPortChanged { steps.append(["ports", "set", name, "openvpn", curOVPNPort, curOVPNProto]) }
            if wgPortChanged { steps.append(["ports", "set", name, "wireguard", curWGPort]) }
            for a in steps {
                let (c, o) = await m.cli(a, label: String(localized: "Changing \(a[3] == "openvpn" ? "OpenVPN" : "WireGuard")'s port on \(name)…"))
                log += o
                if c != 0 {
                    m.opLog = log
                    error = String(localized: "Setup finished, but the port wasn't changed: \(lastLines(o, 1).replacingOccurrences(of: "vpn-sync: ", with: ""))")
                    phase = .failed
                    return
                }
                if let ch = parseKV(o)["CHANGED"]?.split(separator: " "), ch.count == 3 {
                    portNotes.append(String(localized: "\(ch[0] == "openvpn" ? "OpenVPN" : "WireGuard") now uses \(ch[1].uppercased()) \(String(ch[2]))."))
                }
            }
            m.opLog = log
            phase = .finished
            if m.server == name { m.reload(); if !m.busy { m.status = .upToDate } }      // an install ends with a sync
        } else {
            error = lastLines(out, 3)
            phase = .failed
        }
    }
}
