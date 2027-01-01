package local.vpnsync.tv

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import local.vpnsync.link.LinkEngine
import local.vpnsync.link.LinkFailed
import local.vpnsync.link.LinkOptions
import local.vpnsync.link.LinkType
import local.vpnsync.link.PRIVATE
import local.vpnsync.link.STRONGER
import local.vpnsync.link.TypedProfile
import local.vpnsync.link.awgProfile
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets
import local.vpnsync.link.LinkState
import local.vpnsync.link.hysteriaLink
import local.vpnsync.link.ovpnProfile
import local.vpnsync.link.realityLink
import local.vpnsync.link.shadowsocksLink

/** What the TV app says and does about its connection, on a made-up tunnel and clock. */
@OptIn(ExperimentalCoroutinesApi::class)
class TvModelTest {
    /** A tunnel that answers when [answers] says so. */
    class FakeTunnel(val now: () -> Long) : TvTunnel {
        var may = true; var says = true; var asked = 0
        var answers = true; var up: String? = null; var slow = 0L
        val log = mutableListOf<String>(); val fail = ArrayDeque<TvTunnelFailed.Why>()
        private var answered = 0L
        var over: LinkFailed? = null
        override fun allowed() = may
        override suspend fun ask(): Boolean { asked++; may = says; return says }
        override suspend fun up(conf: String) {
            delay(slow)
            fail.removeFirstOrNull()?.let { log += "fail"; throw TvTunnelFailed(it) }
            up = conf; answered = 0; log += "up"
        }
        override suspend fun down() { up = null; log += "down" }
        override suspend fun stats(): TvStats? { if (up == null) return null; if (answers) answered = now(); return TvStats(1, 2, if (over != null) 0 else answered, over = over) }
    }

    /** A tunnel that can AmneziaWG too. */
    class BothTunnel(val inner: FakeTunnel) : LinkEngine by inner {
        override val types = setOf(LinkType.WireGuard, LinkType.AmneziaWG)
        override suspend fun up(profile: TypedProfile, options: LinkOptions) = inner.up(profile.text)
    }

    /** A tunnel that takes all a TV can. */
    class AllTunnel(val inner: FakeTunnel) : LinkEngine by inner {
        override val types = LinkType.entries.toSet()
        override suspend fun up(profile: TypedProfile, options: LinkOptions) = inner.up(profile.text)
    }

    private class All(val scope: TestScope, val prefs: MemoryPrefs = MemoryPrefs(), val secrets: MemorySecrets = MemorySecrets()) {
        val tunnel = FakeTunnel { scope.testScheduler.currentTime + 1_800_000_000_000L }
        val m = TvModel(prefs, secrets, AllTunnel(tunnel), scope.backgroundScope, { null }, tunnel.now)
    }

    @Test fun linksAreKeptAndTheTvKeepsItsChoice() = runTest {
        val f = All(this)
        fun sent(text: String) = TvProfile("Tokyo", "tv", text)
        assertTrue(f.m.keep(sent(shadowsocksLink()))); val e = f.m.profiles.single()
        assertEquals(LinkType.Shadowsocks, f.m.use(e)); assertNull(f.secrets.values["tv.Tokyo/tv"])
        f.m.connect(); runCurrent(); assertEquals(shadowsocksLink(), f.tunnel.up); assertEquals("203.0.113.7:8388", f.m.endpoint)
        f.tunnel.log.clear()
        // every other type is kept beside it, and none takes over
        for (text in listOf(CONF, awgProfile(), realityLink(), hysteriaLink(), ovpnProfile())) assertTrue(f.m.keep(sent(text)))
        runCurrent()
        assertEquals(LinkType.entries.toSet(), f.m.has(e)); assertEquals(LinkType.Shadowsocks, f.m.use(e))
        assertEquals(shadowsocksLink(), f.tunnel.up); assertTrue(f.tunnel.log.isEmpty(), "nothing to reconnect for")
        assertEquals(hysteriaLink(), f.secrets.values["tv/hysteria2/Tokyo/tv"]); assertTrue(f.prefs.values.none { "://" in it.value })
        assertEquals(ovpnProfile(), f.secrets.values["tv/openvpn/Tokyo/tv"]); assertTrue(f.prefs.values.none { "BEGIN" in it.value })
        // the link in use, sent again, takes its place and is put up
        val again = shadowsocksLink(host = "203.0.113.8")
        assertTrue(f.m.keep(sent(again))); runCurrent()
        assertEquals(again, f.tunnel.up); assertEquals("203.0.113.8:8388", f.m.endpoint); assertEquals(again, f.secrets.values["tv/shadowsocks/Tokyo/tv"])
        for ((type, text) in listOf(LinkType.Reality to realityLink(), LinkType.Hysteria2 to hysteriaLink(), LinkType.OpenVPN to ovpnProfile())) {
            f.m.useType(e, type); runCurrent(); assertEquals(text, f.tunnel.up)
        }
    }

