// Choose Sites, in a device's menu: which sites use the VPN on it (vpn-sync sub SERVER sites DEVICE), and where one goes.
import SwiftUI

struct SitesSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var t
    let server: String
    let device: String

    @State private var sites: ServerSites?
    @State private var saved: ServerSites?
    @State private var error: String?               // it couldn't be read
    @State private var needsTools = false
    @State private var isOff = false                // no subscriptions on this server yet
    @State private var saving = false
    @State private var failed: String?
    @State private var typed = ""
    @State private var adding = false
    @State private var newSite = ""
    @FocusState private var addField: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Choose Sites").font(.system(size: 20, weight: .bold, design: .rounded))
                Text("\(m.fullTitle(device, server: server)) on \(server)").font(.callout).foregroundStyle(.secondary)
            }
            if let sites { choices(sites) } else { asking }
        }
        .padding(24)
        .frame(width: 600)
        .glassSheet()
        .task { await load() }
    }

    private var asking: some View {
        VStack(spacing: 12) {
            if let error {
                Text(error).font(.callout).foregroundStyle(needsTools || isOff ? Color.secondary : .red).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Done") { dismiss() }
                    if needsTools { Button("Set Up…") { dismiss(); m.installServer = server }.glassButton(prominent: true) }
                    else if isOff { Button("Subscriptions…") { dismiss(); m.addonsTarget = PortsTarget(server: server) }.glassButton(prominent: true) }
                    else { Button("Try Again") { Task { await load() } }.glassButton(prominent: true) }
                }
            } else { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking \(server)…").foregroundStyle(.secondary) } }
        }
        .padding(24).frame(maxWidth: .infinity, minHeight: 300).glassPanel(16)
    }

    @ViewBuilder private func choices(_ s: ServerSites) -> some View {
        HStack(spacing: 10) { ForEach(ServerSites.Mode.allCases) { modeCard($0, s) } }
        if s.mode != .everything { picked(s) }
        whereTo(s)
        VStack(spacing: 0) {
            app("Subscription apps", "Clash apps follow this by themselves, by site name. Others send everything through \(server).") { EmptyView() }
            Hairline()
            app("WireGuard and OpenVPN", "Can only send China direct, and need a new profile.") {
                Button("Make One…") { m.deviceSheet = DeviceSheetTarget(kind: .split, server: server, device: device) }.disabled(saving)
            }
        }
        .glassPanel(16)
        if let failed { Text(failed).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        HStack(spacing: 10) {
            Text(s.mode == .everything ? "Every site sees \(server)'s address." : "The direct ones see the device's own address.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if saving { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
            Button("Save") { save() }.glassButton(prominent: true).keyboardShortcut(.defaultAction)
                .disabled(saving || !s.complete || (saved.map { $0.same(as: s) } == true))
        }
    }

    private func modeCard(_ mode: ServerSites.Mode, _ s: ServerSites) -> some View {
        let on = s.mode == mode
        return Button { withAnimation(.snappy) { sites?.mode = mode } } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(mode.title).font(.system(size: 13.5, weight: .semibold))
                Text(mode.about).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? AnyShapeStyle(t.accent.opacity(t.dark ? 0.28 : 0.12)) : AnyShapeStyle(t.track), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(on ? AnyShapeStyle(Color.brandInk) : AnyShapeStyle(t.rim), lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(saving).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func picked(_ s: ServerSites) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(s.pickTitle).font(.system(size: 13.5, weight: .semibold))
            ChipFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(ServerSites.Group.allCases) { g in
                    let on = s.groups.contains(g)
                    Button { if on { sites?.groups.remove(g) } else { sites?.groups.insert(g) } } label: {
                        chip(on) { if on { LucideIcon("circle-check", size: 13) }; Text(g.title) }
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Hairline()
            ChipFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(s.own, id: \.self) { d in
                    chip(true) {
                        Text(verbatim: d).lineLimit(1).truncationMode(.middle)
                        Button { withAnimation(.snappy) { sites?.own.removeAll { $0 == d } } } label: { LucideIcon("x", size: 12, label: String(localized: "Remove \(d)")) }.buttonStyle(.plain)
                    }
                }
                if adding {
                    TextField("example.com", text: $newSite).textFieldStyle(.roundedBorder).frame(width: 170).focused($addField)
                        .onSubmit { add() }.onExitCommand { adding = false; newSite = "" }
                    Button("Add") { add() }.disabled(ServerSites.site(newSite) == nil)
                } else if s.own.count < ServerSites.most {
                    Button { adding = true; addField = true } label: { chip(false) { LucideIcon("plus", size: 13); Text("Add a site") } }.buttonStyle(.plain)
                }
            }
        }
        .disabled(saving)
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).glassPanel(16)
    }

    private func chip<C: View>(_ on: Bool, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) { content() }
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 12).frame(height: 28)
            .background(on ? AnyShapeStyle(t.accent.opacity(t.dark ? 0.28 : 0.12)) : AnyShapeStyle(t.track), in: Capsule())
            .overlay(Capsule().strokeBorder(on ? AnyShapeStyle(Color.brandInk) : AnyShapeStyle(t.rim), lineWidth: 1))
            .contentShape(Capsule())
    }

    private func add() {
        guard let d = ServerSites.site(newSite) else { return }
        withAnimation(.snappy) { if sites?.own.contains(d) == false { sites?.own.append(d) }; newSite = ""; adding = false }
    }

    private func whereTo(_ s: ServerSites) -> some View {
        let through = s.throughVPN(typed)
        return HStack(spacing: 12) {
            Text("Where does a site go?").font(.system(size: 13.5, weight: .semibold))
            TextField("youtube.com", text: $typed).textFieldStyle(.roundedBorder).frame(width: 170).accessibilityLabel("Where does a site go?")
            Spacer(minLength: 6)
            if let through {
                HStack(spacing: 7) {
                    Circle().fill(through ? t.online : .orange).frame(width: 8, height: 8)
                    Text(through ? String(localized: "Through \(server)") : String(localized: "Direct, without the VPN")).font(.system(size: 13, weight: .semibold)).foregroundStyle(through ? AnyShapeStyle(t.online) : AnyShapeStyle(.primary))
                }
                .accessibilityElement(children: .combine)
            } else { Text(typed.isEmpty ? "Type a site to see" : "That isn't a site").font(.callout).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 16).padding(.vertical, 12).glassPanel(16)
    }

    private func app<B: View>(_ title: LocalizedStringKey, _ text: LocalizedStringKey, @ViewBuilder _ button: () -> B) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            button()
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }

    private func load() async {
        error = nil; needsTools = false; isOff = false
        let (rc, out) = await m.runCLI(["sub", server, "sites", device], quiet: true)
        guard rc == 0, let s = ServerSites.parse(out) else {
            needsTools = out.contains("tools are too old"); isOff = ServerSites.off(out)
            error = isOff ? String(localized: "This works by site name, in the device's subscription. Turn subscriptions on for \(server) first.") : m.toolError(server, out)
            return
        }
        sites = s; saved = s
    }

    private func save() {
        guard !saving, let s = sites, s.complete else { return }
        saving = true; failed = nil
        Task {
            let (rc, out) = await m.runCLI(["sub", server, "sites", device] + s.words, quiet: true)
            saving = false
            if rc == 0 { dismiss() } else { failed = m.toolError(server, out) }
        }
    }
}
