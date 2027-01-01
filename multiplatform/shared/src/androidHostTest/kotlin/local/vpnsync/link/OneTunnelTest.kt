package local.vpnsync.link

import java.net.InetAddress
import java.net.UnknownHostException
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/** Android's own exception; its constructor isn't there without Android. */
private fun notInstalled(): Exception {
    val unsafe = Class.forName("sun.misc.Unsafe").getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null) as sun.misc.Unsafe
    return unsafe.allocateInstance(android.content.pm.PackageManager.NameNotFoundException::class.java) as Exception
}

/** Up, down and over, one after the other, with both libraries and Android made up. */
@OptIn(ExperimentalCoroutinesApi::class)
class OneTunnelTest {
    /** Android: which tun it has now, the way each that is made takes the place of the one before, and which apps are installed. */
    private class System : Around {
        val log = mutableListOf<String>()
        /** The tun that everything goes into, or null: then all of it goes outside. */
        var now: Int? = null
        val open: Set<Int> get() = numbers.toSet()
        /** One for each number that a tun has in this process: it's there for as long as there is one. */
        private val numbers = mutableListOf<Int>()
        private var last = 0
        var may = true
        /** Android has no second number to give. */
        var full = false
        /** Runs while Android makes a tun. */
        var making: () -> Unit = {}
        val apps = mutableSetOf("me", "org.a", "org.b")
        /** Android gives an app that is installed again another number. */
        private val numbersOfApps = mutableMapOf<String, Int>()
        fun installAgain(app: String) { apps += app; numbersOfApps -= app }
        private var lastApp = 10_000
        override fun number(app: String): Int? = if (app in apps) numbersOfApps.getOrPut(app) { ++lastApp } else null
        override val own = "me"
        override var fromOutside = false
        val loaded = mutableListOf<Int>()
        /** Runs between the name and the tun. */
        var loading: () -> Unit = {}
        override fun load(kind: Int) { loaded += kind; loading() }
        /** Where the names lead, and how each was asked for. */
        val leads = mutableMapOf<String, String>()
        val asked: MutableList<String> = Collections.synchronizedList(mutableListOf())
        /** Runs while a name is asked for. */
        var asking: () -> Unit = {}
        private fun look(how: String): (String) -> Array<InetAddress> = { host ->
            asked += "$how $host"; log += "name"; asking()
            if (ShareLink.isAddress(host)) arrayOf(InetAddress.getByName(host)) else leads[host]?.let { arrayOf(InetAddress.getByName(it)) } ?: throw UnknownHostException()
        }
        override val names = Names(ask = look("usual"), wait = 300, under = { listOf(look("under")) })
        val places = mutableListOf<Service>()

        /** How often it came to that. */
        var opened = 0

        fun close(n: Int) { numbers -= n; if (now == n && n !in numbers) { now = null; opened++ } }

        private inner class Own(val n: Int) : OwnTun {
            override fun detach() = n
            override fun again(): OwnTun { if (full) throw java.io.IOException(); numbers += n; return Own(n) }
            override fun close() = this@System.close(n)
        }

        inner class Service : Place {
            override var ends = 0
            override val keptOn = false
            override val blocks = false
            override fun protect(socket: Int) = true
            override fun tun(spec: TunSpec, still: () -> Boolean): OwnTun? = makeTun(spec, still, Builder())
        }

        /** Android's own no to an app that isn't there, and its putting a new tun in the place of the last. */
        private inner class Builder : TunBuilder {
            private val told = mutableListOf<String>()
            private fun app(name: String, how: String) { if (name !in apps) throw notInstalled(); told += how + name }
            override fun leaveOut(app: String) = app(app, "-")
            override fun letIn(app: String) = app(app, "+")
            override fun address(it: TunSpec.Net) {}
            override fun route(it: TunSpec.Net) {}
            override fun dns(it: InetAddress) {}
            override fun search(it: String) {}
            override fun bothBesides() {}
            override fun mtu(it: Int) {}
            override fun unmetered() {}
            override fun overAnyNetwork() {}
            override fun blocking() {}
            override fun establish(): OwnTun? {
                if (!may || taken) return null
                making()
                val n = ++last
                numbers += n; now = n
                log += "tun $n ${told.joinToString("")}".trim()
                return Own(n)
            }
        }

        /** How often Android was asked, which takes the VPN back from another app. */
        var asks = 0
        /** Another app is the VPN: this one gets no tun. */
        var taken = false
        fun take() { places.last().ends++; taken = true }
        override fun allowed(): Boolean { asks++; taken = false; return may }
        override suspend fun come(): Place { log += "come"; return Service().also { places += it } }
        override suspend fun leave() { log += "leave" }

        inner class Go : GoLibrary {
            var answer = 1; var running: Int? = null
            override fun start(kind: Int, fd: Int, settings: String, protector: Any): Int {
                log += "go start"
                assertNull(running); assertNull(openVpn.calls)
                if (answer < 0) close(fd) else running = fd
                return answer
            }
            override fun stats(handle: Int, into: LongArray) = if (running == null) Native.NONE else 0
            override fun networkChanged(handle: Int) = 0
            override fun stop(handle: Int): Int { log += "go stop"; running?.let(::close); running = null; return 0 }
        }
        override val goLibrary = Go()

