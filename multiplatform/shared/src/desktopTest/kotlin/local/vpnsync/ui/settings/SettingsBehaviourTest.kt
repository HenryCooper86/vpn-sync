package local.vpnsync.ui.settings

import androidx.compose.runtime.remember
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets

@OptIn(ExperimentalTestApi::class)
class SettingsBehaviourTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    @AfterTest fun reset() { Strings.language = Strings.Language.System }

    /** The host key is only asked for in step one; nothing is logged in to or saved until the user taps Accept. */
    @Test fun addByHandNeverAcceptsWithoutTheTap() = runComposeUiTest {
        val fx = StoreFixture()
        val m = AddServerModel(fx.store).apply { name = "Berlin"; host = "203.0.113.9"; key = fx.key }
        m.lookUp()
        assertNotNull(m.found, m.error ?: "no host key")
        assertEquals(1, fx.connector.hostKeysAsked.size)
        assertTrue(fx.connector.dials.isEmpty(), "logged in before Accept")
        assertTrue(fx.store.servers.isEmpty())
        setContent { SheetHost { AddServerContent(m, onDone = {}) } }
        onNodeWithText(m.found!!.fingerprint).assertExists()
        // Back drops the host key: not trusted
        waitForIdle()
        assertTrue(fx.connector.dials.isEmpty() && fx.store.servers.isEmpty(), "rendering must not accept")
        onNodeWithText("Accept and Add Server").performClick()
        waitForIdle()
        assertTrue(fx.connector.dials.isNotEmpty() && fx.connector.dials.all { it.hostKey == fx.connector.shownHostKey })
        assertEquals(listOf("Berlin"), fx.store.servers.map { it.name })
        assertEquals(fx.connector.shownHostKey, fx.store.servers[0].hostKey)
        fx.close()
    }

    /** Set-up fails on a server just added: Change Details… frees its name, with the form as it was filled in. */
    @Test fun aFailedSetUpGoesBackToTheFormAndFreesTheName() = runComposeUiTest {
        val fx = StoreFixture()
        // (no tools there, and nothing that looks at the server works)
        fx.connector.answers["vpn-update status"] = ok("", 127, "bash: /usr/local/sbin/vpn-update: No such file or directory\n")
        fx.connector.answers["bash -s"] = ok("", 1, "no\n")
        val sheets = Sheets()
        openAddServer(sheets, fx.store)
        setContent { SheetHost(sheets) {} }
        onNodeWithTag("name").performTextInput("Berlin")
        onNodeWithTag("host").performTextInput("203.0.113.9")
        onNodeWithTag("key").performTextInput(fx.key)
        repeat(2) {
            onNodeWithText("Next").performScrollTo().performClick()
            waitForIdle()
            onNodeWithText("Accept and Add Server").performScrollTo().performClick()
            waitForIdle()
            assertEquals(listOf("Berlin"), fx.store.servers.map { it.name })
            onNodeWithText("Setup didn't finish.").assertExists()
            onNodeWithText("Change Details…").performScrollTo().performClick()
            waitForIdle()
            assertTrue(fx.store.servers.isEmpty(), "the name is still taken")
            onNodeWithText("Berlin").assertExists()
            onNodeWithText("203.0.113.9").assertExists()
        }
        fx.close()
    }

    @Test fun backFromTheFingerprintTrustsNothing() {
        val fx = StoreFixture()
        val m = AddServerModel(fx.store).apply { name = "Berlin"; host = "203.0.113.9"; key = fx.key }
        m.lookUp()
        assertNotNull(m.found)
        m.back()
        assertNull(m.found)
        assertTrue(fx.connector.dials.isEmpty() && fx.store.servers.isEmpty())
        fx.close()
    }

    @Test fun aBadPortIsSaidInline() {
        val fx = StoreFixture()
        val m = AddServerModel(fx.store).apply { name = "Berlin"; host = "203.0.113.9"; key = fx.key; port = "70000" }
        m.lookUp()
        assertNull(m.found)
        assertEquals("The SSH port is a number from 1 to 65535.", m.error)
        assertTrue(fx.connector.hostKeysAsked.isEmpty())
        fx.close()
    }

    @Test fun removeAsksFirst() = runComposeUiTest {
        val fx = StoreFixture()
        runBlocking { fx.store.importExported(listOf(exported("Berlin"))) }
        setContent { SheetHost(remember { Sheets().also { openSettings(it, fx.store) } }) {} }
        onNodeWithContentDescription("Remove").performClick()
        waitForIdle()
        assertEquals(listOf("Berlin"), fx.store.servers.map { it.name }, "removed without asking")
        onNodeWithText("Remove Berlin?").assertExists()
        onNodeWithText("Remove from This Device").performClick()
        waitForIdle()
        assertTrue(fx.store.servers.isEmpty())
        fx.close()
    }

    @Test fun languageSwitchRedrawsThePage() = runComposeUiTest {
        val fx = StoreFixture()
        setContent { SheetHost { SettingsContent(fx.store) } }
        onNodeWithText("Servers").assertExists()
        onNodeWithText("中文").performClick()
        waitForIdle()
        assertEquals(Strings.Language.Chinese, fx.store.language)
        onNodeWithText("服务器").assertExists()
        onNodeWithText("English").performClick()
        waitForIdle()
        onNodeWithText("Servers").assertExists()
        fx.close()
    }
}
