package local.vpnsync.link

import java.io.File
import java.nio.file.Files
import java.util.concurrent.Executors
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets
import org.junit.Assume

/**
 * The Linux computer's engine with a script standing in for pkexec and the helper, and folders of its own for /sys and
 * the helper's status file. What the real helper does is in tests/server/test_link.sh.
 */
class LinuxLinkTest {
    private val windows = "win" in System.getProperty("os.name").lowercase()
    private val dir: File = Files.createTempDirectory("vpn-sync-link").toFile()
    private val root = File(dir, "root")
    private val paths = LinuxPaths(root)
    private val prefs = MemoryPrefs()
    private val secrets = MemorySecrets()
    private var bundle = mapOf(
        "vpn-sync-link" to "#!/bin/bash\n# one\necho 'a  b'\n", "local.vpnsync.link.policy" to "<policy/>\n",
        "vpn-sync-link.service" to "[Service]\n", "vpn-sync-link-block.service" to "[Unit]\n",
    )
    private var clock = 1_800_000_000_000L
    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val scope = CoroutineScope(main + SupervisorJob())
    private val script = File(dir, "pkexec.sh")

    init {
        script.writeText(
            """
            d='${dir.path}'
            echo "${'$'}*" >> "${'$'}d/args"
            code=''; [ ! -f "${'$'}d/code" ] || code=${'$'}(cat "${'$'}d/code")
            if [ "${'$'}1" = /bin/sh ]; then
              cat > "${'$'}d/script"
              [ -z "${'$'}code" ] || exit ${'$'}code
              sed "s,/usr/,${'$'}d/root/usr/,g; s,/etc/systemd,${'$'}d/root/etc/systemd,g" "${'$'}d/script" | /bin/sh
              exit ${'$'}?
            fi
            [ "${'$'}2" != up ] || cat > "${'$'}d/stdin"
            if [ -f "${'$'}d/code-${'$'}2" ]; then echo "vpn-sync-link: ${'$'}(cat "${'$'}d/message" 2>/dev/null)" >&2; exit ${'$'}(cat "${'$'}d/code-${'$'}2"); fi
            net="${'$'}d/root/sys/class/net/vpnsync" run="${'$'}d/root/run/vpn-sync-link"
            case ${'$'}2 in
            up) mkdir -p "${'$'}net/statistics" "${'$'}run"; echo 100 > "${'$'}net/statistics/rx_bytes"; echo 200 > "${'$'}net/statistics/tx_bytes"
                block=no; case "${'$'}*" in *--block*) block=yes ;; esac
                printf 'backend=nm\nblock=%s\nstart=no\npeer=%s\nsince=1000\n' ${'$'}block "${'$'}(sed -n 's/^PublicKey = //p' "${'$'}d/stdin")" > "${'$'}run/status" ;;
            down|remove) rm -rf "${'$'}net" "${'$'}run" ;;
            esac
            """.trimIndent() + "\n",
        )
    }

    @AfterTest fun clean() { scope.cancel(); main.close(); dir.deleteRecursively() }

    private fun engine() = LinuxLink(prefs, paths, listOf("/bin/sh", script.path), { bundle[it]?.toByteArray() }, { clock }, Dispatchers.IO)

    private fun installed() { paths.folder.mkdirs(); paths.helper.writeText("a package's\n") }
    private fun answer(command: String, code: Int, message: String = "") { File(dir, "code-$command").writeText("$code"); File(dir, "message").writeText(message) }
    private fun calls(): List<String> = File(dir, "args").let { f -> if (f.exists()) f.readLines().map { it.removePrefix("${paths.helper.path} ") } else emptyList() }
    private fun forgetCalls() { File(dir, "args").delete() }
    private fun tunnelGone() { paths.tunnel.deleteRecursively() }

    private fun conf(host: String, key: String) = profile(host).replace(Regex("PublicKey = .*"), "PublicKey = $key")

    /** The scripts are bash's and sh's: not on Windows. */
    private fun test(body: suspend CoroutineScope.() -> Unit) { Assume.assumeFalse(windows); runBlocking(main) { body() } }

    private suspend fun until(what: () -> Boolean) = withTimeout(10_000) { while (!what()) delay(20) }

