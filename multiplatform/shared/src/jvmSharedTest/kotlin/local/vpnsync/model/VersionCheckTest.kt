package local.vpnsync.model

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Which release tags are accepted, how they compare with this app's version, and the page made from one. */
class VersionCheckTest {
    @Test fun takesAReleaseNumberWithOrWithoutTheV() {
        check("v", VersionCheck.number("v1.12.0"), "1.12.0")
        check("no v", VersionCheck.number("1.12"), "1.12")
        check("four parts", VersionCheck.number("v1.2.3.4"), "1.2.3.4")
    }

    @Test fun refusesAnythingElse() {
        for (bad in listOf("", "v", "1", "v1", "1.", "1..2", ".1", "1.2.3.4.5", "V1.2.3", "1.2.3-beta", "1.2.3\n", "\n1.2.3", " 1.2.3",
                           "1.2.3 ", "v1.2.3/../x", "https://evil.example/1.2", "latest", "１.２", "1.2;rm -rf", "1.2<script>")) {
            assertNull(VersionCheck.number(bad), "accepted: ${bad.replace("\n", "\\n")}")
        }
        assertNull(VersionCheck.number(null))
    }

    @Test fun aVeryLongTextIsRefusedAtOnce() {
        assertNull(VersionCheck.number("1." + "9".repeat(100_000)))
        assertNull(VersionCheck.number("1.2." + "0".repeat(40)))
        assertFalse(VersionCheck.isNewer("9".repeat(100_000) + ".0", "1.11.1"))
    }

    @Test fun comparesAsNumbers() {
        assertFalse(VersionCheck.isNewer("1.11.1", "1.11.1"), "equal")
        assertFalse(VersionCheck.isNewer("v1.11.1", "1.11.1"), "equal with the v")
        assertFalse(VersionCheck.isNewer("1.11.0", "1.11.1"), "older")
        assertTrue(VersionCheck.isNewer("1.12.0", "1.11.1"), "newer")
        assertTrue(VersionCheck.isNewer("1.10", "1.9"), "1.10 is after 1.9")
        assertFalse(VersionCheck.isNewer("1.9", "1.10"), "1.9 is before 1.10")
        assertFalse(VersionCheck.isNewer("1.11", "1.11.0"), "a missing part is 0")
        assertTrue(VersionCheck.isNewer("1.11.0.1", "1.11"), "a fourth part counts")
        assertTrue(VersionCheck.isNewer("2.0", "1.99.99"))
        // (a part larger than an Int is still a number)
        assertTrue(VersionCheck.isNewer("1.99999999999", "1.2"))
        assertFalse(VersionCheck.isNewer("1.2", "1.99999999999"))
    }

    @Test fun garbageIsNeverNewer() {
        assertFalse(VersionCheck.isNewer(null, "1.0"))
        assertFalse(VersionCheck.isNewer("garbage", "1.0"))
        assertFalse(VersionCheck.isNewer("2.0", "garbage"))
        assertFalse(VersionCheck.isNewer("2.0", ""))
    }

    @Test fun thePageIsMadeFromTheNumber() {
        assertEquals("https://github.com/HenryCooper86/vpn-sync/releases/tag/v1.12.0", VersionCheck.page("1.12.0"))
        assertEquals("https://github.com/HenryCooper86/vpn-sync/releases/tag/v1.12.0", VersionCheck.page("v1.12.0"))
        assertNull(VersionCheck.page("1.2/../../x"))
    }
}
