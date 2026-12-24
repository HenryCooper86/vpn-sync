// The Tools menu: what the commands could do and the app couldn't yet. A check of this Mac's setup and of every
// server (vpn-sync doctor), a sync or a check of all servers at once, the commands run from this Mac (vpn-sync
// history), and the menus in a terminal (vpn-sync tui).
import SwiftUI
import AppKit

enum ToolSheet: String, Identifiable {
    case doctor, history, reference
    var id: String { rawValue }
}

extension Model {
    /// Syncs or checks every server, one after the other. What each said is in the output pane.
    func syncAll(check: Bool) async {
        guard !servers.isEmpty else { return }
        let (code, _) = await cli(check ? ["--check"] : [], label: check ? String(localized: "Checking every server…") : String(localized: "Syncing every server…"))
        guard code != -2 else { return }
        await self.check()
        let done = check ? String(localized: "Every server is checked: what each said is under Command output.") : String(localized: "Every server is synced.")
        notices.append(code == 0 ? done : String(localized: "Not every server answered: what each said is under Command output."))
    }

    /// The lines in ~/.zshrc that make a tab complete vpn-sync's commands, servers and devices (vpn-sync completion install).
    func setUpCompletion() async {
        let (code, out) = await runCLI(["completion", "install"], quiet: true)
        let said = out.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("(") }.last ?? ""
        if code == 0 { notices = [said.contains("already") ? String(localized: "zsh completes vpn-sync already: the lines are in ~/.zshrc.")
                                                           : String(localized: "Added to ~/.zshrc: in a new Terminal window, a tab completes vpn-sync's commands, your servers and their devices.")] }
        else { setFailed(code, toolError("", out)) }
    }

    /// vpn-sync tui in Terminal: the same servers and commands, from menus there.
    func openTerminalMenus() {
        let f = configDir.appendingPathComponent("menus.command")
        let script = "#!/bin/bash\nexec '\(cliURL.path.replacingOccurrences(of: "'", with: "'\\''"))' tui\n"
        do {
            try script.write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.path)
            Outside.open(f)
        } catch {
            status = .failed(String(localized: "Couldn't open the menus in Terminal: \(error.localizedDescription)"))
        }
    }
}

/// The Tools menu in the menu bar.
struct ToolsMenu: View {
    @ObservedObject var m: Model
    @ObservedObject private var lock = AppLock.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // (greyed out while the app is locked: each of them opens a server's window or runs something on it)
        Group { items }.disabled(lock.locked)
    }

    @ViewBuilder private var items: some View {
        Button("Check Setup…") { show(.doctor) }.keyboardShortcut("d", modifiers: [.command, .shift])
        Button("Am I Protected?") { showMainWindow(openWindow); m.showProtection = true }
        Button("Privacy & Protection…") { showMainWindow(openWindow); m.privacyTab = .privacy; m.showPrivacy = true }.disabled(m.server.isEmpty)
        Button("Reach Home…") { showMainWindow(openWindow); m.showHome = true }.disabled(m.server.isEmpty)
        Button("Stronger Disguise…") { showMainWindow(openWindow); m.showDisguise = true }.disabled(m.server.isEmpty)
        Divider()
        Button("Check") { showMainWindow(openWindow); Task { await m.check() } }
            .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(m.busy || m.server.isEmpty)
        Button("All Servers Overview…") { showMainWindow(openWindow); m.showFleet = true }
            .keyboardShortcut("a", modifiers: [.command, .shift]).disabled(m.servers.isEmpty)
        Button("Create Cloud Server…") { showMainWindow(openWindow); m.showProvision = true }
        Button("Multi-Server Links…") { showMainWindow(openWindow); m.showMultiLinks = true }
            .disabled(m.servers.count < 2)
        Button("Sync All Servers") { showMainWindow(openWindow); Task { await m.syncAll(check: false) } }
            .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(m.busy || m.servers.isEmpty)
        Button("Check All Servers") { showMainWindow(openWindow); Task { await m.syncAll(check: true) } }.disabled(m.busy || m.servers.isEmpty)
        Divider()
        Button("Command History…") { show(.history) }.keyboardShortcut("y", modifiers: .command)
        Button("Move or Restore Server…") { showMainWindow(openWindow); m.showRestore = true }
            .disabled(!m.cliInstalled)
        Button("Open Menus in Terminal") { m.openTerminalMenus() }.disabled(!m.cliInstalled)
        Button("Command Reference…") { show(.reference) }
        Button("Set Up Tab Completion for zsh") { showMainWindow(openWindow); Task { await m.setUpCompletion() } }.disabled(!m.cliInstalled)
    }

    private func show(_ sheet: ToolSheet) { showMainWindow(openWindow); m.toolSheet = sheet }
}

