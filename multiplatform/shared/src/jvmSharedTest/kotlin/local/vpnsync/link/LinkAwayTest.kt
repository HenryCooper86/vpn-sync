package local.vpnsync.link

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets

/** What is decided while the app isn't open: after the phone started, and when it was ended. */
@OptIn(ExperimentalCoroutinesApi::class)
class LinkAwayTest {
    /** One process of the app: another one with the same [prefs] is the app after it was ended. */
    private class Fx(val scope: TestScope, setUp: Boolean = true, val prefs: MemoryPrefs = MemoryPrefs(), val secrets: MemorySecrets = MemorySecrets()) {
        init {
            if (setUp) { prefs.setString("this.profiles", "[\"Lab/phone\"]"); secrets.set("this.Lab", profile(TOKYO)) }
        }
        val now = { scope.testScheduler.currentTime + 1_800_000_000_000L }
        val engine = FakeEngine(now); val alive = mutableListOf<Boolean>()
        val d = ThisDevice(prefs, secrets, engine, scope.backgroundScope, now, { alive += it })
        fun again() = Fx(scope, setUp = false, prefs, secrets)
        /** As Android's word that it started, with its [count] of starts, has the app do. */
        fun boot(count: Int) = d.connectAgain(startedSince(prefs, "this.boot", count))
    }

    @Test fun startsAreCounted() {
        val p = MemoryPrefs()
        assertFalse(startedSince(p, "b", 7))          // (never asked before: not known)
        assertFalse(startedSince(p, "b", 7))
        assertTrue(startedSince(p, "b", 8)); assertFalse(startedSince(p, "b", 8))
        assertTrue(startedSince(p, "b", 1))          // (the count began anew)
        assertFalse(startedSince(p, "other", 1))
    }

    @Test fun connectsAfterTheStartOnlyWhenChosen() = runTest {
        val a = Fx(this); a.boot(4); a.d.connectAtStart(true); a.d.connect(); runCurrent()
        val b = a.again(); b.boot(5); runCurrent()
        assertEquals(LinkState.Connected, b.d.link); assertEquals(0, b.engine.asked); assertEquals(listOf(true), b.alive)
        // not chosen: off, and it stays off when the app is opened after that
        b.d.connectAtStart(false)
        val c = b.again(); c.boot(6); runCurrent(); assertFalse(c.d.on)
        c.boot(6); runCurrent(); assertFalse(c.d.on); assertTrue(c.alive.isEmpty())
    }

    @Test fun connectsAgainWhenOnlyTheAppWasEnded() = runTest {
        val a = Fx(this); a.boot(4); a.d.connect(); runCurrent()
        val b = a.again(); b.boot(4); runCurrent(); assertEquals(LinkState.Connected, b.d.link)
        // disconnected by the person: it stays so
        b.d.disconnect(); runCurrent()
        val c = b.again(); c.d.connectAtStart(true); c.boot(5); runCurrent(); assertFalse(c.d.on)
    }

    @Test fun afterTheStartWithoutAndroidsYesNothingIsAsked() = runTest {
        val a = Fx(this); a.boot(4); a.d.connectAtStart(true); a.d.connect(); runCurrent()
        val b = a.again(); b.engine.may = false; b.boot(5); runCurrent()
        assertFalse(b.d.on); assertEquals(0, b.engine.asked); assertTrue(b.alive.isEmpty())
    }

    @Test fun anotherVpnTakesOver() = runTest {
        val a = Fx(this); a.d.connectAtStart(true); a.boot(4); a.d.connect(); runCurrent()
        a.engine.up = null; advanceTimeBy(1_100)          // (Android ended our tunnel)
        assertEquals(LinkNote.TakenOver, a.d.note); assertEquals(listOf(true, false), a.alive)
        // and it doesn't take the VPN back, not after the next start either
        val b = a.again(); b.boot(5); runCurrent(); assertFalse(b.d.on)
    }
}