    @Test fun newKeysSentAsWireGuardDropTheLinksToo() = runTest {
        val f = All(this)
        f.m.keep(TvProfile("Tokyo", "tv", CONF)); f.m.keep(TvProfile("Tokyo", "tv", realityLink())); val e = f.m.profiles.single()
        f.m.useType(e, LinkType.Reality); f.m.connect(); runCurrent()
        assertTrue(f.m.keep(TvProfile("Tokyo", "tv", rekeyed))); runCurrent()
        assertEquals(setOf(LinkType.WireGuard), f.m.has(e)); assertNull(f.secrets.values["tv/reality/Tokyo/tv"]); assertEquals(TvNote.TypeGone, f.m.note); assertNull(f.tunnel.up)
    }

    private class Both(val scope: TestScope, val prefs: MemoryPrefs = MemoryPrefs(), val secrets: MemorySecrets = MemorySecrets()) {
        val tunnel = FakeTunnel { scope.testScheduler.currentTime + 1_800_000_000_000L }
        val m = TvModel(prefs, secrets, BothTunnel(tunnel), scope.backgroundScope, { null }, tunnel.now)
    }

    @Test fun profilesAreKeptByType() = runTest {
        val f = Both(this)
        val wg = TvProfile("Tokyo", "tv", CONF); val awg = TvProfile("Tokyo", "tv", awgProfile())
        assertTrue(f.m.keep(wg)); val e = f.m.profiles.single()
        assertNull(f.prefs.values["tv.types"])
        f.m.connect(); runCurrent(); assertEquals(CONF, f.tunnel.up)
        // another type for the same: both are kept, and the TV uses the new one once that is chosen on it
        assertTrue(f.m.keep(awg)); runCurrent()
        assertEquals(listOf(e), f.m.profiles.toList()); assertEquals(setOf(LinkType.WireGuard, LinkType.AmneziaWG), f.m.has(e)); assertEquals(LinkType.WireGuard, f.m.use(e))
        assertEquals(CONF, f.tunnel.up)
        f.m.useType(e, LinkType.AmneziaWG); runCurrent()
        assertEquals(awg.conf, f.tunnel.up); assertEquals("203.0.113.7:51821", f.m.endpoint)
        assertEquals(CONF, f.secrets.values["tv.Tokyo/tv"]); assertEquals(awg.conf, f.secrets.values["tv/amneziawg/Tokyo/tv"])
        assertTrue(f.prefs.values.none { PRIVATE in it.value })
        // sent again, WireGuard takes the place of the one before; the TV stays with the type it uses
        assertTrue(f.m.keep(wg.copy(conf = "$CONF# new\n"))); runCurrent()
        assertEquals("$CONF# new\n", f.secrets.values["tv.Tokyo/tv"]); assertEquals(awg.conf, f.tunnel.up); assertEquals(LinkType.AmneziaWG, f.m.use(e)); assertEquals(2, f.m.has(e).size)
        val g = Both(this, f.prefs, f.secrets)
        assertEquals(setOf(LinkType.WireGuard, LinkType.AmneziaWG), g.m.has(e)); assertEquals(LinkType.AmneziaWG, g.m.use(e))
        g.m.connect(); runCurrent(); assertEquals(awg.conf, g.tunnel.up)
        g.m.remove(e); runCurrent()
        assertTrue(g.secrets.values.isEmpty()); assertNull(g.prefs.values["tv.types"])
    }

