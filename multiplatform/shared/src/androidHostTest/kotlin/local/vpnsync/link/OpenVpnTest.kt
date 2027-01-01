package local.vpnsync.link

import android.net.NetworkCapabilities
import java.lang.reflect.Modifier
import java.net.InetAddress
import java.net.UnknownHostException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import local.vpnsync.Strings

/** OpenVPN's connection beside Android and its library: the tun, what the library says, and the profile it's given. */
@OptIn(ExperimentalCoroutinesApi::class)
class OpenVpnTest {
    private val everyone = LinkProfile.Apps(emptyList(), emptyList())
    private fun net(s: String) = TunSpec.Net(InetAddress.getByName(s.substringBefore('/')), s.substringAfter('/').toInt())
    private fun tun(
        addresses: List<String> = listOf("10.8.0.2/24"), routes: List<String> = listOf("0.0.0.0/0"), dns: List<String> = listOf("1.1.1.1", "1.0.0.1"),
        search: List<String> = emptyList(), mtu: Int = 1500, ipv6: Boolean = false, besides: Boolean = false,
    ) = OpenVpnNative.Tun(addresses.toTypedArray(), routes.toTypedArray(), dns.toTypedArray(), search.toTypedArray(), mtu, ipv6, besides)
    private val TunSpec.names get() = dns.map { it.hostAddress }

    // ---- the tun

    @Test fun theTunIsWhatTheServerSays() {
        val apps = LinkProfile.Apps(listOf("me", "org.a"), emptyList())
        assertEquals(
            TunSpec(listOf(net("10.8.0.2/24")), listOf(net("0.0.0.0/0")), listOf("1.1.1.1", "1.0.0.1").map { InetAddress.getByName(it) }, listOf("home.example"), 1420, apps, besides = false),
            TunSpec.of(tun(search = listOf("home.example"), mtu = 1420), apps),
        )
    }

    @Test fun aServerWithoutIpv6HasNothingOfItInTheTun() {
        // (one name server, one route or one address would undo Android's own block; and [besides] allows it)
        for (dns in listOf(listOf("1.1.1.1"), emptyList())) {
            val t = TunSpec.of(tun(dns = dns), everyone)
            assertTrue((t.addresses.map { it.address } + t.routes.map { it.address } + t.dns).none { it is java.net.Inet6Address })
            assertFalse(t.besides)
        }
    }

    @Test fun aServerWithIpv6HasItsOwn() {
        val t = TunSpec.of(tun(listOf("10.8.0.2/24", "fd00:8::2/64"), listOf("0.0.0.0/0", "::/0"), listOf("1.1.1.1", "2606:4700:4700::1111"), ipv6 = true), everyone)
        assertEquals(listOf(net("10.8.0.2/24"), net("fd00:8::2/64")), t.addresses)
        assertEquals(listOf(net("0.0.0.0/0"), net("::/0")), t.routes)
        assertEquals(2, t.dns.size)
        assertFalse(t.besides)
    }

    @Test fun withoutANameServerOneIsAdded() {
        assertEquals(listOf("1.1.1.1", "8.8.8.8"), TunSpec.of(tun(dns = emptyList()), everyone).names)
        // (one that the tun has an address to ask from)
        assertEquals(listOf("1.1.1.1", "8.8.8.8"), TunSpec.of(tun(listOf("10.8.0.2/24", "fd00:8::2/64"), dns = emptyList(), ipv6 = true), everyone).names)
        assertTrue(TunSpec.of(tun(listOf("fd00:8::2/64"), listOf("::/0"), emptyList(), ipv6 = true), everyone).dns.all { it is java.net.Inet6Address })
        assertEquals(listOf("9.9.9.9"), TunSpec.of(tun(dns = listOf("9.9.9.9")), everyone).names)
    }

    @Test fun aVpnForAFewNetworksLetsTheRestPast() {
        val t = TunSpec.of(tun(routes = listOf("192.168.77.0/24"), besides = true), everyone)
        assertTrue(t.besides); assertEquals(listOf(net("192.168.77.0/24")), t.routes)
    }

    @Test fun aNameIsNotLookedUpForTheTun() {
        for (bad in listOf(tun(dns = listOf("dns.example.org")), tun(addresses = listOf("home/24")), tun(routes = listOf("0.0.0.0"))))
            assertFailsWith<IllegalArgumentException> { TunSpec.of(bad, everyone) }
    }

