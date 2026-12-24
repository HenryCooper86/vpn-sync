// A device's profile files, fetched from its server (vpn-export-profiles --device NAME, a plain
// tar) into a private temporary folder, ready to share or show as a QR code.
import Foundation

enum Profiles {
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
