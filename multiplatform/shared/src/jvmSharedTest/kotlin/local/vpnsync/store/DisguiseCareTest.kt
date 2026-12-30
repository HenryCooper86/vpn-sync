package local.vpnsync.store

import kotlin.test.Test
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.test.TestScope
import local.vpnsync.cloud.AWSKey
import local.vpnsync.link.FakeEngine
import local.vpnsync.link.LinkEngine
import local.vpnsync.link.LinkType
import local.vpnsync.link.ThisDevice
import local.vpnsync.link.TOKYO
import local.vpnsync.link.profile
import local.vpnsync.model.CommandResult
import local.vpnsync.model.SSHError
import local.vpnsync.model.ServerHome
import local.vpnsync.model.check
import local.vpnsync.model.toolsTooOld

/** Stronger Disguise and Reach Home's port on a fake server and a fake Lightsail: what is sent, and what its firewall is told. */
@OptIn(ExperimentalCoroutinesApi::class)
class DisguiseCareTest : StoreTest() {
    private fun asked(tool: String) = connector.opened.flatMap { it.runs }.filter { tool in it }.map { it.substringAfter("/usr/local/sbin/") }
    private suspend fun TestScope.tokyo(): Store = store().also { it.importExported(listOf(exported("Tokyo"))) }
    private suspend fun TestScope.onLightsail(cloud: Lightsail): Store {
        val s = Store(demo = false, platform = platform, connector = connector, clock = { start.plusMillis(testScheduler.currentTime) },
            io = Dispatchers.Main, main = Dispatchers.Main, cloudTransport = cloud).also { made += it }
        s.importExported(listOf(exported("Tokyo", region = "ap-northeast-1", instance = "tokyo-1")))
        s.keychain.setAWS(AWSKey("AKIAEXAMPLE", "secret"))
        return s
    }

    private fun said(port: String, stronger: Boolean) =
        "STRONG\t$port\nDEVICE\tpixel\t${if (stronger) "stronger" else "standard"}\t0\t0\t0\n"

