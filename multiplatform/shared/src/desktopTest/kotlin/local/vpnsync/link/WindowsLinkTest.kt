@file:OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
package local.vpnsync.link

import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.runComposeUiTest
import java.util.concurrent.Executors
import kotlin.test.AfterTest
import kotlin.test.Test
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
import local.vpnsync.ui.link.WindowsBlockRow

/**
 * The Windows computer's engine with a made-up vpn-sync-tunnel.exe, which answers as wintunnel/README.md says the real one
 * does. The real one is driven by WindowsTunnelTrialTest, on GitHub's Windows.
 */
class WindowsLinkTest {
    private var clock = 1_800_000_000_000L
    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val scope = CoroutineScope(main + SupervisorJob())
    private val prefs = MemoryPrefs()
    private val secrets = MemorySecrets()

    private class Fake : TunnelSystem {
        override var present = true
        @Volatile override var installed = false
        var other = false
        var mine = true
        @Volatile var state = "off"
        @Volatile var block = "no"
        @Volatile var start = false
        var peer = ""
        @Volatile var rx = 100L
        /** The command's next exit code and line, by its first word. */
        val fails = java.util.concurrent.ConcurrentHashMap<String, Pair<Int, String>>()
        /** The person's answer to Windows' question: null is no. */
        var yes: Int? = 0
        val calls = java.util.concurrent.CopyOnWriteArrayList<String>()
        val asked = java.util.concurrent.CopyOnWriteArrayList<List<String>>()
        var stdin: String? = null
        var seconds = 0L
        var noStatus = false
        /** What a `disconnect` that fails has done all the same. */
        var onDisconnect: () -> Unit = {}
        /** What is so by the time a `connect` answers. */
        var onConnect: () -> Unit = {}

        private fun tunnelGone() { state = "off"; block = "no"; start = false }

        override fun run(args: List<String>, stdin: String?, seconds: Long): TunnelRan {
            if (args == listOf("status")) {
                if (noStatus) return TunnelRan(15)
                if (!installed) return TunnelRan(0, "installed=no\r\nstate=off\r\n")
                val more = buildString {
                    if (state != "off") append("peer=$peer\n")
                    if (state == "on") append("since=1000\nrx=$rx\ntx=200\n")
                }
                return TunnelRan(0, "installed=${if (other) "other" else "yes"}\nmine=${if (mine) "yes" else "no"}\nstate=$state\nblock=$block\nstart=${if (start) "yes" else "no"}\n$more")
            }
            calls += args.joinToString(" ")
            this.seconds = seconds
            if (stdin != null) this.stdin = stdin
            if (args[0] == "connect") onConnect()
            fails[args[0]]?.let { (code, line) ->
                if (args[0] == "disconnect") onDisconnect()
                // (when the new one didn't come up nothing is up and nothing blocks; the rest of 14 is refused before that)
                if (args[0] == "connect" && code == 14 && line.startsWith("the tunnel didn't come up")) tunnelGone()
                return TunnelRan(code, err = "vpn-sync-tunnel: $line\r\n")
            }
            if (!installed) return if (args[0] == "disconnect") TunnelRan(0, "DOWN") else TunnelRan(13, err = "vpn-sync-tunnel: it isn't installed")
            if (!mine) return TunnelRan(16, err = "vpn-sync-tunnel: another person installed it")
            return when (args[0]) {
                "connect" -> {
                    state = "on"; block = if ("--block" in args) "yes" else "no"; start = "--start" in args
                    peer = Regex("PublicKey = (.*)").find(stdin.orEmpty())?.groupValues?.get(1).orEmpty()
                    TunnelRan(0, "UP")
                }
                "disconnect" -> { tunnelGone(); TunnelRan(0, "DOWN") }
                "start" -> { start = args[1] == "on"; TunnelRan(0, "START\t${args[1]}") }
                else -> TunnelRan(2)
            }
        }

