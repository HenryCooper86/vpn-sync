package local.vpnsync.ui.settings

import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.runDesktopComposeUiTest
import androidx.compose.ui.unit.dp
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import local.vpnsync.Strings
import local.vpnsync.ui.VPNSyncTheme

/**
 * The lock, with the phone's unlock prompt up and without it. The prompt is the system's panel over the lower part of
 * the screen: on a OnePlus (363 x 792 dp) it starts 301 dp down, 38% of the height.
 */
@OptIn(ExperimentalTestApi::class)
class LockScreenTest {
    private val height = 792
    /** Where the highest unlock panel seen starts, with some room above it. */
    private val panelTop = (height * 0.38f - 24).dp

    private fun lock(fx: StoreFixture, test: ComposeUiTest.() -> Unit) {
        kotlinx.coroutines.runBlocking { Strings.load() }
        try {
            runDesktopComposeUiTest(363, height) {
                setContent { VPNSyncTheme(darkTheme = true) { LockScreen(fx.store) } }
                test()
            }
        } finally { fx.close() }
    }

    private fun ComposeUiTest.top(text: String) = onNodeWithText(text).getBoundsInRoot().top
    private fun ComposeUiTest.bottom(text: String) = onNodeWithText(text).getBoundsInRoot().bottom

    /** The button was under a handler that took every touch first: a cancelled prompt couldn't be asked for again. */
    @Test fun theUnlockButtonAsksAgain() {
        val fx = StoreFixture()
        fx.platform.unlockAnswer = false                // (cancelled each time)
        lock(fx) {
            onNodeWithText("Unlock").performClick(); waitForIdle()
            assertEquals(1, fx.platform.unlockAsked)
            onNodeWithText("Unlock").performClick(); waitForIdle()
            assertEquals(2, fx.platform.unlockAsked)
        }
    }

    /**
     * A finger isn't a click: between down and up a phone sends moves, even when the finger stays put. The lock took
     * every touch, moves too, and a tap whose move was taken is no tap, so on the phone Unlock did nothing.
     */
    @Test fun aFingerOnUnlockAsksAgain() {
        val fx = StoreFixture()
        fx.platform.unlockAnswer = false                // (cancelled each time)
        lock(fx) {
            for (n in 1..2) {
                onNodeWithText("Unlock").performTouchInput { down(center); moveBy(Offset(0f, 1f)); moveBy(Offset(1f, 0f)); up() }
                waitForIdle()
                assertEquals(n, fx.platform.unlockAsked, "press $n")
            }
        }
    }

    @Test fun withoutThePromptTheLockIsInTheMiddle() = lock(StoreFixture()) {
        val middle = (top("VPN Sync is locked") + bottom("VPN Sync is locked")) / 2
        assertTrue(middle > (height / 2 - 40).dp && middle < (height / 2 + 40).dp, "the title is at $middle of $height")
    }

    @Test fun whileThePromptIsUpTheLockIsAboveIt() {
        val fx = StoreFixture()
        val prompt = CompletableDeferred<Boolean>()
        fx.platform.unlockPrompt = prompt
        lock(fx) {
            onNodeWithText("Unlock").performClick(); waitForIdle()
            assertTrue(fx.store.unlocking)
            assertTrue(bottom("Unlock") < panelTop, "the button ends at ${bottom("Unlock")}, the panel starts at $panelTop")
            assertTrue(top("VPN Sync is locked") > 44.dp + 40.dp, "the lock's picture is below the status bar")
            // cancelled: back in the middle
            prompt.complete(false); waitForIdle()
            assertFalse(fx.store.unlocking)
            assertTrue(top("VPN Sync is locked") > panelTop, "the title is at ${top("VPN Sync is locked")}")
        }
    }

    /** Coming back to the app, the prompt is asked for before anything is drawn: the lock starts above it, it doesn't slide there. */
    @Test fun aPromptThatIsUpFirstHasTheLockAboveItFromTheStart() {
        val fx = StoreFixture()
        fx.platform.unlockPrompt = CompletableDeferred()
        fx.store.unlock()
        lock(fx) {
            mainClock.autoAdvance = false
            assertTrue(bottom("Unlock") < panelTop, "the button ends at ${bottom("Unlock")}, the panel starts at $panelTop")
        }
    }
}
