package local.vpnsync.tv

import java.io.File
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.store.FakeDownloads
import local.vpnsync.store.FakeInstall
import local.vpnsync.store.NewVersionTest
import local.vpnsync.store.StoreTest
import local.vpnsync.store.TestRelease
import local.vpnsync.store.Updating

/** The TV app's Update button; how a release is checked is UpdateTest's, since the work is the same. */
@OptIn(ExperimentalCoroutinesApi::class)
class TvUpdateTest : StoreTest() {
    private val release = TestRelease()
    private val apk = ByteArray(300_000) { (it % 251).toByte() }
    private val name = "VPN-Sync-1.21.0-android-tv.apk"
    private val base = "https://github.com/HenryCooper86/vpn-sync/releases/download/v1.21.0/"
    private val downloads = FakeDownloads()
    private val install = FakeInstall("android-tv")
    private val github = NewVersionTest.Releases("""{"tag_name":"v1.21.0"}""")
    private var time = 1_000_000_000_000L
    private val dir get() = File(platform.cacheDir, "update")

    private fun signed(files: Map<String, ByteArray>) {
        val sums = TestRelease.sums(files)
        downloads.answers[base + "SHA256SUMS"] = 200 to sums
        downloads.answers[base + "SHA256SUMS.sig"] = 200 to release.sign(sums)
    }
    init { signed(mapOf(name to apk, "VPN-Sync-1.21.0.apk" to ByteArray(9))); downloads.answers[base + name] = 200 to apk }

    private fun TestScope.updater(mine: String = "1.20.0", ownKeys: Boolean = false) =
        TvUpdate(platform.prefs, install, platform.cacheDir, mine, this, github, Dispatchers.Main) { time }.also { it.downloads = downloads; if (!ownKeys) it.keys = listOf(release.publicKey) }

    @Test fun asksOnceADayAndDownloadsNothingByItself() = storeTest {
        val u = updater(); assertNull(u.version)
        u.check(); advanceUntilIdle(); assertEquals("1.21.0", u.version); assertEquals(1, github.asked.size)
        u.check(); advanceUntilIdle(); assertEquals(1, github.asked.size)
        time += 25 * 3_600_000L; u.check(); advanceUntilIdle(); assertEquals(2, github.asked.size)
        assertTrue(downloads.asked.isEmpty())
        // (kept for the next start; and nothing once this is that version)
        assertEquals("1.21.0", updater().version); assertNull(updater("1.21.0").version); assertNull(updater("1.22.0").version)
        advanceUntilIdle()
    }

    @Test fun theTVsOwnFileGoesToTheInstaller() = storeTest {
        val u = updater(); u.check(); advanceUntilIdle(); u.press(); advanceUntilIdle()
        assertEquals(listOf(base + "SHA256SUMS", base + "SHA256SUMS.sig", base + name), downloads.asked)
        assertContentEquals(apk, install.given.single().bytes); assertEquals(name, install.given.single().name)
        assertIs<Updating.Installing>(u.updating); assertFalse(dir.exists())
        // (Android's question went away without an answer: Cancel, and once more)
        u.press(); advanceUntilIdle(); assertNull(u.updating); assertEquals(1, install.given.size)
        u.press(); advanceUntilIdle(); assertEquals(2, install.given.size)
    }

    @Test fun pressedAgainItStopsAndOnceMoreItStartsAnew() = storeTest {
        val u = updater(); u.check(); advanceUntilIdle()
        downloads.hold = CompletableDeferred(); u.press(); runCurrent()
        assertEquals(Updating.Downloading("1.21.0", 150_000, 300_000), u.updating)
        u.press(); assertNull(u.updating)
        // (at once, while the stopped one is still going)
        downloads.hold = null; u.press(); advanceUntilIdle()
        assertEquals(1, install.given.size); assertContentEquals(apk, install.given.single().bytes); assertFalse(dir.exists())
    }

    @Test fun whatIsntSignedByUsIsRefusedAndSaid() = storeTest {
        val u = updater(ownKeys = true); u.check(); advanceUntilIdle(); u.press(); advanceUntilIdle()
        assertEquals("This update isn't signed by VPN Sync, so it wasn't installed.", u.note("1.21.0")); assertEquals(2, downloads.asked.size)
        // a release without the TV's file
        u.keys = listOf(release.publicKey); signed(mapOf("VPN-Sync-1.21.0.apk" to ByteArray(9))); u.press(); advanceUntilIdle()
        assertEquals("The update couldn't be installed. VPN Sync is as it was.", u.note("1.21.0"))
        // another file than the signed one
        signed(mapOf(name to ByteArray(5))); u.press(); advanceUntilIdle()
        assertEquals("The download isn't the signed release, so it wasn't installed.", u.note("1.21.0")); assertTrue(install.given.isEmpty()); assertFalse(dir.exists())
    }

    @Test fun androidIsAskedFirstAndANoIsNoFailure() = storeTest {
        val u = updater(); u.check(); advanceUntilIdle()
        install.readyAnswer = "Allow it"; u.press(); advanceUntilIdle(); assertEquals("Allow it", u.note("1.21.0")); assertTrue(downloads.asked.isEmpty())
        install.readyAnswer = null; install.result = { false }; u.press(); advanceUntilIdle(); assertNull(u.updating); assertNull(u.note("1.21.0"))
    }

    @Test fun whatAnEndedAppLeftIsDeleted() = storeTest { dir.mkdirs(); File(dir, name).writeText("half"); updater(); advanceUntilIdle(); assertFalse(dir.exists()) }
}
