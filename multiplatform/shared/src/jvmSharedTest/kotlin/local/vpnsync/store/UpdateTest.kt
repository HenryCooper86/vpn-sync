package local.vpnsync.store

import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.cloud.Downloads
import local.vpnsync.cloud.TooLarge
import local.vpnsync.model.SignedRelease
import local.vpnsync.platform.SelfUpdate
import local.vpnsync.platform.UpdateFailed
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer

/** A made-up release, signed with a key made for the test: the app's own keys are never used for it, nor changed. */
class TestRelease {
    private val key = Ed25519PrivateKeyParameters(SecureRandom())
    val publicKey: String = Base64.getEncoder().encodeToString(key.generatePublicKey().encoded)

    /** SHA256SUMS.sig for [sums], as packaging/release-signing.swift writes it. */
    fun sign(sums: ByteArray): ByteArray {
        val s = Ed25519Signer()
        s.init(true, key)
        val m = SignedRelease.prefix.toByteArray() + sums
        s.update(m, 0, m.size)
        return (Base64.getEncoder().encodeToString(s.generateSignature()) + "\n").toByteArray()
    }

    companion object {
        /** SHA256SUMS for these files, as sha256sum writes it. */
        fun sums(files: Map<String, ByteArray>): ByteArray =
            files.entries.joinToString("") { (name, bytes) -> "${hex(bytes)}  $name\n" }.toByteArray()

        fun hex(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    }
}

/** Answers from a list of addresses (404 for the rest); can stop halfway through a file until the test lets it go on. */
class FakeDownloads : Downloads {
    val answers = mutableMapOf<String, Pair<Int, ByteArray>>()
    val asked = mutableListOf<String>()
    /** These fail as a network does. */
    val failing = mutableSetOf<String>()
    /** Set, the app's file (not the list or its signature) waits halfway until it's completed. */
    var hold: CompletableDeferred<Unit>? = null

    override suspend fun get(url: String, out: OutputStream, max: Long, progress: (Long, Long?) -> Unit): Int {
        asked += url
        if (url in failing) throw IOException("no network")
        val (status, body) = answers[url] ?: (404 to ByteArray(0))
        if (status != 200) return status
        if (body.size > max) throw TooLarge()
        val half = body.size / 2
        out.write(body, 0, half)
        progress(half.toLong(), body.size.toLong())
        if ("SHA256SUMS" !in url) hold?.await()
        out.write(body, half, body.size - half)
        progress(body.size.toLong(), body.size.toLong())
        return 200
    }
}

/** Stands in for the platform's installer: records what it was given. */
class FakeInstall(private val os: String = "android") : SelfUpdate {
    var readyAnswer: String? = null
    var result: () -> Boolean = { true }
    class Given(val bytes: ByteArray, val name: String, val version: String, val sha256: String)
    val given = mutableListOf<Given>()
    override fun fileName(version: String) = SignedRelease.fileFor(version, os, "x64", "deb")
    override suspend fun ready() = readyAnswer
    override suspend fun install(file: File, version: String, sha256: String): Boolean {
        given += Given(file.readBytes(), file.name, version, sha256)
        return result()
    }
}

/** The Update button's work in the store, with the downloads and the installer stood in for. */
@OptIn(ExperimentalCoroutinesApi::class)
class UpdateTest : StoreTest() {
    private val release = TestRelease()
    private val apk = ByteArray(300_000) { (it % 251).toByte() }
    private val base = "https://github.com/HenryCooper86/vpn-sync/releases/download/v1.15.0/"
    private val downloads = FakeDownloads()
    private val install = FakeInstall()
    private val sums = TestRelease.sums(mapOf("VPN-Sync-1.15.0.zip" to ByteArray(5), "VPN-Sync-1.15.0.apk" to apk, "VPN-Sync-1.15.0-windows-x64.msi" to ByteArray(10)))
    private val dir get() = File(platform.cacheDir, "update")

    init {
        downloads.answers[base + "SHA256SUMS"] = 200 to sums
        downloads.answers[base + "SHA256SUMS.sig"] = 200 to release.sign(sums)
        downloads.answers[base + "VPN-Sync-1.15.0.apk"] = 200 to apk
        platform.update = install
    }