        /** As openvpn.cpp does it: its own number of the tun is closed before the last word is said. */
        inner class OpenVpn : OpenVpnLibrary {
            var answer = 0; var calls: OpenVpnNative.Calls? = null
            var number = 0; var tun: Int? = null; var ended = false
            /** What stop says; [OpenVpnNative.NOT_YET] while a call is stuck. */
            var stopping = 0
            override fun start(profile: ByteArray, calls: OpenVpnNative.Calls): Int {
                log += "ovpn start"
                assertNull(goLibrary.running); assertNull(this.calls)
                if (answer < 0) return answer
                this.calls = calls; ended = false; tun = null
                return ++number
            }
            fun establish(address: String = "10.8.0.2/24"): Boolean {
                val n = try { calls!!.establish(OpenVpnNative.Tun(arrayOf(address), arrayOf("0.0.0.0/0"), arrayOf("1.1.1.1"), emptyArray(), 1500, false, false)) } catch (_: Exception) { -1 }
                if (n < 0) return false
                tun?.let(::close); tun = n
                return true
            }
            fun connect() { assertTrue(establish()); calls!!.event(OpenVpnNative.CONNECTED) }
            fun end(code: Int) { ended = true; tun?.let(::close); tun = null; calls!!.event(code) }
            override fun stats(handle: Int, into: LongArray) = when { handle != number || calls == null -> Native.NONE; ended -> Native.ENDED; else -> { into[2] = 5; 0 } }
            override fun reconnect(handle: Int) = 0
            override fun stop(handle: Int): Int {
                log += "ovpn stop"
                if (handle != number || calls == null) return Native.NONE
                if (stopping != 0) return stopping
                tun?.let(::close); tun = null; calls = null
                return 0
            }
        }
        override val openVpn = OpenVpn()

        override fun awake() = 0L
        override suspend fun networks(cuts: Boolean, changed: () -> Int) = awaitCancellation()
        override suspend fun sleeps(answered: () -> Long, reconnect: () -> Unit) = awaitCancellation()
        override fun say(what: String) {}
    }

    /** Not one that is wanted no longer: neither asked for, nor left there when Android took its time. */
    @Test fun aTunIsOnlyMadeWhileItIsWanted() = test { s, _ ->
        val place = s.Service(); val spec = TunSpec.meanwhile(everyone)
        assertNull(place.tun(spec) { false }); assertTrue(s.log.isEmpty())
        var wanted = true; s.making = { wanted = false }
        assertNull(place.tun(spec) { wanted }); assertEquals(listOf("tun 1"), s.log); assertTrue(s.open.isEmpty()); assertNull(s.now)
        s.making = {}; s.may = false; assertNull(place.tun(spec) { true })
    }

    /** What Android is told of a tun, but for its own two numbers. */
    @Test fun allOfTheTunIsToldBeforeItIsMade() {
        fun said(spec: TunSpec): List<String> {
            val said = mutableListOf<String>()
            makeTun(spec, { true }, object : TunBuilder {
                private fun TunSpec.Net.said() = "${address.hostAddress}/$prefix"
                override fun leaveOut(app: String) { if (app == "org.gone") throw notInstalled(); said += "-$app" }
                override fun letIn(app: String) { said += "+$app" }
                override fun address(it: TunSpec.Net) { said += "at ${it.said()}" }
                override fun route(it: TunSpec.Net) { said += "to ${it.said()}" }
                override fun dns(it: InetAddress) { said += "dns ${it.hostAddress}" }
                override fun search(it: String) { said += "search $it" }
                override fun bothBesides() { said += "both besides" }
                override fun mtu(it: Int) { said += "mtu $it" }
                override fun unmetered() { said += "unmetered" }
                override fun overAnyNetwork() { said += "over any" }
                override fun blocking() { said += "blocking" }
                override fun establish(): OwnTun? { said += "made"; return null }
            })
            return said
        }
        val rest = listOf("unmetered", "over any", "blocking", "made")
        assertEquals(listOf("-org.a", "-org.b", "at 172.19.0.1/30", "dns 1.1.1.1", "to 0.0.0.0/0", "mtu 1500") + rest, said(TunSpec.meanwhile(LinkProfile.Apps(emptyList(), listOf("org.a", "org.gone", "org.b")))))
        fun net(s: String) = TunSpec.Net(InetAddress.getByName(s.substringBefore('/')), s.substringAfter('/').toInt())
        val some = TunSpec(listOf(net("10.8.0.2/24"), net("fd00:8::2/64")), listOf(net("192.168.77.0/24"), net("192.168.78.0/24")), listOf("9.9.9.9", "1.1.1.1").map { InetAddress.getByName(it) },
            listOf("home.example", "lan"), 1420, LinkProfile.Apps(listOf("me", "org.a"), emptyList()), besides = true)
        assertEquals(listOf("+me", "+org.a", "at 10.8.0.2/24", "at fd00:8:0:0:0:0:0:2/64", "dns 9.9.9.9", "dns 1.1.1.1", "search home.example", "search lan", "to 192.168.77.0/24", "to 192.168.78.0/24", "both besides", "mtu 1420") + rest, said(some))
    }

