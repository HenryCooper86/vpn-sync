package local.vpnsync.ssh

import java.io.File
import java.net.ConnectException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.TimeUnit
import kotlin.random.Random
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeSource
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import local.vpnsync.model.NotSent
import local.vpnsync.model.SSHError
import org.junit.Assume.assumeTrue
import org.junit.Before

/**
 * Against real OpenSSH servers in containers: multiplatform/scripts/ssh-test.sh starts them and runs this with
 * VPNSYNC_SSH_TEST=1 and their addresses and keys. Skipped otherwise.
 */
class SSHIntegrationTest {
    private fun env(name: String): String = System.getenv(name) ?: error("$name isn't set (run scripts/ssh-test.sh)")
    private val opened = mutableListOf<SSHConnection>()

    private val host get() = env("VPNSYNC_SSH_HOST")
    private val port get() = env("VPNSYNC_SSH_PORT").toInt()
    private val user get() = env("VPNSYNC_SSH_USER")
    private fun key(name: String = "VPNSYNC_SSH_KEY") = OpenSSHKey.parse(File(env(name)).readText())
    private fun endpoint(hostKey: String = env("VPNSYNC_SSH_HOSTKEY"), key: OpenSSHKey = key(), port: Int = this.port, host: String = this.host) =
        SSHEndpoint(host, port, user, key, hostKey)

    private suspend fun connect(e: SSHEndpoint = endpoint()) = SSHConnection.connect(e, timeout = 8.seconds).also { opened += it }
    private suspend fun jumped(through: SSHConnection, hostKey: String = env("VPNSYNC_SSH_TARGET_HOSTKEY")) =
        SSHConnection.connect(SSHEndpoint(env("VPNSYNC_SSH_TARGET_IP"), 22, user, key(), hostKey), through, 8.seconds).also { opened += it }

    private fun docker(vararg args: String): String {
        val p = ProcessBuilder(listOf("docker") + args).redirectErrorStream(true).start()
        val out = p.inputStream.readBytes().decodeToString()
        p.waitFor(30, TimeUnit.SECONDS)
        return out
    }

    private fun accepted(container: String) = Regex("Accepted publickey").findAll(docker("logs", container)).count()

    @Before fun only() {
        assumeTrue("VPNSYNC_SSH_TEST=1 (scripts/ssh-test.sh) runs these", System.getenv("VPNSYNC_SSH_TEST") == "1")
    }

    @AfterTest fun closeAll() { opened.forEach { it.close() } }

    @Test fun pinnedKeyLogsInAndRuns() = runBlocking<Unit> {
        val c = connect()
        assertTrue(c.isActive)
        assertEquals(port, c.port)
        val r = c.run("echo hi; echo err >&2; exit 3")
        assertEquals(3, r.code)
        assertEquals("hi\n", r.text)
        assertEquals("err\n", r.stderr)
        assertEquals(0, c.run("true").code)
        assertEquals(user, c.run("whoami").text.trim())
    }

    /** The pin may be any of the server's keys: the server is asked for that one. */
    @Test fun ecdsaAndRsaPins() = runBlocking<Unit> {
        for (pin in listOf("VPNSYNC_SSH_HOSTKEY_ECDSA", "VPNSYNC_SSH_HOSTKEY_RSA")) {
            val c = connect(endpoint(hostKey = env(pin)))
            assertEquals(0, c.run("true").code, pin)
            c.close()
        }
    }

    @Test fun ecdsaAndRsaUserKeys() = runBlocking<Unit> {
        for (k in listOf("VPNSYNC_SSH_KEY_ECDSA", "VPNSYNC_SSH_KEY_RSA")) {
            val c = connect(endpoint(key = key(k)))
            assertEquals(user, c.run("whoami").text.trim(), k)
            c.close()
        }
    }

    /** Another key where the pinned one should be: refused in the key exchange, before the login. */
    @Test fun wrongPinRefusedBeforeLogin() = runBlocking<Unit> {
        val jump = env("VPNSYNC_SSH_JUMP_CONTAINER")
        val before = accepted(jump)
        // the target's key, a real Ed25519 host key but not this server's
        assertSame(SSHError.HostKeyMismatch, assertFailsWith<SSHError> { connect(endpoint(hostKey = env("VPNSYNC_SSH_TARGET_HOSTKEY"))) })
        // a key of the right type is asked for and isn't the pinned one either
        val other = File(javaClass.getResource("/keys/ecdsa256.pub")!!.toURI()).readText().trim()
        assertSame(SSHError.HostKeyMismatch, assertFailsWith<SSHError> { connect(endpoint(hostKey = other)) })
        delay(500)
        assertEquals(before, accepted(jump), "no login happened")
    }

