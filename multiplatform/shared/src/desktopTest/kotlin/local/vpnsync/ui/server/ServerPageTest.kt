package local.vpnsync.ui.server

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.ServiceAction
import local.vpnsync.ui.Demo
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.VPNSyncTheme

@OptIn(ExperimentalTestApi::class)
class ServerPageTest {
    private fun page(d: Demo, onBack: (() -> Unit)?): @Composable () -> Unit = {
        VPNSyncTheme(false) { SheetHost { Box(Modifier.fillMaxSize()) { ServerPage(d.store, "Tokyo", d.store.live["Tokyo"]!!, onBack, d.extras) } } }
    }

    // (the demo's servers loop forever on the test scheduler, which the UI test would then never see idle: stop them)
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }

    private fun strings() = kotlinx.coroutines.runBlocking { Strings.load() }

    @Test fun tabsSwitch() = Demo().use { d ->
        strings(); d.quiet()
        runComposeUiTest {
            setContent(page(d) {})
            onNodeWithText("Devices").assertIsSelected()
            onNodeWithText("Traffic").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("Traffic").assertIsSelected()
            onNodeWithText("Activity").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("Activity").assertIsSelected()
        }
    }

    @Test fun backArrowCallsOnBack() = Demo().use { d ->
        strings(); d.quiet()
        var back = 0
        runComposeUiTest {
            setContent(page(d) { back++ })
            onNodeWithContentDescription("Back").performClick()
        }
        assertEquals(1, back)
    }

    @Test fun noBackArrowInTheDetailPane() = Demo().use { d ->
        strings(); d.quiet()
        runComposeUiTest {
            setContent(page(d, null))
            onNodeWithContentDescription("Back").assertDoesNotExist()
        }
    }

    @Test fun rebootAsksFirst() = Demo().use { d ->
        strings(); d.quiet()
        runComposeUiTest {
            setContent(page(d) {})
            onNodeWithContentDescription("Server actions").performClick()
            onNodeWithText("Reboot Server…").performClick()
            onNodeWithText("Reboot Tokyo?").assertExists()
            onNodeWithText("Every device is disconnected for about a minute.").assertExists()
            // nothing runs until it is confirmed
            onNodeWithText("Rebooting…").assertDoesNotExist()
        }
    }

    @Test fun words() = Demo().use { d ->
        strings(); d.quiet()
        val live = d.store.live["Tokyo"]!!
        assertEquals("Reboot Tokyo?", confirmTitle(ServiceAction("Tokyo", "reboot", "reboot"), "Tokyo"))
        assertEquals("Restart WireGuard on Tokyo?", confirmTitle(ServiceAction("Tokyo", "wireguard", "restart"), "Tokyo"))
        assertTrue(reachText(live, "Tokyo").contains("WireGuard UDP 51820 doesn't answer from Wi-Fi"), reachText(live, "Tokyo"))
        assertEquals("Activity (3)", tabTitle(ServerTab.Activity, 3))
        assertEquals("Activity", tabTitle(ServerTab.Activity, 0))
    }
}
