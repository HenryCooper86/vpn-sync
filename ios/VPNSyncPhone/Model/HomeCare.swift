// Reach Home on a server's page (vpn-home): something at home that's always on calls the server, and what's shared
// there is reached through the VPN. The same as the Mac's Reach Home sheet. Kept by the page, not by its sheet.
import SwiftUI

@MainActor
final class HomeCare: ObservableObject {
    @Published private(set) var home: ServerHome?
    /// The server couldn't be read.
    @Published private(set) var note: String?
    /// The command or the router's settings, while home hasn't connected. It holds home's key: kept here only.
    @Published private(set) var code: String?
    /// What is changing: a thing's address, "scan", "who", "setup" or "off".
    @Published private(set) var busy: String?
    /// What the last change said when it didn't work.
    @Published var failed: String?
    /// What became of home's port in the provider's firewall, after it was set up or turned off.
    @Published private(set) var said: String?

    private var changes = 0

    private func ask(_ c: HomeCommand, _ server: String, _ store: Store) async throws -> String {
        let w = c.words
        return try await store.newTool(server, "vpn-home", w.command, w.args.joined(separator: " "), timeout: c.timeout)
    }

    func load(_ server: String, _ store: Store) async {
        guard busy == nil else { return }
        let n = changes          // (something changed while this was read: what was read is from before)
        do {
            guard let h = ServerHome.parse(try await ask(.status, server, store)) else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
            guard n == changes, busy == nil else { return }
            note = nil
            if h.state == .on { said = nil }          // (home got through: nothing to open)
            if h != home { withAnimation(.snappy) { home = h } }
            if h.state != .waiting { code = nil }
            else if h.way != .mac, code == nil {
                let c = ServerHome.code(try await ask(.code, server, store))
                if n == changes, !c.isEmpty { code = c }
            }
        } catch { if !Task.isCancelled, n == changes { note = error.localizedDescription } }
    }

    /// While home hasn't connected yet the server is asked every few seconds; afterwards once in a while.
    func watch(_ server: String, _ store: Store) async {
        while !Task.isCancelled, let s = home?.state, s != .off {
            try? await Task.sleep(for: .seconds(s == .waiting ? 5 : 30))
            guard !Task.isCancelled else { return }
            await load(server, store)
        }
    }

    /// Sharing a thing: its switch moves at once, and back when the server didn't do it.
    func share(_ thing: ServerHome.Thing, on: Bool, name: String? = nil, _ server: String, _ store: Store) {
        change(thing.address, .share(address: thing.address, on: on, name: name), server, store)
    }

    func setWho(_ key: String, _ on: Bool, _ server: String, _ store: Store) {
        guard let h = home, busy == nil else { return }
        let now = on ? h.who.filter { $0 != key } + [key] : h.who.filter { $0 != key }
        home?.who = now
        change("who", .who(now), server, store, was: h)
    }

    /// The UDP port home calls, when this change is one that opens or closes it.
    private func port(for command: HomeCommand, _ server: String, _ store: Store) async -> Int? {
        switch command {
        case .setupLinux, .setupRouter, .off: break
        default: return nil
        }
        guard !store.demo, let out = try? await store.tool(server, "/usr/local/sbin/vpn-status", timeout: 30) else { return nil }
        return PortStep.homePort(out)
    }

    func change(_ what: String, _ command: HomeCommand, _ server: String, _ store: Store, was: ServerHome? = nil) {
        guard busy == nil else { return }
        busy = what; failed = nil; changes += 1
        let before = was ?? home
        if command.movesPort { said = nil }
        store.change { [self] in
            var why: String?
            // (its port is gone from the list once it's off: read before)
            var port: Int?
            if case .off = command { port = await self.port(for: command, server, store) }
            do {
                let out = try await ask(command, server, store)
                guard let h = ServerHome.parse(out) else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
                if case .setupLinux = command { code = ServerHome.code(out) }
                if case .setupRouter = command { code = ServerHome.code(out) }
                if h.state == .off || h.state == .on { code = nil }
                note = nil
                withAnimation(.snappy) { home = h }
            } catch {
                why = ServerHome.refusal(error.localizedDescription) ?? error.localizedDescription
                if let before { home = before }
                // (with its answer lost it may be done all the same: what is, is read again)
                if answerLost(error) { await store.waitForTools(server, seconds: 120) }
            }
            if why != nil { busy = nil; await load(server, store); busy = what }
            // (by what the server says now: a change whose answer was lost may be done all the same)
            if command.movesPort, let h = home {
                if h.state != .off { port = await self.port(for: command, server, store) }
                said = await store.follow(PortStep.home(command, off: h.state == .off, port: port), vpn: "home", server)
            }
            busy = nil
            if why != nil { failed = why }
        }
    }
}
