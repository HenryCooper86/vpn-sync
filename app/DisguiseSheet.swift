// Stronger Disguise, in the Tools menu: which of AmneziaWG's two disguises each device uses (vpn-sync disguise). They run
// side by side on the server; a device that changes to the stronger one needs a new profile, and works with its old one until then.
import SwiftUI

struct DisguiseSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var t
    let server: String

    @State private var disguise: ServerDisguise?
    @State private var error: String?               // the server couldn't be read
    @State private var needsTools = false
    @State private var missing = false              // no AmneziaWG on it
    @State private var busy: String?                // the device that's changing (empty: all of them, with a renewal)
    @State private var failed: String?
    @State private var back: String?                // asks before one that's connected goes back
    @State private var renewing = false             // asks before all of them need a new profile
    @State private var sending: Sending?

    private struct Sending: Identifiable { let id: String }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Stronger Disguise").font(.system(size: 20, weight: .bold, design: .rounded))
                Text("AmneziaWG on \(server)").font(.callout).foregroundStyle(.secondary)
            }
            if let disguise { devices(disguise) } else { asking }
        }
        .padding(24)
        .frame(width: 600)
        .glassSheet()
        .task {
            await load()
            // (who has connected, as it happens)
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(15)); if disguise != nil, busy == nil, !Task.isCancelled { await load(again: true) } }
        }
        .sheet(item: $sending) { SetupLinkSheet(server: server, device: $0.id).environmentObject(m) }
        .confirmationDialog("Back to the standard one?", isPresented: Binding(get: { back != nil }, set: { if !$0 { back = nil } })) {
            Button("Use the Standard One") { if let d = back { change(d, false) } }
        } message: { Text("The profile \(back.map { m.fullTitle($0, server: server) } ?? "") uses now stops working. It needs the standard one again, from its setup link.") }
        .background(Color.clear.confirmationDialog("Renew the disguise on \(server)?", isPresented: $renewing) {
            Button("Renew the Disguise") { renew() }
        } message: { Text("The devices on it need their new profile. Until they have it, their standard one keeps working.") })
    }

    private var asking: some View {
        VStack(spacing: 12) {
            if let error {
                Text(error).font(.callout).foregroundStyle(needsTools || missing ? Color.secondary : .red).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Done") { dismiss() }
                    if needsTools { Button("Set Up…") { dismiss(); m.installServer = server }.glassButton(prominent: true) }
                    else if missing { Button("Add VPN or Service…") { dismiss(); m.addonsTarget = PortsTarget(server: server) }.glassButton(prominent: true) }
                    else { Button("Try Again") { Task { await load() } }.glassButton(prominent: true) }
                }
            } else { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking \(server)…").foregroundStyle(.secondary) } }
        }
        .padding(24).frame(maxWidth: .infinity, minHeight: 260).glassPanel(16)
    }

    /// The server still has the version that networks have learned to block.
    private var newer: some View {
        HStack(spacing: 12) {
            LucideIcon("triangle-alert", size: 17).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("A newer disguise is out").font(.system(size: 13.5, weight: .semibold))
                Text("Networks have learned to block the version these devices use. The new one, 3.1, hides more of every packet.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if busy == "" { ProgressView().controlSize(.small) }
            Button("Renew the Disguise") { renewing = true }.glassButton(prominent: true).disabled(busy != nil)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder private func devices(_ s: ServerDisguise) -> some View {
        if s.outdated { newer }
        HStack(spacing: 15) {
            LucideIcon("eye-off", size: 25).foregroundStyle(Color.brandInk).frame(width: 50, height: 50).background(t.track, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("\(s.stronger) of \(s.devices.count) devices use the stronger one").font(.system(size: 17, weight: .bold, design: .rounded)).contentTransition(.numericText())
                Text("Harder for a network to recognise and block.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 17).padding(.vertical, 15).glassPanel(16)
        Group { if s.devices.count > 6 { ScrollView { rows(s) }.frame(height: 340) } else { rows(s) } }.glassPanel(16)
        if let failed { Text(failed).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("The stronger one needs \(ServerDisguise.app) or later on the device, and a new profile.")
                Text("Both run side by side, so nobody is cut off.")
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            send(s.pending)
            Button("Done") { dismiss() }.glassButton(prominent: s.pending.isEmpty).keyboardShortcut(.defaultAction).disabled(busy != nil)
        }
    }

    private func rows(_ s: ServerDisguise) -> some View {
        VStack(spacing: 0) {
            ForEach(s.devices) { d in
                if d != s.devices.first { Hairline() }
                row(d)
            }
        }
    }

    private func row(_ d: ServerDisguise.Device) -> some View {
        HStack(spacing: 12) {
            LucideIcon(m.deviceKind(d.name, server: server).icon, size: 17).foregroundStyle(Color.brandInk)
                .frame(width: 34, height: 34).background(t.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(m.fullTitle(d.name, server: server)).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                Text(d.say()).font(.callout).foregroundStyle(d.waits ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 8)
            if busy == d.name { ProgressView().controlSize(.small) }
            Picker("Disguise", selection: Binding(get: { d.stronger }, set: { pick(d, $0) })) {
                Text("Standard").tag(false); Text("Stronger").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(busy != nil)
            .accessibilityLabel("Disguise of \(m.fullTitle(d.name, server: server))")
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }

    @ViewBuilder private func send(_ who: [ServerDisguise.Device]) -> some View {
        if who.count == 1 { Button("Send New Profile") { sending = Sending(id: who[0].name) }.glassButton(prominent: true).disabled(busy != nil) }
        else if who.count > 1 {
            Menu("Send New Profiles") { ForEach(who) { d in Button(m.fullTitle(d.name, server: server)) { sending = Sending(id: d.name) } } }
                .pillMenu().disabled(busy != nil)
        }
    }

    private func pick(_ d: ServerDisguise.Device, _ stronger: Bool) {
        guard d.stronger != stronger else { return }
        if !stronger, d.seen != nil { back = d.name } else { change(d.name, stronger) }
    }

    private func change(_ device: String, _ stronger: Bool) {
        guard busy == nil else { return }
        busy = device; failed = nil
        Task {
            let (rc, out) = await m.runCLI(["disguise", server, stronger ? "stronger" : "standard", device], quiet: true)
            busy = nil
            if rc == 0, let d = ServerDisguise.parse(out) { withAnimation(.snappy) { disguise = d }; await m.reloadAsync() } else { failed = m.toolError(server, out) }
        }
    }

    private func renew() {
        guard busy == nil else { return }
        busy = ""; failed = nil
        Task {
            let (rc, out) = await m.runCLI(["disguise", server, "renew"], quiet: true)
            busy = nil
            if rc == 0, let d = ServerDisguise.parse(out) { withAnimation(.snappy) { disguise = d }; await m.reloadAsync(); return }
            failed = m.toolError(server, out)
            // (with its answer lost it may be done all the same: what is, is read again)
            await load(again: true)
            if disguise?.old == false { failed = nil; await m.reloadAsync() }
        }
    }

    private func load(again: Bool = false) async {
        if !again { error = nil; needsTools = false; missing = false }
        let (rc, out) = await m.runCLI(["disguise", server, "status"], quiet: true)
        guard rc == 0, let d = ServerDisguise.parse(out) else {
            if again { return }          // (what's there stays; the next look may work)
            needsTools = out.contains("tools are too old"); missing = ServerDisguise.missing(out)
            error = missing ? String(localized: "This is part of AmneziaWG, WireGuard that's harder to recognise. Install it on \(server) first.") : m.toolError(server, out)
            return
        }
        if busy == nil { withAnimation(.snappy) { disguise = d } }
    }
}
