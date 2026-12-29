package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import local.vpnsync.Strings
import local.vpnsync.model.DemoData
import local.vpnsync.model.DeviceInfo
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalNav
import local.vpnsync.ui.LocalStore
import local.vpnsync.ui.Nav
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.settings.StoreFixture

/** Places at once: what the sheet sends to the server, and what the rows say. */
@OptIn(ExperimentalTestApi::class)
class PlacesTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    @AfterTest fun reset() { Strings.language = Strings.Language.System }

    /** A server whose report is the demo's: pixel-8 at most 3 and paused, Alex at most 2 and told. */
    private fun server(): StoreFixture {
        val fx = StoreFixture()
        runBlocking { fx.store.importExported(listOf(exported("Tokyo"))) }
        fx.connector.answers["vpn-usage report"] = ok(DemoData.usage("Tokyo").joinToString("\n", postfix = "\n"))
        val live = fx.store.live["Tokyo"]!!
        live.stop()
        runBlocking { live.refreshUsage() }
        return fx
    }

    /** Opens the sheet, does [taps] on it, presses [last], and returns what was sent to the server. */
    private fun ComposeUiTest.sent(fx: StoreFixture, sheets: Sheets, device: String, person: Boolean, last: String, taps: ComposeUiTest.() -> Unit = {}): String {
        runOnIdle { openRule(sheets, fx.store, "Tokyo", device, fx.store.live["Tokyo"]!!, DeviceRule.places, person) }
        waitForIdle()
        taps()
        onNodeWithText(last).performClick()
        waitForIdle()
        return fx.connector.opened.flatMap { it.runs }.last { "places" in it }.substringAfter("/usr/local/sbin/").replace("'", "")
    }

    private fun ComposeUiTest.tap(text: String) { onAllNodesWithText(text).onLast().performClick(); waitForIdle() }

    @Test fun theSheetSendsTheRightCommand() = runComposeUiTest {
        val fx = server()
        val sheets = Sheets()
        try {
            setContent { SheetHost(sheets) {} }
            assertEquals("vpn-usage places pixel-8 3 --action alert", sent(fx, sheets, "pixel-8", false, "Save") { tap("Only tell me") })
            assertEquals("vpn-usage places pixel-8 2 --action pause", sent(fx, sheets, "pixel-8", false, "Save") { tap("At most"); tap("2") })
            assertEquals("vpn-usage places pixel-8 none", sent(fx, sheets, "pixel-8", false, "No Limit"))
            assertEquals("vpn-usage person-places Alex 2 --action pause", sent(fx, sheets, "Alex", true, "Save") { tap("Pause their devices") })
            assertEquals("vpn-usage person-places Alex none", sent(fx, sheets, "Alex", true, "No Limit"))
        } finally { fx.close() }
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    @Test fun theRowsSayIt() = Demo().use { d ->
        val live = d.store.live["Tokyo"]!!
        kotlinx.coroutines.Dispatchers.resetMain()
        runComposeUiTest {
            setContent {
                CompositionLocalProvider(LocalStore provides d.store, LocalNav provides Nav()) {
                    SheetHost {
                        Column {
                            DeviceRulesSection(d.store, "Tokyo", "pixel-8", live)
                            DeviceRow(d.store, DeviceInfo("pixel-8"), live)
                        }
                    }
                }
            }
            onNodeWithText("Places at once").assertExists()
            // once in the rule's row, once under the device in the list
            assertEquals(2, onAllNodesWithText("At most 3, pauses").fetchSemanticsNodes().size)
            onNodeWithText("In use from 3 places").assertExists()
        }
    }
}