    /** What a tun that is there takes, against what a new one would. */
    @Test fun oneTunCoversAnotherWhenItTakesAllOfItsApps() {
        fun only(vararg a: String) = LinkProfile.Apps(a.toList(), emptyList())
        fun but(vararg a: String) = LinkProfile.Apps(emptyList(), a.toList())
        val there = mutableMapOf("a" to 1, "b" to 2)
        fun held(apps: LinkProfile.Apps, besides: Boolean = false) = Takes(TunSpec.meanwhile(apps).copy(besides = besides)) { there[it] }
        fun Takes.covers(apps: LinkProfile.Apps) = covers(TunSpec.meanwhile(apps))
        for ((held, next) in listOf(but() to but(), but() to but("a"), but() to only("a"), but("a") to but("b", "a"), but("a") to only("b"), only("a", "b") to only("b")))
            assertTrue(held(held).covers(next), "$held $next")
        for ((held, next) in listOf(but("a") to but(), but("a") to but("b"), but("a") to only("b", "a"), only("a") to but(), only("a") to but("b"), only("a") to only("a", "b")))
            assertFalse(held(held).covers(next), "$held $next")
        assertFalse(held(but(), besides = true).covers(but()))
        // uninstalled since: nothing of it can go outside, whether the choice still names it or not
        val without = held(but("a")); val with = held(only("a", "b")); there -= "a"
        assertTrue(without.covers(but("a"))); assertTrue(without.covers(but())); assertTrue(with.covers(only("a", "b")))
        // installed when the tun is there already, or once more, which is another app to Android
        val missing = held(only("a", "b")); there["a"] = 3
        for (it in listOf(with, missing)) { assertFalse(it.covers(only("a", "b"))); assertTrue(it.covers(only("b"))) }
        assertTrue(without.covers(but())); assertTrue(without.covers(but("a"))); assertTrue(held(but("a")).covers(but("a"))); assertFalse(held(but("a")).covers(but()))
    }

    private val everyone = LinkProfile.Apps(emptyList(), emptyList())
    private fun ovpn(apps: LinkProfile.Apps = everyone) = Ready(Ready.OPENVPN, "profile", TunSpec.meanwhile(apps))
    private fun wg(apps: LinkProfile.Apps = everyone) = Ready(Native.WIREGUARD, "settings", TunSpec.meanwhile(apps))
    private fun test(body: suspend TestScope.(System, OneTunnel) -> Unit) = runTest { body(System(), OneTunnel(backgroundScope)) }

    @Test fun fromOneLibraryToTheOtherAndBack() = test { s, t ->
        t.up(wg(), s, false); assertNotNull(t.stats())
        repeat(3) {
            t.up(ovpn(), s, false); assertNull(s.goLibrary.running); s.openVpn.connect(); assertEquals(5L, t.stats()!!.answered); assertEquals(setOf(s.openVpn.tun), s.open)
            t.up(wg(), s, false); assertNull(s.openVpn.calls); assertEquals(setOf(s.goLibrary.running), s.open)
        }
        s.log.clear(); t.up(ovpn(), s, false)
        assertEquals(listOf("go stop", "leave", "come"), s.log.take(3)); assertEquals("ovpn start", s.log.last())
        t.down(); assertNull(s.now); assertTrue(s.open.isEmpty()); assertNull(t.stats())
        s.log.clear(); t.down(); assertTrue(s.log.isEmpty())
    }

    @Test fun whereItDoesNotStartNothingIsLeft() = test { s, t ->
        s.openVpn.answer = -2
        assertEquals(LinkFailed.Why.Profile, assertFailsWith<LinkFailed> { t.up(ovpn(), s, false) }.why)
        assertTrue(s.open.isEmpty()); assertEquals("leave", s.log.last()); assertNull(t.stats())
        s.goLibrary.answer = -3
        assertEquals(LinkFailed.Why.NoName, assertFailsWith<LinkFailed> { t.up(wg(), s, false) }.why)
        assertTrue(s.open.isEmpty()); assertEquals("leave", s.log.last())
        s.may = false; s.log.clear()
        assertEquals(LinkFailed.Why.NotAllowed, assertFailsWith<LinkFailed> { t.up(wg(), s, false) }.why); assertTrue(s.log.isEmpty())
    }

    @Test fun theReasonIsReadBeforeItIsTakenDown() = test { s, t ->
        t.up(ovpn(), s, false); s.openVpn.end(-10)
        val e = assertFailsWith<LinkFailed> { t.stats() }
        assertEquals(openVpnFailed(-10).sentence, e.sentence); assertEquals(LinkFailed.Why.Profile, e.why)
        assertTrue(s.open.isEmpty()); assertEquals(listOf("ovpn stop", "leave"), s.log.takeLast(2)); assertNull(t.stats())
        // (Android ended it: that is a reason of its own)
        t.up(ovpn(), s, false); s.openVpn.end(-4); s.places.last().ends++
        assertNull(t.stats())
    }

    @Test fun anAppThatIsUninstalledMeanwhileEndsNothing() = test { s, t ->
        for ((apps, told) in listOf(LinkProfile.Apps(emptyList(), listOf("org.a", "org.b")) to "-org.b", LinkProfile.Apps(listOf("me", "org.a", "org.b"), emptyList()) to "+me+org.b")) {
            s.apps += "org.a"
            t.up(ovpn(apps), s, false); s.openVpn.connect(); assertTrue("org.a" in s.log.last())
            s.apps -= "org.a"
            // UDP stops, and the second address has another network: the tun is made anew
            val before = s.now
            assertTrue(s.openVpn.establish("10.9.0.2/24")); s.openVpn.calls!!.event(OpenVpnNative.CONNECTED)
            assertTrue(s.log.last().endsWith(" $told"), s.log.last()); assertTrue(s.now != null && s.now != before); assertEquals(setOf(s.now), s.open)
            assertNull(t.stats()!!.over)
        }
        // the same for the other types, whose list can also be older than the uninstalling
        t.up(wg(LinkProfile.Apps(emptyList(), listOf("org.a"))), s, false); assertNotNull(t.stats())
    }

