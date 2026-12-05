// Stopping and starting a server at its provider: on Lightsail with vpn-sync aws state | stop | start (a key that
// may call lightsail:StopInstance and lightsail:StartInstance), on Hetzner, DigitalOcean and Vultr with vpn-sync
// cloud state | stop | start | restart (the provider's token). Both are saved in Settings → Cloud. Stopping also
// closes the VPN ports VPN Sync opened in the provider's firewall and starting opens them again (SSH stays open),
// which on Lightsail needs GetInstancePortStates, OpenInstancePublicPorts and CloseInstancePublicPorts, the same as
// Change Ports. A firewall that guards other servers too is changed only after a question that names them
// (SharedFirewall). A Lightsail server without a static IP comes back with a new address: VPN Sync looks it up and
// resyncs. The other three keep their address.
import SwiftUI
import AppKit
import os

/// The Mac and the iPhone read the same instance state (shared/CloudAPI.swift).
typealias InstanceState = CloudInstance

/// A firewall at a provider that guards other servers too, as vpn-sync names it when it hasn't been told yes:
/// FIREWALL_SHARED=ID<TAB>NAME<TAB>OTHERS (the other servers with commas; "(not on this Mac)" after one that isn't).
struct SharedFirewall: Equatable, Hashable {
    var id: String
    var name: String
    var others: String

    static func parse(_ out: String) -> [SharedFirewall] {
        var seen: [SharedFirewall] = []
        for l in out.split(separator: "\n") where l.hasPrefix("FIREWALL_SHARED=") {
            let f = l.dropFirst("FIREWALL_SHARED=".count).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3 else { continue }
            let s = SharedFirewall(id: f[0], name: f[1], others: f[2])
            if !seen.contains(s) { seen.append(s) }
        }
        return seen
    }
}

extension Model {
    /// The server's provider, from its settings as vpn-sync reads them (PROVIDER and PROVIDER_ID, else Lightsail with a region).
    func provider(_ s: String) -> CloudProvider? {
        CloudProvider.of(provider: configValue("PROVIDER", server: s), id: configValue("PROVIDER_ID", server: s),
                         region: configValue("LIGHTSAIL_REGION", server: s))
    }
    func isLightsail(_ s: String) -> Bool { provider(s) == .lightsail }
    /// "Lightsail", "Hetzner"…, for the texts that say where a server runs.
    func providerLabel(_ s: String) -> String { provider(s)?.label ?? "" }

    /// Asks the provider whether the server is running (quietly; nil without a key or token, or on error).
    @discardableResult
    func refreshInstanceState(_ s: String) async -> InstanceState? {
        guard let p = provider(s) else { return nil }
        let (code, out) = await runCLI(p == .lightsail ? ["aws", "state", s] : ["cloud", "state", s], quiet: true)
        guard code == 0, servers.contains(s) else { return nil }      // (renamed or removed meanwhile)
        let kv = parseKV(out)
        guard let st = kv["STATE"] else { return nil }
        let state = InstanceState(state: st, ip: kv["IP"], staticIP: kv["STATIC_IP"] == "yes")
        instanceStates[s] = state
        return state
    }

    /// The provider says it runs at the address it had: one that doesn't answer hasn't moved.
    func runsAtSameAddress(_ s: String) -> Bool {
        guard let st = instanceStates[s], st.isRunning, let ip = st.ip else { return false }
        let last = try? String(contentsOf: configDir.appendingPathComponent("\(s).last-ip"), encoding: .utf8)
        return last?.trimmingCharacters(in: .whitespacesAndNewlines) == ip
    }

    /// Stops and starts a server that doesn't answer, through its provider. The firewall is left as it is.
    func restartInstance(_ s: String) async {
        guard isLightsail(s) else { await restartElsewhere(s); return }
        let (code, out) = await cli(["aws", "stop", s, "--keep-ports"], label: String(localized: "Restarting \(s)…"))
        guard code == 0 else {
            Log.lightsail.error("restart of \(s, privacy: .private): the stop failed, exit \(code, privacy: .public)")
            setFailed(code, String(localized: "Stop failed: \(lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: ""))"))
            return
        }
        instanceStates[s] = InstanceState(state: "stopping", ip: nil, staticIP: instanceStates[s]?.staticIP ?? false)
        notices = [String(localized: "\(s) is restarting. An overloaded server can take 5 minutes to stop.")]
        for _ in 0..<120 {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard servers.contains(s) else { return }
            if let st = await refreshInstanceState(s) {
                if st.state == "stopped" { await powerServer(s, start: true, keepPorts: true); return }
                if st.isRunning { break }          // someone else started it
            }
        }
        if instanceStates[s]?.isRunning != true {
            Log.lightsail.error("\(s, privacy: .private) was still stopping after 10 minutes")
            notices = [String(localized: "\(s) is still stopping. Start it when it has stopped (Power → Start Server).")]
        }
    }