    @Test fun sendingAnotherTypeDoesNotSwitchTheTv() = runTest {
        val f = Both(this)
        val wg = TvProfile("Tokyo", "tv", CONF); val awg = TvProfile("Tokyo", "tv", awgProfile())
        f.m.keep(wg); f.m.keep(awg); val e = f.m.profiles.single()
        assertEquals(LinkType.WireGuard, f.m.use(e))
        f.m.useType(e, LinkType.AmneziaWG); f.m.connect(); runCurrent(); assertEquals(awg.conf, f.tunnel.up)
        f.tunnel.log.clear()
        // the Mac, the iPhone and the command send WireGuard alone
        assertTrue(f.m.keep(wg.copy(conf = "$CONF# new\n"))); runCurrent()
        assertEquals(LinkType.AmneziaWG, f.m.use(e)); assertEquals(awg.conf, f.tunnel.up); assertTrue(f.tunnel.log.isEmpty(), "nothing to reconnect for")
        assertEquals("$CONF# new\n", f.secrets.values["tv.Tokyo/tv"]); assertEquals(LinkState.Connected, f.m.link)
        // the type in use, sent again, is put up
        val again = awg.copy(conf = awgProfile() + "# again\n")
        assertTrue(f.m.keep(again)); runCurrent(); assertEquals(again.conf, f.tunnel.up)
    }

    private val rekeyed = CONF.replace("PrivateKey = $KEY", "PrivateKey = $PRIVATE")

    @Test fun newKeysSentAsWireGuardDropTheOtherTypes() = runTest {
        val f = Both(this)
        f.m.keep(TvProfile("Tokyo", "tv", CONF)); f.m.keep(TvProfile("Tokyo", "tv", awgProfile())); val e = f.m.profiles.single()
        f.m.useType(e, LinkType.AmneziaWG); f.m.connect(); runCurrent()
        // the device's keys were replaced on the server: what the TV had for it gets no answer any more
        assertTrue(f.m.keep(TvProfile("Tokyo", "tv", rekeyed))); runCurrent()
        assertEquals(setOf(LinkType.WireGuard), f.m.has(e)); assertEquals(LinkType.AmneziaWG, f.m.use(e)); assertNull(f.secrets.values["tv/amneziawg/Tokyo/tv"])
        assertEquals(LinkState.Off, f.m.link); assertEquals(TvNote.TypeGone, f.m.note); assertNull(f.tunnel.up)
    }

    @Test fun newKeysWithWireGuardInUseJustDropTheOtherType() = runTest {
        val f = Both(this)
        f.m.keep(TvProfile("Tokyo", "tv", CONF)); f.m.keep(TvProfile("Tokyo", "tv", awgProfile())); val e = f.m.profiles.single()
        f.m.connect(); runCurrent()
        assertTrue(f.m.keep(TvProfile("Tokyo", "tv", rekeyed))); runCurrent()
        assertEquals(setOf(LinkType.WireGuard), f.m.has(e)); assertEquals(rekeyed, f.tunnel.up); assertNull(f.prefs.values["tv.types"])
        assertEquals(setOf("tv.Tokyo/tv"), f.secrets.values.keys)
    }

    @Test fun aDisguisedOneAloneHasNoWireGuard() = runTest {
        val f = Both(this)
        assertTrue(f.m.keep(TvProfile("Tokyo", "tv", awgProfile(STRONGER))))
        val e = f.m.profiles.single()
        assertEquals(setOf(LinkType.AmneziaWG), f.m.has(e)); assertEquals(LinkType.AmneziaWG, f.m.use(e)); assertNull(f.secrets.values["tv.Tokyo/tv"])
        f.m.connect(); runCurrent(); assertEquals(awgProfile(STRONGER), f.tunnel.up)
    }

