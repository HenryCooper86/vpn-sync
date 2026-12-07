// Settings → Alerts: alerts each server sends by itself (vpn-notify on the server), also while this
// Mac is off. The address and its secrets go to the server over stdin and SSH, aren't kept on this
// Mac, and can't be read back: to change them, set them up again.
import SwiftUI

/// What a server says about its alerts: "NOTIFY on <kind> <label> <last sent> <last error>", then a
/// "WATCH <name> up|down …" for each server it watches and "HEARTBEAT <host> <last ok> <last error>".
struct ServerAlerts: Equatable {
    var kind = ""                 // ntfy, telegram, webhook; empty: off
    var sent: Date?
    var error: String?
    var watching: Set<String> = []
    var heartbeat: String?        // the host it fetches, never the whole address
    var heartbeatError: String?

    static func parse(_ out: String) -> ServerAlerts? {
        var found: ServerAlerts?
        var watching = Set<String>(), beat: String?, beatError: String?
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            switch f.first {
            case "NOTIFY" where found == nil:
                let t = Double(f[safe: 4] ?? "") ?? 0
                found = f[safe: 1] == "on" ? ServerAlerts(kind: f[safe: 2] ?? "", sent: t > 0 ? Date(timeIntervalSince1970: t) : nil,
                                                          error: f[safe: 5].flatMap { $0 == "-" || $0.isEmpty ? nil : $0 }) : ServerAlerts()
            case "WATCH": if let n = f[safe: 1] { watching.insert(n) }
            case "HEARTBEAT":
                beat = f[safe: 1]; beatError = f[safe: 3].flatMap { $0 == "-" || $0.isEmpty ? nil : $0 }
            default: break
            }
        }
        found?.watching = watching; found?.heartbeat = beat; found?.heartbeatError = beatError
        return found
    }
    var kindName: String {
        switch kind {
        case "ntfy": "ntfy"
        case "telegram": "Telegram"
        default: String(localized: "Webhook")
        }
    }
}

struct AlertsSettings: View {
    @EnvironmentObject var m: Model
    @State private var server = ""
    @State private var state: ServerAlerts?
    @State private var kind = "ntfy"
    @State private var address = ""
    @State private var token = ""
    @State private var chat = ""
    @State private var beat = ""
    @State private var working = false
    @State private var confirmOff = false
    @State private var message: (text: String, ok: Bool)?

    private var ready: Bool {
        switch kind {
        case "telegram": !token.isEmpty && !chat.isEmpty
        default: address.hasPrefix("https://")
        }
    }

    /// The other servers this one can watch: one that is reached through a jump server is on a private network, which only that one sees.
    private var others: [String] {
        m.servers.filter { $0 != server && ["", server].contains(configValue("JUMP", server: $0) ?? "") }
    }