    /// Hetzner, DigitalOcean, Vultr: vpn-sync cloud restart shuts it down, cuts its power when it hasn't stopped within
    /// 2 minutes, starts it and waits until it runs; then the app finds it again.
    private func restartElsewhere(_ s: String) async {
        instanceStates[s] = InstanceState(state: "stopping", ip: instanceStates[s]?.ip, staticIP: true)
        notices = [String(localized: "\(s) is restarting. An overloaded server can take 5 minutes to stop.")]
        let (code, out) = await cli(["cloud", "restart", s], label: String(localized: "Restarting \(s)…"))
        await refreshInstanceState(s)
        guard code == 0 else {
            Log.lightsail.error("restart of \(s, privacy: .private) at its provider failed, exit \(code, privacy: .public)")
            setFailed(code, String(localized: "Restart failed: \(lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: ""))"))
            return
        }
        await backAgain(s, fw: [])
    }

    /// What a stop or start did in the provider's firewall, as notices.
    private func portNotices(_ s: String, _ out: String, start: Bool) -> [String] {
        let kv = parseKV(out), label = providerLabel(s)
        var n: [String] = []
        if let c = kv["PORTS_CLOSED"] { n.append(String(localized: "Its VPN ports are closed in the \(label) firewall until it starts again: \(c). SSH stays open.")) }
        if let o = kv["PORTS_OPENED"] { n.append(String(localized: "Its VPN ports are open again in the \(label) firewall: \(o).")) }
        for f in SharedFirewall.parse(out) {
            n.append(start ? String(localized: "The \(label) firewall “\(f.name)” guards other servers too (\(f.others)), so VPN Sync didn't open its ports there. Ports → Allow Them in the \(label) Firewall asks first.")
                           : String(localized: "The \(label) firewall “\(f.name)” guards other servers too (\(f.others)), so its ports there were left open."))
        }
        if let f = kv["PORTS_FAILED"] {
            Log.lightsail.error("the firewall of a server couldn't be changed on \(start ? "start" : "stop", privacy: .public): \(f, privacy: .public)")
            if isLightsail(s) {
                n.append(start ? String(localized: "Couldn't open \(f) in the Lightsail firewall. Open them on the instance's Networking tab, or check the key's policy in Settings → Cloud.")
                               : String(localized: "Couldn't close \(f) in the Lightsail firewall. Check the key's policy in Settings → Cloud."))
            } else if SharedFirewall.parse(out).isEmpty {
                n.append(start ? String(localized: "Couldn't open \(f) in the \(label) firewall. Open them in \(label)'s console, or check what the token may do in Settings → Cloud.")
                               : String(localized: "Couldn't close \(f) in the \(label) firewall. Check what the token may do in Settings → Cloud."))
            }
        }
        return n
    }

    /// Gives a Lightsail server a static IP (vpn-sync aws static-ip): its address changes once,
    /// now, then stays across stops and starts. The CLI syncs the new address into the profiles.
    func makeStaticIP(_ s: String) async {
        let (code, out) = await cli(["aws", "static-ip", s], label: String(localized: "Giving \(s) a static IP…"))
        let kv = parseKV(out)
        guard code == 0, let ip = kv["STATIC_IP"] else {
            Log.lightsail.error("static IP for \(s, privacy: .private) failed, exit \(code, privacy: .public)")
            setFailed(code, String(localized: "Static IP failed: \(lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: ""))"))
            return
        }
        await refreshInstanceState(s)
        unreachableNotified.remove(s)
        if s == server { await reloadAsync(); serverIP = lastIP; if !busy { status = .upToDate } }
        restartWatcher(s)
        notices = kv["CHANGED"] == "yes"
            ? [String(localized: "\(s) now has the static IP \(ip), and it stays the same when the server is stopped and started."),
               String(localized: "The profiles on the Desktop use it now. Give every phone and TV its new profile once (QR code or file).")]
            : [String(localized: "\(s) already has the static IP \(ip).")]
    }