/// Check Setup: vpn-sync doctor, with a mark on each line.
struct DoctorSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var report: DoctorReport?
    @State private var error: String?
    @State private var working = false
    @State private var copied = false
    @State private var raw = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Check Setup").font(.system(.title3, design: .rounded).weight(.semibold))
                Text("This Mac's setup and each server: its key, whether it answers, its tools, services, disk, clock and memory. Nothing is changed.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if working {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking this Mac and \(m.servers.count) servers…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 320)
            } else if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(report.lines.enumerated()), id: \.offset) { i, l in
                            if l.kind == .heading {
                                Text(verbatim: l.text == "This Mac" ? String(localized: "This Mac") : l.text)
                                    .font(.system(.body, design: .rounded).weight(.semibold)).padding(.top, i == 0 ? 0 : 8)
                                    .accessibilityAddTraits(.isHeader)
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: 7) {
                                    mark(l.kind)
                                    Text(verbatim: l.text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(height: 320).glassPanel(14).scrollFade()
                HStack(spacing: 6) {
                    if report.toFix == 0 { LucideIcon("circle-check", size: 14).foregroundStyle(.green); Text("Nothing to fix.") }
                    else {
                        LucideIcon("triangle-alert", size: 14).foregroundStyle(.orange)
                        Text("\(report.toFix) to fix. Each of those lines ends with the command that does it, for a terminal.")
                    }
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                // a key or token the report misses (vpn-sync aws set, vpn-sync cloud token set): the app saves them too
                if report.lines.contains(where: { $0.text.contains("aws set") || $0.text.contains("cloud token set") }) {
                    HStack(spacing: 6) {
                        Text("The Lightsail key and the other clouds' tokens and keys are saved in Settings → Cloud.")
                        SettingsLink { Text("Open Settings…") }.buttonStyle(.link)
                    }
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(error ?? "").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
            }
            HStack {
                Button { Task { await run() } } label: { Label("Check Again", lucide: "refresh-cw", size: 12) }.disabled(working)
                Button { copy() } label: { Label(copied ? String(localized: "Copied") : String(localized: "Copy"), lucide: "copy", size: 12) }.disabled(working || report == nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 600)
        .glassSheet()
        .task { await run() }
    }

    @ViewBuilder private func mark(_ k: DoctorLine.Kind) -> some View {
        switch k {
        case .ok: LucideIcon("circle-check", size: 13, label: String(localized: "fine")).foregroundStyle(.green)
        case .fix: LucideIcon("triangle-alert", size: 13, label: String(localized: "to fix")).foregroundStyle(.orange)
        default: LucideIcon("circle-help", size: 13, label: String(localized: "advice")).foregroundStyle(.secondary)
        }
    }

    private func run() async {
        working = true; error = nil; copied = false
        let (_, out) = await m.runCLI(["doctor"], quiet: true)
        working = false
        raw = out
        report = DoctorReport.parse(out)
        if report == nil { error = out.contains("no server named 'doctor'") ? Model.oldCLI : (lastLines(out, 2).isEmpty ? Model.oldCLI : lastLines(out, 2)) }
    }

    private func copy() {
        Outside.copy(raw)
        copied = true
    }
}

/// Command History: what was run from this Mac, by the app, the menus in a terminal or by hand there.
struct HistorySheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [HistoryLine] = []
    @State private var error: String?
    @State private var all = false
    @State private var loaded = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Command History").font(.system(.title3, design: .rounded).weight(.semibold))
                Text("The last commands run from this Mac, by this app or in a terminal. Each is a vpn-sync command you could type.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let error { Text(error).font(.callout).foregroundStyle(.red) }
                    else if lines.isEmpty && loaded { Text("Nothing yet.").font(.callout).foregroundStyle(.secondary) }
                    ForEach(Array(lines.enumerated().reversed()), id: \.offset) { _, l in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(verbatim: l.when).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            Text(verbatim: l.command).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: 340).glassPanel(14).scrollFade()
            Toggle("Also what the app checks by itself", isOn: $all).toggleStyle(.checkbox)
            HStack {
                Button { copy() } label: { Label(copied ? String(localized: "Copied") : String(localized: "Copy"), lucide: "copy", size: 12) }.disabled(lines.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 600)
        .glassSheet()
        .task(id: all) { await load() }
    }

    private func load() async {
        let (code, out) = await m.runCLI(["history", "200"] + (all ? ["--all"] : []), quiet: true)
        loaded = true; copied = false
        if code == 0 { lines = HistoryLine.parse(out); error = nil }
        else { lines = []; error = code == -3 ? Model.oldCLI : lastLines(out, 2) }
    }

    private func copy() {
        Outside.copy(lines.map { "\($0.when)  \($0.command)" }.joined(separator: "\n"))
        copied = true
    }
}

/// Command Reference: what vpn-sync help says, with a field that finds a word in it.
struct ReferenceSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var find = ""

    /// The lines that have the word, each with the lines that continue it.
    private var shown: String {
        let word = find.trimmingCharacters(in: .whitespaces).lowercased()
        guard !word.isEmpty else { return text }
        var out: [String] = [], keep = false
        for l in text.components(separatedBy: "\n") {
            let continues = l.hasPrefix("        ")            // an explanation that goes on
            if !continues { keep = l.lowercased().contains(word) }
            else if !keep, l.lowercased().contains(word) { keep = true }
            if keep { out.append(l) }
        }
        return out.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Command Reference").font(.system(.title3, design: .rounded).weight(.semibold))
                Text("Everything the app does, it does with these commands. They work in a terminal too, and Tools → Open Menus in Terminal has them as menus.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Find", text: $find, prompt: Text("Find a command or a word")).textFieldStyle(.roundedBorder)
            ScrollView {
                Text(verbatim: shown.isEmpty && !text.isEmpty ? String(localized: "Nothing has that word.") : shown)
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: 420).glassPanel(14).scrollFade()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(22)
        .frame(width: 760)
        .glassSheet()
        .task { text = await m.runCLI(["help"], quiet: true).1.trimmingCharacters(in: .newlines) }
    }
}
