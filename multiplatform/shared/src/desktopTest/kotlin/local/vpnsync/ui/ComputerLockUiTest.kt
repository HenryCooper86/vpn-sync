package local.vpnsync.ui

import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.runDesktopComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.platform.DesktopPlatform
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.store.ComputerPlatform
import local.vpnsync.store.FakeConnector
import local.vpnsync.store.Store
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.lockAfterMinutes
import local.vpnsync.store.lockNow
import local.vpnsync.store.setLock
import local.vpnsync.ui.settings.LockSection

/** The lock on a computer, as the window shows it: what Settings has on Windows and on Linux, and the lock saying why it didn't open. */
@OptIn(ExperimentalTestApi::class)
class ComputerLockUiTest {
    init { runBlocking { Strings.load() } }

    private fun store(p: ComputerPlatform): Store {
        p.base.prefs.setBool("lockEnabled", false)
        val c = FakeConnector().apply { answers["vpn-update status"] = local.vpnsync.store.ok("") }
        return Store(demo = false, platform = p, connector = c, io = Dispatchers.Unconfined, main = Dispatchers.Unconfined)
    }

    @Test fun windowsSettings() = runDesktopComposeUiTest(420, 900) {
        val p = ComputerPlatform(MemoryPlatform())
        val s = store(p)
        setContent { VPNSyncTheme(false) { SheetHost { LockSection(s) } } }
        waitForIdle()
        onNodeWithText("Lock VPN Sync").assertExists()
        onNodeWithText("Asks for Windows Hello", substring = true).assertExists()
        onNodeWithText("Lock after").assertDoesNotExist()
        onNode(isToggleable()).assertIsOff().performClick(); waitForIdle()
        assertTrue(s.lockEnabled, "turned on without a question")
        assertEquals(0, p.base.unlockAsked)
        onNodeWithText("Lock after").assertExists()
        onNodeWithText("5 minutes").performClick(); waitForIdle()
        assertEquals(5, s.lockAfterMinutes)
        p.base.unlockAnswer = false
        p.problem = "Windows Hello is busy. Try again in a moment."
        onNode(isToggleable()).performClick(); waitForIdle()
        assertTrue(s.lockEnabled, "a no leaves it on")
        onNodeWithText("Windows Hello is busy. Try again in a moment.").assertExists()
        s.end()
    }

    @Test fun windowsHelloNotSetUpCantBeTurnedOn() = runDesktopComposeUiTest(420, 900) {
        val p = ComputerPlatform(MemoryPlatform()).apply { unavailable = "Windows Hello isn't set up for this account." }
        val s = store(p)
        setContent { VPNSyncTheme(false) { SheetHost { LockSection(s) } } }
        waitForIdle()
        onNode(isToggleable()).assertIsNotEnabled()
        onNodeWithText("Windows Hello isn't set up for this account.").assertExists()
        s.end()
    }

    @Test fun linuxSaysWhyThereIsNone() = runDesktopComposeUiTest(420, 900) {
        val p = ComputerPlatform(MemoryPlatform(), os = "linux", canLock = false).apply { unavailable = DesktopPlatform.linuxLockText() }
        val s = store(p)
        setContent { VPNSyncTheme(false) { SheetHost { LockSection(s) } } }
        waitForIdle()
        onNodeWithText("Lock VPN Sync").assertExists()
        assertEquals(0, onAllNodes(isToggleable() and isEnabled()).fetchSemanticsNodes().size, "a switch that can be turned on")
        onNodeWithText("can't lock itself on Linux", substring = true).assertExists()
        s.setLock(true); s.lockNow()
        assertFalse(s.locked, "never locked where there's no way to unlock")
        s.end()
    }

    @Test fun lockedOnWindowsSaysWhyItDidntOpen() = runDesktopComposeUiTest(420, 860) {
        val p = ComputerPlatform(MemoryPlatform())
        val s = store(p)
        runBlocking { s.importExported(listOf(exported("Tokyo"))) }
        s.live.values.forEach { it.stop() }
        s.setLock(true)
        setContent { App(s, dark = false) }
        waitForIdle()
        onAllNodesWithText("Tokyo")[0].assertExists()
        s.lockNow(); waitForIdle()
        onNodeWithText("VPN Sync is locked").assertExists()
        assertEquals(0, onAllNodesWithText("Tokyo", substring = true).fetchSemanticsNodes().size, "the server's name")
        p.base.unlockAnswer = false
        p.problem = "Windows Hello isn't set up for this account."
        onNodeWithText("Unlock").performClick(); waitForIdle()
        assertTrue(s.locked)
        onNodeWithText("Windows Hello isn't set up for this account.").assertExists()
        p.base.unlockAnswer = true
        onNodeWithText("Unlock").performClick(); waitForIdle()
        assertFalse(s.locked)
        onAllNodesWithText("Tokyo")[0].assertExists()
        s.end()
    }
}
