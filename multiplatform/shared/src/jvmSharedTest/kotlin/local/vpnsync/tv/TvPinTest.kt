package local.vpnsync.tv

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import local.vpnsync.platform.MemorySecrets
import local.vpnsync.platform.Secrets

class TvPinTest {
    private val secrets = MemorySecrets()
    private var now = 0L
    private fun pin() = TvPin(secrets) { now * 1_000_000_000 }

    @Test fun rightAndWrong() {
        val p = pin()
        assertFalse(p.exists); assertFalse(p.check("123456"))
        p.set("042042")
        assertTrue(p.exists); assertTrue(p.check("042042")); assertFalse(p.check("042043")); assertFalse(p.check("42042")); assertTrue(p.check("042042"))
        assertTrue(pin().check("042042"), "kept")
        assertFalse("042042" in secrets.get("tv.pin")!!)
        p.clear(); assertFalse(p.exists); assertFalse(p.check("042042")); assertFalse(pin().exists)
    }

    @Test fun waits() {
        assertEquals(listOf(0, 0, 60, 120, 240, 480, 960, 1920, 3600, 3600, 3600), listOf(0, 4, 5, 6, 7, 8, 9, 10, 11, 12, 1000).map { TvPin.pause(it) })
        val p = pin(); p.set("042042")
        repeat(5) { assertEquals(0, p.wait); assertFalse(p.check("999999")) }
        assertEquals(60, p.wait); assertFalse(p.check("042042"), "the right one has to wait too")
        now += 59; assertEquals(1, p.wait); assertFalse(p.check("042042"))
        now += 1; assertEquals(0, p.wait); assertFalse(p.check("999999")); assertEquals(120, p.wait)
        now += 120; assertTrue(p.check("042042"))
        repeat(4) { p.check("999999") }; assertEquals(0, p.wait, "the right one starts the count over")
    }

    @Test fun anotherStartDoesntShortenTheWait() {
        val p = pin(); p.set("042042"); repeat(5) { p.check("999999") }
        now += 50
        val again = pin()
        assertEquals(60, again.wait); assertFalse(again.check("042042"))
        now += 60; assertTrue(again.check("042042"))
    }

    @Test fun sixDigits() {
        assertTrue(TvPin.isOne("042042")); for (no in listOf("0420", "04204", "0420420", "04204a", "")) assertFalse(TvPin.isOne(no), no)
        val p = pin(); p.set("042042"); assertEquals(5, p.triesLeft); repeat(4) { p.check("999999") }; assertEquals(1, p.triesLeft)
        // one of another length (kept by a build before the first release with PINs) is none: a new one is chosen
        secrets.set("tv.pin", "AAAA:AAAA:0"); assertFalse(pin().exists)
    }

    /** The app is ended while a try is looked at: it counts. */
    @Test fun aTryIsCountedFirst() {
        pin().set("042042")
        val written = mutableListOf<String>()
        val p = TvPin(object : Secrets by secrets { override fun set(account: String, value: String) { written += value.substringAfterLast(":"); secrets.set(account, value) } }) { now }
        p.check("999999"); assertEquals(listOf("1"), written)
        p.check("042042"); assertEquals(listOf("1", "2", "0"), written)
    }

    /** A full disk: a try that can't be counted isn't looked at, or ending the app would give five new ones. */
    @Test fun aTryThatCantBeCountedIsNone() {
        pin().set("042042")
        val p = TvPin(object : Secrets by secrets { override fun set(account: String, value: String): Unit = throw java.io.IOException("full") })
        assertTrue(p.exists); assertFalse(p.check("042042"))
        p.clear(); assertFalse(p.exists)
    }

    /** Right after the TV starts its Keystore may not answer: later it does, and the wrong tries still count. */
    @Test fun readLater() {
        val first = pin(); first.set("042042"); repeat(5) { first.check("999999") }
        var answers = false
        val p = TvPin(object : Secrets by secrets { override fun get(account: String): String? = if (answers) secrets.get(account) else null }) { now * 1_000_000_000 }
        assertFalse(p.exists); assertFalse(p.check("042042"))
        answers = true; assertFalse(p.check("042042"), "five were wrong"); assertEquals(60, p.wait)
        p.look(); assertTrue(p.exists); now += 60; assertTrue(p.check("042042"))
    }

    @Test fun oneThatCantBeReadIsNone() {
        pin().set("042042")
        val p = TvPin(object : Secrets by secrets { override fun get(account: String): String? = throw IllegalStateException() })
        assertFalse(p.exists); assertFalse(p.check("042042"))
    }
}