        override fun elevated(args: List<String>): Int? {
            asked += args
            val code = yes ?: return null
            if (code == 0) when (args[0]) {
                "install" -> { installed = true; other = false; mine = true; tunnelGone() }
                "remove" -> { installed = false; tunnelGone() }
            }
            return code
        }

        override fun userSid() = "S-1-5-21-1-2-3-1001"
    }

    private val sys = Fake()

    @AfterTest fun clean() { scope.cancel(); main.close(); Strings.language = Strings.Language.System }

    private fun engine(app: String? = "C:\\Users\\a b\\AppData\\Local\\VPN Sync\\VPN Sync.exe") = WindowsLink(sys, app, { clock }, Dispatchers.IO, 0)
    private fun conf(host: String, key: String) = profile(host).replace(Regex("PublicKey = .*"), "PublicKey = $key")

    private fun test(body: suspend CoroutineScope.() -> Unit) = runBlocking(main) { body() }
    private suspend fun until(what: () -> Boolean) = withTimeout(10_000) { while (!what()) delay(20) }

    /** This computer set up as "pc" on Tokyo and Paris. */
    private fun device(engine: WindowsLink = engine()): WindowsDevice {
        secrets.set("this.Tokyo", conf("203.0.113.1", TOKYO_KEY))
        secrets.set("this.Paris", conf("203.0.113.2", PARIS_KEY))
        prefs.setString("this.profiles", "[\"Tokyo/pc\",\"Paris/pc\"]")
        return WindowsDevice(prefs, secrets, engine, scope, { clock }, Dispatchers.IO)
    }

    private suspend fun connected(windows: WindowsDevice) {
        sys.installed = true
        windows.engine.look()
        windows.device.connect()
        until { windows.device.link == LinkState.Connected }
        sys.calls.clear()
    }

    @Test fun whatStatusSaysIsRead() {
        val s = TunnelStatus.parse("installed=yes\r\nmine=yes\r\nstate=on\r\nblock=pending\r\nstart=yes\r\npeer=abc=\r\nsince=1798500000\r\nrx=12\r\ntx=34\r\n")!!
        assertEquals(TunnelStatus("yes", true, "on", "pending", true, "abc=", 1_798_500_000_000, 12, 34), s)
        assertTrue(s.mayBlock); assertFalse(s.blocks)
        assertNull(TunnelStatus.parse("something else\n"))
    }

    @Test fun theFirstConnectAsksOnceForThisPersonAndTheirApp() = test {
        val windows = device()
        windows.engine.look()
        assertEquals("Windows asks once for permission to install the part that connects.", windows.device.warning())
        windows.device.connect()
        until { windows.device.link == LinkState.Connected }
        assertEquals(listOf(listOf("install", "--user", "S-1-5-21-1-2-3-1001", "--app", "C:\\Users\\a b\\AppData\\Local\\VPN Sync\\VPN Sync.exe")), sys.asked)
        assertEquals(listOf("connect"), sys.calls)
        assertEquals(90, sys.seconds)
        assertNull(windows.device.warning())
        windows.device.disconnect(); until { windows.device.link == LinkState.Off && sys.state == "off" }
        windows.device.connect(); until { windows.device.link == LinkState.Connected }
        assertEquals(1, sys.asked.size, "once")
    }

    @Test fun aNoToWindowsQuestionChangesNothing() = test {
        val windows = device()
        windows.engine.look()
        sys.yes = null
        windows.device.connect()
        until { sys.asked.size == 1 }; delay(300)
        assertEquals(LinkState.Off, windows.device.link); assertNull(windows.device.note); assertNull(windows.device.detail); assertNull(windows.device.problem)
        assertEquals(emptyList(), sys.calls.toList())
        assertNotNull(windows.device.warning())
    }

    @Test fun anInstallThatFailsIsSaid() = test {
        val windows = device()
        sys.yes = 14
        windows.device.connect()
        until { windows.device.detail != null }
        assertEquals("The part that connects couldn't be installed.", windows.device.detail)
        assertEquals(LinkState.Off, windows.device.link)
    }

