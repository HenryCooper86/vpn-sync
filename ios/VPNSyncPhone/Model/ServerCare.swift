// What a server's "Server care" card does: the privacy switches (vpn-privacy), the security audit (vpn-audit), the server's own alerts (vpn-notify),
// dynamic DNS (vpn-ddns), an encrypted backup (vpn-backup), and the overage guard (vpn-usage guard) in the data
// allowance card. Secrets (a token, a heartbeat address, the passphrase) go over stdin or stay on this iPhone; they are
// in no command line and no log, and aren't shown again. Servers with older tools say so, as everywhere. Kept by the
// page, not by its sheets.
import SwiftUI

@MainActor
final class ServerCare: ObservableObject {
    // The privacy switches
    @Published private(set) var privacy: ServerPrivacy?
    @Published private(set) var privacyNote: String?
    // The audit
    @Published private(set) var findings: [AuditFinding]?
    @Published private(set) var auditing = false
    @Published private(set) var auditNote: String?
    // The server's own alerts
    @Published private(set) var alerts: ServerAlerts?
    @Published private(set) var alertsNote: String?
    // Dynamic DNS: nil: not read; .some(nil): off
    @Published private(set) var ddns: DynamicDNS??
    @Published private(set) var ddnsNote: String?
    var ddnsNow: DynamicDNS? { ddns ?? nil }
    var ddnsKnown: Bool { ddns != nil }

    /// What the card says it knows: the privacy switches, alerts and dynamic DNS are read when the page opens (a few lines each).
    func load(_ server: String, _ store: Store) async {
        await loadPrivacy(server, store)
        await loadAlerts(server, store)
        await loadDDNS(server, store)
    }

    // MARK: privacy

    private var privacyChanges = 0
    func loadPrivacy(_ server: String, _ store: Store) async {
        let n = privacyChanges          // (a switch moved while this was read: what was read is from before)
        do {
            guard let p = ServerPrivacy.parse(try await store.newTool(server, "vpn-privacy", "status", timeout: 40)) else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
            if n == privacyChanges { privacy = p; privacyNote = nil }
        } catch { if !Task.isCancelled, n == privacyChanges { privacyNote = error.localizedDescription } }
    }

    /// The switch moves at once, and back when the server didn't do it. nil: done; else what went wrong. (Encrypted DNS installs
    /// its resolver the first time, which takes a while on a small server.)
    func setPrivacy(_ k: ServerPrivacy.Key, on: Bool, choice: String?, samePerson: Bool?, _ server: String, _ store: Store) async -> String? {
        guard let was = privacy else { return nil }
        privacyChanges += 1
        var now = was[k]
        now.on = on; now.problem = nil
        if let choice { now.choice = choice }
        if let samePerson { now.choice = samePerson ? "same" : "all" }
        privacy?.switches[k] = now
        let words = ServerPrivacy.command(k, on: on, choice: choice ?? (k == .dns ? was.provider : k == .logs ? String(was.days) : nil), samePerson: samePerson)
        do {
            guard let p = ServerPrivacy.parse(try await store.newTool(server, "vpn-privacy", words[0], words.dropFirst().joined(separator: " "), timeout: 300)) else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
            privacy = p; privacyNote = nil
            return nil
        } catch {
            privacy = was
            // (with its answer lost it may be done all the same: what is, is read again)
            if answerLost(error), !Task.isCancelled { await store.waitForTools(server, seconds: 60); await loadPrivacy(server, store) }
            return ServerPrivacy.refusal(error.localizedDescription) ?? error.localizedDescription
        }
    }

    // MARK: security audit

    /// `harden`: vpn-audit --harden (what's safe: the permissions of the secret files, SSH passwords off when a key login exists, MPTCP off),
    /// which prints the audit again. Returns what went wrong, or nil.
    @discardableResult
    func audit(_ server: String, _ store: Store, harden: Bool = false) async -> String? {
        auditing = true; defer { auditing = false }
        do {
            let out = try await store.newTool(server, "vpn-audit", harden ? "--harden" : "", timeout: 180)
            let list = SecurityAudit.parse(out)
            guard !list.isEmpty else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
            findings = list; auditNote = nil
            return nil
        } catch {
            // with its answer lost, the hardening may be done all the same: the list is read again, so that it says what is
            if harden, answerLost(error), !Task.isCancelled {
                await store.waitForTools(server, seconds: 60)
                if let out = try? await store.newTool(server, "vpn-audit", "", timeout: 180) {
                    let list = SecurityAudit.parse(out)
                    if !list.isEmpty { findings = list }
                }
            }
            if !Task.isCancelled { auditNote = error.localizedDescription }
            return error.localizedDescription
        }
    }

