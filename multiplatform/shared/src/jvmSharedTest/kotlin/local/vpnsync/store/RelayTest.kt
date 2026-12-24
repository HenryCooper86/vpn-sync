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
        val off = s.relayOff("Tokyo", "pixel")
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
        check("off", s.relayOff("Tokyo", "pixel").two.ways, emptyList<TwoServers.Way>())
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
