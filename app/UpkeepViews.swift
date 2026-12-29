// A server's upkeep: whether it wants a restart, pending security updates with a button that installs them
// now, and the versions of Xray and sing-box with a button that updates them (vpn-sync update). Plus its second SSH port (vpn-sync ssh-port).
import SwiftUI

struct UpkeepRead: Equatable {
    var upkeep: ServerUpkeep?
    var error: String?
    var old = false               // the server's tools don't have this yet
    var time = Date()
}

extension Model {
    /// What's known of a server's upkeep: the live stream's numbers, or the last reading when that's newer.
    func upkeep(_ s: String) -> ServerUpkeep? {
        let read = upkeepReads[s], w = watchers[s]
        return ServerUpkeep.newest(live: w?.upkeep, at: w?.upkeepTime ?? .distantPast, reading: read?.upkeep, at: read?.time ?? .distantPast)
    }

    /// check: the server asks GitHub for newer versions first.
    func readUpkeep(_ s: String, check: Bool = false) async {
        // (asked for by hand: --now, as the server otherwise asks for newer versions every 6 hours)
        let (code, out) = await runCLI(["update", s] + (check ? ["check", "--now"] : ["status"]), quiet: true)
        guard servers.contains(s), code != -4, !Task.isCancelled else { return }     // (leaving the tab cuts the command: its empty answer isn't a reading)
        if let u = ServerUpkeep.parse(out) {
            // "check" may answer with the versions alone
            var u = u
            if check, !out.contains("REBOOT\t"), let old = upkeep(s) { u.reboot = old.reboot; u.security = old.security; u.uptime = old.uptime; u.tools = old.tools; u.memory = old.memory; u.swap = old.swap }
            upkeepReads[s] = UpkeepRead(upkeep: u, error: code == 0 ? nil : toolError(s, out))
        } else {
            upkeepReads[s] = UpkeepRead(upkeep: upkeepReads[s]?.upkeep, error: code == 0 ? nil : toolError(s, out), old: out.contains("server install"))
        }
    }

    /// This version's server tools; the VPNs stay as they are.
    func updateTools(_ s: String) async -> (text: String, ok: Bool) {
        let (code, out) = await cli(["update", s, "tools"], label: String(localized: "Updating the server tools on \(s)…"))
        if code == -2 { return (out, false) }
        restartWatcher(s)
        await readUpkeep(s)
        return code == 0 ? (String(localized: "The server tools on \(s) are now \(ServerTools.version)."), true) : (toolError(s, out), false)
    }

    /// Updates Xray or sing-box. What it did, and whether it worked.
    func applyUpdate(_ s: String, _ p: ServerUpkeep.Program) async -> (text: String, ok: Bool) {
        let (code, out) = await cli(["update", s, "apply", p.id], label: String(localized: "Updating \(p.name) on \(s)…"))
        if code == -2 { return (out, false) }
        let done = ServerUpkeep.updatedPrograms(out).last { $0.id == p.id }
        await readUpkeep(s)
        guard code == 0 else { return (String(localized: "\(p.name) wasn't updated; the old version is back: \(toolError(s, out))"), false) }
        guard let done else { return (String(localized: "\(p.name) is already the newest version."), true) }
        return (String(localized: "\(p.name) is now \(done.new) (it was \(done.old))."), true)
    }
}

extension Model {
    /// Installs the server's security updates now. What it did, and whether it worked.
    func installSecurity(_ s: String) async -> (text: String, ok: Bool) {
        let (code, out) = await cli(["update", s, "security"], label: String(localized: "Installing security updates on \(s)…"))
        if code == -2 { return (out, false) }
        let done = SecurityInstall.parse(out)
        await readUpkeep(s)
        guard code == 0 else {
            let said = toolError(s, out)
            guard let done, let n = done.installed, n > 0 else { return (String(localized: "The security updates weren't installed: \(said)"), false) }
            return (String(localized: "Not every security update was installed: \(said)"), false)
        }
        return (done?.text ?? String(localized: "The security updates are installed."), true)
    }

    /// Updates everything that has a newer version, one after the other.
    func applyAllUpdates(_ s: String) async -> (text: String, ok: Bool) {
        let (code, out) = await cli(["update", s, "apply", "all"], label: String(localized: "Updating everything on \(s)…"))
        if code == -2 { return (out, false) }
        let done = ServerUpkeep.updatedPrograms(out).count
        await readUpkeep(s)
        guard code == 0 else { return (String(localized: "Not everything was updated; what wasn't has its old version back: \(toolError(s, out))"), false) }
        return (done == 0 ? String(localized: "Everything is already the newest version.") : String(localized: "Everything is now the newest version."), true)
    }
}