    @Test fun onlyTheseNeverBecomesEveryone() = test { s, t ->
        // (Android takes a tun without a list for one that is for all)
        assertFailsWith<IllegalStateException> { t.up(wg(LinkProfile.Apps(listOf("org.gone"), emptyList())), s, false) }
        assertTrue(s.open.isEmpty()); assertEquals(listOf("come", "leave"), s.log)
        t.up(wg(LinkProfile.Apps(listOf("me", "org.gone", "org.a"), emptyList())), s, false); assertTrue(s.log.contains("tun 1 +me+org.a"), "${s.log}")
        // what a person chose has VPN Sync itself on it, as long as there is a list at all
        val apps = LinkProfile.chosenApps(LinkOptions(only = setOf("org.a")), "me") { true }!!
        assertEquals(listOf("me", "org.a"), apps.only); s.apps -= "org.a"
        t.up(ovpn(apps), s, false); s.openVpn.connect(); assertTrue(s.log.last().endsWith(" +me"))
    }

    @Test fun afterItWasUpNothingGetsOutUntilItIsTakenDown() = test { s, t ->
        t.up(ovpn(), s, false); s.openVpn.connect()
        val before = s.now; s.log.clear()
        s.openVpn.end(-10)
        // (the very same one: Android takes a moment to put another in its place)
        assertNotNull(before); assertEquals(before, s.now); assertTrue(s.log.isEmpty())
        repeat(3) {
            val st = t.stats()!!
            assertEquals(openVpnFailed(-10).sentence, st.over!!.sentence); assertEquals(0L, st.answered); assertNotNull(s.now)
        }
        // connecting again: a new first try, with the very same one until the server's is there
        t.up(ovpn(), s, true); assertNull(t.stats()!!.over); assertEquals(before, s.now); assertEquals(1, s.open.size)
        s.openVpn.end(-11); assertEquals(openVpnFailed(-11).sentence, t.stats()!!.over!!.sentence); assertNotNull(s.now)
        t.down(); assertNull(s.now); assertTrue(s.open.isEmpty()); assertNull(t.stats())
    }

    /** One that was up and is over, as it is when the person presses Connect. */
    private suspend fun over(s: System, t: OneTunnel, apps: LinkProfile.Apps = everyone) {
        t.up(ovpn(apps), s, false); s.openVpn.connect(); s.openVpn.end(-10); assertTrue(t.shut); s.log.clear(); s.opened = 0
    }

    @Test fun fromThereTheNextOneIsPutUpWithoutAGap() = test { s, t ->
        over(s, t); val before = s.now
        // the name is looked up, with nothing going on any more
        assertTrue(t.shut(null, s)); assertEquals(listOf("ovpn stop"), s.log); assertEquals(before, s.now)
        assertEquals(openVpnFailed(-10).sentence, t.stats()!!.over!!.sentence)
        // the same apps: Android isn't asked for anything until the server's own tun
        t.up(ovpn(), s, false); assertEquals(before, s.now); assertEquals(listOf("ovpn stop", "ovpn start"), s.log); assertTrue(t.shut)
        s.openVpn.connect(); assertFalse(t.shut); assertEquals(setOf(s.now), s.open); assertTrue(s.now != before)
        // (it counts as one that was up, also before the server answers: only [down] opens it)
        s.openVpn.end(-10); t.up(ovpn(), s, false); s.openVpn.end(-12); assertEquals(openVpnFailed(-12).sentence, t.stats()!!.over!!.sentence)
        // an app is to be let out: that comes with the server's own tun, and until then the old one stays, which takes it too
        val without = LinkProfile.Apps(emptyList(), listOf("org.a")); val held = s.now; val made = s.log.count { it.startsWith("tun") }
        t.up(ovpn(without), s, false); assertEquals(held, s.now); s.openVpn.end(-10); assertTrue(t.shut); assertEquals(held, s.now); assertEquals(made, s.log.count { it.startsWith("tun") })
        t.up(ovpn(without), s, false); s.openVpn.connect(); assertEquals(setOf(s.now), s.open); assertTrue(s.log.last { it.startsWith("tun") }.endsWith("-org.a"))
        // one more is to use the VPN: it does at once, and the new tun is there before the old one goes
        s.openVpn.end(-10); val less = s.now; t.up(ovpn(), s, false); assertTrue(s.now != less); assertEquals(setOf(s.now), s.open); assertFalse(s.log.last { it.startsWith("tun") }.endsWith("-org.a"))
        // and another type
        s.openVpn.end(-10); assertNull(s.goLibrary.running); t.up(wg(), s, false); assertEquals(setOf(s.now), s.open); assertEquals(s.goLibrary.running, s.now); assertFalse(t.shut)
        assertEquals(0, s.opened); assertFalse("leave" in s.log); assertFalse("come" in s.log)
        t.down(); assertEquals(1, s.opened); assertTrue(s.open.isEmpty())
    }

