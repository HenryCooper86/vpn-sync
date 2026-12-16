package local.vpnsync.ui.servers

import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.cloud.CloudRequest
import local.vpnsync.cloud.CloudResponse
import local.vpnsync.cloud.CloudTransport
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.store.Store
import local.vpnsync.store.checkLatest
import local.vpnsync.store.exported
import local.vpnsync.store.FakeConnector
import local.vpnsync.store.importExported
import local.vpnsync.ui.App
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.settings.openSettings

/** The notice at the servers list, the switch in Settings, and the lock over both. */
@OptIn(ExperimentalTestApi::class)
class NewVersionNoteTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    @AfterTest fun reset() { Strings.language = Strings.Language.System }

    private val platform = MemoryPlatform().apply { prefs.setBool("lockEnabled", false) }
    private val releases = object : CloudTransport {
        override suspend fun send(request: CloudRequest) = CloudResponse(200, """{"tag_name":"v1.12.0"}""".toByteArray())
    }

    /** A real (not sample) store with a server, that has been told 1.12.0 is out. */
    private fun store(): Store = Store(
        demo = false, platform = platform, connector = FakeConnector(), io = Dispatchers.Unconfined, main = Dispatchers.Unconfined,
        cloudTransport = releases, appVersion = { "1.11.1" },
    ).also { s -> runBlocking { s.importExported(listOf(exported("Berlin"))); s.checkLatest() } }

    @Test fun theNoticeShowsAndTheButtonOpensItsPage() = runComposeUiTest {
        val s = store()
        setContent { SheetHost { ServersList(s, null) {} } }
        onNodeWithText("VPN Sync 1.12.0 is out (this is 1.11.1).").assertExists()
        onNodeWithText("Release Page").performClick()
        assertEquals(listOf("https://github.com/HenryCooper86/vpn-sync/releases/tag/v1.12.0"), platform.opened)
        s.end()
    }

    @Test fun hidingItHidesThatVersion() = runComposeUiTest {
        val s = store()
        setContent { SheetHost { ServersList(s, null) {} } }
        onNodeWithContentDescription("Hide").performClick()
        waitForIdle()
        onNodeWithText("VPN Sync 1.12.0 is out (this is 1.11.1).").assertDoesNotExist()
        s.end()
    }

    @Test fun theSwitchInSettingsTakesTheNoticeAway() = runComposeUiTest {
        val s = store()
        val sheets = Sheets()
        setContent { SheetHost(sheets) { ServersList(s, null) {} } }
        onNodeWithText("VPN Sync 1.12.0 is out (this is 1.11.1).").assertExists()
        openSettings(sheets, s)
        waitForIdle()
        onNodeWithText("Check for new versions").assertExists()
        onAllNodes(isToggleable()).onLast().performScrollTo().performClick()          // (the last switch: after the app lock's)
        waitForIdle()
        assertEquals(false, s.checkNewVersions)
        sheets.closeAll()
        waitForIdle()
        onNodeWithText("VPN Sync 1.12.0 is out (this is 1.11.1).").assertDoesNotExist()
        s.end()
    }

    @Test fun nothingInTheSample() = runComposeUiTest {
        val s = Store(demo = true, platform = platform, io = Dispatchers.Unconfined, main = Dispatchers.Unconfined, cloudTransport = releases, appVersion = { "1.11.1" })
        runBlocking { s.checkLatest() }
        setContent { SheetHost { ServersList(s, null) {} } }
        onNodeWithText("Release Page").assertDoesNotExist()
        s.end()
    }

    /** Locked, the app's screens are covered and not in the semantics tree: the notice isn't readable there either. */
    @Test fun underTheLockItIsNeitherSeenNorReadable() = runComposeUiTest {
        platform.prefs.setBool("lockEnabled", true)
        val s = store()
        s.locked = true
        setContent { App(s, dark = false) }
        onNodeWithText("VPN Sync 1.12.0 is out (this is 1.11.1).").assertDoesNotExist()
        onNodeWithText("Release Page").assertDoesNotExist()
        s.end()
    }
}
