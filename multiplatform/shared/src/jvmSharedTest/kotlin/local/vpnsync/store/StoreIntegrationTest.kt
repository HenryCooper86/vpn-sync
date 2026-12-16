package local.vpnsync.store

import java.io.File
import java.util.concurrent.Executors
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import local.vpnsync.model.SSHError
import local.vpnsync.model.StoreError
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.ssh.ExportedServer
import org.junit.Assume.assumeTrue
import org.junit.Before

/**
 * The store over real SSH, against the sshd containers multiplatform/scripts/ssh-test.sh starts (VPNSYNC_SSH_TEST=1):
 * a server through its jump server, a pin that doesn't match, a server added by hand that has no server tools (it is saved, and says it needs setting up).
 * Skipped otherwise.
 */
class StoreIntegrationTest {
    private fun env(name: String): String = System.getenv(name) ?: error("$name isn't set (run scripts/ssh-test.sh)")

    @Before fun only() {
        assumeTrue("VPNSYNC_SSH_TEST=1 (scripts/ssh-test.sh) runs these", System.getenv("VPNSYNC_SSH_TEST") == "1")
    }

    private fun withStore(body: suspend (Store) -> Unit): Unit = Executors.newSingleThreadExecutor().asCoroutineDispatcher().use { main ->
        val p = MemoryPlatform()
        p.prefs.setBool("lockEnabled", false)
        val s = Store(platform = p, main = main)
        try { runBlocking { body(s) } } finally { s.end() }
    }

    private val pem get() = File(env("VPNSYNC_SSH_KEY")).readText()
    private fun jump(hostKey: String = env("VPNSYNC_SSH_HOSTKEY")) =
        ExportedServer("jump", env("VPNSYNC_SSH_HOST"), env("VPNSYNC_SSH_USER"), env("VPNSYNC_SSH_PORT").toInt(), hostKey = hostKey, key = pem)
    private fun target() = ExportedServer("target", "192.0.2.1", env("VPNSYNC_SSH_USER"), 22, jump = "jump",
        privateIP = env("VPNSYNC_SSH_TARGET_IP"), hostKey = env("VPNSYNC_SSH_TARGET_HOSTKEY"), key = pem)

    private suspend fun quiet(s: Store) = withContext(s.main) { s.live.values.forEach { it.stop() } }     // no vpn-status here

    @Test fun throughTheJumpServer() = withStore { s ->
        s.importExported(listOf(jump(), target()))
        quiet(s)
        val c = s.connection("target")
        assertNotNull(c.jump, "through the jump server")
        val there = s.run("target", "cat /etc/hostname", root = false)
        val here = s.run("jump", "cat /etc/hostname", root = false)
        assertEquals(0, there.code)
        assertNotEquals(here.text, there.text, "two machines")
        assertEquals(c, s.connection("target"), "reused")
        assertEquals(env("VPNSYNC_SSH_PORT").toInt(), s.portInUse("jump"))
    }

    @Test fun aPinThatDoesntMatchStops() = withStore { s ->
        s.importExported(listOf(jump(hostKey = env("VPNSYNC_SSH_TARGET_HOSTKEY"))))
        quiet(s)
        assertFailsWith<SSHError.HostKeyMismatch> { s.connection("jump") }
    }

    @Test fun byHandWithoutTheServerTools() = withStore { s ->
        val offer = s.addServerByHand("bare", env("VPNSYNC_SSH_HOST"), env("VPNSYNC_SSH_PORT").toInt(), env("VPNSYNC_SSH_USER"), pem)
        assertEquals(env("VPNSYNC_SSH_HOSTKEY_FP"), offer.fingerprint)
        assertTrue(s.servers.isEmpty())
        // saved all the same: Set Up This Server puts the tools on it
        val added = s.addServer(offer)
        quiet(s)
        assertTrue(added.needsSetUp)
        assertEquals(listOf("bare"), s.servers.map { it.name })
        assertEquals(pem, s.platform.secrets.get("key.bare"))
    }
}