    @Test fun untilThenEverythingLeadsNowhere() {
        val t = TunSpec.meanwhile(LinkProfile.Apps(emptyList(), listOf("org.a")))
        assertEquals(listOf(net("0.0.0.0/0")), t.routes); assertFalse(t.besides); assertEquals(listOf("org.a"), t.apps.except)
        assertTrue((t.addresses.map { it.address } + t.dns).none { it is java.net.Inet6Address })
        assertEquals(everyone, TunSpec.meanwhile(null).apps)
    }

    // ---- what the library asks and says

    private class Fx(patience: Long = 27_000, hold: Boolean = false) {
        var awake = 1_000L
        /** The tuns that this app has a number of: the first one, then its second number of the server's. */
        val open = mutableListOf<Int>()
        /** What Android was asked for, and in what order that and the closing came. */
        val made = mutableListOf<TunSpec>()
        val log = mutableListOf<String>()
        /** The one that Android has: each that it makes takes the place of the one before, whatever becomes of its numbers. null: everything goes outside. */
        var now: Int? = 1
        private fun left(n: Int) { if (now == n && n !in open) now = null }
        var number: Int? = 70
        /** Runs while Android makes a tun. */
        var meanwhile: () -> Unit = {}
        /** Android has no second number to give. */
        var full = false
        private fun own(n: Int): OwnTun = object : OwnTun {
            init { open += n }
            // (from then on the library has it)
            override fun detach(): Int { open -= n; return n }
            override fun again(): OwnTun { if (full) throw java.io.IOException(); return own(n) }
            override fun close() { if (open.remove(n)) { log += "closed $n"; left(n) } }
        }
        // (as TunnelService does it)
        private fun make(spec: TunSpec, still: () -> Boolean): OwnTun? {
            if (!still()) return null
            made += spec; log += "tun"
            meanwhile()
            val t = number?.let(::own) ?: return null
            now = number
            if (still()) return t
            t.close(); return null
        }
        val link = OpenVpnLink(patience, own(1), Takes(TunSpec.meanwhile(null)) { 1 }, LinkProfile.Apps(listOf("me"), emptyList()), hold, keepOut = { it != 13 }, make = ::make, awake = { awake }, number = { 1 })
        /** What the library's stats gives. */
        var code = 0
        var figures = longArrayOf(0, 0, 0)
        fun stats(): Pair<Int, List<Long>> {
            val into = longArrayOf(-1, -1, -1)
            return link.stats(into) { if (code == 0) figures.copyInto(it); code } to into.toList()
        }
        fun connected() { assertEquals(70, link.establish(tun)); link.event(OpenVpnNative.CONNECTED); log.clear(); made.clear() }
        private val tun = OpenVpnNative.Tun(arrayOf("10.8.0.2/24"), arrayOf("0.0.0.0/0"), arrayOf("1.1.1.1"), emptyArray(), 1500, false, false)
    }

    @Test fun theFirstTunGoesOnlyOnceTheServersIsThere() {
        val f = Fx()
        assertTrue(f.link.protect(5)); assertFalse(f.link.protect(13))
        f.number = null
        assertEquals(-1, f.link.establish(tun())); assertEquals(listOf(1), f.open)          // (Android didn't let it: nothing gets out all the same)
        f.number = 70; f.log.clear()
        assertEquals(70, f.link.establish(tun())); assertEquals(listOf("tun", "closed 1"), f.log); assertEquals(listOf(70), f.open)
        assertEquals(listOf("me"), f.made.last().apps.only)
    }

    @Test fun theServerCanSayOtherwiseLater() {
        val f = Fx(); f.connected()
        f.link.event(OpenVpnNative.RECONNECTING)
        f.number = 71
        assertEquals(71, f.link.establish(tun(listOf("10.9.0.2/24"), dns = listOf("9.9.9.9"))))
        assertEquals(listOf(net("10.9.0.2/24")), f.made.single().addresses); assertEquals(listOf("9.9.9.9"), f.made.single().names)
        assertEquals(listOf("tun", "closed 70"), f.log); assertEquals(listOf(71), f.open)          // (the new one is there first)
        f.link.event(OpenVpnNative.CONNECTED); assertNull(f.link.over); assertFalse(f.link.holds)
    }