    @Test fun anotherDeviceNameDoesNotTakeOverFromAChosenType() = runTest {
        val f = Both(this)
        f.m.keep(TvProfile("Tokyo", "tv", awgProfile())); val e = f.m.profiles.single()
        // off, so a sent profile would otherwise be the chosen one, and Connect would go out as plain WireGuard
        assertTrue(f.m.keep(TvProfile("Tokyo", "tv2", CONF)))
        assertEquals(2, f.m.profiles.size); assertEquals(e, f.m.chosen); assertEquals("Tokyo/tv", f.prefs.values["tv.chosen"])
        // sent once more
        assertTrue(f.m.keep(TvProfile("Tokyo", "tv2", CONF))); assertEquals(e, f.m.chosen)
        f.m.connect(); runCurrent(); assertEquals(awgProfile(), f.tunnel.up)
        f.m.disconnect(); runCurrent()
        // the person's own choice is theirs, and from WireGuard a sent one takes over as before
        val other = f.m.profiles[1]
        f.m.choose(other); assertEquals(other, f.m.chosen)
        f.m.keep(TvProfile("Tokyo", "tv3", CONF)); assertEquals("tv3", f.m.chosen?.device)
        // another server isn't held back
        f.m.choose(e); f.m.keep(TvProfile("Paris", "tv", CONF)); assertEquals("Paris", f.m.chosen?.server)
    }

    @Test fun aChoiceThatCannotBeReadIsNotTakenOverEither() = runTest {
        val f = Both(this)
        f.m.keep(TvProfile("Tokyo", "tv", CONF))
        f.prefs.setString("tv.types", "not json")
        val g = Both(this, f.prefs, f.secrets)
        assertNull(g.m.use(g.m.profiles[0]))
        g.m.keep(TvProfile("Tokyo", "tv2", CONF)); assertEquals("tv", g.m.chosen?.device)
    }

    @Test fun aTvThatCannotDoItKeepsNothing() = runTest {
        val f = Fx(this)
        assertTrue(!f.m.keep(TvProfile("Tokyo", "tv", awgProfile()))); assertTrue(!f.m.keep(TvProfile("Tokyo", "tv", "vless://x")))
        assertTrue(f.m.profiles.isEmpty()); assertTrue(f.secrets.values.isEmpty()); assertTrue(f.prefs.values.isEmpty())
    }

    private class Fx(val scope: TestScope, val prefs: MemoryPrefs = MemoryPrefs(), val secrets: MemorySecrets = MemorySecrets()) {
        var offset = 1_800_000_000_000L
        val now = { scope.testScheduler.currentTime + offset }
        val tunnel = FakeTunnel(now); val alive = mutableListOf<Boolean>()
        val m = TvModel(prefs, secrets, tunnel, scope.backgroundScope, { null }, now, { alive += it })
        fun two() { m.keep(TvProfile("Tokyo", "tv", CONF)); m.keep(TvProfile("Paris", "tv", CONF.replace("203.0.113.7", "203.0.113.8"))); m.choose(m.profiles[0]) }
    }

    private fun test(body: suspend TestScope.(Fx) -> Unit) = runTest { val f = Fx(this); f.two(); body(f) }

    @Test fun onAndOff() = test { f ->
        assertEquals(TvLink.Off, f.m.link)
        f.m.press(); runCurrent()
        assertEquals(TvLink.Connected, f.m.link); assertEquals("203.0.113.7:443", f.m.endpoint); assertEquals(true, f.prefs.bool("tv.on")); assertEquals(listOf(true), f.alive)
        f.m.press(); runCurrent()
        assertEquals(TvLink.Off, f.m.link); assertNull(f.tunnel.up); assertEquals(false, f.prefs.bool("tv.on")); assertEquals(listOf(true, false), f.alive); assertNull(f.m.note)
    }

    @Test fun connectedIsOnlySaidWhenTheServerAnswered() = test { f ->
        f.tunnel.answers = false; f.m.connect(); advanceTimeBy(14_000); assertEquals(TvLink.Connecting, f.m.link)
        advanceTimeBy(2_000); assertEquals(TvLink.NoAnswer, f.m.link); assertNotNull(f.tunnel.up)          // (still up: nothing goes past it)
        f.tunnel.answers = true; advanceTimeBy(1_100); assertEquals(TvLink.Connected, f.m.link)
        f.tunnel.answers = false; advanceTimeBy(170_000); assertEquals(TvLink.Connected, f.m.link)
        advanceTimeBy(12_000); assertEquals(TvLink.NoAnswer, f.m.link); assertNull(f.m.since)
    }

