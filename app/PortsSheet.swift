// Change Ports: move OpenVPN (port, TCP or UDP), WireGuard and Reality to other ports with
// `vpn-sync ports set`, turn OpenVPN's second port on or off (`vpn-sync ports fallback`), and choose the
// site Reality looks like (with the sites the server tried, CoverSiteSheet) and its second way in, XHTTP (`vpn-sync reality`).
// On Lightsail, Hetzner, DigitalOcean and Vultr it also opens the new port in the provider's firewall and closes the old one.
import SwiftUI

struct PortsTarget: Identifiable { let server: String; var id: String { server } }

struct ChangePortsSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String

    @State private var ovpnPort = ""
    @State private var ovpnProto = "tcp"
    @State private var wgPort = ""
    @State private var realityPort = ""
    @State private var site = ""
    @State private var siteNow: String?          // nil: not read yet, or older server tools
    @State private var xhOn = false
    @State private var xhPort = "8448"
    @State private var fbOn = false
    @State private var fbPort = ""
    @State private var fbProto = "udp"
    @State private var loaded = false
    @State private var finding = false
    @State private var working = false
    @State private var error: String?
    @State private var done: [String] = []
    /// At a provider: its firewall is left as it is (vpn-sync ports set --no-firewall)
    @State private var ownFirewall = false
    /// The second OpenVPN port changes on the server and not in the profiles (vpn-sync ports fallback … --no-profiles)
    @State private var serverOnly = false

    private var ports: [ServerPort] { m.watchers[server]?.ports ?? [] }
    private func current(_ vpn: String) -> ServerPort? { ports.first { $0.vpn == vpn } }
    private var hasOVPN: Bool { current("openvpn") != nil }
    private var hasWG: Bool { current("wireguard") != nil }
    private var hasReality: Bool { current("reality") != nil }
    /// Reality's XHTTP port: the server reports it after the first.
    private var xhttp: ServerPort? { ports.filter { $0.vpn == "reality" }.dropFirst().first }
    private var realityChanged: Bool { current("reality").map { $0.port != valid(realityPort) } ?? false }
    private var siteChanged: Bool { hasReality && siteNow != nil && siteTyped != siteNow }
    private var siteTyped: String { site.trimmingCharacters(in: .whitespaces).lowercased() }
    private var xhChanged: Bool {
        guard hasReality else { return false }
        guard let x = xhttp else { return xhOn }
        return !xhOn || x.port != valid(xhPort)
    }
    /// OpenVPN's second listener: the server reports it after the first.
    private var fallback: ServerPort? { ports.filter { $0.vpn == "openvpn" }.dropFirst().first }
    private var fbChanged: Bool {
        guard let f = fallback else { return fbOn }
        return !fbOn || f.port != valid(fbPort) || f.proto != fbProto
    }
    private var anyChange: Bool { ovpnChanged || wgChanged || fbChanged || realityChanged || siteChanged || xhChanged }
    /// The provider whose firewall VPN Sync changes (Lightsail, Hetzner, DigitalOcean, Vultr), when there is one
    private var provider: CloudProvider? { m.provider(server) }
    private var firewallNote: String {
        guard let p = provider, !ownFirewall else { return String(localized: "Allow the new port in your provider's firewall before you change it.") }
        return p == .lightsail
            ? String(localized: "VPN Sync opens the new port in the Lightsail firewall first and closes the old one afterwards. The Lightsail key needs the port permissions (Settings → Cloud shows the policy).")
            : String(localized: "VPN Sync opens the new port in the \(p.label) firewall first and closes the old one afterwards. When that firewall guards other servers too, it asks first.")
    }

    private var ovpnChanged: Bool {
        guard let c = current("openvpn") else { return false }
        return c.port != valid(ovpnPort) || c.proto != ovpnProto
    }
    private var wgChanged: Bool {
        guard let c = current("wireguard") else { return false }
        return c.port != valid(wgPort)
    }

    private func valid(_ s: String) -> Int? { Int(s).flatMap { (1...65535).contains($0) ? $0 : nil } }
    /// The port as the server takes it: "08443" and "+8443" are 8443.
    private func arg(_ s: String) -> String { valid(s).map(String.init) ?? s }

    /// Why the ports as typed can't be used, or nil.
    private var problem: String? {
        if hasOVPN && valid(ovpnPort) == nil { return String(localized: "OpenVPN port must be 1–65535.") }
        if hasWG && valid(wgPort) == nil { return String(localized: "WireGuard port must be 1–65535.") }
        let ssh = Set(ports.filter { $0.vpn == "ssh" || $0.vpn == "ssh2" }.map(\.port))
        if hasOVPN, let p = valid(ovpnPort) {
            if ovpnProto == "tcp" && ssh.contains(p) { return String(localized: "TCP \(String(p)) is SSH's port.") }
        }
        if fbOn {
            guard let p = valid(fbPort) else { return String(localized: "The second OpenVPN port must be 1–65535.") }
            if fbProto == ovpnProto && p == valid(ovpnPort) { return String(localized: "The second port can't be the same as the first.") }
            if fbProto == "tcp" && ssh.contains(p) { return String(localized: "TCP \(String(p)) is SSH's port.") }
            if fbProto == "udp" && hasWG && valid(wgPort) == p { return String(localized: "OpenVPN and WireGuard can't both use UDP \(String(p)).") }
        }
        if hasWG, let p = valid(wgPort) {
            if hasOVPN && ovpnProto == "udp" && valid(ovpnPort) == p { return String(localized: "OpenVPN and WireGuard can't both use UDP \(String(p)).") }
        }
        if hasReality {
            guard let p = valid(realityPort) else { return String(localized: "Reality's port must be 1–65535.") }
            if ssh.contains(p) { return String(localized: "TCP \(String(p)) is SSH's port.") }
            if hasOVPN && ovpnProto == "tcp" && valid(ovpnPort) == p || fbOn && fbProto == "tcp" && valid(fbPort) == p { return String(localized: "OpenVPN and Reality can't both use TCP \(String(p)).") }
            if siteNow != nil, siteTyped.range(of: #"^[a-z0-9.-]+\.[a-z]{2,}$"#, options: .regularExpression) == nil { return String(localized: "The site must be a host name like www.microsoft.com.") }
            if xhOn {
                guard let x = valid(xhPort) else { return String(localized: "XHTTP's port must be 1–65535.") }
                if x == p { return String(localized: "XHTTP needs a port of its own.") }
                if ssh.contains(x) { return String(localized: "TCP \(String(x)) is SSH's port.") }
                if hasOVPN && ovpnProto == "tcp" && valid(ovpnPort) == x || fbOn && fbProto == "tcp" && valid(fbPort) == x { return String(localized: "OpenVPN and Reality can't both use TCP \(String(x)).") }
            }
        }
        return nil
    }

    /// Devices with a profile for a VPN whose port changes: they lose the connection until updated.
    private var affected: [String] {
        m.devices.filter { (ovpnChanged && $0.ovpn != nil) || (wgChanged && $0.wg != nil) || ((realityChanged || siteChanged) && $0.reality != nil) }.map(\.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Change Ports").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Moves a VPN on \(server) to another port: its settings, its firewall rule on the server and every device's profile.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if ports.isEmpty {
                Text(m.monitoring ? String(localized: "Waiting for \(server) to report its ports…") : String(localized: "Turn on Live to read \(server)'s ports first."))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if let c = current("openvpn") {
                        FormRow(label: "OpenVPN", hint: "Now \(c.proto.uppercased()) \(String(c.port)).") {
                            HStack {
                                TextField("Port", text: $ovpnPort).textFieldStyle(.roundedBorder).frame(width: 90)
                                Picker("", selection: $ovpnProto) {
                                    Text("TCP").tag("tcp"); Text("UDP").tag("udp")
                                }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 120)
                            }
                        }
                    }
                    if hasOVPN {
                        FormRow(label: "Second port", hint: "Every OpenVPN profile also gets this port, so a client can try it when the first one doesn't answer. Profiles from before keep working.") {
                            HStack {
                                Toggle("", isOn: $fbOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
                                    .onChange(of: fbOn) { if fbOn && fbPort.isEmpty { fbProto = ovpnProto == "tcp" ? "udp" : "tcp"; fbPort = fbProto == "udp" ? "1194" : current("reality")?.port == 443 ? "8443" : "443" } }
                                if fbOn {
                                    TextField("Port", text: $fbPort).textFieldStyle(.roundedBorder).frame(width: 90)
                                    Picker("", selection: $fbProto) { Text("TCP").tag("tcp"); Text("UDP").tag("udp") }
                                        .pickerStyle(.segmented).labelsHidden().frame(width: 120)
                                }
                            }
                        }
                    }
                    if let c = current("wireguard") {
                        FormRow(label: "WireGuard", hint: "Now UDP \(String(c.port)). WireGuard always uses UDP.") {
                            TextField("Port", text: $wgPort).textFieldStyle(.roundedBorder).frame(width: 90)
                        }
                    }
                    if let c = current("reality") {
                        FormRow(label: "Reality", hint: "Now TCP \(String(c.port)). Reality always uses TCP.") {
                            TextField("Port", text: $realityPort).textFieldStyle(.roundedBorder).frame(width: 90)
                        }
                        if siteNow != nil {
                            FormRow(label: "Looks like", hint: "The site Reality looks like to a network. The server checks that it can be used (TLS 1.3 and HTTP/2).") {
                                HStack {
                                    TextField("www.microsoft.com", text: $site).textFieldStyle(.roundedBorder).frame(minWidth: 140, maxWidth: 220)
                                    Button("Find a Better Site…") { finding = true }.fixedSize()
                                }
                            }
                            FormRow(label: "XHTTP", hint: "A second Reality link for every device, over HTTP requests instead of one long connection, for networks that cut the first. It needs an app that knows XHTTP.") {
                                HStack {
                                    Toggle("", isOn: $xhOn).labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityLabel("XHTTP")
                                    if xhOn { TextField("Port", text: $xhPort).textFieldStyle(.roundedBorder).frame(width: 90) }
                                }
                            }
                        }
                    }
                }
                .disabled(working)

                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }

                VStack(alignment: .leading, spacing: 6) {
                    if ovpnChanged || wgChanged || realityChanged || siteChanged {
                        let n = affected.count
                        let names = affected.prefix(5).joined(separator: listSep) + (n > 5 ? "…" : "")
                        Label(n == 0 ? String(localized: "Devices on this VPN disconnect until they get their new profile.")
                              : n == 1 ? String(localized: "1 device (\(names)) disconnects until it gets its new profile: VPN Sync updates the Desktop folder and OpenVPN Connect; phones and TVs need the new QR code or file.")
                              : String(localized: "\(n) devices (\(names)) disconnect until they get their new profile: VPN Sync updates the Desktop folder and OpenVPN Connect; phones and TVs need the new QR code or file."),
                              lucide: "circle-alert", size: 13)
                    }
                    if hasReality, let p = valid(realityPort), p != 443 {
                        Label(String(localized: "Reality imitates an ordinary HTTPS site, and those are on TCP 443. On another port a server is blocked much more easily; move OpenVPN to UDP 1194 if it has TCP 443."),
                              lucide: "shield-off", size: 13)
                    }
                    if siteNow != nil, CoverSite.isApple(siteTyped) {
                        Label(String(localized: "Servers that look like one of Apple's sites are blocked much more easily. Find a Better Site… shows others."), lucide: "shield-off", size: 13)
                    }
                    if (ovpnChanged && current("openvpn")?.port == 443) || (wgChanged && current("wireguard")?.port == 443) {
                        Label(String(localized: "Port 443 is the one ordinary web traffic uses, which makes it harder to block. Moving away from it can make the VPN easier to block."),
                              lucide: "shield-off", size: 13)
                    }
                    Label(firewallNote, lucide: "shield", size: 13)
                    if let p = provider {
                        Toggle(p == .lightsail ? String(localized: "Leave the Lightsail firewall to me") : String(localized: "Leave the \(p.label) firewall to me"), isOn: $ownFirewall)
                            .toggleStyle(.checkbox).disabled(working)
                    }
                    if fbChanged {
                        Toggle("Change the second port on the server only, not in the profiles", isOn: $serverOnly).toggleStyle(.checkbox).disabled(working)
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
                .labelStyle(TightLabel())
                .fixedSize(horizontal: false, vertical: true)
            }

            if working || !m.opLog.isEmpty && (error != nil || !done.isEmpty) { OutputView(text: m.opLog, height: 170) }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if !done.isEmpty {
                // (also after a failure: what changed before it stays changed)
                Text(done.joined(separator: " ")).font(.callout).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if working { ProgressView().controlSize(.small); Text("Changing… about a minute").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(done.isEmpty ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                if done.isEmpty {
                    Button("Change Ports", action: apply)
                        .keyboardShortcut(.defaultAction)
                        .glassButton(prominent: true)
                        .disabled(working || ports.isEmpty || problem != nil || !anyChange)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .glassSheet()
        .onAppear(perform: load)
        .task { await loadSite() }
        .sheet(isPresented: $finding) { CoverSiteSheet(server: server) { siteNow = $0; site = $0 } }
        .onChange(of: ports) { if !loaded { load() } }
    }

    private func load() {
        guard !ports.isEmpty, !loaded else { return }
        if let c = current("openvpn") { ovpnPort = String(c.port); ovpnProto = c.proto }
        if let c = current("wireguard") { wgPort = String(c.port) }
        if let f = fallback { fbOn = true; fbPort = String(f.port); fbProto = f.proto }
        // (test hook, for a screenshot without typing)
        else if let p = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_SECOND"] { fbOn = true; fbPort = p }
        if let c = current("reality") { realityPort = String(c.port) }
        if let x = xhttp { xhOn = true; xhPort = String(x.port) }
        loaded = true
    }

    private func loadSite() async {
        guard m.upkeep(server)?.toolsState != .older else { return }
        let (code, out) = await m.runCLI(["reality", server, "status"], quiet: true)
        let f = out.split(separator: "\n").last { $0.hasPrefix("REALITY\ton\t") }?.components(separatedBy: "\t") ?? []
        guard code == 0, f.count >= 4, siteNow == nil else { return }
        siteNow = f[3]; site = f[3]
    }

    private func apply() {
        guard problem == nil, !working else { return }
        working = true; error = nil
        var steps: [[String]] = []
        // (what moves away first: its port may be the next one's)
        if xhChanged, !xhOn { steps.append(["reality", server, "xhttp", "off"]) }
        if realityChanged { steps.append(["ports", "set", server, "reality", arg(realityPort)]) }
        if ovpnChanged { steps.append(["ports", "set", server, "openvpn", arg(ovpnPort), ovpnProto]) }
        if wgChanged { steps.append(["ports", "set", server, "wireguard", arg(wgPort)]) }
        if fbChanged {
            if fallback != nil { steps.append(["ports", "fallback", server, "off"]) }
            if fbOn { steps.append(["ports", "fallback", server, "on", fbProto, arg(fbPort)]) }
            // (only the server: the profiles keep what they have, to be changed with a later sync)
            if serverOnly { steps = steps.map { $0.prefix(2) == ["ports", "fallback"] ? $0 + ["--no-profiles"] : $0 } }
        }
        if ownFirewall { steps = steps.map { $0.prefix(2) == ["ports", "set"] ? $0 + ["--no-firewall"] : $0 } }
        if siteChanged { steps.append(["reality", server, "site", siteTyped]) }
        if xhChanged, xhOn { steps.append(["reality", server, "xhttp", "on", arg(xhPort)]) }
        Task {
            var log = ""
            for args in steps {
                let label = args[0] == "reality" ? String(localized: "Changing Reality on \(server)…") : args[1] == "fallback"
                    ? (args[3] == "on" ? String(localized: "Adding OpenVPN's second port on \(server)…") : String(localized: "Removing OpenVPN's second port on \(server)…"))
                    : String(localized: "Changing \(portLabel(args[3]))'s port on \(server)…")
                let (code, out) = await m.cli(args, label: label)
                log += out
                if code != 0 {
                    let why = out.split(separator: "\n").last { $0.hasPrefix("vpn-sync: ") }
                        .map { String($0.dropFirst("vpn-sync: ".count)) } ?? lastLines(out, 1)
                    error = why.contains("lightsail:") || why.contains("Lightsail")
                        ? String(localized: "\(why) Settings → Cloud shows the policy the key needs.")
                        : why
                    break
                }
                let kv = parseKV(out)
                if let c = kv["CHANGED"]?.split(separator: " "), c.count == 3 {
                    done.append(String(localized: "\(portLabel(String(c[0]))) now uses \(c[1].uppercased()) \(String(c[2]))."))
                }
                if let s = kv["SITE"] { done.append(String(localized: "Reality looks like \(s) now.")) }
                if let x = kv["XHTTP"] { done.append(x == "off" ? String(localized: "XHTTP is off.") : String(localized: "Every device has a second Reality link, over XHTTP (TCP \(x)).")) }
                if let f = kv["FALLBACK"] {
                    let x = f.split(separator: " ")
                    done.append(x.count == 2 ? String(localized: "OpenVPN also listens on \(x[0].uppercased()) \(String(x[1])) now.") : String(localized: "OpenVPN's second port is off."))
                }
            }
            m.opLog = log
            working = false
            m.restartWatcher(server)
            if m.server == server { await m.check() }
            if !done.isEmpty { m.notices = done + [String(localized: "Give each device its new profile from the Desktop folder or QR code.")] }
        }
    }
}
