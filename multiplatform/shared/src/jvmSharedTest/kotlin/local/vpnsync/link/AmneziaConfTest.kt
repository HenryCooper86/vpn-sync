package local.vpnsync.link

import java.io.File
import local.vpnsync.model.repoRoot
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** A device's AmneziaWG profile as server/addons/amneziawg.sh writes it. */
internal fun awgProfile(settings: String = STANDARD): String =
    "[Interface]\nAddress = 10.66.0.2/32\nDNS = 1.1.1.1, 1.0.0.1\nPrivateKey = $PRIVATE\nMTU = 1280\n$settings\n" +
        "[Peer]\nPublicKey = $PUBLIC\nPresharedKey = $PSK\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = 203.0.113.7:51821\nPersistentKeepalive = 25\n"

internal const val PRIVATE = "cHJpdmF0ZS1rZXktb2YtdGhlLXNhbXBsZS1kZXYtMDE="
internal const val PUBLIC = "cHVibGljLWtleS1vZi10aGUtc2FtcGxlLXNlcnZlcjE="
internal const val PSK = "cHJlc2hhcmVkLWtleS1vZi10aGUtc2FtcGxlLWRldjE="
/** "sample-header-protection-key-001" in base 64, and in hex. */
internal const val HEADER_KEY = "c2FtcGxlLWhlYWRlci1wcm90ZWN0aW9uLWtleS0wMDE="
private const val HEADER_HEX = "73616d706c652d6865616465722d70726f74656374696f6e2d6b65792d303031"

internal const val STANDARD = "Jc = 5\nJmin = 50\nJmax = 120\nS1 = 71\nS2 = 33\nH1 = 1148210391\nH2 = 730229114\nH3 = 1893221077\nH4 = 402117663\n"
internal const val STRONGER = "Jc = 6\nJmin = 44\nJmax = 180\nS1 = 24\nS2 = 24\nS3 = 24\nS4 = 24\nH1 = 1\nH2 = 2\nH3 = 3\nH4 = 4\n" +
    "HeaderProtectionKey = $HEADER_KEY\nRandomTrailers = on\n"

class AmneziaConfTest {
    private fun uapi(settings: String) = assertNotNull(AmneziaConf.split(awgProfile(settings))).uapi

    @Test fun standardDisguise() {
        assertEquals(listOf("jc=5", "jmin=50", "jmax=120", "s1=71", "s2=33", "h1=1148210391", "h2=730229114", "h3=1893221077", "h4=402117663"),
            uapi(STANDARD))
    }

    @Test fun strongerDisguise() {
        assertEquals(listOf("jc=6", "jmin=44", "jmax=180", "s1=24", "s2=24", "s3=24", "s4=24", "h1=1", "h2=2", "h3=3", "h4=4",
            "header_protection_key=$HEADER_HEX", "random_trailers=true"), uapi(STRONGER))
        // version 2's, on a server that wasn't renewed: ranges for H
        assertEquals(listOf("s3=40", "s4=9", "h1=5-20000005", "h2=600000000-700000000"),
            uapi("S3 = 40\nS4 = 9\nH1 = 5-20000005\nH2 = 600000000-700000000\n"))
    }

    @Test fun unknownKeyIsRefused() {
        // the client-only extras and version 3's timings aren't the server's
        for (l in listOf("I1 = <b 0xf1>", "RekeyTimeout = 5", "ContentPaddingAddition = 10")) assertNull(AmneziaConf.split(awgProfile("$STANDARD$l\n")), l)
        // anything else unknown is left in the plain part for WireGuard's parser, and the check before keeping refuses it
        for (l in listOf("Table = off", "SaveConfig = true", "Scripts = x")) {
            assertNotNull(ProfileCheck.problem(TypedProfile(LinkType.AmneziaWG, awgProfile("$STANDARD$l\n"))), l)
        }
        // a disguise's line belongs to [Interface], once
        assertNull(AmneziaConf.split(awgProfile() + "Jc = 5\n"))
        assertNull(AmneziaConf.split(awgProfile(STANDARD + "Jc = 5\n")))
    }

    @Test fun boundsAreChecked() {
        for (s in listOf("Jc = 129", "Jc = -1", "Jc = 5x", "Jmin = 90\nJmax = 40", "Jmin = 50", "Jmax = 100000", "S1 = 1281", "S4 = ",
            "H1 = 0", "H1 = 4294967296", "H1 = 9-5", "H1 = 5-9-12", "H1 = 5-100\nH2 = 100-200", "H1 = 2", "RandomTrailers = maybe",
            "HeaderProtectionKey = tooshort",
            // header protection with too few random bytes in front, or with a key of zeros
            "S1 = 11\nS2 = 24\nS3 = 24\nS4 = 24\nHeaderProtectionKey = $HEADER_KEY", "HeaderProtectionKey = $HEADER_KEY",
            "S1 = 24\nS2 = 24\nS3 = 24\nS4 = 24\nHeaderProtectionKey = " + "A".repeat(43) + "=")) {
            assertNull(AmneziaConf.split(awgProfile("$s\n")), s)
        }
        // the edges are taken
        assertNotNull(AmneziaConf.split(awgProfile("Jc = 128\nJmin = 1280\nJmax = 1280\nS1 = 1280\nH1 = 4294967295\n")))
        assertNotNull(AmneziaConf.split(awgProfile("S1 = 12\nS2 = 12\nS3 = 12\nS4 = 12\nHeaderProtectionKey = $HEADER_KEY\nRandomTrailers = off\n")))
    }

    @Test fun plainPartHasNoDisguise() {
        for (s in listOf(STANDARD, STRONGER)) {
            val plain = assertNotNull(AmneziaConf.split(awgProfile(s))).plain
            assertEquals(awgProfile(""), plain)
            assertNull(local.vpnsync.tv.WireGuardConf.problem(plain))
        }
    }

    /** The files the Go core's tests take too: a profile, and the settings it becomes (androidtunnel/testdata). */
    @Test fun goldenFilesAgree() {
        val confs = File(repoRoot, "androidtunnel/testdata/amneziawg").listFiles { f -> f.extension == "conf" }.orEmpty().sorted()
        assertTrue(confs.size >= 3, "the golden files are missing")
        for (f in confs) {
            val text = f.readText()
            val want = File(f.path.removeSuffix(".conf") + ".uapi").readLines().filter { it.isNotBlank() }
            assertEquals(want, assertNotNull(AmneziaConf.split(text), f.name).uapi, f.name)
            assertEquals(LinkType.AmneziaWG, ProfileCheck.typeOf(text), f.name)
            assertNull(ProfileCheck.problem(TypedProfile(LinkType.AmneziaWG, text)), f.name)
        }
    }

    @Test fun nothingOfItIsPrinted() {
        val split = assertNotNull(AmneziaConf.split(awgProfile(STRONGER)))
        assertTrue(PRIVATE !in split.toString() && HEADER_HEX !in split.toString())
    }
}