    @Test fun onceItIsStoppedNoTunIsMade() {
        val f = Fx()
        assertEquals(0, f.link.stop { assertEquals(-1, f.link.establish(tun())); 0 })
        assertTrue(f.made.isEmpty()); assertTrue(f.open.isEmpty())
        assertEquals(-1, f.link.establish(tun())); assertTrue(f.made.isEmpty())
    }

    @Test fun aTunThatComesAfterTheStopIsGoneAtOnce() {
        val f = Fx()
        f.meanwhile = { assertEquals(-15, f.link.stop { -15 }) }          // (Android keeps it waiting, and the person presses Disconnect)
        assertEquals(-1, f.link.establish(tun())); assertTrue(f.open.isEmpty()); assertTrue("closed 70" in f.log)
        // the same while the connection has one already
        val g = Fx(); g.connected()
        g.number = 71; g.meanwhile = { g.link.stop { -15 } }
        assertEquals(-1, g.link.establish(tun())); assertTrue(g.open.isEmpty())
    }

    // ---- it ends for good

    @Test fun afterItWasUpNothingGetsOutWhenItEndsForGood() {
        for (code in listOf(-1, -4, -10, -11, -12, -13, -14)) {
            val f = Fx(); f.figures = longArrayOf(7, 8, 9); f.connected(); f.stats()
            // (another way there first, as over TCP)
            f.link.event(OpenVpnNative.RECONNECTING); f.link.event(code)
            // (Android is asked for nothing: another tun in its place would let something out while they change over)
            assertTrue(f.log.isEmpty()); assertEquals(listOf(70), f.open)
            assertTrue(f.link.holds); assertEquals(code, f.link.over)
            assertEquals(0 to listOf(7L, 8L, 0L), f.stats())                                     // (there still, and no answer)
            f.code = Native.NONE; assertEquals(0, f.stats().first)
            assertEquals(0, f.link.stop { assertEquals(listOf(70), f.open); 0 }); assertTrue(f.open.isEmpty()); assertFalse(f.link.holds)
        }
    }

    @Test fun aFirstConnectionThatFailsForGoodIsJustOver() {
        val f = Fx(); f.link.event(OpenVpnNative.RECONNECTING); f.link.event(-10)
        assertTrue(f.made.isEmpty()); assertFalse(f.link.holds); assertEquals(Native.ENDED, f.stats().first)
        assertEquals(listOf(1), f.open)                                                          // (until it's taken down)
    }

    @Test fun oneThatWasUpBeforeTheAppWasEndedIsNoFirstOne() {
        val f = Fx(hold = true); f.link.event(-11)
        assertTrue(f.made.isEmpty()); assertEquals(listOf(1), f.open)                            // (the first one stays)
        assertTrue(f.link.holds); assertEquals(0, f.stats().first)
        // with the server's own tun there already
        val g = Fx(hold = true); g.link.establish(tun()); g.log.clear(); g.link.event(-14)
        assertTrue(g.log.isEmpty()); assertEquals(listOf(70), g.open); assertTrue(g.link.holds)
    }

    @Test fun whereAndroidMakesNoTunTheOneBeforeStays() {
        // (the server says otherwise, Android doesn't let it, and the library gives up)
        val f = Fx(); f.connected(); f.number = null
        assertEquals(-1, f.link.establish(tun())); assertEquals(listOf(70), f.open)
        f.link.event(-4); assertTrue(f.link.holds); assertEquals(listOf(70), f.open)
        val g = Fx(); g.connected(); g.meanwhile = { throw SecurityException() }
        assertFailsWith<SecurityException> { g.link.establish(tun()) }                          // (the library drops it)
        g.link.event(-4); assertTrue(g.link.holds); assertEquals(listOf(70), g.open)
        // no second number of the new one: Android has it in the place of the one before all the same, so that is the one to keep
        val h = Fx(); h.connected(); h.number = 71; h.full = true
        assertEquals(-1, h.link.establish(tun())); assertEquals(listOf(71), h.open); assertEquals(71, h.now)
        h.link.event(-4); assertTrue(h.link.holds); assertEquals(71, h.now)
        h.link.stop { 0 }; assertNull(h.now); assertTrue(h.open.isEmpty())
    }

