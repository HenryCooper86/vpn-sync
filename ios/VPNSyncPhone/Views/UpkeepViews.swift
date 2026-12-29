// A server's upkeep card, its second SSH port, and what worked on each network.
import SwiftUI

/// Restart needed, security updates with a button that installs them now, newer Xray and sing-box.
struct UpkeepCard: View {
    @EnvironmentObject var store: Store
    let server: String
    @ObservedObject var live: ServerLive
    @ObservedObject var extras: ServerExtras
    @Binding var busy: String?
    var onRestart: () -> Void
    @State private var updating: ServerUpkeep.Program?
    @State private var updatingAll = false
    @State private var securing = false

    var body: some View {
        // the newer of the live stream's numbers and the card's own reading (right after Install, the reading's);
        // the reading also has the programs, uptime and memory
        if let u = ServerUpkeep.newest(live: live.upkeep, at: live.upkeepTime, reading: extras.upkeep, at: extras.upkeepTime) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(u.summary ?? String(localized: "Nothing to update"), systemImage: u.wantsAttention ? "wrench.and.screwdriver.fill" : "wrench.and.screwdriver")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(u.urgent > 0 ? Color.red : u.wantsAttention ? .orange : .primary)
                    Spacer()
                    if extras.checking { ProgressView().controlSize(.small) }
                    else {
                        Button { Task { await extras.loadUpkeep(server, store, check: true) } } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).accessibilityLabel("Look for newer versions")
                    }
                }
                ForEach(u.programs.filter { $0.installed != nil }) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.name).font(.subheadline)
                            Text(versions(p)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            if p.urgent { Text("Fixes a security hole: update it now.").font(.caption).foregroundStyle(.red) }
                        }
                        Spacer()
                        if p.newer { Button("Update…") { updating = p }.buttonStyle(.bordered).controlSize(.small).disabled(busy != nil) }
                    }
                    .confirmationDialog("Update \(p.name)?", isPresented: Binding(get: { updating == p }, set: { if !$0 { updating = nil } }), titleVisibility: .visible) {
                        Button("Update") { update(p) }
                    } message: {
                        Text(p.id == "pocketid" ? String(localized: "Its data is copied first. Signing in is off for a moment; if the new version doesn't start, the old one and that copy are put back.")
                                                : String(localized: "It's tried with every configuration first, and put back if anything fails. Devices on it reconnect on their own."))
                    }
                }
                if u.programs.filter({ $0.installed != nil && $0.newer }).count > 1 {
                    HStack {
                        Text("Or all of them, one after the other.").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Update All…") { updatingAll = true }.buttonStyle(.bordered).controlSize(.small).disabled(busy != nil)
                    }
                    .confirmationDialog("Update everything on \(server)?", isPresented: $updatingAll, titleVisibility: .visible) {
                        Button("Update All") { updateAll() }
                    } message: { Text(updateAllMessage(u)) }
                }
                if let t = u.toolsText {
                    Text(u.toolsState == .older ? sentences(t, String(localized: "Update them from the Mac.")) : t).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if u.reboot {
                    HStack {
                        Text("An update needs a restart to take effect.").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Reboot…", action: onRestart).buttonStyle(.bordered).controlSize(.small).disabled(busy != nil)
                    }
                }
                if let n = u.security, n > 0 {
                    HStack {
                        Text(n == 1 ? String(localized: "1 security update waits.") : String(localized: "\(n) security updates wait.")).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Install…") { securing = true }.buttonStyle(.bordered).controlSize(.small).disabled(busy != nil)
                    }
                    .confirmationDialog("Install the security updates?", isPresented: $securing, titleVisibility: .visible) {
                        Button("Install") { installSecurity() }
                    } message: { Text("\(server) fetches and installs them now. Nothing else is upgraded and the server isn't restarted. Devices may drop for a few seconds. It can take a few minutes.") }
                    if !live.addons.contains(where: { $0.id == "auto-updates" }) {
                        Text("The Security updates add-on installs them every day; add it from the Mac.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let t = u.memoryText, !live.addons.contains(where: { $0.id == "swap" }) {
                    Text(sentences(t, String(localized: "The Swap file add-on adds 1 GB; add it from the Mac."))).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let n = extras.upkeepNote { Text(n).font(.caption).foregroundStyle(.red) }
                if let up = u.uptime { Text("Up for \(reportSpan(up))").font(.caption2).foregroundStyle(.tertiary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(18, padding: 14)
        }
    }

    private func updateAllMessage(_ u: ServerUpkeep) -> String {
        let said = String(localized: "Each new version is tested with the server's settings first. Then devices on it drop for a few seconds and reconnect on their own; one that doesn't start is put back.")
        guard u.programs.contains(where: { $0.id == "pocketid" && $0.newer }) else { return said }
        return sentences(said, String(localized: "Signing in with Pocket ID is off for a moment."))
    }

    private func versions(_ p: ServerUpkeep.Program) -> String {
        if p.newer, let a = p.installed, let b = p.latest { return String(localized: "\(a), newest is \(b)") }
        return p.installed ?? p.latest ?? ""
    }

    private func installSecurity() {
        busy = String(localized: "Installing security updates…")
        store.change {
            defer { busy = nil }
            store.show(await extras.installSecurity(server, store))
        }
    }

    private func update(_ p: ServerUpkeep.Program) {
        busy = String(localized: "Updating \(p.name)…")
        store.change {
            defer { busy = nil }
            store.show(await extras.update(p.id, server, store))
        }
    }

    private func updateAll() {
        busy = String(localized: "Updating everything…")
        store.change {
            defer { busy = nil }
            store.show(await extras.updateAll(server, store))
        }
    }
}

/// In the Ports card: SSH on a second port, for networks that block the normal one.
struct SecondPortRow: View {
    @EnvironmentObject var store: Store
    let server: String
    @ObservedObject var extras: ServerExtras
    @Binding var busy: String?
    @State private var turningOn = false
    @State private var turningOff = false
    @State private var port = String(SSHPort.usual)

    var body: some View {
        if let state = extras.sshPort {
            Divider().padding(.vertical, 2)
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Second SSH port").font(.subheadline.weight(.medium))
                    Text(text(state)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if state == nil { Button("Turn On…") { turningOn = true }.font(.subheadline.weight(.semibold)).disabled(busy != nil) }
                else { Button("Turn Off…") { turningOff = true }.font(.subheadline.weight(.semibold)).disabled(busy != nil) }
            }
            .alert("SSH on a second port", isPresented: $turningOn) {
                TextField("Port", text: $port).keyboardType(.numberPad)
                Button("Turn On") { if let p = valid { set(p) } else { store.show(String(localized: "Use a port from 1024 to 65535.")) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("A second SSH server on \(server), for keys only. This iPhone uses it on networks where the normal port doesn't get through. The normal one isn't touched.") }
            .confirmationDialog("Turn off the second SSH port?", isPresented: $turningOff, titleVisibility: .visible) {
                Button("Turn Off", role: .destructive) { set(nil) }
            } message: {
                Text(inUse ? String(localized: "This iPhone is connected over it now. If this network blocks the normal port, \(server) can't be reached from here any more.")
                           : String(localized: "SSH answers on its normal port only."))
            }
        }
    }

    private var inUse: Bool { extras.sshPort.flatMap { $0 } != nil && store.portInUse(server) == extras.sshPort.flatMap { $0 } }
    private var valid: Int? { Int(port).flatMap { (1024...65535).contains($0) ? $0 : nil } }

    private func text(_ p: Int?) -> String {
        guard let p else { return String(localized: "For networks that block SSH's normal port.") }
        return inUse ? String(localized: "TCP \(String(p)). This iPhone is connected over it now.") : String(localized: "TCP \(String(p)). Used when the normal port doesn't get through.")
    }

    private func set(_ p: Int?) {
        busy = p == nil ? String(localized: "Turning off the second SSH port…") : String(localized: "Turning on the second SSH port…")
        store.change {
            defer { busy = nil }
            store.show(await extras.setSSHPort(p, server, store))
        }
    }
}

/// This network cuts a VPN: what to use instead.
struct NetworkAdviceCard: View {
    @ObservedObject var extras: ServerExtras
    var onOpen: () -> Void
    var body: some View {
        if let a = extras.advice {
            VStack(alignment: .leading, spacing: 6) {
                Label("On this network", systemImage: "wifi.exclamationmark").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                Text(a).font(.footnote).fixedSize(horizontal: false, vertical: true)
                Button("Networks", systemImage: "list.bullet", action: onOpen).font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(18, padding: 14)
        }
    }
}

/// What worked on each network in the last 7 days.
struct NetworksSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var extras: ServerExtras

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if let h = extras.networks {
                        if h.rows.isEmpty { Text("No connections in the last 7 days.").foregroundStyle(.secondary) }
                        ForEach(h.networks, id: \.name) { n in
                            Section {
                                ForEach(n.rows) { row($0) }
                                if let a = h.advice(n.name) { Text(a).font(.footnote).foregroundStyle(.secondary) }
                            } header: {
                                HStack {
                                    Text(verbatim: n.name).monospacedDigit()
                                    if n.name == extras.here { Text("This network").foregroundStyle(Color.accentColor) }
                                }
                            }
                            .textCase(nil)
                        }
                    } else if let e = extras.networksNote {
                        Text(e).foregroundStyle(.secondary)
                    } else {
                        HStack { ProgressView(); Text("Reading…").foregroundStyle(.secondary) }
                    }
                    if extras.networks != nil {
                        Section {} footer: { Text("The networks devices connected from in the last 7 days, with all devices counted together. Cut: it went silent within 5 minutes of connecting. Of the add-on VPNs, only AmneziaWG is recorded.") }
                    }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Networks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await extras.loadNetworks(server, store) }
        }
        .task { await extras.loadNetworks(server, store) }
    }

    private func row(_ r: NetworkHistory.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: r.verdict == .works ? "checkmark.circle.fill" : r.verdict == .cuts ? "xmark.octagon.fill" : "questionmark.circle")
                .foregroundStyle(r.verdict == .works ? Palette.online : r.verdict == .cuts ? Color.red : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Text(portLabel(r.vpn)).bold()) \(r.text)").font(.subheadline)
                Text(verbatim: [String(localized: "\(reportSpan(r.online)) online"), relative(r.last)].joined(separator: clauseSep))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