/// Next to a server's name when something wants doing.
struct UpkeepBadge: View {
    @EnvironmentObject var m: Model
    let server: String
    var size: CGFloat = 15
    var open: (() -> Void)?
    var body: some View {
        if let u = m.upkeep(server), u.wantsAttention, let text = u.summary {
            if let open {
                Button(action: open) { icon(u.urgent > 0) }.buttonStyle(.borderless).help(text).accessibilityLabel(text)
            } else {
                icon(u.urgent > 0).help(text).accessibilityElement().accessibilityLabel(text)
            }
        }
    }
    private func icon(_ urgent: Bool) -> some View { LucideIcon(urgent ? "shield-alert" : "wrench", size: size).foregroundStyle(urgent ? .red : .orange) }
}

/// On the Traffic tab, under the server's health.
struct UpkeepCard: View {
    @EnvironmentObject var m: Model
    let server: String
    private enum What { case tools, security, all, program(ServerUpkeep.Program) }
    /// (with its server: another can be chosen in the menu bar before the question is answered)
    private struct ConfirmUpdate { let what: What, server: String }
    @State private var checking = false
    @State private var confirm: ConfirmUpdate?
    @State private var securing = false
    @State private var updating: String?
    @State private var updatingTools = false
    @State private var result: (text: String, ok: Bool)?
    @State private var actingOn: String?          // the server the update and its result are about

    private var read: UpkeepRead? { m.upkeepReads[server] }
    private var hasAutoUpdates: Bool { m.watchers[server]?.addons.contains { $0.id == "auto-updates" } ?? false }
    /// (the add-on's list is newer than the last reading here: the advice goes as soon as the swap file is there)
    private var hasSwapFile: Bool { m.watchers[server]?.addons.contains { $0.id == "swap" } ?? false }