    /** Windows didn't start it for the install either: the same words as when it doesn't start it later. */
    @Test fun anInstallThatWindowsDoesNotStartIsSaidSo() = test {
        val windows = device()
        sys.yes = TunnelRan.NOT_RUN
        windows.device.connect()
        until { windows.device.detail != null }
        assertTrue("antivirus" in windows.device.detail!!, windows.device.detail)
    }

    @Test fun anotherPersonsIsNotTakenOver() = test {
        sys.installed = true; sys.mine = false; sys.state = "on"; sys.block = "yes"
        val windows = device()
        windows.resume()
        assertFalse(windows.device.on); assertNull(windows.device.leftOver)
        assertTrue("Another person" in windows.device.warning()!!)
        windows.device.connect()
        until { windows.device.detail != null }
        assertTrue("Another person" in windows.device.detail!!)
        windows.device.disconnect(); delay(300)
        windows.device.stopUsing(); until { windows.device.profiles.isEmpty() }; delay(300)
        assertEquals(emptyList(), sys.asked.toList()); assertEquals(emptyList(), sys.calls.toList())
    }

    @Test fun afterAnUpdateTheNextConnectAsksAgainAndSaysWhy() = test {
        sys.installed = true; sys.other = true
        val windows = device()
        windows.engine.look()
        assertTrue("changed with this version" in windows.device.warning()!!)
        windows.device.connect()
        until { windows.device.link == LinkState.Connected }
        assertEquals("install", sys.asked.single()[0])
    }

    /** A new part would end what is up, and lift its block: what is there stays until it's off. */
    @Test fun anOlderPartThatIsUpIsNotReplacedUnderIt() = test {
        sys.installed = true; sys.other = true; sys.state = "on"; sys.block = "yes"; sys.peer = PARIS_KEY
        val windows = device()
        windows.resume()
        until { windows.device.link == LinkState.Connected }
        assertEquals("Paris", windows.device.chosen!!.server)
        windows.device.choose(windows.device.entry("Tokyo")!!)
        until { sys.calls.toList() == listOf("connect --block") && windows.device.link == LinkState.Connected }
        assertTrue(windows.engine.allowed())
        assertTrue(windows.engine.ask())
        assertEquals(emptyList(), sys.asked.toList())
    }

    @Test fun theProfileGoesInOnStdin() = test {
        sys.installed = true
        val e = engine()
        val conf = conf("203.0.113.1", TOKYO_KEY)
        e.up(conf, LinkOptions(block = true, atStart = true))
        assertEquals(conf, sys.stdin)
        assertEquals("connect --block --start", sys.calls.last())
        assertFalse(TOKYO_KEY in sys.calls.joinToString() || "PrivateKey" in sys.calls.joinToString())
        e.up(conf, LinkOptions())
        assertEquals("connect", sys.calls.last())
    }

    @Test fun eachWayItFailsSaysSomething() = test {
        sys.installed = true
        val e = engine()
        suspend fun says(code: Int, line: String = ""): LinkFailed {
            sys.fails["connect"] = code to line
            return assertFailsWith<LinkFailed> { e.up("x", LinkOptions()) }
        }
        says(11).let { assertEquals(LinkFailed.Why.NoName, it.why); assertNull(it.sentence); assertTrue(it.kept) }
        for ((code, line, words) in listOf(
            Triple(10, "this profile can't be used: x", "Get its profile again"),
            Triple(12, "this profile doesn't send everything through the VPN", "Switch the block off"),
            Triple(15, "another change is still going on", "still going on"),
            Triple(15, "the service doesn't answer", "doesn't answer"),
        )) says(code, line).let { assertTrue(words in it.sentence!!, "$code: ${it.sentence}"); assertTrue(it.kept, "$code leaves what was up") }
        for ((code, line, words) in listOf(
            Triple(2, "", "doesn't understand"),
            Triple(13, "it isn't installed", "Press Connect to install it"),
            Triple(14, "the tunnel didn't come up (Unable to create adapter)", "The VPN didn't come up. (Unable to create adapter)"),
            Triple(14, "the tunnel didn't come up in time", "Try again"),
            Triple(14, "the profile can't be kept: is the disk full?", "Is the disk full?"),
            Triple(14, "the service is switched off in Windows", "switched off in Windows"),
            Triple(14, "the block can't be kept while connecting again: disconnect first", "Press Disconnect, then Connect"),
            Triple(14, "the service ends without an answer", "(the service ends without an answer)"),
            Triple(16, "another person installed it", "Another person"),
            Triple(TunnelRan.NOT_RUN, "", "antivirus"),
            Triple(1, "odd", "(odd)"),
        )) says(code, line).let { assertEquals(LinkFailed.Why.Other, it.why); assertTrue(words in it.sentence!!, "$code $line: ${it.sentence}"); assertFalse(it.kept) }
        sys.present = false
        assertTrue("doesn't have the part" in says(TunnelRan.NOT_RUN).sentence!!)
    }

