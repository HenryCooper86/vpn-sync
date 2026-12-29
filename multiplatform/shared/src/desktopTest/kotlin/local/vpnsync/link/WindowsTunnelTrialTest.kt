package local.vpnsync.link

import java.io.File
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.security.SecureRandom
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.delay
import local.vpnsync.Strings
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.junit.Assume

/**
 * [WindowsLink] with the real [WindowsTunnel] and the real vpn-sync-tunnel.exe, on a Windows that may be thrown away, as an
 * administrator who isn't asked (GitHub's; tests.yml's job "wintunnel", which sets both variables). The server is
 * wintunnel/trial's, built as a program of its own. What the service lets whom do, and what the block holds against, is
 * that trial's to show; this shows that the app's side drives it.
 */
class WindowsTunnelTrialTest {
    private val folder = System.getenv("VPNSYNC_TUNNEL_TRIAL")
    private val serverProgram = System.getenv("VPNSYNC_TUNNEL_SERVER")

    private fun step(what: String) = println("ok   $what")
    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
    private fun base64(b: ByteArray) = Base64.getEncoder().encodeToString(b)

    /** What a page says, asked without any proxy; "" when it can't be reached. */
    private fun page(address: String): String = try {
        Socket().use { s ->
            s.connect(InetSocketAddress(address, 80), 4_000)
            s.soTimeout = 4_000
            s.getOutputStream().write("GET / HTTP/1.0\r\nHost: $address\r\n\r\n".toByteArray())
            s.getInputStream().readBytes().decodeToString().substringAfter("\r\n\r\n")
        }
    } catch (_: java.io.IOException) { "" }

    /** Whether 1.1.1.1 is reached from the network card's own address, past the tunnel. */
    private fun past(card: InetAddress): Boolean = try {
        Socket().use { s -> s.bind(InetSocketAddress(card, 0)); s.connect(InetSocketAddress("1.1.1.1", 443), 2_000); true }
    } catch (_: java.io.IOException) { false }

    @Test fun theRealProgram() {
        Assume.assumeTrue(folder != null && serverProgram != null)
        Strings.language = Strings.Language.English
        runBlocking { Strings.load() }
        // (a question to Windows that fails says 0, which is taken for Intel's: here, on an x64 one, it has to be answered)
        assertEquals(0x8664, WindowsTunnel.nativeMachine())
        val machine = WindowsTunnel.arch(WindowsTunnel.nativeMachine())
        val system = WindowsTunnel(File(folder, machine))
        val app = File.createTempFile("VPN Sync ", ".exe")
        val link = WindowsLink(system, app.absolutePath, freshMs = 0)
        var server: Process? = null
        try { runBlocking {
            assertTrue(system.present, "the files in $folder/$machine")
            assertTrue(system.userSid().startsWith("S-1-5-"), system.userSid())
            assertEquals("no", link.look()!!.installed)
            assertTrue("asks once" in link.installNote()!!)
            step("not installed, on ${machine}")

            assertTrue(link.ask())
            link.look()!!.let { assertEquals("yes", it.installed); assertTrue(it.mine); assertEquals("off", it.state); assertEquals("no", it.block) }
            // (the program itself says so, and nothing here does in its place)
            assertTrue("installed=yes" in system.run(listOf("status"), null, 30).out)
            assertTrue(link.allowed())
            step("installed, through Windows' runas")

            val random = SecureRandom()
            val client = X25519PrivateKeyParameters(random)
            val its = X25519PrivateKeyParameters(random)
            val shared = ByteArray(32).also(random::nextBytes)
            val port = DatagramSocket(0).use { it.localPort }
            val card = DatagramSocket().use { it.connect(InetAddress.getByName("1.1.1.1"), 443); it.localAddress }
            val p = ProcessBuilder(serverProgram).redirectErrorStream(true)
            p.environment()["TRIAL_SERVER"] = "${hex(its.encoded)},${hex(client.generatePublicKey().encoded)},${hex(shared)},$port"
            val running = p.start().also { server = it }
            val said = running.inputStream.bufferedReader()
            assertEquals("ready", generateSequence { said.readLine() }.firstOrNull { it == "ready" }, "the server")
            // (one whose words nobody reads stops at some point)
            Thread { try { said.forEachLine {} } catch (_: java.io.IOException) {} }.apply { isDaemon = true; start() }
            fun profile(endpoint: String, ways: String = "0.0.0.0/0, ::/0") = "[Interface]\nAddress = 10.66.0.2/24, fd66::2/64\nDNS = 10.66.0.1\nPrivateKey = ${base64(client.encoded)}\n\n" +
                "[Peer]\nPublicKey = ${base64(its.generatePublicKey().encoded)}\nPresharedKey = ${base64(shared)}\nAllowedIPs = $ways\nEndpoint = $endpoint\nPersistentKeepalive = 25\n"
            val good = profile("${card.hostAddress}:$port")
            assertTrue(past(card), "without this, nothing below would say anything")

            link.up(good, LinkOptions())
            link.status!!.let { assertEquals("on", it.state); assertEquals("no", it.block); assertEquals(base64(its.generatePublicKey().encoded), it.peer); assertNotNull(it.since) }
            assertTrue(link.isUp())
            assertEquals("inside", page("198.51.100.7"))
            step("connected: a page through the tunnel")

            val first = link.stats()!!
            assertTrue(first.received > 0 && first.answered > 0, "$first")
            assertEquals("inside", page("198.51.100.7"))
            delay(500)
            val next = link.stats()!!
            assertTrue(next.received > first.received && next.sent > first.sent, "$first then $next")
            assertFalse(next.blocks)
            assertTrue(past(card), "without the block a program can go past it")
            step("the numbers rise: ${first.received} to ${next.received} received, ${first.sent} to ${next.sent} sent")

            link.up(good, LinkOptions(block = true))
            assertEquals("yes", link.status!!.block); assertTrue(link.blocked()); assertTrue(link.stats()!!.blocks)
            assertEquals("inside", page("198.51.100.7"))
            assertFalse(past(card), "the block")
            step("the block is on: nothing gets past")

            link.startAtBoot(true); assertTrue(link.status!!.start)
            link.startAtBoot(false); assertFalse(link.status!!.start)
            step("connect at the start: on and off")

            assertTrue("Switch the block off" in assertFailsWith<LinkFailed> { link.up(profile("${card.hostAddress}:$port", "10.66.0.0/24"), LinkOptions(block = true)) }.sentence!!)
            assertTrue("Get its profile again" in assertFailsWith<LinkFailed> { link.up("nothing", LinkOptions()) }.sentence!!)
            assertEquals(LinkFailed.Why.NoName, assertFailsWith<LinkFailed> { link.up(profile("nowhere.invalid:1"), LinkOptions(block = true)) }.why)
            assertEquals("on", link.status!!.state); assertEquals("yes", link.status!!.block)
            step("what is refused leaves what was up")

            link.down()
            link.status!!.let { assertEquals("off", it.state); assertEquals("no", it.block); assertFalse(it.start) }
            assertFalse(link.isUp() || link.blocked())
            assertTrue(past(card), "the outside is there again")
            step("disconnected")

            link.remove()
            assertEquals("no", link.status!!.installed)
            assertFalse(system.installed && "installed=no" !in system.run(listOf("status"), null, 30).out)
            step("removed")
        } } finally {
            server?.destroyForcibly()
            // (whatever failed: nothing of it stays connected)
            if (system.installed) system.elevated(listOf("remove"))
            app.delete()
        }
    }
}