    @Test fun quickPressesEndWhereTheLastOneSays() = test { f ->
        f.tunnel.slow = 500
        f.m.connect(); runCurrent(); f.m.disconnect(); runCurrent(); f.m.connect(); runCurrent(); f.m.disconnect(); advanceTimeBy(5_000)
        assertEquals(TvLink.Off, f.m.link); assertNull(f.tunnel.up)
        f.m.connect(); runCurrent(); f.m.choose(f.m.profiles[1]); advanceTimeBy(5_000)
        assertEquals(TvLink.Connected, f.m.link); assertTrue("203.0.113.8" in f.tunnel.up!!); assertEquals("203.0.113.8:443", f.m.endpoint)
    }

    @Test fun androidsQuestion() = test { f ->
        f.tunnel.may = false; f.tunnel.says = false; f.m.connect(); runCurrent()
        assertEquals(TvNote.NotAllowed, f.m.note); assertEquals(TvLink.Off, f.m.link); assertTrue(f.tunnel.log.isEmpty())
        f.tunnel.says = true; f.m.connect(); runCurrent(); assertEquals(TvLink.Connected, f.m.link); assertNull(f.m.note); assertEquals(2, f.tunnel.asked)
    }

    @Test fun anotherAppTakesOver() = test { f ->
        f.m.connect(); runCurrent(); f.tunnel.up = null; advanceTimeBy(1_100)
        assertEquals(TvLink.Off, f.m.link); assertEquals(TvNote.TakenOver, f.m.note); assertEquals(false, f.prefs.bool("tv.on")); assertEquals(listOf(true, false), f.alive)
    }

    @Test fun aNameIsLookedUpAgainWhileTheNetworkComes() = test { f ->
        repeat(3) { f.tunnel.fail += TvTunnelFailed.Why.NoName }
        f.m.connect(); advanceTimeBy(10_000); assertEquals(TvLink.Connected, f.m.link); assertEquals(listOf("fail", "down", "fail", "fail", "up"), f.tunnel.log)
        f.m.disconnect(); runCurrent(); repeat(20) { f.tunnel.fail += TvTunnelFailed.Why.NoName }
        f.m.connect(); advanceTimeBy(40_000); assertEquals(TvLink.Off, f.m.link); assertEquals(TvNote.NoName, f.m.note)
        f.tunnel.fail.clear(); f.tunnel.fail += TvTunnelFailed.Why.Other; f.m.connect(); runCurrent(); assertEquals(TvNote.Failed, f.m.note)
    }

    @Test fun afterAPowerCutItGoesOnUntilTheRouterIsThere() = runTest {
        val f = Fx(this); f.two(); f.m.connectAtStart(true); f.m.connect(); runCurrent()
        fun again() = Fx(this, f.prefs, f.secrets)
        val g = again(); repeat(25) { g.tunnel.fail += TvTunnelFailed.Why.NoName }
        g.m.resume(tvStarted = true); advanceTimeBy(300_000); assertEquals(TvLink.Connecting, g.m.link)
        advanceTimeBy(200_000); assertEquals(TvLink.Connected, g.m.link)
        // Disconnect while it waits: at once, and nothing comes up after it
        val h = again(); repeat(25) { h.tunnel.fail += TvTunnelFailed.Why.NoName }
        h.m.resume(tvStarted = true); advanceTimeBy(60_000); h.m.disconnect(); advanceTimeBy(60_000); assertEquals(TvLink.Off, h.m.link); assertTrue("up" !in h.tunnel.log)
        // a slow start is tried again; one that fails for good isn't the end of connecting at the start
        f.prefs.setBool("tv.on", true)
        val i = again(); repeat(3) { i.tunnel.fail += TvTunnelFailed.Why.Other }
        i.m.resume(tvStarted = true); advanceTimeBy(12_000); assertEquals(TvLink.Connected, i.m.link)
        val j = again(); repeat(9) { j.tunnel.fail += TvTunnelFailed.Why.Other }
        j.m.resume(tvStarted = true); advanceTimeBy(60_000); assertEquals(TvNote.Failed, j.m.note); assertEquals(true, j.prefs.bool("tv.on"))
        again().let { it.m.resume(tvStarted = true); runCurrent(); assertEquals(TvLink.Connected, it.m.link) }
        // but not to another server once the one that failed is removed
        j.m.remove(j.m.profiles[0]); assertEquals(false, j.prefs.bool("tv.on"))
    }

