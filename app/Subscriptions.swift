// Subscriptions (vpn-sync sub): turned on and off per server, and each device's address with its QR
// code. The address is a secret: it's read quietly (not into the output pane) and kept only while shown.
import SwiftUI
import AppKit

struct SubscriptionTarget: Identifiable, Equatable {
    let server: String
    let device: String
    var id: String { "\(server)/\(device)" }
}

extension Model {
    /// Whether a server's subscriptions are on, or why that can't be read.
    func subscription(_ s: String) async -> (state: Subscription?, why: String) {
        let (code, out) = await runCLI(["sub", s, "status"], quiet: true)
        if code == 0, let st = Subscription.parse(out) { return (st, "") }
        return (nil, toolError(s, out))
    }
}

/// On or off for a server, with the button that changes it.
struct SubscriptionSwitch: View {
    @EnvironmentObject var m: Model
    let server: String
    /// Told the state when it's read and when it changes.
    var changed: (Subscription?) -> Void = { _ in }

    @State private var state: Subscription?
    @State private var error: String?
    @State private var working = false
    /// true = confirm turning on, false = confirm turning off
    @State private var confirmToggle: Bool?
    @State private var routing = "china-direct"
    @State private var loadedRouting = false
    @State private var savingRouting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Subscriptions").font(.system(.body, design: .rounded).weight(.semibold))
                        if state?.on == true {
                            Text("on", comment: "subscriptions are on").font(.caption.weight(.medium)).foregroundStyle(.green)
                                .padding(.horizontal, 6).padding(.vertical, 1).background(.green.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(Subscription.about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                if working || (state == nil && error == nil) { ProgressView().controlSize(.small) }
                else if let state {
                    if state.on { Button("Turn Off…") { confirmToggle = false }.disabled(m.busy) }
                    else { Button("Turn On…") { confirmToggle = true }.glassButton(prominent: true).disabled(m.busy) }
                }
            }
            if state?.on == true {
                HStack(spacing: 8) {
                    Text("Routing preset").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker("Routing preset", selection: $routing) {
                        Text("China Direct").tag("china-direct")
                        Text("Global VPN").tag("global")
                        Text("Streaming & AI").tag("streaming")
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                    .disabled(working || savingRouting)
                    .onChange(of: routing) { if loadedRouting { Task { await saveRouting() } } }
                }
                .padding(.top, 4)
            }
            if let p = state?.certificateProblem() { Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(12)
        .glassPanel(14)
        .task(id: server) { await load() }
        .alert(confirmToggle == true ? String(localized: "Turn on subscriptions for \(server)?") : String(localized: "Turn off subscriptions for \(server)?"),
               isPresented: Binding(get: { confirmToggle != nil }, set: { if !$0 { confirmToggle = nil } }),
               presenting: confirmToggle) { turnOn in
            if turnOn {
                Button("Accept and Turn On") { Task { await turn(on: true) } }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("Turn Off", role: .destructive) { Task { await turn(on: false) } }
                Button("Cancel", role: .cancel) {}
            }
        } message: { turnOn in
            if turnOn {
                Text("The server makes a Let's Encrypt account, which accepts their terms (letsencrypt.org/repository), and gets a certificate for its IP address. It needs TCP 80 and 8446: on Lightsail, Hetzner, DigitalOcean and Vultr they're opened for you, elsewhere allow them in the provider's firewall first.")
            } else {
                Text("Every subscription address on \(server) stops working. Turning them on again makes new ones. The devices' links and profiles stay.")
            }
        }
    }

    private func load() async {
        let s = server
        let r = await m.subscription(s)
        guard s == server, !working else { return }
        state = r.state; error = r.state == nil ? r.why : nil
        changed(state)
        if state?.on == true {
            let (rc, out) = await m.runCLI(["sub", s, "routing", "status"], quiet: true)
            if rc == 0 {
                let v = out.trimmingCharacters(in: .whitespacesAndNewlines)
                if ["china-direct", "global", "streaming"].contains(v) { routing = v }
            }
            loadedRouting = true
        }
    }

    private func saveRouting() async {
        savingRouting = true
        let s = server, what = routing
        _ = await m.runCLI(["sub", s, "routing", what], quiet: true)
        savingRouting = false
    }

    private func turn(on: Bool) async {
        working = true; error = nil
        let s = server
        let (code, out) = await m.cli(on ? ["sub", s, "on", "--accept-tos"] : ["sub", s, "off"],
                                      label: on ? String(localized: "Turning on subscriptions on \(s)…") : String(localized: "Turning off subscriptions on \(s)…"))
        let r = await m.subscription(s)
        working = false
        state = r.state
        if code != 0 {
            let why = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .last { $0.hasPrefix("server: vpn-sub: ") && !$0.contains("taking it back out") }
                .map { String($0.dropFirst("server: vpn-sub: ".count)) }
            error = why ?? m.toolError(s, out)
        } else if r.state == nil { error = r.why }
        changed(state)
    }
}

/// A device's subscription address.
struct SubscriptionSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let target: SubscriptionTarget

    @State private var on: Bool?
    @State private var address: String?
    @State private var error: String?
    @State private var working = false
    private enum AlertAction { case push(String), rotate }
    @State private var copied = false
    @State private var alertAction: AlertAction?
    @State private var setupLink = false
    @State private var pushed: String?

    var body: some View {
        VStack(spacing: 14) {
            Text("Subscription Address").font(.system(.headline, design: .rounded))
            DeviceTitle(name: target.device, label: m.deviceLabel(target.device, server: target.server), size: 24, weight: .bold)
            if let address {
                if let img = qrImage(address) {
                    Image(nsImage: img).interpolation(.none).resizable().frame(width: 260, height: 260)
                        .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(10).glassPanel(24)
                        .accessibilityLabel("QR code of the subscription address")
                }
                Text(address).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 420)
                HStack {
                    Button { copy(address) } label: { Label(copied ? String(localized: "Copied") : String(localized: "Copy Address"), lucide: "copy", size: 12) }
                        .glassButton(prominent: true)
                    Button("New Address…") { alertAction = .rotate }.disabled(working)
                    Button("One-Time Setup Link…") { setupLink = true }.disabled(working)
                }
                Text(Subscription.secret).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                let others = m.servers.filter { $0 != target.server }
                if !others.isEmpty {
                    Menu("Add These Servers to Its Address on…") {
                        ForEach(others, id: \.self) { s in Button(s) { alertAction = .push(s) } }
                    }
                    .fixedSize().disabled(working || m.busy)
                    .help("One address for a device that is on several servers: the address it has on another server lists these servers too")
                }
                if let pushed { Text(pushed).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            } else if working {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Getting the address…").foregroundStyle(.secondary) }.padding(30)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            SubscriptionSwitch(server: target.server) { state in
                let now = state?.on ?? false
                guard on != now else { return }
                on = now
                address = nil; error = nil
                if now { Task { await load("link") } }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(working)
        }
        .padding(24)
        .frame(width: 500)
        .glassSheet()
        .sheet(isPresented: $setupLink) { SetupLinkSheet(server: target.server, device: target.device).environmentObject(m) }
        .alert(alertAction.map {
            switch $0 {
            case .push(let s): return String(localized: "Add \(target.server)'s servers to \(target.device)'s address on \(s)?")
            case .rotate: return String(localized: "Make a new address for \(target.device)?")
            }
        } ?? "", isPresented: Binding(get: { alertAction != nil }, set: { if !$0 { alertAction = nil } }), presenting: alertAction) { action in
            switch action {
            case .push(let s):
                Button("Add Them") { Task { await push(to: s) } }
                Button("Cancel", role: .cancel) {}
            case .rotate:
                Button("Make New Address", role: .destructive) { Task { await load("rotate") } }
                Button("Cancel", role: .cancel) {}
            }
        } message: { action in
            switch action {
            case .push(let s):
                Text("Whoever has the address of \(target.device) on \(s) then gets \(target.server)'s servers in it too. Do this when both are the same person's device. \(s) needs subscriptions turned on and a device of the same name.")
            case .rotate:
                Text("The old address stops working at once. Apps that use it need the new one; what they already loaded keeps working.")
            }
        }
    }

    /// "link" or "rotate". Quiet: the answer is a secret and stays out of the output pane.
    private func load(_ what: String) async {
        working = true; error = nil
        let (code, out) = await m.runCLI(["sub", target.server, what, target.device], quiet: true)
        working = false
        if code == 0, let a = Subscription.address(in: out) { address = a; copied = false }
        else if Int(code) == Subscription.noLinks { address = nil; error = Subscription.noLinksText(target.device, target.server) }
        else { error = m.toolError(target.server, out) }
    }

    private func copy(_ a: String) {
        Outside.copy(a)
        copied = true
    }

    /// vpn-sync sub push: this device's servers here, in the address it has on another server.
    private func push(to other: String) async {
        working = true; pushed = nil; error = nil
        let (code, out) = await m.cli(["sub", target.server, "push", target.device, other], label: String(localized: "Adding \(target.server)'s servers to the address on \(other)…"))
        working = false
        if code == 0 { pushed = String(localized: "The address of \(target.device) on \(other) now has \(target.server)'s servers too.") }
        else if code != -2 { error = m.toolError(target.server, out) }
    }
}
