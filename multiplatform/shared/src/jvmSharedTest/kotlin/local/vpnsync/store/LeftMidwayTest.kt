@file:OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertFailsWith
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.model.SSHError
import local.vpnsync.model.check
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.DeviceSheetModel
import local.vpnsync.ui.devices.GuestPassModel
import local.vpnsync.ui.devices.RelayModel

/** The app is left or locked while a change of several steps runs: the lock is up at once, the change gets to its end, then all closes. */
class LeftMidwayTest : StoreTest() {
    private fun asked() = connector.opened.flatMap { it.runs }.filter { "/usr/local/sbin/" in it }.map { it.substringAfter("/usr/local/sbin/") }
    private fun open() = connector.opened.filterNot { it.closed }.map { it.host }

    /** Opened and unlocked, with the lock on as on a phone. */
    private suspend fun TestScope.phone(vararg servers: local.vpnsync.ssh.ExportedServer = arrayOf(exported("Tokyo"))): Store {
        platform.prefs.setBool("lockEnabled", true)
        platform.prefs.setBool("checkNewVersions", false)
        val s = store()
        s.importExported(servers.toList())
        s.becameActive(); s.unlock(); runCurrent()
        return s
    }

    /** A guest pass whose device takes 12 seconds to make. */
    private fun guest(s: Store): GuestPassModel {
        connector.takes = { if ("vpn-add-client" in it) 12_000L else 0L }
        return GuestPassModel(Sheets(), s, "Tokyo", s.live["Tokyo"]!!).also { it.name = "guest-1" }
    }
    private fun guestSteps() = asked().filter { a -> listOf("vpn-add-client", "vpn-usage expire", "vpn-usage limit", "vpn-usage guest", "vpn-sub invite '").any { a.startsWith(it) } }
        .map { it.substringBefore(" '").substringBefore(" guest-1") }
    private val allGuestSteps = listOf("vpn-add-client", "vpn-usage expire", "vpn-usage limit", "vpn-usage guest", "vpn-sub invite")

    @Test fun aGuestPassGetsItsLastDayCapAndMark() = storeTest {
        val s = phone(); val m = guest(s)
        m.start(); advanceTimeBy(4_000); runCurrent()
        s.wentToBackground()
        check("locked at once, and nothing's live", s.locked to s.live["Tokyo"]!!.link, true to ServerLive.Link.Off)
        assertFailsWith<SSHError.Closed>("the lock holds for everything else") { s.connection("Tokyo") }
        check("the change keeps its connection", open(), listOf("203.0.113.1"))
        advanceTimeBy(60_000); runCurrent()
        check("made", m.created to m.working, "guest-1" to false)
        check("every step", guestSteps(), allGuestSteps)
        check("made once", asked().count { "vpn-add-client" in it }, 1)
        check("then nothing is open", open(), emptyList())
        check("still locked", s.locked, true)
        assertFailsWith<SSHError.Closed> { s.connection("Tokyo") }
    }

    @Test fun behindAPickerTheSame() = withoutALock { it.behindSystemScreen() }
    @Test fun withoutALockTheSame() = withoutALock { it.wentToBackground() }

    private fun withoutALock(leave: (Store) -> Unit) = storeTest {
        val s = phone(); val m = guest(s)
        s.lockEnabled = false
        m.start(); advanceTimeBy(4_000); runCurrent()
        leave(s)
        check("not locked", s.locked, false)
        advanceTimeBy(60_000); runCurrent()
        check("every step", guestSteps(), allGuestSteps)
        check("over one connection", connector.opened.size, 1)
        check("then nothing is open", open(), emptyList())
        s.becameActive(); runCurrent()
        check("live again with the app", open(), listOf("203.0.113.1"))
    }

    @Test fun backBeforeItsEndNothingCloses() = storeTest {
        val s = phone(); val m = guest(s)
        m.start(); advanceTimeBy(4_000); runCurrent()
        s.wentToBackground()
        advanceTimeBy(2_000)
        s.becameActive(); runCurrent()          // (the unlock is asked for, and answered)
        check("unlocked, and live over the same connection", s.locked to connector.opened.size, false to 1)
        advanceTimeBy(60_000); runCurrent()
        check("every step", guestSteps(), allGuestSteps)
        check("and the live view goes on", open() to (s.live["Tokyo"]!!.link != ServerLive.Link.Off), listOf("203.0.113.1") to true)
    }

    @Test fun backAndStillLockedItClosesWithTheEnd() = storeTest {
        val s = phone(); val m = guest(s)
        m.start(); advanceTimeBy(4_000); runCurrent()
        s.wentToBackground()
        platform.unlockAnswer = false
        s.becameActive(); runCurrent()
        check("in front, locked", s.inBackground to s.locked, false to true)
        advanceTimeBy(60_000); runCurrent()
        check("every step", guestSteps(), allGuestSteps)
        check("closed with its end", open(), emptyList())
        platform.unlockAnswer = true
        s.unlock(); runCurrent()
        check("live again after the unlock", open(), listOf("203.0.113.1"))
    }

