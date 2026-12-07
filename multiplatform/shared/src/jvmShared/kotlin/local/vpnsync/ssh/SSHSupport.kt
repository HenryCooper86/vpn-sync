package local.vpnsync.ssh

import java.io.InputStream
import java.net.Socket
import java.security.Provider
import java.security.Security
import javax.net.SocketFactory
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resumeWithException
import net.schmizz.keepalive.KeepAliveProvider
import net.schmizz.sshj.DefaultConfig

/** sshj's setup, once: the full BouncyCastle (Android's own "BC" is a cut-down one without Ed25519 or X25519). */
internal object SSHSetup {
    private const val BC = "org.bouncycastle.jce.provider.BouncyCastleProvider"

    /** One configuration for every client: keepalives (keepalive@openssh.com, so a dead connection is noticed). */
    val config: DefaultConfig by lazy {
        provider
        DefaultConfig().apply { keepAliveProvider = KeepAliveProvider.KEEP_ALIVE }
    }

    private val provider: Unit by lazy {
        val existing = Security.getProvider("BC")
        if (existing == null || existing.javaClass.name != BC) {
            val bc = Class.forName(BC).getDeclaredConstructor().newInstance() as Provider
            if (existing != null) Security.removeProvider("BC")
            Security.addProvider(bc)
        }
    }

    fun ensure() { config }
}

/** Where blocking sshj work runs. What's started here isn't waited for by whoever started it. */
internal val sshScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

internal fun now(): Long = System.nanoTime()

/**
 * Runs blocking work on an IO thread and answers as soon as the caller is cancelled: [onCancel] is then called
 * (to close what the work blocks on), and a result that still comes is handed to [onLate] (to close it).
 */
internal suspend fun <T> blockingIO(onCancel: () -> Unit = {}, onLate: (T) -> Unit = {}, block: () -> T): T =
    suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { onCancel() }
        Dispatchers.IO.asExecutor().execute {
            runCatching(block).fold(
                { v -> cont.resume(v) { _, value, _ -> onLate(value) } },
                { cont.resumeWithException(it) })
        }
    }

/** Closes it on an IO thread, ignoring errors (sshj's close waits for the other side's answer). */
internal fun closeLater(c: AutoCloseable?) {
    if (c == null) return
    Dispatchers.IO.asExecutor().execute { runCatching { c.close() } }
}

/** When the server last sent anything on a connection (System.nanoTime). */
internal class Ear {
    @Volatile var last: Long = now()
}

/** Notes every byte that comes in. */
internal class EarInputStream(private val inner: InputStream, private val ear: Ear) : InputStream() {
    override fun read(): Int = inner.read().also { if (it >= 0) ear.last = now() }
    override fun read(b: ByteArray, off: Int, len: Int): Int = inner.read(b, off, len).also { if (it > 0) ear.last = now() }
    override fun available(): Int = inner.available()
    override fun close() = inner.close()
}

/**
 * The sockets one connect has made (one per address it tries), so that giving up on it closes them at once instead
 * of leaving them to the connect timeout; each one tells [ear] what comes in.
 */
internal class EarSocketFactory(private val ear: Ear) : SocketFactory() {
    private val lock = Any()
    private var cancelled = false
    private val open = mutableListOf<Socket>()

    override fun createSocket(): Socket {
        val s = object : Socket() {
            override fun getInputStream(): InputStream = EarInputStream(super.getInputStream(), ear)
        }
        s.keepAlive = true
        s.tcpNoDelay = true
        synchronized(lock) {
            if (cancelled) { s.close(); throw java.net.SocketException("given up") }
            open += s
        }
        return s
    }

    fun cancel() {
        val all = synchronized(lock) { cancelled = true; open.toList().also { open.clear() } }
        all.forEach { runCatching { it.close() } }
    }

    override fun createSocket(host: String?, port: Int): Socket = unsupported()
    override fun createSocket(host: String?, port: Int, localHost: java.net.InetAddress?, localPort: Int): Socket = unsupported()
    override fun createSocket(host: java.net.InetAddress?, port: Int): Socket = unsupported()
    override fun createSocket(address: java.net.InetAddress?, port: Int, localAddress: java.net.InetAddress?, localPort: Int): Socket = unsupported()
    private fun unsupported(): Nothing = throw UnsupportedOperationException()
}

/** Splits a byte stream into lines (UTF-8, "\n"). A last line without "\n" isn't given. */
class LineSplitter {
    private var pending = java.io.ByteArrayOutputStream()

    fun feed(bytes: ByteArray): List<String> {
        val lines = mutableListOf<String>()
        var start = 0
        for (i in bytes.indices) {
            if (bytes[i] == '\n'.code.toByte()) {
                pending.write(bytes, start, i - start)
                lines += pending.toByteArray().decodeToString()
                pending.reset()
                start = i + 1
            }
        }
        pending.write(bytes, start, bytes.size - start)
        return lines
    }
}
