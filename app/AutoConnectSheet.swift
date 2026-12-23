// Connect Automatically…, in a device's menu: when its VPN turns itself on, and a one-time link that sets it up
// (vpn-sync sub SERVER invite DEVICE --auto). What the choices are is in shared/AutoConnect.swift.
import SwiftUI
import AppKit
import CoreWLAN

struct AutoConnectSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    let device: String

    /// The Wi-Fi networks trusted, for every device: whoever has several has the same home.
    @AppStorage("trustedWiFi") private var savedWiFi = ""
    @State private var mode = AutoConnect.Mode.away
    @State private var wifi: [String] = []
    @State private var known: [String] = []
    @State private var adding = false
    @State private var on: Bool?                    // subscriptions, which the page is served with
    @State private var working = false
    @State private var link: String?
    @State private var showCode = false
    @State private var sharing = false
    @State private var error: String?

    private var kind: DeviceKind { m.deviceKind(device) }
    private var modes: [AutoConnect.Mode] { AutoConnect.modes(kind) }
    private var who: String { m.usageByServer[server]?.person[device] ?? m.deviceTitle(device, server: server) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect Automatically").font(.system(size: 20, weight: .bold, design: .rounded))
                Text("\(m.deviceTitle(device, server: server)) on \(server)").font(.callout).foregroundStyle(.secondary)
            }
            if let link { AutoConnectReady(link: link, who: who, code: $showCode, sharing: $sharing) } else { choices }
            if let error {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    if on == nil { Button("Try Again") { Task { await read() } }.controlSize(.small).disabled(working) }
                }
            }
            buttons
        }
        .padding(24)
        .frame(width: 560)
        .glassSheet()
        .onAppear {
            wifi = savedWiFi.split(separator: "\n").map(String.init)
            if let first = modes.first, !modes.contains(mode) { mode = first }
        }
        .task {
            async let names = KnownWiFi.names()
            await read()
            known = await names
        }
    }

    @ViewBuilder private var choices: some View {
        HStack(spacing: 10) { ForEach(modes) { x in ModeCard(mode: x, chosen: x == mode) { mode = x } } }
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 0) {
            if mode == .away {
                trusted.padding(16)
                Hairline()
            }
            DayStrip(name: m.deviceTitle(device, server: server), stops: AutoConnect.day(mode, wifi)).padding(16)
        }
        .glassPanel(16)
        if on == false {
            SubscriptionSwitch(server: server) { if let s = $0 { on = s.on } }
            Text("Setup links need subscriptions: the page uses their certificate.").font(.caption).foregroundStyle(.secondary)
        } else {
            HStack(alignment: .top, spacing: 10) {
                LucideIcon(kind == .mac || kind == .laptop ? "laptop" : "smartphone", size: 16).foregroundStyle(.secondary).padding(.top, 1)
                Text(AutoConnect.note(who, kind)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var trusted: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Wi-Fi you trust").font(.system(size: 13.5, weight: .semibold))
                Text(wifi.isEmpty ? "Add at least one, like the one at home. The VPN turns off by itself there." : "The VPN turns off by itself on these.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ChipFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(wifi, id: \.self) { n in
                    WiFiChip(name: n) { keep(wifi.filter { $0 != n }) }
                }
                Button { adding = true } label: {
                    HStack(spacing: 7) { LucideIcon("plus", size: 12); Text("Add Wi-Fi") }
                        .font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 12).frame(height: 28)
                        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $adding, arrowEdge: .bottom) { AddWiFi(list: wifi, known: known) { keep(wifi + [$0]) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if working { ProgressView().controlSize(.small) }
            Spacer()
            if link == nil {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button { Task { await make(code: true) } } label: { Label("Show QR Code", lucide: "qr-code", size: 13) }
                    .disabled(!ready)
                Button { Task { await make(code: false) } } label: { Label("Send Setup Link", lucide: "link", size: 13) }
                    .glassButton(prominent: true).keyboardShortcut(.defaultAction).disabled(!ready)
            } else {
                Button("Done") { dismiss() }.glassButton(prominent: true).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var ready: Bool { on == true && !working && AutoConnect.ready(mode, wifi) }

    private func keep(_ list: [String]) { wifi = list; savedWiFi = list.joined(separator: "\n") }

    /// Whether setup links work on this server.
    private func read() async {
        working = true; error = nil
        let (state, why) = await m.subscription(server)
        working = false
        if let state { on = state.on } else { error = why }
    }

    /// Quiet: the answer is a secret and stays out of the output pane.
    private func make(code show: Bool) async {
        working = true; error = nil
        let (code, out) = await m.runCLI(["sub", server] + AutoConnect.arguments(device, mode, wifi), quiet: true)
        working = false
        guard code == 0, let a = SetupLink.address(in: out) else { error = m.toolError(server, out); return }
        link = a; showCode = show; sharing = !show
    }
}

/// The link once it's made: to send, copy or scan.
private struct AutoConnectReady: View {
    let link: String
    let who: String
    @Binding var code: Bool
    @Binding var sharing: Bool
    @State private var copied = false

    var body: some View {
        VStack(spacing: 14) {
            if code, let img = qrImage(link, size: 220) {
                Image(nsImage: img).interpolation(.none).resizable().frame(width: 220, height: 220)
                    .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("QR code of the setup link")
            }
            VStack(spacing: 4) {
                Text("The link is ready").font(.system(size: 15, weight: .semibold))
                Text("It works for 24 hours and opens once. Send it only to \(who): it holds the device's keys.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            Text(link).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 400)
            HStack(spacing: 10) {
                Button("Share…") { sharing = true }.background(SharePicker(text: link, show: $sharing))
                Button { Outside.copy(link); copied = true } label: { Label(copied ? String(localized: "Copied") : String(localized: "Copy Link"), lucide: "copy", size: 12) }
                if !code { Button { withAnimation(.snappy) { code = true } } label: { Label("Show QR Code", lucide: "qr-code", size: 13) } }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .glassPanel(16)
    }
}

/// macOS's own Share menu, by the view this is behind.
private struct SharePicker: NSViewRepresentable {
    let text: String
    @Binding var show: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        guard show else { return }
        DispatchQueue.main.async {
            guard show, v.window != nil else { return }
            show = false
            NSSharingServicePicker(items: [text]).show(relativeTo: v.bounds, of: v, preferredEdge: .minY)
        }
    }
}

private struct ModeCard: View {
    @Environment(\.theme) private var t
    let mode: AutoConnect.Mode
    let chosen: Bool
    let choose: () -> Void
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 3) {
                Text(mode.title).font(.system(size: 13.5, weight: .semibold))
                Text(mode.about).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(chosen ? t.accent.opacity(t.dark ? 0.38 : 0.14) : t.panel))
            .overlay(shape.strokeBorder(chosen ? Color.brandInk : t.rim, lineWidth: chosen ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct WiFiChip: View {
    let name: String
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 7) {
            LucideIcon("wifi", size: 13).foregroundStyle(Color.brandInk)
            Text(verbatim: name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            Button(action: remove) { LucideIcon("x", size: 11, label: String(localized: "Remove \(name)")).frame(width: 16, height: 16).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(.leading, 11).padding(.trailing, 8).frame(height: 28)
        .glassCapsule()
    }
}

/// Four places of a day, and whether the VPN is on there.
private struct DayStrip: View {
    @Environment(\.theme) private var t
    let name: String
    let stops: [AutoConnect.Stop]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A day with \(name)").font(.system(size: 13.5, weight: .semibold))
            HStack(spacing: 8) {
                ForEach(stops) { s in
                    VStack(spacing: 7) {
                        Text(s.place).font(.system(size: 12.5, weight: .semibold))
                        Capsule().fill(s.on ? Color(hex: 0x1BAF7A) : Color.secondary.opacity(0.35)).frame(height: 5)
                        Text(s.on ? "VPN on" : "VPN off").font(.system(size: 12, weight: .medium)).foregroundStyle(s.on ? Color(hex: t.dark ? 0x4FD6A2 : 0x0B6B4A) : .secondary)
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

/// A name to type, or one of the networks this Mac knows.
private struct AddWiFi: View {
    @Environment(\.dismiss) private var dismiss
    let list: [String]
    let known: [String]
    let add: (String) -> Void
    @State private var name = ""
    @FocusState private var typing: Bool

    private var problem: String? { AutoConnect.problem(name, in: list) }
    private var offered: [String] {
        let n = AutoConnect.clean(name)
        return known.filter { !list.contains($0) && (n.isEmpty || $0.localizedCaseInsensitiveContains(n)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Name of the Wi-Fi", text: $name).textFieldStyle(.roundedBorder).focused($typing).onSubmit { take(name) }
                Button("Add") { take(name) }.glassButton(prominent: true).disabled(AutoConnect.clean(name).isEmpty || problem != nil)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            else { Text("Exactly as the device shows it, with capitals.").font(.caption).foregroundStyle(.secondary) }
            if !offered.isEmpty {
                Text("Known to this Mac").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(offered, id: \.self) { n in
                            Button { take(n) } label: {
                                HStack(spacing: 8) { LucideIcon("wifi", size: 13).foregroundStyle(Color.brandInk); Text(verbatim: n).lineLimit(1); Spacer(minLength: 0) }
                                    .padding(.vertical, 5).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: min(CGFloat(offered.count) * 27, 170))
            }
        }
        .padding(14)
        .frame(width: 270)
        .onAppear { typing = true }
    }

    private func take(_ n: String) {
        let n = AutoConnect.clean(n)
        guard !n.isEmpty, AutoConnect.problem(n, in: list) == nil else { return }
        add(n); dismiss()
    }
}

/// The Wi-Fi networks this Mac has joined, by name, from macOS's own list. (The one it's on now would need the
/// permission for its location, so it isn't asked for.)
enum KnownWiFi {
    static func names() async -> [String] {
        if isDemo { return ["Home", "Office-5G", "Studio"] }
        return await Task.detached(priority: .utility) {
            guard let port = CWWiFiClient.shared().interface()?.interfaceName else { return [] }
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
            p.arguments = ["-listpreferredwirelessnetworks", port]
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return [] }
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            // (the first line is a heading)
            return p.terminationStatus == 0 ? out.split(separator: "\n").dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
        }.value
    }
}
