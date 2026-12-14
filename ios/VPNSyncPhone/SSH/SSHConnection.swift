// A small SSH client on Apple's swift-nio-ssh: Ed25519 key login, a pinned host key, commands
// with their output (all at once or line by line), and connecting through a jump server
// (a direct-tcpip channel with a second SSH session inside it). Nothing else.
import Foundation
import CryptoKit
import os
import NIOCore
import NIOPosix
import NIOSSH

struct SSHEndpoint {
    var host: String
    var port: Int = 22
    var user: String
    var key: Curve25519.Signing.PrivateKey
    var hostKey: String            // "ssh-ed25519 AAAA…", pinned
}

final class SSHConnection: @unchecked Sendable {
    static let group = MultiThreadedEventLoopGroup.singleton

    private let channel: Channel           // a TCP socket, or a direct-tcpip channel through `jump`
    let jump: SSHConnection?               // kept open while this connection lives
    /// The SSH port it's connected to.
    let port: Int
    private let checks: Checks
    private let ear: Ear
    /// close() was called: a channel through a jump server stays "active" until the other side agrees.
    private let closed = OSAllocatedUnfairLock(initialState: false)
    private let silent = OSAllocatedUnfairLock(initialState: false)
    private let opened = Date()

    private init(channel: Channel, jump: SSHConnection?, port: Int, checks: Checks, ear: Ear) {
        self.channel = channel; self.jump = jump; self.port = port; self.checks = checks; self.ear = ear
    }

    var isActive: Bool { !closed.withLock { $0 } && channel.isActive && (jump?.isActive ?? true) }

    /// It stopped answering while it was open, or was cut off within a minute (not closed locally): what a network that
    /// blocks it looks like.
    var lookedBlocked: Bool { silent.withLock { $0 } || (!closed.withLock { $0 } && !isActive && Date().timeIntervalSince(opened) < 60) }

    private func closeSilent() {
        silent.withLock { $0 = true }
        Log.ssh.notice("a connection on port \(self.port, privacy: .public) went silent, open for \(Int(Date().timeIntervalSince(self.opened)), privacy: .public) s: closed")
        close()
    }

    /// Closes this session only; a jump server's connection may be shared and stays open.
    func close() {
        closed.withLock { $0 = true }
        channel.close(promise: nil)
    }

    // MARK: connecting

