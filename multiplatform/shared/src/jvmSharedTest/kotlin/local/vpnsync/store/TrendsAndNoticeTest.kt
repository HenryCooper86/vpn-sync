package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertTrue
import kotlinx.coroutines.test.advanceTimeBy
import local.vpnsync.model.check
import local.vpnsync.model.toolsTooOld
import local.vpnsync.ui.devices.NoticeModel
import local.vpnsync.ui.Sheets

/** Trends are read as vpn-usage history, kept ten minutes (a failure one); the message goes in as input, only what changed. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class TrendsAndNoticeTest : StoreTest() {
    private val history = "HISTORYAT\t1\t2026-12-07\nDAY\t2026-12-06\t100\t10\nDAY\t2026-12-07\t200\t20\n"
    private fun asked() = connector.opened.flatMap { it.runs }

    @Test fun readsHistoryOfTheseDevicesAndKeepsItTenMinutes() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val live = s.live["Tokyo"]!!
        connector.answers["vpn-usage history"] = ok(history)
        live.readTrends(listOf("alex-iphone", "it's"))
        check("the command", asked().last { "history" in it }, "sudo -n /usr/local/sbin/vpn-usage history 'alex-iphone' 'it'\\''s'")
        check("what it holds", live.trends[listOf("alex-iphone", "it's")]?.history?.monthSoFar, 330L)
        live.readTrends(listOf("alex-iphone", "it's"))
        check("not asked again", asked().count { "history" in it }, 1)
        advanceTimeBy(601_000)
        live.readTrends(listOf("alex-iphone", "it's"))
        check("asked after ten minutes", asked().count { "history" in it }, 2)
        live.readTrends(emptyList())
        check("all devices: no names", asked().last { "history" in it }, "sudo -n /usr/local/sbin/vpn-usage history")
    }

    @Test fun oldToolsAreSaidAndAskedAgainAfterAMinute() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val live = s.live["Tokyo"]!!
        connector.answers["vpn-usage history"] = ok("", 64, "usage: vpn-usage report | limit | expire")
        live.readTrends(emptyList())
        check("said as other screens do", live.trends[emptyList()]?.error, toolsTooOld("Tokyo"))
        live.readTrends(emptyList())
        check("kept for a minute", asked().count { "history" in it }, 1)
        advanceTimeBy(61_000)
        connector.answers["vpn-usage history"] = ok(history)
        live.readTrends(emptyList())
        check("then asked again", live.trends[emptyList()]?.history != null, true)
    }

    @Test fun aReadingCutOffIsNotKept() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val live = s.live["Tokyo"]!!
        connector.answers["vpn-usage history"] = ok("", -1)
        live.readTrends(emptyList())
        connector.answers["vpn-usage history"] = ok(history)
        live.readTrends(emptyList())
        check("the next one asks at once", live.trends[emptyList()]?.history != null, true)
        // an older answer stays when a later one is cut off
        advanceTimeBy(601_000)
        connector.answers["vpn-usage history"] = ok("", -1)
        live.readTrends(emptyList())
        check("the older reading stays", live.trends[emptyList()]?.history != null, true)
    }

    private fun notice(s: Store, answer: String): NoticeModel {
        connector.answers["vpn-sub notice"] = ok(answer)
        return NoticeModel(Sheets(), s, "Tokyo")
    }

    @Test fun theMessageGoesInAsInputAndOnlyWhatChangedIsSent() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val m = notice(s, "NOTICE\t5\t0\tMoving\\non Sunday\nCONTACT\thttps://t.me/me\n")
        m.load()
        check("read", listOf(m.text, m.contact), listOf("Moving\non Sunday", "https://t.me/me"))
        // nothing changed: nothing sent
        m.save(m.clean, m.contactAddress); testScheduler.advanceUntilIdle()
        check("nothing sent", asked().filter { "notice set" in it || "contact" in it || "notice clear" in it }, emptyList())
        // a new text for three days
        m.text = "Back at noon"; m.days = 3
        m.save(m.clean, m.contactAddress); testScheduler.advanceUntilIdle()
        val set = asked().filter { "notice" in it && "set" in it }
        check("set with days", set, listOf("sudo -n /usr/local/sbin/vpn-sub notice set --days 3"))
        val c = connector.opened.first { set[0] in it.runs }
        check("the text is input, not in the command line", String(c.inputs[set[0]]!!), "Back at noon")
        assertTrue(asked().none { "Back at noon" in it }, "never in a command line")
        check("the contact was the same", asked().none { "contact" in it }, true)
    }

    @Test fun aContactAloneIsSetAndClearedAndAMessageIsRemoved() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val m = notice(s, "NOTICE\t5\t0\tHello\n")
        m.load()
        m.contact = "t.me/me"
        check("a bare address gets https", m.contactAddress, "https://t.me/me")
        m.save(m.clean, m.contactAddress); testScheduler.advanceUntilIdle()
        check("only the contact", asked().filter { "notice" in it || "contact" in it }.drop(1), listOf("sudo -n /usr/local/sbin/vpn-sub contact 'https://t.me/me'"))
        m.contact = "nonsense"
        check("not an address", m.canSave, false)
        // remove
        val n = notice(s, "NOTICE\t5\t0\tHello\n")
        n.load(); n.save("", null); testScheduler.advanceUntilIdle()
        assertTrue(asked().any { it.endsWith("vpn-sub notice clear") }, "cleared: ${asked()}")
    }
}
