package local.vpnsync.ui.server

import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.runComposeUiTest
import java.time.Instant
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.ServerGuard
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.settings.StoreFixture

/** The guard's sheet: a kept device stays kept when the device list isn't there, and the warning judges what is sent. */
@OptIn(ExperimentalTestApi::class)
class OverageGuardTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    @AfterTest fun reset() { Strings.language = Strings.Language.System }

    @Test fun keptDevicesThatArentLoadedStayKept() = runComposeUiTest {
        val fx = StoreFixture()
        runBlocking { fx.store.importExported(listOf(exported("Tokyo"))) }
        val live = fx.store.live["Tokyo"]!!
        live.stop()
        fx.store.allowances["Tokyo"] = DataAllowance(2.0, 1_000_000_000, 500_000_000, 1000, Instant.now().plusSeconds(86400), Instant.now())
        fx.store.guards["Tokyo"] = ServerGuard(on = true, allowance = 2_000, kept = listOf("pixel-8", "tv"))
        fx.connector.answers["vpn-usage guard"] = ok("GUARD\ton\t2000\tboth\t100\t2026-12\t0\t0\tpixel-8,tv\n")
        val m = GuardModel(Sheets(), fx.store, "Tokyo", live)
        try {
            assertEquals(listOf("pixel-8", "tv"), m.names, "listed though no device is loaded")
            assertEquals(true, m.notLoaded)
            setContent { SheetHost { GuardContent(m) } }
            onNodeWithText("This server's devices haven't been read yet: only those kept already are listed.").assertExists()
            onNodeWithText("No device is kept: it would pause all of them.").assertDoesNotExist()
            m.apply()
            waitForIdle()
            val sent = fx.connector.opened.flatMap { it.runs }.last { "guard on" in it }
            assertTrue(sent.endsWith("--keep pixel-8,tv"), sent)
            // unticked both: then it says so, and what is sent has none
            onNodeWithTag("keep-pixel-8").performClick(); onNodeWithTag("keep-tv").performClick()
            waitForIdle()
            onNodeWithText("No device is kept: it would pause all of them.").assertExists()
            m.apply()
            waitForIdle()
            assertTrue(!fx.connector.opened.flatMap { it.runs }.last { "guard on" in it }.contains("--keep"))
        } finally { fx.close() }
    }
}