    @Test fun theNumbersComeFromStatus() = test {
        sys.installed = true
        val e = engine()
        assertNull(e.stats())
        e.up(conf("203.0.113.1", TOKYO_KEY), LinkOptions())
        assertEquals(LinkStats(100, 200, clock), e.stats())
        assertEquals(1_000_000, e.status!!.since)
        val then = clock; clock += 60_000
        assertEquals(then, e.stats()!!.answered)
        sys.rx = 132
        assertEquals(clock, e.stats()!!.answered)
        // one that can't be asked just now doesn't end anything, and promises nothing
        sys.noStatus = true; sys.block = "yes"
        assertEquals(LinkStats(132, 200, clock), e.stats())
    }

    @Test fun aBlockThatIsPendingIsNotCalledBlocking() = test {
        sys.installed = true; sys.state = "connecting"; sys.block = "pending"
        val e = engine()
        assertEquals(false, e.stats()!!.blocks)
        assertTrue(e.blocked(), "but it may hold, so it's warned about and left alone")
        sys.state = "on"; sys.block = "yes"
        assertEquals(true, e.stats()!!.blocks)
    }

    /** Windows starts a service that ended anew: a moment of "off" doesn't end the connection. */
    @Test fun aMomentWithoutTheServiceIsNotTheEnd() = test {
        sys.installed = true
        val e = engine()
        e.up(conf("203.0.113.1", TOKYO_KEY), LinkOptions())
        e.stats()
        sys.state = "off"
        clock += 3_000
        assertEquals(true, e.stats()!!.gone)
        clock += WindowsLink.GONE_MS
        assertNull(e.stats())
    }

    /** Between a service that ended and the next, `status` says off with nothing to connect with: Disconnect is still said. */
    @Test fun disconnectWhileTheServiceIsBetweenTwoLivesIsStillSaid() = test {
        val windows = device()
        connected(windows)
        sys.state = "off"
        clock += 3_000
        windows.device.disconnect()
        until { windows.device.link == LinkState.Off && sys.calls.toList() == listOf("disconnect") }
    }

    @Test fun andOneThatFailsThereIsNotCalledDisconnected() = test {
        val windows = device()
        connected(windows)
        sys.state = "off"
        clock += 3_000
        sys.fails["disconnect"] = 15 to "another change is still going on"
        windows.device.disconnect()
        until { windows.device.detail != null }
        delay(1_500)
        assertTrue(windows.device.on, "the service may come back, and connect")
        assertTrue("still going on" in windows.device.detail!!, windows.device.detail)
    }

    /** Windows waits up to ten seconds before it starts a service that ended anew. */
    @Test fun theLongestWaitForTheNextServiceIsNotTheEnd() = test {
        sys.installed = true
        val e = engine()
        e.up(conf("203.0.113.1", TOKYO_KEY), LinkOptions())
        e.stats()
        sys.state = "off"
        clock += 12_000
        assertEquals(true, e.stats()!!.gone)
    }

