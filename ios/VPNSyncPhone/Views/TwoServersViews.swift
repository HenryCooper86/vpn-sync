// Two Servers in a Row, from a device's page: it goes in through one server and comes out of another, so that neither
// knows both who it is and what it visits. The same as the Mac's sheet. What it does is in Model/TwoServersCare.swift.
import SwiftUI

struct TwoServersPage: View {
    @EnvironmentObject var store: Store
    let server: String
    let device: String
    @ObservedObject var live: ServerLive
    /// Closes the device's sheet, and reads its profiles again after a change.
    var done: () -> Void
    var changed: () -> Void

    @StateObject private var care = TwoServersCare()
    @State private var entry = ""
    @State private var exit = ""
    @State private var stopping = false
    @State private var sending: Sending?

    private struct Sending: Identifiable { let id: String }

    private var servers: [String] {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "oneServer") { return [server] }          // (test hook, for screenshots)
        #endif
        return store.servers.map(\.name)
    }
    private var way: TwoServers.Way? { care.two?.way(device) }
    /// What's picked is what the device has already.
    private var isOn: Bool { way.map { $0.entry == entry && $0.exit == exit } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("In through one, out through the other").font(.subheadline).foregroundStyle(.secondary).padding(.top, -10)
                if servers.count < 2 { alone } else if care.two != nil, !entry.isEmpty { choices } else { asking }
            }
            .padding(16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Backdrop())
        // (at the foot of the screen, as the drawing has it)
        .safeAreaInset(edge: .bottom) { if servers.count > 1, care.two != nil, !entry.isEmpty { foot } }
        .navigationTitle("Two Servers")
        .navigationBarTitleDisplayMode(.large)
        .navigationBarBackButtonHidden(care.working)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { done() }.disabled(care.working) } }
        .interactiveDismissDisabled(care.working)
        .task {
            guard servers.count > 1 else { return }
            // (whether it has connected, as it happens)
            while !Task.isCancelled {
                await care.load(server, store)
                if care.two != nil, entry.isEmpty { pick() }
                try? await Task.sleep(for: .seconds(15))
            }
        }
        #if DEBUG
        .task {   // test hook: -twoStart YES sets it up, -twoStop YES goes back to one server
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if UserDefaults.standard.bool(forKey: "twoStart") { care.start(device, entry: entry, exit: exit, store) { ok in changed(); if ok { sending = Sending(id: exit) } } }
            if UserDefaults.standard.bool(forKey: "twoStop") { care.stop(device, store) { changed(); pick() } }
        }
        #endif
        .sheet(item: $sending) { s in SendProfileSheet(server: s.id, device: device, title: live.title(device)) }
    }

    private func pick() {
        entry = way?.entry ?? server
        exit = way?.exit ?? TwoServers.suggested(server, among: servers, country: { _ in nil }) ?? ""
    }

    private var alone: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("This needs a second server").font(.body.weight(.semibold))
                Text("One lets the device in, the other lets it out. A server in another country helps most.").font(.subheadline).foregroundStyle(.secondary)
                Text("Add the other one in VPN Sync on the Mac.").font(.subheadline).foregroundStyle(.secondary).padding(.top, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.orange.opacity(0.14)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var asking: some View {
        if let n = care.note {
            VStack(alignment: .leading, spacing: 12) {
                Text(n).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { Task { await care.load(server, store); if care.two != nil { pick() } } }.font(.subheadline.weight(.semibold))
            }
            .card(20)
        } else {
            HStack(spacing: 8) { ProgressView(); Text("Asking \(server)…").foregroundStyle(.secondary) }.card(20)
        }
    }

    @ViewBuilder private var choices: some View {
        route
        VStack(spacing: 0) {
            picker("In through", entry, servers) { entry = $0; if exit == $0 || exit.isEmpty { exit = TwoServers.suggested($0, among: servers, country: { _ in nil }) ?? "" } }
            Rectangle().fill(Dusk.rim).frame(height: 1)
            picker("Out through", exit, servers.filter { $0 != entry }) { exit = $0 }
        }
        .card(18, padding: 0)
        if let f = care.failed { Text(f).font(.subheadline).foregroundStyle(.red).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true) }
        if let n = care.said { Text(n).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true) }
        if isOn {
            Button { stopping = true } label: { Text("Use One Server…").font(.body.weight(.semibold)).foregroundStyle(Dusk.ink).frame(maxWidth: .infinity) }
                .card(18, padding: 14)
                .disabled(care.working)
                .confirmationDialog("Back to one server?", isPresented: $stopping, titleVisibility: .visible) {
                    Button("Use One Server") { care.stop(device, store) { changed(); pick() } }
                } message: { Text("The profile that leads through both stops working. The device's other profiles go on as they are.") }
        }
    }

    /// The way a device's packets take, from the device to the websites.
    private var route: some View {
        let broken = isOn && way.map { $0.broken || $0.state == .unknown } == true
        let line = !isOn ? Dusk.track : broken ? Color.orange : Palette.online
        return VStack(alignment: .leading, spacing: 0) {
            stop(live.kind(device).symbol, live.title(device), String(localized: "On WireGuard"), line, then: true)
            stop("server.rack", entry, String(localized: "Knows your address, not the sites"), line, then: true)
            stop("server.rack", exit, String(localized: "Knows the sites, not your address"), line, then: true)
            stop("globe", String(localized: "Websites"), String(localized: "See \(exit)'s address"), line, then: false)
        }
        .card(20)
    }

    private func stop(_ symbol: String, _ title: String, _ about: String, _ color: Color, then: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium)).foregroundStyle(Dusk.ink)
                .frame(width: 46, height: 46)
                .background(Circle().fill(Dusk.track))
                .overlay(Circle().strokeBorder(color, lineWidth: 2))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.semibold))
                Text(about).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 3).padding(.bottom, then ? 18 : 0)
            Spacer(minLength: 0)
        }
        // (the line down to the next one, as long as the words beside it)
        .background(alignment: .topLeading) {
            if then { Rectangle().fill(color).frame(width: 3).padding(.top, 46).padding(.leading, 21.5) }
        }
        .accessibilityElement(children: .combine)
    }

    private func picker(_ title: LocalizedStringKey, _ picked: String, _ from: [String], _ set: @escaping (String) -> Void) -> some View {
        HStack {
            Text(title).font(.body.weight(.semibold))
            Spacer(minLength: 10)
            Menu {
                ForEach(from, id: \.self) { s in Button { set(s) } label: { if s == picked { Label(s, systemImage: "checkmark") } else { Text(s) } } }
            } label: {
                HStack(spacing: 6) {
                    Text(picked).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .font(.body.weight(.semibold)).foregroundStyle(Dusk.ink)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Dusk.track))
            }
            .disabled(care.working)
            .accessibilityLabel(Text(title)).accessibilityValue(picked)
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
    }

    private var foot: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if care.working { ProgressView().controlSize(.small); Text("Working on \(entry)…") }
                else if isOn, let way { Text(way.say()).foregroundStyle(way.broken ? Color.orange : .secondary) }
                else { Text("The device needs this new profile once.") }
            }
            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button {
                if isOn, way?.broken != true { sending = Sending(id: exit) }
                else {
                    let send = !isOn, out = exit
                    care.start(device, entry: entry, exit: exit, store) { ok in changed(); if ok && send { sending = Sending(id: out) } }
                }
            } label: {
                Group {
                    if isOn, way?.broken == true { Text("Set Up Again") }
                    else { Label("Send Setup Link", systemImage: "link") }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(MainButtonStyle()).controlSize(.large).disabled(care.working || exit.isEmpty)
            Text("A little slower, and the data counts on both servers.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 640).padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity).background(.ultraThinMaterial)
    }
}