    @Test fun oneThatIsOverAlwaysSaysWhy() {
        Strings.language = Strings.Language.English
        for (code in -15..-1) assertTrue(openVpnOver(code).sentence!!.isNotEmpty())
        assertEquals(openVpnFailed(-10).sentence, openVpnOver(-10).sentence); assertEquals(LinkFailed.Why.Profile, openVpnOver(-11).why)
        assertEquals("The VPN connection broke off for good. Connect again.", openVpnOver(-4).sentence)
    }

    @Test fun theFiguresAreTheLibrarys() {
        val f = Fx()
        f.figures = longArrayOf(10, 20, 0); assertEquals(0 to listOf(10L, 20L, 0L), f.stats())
        f.link.event(OpenVpnNative.CONNECTED)
        f.figures = longArrayOf(100, 200, 5_000); assertEquals(0 to listOf(100L, 200L, 5_000L), f.stats())
        f.code = Native.NONE; assertEquals(Native.NONE, f.stats().first)
    }

    @Test fun tryingAgainForLongerThanConnectingTakesIsNoAnswer() {
        val f = Fx(patience = 27_000)
        // (before the first connection it's the model that waits)
        f.link.event(OpenVpnNative.RECONNECTING); f.awake += 60_000
        f.figures = longArrayOf(1, 1, 0); assertEquals(0L, f.stats().second[2])
        f.link.event(OpenVpnNative.CONNECTED); f.figures = longArrayOf(1, 1, 5_000); assertEquals(5_000L, f.stats().second[2])
        // another network, say: it still counts as connected
        f.link.event(OpenVpnNative.RECONNECTING); f.awake += 20_000; assertEquals(5_000L, f.stats().second[2])
        // (said again it doesn't begin anew)
        f.link.event(OpenVpnNative.RECONNECTING); f.awake += 7_000; assertEquals(0L, f.stats().second[2])
        assertEquals(listOf(1L, 1L), f.stats().second.take(2))
        f.link.event(OpenVpnNative.CONNECTED); assertEquals(5_000L, f.stats().second[2])
    }

    @Test fun whyItEndedIsWaitedForAMoment() {
        val f = Fx()
        f.figures = longArrayOf(7, 8, 9); f.stats()
        // (the library has ended, and hasn't said why yet)
        f.code = Native.ENDED; assertEquals(0 to listOf(7L, 8L, 9L), f.stats()); assertNull(f.link.over)
        f.link.event(-10); assertEquals(Native.ENDED, f.stats().first); assertEquals(-10, f.link.over)
    }

    @Test fun everyCodeIsAReasonInPlainWords() {
        Strings.language = Strings.Language.English
        val said = (-15..-1).associateWith(::openVpnFailed)
        for (code in listOf(-2, -10, -11, -13)) assertEquals(LinkFailed.Why.Profile, said.getValue(code).why, "$code")
        for (code in listOf(-1, -4, -6, -7, -8, -12, -14, -15)) assertEquals(LinkFailed.Why.Other, said.getValue(code).why, "$code")
        // (the others are said in the usual words for the reason)
        assertEquals(setOf(-10, -11, -12, -13, -14), said.filterValues { it.sentence != null }.keys)
        assertEquals(4, said.values.mapNotNull { it.sentence }.toSet().size)
        for (it in said.values) { assertFalse(it.kept); assertNull(it.cause) }
    }

    // ---- after sleep

    @Test fun afterALongSleepItConnectsAnew() = runTest {
        var asleep = 0L; var answered = 0L; val calls = mutableListOf<Long>()
        // (its wall clock goes on while it sleeps)
        val job = launch { reconnectAfterSleep({ asleep }, { 1_000_000_000 + currentTime + asleep }, { answered }) { calls += currentTime } }
        fun wall() = 1_000_000_000 + currentTime + asleep
        runCurrent(); answered = wall()
        advanceTimeBy(300_000); assertEquals(emptyList(), calls)                          // (awake: the library sees to it)
        answered = wall(); asleep += 100_000; advanceTimeBy(10_000); assertEquals(emptyList(), calls)
        asleep += 30_000; advanceTimeBy(1_999); runCurrent(); val before = currentTime
        advanceTimeBy(2_001); assertEquals(1, calls.size); assertTrue(calls[0] - before <= 2_000)
        advanceTimeBy(300_000); assertEquals(1, calls.size)                               // (once for each sleep)
        answered = 0; asleep += 500_000; advanceTimeBy(10_000); assertEquals(1, calls.size)          // (never connected: it's at it already)
        job.cancel()
    }

    // ---- the profile