    @Test fun aServiceThatEndedDoesNotTakeItsBlockAway() = test {
        val windows = device()
        windows.block(true)
        sys.installed = true
        windows.engine.look()
        windows.device.connectAtStart(true)
        windows.device.connect()
        until { windows.device.link == LinkState.Connected }
        sys.calls.clear()
        sys.state = "off"; sys.block = "no"          // (and it's to connect at the next start, which a disconnect would end)
        clock += WindowsLink.GONE_MS + 1
        until { windows.device.link == LinkState.Off }
        assertEquals(LinkNote.TakenOver, windows.device.note)
        assertEquals(emptyList(), sys.calls.toList(), "no disconnect: the service starts again by itself")
    }

    @Test fun nothingInstalledStartsNoProgram() = test {
        var ran = 0
        val none = object : TunnelSystem {
            override val present = true
            override val installed = false
            override fun run(args: List<String>, stdin: String?, seconds: Long): TunnelRan { ran++; return TunnelRan(0) }
            override fun elevated(args: List<String>): Int? = null
            override fun userSid() = ""
        }
        val windows = WindowsDevice(prefs, secrets, WindowsLink(none, null, { clock }, Dispatchers.IO, 0), scope, { clock }, Dispatchers.IO)
        windows.resume(); windows.look(); windows.engine.down()
        assertEquals(0, ran)
    }

    @Test fun downRunsNothingWhenThereIsNothing() = test {
        sys.installed = true
        val e = engine()
        e.down()
        assertEquals(emptyList(), sys.calls.toList())
        sys.start = true          // (stopped by something else, and still to connect at the next start)
        e.down()
        assertEquals(listOf("disconnect"), sys.calls.toList())
    }

    /** After 14 on a replacement nothing is up and nothing blocks: the card says so, and doesn't pretend. */
    @Test fun aServerThatFailsInPlaceOfOneWithABlockLeavesNothing() = test {
        val windows = device(); windows.block(true)
        connected(windows)
        sys.fails["connect"] = 14 to "the tunnel didn't come up (no route)"
        windows.device.choose(windows.device.entry("Paris")!!)
        until { windows.device.link == LinkState.Off }
        assertEquals(LinkNote.Failed, windows.device.note)
        assertTrue("no route" in windows.device.detail!! && "The block is off now" in windows.device.detail!!, windows.device.detail)
        assertFalse(windows.device.blocks); assertFalse(windows.engine.blocked()); assertNull(windows.device.since)
        assertFalse("disconnect" in sys.calls)
    }

    @Test fun theBlockSwitchPutsItUpAgainAndSaysWhatIsInForce() = test {
        val windows = device()
        connected(windows)
        windows.block(true)
        until { sys.calls.toList() == listOf("connect --block") && windows.device.link == LinkState.Connected }
        assertTrue(windows.device.blocks)
        windows.block(false)
        until { sys.calls.last() == "connect" && windows.device.link == LinkState.Connected && !windows.device.blocks }
        // a profile that can't be blocked: what was up still is, and the switch goes back
        sys.fails["connect"] = 12 to "this profile doesn't send everything through the VPN, so nothing outside it can be blocked"
        windows.block(true)
        until { !windows.block && windows.device.detail != null }
        assertTrue("Switch the block off" in windows.device.detail!!)
        assertEquals("on", sys.state)
    }

    @Test fun theBlockIsNotLiftedWithoutAskingAndStaysWithARemovedDevice() = test {
        val windows = device(); windows.block(true)
        connected(windows)
        assertTrue(windows.engine.blocked())
        windows.device.remove(windows.device.entry("Tokyo")!!)
        delay(500)
        assertEquals("yes", sys.block, "removing this device keeps the block")
        assertFalse("disconnect" in sys.calls)
        until { windows.device.atRest }
        windows.look()
        assertEquals(true, windows.device.leftOver, "it has a card of its own, with Disconnect")
    }

    @Test fun connectAtStartIsSwitchedWithoutConnectingAgain() = test {
        val windows = device()
        connected(windows)
        windows.device.connectAtStart(true)
        until { sys.calls.toList() == listOf("start on") }
        windows.device.connectAtStart(false)
        until { sys.calls.toList() == listOf("start on", "start off") }
        windows.device.disconnect(); until { sys.state == "off" }; sys.calls.clear()
        windows.device.connectAtStart(true); delay(300)
        assertEquals(emptyList(), sys.calls.toList(), "the next Connect says it")
        windows.device.connect(); until { sys.calls.toList() == listOf("connect --start") }
    }

