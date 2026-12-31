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
        /** Runs while Android makes a tun. */
        var making: () -> Unit = {}
        val apps = mutableSetOf("me", "org.a", "org.b")
        val places = mutableListOf<Service>()

        fun close(n: Int) { numbers -= n; if (now == n && n !in numbers) now = null }

        private inner class Own(val n: Int) : OwnTun {
            override fun detach() = n
            override fun again(): OwnTun { numbers += n; return Own(n) }
            override fun close() = this@System.close(n)
        }

        inner class Service : Place {
            override var ends = 0
            override val keptOn = false
            override val blocks = false
            override fun protect(socket: Int) = true
            /** [TunnelService.tun], with Android's own no to an app that isn't there. */
            override fun tun(spec: TunSpec, still: () -> Boolean): OwnTun? {
                val told = mutableListOf<String>()
                tellApps(spec.apps, leaveOut = { (it in apps).also { yes -> if (yes) told += "-$it" } }, letIn = { (it in apps).also { yes -> if (yes) told += "+$it" } })
                if (!may || !still()) return null
                making()
                val n = ++last
                numbers += n; now = n
                log += "tun $n ${told.joinToString("")}".trim()
                if (still()) return Own(n)
                close(n); return null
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
        val said = mutableListOf<String>()
        tellApps(LinkProfile.Apps(listOf("me", "gone", "org.a"), emptyList()), { error("") }) { said += it; it != "gone" }
        assertEquals(listOf("me", "gone", "org.a"), said)
        tellApps(everyone, { error("") }) { error("") }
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
        // connecting again: a new first try, which takes the empty one's place
        t.up(ovpn(), s, true); assertNull(t.stats()!!.over); assertNotNull(s.now); assertEquals(1, s.open.size)
        s.openVpn.end(-11); assertEquals(openVpnFailed(-11).sentence, t.stats()!!.over!!.sentence); assertNotNull(s.now)
        t.down(); assertNull(s.now); assertTrue(s.open.isEmpty()); assertNull(t.stats())
    }

    @Test fun anotherVpnAppCanStillTakeItsPlace() = test { s, t ->
        t.up(ovpn(), s, false); s.openVpn.connect(); s.openVpn.end(-14); assertNotNull(t.stats()!!.over)
        s.places.last().ends++; assertNull(t.stats())
        t.over(); runCurrent(); assertTrue(s.open.isEmpty()); assertEquals("leave", s.log.last())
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
