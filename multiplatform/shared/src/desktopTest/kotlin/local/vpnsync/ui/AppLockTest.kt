package local.vpnsync.ui

import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runDesktopComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.ui.settings.StoreFixture

/**
 * The lock over the whole app: what's underneath stays as it was (a form keeps what was typed) but can't be read by
 * a screen reader, reached with a keyboard, or seen in a menu or a question that was open when the app locked.
 */
@OptIn(ExperimentalTestApi::class)
class AppLockTest {
    private fun app(test: ComposeUiTest.(StoreFixture, Sheets) -> Unit) {
        runBlocking { Strings.load() }
        val fx = StoreFixture()
        fx.platform.unlockAnswer = false                // (a prompt that's cancelled)
        try {
            runBlocking { fx.store.importExported(listOf(exported("Tokyo"))) }
            fx.store.live.values.forEach { it.stop() }
            fx.store.lockEnabled = true
            val sheets = Sheets()
            runDesktopComposeUiTest(400, 860) {
                setContent { App(fx.store, dark = false, sheets = sheets) }
                waitForIdle()
                test(fx, sheets)
            }
        } finally { fx.close() }
    }

    /** As Android does it: the app is left, and opened again; the prompt is cancelled. */
    private fun ComposeUiTest.lock(fx: StoreFixture) {
        fx.store.wentToBackground(); fx.store.becameActive(); waitForIdle()
        assertTrue(fx.store.locked)
        onNodeWithText("VPN Sync is locked").assertExists()
    }

    private fun ComposeUiTest.unlock(fx: StoreFixture) {
        fx.platform.unlockAnswer = true
        onNodeWithText("Unlock").performClick(); waitForIdle()
        assertFalse(fx.store.locked)
    }

    @Test fun aScreenReaderReadsOnlyTheLock() = app { fx, _ ->
        onAllNodesWithText("Tokyo")[0].assertExists()
        onNodeWithContentDescription("Settings").assertExists()
        lock(fx)
        assertEquals(0, onAllNodesWithText("Tokyo", substring = true).fetchSemanticsNodes().size, "the server's name")
        assertEquals(0, onAllNodesWithText("203.0.113.1", substring = true).fetchSemanticsNodes().size, "its address")
        onNodeWithContentDescription("Settings").assertDoesNotExist()
        onNodeWithContentDescription("All-server tools").assertDoesNotExist()
        unlock(fx)
        onAllNodesWithText("Tokyo")[0].assertExists()
        onNodeWithContentDescription("Settings").assertExists()
    }

    /** A finger on the lock (moves between down and up, as on a phone) reaches nothing underneath, only Unlock. */
    @Test fun aFingerReachesOnlyUnlock() = app { fx, sheets ->
        val settings = onNodeWithContentDescription("Settings").getBoundsInRoot()
        val server = onAllNodesWithText("Tokyo")[0].getBoundsInRoot()
        lock(fx)
        val asked = fx.platform.unlockAsked
        for (b in listOf(settings, server)) {
            val at = with(density) { Offset(((b.left + b.right) / 2).toPx(), ((b.top + b.bottom) / 2).toPx()) }
            onRoot().performTouchInput { down(at); moveBy(Offset(0f, 1f)); moveBy(Offset(1f, 0f)); up() }
            waitForIdle()
        }
        assertEquals(asked, fx.platform.unlockAsked, "touches off the button ask for nothing")
        onNodeWithText("Unlock").performTouchInput { down(center); moveBy(Offset(0f, 1f)); up() }; waitForIdle()
        assertEquals(asked + 1, fx.platform.unlockAsked, "a finger on Unlock asks")
        unlock(fx)
        assertEquals(0, sheets.stack.size, "neither Settings nor the server opened under the lock")
    }

    @Test fun anOpenSheetIsNotReadAndKeepsWhatWasTyped() = app { fx, sheets ->
        onNodeWithContentDescription("Settings").performClick(); waitForIdle()
        onNodeWithText("Add Server…").performClick(); waitForIdle()
        onNodeWithTag("name").performTextInput("Osaka"); waitForIdle()
        lock(fx)
        assertEquals(0, onAllNodesWithText("Osaka", substring = true).fetchSemanticsNodes().size)
        assertEquals(2, sheets.stack.size, "the sheets are still open underneath")
        unlock(fx)
        onNodeWithText("Osaka").assertExists()
    }

    @Test fun anOpenMenuCloses() = app { fx, _ ->
        onNodeWithContentDescription("All-server tools").performClick(); waitForIdle()
        onNodeWithText("Refresh").assertExists()
        lock(fx)
        onNodeWithText("Refresh").assertDoesNotExist()
        unlock(fx)
        onNodeWithText("Refresh").assertDoesNotExist()
    }

    @Test fun aQuestionWaitsUnderTheLock() = app { fx, sheets ->
        var ran = false
        sheets.confirm("Remove Tokyo?", "Its key goes too.", confirm = "Remove") { ran = true }
        waitForIdle()
        onNodeWithText("Remove Tokyo?").assertExists()
        lock(fx)
        onNodeWithText("Remove Tokyo?").assertDoesNotExist()
        onNodeWithText("Remove").assertDoesNotExist()
        unlock(fx)
        onNodeWithText("Remove Tokyo?").assertExists()
        assertFalse(ran)
    }

    /** A keyboard on the phone: Tab and Enter stay on the lock, whatever was in focus before. */
    @Test fun aKeyboardReachesOnlyUnlock() = app { fx, sheets ->
        onNodeWithContentDescription("Settings").performClick(); waitForIdle()
        onNodeWithText("Add Server…").performClick(); waitForIdle()
        onNodeWithTag("name").performClick(); waitForIdle()
        lock(fx)
        val asked = fx.platform.unlockAsked
        onNodeWithText("Unlock").assertIsFocused()
        repeat(12) {
            onRoot().performKeyInput { pressKey(Key.Tab) }; waitForIdle()
            onNodeWithText("Unlock").assertIsFocused()
        }
        onRoot().performKeyInput { pressKey(Key.A); pressKey(Key.Enter) }; waitForIdle()
        assertEquals(asked + 1, fx.platform.unlockAsked, "Enter pressed Unlock, and nothing else")
        assertEquals(2, sheets.stack.size)
        assertTrue(fx.store.lockEnabled)
        unlock(fx)
        onNodeWithTag("name").assertTextContains("")
        assertEquals(0, onAllNodesWithText("a").fetchSemanticsNodes().size, "nothing was typed into the form")
    }
}