    @Test fun changedWithoutAProvider() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-addon strong status"] = ok(said("off", false))
        connector.answers["vpn-addon strong use"] = ok("installing\n" + said("51831", true))
        connector.answers["vpn-addon strong not"] = ok(said("off", false))
        care.loadDisguise("Tokyo", s)
        check("read", care.disguise?.stronger, 0)
        care.changeDisguise("pixel", true, "Tokyo", s)
        check("sent", asked("vpn-addon"), listOf("vpn-addon strong status", "vpn-addon strong use 'pixel'"))
        check("changed", listOf(care.disguise?.stronger, care.disguiseBusy, care.disguiseFailed), listOf(1, null, null))
        check("which port to allow", care.disguiseSaid, "Open UDP 51831 in the server's cloud firewall too, if it has one.")
        care.changeDisguise("pixel", false, "Tokyo", s)
        check("back", asked("vpn-addon").last(), "vpn-addon strong not 'pixel'")
        check("nothing to say when a port goes", care.disguiseSaid, null)
    }

    @Test fun changedAtTheProvider() = storeTest {
        val cloud = Lightsail(); val s = onLightsail(cloud); val care = ServerCare()
        connector.answers["vpn-addon strong status"] = ok(said("off", false))
        connector.answers["vpn-addon strong use"] = ok(said("51831", true))
        connector.answers["vpn-addon strong not"] = ok(said("off", false))
        care.loadDisguise("Tokyo", s)
        care.changeDisguise("pixel", true, "Tokyo", s)
        check("opened", cloud.asked, listOf("open udp 51831"))
        check("said", care.disguiseSaid, "UDP 51831 is open in the Lightsail firewall.")
        care.changeDisguise("pixel", false, "Tokyo", s)
        check("closed", cloud.asked.last(), "close udp 51831")
        check("said", care.disguiseSaid, "UDP 51831 is closed in the Lightsail firewall.")
    }

    @Test fun aLostAnswerIsLookedUp() = storeTest {
        val s = tokyo(); val care = ServerCare()
        var now = said("off", false)
        connector.respond = { c, _ -> if ("vpn-addon strong status" in c) ok(now) else null }
        care.loadDisguise("Tokyo", s)
        connector.before = { if ("vpn-addon strong use" in it) { now = said("51831", true); throw SSHError.Timeout } }
        care.changeDisguise("pixel", true, "Tokyo", s)
        check("done all the same", listOf(care.disguise?.stronger, care.disguiseFailed), listOf(1, null))
        check("and its port said", care.disguiseSaid?.contains("UDP 51831"), true)
    }

    private val two = "STRONG\t51831\told\nDEVICE\tpixel\tstronger\t0\t1700000000\t1690000000\n"
    private val three = "STRONG\t51831\nDEVICE\tpixel\tstronger\t0\t0\t1700000000\n"

    @Test fun renewed() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-addon strong status"] = ok(two)
        connector.answers["vpn-addon strong renew"] = ok(three)
        care.loadDisguise("Tokyo", s)
        check("an old one", listOf(care.disguise?.renewable, care.disguise?.pending?.size), listOf(true, 0))
        care.renewDisguise("Tokyo", s)
        check("sent", asked("vpn-addon"), listOf("vpn-addon strong status", "vpn-addon strong renew"))
        check("new, and its device waits for its profile", listOf(care.disguise?.renewable, care.disguise?.pending?.map { it.name }), listOf(false, listOf("pixel")))
        check("nothing else to say", listOf(care.disguiseBusy, care.disguiseFailed, care.disguiseSaid), listOf(null, null, null))
    }

    @Test fun aRenewalWhoseAnswerWasLost() = storeTest {
        val s = tokyo(); val care = ServerCare()
        var now = two
        connector.respond = { c, _ -> if ("vpn-addon strong status" in c) ok(now) else null }
        care.loadDisguise("Tokyo", s)
        connector.before = { if ("vpn-addon strong renew" in it) throw SSHError.Timeout }
        care.renewDisguise("Tokyo", s)
        check("not done", listOf(care.disguise?.old, care.disguiseFailed, care.disguiseBusy), listOf(true, "The server didn't answer in time.", null))
        connector.before = { if ("vpn-addon strong renew" in it) { now = three; throw SSHError.Timeout } }
        care.renewDisguise("Tokyo", s)
        check("done all the same", listOf(care.disguise?.old, care.disguiseFailed), listOf(false, null))
    }

    @Test fun aRefusedRenewal() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-addon strong status"] = ok(two)
        connector.answers["vpn-addon strong renew"] = ok("", 1, "vpn-addon: AmneziaWG's stronger disguise is as it was\n")
        care.loadDisguise("Tokyo", s)
        care.renewDisguise("Tokyo", s)
        check("why", listOf(care.disguiseFailed, care.disguise?.old), listOf("AmneziaWG's stronger disguise is as it was", true))
    }

    @Test fun saysWhyNot() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-addon strong"] = ok("", 66, "vpn-addon: AmneziaWG isn't installed\n")
        care.loadDisguise("Tokyo", s)
        check("none here", care.disguiseMissing to care.disguiseNote,
            true to "This is part of AmneziaWG, WireGuard that's harder to recognise. Install it on Tokyo first.")
        connector.answers["vpn-addon strong"] = ok("", 64, "usage: vpn-addon list | status\n")
        care.loadDisguise("Tokyo", s)
        check("old tools", listOf(care.disguiseNeedsTools, care.disguiseMissing, care.disguiseNote), listOf(true, false, toolsTooOld("Tokyo")))
        connector.answers["vpn-addon strong"] = ok(said("off", false))
        care.loadDisguise("Tokyo", s)
        connector.answers["vpn-addon strong"] = ok("", 1, "vpn-addon: AmneziaWG's stronger disguise is as it was\n")
        connector.respond = { c, _ -> if ("strong status" in c) ok(said("off", false)) else null }
        care.changeDisguise("pixel", true, "Tokyo", s)
        check("refused", care.disguiseFailed, "AmneziaWG's stronger disguise is as it was")
        check("and no port", care.disguiseSaid, null)
    }

    /** This phone connects with AmneziaWG: a change to its disguise goes the way a change of keys does. */
    @Test fun thisDeviceGetsItsProfileAfterAChange() = storeTest {
        val s = tokyo(); val care = ServerCare()
        val engine = FakeEngine { start.toEpochMilli() + testScheduler.currentTime }
        val t = ThisDevice(platform.prefs, platform.secrets, object : LinkEngine by engine {
            override val types = setOf(LinkType.WireGuard, LinkType.AmneziaWG)
        }, backgroundScope)
        s.thisDevice = t
        var fetched = 0
        val conf = profile(TOKYO).replace("Address", "Jc = 4\nAddress")
        connector.respond = { c, _ ->
            if ("vpn-export-profiles --device" !in c) null else {
                fetched++
                CommandResult(0, entry("Links/amneziawg/pixel.conf", conf) + ByteArray(1024), "")
            }
        }
        connector.answers["vpn-addon strong status"] = ok(said("off", false))
        connector.answers["vpn-addon strong use"] = ok(said("51831", true))
        t.setUp(s, "Tokyo", "pixel"); care.loadDisguise("Tokyo", s)
        care.changeDisguise("tv", true, "Tokyo", s)
        check("another's", fetched, 1)
        care.changeDisguise("pixel", true, "Tokyo", s)
        check("its own", fetched, 2)
        connector.answers["vpn-addon strong use"] = ok("", 1, "vpn-addon: no\n")
        connector.answers["vpn-addon strong status"] = ok(said("off", false))
        care.loadDisguise("Tokyo", s)
        care.changeDisguise("pixel", true, "Tokyo", s)
        check("refused: nothing to fetch", fetched to (care.disguiseFailed != null), 2 to true)
    }

    private fun entry(name: String, body: String): ByteArray {
        val h = ByteArray(512)
        fun put(s: String, at: Int) { s.toByteArray().forEachIndexed { i, b -> h[at + i] = b } }
        put(name, 0); put("%011o".format(body.length), 124); put("0", 156); put("ustar", 257)
        return h + body.toByteArray() + ByteArray((512 - body.length % 512) % 512)
    }

    private val waiting = "HOME\twaiting\tlinux\t-\t192.168.1.0/24\t0\t-\n"
    private val off = "HOME\toff\t-\t-\t-\t0\t-\n"
    private val ports = "PORT\twireguard\tudp\t51820\nPORT\thome\tudp\t51822\n"

    @Test fun homesPortIsOpenedAndClosed() = storeTest {
        val cloud = Lightsail(); val s = onLightsail(cloud); val care = ServerCare()
        connector.answers["vpn-status"] = ok(ports)
        connector.answers["vpn-home status"] = ok(off)
        connector.answers["vpn-home setup"] = ok("echo abc | sudo bash\n$waiting")
        connector.answers["vpn-home off"] = ok(off)
        care.loadHome("Tokyo", s)
        check("the command", care.setUpHome(ServerHome.Way.linux, "", "Tokyo", s), "echo abc | sudo bash")
        check("opened", cloud.asked, listOf("open udp 51822"))
        check("said", care.homeSaid, "UDP 51822 is open in the Lightsail firewall.")
        care.changeHome("off", listOf("off"), "Tokyo", s)
        check("closed", cloud.asked.last(), "close udp 51822")
        check("said", care.homeSaid, "UDP 51822 is closed in the Lightsail firewall.")
        check("done", care.homeBusy, null)
    }

    @Test fun homesPortWithoutAProvider() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-status"] = ok(ports)
        connector.answers["vpn-home status"] = ok(off)
        connector.answers["vpn-home setup"] = ok("echo abc | sudo bash\n$waiting")
        care.loadHome("Tokyo", s)
        care.setUpHome(ServerHome.Way.linux, "", "Tokyo", s)
        check("which port to allow", care.homeSaid, "Open UDP 51822 in the server's cloud firewall too, if it has one.")
        care.forgetSaid()
        connector.answers["vpn-status"] = ok("", 1)
        care.setUpHome(ServerHome.Way.linux, "", "Tokyo", s)
        check("when the port can't be told", care.homeSaid?.startsWith("Allow Reach Home's UDP port"), true)
    }

    @Test fun aRefusedSetUpOpensNothing() = storeTest {
        val cloud = Lightsail(); val s = onLightsail(cloud); val care = ServerCare()
        connector.answers["vpn-status"] = ok(ports)
        connector.answers["vpn-home status"] = ok(off)
        connector.answers["vpn-home setup"] = ok("", 1, "vpn-home: no\n")
        care.loadHome("Tokyo", s)
        care.setUpHome(ServerHome.Way.linux, "", "Tokyo", s)
        check("nothing", cloud.asked to care.homeSaid, emptyList<String>() to null)
    }
}