    private fun names(vararg leads: Pair<String, String>): (String) -> Array<InetAddress> = { name ->
        if (ShareLink.isAddress(name)) InetAddress.getAllByName(name)
        else leads.filter { it.first == name }.map { InetAddress.getByName(it.second) }.ifEmpty { throw UnknownHostException(name) }.toTypedArray()
    }
    private fun ready(text: String, vararg leads: Pair<String, String>, outside: Boolean = false, options: LinkOptions = LinkOptions()) =
        ready(TypedProfile(LinkType.OpenVPN, text), options, "me", outside, lookUp = names(*leads)) { true }
    private fun why(text: String, vararg leads: Pair<String, String>, outside: Boolean = false) =
        assertFailsWith<LinkFailed> { ready(text, *leads, outside = outside) }.also { assertNull(it.cause); assertNull(it.sentence) }.why
    private val home = "home.example.org"

    @Test fun theLibraryIsGivenAddresses() {
        val text = ovpnProfile("remote $home 1194\n# vpn-sync: second port\nremote $home 443 tcp\nserver-poll-timeout 10\n# vpn-sync: IPv6\nremote 2600:1f18::5 1194\nserver-poll-timeout 10\n")
        val r = ready(text, home to "198.51.100.9", outside = true)
        assertEquals(text.replace(home, "198.51.100.9").replace("# vpn-sync: second port\n", "").replace("# vpn-sync: IPv6\n", "").replace("2600:1f18::5", "2600:1f18:0:0:0:0:0:5"), r.settings)
        assertNull(ProfileCheck.problemFromOutside(TypedProfile(LinkType.OpenVPN, r.settings)))
        assertEquals(Ready.OPENVPN, r.kind); assertEquals("Ready(0)", r.toString()); assertEquals(39_000L, r.patience)
        assertEquals(TunSpec.meanwhile(null), r.tun)
        assertEquals(listOf("me", "org.a"), ready(text, home to "198.51.100.9", options = LinkOptions(only = setOf("org.a"))).tun.apps.only)
    }

    @Test fun aNameThatLeadsNowhereIsNoName() {
        assertEquals(LinkFailed.Why.NoName, why(ovpnProfile("remote $home 1194\n")))
        assertEquals(LinkFailed.Why.NoName, why(ovpnProfile("remote $home 1194\n"), home to "0.0.0.0"))
        assertEquals(LinkFailed.Why.NoName, why(ovpnProfile("remote $home 1194\nremote other.example.org 443 tcp\nserver-poll-timeout 10\n"), home to "198.51.100.9"))
    }

    @Test fun whileNothingGetsOutTheNameIsAskedForPastTheTun() {
        val there = mutableMapOf(home to "198.51.100.9"); val asked = mutableListOf<String>()
        fun look(how: String): (String) -> Array<InetAddress> = { asked += "$how $it"; names(*there.toList().toTypedArray())(it) }
        val n = Names(ask = look("usual"), under = { listOf(look("under")) })
        val text = ovpnProfile("remote $home 1194\nremote $home 443 tcp\nserver-poll-timeout 10\n")
        fun ready(shut: Boolean, type: LinkType = LinkType.OpenVPN, text: String) =
            ready(TypedProfile(type, text), LinkOptions(), "me", shut = shut, lookUp = { if (shut) n.outside(it) else n.usual(it) }) { true }.settings
        assertTrue("remote 198.51.100.9 443 tcp" in ready(false, text = text)); assertEquals(listOf("usual $home"), asked)
        // (the server may be somewhere else by now)
        there[home] = "198.51.100.10"; asked.clear(); assertTrue("remote 198.51.100.10 1194" in ready(true, text = text)); assertEquals(listOf("under $home"), asked)
        // not found: where it was last
        there.clear(); assertTrue("remote 198.51.100.10 1194" in ready(true, text = text))
        assertEquals(LinkFailed.Why.NoName, assertFailsWith<LinkFailed> { ready(false, text = text) }.why)
        assertEquals(LinkFailed.Why.NoName, assertFailsWith<LinkFailed> { ready(true, text = text.replace(home, "other.example.org")) }.why)
        // an address is none that has to be asked for
        asked.clear(); assertTrue("remote 203.0.113.4 " in ready(true, text = text.replace(home, "203.0.113.4"))); assertTrue(asked.isEmpty())
        // WireGuard's library would ask by itself, and then into the tun
        there["wg.example.org"] = "198.51.100.11"
        for (type in listOf(LinkType.WireGuard, LinkType.AmneziaWG)) {
            val conf = profile("wg.example.org").let { if (type == LinkType.AmneziaWG) it.replace("[Peer]", "Jc = 4\nJmin = 40\nJmax = 70\nS1 = 1\nS2 = 2\nH1 = 5\nH2 = 6\nH3 = 7\nH4 = 8\n\n[Peer]") else it }
            assertTrue("endpoint=198.51.100.11:443" in ready(true, type, conf)); there["wg.example.org"] = "2001:db8::7"
            assertTrue("endpoint=[2001:db8:0:0:0:0:0:7]:443" in ready(true, type, conf)); there["wg.example.org"] = "198.51.100.11"
            assertTrue("endpoint=203.0.113.4:443" in ready(true, type, conf.replace("wg.example.org", "203.0.113.4")))
            assertEquals(LinkFailed.Why.NoName, assertFailsWith<LinkFailed> { ready(true, type, conf.replace("wg.", "no.")) }.why)
        }
    }

