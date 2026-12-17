// The Update button (docs/updates.md). Pressed, it downloads the release that NewVersion.swift found: first its SHA256SUMS and
// SHA256SUMS.sig, which have to be signed with VPN Sync's own key (SignedRelease), then the zip, whose SHA-256 has to be the
// signed one. The app in it is unpacked beside the installed one and checked (its signature whole, the same bundle id, the version
// asked for), the two change places in one step, and this app quits while a small process of its own opens the new one.
// Nothing is downloaded until the button is pressed. What was downloaded or unpacked is deleted afterwards, also after a failure
// or Cancel, and a failure before the two change places leaves the installed app as it was.
import SwiftUI
import AppKit
import CryptoKit

/// Where a release's files come from and what is trusted: GitHub's address for them and the keys in SignedRelease, unless a
/// test build was pointed at a server of the test's own (UITestHooks.swift).
struct UpdateSource {
    var address = SignedRelease.downloads
    var keys = SignedRelease.keys
    /// The bundle id the new app must have.
    var bundleID = "local.vpn-sync"
    #if UI_TEST_HOOKS
    /// The SHA-256 of the one certificate the test's server is taken with, and what `open` is given for the reopened app.
    var certificate: String?
    var reopenOptions: [String] = []
    #endif

    static var current: UpdateSource {
        #if UI_TEST_HOOKS
        if let t = updateTestSource() { return t }
        #endif
        return UpdateSource()
    }
}

/// Whether this copy of the app can put a newer one in its own place.
enum UpdatePlace: Equatable {
    /// It can: the Update button.
    case here
    /// Not from where it is: a disk image, a copy macOS runs from a hidden place (App Translocation), a folder that isn't an
    /// Applications folder (Downloads), or a disk that can't be written to.
    case moveIt
    /// In an Applications folder, but one it can't write to (another user's, or one only an administrator can change).
    case cannot
    /// A demo home: it never downloads anything, and says nothing about it.
    case none

    /// What the place of the app at `app` allows.
    static func of(_ app: URL) -> UpdatePlace {
        let path = app.standardizedFileURL.path
        guard app.pathExtension == "app" else { return .cannot }
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") { return .moveIt }
        if (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true { return .moveIt }
        let folder = app.deletingLastPathComponent()
        guard folder.pathComponents.contains("Applications") else { return .moveIt }
        // (the two change places by renaming both: the folder and the app itself have to be writable)
        guard access(folder.path, W_OK) == 0, access(app.path, W_OK) == 0 else { return .cannot }
        return .here
    }

    /// This app's, looked at once.
    @MainActor static let mine: UpdatePlace = {
        #if UI_TEST_HOOKS
        // (a test build in a demo home has the button where its test asks for it: on a server of its own, or recorded)
        if isDemo, updateTestSource() != nil || Outside.recorded { return of(Bundle.main.bundleURL) }
        #endif
        return isDemo ? .none : of(Bundle.main.bundleURL)
    }()
}

/// Why an update stopped, each with what the app then says.
enum UpdateFailure: Error {
    case notReady(String), notSigned, notTheRelease, downloadFailed, cantInstall, cantReplace

