package local.vpnsync.ssh

// A small SSH client on sshj, as the iPhone's on swift-nio-ssh (ios/VPNSyncPhone/SSH/SSHConnection.swift): key
// login, a pinned host key, commands with their output (all at once or line by line), and connecting through a jump
// server (a direct-tcpip channel with a second SSH session inside it). Nothing else.

import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.InputStream
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.PublicKey
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Duration
import kotlin.time.Duration.Companion.nanoseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import local.vpnsync.model.CommandResult
import local.vpnsync.model.NotSent
import local.vpnsync.model.SSHError
import local.vpnsync.tr
import net.schmizz.sshj.SSHClient
import net.schmizz.sshj.common.DisconnectReason
import net.schmizz.sshj.common.SSHException
import net.schmizz.sshj.connection.channel.OpenFailException
import net.schmizz.sshj.connection.channel.direct.DirectConnection
import net.schmizz.sshj.connection.channel.direct.Session
import net.schmizz.sshj.transport.verification.HostKeyVerifier
import net.schmizz.sshj.userauth.UserAuthException

/** Where and how to log in. [hostKey] is the pinned "ssh-ed25519 AAAA…" (or ECDSA, RSA). */
data class SSHEndpoint(
    val host: String,
    val port: Int = 22,
    val user: String,
    val key: OpenSSHKey,
    val hostKey: String,
) {
    override fun toString(): String = "SSHEndpoint($user@$host:$port)"
}