    /** The choice of apps is the same as before, and an app isn't. */
    @Test fun anAppThatComesOrGoesWhileItIsShut() = test { s, t ->
        fun tuns() = s.log.count { it.startsWith("tun") }
        // gone: Android isn't asked for another tun, which would let something out
        val but = LinkProfile.Apps(emptyList(), listOf("org.a", "org.b"))
        over(s, t, but); val held = s.now; s.apps -= "org.a"
        t.up(ovpn(LinkProfile.Apps(emptyList(), listOf("org.b"))), s, false); assertEquals(held, s.now); assertEquals(0, tuns()); s.openVpn.end(-10)
        t.down(); s.apps += "org.a"
        // there again, and to use the VPN: it does at once
        val only = LinkProfile.Apps(listOf("me", "org.a", "org.b"), emptyList())
        over(s, t, only); s.installAgain("org.a"); t.up(ovpn(only), s, false); assertEquals(1, tuns()); assertTrue(s.log.last { it.startsWith("tun") }.endsWith("+me+org.a+org.b")); assertEquals(setOf(s.now), s.open)
        // (the tun that is there now has it: not once more)
        s.openVpn.end(-10); t.up(ovpn(only), s, false); assertEquals(1, tuns()); assertEquals(0, s.opened)
        // the same for the server's own tun
        s.openVpn.connect(); s.openVpn.end(-10); val made = tuns(); t.up(ovpn(only), s, false); assertEquals(made, tuns())
        s.openVpn.connect(); s.openVpn.end(-10); s.installAgain("org.b"); val before = tuns(); t.up(ovpn(only), s, false); assertEquals(before + 1, tuns())
        // a tun that takes everything goes on doing so, whichever choices come one after another
        t.down(); over(s, t); for (it in listOf(only, but, LinkProfile.Apps(emptyList(), emptyList()))) { t.up(ovpn(it), s, false); s.openVpn.end(-10) }; assertEquals(0, tuns())
    }

    // ---- from a profile

    private val name = "home.example.org"
    private val openVpn = TypedProfile(LinkType.OpenVPN, ovpnProfile("remote $name 1194\n"))
    private val wireGuard = TypedProfile(LinkType.WireGuard, profile(name))
    private val link = TypedProfile(LinkType.Reality, realityLink(name))
    private val hold = LinkOptions(hold = true)
    private suspend fun OneTunnel.fails(profile: TypedProfile, options: LinkOptions, s: System) = assertFailsWith<LinkFailed> { connect(profile, options, s) }.why

    @Test fun whereTheNameIsAskedForGoesByWhetherAnythingGetsThrough() = test { s, t ->
        s.leads[name] = "198.51.100.9"
        t.connect(openVpn, LinkOptions(), s); assertEquals(listOf("usual $name"), s.asked); assertEquals(listOf(Ready.OPENVPN), s.loaded)
        s.openVpn.connect(); s.asked.clear(); t.connect(openVpn, hold, s); assertEquals(listOf("usual $name"), s.asked)
        s.openVpn.connect(); s.openVpn.end(-10); s.asked.clear(); s.opened = 0
        for (it in listOf(openVpn, link)) { t.connect(it, hold, s); assertEquals(listOf("under $name"), s.asked, it.type.id); s.asked.clear(); if (it == openVpn) s.openVpn.end(-10) }
        assertEquals(0, s.opened); assertEquals(Native.XRAY, s.loaded.last())
    }

    /** A TV, whose profiles come from someone else: only WireGuard's server may be on its own network, whichever way its name is asked for. */
    @Test fun aServerAtHomeIsFoundWhereNothingGetsOutToo() = test { s, t ->
        s.fromOutside = true; s.leads[name] = "192.168.1.5"; val awg = TypedProfile(LinkType.AmneziaWG, wireGuard.text.replace("[Peer]", STANDARD + "[Peer]"))
        assertEquals(LinkFailed.Why.NoName, t.fails(openVpn, LinkOptions(), s))
        for (it in listOf(wireGuard, awg)) { t.shutAgain(LinkType.OpenVPN, hold, s); t.connect(it, hold, s); assertEquals(0, s.opened); assertNotNull(s.goLibrary.running); t.down(); s.opened = 0 }
        for (it in listOf(openVpn, link)) { t.shutAgain(LinkType.OpenVPN, hold, s); assertEquals(LinkFailed.Why.NoName, t.fails(it, hold, s)); assertTrue(t.shut) }
    }

    @Test fun afterTheAppWasEndedOpenVpnIsShutBeforeAnythingElse() = test { s, t ->
        // the name isn't found, and that is what is said
        assertEquals(LinkFailed.Why.NoName, t.fails(openVpn, hold, s)); assertEquals(listOf("come", "tun 1", "name"), s.log); assertEquals(listOf("under $name"), s.asked)
        assertTrue(t.shut); assertNotNull(s.now); assertEquals(LinkFailed.Why.NoName, t.stats()!!.over!!.why)
        // nor is it opened by what can't be used, or by the next one
        assertEquals(LinkFailed.Why.Other, t.fails(TypedProfile(LinkType.OpenVPN, "?"), hold, s)); assertTrue(t.shut); assertEquals(LinkFailed.Why.Other, t.stats()!!.over!!.why)
        // nor by a library that can't be loaded, which is said too
        s.leads[name] = "198.51.100.9"; assertEquals(LinkFailed.Why.NoName, t.fails(openVpn.copy(text = openVpn.text.replace(name, "gone.example.org")), hold, s))
        s.loading = { throw UnsatisfiedLinkError() }; assertEquals(LinkFailed.Why.Other, t.fails(openVpn, hold, s)); assertEquals(LinkFailed.Why.Other, t.stats()!!.over!!.why); s.loading = {}
        t.connect(openVpn, hold, s); assertEquals(0, s.opened); s.openVpn.connect(); assertFalse(t.shut); assertNull(t.stats()!!.over)
        t.down(); assertTrue(s.open.isEmpty())
        // a first one that isn't found puts nothing up
        s.leads.clear(); s.log.clear(); assertEquals(LinkFailed.Why.NoName, t.fails(openVpn, LinkOptions(), s)); assertEquals(listOf("name"), s.log); assertFalse(t.shut)
    }