    var words: String {
        switch self {
        case .notReady(let v): return String(localized: "The update to \(v) isn't ready yet. Try again in a while.")
        case .notSigned: return String(localized: "This update isn't signed by VPN Sync, so it wasn't installed.")
        case .notTheRelease: return String(localized: "The download isn't the signed release, so it wasn't installed.")
        case .downloadFailed: return String(localized: "The download failed. Check the connection and try again.")
        case .cantInstall: return String(localized: "The update couldn't be installed. VPN Sync is as it was.")
        case .cantReplace: return String(localized: "This copy of VPN Sync can't replace itself. Download the new version from the release page.")
        }
    }
}

@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle
        /// The version, and how much of its zip is here (nil until its size is known).
        case downloading(String, Double?)
        case checking
        case installing(String)
        /// What went wrong, in words.
        case failed(String)
    }
    @Published private(set) var phase = Phase.idle
    private var work: Task<Void, Never>?

    var busy: Bool {
        switch phase {
        case .downloading, .checking, .installing: return true
        case .idle, .failed: return false
        }
    }

    /// Where the zip is downloaded to: the app's caches folder (the demo home's, for a demo).
    static var cacheFolder: URL {
        home.appendingPathComponent("Library/Caches").appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.vpn-sync").appendingPathComponent("Update")
    }

    func start(_ version: String, _ m: Model) {
        guard !busy, UpdatePlace.mine == .here, !AppLock.shared.locked else { return }
        #if UI_TEST_HOOKS
        // (tests/test_app_buttons.py: nothing is downloaded, the press is written down)
        if Outside.recorded, updateTestSource() == nil { fputs("UPDATING\t\(version)\n", stderr); return }
        #endif
        phase = .downloading(version, nil)
        work = Task { await run(version, m) }
    }

    /// Stops the download; nothing has changed then, and what came is deleted.
    func cancel() { work?.cancel() }

    private func run(_ v: String, _ m: Model) async {
        let source = UpdateSource.current, app = Bundle.main.bundleURL, cache = Self.cacheFolder
        var unpacked: URL?
        func cleanUp() {
            try? FileManager.default.removeItem(at: cache)
            if let unpacked { try? FileManager.default.removeItem(at: unpacked) }
        }
        do {
            let file = SignedRelease.macFile(v)
            guard SignedRelease.isNewer(v, than: VersionCheck.mine) == true,
                  let sumsURL = SignedRelease.address("SHA256SUMS", version: v, base: source.address),
                  let sigURL = SignedRelease.address("SHA256SUMS.sig", version: v, base: source.address),
                  let zipURL = SignedRelease.address(file, version: v, base: source.address) else { throw UpdateFailure.cantInstall }
            // the two small files first: nothing more is downloaded unless they are signed
            func small(_ url: URL, cap: Int) async throws -> Data {
                do { return try await Fetch(url, cap: Int64(cap), source: source).data() }
                catch Fetch.Failure.notFound { throw UpdateFailure.notReady(v) }
                catch Fetch.Failure.tooBig { throw UpdateFailure.notSigned }
            }
            let sums = try await small(sumsURL, cap: SignedRelease.sumsCap)
            let sig = try await small(sigURL, cap: SignedRelease.sigCap)
            let sha: String
            switch SignedRelease.check(sums: sums, sig: sig, file: file, version: v, mine: VersionCheck.mine, keys: source.keys) {
            case .success(let s): sha = s
            case .failure(.notSigned): throw UpdateFailure.notSigned
            case .failure(.noLine): throw UpdateFailure.notTheRelease
            case .failure(.notNewer): throw UpdateFailure.cantInstall
            }
            try? FileManager.default.removeItem(at: cache)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let zip = cache.appendingPathComponent(file)
            let got: String
            do {
                got = try await Fetch(zipURL, cap: SignedRelease.downloadCap, source: source, to: zip) { [weak self] part in
                    Task { @MainActor in if case .downloading = self?.phase { self?.phase = .downloading(v, part) } }
                }.file()
            } catch Fetch.Failure.tooBig { throw UpdateFailure.notTheRelease }
            catch Fetch.Failure.notFound { throw UpdateFailure.notReady(v) }
            try Task.checkCancellation()
            phase = .checking
            guard got == sha else { throw UpdateFailure.notTheRelease }
            let bundleID = source.bundleID
            let new = try await Task.detached { try Install.unpack(zip, beside: app, version: v, bundleID: bundleID) }.value
            unpacked = new.folder
            // (while a command is running on a server, the update waits for it: quitting would cut it off halfway)
            while m.operationRunning { try await Task.sleep(nanoseconds: 1_000_000_000) }
            phase = .installing(v)
            try await Task.detached { try Install.swap(new.app, app) }.value
            Log.app.notice("replaced the app with VPN Sync \(v, privacy: .public)")
            cleanUp()
            #if UI_TEST_HOOKS
            Install.reopen(app, options: source.reopenOptions)
            #else
            Install.reopen(app)
            #endif
            NSApp.terminate(nil)
        } catch is CancellationError {
            cleanUp(); phase = .idle
        } catch let f as UpdateFailure {
            Log.app.error("the update to \(v, privacy: .public) stopped: \(String(describing: f), privacy: .public)")
            cleanUp(); phase = .failed(f.words)
        } catch {
            Log.app.error("the update to \(v, privacy: .public) stopped: \(Log.kind(error), privacy: .public)")
            cleanUp(); phase = .failed((error is Fetch.Failure ? UpdateFailure.downloadFailed : .cantInstall).words)
        }
    }
}