    @Test fun onlyAnAddressThatCanBeUsedIsRemembered() {
        val there = mutableMapOf<String, String>()
        fun Names.outside() = addressOf(home, fromOutside = false) { outside(it) }
        val n = Names(ask = { names(*there.toList().toTypedArray())(it) }, under = { listOf { host -> names(*there.toList().toTypedArray())(host) } })
        there[home] = "198.51.100.9"; n.usual(home); there[home] = "0.0.0.0"; n.usual(home)
        assertEquals("198.51.100.9", n.outside()); there.clear(); assertEquals("198.51.100.9", n.outside())
        // from someone else's profile, one of the home network isn't one either
        val tv = Names(ask = { names(*there.toList().toTypedArray())(it) }, under = { listOf { host -> names(*there.toList().toTypedArray())(host) } })
        there[home] = "198.51.100.9"; tv.usual(home, true); there[home] = "192.168.1.1"; assertEquals("198.51.100.9", addressOf(home, fromOutside = true) { tv.outside(it, true) })
        tv.usual(home, true); there.clear(); assertEquals("198.51.100.9", tv.outside(home, true).single().hostAddress); there[home] = "192.168.1.1"
        // but the WireGuard server of the same TV may be there, as when it's asked for in the usual way
        assertEquals("192.168.1.1", tv.outside(home, false).single().hostAddress)
        for (type in LinkType.entries) { assertEquals(type != LinkType.WireGuard && type != LinkType.AmneziaWG, strict(type, fromOutside = true), type.id); assertFalse(strict(type, fromOutside = false)) }
        n.usual(home); there.clear(); assertEquals("192.168.1.1", n.outside())
        // what blocks a name may lead it to this device itself: that is no answer, and the next network is asked
        there[home] = "198.51.100.9"; n.usual(home); there[home] = "127.0.0.1"; n.usual(home); assertEquals("198.51.100.9", n.outside()); there[home] = "::1"; assertEquals("198.51.100.9", n.outside())
        val blocked: (String) -> Array<InetAddress> = { arrayOf(InetAddress.getByName("127.0.0.1")) }
        assertEquals("198.51.100.7", Names(under = { listOf(blocked, { arrayOf(InetAddress.getByName("127.0.0.1"), InetAddress.getByName("198.51.100.7")) }) }).outside(home).single().hostAddress)
        assertFailsWith<UnknownHostException> { Names(under = { listOf(blocked) }).outside(home) }
        // never found, or never one that can be used
        assertFailsWith<UnknownHostException> { Names(under = { emptyList() }).outside(home) }
        there[home] = "0.0.0.0"; assertNull(Names(under = { listOf { host -> names(*there.toList().toTypedArray())(host) } }).outside())
    }

