package local.vpnsync.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runDesktopComposeUiTest
import androidx.compose.ui.unit.dp
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.platform.Platform
import local.vpnsync.platform.Platforms
import local.vpnsync.ui.devices.openDevice
import local.vpnsync.ui.settings.openSettings

/** A window that crosses 840 dp (a phone turned, a window resized) keeps what is open; toasts and shortcuts. */
@OptIn(ExperimentalTestApi::class)
class WindowChangesTest {
    private fun Demo.quiet() { kotlinx.coroutines.runBlocking { Strings.load() }; store.live.values.forEach { it.stop() }; advance(1_000) }

    private class Desk(val p: Platform) : Platform by p { override val os = "linux" }

    @Test fun aSheetKeepsItsCleanupWhenTheWindowIsTurned() = Demo().use { d ->
        d.quiet()
        val sheets = Sheets()
        var closed = 0
        sheets.show("One", onClose = { closed++ }) { Text("body") }
        var w by mutableStateOf(412)
        runDesktopComposeUiTest(1000, 900) {
            setContent { Box(Modifier.requiredWidth(w.dp).fillMaxHeight()) { App(d.store, dark = false, sheets = sheets) } }
            waitForIdle()
            w = 915; waitForIdle()
            w = 412; waitForIdle()
            assertEquals(0, closed, "turning the window isn't closing the sheet")
            assertEquals(1, sheets.stack.size)
            sheets.show("Two", onClose = { closed += 10 }) { Text("body") }
            sheets.closeAll(); sheets.closeAll()
            assertEquals(11, closed, "each once, however they were closed")
            sheets.show("Three", onClose = { closed += 100 }) { Text("body") }
            sheets.close(); sheets.close()
            assertEquals(111, closed)
        }
    }

    @Test fun theAppGoingAwayRunsTheCleanupOnce() = Demo().use { d ->
        d.quiet()
        val sheets = Sheets()
        var closed = 0
        sheets.show("One", onClose = { closed++ }) { Text("body") }
        runDesktopComposeUiTest(1000, 900) {
            setContent { App(d.store, dark = false, sheets = sheets) }
            waitForIdle()
        }                                                   // (the window closed: the composition is gone)
        assertEquals(1, closed)
        sheets.closeAll()
        assertEquals(1, closed)
    }

    @Test fun aDevicesProfilesSurviveTheTurn() = Demo().use { d ->
        d.quiet()
        val sheets = Sheets()
        var w by mutableStateOf(412)
        val m = openDevice(sheets, d.store, "Tokyo", "pixel-8", d.store.live["Tokyo"]!!)
        d.run { m.loadAll() }
        assertTrue(m.files.isNotEmpty())
        runDesktopComposeUiTest(1000, 900) {
            setContent { Box(Modifier.requiredWidth(w.dp).fillMaxHeight()) { App(d.store, dark = false, sheets = sheets) } }
            waitForIdle()
            w = 915; waitForIdle()
            assertTrue(m.files.all { it.url.exists() }, "the files are still there")
            assertEquals(1, sheets.stack.size)
            sheets.close(); waitForIdle()
            assertTrue(m.files.none { it.url.exists() }, "and gone when the sheet closes")
        }
    }

    /** What a wide window shows is the server a phone had open, and the other way. */
    @Test fun theServerStaysOpenWhenTheWindowChanges() = Demo().use { d ->
        d.quiet()
        var w by mutableStateOf(412)
        runDesktopComposeUiTest(1000, 900) {
            setContent { Box(Modifier.requiredWidth(w.dp).fillMaxHeight()) { App(d.store, dark = false) } }
            onAllNodesWithText("Frankfurt")[0].performClick(); waitForIdle()
            w = 915; waitForIdle()
            onNodeWithText("Choose a server in the sidebar.").assertDoesNotExist()
            onAllNodesWithText("Tokyo")[0].performClick(); waitForIdle()
            w = 412; waitForIdle()
            onNodeWithContentDescription("Back").assertExists()
            assertEquals("Tokyo", d.store.chosenServer)
        }
    }

    /** The × of a toast over a wide screen's sheet is reachable: the toast is in the sheet's own layer. */
    @Test fun aToastIsInFrontOfAWideSheet() = Demo().use { d ->
        d.quiet()
        val sheets = Sheets()
        sheets.show("Sheet") { Text("body") }
        runDesktopComposeUiTest(1100, 800) {
            setContent { App(d.store, dark = false, sheets = sheets) }
            waitForIdle()
            sheets.toast("Copied it"); waitForIdle()
            assertEquals(1, onAllNodesWithText("Copied it").fetchSemanticsNodes().size, "shown once")
            onNodeWithContentDescription("Close").performClick(); waitForIdle()
            assertEquals(null, sheets.toast, "the dialog didn't block it")
            assertTrue(sheets.open, "and tapping it didn't close the sheet")
        }
    }

    private fun androidx.compose.ui.test.ComposeUiTest.press(k: Key, alt: Boolean = false) {
        onAllNodes(isRoot())[0].performKeyInput {
            keyDown(Key.CtrlLeft); if (alt) keyDown(Key.AltLeft)
            pressKey(k)
            if (alt) keyUp(Key.AltLeft); keyUp(Key.CtrlLeft)
        }
        waitForIdle()
    }

    private fun androidx.compose.ui.test.ComposeUiTest.tab(): List<String?> = onAllNodes(isSelected()).fetchSemanticsNodes().map {
        it.config.getOrNull(SemanticsProperties.Text)?.joinToString() ?: it.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString()
    }

    @Test fun shortcutsWorkAfterSettingsWasOpenedAndClosed() = Demo().use { d ->
        d.quiet()
        Platforms.current = Desk(d.platform)
        d.store.chosenServer = "Tokyo"
        val sheets = Sheets()
        runDesktopComposeUiTest(1100, 760) {
            setContent { App(d.store, dark = false, sheets = sheets) }
            waitForIdle()
            press(Key.Two)
            val traffic = tab()
            assertTrue(traffic.isNotEmpty())
            press(Key.One)
            assertTrue(tab() != traffic, "Ctrl+1 goes to the first tab")
            onNodeWithContentDescription("Settings").performClick(); waitForIdle()
            press(Key.Two)
            assertTrue(tab() != traffic, "not with a sheet open")
            onNodeWithText("Done").performClick(); waitForIdle()
            press(Key.Two)
            assertEquals(traffic, tab(), "Ctrl+2 after Settings closed")
            // a click in the sidebar leaves the focus outside the page
            onAllNodesWithText("Tokyo")[0].performClick(); waitForIdle()
            press(Key.One)
            assertTrue(tab() != traffic, "Ctrl+1 with the focus in the sidebar")
            // AltGr is Ctrl+Alt on Windows, and types a letter on some keyboards
            press(Key.Two, alt = true)
            assertTrue(tab() != traffic)
            press(Key.N, alt = true)
            assertEquals(0, sheets.stack.size)
            press(Key.N)
            assertEquals(1, sheets.stack.size, "Ctrl+N adds a device")
        }
    }

    @Test fun settingsIsOpenedOnce() = Demo().use { d ->
        val sheets = Sheets()
        Strings.language = Strings.Language.English
        openSettings(sheets, d.store); openSettings(sheets, d.store)
        assertEquals(1, sheets.stack.size)
        sheets.close()
        openSettings(sheets, d.store)
        assertEquals(1, sheets.stack.size, "and again after it was closed")
    }
}