    @Test fun whatIsUpAtTheStartIsShownAndNotPutUpAgain() = test {
        sys.installed = true; sys.state = "on"; sys.block = "yes"; sys.peer = PARIS_KEY
        val windows = device()
        windows.resume()
        until { windows.device.link == LinkState.Connected }
        assertEquals("Paris", windows.device.chosen!!.server)
        assertTrue(windows.block, "the switch says what is so")
        assertEquals(emptyList(), sys.calls.toList())
    }

    /** The app was closed during a switch that failed: the switch doesn't promise a block that isn't there. */
    @Test fun aTunnelThatDoesNotBlockSwitchesTheSwitchOff() = test {
        prefs.setBool("this.block", true)
        sys.installed = true; sys.state = "on"; sys.peer = PARIS_KEY
        val windows = device()
        windows.resume()
        until { windows.device.link == LinkState.Connected }
        assertFalse(windows.block)
        assertEquals(emptyList(), sys.calls.toList())
    }

    @Test fun whatIsThereWithoutAProfileHasADisconnect() = test {
        sys.installed = true; sys.state = "on"; sys.block = "yes"; sys.peer = "somebody"
        val windows = WindowsDevice(prefs, secrets, engine(), scope, { clock }, Dispatchers.IO)
        windows.resume()
        assertEquals(true, windows.device.leftOver)
        windows.device.disconnectLeftOver()
        until { windows.device.leftOver == null }
        assertEquals(listOf("disconnect"), sys.calls.toList())
    }

    @Test fun aBlockThatIsPendingIsNotSaidToBeOn() = test {
        sys.installed = true; sys.state = "connecting"; sys.block = "pending"; sys.peer = "somebody"
        val windows = WindowsDevice(prefs, secrets, engine(), scope, { clock }, Dispatchers.IO)
        windows.resume()
        assertEquals(false, windows.device.leftOver, "a Disconnect, without the word that nothing leaves")
        sys.state = "on"; sys.block = "yes"
        windows.look()
        assertEquals(true, windows.device.leftOver)
    }

    @Test fun atTheStartItConnectsOnlyIfTheComputerWasToAndDidNot() = test {
        sys.installed = true
        prefs.setBool("this.on", true); prefs.setBool("this.atStart", true)
        val windows = device()
        windows.resume()
        until { windows.device.link == LinkState.Connected }
        assertEquals(listOf("connect --start"), sys.calls.toList())
    }

    @Test fun stopUsingDisconnectsAndTakesThePartAwayWithOneQuestion() = test {
        val windows = device()
        connected(windows)
        windows.device.stopUsing()
        until { windows.device.profiles.isEmpty() && sys.asked.isNotEmpty() }; delay(500)
        assertEquals(listOf("disconnect"), sys.calls.toList())
        assertEquals(listOf(listOf("remove")), sys.asked.toList())
    }

    @Test fun aNoToRemovingThePartStillStopsUsing() = test {
        val windows = device()
        connected(windows)
        sys.yes = null
        windows.device.stopUsing()
        until { windows.device.profiles.isEmpty() && sys.asked.isNotEmpty() }; delay(300)
        assertEquals("off", sys.state); assertNull(windows.device.problem)
    }

    @Test fun stopUsingThatCannotDisconnectRemovesNothing() = test {
        val windows = device()
        connected(windows)
        sys.fails["disconnect"] = 15 to "another change is still going on"
        windows.device.stopUsing()
        until { windows.device.problem != null }
        assertTrue("Nothing was removed." in windows.device.problem!!)
        assertEquals(2, windows.device.profiles.size); assertEquals(emptyList(), sys.asked.toList())
    }