    @Test fun badPin() = runBlocking<Unit> {
        assertSame(SSHError.BadPinnedKey, assertFailsWith<SSHError> { connect(endpoint(hostKey = "ssh-ed25519 AAAAnope")) })
        assertSame(SSHError.BadPinnedKey, assertFailsWith<SSHError> { connect(endpoint(hostKey = "")) })
    }

    @Test fun keyNotAccepted() = runBlocking<Unit> {
        val stranger = OpenSSHKey.parse(File(javaClass.getResource("/keys/ed25519")!!.toURI()).readText())
        assertSame(SSHError.AuthFailed, assertFailsWith<SSHError> { connect(endpoint(key = stranger)) })
    }

    @Test fun refusedPort() = runBlocking<Unit> {
        val free = ServerSocket(0).use { it.localPort }
        val e = assertFailsWith<ConnectException> { connect(endpoint(port = free)) }
        assertTrue(e.message!!.contains("refused", ignoreCase = true), e.message)
    }

    /** A server that takes the connection and never says anything: the login gives up in time. */
    @Test fun silentServerTimesOut() = runBlocking<Unit> {
        ServerSocket(0, 5, InetAddress.getLoopbackAddress()).use { silent ->
            val held = mutableListOf<Socket>()
            val accepting = Thread { runCatching { while (true) held += silent.accept() } }.apply { isDaemon = true; start() }
            val start = TimeSource.Monotonic.markNow()
            val e = assertFailsWith<SSHError> {
                SSHConnection.connect(endpoint(host = "127.0.0.1", port = silent.localPort), timeout = 2.seconds)
            }
            assertSame(SSHError.Timeout, e)
            assertTrue(start.elapsedNow() < 6.seconds, "${start.elapsedNow()}")
            held.forEach { it.close() }
            accepting.interrupt()
        }
    }

    @Test fun runWithStdin() = runBlocking<Unit> {
        val c = connect()
        assertEquals("HELLO", c.run("tr a-z A-Z", stdin = "hello".toByteArray()).text)
        val big = Random(7).nextBytes(300_000)
        val r = c.run("cat", stdin = big)
        assertEquals(0, r.code)
        assertContentEquals(big, r.stdout)
        assertEquals("0\n", c.run("wc -c", stdin = ByteArray(0)).text.trim() + "\n")
    }

    @Test fun commandTimeoutLeavesTheConnection() = runBlocking<Unit> {
        val c = connect()
        val start = TimeSource.Monotonic.markNow()
        assertSame(SSHError.Timeout, assertFailsWith<SSHError> { c.run("sleep 30", timeout = 1.5.seconds) })
        assertTrue(start.elapsedNow() < 4.seconds)
        assertTrue(c.isActive, "only the command's channel was closed")
        assertEquals("ok\n", c.run("echo ok").text)
    }

    @Test fun linesStreamAndEnd() = runBlocking<Unit> {
        val c = connect()
        val got = withTimeout(10_000) {
            c.lines("for i in 1 2 3; do echo line\$i; sleep 0.3; done; printf 'no newline'", idle = 5.seconds).toList()
        }
        assertEquals(listOf("line1", "line2", "line3"), got)

        val seen = mutableListOf<String>()
        val e = assertFailsWith<SSHError.Command> {
            c.lines("echo a; echo first >&2; printf 'it broke' >&2; exit 4", idle = 5.seconds).collect { seen += it }
        }
        assertEquals(listOf("a"), seen)
        assertEquals(4, e.code)
        assertEquals("first it broke", e.message)
        assertTrue(c.isActive)
    }

    /** No output for `idle`: taken for dead, the connection closed. */
    @Test fun linesIdle() = runBlocking<Unit> {
        val c = connect()
        val start = TimeSource.Monotonic.markNow()
        val e = assertFailsWith<SSHError> {
            c.lines("echo one; sleep 30", idle = 3.seconds).collect {}
        }
        assertSame(SSHError.Timeout, e)
        assertTrue(start.elapsedNow() < 8.seconds, "${start.elapsedNow()}")
        assertFalse(c.isActive)
        assertTrue(c.lookedBlocked)
    }

    /** Stopping the collector closes the command's channel (the remote loop dies of it), and the connection stays. */
    @Test fun cancelledLinesClosesItsChannel() = runBlocking<Unit> {
        val c = connect()
        val marker = "tick-" + Random.nextInt(1_000_000, 9_999_999)
        val first = withTimeout(10_000) {
            c.lines("echo start; while :; do echo $marker; sleep 0.2; done", idle = 10.seconds).take(3).toList()
        }
        assertEquals(listOf("start", marker, marker), first)
        val running = "ps -o args | grep -c '[${marker[0]}]${marker.drop(1)}' || true"
        var left = -1
        for (i in 1..20) {
            delay(250)
            left = c.run(running).text.trim().toInt()
            if (left == 0) break
        }
        assertEquals(0, left, "the remote loop still runs: its channel wasn't closed")
        assertTrue(c.isActive)
        // the same with the coroutine cancelled from outside
        val job = async { c.lines("while :; do echo $marker; sleep 0.2; done", idle = 10.seconds).collect {} }
        delay(1_000)
        assertTrue(c.run(running).text.trim().toInt() > 0)
        job.cancel()
        for (i in 1..20) {
            delay(250)
            left = c.run(running).text.trim().toInt()
            if (left == 0) break
        }
        assertEquals(0, left)
    }