    /** This computer set up as "pc" on Tokyo and Paris. */
    private fun device(engine: LinuxLink = engine()): LinuxDevice {
        secrets.set("this.Tokyo", conf("203.0.113.1", TOKYO_KEY))
        secrets.set("this.Paris", conf("203.0.113.2", PARIS_KEY))
        prefs.setString("this.profiles", "[\"Tokyo/pc\",\"Paris/pc\"]")
        return LinuxDevice(prefs, secrets, engine, scope, { clock }, Dispatchers.IO)
    }

    private suspend fun connected(linux: LinuxDevice) { installed(); linux.device.connect(); until { linux.device.link == LinkState.Connected }; forgetCalls() }

    @Test fun theProfileGoesInOnStdin() = test {
        installed()
        val e = engine()
        val conf = conf("203.0.113.1", TOKYO_KEY)
        e.up(conf, LinkOptions(block = true, atStart = true))
        assertEquals(conf, File(dir, "stdin").readText())
        assertEquals(listOf("up --block --start"), calls())
        assertFalse(calls().joinToString().contains("PrivateKey") || calls().joinToString().contains(TOKYO_KEY))
        e.up(conf, LinkOptions())
        assertEquals("up", calls().last())
    }

    @Test fun eachWayItFailsSaysSomething() = test {
        installed()
        val e = engine()
        suspend fun says(code: Int, message: String = ""): LinkFailed {
            answer("up", code, message)
            return assertFailsWith<LinkFailed> { e.up("x", LinkOptions()) }
        }
        assertEquals(LinkFailed.Why.NoName, says(11).why)
        assertEquals(LinkFailed.Why.Dismissed, says(126).why)
        for ((code, message, words) in listOf(
            Triple(2, "", "doesn't understand"), Triple(10, "this profile can't be used: x", "Get its profile again"), Triple(12, "", "nftables"),
            Triple(13, "neither NetworkManager nor wg-quick is here: install wireguard-tools", "Install wireguard-tools"),
            Triple(13, "wg-quick needs resolvconf for the VPN's name server", "openresolv"), Triple(13, "this computer's kernel has no WireGuard", "has no WireGuard"),
            Triple(13, "flock, ip or timeout is missing on this computer", "flock, ip or timeout"),
            Triple(14, "the tunnel didn't come up (RTNETLINK answers: File exists)", "The VPN didn't come up. (RTNETLINK answers: File exists)"),
            Triple(14, "the tunnel didn't come up", "Try again"), Triple(15, "", "still going on"), Triple(127, "", "permission"), Triple(1, "odd", "(odd)"),
        )) {
            val f = says(code, message)
            assertEquals(LinkFailed.Why.Other, f.why, "$code")
            assertTrue(words in f.sentence!!, "$code $message: ${f.sentence}")
        }
        paths.helper.delete()
        assertTrue("isn't installed" in says(127).sentence!!)
    }

    @Test fun noPkexecIsSaid() = test {
        installed()
        val e = LinuxLink(prefs, paths, listOf("$dir/no-such-program"), { null }, { clock }, Dispatchers.IO)
        assertTrue("pkexec" in assertFailsWith<LinkFailed> { e.up("x", LinkOptions()) }.sentence!!)
    }

    @Test fun theNumbersComeFromSys() = test {
        installed()
        val e = engine()
        assertNull(e.stats())
        e.up(conf("203.0.113.1", TOKYO_KEY), LinkOptions())
        val first = e.stats()!!
        assertEquals(LinkStats(100, 200, clock), first)
        // nothing more came in: the server last answered then
        val then = clock; clock += 60_000
        assertEquals(then, e.stats()!!.answered)
        File(paths.tunnel, "statistics/rx_bytes").writeText("132\n")
        assertEquals(clock, e.stats()!!.answered)
        e.down()
        assertNull(e.stats())
    }

    @Test fun downAsksNothingWhenThereIsNothing() = test {
        installed()
        val e = engine()
        e.down()
        assertEquals(emptyList(), calls())
        e.up(conf("203.0.113.1", TOKYO_KEY), LinkOptions())
        e.down()
        assertEquals(listOf("up", "down"), calls())
        e.down()
        assertEquals(2, calls().size)
        // one that didn't come up leaves nothing to take down either
        answer("up", 14); assertFailsWith<LinkFailed> { e.up("x", LinkOptions()) }
        e.down()
        assertEquals(3, calls().size)
    }

