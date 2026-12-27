// A device's profile files, fetched from its server (vpn-export-profiles --device NAME, a plain
// tar) into a private temporary folder, ready to share or show as a QR code.
import Foundation

enum Profiles {
    /// One device's own WireGuard profile as text, or nil when it has none. Never written here: for a TV that gets it.
    @MainActor
    static func wireGuard(_ device: String, server: String, store: Store) async throws -> String? {
        let files: [(String, Data)]
        if store.demo { files = DemoData.profiles(device, server: server).map { ($0.file, Data($0.text.utf8)) } }
        else {
            let r = try await store.run(server, "/usr/local/sbin/vpn-export-profiles --device \(shellQuoted(device))", timeout: 60)
            guard r.code >= 0 else { throw SSHError.closed }
            guard r.code == 0 else { throw StoreError.failed(r.stderr.isEmpty ? String(localized: "Couldn't get \(device)'s profiles.") : r.stderr) }
            files = try Tar.read(r.stdout)
        }
        return files.first { let (addon, file) = ProfileFile.place($0.0); return addon == nil && file == "\(device).conf" }.map { String(decoding: $0.1, as: UTF8.self) }
    }

    /// Downloads one device's files. Old downloads are removed first.
    @MainActor
    static func fetch(_ device: String, server: String, store: Store) async throws -> [ProfileFile] {
        let files: [(String, Data)]
        if store.demo {
            files = (DemoData.profiles(device, server: server) + DemoAnswers.profiles(device, server: server)).map { ($0.file, Data($0.text.utf8)) }
        } else {
            let r = try await store.run(server, "/usr/local/sbin/vpn-export-profiles --device \(shellQuoted(device))", timeout: 60)
            guard r.code >= 0 else { throw SSHError.closed }
            guard r.code == 0 else { throw StoreError.failed(r.stderr.isEmpty ? String(localized: "Couldn't get \(device)'s profiles.") : r.stderr) }
            files = try Tar.read(r.stdout)
        }
        try Task.checkCancellation()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("profiles", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var out: [ProfileFile] = []
        for (path, data) in files where !path.hasSuffix("/") && !path.hasSuffix(".png") {
            let (addon, file) = ProfileFile.place(path)
            guard !file.isEmpty else { continue }
            let url = dir.appendingPathComponent(file)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            out.append(ProfileFile(url: url, addon: addon, stronger: addon != nil && ServerDisguise.isStronger(profile: String(decoding: data, as: UTF8.self))))
        }
        return ProfileFile.sorted(out)
    }

    /// Deletes downloaded profiles (they hold private keys).
    static func clear() {
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("profiles"))
    }
}
