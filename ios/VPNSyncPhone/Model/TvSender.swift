// Hands one device's WireGuard profile to VPN Sync on a TV that shows its address and code (docs/tv-app.md; the same as
// multiplatform/…/tv/TvSender.kt and vpn-sync to-tv). Straight to the TV on this network, sealed with its code.
import Foundation
import CryptoKit
import Network

enum TvSeal {
    static let ask = Data("VPNSYNC-TV 1\n".utf8), reply = Data("VPNSYNC-TV-REPLY 1\n".utf8)
    /// (the code is 60 random bits, not a person's passphrase, and a TV's processor is slow)
    static let rounds = 200_000

    static func seal(server: String, device: String, conf: String, code: String) throws -> Data {
        let plain = try JSONSerialization.data(withJSONObject: ["server": server, "device": device, "conf": conf])
        return try BackupSeal.sealed(ask, rounds: rounds, plain, passphrase: code)
    }

    /// Servers to manage from the TV: how to reach them, and their keys.
    static func seal(servers: [ExportedServer], code: String) throws -> Data {
        try BackupSeal.sealed(ask, rounds: rounds, JSONEncoder().encode(["servers": servers]), passphrase: code)
    }

    /// The TV's answer to `message`. It names the message, so an older answer, or another's, isn't one to this.
    static func answer(_ status: Int, _ body: Data, to message: Data, code: String) -> TvAnswer {
        if status == 403 { return .wrongCode }
        guard status == 200 else { return .noTV }
        guard let t = try? BackupSeal.opened(reply, rounds: rounds, body, passphrase: code) else { return .unknown }
        let name = SHA256.hash(data: message).map { String(format: "%02x", $0) }.joined() + " "
        let said = String(decoding: t, as: UTF8.self)
        guard said.hasPrefix(name) else { return .unknown }
        switch said.dropFirst(name.count) {
        case "ok": return .sent
        case "Disguised": return .disguised
        case "NotAProfile": return .tooOld         // (what 1.20 says to servers; to a profile no TV does)
        default: return .notTaken
        }
    }

    /// The status and body of a whole answer over HTTP, or nil while more is to come (or it's none).
    static func http(_ d: Data) -> (status: Int, body: Data)? {
        guard let end = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: d[d.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, first[0].hasPrefix("HTTP/1."), let status = Int(first[1]),
              let l = lines.dropFirst().first(where: { $0.lowercased().hasPrefix("content-length:") }),
              let n = Int(l.dropFirst(15).trimmingCharacters(in: .whitespaces)), n >= 0, n <= TvSender.most else { return nil }
        let body = d[end.upperBound...]
        return body.count >= n ? (status, Data(body.prefix(n))) : nil
    }
}

/// One hand-over. Not URLSession: it doesn't do plain HTTP to an address, and what is sent is sealed already.
final class TvSender: @unchecked Sendable {
    static let most = 256 * 1024
    enum Outcome: Equatable { case answer(TvAnswer), notAllowed }

    private let queue = DispatchQueue(label: "vpnsync.tv")
    private let c: NWConnection
    private let to: TvAddress, message: Data
    private var got = Data(), wrote = false, asked = false
    private var done: ((Outcome) -> Void)?

    private init(_ to: TvAddress, _ message: Data) {
        self.to = to; self.message = message
        c = NWConnection(host: NWEndpoint.Host(to.host), port: NWEndpoint.Port(rawValue: to.port)!, using: .tcp)
    }

    static func send(_ to: TvAddress, server: String, device: String, conf: String, connect: TimeInterval = 8, answer: TimeInterval = 30) async throws -> Outcome {
        try await send(to, connect, answer) { try TvSeal.seal(server: server, device: device, conf: conf, code: to.code) }
    }

    static func send(_ to: TvAddress, servers: [ExportedServer], connect: TimeInterval = 8, answer: TimeInterval = 30) async throws -> Outcome {
        try await send(to, connect, answer) { try TvSeal.seal(servers: servers, code: to.code) }
    }

    private static func send(_ to: TvAddress, _ connect: TimeInterval, _ answer: TimeInterval, _ seal: @escaping @Sendable () throws -> Data) async throws -> Outcome {
        let message = try await Task.detached { try seal() }.value
        let s = TvSender(to, message)
        return await withCheckedContinuation { k in s.queue.async { s.start(connect, answer) { k.resume(returning: $0) } } }
    }

    private func start(_ connect: TimeInterval, _ answer: TimeInterval, _ then: @escaping (Outcome) -> Void) {
        done = then
        c.stateUpdateHandler = { [self] st in
            switch st {
            case .ready:
                queue.asyncAfter(deadline: .now() + answer) { [self] in end(.answer(.unknown)) }
                write()
            case .waiting:
                // iOS asks once whether the app may use the local network, and the connection waits for the yes
                if c.currentPath?.unsatisfiedReason == .localNetworkDenied { asked = true }
                // (allowed by now, and still waiting: the TV refuses, or has gone)
                else if !asked || c.currentPath?.status == .satisfied { end(.answer(.noTV)) }
            case .failed: end(.answer(wrote ? .unknown : .noTV))
            default: break
            }
        }
        queue.asyncAfter(deadline: .now() + connect) { [self] in
            guard !wrote else { return }
            guard asked else { end(.answer(.noTV)); return }
            queue.asyncAfter(deadline: .now() + 30) { [self] in if !wrote { end(.notAllowed) } }
        }
        c.start(queue: queue)
    }

    private func write() {
        guard !wrote else { return }
        wrote = true
        let head = "POST /vpnsync-tv HTTP/1.1\r\nHost: \(to.at)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(message.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + message, completion: .contentProcessed { [self] e in if e != nil { end(.answer(.unknown)) } })
        read()
    }

    private func read() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] d, _, over, e in
            if let d { got.append(d) }
            if let (status, body) = TvSeal.http(got) { end(.answer(TvSeal.answer(status, body, to: message, code: to.code))) }
            else if over || e != nil || got.count > Self.most + 4096 { end(.answer(.unknown)) }
            else { read() }
        }
    }

    private func end(_ o: Outcome) {
        guard let d = done else { return }
        done = nil
        c.stateUpdateHandler = nil; c.cancel()
        d(o)
    }
}
