package local.vpnsync.ui.tv

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runDesktopComposeUiTest
import androidx.compose.ui.unit.dp
import kotlin.test.Test
import local.vpnsync.ui.ForRemote
import local.vpnsync.ui.RemoteScroll

/** A page with a remote: no row is passed over, at the start or where one went away. */
@OptIn(ExperimentalTestApi::class)
class RemoteScrollTest {
    private var rows by mutableStateOf(listOf("a", "b", "c", "d"))
    private var off by mutableStateOf<String?>(null)
    private fun ComposeUiTest.on(tag: String) { waitForIdle(); waitUntil("$tag has the focus, not ${onAllNodes(isFocused()).fetchSemanticsNodes().map { it.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.TestTag) to it.boundsInRoot.top }}", timeoutMillis = 3_000) { runCatching { onNodeWithTag(tag).assertIsFocused() }.isSuccess } }
    private fun ComposeUiTest.press(k: Key) { onRoot().performKeyInput { pressKey(k) }; waitForIdle() }
    private fun ComposeUiTest.show() = setContent { ForRemote { RemoteScroll(true) { for (x in rows) key(x) { Box(Modifier.fillMaxWidth().height(48.dp).testTag(x).clickable(enabled = off != x) {}) } } } }

    @Test fun theFirstRowFirst() = runDesktopComposeUiTest(600, 400) { show(); on("a"); press(Key.DirectionDown); on("b"); press(Key.DirectionUp); on("a") }

    @Test fun aRowThatWentIsntPassedOver() = runDesktopComposeUiTest(600, 400) {
        show(); on("a"); press(Key.DirectionDown); on("b")
        rows = listOf("a", "c", "d"); on("remote-place"); press(Key.DirectionDown); on("c")
        rows = listOf("a", "d"); on("remote-place"); press(Key.DirectionUp); on("a")
        // the first one of all
        rows = listOf("d"); on("remote-place"); press(Key.DirectionDown); on("d")
    }

    /** Switched off while it works: the one above and the one below are still next to it. */
    @Test fun aRowThatIsOffIsBetweenItsNeighbours() = runDesktopComposeUiTest(600, 400) {
        show(); on("a"); press(Key.DirectionDown); on("b"); off = "b"; on("remote-place"); press(Key.DirectionDown); on("c")
        off = null; press(Key.DirectionUp); on("b"); off = "b"; on("remote-place"); press(Key.DirectionUp); on("a")
    }
}