    /** A store of version 1.13.0 that has been told 1.15.0 is out, taking the test's key. */
    private suspend fun TestScope.newStore(demo: Boolean = false, ownKeys: Boolean = false): Store {
        val s = Store(demo = demo, platform = platform, connector = connector, clock = { start.plusMillis(testScheduler.currentTime) },
            io = kotlinx.coroutines.Dispatchers.Main, main = kotlinx.coroutines.Dispatchers.Main,
            cloudTransport = NewVersionTest.Releases("""{"tag_name":"v1.15.0"}"""), appVersion = { "1.13.0" })
        made += s
        s.checkLatest()
        if (!ownKeys) s.updateKeys = listOf(release.publicKey)
        s.downloads = downloads
        return s
    }

    private fun stopped(s: Store) = (s.updating as? Updating.Stopped)?.message

    @Test fun theSignedFileGoesToTheInstallerAndWhatWasDownloadedIsDeleted() = storeTest {
        val s = newStore()
        assertEquals("1.15.0", s.newVersion)
        assertTrue(downloads.asked.isEmpty(), "nothing before the button is pressed")
        s.startUpdate()
        advanceUntilIdle()
        assertEquals(listOf(base + "SHA256SUMS", base + "SHA256SUMS.sig", base + "VPN-Sync-1.15.0.apk"), downloads.asked)
        val g = install.given.single()
        assertContentEquals(apk, g.bytes)
        assertEquals("VPN-Sync-1.15.0.apk", g.name)
        assertEquals("1.15.0", g.version)
        assertEquals(TestRelease.hex(apk), g.sha256)
        assertEquals(Updating.Installing("1.15.0"), s.updating, "the app is being replaced")
        assertFalse(dir.exists())
    }

    @Test fun progressAndCancel() = storeTest {
        val s = newStore()
        downloads.hold = CompletableDeferred()
        s.startUpdate()
        runCurrent()
        assertEquals(Updating.Downloading("1.15.0", 150_000, 300_000), s.updating)
        assertTrue(File(dir, "VPN-Sync-1.15.0.apk").exists(), "the half downloaded")
        s.cancelUpdate()
        runCurrent()
        assertNull(s.updating)
        assertFalse(dir.exists(), "deleted on Cancel")
        downloads.hold?.complete(Unit)
        advanceUntilIdle()
        assertTrue(install.given.isEmpty())
        assertNull(s.updating)
    }

    @Test fun notSignedYet() = storeTest {
        val s = newStore()
        downloads.answers.remove(base + "SHA256SUMS.sig")
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The update to 1.15.0 isn't ready yet. Try again in a while.", stopped(s))
        assertEquals(listOf(base + "SHA256SUMS", base + "SHA256SUMS.sig"), downloads.asked)
        assertTrue(install.given.isEmpty())
        // no list yet either
        downloads.answers.remove(base + "SHA256SUMS")
        downloads.asked.clear()
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The update to 1.15.0 isn't ready yet. Try again in a while.", stopped(s))
        assertEquals(listOf(base + "SHA256SUMS"), downloads.asked)
    }

    @Test fun signedByAnotherKey() = storeTest {
        val s = newStore()
        downloads.answers[base + "SHA256SUMS.sig"] = 200 to TestRelease().sign(sums)
        s.startUpdate(); advanceUntilIdle()
        assertEquals("This update isn't signed by VPN Sync, so it wasn't installed.", stopped(s))
        assertEquals(2, downloads.asked.size, "the file itself isn't downloaded")
        assertTrue(install.given.isEmpty())
    }

    @Test fun theTestKeyIsNotTheAppsKey() = storeTest {
        val s = newStore(ownKeys = true)
        s.startUpdate(); advanceUntilIdle()
        assertEquals("This update isn't signed by VPN Sync, so it wasn't installed.", stopped(s))
        assertTrue(install.given.isEmpty())
    }

    @Test fun aChangedListIsNotSigned() = storeTest {
        val s = newStore()
        downloads.answers[base + "SHA256SUMS"] = 200 to TestRelease.sums(mapOf("VPN-Sync-1.15.0.apk" to ByteArray(3)))
        s.startUpdate(); advanceUntilIdle()
        assertEquals("This update isn't signed by VPN Sync, so it wasn't installed.", stopped(s))
        assertTrue(install.given.isEmpty())
    }

    @Test fun aFileThatIsntTheSignedOneIsDeleted() = storeTest {
        val s = newStore()
        downloads.answers[base + "VPN-Sync-1.15.0.apk"] = 200 to apk.copyOf().also { it[1000] = 9 }
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The download isn't the signed release, so it wasn't installed.", stopped(s))
        assertTrue(install.given.isEmpty())
        assertFalse(dir.exists())
    }

