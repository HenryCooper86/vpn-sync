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
        assertFalse(p.exists); assertFalse(p.check("1234"))
        p.set("0420")
        assertTrue(p.exists); assertTrue(p.check("0420")); assertFalse(p.check("0421")); assertFalse(p.check("420")); assertTrue(p.check("0420"))
        assertTrue(pin().check("0420"), "kept")
        assertFalse("0420" in secrets.get("tv.pin")!!)
        p.clear(); assertFalse(p.exists); assertFalse(p.check("0420")); assertFalse(pin().exists)
    }

    @Test fun waits() {
        assertEquals(listOf(0, 0, 60, 120, 240, 480, 960, 1920, 3600, 3600, 3600), listOf(0, 4, 5, 6, 7, 8, 9, 10, 11, 12, 1000).map { TvPin.pause(it) })
        val p = pin(); p.set("0420")
        repeat(5) { assertEquals(0, p.wait); assertFalse(p.check("9999")) }
        assertEquals(60, p.wait); assertFalse(p.check("0420"), "the right one has to wait too")
        now += 59; assertEquals(1, p.wait); assertFalse(p.check("0420"))
        now += 1; assertEquals(0, p.wait); assertFalse(p.check("9999")); assertEquals(120, p.wait)
        now += 120; assertTrue(p.check("0420"))
        repeat(4) { p.check("9999") }; assertEquals(0, p.wait, "the right one starts the count over")
    }

    @Test fun anotherStartDoesntShortenTheWait() {
        val p = pin(); p.set("0420"); repeat(5) { p.check("9999") }
        now += 50
        val again = pin()
        assertEquals(60, again.wait); assertFalse(again.check("0420"))
        now += 60; assertTrue(again.check("0420"))
    }

    /** The app is ended while a try is looked at: it counts. */
    @Test fun aTryIsCountedFirst() {
        pin().set("0420")
        val written = mutableListOf<String>()
        val p = TvPin(object : Secrets by secrets { override fun set(account: String, value: String) { written += value.substringAfterLast(":"); secrets.set(account, value) } }) { now }
        p.check("9999"); assertEquals(listOf("1"), written)
        p.check("0420"); assertEquals(listOf("1", "2", "0"), written)
    }

    /** A full disk: a try that can't be counted isn't looked at, or ending the app would give five new ones. */
    @Test fun aTryThatCantBeCountedIsNone() {
        pin().set("0420")
        val p = TvPin(object : Secrets by secrets { override fun set(account: String, value: String): Unit = throw java.io.IOException("full") })
        assertTrue(p.exists); assertFalse(p.check("0420"))
        p.clear(); assertFalse(p.exists)
    }

    /** Right after the TV starts its Keystore may not answer: later it does, and the wrong tries still count. */
    @Test fun readLater() {
        val first = pin(); first.set("0420"); repeat(5) { first.check("9999") }
        var answers = false
        val p = TvPin(object : Secrets by secrets { override fun get(account: String): String? = if (answers) secrets.get(account) else null }) { now * 1_000_000_000 }
        assertFalse(p.exists); assertFalse(p.check("0420"))
        answers = true; assertFalse(p.check("0420"), "five were wrong"); assertEquals(60, p.wait)
        p.look(); assertTrue(p.exists); now += 60; assertTrue(p.check("0420"))
    }

    @Test fun oneThatCantBeReadIsNone() {
        pin().set("0420")
        val p = TvPin(object : Secrets by secrets { override fun get(account: String): String? = throw IllegalStateException() })
        assertFalse(p.exists); assertFalse(p.check("0420"))
    }
}