    /// What went wrong during the handshake, so errors say "host key" or "key not accepted"
    /// instead of "connection closed".
    final class Checks: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (hostKeyMismatch: false, authExhausted: false))
        var hostKeyMismatch: Bool {
            get { state.withLock { $0.hostKeyMismatch } }
            set { state.withLock { $0.hostKeyMismatch = newValue } }
        }
        var authExhausted: Bool {
            get { state.withLock { $0.authExhausted } }
            set { state.withLock { $0.authExhausted = newValue } }
        }
        func explain(_ error: Error) -> Error {
            if hostKeyMismatch { return SSHError.hostKeyMismatch }
            if authExhausted { return SSHError.authFailed }
            let e = (error as? NotSent)?.error ?? error
            // swift-nio's own errors have no words: "NIOCore.ChannelError error 0"
            switch e as? ChannelError {
            case .connectTimeout: return SSHError.timeout
            case .ioOnClosedChannel, .alreadyClosed, .outputClosed, .inputClosed, .eof: return SSHError.closed
            default: break
            }
            if let s = e as? NIOSSHError, s.type == .tcpShutdown { return SSHError.closed }      // cut off with a command running
            if let c = e as? NIOConnectionError {
                let timedOut = c.connectionErrors.contains { if case ChannelError.connectTimeout = $0.error { return true }; return false }
                return timedOut ? SSHError.timeout : c.connectionErrors.first.map { Self.system($0.error) } ?? SSHError.closed
            }
            return Self.system(e)
        }
        /// "Connection refused" instead of "NIOCore.IOError error 1".
        private static func system(_ e: Error) -> Error {
            (e as? IOError).flatMap { POSIXErrorCode(rawValue: $0.errnoCode) }.map { POSIXError($0) } ?? e
        }
    }

    /// The sockets one connect has made so far (one per address it tries), so that giving up on it
    /// closes them at once instead of leaving them to the connect timeout.
    private final class Sockets: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (cancelled: false, open: [Channel]()))
        /// false: the connect was given up on already, so this socket isn't to be used.
        func add(_ ch: Channel) -> Bool {
            state.withLockUnchecked { s in
                if s.cancelled { return false }
                s.open.append(ch); return true
            }
        }
        func cancel() -> [Channel] {
            state.withLockUnchecked { s in
                s.cancelled = true
                defer { s.open = [] }
                return s.open
            }
        }
    }

    /// Cancelling it gives up at once, in the middle of the TCP connect or the login: what it opened is closed.
    static func connect(_ e: SSHEndpoint, timeout: TimeAmount = .seconds(12)) async throws -> SSHConnection {
        let checks = Checks()
        let handler = try sshHandler(e, checks: checks), ear = Ear()
        let sockets = Sockets()
        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(timeout)
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelInitializer { ch in
                // (before the socket connects: closing it then fails the connect at once)
                guard sockets.add(ch) else { return ch.eventLoop.makeFailedFuture(CancellationError()) }
                return ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.addHandlers([ear, handler(ch.allocator), ErrorSink()])
                }
            }
        do {
            let fut = bootstrap.connect(host: e.host, port: e.port)
            // answers as soon as it's cancelled, even while the name is still being looked up
            let answer = fut.eventLoop.makePromise(of: Channel.self)
            fut.cascade(to: answer)
            let ch = try await withTaskCancellationHandler {
                try await answer.futureResult.get()
            } onCancel: {
                answer.fail(CancellationError())
                for s in sockets.cancel() { s.close(promise: nil) }
                fut.whenSuccess { $0.close(promise: nil) }
            }
            if Task.isCancelled { ch.close(promise: nil); throw CancellationError() }
            return try await ready(ch, jump: nil, port: e.port, checks: checks, ear: ear, timeout: timeout)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw checks.explain(error)
        }
    }

    /// Connects to `e` (a private address) through an open connection to a jump server.
    static func connect(_ e: SSHEndpoint, through jump: SSHConnection, timeout: TimeAmount = .seconds(12)) async throws -> SSHConnection {
        let checks = Checks()
        let handler = try sshHandler(e, checks: checks), ear = Ear()
        let target = SSHChannelType.DirectTCPIP(targetHost: e.host, targetPort: e.port,
                                                originatorAddress: try SocketAddress(ipAddress: "127.0.0.1", port: 22))
        do {
            // the jump server's own connection is shared, so a target that doesn't answer leaves it open
            let ch = try await jump.openChannel(.directTCPIP(target), timeout: timeout, closing: false) { ch in
                try ch.pipeline.syncOperations.addHandlers([DataToBuffer(), ear, handler(ch.allocator), ErrorSink()])
            }
            return try await ready(ch, jump: jump, port: e.port, checks: checks, ear: ear, timeout: timeout)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw checks.explain(error)
        }
    }

    private static func sshHandler(_ e: SSHEndpoint, checks: Checks) throws -> @Sendable (ByteBufferAllocator) -> NIOSSHHandler {
        guard let pinned = try? NIOSSHPublicKey(openSSHPublicKey: e.hostKey) else { throw SSHError.badPinnedKey }
        let key = NIOSSHPrivateKey(ed25519Key: e.key), user = e.user
        return { alloc in
            NIOSSHHandler(role: .client(.init(userAuthDelegate: KeyAuth(user: user, key: key, checks: checks),
                                              serverAuthDelegate: PinnedHostKey(expected: pinned, checks: checks))),
                          allocator: alloc, inboundChildChannelInitializer: nil)
        }
    }

    /// Waits until the session is authenticated (an exec of `true` succeeds); closes it otherwise, and when
    /// it's cancelled (opening the channel and the command both stop at once for that).
    private static func ready(_ ch: Channel, jump: SSHConnection?, port: Int, checks: Checks, ear: Ear, timeout: TimeAmount) async throws -> SSHConnection {
        let c = SSHConnection(channel: ch, jump: jump, port: port, checks: checks, ear: ear)
        do {
            let r = try await c.run("true", timeout: timeout)
            try Task.checkCancellation()                       // given up on while it logged in
            if r.code < 0 { throw SSHError.closed }          // it went away after the login
            if r.code != 0 { throw SSHError.authFailed }
            return c
        } catch { c.close(); throw error }
    }

    // MARK: channels

    /// How long a channel may take to open with nothing at all coming from the server.
    private static let openPatience = TimeAmount.seconds(15)

    /// Opens a channel. That waits for the login, which a server that goes quiet never finishes, so
    /// after `timeout` (or `openPatience` of silence) it gives up, and closes this connection too if
    /// `closing` and nothing came from the server meanwhile.
    private func openChannel(_ type: SSHChannelType, timeout: TimeAmount, closing: Bool = true,
                             _ setUp: @escaping @Sendable (Channel) throws -> Void) async throws -> Channel {
        let ch = channel, loop = ch.eventLoop
        let promise = loop.makePromise(of: Channel.self), result = loop.makePromise(of: Channel.self)
        final class OpenState: @unchecked Sendable { var finished = false; var timer: Scheduled<Void>? }
        let state = OpenState()
        loop.execute {
            let start = NIODeadline.now(), deadline = start + timeout
            @Sendable func arm(_ at: NIODeadline) {
                state.timer = loop.scheduleTask(deadline: at) {
                    guard !state.finished else { return }
                    // still hearing from it: busy (a big upload), not gone
                    if at < deadline, self.ear.last > at - Self.openPatience { arm(min(deadline, at + Self.openPatience)); return }
                    state.finished = true
                    result.fail(SSHError.timeout)
                    if closing, self.ear.last <= start { self.closeSilent() }
                }
            }
            arm(min(deadline, start + Self.openPatience))
            promise.futureResult.whenComplete { r in
                state.timer?.cancel()
                if !state.finished { result.completeWith(r) }
                else if case .success(let late) = r { late.close(promise: nil) }
            }
            do {
                let ssh = try ch.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                ssh.createChannel(promise, channelType: type) { child, _ in
                    child.eventLoop.makeCompletedFuture { try setUp(child) }
                }
            } catch { promise.fail(error) }
        }
        return try await withTaskCancellationHandler {
            try await result.futureResult.get()
        } onCancel: {
            loop.execute {
                state.finished = true
                state.timer?.cancel()
                result.fail(CancellationError())
            }
            promise.futureResult.whenSuccess { $0.close(promise: nil) }
        }
    }

    /// Runs a command and returns everything it printed. `stdin` is sent and then closed.
    func run(_ command: String, stdin: Data? = nil, timeout: TimeAmount = .seconds(60)) async throws -> CommandResult {
        let collector = Collector()
        try await exec(command, stdin: stdin, timeout: timeout, onOut: { collector.out.append(contentsOf: $0) },
                       onErr: { collector.err.append(contentsOf: $0) }, onExit: { collector.code = $0 })
        return CommandResult(code: collector.code ?? -1, stdout: collector.out, stderr: String(decoding: collector.err, as: UTF8.self))
    }

    /// Runs a long command and yields its output line by line until it ends or the task is cancelled.
    /// With no output for `idle` the connection is taken for dead (a network that went away without
    /// closing it, or began to swallow it) and closed. With nothing at all from the server for `ask`, it's
    /// asked whether it's still there, and not answering is the same.
    func lines(_ command: String, idle: TimeAmount, ask: TimeAmount? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { cont in
            let splitter = LineSplitter(), end = Collector()
            let task = Task {
                do {
                    try await self.exec(command, stdin: nil, timeout: nil, idle: idle, ask: ask, onOut: { bytes in
                        for line in splitter.feed(bytes) { cont.yield(line) }
                    }, onErr: { if end.err.count < 4096 { end.err.append($0) } }, onExit: { end.code = $0 })
                    // it was cut off
                    guard let code = end.code else { throw self.silent.withLock({ $0 }) ? SSHError.timeout : SSHError.closed }
                    if code != 0 {
                        Log.ssh.error("a command that streams ended with exit \(code, privacy: .public)")
                        throw SSHError.command(code, String(decoding: end.err, as: UTF8.self))
                    }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    private final class Collector: @unchecked Sendable { var out = Data(); var err = Data(); var code: Int? }

    private func exec(_ command: String, stdin: Data?, timeout: TimeAmount?, idle: TimeAmount? = nil, ask: TimeAmount? = nil,
                      onOut: @escaping (Data) -> Void, onErr: @escaping (Data) -> Void,
                      onExit: @escaping (Int) -> Void) async throws {
        let loop = channel.eventLoop
        let deadline = timeout.map { NIODeadline.now() + $0 }
        let done = Once(loop.makePromise(of: Void.self))
        let state = ExecState()
        let handler = ExecHandler(onOut: { state.last = .now(); onOut($0) }, onErr: onErr, onExit: onExit, done: done)
        let child: Channel
        do {
            child = try await openChannel(.session, timeout: timeout ?? idle ?? .seconds(60)) { ch in
                try ch.pipeline.syncOperations.addHandler(handler)
            }
        } catch {
            loop.execute { done.fail(error) }     // complete it on its loop, never leave it pending
            let e = checks.explain(error)
            switch e {
            case SSHError.hostKeyMismatch, SSHError.authFailed: throw e
            default: throw NotSent(error: e)
            }
        }
        let timer = deadline.map {
            loop.scheduleTask(deadline: $0) {
                done.fail(SSHError.timeout)
                // a command still on its way out means the connection itself is stuck
                if state.sent { child.close(promise: nil) } else { self.close() }
            }
        }
        let watch = idle.map { limit in
            loop.scheduleRepeatedTask(initialDelay: min(limit, ask ?? limit), delay: .seconds(2)) { _ in
                let now = NIODeadline.now()
                if now - state.last > limit { done.fail(SSHError.timeout); self.closeSilent() }
                else if let ask, !state.asking, now - state.last > ask, now - self.ear.last > ask {
                    state.asking = true
                    state.probe = Task {
                        let answer = try? await self.run("true", timeout: .seconds(6))
                        loop.execute {
                            state.asking = false
                            state.probe = nil
                            guard !Task.isCancelled, !self.closed.withLock({ $0 }), (answer?.code ?? -1) < 0, self.ear.last < now else { return }
                            done.fail(SSHError.timeout); self.closeSilent()
                        }
                    }
                }
            }
        }
        defer { timer?.cancel(); watch?.cancel(); loop.execute { state.probe?.cancel(); state.probe = nil } }
        child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
            child.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true))
        }.flatMap { () -> EventLoopFuture<Void> in
            guard let stdin else { return loop.makeSucceededVoidFuture() }
            var buf = child.allocator.buffer(capacity: stdin.count)
            buf.writeBytes(stdin)
            return child.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buf))).flatMap { child.close(mode: .output) }
        }.whenComplete { r in
            switch r {
            case .success: state.sent = true
            case .failure(let e): done.fail(e)
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await done.promise.futureResult.get()
            } onCancel: {
                loop.execute { done.fail(CancellationError()) }
                child.close(promise: nil)
            }
        } catch { throw checks.explain(error) }
    }

    /// One command's progress. Used on the channel's event loop only.
    private final class ExecState: @unchecked Sendable { var sent = false; var asking = false; var last = NIODeadline.now(); var probe: Task<Void, Never>? }
}