    var body: some View {
        Form {
            Section {
                Text("A server can message you by itself, also while this Mac and your iPhone are off: when a VPN stops working, the server restarts or gets a new IP, memory or disk passes 90%, or a device reaches its limit or last day.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("The messages name the server and the device, and go through the service you choose. Off until you set it up.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Server", selection: $server) { ForEach(m.servers, id: \.self) { Text($0).tag($0) } }
                    .disabled(working)
                status
            }
            Section(state?.kind.isEmpty == false ? "Replace" : "Set up") {
                Picker("Send with", selection: $kind) {
                    Text("ntfy").tag("ntfy"); Text("Telegram").tag("telegram"); Text("Webhook").tag("webhook")
                }
                switch kind {
                case "ntfy":
                    TextField("Address", text: $address, prompt: Text(verbatim: "https://ntfy.sh/your-topic"))
                    SecureField("Access token (if it needs one)", text: $token, prompt: Text(verbatim: "••••••••"))
                    Text("Install the ntfy app and subscribe to a topic with a name nobody can guess: anyone who knows it can read it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                case "telegram":
                    SecureField("Bot token", text: $token, prompt: Text(verbatim: "••••••••"))
                    TextField("Chat ID", text: $chat, prompt: Text(verbatim: "123456789"))
                    Text("Make a bot with @BotFather and send it a message first, or it can't write to you.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                default:
                    TextField("Address", text: $address, prompt: Text(verbatim: "https://"))
                    Text("Gets a POST with JSON. Slack and Discord webhook addresses work.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("Kept on the server, readable by root.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save and Send a Test") { Task { await save() } }
                        .glassButton(prominent: true)
                        .disabled(working || !ready || server.isEmpty)
                }
            }
            if state?.kind.isEmpty == false, !others.isEmpty {
                Section("Other servers") {
                    Text("\(server) can check every minute whether another server still answers, and tell you through its own alerts when it doesn't for 3 checks in a row, and when it does again. A server that hangs or loses its network can't tell you itself.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(others, id: \.self) { other in
                        Toggle("Also tell me when \(other) stops answering", isOn: Binding(get: { state?.watching.contains(other) == true },
                                                                                          set: { on in Task { await watch(other, on) } }))
                            .disabled(working)
                    }
                }
            }
            if let state {
                Section("Heartbeat") {
                    Text("\(server) fetches an address every 5 minutes. A service such as healthchecks.io, or an Uptime Kuma push monitor, tells you when the pings stop, also when \(server) is down. This works without alerts being set up.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let host = state.heartbeat {
                        LabeledContent("Sending to", value: host)
                        if let e = state.heartbeatError {
                            Text("The last heartbeat couldn't be sent: \(e)").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    TextField("Heartbeat address", text: $beat, prompt: Text(verbatim: "https://hc-ping.com/…"))
                    HStack {
                        Text("Kept on the server, readable by root.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if state.heartbeat != nil { Button("Stop Heartbeat", role: .destructive) { Task { await stopBeat() } }.disabled(working) }
                        Button(state.heartbeat == nil ? "Start Heartbeat" : "Replace Heartbeat") { Task { await startBeat() } }
                            .glassButton(prominent: true)
                            .disabled(working || !beat.hasPrefix("https://") || server.isEmpty)
                    }
                }
            }
            if let message {
                Text(message.text).font(.callout).foregroundStyle(message.ok ? Color.green : .red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(height: 640)
        .onAppear { if server.isEmpty { server = m.server } }
        .onChange(of: kind) { token = ""; message = nil }
        .task(id: server) { message = nil; state = nil; beat = ""; await load() }
        .alert("Turn off alerts from \(server)?", isPresented: $confirmOff) {
            Button("Turn Off", role: .destructive) { Task { await off() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The server forgets the address. To turn them on again, enter it again.") }
    }

    @ViewBuilder private var status: some View {
        if let state {
            if state.kind.isEmpty {
                Text("Off").foregroundStyle(.secondary)
            } else {
                LabeledContent("On", value: state.kindName)
                if let e = state.error {
                    Text("The last message couldn't be sent: \(e)").font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Send a Test") { Task { await test() } }.disabled(working)
                    Button("Turn Off", role: .destructive) { confirmOff = true }.disabled(working)
                }
            }
        } else if working {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking \(server)…").foregroundStyle(.secondary) }
        }
    }

    private func reason(_ out: String) -> String { lastLines(out, 1).replacingOccurrences(of: "vpn-sync: ", with: "") }

    private func load() async {
        let s = server
        guard !s.isEmpty else { working = false; return }
        working = true
        let (_, out) = await m.runCLI(["alerts", s, "status"], quiet: true)
        guard s == server else { return }         // another server was picked meanwhile
        working = false
        state = ServerAlerts.parse(out)
        if state == nil { message = (reason(out), false) }
    }

    private func save() async {
        working = true; message = nil
        let s = server
        let lang = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh-Hans" : "en"
        func one(_ t: String) -> String {
            t.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined()
        }
        let lines = kind == "telegram" ? [one(token), one(chat)] : kind == "ntfy" ? [one(address), one(token)] : [one(address)]
        let (code, out) = await m.runCLI(["alerts", s, "set", kind, "--lang", lang], input: lines.joined(separator: "\n") + "\n", quiet: true)
        working = false
        guard code == 0 else { message = (reason(out), false); return }
        token = ""; address = ""; chat = ""
        await test()
        await load()
    }

    private func test() async {
        working = true; message = nil
        let (code, out) = await m.runCLI(["alerts", server, "test"], quiet: true)
        working = false
        message = code == 0 ? (String(localized: "Sent a test. If it doesn't arrive, check the address."), true) : (reason(out), false)
    }

    private func watch(_ other: String, _ on: Bool) async {
        working = true; message = nil
        let (code, out) = await m.runCLI(["alerts", server, on ? "watch" : "unwatch", other], quiet: true)
        working = false
        if code != 0 { message = (reason(out), false) }
        await load()
    }

    private func startBeat() async {
        working = true; message = nil
        let (code, out) = await m.runCLI(["alerts", server, "heartbeat"], input: beat.trimmingCharacters(in: .whitespacesAndNewlines) + "\n", quiet: true)
        working = false
        guard code == 0 else { message = (reason(out), false); return }
        beat = ""
        await load()
    }

    private func stopBeat() async {
        working = true; message = nil
        let (code, out) = await m.runCLI(["alerts", server, "heartbeat", "off"], quiet: true)
        working = false
        if code != 0 { message = (reason(out), false) }
        await load()
    }

    private func off() async {
        working = true
        let (code, out) = await m.runCLI(["alerts", server, "off"], quiet: true)
        working = false
        if code != 0 { message = (reason(out), false) }
        await load()
    }
}