    var body: some View {
        let u = m.upkeep(server)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Upkeep").font(.system(.callout, design: .rounded).weight(.semibold))
                if let up = u?.uptime { Text("running for \(reportSpan(up))").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                if u != nil {
                    Button("Check for Updates") { Task { await check(asking: true) } }
                        .controlSize(.small).disabled(checking || updating != nil)
                }
            }
            NewVersionNote()
            if let u {
                if let t = u.toolsText {
                    row("wrench", .orange, t) {
                        if u.toolsState == .older {
                            Button("Update…") { confirm = .init(what: .tools, server: server) }.controlSize(.small).disabled(m.busy || updating != nil)
                        }
                    }
                }
                if u.reboot {
                    row("power", .orange, String(localized: "An update needs a restart to take effect.")) {
                        Button("Reboot…") { m.confirmService = ServiceAction(server: server, vpn: "reboot", action: "reboot") }
                            .controlSize(.small).disabled(m.busy)
                    }
                }
                if let n = u.security, n > 0 {
                    row("shield-alert", .orange, securityText(n)) {
                        if !hasAutoUpdates {
                            Button("Add VPN or Service…") { m.addonsTarget = PortsTarget(server: server) }.controlSize(.small)
                        }
                        Button("Install Now…") { confirm = .init(what: .security, server: server) }.controlSize(.small).disabled(m.busy || updating != nil)
                            .help("Install the security updates on \(server) now")
                    }
                }
                if let t = u.memoryText, !hasSwapFile {
                    row("triangle-alert", .orange, sentences(t, String(localized: "The Swap file add-on adds 1 GB."))) {
                        Button("Add VPN or Service…") { m.addonsTarget = PortsTarget(server: server) }.controlSize(.small)
                    }
                }
                ForEach(u.programs.filter { $0.installed != nil }) { p in program(p) }
                if u.programs.filter({ $0.installed != nil && $0.newer }).count > 1 {
                    row("wrench", .orange, String(localized: "Or all of them, one after the other.")) {
                        Button("Update All…") { confirm = .init(what: .all, server: server) }.controlSize(.small).disabled(m.busy || updating != nil)
                    }
                }
                if u.programs.isEmpty, u.updates > 0 {
                    row(u.urgent > 0 ? "shield-alert" : "wrench", u.urgent > 0 ? .red : .orange,
                        u.urgent > 0 ? String(localized: "A newer version fixes a security hole: update it now.") : u.updates == 1 ? String(localized: "1 newer version") : String(localized: "\(u.updates) newer versions")) { EmptyView() }
                }
                if !u.wantsAttention, !u.shortOfMemory || hasSwapFile { row("circle-check", .green, String(localized: "Nothing to do.")) { EmptyView() } }
            } else if let e = read?.error {
                HStack(alignment: .firstTextBaseline) {
                    Text(e).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if read?.old == true { Button("Set Up…") { m.installServer = server }.controlSize(.small) }
                }
            } else {
                Text("Checking \(server)…").font(.callout).foregroundStyle(.secondary)
            }
            if u != nil, let e = read?.error { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let updating, actingOn == server {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(updatingTools ? "Updating the server tools… about a minute" : securing ? "Installing the security updates… this can take a few minutes." : "Updating \(updating)… it's tested first, and put back if it doesn't work.").font(.caption).foregroundStyle(.secondary) }
            }
            if let result, actingOn == server { Text(result.text).font(.callout).foregroundStyle(result.ok ? Color.green : .red).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
        .task(id: server) {
            result = nil
            if read == nil || Date().timeIntervalSince(read!.time) > 600 { await check(asking: false) }
        }
        .alert(confirm.map {
            switch $0.what {
            case .tools: return String(localized: "Update the server tools on \($0.server)?")
            case .security: return String(localized: "Install the security updates on \($0.server)?")
            case .all: return String(localized: "Update everything on \($0.server)?")
            case .program(let p): return String(localized: "Update \(p.name) on \($0.server)?")
            }
        } ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { action in
            switch action.what {
            case .tools:
                Button("Update") { Task { await updateTools(on: action.server) } }
                Button("Cancel", role: .cancel) {}
            case .security:
                Button("Install") { Task { await installSecurity(on: action.server) } }
                Button("Cancel", role: .cancel) {}
            case .all:
                Button("Update All") { Task { await updateAll(on: action.server) } }
                Button("Cancel", role: .cancel) {}
            case .program(let p):
                Button("Update") { Task { await update(p, on: action.server) } }
                Button("Cancel", role: .cancel) {}
            }
        } message: { action in
            switch action.what {
            case .tools:
                Text("VPN Sync's own programs on the server are replaced; the VPNs, devices and settings stay. On Lightsail, Hetzner, DigitalOcean and Vultr a snapshot is taken first. If Reality is there, devices on it may drop for a few seconds.")
            case .security:
                Text("The server fetches its package lists and installs the security updates that wait. Nothing else is upgraded and the server isn't rebooted. A service that gets an update may restart, so devices can drop for a few seconds. It can take a few minutes.")
            case .all:
                let said = String(localized: "Each new version is tested with the server's settings first. Then devices on it drop for a few seconds and reconnect on their own; one that doesn't start is put back.")
                Text(u?.programs.contains { $0.id == "pocketid" && $0.newer } == true ? sentences(said, String(localized: "Signing in with Pocket ID is off for a moment.")) : said)
            case .program(let p) where p.id == "pocketid":
                Text("From \(p.installed ?? "?") to \(p.latest ?? "?"). Pocket ID's data is copied first. Signing in is off for a moment; if the new version doesn't start, the old one and that copy are put back.")
            case .program(let p):
                Text("From \(p.installed ?? "?") to \(p.latest ?? "?"). The new version is tested with the server's settings first. Then devices on it drop for a few seconds and reconnect on their own; if it doesn't start, the old version is put back.")
            }
        }
    }

    private func securityText(_ n: Int) -> String {
        let what = n == 1 ? String(localized: "1 security update") : String(localized: "\(n) security updates")
        return what + clauseSep + (hasAutoUpdates ? String(localized: "which the Security updates add-on installs every day.")
                                                  : String(localized: "which the Security updates add-on would install."))
    }

    private func row<B: View>(_ icon: String, _ color: Color, _ text: String, @ViewBuilder _ button: () -> B) -> some View {
        HStack(spacing: 8) {
            LucideIcon(icon, size: 14).foregroundStyle(color)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            button()
        }
    }

    private func program(_ p: ServerUpkeep.Program) -> some View {
        row(p.urgent ? "shield-alert" : p.newer ? "wrench" : "circle-check", p.urgent ? .red : p.newer ? .orange : .green,
            p.urgent ? sentences(String(localized: "\(p.name) \(p.installed ?? "?"), newest \(p.latest ?? "?")."), String(localized: "Fixes a security hole: update it now."))
                : p.newer ? String(localized: "\(p.name) \(p.installed ?? "?"), newest \(p.latest ?? "?")")
                : p.latest == nil ? String(localized: "\(p.name) \(p.installed ?? "?"), not checked for a newer one") : String(localized: "\(p.name) \(p.installed ?? "?"), the newest")) {
            if p.newer {
                Button("Update…") { confirm = .init(what: .program(p), server: server) }.controlSize(.small).disabled(m.busy || updating != nil)
            }
        }
    }

    private func check(asking: Bool) async {
        checking = true
        await m.readUpkeep(server, check: asking)
        checking = false
    }

    private func updateTools(on server: String) async {
        updating = ""; updatingTools = true; result = nil; actingOn = server
        result = await m.updateTools(server)
        updating = nil; updatingTools = false
    }

    private func installSecurity(on server: String) async {
        updating = ""; securing = true; result = nil; actingOn = server
        result = await m.installSecurity(server)
        updating = nil; securing = false
    }

    private func updateAll(on server: String) async {
        updating = String(localized: "everything"); result = nil; actingOn = server
        result = await m.applyAllUpdates(server)
        updating = nil
    }

    private func update(_ p: ServerUpkeep.Program, on server: String) async {
        updating = p.name; result = nil; actingOn = server
        result = await m.applyUpdate(server, p)
        updating = nil
    }
}

/// The second SSH port in Edit Server: on or off, and where.
struct SSHPortRow: View {
    @EnvironmentObject var m: Model
    let server: String
    @State private var state: Int??          // nil: not read yet; .some(nil): off
    @State private var port = String(SSHPort.usual)
    @State private var working = true
    @State private var error: String?
    @State private var note: String?

    private var typed: Int? { Int(port).flatMap { (1024...65535).contains($0) ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                switch state {
                case .some(.some(let p)):
                    Text("on, TCP \(String(p))").foregroundStyle(.green)
                    if configValue("ALT_PORT", server: server) != String(p) {      // turned on from another Mac
                        Button("Use It on This Mac") { Task { await use(p) } }.disabled(working)
                    }
                    Button("Turn Off") { Task { await change(["off"], String(localized: "Turning off SSH's second port…")) } }.disabled(working)
                case .some(.none):
                    Text("off", comment: "the second SSH port is off").foregroundStyle(.secondary)
                    Text("TCP").foregroundStyle(.secondary)
                    TextField("8447", text: $port).textFieldStyle(.roundedBorder).frame(width: 64).accessibilityLabel("Second SSH port")
                    Button("Turn On") { Task { await change(["on", port], String(localized: "Turning on SSH's second port…")) } }
                        .disabled(working || typed == nil)
                case .none:
                    if !working, error == nil { Text("Not known yet").foregroundStyle(.secondary) }
                }
                if working { ProgressView().controlSize(.small) }
            }
            if case .some(.none) = state {
                if typed == nil { Text("The port must be 1024–65535.").font(.caption).foregroundStyle(.red) }
                else if m.provider(server) == nil { Text("Allow it in the server's firewall first.").font(.caption).foregroundStyle(.secondary) }
            }
            if let note { Text(note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .task { await load() }
    }

    private func load() async {
        working = true
        let (code, out) = await m.runCLI(["ssh-port", server, "status"], quiet: true)
        working = false
        if code == 0, let s = SSHPort.parse(out) { state = .some(s); if let p = s { port = String(p) } }
        else if code != 0 { error = m.toolError(server, out) }
    }

    private func change(_ args: [String], _ label: String) async {
        working = true; error = nil; note = nil
        let (code, out) = await m.cli(["ssh-port", server] + args, label: label)
        if out.contains("doesn't answer from this network") {
            note = String(localized: "It's on, but doesn't answer from this network. Allow the port in the server's firewall.")
        }
        if code == 0 { await load() } else { working = false; error = m.toolError(server, out) }
    }

    private func use(_ p: Int) async {
        working = true; error = nil
        let (code, out) = await m.cli(["server", "edit", server, "--alt-port", String(p)], label: String(localized: "Saving \(server)…"))
        working = false
        if code != 0 { error = m.toolError(server, out) }
    }
}