/// When the server last sent anything on a connection. Used on the channel's event loop only.
private final class Ear: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = NIOAny
    private(set) var last = NIODeadline.now()
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        last = .now()
        context.fireChannelRead(data)
    }
}

// MARK: - Handlers

/// A promise that may be completed from two places (the channel closing, a timeout); only the
/// first one counts. Used on the channel's event loop only.
final class Once: @unchecked Sendable {
    let promise: EventLoopPromise<Void>
    private var finished = false
    init(_ p: EventLoopPromise<Void>) { promise = p }
    func succeed() { if !finished { finished = true; promise.succeed(()) } }
    func fail(_ e: Error) { if !finished { finished = true; promise.fail(e) } }
}

private final class KeyAuth: NIOSSHClientUserAuthenticationDelegate {
    let user: String, key: NIOSSHPrivateKey, checks: SSHConnection.Checks
    var offered = false
    init(user: String, key: NIOSSHPrivateKey, checks: SSHConnection.Checks) { self.user = user; self.key = key; self.checks = checks }
    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard !offered, availableMethods.contains(.publicKey) else {
            checks.authExhausted = true
            nextChallengePromise.fail(SSHError.authFailed)     // "no more offers" would leave the login open
            return
        }
        offered = true
        nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}

private final class PinnedHostKey: NIOSSHClientServerAuthenticationDelegate {
    let expected: NIOSSHPublicKey, checks: SSHConnection.Checks
    init(expected: NIOSSHPublicKey, checks: SSHConnection.Checks) { self.expected = expected; self.checks = checks }
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        if hostKey == expected {
            validationCompletePromise.succeed(())
        } else {
            checks.hostKeyMismatch = true
            validationCompletePromise.fail(SSHError.hostKeyMismatch)
        }
    }
}

