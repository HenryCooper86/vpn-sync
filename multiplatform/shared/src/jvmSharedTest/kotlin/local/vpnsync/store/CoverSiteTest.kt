package local.vpnsync.store

import kotlin.test.Test
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.model.SSHError
import local.vpnsync.model.check
import local.vpnsync.model.toolsTooOld
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.server.CoverSiteModel

/** Reality's cover-site sheet: `vpn-reality sites` to read, `vpn-reality set --sni` after a question, a lost answer, old tools. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class CoverSiteTest : StoreTest() {
    private val before = "CURRENT\twww.microsoft.com\nSITE\twww.apple.com\tok\t14\t-\nSITE\twww.microsoft.com\tok\t21\t-\nSITE\twww.lg.com\tno\t-\tnoanswer\n"
    private val after = before.replace("CURRENT\twww.microsoft.com", "CURRENT\twww.apple.com")
    private fun asked() = connector.opened.flatMap { it.runs }

    private suspend fun kotlinx.coroutines.test.TestScope.model(sheets: Sheets = Sheets()): CoverSiteModel {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        return CoverSiteModel(sheets, s, "Tokyo")
    }

    @Test fun readsTheSites() = storeTest {
        connector.answers["vpn-reality sites"] = ok(before)
        val m = model()
        m.load()
        check("the command", asked().last { "vpn-reality" in it }, "sudo -n /usr/local/sbin/vpn-reality sites")
        check("current", m.current, "www.microsoft.com")
        check("sites", m.found?.sites?.size, 3)
        check("no error", m.error, null)
    }

    @Test fun oldToolsAreSaidAsElsewhere() = storeTest {
        connector.answers["vpn-reality sites"] = ok("", 64, "usage: vpn-reality set | status")
        val m = model()
        m.load()
        check("said", m.error, toolsTooOld("Tokyo"))
        check("nothing shown", m.found, null)
    }

    @Test fun usingOneAsksFirstThenChangesAndReads() = storeTest {
        connector.answers["vpn-reality sites"] = ok(before)
        val sheets = Sheets()
        val m = model(sheets)
        m.load()
        m.ask("www.apple.com")
        check("asked", sheets.asking?.title, "Use www.apple.com as Reality's cover site?")
        check("nothing sent yet", asked().none { "vpn-reality set" in it }, true)
        connector.answers["vpn-reality set"] = ok("")
        connector.answers["vpn-reality sites"] = ok(after)
        sheets.asking!!.run()
        testScheduler.advanceUntilIdle()
        check("the change", asked().first { "vpn-reality set" in it }, "sudo -n /usr/local/sbin/vpn-reality set --sni 'www.apple.com'")
        check("now", m.current, "www.apple.com")
        check("not busy", m.working, false)
    }

    @Test fun aLostAnswerIsReadBack() = storeTest {
        connector.answers["vpn-reality sites"] = ok(before)
        val m = model()
        m.load()
        connector.before = { if ("vpn-reality set" in it) { connector.answers["vpn-reality sites"] = ok(after); throw SSHError.Closed } }
        m.ask("www.apple.com")
        // (the confirmation is kept by the sheets: ask again through them)
        val sheets = m.sheets
        sheets.asking!!.run()
        testScheduler.advanceUntilIdle()
        check("it did change", m.current, "www.apple.com")
        check("no error", m.error, null)
    }

    @Test fun aFailureIsSaid() = storeTest {
        connector.answers["vpn-reality sites"] = ok(before)
        val m = model()
        m.load()
        connector.answers["vpn-reality set"] = ok("", 1, "vpn-reality: site fails the checks")
        m.ask("www.apple.com")
        m.sheets.asking!!.run()
        testScheduler.advanceUntilIdle()
        check("said", m.error, "site fails the checks")
        check("still the old one", m.current, "www.microsoft.com")
    }

    @Test fun theDemoAnswersAndRemembers() = storeTest {
        val s = store(demo = true)
        val m = CoverSiteModel(Sheets(), s, "Tokyo")
        m.load()
        check("current", m.current, "www.microsoft.com")
        check("some are not good", m.found!!.sites.any { !it.good }, true)
        m.ask("www.apple.com"); m.sheets.asking!!.run()
        testScheduler.advanceUntilIdle()
        check("changed", m.current, "www.apple.com")
        local.vpnsync.model.DemoAnswers.reset()
    }

    @Test fun aReadingThatFailsAfterTheChangeKeepsTheNewSite() = storeTest {
        connector.answers["vpn-reality sites"] = ok(before)
        val m = model()
        m.load()
        connector.answers["vpn-reality set"] = ok("")
        connector.before = { if ("vpn-reality sites" in it) throw SSHError.Timeout }
        m.ask("www.apple.com"); m.sheets.asking!!.run()
        testScheduler.advanceUntilIdle()
        check("now moved", m.current, "www.apple.com")
        check("the list stays", m.found?.sites?.size, 3)
        check("not shown as a failure", m.error, null)
        check("not busy", m.working, false)
    }

    @Test fun theSampleStartsFreshEachVisit() = storeTest {
        val real = local.vpnsync.ui.AppStore.get()
        try {
            local.vpnsync.ui.AppStore.trySample()
            val m1 = CoverSiteModel(Sheets(), local.vpnsync.ui.AppStore.get(), "Tokyo")
            m1.load(); m1.ask("www.apple.com"); m1.sheets.asking!!.run()
            testScheduler.runCurrent()
            check("changed in the sample", m1.current, "www.apple.com")
            local.vpnsync.ui.AppStore.leaveSample()
            local.vpnsync.ui.AppStore.trySample()
            val m2 = CoverSiteModel(Sheets(), local.vpnsync.ui.AppStore.get(), "Tokyo")
            m2.load()
            check("a second visit starts fresh", m2.current, "www.microsoft.com")
        } finally {
            local.vpnsync.ui.AppStore.leaveSample()
            local.vpnsync.model.DemoAnswers.reset()
        }
    }
}