    /** The last server going asks nothing of the person: only Stop Using takes the part away. */
    @Test fun theLastProfileGoingAsksNothing() = test {
        val windows = device()
        connected(windows)
        windows.device.forget("Paris"); windows.device.forget("Tokyo")
        until { sys.state == "off" }; delay(500)
        assertEquals(emptyList(), sys.asked.toList())
    }

    @Test fun disconnectThatDidNotHappenStaysConnected() = test {
        val windows = device()
        connected(windows)
        sys.fails["disconnect"] = 14 to "something"
        windows.device.disconnect()
        until { windows.device.detail != null }
        assertTrue(windows.device.on)
        assertEquals("It couldn't be disconnected. (something)", windows.device.detail)
    }

    /** `disconnect` exits 14, and the tunnel is gone all the same: what it said is still shown. */
    @Test fun disconnectedButMayConnectAgainIsSaid() = test {
        val windows = device()
        connected(windows)
        sys.start = true
        sys.fails["disconnect"] = 14 to "it's disconnected, but may connect again when this computer starts: is the disk full?"
        sys.onDisconnect = { sys.state = "off"; sys.block = "no" }
        windows.device.disconnect()
        until { windows.device.detail != null }
        delay(500)
        assertEquals("It's disconnected, but it may connect again when this computer starts. Is the disk full?", windows.device.detail)
        assertEquals(LinkState.Off, windows.device.link); assertEquals(LinkNote.Failed, windows.device.note)
        assertFalse(windows.device.on)
    }

    /** A change the service refused (also with 14) changed nothing: the tunnel that is up stays, and the card shows it. */
    @Test fun aSwitchTheServiceRefusedLeavesTheTunnel() = test {
        for (why in listOf("the profile can't be kept: is the disk full?", "nothing can be handed to the service: is the disk full?")) {
            sys.fails.clear(); sys.calls.clear()
            val windows = device()
            windows.device.choose(windows.device.entry("Tokyo")!!)
            connected(windows)
            sys.fails["connect"] = 14 to why
            windows.device.choose(windows.device.entry("Paris")!!)
            until { windows.device.detail != null && windows.device.link == LinkState.Connected }
            delay(300)
            assertEquals("Tokyo", windows.device.chosen!!.server)
            assertEquals(listOf("connect"), sys.calls.toList(), "nothing was taken down")
            assertEquals("on", sys.state)
            windows.device.disconnect(); until { sys.state == "off" }
        }
    }

    /** With the new one not up there is nothing, also when `status` can't be read just then: the lost block is still said. */
    @Test fun theBlockThatWentIsSaidAlsoWhenStatusCannotBeRead() = test {
        val windows = device(); windows.block(true)
        connected(windows)
        sys.fails["connect"] = 14 to "the tunnel didn't come up (no route)"
        sys.onConnect = { sys.noStatus = true }
        windows.device.choose(windows.device.entry("Paris")!!)
        until { windows.device.detail != null }
        assertTrue("The block is off now" in windows.device.detail!!, windows.device.detail)
        until { windows.device.link == LinkState.Off }
        assertFalse(windows.engine.blocked())
    }

    /** The switch is moved while `connect --start` still runs: the service ends up as the switch is. */
    @Test fun connectAtStartSwitchedWhileConnectingIsSaidAfterwards() = test {
        for (on in listOf(false, true)) {
            sys.installed = true; sys.calls.clear()
            val windows = device()
            windows.engine.look()
            windows.device.connectAtStart(!on)
            val answer = java.util.concurrent.CountDownLatch(1)
            sys.onConnect = { answer.await() }
            windows.device.connect()
            until { sys.calls.isNotEmpty() }
            windows.device.connectAtStart(on)
            delay(300)
            answer.countDown()
            until { windows.device.link == LinkState.Connected && sys.start == on }
            assertEquals(on, windows.device.atStart)
            sys.onConnect = {}
            windows.device.disconnect(); until { sys.state == "off" }
        }
    }

    private val silent = "The part that connects doesn't answer. Restart this computer and try again."

