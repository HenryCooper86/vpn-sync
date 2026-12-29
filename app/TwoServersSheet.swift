// Two Servers in a Row, in a device's menu: it goes in through one server and comes out of another (vpn-sync two-servers), so
// that neither knows both who it is and what it visits.
import SwiftUI

struct TwoServersSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var t
    let server: String
    let device: String

    @State private var two: TwoServers?
    @State private var error: String?               // the server couldn't be read
    @State private var needsTools = false
    @State private var entry = ""
    @State private var exit = ""
    @State private var working = false
    @State private var failed: String?
    @State private var stopping = false
    @State private var sending: Sending?

    private struct Sending: Identifiable { let server: String; var id: String { server } }

    private var way: TwoServers.Way? { two?.way(device) }
    /// What's picked is what the device has already.
    private var isOn: Bool { way.map { $0.entry == entry && $0.exit == exit } ?? false }
    private var near: String? { Self.country(entry).flatMap { $0 == Self.country(exit) ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Two Servers in a Row").font(.system(size: 20, weight: .bold, design: .rounded))
                Text(m.fullTitle(device, server: server)).font(.callout).foregroundStyle(.secondary)
            }
            if m.servers.count < 2 { alone } else if two != nil { choices } else { asking }
        }
        .padding(24)
        .frame(width: 600)
        .glassSheet()
        .task { if m.servers.count > 1 { await load() } }
        .sheet(item: $sending) { SetupLinkSheet(server: $0.server, device: device).environmentObject(m) }
        .confirmationDialog("Back to one server?", isPresented: $stopping) {
            Button("Use One Server") { stop() }
        } message: { Text("The profile that leads through both stops working. The device's other profiles go on as they are.") }
    }

    private var alone: some View {
        VStack(alignment: .leading, spacing: 16) {
            notice("This needs a second server", "One lets the device in, the other lets it out. A server in another country helps most.") { EmptyView() }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction); Button("Create a Server Elsewhere") { create() }.glassButton(prominent: true).keyboardShortcut(.defaultAction) }
        }
    }

    private var asking: some View {
        VStack(spacing: 12) {
            if let error {
                Text(error).font(.callout).foregroundStyle(needsTools ? Color.secondary : .red).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Done") { dismiss() }
                    if needsTools { Button("Set Up…") { dismiss(); m.installServer = server }.glassButton(prominent: true) }
                    else { Button("Try Again") { Task { await load() } }.glassButton(prominent: true) }
                }
            } else { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking \(server)…").foregroundStyle(.secondary) } }
        }
        .padding(24).frame(maxWidth: .infinity, minHeight: 300).glassPanel(16)
    }

    /// On, and nothing gets through as it is, or nobody can say.
    private var stuck: Bool { isOn && (way?.broken == true || way?.state == .unknown) }

    @ViewBuilder private var choices: some View {
        HStack(spacing: 10) {
            picker("In through", $entry, m.servers)
            picker("Out through", $exit, m.servers.filter { $0 != entry })
        }
        .onChange(of: entry) { _, now in if exit == now || exit.isEmpty { exit = TwoServers.suggested(now, among: m.servers, country: Self.country) ?? "" } }
        HStack(alignment: .top, spacing: 0) {
            RouteStop(m.deviceKind(device, server: server).icon, m.deviceTitle(device, server: server), "WireGuard", isOn, width: 118, broken: stuck)
            RouteLine(on: isOn, broken: stuck)
            RouteStop("server", entry, String(localized: "the way in"), isOn, width: 104, broken: stuck)
            RouteLine(on: isOn, broken: stuck)
            RouteStop("server", exit, String(localized: "the way out"), isOn, width: 104, broken: stuck)
            RouteLine(on: isOn, broken: stuck)
            RouteStop("globe", String(localized: "Websites"), String(localized: "see \(exit)"), isOn, width: 104, broken: stuck)
        }
        .padding(.horizontal, 8).padding(.vertical, 17).glassPanel(16)
        if let near {
            notice("Both servers are in the same country", "Websites still see the same country: \(countryName(near)). A server in another one helps much more.") {
                Button("Create a Server Elsewhere") { create() }.disabled(working)
            }
        }
        VStack(spacing: 0) {
            fact("user", "\(entry) knows your address, not the sites", "It passes sealed packets on and can't open them.")
            Hairline()
            fact("globe", "\(exit) knows the sites, not your address", "All it sees of you is \(entry).")
            Hairline()
            fact("clock", "A little slower", "Every page takes the longer way, and the data counts on both servers.")
        }
        .glassPanel(16)
        if let failed { Text(failed).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        HStack(spacing: 10) {
            Group {
                if isOn, let way { Text(way.say()).foregroundStyle(way.broken ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)) }
                else { Text("The device needs this new profile once.").foregroundStyle(.secondary) }
            }
            .font(.caption).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if working { ProgressView().controlSize(.small) }
            if isOn { Button("Use One Server…") { stopping = true }.disabled(working) }
            Button(isOn ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            if isOn, way?.broken == true { Button("Set Up Again") { start(send: false) }.glassButton(prominent: true).keyboardShortcut(.defaultAction).disabled(working) }
            else {
                Button { if isOn { sending = Sending(server: exit) } else { start(send: true) } } label: { Label("Send Setup Link", lucide: "link", size: 13) }
                    .glassButton(prominent: true).keyboardShortcut(.defaultAction).disabled(working || exit.isEmpty)
            }
        }
    }

    private func picker(_ title: LocalizedStringKey, _ pick: Binding<String>, _ from: [String]) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            Menu(pick.wrappedValue) { ForEach(from, id: \.self) { s in Button(s) { pick.wrappedValue = s } } }
                .pillMenu().disabled(working).accessibilityLabel(Text(title)).accessibilityValue(pick.wrappedValue)
        }
        .padding(.leading, 15).padding(.trailing, 11).padding(.vertical, 9).glassPanel(14)
    }

    private func fact(_ icon: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            LucideIcon(icon, size: 17).foregroundStyle(Color.brandInk)
                .frame(width: 34, height: 34).background(t.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }

    private func notice<B: View>(_ title: LocalizedStringKey, _ text: LocalizedStringKey, @ViewBuilder button: () -> B) -> some View {
        HStack(alignment: .top, spacing: 12) {
            LucideIcon("triangle-alert", size: 17).foregroundStyle(.orange).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                button().padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Where a server is, by its address.
    private static func country(_ s: String) -> String? {
        guard let ip = try? String(contentsOf: configDir.appendingPathComponent("\(s).last-ip"), encoding: .utf8) else { return nil }
        return GeoDB.shared.country(ip.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func create() { dismiss(); m.showProvision = true }

    private func load() async {
        error = nil; needsTools = false
        let (rc, out) = await m.runCLI(["two-servers", server, "status"], quiet: true)
        guard rc == 0 else { needsTools = out.contains("tools are too old"); error = m.toolError(server, out); return }
        two = TwoServers.parse(out, server: server)
        entry = way?.entry ?? server
        exit = way?.exit ?? TwoServers.suggested(server, among: m.servers, country: Self.country) ?? ""
    }

    /// Where it's turned off: this server when it's the way out (the way in may be gone, or not know of it any more), else the way in.
    private func holder(_ way: TwoServers.Way) -> String { way.exit == server ? server : way.entry }

    private func start(send: Bool) {
        guard !working else { return }
        working = true; failed = nil
        let way = way, entry = entry, exit = exit
        Task {
            // (in through another one until now: that one lets go of it first)
            if let way, way.entry != entry || way.exit != exit {
                #if VPNSYNC_TUNNEL
                let (rc, out) = await m.twoServersOff(device, out: way.exit) { await m.runCLI(["two-servers", holder(way), "off", device], quiet: true) }
                #else
                let (rc, out) = await m.runCLI(["two-servers", holder(way), "off", device], quiet: true)
                #endif
                guard rc == 0 else { working = false; failed = m.toolError(holder(way), out); return }
            }
            let (rc, out) = await m.runCLI(["two-servers", entry, "on", device, exit], quiet: true)
            working = false
            guard rc == 0 else { failed = m.toolError(out.contains("on \(exit)") || out.contains("\(exit) can't") ? exit : entry, out); return }
            let new = TwoServers.parse(out, server: entry)
            withAnimation(.snappy) { two = new }
            if send { sending = Sending(server: exit) }
        }
    }

    private func stop() {
        guard !working, let way else { return }
        working = true; failed = nil
        Task {
            #if VPNSYNC_TUNNEL
            let (rc, out) = await m.twoServersOff(device, out: way.exit) { await m.runCLI(["two-servers", holder(way), "off", device], quiet: true) }
            #else
            let (rc, out) = await m.runCLI(["two-servers", holder(way), "off", device], quiet: true)
            #endif
            working = false
            if rc == 0 { withAnimation(.snappy) { two = TwoServers(ways: two?.ways.filter { $0.device != device } ?? []) } } else { failed = m.toolError(holder(way), out) }
        }
    }
}
