// Stronger Disguise on a server's page (vpn-addon strong): which of AmneziaWG's two disguises each device uses. The
// same as the Mac's Stronger Disguise sheet. Kept by the page, not by its sheet.
import SwiftUI

@MainActor
final class DisguiseCare: ObservableObject {
    @Published private(set) var disguise: ServerDisguise?
    /// The server couldn't be read; `missing`: it has no AmneziaWG.
    @Published private(set) var note: String?
    @Published private(set) var missing = false
    /// The device that's changing (empty: all of them, with a renewal).
    @Published private(set) var busy: String?
    @Published var failed: String?
    /// What became of the port in the provider's firewall, after a change that brought or took it.
    @Published private(set) var said: String?

    private var port: Int?
    private var changes = 0

    private func ask(_ args: String, _ server: String, _ store: Store) async throws -> (ServerDisguise, Int?) {
        let out = try await store.newTool(server, "vpn-addon", "strong", args, timeout: args == "status" ? 30 : 300)
        guard let d = ServerDisguise.parse(out) else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
        return (d, DisguiseCommand.port(out))
    }

    func load(_ server: String, _ store: Store) async {
        guard busy == nil else { return }
        let n = changes          // (something changed while this was read: what was read is from before)
        do {
            let (d, p) = try await ask("status", server, store)
            guard n == changes, busy == nil else { return }
            port = p; note = nil; missing = false
            if d != disguise { withAnimation(.snappy) { disguise = d } }
        } catch {
            guard !Task.isCancelled, n == changes else { return }
            // (what's there stays; the next look may work)
            missing = ServerDisguise.missing(error.localizedDescription)
            if missing { disguise = nil }
            note = missing ? String(localized: "This is part of AmneziaWG, WireGuard that's harder to recognise. Install it on \(server) first.") : error.localizedDescription
        }
    }

    func change(_ device: String, stronger: Bool, _ server: String, _ store: Store) {
        run(DisguiseCommand.change(device, stronger: stronger), device, server, store) { d in d.devices.first { $0.name == device }?.stronger == stronger }
    }

    /// AmneziaWG 3.1 in place of version 2. Every device on it waits for its new profile afterwards.
    func renew(_ server: String, _ store: Store) { run(DisguiseCommand.renew, "", server, store) { !$0.old } }

    /// `done`: what the server says once that is done.
    private func run(_ args: String, _ who: String, _ server: String, _ store: Store, done: @escaping (ServerDisguise) -> Bool) {
        guard busy == nil else { return }
        busy = who; failed = nil; said = nil; changes += 1
        let was = port
        store.change { [self] in
            var lost = false
            do {
                let (d, p) = try await ask(args, server, store)
                port = p; note = nil
                withAnimation(.snappy) { disguise = d }
            } catch {
                failed = error.localizedDescription
                // (with its answer lost it may be done all the same: what is, is read again)
                if answerLost(error) { await store.waitForTools(server, seconds: 120) }
                lost = true
            }
            if lost, let (d, p) = try? await ask("status", server, store) {
                port = p; disguise = d
                if done(d) { failed = nil }
            }
            said = await store.follow(PortStep.moved(was: was, now: port), vpn: "amneziawg", server)
            busy = nil
        }
    }
}