    /** They come back as they always did: the name first, asked for as every app does, and Android only when it's found. */
    @Test fun afterTheAppWasEndedTheOtherTypesBeginWithTheName() = runTest {
        for (it in listOf(wireGuard, TypedProfile(LinkType.AmneziaWG, wireGuard.text.replace("[Peer]", STANDARD + "[Peer]")), link, TypedProfile(LinkType.Hysteria2, hysteriaLink(name)), TypedProfile(LinkType.Shadowsocks, shadowsocksLink(name)))) {
            val s = System(); val t = OneTunnel(backgroundScope); val id = it.type.id
            // (WireGuard's own library asks Java for its names, the usual way, and not where this sees it: for the tests, names lead where androidHostTest/hosts says)
            val itself = it.type == LinkType.WireGuard || it.type == LinkType.AmneziaWG; val asked = if (itself) emptyList() else listOf("usual $name")
            assertFalse(t.shutAgain(it.type, hold, s), id); assertTrue(s.log.isEmpty(), id)
            repeat(2) { _ -> assertEquals(LinkFailed.Why.NoName, t.fails(it, hold, s), id) }
            assertEquals(asked + asked, s.asked, id); assertEquals(asked.map { "name" } + asked.map { "name" }, s.log, id); assertEquals(0, s.asks, id); assertFalse(t.shut, id); assertNull(s.now, id)
            // found: Android is asked, and there is its own tun
            val there = it.copy(text = it.text.replace(name, "found.example.org")); s.leads["found.example.org"] = "198.51.100.9"; s.log.clear()
            t.connect(there, hold, s); assertEquals(1, s.asks, id); assertEquals(listOf("come", "tun 1", "go start"), s.log.filter { l -> l != "name" }.map { l -> l.substringBefore(" +") }, id); t.down()
        }
    }

    /** Another VPN app takes the place of what lets nothing out: it keeps it, at whatever point that is. */
    @Test fun whatAnotherVpnAppTookIsNotTakenBack() = test { s, t ->
        suspend fun taken(what: String, profile: TypedProfile = openVpn) {
            s.asks = 0; s.log.clear(); assertEquals(LinkFailed.Why.TakenOver, t.fails(profile, hold, s), what)
            assertEquals(0, s.asks, what); assertTrue(s.taken, what); assertFalse(t.shut, what); assertNull(t.stats(), what); assertFalse(s.log.any { it.startsWith("tun") || it.endsWith("start") }, "$what ${s.log}")
            t.over(); t.down(); assertTrue(s.open.isEmpty(), what); s.asking = {}; s.loading = {}; s.taken = false
        }
        for (it in listOf(openVpn, wireGuard, link)) {
            // while the name is looked up: not found, and found
            for (leads in listOf(null, "198.51.100.9")) {
                if (leads == null) s.leads.clear() else s.leads[name] = leads
                assertTrue(t.shutAgain(LinkType.OpenVPN, hold, s)); s.asking = { s.take() }; taken("${it.type} $leads", it)
            }
            // and after it, with the service's end seen to already
            t.shutAgain(LinkType.OpenVPN, hold, s); s.loading = { s.take(); t.over() }; taken("${it.type} loading", it)
        }
        // the empty one was only put up by this very call
        s.asking = { s.asks = 0; s.take() }; assertEquals(LinkFailed.Why.TakenOver, t.fails(openVpn, hold, s)); assertEquals(0, s.asks); t.down(); s.asking = {}
        // Connect after that, which is a first one, does ask
        s.leads[name] = "198.51.100.9"; t.connect(openVpn, LinkOptions(), s); assertEquals(1, s.asks); assertNotNull(s.now)
    }

    @Test fun itCanBeShutBeforeThereIsAProfile() = test { s, t ->
        assertTrue(t.shutAgain(LinkType.OpenVPN, LinkOptions(except = setOf("org.a", "org.gone"), hold = true), s)); assertTrue(t.shut); assertEquals(listOf("come", "tun 1 -org.a"), s.log)
        assertTrue(t.shutAgain(LinkType.OpenVPN, LinkOptions(), s)); assertEquals(2, s.log.size); t.down(); assertNull(s.now)
        // what is connected isn't touched
        s.leads[name] = "198.51.100.9"; t.connect(link, LinkOptions(), s); val now = s.now; assertFalse(t.shutAgain(LinkType.OpenVPN, hold, s)); assertEquals(now, s.now); assertFalse(t.shut); t.down()
        s.may = false; assertEquals(LinkFailed.Why.NotAllowed, assertFailsWith<LinkFailed> { t.shutAgain(LinkType.OpenVPN, hold, s) }.why); assertFalse(t.shut)
    }

    /** With real threads: a name server that says nothing, and Disconnect. */
    @Test fun whatIsCalledOffStartsNothing() = runBlocking {
        // (as a first one WireGuard's library looks the name up by itself, in the same place, where it can't be kept waiting here)
        for ((it, held) in listOf(openVpn to false, link to false, openVpn to true, wireGuard to true, link to true)) {
            val s = System(); val t = OneTunnel(CoroutineScope(SupervisorJob() + Dispatchers.IO)); s.leads[name] = "198.51.100.9"
            if (held) t.shutAgain(LinkType.OpenVPN, hold, s)
            val inside = CountDownLatch(1); val lets = CountDownLatch(1); val back = CountDownLatch(1)
            s.asking = { inside.countDown(); lets.await(20, TimeUnit.SECONDS); back.countDown() }
            val up = async(Dispatchers.Default) { runCatching { t.connect(it, if (held) hold else LinkOptions(), s) }.exceptionOrNull() }
            assertTrue(inside.await(20, TimeUnit.SECONDS)); val began = java.lang.System.nanoTime()
            t.callOff(); val why = up.await(); t.down()
            assertTrue(java.lang.System.nanoTime() - began < 1_000_000_000, "${it.type} waited"); assertEquals(LinkFailed.Why.Dismissed, (why as LinkFailed).why)
            assertNull(s.now); assertTrue(s.open.isEmpty())
            // the answer comes after all
            s.log.clear(); lets.countDown(); assertTrue(back.await(20, TimeUnit.SECONDS)); delay(50)
            assertTrue(s.log.isEmpty(), "${s.log}"); assertNull(s.now); assertNull(s.goLibrary.running); assertNull(s.openVpn.calls)
            // and the next one isn't called off by that
            s.asking = {}; t.connect(link, LinkOptions(), s); assertNotNull(s.now); t.down()
        }
    }

