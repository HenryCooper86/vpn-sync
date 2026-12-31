package local.vpnsync.link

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
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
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
            override fun tell(spec: TunSpec) {}
            override fun establish(): OwnTun? {
                if (!may) return null
                making()
                val n = ++last
                numbers += n; now = n
                log += "tun $n ${told.joinToString("")}".trim()
                return Own(n)
            }
        }

        override fun allowed() = may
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
        val said = mutableListOf<String>()
        val spec = TunSpec.meanwhile(LinkProfile.Apps(emptyList(), listOf("org.a", "org.gone", "org.b")))
        makeTun(spec, { true }, object : TunBuilder {
            override fun leaveOut(app: String) { if (app == "org.gone") throw notInstalled(); said += "-$app" }
            override fun letIn(app: String) { said += "+$app" }
            override fun tell(spec: TunSpec) { said += spec.routes.joinToString { "${it.address.hostAddress}/${it.prefix}" } }
            override fun establish(): OwnTun? { said += "made"; return null }
        })
        assertEquals(listOf("-org.a", "-org.b", "0.0.0.0/0", "made"), said)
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
