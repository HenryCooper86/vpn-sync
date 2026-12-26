package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertFails
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import local.vpnsync.cloud.AWSKey
import local.vpnsync.model.SSHError
import local.vpnsync.model.TwoServers
import local.vpnsync.model.check
import local.vpnsync.model.toolsTooOld

/** Two Servers in a Row on two fake servers and a fake Lightsail: the order of what is sent, what is undone, the ports. */
@OptIn(ExperimentalCoroutinesApi::class)
class RelayTest : StoreTest() {
    /** The way in (Tokyo) and the way out (Frankfurt), keeping what the tools were told. */
    private val log = mutableListOf<String>()
    private var passes: String? = null          // the device the way in passes on
    private var there: String? = null           // and the one the way out has
    /** What a command fails with, and whether it was done all the same. */
    private var fails: Pair<String, Int>? = null

    private fun servers() {
        connector.respondOn = answer@{ c, command ->
            val words = command.substringAfter("/usr/local/sbin/vpn-relay ", "").replace("'", "")
            if (words.isEmpty()) return@answer null
            val entry = c.host == "203.0.113.1"
            log += (if (entry) "Tokyo " else "Frankfurt ") + words
            val w = words.split(" ")
            fails?.let { (what, code) -> if (w[0] == what) return@answer ok("", code, "vpn-relay: no\n") }
            when (w[0]) {
                "where" -> ok("WHERE\t203.0.113.2\t51820\n")
                "pass" -> { passes = w[1]; ok("adding\nPASS\t51900\t203.0.113.1\n") }
                "unpass" -> { passes = null; ok("") }
                "via" -> { there = w[1]; ok("") }
                "unvia" -> { there = null; ok("") }
                else -> ok(
                    if (entry) passes?.let { "RELAY\t51900\t203.0.113.2\t51820\tFrankfurt\nFIRST\t$it\tFrankfurt\n" }.orEmpty()
                    else there?.let { "SECOND\t$it\tTokyo\t203.0.113.1\t51900\t1\t0\n" }.orEmpty(),
                )
            }
        }
    }

    private suspend fun TestScope.both(cloud: Lightsail? = null): Store {
        servers()
        val s = if (cloud == null) store() else Store(demo = false, platform = platform, connector = connector,
            clock = { start.plusMillis(testScheduler.currentTime) }, io = Dispatchers.Main, main = Dispatchers.Main, cloudTransport = cloud).also { made += it }
        cloud?.asked = log
        s.importExported(listOf(exported("Tokyo", region = "ap-northeast-1", instance = "tokyo-1"), exported("Frankfurt", "203.0.113.2")))
        if (cloud != null) s.keychain.setAWS(AWSKey("AKIAEXAMPLE", "secret"))
        return s
    }

    private val way = TwoServers.Way("pixel", "Tokyo", "Frankfurt", TwoServers.State.ok)
    /** The changes only, in order. */
    private fun changes() = log.filterNot { it.endsWith(" status") }

    @Test fun onAndOffInOrder() = storeTest {
        val cloud = Lightsail(); val s = both(cloud)
        val on = s.relayOn("Tokyo", "pixel", "Frankfurt")
        check("on", changes(), listOf("Frankfurt where", "Tokyo pass pixel Frankfurt 203.0.113.2 51820", "open udp 51900",
            "Frankfurt via pixel Tokyo 203.0.113.1 51900", "Frankfurt where"))
        check("the way", on.two.way("pixel"), TwoServers.Way("pixel", "Tokyo", "Frankfurt", TwoServers.State.ok))
        check("said", on.said, "UDP 51900 is open in the Lightsail firewall.")
        log.clear()
        val off = s.relayOff(way)
        check("off", changes(), listOf("Frankfurt unvia pixel", "Tokyo unpass pixel", "close udp 51900"))
        check("no way", off.two.ways, emptyList<TwoServers.Way>())
        check("said", off.said, "UDP 51900 is closed in the Lightsail firewall.")
    }

    @Test fun withoutAProviderThePortIsNamed() = storeTest {
        val s = both()
        check("which", s.relayOn("Tokyo", "pixel", "Frankfurt").said, "Open UDP 51900 in the server's cloud firewall too, if it has one.")
        check("nothing for one it had", s.relayOn("Tokyo", "pixel", "Frankfurt").said, null)
    }