    @Test fun theLastOfTwoChangesClosesThem() = storeTest {
        val s = phone(exported("Tokyo"), exported("Frankfurt", "203.0.113.2"))
        val m = guest(s)
        connector.takes = { if ("vpn-add-client" in it) 12_000L else if ("vpn-rekey" in it) 30_000L else 0L }
        val other = DeviceSheetModel(Sheets(), s, "Frankfurt", "tv", s.live["Frankfurt"]!!)
        m.start(); other.rekey(); advanceTimeBy(4_000); runCurrent()
        s.wentToBackground()
        advanceTimeBy(15_000); runCurrent()
        check("the first is done", guestSteps(), allGuestSteps)
        check("the other one isn't: open", "203.0.113.2" in open(), true)
        advanceTimeBy(20_000); runCurrent()
        check("both done: closed", open(), emptyList())
    }

    /** A computer locks by itself, or is locked, also in the middle of one. */
    @Test fun aComputerThatLocks() = storeTest {
        val s = phone(); val m = guest(s)
        m.start(); advanceTimeBy(4_000); runCurrent()
        s.lockNow()
        check("locked", s.locked, true)
        advanceTimeBy(60_000); runCurrent()
        check("every step", guestSteps(), allGuestSteps)
        check("closed", open(), emptyList())
    }

    /** The way in through one server is made when the app is left; the way out needs a connection of its own, through the first. */
    @Test fun twoServersAreFinishedOverANewConnection() = storeTest {
        val log = mutableListOf<String>()
        var passes = false; var there = false
        connector.respondOn = answer@{ c, command ->
            val w = command.substringAfter("/usr/local/sbin/vpn-relay ", "").replace("'", "").split(" ")
            if (w[0].isEmpty()) return@answer null
            val entry = c.host == "203.0.113.1"
            if (w[0] != "status") log += (if (entry) "Tokyo " else "Frankfurt ") + w[0]
            when (w[0]) {
                "where" -> ok("WHERE\t203.0.113.2\t51820\n")
                "pass" -> { passes = true; ok("PASS\t51900\t203.0.113.1\n") }
                "via" -> { there = true; ok("") }
                else -> ok(if (entry && passes) "RELAY\t51900\t203.0.113.2\t51820\tFrankfurt\nFIRST\tpixel\tFrankfurt\n"
                    else if (!entry && there) "SECOND\tpixel\tTokyo\t203.0.113.1\t51900\t1\t0\n" else "")
            }
        }
        connector.takes = { if ("vpn-relay pass" in it) 20_000L else 0L }
        val s = phone(exported("Tokyo"), exported("Frankfurt", "203.0.113.2", jump = "Tokyo", privateIP = "172.31.0.20"))
        val sheets = Sheets()
        val m = RelayModel(sheets, s, "Tokyo", "pixel", s.live["Tokyo"]!!)
        m.load()
        m.turnOn(send = false)
        advanceTimeBy(5_000); runCurrent()
        s.wentToBackground()
        s.disconnect("Frankfurt")          // (the network took it meanwhile)
        advanceTimeBy(60_000); runCurrent()
        check("all of it", log, listOf("Frankfurt where", "Tokyo pass", "Frankfurt via", "Frankfurt where"))
        check("said so", m.failed to m.isOn, null to true)
        check("not changing any more", s.relayChanging.toList(), emptyList())
        check("closed", open(), emptyList())
    }

    /** New keys: the change gets to its end, and the new profiles are fetched only once the app is open again. */
    @Test fun newProfilesWaitForTheUnlock() = storeTest {
        val s = phone()
        connector.takes = { if ("vpn-rekey" in it) 30_000L else 0L }
        val m = DeviceSheetModel(Sheets(), s, "Tokyo", "tv", s.live["Tokyo"]!!)
        m.rekey(); advanceTimeBy(4_000); runCurrent()
        s.wentToBackground()
        advanceTimeBy(60_000); runCurrent()
        check("and who goes on elsewhere was looked at", asked().any { "vpn-relay status" in it }, true)
        check("no profile fetched under the lock", asked().none { "--device" in it }, true)
        check("no key on the disk", s.profilesDir.listFiles().orEmpty().size, 0)
        check("closed", open(), emptyList())
        check("what it said waits", s.toast?.contains("has new keys"), true)
        s.becameActive(); runCurrent(); advanceTimeBy(2_000); runCurrent()
        check("fetched now", asked().count { "--device" in it }, 1)
        check("done", m.rekeying, false)
        check("and still said", s.toast?.contains("has new keys"), true)
        advanceTimeBy(5_000); runCurrent()
        check("for a while", s.toast, null)
    }

    @Test fun noLiveViewStartsWhileItsAway() = storeTest {
        val s = phone()
        s.lockEnabled = false
        s.wentToBackground()
        s.live["Tokyo"]!!.restart(); runCurrent()
        check("none", open() to s.live["Tokyo"]!!.link, emptyList<String>() to ServerLive.Link.Off)
        s.becameActive(); runCurrent()
        check("with the app", open(), listOf("203.0.113.1"))
    }
}