    @Test fun jumpConnection() = runBlocking<Unit> {
        val jump = connect()
        val inner = jumped(jump)
        assertTrue(inner.isActive)
        assertSame(jump, inner.jump)
        val ip = inner.run("hostname -i").text.trim().split(" ").first()
        assertEquals(env("VPNSYNC_SSH_TARGET_IP"), ip)
        assertNotEquals(jump.run("hostname").text, inner.run("hostname").text)
        assertEquals("piped", inner.lines("echo piped", idle = 5.seconds).first())
        // closing the inner one leaves the jump server's connection open
        inner.close()
        assertFalse(inner.isActive)
        assertTrue(jump.isActive)
        assertEquals(0, jump.run("true").code)
    }

    @Test fun jumpWithWrongPin() = runBlocking<Unit> {
        val jump = connect()
        assertSame(SSHError.HostKeyMismatch, assertFailsWith<SSHError> { jumped(jump, hostKey = env("VPNSYNC_SSH_HOSTKEY")) })
        assertTrue(jump.isActive)
        // closing the jump server's connection takes the inner one with it
        val inner = jumped(jump)
        jump.close()
        delay(500)
        assertFalse(inner.isActive)
    }

    @Test fun afterCloseNothingIsSent() = runBlocking<Unit> {
        val c = connect()
        c.close()
        assertFalse(c.isActive)
        assertFalse(c.lookedBlocked)
        val e = assertFailsWith<NotSent> { c.run("true") }
        assertSame(SSHError.Closed, e.error)
    }

    /** A server that stops answering while a command streams: asked after `ask`, then closed as silent. */
    @Test fun silenceIsNoticed() = runBlocking<Unit> {
        val container = env("VPNSYNC_SSH_TARGET_CONTAINER")
        val jump = connect()
        val inner = jumped(jump)
        val lines = mutableListOf<String>()
        val start = TimeSource.Monotonic.markNow()
        try {
            val e = assertFailsWith<SSHError> {
                inner.lines("while :; do echo x; sleep 1; done", idle = 25.seconds, ask = 3.seconds).collect {
                    lines += it
                    if (lines.size == 2) docker("pause", container)
                }
            }
            assertSame(SSHError.Timeout, e)
        } finally {
            docker("unpause", container)
        }
        assertTrue(start.elapsedNow() < 20.seconds, "noticed in ${start.elapsedNow()}")
        assertFalse(inner.isActive)
        assertTrue(inner.lookedBlocked)
        assertTrue(jump.isActive, "the jump server's connection is another one")
    }

    @Test fun fetchHostKeyWithoutPin() = runBlocking<Unit> {
        val before = accepted(env("VPNSYNC_SSH_JUMP_CONTAINER"))
        val k = HostKey.fetch(host, port, 8.seconds)
        assertEquals(env("VPNSYNC_SSH_HOSTKEY"), k.line)
        assertEquals(env("VPNSYNC_SSH_HOSTKEY_FP"), k.fingerprint)
        delay(300)
        assertEquals(before, accepted(env("VPNSYNC_SSH_JUMP_CONTAINER")), "no login")
        val free = ServerSocket(0).use { it.localPort }
        assertIs<ConnectException>(assertFailsWith<Exception> { HostKey.fetch(host, free, 3.seconds) })
    }

    /** The dial race for real: the normal port refuses, the second port logs in and is the one given back. */
    @Test fun dialFindsTheSecondPort() = runBlocking<Unit> {
        val free = ServerSocket(0).use { it.localPort }
        val d = Dialer.direct(listOf("127.0.0.1"), free, port, null, user, key(), env("VPNSYNC_SSH_HOSTKEY"), 8.seconds)
        opened += d.dialed.connection
        assertEquals(port, d.dialed.port)
        assertEquals(port, d.remember)
        assertEquals(port, d.dialed.connection.port)
        assertEquals(0, d.dialed.connection.run("true").code)
        // both ports answer: the first one wins and only one connection is left open
        val before = accepted(env("VPNSYNC_SSH_JUMP_CONTAINER"))
        val w = Dialer.dial(listOf("127.0.0.1", "localhost"), listOf(port), user, key(), env("VPNSYNC_SSH_HOSTKEY"))
        opened += w.connection
        assertEquals("127.0.0.1", w.host)
        delay(3_500)
        assertEquals(before + 1, accepted(env("VPNSYNC_SSH_JUMP_CONTAINER")), "the second address was never logged in to")
    }
}
