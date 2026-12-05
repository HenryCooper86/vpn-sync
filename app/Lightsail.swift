// Stopping and starting Lightsail servers (vpn-sync aws state | stop | start). Needs a key that
// may call lightsail:StopInstance and lightsail:StartInstance (Settings → Lightsail). Stopping also
// closes the server's VPN ports in the Lightsail firewall and starting opens them again (SSH stays
// open), which needs GetInstancePortStates, OpenInstancePublicPorts and CloseInstancePublicPorts,
// the same as Change Ports. A server without a static IP comes back with a new address: VPN Sync
// looks it up and resyncs.
import SwiftUI
import os

/// The Mac and the iPhone read the same instance state (shared/LightsailAPI.swift).
typealias InstanceState = LightsailInstance

extension Model {
    func isLightsail(_ s: String) -> Bool { !(configValue("LIGHTSAIL_REGION", server: s) ?? "").isEmpty }

    /// Asks Lightsail whether the instance is running (quietly; nil without a key or on error).
    @discardableResult
    func refreshInstanceState(_ s: String) async -> InstanceState? {
        guard isLightsail(s) else { return nil }
        let (code, out) = await runCLI(["aws", "state", s], quiet: true)
        guard code == 0, servers.contains(s) else { return nil }      // (renamed or removed meanwhile)
        let kv = parseKV(out)
        guard let st = kv["STATE"] else { return nil }
        let state = InstanceState(state: st, ip: kv["IP"], staticIP: kv["STATIC_IP"] == "yes")
        instanceStates[s] = state
        return state
    }

    /// Lightsail says it runs at the address it had: one that doesn't answer hasn't moved.
    func runsAtSameAddress(_ s: String) -> Bool {
        guard let st = instanceStates[s], st.isRunning, let ip = st.ip else { return false }
        let last = try? String(contentsOf: configDir.appendingPathComponent("\(s).last-ip"), encoding: .utf8)
        return last?.trimmingCharacters(in: .whitespacesAndNewlines) == ip
    }

    /// Stops and starts a server that doesn't answer, through Lightsail. The firewall is left as it is.
    func restartInstance(_ s: String) async {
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

    /// What `aws stop` / `aws start` did in the Lightsail firewall, as notices.
    private func portNotices(_ out: String, start: Bool) -> [String] {
        let kv = parseKV(out)
        var n: [String] = []
        if let c = kv["PORTS_CLOSED"] { n.append(String(localized: "Its VPN ports are closed in the Lightsail firewall until it starts again: \(c). SSH stays open.")) }
        if let o = kv["PORTS_OPENED"] { n.append(String(localized: "Its VPN ports are open again in the Lightsail firewall: \(o).")) }
        if let f = kv["PORTS_FAILED"] {
            Log.lightsail.error("the firewall of a server couldn't be changed on \(start ? "start" : "stop", privacy: .public): \(f, privacy: .public)")
            n.append(start ? String(localized: "Couldn't open \(f) in the Lightsail firewall. Open them on the instance's Networking tab, or check the key's policy in Settings → Lightsail.")
                           : String(localized: "Couldn't close \(f) in the Lightsail firewall. Check the key's policy in Settings → Lightsail."))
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

    /// Stops or starts a Lightsail server. Starting waits until it's running and reachable again,
    /// then resyncs (a new IP is found and the profiles updated) and reconnects live monitoring.
    func powerServer(_ s: String, start: Bool, keepPorts: Bool = false) async {
        if start {
            instanceStates[s] = InstanceState(state: "pending", ip: nil, staticIP: instanceStates[s]?.staticIP ?? false)
            let (code, out) = await cli(["aws", "start", s, "--wait"] + (keepPorts ? ["--keep-ports"] : []), label: String(localized: "Starting \(s)…"))
            guard code == 0 else {
                Log.lightsail.error("start of \(s, privacy: .private) failed, exit \(code, privacy: .public)")
                setFailed(code, String(localized: "Start failed: \(lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: ""))"))
                await refreshInstanceState(s)
                return
            }
            await refreshInstanceState(s)
            let fw = portNotices(out, start: true)
            notices = [String(localized: "\(s) is running again. Waiting for it to finish booting…")] + fw
            // the VPNs need a minute after the instance reports running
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
        } else {
            let (code, out) = await cli(["aws", "stop", s], label: String(localized: "Stopping \(s)…"))
            guard code == 0 else {
                Log.lightsail.error("stop of \(s, privacy: .private) failed, exit \(code, privacy: .public)")
                setFailed(code, String(localized: "Stop failed: \(lastLines(out, 2).replacingOccurrences(of: "vpn-sync: ", with: ""))"))
                return
            }
            instanceStates[s] = InstanceState(state: "stopping", ip: nil, staticIP: instanceStates[s]?.staticIP ?? false)
            notices = [String(localized: "\(s) is stopping. Every device is disconnected until you start it again.")] + portNotices(out, start: false)
            // follow it until Lightsail says stopped
            Task { @MainActor in
                for _ in 0..<24 {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if let st = await self.refreshInstanceState(s), st.state == "stopped" { break }
                }
            }
        }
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
                    Text(st.state == "pending" ? "It's booting; live monitoring reconnects when it's ready."
                         : "The Lightsail instance isn't running, so no device can connect.")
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