    /// Stops or starts a server at its provider. Starting waits until it's running and reachable again,
    /// then resyncs (a new IP is found and the profiles updated) and reconnects live monitoring.
    /// `forAll`: the yes for a firewall that guards other servers too, given in the stop's question (vpn-sync … --yes).
    func powerServer(_ s: String, start: Bool, keepPorts: Bool = false, forAll: Bool = false) async {
        let lightsail = isLightsail(s)
        if start {
            instanceStates[s] = InstanceState(state: "pending", ip: nil, staticIP: instanceStates[s]?.staticIP ?? !lightsail)
            let args = (lightsail ? ["aws", "start", s, "--wait"] : ["cloud", "start", s, "--wait"]) + (keepPorts ? ["--keep-ports"] : [])
            let (code, out) = await cli(args, label: String(localized: "Starting \(s)…"))
            guard code == 0 else {
                Log.lightsail.error("start of \(s, privacy: .private) failed, exit \(code, privacy: .public)")
                setFailed(code, String(localized: "Start failed: \(lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: ""))"))
                await refreshInstanceState(s)
                return
            }
            await refreshInstanceState(s)
            let fw = portNotices(s, out, start: true)
            notices = [String(localized: "\(s) is running again. Waiting for it to finish booting…")] + fw
            await backAgain(s, fw: fw)
        } else {
            let args = (lightsail ? ["aws", "stop", s] : ["cloud", "stop", s]) + (forAll ? ["--yes"] : [])
            let (code, out) = await cli(args, label: String(localized: "Stopping \(s)…"))
            guard code == 0 else {
                Log.lightsail.error("stop of \(s, privacy: .private) failed, exit \(code, privacy: .public)")
                setFailed(code, String(localized: "Stop failed: \(lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: ""))"))
                return
            }
            instanceStates[s] = InstanceState(state: "stopping", ip: nil, staticIP: instanceStates[s]?.staticIP ?? !lightsail)
            notices = [String(localized: "\(s) is stopping. Every device is disconnected until you start it again.")] + portNotices(s, out, start: false)
            // follow it until the provider says stopped
            Task { @MainActor in
                for _ in 0..<24 {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if let st = await self.refreshInstanceState(s), st.state == "stopped" { break }
                }
            }
        }
    }

    /// After a start: waits for the VPNs (a minute after the provider says running), resyncs and says how it went.
    private func backAgain(_ s: String, fw: [String]) async {
        for _ in 0..<18 {
            let (c, _) = await runCLI(["--check", s], quiet: true)
            if c == 0 { break }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
        unreachableNotified.remove(s)
        let back = await recover(s)
        if !back { Log.lightsail.error("\(s, privacy: .private) runs again, but can't be reached yet") }
        notices = [!back ? String(localized: "\(s) is running, but VPN Sync can't reach it yet. It keeps trying; Sync Now tries again.")
            : instanceStates[s]?.staticIP == false
            ? String(localized: "\(s) is back. If its IP changed, the profiles on the Desktop are updated; phones and TVs need them again.")
            : String(localized: "\(s) is back.")] + fw
    }

    /// The question before a change in a provider's firewall that guards other servers too (vpn-sync stopped with exit
    /// 3, or left those ports as they were, and named it). Only a press on its button is a yes; Cancel is the default.
    func askSharedFirewall(_ f: SharedFirewall, server s: String?) async -> Bool {
        let label = s.map(providerLabel) ?? ""
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = String(localized: "The \(label) firewall “\(f.name)” guards other servers too")
        a.informativeText = String(localized: "It also guards \(f.others). The port is opened or closed for them as well. Nothing in this firewall has changed yet: Cancel leaves it as it is.")
        let yes = a.addButton(withTitle: String(localized: "Change It for Them Too"))
        let no = a.addButton(withTitle: String(localized: "Cancel"))
        yes.keyEquivalent = ""; no.keyEquivalent = "\r"
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.keyWindow ?? NSApp.mainWindow {
            return await withCheckedContinuation { c in a.beginSheetModal(for: w) { c.resume(returning: $0 == .alertFirstButtonReturn) } }
        }
        return a.runModal() == .alertFirstButtonReturn
    }
}

/// "Tokyo is stopped" with a Start button, above the device list.
struct StoppedBanner: View {
    @EnvironmentObject var m: Model
    let server: String
    var body: some View {
        if let st = m.instanceStates[server], !st.isRunning {
            HStack(spacing: 12) {
                LucideIcon(st.state == "pending" ? "refresh-cw" : "power", size: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(server) is \(st.label)").font(.callout.weight(.semibold))
                    Text(st.state == "pending" ? String(localized: "It's booting; live monitoring reconnects when it's ready.")
                         : m.isLightsail(server) ? String(localized: "The Lightsail instance isn't running, so no device can connect.")
                         : String(localized: "It isn't running at \(m.providerLabel(server)), so no device can connect."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if st.state == "stopped" {
                    Button("Start Server") { Task { await m.powerServer(server, start: true) } }
                        .glassButton(prominent: true)
                        .disabled(m.busy)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(14)
            .glassPanel(16, tint: .orange)
        }
    }
}
