package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.unit.Density
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.DemoAnswers
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.store.remove
import local.vpnsync.ui.settings.StoreFixture
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.snapshot

/** Two Servers in a Row on the sample servers: turning it on, the link, back to one server, its other states, pictures. */
@OptIn(ExperimentalTestApi::class)
class TwoServersSheetTest {
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }

    private fun sheet(d: Demo, device: String, sheets: Sheets, wide: Boolean = false, server: String = "Tokyo", body: ComposeUiTest.() -> Unit) = runComposeUiTest {
        kotlinx.coroutines.runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = Strings.Language.English
        try {
            setContent {
                VPNSyncTheme(false) {
                    CompositionLocalProvider(LocalDensity provides Density(if (wide) 1f else 2f)) {
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            val s = LocalSheets.current
                            LaunchedEffect(Unit) { openTwoServers(s, d.store, server, device, d.store.live[server]!!) }
                        } }
                    }
                }
            }
            waitForIdle()
            settle(d)
            body()
        } finally { Strings.language = was }
    }

    /** (No longer than it takes: the moving route is drawn for every moment that goes by.) */
    private fun ComposeUiTest.settle(d: Demo) { repeat(3) { d.advance(700); waitForIdle() } }
    private fun ComposeUiTest.tap(tag: String, d: Demo) { onNodeWithTag(tag).performScrollTo().performClick(); settle(d) }

    @Test fun turnedOnAndOffAgain() = Demo(os = "android").use { d ->
        d.quiet()
        val sheets = Sheets()
        sheet(d, "pixel-8", sheets) {
            onNodeWithText("The device needs this new profile once.").assertExists()
            onNodeWithTag("relay-off").assertDoesNotExist()
            tap("relay-main", d)
            // the link follows, from the way out
            assertEquals(2, sheets.stack.size)
            onNodeWithText("Make Setup Link").assertExists()
            sheets.close()
            settle(d)
            onNodeWithText("Send the setup link to finish").assertExists()
            tap("relay-off", d)
            assertEquals("Back to one server?", sheets.asking?.title)
            val ask = sheets.asking!!
            sheets.asking = null
            ask.run()
            settle(d)
            onNodeWithText("The device needs this new profile once.").assertExists()
        }
    }

    @Test fun oneThatIsOnInAWideWindow() = Demo(os = "linux").use { d ->
        d.quiet()
        sheet(d, "alex-iphone", Sheets(), wide = true) {
            onNodeWithText("Connected").assertExists()
            onNodeWithText("Tokyo knows your address, not the sites").assertExists()
            onNodeWithText("Use One Server…").assertExists()
        }
    }

    @Test fun oldToolsAndOnlyOneServer() = Demo(os = "android").use { d ->
        d.quiet()
        sheet(d, "dev-box", Sheets(), server = DemoAnswers.oldTools) {
            onNodeWithText("Oregon's tools are too old", substring = true).assertExists()
            onNodeWithText("Set Up…").assertExists()
        }
        d.store.remove("Frankfurt"); d.store.remove("Oregon")
        sheet(d, "pixel-8", Sheets()) { onNodeWithText("This needs a second server").assertExists() }
    }

    /** Two servers that aren't the sample, with pixel going in through Tokyo and out through Frankfurt. */
    private fun real(fail: String?, takes: (String) -> Long = { 0L }, body: (StoreFixture, () -> RelayModel, List<String>) -> Unit) {
        val f = StoreFixture()
        val log = mutableListOf<String>()
        try {
            f.connector.takes = takes
            f.connector.respondOn = { c, command ->
                val words = command.substringAfter("/usr/local/sbin/vpn-relay ", "").replace("'", "")
                val tokyo = c.host == "203.0.113.1"
                if (words.isNotEmpty()) log += (if (tokyo) "Tokyo " else "Frankfurt ") + words
                when {
                    words.isEmpty() -> null
                    fail != null && words.startsWith(fail) -> ok("", 1, "vpn-relay: no\n")
                    words == "where" -> ok("WHERE\t203.0.113.2\t51820\n")
                    words == "status" && tokyo -> ok("RELAY\t51900\t203.0.113.2\t51820\tFrankfurt\nFIRST\tpixel\tFrankfurt\n")
                    words == "status" -> ok("SECOND\tpixel\tTokyo\t203.0.113.1\t51900\t1\t0\n")
                    else -> ok("PASS\t51900\t203.0.113.2\n")
                }
            }
            kotlinx.coroutines.runBlocking { f.store.importExported(listOf(exported("Tokyo"), exported("Frankfurt", "203.0.113.2"))) }
            body(f, { RelayModel(Sheets(), f.store, "Tokyo", "pixel", f.store.live["Tokyo"]!!).also { m -> kotlinx.coroutines.runBlocking { m.load() } } }, log)
        } finally { f.close() }
    }

    @Test fun anOldWayThatWontLetGoStopsTheChange() = real("unpass") { _, model, log ->
        val m = model()
        m.pickEntry("Frankfurt")
        m.turnOn(send = false)
        assertEquals("Tokyo: no", m.failed)
        assertTrue(log.none { " pass " in it }, log.toString())
        assertEquals("Tokyo", m.way?.entry)          // still known, so it's tried again next time
    }

    @Test fun aChangeGoingOnIsKnownToASheetOpenedAgain() = real(null, takes = { if ("unvia" in it) 3_000 else 0 }) { f, model, _ ->
        model().turnOff()
        val again = model()
        assertTrue(again.working)
        again.turnOff()
        // (counted as sent: the answer is still on its way)
        assertEquals(1, f.connector.opened.flatMap { it.runs }.count { "vpn-relay unvia" in it })
    }

    @Test fun pictures() {
        for (chinese in listOf(false, true)) for (wide in listOf(false, true)) Demo(os = if (wide) "linux" else "android").use { d ->
            d.quiet()
            val sfx = if (chinese) "-zh" else ""
            val live = d.store.live["Tokyo"]!!
            fun shots(state: String, device: String) {
                for (dark in listOf(true, false)) {
                    kotlinx.coroutines.runBlocking { Strings.load() }
                    val was = Strings.language
                    Strings.language = if (chinese) Strings.Language.Chinese else Strings.Language.English
                    val m = RelayModel(Sheets(), d.store, "Tokyo", device, live)
                    try { d.run { m.start() } } finally { Strings.language = was }
                    val name = "hop-$state-${if (wide) "wide" else "phone"}-${if (dark) "dark" else "light"}$sfx"
                    assertTrue(snapshot(name, width = if (wide) 1100 else 390, height = if (wide) 800 else 1020, dark = dark, chinese = chinese) {
                        val sheets = remember { Sheets() }
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            LaunchedEffect(Unit) { sheets.show(local.vpnsync.tr("Two Servers in a Row")) { TwoServersContent(m) } }
                        } }
                    }.length() > 1000)
                }
            }
            shots("off", "pixel-8")
            shots("on", "alex-iphone")
            d.store.remove("Frankfurt"); d.store.remove("Oregon")
            shots("alone", "pixel-8")
        }
    }
}
