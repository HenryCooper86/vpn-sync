package local.vpnsync.store

import kotlin.test.Test
import kotlinx.coroutines.async
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.model.SSHError
import local.vpnsync.model.ServerHome
import local.vpnsync.model.check
import local.vpnsync.model.toolsTooOld

/** Reach Home on a fake server: what is sent, refusals, a lost answer, old tools. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class HomeCareTest : StoreTest() {
    private fun asked() = connector.opened.flatMap { it.runs }.filter { "vpn-home" in it }
    private suspend fun kotlinx.coroutines.test.TestScope.tokyo(): Store = store().also { it.importExported(listOf(exported("Tokyo"))) }
    private fun home(nas: String = "off", name: String = "nas", who: String = "") =
        "HOME\ton\tlinux\tpi\t192.168.1.0/24\t1765000000\t-\n$who" + "HOMEDEV\t192.168.1.20\tfiles\t$name\t-\t10.80.77.10\t$nas\n"
    private val off = "HOME\toff\t-\t-\t-\t0\t-\n"
    private fun ServerCare.share(on: Boolean) = home!!.things[0].on == on
    private suspend fun ServerCare.turn(on: Boolean, s: Store) = changeHome(
        "192.168.1.20", ServerHome.shareWords("192.168.1.20", on), "Tokyo", s,
        at = { it.with("192.168.1.20", on) }, done = { h -> h.things.any { it.on == on } },
    )

    @Test fun readAndChanged() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-home status"] = ok(home())
        care.loadHome("Tokyo", s)
        check("read", care.home?.state, ServerHome.State.on)
        check("the command", asked().last(), "sudo -n /usr/local/sbin/vpn-home status")
        connector.answers["vpn-home share"] = ok(home("on"))
        connector.takes = { if ("vpn-home share" in it) 5_000L else 0L }
        val job = async { care.turn(true, s) }
        runCurrent()
        check("moved at once", care.share(true) to care.homeBusy, true to "192.168.1.20")
        care.turn(false, s)
        care.loadHome("Tokyo", s)
        care.pollHome("Tokyo", s)
        check("the others wait", asked().size, 2)
        advanceTimeBy(6_000); runCurrent(); job.await()
        check("done", listOf(care.homeBusy, care.homeFailed), listOf(null, null))
        check("sent", asked().last(), "sudo -n /usr/local/sbin/vpn-home share '192.168.1.20' on")
        connector.answers["vpn-home who"] = ok(home("on", who = "HOMEWHO\t@Alex\n"))
        care.changeHome("who", ServerHome.whoWords(listOf("@Alex", "pixel-8")), "Tokyo", s)
        check("who", asked().last(), "sudo -n /usr/local/sbin/vpn-home who '@Alex' 'pixel-8'")
        connector.answers["vpn-home scan"] = ok(home("on"))
        care.changeHome("scan", listOf("scan"), "Tokyo", s, timeout = 180)
        check("scan", asked().last(), "sudo -n /usr/local/sbin/vpn-home scan")
        connector.answers["vpn-home off"] = ok(off)
        care.changeHome("off", listOf("off"), "Tokyo", s)
        check("off", care.home?.state, ServerHome.State.off)
    }

    @Test fun aRefusalGoesBackAndSaysWhy() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-home status"] = ok(home())
        care.loadHome("Tokyo", s)
        connector.answers["vpn-home share"] = ok("", 65, "vpn-home: files is another one's name\n")
        care.turn(true, s)
        check("back", care.share(false), true)
        check("why", care.homeFailed, "Something else at home has that name.")
        check("read again", asked().last(), "sudo -n /usr/local/sbin/vpn-home status")
        connector.answers["vpn-home scan"] = ok("", 69, "vpn-home: home isn't connected now\n")
        care.changeHome("scan", listOf("scan"), "Tokyo", s)
        check("not connected", care.homeFailed, "Home isn't connected right now, so nothing could be looked up there.")
        connector.answers["vpn-home off"] = ok("", 75, "vpn-home: busy, try again\n")
        care.changeHome("off", listOf("off"), "Tokyo", s)
        check("in the server's words", care.homeFailed, "busy, try again")
        val before = asked().size
        care.changeHome("who", null, "Tokyo", s)
        check("nothing to send", asked().size, before)
    }

    @Test fun aLostAnswerIsLookedUp() = storeTest {
        val s = tokyo(); val care = ServerCare()
        var shared = "off"
        connector.respond = { c, _ -> if ("vpn-home status" in c) ok(home(shared)) else null }
        care.loadHome("Tokyo", s)
        connector.before = { if ("vpn-home share" in it) { shared = "on"; throw SSHError.Timeout } }
        care.turn(true, s)
        check("it was done", care.share(true) to care.homeFailed, true to null)
        connector.before = { if ("vpn-home share" in it) throw SSHError.Timeout }
        care.turn(false, s)
        check("it wasn't", care.share(true), true)
        check("said", care.homeFailed != null, true)
    }

    @Test fun settingUp() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-home status"] = ok(off)
        care.loadHome("Tokyo", s)
        val waiting = "HOME\twaiting\tlinux\t-\t-\t0\t-\n"
        connector.answers["vpn-home setup linux"] = ok("echo abc | base64 -d | gunzip | sudo bash\n$waiting")
        check("the command", care.setUpHome(ServerHome.Way.linux, "", "Tokyo", s), "echo abc | base64 -d | gunzip | sudo bash")
        check("waiting", care.home?.state, ServerHome.State.waiting)
        check("sent", asked().last(), "sudo -n /usr/local/sbin/vpn-home setup linux")
        connector.answers["vpn-home code"] = ok("echo abc | sudo bash\n")
        connector.answers["vpn-home code"] = ok("echo abc | sudo bash\n$waiting")
        check("asked again", care.homeCode("Tokyo", s), "echo abc | sudo bash")
        connector.answers["vpn-home setup router"] = ok("[Interface]\nA = 1\nHOME\twaiting\trouter\t-\t192.168.1.0/24\t0\t-\n")
        check("router", care.setUpHome(ServerHome.Way.router, "192.168.1.0/24", "Tokyo", s), "[Interface]\nA = 1")
        check("with its network", asked().last(), "sudo -n /usr/local/sbin/vpn-home setup router --lan '192.168.1.0/24'")
        val before = asked().size
        check("not a network, a Mac", listOf(care.setUpHome(ServerHome.Way.router, "1.2.3.0/24", "Tokyo", s), care.setUpHome(ServerHome.Way.mac, "", "Tokyo", s)), listOf(null, null))
        check("nothing sent", asked().size, before)
        connector.answers["vpn-home setup linux"] = ok("", 65, "vpn-home: this server's system has no WireGuard of its own\n")
        check("refused", care.setUpHome(ServerHome.Way.linux, "", "Tokyo", s), null)
        check("why", care.homeFailed, "This server's system can't do it: it has no WireGuard of its own.")
    }

    @Test fun oldTools() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-home"] = ok("", 127, "sudo: /usr/local/sbin/vpn-home: command not found")
        care.loadHome("Tokyo", s)
        check("too old", listOf(care.home, care.homeNote, care.homeNeedsTools), listOf(null, toolsTooOld("Tokyo"), true))
    }
}
