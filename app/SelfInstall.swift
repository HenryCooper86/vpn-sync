// A downloaded app brings its own command: the vpn-sync script and the server bundle it uploads are inside the
// app (Contents/Resources, put there by build.sh), and are copied to ~/.local/bin and ~/.local/share/vpn-sync the
// way install-mac.sh does it. Nobody has to run install-mac.sh first.
import Foundation

enum SelfInstall {
    /// Copies the command and the server bundle out of the app when there is no command, or when the app's is newer.
    /// Same version: nothing is touched. Newer on the Mac than in the app: nothing is touched. Says nothing, and
    /// does nothing at all with a demo home (VPNSYNC_HOME: tests and demos have their own made-up command there).
    static func run() {
        guard !isDemo, let res = Bundle.main.resourceURL else { return }
        let fm = FileManager.default
        let myCLI = res.appendingPathComponent("vpn-sync"), myServer = res.appendingPathComponent("server")
        // (an app built some other way has nothing to give)
        guard fm.isExecutableFile(atPath: myCLI.path), let mine = version(myServer) else { return }
        let bin = cliURL.deletingLastPathComponent()
        let share = home.appendingPathComponent(".local/share/vpn-sync")
        let server = share.appendingPathComponent("server")
        // a command that is a symlink (even a broken one) is somebody's own checkout of the repo: left as it is
        if (try? fm.destinationOfSymbolicLink(atPath: cliURL.path)) != nil { return }
        if fm.isExecutableFile(atPath: cliURL.path) {
            if let have = version(server), !newer(mine, than: have) { return }
        }
        let newServer = share.appendingPathComponent("server.new"), newCLI = bin.appendingPathComponent("vpn-sync.new")
        let oldServer = share.appendingPathComponent("server.old")
        do {
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            try fm.createDirectory(at: share, withIntermediateDirectories: true)
            // the new ones next to the old ones first: a copy that fails (a full disk) leaves the old ones
            try? fm.removeItem(at: newServer)
            try? fm.removeItem(at: newCLI)
            try? fm.removeItem(at: oldServer)
            try fm.copyItem(at: myServer, to: newServer)
            try fm.copyItem(at: myCLI, to: newCLI)
            // (what came in a download is marked "from the internet"; these copies are this Mac's own)
            unquarantine(newServer)
            unquarantine(newCLI)
            executable(newCLI)
            executable(newServer.appendingPathComponent("install.sh"))
            for dir in ["bin", "lib", "addons"] {
                let d = newServer.appendingPathComponent(dir)
                for f in (try? fm.contentsOfDirectory(atPath: d.path)) ?? []
                    where dir == "bin" || (dir == "lib" && f.hasSuffix(".exp")) || (dir == "addons" && f.hasSuffix(".sh")) {
                    executable(d.appendingPathComponent(f))
                }
            }
            let hadOld = fm.fileExists(atPath: server.path)
            if hadOld { try fm.moveItem(at: server, to: oldServer) }
            do {
                try fm.moveItem(at: newServer, to: server)
                _ = try fm.replaceItemAt(cliURL, withItemAt: newCLI)
                if hadOld { try? fm.removeItem(at: oldServer) }
            } catch {
                if hadOld, fm.fileExists(atPath: oldServer.path) {
                    try? fm.removeItem(at: server)
                    try? fm.moveItem(at: oldServer, to: server)
                }
                throw error
            }
            Log.app.notice("put the app's own vpn-sync \(mine.map(String.init).joined(separator: "."), privacy: .public) in place")
        } catch {
            // (no window says so: the app says that the command is missing, as it always has)
            Log.app.error("couldn't put the app's own vpn-sync in place: \(Log.kind(error), privacy: .public)")
            try? fm.removeItem(at: newServer)
            try? fm.removeItem(at: newCLI)
        }
    }

    /// The version in a server bundle (lib/VERSION), as numbers; nothing when it isn't there or isn't one.
    private static func version(_ bundle: URL) -> [Int]? {
        guard let t = try? String(contentsOf: bundle.appendingPathComponent("lib/VERSION"), encoding: .utf8) else { return nil }
        let parts = t.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (2...4).contains(parts.count), !parts.contains(where: { $0 == nil }) else { return nil }
        return parts.compactMap { $0 }
    }

    private static func newer(_ a: [Int], than b: [Int]) -> Bool {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func executable(_ url: URL) { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }

    private static func unquarantine(_ url: URL) {
        removexattr(url.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        guard let all = FileManager.default.enumerator(atPath: url.path) else { return }
        for case let f as String in all { removexattr(url.appendingPathComponent(f).path, "com.apple.quarantine", XATTR_NOFOLLOW) }
    }
}
