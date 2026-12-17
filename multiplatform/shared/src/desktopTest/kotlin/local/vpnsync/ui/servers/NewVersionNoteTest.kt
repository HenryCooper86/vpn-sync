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
import local.vpnsync.store.FakeDownloads
import local.vpnsync.store.FakeInstall
import local.vpnsync.store.TestRelease
import local.vpnsync.store.Updating
import kotlinx.coroutines.CompletableDeferred

/** The notice at the servers list, its Update button, the switch in Settings, and the lock over them. */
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

    /** A store where this copy can update itself (the installer and the downloads stood in for, a test key). */
    private fun updatable(install: FakeInstall = FakeInstall(), downloads: FakeDownloads = FakeDownloads()): Store {
        platform.update = install
        val s = store()
        val release = TestRelease()
        val base = "https://github.com/HenryCooper86/vpn-sync/releases/download/v1.12.0/"
        val apk = ByteArray(1000) { it.toByte() }
        val sums = TestRelease.sums(mapOf("VPN-Sync-1.12.0.apk" to apk))
        downloads.answers[base + "SHA256SUMS"] = 200 to sums
        downloads.answers[base + "SHA256SUMS.sig"] = 200 to release.sign(sums)
        downloads.answers[base + "VPN-Sync-1.12.0.apk"] = 200 to apk
        s.updateKeys = listOf(release.publicKey)
        s.downloads = downloads
        return s
    }

    @Test fun updateDownloadsWithProgressAndCancel() = runComposeUiTest {
        val downloads = FakeDownloads().apply { hold = CompletableDeferred() }
        val install = FakeInstall()
        val s = updatable(install, downloads)
        setContent { SheetHost { ServersList(s, null) {} } }
        onNodeWithText("Release Page").assertExists()
        onNodeWithText("Update").performClick()
        waitForIdle()
        onNodeWithText("Downloading VPN Sync 1.12.0…").assertExists()
        onNodeWithText("Release Page").assertDoesNotExist()
        onNodeWithText("Cancel").performClick()
        waitForIdle()
        assertEquals(null, s.updating)
        onNodeWithText("Update").assertExists()
        assertEquals(0, install.given.size)
        s.end()
    }

    @Test fun updateInstalls() = runComposeUiTest {
        val install = FakeInstall()
        val s = updatable(install)
        setContent { SheetHost { ServersList(s, null) {} } }
        onNodeWithText("Update").performClick()
        waitForIdle()
        onNodeWithText("Installing VPN Sync 1.12.0…").assertExists()
        assertEquals(1, install.given.size)
        s.end()
    }

    @Test fun whyItStoppedIsSaidAndUpdateCanBePressedAgain() = runComposeUiTest {
        val downloads = FakeDownloads()
        val s = updatable(downloads = downloads)
        downloads.answers.remove("https://github.com/HenryCooper86/vpn-sync/releases/download/v1.12.0/SHA256SUMS.sig")
        setContent { SheetHost { ServersList(s, null) {} } }
        onNodeWithText("Update").performClick()
        waitForIdle()
        onNodeWithText("The update to 1.12.0 isn't ready yet. Try again in a while.").assertExists()
        onNodeWithText("Update").assertExists()
        onNodeWithText("Release Page").assertExists()
        assertEquals(Updating.Stopped("1.12.0", "The update to 1.12.0 isn't ready yet. Try again in a while."), s.updating)
        s.end()
    }

    @Test fun whereItCantReplaceItselfItSaysSo() = runComposeUiTest {
        val linux = MemoryPlatform(os = "linux").apply { prefs.setBool("lockEnabled", false) }
        val s = Store(demo = false, platform = linux, connector = FakeConnector(), io = Dispatchers.Unconfined, main = Dispatchers.Unconfined,
            cloudTransport = releases, appVersion = { "1.11.1" }).also { s -> runBlocking { s.importExported(listOf(exported("Berlin"))); s.checkLatest() } }
        setContent { SheetHost { ServersList(s, null) {} } }
        onNodeWithText("This copy of VPN Sync can't replace itself. Download the new version from the release page.").assertExists()
        onNodeWithText("Release Page").assertExists()
        onNodeWithText("Update").assertDoesNotExist()
        s.end()
    }

    @Test fun noUpdateButtonWithoutAWay() = runComposeUiTest {
        val s = store()
        setContent { SheetHost { ServersList(s, null) {} } }
        onNodeWithText("Update").assertDoesNotExist()
        onNodeWithText("This copy of VPN Sync can't replace itself. Download the new version from the release page.").assertDoesNotExist()
        s.end()
    }

    @Test fun underTheLockThereIsNoUpdateButton() = runComposeUiTest {
        platform.prefs.setBool("lockEnabled", true)
        val s = updatable()
        s.locked = true
        setContent { App(s, dark = false) }
        onNodeWithText("Update").assertDoesNotExist()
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