class SSHConnection private constructor(
    private val client: SSHClient,
    /** The direct-tcpip channel through [jump] this connection runs in; null for a socket of its own. */
    private val tunnel: DirectConnection?,
    /** Kept open while this connection lives. */
    val jump: SSHConnection?,
    /** The SSH port it's connected to. */
    val port: Int,
    private val checks: Checks,
    private val ear: Ear,
) {
    /** close() was called. */
    private val closed = AtomicBoolean(false)
    private val silent = AtomicBoolean(false)
    private val opened = now()

    val isActive: Boolean get() = !closed.get() && client.isConnected && (jump?.isActive ?: true)

    /**
     * It stopped answering while it was open, or was cut off within a minute (not closed locally): what a network
     * that blocks it looks like.
     */
    val lookedBlocked: Boolean
        get() = silent.get() || (!closed.get() && !isActive && (now() - opened).nanoseconds < 60.seconds)

    private fun closeSilent() {
        silent.set(true)
        close()
    }

    /** Closes this session only; a jump server's connection may be shared and stays open. */
    fun close() {
        closed.set(true)
        closeLater(client)
        closeLater(tunnel)
    }

    // connecting

    /** What went wrong during the handshake, so errors say "host key" or "key not accepted" instead of "connection closed". */
    internal class Checks {
        @Volatile var hostKeyMismatch = false
        @Volatile var authExhausted = false
        /** The login took longer than it may. */
        @Volatile var timedOut = false

        fun explain(error: Throwable): Throwable {
            if (hostKeyMismatch) return SSHError.HostKeyMismatch
            if (authExhausted) return SSHError.AuthFailed
            val e = (error as? NotSent)?.error ?: error
            if (e is CancellationException) return e
            if (timedOut) return SSHError.Timeout
            if (e is SSHError || e is SSHKeyError) return e
            return system(e)
        }

        /** sshj's and Java's errors, as the iPhone words them: a timeout, "closed", or what the system said. */
        private fun system(e: Throwable): Throwable {
            val chain = generateSequence(e) { it.cause }.take(8).toList()
            if (chain.any { it is SocketTimeoutException || it is java.util.concurrent.TimeoutException }) return SSHError.Timeout
            if (chain.any { it is UserAuthException }) return SSHError.AuthFailed
            if (chain.any { it is SSHException && it.disconnectReason == DisconnectReason.HOST_KEY_NOT_VERIFIABLE }) return SSHError.HostKeyMismatch
            if (chain.any { it is UnknownHostException }) return SSHError.AddressNotFound
            // "Connection refused" in our words (still a ConnectException: the dialer and the tests know it by that);
            // "No route to host", "Connection reset", and Android's "Network is unreachable" (a ConnectException too): the system's own
            chain.firstOrNull { it is ConnectException }?.let { return if (it is ConnectionRefused || "refused" !in (it.message ?: "").lowercase()) it else ConnectionRefused(it as ConnectException) }
            chain.firstOrNull { it is NoRouteToHostException }?.let { return it }
            chain.firstOrNull { it is SocketException && it.message?.contains("reset", ignoreCase = true) == true }?.let { return it }
            if (chain.any { it is EOFException || it is SocketException || it is SSHException || it is OpenFailException }) {
                return SSHError.Closed
            }
            return e
        }
    }

    /** Accepts the pinned key only: the same type and the same key, byte for byte. Anything else stops the key exchange. */
    private class PinnedHostKey(private val expected: HostKey, private val checks: Checks) : HostKeyVerifier {
        override fun verify(hostname: String?, port: Int, key: PublicKey): Boolean {
            val ok = runCatching { HostKey.of(key) == expected }.getOrDefault(false)
            if (!ok) checks.hostKeyMismatch = true
            return ok
        }
        override fun findExistingAlgorithms(hostname: String?, port: Int): List<String> = expected.algorithms
    }

    companion object {
        /** How long a channel may take to open with nothing at all coming from the server. */
        internal var openPatience: Duration = 15.seconds
        private const val keepAliveSeconds = 15

        private fun client(pinned: HostKey, checks: Checks, timeout: Duration): SSHClient =
            SSHClient(SSHSetup.config).apply {
                addHostKeyVerifier(PinnedHostKey(pinned, checks))
                connectTimeout = timeout.inWholeMilliseconds.toInt()
                transport.timeoutMs = timeout.inWholeMilliseconds.toInt()
                // channels: our own patience decides (openChannel); this only bounds what's left waiting behind it
                connection.timeoutMs = 120_000
                connection.keepAlive.keepAliveInterval = keepAliveSeconds
            }

        /**
         * Connects and logs in. Cancelling it gives up at once, in the middle of the TCP connect or the login: what it
         * opened is closed.
         */
        suspend fun connect(e: SSHEndpoint, timeout: Duration = 12.seconds): SSHConnection {
            SSHSetup.ensure()
            val checks = Checks()
            val pinned = HostKey.parse(e.hostKey) ?: throw SSHError.BadPinnedKey
            val ear = Ear()
            val factory = EarSocketFactory(ear)
            val client = client(pinned, checks, timeout).apply { socketFactory = factory }
            // the TCP connect has `timeout` (connectTimeout), and the login after it as long again, as on the iPhone
            val watchdog = Watchdog(timeout * 2) {
                checks.timedOut = true
                factory.cancel()
                closeLater(client)
            }
            try {
                blockingIO(onCancel = { factory.cancel(); closeLater(client) }, onLate = { closeLater(client) }) {
                    client.connect(e.host, e.port)
                }
                return watchdog.finish(ready(client, null, null, e, checks, ear, timeout))
            } catch (t: Throwable) {
                closeLater(client)
                currentCoroutineContext().ensureActive()
                throw checks.explain(t)
            } finally {
                watchdog.cancel()
            }
        }

        /** Connects to [e] (a private address) through an open connection to a jump server. */
        suspend fun connect(e: SSHEndpoint, through: SSHConnection, timeout: Duration = 12.seconds): SSHConnection {
            SSHSetup.ensure()
            val checks = Checks()
            val pinned = HostKey.parse(e.hostKey) ?: throw SSHError.BadPinnedKey
            val ear = Ear()
            var tunnel: DirectConnection? = null
            var client: SSHClient? = null
            try {
                // the jump server's own connection is shared, so a target that doesn't answer leaves it open
                val t = through.openChannel(timeout, closing = false, open = { through.client.newDirectConnection(e.host, e.port) })
                tunnel = t
                val c = client(pinned, checks, timeout)
                client = c
                val watchdog = Watchdog(timeout) {
                    checks.timedOut = true
                    closeLater(c)
                    closeLater(t)
                }
                try {
                    blockingIO(onCancel = { closeLater(c); closeLater(t) }, onLate = { closeLater(c); closeLater(t) }) {
                        c.connectVia(EarInputStream(t.inputStream, ear), t.outputStream)
                    }
                    return watchdog.finish(ready(c, t, through, e, checks, ear, timeout))
                } finally {
                    watchdog.cancel()
                }
            } catch (x: Throwable) {
                closeLater(client)
                closeLater(tunnel)
                currentCoroutineContext().ensureActive()
                throw checks.explain(x)
            }
        }

        /** Gives up on a login that takes longer than [limit]: [expire] closes what it opened. */
        private class Watchdog(limit: Duration, private val expire: () -> Unit) {
            private val over = AtomicBoolean(false)
            private val job = sshScope.launch {
                delay(limit)
                if (over.compareAndSet(false, true)) expire()
            }
            /** The login finished: it's [c]'s, unless the time ran out just now. */
            fun finish(c: SSHConnection): SSHConnection {
                if (!over.compareAndSet(false, true)) { c.close(); throw SSHError.Timeout }
                return c
            }
            fun cancel() = job.cancel()
        }

        /** Logs in, and waits until a command runs (`true`); closes it otherwise, and when it's cancelled. */
        private suspend fun ready(client: SSHClient, tunnel: DirectConnection?, jump: SSHConnection?, e: SSHEndpoint,
                                  checks: Checks, ear: Ear, timeout: Duration): SSHConnection {
            val c = SSHConnection(client, tunnel, jump, e.port, checks, ear)
            try {
                try {
                    blockingIO(onCancel = { c.close() }) { client.authPublickey(e.user, e.key.keyProvider()) }
                } catch (x: UserAuthException) {
                    checks.authExhausted = true
                    throw SSHError.AuthFailed
                }
                val r = c.run("true", timeout = timeout)
                currentCoroutineContext().ensureActive()       // given up on while it logged in
                if (r.code < 0) throw SSHError.Closed           // it went away after the login
                if (r.code != 0) throw SSHError.AuthFailed
                return c
            } catch (x: Throwable) {
                c.close()
                throw x
            }
        }
    }

    // channels

    /**
     * Opens a channel. On a connection that goes quiet that never finishes, so after [timeout] (or [openPatience] of
     * silence) it gives up, and closes this connection too if [closing] and nothing came from the server meanwhile.
     */
    @OptIn(ExperimentalCoroutinesApi::class)
    private suspend fun <T : AutoCloseable> openChannel(timeout: Duration, closing: Boolean = true, open: () -> T): T {
        val start = now()
        val deadline = start + timeout.inWholeNanoseconds
        val patience = openPatience.inWholeNanoseconds
        return coroutineScope {
            val opening = async { blockingIO(onLate = { closeLater(it) }, block = open) }
            var at = minOf(deadline, start + patience)
            while (true) {
                val wait = (at - now()).coerceAtLeast(0).nanoseconds
                val r = withTimeoutOrNull(wait) { opening.await() }
                if (r != null) return@coroutineScope r
                // still hearing from it: busy (a big upload), not gone
                if (at < deadline && ear.last > at - patience) { at = minOf(deadline, at + patience); continue }
                opening.cancel()
                if (opening.isCompleted && !opening.isCancelled && opening.getCompletionExceptionOrNull() == null) {
                    closeLater(opening.getCompleted())
                }
                if (closing && ear.last <= start) closeSilent()
                throw SSHError.Timeout
            }
            @Suppress("UNREACHABLE_CODE") error("unreachable")
        }
    }

    /** Runs a command and returns everything it printed. [stdin] is sent and then closed. */
    suspend fun run(command: String, stdin: ByteArray? = null, timeout: Duration = 60.seconds): CommandResult {
        val out = ByteArrayOutputStream()
        val err = ByteArrayOutputStream()
        val code = exec(command, stdin, timeout,
            onOut = { synchronized(out) { out.write(it) } },
            onErr = { synchronized(err) { err.write(it) } })
        return CommandResult(code ?: -1, synchronized(out) { out.toByteArray() }, synchronized(err) { err.toByteArray().decodeToString() })
    }

    /**
     * Runs a long command and gives its output line by line until it ends or the collector stops. With no output for
     * [idle] the connection is taken for dead (a network that went away without closing it, or began to swallow it)
     * and closed. With nothing at all from the server for [ask], it's asked whether it's still there, and not
     * answering is the same. A command that ends with an error ends the flow with [SSHError.Command].
     */
    fun lines(command: String, idle: Duration, ask: Duration? = null): Flow<String> = channelFlow {
        val splitter = LineSplitter()
        val err = ByteArrayOutputStream()
        val code = exec(command, null, null, idle, ask,
            onOut = { bytes -> for (line in splitter.feed(bytes)) trySend(line) },
            onErr = { synchronized(err) { if (err.size() < 4096) err.write(it) } })
        // it was cut off
        if (code == null) throw if (silent.get()) SSHError.Timeout else SSHError.Closed
        if (code != 0) throw SSHError.Command(code, synchronized(err) { err.toByteArray().decodeToString() })
    }.buffer(Channel.UNLIMITED)

    /** One command's progress. */
    private class ExecState {
        @Volatile var sent = false
        @Volatile var asking = false
        @Volatile var last = now()
    }

    /**
     * Runs [command]: its output to [onOut] and [onErr] (on an IO thread), its exit code back, or null when the channel
     * ended without one (the connection went away). Fails with [NotSent] when the channel couldn't even be opened.
     */
    private suspend fun exec(command: String, stdin: ByteArray?, timeout: Duration?, idle: Duration? = null, ask: Duration? = null,
                             onOut: (ByteArray) -> Unit, onErr: (ByteArray) -> Unit): Int? {
        // closed here (its socket may still be on its way down): nothing goes out
        if (closed.get()) throw NotSent(SSHError.Closed)
        val deadline = timeout?.let { now() + it.inWholeNanoseconds }
        val session: Session = try {
            openChannel(timeout ?: idle ?: 60.seconds) { client.startSession() }
        } catch (t: Throwable) {
            if (t is CancellationException) throw t
            val e = checks.explain(t)
            if (e === SSHError.HostKeyMismatch || e === SSHError.AuthFailed) throw e
            throw NotSent(e)
        }
        val state = ExecState()
        val done = CompletableDeferred<Int?>()
        val reader = sshScope.launch {
            val cmd: Session.Command
            try {
                cmd = session.exec(command)
                if (stdin != null) {
                    cmd.outputStream.write(stdin)
                    cmd.outputStream.flush()
                    cmd.outputStream.close()
                }
                state.sent = true
            } catch (t: Throwable) {
                done.completeExceptionally(t)
                closeLater(session)
                return@launch
            }
            val errors = launch { pump(cmd.errorStream, onErr) }
            pump(cmd.inputStream) { state.last = now(); onOut(it) }
            errors.join()
            // the exit status comes before the channel closes
            runCatching { cmd.join(10, java.util.concurrent.TimeUnit.SECONDS) }
            done.complete(cmd.exitStatus)
        }
        var ok = false
        try {
            return coroutineScope {
                val timer = deadline?.let { d ->
                    launch {
                        delay((d - now()).coerceAtLeast(0).nanoseconds)
                        done.completeExceptionally(SSHError.Timeout)
                        // a command still on its way out means the connection itself is stuck
                        if (state.sent) closeLater(session) else close()
                    }
                }
                val probe = arrayOfNulls<Job>(1)
                val watch = idle?.let { limit ->
                    launch {
                        delay(minOf(limit, ask ?: limit))
                        while (true) {
                            val t = now()
                            if ((t - state.last).nanoseconds > limit) {
                                done.completeExceptionally(SSHError.Timeout)
                                closeSilent()
                            } else if (ask != null && !state.asking && (t - state.last).nanoseconds > ask && (t - ear.last).nanoseconds > ask) {
                                state.asking = true
                                probe[0] = launch {
                                    val answer = try { run("true", timeout = 6.seconds) } catch (c: CancellationException) { throw c } catch (_: Throwable) { null }
                                    state.asking = false
                                    if (closed.get() || (answer?.code ?: -1) >= 0 || ear.last >= t) return@launch
                                    done.completeExceptionally(SSHError.Timeout)
                                    closeSilent()
                                }
                            }
                            delay(2.seconds)
                        }
                    }
                }
                try {
                    done.await().also { ok = true }
                } finally {
                    timer?.cancel(); watch?.cancel(); probe[0]?.cancel()
                }
            }
        } catch (t: Throwable) {
            if (t is CancellationException) throw t
            throw checks.explain(t)
        } finally {
            // given up on (cancelled, timed out): the channel goes, and what still reads it ends with it
            if (!ok) closeLater(session)
            if (!ok) reader.cancel()
        }
    }

    /** Reads until the end; a connection that went away is the end too. */
    private fun pump(stream: InputStream, to: (ByteArray) -> Unit) {
        val buf = ByteArray(32 * 1024)
        try {
            while (true) {
                val n = stream.read(buf)
                if (n < 0) break
                if (n > 0) to(buf.copyOf(n))
            }
        } catch (_: Exception) {
        }
    }

}

/** What Java says for a port nobody listens on, in the app's words. Still a ConnectException: the dialer and the tests know it by that. */
class ConnectionRefused(cause: ConnectException) : ConnectException() {
    init { initCause(cause) }
    override val message: String get() = tr("The server refused the connection. Check the SSH port, and that the server is running.")
}
