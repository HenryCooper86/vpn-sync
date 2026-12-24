package local.vpnsync.ui.server

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.ServerHome
import local.vpnsync.store.ServerCare
import local.vpnsync.store.importExported
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.snapshot

/** Reach Home on the sample servers: its states and buttons on a phone and a wide window, both languages, pictures. */
@OptIn(ExperimentalTestApi::class)
class HomeSheetTest {
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }

    private fun sheet(
        d: Demo, care: ServerCare, wide: Boolean = false, chinese: Boolean = false, server: String = "Tokyo",
        sheets: Sheets = Sheets(), body: ComposeUiTest.() -> Unit,
    ) = runComposeUiTest {
        kotlinx.coroutines.runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = if (chinese) Strings.Language.Chinese else Strings.Language.English
        try {
            setContent {
                VPNSyncTheme(false) {
                    androidx.compose.runtime.CompositionLocalProvider(androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(if (wide) 1f else 2f)) {
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            val s = LocalSheets.current
                            LaunchedEffect(Unit) { openHome(s, d.store, server, care, d.store.live[server]) }
                        } }
                    }
                }
            }
            waitForIdle()
            settle(d)
            body()
        } finally { Strings.language = was }
    }

    private fun ComposeUiTest.settle(d: Demo) { d.advance(1_000); waitForIdle() }
    private fun ComposeUiTest.tap(tag: String, d: Demo) { onNodeWithTag(tag).performScrollTo().performClick(); settle(d) }
    private fun ComposeUiTest.press(text: String, d: Demo) { onNodeWithText(text).performClick(); settle(d) }

    @Test fun aPhoneSharesRenamesCopiesAndLooksAgain() = Demo(os = "android").use { d ->
        d.quiet()
        val care = ServerCare()
        val sheets = Sheets()
        sheet(d, care, sheets = sheets) {
            onNodeWithText("Connected through Tokyo").assertExists()
            onNodeWithText("Family files").assertExists()
            onNodeWithText("Not shared").assertExists()
            onNodeWithText("raspberry-pi is on").assertExists()
            onNodeWithText("The names work while this device is on the VPN.").assertExists()
            onNodeWithText("With Private DNS", substring = true).assertExists()
            onNodeWithText("2 devices. Everyone else sees nothing of your home.").assertExists()
            tap("home-share-192.168.1.40", d)
            assertEquals(3, care.home?.shared)
            onNodeWithText("Not shared").assertDoesNotExist()
            tap("home-open-192.168.1.20", d)
            assertEquals(listOf("smb://nas.home"), d.platform.opened)
            tap("home-more-192.168.1.20", d)
            press("Copy Address", d)
            assertEquals("10.80.77.10", d.platform.copied.last())
            tap("home-more-192.168.1.20", d)
            press("Copy Name", d)
            assertEquals("nas.home", d.platform.copied.last())
            tap("home-more-192.168.1.20", d)
            press("Rename…", d)
            onNodeWithTag("home-name").performTextReplacement("Family Box"); waitForIdle()
            onNodeWithText("family-box.home").assertExists()
            press("Save", d)
            assertEquals("family-box", care.home?.things?.first()?.name)
            tap("home-more-192.168.1.20", d)
            press("Stop Sharing", d)
            assertEquals(false, care.home?.things?.first()?.on)
            press("Look Again", d)
            assertEquals(null, care.homeFailed)
            tap("home-who", d)
            tap("home-who-@Alex", d)
            assertEquals(emptyList(), care.home?.who)
            onNodeWithText("Nobody yet. Choose who can.").assertExists()
        }
    }

    @Test fun someoneChosenWhoIsGoneCanBeTakenAway() = Demo(os = "android").use { d ->
        d.quiet()
        // (a person without devices now, a removed device, and one that was given to a person since)
        local.vpnsync.model.DemoAnswers.run("Tokyo", "sudo -n /usr/local/sbin/vpn-home who '@Gone' 'old-phone' 'alex-iphone' '@Alex'", d.store.clock())
        val care = ServerCare()
        sheet(d, care) {
            tap("home-who", d)
            onNodeWithTag("home-who-@Gone").assertExists()
            onNodeWithTag("home-who-alex-iphone").assertExists()
            tap("home-who-old-phone", d)
            // (what the server would refuse isn't sent with the rest)
            assertEquals(listOf("alex-iphone", "@Alex").toSet(), care.home?.who?.toSet())
        }
    }

    @Test fun aWideWindowHasSwitchesAndTheRoute() = Demo().use { d ->
        d.quiet()
        val care = ServerCare()
        val sheets = Sheets()
        sheet(d, care, wide = true, sheets = sheets) {
            onNodeWithText("Through Tokyo").assertExists()
            onNodeWithText("Home is connected").assertExists()
            onNodeWithText("The names work while this computer is on the VPN.").assertExists()
            onNodeWithText("With Private DNS", substring = true).assertDoesNotExist()
            onNodeWithText("Your devices", useUnmergedTree = true).assertExists()
            onNodeWithTag("home-share-192.168.1.20").assertIsOn()
            onNodeWithTag("home-share-192.168.1.40").assertIsOff()
            tap("home-share-192.168.1.40", d)
            onNodeWithTag("home-share-192.168.1.40").assertIsOn()
            // turning it off asks first
            onNodeWithText("Turn Off…").performScrollTo().performClick(); settle(d)
            assertEquals("Turn off Reach Home?", sheets.asking?.title)
            assertEquals(ServerHome.State.on, care.home?.state)
            sheets.asking!!.run(); sheets.asking = null; settle(d)
            assertEquals(ServerHome.State.off, care.home?.state)
            onNodeWithText("Pick something at home that is always on").assertExists()
        }
    }

    @Test fun settingUpGivesTheCommandTheFileOrSaysWhereToGo() = Demo(os = "android").use { d ->
        d.quiet()
        val care = ServerCare()
        d.run { care.loadHome("Tokyo", d.store); care.changeHome("off", listOf("off"), "Tokyo", d.store) }
        val sheets = Sheets()
        sheet(d, care, sheets = sheets) {
            assertEquals("Cancel", sheets.stack.last().dismissLabel)
            onNodeWithTag("home-way-mac").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("In VPN Sync on the Mac that stays at home, choose Reach Home in the Tools menu.").assertExists()
            onNodeWithText("Get the Command").assertDoesNotExist()
            onNodeWithTag("home-way-router").performScrollTo().performClick(); waitForIdle()
            onNodeWithTag("home-network").performTextReplacement("8.8.8.0/24"); waitForIdle()
            onNodeWithText("Get the File").assertIsNotEnabled()
            onNodeWithTag("home-network").performTextReplacement("192.168.7.0/24"); waitForIdle()
            onNodeWithText("Get the File").assertIsEnabled()
            onNodeWithTag("home-way-linux").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("Get the Command").performScrollTo().performClick(); settle(d)
            assertEquals(ServerHome.State.waiting, care.home?.state)
            assertEquals("Done", sheets.stack.last().dismissLabel)
            onNodeWithTag("home-code").assertExists()
            onNodeWithText("Waiting for home to connect").assertExists()
            onNodeWithText("Copy").performScrollTo().performClick(); waitForIdle()
            assertTrue(d.platform.copied.last().endsWith("sudo bash"))
            onNodeWithText("Start Over").performScrollTo().performClick(); settle(d)
            assertEquals(ServerHome.State.off, care.home?.state)
            onNodeWithTag("home-way-router").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("Get the File").performScrollTo().performClick(); settle(d)
            onNodeWithText("Share the File…").performScrollTo().performClick(); settle(d)
            assertEquals("vpn-sync-home.conf", d.platform.shared.last().single().name)
            assertTrue(!d.platform.shared.last().single().exists(), "the file with the key is gone again")
        }
    }

    /** Set up and waiting: it asks every five seconds and goes on by itself. */
    @Test fun waitingGoesOnByItself() = Demo().use { d ->
        d.quiet()
        val care = ServerCare()
        d.run { care.loadHome("Tokyo", d.store); care.setUpHome(ServerHome.Way.linux, "", "Tokyo", d.store) }
        sheet(d, care) {
            onNodeWithTag("home-code").assertExists()
            // (home has connected: the sample's server says so from now on)
            local.vpnsync.model.DemoAnswers.reset()
            mainClock.advanceTimeBy(6_000); settle(d)
            onNodeWithText("Connected through Tokyo").assertExists()
            onNodeWithTag("home-code").assertDoesNotExist()
        }
    }

    @Test fun inChinese() = Demo(os = "android").use { d ->
        d.quiet()
        sheet(d, ServerCare(), chinese = true) {
            onNodeWithText("经由 Tokyo 连接").assertExists()
            onNodeWithText("在家里找到的").assertExists()
            onNodeWithText("未共享").assertExists()
            onNodeWithText("这台设备连着 VPN 时，这些名称可以使用。").assertExists()
        }
    }

    @Test fun toolsTooOld() = Demo().use { d ->
        d.quiet()
        sheet(d, ServerCare(), server = "Oregon") {
            onNodeWithText(local.vpnsync.model.toolsTooOld("Oregon")).assertExists()
            onNodeWithText("Set Up…").assertExists()
        }
    }

    /** Home not answering, and a home with nothing found: said in words, and nothing can be looked for. */
    @Test fun aHomeThatDroppedOut() = lost { f, care ->
        for (wide in listOf(false, true)) for (dark in listOf(true, false)) {
            val name = "home-lost-${if (wide) "wide" else "phone"}-${if (dark) "dark" else "light"}"
            val m = HomeModel(Sheets(), f.store, "Tokyo", care, f.store.live["Tokyo"])
            assertTrue(snapshot(name, width = if (wide) 1100 else 360, height = 800, dark = dark) {
                val sheets = androidx.compose.runtime.remember { Sheets() }
                SheetHost(sheets) { Box(Modifier.fillMaxSize()) { LaunchedEffect(Unit) { sheets.show("Reach Home") { HomeContent(m) } } } }
            }.length() > 1000)
        }
        assertEquals(ServerHome.State.lost, care.home?.state)
    }

    private fun lost(body: (local.vpnsync.ui.settings.StoreFixture, ServerCare) -> Unit) {
        val f = local.vpnsync.ui.settings.StoreFixture()
        try {
            f.connector.answers["vpn-home status"] = local.vpnsync.store.ok("HOME\tlost\tlinux\traspberry-pi\t192.168.1.0/24\t1765000000\t-\n")
            val care = ServerCare()
            kotlinx.coroutines.runBlocking {
                f.store.importExported(listOf(local.vpnsync.store.exported("Tokyo")))
                care.loadHome("Tokyo", f.store)
            }
            body(f, care)
        } finally { f.close() }
    }

    @Test fun pictures() {
        for (chinese in listOf(false, true)) for (wide in listOf(false, true)) Demo(os = if (wide) "linux" else "android").use { d ->
            d.quiet()
            val sfx = if (chinese) "-zh" else ""
            val connected = ServerCare()
            val setup = ServerCare()
            val waiting = ServerCare()
            val router = ServerCare()
            val mac = ServerCare()
            d.run { d.store.live["Tokyo"]!!.check() }
            d.run { connected.loadHome("Tokyo", d.store) }
            fun off() = d.run { setup.loadHome("Tokyo", d.store); setup.changeHome("off", listOf("off"), "Tokyo", d.store) }
            fun shots(state: String, care: ServerCare, way: ServerHome.Way? = null, height: Int = 844) {
                for (dark in listOf(true, false)) {
                    val name = "home-$state-${if (wide) "wide" else "phone"}-${if (dark) "dark" else "light"}$sfx"
                    val m = HomeModel(Sheets(), d.store, "Tokyo", care, d.store.live["Tokyo"])
                    d.run { if (care.home?.state == ServerHome.State.waiting) m.code = care.homeCode("Tokyo", d.store) }
                    assertTrue(snapshot(name, width = if (wide) 1100 else 390, height = if (wide) 800 else height, dark = dark, chinese = chinese) {
                        val sheets = androidx.compose.runtime.remember { Sheets() }
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            LaunchedEffect(Unit) {
                                m.network = "192.168.1.0/24"
                                way?.let { m.way = it }
                                care.home?.way?.let { m.way = it }
                                sheets.show(local.vpnsync.tr("Reach Home")) { HomeContent(m) }
                            }
                        } }
                    }.length() > 1000)
                }
            }
            shots("on", connected)
            off()
            shots("setup", setup)
            d.run { waiting.loadHome("Tokyo", d.store); waiting.setUpHome(ServerHome.Way.linux, "", "Tokyo", d.store) }
            shots("waiting", waiting)
            d.run { router.loadHome("Tokyo", d.store); router.setUpHome(ServerHome.Way.router, "192.168.1.0/24", "Tokyo", d.store) }
            shots("router", router)
            off()
            shots("mac", setup, ServerHome.Way.mac)
        }
    }
}