    @Test fun calledOffWhileAndroidMakesTheTunItIsGoneAgain() = test { s, t ->
        s.leads[name] = "198.51.100.9"; s.making = { t.callOff() }
        for (it in listOf(openVpn, wireGuard.copy(text = profile("198.51.100.9")), link)) {
            s.log.clear(); assertEquals(LinkFailed.Why.Dismissed, t.fails(it, LinkOptions(), s)); assertNull(s.now); assertTrue(s.open.isEmpty())
            assertFalse(s.log.any { l -> l.endsWith("start") }, "${s.log}"); assertEquals("leave", s.log.last())
        }
        s.log.clear(); assertEquals(LinkFailed.Why.Dismissed, assertFailsWith<LinkFailed> { t.shutAgain(LinkType.OpenVPN, hold, s) }.why); assertFalse(t.shut); assertNull(s.now)
        // where nothing gets out it's another connection that is wanted, or [down] comes next: it's not this that opens it
        s.making = {}; t.shutAgain(LinkType.OpenVPN, hold, s); s.opened = 0
        fun nothing(it: TypedProfile) { assertTrue(t.shut); assertEquals(0, s.opened); assertNull(s.goLibrary.running, it.type.id); assertNull(s.openVpn.calls, it.type.id) }
        s.asking = { t.callOff() }; for (it in listOf(openVpn, link)) { assertEquals(LinkFailed.Why.Dismissed, t.fails(it, hold, s)); nothing(it) }
        // nor does anything start when the name was there already
        s.asking = {}; s.loading = { t.callOff() }; for (it in listOf(openVpn, link)) { assertEquals(LinkFailed.Why.Dismissed, t.fails(it, hold, s)); nothing(it) }
    }

    /** The one that lets nothing out is replaced, Android takes its time, and nobody wants the rest any more. */
    @Test fun calledOffWhileAndroidMakesTheTunInItsPlaceNothingStarts() = test { s, t ->
        s.leads[name] = "198.51.100.9"
        for ((it, options) in listOf(link to hold, wireGuard to hold, openVpn to LinkOptions(hold = true))) {
            // (OpenVPN needs another tun only when an app is to use the VPN that didn't)
            t.shutAgain(LinkType.OpenVPN, if (it == openVpn) hold.copy(except = setOf("org.a")) else hold, s); val before = s.now; s.opened = 0; s.log.clear()
            s.making = { t.callOff() }; assertEquals(LinkFailed.Why.Dismissed, t.fails(it, options, s)); s.making = {}
            assertTrue(t.shut, it.type.id); assertTrue(s.now != before && s.now != null, it.type.id); assertEquals(setOf(s.now), s.open); assertEquals(0, s.opened)
            assertNull(s.goLibrary.running); assertNull(s.openVpn.calls); assertFalse(s.log.any { l -> l.endsWith("start") }, "${s.log}")
            // another server chosen in that moment: nothing gets out on the way to that either
            t.connect(link, hold, s); assertEquals(0, s.opened, it.type.id); assertNotNull(s.goLibrary.running); t.down()
        }
    }

    @Test fun whatGoesWrongFromThereOpensNothing() = test { s, t ->
        suspend fun fails(next: Ready, why: LinkFailed.Why? = null) {
            val e = runCatching { t.up(next, s, false) }.exceptionOrNull()!!
            if (why != null) assertEquals(why, (e as LinkFailed).why)
            t.failed(e as? LinkFailed ?: LinkFailed(LinkFailed.Why.Other))
            assertTrue(t.shut); assertNotNull(s.now); assertEquals(setOf(s.now), s.open); assertEquals(why ?: LinkFailed.Why.Other, t.stats()!!.over!!.why)
        }
        over(s, t)
        // the name isn't found
        assertTrue(t.shut(null, s)); t.failed(LinkFailed(LinkFailed.Why.NoName)); assertEquals(LinkFailed.Why.NoName, t.stats()!!.over!!.why); assertTrue(t.shut)
        s.openVpn.answer = -2; fails(ovpn(), LinkFailed.Why.Profile); s.openVpn.answer = 0
        s.goLibrary.answer = -3; fails(wg(), LinkFailed.Why.NoName); s.goLibrary.answer = 1
        // Android has no number, no tun, or doesn't take the apps
        s.full = true; fails(wg()); s.full = false
        s.making = { throw SecurityException() }; fails(wg()); s.making = {}
        fails(wg(LinkProfile.Apps(listOf("org.gone"), emptyList())))
        assertEquals(0, s.opened); assertFalse("leave" in s.log)
        // and then it works
        t.up(wg(), s, false); assertNull(t.stats()!!.over); assertEquals(0, s.opened)
    }