    @Test fun aRefusedViaIsUndone() = storeTest {
        val cloud = Lightsail(); val s = both(cloud)
        fails = "via" to 1
        assertFails { s.relayOn("Tokyo", "pixel", "Frankfurt") }
        check("undone", changes(), listOf("Frankfurt where", "Tokyo pass pixel Frankfurt 203.0.113.2 51820", "open udp 51900",
            "Frankfurt via pixel Tokyo 203.0.113.1 51900", "Tokyo unpass pixel", "close udp 51900"))
    }

    @Test fun oneItHadStays() = storeTest {
        val s = both()
        passes = "pixel"; fails = "via" to 1
        assertFails { s.relayOn("Tokyo", "pixel", "Frankfurt") }
        check("not passed back", log.none { "unpass" in it }, true)
    }

    @Test fun aLostAnswerIsNotAFailure() = storeTest {
        val s = both()
        connector.before = { if ("vpn-relay via" in it) { there = "pixel"; throw SSHError.Timeout } }
        val on = s.relayOn("Tokyo", "pixel", "Frankfurt")
        check("done", on.two.way("pixel")?.state, TwoServers.State.ok)
        check("not undone", log.none { "unpass" in it }, true)
    }

    @Test fun aLostAnswerThatWasNotDone() = storeTest {
        val s = both()
        connector.before = { if ("vpn-relay via" in it) throw SSHError.Timeout }
        assertFails { s.relayOn("Tokyo", "pixel", "Frankfurt") }
        check("undone", log.any { it == "Tokyo unpass pixel" }, true)
    }

    @Test fun aLostOffIsLookedUp() = storeTest {
        val s = both()
        s.relayOn("Tokyo", "pixel", "Frankfurt")
        connector.before = { if ("vpn-relay unpass" in it) { passes = null; throw SSHError.Timeout } }
        check("off", s.relayOff(way).two.ways, emptyList<TwoServers.Way>())
    }

    @Test fun aWayOutLeftOverIsCleared() = storeTest {
        val s = both()
        there = "pixel"          // the way in lists nothing for it any more
        s.relayOff(way)
        check("from the way out", there, null)
        check("asked", log.any { it == "Frankfurt unvia pixel" }, true)
    }

    @Test fun whatStaysOnTheWayOutIsSaid() = storeTest {
        val s = both()
        s.relayOn("Tokyo", "pixel", "Frankfurt")
        fails = "unvia" to 1
        check("refused", s.relayOff(way).said?.startsWith("pixel stays as it is on Frankfurt: remove it there later."), true)
        fails = null
        check("not in the list", s.relayOff(way.copy(exit = "Osaka")).said, "pixel stays as it is on Osaka: remove it there later.")
    }

    @Test fun anOpeningThatFailedIsTriedAgain() = storeTest {
        val cloud = Lightsail(); val s = both(cloud)
        s.relayOn("Tokyo", "pixel", "Frankfurt")
        cloud.rules.clear(); log.clear()          // (as if the provider had refused it)
        s.relayOn("Tokyo", "pixel", "Frankfurt")
        check("opened", cloud.rules.toSet(), setOf("udp 51900"))
    }

    /** The way in calls the way out by another name than this app does: known by its address. */
    @Test fun aServerCalledOtherwiseIsKnownByItsAddress() = storeTest {
        val s = both()
        connector.respondOn = { c, command ->
            if ("vpn-relay status" !in command && "vpn-relay where" !in command) null
            else if ("where" in command) ok("WHERE\t203.0.113.2\t51820\n")
            else if (c.host == "203.0.113.1") ok("RELAY\t51900\t203.0.113.2\t51820\tGermany\nFIRST\tpixel\tGermany\n")
            else ok("SECOND\tpixel\tJapan\t203.0.113.1\t51900\t1\t0\n")
        }
        check("joined", s.twoServers("Tokyo").way("pixel"), way)
    }

    /** The way in (Tokyo) with its record of pixel: a LEFT row after a removal, its FIRST row after new keys. */
    private fun record(here: Boolean = false, fail: String? = null) {
        var left = true
        connector.respondOn = { c, command ->
            val entry = c.host == "203.0.113.1"
            when {
                "vpn-relay" !in command -> null
                fail != null && fail in command -> ok("", 1, "vpn-relay: no\n")
                "vpn-relay status" in command -> if (!entry) ok("") else ok(
                    "RELAY\t51900\t203.0.113.2\t51820\tGermany\nFIRST\tpixel\tGermany\n" + if (left) "LEFT\tpixel\tGermany\t203.0.113.2\n" else "",
                )
                "vpn-relay settled" in command -> { left = false; ok("") }
                "vpn-relay unvia" in command -> ok(if (here) "HERE\tpixel\n" else "")
                else -> null
            }
        }
    }
    private fun sent(tool: String) = connector.opened.flatMap { c -> c.runs.filter { tool in it }.map { c.host + " " + it.substringAfter("/usr/local/sbin/") } }
    private val still = "pixel also comes out of Frankfurt, where its keys still work. Do the same there."