    @Test fun whenTheTvStarts() = runTest {
        val f = Fx(this); f.two(); f.m.connect(); runCurrent()
        fun again() = Fx(this, f.prefs, f.secrets)
        // the app itself, opened again or after Android ended it, goes on; the TV starts without it when that isn't asked for,
        // and then opening the app doesn't connect either
        again().let { it.m.resume(tvStarted = false); runCurrent(); assertEquals(TvLink.Connected, it.m.link) }
        again().let { it.m.resume(tvStarted = true); runCurrent(); assertEquals(TvLink.Off, it.m.link); it.m.resume(tvStarted = false); runCurrent(); assertEquals(TvLink.Off, it.m.link) }
        f.prefs.setBool("tv.on", true)
        f.m.connectAtStart(true)
        again().let { assertTrue(it.m.atStart); it.m.resume(tvStarted = true); runCurrent(); assertEquals(TvLink.Connected, it.m.link) }
        // no question from nowhere
        again().let { it.tunnel.may = false; it.m.resume(tvStarted = true); runCurrent(); assertEquals(TvLink.Off, it.m.link); assertEquals(0, it.tunnel.asked) }
        f.m.disconnect(); runCurrent()
        again().let { it.m.resume(tvStarted = true); runCurrent(); assertEquals(TvLink.Off, it.m.link) }
    }

    @Test fun aTvWithoutAClockWaitsForTheTime() = runTest {
        val f = Fx(this); f.two(); f.m.connectAtStart(true); f.m.connect(); runCurrent()
        val g = Fx(this, f.prefs, f.secrets); g.offset -= 86_400_000
        g.m.resume(tvStarted = true); advanceTimeBy(5_000); assertEquals(TvLink.Connecting, g.m.link); assertTrue(g.tunnel.log.isEmpty())
        g.offset = f.offset; advanceTimeBy(1_100); assertEquals(TvLink.Connected, g.m.link)
        // one that never gets it isn't left waiting for good, and Disconnect works meanwhile
        val h = Fx(this, f.prefs, f.secrets); h.offset -= 86_400_000
        h.m.resume(tvStarted = true); advanceTimeBy(3_000); h.m.disconnect(); advanceTimeBy(1_100); assertTrue("up" !in h.tunnel.log)
        h.m.connect(); advanceTimeBy(125_000); assertTrue("up" in h.tunnel.log)
    }

    @Test fun profilesAreKept() = runTest {
        val f = Fx(this); f.two()
        assertEquals(listOf("Tokyo/tv", "Paris/tv"), f.m.profiles.map { it.id }); assertEquals(CONF, f.secrets.values["tv.Tokyo/tv"])
        assertTrue(f.prefs.values.none { KEY in it.value })
        val g = Fx(this, f.prefs, f.secrets); assertEquals(f.m.profiles.toList(), g.m.profiles.toList()); assertEquals("Tokyo", g.m.chosen?.server)
        g.m.connect(); runCurrent(); g.m.keep(TvProfile("Tokyo", "tv", "$CONF# new\n")); runCurrent(); assertTrue(g.tunnel.up!!.endsWith("# new\n")); assertEquals(2, g.m.profiles.size)
        g.m.remove(g.m.profiles[0]); runCurrent()
        assertEquals(TvLink.Off, g.m.link); assertNull(g.tunnel.up); assertNull(g.secrets.values["tv.Tokyo/tv"]); assertEquals("Paris", g.m.chosen?.server)
        for (p in listOf(TvProfile("", "tv", CONF), TvProfile("a/b", "tv", CONF), TvProfile("a", "x\ny", CONF))) assertTrue(!g.m.keep(p))
        g.secrets.values.clear(); g.m.connect(); runCurrent(); assertEquals(TvNote.NotReadable, g.m.note)
    }
}
