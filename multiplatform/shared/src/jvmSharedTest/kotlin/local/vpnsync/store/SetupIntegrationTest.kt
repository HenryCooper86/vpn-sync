package local.vpnsync.store

import java.io.File
import java.util.concurrent.Executors
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.runBlocking
import local.vpnsync.model.SetupChoices
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.ssh.ExportedServer
import org.junit.Assume.assumeTrue

/**
 * Set Up This Server for real: the app's own SSH and Kotlin code against a Debian or Ubuntu container with systemd and
 * sshd (VPNSYNC_SETUP_TEST=1, with VPNSYNC_SETUP_HOST/PORT/USER/KEY/HOSTKEY; see docs/multiplatform-app.md). Skipped otherwise.
 */
class SetupIntegrationTest {
    private fun env(n: String) = System.getenv(n) ?: error("$n isn't set")

    @Test fun aFreshServerIsSetUpFromTheApp() {
        assumeTrue("VPNSYNC_SETUP_TEST=1 runs this", System.getenv("VPNSYNC_SETUP_TEST") == "1")
        Executors.newSingleThreadExecutor().asCoroutineDispatcher().use { main ->
            val p = MemoryPlatform().apply { prefs.setBool("lockEnabled", false) }
            val s = Store(platform = p, main = main)
            try {
                runBlocking {
                    s.importExported(listOf(ExportedServer("box", env("VPNSYNC_SETUP_HOST"), env("VPNSYNC_SETUP_USER"), env("VPNSYNC_SETUP_PORT").toInt(),
                        hostKey = env("VPNSYNC_SETUP_HOSTKEY"), key = File(env("VPNSYNC_SETUP_KEY")).readText())))
                    s.live["box"]!!.stop()
                    val probe = s.probeServer("box")
                    println("PROBE $probe")
                    assertTrue(probe.fresh && !probe.tools && probe.supported)
                    var choices = SetupChoices.defaults(probe)
                    if (System.getenv("VPNSYNC_SETUP_NO_REALITY") == "1") choices = choices.copy(reality = false).placed(probe)
                    if (System.getenv("VPNSYNC_SETUP_NO_WG") == "1") choices = choices.copy(wireguard = false)
                    assertEquals(null, choices.problem(probe))
                    val log = File(System.getenv("VPNSYNC_SETUP_LOG") ?: "/dev/null").let { f -> { l: String -> println(l); if (f.path != "/dev/null") f.appendText(l + "\n") } }
                    val out = s.setUpServer("box", choices.arguments(probe), log)
                    println("OUTCOME $out")
                    assertTrue(out.ports.isNotEmpty())
                    val after = s.probeServer("box")
                    println("AFTER $after")
                    assertTrue(after.tools)
                    val devices = s.run("box", "/usr/local/sbin/vpn-export-profiles --list").text
                    println("DEVICES $devices")
                    assertTrue(devices.contains("client"))
                    // the update path, on the installed server
                    s.setUpServer("box", local.vpnsync.model.SetupCommand.toolsOnly, log)
                }
            } finally { s.end() }
        }
    }
}