/// One file over HTTPS (redirects too, to any host, as GitHub sends a download on to another one), at most `cap` bytes: into
/// memory, or into a file with its SHA-256 counted as it comes.
final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Failure: Error { case notFound, tooBig, failed }

    private let url: URL, cap: Int64, out: URL?, progress: (@Sendable (Double?) -> Void)?
    #if UI_TEST_HOOKS
    private let certificate: String?
    #endif
    // (the rest is touched on the session's own queue only, one call after another)
    private let queue = OperationQueue()
    private var data = Data(), hasher = SHA256(), got: Int64 = 0, expected: Int64 = -1, shown = -1.0
    private var handle: FileHandle?, failure: Failure?
    private var done: CheckedContinuation<(Data, String), Error>?

    init(_ url: URL, cap: Int64, source: UpdateSource, to out: URL? = nil, progress: (@Sendable (Double?) -> Void)? = nil) {
        self.url = url; self.cap = cap; self.out = out; self.progress = progress
        #if UI_TEST_HOOKS
        certificate = source.certificate
        #endif
        queue.maxConcurrentOperationCount = 1
    }

    /// The bytes.
    func data() async throws -> Data { try await run().0 }
    /// The SHA-256 of what was written to the file.
    func file() async throws -> String { try await run().1 }

    private static func secure(_ u: URL?) -> Bool { u?.scheme?.lowercased() == "https" }

    private func run() async throws -> (Data, String) {
        guard Self.secure(url) else { throw Failure.failed }
        if let out {
            guard FileManager.default.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                  let h = try? FileHandle(forWritingTo: out) else { throw Failure.failed }
            handle = h
        }
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: c, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate(); try? handle?.close() }
        let task = session.dataTask(with: URLRequest(url: url))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<(Data, String), Error>) in
                queue.addOperation { self.done = k; task.resume() }
            }
        } onCancel: { task.cancel() }
    }

    private func stop(_ f: Failure, _ task: URLSessionTask) { if failure == nil { failure = f }; task.cancel() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard Self.secure(request.url) else { stop(.failed, task); completionHandler(nil); return }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let r = response as? HTTPURLResponse, Self.secure(r.url) else { stop(.failed, dataTask); completionHandler(.cancel); return }
        switch r.statusCode {
        case 200: break
        case 404: stop(.notFound, dataTask); completionHandler(.cancel); return
        default: stop(.failed, dataTask); completionHandler(.cancel); return
        }
        expected = r.expectedContentLength
        if expected > cap { stop(.tooBig, dataTask); completionHandler(.cancel); return }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil else { return }
        got += Int64(chunk.count)
        guard got <= cap else { stop(.tooBig, dataTask); return }
        if let handle {
            hasher.update(data: chunk)
            do { try handle.write(contentsOf: chunk) } catch { stop(.failed, dataTask); return }
            let part = expected > 0 ? min(Double(got) / Double(expected), 1) : nil
            if let progress, (part ?? 0) - shown >= 0.01 || (part == nil && shown < 0) { shown = part ?? 0; progress(part) }
        } else {
            data.append(chunk)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let k = done else { return }
        done = nil
        if let failure { k.resume(throwing: failure); return }
        if let e = error as? URLError, e.code == .cancelled { k.resume(throwing: CancellationError()); return }
        if error != nil { k.resume(throwing: Failure.failed); return }
        do { try handle?.synchronize() } catch { k.resume(throwing: Failure.failed); return }
        k.resume(returning: (data, SignedRelease.hex(hasher.finalize())))
    }

    #if UI_TEST_HOOKS
    /// The test's server has a certificate of its own, made for the test: taken when it is that one, and only then.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let certificate, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { completionHandler(.performDefaultHandling, nil); return }
        let der = SecCertificateCopyData(leaf) as Data
        if SignedRelease.hex(SHA256.hash(data: der)) == certificate.lowercased() { completionHandler(.useCredential, URLCredential(trust: trust)) }
        else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }
    #endif
}

