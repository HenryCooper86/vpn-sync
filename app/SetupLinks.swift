// One-time setup links (vpn-sync sub <server> invite): a page with a device's profiles, QR codes and what
// to install, that can be opened once. The address is a secret: it's read quietly and kept only while shown.
import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

/// A QR code of some text.
func qrImage(_ s: String, size: CGFloat = 260) -> NSImage? {
    let f = CIFilter.qrCodeGenerator()
    f.message = Data(s.utf8); f.correctionLevel = "M"
    guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
          let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
}

struct SetupLinkSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    let device: String

    /// A link that's out: when it ends, and when it was opened.
    private struct Invite: Equatable { var ends: Date; var opened: Date? }

    @State private var on: Bool?
    @State private var hours = 24
    @State private var invite: Invite?
    @State private var link: String?
    @State private var working = false
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            Text("One-Time Setup Link").font(.system(.headline, design: .rounded))
            DeviceTitle(name: device, label: m.deviceLabel(device, server: server), size: 24, weight: .bold)
            Text(SetupLink.about).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if on == true { body_ }
            if let error { Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            if on != true {
                SubscriptionSwitch(server: server) { st in
                    on = st?.on ?? false
                    if on == true { Task { await readInvites() } }
                }
                if on == false { Text("Setup links need subscriptions: the page uses their certificate.").font(.caption).foregroundStyle(.secondary) }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(working)
        }
        .padding(24)
        .frame(width: 500)
        .glassSheet()
    }

    @ViewBuilder private var body_: some View {
        if let link {
            if let img = qrImage(link, size: 220) {
                Image(nsImage: img).interpolation(.none).resizable().frame(width: 220, height: 220)
                    .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(8).glassPanel(22)
                    .accessibilityLabel("QR code of the setup link")
            }
            Text(link).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 420)
            Button { copy(link) } label: { Label(copied ? String(localized: "Copied") : String(localized: "Copy Link"), lucide: "copy", size: 12) }
                .glassButton(prominent: true)
        }
        if let i = invite {
            HStack(spacing: 10) {
                Text(i.opened.map { String(localized: "Opened \($0.formatted(.relative(presentation: .named))). It stays for 15 minutes.") }
                     ?? String(localized: "Not opened yet. It ends \(i.ends.formatted(date: .abbreviated, time: .shortened))."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Take Back") { Task { await takeBack() } }.disabled(working)
                    .help("The link stops working at once")
            }
            .padding(12).glassPanel(14)
        }
        HStack(spacing: 10) {
            Picker("Can be opened for", selection: $hours) {
                Text("1 hour").tag(1); Text("24 hours").tag(24); Text("3 days").tag(72); Text("7 days").tag(168)
            }
            .fixedSize()
            if working { ProgressView().controlSize(.small) }
            Spacer()
            Button(invite == nil ? "Make Link" : "Make a New One") { Task { await make() } }
                .glassButton(prominent: link == nil).disabled(working)
        }
        if invite != nil, link == nil {
            Text("The link itself is only shown when it's made. A new one replaces it.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func readInvites() async {
        let (code, out) = await m.runCLI(["sub", server, "invites"], quiet: true)
        guard code == 0 else { error = m.toolError(server, out); return }
        invite = out.split(separator: "\n").compactMap { l -> Invite? in
            let f = l.components(separatedBy: "\t")
            guard f.count >= 3, f[0].hasSuffix("INVITE"), f[1] == device, let e = TimeInterval(f[2]) else { return nil }
            let o = TimeInterval(f[safe: 3] ?? "") ?? 0
            return Invite(ends: Date(timeIntervalSince1970: e), opened: o > 0 ? Date(timeIntervalSince1970: o) : nil)
        }.last
        if invite == nil { link = nil }
    }

    /// Quiet: the answer is a secret and stays out of the output pane.
    private func make() async {
        working = true; error = nil
        let (code, out) = await m.runCLI(["sub", server, "invite", device, "--hours", String(hours)], quiet: true)
        working = false
        guard code == 0, let a = SetupLink.address(in: out) else {
            error = m.toolError(server, out)
            await keepError { await readInvites() }
            return
        }
        link = a; copied = false
        invite = Invite(ends: Date().addingTimeInterval(Double(hours) * 3600), opened: nil)
    }

    private func takeBack() async {
        working = true; error = nil
        let (code, out) = await m.cli(["sub", server, "uninvite", device], label: String(localized: "Taking back \(device)'s setup link…"))
        working = false
        if code == 0 { invite = nil; link = nil } else { error = m.toolError(server, out) }
    }

    private func keepError(_ f: () async -> Void) async { let e = error; await f(); error = e ?? error }

    private func copy(_ a: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(a, forType: .string)
        copied = true
    }
}