    @Test fun theBlockWithTheTunnelGoneStays() = test {
        val linux = device(); linux.block(true)
        connected(linux)
        tunnelGone()
        until { linux.device.link == LinkState.NoAnswer }
        delay(2_500)
        assertEquals(LinkState.NoAnswer, linux.device.link)
        assertTrue(linux.device.blocks)
        assertEquals(emptyList(), calls(), "no down: that would lift the block")
        linux.device.disconnect()
        until { calls() == listOf("down") }
        assertEquals(LinkState.Off, linux.device.link)
    }

    @Test fun aTunnelThatGoesByItselfKeepsWhatStartsWithTheComputer() = test {
        val linux = device()
        connected(linux)
        paths.tunnel.deleteRecursively(); File(root, "run").deleteRecursively()
        until { linux.device.link == LinkState.Off }
        assertEquals(LinkNote.TakenOver, linux.device.note)
        assertEquals(emptyList(), calls())
        // switching it off then takes away what the computer would still connect with
        linux.device.connectAtStart(false)
        until { calls() == listOf("down") }
    }

    @Test fun aServerThatFailsWhileTheBlockIsOnLeavesWhatWasThere() = test {
        val linux = device(); linux.block(true)
        connected(linux)
        answer("up", 14, "the tunnel didn't come up (no route)")
        linux.device.choose(linux.device.entry("Paris")!!)
        until { linux.device.detail != null }
        until { linux.device.link == LinkState.Connected }
        assertEquals("Tokyo", linux.device.chosen!!.server)
        assertTrue("no route" in linux.device.detail!!)
        assertFalse("down" in calls(), "the block stays until Disconnect")
    }

    @Test fun aClosedPasswordWindowIsNotAnError() = test {
        installed()
        val linux = device()
        answer("up", 126)
        linux.device.connect()
        until { calls().isNotEmpty() && linux.device.link == LinkState.Off }
        assertNull(linux.device.note); assertNull(linux.device.detail)
        assertEquals(listOf("up"), calls())
        // with a tunnel up: it stays, whether it was another server or Disconnect
        File(dir, "code-up").delete()
        connected(linux)
        answer("up", 126)
        linux.device.choose(linux.device.entry("Paris")!!)
        until { calls() == listOf("up") && linux.device.chosen!!.server == "Tokyo" && linux.device.link == LinkState.Connected }
        forgetCalls()
        answer("down", 126)
        linux.device.disconnect()
        until { calls() == listOf("down") && linux.device.link == LinkState.Connected }
        assertNull(linux.device.note)
    }

    @Test fun aTunnelThatIsThereAtTheStartIsShownAsConnected() = test {
        installed()
        engine().up(conf("203.0.113.2", PARIS_KEY), LinkOptions(block = true))          // (as vpn-sync-link.service would)
        forgetCalls()
        val linux = device()
        linux.resume()
        until { linux.device.link == LinkState.Connected }
        assertEquals("Paris", linux.device.chosen!!.server)          // (by the server's key, not the one last chosen)
        assertEquals(1_000_000, linux.device.since)
        until { linux.device.endpoint == "203.0.113.2:443" }
        assertEquals(emptyList(), calls(), "nothing is put up again")
    }

    @Test fun onlyTheBlockAtTheStartSaysNoAnswer() = test {
        installed()
        File(root, "run/vpn-sync-link").mkdirs(); paths.status.writeText("backend=\nblock=yes\nstart=yes\npeer=\nsince=1\n")
        val linux = device()
        linux.resume()
        until { linux.device.link == LinkState.NoAnswer }
        linux.device.disconnect()
        until { calls() == listOf("down") }
    }

    @Test fun atTheStartItConnectsOnlyIfTheComputerWasToAndDidNot() = test {
        installed()
        prefs.setBool("this.on", true)
        val linux = device()
        linux.resume(); delay(200)
        assertEquals(LinkState.Off, linux.device.link); assertEquals(emptyList(), calls())
        prefs.setBool("this.on", true); prefs.setBool("this.atStart", true)
        val again = device()
        again.resume()
        until { again.device.link == LinkState.Connected }
        assertEquals(listOf("up --start"), calls())
    }