    @Test fun removedOnTheWayOutToo() = storeTest {
        val s = both(); record()
        s.live["Tokyo"]!!.remove(listOf("pixel"))
        check("let go there", sent("vpn-relay unvia"), listOf("203.0.113.2 vpn-relay unvia 'pixel'"))
        check("settled", sent("vpn-relay settled"), listOf("203.0.113.1 vpn-relay settled 'pixel'"))
        check("nothing to add", s.toast?.contains("also comes out"), false)
    }

    @Test fun aLostRemovalIsFollowedByTheRecord() = storeTest {
        val s = both(); record()
        connector.answers["--list"] = ok("DEVICE\tpixel\t1\t0\t0\t0\n")          // (it got half way)
        connector.before = { if ("vpn-remove-client" in it) throw SSHError.Timeout }
        check("failed", s.live["Tokyo"]!!.remove(listOf("pixel")), false)
        check("let go there all the same", sent("vpn-relay unvia"), listOf("203.0.113.2 vpn-relay unvia 'pixel'"))
    }

    @Test fun theRecordStaysWhenItCantBeDone() = storeTest {
        val s = both(); record(fail = "vpn-relay unvia")
        connector.answers["vpn-remove-client"] = ok("", 1, "vpn-remove-client: half done\n")
        s.live["Tokyo"]!!.remove(listOf("pixel"))
        check("both said", listOf(s.toast?.contains("half done"), s.toast?.endsWith(still)), listOf(true, true))
        check("not settled", sent("vpn-relay settled"), emptyList<String>())
    }

    @Test fun oneThatWasThereForItselfStaysAndIsSaid() = storeTest {
        val s = both(); record(here = true)
        check("said", s.followRelayed("Tokyo", listOf("pixel"), rekey = false), still)
        check("not settled", sent("vpn-relay settled"), emptyList<String>())
        check("another device's row isn't ours", s.followRelayed("Tokyo", listOf("mac"), rekey = false), null)
    }

    @Test fun newKeysOnTheWayOutToo() = storeTest {
        val s = both(); record()
        connector.answers["vpn-rekey"] = ok("REKEYED=pixel\n")
        check("done there", s.followRelayed("Tokyo", listOf("pixel"), rekey = true), null)
        check("sent", sent("vpn-rekey"), listOf("203.0.113.2 vpn-rekey 'pixel'"))
        connector.answers["vpn-rekey"] = ok("no last line\n")
        check("not done", s.followRelayed("Tokyo", listOf("pixel"), rekey = true), still)
    }

    @Test fun newKeysThatWerentMadeAreOnlySaid() = storeTest {
        val s = both(); record()
        check("said", s.followRelayed("Tokyo", listOf("pixel"), rekey = true, made = false), still)
        check("nothing done there", sent("vpn-rekey"), emptyList<String>())
    }

    @Test fun aWayInThatDoesntAnswerIsSaid() = storeTest {
        val s = both(); record()
        connector.before = { if ("vpn-relay status" in it) throw SSHError.Timeout }
        check("said", s.followRelayed("Tokyo", listOf("pixel"), rekey = false),
            "Tokyo didn't say whether pixel goes on to another server, where its keys would still work.")
        connector.before = {}
        connector.respondOn = { _, command -> if ("vpn-relay" in command) ok("", 127, "bash: vpn-relay: command not found\n") else null }
        check("old tools have nothing to say", s.followRelayed("Tokyo", listOf("pixel"), rekey = false), null)
    }

    @Test fun aWayInThatIsGoneLeavesTheWayOutToClear() = storeTest {
        val s = both()
        there = "pixel"
        val off = s.relayOff(way.copy(entry = "Japan"))
        check("only the way out is told", changes(), listOf("Frankfurt unvia pixel"))
        check("said", off.said, "Japan isn't in your list of servers.")
    }

    @Test fun oldToolsNameTheirServer() = storeTest {
        val s = both()
        connector.respondOn = { c, command ->
            if ("vpn-relay" !in command) null
            else if (c.host == "203.0.113.2") ok("", 127, "bash: vpn-relay: command not found\n") else ok("")
        }
        val e = assertFails { s.relayOn("Tokyo", "pixel", "Frankfurt") }
        check("which server", e.message, toolsTooOld("Frankfurt"))
    }
}