    // MARK: alerts

    func loadAlerts(_ server: String, _ store: Store) async {
        do {
            alerts = ServerAlerts.parse(try await store.newTool(server, "vpn-notify", "status", timeout: 30))
            alertsNote = alerts == nil ? String(localized: "The server's answer couldn't be read.") : nil
        } catch { if !Task.isCancelled { alertsNote = error.localizedDescription } }
    }

    /// Sets alerts up, then sends a test. Returns what to say, whether it went well, and whether the settings are on the server.
    func setUpAlerts(_ kind: AlertsSetup.Kind, address: String, token: String, chat: String, lang: String, _ server: String, _ store: Store) async -> (text: String, ok: Bool, saved: Bool) {
        guard let input = AlertsSetup.settings(kind, server: server, lang: lang, address: address, token: token, chat: chat) else {
            return (String(localized: "That isn't enough to set alerts up."), false, false)
        }
        let before = alerts
        do { _ = try await store.newTool(server, "vpn-notify", "set", stdin: input, timeout: 60) }
        catch {
            // (the answer lost: they may be set up all the same, and the server says so when their kind is another now)
            if answerLost(error) { await store.waitForTools(server, seconds: 60) }
            await loadAlerts(server, store)
            guard answerLost(error) else { return (error.localizedDescription, false, false) }
            guard alertsNote == nil, AlertsSetup.saved(kind, before: before, now: alerts) else {
                return (sentences(error.localizedDescription, String(localized: "It isn't known whether the new settings were saved. Save them again to be sure.")), false, false)
            }
        }
        await loadAlerts(server, store)
        let test = await testAlerts(server, store)
        return (test.text, test.ok, true)
    }

    func testAlerts(_ server: String, _ store: Store) async -> (text: String, ok: Bool) {
        do {
            _ = try await store.newTool(server, "vpn-notify", "test", timeout: 60)
            return (String(localized: "Sent a test. If it doesn't arrive, check the address."), true)
        } catch { await loadAlerts(server, store); return (error.localizedDescription, false) }
    }

    /// nil: done; else what went wrong.
    func turnOffAlerts(_ server: String, _ store: Store) async -> String? {
        do { _ = try await store.newTool(server, "vpn-notify", "off", timeout: 60) } catch { await loadAlerts(server, store); return error.localizedDescription }
        await loadAlerts(server, store)
        return nil
    }

    /// The heartbeat's address (nil: stop it) goes over stdin. nil: done; else what went wrong.
    func setHeartbeat(_ address: String?, _ server: String, _ store: Store) async -> String? {
        do {
            if let address {
                guard let input = AlertsSetup.heartbeat(address) else { return String(localized: "The heartbeat is fetched over https: an https:// address is needed.") }
                _ = try await store.newTool(server, "vpn-notify", "heartbeat", "set", stdin: input, timeout: 60)
            } else { _ = try await store.newTool(server, "vpn-notify", "heartbeat", "off", timeout: 60) }
        } catch { await loadAlerts(server, store); return error.localizedDescription }
        await loadAlerts(server, store)
        return nil
    }

    // MARK: dynamic DNS

    func loadDDNS(_ server: String, _ store: Store) async {
        do {
            guard let d = DynamicDNS.parse(try await store.newTool(server, "vpn-ddns", "status", timeout: 30)) else { throw StoreError.failed(String(localized: "The server's answer couldn't be read.")) }
            ddns = .some(d); ddnsNote = nil
        } catch { if !Task.isCancelled { ddnsNote = error.localizedDescription } }
    }

    /// Dynamic DNS on (the token, if the provider takes one, over stdin), or off: nil. The server points the name at itself and waits until it leads there (up to
    /// 3 minutes) before every profile and link gets it. nil: done; else what went wrong.
    func setDDNS(_ p: DynamicDNS.Provider?, name: String, token: String, _ server: String, _ store: Store, live: ServerLive) async -> String? {
        do {
            if let p {
                let input = p.needsToken ? DynamicDNS.tokenInput(token) : nil
                guard DynamicDNS.validName(name, p), !p.needsToken || input != nil else { return String(localized: "That name or token can't be used.") }
                // (a name of one's own as two words of the command: tools from before it answer with their help, which has no
                // "vpn-ddns set own", and that is how they are known to be too old)
                let own = p == .own
                _ = try await store.newTool(server, "vpn-ddns", own ? "set own" : "set",
                                            own ? shellQuoted(name.trimmingCharacters(in: .whitespaces)) : DynamicDNS.setArguments(p, name), stdin: input, timeout: 420)
            } else { _ = try await store.newTool(server, "vpn-ddns", "off", timeout: 300) }
        } catch {
            // with its answer lost, it may be done all the same: the server says so once it's done with it
            if answerLost(error) {
                await store.waitForTools(server, seconds: 120)
                await loadDDNS(server, store)
                if ddnsKnown, (p != nil) == (ddnsNow != nil) { return nil }
            } else { await loadDDNS(server, store) }
            return error.localizedDescription
        }
        await loadDDNS(server, store)
        // the server changed its profiles; the page's check shows what's new
        try? await live.check()
        return nil
    }