    @Test fun connectAtStartIsSwitchedWithoutConnectingAgain() = test {
        val linux = device()
        connected(linux)
        linux.device.connectAtStart(true)
        until { calls() == listOf("start on") }
        linux.device.connectAtStart(false)
        until { calls() == listOf("start on", "start off") }
        // the block is a choice of the tunnel: it goes up again with it
        forgetCalls()
        linux.block(true)
        until { calls() == listOf("up --block") }
    }

    @Test fun thePortCheckWaitsWhileItWouldGoThroughTheVpn() = test {
        val linux = device()
        assertFalse(linux.device.probesInside())
        connected(linux)
        assertTrue(linux.device.probesInside())
        linux.block(true); until { paths.status.exists() && "block=yes" in paths.status.readText() }
        tunnelGone()
        assertTrue(linux.device.probesInside(), "the block alone refuses the probes")
        linux.device.disconnect(); until { !paths.status.exists() }
        assertFalse(linux.device.probesInside())
    }

    @Test fun theTarGzInstallsItWithThePasswordAndAnUpdateBringsItAgain() = test {
        val e = engine()
        assertFalse(e.allowed())
        assertTrue("to install" in e.installNote()!!)
        File(dir, "code").writeText("126")
        assertEquals(LinkFailed.Why.Dismissed, assertFailsWith<LinkFailed> { e.ask() }.why)
        File(dir, "code").writeText("1")
        assertTrue("couldn't be installed" in assertFailsWith<LinkFailed> { e.ask() }.sentence!!)
        File(dir, "code").delete()
        assertTrue(e.ask())
        assertEquals("/bin/sh -s", calls().last())
        for ((file, at) in listOf("vpn-sync-link" to paths.helper, "local.vpnsync.link.policy" to paths.policy, "vpn-sync-link.service" to File(paths.units, "vpn-sync-link.service")))
            assertContentEquals(bundle[file]!!.toByteArray(), at.readBytes(), file)
        assertTrue(paths.helper.canExecute()); assertTrue(paths.fromArchive.exists()); assertTrue(e.allowed()); assertNull(e.installNote())

        bundle = bundle + ("vpn-sync-link" to "#!/bin/bash\n# two\n")
        assertFalse(e.allowed())
        assertTrue("to update" in e.installNote()!!)
        assertTrue(e.ask())
        assertEquals("#!/bin/bash\n# two\n", paths.helper.readText())

        // what a package brought stays as it is, and isn't installed over
        paths.fromArchive.delete(); paths.helper.writeText("a package's\n")
        assertTrue(e.allowed())
        forgetCalls()
        assertTrue(e.ask()); assertEquals(emptyList(), calls())
        e.removeInstalled(); assertEquals(emptyList(), calls())
        paths.fromArchive.writeText("")
        e.removeInstalled(); assertEquals(listOf("remove"), calls())
    }

    @Test fun stopUsingTakesAwayWhatTheAppInstalledOnceItIsDown() = test {
        val linux = device()
        linux.device.connect()
        until { linux.device.link == LinkState.Connected }
        forgetCalls()
        linux.device.stopUsing()
        until { "remove" in calls() }
        assertEquals("remove", calls().last())
        assertTrue("down" in calls())
    }

    @Test fun connectWithoutTheHelperInstallsItFirst() = test {
        val linux = device()
        assertNotNull(linux.device.warning())
        linux.device.connect()
        until { linux.device.link == LinkState.Connected }
        assertEquals(listOf("/bin/sh -s", "up"), calls())
        assertNull(linux.device.warning())
    }

    @Test fun whatTheAppCarriesCanGoIntoTheScript() {
        // (the real files, as desktopApp carries them: a last line with its end, or the install would differ from them)
        val folder = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "desktopApp/linux/link") }.first { it.isDirectory }
        for (name in bundle.keys) assertTrue(File(folder, name).readText().endsWith("\n"), name)
    }

    private companion object {
        const val TOKYO_KEY = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        const val PARIS_KEY = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA="
    }
}
