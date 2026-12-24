// Choose Sites, from a device's page: which sites use the VPN on it (vpn-sub sites), and where one goes. The same as
// the Mac's Choose Sites sheet.
import SwiftUI

struct SitesPage: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    let device: String

    @State private var sites: ServerSites?
    @State private var saved: ServerSites?
    @State private var error: String?               // it couldn't be read
    @State private var isOff = false                // no subscriptions on this server yet
    @State private var saving = false
    @State private var failed: String?
    @State private var typed = ""
    @State private var adding = false
    @State private var newSite = ""
    @FocusState private var addField: Bool

    /// Something is different from what the server has.
    private var changed: Bool { sites.map { s in saved.map { !$0.same(as: s) } ?? false } ?? false }
    private static let chosenFill = Dusk.pair(Dusk.rgb(0x5B4EE0, 0.13), Dusk.rgb(0x5B4EE0, 0.34))

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Which sites use the VPN").font(.subheadline).foregroundStyle(.secondary).padding(.top, -10)
                if let s = sites { choices(s) } else { asking }
            }
            .padding(16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Backdrop())
        .navigationTitle("Choose Sites")
        .navigationBarTitleDisplayMode(.large)
        // with a change to save, leaving is said in words
        .navigationBarBackButtonHidden(changed || saving)
        .toolbar {
            if changed || saving {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(saving || sites?.complete != true) }
            } else {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .interactiveDismissDisabled(changed || saving)
        .task { if sites == nil { await load() } }
        #if DEBUG
        .task {   // test hook, for screenshots: -siteTry SITE, -addSite YES
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if let t = UserDefaults.standard.string(forKey: "siteTry") { typed = t }
            if UserDefaults.standard.bool(forKey: "addSite") { adding = true }
        }
        #endif
    }

    @ViewBuilder private var asking: some View {
        if let error {
            VStack(alignment: .leading, spacing: 12) {
                Text(error).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if isOff { Text("Turn them on in VPN Sync on the Mac.").font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Button("Try Again") { Task { await load() } }.font(.subheadline.weight(.semibold))
            }
            .card(20)
        } else {
            HStack(spacing: 8) { ProgressView(); Text("Asking \(server)…").foregroundStyle(.secondary) }.card(20)
        }
    }

    @ViewBuilder private func choices(_ s: ServerSites) -> some View {
        modes(s)
        VStack(alignment: .leading, spacing: 0) {
            if s.mode != .everything {
                picked(s).padding(14)
                Rectangle().fill(Dusk.rim).frame(height: 1)
            }
            whereTo(s).padding(14)
        }
        .card(20, padding: 0)
        if let failed { Text(failed).font(.subheadline).foregroundStyle(.red).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true) }
        if saving { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Working on \(server)…").foregroundStyle(.secondary) }.font(.subheadline).padding(.horizontal, 6) }
        VStack(alignment: .leading, spacing: 10) {
            Text(s.mode == .everything ? String(localized: "Every site sees \(server)'s address.") : String(localized: "The direct ones see the device's own address."))
            about("Subscription apps", String(localized: "Clash apps follow this by themselves, by site name. Others send everything through \(server)."))
            about("WireGuard and OpenVPN", String(localized: "Can only send China direct, and need a new profile."))
        }
        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func about(_ title: LocalizedStringKey, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).fontWeight(.semibold)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }

    private func modes(_ s: ServerSites) -> some View {
        HStack(spacing: 2) {
            ForEach(ServerSites.Mode.allCases) { m in
                let on = s.mode == m
                Button { withAnimation(.snappy) { sites?.mode = m; failed = nil } } label: {
                    Text(m.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? Self.chosenFill : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Dusk.ink : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(m.about)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Dusk.track))
        .disabled(saving)
    }

    private func picked(_ s: ServerSites) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(s.pickTitle).font(.body.weight(.semibold))
            ChipFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(ServerSites.Group.allCases) { g in
                    let on = s.groups.contains(g)
                    Button { if on { sites?.groups.remove(g) } else { sites?.groups.insert(g) } } label: {
                        chip(fill: on ? Self.chosenFill : Dusk.pill, rim: on ? Dusk.ink : Dusk.rim) {
                            if on { Image(systemName: "checkmark").font(.footnote.weight(.bold)) }
                            Text(g.title)
                        }
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            ChipFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(s.own, id: \.self) { d in
                    HStack(spacing: 0) {
                        // (a long one shows both its ends)
                        Text(verbatim: d.count > 28 ? d.prefix(14) + "…" + d.suffix(12) : d).font(.subheadline.weight(.semibold)).lineLimit(1)
                            .accessibilityLabel(d)
                        Button { withAnimation(.snappy) { sites?.own.removeAll { $0 == d } } } label: {
                            Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                                .frame(width: 36, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(String(localized: "Remove \(d)"))
                    }
                    .padding(.leading, 14).padding(.trailing, 2).frame(height: 44)
                    .background(Capsule().fill(Dusk.pill))
                    .overlay(Capsule().strokeBorder(Dusk.rim, lineWidth: 1))
                }
                if !adding, s.own.count < ServerSites.most {
                    Button { adding = true; addField = true } label: {
                        chip(fill: .clear, rim: .secondary, dash: [4, 3]) {
                            Image(systemName: "plus").font(.footnote.weight(.bold))
                            Text("Add a site")
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if adding {
                HStack(spacing: 10) {
                    field($newSite, "example.com").focused($addField).submitLabel(.done).onSubmit { add(); adding = false }
                        .accessibilityLabel("Add a site")
                    Button("Add") { add() }.buttonStyle(MainButtonStyle()).disabled(ServerSites.site(newSite) == nil)
                }
                .onAppear { addField = true }
            }
        }
        .disabled(saving)
    }

    private func chip<C: View>(fill: Color, rim: Color, dash: [CGFloat] = [], @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) { content() }
            .font(.subheadline.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, 14).frame(height: 44)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(rim, style: StrokeStyle(lineWidth: 1, dash: dash)))
            .contentShape(Capsule())
    }

    private func field(_ text: Binding<String>, _ prompt: String) -> some View {
        TextField(prompt, text: text, prompt: Text(verbatim: prompt))
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(.horizontal, 12).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Dusk.track))
    }

    private func add() {
        guard let d = ServerSites.site(newSite) else { return }
        withAnimation(.snappy) { if sites?.own.contains(d) == false { sites?.own.append(d) }; newSite = ""; adding = false }
    }

    private func whereTo(_ s: ServerSites) -> some View {
        let through = s.throughVPN(typed)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Where does a site go?").font(.body.weight(.semibold))
            field($typed, "youtube.com").accessibilityLabel("Where does a site go?")
            if let through {
                HStack(spacing: 8) {
                    Circle().fill(through ? Palette.online : .orange).frame(width: 9, height: 9)
                    Text(through ? String(localized: "Through \(server)") : String(localized: "Direct, without the VPN"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(through ? Dusk.onInk : Color.primary)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(typed.isEmpty ? String(localized: "Type a site to see") : String(localized: "That isn't a site")).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: asking and saving

    private func ask(_ choice: ServerSites? = nil) async throws -> ServerSites {
        let out = try await store.newTool(server, "vpn-sub", "sites", sitesArguments(device, choice), timeout: choice == nil ? 30 : 180)
        guard let s = ServerSites.parse(out) else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
        return s
    }

    private func load() async {
        error = nil; isOff = false
        do {
            let s = try await ask()
            sites = s; saved = s
        } catch {
            guard !Task.isCancelled else { return }
            isOff = ServerSites.off(error.localizedDescription)
            self.error = isOff ? String(localized: "This works by site name, in the device's subscription. Turn subscriptions on for \(server) first.") : error.localizedDescription
        }
    }

    private func save() {
        guard !saving, let s = sites, s.complete else { return }
        saving = true; failed = nil; adding = false
        store.change {
            defer { saving = false }
            do { _ = try await ask(s); dismiss() }
            catch {
                // (with its answer lost it may be saved all the same: what the server has is read again)
                if answerLost(error) {
                    await store.waitForTools(server, seconds: 60)
                    if let now = try? await ask(), now.same(as: s) { dismiss(); return }
                }
                failed = error.localizedDescription
            }
        }
    }
}