    /** Android's question for a name has no end of its own that could be waited for. */
    @Test fun aNameServerThatSaysNothingIsLeftForTheNextOne() {
        val lets = CountDownLatch(1); val late = CountDownLatch(1); val second = mutableMapOf<String, String>()
        val silent: (String) -> Array<InetAddress> = { lets.await(20, TimeUnit.SECONDS); arrayOf(InetAddress.getByName("198.51.100.7")).also { late.countDown() } }
        val n = Names(wait = 100, under = { listOf(silent, { host -> names(*second.toList().toTypedArray())(host) }) })
        val began = System.nanoTime()
        assertFailsWith<UnknownHostException> { n.outside(home) }
        second[home] = "198.51.100.9"; assertEquals("198.51.100.9", n.outside(home).single().hostAddress)
        second.clear(); assertEquals("198.51.100.9", n.outside(home).single().hostAddress)
        assertTrue(System.nanoTime() - began < 3_000_000_000)
        // what the first one says in the end is no better than what is known
        lets.countDown(); assertTrue(late.await(20, TimeUnit.SECONDS)); Thread.sleep(50)
        val gone = Names(wait = 100, under = { listOf { throw UnknownHostException() } }); assertFailsWith<UnknownHostException> { gone.outside(home) }
        // and is there for the next time when nothing is
        val held = CountDownLatch(1); val said = CountDownLatch(1); var ask: (String) -> Array<InetAddress> = { held.await(20, TimeUnit.SECONDS); arrayOf(InetAddress.getByName("198.51.100.7")) }
        val slow = Names(wait = 100, under = { listOf { host -> try { ask(host) } finally { said.countDown() } } })
        assertFailsWith<UnknownHostException> { slow.outside(home) }; held.countDown(); assertTrue(said.await(20, TimeUnit.SECONDS)); Thread.sleep(50)
        ask = { throw UnknownHostException() }; assertEquals("198.51.100.7", slow.outside(home).single().hostAddress)
    }

    @Test fun theNetworksUnderAVpnInOrder() {
        fun net(name: String, vararg has: Int) = name to { c: Int -> c in has }
        val internet = NetworkCapabilities.NET_CAPABILITY_INTERNET; val none = NetworkCapabilities.NET_CAPABILITY_NOT_VPN
        val works = NetworkCapabilities.NET_CAPABILITY_VALIDATED; val free = NetworkCapabilities.NET_CAPABILITY_NOT_METERED
        assertEquals(listOf("wifi", "mobile", "hotel", "roaming"), underVpn(listOf(
            net("vpn", internet, works, free), net("roaming", internet, none), net("hotel", internet, none, free), net("mobile", internet, none, works),
            net("printer", none, works, free), net("wifi", internet, none, works, free))))
    }

    @Test fun fromOutsideANameDoesNotLeadIntoTheHomeNetwork() {
        val text = ovpnProfile("remote $home 1194\n")
        assertEquals(LinkFailed.Why.NoName, why(text, home to "192.168.1.1", outside = true))
        assertTrue("remote 192.168.1.1 1194\n" in ready(text, home to "192.168.1.1").settings)          // (one's own server may be at home)
        assertEquals(LinkFailed.Why.Other, why(ovpnProfile("remote 192.168.1.1 1194\n"), outside = true))
    }

    @Test fun whatFailsTheCheckIsNotHandedOver() {
        for (text in listOf("client", ovpnProfile() + "up /bin/sh\n", ovpnProfile() + "http-proxy 10.0.0.1 3128\n", ovpnProfile() + "# OVPN_ACCESS_SERVER_AUTOLOGIN=1\n", profile("203.0.113.7")))
            assertEquals(LinkFailed.Why.Other, why(text))
    }

    // ---- the names the library looks for as it's loaded (androidopenvpn/jni, README.md)

    @Test fun theLibraryFindsWhatItLooksFor() {
        fun named(name: String) = Class.forName("local.vpnsync.link.OpenVpnNative$name", false, javaClass.classLoader)
        val calls = named("\$Calls"); val tun = named("\$Tun"); val native = named("")
        val strings = Array<String>::class.java; val int = Int::class.javaPrimitiveType!!; val yes = Boolean::class.javaPrimitiveType!!
        assertEquals(yes, calls.getMethod("protect", int).returnType)
        assertEquals(int, calls.getMethod("establish", tun).returnType)
        assertEquals(Void.TYPE, calls.getMethod("event", int).returnType)
        assertNotNull(tun.getConstructor(strings, strings, strings, strings, int, yes, yes))
        for (m in listOf(native.getMethod("start", ByteArray::class.java, calls), native.getMethod("stats", int, LongArray::class.java), native.getMethod("reconnect", int), native.getMethod("stop", int))) {
            assertEquals(int, m.returnType); assertTrue(Modifier.isStatic(m.modifiers) && Modifier.isNative(m.modifiers), m.name)
        }
    }
}
