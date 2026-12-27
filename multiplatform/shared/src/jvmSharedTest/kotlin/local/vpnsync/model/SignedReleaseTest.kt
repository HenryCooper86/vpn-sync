package local.vpnsync.model

import java.io.File
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.cloud.HttpsDownloads

/**
 * The update's signature and its list (docs/updates.md), on tests/updates/: the same files the Mac app and
 * packaging/release-signing.swift are checked with. The test key is passed in; it is never one the app trusts.
 */
class SignedReleaseTest {
    private fun updates(name: String) = File(repoRoot, "tests/updates/$name")
    private val sums = updates("SHA256SUMS").readBytes()
    private val sig = updates("SHA256SUMS.sig").readBytes()
    private val testKey = updates("test-public.txt").readText().trim()
    private val keys = listOf(testKey)

    @Test fun theGoodSignatureIsTakenWithTheTestKey() {
        assertTrue(SignedRelease.verify(sums, sig, keys))
        // (and with the newline the signing tool ends it with, or without)
        assertTrue(SignedRelease.verify(sums, sig.decodeToString().trim().toByteArray(), keys))
    }

    @Test fun theTestKeyIsNotTrusted() {
        assertFalse(testKey in SignedRelease.trustedKeys)
        assertFalse(SignedRelease.verify(sums, sig), "not by the app's own key")
    }

