package local.vpnsync.ui.servers

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runDesktopComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.model.Protection
import local.vpnsync.ui.App
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.snapshot

/** Am I Protected?: from the servers list, a leak and its Fix, Check Again, and pictures of it. */
@OptIn(ExperimentalTestApi::class)
class ProtectionSheetTest {
    private val leak = demoSeen.copy(resolvers = listOf(Protection.Resolver("192.168.1.1", Protection.Resolver.Side.outside)))
    private val six = demoSeen.copy(v6 = "2001:db8:85a3:8d3:1319:8a2e:370:7348", v6Outside = true)
    private val open = Protection.Seen("203.0.113.77", way = Protection.Way.open, resolvers = leak.resolvers)

    /** The demo's moving lines stopped, or the screen is never idle. */
    private fun Demo.quiet() { runBlocking { Strings.load() }; store.live.values.forEach { it.stop() }; advance(1_000) }

    private fun english(block: () -> Unit) {
        val was = Strings.language
        Strings.language = Strings.Language.English
        try { block() } finally { Strings.language = was }
    }

    @Test fun fromTheListTheSampleIsProtected() = Demo().use { d ->
        d.quiet()
        english {
            runDesktopComposeUiTest(400, 860) {
                setContent { App(d.store, dark = false) }
                onNodeWithText("Am I Protected?").performClick(); waitForIdle()
                waitUntil(timeoutMillis = 5_000) { onAllNodes(androidx.compose.ui.test.hasText("You're protected")).fetchSemanticsNodes().isNotEmpty() }
                onNodeWithText("Everything from this computer goes through Tokyo.", substring = true).assertExists()
                onNodeWithText("Fix").assertDoesNotExist()
                onNodeWithText("Done").performClick(); waitForIdle()
                onNodeWithText("Frankfurt").assertExists()
            }
        }
    }

    @Test fun aLeakItsFixAndCheckAgain() = Demo().use { d ->
        d.quiet()
        english {
            val sheets = Sheets()
            var looks = 0
            val model = ProtectionModel(sheets, d.store, android = false) { if (looks++ == 0) leak else demoSeen }
            runDesktopComposeUiTest(1100, 800) {
                setContent {
                    VPNSyncTheme(false) { SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                        val s = LocalSheets.current
                        LaunchedEffect(Unit) { openProtection(s, d.store, model) }
                    } } }
                }
                waitForIdle()
                onNodeWithText("Almost: site names are leaking", substring = true).assertExists()
                onNodeWithText("Site names go straight from this computer to 192.168.1.1").assertExists()
                onNodeWithTag("protection-steps").assertDoesNotExist()
                onNodeWithText("Fix").performScrollTo().performClick(); waitForIdle()
                onNodeWithText("Turn the VPN off and on again, then check again. Most times that does it.").assertExists()
                onNodeWithText("Copy 9.9.9.9").performScrollTo().performClick(); waitForIdle()
                assertEquals(listOf("9.9.9.9"), d.platform.copied)
                onNodeWithText("Fix").performScrollTo().performClick(); waitForIdle()
                onNodeWithTag("protection-steps").assertDoesNotExist()
                onNodeWithTag("protection-again").performClick(); waitForIdle()
                assertEquals(2, looks)
                onNodeWithText("You're protected", substring = true).assertExists()
                onNodeWithText("Fix").assertDoesNotExist()
            }
        }
    }

    @Test fun pictures() = Demo().use { d ->
        d.quiet()
        fun shot(
            name: String, seen: Protection.Seen? = demoSeen, width: Int = 400, height: Int = 860, dark: Boolean = false,
            chinese: Boolean = false, android: Boolean = true, fixing: Protection.Key? = null,
        ) {
            val sheets = Sheets()
            val model = ProtectionModel(sheets, d.store, android) { seen ?: kotlinx.coroutines.awaitCancellation() }
            if (seen != null) runBlocking { model.check() }
            model.fixing = fixing
            assertTrue(snapshot("protection-$name", width, height, dark, chinese) {
                SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                    val s = LocalSheets.current
                    LaunchedEffect(Unit) { openProtection(s, d.store, model) }
                } }
            }.length() > 3000, name)
        }
        shot("phone")
        shot("phone-dark", dark = true)
        shot("phone-zh", dark = true, chinese = true)
        shot("phone-checking", seen = null, dark = true)
        shot("phone-leak", leak, dark = true)
        shot("phone-fix", leak, height = 1100, dark = true, fixing = Protection.Key.names)
        shot("phone-open", open, dark = true)
        shot("phone-small-zh", leak, width = 340, height = 640, chinese = true)
        shot("wide", width = 1100, height = 800, android = false)
        shot("wide-dark", width = 1100, height = 800, android = false, dark = true)
        shot("wide-leak", leak, width = 1100, height = 800, android = false, dark = true)
        shot("wide-fix", six, width = 1100, height = 800, android = false, dark = true, fixing = Protection.Key.around)
        shot("wide-zh", leak, width = 1100, height = 800, android = false, chinese = true, fixing = Protection.Key.names)
        shot("wide-open", open, width = 1100, height = 800, android = false)
    }
}