/// One remote command: forwards stdout/stderr, records the exit status, completes `done` when
/// the channel closes.
private final class ExecHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    let onOut: (Data) -> Void, onErr: (Data) -> Void, onExit: (Int) -> Void
    let done: Once
    init(onOut: @escaping (Data) -> Void, onErr: @escaping (Data) -> Void, onExit: @escaping (Int) -> Void, done: Once) {
        self.onOut = onOut; self.onErr = onErr; self.onExit = onExit; self.done = done
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let d = unwrapInboundIn(data)
        guard case .byteBuffer(let buf) = d.data else { return }
        let bytes = Data(buf.readableBytesView)
        if d.type == .channel { onOut(bytes) } else if d.type == .stdErr { onErr(bytes) }
    }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let s = event as? SSHChannelRequestEvent.ExitStatus { onExit(s.exitStatus) }
        context.fireUserInboundEventTriggered(event)
    }
    func channelInactive(context: ChannelHandlerContext) {
        done.succeed()
        context.fireChannelInactive()
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        done.fail(error)
        context.close(promise: nil)
    }
}

/// Lets an SSH session run over a direct-tcpip channel: SSH channel data in and out as bytes.
private final class DataToBuffer: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let d = unwrapInboundIn(data)
        guard d.type == .channel, case .byteBuffer(let buf) = d.data else { return }
        context.fireChannelRead(wrapInboundOut(buf))
    }
    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(unwrapOutboundIn(data)))), promise: promise)
    }
}

/// Swallows errors at the end of the pipeline once they've been reported, and closes.
private final class ErrorSink: ChannelInboundHandler {
    typealias InboundIn = Any
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}

/// Splits a byte stream into lines (UTF-8, "\n").
final class LineSplitter: @unchecked Sendable {
    private var pending = Data()
    func feed(_ bytes: Data) -> [String] {
        pending.append(bytes)
        var lines: [String] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...nl)
        }
        return lines
    }
}
