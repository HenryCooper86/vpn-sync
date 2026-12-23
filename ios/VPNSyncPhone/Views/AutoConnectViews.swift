// Connect Automatically…, on a device's page: when its VPN turns itself on, and a one-time link that sets it up
// (vpn-sub invite --auto). The same as the Mac's; what the choices are is in shared/AutoConnect.swift.
import SwiftUI

struct AutoConnectSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    let device: String
    let title: String
    let kind: DeviceKind
    let person: String?
    @ObservedObject var setup: DeviceSetupLink

    @State private var mode = AutoConnect.Mode.away
    @State private var wifi: [String] = []
    @State private var adding = false
    @State private var link: String?

    private var modes: [AutoConnect.Mode] { AutoConnect.modes(kind) }
    private var who: String { person ?? title }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("\(title) on \(server)").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 6)
                    if let link { ready(link) } else { choices }
                    if let n = setup.note { Text(n).font(.footnote).foregroundStyle(.orange).padding(.horizontal, 6) }
                }
                .padding(16)
            }
            .background(Backdrop())
            .navigationTitle("Connect Automatically")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if link == nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(setup.working) } }
                else { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .safeAreaInset(edge: .bottom) { if link == nil { bar } }
            .sheet(isPresented: $adding) { AddWiFiSheet(list: wifi) { keep(wifi + [$0]) } }
        }
        .interactiveDismissDisabled(setup.working)
        .onAppear {
            wifi = store.prefs.stringArray(forKey: "trustedWiFi") ?? []
            if let first = modes.first, !modes.contains(mode) { mode = first }
        }
    }

    @ViewBuilder private var choices: some View {
        VStack(spacing: 10) { ForEach(modes) { x in AutoModeRow(mode: x, chosen: x == mode) { withAnimation(.snappy) { mode = x } } } }
        VStack(alignment: .leading, spacing: 0) {
            if mode == .away {
                trusted.padding(16)
                Rectangle().fill(Dusk.rim).frame(height: 1)
            }
            DayStrip(name: title, stops: AutoConnect.day(mode, wifi)).padding(16)
        }
        .card(22, padding: 0)
        Text(AutoConnect.note(who, kind)).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
    }

    private var trusted: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Wi-Fi you trust").font(.body.weight(.semibold))
                Text(wifi.isEmpty ? "Add at least one, like the one at home. The VPN turns off by itself there." : "The VPN turns off by itself on these.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ChipFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(wifi, id: \.self) { n in
                    HStack(spacing: 7) {
                        Image(systemName: "wifi").font(.footnote.weight(.medium)).foregroundStyle(Dusk.ink)
                        Text(verbatim: n).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Button { keep(wifi.filter { $0 != n }) } label: { Image(systemName: "xmark").font(.caption.weight(.semibold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
                            .foregroundStyle(.secondary).accessibilityLabel("Remove \(n)")
                    }
                    .padding(.leading, 12).padding(.trailing, 6).frame(height: 36)
                    .background(Capsule().fill(Dusk.pill)).overlay(Capsule().strokeBorder(Dusk.rim, lineWidth: 1))
                }
                Button { adding = true } label: {
                    HStack(spacing: 6) { Image(systemName: "plus").font(.footnote.weight(.semibold)); Text("Add Wi-Fi").font(.subheadline.weight(.semibold)) }
                        .foregroundStyle(Color.primary).padding(.horizontal, 14).frame(height: 36)
                        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                        .contentShape(Capsule())
                }
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bar: some View {
        Button { make() } label: {
            HStack(spacing: 8) {
                if setup.working { ProgressView().tint(.white) } else { Image(systemName: "link") }
                Text("Make Setup Link")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(MainButtonStyle()).controlSize(.large)
        .disabled(setup.working || !AutoConnect.ready(mode, wifi))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    private func ready(_ link: String) -> some View {
        VStack(spacing: 16) {
            if let img = QRView.image(link) {
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 230)
                    .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityLabel("QR code of the setup link")
            }
            VStack(spacing: 4) {
                Text("The link is ready").font(.headline)
                Text("It works for 24 hours and opens once. Send it only to \(who): it holds the device's keys.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            ShareLink(item: link) { Label("Send Setup Link", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                .buttonStyle(MainButtonStyle()).controlSize(.large)
            Button { copySecret(link); store.show(String(localized: "Setup link copied")) } label: { Label("Copy Link", systemImage: "doc.on.doc") }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Dusk.ink)
        }
        .frame(maxWidth: .infinity)
        .card(22, padding: 20)
    }

    /// Kept for the next device too: whoever has several has the same home.
    private func keep(_ list: [String]) { withAnimation(.snappy) { wifi = list }; store.prefs.set(list, forKey: "trustedWiFi") }

    private func make() {
        store.change {
            await setup.makeAuto(device, mode, wifi, server: server, store: store)
            if setup.note == nil { link = setup.address }
        }
    }
}

private struct AutoModeRow: View {
    let mode: AutoConnect.Mode
    let chosen: Bool
    let choose: () -> Void
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Button(action: choose) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.title).font(.body.weight(.semibold))
                    Text(mode.about).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(chosen ? Dusk.ink : Color.secondary.opacity(0.6))
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(shape.fill(chosen ? Dusk.accent.opacity(0.22) : Dusk.panel))
            .overlay(shape.strokeBorder(chosen ? Dusk.ink : Dusk.rim, lineWidth: chosen ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Four places of a day, and whether the VPN is on there.
private struct DayStrip: View {
    let name: String
    let stops: [AutoConnect.Stop]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A day with \(name)").font(.body.weight(.semibold))
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(stops) { s in
                    VStack(spacing: 7) {
                        Text(s.place).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        Capsule().fill(s.on ? Palette.online : Color.secondary.opacity(0.35)).frame(height: 5)
                        Text(s.on ? "VPN on" : "VPN off").font(.caption).foregroundStyle(s.on ? Dusk.onInk : Color.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy, value: stops)
    }
}

private struct AddWiFiSheet: View {
    @Environment(\.dismiss) private var dismiss
    let list: [String]
    let add: (String) -> Void
    @State private var name = ""
    @FocusState private var typing: Bool

    private var problem: String? { AutoConnect.problem(name, in: list) }
    private var good: Bool { !AutoConnect.clean(name).isEmpty && problem == nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name of the Wi-Fi", text: $name).focused($typing).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .submitLabel(.done).onSubmit(take)
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.orange) } else { Text("Exactly as the device shows it, with capitals.") }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("Add Wi-Fi").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add", action: take).disabled(!good) }
            }
        }
        .presentationDetents([.medium])
        .onAppear { typing = true }
    }

    private func take() {
        guard good else { return }
        add(AutoConnect.clean(name)); dismiss()
    }
}