    /** Ended by the app after its wait: not "another change", and what is shown is what `status` says is there. */
    @Test fun aConnectWithoutAnAnswerShowsWhatIsThere() = test {
        val windows = device()
        connected(windows)
        // the one that was up still is
        sys.fails["connect"] = TunnelRan.NOT_ANSWERED to ""
        windows.device.choose(windows.device.entry("Paris")!!)
        until { windows.device.detail != null && windows.device.link == LinkState.Connected }
        assertEquals(silent, windows.device.detail); assertEquals("Tokyo", windows.device.chosen!!.server)
        // the new one is on its way after all
        sys.onConnect = { sys.peer = PARIS_KEY; sys.state = "connecting" }
        windows.device.choose(windows.device.entry("Paris")!!)
        until { sys.calls.size == 2 }; delay(1_500)
        assertEquals("Paris", windows.device.chosen!!.server); assertTrue(windows.device.on)
        sys.state = "on"
        until { windows.device.link == LinkState.Connected }
        assertEquals("Paris", windows.device.chosen!!.server)
        // nothing is there
        sys.onConnect = { sys.state = "off" }
        windows.device.choose(windows.device.entry("Tokyo")!!)
        until { windows.device.link == LinkState.Off }
        assertEquals(silent, windows.device.detail)
        assertFalse("disconnect" in sys.calls)
    }

    @Test fun aDisconnectWithoutAnAnswerShowsWhatIsThere() = test {
        val windows = device()
        connected(windows)
        sys.fails["disconnect"] = TunnelRan.NOT_ANSWERED to ""
        windows.device.disconnect()
        until { windows.device.detail != null && windows.device.link == LinkState.Connected }
        assertEquals(silent, windows.device.detail)
        sys.onDisconnect = { sys.state = "off" }
        clock += 90_000
        windows.device.disconnect()
        until { windows.device.link == LinkState.Off && windows.device.detail != null }
        assertEquals(silent, windows.device.detail)
    }

    /** (A script in the program's place: not on Windows.) */
    @Test fun aProgramThatDoesNotEndIsGivenUpOn() {
        if (System.getProperty("os.name").startsWith("Windows")) return
        val folder = java.nio.file.Files.createTempDirectory("tunnel").toFile()
        try {
            java.io.File(folder, "vpn-sync-tunnel.exe").apply { writeText("#!/bin/sh\nexec sleep 30\n"); setExecutable(true) }
            assertEquals(TunnelRan.NOT_ANSWERED, WindowsTunnel(folder, folder).run(listOf("status"), null, 1).code)
        } finally { folder.deleteRecursively() }
    }

    @Test fun theMachineDecidesWhichFilesAndTheArgumentsAreQuoted() {
        assertEquals("arm64", WindowsTunnel.arch(0xAA64))
        assertEquals("amd64", WindowsTunnel.arch(0x8664))
        assertEquals("amd64", WindowsTunnel.arch(0))
        assertEquals("S-1-5-21-1", WindowsTunnel.quoted("S-1-5-21-1"))
        assertEquals("\"C:\\a b\\VPN Sync.exe\"", WindowsTunnel.quoted("C:\\a b\\VPN Sync.exe"))
        assertEquals("\"a b\\\\\"", WindowsTunnel.quoted("a b\\"))
        assertEquals("\"a\\\\\\\"b\"", WindowsTunnel.quoted("a\\\"b"))
        assertEquals("\"\"", WindowsTunnel.quoted(""))
    }

    @Test fun theRow() {
        Strings.language = Strings.Language.English
        runBlocking { Strings.load() }
        val windows = device()
        runComposeUiTest {
            setContent { WindowsBlockRow(windows) }
            onNodeWithText("Block the internet without the VPN").assertExists()
            onNodeWithText("If Windows stops the VPN service, the block ends too.", substring = true).assertExists()
            assertEquals(0, onAllNodesWithText("Wi-Fi", substring = true).fetchSemanticsNodes().size)
        }
    }

    private companion object {
        const val TOKYO_KEY = "dG9reW9rZXkAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        const val PARIS_KEY = "cGFyaXNrZXkAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    }
}
