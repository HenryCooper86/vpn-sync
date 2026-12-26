@file:OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlinx.coroutines.test.TestScope
import local.vpnsync.model.NotSent
import local.vpnsync.model.SSHError
import local.vpnsync.model.StoreError
import local.vpnsync.model.answerLost
import local.vpnsync.model.check

/** A command that never went out did nothing; one whose answer was lost may have: then what the server has decides. */
class NotSentTest : StoreTest() {
    private fun asked() = connector.opened.flatMap { it.runs }.map { it.substringAfter("/usr/local/sbin/") }
    private suspend fun TestScope.tokyo(): Store = store().also { it.importExported(listOf(exported("Tokyo"))); it.live["Tokyo"]!!.stop() }

    @Test fun noConnectionIsNotALostAnswer() = storeTest {
        val s = tokyo()
        for (why in listOf(SSHError.Timeout, SSHError.Closed, SSHError.AuthFailed)) {
            connector.refuse = { why }
            val e = assertFailsWith<NotSent> { s.run("Tokyo", "true") }
            check("not an answer that was lost", answerLost(e), false)
            check("in its own words", e.message, why.message)
        }
        assertFailsWith<StoreError.UnknownServer>("what the app knows itself stays as it is") { s.run("Nowhere", "true") }
        connector.refuse = { null }
        connector.before = { throw SSHError.Timeout }
        check("sent: lost", answerLost(assertFailsWith<SSHError.Timeout> { s.run("Tokyo", "true") }), true)
    }

    @Test fun removingOnAServerThatCantBeReachedEndsQuickly() = storeTest {
        val s = tokyo()
        connector.refuse = { SSHError.Timeout }
        connector.loginTime = { 12_000L }
        val from = testScheduler.currentTime
        check("not removed", s.live["Tokyo"]!!.remove(listOf("tv")), false)
        assertTrue(testScheduler.currentTime - from <= 20_000, "one try, not ${(testScheduler.currentTime - from) / 1000} s")
        check("said", s.toast, "The server didn't answer in time. Nothing was changed.")
        connector.dials.clear()
        s.live["Tokyo"]!!.setPaused("tv", true)
        check("said", s.toast, "The server didn't answer in time. Nothing was changed.")
        check("nothing sent", asked(), emptyList())
    }

    private val usage = "USAGEAT\t1\t2026-12-07\n"
    private val paused = usage + "PAUSED\ttv\tmanual\t2026-12-07\n"
    private fun list(vararg names: String) = ok(names.joinToString("") { "DEVICE\t$it\t1\t0\t0\t0\n" })

    @Test fun aPauseWhoseAnswerWasLost() = storeTest {
        val s = tokyo(); val live = s.live["Tokyo"]!!
        connector.answers["vpn-usage report"] = ok(usage)
        connector.before = { if ("vpn-usage pause" in it) { connector.answers["vpn-usage report"] = ok(paused); throw SSHError.Timeout } }
        live.setPaused("tv", true)
        check("done", s.toast, "tv is paused: connected, but no internet.")
        check("shown", live.usage?.paused?.keys, setOf("tv"))
        check("waited, then read", asked().takeLast(2).map { it.substringBefore(" -w") }, listOf("sudo -n flock", "vpn-usage report"))
        // the way back, not done
        connector.before = { if ("vpn-usage resume" in it) throw SSHError.Closed }
        live.setPaused("tv", false)
        check("not done", s.toast, "The connection closed.")
        // and when the server can't be read: not known, so not said as done
        connector.answers["vpn-usage report"] = ok(usage)
        connector.before = { if ("vpn-usage" in it) throw SSHError.Closed }
        live.setPaused("tv", false)
        check("not known", s.toast, "The connection closed.")
        // a refusal is one, whatever the server has
        connector.before = {}
        connector.answers["vpn-usage pause"] = ok("", 1, "vpn-usage: no")
        live.setPaused("tv", true)
        check("refused", s.toast, "no")
    }

    @Test fun aRemovalWhoseAnswerWasLost() = storeTest {
        val s = tokyo(); val live = s.live["Tokyo"]!!
        connector.answers["--list"] = list("tv", "mac", "pad")
        connector.before = { if ("vpn-remove-client" in it) { connector.answers["--list"] = list("mac", "pad"); throw SSHError.Timeout } }
        check("gone", live.remove(listOf("tv")), true)
        check("said", s.toast, "Removed tv. Sync on the Mac to update its Desktop folder.")
        // one of two is gone: not done
        connector.before = { if ("vpn-remove-client" in it) { connector.answers["--list"] = list("pad"); throw SSHError.Timeout } }
        check("not all", live.remove(listOf("mac", "pad")), false)
        check("said", s.toast, SSHError.Timeout.message)
        check("what's left is shown", live.devices.map { it.name }, listOf("pad"))
        // the list can't be read either
        connector.before = { if ("vpn-remove-client" in it || "--list" in it) throw SSHError.Timeout }
        check("not known", live.remove(listOf("pad")), false)
        check("said", s.toast, SSHError.Timeout.message)
    }
}