    @Test fun noLineForThisAppsFile() = storeTest {
        val s = newStore()
        val other = TestRelease.sums(mapOf("VPN-Sync-1.15.0.zip" to ByteArray(5)))
        downloads.answers[base + "SHA256SUMS"] = 200 to other
        downloads.answers[base + "SHA256SUMS.sig"] = 200 to release.sign(other)
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The update couldn't be installed. VPN Sync is as it was.", stopped(s))
        assertEquals(2, downloads.asked.size)
    }

    @Test fun theNetworkFails() = storeTest {
        val s = newStore()
        downloads.failing += base + "VPN-Sync-1.15.0.apk"
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The download failed. Check the connection and try again.", stopped(s))
        assertFalse(dir.exists())
        downloads.failing.clear(); downloads.failing += base + "SHA256SUMS"
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The download failed. Check the connection and try again.", stopped(s))
        // a server error
        downloads.failing.clear()
        downloads.answers[base + "VPN-Sync-1.15.0.apk"] = 500 to ByteArray(0)
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The download failed. Check the connection and try again.", stopped(s))
        assertTrue(install.given.isEmpty())
        // and pressed again once it works, it goes on
        downloads.answers[base + "VPN-Sync-1.15.0.apk"] = 200 to apk
        s.startUpdate(); advanceUntilIdle()
        assertEquals(1, install.given.size)
    }

    @Test fun tooLarge() = storeTest {
        val s = newStore()
        downloads.answers[base + "SHA256SUMS.sig"] = 200 to ByteArray(SignedRelease.maxSig + 1) { 'A'.code.toByte() }
        s.startUpdate(); advanceUntilIdle()
        assertEquals("This update isn't signed by VPN Sync, so it wasn't installed.", stopped(s))
    }

    @Test fun theInstallerFailsOrIsToldNo() = storeTest {
        val s = newStore()
        install.result = { throw UpdateFailed("The download isn't the signed release, so it wasn't installed.") }
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The download isn't the signed release, so it wasn't installed.", stopped(s))
        assertFalse(dir.exists())
        install.result = { throw IllegalStateException("something else") }
        s.startUpdate(); advanceUntilIdle()
        assertEquals("The update couldn't be installed. VPN Sync is as it was.", stopped(s))
        install.result = { false }
        s.startUpdate(); advanceUntilIdle()
        assertNull(s.updating, "said no to the system's question: as before")
        assertFalse(dir.exists())
    }

    @Test fun thePlatformAsksFirst() = storeTest {
        val s = newStore()
        install.readyAnswer = "Allow VPN Sync to install apps, then press Update again."
        s.startUpdate(); advanceUntilIdle()
        assertEquals("Allow VPN Sync to install apps, then press Update again.", stopped(s))
        assertTrue(downloads.asked.isEmpty())
    }

    @Test fun oncePressedASecondPressDoesNothing() = storeTest {
        val s = newStore()
        downloads.hold = CompletableDeferred()
        s.startUpdate(); runCurrent()
        s.startUpdate(); runCurrent()
        downloads.hold?.complete(Unit)
        advanceUntilIdle()
        assertEquals(3, downloads.asked.size)
        assertEquals(1, install.given.size)
    }

    @Test fun theSampleNeverDownloads() = storeTest {
        val s = newStore(demo = true)
        assertNull(s.updateWay)
        s.startUpdate(); advanceUntilIdle()
        assertTrue(downloads.asked.isEmpty())
        assertNull(s.updating)
    }

    @Test fun lockedNothingStarts() = storeTest {
        val s = newStore()
        s.locked = true
        s.startUpdate(); advanceUntilIdle()
        assertTrue(downloads.asked.isEmpty())
        assertNull(s.updating)
    }

    @Test fun noWayNoUpdate() = storeTest {
        platform.update = null
        val s = newStore()
        s.startUpdate(); advanceUntilIdle()
        assertTrue(downloads.asked.isEmpty())
    }

    @Test fun whatAKilledAppLeftIsDeletedAtStart() = storeTest {
        dir.mkdirs()
        File(dir, "VPN-Sync-1.15.0.apk").writeText("half")
        newStore()
        assertFalse(dir.exists())
    }

    @Test fun aFailureTheWindowsHelperLeftIsSaid() = storeTest {
        platform.prefs.setString("newestVersionSeen", "1.15.0")
        File(platform.cacheDir, FAILED_FILE).writeText("1.15.0\r\n")
        val s = newStore()
        assertEquals("The update couldn't be installed. VPN Sync is as it was.", stopped(s))
        assertFalse(File(platform.cacheDir, FAILED_FILE).exists())
    }
}
