package local.vpnsync.store

import java.time.Instant
import kotlin.time.Duration
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.Dispatchers
import local.vpnsync.model.CommandResult
import local.vpnsync.model.ModelTest
import local.vpnsync.model.NotSent
import local.vpnsync.model.SSHError
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.platform.Platforms
import local.vpnsync.ssh.ExportedServer
import local.vpnsync.ssh.HostKey
import local.vpnsync.ssh.SSHEndpoint

/** Test keys from resources/keys (made with ssh-keygen for the tests only). */
object TestKeys {
    fun res(name: String): String = TestKeys::class.java.getResource("/keys/$name")!!.readText()
    val clientPEM: String get() = res("ed25519")
    /** A host key line ("ssh-ed25519 AAAA…") and another one. */
    val hostKey: String get() = res("ed25519.pub").trim().split(" ").take(2).joinToString(" ")
    val otherHostKey: String get() = res("ecdsa256.pub").trim().split(" ").take(2).joinToString(" ")
}

fun exported(name: String, host: String = "203.0.113.1", hostKey: String = TestKeys.hostKey, jump: String? = null,
             privateIP: String? = null, altPort: Int? = null, provider: String? = null, providerID: String? = null,
             region: String? = null, instance: String? = null, lastIP: String? = null, port: Int = 22, user: String = "ubuntu") =
    ExportedServer(name, host, user, port, jump, privateIP, lastIP, hostKey, TestKeys.clientPEM, altPort, region, instance, provider, providerID)

/** One connection the fake made: it answers from its connector's script, and streams what the test sends. */
class FakeConnection(
    val host: String,
    override val port: Int,
    override val jump: FakeConnection?,
    private val connector: FakeConnector,
) : ServerConnection {
    var closed = false
    var silent = false
    val runs = mutableListOf<String>()
    /** What was sent in as input, by command. */
    val inputs = mutableMapOf<String, ByteArray>()
    val stream = Channel<String>(Channel.UNLIMITED)
    /** The streams of their own the test gave for some commands (FakeConnector.linesFor). */
    val others = mutableListOf<Channel<String>>()
    override val isActive: Boolean get() = !closed && (jump?.isActive ?: true)
    override val lookedBlocked: Boolean get() = silent
    override suspend fun run(command: String, stdin: ByteArray?, timeout: Duration): CommandResult {
        if (closed) throw NotSent(SSHError.Closed)
        runs += command
        if (stdin != null) inputs[command] = stdin
        connector.takes(command).let { if (it > 0) { kotlinx.coroutines.delay(it); if (closed) throw SSHError.Closed } }      // (cut off meanwhile: its answer is lost)
        return connector.answer(this, command, stdin)
    }
    override fun lines(command: String, idle: Duration, ask: Duration?): Flow<String> {
        if (closed) throw NotSent(SSHError.Closed)
        runs += command
        connector.linesFor(this, command)?.let { others += it; return it.receiveAsFlow() }
        return stream.receiveAsFlow()
    }
    override fun close() { closed = true; stream.close(SSHError.Closed); others.forEach { it.close(SSHError.Closed) } }

    /** The server went away: the stream ends with an error, as the real one does. */
    fun drop(error: Throwable = SSHError.Closed) { closed = true; stream.close(error); others.forEach { it.close(error) } }
}

/** Stands in for sshj: records each dial, refuses or accepts it as the test says, answers commands from a script. */
class FakeConnector : Connector {
    data class Dial(val host: String, val port: Int, val user: String, val hostKey: String, val through: FakeConnection?)

    val dials = mutableListOf<Dial>()
    val opened = mutableListOf<FakeConnection>()
    /** Null: it logs in; otherwise what it fails with. */
    var refuse: (Dial) -> Throwable? = { null }
    /** How long a login takes (virtual time). */
    var loginTime: (Dial) -> Long = { 0L }
    /** The host key servers show (addServerByHand). */
    var shownHostKey: String = TestKeys.hostKey
    val hostKeysAsked = mutableListOf<Pair<String, Int>>()
    /** command contains key → answer; the first that matches. */
    val answers = linkedMapOf<String, CommandResult>()

    /** Before a command is answered: the test changes what the server has, or throws what its answer is lost with. */
    var before: (String) -> Unit = {}
    /** An answer that depends on what came in on stdin; null: the others. */
    var respond: (String, ByteArray?) -> CommandResult? = { _, _ -> null }
    /** An answer that depends on which server was asked; null: the others. */
    var respondOn: (FakeConnection, String) -> CommandResult? = { _, _ -> null }
    /** A long command's own stream; null: the connection's. */
    var linesFor: (FakeConnection, String) -> Channel<String>? = { _, _ -> null }
    /** How long a command takes (virtual time). */
    var takes: (String) -> Long = { 0L }

    fun answer(c: FakeConnection, command: String, stdin: ByteArray? = null): CommandResult {
        before(command)
        respond(command, stdin)?.let { return it }
        respondOn(c, command)?.let { return it }
        for ((k, v) in answers) if (command.contains(k)) return v
        return ok("")
    }

    override suspend fun connect(endpoint: SSHEndpoint, through: ServerConnection?, timeout: Duration): ServerConnection {
        val d = Dial(endpoint.host, endpoint.port, endpoint.user, endpoint.hostKey, through as FakeConnection?)
        dials += d
        val t = loginTime(d)
        if (t > 0) kotlinx.coroutines.delay(t)
        refuse(d)?.let { throw it }
        return FakeConnection(endpoint.host, endpoint.port, d.through, this).also { opened += it }
    }

    override suspend fun hostKey(host: String, port: Int): HostKey {
        hostKeysAsked += Pair(host, port)
        return HostKey.parse(shownHostKey)!!
    }
}

fun ok(text: String, code: Int = 0, stderr: String = "") = CommandResult(code, text.toByteArray(), stderr)

/** The store's tests: English, a memory platform, Main and IO on the test's own clock. */
@OptIn(ExperimentalCoroutinesApi::class)
abstract class StoreTest : ModelTest() {
    val platform = MemoryPlatform()
    val connector = FakeConnector()
    val start: Instant = Instant.parse("2026-12-07T10:00:00Z")

    init { platform.prefs.setBool("lockEnabled", false) }      // the lock's own tests turn it on

    fun storeTest(body: suspend TestScope.() -> Unit) {
        Platforms.current = platform
        val dispatcher = StandardTestDispatcher()
        Dispatchers.setMain(dispatcher)
        try {
            runTest(dispatcher) {
                // (the app's own store too: made with the real threads, its work came back after the test and failed the next one)
                local.vpnsync.ui.AppStore.make = { store(it) }
                try { body() } finally { local.vpnsync.ui.AppStore.forget(); made.forEach { it.end() }; made.clear() }
            }
        } finally {
            Dispatchers.resetMain()
        }
    }

    internal val made = mutableListOf<Store>()

    /** A store on this test's clock: now is `start` plus the virtual time gone by. */
    fun TestScope.store(demo: Boolean = false): Store =
        Store(demo = demo, platform = platform, connector = connector,
            clock = { start.plusMillis(testScheduler.currentTime) },
            io = Dispatchers.Main, main = Dispatchers.Main).also { made += it }
}
