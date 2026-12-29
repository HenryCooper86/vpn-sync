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
    /// What the server has: the picker goes back to it when saving fails.
    @State private var savedRouting = "china-direct"
    @State private var loadedRouting = false
    @State private var savingRouting = false
    @State private var noticeSheet = false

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
                HStack(spacing: 8) {
                    Text("A message on every device's page").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Message…") { noticeSheet = true }.controlSize(.small).disabled(working)
                        .help("What the pages of all devices on \(server) say at the top, and where they can ask you")
                }
            }
            if let p = state?.certificateProblem() { Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(12)
        .glassPanel(14)
        .task(id: server) { await load() }
        .sheet(isPresented: $noticeSheet) { NoticeSheet(server: server).environmentObject(m) }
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
                Text("The server makes a Let's Encrypt account, which accepts their terms (letsencrypt.org/repository), and gets a certificate for its IP address. It needs TCP 80 and 8446: on Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud and Huawei Cloud they're opened for you, elsewhere allow them in the provider's firewall first.")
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
                if ["china-direct", "global", "streaming"].contains(v) { savedRouting = v; routing = v }
            }
            loadedRouting = true
        }
    }

    private func saveRouting() async {
        let s = server, what = routing
        guard what != savedRouting else { return }       // (the picker put back after a failure, or read from the server)
        savingRouting = true
        let (code, out) = await m.runCLI(["sub", s, "routing", what], quiet: true)
        savingRouting = false
        guard s == server else { return }
        if code == 0 { savedRouting = what; error = nil }
        else { error = m.toolError(s, out); routing = savedRouting }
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
    /// The device's own page (vpn-sub page). Its secret doesn't open the VPN.
    @State private var page: String?
    @State private var copiedPage = false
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
                HStack(spacing: 8) {
                    Text("Its own page shows what it used and has left.").font(.caption).foregroundStyle(.secondary)
                    Button("Open") { if let page, let u = URL(string: page) { Outside.open(u) } }.disabled(page == nil).accessibilityLabel("Open the device's page")
                    Button(copiedPage ? "Copied" : "Copy Link") { if let page { Outside.copy(page); copiedPage = true } }.disabled(page == nil).accessibilityLabel("Copy the link to the device's page")
                }
                .controlSize(.small)
                .help("A page for whoever uses the device: today, this month, its limit and last day. The link opens the page, not the VPN.")
                Text(Subscription.secret).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                let others = m.servers.filter { $0 != target.server }
                if !others.isEmpty {
                    Menu("Add These Servers to Its Address on…") {
                        ForEach(others, id: \.self) { s in Button(s) { alertAction = .push(s) } }
                    }
                    .menuInk().fixedSize().disabled(working || m.busy)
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
        if code == 0, let a = Subscription.address(in: out) {
            address = a; copied = false; page = nil; copiedPage = false
            // (a new address has a new page)
            let (rc, text) = await m.runCLI(["sub", target.server, "page", target.device], quiet: true)
            if rc == 0 { page = Subscription.page(in: text) }
        }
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

/// What the owner tells everyone on their devices' pages: a message, for how long, and where to ask.
struct NoticeSheet: View {
    @EnvironmentObject var m: Model
    let server: String
    @State private var was: PageNotice?
    @State private var text = ""
    @State private var days = 0
    @State private var contact = ""
    @State private var error: String?

    private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var contactFits: Bool { contact.trimmingCharacters(in: .whitespaces).isEmpty || PageNotice.contact(contact) != nil }

    var body: some View {
        SettingSheet(title: String(localized: "Message on \(server)'s Pages"), about: PageNotice.about,
                     clear: (was?.text ?? "").isEmpty ? nil : ("Remove Message", { await change(["sub", server, "notice", "clear"]) }),
                     canSave: was != nil && contactFits && clean.count <= PageNotice.longest, save: save) {
            VStack(alignment: .leading, spacing: 6) {
                TextEditor(text: $text).font(.body).frame(height: 96).scrollContentBackground(.hidden)
                    .padding(6).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("Message")
                if clean.count > PageNotice.longest { Text("Up to \(PageNotice.longest) characters; this is \(clean.count).").font(.caption).foregroundStyle(.red) }
                HStack {
                    Text("Show it")
                    Picker("Show it", selection: $days) {
                        Text("until I remove it").tag(0); Text("for a day").tag(1); Text("for 3 days").tag(3); Text("for a week").tag(7); Text("for 30 days").tag(30)
                    }.menuInk()
                    .labelsHidden().fixedSize()
                    if let u = was?.until { Text("(now until \(u.formatted(date: .abbreviated, time: .shortened)))").font(.caption).foregroundStyle(.secondary) }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Where they can ask you")
                TextField("https://t.me/you or you@example.com", text: $contact).textFieldStyle(.roundedBorder).accessibilityLabel("Contact")
                Text(contactFits ? "A link at the foot of every page. Leave it empty for none." : "A web address (https://) or a mail address.")
                    .font(.caption).foregroundStyle(contactFits ? Color.secondary : .red)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .task {
            let (code, out) = await m.runCLI(["sub", server, "notice", "--raw"], quiet: true)
            guard code == 0 else { error = m.toolError(server, out); return }
            let n = PageNotice.parse(out)
            text = n.text; contact = n.contact; was = n
        }
    }

    private func change(_ args: [String]) async -> String? {
        let (code, out) = await m.cli(args, label: String(localized: "Saving the message…"))
        return code == 0 ? nil : m.toolError(server, out)
    }

    /// Only what changed: a message saved again would count as new, from today.
    private func save() async -> String? {
        guard let was else { return nil }
        if clean != was.text || (days > 0 && !clean.isEmpty) {
            let args = clean.isEmpty ? ["sub", server, "notice", "clear"] : ["sub", server, "notice", "set", clean] + (days > 0 ? ["--days", "\(days)"] : [])
            if let e = await change(args) { return e }
            self.was?.text = clean
        }
        let c = contact.trimmingCharacters(in: .whitespaces).isEmpty ? "" : PageNotice.contact(contact) ?? ""
        if c != was.contact { return await change(c.isEmpty ? ["sub", server, "contact", "clear"] : ["sub", server, "contact", c]) }
        return nil
    }
}
