@file:OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
package local.vpnsync.link

import androidx.compose.foundation.layout.Column
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.runComposeUiTest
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
import local.vpnsync.Strings
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets
import local.vpnsync.ui.link.LinuxAwayRow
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
        "90-vpn-sync-link" to "#!/bin/sh\n# a network\n",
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
              sed "s,/usr/,${'$'}d/root/usr/,g; s,/etc/systemd,${'$'}d/root/etc/systemd,g; s,/etc/NetworkManager,${'$'}d/root/etc/NetworkManager,g" "${'$'}d/script" | /bin/sh
              exit ${'$'}?
            fi
            case ${'$'}2 in up|trust) cat > "${'$'}d/stdin" ;; esac
            if [ -f "${'$'}d/code-${'$'}2" ]; then echo "vpn-sync-link: ${'$'}(cat "${'$'}d/message" 2>/dev/null)" >&2; exit ${'$'}(cat "${'$'}d/code-${'$'}2"); fi
            net="${'$'}d/root/sys/class/net/vpnsync" run="${'$'}d/root/run/vpn-sync-link"
            case ${'$'}2 in
            up) mkdir -p "${'$'}net/statistics" "${'$'}run"; echo 100 > "${'$'}net/statistics/rx_bytes"; echo 200 > "${'$'}net/statistics/tx_bytes"
                block=no; case "${'$'}*" in *--block*) block=yes ;; esac
                printf 'backend=nm\nblock=%s\nstart=no\npeer=%s\nsince=1000\n' ${'$'}block "${'$'}(sed -n 's/^PublicKey = //p' "${'$'}d/stdin")" > "${'$'}run/status" ;;
            down|remove) rm -rf "${'$'}net" "${'$'}run" ;;
            here) cat "${'$'}d/here" 2>/dev/null || exit 13 ;;
            esac
            """.trimIndent() + "\n",
        )
    }

    @AfterTest fun clean() { scope.cancel(); main.close(); dir.deleteRecursively() }

    private fun engine() = LinuxLink(prefs, paths, listOf("/bin/sh", script.path), listOf("/bin/sh", script.path), { bundle[it]?.toByteArray() }, { clock }, Dispatchers.IO)

    private fun installed() { paths.folder.mkdirs(); paths.helper.writeText("a package's\n") }
    private fun answer(command: String, code: Int, message: String = "") { File(dir, "code-$command").writeText("$code"); File(dir, "message").writeText(message) }
    private fun calls(): List<String> = File(dir, "args").let { f -> if (f.exists()) f.readLines().filter { it != "${paths.helper.path} here" }.map { it.removePrefix("${paths.helper.path} ") } else emptyList() }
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
        val e = LinuxLink(prefs, paths, listOf("$dir/no-such-program"), emptyList(), { null }, { clock }, Dispatchers.IO)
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
        tunnelGone()          // (its status stays: nobody took it down)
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
        for ((file, at) in listOf("vpn-sync-link" to paths.helper, "local.vpnsync.link.policy" to paths.policy, "vpn-sync-link.service" to File(paths.units, "vpn-sync-link.service"), "90-vpn-sync-link" to paths.dispatcher))
            assertContentEquals(bundle[file]!!.toByteArray(), at.readBytes(), file)
        assertTrue(paths.helper.canExecute()); assertTrue(paths.dispatcher.canExecute()); assertTrue(paths.fromArchive.exists()); assertTrue(e.allowed()); assertNull(e.installNote())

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

    // MARK: Wi-Fi that is trusted

    private fun hex(name: String) = name.encodeToByteArray().joinToString("") { "%02x".format(it) }
    /** What the helper says about the network: [net] as in its own words. */
    private fun network(net: String, vpn: Boolean = false, atWork: Boolean = true) {
        paths.networkManager.mkdirs()
        File(dir, "here").writeText("NET\t$net\nVPN\t${if (vpn) "yes" else "no"}\nAWAY\t${if (atWork) "yes" else "no"}\n")
    }
    private fun stdin() = File(dir, "stdin").readText()

    /** The helper decides for itself, with the app closed: as the apps' own decision, case by case. */
    @Test fun theHelperDecidesAsTheAppsDo() {
        Assume.assumeFalse(windows)
        val folder = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "desktopApp/linux/link") }.first { it.isDirectory }
        val decide = File(folder, "vpn-sync-link").readText().substringAfter("\ndecide() {").substringBefore("\n}\n").let { "decide() {$it\n}\n" }
        val names = listOf(hex("home"), hex("My \"5G\"\n\$(x)"), "ff00")
        val nets = names.map { Net.Wifi(it) } + listOf(Net.Wifi(null), Net.Wifi(hex("Home")), Net.Wifi(hex("hom")), Net.Wifi(hex("home") + "00"), Net.Wifi(hex("*")), Net.Other, Net.None)
        val script = StringBuilder(decide)
        val expected = mutableListOf<String>()
        for (list in listOf(names, emptyList())) for (net in nets) for (block in listOf(true, false)) for (other in listOf(true, false)) {
            val word = when (net) { is Net.Wifi -> "wifi:" + net.name.orEmpty(); Net.Other -> "other"; Net.None -> "" }
            fun yes(b: Boolean) = if (b) "yes" else "no"
            script.append("decide '$word' '${list.joinToString("\n")}' ${yes(block)} ${yes(other)}\n")
            expected += awayDecision(net, list, block, other).name.lowercase()
        }
        val p = ProcessBuilder("bash", "-c", script.toString()).start()
        assertEquals(expected, p.inputStream.bufferedReader().readLines())
        assertEquals(setOf("connect", "disconnect", "nothing"), expected.toSet())
    }

    @Test fun trustedNamesGoInAsHexWithTheProfile() = test {
        val linux = device(); installed(); network("other")
        linux.away.enable(true)
        until { linux.device.link == LinkState.Connected }          // (a cable: not a Wi-Fi that is trusted)
        assertEquals(listOf("trust on", "up"), calls()); assertTrue(linux.away.enabled)
        forgetCalls(); val odd = hex("a\n'\$(b)")
        network("wifi:$odd"); linux.away.trust(odd)
        until { linux.device.link == LinkState.Off && calls().size == 2 }
        assertEquals(listOf("trust on", "down"), calls())
        assertEquals("$odd\n" + conf("203.0.113.1", TOKYO_KEY), stdin())
        // no longer: this network isn't trusted then
        forgetCalls(); linux.away.forget(odd)
        until { linux.device.link == LinkState.Connected }
        assertEquals(listOf("trust on", "up"), calls())
        forgetCalls(); linux.away.enable(false)
        until { !linux.away.enabled }
        assertEquals(listOf("trust off"), calls()); assertEquals(LinkState.Connected, linux.device.link)
    }

    @Test fun withTheBlockItStaysConnectedWhereItIsTrusted() = test {
        val linux = device(); linux.block(true); connected(linux); network("wifi:" + hex("home"))
        linux.away.enable(true); until { linux.away.enabled }
        linux.away.trust(hex("home")); until { linux.away.names.isNotEmpty() }; delay(300)
        assertEquals(listOf("trust on --block", "trust on --block"), calls()); assertEquals(LinkState.Connected, linux.device.link)
    }

    @Test fun whatTheHelperTookDownIsNotAnotherVpnApp() = test {
        val linux = device(); connected(linux)
        paths.tunnel.deleteRecursively(); paths.status.delete()          // (as `network` on a trusted Wi-Fi, or `down` in a terminal)
        until { linux.device.link == LinkState.Off }
        assertNull(linux.device.note); assertEquals(emptyList(), calls(), "and nothing is run for it")
    }

    @Test fun whatTheHelperConnectsWithIsWhatWasChosenLast() = test {
        val linux = device(); installed(); network("wifi:" + hex("home"), vpn = true)
        linux.away.enable(true); until { linux.away.enabled }
        delay(300); assertEquals(LinkState.Off, linux.device.link, "another VPN isn't pushed out")
        assertEquals(listOf("trust on"), calls()); forgetCalls()
        linux.device.choose(linux.device.entry("Paris")!!)
        until { calls().size == 1 }; assertEquals("trust on", calls().single()); assertEquals(conf("203.0.113.2", PARIS_KEY), stdin())
        linux.block(true); until { calls().size == 2 }; assertEquals("trust on --block", calls().last())
        linux.device.connectAtStart(true); until { calls().size == 3 }; assertEquals("trust on --block --start", calls().last())
        // while it's connected `up` has told it
        linux.device.connect(); until { linux.device.link == LinkState.Connected }; delay(300)
        assertEquals(listOf("up --block --start"), calls().drop(3))
        linux.device.stopUsing(); until { !linux.away.enabled }
        assertEquals("trust off", calls().last { it != "remove" })
    }

    @Test fun whenItCannotBeSwitchedOnItStaysOffAndSaysWhy() = test {
        val linux = device(); installed(); network("other")
        answer("trust", 14, "nothing can be written to /var/lib/vpn-sync-link")
        linux.away.enable(true); until { linux.away.problem != null }
        assertFalse(linux.away.enabled); assertFalse("up" in calls())
        answer("trust", 126); linux.away.enable(true); until { linux.away.problem == null && calls().size == 2 }; delay(200)
        assertFalse(linux.away.enabled); assertNull(linux.away.problem)
    }

    @Test fun atTheAppsStartTheNetworkDecidesAndNotTheApp() = test {
        installed(); network("wifi:" + hex("home"))
        for (k in listOf("this.on", "this.atStart", "this.away")) prefs.setBool(k, true)
        val linux = device(); linux.resume(); delay(300)
        assertEquals(LinkState.Off, linux.device.link); assertEquals(emptyList(), calls())
    }

    @Test fun theRow() {
        Assume.assumeFalse(windows)
        Strings.language = Strings.Language.English
        try {
            installed()
            val linux = device()
            runComposeUiTest {
                setContent { Column { LinuxAwayRow(linux) } }
                waitForIdle(); onNodeWithText("Connect away from Wi-Fi you trust").assertDoesNotExist()          // (no NetworkManager)
            }
            network("wifi:" + hex("Café \"5G\"") , atWork = true)
            val with = device()
            runComposeUiTest {
                setContent { Column { LinuxAwayRow(with) } }
                fun says(text: String) = waitUntil(text, 10_000) { onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
                says("Connect away from Wi-Fi you trust")
                onNodeWithText("Android calls a Wi-Fi's name a location.", substring = true).assertDoesNotExist()
                onNode(isToggleable()).performClick()
                says("No Wi-Fi is trusted yet, so VPN Sync connects on all of them.")
                says("VPN Sync does this while it's closed too. On a cable or mobile data it connects: they aren't a Wi-Fi you trust.")
                says("Trust “Café \"5G\"”")
                waitUntil("connected", 10_000) { with.device.link == LinkState.Connected }
                onNodeWithText("Trust “Café \"5G\"”").performClick()
                says("Café \"5G\""); says("On a Wi-Fi you trust.")
                onNodeWithContentDescription("Stop trusting Café \"5G\"").performClick()
                says("No Wi-Fi is trusted yet, so VPN Sync connects on all of them.")
                waitUntil("connected", 10_000) { with.device.link == LinkState.Connected }
            }
        } finally { Strings.language = Strings.Language.System }
    }

    @Test fun aNameIsShownAsText() {
        assertEquals("Café", LinuxAway.title(hex("Café")))
        assertEquals("a\uFFFDb\uFFFD\uFFFD", LinuxAway.title(hex("a\nb\u202E") + "ff"))
    }

    private companion object {
        const val TOKYO_KEY = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        const val PARIS_KEY = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA="
    }
}
