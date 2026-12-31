package local.vpnsync.link

import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import local.vpnsync.Strings
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets

/** What is decided and said while the app isn't open: after the phone started, on its notification and its tile. */
@OptIn(ExperimentalCoroutinesApi::class)
class LinkAwayTest {
    @AfterTest fun reset() { Strings.language = Strings.Language.System }

    /** One process of the app: another one with the same [prefs] is the app after it was ended. */
    private class Fx(val scope: TestScope, setUp: Boolean = true, val prefs: MemoryPrefs = MemoryPrefs(), val secrets: MemorySecrets = MemorySecrets()) {
        init {
            Strings.language = Strings.Language.English
            if (setUp) { prefs.setString("this.profiles", "[\"Lab/phone\"]"); secrets.set("this.Lab", profile(TOKYO)) }
        }
        val now = { scope.testScheduler.currentTime + 1_800_000_000_000L }
        val engine = FakeEngine(now); val alive = mutableListOf<Boolean>()
        val d = ThisDevice(prefs, secrets, engine, scope.backgroundScope, now, { alive += it })
        var looked = 0
        fun press() = d.tilePress { looked++; engine.allowed() }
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
        assertEquals(LinkNote.TakenOver, a.d.note); assertEquals(listOf(true, false), a.alive); assertNull(a.d.phoneNotice())
        // and it doesn't take the VPN back, not after the next start either
        val b = a.again(); b.boot(5); runCurrent(); assertFalse(b.d.on)
    }

    @Test fun theTile() = runTest {
        val none = Fx(this, setUp = false)
        assertEquals(TilePress.Open, none.press()); assertEquals(0, none.looked); assertEquals("Set Up…", none.d.tileLine())
        val a = Fx(this)
        a.engine.may = false; assertEquals(TilePress.Open, a.press())
        a.engine.may = true; assertEquals(TilePress.Connect, a.press()); assertEquals("Not connected", a.d.tileLine())
        a.engine.slow = 500; a.d.connect(); runCurrent()
        assertEquals("Connecting…", a.d.tileLine()); assertEquals(TilePress.Disconnect, a.press())
        advanceTimeBy(600); assertEquals("Lab", a.d.tileLine())
        // off whatever else is the matter
        a.engine.may = false; a.looked = 0; assertEquals(TilePress.Disconnect, a.press()); assertEquals(0, a.looked)
    }

    @Test fun theTileWithAlwaysOnOpensTheApp() = runTest {
        val a = Fx(this)
        a.engine.keptOn = true; a.d.connect(); advanceTimeBy(1_100)
        assertEquals(TilePress.Open, a.press())
        a.d.disconnect(); runCurrent()
    }

    @Test fun theNotification() = runTest {
        val a = Fx(this)
        assertNull(a.d.phoneNotice())
        a.engine.answers = false; a.d.connect(); runCurrent()
        assertEquals(LinkNotice("Connecting…", "Asking Lab…"), a.d.phoneNotice())
        advanceTimeBy(LinkModel.PATIENCE_MS + 1_000)
        assertEquals("No Answer", a.d.phoneNotice()!!.title); assertTrue(a.d.phoneNotice()!!.text!!.startsWith("Lab isn't answering.")); assertEquals("No Answer", a.d.tileLine())
        a.engine.answers = true; advanceTimeBy(1_100)
        assertEquals("Connected through Lab", a.d.phoneNotice()!!.title)
        a.d.disconnect(); assertNull(a.d.phoneNotice())
    }

    @Test fun oneThatIsOverSaysWhyAndWhatThatMeans() = runTest {
        val a = Fx(this); a.d.connect(); advanceTimeBy(1_100)
        a.engine.over = LinkFailed(LinkFailed.Why.Other, sentence = "The server ended the connection. Connect again."); advanceTimeBy(1_100)
        assertEquals(LinkNotice("No Answer", "The server ended the connection. Connect again. Until it's connected again, or you disconnect, this phone has no internet."), a.d.phoneNotice())
        assertEquals("No Answer", a.d.tileLine()); assertEquals(TilePress.Disconnect, a.press())
        a.engine.keptOn = true; advanceTimeBy(1_100)
        assertTrue(a.d.phoneNotice()!!.text!!.endsWith("To get out, turn off Always-on VPN in VPN settings.")); assertEquals(TilePress.Open, a.press())
        // it was to connect again, and the server's name isn't found
        a.engine.keptOn = false; a.engine.keepsShut = true; a.engine.dead = true; a.d.tryAgain(); advanceTimeBy(60_000)
        assertEquals("The server's name wasn't found. Is this phone online? Until it's connected again, or you disconnect, this phone has no internet.", a.d.phoneNotice()!!.text)
        a.d.disconnect(); runCurrent(); assertNull(a.d.phoneNotice()); assertNull(a.d.overNotice())
    }

    private val clock = { at: Long -> "at ${(at - 1_800_000_000_000L) / 1000}" }

