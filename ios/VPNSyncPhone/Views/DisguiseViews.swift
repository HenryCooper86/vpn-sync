// Stronger Disguise, from a server's "Server care" card: which of AmneziaWG's two disguises each device uses. They run
// side by side on the server; a device that changes to the stronger one needs a new profile, and works with its old one
// until then. What it does is in Model/DisguiseCare.swift.
import SwiftUI

struct DisguiseSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var care: DisguiseCare
    @ObservedObject var live: ServerLive
    /// Asks before one that's connected goes back.
    @State private var back: String?
    /// Asks before all of them need a new profile.
    @State private var renewing = false
    @State private var sending: Sending?
    @State private var choosing = false

    private struct Sending: Identifiable { let id: String }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("AmneziaWG on \(server)").font(.subheadline).foregroundStyle(.secondary).padding(.top, -12)
                    if let d = care.disguise { devices(d) } else { asking }
                }
                .padding(16)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(Backdrop())
            // (at the foot of the screen, however many devices there are)
            .safeAreaInset(edge: .bottom) { if let d = care.disguise { send(d.pending) } }
            .navigationTitle("Disguise")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(care.busy != nil) } }
        }
        .toasts()
        .interactiveDismissDisabled(care.busy != nil)
        .task {
            care.failed = nil
            // (who has connected, as it happens)
            while !Task.isCancelled {
                await care.load(server, store)
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .sheet(item: $sending) { s in SendProfileSheet(server: server, device: s.id, title: live.title(s.id)) }
        #if DEBUG
        .task {   // test hook, for screenshots: -disguiseChange NAME, -disguiseSend YES
            if UserDefaults.standard.bool(forKey: "disguiseSend") { try? await Task.sleep(nanoseconds: 2_000_000_000); if let d = care.disguise?.pending.first { sending = Sending(id: d.name) } }
            guard let n = UserDefaults.standard.string(forKey: "disguiseChange") else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if let d = care.disguise?.devices.first(where: { $0.name == n }) { care.change(n, stronger: !d.stronger, server, store) }
        }
        #endif
    }

    @ViewBuilder private var asking: some View {
        if let n = care.note {
            VStack(alignment: .leading, spacing: 12) {
                Text(n).font(.subheadline).foregroundStyle(.secondary)
                if care.missing { Text("Add it in VPN Sync on the Mac.").font(.subheadline).foregroundStyle(.secondary) }
                Button("Try Again") { Task { await care.load(server, store) } }.font(.subheadline.weight(.semibold))
            }
            .fixedSize(horizontal: false, vertical: true)
            .card(20)
        } else {
            HStack(spacing: 8) { ProgressView(); Text("Asking \(server)…").foregroundStyle(.secondary) }.card(20)
        }
    }

    /// The server still has the version that networks have learned to block.
    private var newer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("A newer disguise is out").font(.body.weight(.semibold))
                    Text("Networks have learned to block the version these devices use. The new one, 3.1, hides more of every packet.").font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 12) {
                Button { renewing = true } label: { Text("Renew the Disguise").frame(maxWidth: .infinity) }.buttonStyle(MainButtonStyle()).disabled(care.busy != nil)
                if care.busy == "" { ProgressView() }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.orange.opacity(0.14)))
        .confirmationDialog("Renew the disguise on \(server)?", isPresented: $renewing, titleVisibility: .visible) {
            Button("Renew the Disguise") { care.renew(server, store) }
        } message: { Text("The devices on it need their new profile. Until they have it, their standard one keeps working.") }
    }

    @ViewBuilder private func devices(_ s: ServerDisguise) -> some View {
        if s.outdated { newer }
        HStack(spacing: 14) {
            LucideImage("eye-off", size: 26).foregroundStyle(Dusk.ink).frame(width: 50, height: 50).background(Circle().fill(Dusk.track))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(s.stronger) of \(s.devices.count) devices use the stronger one").font(.system(.headline, design: .rounded)).contentTransition(.numericText())
                Text("Harder for a network to recognise and block.").font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .card(20)
        .accessibilityElement(children: .combine)
        VStack(spacing: 0) {
            ForEach(s.devices) { d in
                if d != s.devices.first { Rectangle().fill(Dusk.rim).frame(height: 1) }
                row(d)
            }
        }
        .card(20, padding: 0)
        if let f = care.failed { Text(f).font(.subheadline).foregroundStyle(.red).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true) }
        if let n = care.said { Text(n).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true) }
        Text(sentences(String(localized: "Both run side by side, so nobody is cut off."),
                       String(localized: "The stronger one needs \(ServerDisguise.app) or later on the device, and a new profile.")))
            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ d: ServerDisguise.Device) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: live.kind(d.name).symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Dusk.ink)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Dusk.track))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(live.title(d.name)).font(.body.weight(.semibold)).lineLimit(1)
                    Text(d.say()).font(.footnote).foregroundStyle(d.waits ? Color.orange : .secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 12) {
                HStack(spacing: 2) {
                    choice(d, false, String(localized: "Standard"))
                    choice(d, true, String(localized: "Stronger"))
                }
                .padding(3)
                .background(Capsule().fill(Dusk.track))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "Disguise of \(live.title(d.name))"))
                .confirmationDialog("Back to the standard one?", isPresented: Binding(get: { back == d.name }, set: { if !$0 { back = nil } }), titleVisibility: .visible) {
                    Button("Use the Standard One") { care.change(d.name, stronger: false, server, store) }
                } message: { Text("The profile \(live.title(d.name)) uses now stops working. It needs the standard one again, from its setup link.") }
                if care.busy == d.name { ProgressView() }
            }
            .padding(.leading, 46)
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let chosenFill = Dusk.pair(Dusk.rgb(0x5B4EE0), Dusk.rgb(0xF2F1FB))
    private static let chosenInk = Dusk.pair(.white, Dusk.rgb(0x231D4F))

    private func choice(_ d: ServerDisguise.Device, _ stronger: Bool, _ title: String) -> some View {
        let on = d.stronger == stronger
        return Button {
            guard !on else { return }
            if !stronger, d.seen != nil { back = d.name } else { care.change(d.name, stronger: stronger, server, store) }
        } label: {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(on ? Self.chosenInk : Color.primary)
                .padding(.horizontal, 14).frame(minHeight: 36)
                .background(Capsule().fill(on ? Self.chosenFill : .clear))
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain).disabled(care.busy != nil).opacity(care.busy != nil && care.busy != d.name ? 0.5 : 1)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func send(_ who: [ServerDisguise.Device]) -> some View {
        if !who.isEmpty {
            // (a list that scrolls, however many wait)
            Button { if who.count == 1 { sending = Sending(id: who[0].name) } else { choosing = true } } label: {
                Text(who.count == 1 ? String(localized: "Send New Profile") : String(localized: "Send New Profiles")).frame(maxWidth: .infinity)
            }
            .buttonStyle(MainButtonStyle()).controlSize(.large).disabled(care.busy != nil)
            .frame(maxWidth: 640).padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity).background(.ultraThinMaterial)
            .confirmationDialog("Send New Profiles", isPresented: $choosing, titleVisibility: .visible) {
                ForEach(who) { d in Button(live.title(d.name)) { sending = Sending(id: d.name) } }
            }
        }
    }
}

/// The device's one-time setup link, which has its new profile: the same as on the device's page.
struct SendProfileSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    let device: String
    let title: String
    @StateObject private var sub = DeviceSubscription()
    @StateObject private var setup = DeviceSetupLink()
    @State private var qr: String?

    private struct Code: Identifiable { let id: String }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if sub.state?.on == true { SetupLinkSection(setup: setup, sub: sub, server: server, device: device, title: title, qr: $qr) }
                    else if let n = sub.note { Section { Text(n).font(.subheadline).foregroundStyle(.secondary) } }
                    if sub.loading { Section { HStack { ProgressView(); Text("Asking \(server)…").foregroundStyle(.secondary) } } }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(setup.working) } }
            .fullScreenCover(item: Binding(get: { qr.map(Code.init) }, set: { qr = $0?.id })) { QRView(name: device, text: $0.id) }
        }
        .toasts()
        .task {
            await sub.load(device, server: server, store: store)
            if sub.state?.on == true { await setup.load(device, server: server, store: store) }
        }
    }
}
