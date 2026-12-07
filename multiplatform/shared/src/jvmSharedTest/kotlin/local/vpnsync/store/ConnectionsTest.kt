package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertFailsWith
import kotlin.test.assertSame
import kotlinx.coroutines.async
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.model.SSHError
import local.vpnsync.model.check
import local.vpnsync.ssh.PortMemory

/** One connection per server: the dial race, the remembered port, jumps, reconnecting. */
class ConnectionsTest : StoreTest() {
    @Test fun oneConnectionPerServerReused() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", lastIP = "198.51.100.1")))
        val a = async { s.connection("Tokyo") }
        val b = async { s.connection("Tokyo") }
        assertSame(a.await(), b.await())
        assertSame(a.await(), s.connection("Tokyo"))
        check("one login for all three", connector.dials.size, 1)
        check("the last known IP first", connector.dials[0].host, "198.51.100.1")
        check("as the saved user, with the pin", listOf(connector.dials[0].user, connector.dials[0].hostKey), listOf("ubuntu", TestKeys.hostKey))
        check("sudo before a tool", s.run("Tokyo", "/usr/local/sbin/vpn-usage report").code, 0)
        check("what ran", connector.opened[0].runs.last(), "sudo -n /usr/local/sbin/vpn-usage report")
        check("the port in use", s.portInUse("Tokyo"), 22)
    }

    @Test fun theDialTriesTheNextAddressAndPortTwoAndAHalfSecondsLater() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", lastIP = "198.51.100.1")))
        connector.loginTime = { if (it.host == "198.51.100.1" && it.port == 22) 60_000 else 1_000 }
        val c = async { s.connection("Tokyo") }
        advanceTimeBy(2_400); runCurrent()
        check("one at first", connector.dials.map { "${it.host}:${it.port}" }, listOf("198.51.100.1:22"))
        advanceTimeBy(200); runCurrent()
        check("8447 next (no second port on record)", connector.dials.map { "${it.host}:${it.port}" }, listOf("198.51.100.1:22", "198.51.100.1:8447"))
        val won = c.await()
        check("the second one won", won.port, 8447)
        check("8447 is now the server's second port", s.server("Tokyo")?.altPort, 8447)
        check("and remembered for this network", PortMemory.port(platform.prefs, "Tokyo", "Wi-Fi"), 8447)
    }

    @Test fun theRememberedPortGoesFirst() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", altPort = 8447)))
        PortMemory.set(platform.prefs, 8447, "Tokyo", "Wi-Fi")
        s.connection("Tokyo")
        check("8447 first on this network", connector.dials.map { it.port }, listOf(8447))
        s.disconnect("Tokyo")
        platform.network = "cellular"
        s.connection("Tokyo")
        check("the normal port first on another", connector.dials.map { it.port }, listOf(8447, 22))
    }

    @Test fun aBlockedLookingConnectionMakesTheOtherPortFirst() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", altPort = 8447)))
        val c = s.connection("Tokyo") as FakeConnection
        check("normal port", c.port, 22)
        c.silent = true
        s.lost("Tokyo", c)
        check("closed", c.closed, true)
        check("the other port next time on this network", PortMemory.port(platform.prefs, "Tokyo", "Wi-Fi"), 8447)
        check("and it's used", s.connection("Tokyo").port, 8447)
    }

    @Test fun aRefusedHostKeyStopsAtOnce() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", lastIP = "198.51.100.1")))
        connector.refuse = { SSHError.HostKeyMismatch }
        assertFailsWith<SSHError.HostKeyMismatch> { s.connection("Tokyo") }
        check("no other address or port tried", connector.dials.size, 1)
    }

    @Test fun throughTheJumpServer() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo"), exported("Oregon", host = "203.0.113.2", jump = "Tokyo", privateIP = "172.31.0.20")))
        val c = s.connection("Oregon") as FakeConnection
        check("the jump server first, then the private address through it", connector.dials.map { "${it.host}:${it.port} ${it.through?.host}" },
            listOf("203.0.113.1:22 null", "172.31.0.20:22 203.0.113.1"))
        assertSame<ServerConnection?>(s.connection("Tokyo"), c.jump)
        check("no port of its own", s.portInUse("Oregon"), null)
        // the jump server's connection died: the next one goes through a new one
        c.jump!!.drop()
        val again = s.connection("Oregon") as FakeConnection
        check("a new jump", again.jump !== c.jump && again.jump!!.isActive, true)
    }

    @Test fun aJumpThatDoesntAnswerFallsBackToTheServerItself() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo"), exported("Oregon", host = "203.0.113.2", jump = "Tokyo", privateIP = "172.31.0.20")))
        connector.refuse = { if (it.host == "203.0.113.1") SSHError.Timeout else null }
        val c = s.connection("Oregon") as FakeConnection
        check("directly", listOf(c.host, c.jump), listOf("203.0.113.2", null))
    }

    @Test fun aCommandThatNeverWentOutIsSentAgainOnANewConnection() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val first = s.connection("Tokyo") as FakeConnection
        first.closed = true          // gone without anyone noticing yet
        connector.answers["vpn-usage"] = ok("USAGEAT\t1\t2026-12-07\n")
        check("it ran", s.run("Tokyo", "/usr/local/sbin/vpn-usage report").text, "USAGEAT\t1\t2026-12-07\n")
        check("on a new connection", connector.opened.size, 2)
        check("root needs no sudo", Store(platform = platform, connector = connector).let { st -> st.end(); st.sudo("x") }, "sudo -n ")
    }

    @Test fun lockedMeansNoConnection() = storeTest {
        platform.prefs.setBool("lockEnabled", true)
        platform.secrets.set("key.Tokyo", TestKeys.clientPEM)
        platform.prefs.setString("servers", """[{"name":"Tokyo","host":"203.0.113.1","user":"ubuntu","port":22,"hostKey":"${TestKeys.hostKey}"}]""")
        val s = store()
        check("locked at start", s.locked, true)
        assertFailsWith<SSHError.Closed> { s.connection("Tokyo") }
        platform.unlockAnswer = false
        s.becameActive(); runCurrent()
        check("still locked when the user cancels", s.locked, true)
        platform.unlockAnswer = true
        s.unlock(); runCurrent()
        check("unlocked", s.locked, false)
        check("and live", s.live["Tokyo"]!!.link != ServerLive.Link.Off, true)
        s.wentToBackground()
        check("locked again in the background", s.locked, true)
        check("and nothing open", s.portInUse("Tokyo"), null)
    }
}
