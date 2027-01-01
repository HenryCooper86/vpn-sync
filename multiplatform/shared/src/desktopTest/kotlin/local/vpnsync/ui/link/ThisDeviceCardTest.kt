@file:OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class, androidx.compose.ui.test.ExperimentalTestApi::class)
package local.vpnsync.ui.link

import androidx.compose.material3.Text
import androidx.compose.ui.test.performMouseInput
import androidx.compose.ui.geometry.Offset
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toAwtImage
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.Density
import kotlin.test.assertTrue
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.backdrop
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.Strings
import androidx.compose.ui.test.onNodeWithContentDescription
import local.vpnsync.link.Away
import local.vpnsync.link.Net
import local.vpnsync.link.AppChoice
import local.vpnsync.link.AppMode
import local.vpnsync.link.FakeEngine
import local.vpnsync.link.PhoneApp
import local.vpnsync.link.PhoneApps
import local.vpnsync.link.LinkEngine
import local.vpnsync.link.LinkFailed
import local.vpnsync.link.LinkState
import local.vpnsync.link.LinkType
import local.vpnsync.link.TypedEngine
import local.vpnsync.link.ThisDevice
import local.vpnsync.link.profile
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.ui.Demo
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.servers.ServersList
import local.vpnsync.ui.settings.StoreFixture
import local.vpnsync.ui.settings.askRemove
import androidx.compose.ui.test.assertIsSelected
import local.vpnsync.link.hysteriaLink
import local.vpnsync.link.ovpnProfile
import local.vpnsync.link.realityLink
import local.vpnsync.link.shadowsocksLink
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.runDesktopComposeUiTest

