// Two Servers in a Row, from a device's page (vpn-relay on both): the device goes in through one server, which only
// passes its sealed WireGuard packets on, and comes out of another. The same steps as vpn-sync two-servers, over this
// iPhone's own connections.
import SwiftUI

@MainActor
final class TwoServersCare: ObservableObject {
    @Published private(set) var two: TwoServers?
    /// The server couldn't be read.
    @Published private(set) var note: String?
    @Published private(set) var working = false
    @Published var failed: String?
    /// What else there is to know after a change: the port in the provider's firewall, or what stayed behind.
    @Published private(set) var said: String?

    /// The server whose list `two` is: the way in, after a change.
    private var from: String?
    private var changes = 0

    private struct Failed: LocalizedError { let errorDescription: String? }
    private func on(_ server: String, _ message: String) -> Failed {
        Failed(errorDescription: message.contains(server) ? message : "\(server): \(message)")
    }

    /// Every command here may be run twice over, so one whose answer was lost is sent again, once the server is done.
    private func ask(_ server: String, _ command: String, _ args: String = "", _ store: Store) async throws -> String {
        let timeout = command == "status" || command == "where" ? 30 : 300
        do {
            do { return try await store.newTool(server, "vpn-relay", command, args, timeout: timeout) }
            catch where answerLost(error) && timeout > 30 {
                await store.waitForTools(server, seconds: 120)
                return try await store.newTool(server, "vpn-relay", command, args, timeout: timeout)
            }
        } catch { throw self.on(server, error.localizedDescription) }
    }

    /// What the server says, and what each way out it names says of it.
    private func read(_ server: String, _ store: Store) async throws -> TwoServers {
        let out = try await ask(server, "status", "", store)
        var exits: [String: String] = [:]
        for e in TwoServers.exits(out) where store.server(e) != nil {
            // (one that can't be asked: "doesn't answer now")
            if let place = try? await ask(e, "where", "", store), let there = try? await ask(e, "status", "", store) { exits[e] = place + "\n" + there }
        }
        return TwoServers.join(out, server: server, exits: exits)
    }

    func load(_ server: String, _ store: Store) async {
        guard !working else { return }
        let n = changes          // (something changed while this was read: what was read is from before)
        do {
            let t = try await read(from ?? server, store)
            guard n == changes, !working else { return }
            note = nil
            if t != two { withAnimation(.snappy) { two = t } }
        } catch { if !Task.isCancelled, n == changes { note = error.localizedDescription } }
    }

    /// The device goes in through `entry` and out through `exit` from now on. `done`: true once it does.
    func start(_ device: String, entry: String, exit: String, _ store: Store, done: @escaping (Bool) -> Void) {
        guard !working else { return }
        let way = two?.way(device)
        working = true; failed = nil; said = nil; changes += 1
        store.change { [self] in
            var notes: [String] = [], why: String?
            do {
                // (in through another one until now: that one lets go of it first)
                if let way, way.entry != entry || way.exit != exit { try await takeDown(way, store, &notes) }
                try await putUp(device, entry, exit, store, &notes)
            } catch { why = error.localizedDescription }
            // what is, whatever was said on the way
            from = entry
            if let t = try? await read(entry, store) {
                two = t; note = nil
                if let w = t.way(device), w.exit == exit, w.state == .ok { why = nil }
            } else if why == nil {
                two = TwoServers(ways: [TwoServers.Way(device: device, entry: entry, exit: exit, state: .unknown, seen: nil)])
            }
            await reload(exit, store)
            failed = why
            said = notes.isEmpty ? nil : notes.joined(separator: " ")
            working = false
            done(why == nil)
        }
    }

    /// Back to one server.
    func stop(_ device: String, _ store: Store, done: @escaping () -> Void) {
        guard !working, let way = two?.way(device) else { return }
        working = true; failed = nil; said = nil; changes += 1
        store.change { [self] in
            var notes: [String] = [], why: String?
            do { try await takeDown(way, store, &notes) } catch { why = error.localizedDescription }
            from = way.entry
            if let t = try? await read(way.entry, store) {
                two = t; note = nil
                if t.way(device) == nil { why = nil }
            } else if why == nil { two = TwoServers(ways: two?.ways.filter { $0.device != device } ?? []) }
            await reload(way.exit, store)
            failed = why
            said = notes.isEmpty ? nil : notes.joined(separator: " ")
            working = false
            done()
        }
    }

    /// The way out says where it is, the way in passes on to it (and its port is opened), then the device is made there.
    private func putUp(_ device: String, _ entry: String, _ exit: String, _ store: Store, _ notes: inout [String]) async throws {
        guard let place = TwoCommand.place(try await ask(exit, "where", "", store)) else { throw on(exit, String(localized: "The server's answer couldn't be read.")) }
        let before = try await ask(entry, "status", "", store)
        let out = try await ask(entry, "pass", TwoCommand.pass(device, exit: exit, host: place.host, port: place.port), store)
        guard let pass = TwoCommand.passed(out) else { throw on(entry, String(localized: "The server's answer couldn't be read.")) }
        let ports = TwoCommand.ports(before)
        if let n = await store.follow(PortStep.passing(pass.port, before: ports, provider: store.cloud(entry) != nil), vpn: "relay", entry) { notes.append(n) }
        do { _ = try await ask(exit, "via", TwoCommand.via(device, entry: entry, address: pass.address, port: pass.port), store) }
        catch {
            // (one that went through both before stays as it was)
            if !TwoCommand.has(before, device, exit: exit), let after = try? await ask(entry, "unpass", shellQuoted(device), store) {
                _ = await store.follow(PortStep.unused(ports + [pass.port], now: TwoCommand.ports(after)), vpn: "relay", entry)
                notes = []
            }
            throw error
        }
        if let n = await store.follow(PortStep.unused(ports, now: TwoCommand.ports(out)), vpn: "relay", entry) { notes.append(n) }
    }

    /// The way out first, then the way in, then the ports that aren't used any more.
    private func takeDown(_ way: TwoServers.Way, _ store: Store, _ notes: inout [String]) async throws {
        guard store.server(way.entry) != nil else { throw Failed(errorDescription: String(localized: "\(way.entry) isn't in your list of servers.")) }
        let stays = String(localized: "\(way.device) stays as it is on \(way.exit): remove it there later.")
        if store.server(way.exit) == nil { notes.append(stays) }
        else {
            do { _ = try await ask(way.exit, "unvia", shellQuoted(way.device), store) } catch { notes.append(stays) }
            await reload(way.exit, store)
        }
        let before = TwoCommand.ports(try await ask(way.entry, "status", "", store))
        let after = try await ask(way.entry, "unpass", shellQuoted(way.device), store)
        if let n = await store.follow(PortStep.unused(before, now: TwoCommand.ports(after)), vpn: "relay", way.entry) { notes.append(n) }
    }

    /// The way out has the device (or lost it) and a new profile for it.
    private func reload(_ server: String, _ store: Store) async {
        await store.live[server]?.refreshDevices()
        await store.live[server]?.refreshUsage()
    }
}
