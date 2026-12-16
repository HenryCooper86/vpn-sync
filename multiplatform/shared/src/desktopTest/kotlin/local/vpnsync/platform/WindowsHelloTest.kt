package local.vpnsync.platform

import java.nio.file.Files
import java.security.MessageDigest
import java.util.UUID
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

/**
 * The app lock's Windows side, as far as it can be tried off Windows: the interface IDs it hands Windows, and that
 * everything that can't reach Windows Hello is a no (the app stays locked). Windows Hello itself is tried on Windows only.
 */
class WindowsHelloTest {
    /** A parameterized Windows Runtime interface's ID, worked out from its signature as Windows does (a version 5 UUID). */
    private fun pinterface(signature: String): String {
        val ns = UUID.fromString("11f47ad5-7b73-42c0-abae-878b1e16adee")
        val bytes = java.nio.ByteBuffer.allocate(16).putLong(ns.mostSignificantBits).putLong(ns.leastSignificantBits).array()
        val h = MessageDigest.getInstance("SHA-1").digest(bytes + signature.toByteArray()).copyOf(16)
        h[6] = ((h[6].toInt() and 0x0f) or 0x50).toByte()
        h[8] = ((h[8].toInt() and 0x3f) or 0x80).toByte()
        val b = java.nio.ByteBuffer.wrap(h)
        return "{" + UUID(b.long, b.long).toString().uppercase() + "}"
    }

    @Test fun theAsyncOperationsIDs() {
        val op = "pinterface({9fc2b0bb-e446-44e2-aa61-9cab8f636af2};"
        // (IAsyncOperation<Boolean>, whose ID is in the Windows SDK's headers: the working out is right)
        assertEquals("{CDB5EFB3-5788-509D-9BE1-71CCB8A3362A}", pinterface(op + "b1)"))
        assertEquals(WindowsHello.IID_ASYNC_RESULT, pinterface(op + "enum(Windows.Security.Credentials.UI.UserConsentVerificationResult;i4))"))
        assertEquals(WindowsHello.IID_ASYNC_AVAILABILITY, pinterface(op + "enum(Windows.Security.Credentials.UI.UserConsentVerifierAvailability;i4))"))
    }

    private fun platform(os: String): DesktopPlatform {
        val tmp = Files.createTempDirectory("vpnsync-lock").toFile()
        val env = mapOf("APPDATA" to "$tmp", "LOCALAPPDATA" to "$tmp", "XDG_DATA_HOME" to "$tmp/data", "XDG_CACHE_HOME" to "$tmp/cache")
        return DesktopPlatform(os = os, env = env, home = tmp, keyring = { null })
    }

    private val onWindows = System.getProperty("os.name").lowercase().startsWith("windows")

    @Test fun windowsHelloThatIsntThereIsANo() = runBlocking {
        if (onWindows) return@runBlocking
        // (here, off Windows, combase can't be loaded: as on a Windows where the call fails)
        val p = platform("windows")
        assertTrue(p.canLock)
        assertFalse(p.unlock("show your servers"), "no answer is no unlock")
        assertEquals("Windows Hello didn't answer.", p.unlockProblem)
        assertNotNull(p.lockUnavailable(), "and it can't be turned on")
        assertFalse(WindowsHello.sessionLocked(), "a session that can't be asked about isn't taken as locked")
    }

    /** On Windows itself: Windows Hello is reached and says how it is; where it isn't set up, as on CI, that is a no. */
    @Test fun windowsItselfAnswers() = runBlocking {
        if (!onWindows) return@runBlocking
        val there = WindowsHello.availability()
        println("Windows Hello here: $there")
        assertNotEquals(WindowsHello.Availability.Failed, there, "Windows Hello can't be reached")
        if (there == WindowsHello.Availability.Available) return@runBlocking       // (it would ask whoever sits there)
        val p = platform("windows")
        assertEquals(WindowsHello.problem(there), p.lockUnavailable(), "the lock can't be turned on, and it says why")
        assertFalse(p.unlock("show your servers"), "not set up is no unlock")
        println("and asked to unlock: ${p.unlockProblem}")
        assertNotNull(p.unlockProblem, "it says why")
        assertNotEquals(WindowsHello.problem(WindowsHello.Answer.Failed), p.unlockProblem, "the question can't be put")
    }

    @Test fun linuxHasNoLockAndSaysWhy() = runBlocking {
        val p = platform("linux")
        assertFalse(p.canLock)
        assertFalse(p.unlock("show your servers"), "never a yes without a question")
        assertTrue(p.lockUnavailable()!!.contains("Linux"))
    }

    @Test fun whatEachAnswerSays() {
        assertEquals(null, WindowsHello.problem(WindowsHello.Answer.Verified))
        assertEquals(null, WindowsHello.problem(WindowsHello.Answer.Canceled), "a cancel says nothing")
        for (a in WindowsHello.Answer.entries - setOf(WindowsHello.Answer.Verified, WindowsHello.Answer.Canceled)) assertNotNull(WindowsHello.problem(a), "$a")
        assertTrue(WindowsHello.problem(WindowsHello.Availability.NotConfiguredForUser)!!.contains("Sign-in options"))
    }

    /** WTSINFOEXW as Windows gives it: Level, 4 bytes of padding, then SessionId, SessionState, SessionFlags, the rest. */
    private fun session(level: Int, id: Int, state: Int, flags: Int, size: Int = 40) =
        java.nio.ByteBuffer.allocate(size).order(java.nio.ByteOrder.LITTLE_ENDIAN).apply {
            putInt(0, level); putInt(8, id); putInt(12, state); putInt(16, flags)
        }.array()

    @Test fun whenTheSessionIsLocked() {
        assertFalse(WindowsHello.locked(session(1, 1, 0, 1)), "an active session, unlocked (WTSActive is 0)")
        assertTrue(WindowsHello.locked(session(1, 1, 0, 0)), "locked")
        assertFalse(WindowsHello.locked(session(1, 1, 0, -1)), "unknown")
        assertFalse(WindowsHello.locked(session(2, 1, 0, 0)), "another level")
        assertFalse(WindowsHello.locked(session(1, 1, 0, 0).copyOf(16)), "too short to hold the flags")
        assertFalse(WindowsHello.locked(ByteArray(0)), "nothing")
    }

    @Test fun theSessionOnWindows() {
        if (!onWindows) return
        // (a runner's session isn't locked; and the call comes back, whatever it finds)
        assertFalse(WindowsHello.sessionLocked())
    }
}