/** This phone on the VPN: the card on the first screen in each of its states, Set Up, and the sheet This Phone. */
class ThisDeviceCardTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    @AfterTest fun reset() { Strings.language = Strings.Language.System; thisDeviceRows = emptyList() }

    /** A plain tar, as vpn-export-profiles prints. */
    private fun tar(name: String, text: String): String {
        val h = CharArray(512) { '\u0000' }
        fun put(at: Int, s: String) = s.forEachIndexed { i, c -> h[at + i] = c }
        put(0, name); put(100, "0000600\u0000"); put(124, "%011o\u0000".format(text.length)); put(156, "0"); put(257, "ustar\u000000")
        put(148, "%06o\u0000 ".format(h.sumOf { it.code } + 8 * 32))
        return String(h) + text + "\u0000".repeat((512 - text.length % 512) % 512) + "\u0000".repeat(1024)
    }

    /** Two made-up servers with devices pixel and tv, a made-up tunnel and clock. */
    private inner class Fx(types: Set<LinkType>? = null, os: String = "test", before: (StoreFixture) -> Unit = {}) {
        val f = StoreFixture(os)
        val store = f.store
        val scope = TestScope()
        val now = { 1_800_000_000_000L + scope.testScheduler.currentTime }
        val engine = FakeEngine(now)
        /** What the app connects with: WireGuard alone, unless [types] says more. */
        private val takes: LinkEngine = if (types == null) engine else TypedEngine(engine, types)
        val t: ThisDevice
        val sheets = Sheets()

        init {
            before(f)
            f.connector.answers["vpn-export-profiles --list"] = ok("DEVICE\tpixel\t1\t1\t0\t1\nDEVICE\ttv\t1\t1\t0\t1\n")
            for (d in listOf("pixel", "tv")) f.connector.answers["vpn-export-profiles --device '$d'"] = ok(tar("WireGuard/$d.conf", profile("203.0.113.7", d)))
            runBlocking { store.importExported(listOf(exported("Tokyo", "203.0.113.7"), exported("Paris", "203.0.113.8"))) }
            store.chosenServer = "Tokyo"
            t = ThisDevice(store.platform.prefs, store.platform.secrets, takes, scope.backgroundScope, now)
        }

        fun setUp(vararg servers: String) { store.thisDevice = t; runBlocking { for (s in servers) t.setUp(store, s, "pixel") } }
        fun advance(ms: Long) { scope.advanceTimeBy(ms); scope.runCurrent() }
    }

    private fun card(types: Set<LinkType>? = null, before: (StoreFixture) -> Unit = {}, body: ComposeUiTest.(Fx) -> Unit) = runComposeUiTest {
        val x = Fx(types, before = before)
        try { body(x) } finally { x.f.close() }
    }

    private fun ComposeUiTest.show(x: Fx) { setContent { SheetHost(x.sheets) { ServersList(x.store, null) {} } }; waitForIdle() }
    private fun ComposeUiTest.later(x: Fx, ms: Long = 2_000) { x.advance(ms); waitForIdle() }
    private fun ComposeUiTest.says(text: String) = onNodeWithText(text, useUnmergedTree = true).assertExists()

    @Test fun withoutAnEngineTheFirstScreenIsAsBefore() = card { x ->
        show(x)
        onNodeWithTag("this-device").assertDoesNotExist()
        onNodeWithText("Set Up…").assertDoesNotExist()
        onNodeWithText("Am I Protected?").assertExists()
    }

    @Test fun setUpListsTheDevicesAndSetsOneUp() = card { x ->
        x.store.thisDevice = x.t
        show(x)
        says("Use the VPN on This Computer"); says("Connect without another app.")
        onNodeWithText("Set Up…").performClick(); waitForIdle()
        says("Which device is this computer on Tokyo?")
        says("pixel"); says("tv"); says("New Device…")
        onNodeWithTag("this-set-up").assertIsNotEnabled()
        onNodeWithTag("this-pick-pixel").performClick(); waitForIdle()
        onNodeWithTag("this-set-up").performScrollTo().assertIsEnabled().performClick(); waitForIdle()
        onNodeWithTag("this-set-up").assertDoesNotExist()
        assertEquals("pixel", x.t.entry("Tokyo")?.device)
        says("Not connected"); says("Tokyo as pixel")
    }

    @Test fun whatCantBeSetUpIsSaidInTheSheet() = card { x ->
        x.store.thisDevice = x.t
        x.f.connector.answers["vpn-export-profiles --device 'tv'"] = ok(tar("OpenVPN/tv.ovpn", "remote 203.0.113.7\n"))
        show(x)
        onNodeWithText("Set Up…").performClick(); waitForIdle()
        onNodeWithTag("this-pick-tv").performClick()
        onNodeWithTag("this-set-up").performScrollTo().performClick(); waitForIdle()
        says("tv has no WireGuard profile, which is what VPN Sync connects with.")
        assertNull(x.t.entry("Tokyo"))
    }

    @Test fun aDeviceInUseIsWarnedAboutOnAPhone() = Demo(os = "android").use { d ->
        // (its live views would go on for ever in the test's own time)
        d.store.live.values.forEach { it.stop() }; d.advance(1_000)
        runComposeUiTest {
            val scope = TestScope()
            d.store.thisDevice = ThisDevice(d.platform.prefs, d.platform.secrets, FakeEngine { 0L }, scope.backgroundScope)
            val sheets = Sheets()
            setContent { SheetHost(sheets) { ServersList(d.store, null) {} } }
            onNodeWithText("Use the VPN on This Phone").assertExists()
            onNodeWithText("Set Up…").performClick(); waitForIdle()
            d.advance(5_000); waitForIdle()
            onNodeWithTag("this-pick-macbook-pro").performClick(); waitForIdle()
            onNodeWithText("macbook-pro is connected with WireGuard right now. If that isn't this phone, choose another device or add a new one: two can't use one at the same time.").assertExists()
        }
    }

    @Test fun connectingAndDisconnecting() = card { x ->
        x.setUp("Tokyo")
        show(x)
        says("Not connected"); says("Tokyo as pixel")
        x.engine.slow = 5_000
        onNodeWithText("Connect").performClick(); later(x, 1_000)
        says("Connecting…"); onNodeWithText("Disconnect").assertExists()
        later(x, 6_000)
        says("Connected"); says("1 byte"); says("2 bytes"); onNodeWithText("Get Its Profile Again").assertDoesNotExist()
        x.engine.slow = 0
        onNodeWithText("Disconnect").performClick(); later(x)
        says("Not connected"); assertNull(x.engine.up)
    }

    @Test fun noAnswerOffersTheProfileAgain() = card { x ->
        x.setUp("Tokyo")
        x.engine.answers = false
        show(x)
        onNodeWithText("Connect").performClick(); later(x, 20_000)
        says("No Answer")
        says("Tokyo isn't answering. Until it does, or you disconnect, this computer has no internet.")
        x.f.connector.answers["vpn-export-profiles --device 'pixel'"] = ok(tar("WireGuard/pixel.conf", profile("203.0.113.7", "new keys")))
        x.engine.answers = true
        onNodeWithText("Get Its Profile Again").performClick(); later(x, 20_000)
        says("Connected")
        assertEquals(profile("203.0.113.7", "new keys"), x.engine.up)
    }

    /** (Only Android's engine says so, and only of OpenVPN: the words are a phone's.) */
    @Test fun oneThatIsOverHasDisconnectAndConnect() = card { x ->
        x.setUp("Tokyo"); x.engine.keepsShut = true
        show(x)
        onNodeWithText("Connect").performClick(); later(x); says("Connected")
        x.engine.over = LinkFailed(LinkFailed.Why.Other, sentence = "The server ended the connection. Connect again."); later(x)
        says("No Answer"); says("The server ended the connection. Connect again. Until it's connected again, or you disconnect, this phone has no internet.")
        onNodeWithText("Disconnect").assertExists(); onNodeWithText("Get Its Profile Again").assertExists()
        onNodeWithText("Connect").performClick(); later(x)
        says("Connected"); onNodeWithText("Connect").assertDoesNotExist(); assertEquals(true, x.engine.options?.hold)
        x.engine.over = LinkFailed(LinkFailed.Why.Other, sentence = "Over."); later(x)
        // the name isn't found: that in the place of what was said, and still nothing gets out
        x.engine.dead = true; onNodeWithText("Connect").performClick(); later(x, 60_000); x.engine.dead = false
        says("No Answer"); says("The server's name wasn't found. Is this computer online? Until it's connected again, or you disconnect, this phone has no internet.")
        // a new profile can only be fetched outside: said before it is
        onNodeWithText("Get Its Profile Again").performClick(); waitForIdle(); assertEquals("Get its profile again?", x.sheets.asking?.title)
        says("VPN Sync turns the VPN off to fetch the new profile. Until it's connected again, everything on this device uses the internet outside the VPN.")
        assertEquals(0, x.engine.opened); onNodeWithText("Cancel").performClick(); later(x)
        assertEquals(0, x.engine.opened); says("No Answer")
        onNodeWithText("Disconnect").performClick(); later(x)
        says("Not connected"); assertNull(x.engine.up)
    }

    @Test fun theSheetChoosesAServerAndWhetherToStartConnected() = card { x ->
        x.setUp("Tokyo")
        thisDeviceRows = listOf({ _, _ -> Text("A platform's row") })
        show(x)
        onNodeWithTag("this-device").performClick(); waitForIdle()
        says("This Computer"); says("Connect through"); says("as pixel"); says("Connect when this computer starts")
        says("A platform's row"); says("Best Server Now"); says("Stop Using the VPN on This Computer…")
        onNode(isToggleable()).performClick(); waitForIdle()
        assertEquals(true, x.t.atStart)
        // one that isn't set up is set up first, and is then the one
        onNodeWithTag("this-through-Paris").performClick(); waitForIdle()
        says("Which device is this computer on Paris?")
        onNodeWithTag("this-pick-pixel").performClick()
        onNodeWithTag("this-set-up").performScrollTo().performClick(); waitForIdle()
        assertEquals("Paris", x.t.chosen?.server)
        onNodeWithTag("this-through-Tokyo").performClick(); waitForIdle()
        assertEquals("Tokyo", x.t.chosen?.server)
    }

    @Test fun stoppingAsksFirst() = card { x ->
        x.setUp("Tokyo")
        show(x)
        onNodeWithText("Connect").performClick(); later(x)
        onNodeWithTag("this-device").performClick(); waitForIdle()
        onNodeWithText("Stop Using the VPN on This Computer…").performScrollTo().performClick(); waitForIdle()
        says("Its profile is removed from this computer. The device stays on Tokyo.")
        assertEquals(1, x.t.profiles.size)
        onNodeWithText("Stop Using").performClick(); later(x)
        assertEquals(0, x.t.profiles.size)
        assertEquals(LinkState.Off, x.t.link); assertNull(x.engine.up)
        onNodeWithText("Connect through").assertDoesNotExist()
        says("Use the VPN on This Computer")
    }

    @Test fun appsAreChosenInTheirOwnListAndTakeEffectWhenItCloses() = card { x ->
        x.setUp("Tokyo")
        val choice = AppChoice(x.store.platform.prefs)
        val apps = object : PhoneApps {
            override suspend fun list() = listOf(PhoneApp("org.maps", "Maps"), PhoneApp("org.chrome", "Chrome"))
            override fun installed(id: String) = id != "org.gone"
        }
        thisDeviceRows = listOf({ t, _ -> AppsRow(t, choice, apps) })
        show(x)
        onNodeWithText("Connect").performClick(); later(x)
        val ups = { x.engine.log.count { it.startsWith("up ") } }
        onNodeWithTag("this-device").performClick(); waitForIdle()
        says("Apps That Use the VPN"); says("All apps")
        onNodeWithTag("this-apps").performScrollTo().performClick(); waitForIdle()
        says("VPN Sync itself always uses the VPN.")
        onNodeWithText("Chrome").assertDoesNotExist()                 // (all apps: nothing to tick)
        onNodeWithTag("this-mode-Only").performClick(); waitForIdle()
        says("No app is chosen, so all apps use the VPN.")
        onNodeWithTag("this-app-org.chrome").performScrollTo().performClick(); waitForIdle()
        onNodeWithText("No app is chosen, so all apps use the VPN.").assertDoesNotExist()
        later(x)
        assertEquals(1, ups())                                        // (not one reconnection for every tick)
        x.sheets.close(); later(x)
        assertEquals(2, ups())
        says("Only these apps: 1")
    }

    @Test fun whileAndroidKeepsItOnThereIsNoDisconnect() = card { x ->
        x.setUp("Tokyo")
        val choice = AppChoice(x.store.platform.prefs)
        val apps = object : PhoneApps {
            override suspend fun list() = emptyList<PhoneApp>()
            override fun installed(id: String) = true
        }
        var opened = 0
        thisDeviceRows = listOf({ t, _ -> BlockRow(t, choice, apps) { opened++ } })
        x.engine.keptOn = true; x.engine.blocks = true
        show(x)
        onNodeWithText("Connect").performClick(); later(x)
        says("Android keeps this on. Turn it off in VPN settings."); onNodeWithText("Disconnect").assertDoesNotExist()
        onNodeWithTag("this-device").performClick(); waitForIdle()
        says("Block the internet without the VPN"); says("On: Android lets nothing out past the VPN.")
        onNodeWithText("Apps that don't use the VPN will have no internet while Android blocks connections.").assertDoesNotExist()
        choice.choose(AppMode.Except); choice.toggle("org.a"); waitForIdle()
        says("Apps that don't use the VPN will have no internet while Android blocks connections.")
        onNodeWithText("Open VPN Settings").performScrollTo().performClick(); waitForIdle()
        assertEquals(1, opened)
        onNodeWithText("Stop Using the VPN on This Computer…").performScrollTo().performClick(); waitForIdle()
        onNodeWithText("Always-on VPN is on for VPN Sync.", substring = true).assertExists()
    }

    /** Removing the server this phone is kept on is as Stop Using is: Android goes on wanting the VPN. */
    @Test fun removingTheServerAndroidKeepsOnWarnsToo() = card { x ->
        x.setUp("Paris", "Tokyo")          // (the last one set up is the chosen one)
        x.engine.keptOn = true
        show(x)
        onNodeWithText("Connect").performClick(); later(x)
        askRemove(x.sheets, x.store, "Paris"); waitForIdle()
        onNodeWithText("Always-on VPN is on for VPN Sync.", substring = true).assertDoesNotExist()
        x.sheets.asking = null
        askRemove(x.sheets, x.store, "Tokyo"); waitForIdle()
        onNodeWithText("Always-on VPN is on for VPN Sync.", substring = true).assertExists()
    }

    @Test fun trustedWifiAsksFirstAndListsTheNames() = card { x ->
        x.setUp("Tokyo")
        val away = Away(x.store.platform.prefs, { x.t })
        var asked = 0
        val access = object : AwayAccess {
            override suspend fun ask(): Boolean { asked++; return true }
            override fun granted() = true
            override fun locationOn() = true
        }
        thisDeviceRows = listOf({ _, _ -> AwayRow(away, access) })
        show(x)
        onNodeWithTag("this-device").performClick(); waitForIdle()
        onNodeWithText("Android calls a Wi-Fi's name a location.", substring = true).assertDoesNotExist()
        onAllNodes(isToggleable())[1].performClick(); waitForIdle()
        says("Android calls a Wi-Fi's name a location. VPN Sync uses it only to recognise the networks you trust.")
        assertEquals(0, asked)
        onNodeWithText("Continue").performClick(); waitForIdle()
        assertEquals(1, asked); assertEquals(true, away.enabled)
        says("No Wi-Fi is trusted yet, so VPN Sync connects on all of them.")
        away.seen(Net.Wifi("Home")); later(x)
        assertEquals(LinkState.Connected, x.t.link)
        onNodeWithText("Trust “Home”").performScrollTo().performClick(); later(x)
        says("Home"); assertEquals(LinkState.Off, x.t.link)
        onNodeWithContentDescription("Stop trusting Home").performScrollTo().performClick(); later(x)
        assertEquals(emptyList(), away.names); assertEquals(LinkState.Connected, x.t.link)
        x.t.disconnect(); later(x)
    }

    // MARK: more than one type

    private val both = setOf(LinkType.WireGuard, LinkType.AmneziaWG)
    private val plain = profile("203.0.113.7", "pixel")
    private val disguised = profile("203.0.113.7", "disguised").replace("[Interface]\n", "[Interface]\nJc = 4\nJmin = 40\nJmax = 70\n")

    /** What Tokyo and Paris send for pixel from now on. */
    private fun Fx.gives(wireGuard: String = plain, amnezia: String? = disguised) {
        val files = listOfNotNull("WireGuard/pixel.conf" to wireGuard, amnezia?.let { "Links/amneziawg/pixel.conf" to it })
        f.connector.answers["vpn-export-profiles --device 'pixel'"] = ok(files.joinToString("") { (n, text) -> tar(n, text).dropLast(1024) } + "\u0000".repeat(1024))
    }

    private fun ComposeUiTest.openSheet(x: Fx) { onNodeWithTag("this-device").performClick(); waitForIdle(); later(x) }
    private fun ComposeUiTest.openTypes() { onNodeWithTag("this-type").performScrollTo().performClick(); waitForIdle() }
    private val Fx.tokyo get() = t.entry("Tokyo")!!

    @Test fun noChoiceWithAWireGuardOnlyEngine() = card { x ->
        x.gives()
        x.setUp("Tokyo")
        show(x)
        openSheet(x)
        says("Connect through")
        onNodeWithTag("this-type").assertDoesNotExist()
        onNodeWithText("Connect with").assertDoesNotExist()
        assertEquals(setOf(LinkType.WireGuard), x.t.has(x.tokyo))
    }

    @Test fun choosingATypeUsesIt() = card(both) { x ->
        x.gives()
        x.setUp("Tokyo")
        show(x)
        says("Tokyo as pixel")
        openSheet(x)
        says("Connect with"); says("WireGuard")
        openTypes()
        says("The usual one. Fast, and easy on the battery.")
        says("WireGuard in disguise, for networks that block WireGuard.")
        onNodeWithText("Look for Other Types").assertDoesNotExist()
        onNodeWithTag("this-type-amneziawg").performClick(); later(x)
        assertEquals(LinkType.AmneziaWG, x.t.use(x.tokyo))
        onNodeWithText("goes straight to", substring = true).assertDoesNotExist()
        x.sheets.close(); x.sheets.close(); waitForIdle()
        says("Tokyo as pixel, with AmneziaWG")
        onNodeWithText("Connect").performClick(); later(x)
        assertEquals(disguised, x.engine.up)
    }

    /** Two servers in a row are WireGuard's alone: pixel goes in through Paris by its WireGuard profile. */
    @Test fun anotherTypeIsSaidToGoStraightThere() = card(both) { x ->
        x.gives(wireGuard = profile("203.0.113.8", "relayed"))
        x.setUp("Tokyo")
        show(x)
        openSheet(x); openTypes()
        onNodeWithText("goes straight to", substring = true).assertDoesNotExist()
        onNodeWithTag("this-type-amneziawg").performClick(); later(x)
        says("With AmneziaWG, this computer goes straight to Tokyo, not through Paris first.")
    }

    @Test fun aGoneTypeLeadsToTheChoice() = card(both) { x ->
        x.gives()
        x.setUp("Tokyo")
        x.t.useType(x.tokyo, LinkType.AmneziaWG)
        x.gives(amnezia = null)
        x.scope.backgroundScope.launch { x.t.getAgain(x.store, "Tokyo") }
        later(x)
        show(x)
        onNodeWithText("Connect").performClick(); later(x)
        says("AmneziaWG isn't set up for pixel on Tokyo any more. Choose another type to connect.")
        assertNull(x.engine.up)
        // (once that's said, no Connect beside it: it could only refuse again)
        onNodeWithText("Connect").assertDoesNotExist()
        onNodeWithText("Choose Type…").performClick(); waitForIdle()
        // (the server may have it again by now)
        onNodeWithText("Look for Other Types").assertExists()
        onNodeWithTag("this-type-wireguard").performClick(); later(x)
        x.sheets.close(); waitForIdle()
        onNodeWithText("Choose Type…").assertDoesNotExist()
        onNodeWithText("Connect").performClick(); later(x)
        assertEquals(plain, x.engine.up)
    }

    /** As a later version of the app would leave it: a type this one has never heard of. */
    @Test fun aChoiceThatCannotBeReadIsSaid() = card(both, before = {
        it.store.platform.prefs.setString("this.profiles", """["Tokyo/pixel"]""")
        it.store.platform.prefs.setString("this.types", """{"Tokyo/pixel":{"use":"quic9","has":["wireguard","quic9"]}}""")
    }) { x ->
        x.store.thisDevice = x.t
        show(x)
        onNodeWithText("Connect").performClick(); later(x)
        says("This version of VPN Sync can't read which type was chosen for Tokyo. Choose one to connect.")
        assertNull(x.engine.up)
        onNodeWithText("Choose Type…").assertExists()
    }

    @Test fun aGoneTypeThatIsBackIsFoundByLooking() = card(both) { x ->
        x.gives()
        x.setUp("Tokyo")
        x.t.useType(x.tokyo, LinkType.AmneziaWG)
        x.gives(amnezia = null)
        x.scope.backgroundScope.launch { x.t.getAgain(x.store, "Tokyo") }
        later(x)
        show(x)
        onNodeWithText("Connect").performClick(); later(x)
        onNodeWithText("Choose Type…").performClick(); waitForIdle()
        x.gives()
        onNodeWithText("Look for Other Types").performClick(); later(x)
        onNodeWithTag("this-type-amneziawg").assertIsSelected()
        x.sheets.close(); waitForIdle()
        onNodeWithText("Choose Type…").assertDoesNotExist()
        onNodeWithText("Connect").performClick(); later(x)
        assertEquals(disguised, x.engine.up)
    }

    @Test fun otherTypesAreLookedFor() = card(both) { x ->
        x.gives(amnezia = null)
        x.setUp("Tokyo")
        // (the look the sheet makes by itself fails: nothing is said)
        x.f.connector.answers["vpn-export-profiles --device 'pixel'"] = ok("", 66, "no such device")
        show(x)
        openSheet(x)
        openTypes()
        onNodeWithText("no such device", substring = true).assertDoesNotExist()
        onNodeWithText("Look for Other Types").performClick(); later(x)
        onNodeWithText("no such device", substring = true).assertExists()
        x.gives(amnezia = null)
        onNodeWithText("Look for Other Types").performClick(); later(x)
        onNodeWithText("no such device", substring = true).assertDoesNotExist()
        says("pixel has no other type on Tokyo.")
        x.gives()
        onNodeWithText("Look for Other Types").performClick(); later(x)
        onNodeWithTag("this-type-amneziawg").assertExists()
        onNodeWithText("Look for Other Types").assertDoesNotExist()
        assertEquals(LinkType.WireGuard, x.t.use(x.tokyo))
    }

    @Test fun openingTheSheetLooksForTypes() = card(both) { x ->
        x.gives(amnezia = null)
        x.setUp("Tokyo")
        x.gives()
        show(x)
        openSheet(x)
        assertEquals(both, x.t.has(x.tokyo))
        assertEquals(LinkType.WireGuard, x.t.use(x.tokyo))
    }

    @Test fun inChinese() = card { x ->
        x.setUp("Tokyo")
        Strings.language = Strings.Language.Chinese
        show(x)
        says("未连接"); says("Tokyo，作为 pixel"); onNodeWithText("连接").assertExists()
    }

    // MARK: the links

    private val every = LinkType.entries.toSet()

    private fun Fx.givesEvery(wireGuard: String = plain) {
        val files = listOf(
            "WireGuard/pixel.conf" to wireGuard, "Links/amneziawg/pixel.conf" to disguised, "Reality/pixel.txt" to realityLink(),
            "Links/hysteria2/pixel.txt" to hysteriaLink(), "Links/shadowsocks/pixel.txt" to shadowsocksLink(), "OpenVPN/pixel.ovpn" to ovpnProfile(),
        )
        f.connector.answers["vpn-export-profiles --device 'pixel'"] = ok(files.joinToString("") { (n, text) -> tar(n, text).dropLast(1024) } + "\u0000".repeat(1024))
    }

    /** On a small phone the list of six is longer than the screen: it scrolls, down to the last and the sentence under it. */
    @Test fun everyTypeScrollsOnASmallScreen() = runDesktopComposeUiTest(360, 640) {
        val x = Fx(every)
        try {
            x.givesEvery(wireGuard = profile("203.0.113.8", "relayed"))
            x.setUp("Tokyo")
            show(x)
            openSheet(x); openTypes()
            for (type in every) onNodeWithTag("this-type-${type.id}").performScrollTo().assertIsDisplayed()
            onNodeWithTag("this-type-shadowsocks").performClick(); later(x)
            assertEquals(LinkType.Shadowsocks, x.t.use(x.tokyo)); onNodeWithTag("this-type-shadowsocks").assertIsSelected()
            onNodeWithText("With Shadowsocks, this computer goes straight to Tokyo, not through Paris first.").performScrollTo().assertIsDisplayed()
            for (type in listOf(LinkType.OpenVPN, LinkType.Reality, LinkType.Hysteria2)) {
                onNodeWithTag("this-type-${type.id}").performScrollTo().performClick(); later(x)
                says("With ${type.shown}, this computer goes straight to Tokyo, not through Paris first.")
            }
            x.sheets.close(); x.sheets.close(); waitForIdle()
            onNodeWithText("Tokyo as pixel, with Hysteria2", useUnmergedTree = true).performScrollTo().assertExists()
            onNodeWithText("Connect").performScrollTo().performClick(); later(x)
            assertEquals(hysteriaLink(), x.engine.up)
        } finally { x.f.close() }
    }

    /**
     * The choice as the website shows it, on a phone: the sheet This Phone, and the list of types it opens, in English
     * and Chinese (build/snapshots/this-phone*.png, 400x889 dp at 2x). All made up.
     */
    @Test fun picturesOfTheChoice() {
        for (chinese in listOf(false, true)) runDesktopComposeUiTest(800, 1778) {
            val x = Fx(every, os = "android")
            try {
                Strings.language = if (chinese) Strings.Language.Chinese else Strings.Language.English
                x.givesEvery(); x.setUp("Tokyo")
                setContent {
                    VPNSyncTheme(false) {
                        CompositionLocalProvider(LocalDensity provides Density(2f)) {
                            Surface(Modifier.fillMaxSize().backdrop(), color = Color.Transparent, contentColor = MaterialTheme.colorScheme.onBackground) {
                                SheetHost(x.sheets) { ServersList(x.store, null) {} }
                            }
                        }
                    }
                }
                waitForIdle()
                val sfx = if (chinese) "-zh" else ""
                fun keep(name: String) {
                    // (the pointer off the rows: the one under it would be drawn as pointed at)
                    onRoot().performMouseInput { moveTo(Offset(width / 2f, height - 4f)) }; waitForIdle()
                    val f = java.io.File("build/snapshots/$name$sfx.png").apply { parentFile.mkdirs() }
                    javax.imageio.ImageIO.write(onRoot().captureToImage().toAwtImage(), "png", f)
                    assertTrue(f.length() > 20_000, f.name)
                }
                openSheet(x); onNodeWithTag("this-type").assertExists(); keep("this-phone")
                openTypes()
                for (type in every) onNodeWithTag("this-type-${type.id}").assertIsDisplayed()
                onNodeWithTag("this-type-wireguard").assertIsSelected(); keep("this-phone-types")
            } finally { x.f.close() }
        }
    }
}
