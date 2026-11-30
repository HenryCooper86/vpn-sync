// Subscriptions (vpn-sync sub): turned on and off per server, and each device's address with its QR
// code. The address is a secret: it's read quietly (not into the output pane) and kept only while shown.
import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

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
        return (nil, subscriptionError(s, out))
    }

    func subscriptionError(_ s: String, _ out: String) -> String {
        out.contains("can't serve subscriptions yet")
            ? String(localized: "\(s)'s server tools are older than this. Run Set Up for \(s) once (it keeps everything), then try again.")
            : lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "").replacingOccurrences(of: "vpn-sub: ", with: "")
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
    @State private var confirmOn = false
    @State private var confirmOff = false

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
                    if state.on { Button("Turn Off…") { confirmOff = true }.disabled(m.busy) }
                    else { Button("Turn On…") { confirmOn = true }.glassButton(prominent: true).disabled(m.busy) }
                }
            }
            if let p = state?.certificateProblem() { Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(12)
        .glassPanel(14)
        .task(id: server) { await load() }
        .alert("Turn on subscriptions for \(server)?", isPresented: $confirmOn) {
            Button("Accept and Turn On") { Task { await turn(on: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The server makes a Let's Encrypt account, which accepts their terms (letsencrypt.org/repository), and gets a certificate for its IP address. It needs TCP 80 and 8446: on Lightsail they're opened for you, elsewhere allow them in the provider's firewall first.")
        }
        .alert("Turn off subscriptions for \(server)?", isPresented: $confirmOff) {
            Button("Turn Off", role: .destructive) { Task { await turn(on: false) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Every subscription address on \(server) stops working. Turning them on again makes new ones. The devices' links and profiles stay.") }
    }

    private func load() async {
        let s = server
        let r = await m.subscription(s)
        guard s == server, !working else { return }
        state = r.state; error = r.state == nil ? r.why : nil
        changed(state)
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
            error = why ?? m.subscriptionError(s, out)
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
    @State private var copied = false
    @State private var confirmNew = false

    var body: some View {
        VStack(spacing: 14) {
            Text("Subscription Address").font(.system(.headline, design: .rounded))
            Text(target.device).font(.system(size: 24, weight: .bold, design: .rounded))
            if let address {
                if let img = qr(address) {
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
                    Button("New Address…") { confirmNew = true }.disabled(working)
                }
                Text(Subscription.secret).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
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
        .alert("Make a new address for \(target.device)?", isPresented: $confirmNew) {
            Button("Make New Address", role: .destructive) { Task { await load("rotate") } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The old address stops working at once. Apps that use it need the new one; what they already loaded keeps working.") }
    }

    /// "link" or "rotate". Quiet: the answer is a secret and stays out of the output pane.
    private func load(_ what: String) async {
        working = true; error = nil
        let (code, out) = await m.runCLI(["sub", target.server, what, target.device], quiet: true)
        working = false
        if code == 0, let a = Subscription.address(in: out) { address = a; copied = false }
        else if Int(code) == Subscription.noLinks { address = nil; error = Subscription.noLinksText(target.device, target.server) }
        else { error = m.subscriptionError(target.server, out) }
    }

    private func copy(_ a: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(a, forType: .string)
        copied = true
    }

    private func qr(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8); f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: 260, height: 260))
    }
}