    @Test fun afterTheAppWasEndedItIsShutBeforeTheNameIsLookedUp() = test { s, t ->
        val empty = TunSpec.meanwhile(everyone)
        assertFalse(t.shut(null, s)); assertTrue(s.log.isEmpty())
        assertTrue(t.shut(empty, s)); assertEquals(listOf("come", "tun 1"), s.log); assertTrue(t.shut)
        t.failed(LinkFailed(LinkFailed.Why.NoName)); assertEquals(LinkFailed.Why.NoName, t.stats()!!.over!!.why)
        assertTrue(t.shut(empty, s)); assertEquals(2, s.log.size)
        t.up(ovpn(), s, true); assertEquals(1, s.now); s.openVpn.connect(); assertEquals(0, s.opened); assertEquals(setOf(s.now), s.open)
        // what is connected isn't touched by it
        assertFalse(t.shut(empty, s)); assertNotNull(s.openVpn.calls)
        t.down(); assertTrue(s.open.isEmpty())
        // Android doesn't let it: nothing is left
        s.may = false; assertEquals(LinkFailed.Why.NotAllowed, assertFailsWith<LinkFailed> { t.shut(empty, s) }.why); assertFalse(t.shut)
    }

    @Test fun aFirstOneIsNotShut() = test { s, t ->
        t.up(ovpn(), s, false); assertFalse(t.shut); assertFalse(t.shut(null, s)); assertNotNull(s.openVpn.calls)
        // (as before: down, and then the next one)
        s.log.clear(); t.up(wg(), s, false); assertEquals(listOf("ovpn stop", "leave", "come"), s.log.take(3))
    }

    @Test fun whileItIsBeingMadeAnewItIsShutToo() = test { s, t ->
        t.up(ovpn(), s, false); s.openVpn.connect(); assertFalse(t.shut)
        s.openVpn.calls!!.event(OpenVpnNative.RECONNECTING); assertTrue(t.shut)
        s.openVpn.calls!!.event(OpenVpnNative.CONNECTED); assertFalse(t.shut)
        s.openVpn.calls!!.event(OpenVpnNative.RECONNECTING); s.opened = 0
        assertTrue(t.shut(null, s)); assertNotNull(t.stats()!!.over); t.up(wg(), s, false); assertEquals(0, s.opened); assertEquals(setOf(s.goLibrary.running), s.open)
    }

    @Test fun aTunThatComesLateToOneThatIsShutIsTheOneThatStays() = test { s, t ->
        t.up(ovpn(), s, false); s.openVpn.connect(); s.openVpn.calls!!.event(OpenVpnNative.RECONNECTING); s.opened = 0
        val inside = CountDownLatch(1); val lets = CountDownLatch(1)
        s.making = { inside.countDown(); assertTrue(lets.await(20, TimeUnit.SECONDS)) }
        val library = thread { s.openVpn.establish() }
        assertTrue(inside.await(20, TimeUnit.SECONDS)); s.openVpn.stopping = OpenVpnNative.NOT_YET
        assertTrue(t.shut(null, s)); assertFailsWith<LinkFailed> { t.up(wg(), s, false) }; assertTrue(t.shut)
        // Android puts it in the place of the one before, and the library, which was told to stop, closes its own number
        lets.countDown(); library.join(20_000); s.openVpn.stopping = 0; s.making = {}
        assertNotNull(s.now); assertEquals(0, s.opened); assertTrue(t.shut)
        t.up(wg(), s, false); assertEquals(0, s.opened); assertEquals(setOf(s.goLibrary.running), s.open)
    }

    @Test fun anotherVpnAppCanStillTakeItsPlace() = test { s, t ->
        t.up(ovpn(), s, false); s.openVpn.connect(); s.openVpn.end(-14); assertNotNull(t.stats()!!.over)
        s.places.last().ends++; assertNull(t.stats()); assertFalse(t.shut)
        t.over(); runCurrent(); assertTrue(s.open.isEmpty()); assertEquals("leave", s.log.last())
        over(s, t); assertTrue(t.shut(null, s)); s.places.last().ends++; assertNull(t.stats()); assertFalse(t.shut)
        t.up(wg(), s, false); assertEquals(setOf(s.goLibrary.running), s.open); assertNotNull(t.stats())
    }

    @Test fun aCallThatIsStuckHoldsUpEveryType() = test { s, t ->
        t.up(ovpn(), s, false)
        // Android keeps the library waiting for its tun, and the person disconnects
        val inside = CountDownLatch(1); val lets = CountDownLatch(1)
        s.making = { inside.countDown(); assertTrue(lets.await(20, TimeUnit.SECONDS)) }
        var made: Boolean? = null
        val library = thread { made = s.openVpn.establish() }
        assertTrue(inside.await(20, TimeUnit.SECONDS))
        s.openVpn.stopping = OpenVpnNative.NOT_YET
        t.down(); s.log.clear()
        for (next in listOf(wg(), ovpn(), wg())) {
            val e = assertFailsWith<LinkFailed> { t.up(next, s, false) }
            assertEquals(LinkFailed.Why.Other, e.why); assertNull(e.sentence)
        }
        // (nothing was put up that the old call could take the place of)
        assertEquals(List(3) { "ovpn stop" }, s.log); assertNull(t.stats())
        // it comes back after all: its tun is gone at once, and the next one can be put up
        lets.countDown(); library.join(20_000); assertEquals(false, made); assertTrue(s.open.isEmpty())
        s.making = {}; s.openVpn.stopping = 0
        t.up(wg(), s, false); assertEquals(setOf(s.goLibrary.running), s.open); assertNotNull(t.stats())
        s.log.clear(); t.up(wg(), s, false); assertFalse("ovpn stop" in s.log)
    }
}
