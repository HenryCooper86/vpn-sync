package local.vpnsync.ui

import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runDesktopComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings

/** Getting from the servers to a server and back, through App itself: a wide window and a phone. */
@OptIn(ExperimentalTestApi::class)
class AppNavigationTest {
    // (the demo's servers loop forever on the test scheduler, which the UI test would never see idle: stop them)
    private fun Demo.quiet() { kotlinx.coroutines.runBlocking { Strings.load() }; store.live.values.forEach { it.stop() }; advance(1_000) }

    @Test fun aWideWindowShowsTheChosenServerBesideTheList() = Demo().use { d ->
        d.quiet()
        runDesktopComposeUiTest(1100, 760) {
            setContent { App(d.store, dark = false) }
            onNodeWithText("Choose a server in the sidebar.").assertExists()
            onAllNodesWithText("Tokyo")[0].performClick(); waitForIdle()
            assertEquals("Tokyo", d.store.chosenServer)
            onNodeWithText("Choose a server in the sidebar.").assertDoesNotExist()
            assertTrue(onAllNodesWithText("Tokyo").fetchSemanticsNodes().size >= 2, "the card and the page's title")
            onNodeWithContentDescription("Back").assertDoesNotExist()
        }
    }

    /** Selecting devices on one server and choosing another: the other's list isn't selecting (it would remove there). */
    @Test fun aSelectionStaysWithItsServer() = Demo().use { d ->
        d.quiet()
        runDesktopComposeUiTest(1100, 760) {
            setContent { App(d.store, dark = false) }
            onAllNodesWithText("Tokyo")[0].performClick(); waitForIdle()
            onNodeWithText("Select").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("Cancel").assertExists()
            onAllNodesWithText("Frankfurt")[0].performClick(); waitForIdle()
            assertEquals("Frankfurt", d.store.chosenServer)
            onNodeWithText("Cancel").assertDoesNotExist()
            onNodeWithText("Select").assertExists()
        }
    }

    @Test fun aPhoneGoesToTheServerAndBack() = Demo().use { d ->
        d.quiet()
        runDesktopComposeUiTest(400, 860) {
            setContent { App(d.store, dark = false) }
            onNodeWithContentDescription("Back").assertDoesNotExist()
            onAllNodesWithText("Tokyo")[0].performClick(); waitForIdle()
            onNodeWithContentDescription("Back").performClick(); waitForIdle()
            onNodeWithContentDescription("Back").assertDoesNotExist()
            onNodeWithText("Frankfurt").assertExists()
        }
    }
}