    // MARK: backup

    /// Makes a backup of the server, sealed with the passphrase, in a file of its own that the share sheet can take. The passphrase is
    /// used here and kept nowhere. Throws what went wrong.
    func backup(_ server: String, passphrase: String, _ store: Store) async throws -> URL {
        let r = try await store.run(server, "/usr/local/sbin/vpn-backup create", timeout: 600)
        guard r.code >= 0 else { throw SSHError.closed }
        guard r.code == 0 else { throw StoreError.failed(r.tooOld("vpn-backup", "create") ? toolsTooOld(server) : r.reason("vpn-backup")) }
        let tgz = r.stdout
        // (the key stretching takes a moment: off the main thread)
        let file = try await Task.detached(priority: .userInitiated) { () -> Data in
            let file = try BackupSeal.seal(tgz, passphrase: passphrase)
            // opened again, as the command does: nothing is handed out that can't be read back
            _ = try BackupSeal.open(file, passphrase: passphrase)
            return file
        }.value
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        let url = dir.appendingPathComponent(BackupFile.fileName(server))
        try file.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// Takes a backup file off this iPhone once it has been handed on.
    static func discard(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

// MARK: the overage guard

extension Store {
    /// With each reading of the allowance the server is told what the provider says is used, while its guard is on.
    func followGuard(_ s: String, _ a: DataAllowance) async {
        if guards[s] == nil { await readGuard(s) }
        guard guards[s]?.on == true, !guardChanging.contains(s) else { return }
        guardChanging.insert(s); defer { guardChanging.remove(s) }
        if let out = try? await newTool(s, "vpn-usage", "guard", ServerGuard.usedArguments(a.used), timeout: 60), let g = ServerGuard.parse(out) { guards[s] = g }
    }

    @discardableResult
    func readGuard(_ s: String) async -> Bool {
        do {
            guard let g = ServerGuard.parse(try await newTool(s, "vpn-usage", "guard", "status", timeout: 30)) else { throw StoreError.failed(toolsTooOld(s)) }
            guards[s] = g; guardNotes[s] = nil
            return true
        } catch { if !Task.isCancelled { guardNotes[s] = error.localizedDescription }; return false }
    }

    /// On, with the allowance as it was read and the devices to keep (the others are paused at 95%), or off. nil: done; else what went wrong.
    func setGuard(_ s: String, keep: [String]?) async -> String? {
        // an old reading is behind what the server has counted: read it again first
        if keep != nil, let a = allowances[s], Date().timeIntervalSince(a.updated) > ServerGuard.readingIsOld { await refreshAllowance(s) }
        // a reading may just be told to the server: after that, and never "done" without having asked
        for _ in 0..<600 where guardChanging.contains(s) { try? await Task.sleep(nanoseconds: 200_000_000) }
        guard !guardChanging.contains(s) else { return String(localized: "\(s) is still busy with the last change. Try again in a moment.") }
        guardChanging.insert(s); defer { guardChanging.remove(s) }
        let allowance = Int64(allowances[s]?.allowanceBytes ?? 0), why: String, lost: Bool
        do {
            let out: String
            if let keep {
                guard let a = allowances[s] else { return String(localized: "The data allowance hasn't been read yet.") }
                out = try await newTool(s, "vpn-usage", "guard", ServerGuard.onArguments(allowance: allowance, outOnly: a.outOnly, used: ServerGuard.usedToSend(a, guardOn: guards[s]?.on == true), keep: keep), timeout: 90)
            } else { out = try await newTool(s, "vpn-usage", "guard", "off", timeout: 60) }
            if let g = ServerGuard.parse(out) { guards[s] = g; guardNotes[s] = nil; return nil }
            why = String(localized: "The server's answer couldn't be read."); lost = true
        } catch {
            why = error.localizedDescription; lost = answerLost(error)
            if lost { await waitForTools(s, seconds: 60) }
        }
        // it may be done all the same: what the server has now is shown. Not read either: not known, and asked again with the next reading
        guard await readGuard(s) else { guards[s] = nil; return why }
        // (what the server itself said went wrong is said, whatever it has now)
        return lost && guards[s]?.matches(keep: keep, allowance: allowance) == true ? nil : why
    }
}