    @Test fun theAppsKeysAreTheListInPackaging() {
        val listed = File(repoRoot, "packaging/update-keys.txt").readLines().map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("#") }
        assertEquals(listed, SignedRelease.trustedKeys)
        for (k in SignedRelease.trustedKeys) assertEquals(32, Base64.getDecoder().decode(k).size)
    }

    @Test fun oneChangedByteIsRefused() {
        for (i in listOf(0, 70, sums.size - 1)) {
            val changed = sums.copyOf().also { it[i] = (it[i].toInt() xor 1).toByte() }
            assertFalse(SignedRelease.verify(changed, sig, keys), "byte $i")
        }
        val sigChanged = Base64.getDecoder().decode(sig.decodeToString().trim()).also { it[10] = (it[10].toInt() xor 1).toByte() }
        assertFalse(SignedRelease.verify(sums, Base64.getEncoder().encode(sigChanged), keys))
        // nor a line more or less
        assertFalse(SignedRelease.verify(sums + "00".repeat(32).toByteArray() + "  x\n".toByteArray(), sig, keys))
        assertFalse(SignedRelease.verify(sums.copyOf(sums.size - 1), sig, keys))
    }

    @Test fun anotherKeyIsRefused() {
        val other = Base64.getEncoder().encodeToString(ByteArray(32) { 7 })
        assertFalse(SignedRelease.verify(sums, sig, listOf(other)))
        assertFalse(SignedRelease.verify(sums, sig, emptyList()))
        // keys that aren't keys are passed over, a good one after them still counts
        assertTrue(SignedRelease.verify(sums, sig, listOf("not base64!", "AAAA", testKey)))
    }

    @Test fun aSignatureWithoutTheReleaseLineIsRefused() {
        val noPrefix = updates("SHA256SUMS.no-prefix.sig").readBytes()
        assertFalse(SignedRelease.verify(sums, noPrefix, keys))
        // (it is a real signature by that key: over the file alone)
        val raw = Base64.getDecoder().decode(noPrefix.decodeToString().trim())
        val v = org.bouncycastle.crypto.signers.Ed25519Signer()
        v.init(false, org.bouncycastle.crypto.params.Ed25519PublicKeyParameters(Base64.getDecoder().decode(testKey), 0))
        v.update(sums, 0, sums.size)
        assertTrue(v.verifySignature(raw))
    }

    @Test fun signaturesThatArentOneAreRefused() {
        val good = sig.decodeToString().trim()
        val bad = listOf(
            "", "\n", "garbage", "$good$good", good.dropLast(4), " $good", "$good\n\n", good.replace('A', '*'),
            Base64.getEncoder().encodeToString(ByteArray(63)), Base64.getEncoder().encodeToString(ByteArray(65)),
            "A".repeat(2000),
        )
        for (b in bad) assertFalse(SignedRelease.verify(sums, b.toByteArray(), keys), "took: ${b.take(40)}")
        assertFalse(SignedRelease.verify(sums, ByteArray(SignedRelease.maxSig + 1) { 'A'.code.toByte() }, keys), "over 1 KB")
        assertFalse(SignedRelease.verify(sums, byteArrayOf(0xff.toByte(), 0xfe.toByte()), keys), "not text")
        assertFalse(SignedRelease.verify(ByteArray(SignedRelease.maxSums + 1), sig, keys), "a list over 64 KB")
    }

    @Test fun theLineForTheFile() {
        assertEquals("fe7f1034d4a63dde9192739732fb553a720788f422c5723ec7ca1c683280837e", SignedRelease.sha256Of(sums, "VPN-Sync-1.15.0.apk"))
        assertEquals("03d46f2b62f47b7b03971079e623f4fa8e30cb0205e96b63ca03522c48a728c2", SignedRelease.sha256Of(sums, "VPN-Sync-1.15.0-linux-x64.deb"))
        assertNull(SignedRelease.sha256Of(sums, "VPN-Sync-1.15.0-linux-arm64.deb"), "missing")
        assertNull(SignedRelease.sha256Of(sums, "VPN-Sync-1.15.0.ap"), "only the whole name")
        val text = sums.decodeToString()
        val apk = text.lines().first { it.endsWith(".apk") }
        assertNull(SignedRelease.sha256Of((text + apk + "\n").toByteArray(), "VPN-Sync-1.15.0.apk"), "twice")
        assertNull(SignedRelease.sha256Of((text + "0".repeat(64) + "  VPN-Sync-1.15.0.apk\n").toByteArray(), "VPN-Sync-1.15.0.apk"), "twice, differently")
    }

    @Test fun aListThatIsntSha256sumsIsRefused() {
        val name = "VPN-Sync-1.15.0.apk"
        val h = "a".repeat(64)
        val bad = listOf(
            "", "$h  $name", "$h $name\n", "$h *$name\n", "${h.uppercase()}  $name\n", "${h.drop(1)}  $name\n", "${h}0  $name\n",
            "$h  $name\r\n", "\n$h  $name\n", "$h  $name\n\n", "$h  dir/$name\n$h  $name\n", "$h  ${name} x\n", "# a note\n$h  $name\n",
        )
        for (b in bad) assertNull(SignedRelease.sha256Of(b.toByteArray(), name), "took: $b")
        assertEquals(h, SignedRelease.sha256Of("$h  $name\n".toByteArray(), name))
        assertNull(SignedRelease.sha256Of(("$h  $name\n" + "$h  ${"x".repeat(100)}\n".repeat(1000)).toByteArray(), name), "over 64 KB")
    }

    @Test fun theWholeCheck() {
        val apk = "VPN-Sync-1.15.0.apk"
        assertEquals(SignedRelease.Checked.Good("fe7f1034d4a63dde9192739732fb553a720788f422c5723ec7ca1c683280837e"),
            SignedRelease.check(sums, sig, "1.15.0", "1.13.0", apk, keys))
        assertEquals(SignedRelease.Checked.Bad(SignedRelease.Refused.Unsigned), SignedRelease.check(sums, sig, "1.15.0", "1.13.0", apk))
        assertEquals(SignedRelease.Checked.Bad(SignedRelease.Refused.NotListed),
            SignedRelease.check(sums, sig, "1.15.0", "1.13.0", "VPN-Sync-1.15.0-linux-arm64.tar.gz", keys))
        // the name has to be that version's
        assertEquals(SignedRelease.Checked.Bad(SignedRelease.Refused.NotListed), SignedRelease.check(sums, sig, "1.16.0", "1.13.0", apk, keys))
        // older or the same: refused before anything else
        for (mine in listOf("1.15.0", "1.15", "1.16.0", "2.0.0")) {
            assertEquals(SignedRelease.Checked.Bad(SignedRelease.Refused.NotNewer), SignedRelease.check(sums, sig, "1.15.0", mine, apk, keys), mine)
        }
        assertEquals(SignedRelease.Checked.Bad(SignedRelease.Refused.NotNewer), SignedRelease.check(sums, sig, "1.15.0", "", apk, keys))
    }

    @Test fun addressesAreMadeHere() {
        assertEquals("https://github.com/HenryCooper86/vpn-sync/releases/download/v1.15.0/SHA256SUMS.sig", SignedRelease.url("1.15.0", "SHA256SUMS.sig"))
        assertEquals("https://github.com/HenryCooper86/vpn-sync/releases/download/v1.15.0/VPN-Sync-1.15.0-windows-x64.msi", SignedRelease.url("v1.15.0", "VPN-Sync-1.15.0-windows-x64.msi"))
        for (n in listOf("", "../x", "a/b", "a b", "?x", "x#", ".hidden", "%2e%2e")) assertNull(SignedRelease.url("1.15.0", n), n)
        for (v in listOf("", "latest", "1.15.0/..", "1.15.0-evil")) assertNull(SignedRelease.url(v, "SHA256SUMS"), v)
    }

    @Test fun eachSystemsFile() {
        assertEquals("VPN-Sync-1.15.0.apk", SignedRelease.fileFor("1.15.0", "android", null))
        assertEquals("VPN-Sync-1.15.0-android-tv.apk", SignedRelease.fileFor("1.15.0", "android-tv", null))
        assertEquals("VPN-Sync-1.15.0-windows-x64.msi", SignedRelease.fileFor("1.15.0", "windows", "x64"))
        assertNull(SignedRelease.fileFor("1.15.0", "windows", "arm64"))
        assertEquals("VPN-Sync-1.15.0-linux-arm64.deb", SignedRelease.fileFor("1.15.0", "linux", "arm64", "deb"))
        assertEquals("VPN-Sync-1.15.0-linux-x64.rpm", SignedRelease.fileFor("1.15.0", "linux", "x64", "rpm"))
        assertEquals("VPN-Sync-1.15.0-linux-x64.tar.gz", SignedRelease.fileFor("1.15.0", "linux", "x64", "tar.gz"))
        assertNull(SignedRelease.fileFor("1.15.0", "linux", null, "deb"))
        assertNull(SignedRelease.fileFor("1.15.0", "linux", "x64", "zip"))
        assertNull(SignedRelease.fileFor("1.15.0", "macos", "arm64"))
        assertNull(SignedRelease.fileFor("x", "android", null))
        assertEquals("x64", SignedRelease.arch("amd64")); assertEquals("arm64", SignedRelease.arch("aarch64")); assertNull(SignedRelease.arch("riscv64"))
    }

    @Test fun downloadsGoOverHttpsOnly() {
        assertEquals("https://example.com/a", HttpsDownloads.https("https://example.com/a"))
        for (u in listOf("http://example.com/a", "file:///etc/passwd", "ftp://x/y", "https:///x", "https://user@example.com/a", "not a url")) {
            assertNull(HttpsDownloads.https(u), u)
        }
        val from = "https://github.com/HenryCooper86/vpn-sync/releases/download/v1.15.0/x"
        assertEquals("https://objects.githubusercontent.com/y?sig=1", HttpsDownloads.next(from, "https://objects.githubusercontent.com/y?sig=1"))
        assertEquals("https://github.com/elsewhere", HttpsDownloads.next(from, "/elsewhere"))
        assertNull(HttpsDownloads.next(from, "http://objects.githubusercontent.com/y"), "not to plain HTTP")
        assertNull(HttpsDownloads.next(from, null))
        assertNull(HttpsDownloads.next(from, "file:///etc/passwd"))
    }
}
