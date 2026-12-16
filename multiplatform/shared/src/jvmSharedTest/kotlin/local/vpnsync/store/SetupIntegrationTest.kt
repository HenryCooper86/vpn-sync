package local.vpnsync.store

import java.io.File
import java.util.concurrent.Executors
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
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

    /**
     * VPNSYNC_SETUP_CUT=1: as on a phone that goes to the background as soon as the installer prints its first line,
     * every connection is closed for a minute (VPNSYNC_SETUP_CUT_FOR seconds), and then the run is followed on.
     * Meanwhile another connection looks at the server: the installer goes on (or has finished by itself, with its
     * exit code).
     */
    private suspend fun cutInTheMiddle(s: Store, arguments: List<String>, client: String?, log: (String) -> Unit): SetupOutcome {
        val r = withContext(s.main) { s.startSetUp("box", arguments, client, log) }
        while (r.active && r.lines < 1) delay(100)
        withContext(s.main) { s.wentToBackground() }
        println("CUT after ${r.lines} lines")
        val look = Store(platform = MemoryPlatform().apply { prefs.setBool("lockEnabled", false) }, main = s.main)
        try {
            look.importExported(listOf(ExportedServer("box", env("VPNSYNC_SETUP_HOST"), env("VPNSYNC_SETUP_USER"), env("VPNSYNC_SETUP_PORT").toInt(),
                hostKey = env("VPNSYNC_SETUP_HOSTKEY"), key = File(env("VPNSYNC_SETUP_KEY")).readText())))
            withContext(s.main) { look.live["box"]!!.stop() }
            val looks = maxOf(1, (System.getenv("VPNSYNC_SETUP_CUT_FOR")?.toIntOrNull() ?: 60) / 10)
            for (i in 1..looks) {
                val seen = look.run("box", "bash -c 'ps -eo pid,sid,args | grep -E \"[v]pn-sync-setup/[0-9a-f]+/(run|bundle/install.sh)\"; cat /var/lib/vpn-sync-setup/*/rc 2>/dev/null; wc -l /var/lib/vpn-sync-setup/*/log'").text
                println("WHILE CUT ($i)\n$seen")
                assertTrue(seen.contains("/run") || seen.lines().any { it.trim().toIntOrNull() != null }, "the installer goes on while nobody follows, or has ended with its exit code")
                if (looks > 1) delay(10_000)
            }
        } finally { look.end() }
        withContext(s.main) { s.becameActive(); s.live["box"]!!.stop() }
        r.job?.join()
        println("PHASE ${r.phase} ${r.error ?: ""}")
        assertEquals(SetupRun.Phase.Finished, r.phase)
        assertEquals(1, r.output.count { it == "SETUP_OK" }, "every line once")
        assertEquals(1, r.output.count { it.startsWith("==> Installing helper packages") }, "the first line once too")
        return r.outcome!!
    }

    @Test fun aFreshServerIsSetUpFromTheApp() {
        assumeTrue("VPNSYNC_SETUP_TEST=1 runs this", System.getenv("VPNSYNC_SETUP_TEST") == "1")
        Executors.newSingleThreadExecutor().asCoroutineDispatcher().use { main ->
            val p = MemoryPlatform().apply { prefs.setBool("lockEnabled", false); prefs.setBool("checkNewVersions", false) }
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
                    val client = if (choices.installsVPN(probe)) choices.client else null
                    val out = if (System.getenv("VPNSYNC_SETUP_CUT") == "1") cutInTheMiddle(s, choices.arguments(probe), client, log)
                              else s.setUpServer("box", choices.arguments(probe), client, log)
                    println("OUTCOME $out")
                    assertTrue(out.ports.isNotEmpty())
                    val after = s.probeServer("box")
                    println("AFTER $after")
                    assertTrue(after.tools)
                    val devices = s.run("box", "/usr/local/sbin/vpn-export-profiles --list").text
                    println("DEVICES $devices")
                    assertTrue(devices.contains("client"))
                    // the update path, on the installed server
                    s.setUpServer("box", local.vpnsync.model.SetupCommand.toolsOnly, onLine = log)
                    // nothing of the runs is left on the server
                    assertEquals("", s.run("box", "ls -A /var/lib/vpn-sync-setup | grep -v '^lock${'$'}' || true").text.trim())
                }
            } finally { s.end() }
        }
    }
}
