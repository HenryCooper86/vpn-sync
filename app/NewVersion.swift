// Is a newer VPN Sync out? Once a day while the app is open it asks the command (vpn-sync version --latest --json), which asks
// GitHub's public list of releases for the number of the newest one and sends nothing else. Settings → General has the switch.
import SwiftUI

enum VersionCheck {
    static let enabledKey = "checkNewVersions", askedKey = "newVersionAskedAt", seenKey = "newestVersionSeen"
    /// On until it's turned off in Settings → General.
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static let releases = "https://github.com/HenryCooper86/vpn-sync/releases"

    static func valid(_ v: String) -> Bool { v.range(of: #"^[0-9]+(\.[0-9]+){1,3}$"#, options: .regularExpression) != nil }
    /// The release's page, made here from its number.
    static func page(_ v: String) -> URL? { valid(v) ? URL(string: "\(releases)/tag/v\(v)") : nil }
    /// "latest" in what the command printed (a message of its own may come with it); nil when there is none.
    static func latest(in out: String) -> String? {
        guard let a = out.firstIndex(of: "{"), let b = out.lastIndex(of: "}"), a < b,
              let json = try? JSONSerialization.jsonObject(with: Data(out[a...b].utf8)) as? [String: Any],
              let v = json["latest"] as? String, valid(v) else { return nil }
        return v
    }
    /// This app's version, which is what a release brings; the server tools' (ServerTools.version) can be older.
    static var mine: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ServerTools.version }
    /// v when it is newer than this app's version.
    static func ifNewer(_ v: String?, mine: String = mine) -> String? {
        guard let v, valid(v), ServerTools.state(v, mine: mine) == .newer else { return nil }
        return v
    }
}

extension Model {
    /// Asks when the switch is on and it's a day since the last time (the last answer is kept in between). Off: never asks.
    func checkLatest() async {
        let d = UserDefaults.standard
        guard VersionCheck.enabled else { newVersion = nil; return }
        if let at = d.object(forKey: VersionCheck.askedKey) as? Date, Date().timeIntervalSince(at) < 24 * 3600 {
            newVersion = VersionCheck.ifNewer(d.string(forKey: VersionCheck.seenKey))
            return
        }
        // (a demo home answers by itself and keeps nothing of this Mac's)
        if !isDemo { d.set(Date(), forKey: VersionCheck.askedKey) }
        let (_, out) = await runCLI(["version", "--latest", "--json"], quiet: true)
        guard VersionCheck.enabled else { return }
        if let v = VersionCheck.latest(in: out) {
            if !isDemo { d.set(v, forKey: VersionCheck.seenKey) }
            newVersion = VersionCheck.ifNewer(v)
        }
    }

    /// Looks every hour whether a day has passed since it asked.
    func keepVersionFresh() {
        Task { @MainActor in
            while true {
                await checkLatest()
                try? await Task.sleep(nanoseconds: 3600 * 1_000_000_000)
            }
        }
    }
}

/// "VPN Sync 1.6.0 is out" with a button for its page; nothing when there is no newer version.
struct NewVersionNote: View {
    @EnvironmentObject var m: Model
    var body: some View {
        if let v = m.newVersion {
            HStack(spacing: 8) {
                LucideIcon("arrow-up", size: 14).foregroundStyle(.secondary)
                Text("VPN Sync \(v) is out (this is \(VersionCheck.mine)).").font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Release Page") { if let u = VersionCheck.page(v) { Outside.open(u) } }.controlSize(.small)
            }
        }
    }
}
