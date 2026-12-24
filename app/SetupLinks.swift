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

    @State private var on: Bool?
    @State private var hours = 24
    @State private var invite: SetupLink.Invite?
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
            }.menuInk()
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
        invite = SetupLink.invite(in: out, for: device)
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
        invite = SetupLink.Invite(ends: Date().addingTimeInterval(Double(hours) * 3600), opened: nil)
    }

    private func takeBack() async {
        working = true; error = nil
        let (code, out) = await m.cli(["sub", server, "uninvite", device], label: String(localized: "Taking back \(device)'s setup link…"))
        working = false
        if code == 0 { invite = nil; link = nil } else { error = m.toolError(server, out) }
    }

    private func keepError(_ f: () async -> Void) async { let e = error; await f(); error = e ?? error }

    private func copy(_ a: String) {
        Outside.copy(a)
        copied = true
    }
}

/// One-tap temporary guest pass: creates a device, sets its last day and optional data cap,
/// and makes a 24-hour one-time setup link (or shows its WireGuard QR code if subscriptions are off).
struct GuestPassSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var label = ""
    @State private var days = 7
    @State private var capGB = 10
    @State private var working = false
    @State private var stepText = ""
    @State private var error: String?
    @State private var createdName: String?
    @State private var setupLink: String?
    @State private var copied = false

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nameProblem: String? {
        if cleanName.isEmpty { return nil }
        if cleanName.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}$"#, options: .regularExpression) == nil {
            return String(localized: "Use 1–15 letters, numbers, - or _, not starting with -.")
        }
        if m.allDeviceNames.contains(where: { $0.lowercased() == cleanName.lowercased() }) {
            return String(localized: "\(cleanName) already exists.")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Guest Pass").font(.system(size: 22, weight: .bold, design: .rounded))
            if let created = createdName {
                readyView(created)
            } else {
                formView
            }
        }
        .padding(24)
        .frame(width: 460)
        .glassSheet()
        .onAppear {
            if name.isEmpty { name = GuestPass.nextName(existing: Array(m.allDeviceNames)) }
        }
    }

    @ViewBuilder private var formView: some View {
        Text("Creates a temporary device on \(m.server) with an automatic last day, optional data limit, and a one-time setup link to share.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Device name").font(.callout).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                TextField("guest-1", text: $name).textFieldStyle(.roundedBorder)
            }
            if let p = nameProblem { Text(p).font(.caption).foregroundStyle(.red) }
            HStack {
                Text("Label").font(.callout).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                TextField("Optional, e.g. Visitor's iPhone", text: $label).textFieldStyle(.roundedBorder)
            }
            HStack {
                Text("Duration").font(.callout).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                Picker("Duration", selection: $days) {
                    Text("Today").tag(0); Text("3 days").tag(3); Text("7 days").tag(7); Text("30 days").tag(30)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            HStack {
                Text("Data cap").font(.callout).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                Picker("Data cap", selection: $capGB) {
                    Text("None").tag(0); Text("5 GB").tag(5); Text("10 GB").tag(10); Text("25 GB").tag(25); Text("50 GB").tag(50)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
        }
        Text("Pauses automatically at midnight after \(ServerDay.label(GuestPass.lastDay(days: days)))\(capGB > 0 ? String(localized: " or at \(capGB) GB") : "").")
            .font(.caption).foregroundStyle(.secondary)
        if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        HStack {
            if working { ProgressView().controlSize(.small); Text(stepText).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            Button("Create Guest Pass") { Task { await create() } }
                .keyboardShortcut(.defaultAction).glassButton(prominent: true)
                .disabled(working || cleanName.isEmpty || nameProblem != nil || m.busy)
        }
    }

    @ViewBuilder private func readyView(_ device: String) -> some View {
        VStack(spacing: 12) {
            Label("\(device) is ready", lucide: "circle-check", size: 15)
                .font(.headline).foregroundStyle(.green)
            Text("Expires after \(ServerDay.label(GuestPass.lastDay(days: days)))\(capGB > 0 ? String(localized: " · \(capGB) GB cap") : "").")
                .font(.callout).foregroundStyle(.secondary)
            if let link = setupLink {
                if let img = qrImage(link, size: 200) {
                    Image(nsImage: img).interpolation(.none).resizable().frame(width: 200, height: 200)
                        .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(6).glassPanel(20)
                }
                Text(link).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 400)
                Button { Outside.copy(link); copied = true } label: {
                    Label(copied ? String(localized: "Copied") : String(localized: "Copy Setup Link"), lucide: "copy", size: 12)
                }
                .glassButton(prominent: true)
            } else if let dev = m.devices.first(where: { $0.name == device }), let qr = dev.qr, let img = NSImage(contentsOf: qr) {
                Image(nsImage: img).interpolation(.none).resizable().frame(width: 200, height: 200)
                    .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(6).glassPanel(20)
                Text("WireGuard QR code (turn on Subscriptions to generate one-time setup links).")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else {
                Text("Profiles are saved to your Desktop folder.").font(.callout).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center) }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }

    private func create() async {
        guard !working, createdName == nil else { return }    // a double click must not create it twice
        let server = m.server, device = cleanName
        working = true; error = nil
        stepText = String(localized: "Creating \(device)…")
        if let err = await m.changeDevices(adding: true, [device]) {
            working = false; error = err; return
        }
        // marks it a guest pass, so guest auto-cleanup may remove it later; older server tools don't know it: ignored
        _ = await m.runCLI(["guest", server, device], quiet: true)
        stepText = String(localized: "Setting last day…")
        var notes: [String] = []
        if let err = await m.saveExpiry(device, server: server, GuestPass.lastDay(days: days)) { notes.append(err) }
        if capGB > 0 {
            stepText = String(localized: "Setting data cap…")
            let lim = UsageLimit(daily: 0, monthly: Int64(capGB) * 1_073_741_824, pauses: true)
            if let err = await m.saveLimit(device, server: server, lim) { notes.append(err) }
        }
        let text = label
        if let cleaned = ServerText.clean(text), !cleaned.isEmpty {
            _ = await m.runCLI(["label", server, device, ServerText.clean(text) ?? ""], quiet: true)
            await m.refreshUsage(server)
        }
        stepText = String(localized: "Making setup link…")
        let hours = 24
        let (code, out) = await m.runCLI(["sub", server, "invite", device, "--hours", String(hours)], quiet: true)
        if code == 0, let addr = SetupLink.address(in: out) { setupLink = addr }
        working = false
        if !notes.isEmpty { error = notes.joined(separator: " ") }
        createdName = device
    }
}

/// Lost-Device Panic Button: revokes old keys/certs, rotates subscription token, and generates a
/// fresh 24-hour one-time setup link for the replacement device in one step.
struct LostDeviceSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    let device: String

    @State private var working = false
    @State private var stepText = ""
    @State private var done = false
    @State private var newLink: String?
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                LucideIcon("shield-alert", size: 20).foregroundStyle(.red)
                Text("Lost Device: \(m.fullTitle(device, server: server))").font(.system(size: 20, weight: .bold, design: .rounded))
            }
            if done {
                VStack(spacing: 12) {
                    Label("Old keys revoked & new keys ready", lucide: "circle-check", size: 15)
                        .font(.headline).foregroundStyle(.green)
                    Text("The lost device can no longer connect to \(server). Use the new setup link below on the replacement device.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    if let link = newLink {
                        if let img = qrImage(link, size: 200) {
                            Image(nsImage: img).interpolation(.none).resizable().frame(width: 200, height: 200)
                                .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .padding(6).glassPanel(20)
                        }
                        Text(link).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 400)
                        Button { Outside.copy(link); copied = true } label: {
                            Label(copied ? String(localized: "Copied") : String(localized: "Copy New Setup Link"), lucide: "copy", size: 12)
                        }
                        .glassButton(prominent: true)
                    } else {
                        Text("New profiles have been synced to your Desktop folder.").font(.callout).foregroundStyle(.secondary)
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
            } else {
                Text("Immediately revokes \(device)'s OpenVPN certificate, replaces its WireGuard, Reality and add-on keys, rotates its subscription link, and creates a fresh one-time setup link for the replacement device.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("The lost device will be cut off at once and its old profiles will stop working forever.")
                    .font(.caption).foregroundStyle(.red)
                if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    if working { ProgressView().controlSize(.small); Text(stepText).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                    Button("Revoke & Re-issue", role: .destructive) { Task { await execute() } }
                        .glassButton(prominent: true).disabled(working || m.busy)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .glassSheet()
    }

    private func execute() async {
        working = true; error = nil
        stepText = String(localized: "Revoking old keys…")
        let (rc, out) = await m.cli(["rekey", server, device], label: String(localized: "Revoking & re-issuing \(device)…"))
        guard rc == 0 else {
            working = false; error = ([m.toolError(server, out)] + TwoServers.also(out, server)).joined(separator: "\n"); return
        }
        let also = TwoServers.also(out, server).joined(separator: " ")
        stepText = String(localized: "Rotating subscription…")
        _ = await m.runCLI(["sub", server, "rotate", device], quiet: true)
        stepText = String(localized: "Creating new setup link…")
        let hours = 24
        let (ic, iout) = await m.runCLI(["sub", server, "invite", device, "--hours", String(hours)], quiet: true)
        if ic == 0, let addr = SetupLink.address(in: iout) { newLink = addr }
        await m.reloadAsync()
        if !also.isEmpty { error = also }
        working = false
        done = true
    }
}

/// Combines a device's Reality / add-on VPN share links across every synced server into one
/// multi-server list ready to paste into Shadowrocket, Hiddify, Streisand or V2Box.
struct MultiServerLinksSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss

    @State private var loading = true
    @State private var byDevice: [String: [(server: String, links: [String])]] = [:]
    @State private var picked = ""
    @State private var copied = false
    @State private var syncingSub = false
    @State private var syncNote: String?

    private var deviceNames: [String] {
        byDevice.keys.sorted { a, b in
            let ca = byDevice[a]?.count ?? 0, cb = byDevice[b]?.count ?? 0
            if ca != cb { return ca > cb }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }
    private var combined: [String] { GuestPass.combineLinks(byDevice[picked] ?? []) }
    private var serverCount: Int { byDevice[picked]?.count ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Multi-Server Links").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Combines one device's Reality, Hysteria2, Shadowsocks and TUIC links across all of your synced servers so you can import every server in one paste.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading synced server folders…").foregroundStyle(.secondary) }
            } else if deviceNames.isEmpty {
                Text("No Reality or add-on links found in your synced Desktop folders. Sync your servers first.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Text("Device").font(.callout).foregroundStyle(.secondary)
                    Picker("Device", selection: $picked) {
                        ForEach(deviceNames, id: \.self) { n in
                            let c = byDevice[n]?.count ?? 0
                            Text("\(n) (\(c == 1 ? String(localized: "1 server") : String(localized: "\(c) servers")))").tag(n)
                        }
                    }.menuInk()
                    .labelsHidden()
                    Spacer()
                }
                let lines = combined
                Text(String(localized: "\(lines.count) links across \(serverCount == 1 ? String(localized: "1 server") : String(localized: "\(serverCount) servers"))"))
                    .font(.callout.weight(.medium))
                ScrollView {
                    Text(lines.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
                .padding(10)
                .glassPanel(12)
            }
            if let syncNote { Text(syncNote).font(.caption).foregroundStyle(.secondary) }
            HStack {
                if !combined.isEmpty {
                    Button { Outside.copy(combined.joined(separator: "\n")); copied = true } label: {
                        Label(copied ? String(localized: "Copied") : String(localized: "Copy All Links"), lucide: "copy", size: 12)
                    }
                    .glassButton(prominent: true)
                    if serverCount >= 2, !m.server.isEmpty {
                        Button(syncingSub ? String(localized: "Syncing…") : String(localized: "Sync to \(m.server) Live Sub")) {
                            Task { await pushAllToPrimary() }
                        }
                        .glassButton().disabled(syncingSub || m.busy)
                        .help("Pushes \(picked)'s links from every other server into \(m.server)'s auto-updating HTTPS subscription URL.")
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .glassSheet()
        .task { await scan() }
        .onChange(of: picked) { copied = false; syncNote = nil }
    }

    private func pushAllToPrimary() async {
        let other = m.server, device = picked
        let sources = (byDevice[device] ?? []).map(\.server).filter { $0 != other }
        guard !sources.isEmpty else { return }
        syncingSub = true; syncNote = nil
        var pushed = 0
        for s in sources {
            let (code, _) = await m.runCLI(["sub", s, "push", device, other], quiet: true)
            if code == 0 { pushed += 1 }
        }
        syncingSub = false
        syncNote = pushed == sources.count
            ? String(localized: "Synced \(pushed) other server(s) into \(other)'s live subscription for \(device).")
            : String(localized: "Synced \(pushed) of \(sources.count) servers (make sure Subscriptions are enabled on \(other)).")
    }

    private func scan() async {
        let servers = m.servers
        let found = await Task.detached(priority: .userInitiated) { () -> [String: [(server: String, links: [String])]] in
            var result: [String: [(server: String, links: [String])]] = [:]
            for s in servers {
                let state = configDir.appendingPathComponent("\(s).last-ip")
                let ip = (try? String(contentsOf: state, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
                let folder = Model.findFolder(server: s, lastIP: ip)
                let devs = Model.loadDevices(in: folder)
                for d in devs {
                    var urls: [URL] = []
                    if let r = d.reality { urls.append(r) }
                    for l in d.links where l.addon != Device.amnezia { urls.append(l.file) }
                    let lines = urls.flatMap { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init) }
                    if !lines.isEmpty { result[d.name, default: []].append((s, lines)) }
                }
            }
            return result
        }.value
        byDevice = found
        picked = deviceNames.first ?? ""
        loading = false
    }
}
