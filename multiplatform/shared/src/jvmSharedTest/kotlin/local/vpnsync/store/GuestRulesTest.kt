package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.model.SSHError
import local.vpnsync.model.check
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.DeviceSubscription
import local.vpnsync.ui.devices.GuestPassModel
import local.vpnsync.ui.devices.GuestRule
import local.vpnsync.ui.devices.setGuestRules

/** A guest pass sets a last day, a data cap and the mark, with the options vpn-usage really has; what fails is tried again, then said. */
class GuestRulesTest : StoreTest() {
    private fun sent() = connector.opened.flatMap { it.runs }.filter { "vpn-usage" in it }.map { it.substringAfter("vpn-usage ").replace("'", "") }

    @Test fun theCapIsAskedForWithAnAction() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val left = s.setGuestRules("Tokyo", "guest-1", GuestRule.entries, days = 7, capGB = 10)
        check("nothing left", left, Pair(emptyList<GuestRule>(), null))
        val lines = sent()
        check("the mark", lines.any { it.startsWith("guest ") && "guest-1" in it }, true)
        assertTrue(lines.any { it.startsWith("limit guest-1 --monthly 10G --action pause") }, "limit: $lines")
        assertTrue(lines.none { "--pause" in it }, "vpn-usage has no --pause: $lines")
        assertTrue(lines.any { it.startsWith("expire guest-1 2026-12-14") }, "expire: $lines")
    }

    @Test fun whatFailsIsTriedAgainAndSaid() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        connector.answers["vpn-usage limit"] = ok("", 64, "unknown option: --pause")
        val (missing, why) = s.setGuestRules("Tokyo", "guest-1", GuestRule.entries, days = 7, capGB = 10)
        check("the cap is what's missing", missing, listOf(GuestRule.Cap))
        check("and why", why, "unknown option: --pause")
        check("tried twice", sent().count { it.startsWith("limit ") }, 2)
        check("the rest once", sent().count { it.startsWith("expire ") }, 1)
        // no cap asked for: none is missing, and none is set
        connector.answers.clear()
        check("without a cap", s.setGuestRules("Tokyo", "guest-2", GuestRule.entries, days = 0, capGB = 0).first, emptyList<GuestRule>())
        check("no limit sent", sent().none { it.startsWith("limit guest-2") }, true)
    }

    private fun commands() = connector.opened.flatMap { it.runs }

    private suspend fun guest(s: Store): GuestPassModel {
        s.importExported(listOf(exported("Tokyo")))
        connector.answers["--list"] = ok("DEVICE\ttv\t1\t0\t0\t0\n")
        return GuestPassModel(Sheets(), s, "Tokyo", s.live["Tokyo"]!!).also { it.name = "guest-1" }
    }

    /** The device was made, and the connection went before the server said so: it gets its limits all the same. */
    @Test fun aGuestWhoseAnswerWasLostGetsItsLimits() = storeTest {
        val m = guest(store())
        connector.before = { if ("vpn-add-client" in it) { connector.answers["--list"] = ok("DEVICE\ttv\t1\t0\t0\t0\nDEVICE\tguest-1\t1\t0\t0\t0\n"); throw SSHError.Timeout } }
        m.start(); testScheduler.advanceUntilIdle()
        check("it's there", m.created, "guest-1")
        check("waited for the tools first", commands().any { "flock -w 60 /run/vpn-sync.lock" in it }, true)
        check("its limits were set", sent().map { it.substringBefore(" ") }.filter { it in listOf("expire", "limit", "guest") }, listOf("expire", "limit", "guest"))
        check("made once", commands().count { "vpn-add-client" in it }, 1)
    }

    /** The server failed at one of its VPNs: the half-made guest is shown, with nothing set, and nothing is set by itself. */
    @Test fun aHalfMadeGuestIsShown() = storeTest {
        val m = guest(store())
        connector.answers["vpn-add-client"] = ok("", 1, "WireGuard didn't take it")
        connector.before = { if ("vpn-add-client" in it) connector.answers["--list"] = ok("DEVICE\ttv\t1\t0\t0\t0\nDEVICE\tguest-1\t1\t0\t0\t0\n") }
        m.start(); testScheduler.advanceUntilIdle()
        check("shown as made", m.created, "guest-1")
        check("without any of its limits", m.missing, GuestRule.entries.toList())
        check("and why", m.error, "WireGuard didn't take it")
        check("the result is open", m.resultSheet != null, true)
        check("nothing set", sent().none { it.startsWith("expire ") }, true)
    }

    @Test fun aGuestThatWasNotMade() = storeTest {
        val m = guest(store())
        connector.answers["vpn-add-client"] = ok("", 1, "no room")
        m.start(); testScheduler.advanceUntilIdle()
        check("none", listOf(m.created, m.resultSheet), listOf(null, null))
        check("why", m.error, "no room")
        // made elsewhere meanwhile: that one isn't this guest's
        connector.answers["--list"] = ok("DEVICE\tguest-1\t1\t0\t0\t0\n"); val before = commands().count { "vpn-add-client" in it }
        m.start(); testScheduler.advanceUntilIdle()
        check("not made twice", commands().count { "vpn-add-client" in it }, before)
        check("nor taken as ours", m.created, null)
    }

    /** A new address has a new page: the old page's link would be dead. */
    @Test fun aNewAddressBringsItsPage() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        connector.answers["vpn-sub status"] = ok("SUB\ton\t203-0-113-1.sslip.io\t8444\n")
        connector.answers["vpn-sub link"] = ok("https://203-0-113-1.sslip.io:8444/s/${"a".repeat(43)}\n")
        connector.answers["vpn-sub rotate"] = ok("https://203-0-113-1.sslip.io:8444/s/${"b".repeat(43)}\n")
        connector.answers["vpn-sub page"] = ok("https://203-0-113-1.sslip.io:8444/u/one\n")
        val d = DeviceSubscription()
        d.load("tv", "Tokyo", s)
        connector.answers["vpn-sub page"] = ok("https://203-0-113-1.sslip.io:8444/u/two\n")
        val one = d.page
        d.rotate("tv", "Tokyo", s)
        check("the page that goes with it", listOf(one, d.page).map { it?.substringAfterLast("/") }, listOf("one", "two"))
    }
}