    @Test fun theFigures() = runTest {
        val a = Fx(this)
        a.engine.received = 1_288_490_189; a.engine.sent = 356_515_840; a.d.connect(); runCurrent()
        // one look: totals, and no speed yet
        assertEquals(
            LinkNotice("Connected through Lab", "↓ 1.2 GB  ↑ 340 MB", a.d.since, "Received 1.2 GB\nSent 340 MB\nThis phone is phone\nConnected since at 0"),
            a.d.phoneNotice(clock = clock),
        )
        a.engine.received += 358_400; a.engine.sent += 2_048; advanceTimeBy(LinkModel.LOOK_MS + 1)
        assertEquals("Received 1.2 GB, 350 KB/s now\nSent 340 MB, 2 KB/s now\nThis phone is phone\nConnected since at 0", a.d.phoneNotice(clock = clock)!!.more)
        // nothing went either way since the last look
        advanceTimeBy(LinkModel.LOOK_MS)
        assertTrue(a.d.phoneNotice()!!.more!!.startsWith("Received 1.2 GB, 0 B/s now\n"))
        // the counters began again: never below zero
        a.engine.received = 10; a.engine.sent = 0; advanceTimeBy(LinkModel.LOOK_MS)
        assertEquals("↓ 10 bytes  ↑ 0 B", a.d.phoneNotice()!!.text)
        assertEquals(LinkSpeed(0.0, 0.0), a.d.speed)
        // and without the figures there's only what is news
        assertEquals(LinkNotice("Connected through Lab", null, a.d.since), a.d.phoneNotice(figures = false))
        a.d.disconnect(); runCurrent()
    }

    @Test fun theNoticeNamesATypeThatIsNotWireGuard() = runTest {
        Strings.language = Strings.Language.English
        val prefs = MemoryPrefs(); val secrets = MemorySecrets()
        prefs.setString("this.profiles", "[\"Lab/phone\"]")
        prefs.setString("this.types", """{"Lab/phone":{"use":"amneziawg","has":["wireguard","amneziawg"]}}""")
        secrets.set("this.Lab", profile(TOKYO)); secrets.set("this/amneziawg/Lab", profile(TOKYO, "disguised"))
        val now = { testScheduler.currentTime + 1_800_000_000_000L }
        val d = ThisDevice(prefs, secrets, TypedEngine(FakeEngine(now)), backgroundScope, now)
        d.connect(); runCurrent()
        val named = d.phoneNotice(clock = clock)!!
        assertEquals("Connected through Lab", named.title)
        assertEquals("Received 1 byte\nSent 2 bytes\nThis phone is phone\nWith AmneziaWG\nConnected since at 0", named.more)
        d.useType(d.entry("Lab")!!, LinkType.WireGuard); runCurrent()
        assertFalse("With " in d.phoneNotice()!!.more!!)
        d.disconnect(); runCurrent()
    }

    @Test fun theNoticeNamesALinksType() = runTest {
        Strings.language = Strings.Language.English
        val prefs = MemoryPrefs(); val secrets = MemorySecrets()
        prefs.setString("this.profiles", "[\"Lab/phone\"]")
        prefs.setString("this.types", """{"Lab/phone":{"use":"reality","has":["reality"]}}""")
        secrets.set("this/reality/Lab", realityLink())
        val now = { testScheduler.currentTime + 1_800_000_000_000L }
        val d = ThisDevice(prefs, secrets, TypedEngine(FakeEngine(now)), backgroundScope, now)
        d.connect(); runCurrent()
        assertEquals("Received 1 byte\nSent 2 bytes\nThis phone is phone\nWith Reality\nConnected since at 0", d.phoneNotice(clock = clock)!!.more)
        d.disconnect(); runCurrent()
    }

    @Test fun noFiguresWhenNotConnected() = runTest {
        val a = Fx(this)
        a.engine.answers = false; a.d.connect(); runCurrent()
        assertNull(a.d.phoneNotice()!!.since); assertNull(a.d.phoneNotice()!!.more)
        advanceTimeBy(LinkModel.PATIENCE_MS + 1_000)
        assertNull(a.d.phoneNotice()!!.since); assertNull(a.d.phoneNotice()!!.more)
        a.d.disconnect(); runCurrent()
    }

    @Test fun speedFromTwoLooks() {
        val a = LinkStats(1_000, 500, 0)
        assertEquals(LinkSpeed(1_000.0, 250.0), linkSpeed(a, LinkStats(3_000, 1_000, 0), 2_000))
        assertEquals(LinkSpeed(0.0, 0.0), linkSpeed(a, LinkStats(0, 0, 0), 1_000))
        assertNull(linkSpeed(a, a, 0))
        assertNull(linkSpeed(a, a, -5_000))          // (the clock was set back)
        assertNull(linkSpeed(a, LinkStats(9_000_000, 500, 0), 3_600_000))          // (it slept)
    }
}