/// The steps on this Mac: unpacking and checking the new app, the two changing places, the app opening again.
enum Install {
    /// Unpacks the zip into a folder of its own on the installed app's disk (so that the two can change places in one step) and
    /// checks what came out: one "VPN Sync.app", its signature whole, the bundle id and the version asked for. The unpacked app and
    /// that folder, which the caller deletes.
    static func unpack(_ zip: URL, beside app: URL, version: String, bundleID: String) throws -> (app: URL, folder: URL) {
        let fm = FileManager.default
        let folder: URL
        do { folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) }
        catch { throw UpdateFailure.cantReplace }
        do {
            let out = folder.appendingPathComponent("unpacked")
            guard run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path]) else { throw UpdateFailure.cantInstall }
            let new = out.appendingPathComponent("VPN Sync.app")
            // (exactly that, and a folder: not a link to somewhere else, and nothing beside it)
            guard (try? fm.contentsOfDirectory(atPath: out.path)) == ["VPN Sync.app"],
                  (try? fm.attributesOfItem(atPath: new.path))?[.type] as? FileAttributeType == .typeDirectory,
                  run("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path]),
                  let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")),
                  info["CFBundleIdentifier"] as? String == bundleID,
                  info["CFBundleShortVersionString"] as? String == version else { throw UpdateFailure.cantInstall }
            return (new, folder)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    /// The new app takes the installed one's place and the installed one goes where the new one was, in one step (APFS and HFS+
    /// do that). Where the disk can't, the installed one is moved aside first and put back if the new one can't take its place.
    static func swap(_ new: URL, _ installed: URL) throws {
        if renamex_np(new.path, installed.path, UInt32(RENAME_SWAP)) == 0 { return }
        let e = errno
        if [EACCES, EPERM, EROFS].contains(e) { throw UpdateFailure.cantReplace }
        guard [ENOTSUP, EINVAL].contains(e) else { throw UpdateFailure.cantInstall }
        let aside = new.deletingLastPathComponent().appendingPathComponent("VPN Sync (old).app")
        guard rename(installed.path, aside.path) == 0 else { throw [EACCES, EPERM].contains(errno) ? UpdateFailure.cantReplace : UpdateFailure.cantInstall }
        if rename(new.path, installed.path) != 0 {
            _ = rename(aside.path, installed.path)
            throw UpdateFailure.cantInstall
        }
        // (where the new one was, as after the swap: the caller deletes it with that folder)
        _ = rename(aside.path, new.path)
    }

    /// A process of its own (its own session: what ends this app doesn't end it) waits up to two minutes for this app to end,
    /// then opens the app at `app` again, the way a click in Finder does. `options` go to open before the app.
    static func reopen(_ app: URL, options: [String] = []) {
        let wait = "i=0; while /bin/kill -0 \(getpid()) 2>/dev/null; do [ $i -lt 600 ] || exit 0; i=$((i+1)); /bin/sleep 0.2; done; exec /usr/bin/open \"$@\""
        let args = ["/bin/sh", "-c", wait, "sh"] + options + [app.path]
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        for fd in Int32(0)...2 { posix_spawn_file_actions_addopen(&files, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) }
        let argv = args.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        if posix_spawn(&pid, "/bin/sh", &files, &attr, argv, environ) != 0 { Log.app.error("couldn't start what opens the app again") }
    }

    /// Runs a program of the system's and waits for it; true when it ended well.
    private static func run(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0 && p.terminationReason == .exit
    }
}
