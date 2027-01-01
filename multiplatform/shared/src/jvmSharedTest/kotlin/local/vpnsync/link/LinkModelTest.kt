package local.vpnsync.link

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withTimeoutOrNull
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets

internal const val WG_KEY = "aGVsbG8gdGhpcyBpcyBhIGtleSBvZiAzMiBieXRlcyE="
internal fun profile(host: String, mark: String = "") =
    "[Interface]\nPrivateKey = $WG_KEY\nAddress = 10.7.0.9/24\n\n[Peer]\nPublicKey = $WG_KEY\nEndpoint = $host:443\nAllowedIPs = 0.0.0.0/0, ::/0\n# $mark\n"

/**
 * One tunnel, as WireGuard's Android library has it: what's there goes down before the next one goes up, and comes back when
 * that one fails. It notes when two calls are in it at once. One that was up and is [over] stays where it is, as Android's OpenVPN does.
 */
class FakeEngine(val now: () -> Long) : LinkEngine {
    var may = true; var says = true; var asked = 0
    var up: String? = null; var options: LinkOptions? = null
    var answers = true; var slow = 0L
    var keptOn = false; var blocks = false
    /** It failed for good after it was up, and its place is kept (Android's, with OpenVPN). */
    var over: LinkFailed? = null
    override var keepsShut = false
    override fun shut() = keepsShut && over != null && up != null
    /** How often everything could go outside: it was taken down. */
    var opened = 0
    var received = 1L; var sent = 2L
    /** A Linux computer's block, which only [down] takes away, and whether the person closes the password window for that. */
    var holdsBlock = false; var downRefused = false
    private var blocking = false
    override fun blocked() = blocking
    /** How often what was on its way up in the place of such a one was given up. */
    var stopped = 0
    override suspend fun stopTrying() { stopped++ }
    /** The app was ended while it was connected. */
    override suspend fun shutAgain(type: LinkType, options: LinkOptions) = alone {
        if (keepsShut && up == null && type == holds) { up = "held"; over = LinkFailed(LinkFailed.Why.Other); log += "shut" }
        shut().also { if (takenAtOnce) take() }
    }
    /** Another VPN app takes it before the word of [shutAgain] is back. */
    var takenAtOnce = false
    /** The one type that is [shut] before anything else, and the one that [up] is given. */
    var holds = LinkType.OpenVPN; var given = LinkType.WireGuard
    /** Another VPN app has its place from now on. */
    fun take() { up = null; over = null; log += "taken" }
    /** How often the system was asked, which takes the VPN back from another app. */
    var asks = 0
    /** How long the server's name is looked up, before anything else is touched: a name server that says nothing. [callOff] ends it. */
    var lookup = 0L
    private var going: Job? = null
    override fun callOff() { going?.cancel() }
    /** The network and the server are gone: nothing resolves, nothing answers. */
    var dead = false
    val fail = ArrayDeque<LinkFailed.Why>()
    val log = mutableListOf<String>()
    var inside = 0; var together = 0
    private var answered = 0L

    private suspend fun <T> alone(what: suspend () -> T): T {
        inside++; together = maxOf(together, inside)
        try { return what() } finally { inside-- }
    }
    private fun host(conf: String) = conf.substringAfter("Endpoint = ").substringBefore(":")

    override fun allowed(): Boolean { asks++; return may }
    override suspend fun ask(): Boolean { asked++; may = says; return says }
    override suspend fun up(profile: String, options: LinkOptions) = alone {
        // (it was connected before the app was ended: nothing gets out until it is again)
        if (keepsShut && options.hold && up == null && given == holds) { up = profile; over = LinkFailed(LinkFailed.Why.Other); log += "shut" }
        if (lookup > 0) {
            val mine = Job(); going = mine
            withTimeoutOrNull(lookup) { mine.join() }
            if (mine.isCancelled) throw LinkFailed(LinkFailed.Why.Dismissed)
        }
        val before = up
        if (before != null && !shut()) { up = null; log += "down ${host(before)}" }
        delay(slow)
        (if (dead) LinkFailed.Why.NoName else fail.removeFirstOrNull())?.let { up = before; log += "fail ${host(profile)}"; throw LinkFailed(it) }
        up = profile; this.options = options; answered = 0; over = null; log += "up ${host(profile)}"
        blocking = holdsBlock && options.block
    }
    override suspend fun down() = alone {
        delay(slow)
        if (downRefused) throw LinkFailed(LinkFailed.Why.Dismissed)
        up?.let { log += "down ${host(it)}"; opened++ }; up = null; over = null; blocking = false
    }
    /** Runs once, right after the next look. */
    var afterLook: (() -> Unit)? = null
    override suspend fun stats(): LinkStats? {
        if (up == null) return null
        if (answers && !dead) answered = now()
        return LinkStats(received, sent, if (over != null) 0 else answered, keptOn, blocks, over = over).also { afterLook?.let { afterLook = null; it() } }
    }
}

/** What is wanted and what is, on a made-up tunnel and clock. The TV's own words for it are in TvModelTest. */
@OptIn(ExperimentalCoroutinesApi::class)
class LinkModelTest {
    internal class Model(prefs: MemoryPrefs, secrets: MemorySecrets, engine: LinkEngine, scope: TestScope, now: () -> Long, alive: (Boolean) -> Unit, options: () -> LinkOptions) :
        LinkModel(prefs, secrets, engine, scope.backgroundScope, "x.", now, alive, options) {
        fun keep(server: String, device: String, conf: String) { val e = LinkEntry(server, device); secrets.set(account(e), conf); took(e) }
        suspend fun <T> away(what: suspend () -> T): T = off(what)
        fun fetched(server: String, device: String, vararg found: Pair<LinkType, String>) {
            val e = LinkEntry(server, device); writeTypes(e, found.toMap()); keepTypes(e, found.toMap().keys)
        }
        fun under(e: LinkEntry, type: LinkType) = account(e, type)
    }

    private class Fx(val scope: TestScope, val prefs: MemoryPrefs = MemoryPrefs(), val secrets: MemorySecrets = MemorySecrets()) {
        val now = { scope.testScheduler.currentTime + 1_800_000_000_000L }
        val engine = FakeEngine(now); val alive = mutableListOf<Boolean>(); var options = LinkOptions()
        val m = Model(prefs, secrets, engine, scope, now, { alive += it }) { options }
        val tokyo = LinkEntry("Tokyo", "phone"); val paris = LinkEntry("Paris", "phone")
        fun two() { m.keep("Tokyo", "phone", profile(TOKYO)); m.keep("Paris", "phone", profile(PARIS)); m.choose(tokyo) }
    }

    private fun test(body: suspend TestScope.(Fx) -> Unit) = runTest { val f = Fx(this); f.two(); body(f); assertTrue(f.engine.together <= 1, "two calls in the engine at once") }

    @Test fun whatIsFollowsWhatIsWanted() = test { f ->
        f.engine.slow = 500
        f.m.connect(); runCurrent()
        assertEquals(LinkState.Connecting, f.m.link); assertTrue(f.m.on); assertNull(f.engine.up)          // (wanted at once, there later)
        advanceTimeBy(600); assertEquals(LinkState.Connected, f.m.link); assertNotNull(f.engine.up); assertNotNull(f.m.since)
        f.m.disconnect(); runCurrent()
        assertEquals(LinkState.Off, f.m.link); assertNotNull(f.engine.up)
        advanceTimeBy(600); assertNull(f.engine.up); assertNull(f.m.endpoint)
        assertEquals(listOf(true, false), f.alive); assertEquals("false", f.prefs.values["x.on"])
    }

    @Test fun oneWorkerAtATime() = test { f ->
        f.engine.slow = 700
        repeat(9) { i -> if (i % 3 == 2) f.m.choose(if (f.m.chosen == f.tokyo) f.paris else f.tokyo) else f.m.press(); advanceTimeBy(130L * (i + 1)) }
        f.m.connect(); f.m.choose(f.paris); advanceTimeBy(10_000)
        assertEquals(1, f.engine.together); assertEquals(LinkState.Connected, f.m.link); assertEquals(profile(PARIS), f.engine.up)
        f.m.connect(); f.m.disconnect(); advanceTimeBy(10_000)
        assertEquals(1, f.engine.together)
    }

    @Test fun noAnswerComesFromTheHandshakes() = test { f ->
        f.engine.answers = false; f.m.connect(); advanceTimeBy(14_000); assertEquals(LinkState.Connecting, f.m.link)
        advanceTimeBy(2_000); assertEquals(LinkState.NoAnswer, f.m.link); assertNotNull(f.engine.up)       // (still up: nothing goes past it)
        f.engine.answers = true; advanceTimeBy(1_100); assertEquals(LinkState.Connected, f.m.link)
        f.engine.answers = false; advanceTimeBy(178_000); assertEquals(LinkState.Connected, f.m.link)
        advanceTimeBy(3_000); assertEquals(LinkState.NoAnswer, f.m.link); assertNull(f.m.since); assertNotNull(f.engine.up)
    }

    @Test fun disconnectNeedsNoNetworkAndNoServer() = test { f ->
        f.m.connect(); runCurrent(); f.engine.dead = true; advanceTimeBy(200_000); assertEquals(LinkState.NoAnswer, f.m.link)
        f.m.disconnect(); runCurrent(); assertEquals(LinkState.Off, f.m.link); assertNull(f.engine.up)
        // and while the server's name is still being looked for
        f.m.connect(); advanceTimeBy(5_000); assertEquals(LinkState.Connecting, f.m.link)
        f.m.disconnect(); runCurrent(); assertEquals(LinkState.Off, f.m.link)
        f.engine.dead = false; advanceTimeBy(60_000); assertNull(f.engine.up); assertEquals(LinkState.Off, f.m.link); assertNull(f.m.note)
    }

    @Test fun switchingTakesTheOldTunnelDownFirst() = test { f ->
        f.m.connect(); runCurrent(); f.engine.answers = false; f.engine.log.clear()
        f.m.choose(f.paris); runCurrent()
        assertEquals(listOf("down $TOKYO", "up $PARIS"), f.engine.log)
        // what Tokyo answered isn't Paris's answer
        assertEquals(LinkState.Connecting, f.m.link); assertNull(f.m.since); assertEquals("$PARIS:443", f.m.endpoint)
        // one that fails doesn't leave the one before it up, which the engine has put back
        f.engine.fail += LinkFailed.Why.Other; f.m.choose(f.tokyo); runCurrent()
        assertNull(f.engine.up); assertEquals(LinkState.Off, f.m.link); assertEquals(LinkNote.Failed, f.m.note)
        // nor does one whose name isn't found: it may be the dead tunnel that keeps it from being found
        f.m.connect(); runCurrent(); f.engine.fail += LinkFailed.Why.NoName; f.m.choose(f.paris); runCurrent(); assertNull(f.engine.up); assertEquals(LinkState.Connecting, f.m.link)
        advanceTimeBy(4_000); assertEquals(profile(PARIS), f.engine.up)
    }

    @Test fun theOptionsAreThoseOfNow() = test { f ->
        f.m.connect(); runCurrent(); assertEquals(LinkOptions(), f.engine.options)
        f.options = LinkOptions(except = setOf("org.example.bank"), block = true)
        f.m.choose(f.paris); runCurrent(); assertEquals(f.options, f.engine.options)
    }

    @Test fun anotherChoiceIsPutUpAtOnceWhenItIsConnected() = test { f ->
        f.m.optionsChanged(); runCurrent()
        assertNull(f.engine.up)                                  // (nothing to put up again)
        f.m.connect(); advanceTimeBy(1_100)
        f.options = LinkOptions(only = setOf("org.a"))
        f.m.optionsChanged(); advanceTimeBy(1_100)
        assertEquals(f.options, f.engine.options); assertEquals(LinkState.Connected, f.m.link)
        assertEquals(listOf("up $TOKYO", "down $TOKYO", "up $TOKYO"), f.engine.log)
        f.m.disconnect(); runCurrent()
    }

    @Test fun whatTheSystemKeepsOnIsKnownWhileItIsUp() = test { f ->
        f.engine.keptOn = true; f.engine.blocks = true
        f.m.systemAsks(started = false); advanceTimeBy(1_100)
        assertEquals(LinkState.Connected, f.m.link); assertTrue(f.m.keptOn); assertTrue(f.m.blocks)
        // (still so while it's put up again)
        f.engine.slow = 5_000; f.m.optionsChanged(); runCurrent()
        assertTrue(f.m.keptOn)
        f.engine.slow = 0; advanceTimeBy(20_000)
        f.engine.blocks = false; advanceTimeBy(1_100)
        assertTrue(f.m.keptOn); assertFalse(f.m.blocks)
        f.m.systemAsks(started = false); runCurrent()                                // (it's on already)
        assertEquals(2, f.engine.log.count { it.startsWith("up ") })
        f.m.disconnect(); advanceTimeBy(1_100)
        assertFalse(f.m.keptOn)
    }

    @Test fun heldDownForAChange() = test { f ->
        f.engine.slow = 300
        f.m.connect(); advanceTimeBy(1_000)
        val change = CompletableDeferred<Unit>(); var during: String? = "not yet"
        val job = launch { f.m.away { during = f.engine.up; change.await() } }
        advanceTimeBy(1_000)
        assertNull(during)                                          // (down before the change began)
        assertEquals(LinkState.Connecting, f.m.link); assertEquals("true", f.prefs.values["x.on"]); assertEquals(listOf(true), f.alive)
        // another server meanwhile: that one, but only afterwards
        f.m.choose(f.paris); advanceTimeBy(5_000); assertNull(f.engine.up)
        change.complete(Unit); job.join(); advanceTimeBy(1_000); assertEquals(profile(PARIS), f.engine.up); assertEquals(LinkState.Connected, f.m.link)
        // Disconnect meanwhile stays one, and a change that fails brings it back as well
        val second = CompletableDeferred<Unit>(); val j = launch { f.m.away { second.await() } }
        advanceTimeBy(1_000); f.m.disconnect(); second.complete(Unit); j.join(); advanceTimeBy(5_000); assertNull(f.engine.up); assertEquals(LinkState.Off, f.m.link)
        f.m.connect(); advanceTimeBy(1_000); runCatching { f.m.away { error("no") } }; advanceTimeBy(1_000); assertNotNull(f.engine.up); assertEquals(LinkState.Connected, f.m.link)
        // one inside another ends with the outer one
        f.m.away { f.m.away { }; delay(3_000); assertNull(f.engine.up) }; advanceTimeBy(1_000); assertNotNull(f.engine.up)
        // and not while the tunnel is only just coming up
        f.m.disconnect(); advanceTimeBy(1_000); f.m.connect(); advanceTimeBy(100); f.m.away { assertNull(f.engine.up) }
        // while a name is still being looked for, the change doesn't wait for the end of that
        advanceTimeBy(2_000); f.engine.dead = true; f.m.choose(f.tokyo); advanceTimeBy(1_500)
        val asked = f.now(); f.m.away { assertTrue(f.now() - asked < 2_000); f.engine.dead = false }; advanceTimeBy(2_000); assertEquals(profile(TOKYO), f.engine.up)
    }

    @Test fun itsNamesAreItsOwn() = test { f ->
        f.m.connect(); f.m.connectAtStart(true); runCurrent()
        assertTrue(f.prefs.values.keys.all { it.startsWith("x.") }); assertEquals(setOf("x.Tokyo/phone", "x.Paris/phone"), f.secrets.values.keys)
        assertTrue(f.prefs.values.values.none { WG_KEY in it })
        // a server's name may have a "/" in it
        f.m.keep("a/b", "phone", profile(PARIS)); val g = Fx(this, f.prefs, f.secrets); assertEquals(LinkEntry("a/b", "phone"), g.m.profiles.last()); assertTrue(g.m.atStart)
        g.m.connectAgain(started = true); runCurrent(); assertEquals(LinkState.Connected, g.m.link)
    }
}

/** [inner] as an engine that takes every type named, and notes which it was given. */
internal class TypedEngine(val inner: FakeEngine, override val types: Set<LinkType> = setOf(LinkType.WireGuard, LinkType.AmneziaWG, LinkType.Reality)) : LinkEngine by inner {
    val ups = mutableListOf<LinkType>()
    /** Connecting has failed for good since it was put up: the next look says so. */
    var ended: LinkFailed? = null
    override suspend fun stats(): LinkStats? { ended?.let { ended = null; inner.down(); throw it }; return inner.stats() }
    var last: TypedProfile? = null
    override suspend fun up(profile: TypedProfile, options: LinkOptions) { ups += profile.type; inner.given = profile.type; inner.up(profile.text, options); last = profile }
}

/** More than one type to a profile: which is kept where, which connects, and what becomes of one that is gone. */
@OptIn(ExperimentalCoroutinesApi::class)
class LinkTypesTest {
    private val wg = LinkType.WireGuard; private val awg = LinkType.AmneziaWG; private val reality = LinkType.Reality

    private class Fx(val scope: TestScope, val prefs: MemoryPrefs = MemoryPrefs(), val secrets: MemorySecrets = MemorySecrets(), keepsShut: Boolean = false) {
        val now = { scope.testScheduler.currentTime + 1_800_000_000_000L }
        val fake = FakeEngine(now).also { it.keepsShut = keepsShut }; val engine = TypedEngine(fake); val alive = mutableListOf<Boolean>()
        val m = LinkModelTest.Model(prefs, secrets, engine, scope, now, { alive += it }) { LinkOptions() }
        val tokyo = LinkEntry("Tokyo", "phone")
        val plain = profile(TOKYO, "plain"); val disguised = profile(TOKYO, "disguised"); val other = profile(TOKYO, "other")
        fun all() = m.fetched("Tokyo", "phone", LinkType.WireGuard to plain, LinkType.AmneziaWG to disguised, LinkType.Reality to other)
    }

    private fun test(body: suspend TestScope.(Fx) -> Unit) = runTest { val f = Fx(this); body(f); assertTrue(f.fake.together <= 1, "two calls in the engine at once") }

    @Test fun withoutTypesItIsWireGuard() = test { f ->
        f.m.keep("Tokyo", "phone", f.plain)
        assertEquals(setOf(wg), f.m.has(f.tokyo)); assertEquals(wg, f.m.use(f.tokyo))
        f.m.useType(f.tokyo, awg); assertEquals(wg, f.m.use(f.tokyo))             // (nothing of it is here)
        f.m.connect(); runCurrent()
        assertEquals(TypedProfile(wg, f.plain), f.engine.last); assertEquals("$TOKYO:443", f.m.endpoint)
        assertNull(f.prefs.values["x.types"]); assertEquals(setOf("x.Tokyo/phone"), f.secrets.values.keys)
    }

    /** OpenVPN's library tries one address after the other, and never says that it gave up: the profile says how long that may take. */
    @Test fun openVpnMayTakeAsLongAsItsProfileSays() = test { f ->
        val two = ovpnProfile("remote $TOKYO 1194\nremote $TOKYO 443 tcp\nserver-poll-timeout 10\n")
        f.m.fetched("Tokyo", "phone", wg to f.plain, LinkType.OpenVPN to two)
        f.fake.answers = false
        f.m.connect(); advanceTimeBy(16_000); assertEquals(LinkState.NoAnswer, f.m.link)
        f.m.useType(f.tokyo, LinkType.OpenVPN); runCurrent()
        assertEquals(TypedProfile(LinkType.OpenVPN, two), f.engine.last); assertEquals("$TOKYO:1194", f.m.endpoint)
        advanceTimeBy(26_000); assertEquals(LinkState.Connecting, f.m.link)
        advanceTimeBy(2_000); assertEquals(LinkState.NoAnswer, f.m.link); assertNotNull(f.fake.up); assertNull(f.m.note)          // (still up: nothing goes past it)
        // and when the server is back, so is the connection
        f.fake.answers = true; advanceTimeBy(1_100); assertEquals(LinkState.Connected, f.m.link)
    }

    @Test fun whatFailsForGoodAfterItWasPutUpIsSaid() = test { f ->
        f.m.fetched("Tokyo", "phone", LinkType.OpenVPN to ovpnProfile("remote $TOKYO 1194\n"))
        f.m.connect(); advanceTimeBy(2_100); assertEquals(LinkState.Connected, f.m.link)
        f.engine.ended = LinkFailed(LinkFailed.Why.Profile, sentence = "Not any more."); advanceTimeBy(1_100)
        assertEquals(LinkState.Off, f.m.link); assertEquals(LinkNote.NotReadable, f.m.note); assertEquals("Not any more.", f.m.detail)
        assertNull(f.fake.up); assertNull(f.m.endpoint); assertEquals(listOf(true, false), f.alive)
        assertEquals("false", f.prefs.values["x.on"])                             // (trying again when the phone starts wouldn't help)
        advanceTimeBy(60_000); assertEquals(1, f.engine.ups.size)
        // Connect tries anew, and what was said is gone
        f.m.connect(); advanceTimeBy(1_100); assertEquals(LinkState.Connected, f.m.link); assertNull(f.m.note); assertNull(f.m.detail)
        // one that may go better another time does come back then
        f.engine.ended = LinkFailed(LinkFailed.Why.Other); advanceTimeBy(1_100)
        assertEquals(LinkNote.Failed, f.m.note); assertNull(f.m.detail); assertEquals("true", f.prefs.values["x.on"])
    }

    @Test fun oneThatWasUpAndIsOverStaysUntilDisconnect() = test { f ->
        val why = LinkFailed(LinkFailed.Why.Profile, sentence = "Not any more.")
        fun over(m: LinkModel) { assertEquals(LinkState.NoAnswer, m.link); assertEquals("Not any more.", m.detail); assertEquals(LinkNote.NotReadable, m.note); assertNull(m.since); assertNull(m.speed) }
        f.fake.keepsShut = true
        f.m.fetched("Tokyo", "phone", LinkType.OpenVPN to ovpnProfile("remote $TOKYO 1194\n"))
        f.m.connect(); advanceTimeBy(2_100); assertEquals(LinkState.Connected, f.m.link); assertFalse(f.fake.options!!.hold); assertNull(f.m.detail)
        f.fake.over = why; advanceTimeBy(1_100); over(f.m)
        advanceTimeBy(600_000); over(f.m); assertNotNull(f.fake.up); assertEquals(1, f.engine.ups.size); assertTrue(f.m.on); assertEquals(listOf(true), f.alive)
        // Connect from there: once more, and a failure still isn't the way out
        f.m.tryAgain(); runCurrent(); assertTrue(f.fake.options!!.hold); assertNull(f.m.detail); assertEquals(LinkState.Connected, f.m.link)
        f.fake.over = why; advanceTimeBy(1_100); over(f.m)
        // the app is ended and comes back, and so does the device: neither is a first connection
        for (started in listOf(false, true)) {
            val g = Fx(this, f.prefs, f.secrets, keepsShut = true); g.m.connectAtStart(true); g.fake.answers = false
            g.m.connectAgain(started); runCurrent(); assertTrue(g.fake.options!!.hold)
            g.fake.over = why; advanceTimeBy(1_100); over(g.m); assertNotNull(g.fake.up)
        }
        // Disconnect ends it, and the next one is a first one
        f.m.disconnect(); runCurrent(); assertEquals(LinkState.Off, f.m.link); assertNull(f.fake.up); assertNull(f.m.detail); assertNull(f.prefs.values["x.reached"])
        f.m.connect(); runCurrent(); assertFalse(f.fake.options!!.hold)
        // another VPN app can still take its place
        f.fake.over = why; advanceTimeBy(1_100); over(f.m); f.fake.up = null; advanceTimeBy(1_100)
        assertEquals(LinkState.Off, f.m.link); assertEquals(LinkNote.TakenOver, f.m.note); assertNull(f.m.detail)
    }

    private fun Fx.openVpn(vararg more: Pair<LinkType, String>) { fake.keepsShut = true; m.fetched("Tokyo", "phone", LinkType.OpenVPN to ovpnProfile("remote $TOKYO 1194\n"), *more) }
    private val broken = LinkFailed(LinkFailed.Why.Other, sentence = "Broken off.")

    /** Connected, over, and the first look has seen it. */
    private fun TestScope.over(f: Fx) { f.m.connect(); advanceTimeBy(2_100); f.fake.over = broken; advanceTimeBy(1_100); assertEquals("Broken off.", f.m.detail); f.fake.opened = 0 }

    @Test fun aNameThatIsNotFoundOpensNothingWhereOneWasOver() = test { f ->
        f.openVpn(); over(f)
        f.fake.dead = true; f.m.tryAgain(); advanceTimeBy(10_000)
        assertEquals(LinkState.Connecting, f.m.link); assertNull(f.m.detail); assertNotNull(f.fake.up)
        advanceTimeBy(60_000)
        // that is what is said now, and that it's still so that nothing gets out
        fun held() { assertEquals(LinkState.NoAnswer, f.m.link); assertEquals(LinkNote.NoName, f.m.note); assertNull(f.m.detail); assertNotNull(f.m.stats?.over); assertTrue(f.m.on); assertEquals(0, f.fake.opened); assertFalse(false in f.alive) }
        held(); val tries = f.engine.ups.size; advanceTimeBy(600_000); held(); assertEquals(tries, f.engine.ups.size)
        // another choice of apps is the same way
        f.m.optionsChanged(); runCurrent(); assertEquals(LinkState.Connecting, f.m.link); assertNull(f.m.note); advanceTimeBy(60_000); held()
        // the name is there again
        f.fake.dead = false; f.m.tryAgain(); advanceTimeBy(1_100)
        assertEquals(LinkState.Connected, f.m.link); assertNull(f.m.note); assertNull(f.m.detail); assertEquals(0, f.fake.opened); assertTrue(f.fake.options!!.hold)
        f.fake.over = broken; advanceTimeBy(1_100); f.fake.dead = true; f.m.tryAgain(); advanceTimeBy(5_000)
        f.m.disconnect(); runCurrent(); assertEquals(1, f.fake.opened); assertEquals(LinkState.Off, f.m.link); assertNull(f.fake.up)
    }

    @Test fun afterTheAppWasEndedItSaysWhatIsTheMatterAndGoesOnTrying() = test { f ->
        f.openVpn(); over(f)
        val g = Fx(this, f.prefs, f.secrets, keepsShut = true); g.fake.dead = true
        g.m.connectAgain(started = false); runCurrent(); assertEquals("shut", g.fake.log.first()); assertEquals(LinkState.Connecting, g.m.link)
        advanceTimeBy(60_000); assertEquals(LinkState.NoAnswer, g.m.link); assertEquals(LinkNote.NoName, g.m.note); assertNotNull(g.m.stats?.over)
        val tries = g.engine.ups.size; advanceTimeBy(120_000); assertTrue(g.engine.ups.size > tries); assertEquals(LinkState.NoAnswer, g.m.link)
        // Connect doesn't wait for the next try
        val before = g.engine.ups.size; g.m.tryAgain(); advanceTimeBy(300); assertTrue(g.engine.ups.size > before); assertEquals(LinkState.Connecting, g.m.link); assertNull(g.m.note)
        advanceTimeBy(60_000); assertEquals(LinkNote.NoName, g.m.note); assertEquals(0, g.fake.opened)
        // and by itself once the name is there
        val h = Fx(this, f.prefs, f.secrets, keepsShut = true); h.fake.dead = true
        h.m.connectAgain(started = false); advanceTimeBy(60_000); h.fake.dead = false; advanceTimeBy(32_000)
        assertEquals(LinkState.Connected, h.m.link); assertNull(h.m.note); assertNull(h.m.stats?.over); assertEquals(0, h.fake.opened)
    }

    @Test fun disconnectWaitsForNoName() = test { f ->
        f.openVpn(wg to f.plain); f.fake.lookup = 90_000
        // from where nothing gets out, and as a first one, of either type
        for ((held, type) in listOf(true to LinkType.OpenVPN, false to LinkType.OpenVPN, false to wg)) {
            f.m.useType(f.tokyo, type)
            if (held) { f.fake.lookup = 0; over(f); f.fake.lookup = 90_000; f.m.tryAgain() } else f.m.connect()
            advanceTimeBy(1_000); assertEquals(LinkState.Connecting, f.m.link); assertEquals(held, f.fake.up != null); f.fake.log.clear()
            f.m.disconnect(); runCurrent(); assertEquals(LinkState.Off, f.m.link); assertNull(f.fake.up); assertTrue(f.m.atRest)
            advanceTimeBy(200_000); assertEquals(if (held) 1 else 0, f.fake.log.size); assertTrue(f.fake.log.all { it.startsWith("down") }); assertEquals(LinkState.Off, f.m.link); assertNull(f.m.note)
        }
    }

    @Test fun disconnectAndConnectAtOnceIsAFirstConnection() = test { f ->
        f.openVpn(); over(f); f.fake.lookup = 5_000
        f.m.tryAgain(); advanceTimeBy(1_000); f.m.disconnect(); f.m.connect(); runCurrent()
        // (it said Off, so it is, though it's to be connected again)
        assertEquals(1, f.fake.opened); assertNull(f.fake.up); assertEquals(LinkState.Connecting, f.m.link)
        advanceTimeBy(6_100); assertEquals(LinkState.Connected, f.m.link); assertFalse(f.fake.options!!.hold); assertNull(f.m.note)
        // the same when the engine is past the name by then and fails after all: it's still shut, and that isn't what the next one begins with
        f.fake.over = broken; advanceTimeBy(1_100); f.fake.lookup = 0; f.fake.slow = 2_000; f.fake.fail += LinkFailed.Why.Other; f.fake.opened = 0
        f.m.tryAgain(); advanceTimeBy(1_000); f.m.disconnect(); f.m.connect(); advanceTimeBy(10_000)
        assertEquals(1, f.fake.opened); assertEquals(LinkState.Connected, f.m.link); assertFalse(f.fake.options!!.hold); assertNull(f.m.note); f.fake.slow = 0; f.fake.lookup = 5_000
        // and when that one fails for good before it was connected, it's off
        f.fake.over = broken; advanceTimeBy(1_100); f.fake.answers = false
        f.m.tryAgain(); advanceTimeBy(1_000); f.m.disconnect(); f.m.connect(); advanceTimeBy(5_100); assertFalse(f.fake.options!!.hold); assertNull(f.prefs.values["x.reached"])
        f.engine.ended = broken; advanceTimeBy(1_100); assertEquals(LinkState.Off, f.m.link); assertEquals("Broken off.", f.m.detail); assertNull(f.fake.up)
        // the same from Off: the press that came last counts
        f.fake.answers = true; f.m.connect(); advanceTimeBy(1_000); f.m.disconnect(); f.m.connect(); advanceTimeBy(6_100); assertEquals(LinkState.Connected, f.m.link)
        // another choice of apps while the name is looked up begins anew too
        f.m.optionsChanged(); advanceTimeBy(1_000); f.m.optionsChanged(); advanceTimeBy(6_100); assertEquals(LinkState.Connected, f.m.link); assertNull(f.m.note)
    }

    @Test fun whatDoesNotGetUpThereIsGivenUpInTheEngineToo() = test { f ->
        f.openVpn(wg to f.plain); f.m.useType(f.tokyo, LinkType.OpenVPN); over(f); assertEquals(0, f.fake.stopped)
        f.secrets.values.remove("x.Tokyo/phone"); f.m.useType(f.tokyo, wg); advanceTimeBy(1_100)
        assertEquals(1, f.fake.stopped); assertEquals(LinkNote.NotReadable, f.m.note); assertEquals(0, f.fake.opened)
    }

    @Test fun afterTheAppWasEndedNothingComesBeforeItIsShut() = test { f ->
        f.openVpn(); f.m.connect(); advanceTimeBy(2_100); assertEquals("true", f.prefs.values["x.reached"])
        // with a name that isn't found
        val g = Fx(this, f.prefs, f.secrets, keepsShut = true); g.fake.dead = true; g.m.connectAgain(started = false); advanceTimeBy(60_000)
        assertEquals("shut", g.fake.log.first()); assertEquals(LinkNote.NoName, g.m.note); assertEquals(LinkState.NoAnswer, g.m.link); assertEquals(0, g.fake.opened)
        // the same when it's the system that asks, which isn't asked then
        val s = Fx(this, f.prefs, f.secrets, keepsShut = true); s.fake.dead = true; s.m.systemAsks(started = false); advanceTimeBy(60_000)
        assertEquals("shut", s.fake.log.first()); assertEquals(0, s.fake.opened); assertEquals(0, s.fake.asks)
        // a clock that is still to be set comes first: the time comes over the network
        val prefs = MemoryPrefs(); for ((k, v) in f.prefs.values) prefs.setString(k, v); prefs.setString("x.clock", (f.now() + 50_000).toString()); prefs.setBool("x.atStart", true)
        val h = Fx(this, prefs, f.secrets, keepsShut = true); h.m.connectAgain(started = true); advanceTimeBy(48_000); assertTrue(h.fake.log.isEmpty())
        advanceTimeBy(5_000); assertEquals(listOf("shut"), h.fake.log.take(1)); assertEquals(1, h.engine.ups.size); assertTrue(h.fake.options!!.hold)
        // a profile that can't be read
        f.secrets.values.clear()
        val i = Fx(this, f.prefs, f.secrets, keepsShut = true); i.m.connectAgain(started = false); advanceTimeBy(1_100)
        assertEquals(listOf("shut"), i.fake.log); assertEquals(LinkState.NoAnswer, i.m.link); assertEquals(LinkNote.NotReadable, i.m.note); assertNotNull(i.m.stats?.over)
        i.m.disconnect(); runCurrent(); assertEquals(LinkState.Off, i.m.link); assertNull(i.fake.up); assertNull(f.prefs.values["x.reached"])
    }

    /** With nothing up until the name is found, and the system asked for nothing that it wasn't before. */
    @Test fun afterTheAppWasEndedTheOtherTypesAreAsBefore() = test { f ->
        f.openVpn(wg to f.plain, awg to f.disguised, reality to f.other)
        for (type in listOf(wg, awg, reality)) for (start in listOf<(LinkModel) -> Unit>({ it.connectAgain(started = false) }, { it.connectAgain(started = true) }, { it.systemAsks(started = true) })) {
            f.m.useType(f.tokyo, type); f.m.connectAtStart(true); f.m.disconnect(); f.m.connect(); advanceTimeBy(2_100); assertEquals("true", f.prefs.values["x.reached"])
            val g = Fx(this, f.prefs, f.secrets, keepsShut = true); g.fake.dead = true; start(g.m); val asks = g.fake.asks; advanceTimeBy(60_000)
            assertTrue(g.fake.log.isNotEmpty() && g.fake.log.all { it.startsWith("fail") }, "$type ${g.fake.log}"); assertNull(g.fake.up); assertEquals(asks, g.fake.asks); assertEquals(LinkState.Connecting, g.m.link)
            g.fake.dead = false; advanceTimeBy(31_000); assertEquals(LinkState.Connected, g.m.link); g.m.disconnect(); runCurrent()
        }
    }

    /** It lets nothing out and is tried again and again, and the person connects another VPN app: that one stays. */
    @Test fun whatAnotherVpnAppTookWhileItWasTriedAgainStaysTaken() = test { f ->
        f.openVpn(); f.m.connect(); advanceTimeBy(2_100)
        // before the first try is over, between two, and long after; and while the name is looked up
        for ((lookup, at) in listOf(0L to 100L, 0L to 4_500L, 0L to 70_000L, 5_000L to 2_000L, 5_000L to 90_000L)) for (atStart in listOf(false, true)) {
            f.prefs.setBool("x.on", true); f.prefs.setString("x.reached", "true"); f.prefs.setBool("x.atStart", true)
            val g = Fx(this, f.prefs, f.secrets, keepsShut = true); g.fake.dead = true; g.fake.lookup = lookup
            g.m.connectAgain(started = atStart); advanceTimeBy(at); assertEquals("shut", g.fake.log.first()); assertTrue(g.m.on)
            g.fake.take(); g.fake.log.clear(); val asks = g.fake.asks; advanceTimeBy(6_100)
            assertEquals(LinkState.Off, g.m.link, "$at"); assertEquals(LinkNote.TakenOver, g.m.note); assertNull(g.m.detail); assertNull(g.m.stats); assertEquals(false, g.alive.last())
            advanceTimeBy(600_000); g.m.connectAgain(started = false); advanceTimeBy(60_000)
            assertFalse("shut" in g.fake.log, "${g.fake.log}"); assertNull(g.fake.up); assertEquals(asks, g.fake.asks); assertNull(f.prefs.values["x.reached"])
            // Connect takes it back, as a first connection
            g.fake.dead = false; g.fake.lookup = 0; g.m.connect(); advanceTimeBy(1_100); assertEquals(LinkState.Connected, g.m.link); assertFalse(g.fake.options!!.hold); g.m.disconnect(); runCurrent()
        }
        // in the very moment it was shut, and between the look at it and the next try
        for (look in listOf(false, true)) {
            f.prefs.setBool("x.on", true); f.prefs.setString("x.reached", "true")
            val h = Fx(this, f.prefs, f.secrets, keepsShut = true); if (look) h.fake.afterLook = h.fake::take else h.fake.takenAtOnce = true; h.m.connectAgain(started = false); val asks = h.fake.asks; advanceTimeBy(60_000)
            assertEquals(listOf("shut", "taken"), h.fake.log); assertEquals(LinkNote.TakenOver, h.m.note); assertEquals(LinkState.Off, h.m.link); assertEquals(asks, h.fake.asks)
        }
        // the same where Connect was pressed, or another server chosen, before the other app
        f.fake.lookup = 0; f.m.disconnect(); over(f); f.fake.dead = true; f.m.tryAgain(); advanceTimeBy(1_500); f.fake.take(); f.fake.log.clear(); advanceTimeBy(2_100)
        assertEquals(LinkState.Off, f.m.link); assertEquals(LinkNote.TakenOver, f.m.note); assertTrue(f.fake.log.isEmpty()); assertNull(f.fake.up)
    }

    /** It's noticed while it's tried again, and the card offers Connect until the service has gone, which can take 3 seconds. */
    @Test fun connectWhileWhatAnotherAppTookIsStillGoingConnects() = test { f ->
        f.openVpn(); over(f)
        fun going() {
            f.fake.dead = true; f.m.tryAgain(); advanceTimeBy(1_500); assertEquals(LinkState.Connecting, f.m.link)
            f.fake.take(); f.fake.slow = 3_000; advanceTimeBy(1_600); assertTrue(f.m.on); assertEquals(1, f.fake.inside, "it's going"); f.fake.log.clear()
        }
        // it connects, as a first connection
        going(); f.fake.dead = false; f.m.tryAgain(); advanceTimeBy(7_100)
        assertEquals(LinkState.Connected, f.m.link); assertNull(f.m.note); assertEquals(listOf("up"), f.fake.log.map { it.substringBefore(" ") }); assertFalse(f.fake.options!!.hold); assertEquals(true, f.alive.last())
        // without a press it's off, as ever
        f.fake.slow = 0; f.fake.over = broken; advanceTimeBy(1_100); assertEquals("Broken off.", f.m.detail)
        going(); advanceTimeBy(60_000); assertEquals(LinkState.Off, f.m.link); assertEquals(LinkNote.TakenOver, f.m.note); assertTrue(f.fake.log.isEmpty())
    }

    /** An engine that notices by itself, on the way. */
    @Test fun whatTheEngineSaysWasTakenIsOver() = test { f ->
        f.openVpn(); f.fake.fail += LinkFailed.Why.TakenOver; f.m.connect(); advanceTimeBy(60_000)
        assertEquals(LinkState.Off, f.m.link); assertEquals(LinkNote.TakenOver, f.m.note); assertEquals(1, f.engine.ups.size)
    }

    /** What the system says of its Always-on VPN is known while it's tried again too: it isn't to be offered to disconnect that. */
    @Test fun whatTheSystemKeepsOnIsKnownBeforeItWasConnected() = test { f ->
        f.openVpn(); f.m.connect(); advanceTimeBy(2_100)
        val g = Fx(this, f.prefs, f.secrets, keepsShut = true); g.fake.dead = true; g.fake.keptOn = true; g.m.systemAsks(started = false)
        runCurrent(); assertTrue(g.m.keptOn); assertFalse(g.m.blocks); assertEquals(LinkState.Connecting, g.m.link)
        advanceTimeBy(60_000); assertEquals(LinkState.NoAnswer, g.m.link); assertTrue(g.m.keptOn); assertTrue(g.m.stats!!.keptOn)
        // and when that changes
        g.fake.keptOn = false; g.fake.blocks = true; advanceTimeBy(1_100); assertFalse(g.m.keptOn); assertTrue(g.m.blocks)
    }

    /** What was connected once doesn't make a later connection one that was. */
    @Test fun whatConnectsNextIsAFirstOne() = test { f ->
        f.openVpn(); f.m.keep("Paris", "phone", profile(PARIS)); f.m.choose(f.tokyo)
        fun reached() = f.prefs.values["x.reached"]
        /** The app as it comes back, after it was connected. */
        fun back(): Fx { f.prefs.setBool("x.on", true); f.prefs.setString("x.reached", "true"); return Fx(this, f.prefs, f.secrets, keepsShut = true).also { it.fake.dead = true } }
        fun first(g: Fx, what: String) {
            advanceTimeBy(60_000); assertFalse("shut" in g.fake.log, what); assertNull(g.fake.up, what); assertNull(reached(), what)
            g.m.disconnect(); runCurrent(); assertEquals(LinkState.Off, g.m.link, what)
        }
        // the device was started, and isn't to connect then
        back().let { it.m.connectAgain(started = true); assertNull(reached()); assertEquals(LinkState.Off, it.m.link); it.m.connectAway(); first(it, "away") }
        back().let { it.m.connectAgain(started = true); it.m.systemAsks(started = false); first(it, "always on") }
        back().let { it.m.systemAsks(started = true); first(it, "always on, first") }
        // another app was the VPN by then: it was off
        back().let { it.fake.may = false; it.m.connectAgain(started = false); assertNull(reached()); it.fake.may = true; it.m.connectAgain(started = false); first(it, "another VPN") }
        back().let { it.fake.may = false; it.m.connectAgain(started = false); it.m.choose(LinkEntry("Paris", "phone")); it.fake.may = true; it.m.connectAway(); first(it, "another server") }
        f.prefs.setString("x.chosen", f.tokyo.id)
        back().let { it.m.fetched("Tokyo", "phone", LinkType.OpenVPN to ovpnProfile("remote $TOKYO 1195\n")); it.m.connect(); first(it, "a new profile") }
        back().let { it.m.remove(it.tokyo); assertNull(reached()); it.m.connectAway(); first(it, "removed") }
        // Disconnect, and after that by itself
        f.openVpn(); f.m.connect(); advanceTimeBy(2_100); assertEquals("true", reached()); f.m.disconnect(); runCurrent(); assertNull(reached())
        f.fake.dead = true; f.m.connectAway(); first(f, "disconnected")
        // (and one that is up when it's removed)
        f.fake.dead = false; f.m.connect(); advanceTimeBy(2_100); f.m.remove(f.tokyo); assertNull(reached()); runCurrent(); assertNull(f.fake.up)
    }

    @Test fun oneThatWasOverBeforeTheFirstLookWasUpAllTheSame() = test { f ->
        f.openVpn(); f.fake.answers = false
        f.m.connect(); runCurrent(); f.fake.over = broken; advanceTimeBy(1_100)          // (connected and broken off between two looks)
        assertEquals("Broken off.", f.m.detail); assertEquals("true", f.prefs.values["x.reached"])
        f.m.tryAgain(); runCurrent(); assertTrue(f.fake.options!!.hold)
        // the app is ended right then
        val g = Fx(this, f.prefs, f.secrets, keepsShut = true); g.m.connectAgain(started = false); runCurrent(); assertTrue(g.fake.options!!.hold)
    }

    @Test fun whatWasSaidOfTheOneBeforeIsGoneOnceItIsPutUpAgain() = test { f ->
        f.openVpn(); over(f)
        f.m.optionsChanged(); runCurrent(); assertNull(f.m.note); assertNull(f.m.detail)
        advanceTimeBy(1_100); assertEquals(LinkState.Connected, f.m.link); assertNull(f.m.note); assertNull(f.m.detail)
        f.fake.over = broken; advanceTimeBy(1_100); assertEquals("Broken off.", f.m.detail)
        f.m.away { assertNull(f.m.note); assertNull(f.m.detail) }; advanceTimeBy(1_100); assertEquals(LinkState.Connected, f.m.link); assertNull(f.m.note); assertNull(f.m.detail)
    }

    @Test fun anotherProfileFromThereOpensNothingEither() = test { f ->
        f.openVpn(wg to f.plain, awg to f.disguised); f.m.useType(f.tokyo, LinkType.OpenVPN); f.m.keep("Paris", "phone", profile(PARIS)); f.m.choose(f.tokyo); over(f)
        // another type that doesn't start, another server whose name isn't found
        f.fake.fail += LinkFailed.Why.Other; f.m.useType(f.tokyo, wg); advanceTimeBy(1_100); assertEquals(LinkState.NoAnswer, f.m.link); assertEquals(LinkNote.Failed, f.m.note)
        f.fake.dead = true; f.m.choose(LinkEntry("Paris", "phone")); assertEquals("true", f.prefs.values["x.reached"]); advanceTimeBy(2_000)
        // (chosen while the other is still being tried)
        f.m.choose(f.tokyo); advanceTimeBy(60_000); assertEquals(LinkNote.NoName, f.m.note); assertEquals("Tokyo", f.m.chosen?.server)
        assertEquals("true", f.prefs.values["x.reached"]); assertEquals(0, f.fake.opened); f.fake.dead = false
        // a profile that can't be read
        f.secrets.values.remove("x/amneziawg/Tokyo/phone"); f.m.useType(f.tokyo, awg); advanceTimeBy(1_100); assertEquals(LinkNote.NotReadable, f.m.note); assertEquals(LinkState.NoAnswer, f.m.link)
        assertEquals(0, f.fake.opened); f.m.useType(f.tokyo, wg); advanceTimeBy(1_100); assertEquals(LinkState.Connected, f.m.link); assertNull(f.m.note)
        // from where it's connected it's as it always was
        f.fake.fail += LinkFailed.Why.Other; f.m.useType(f.tokyo, LinkType.OpenVPN); advanceTimeBy(1_100); assertEquals(LinkState.Off, f.m.link)
    }

    /** Its tunnel lets nothing out while it's up, answered or not. But it's a connection like any other: what is chosen after it is an ordinary change. */
    @Test fun anotherTypeThatIsUpEndsItAlsoWithoutAnAnswer() = test { f ->
        f.openVpn(wg to f.plain, awg to f.disguised); f.m.useType(f.tokyo, LinkType.OpenVPN); over(f); assertTrue(f.engine.shut())
        f.fake.answers = false; f.m.useType(f.tokyo, wg); advanceTimeBy(20_000)
        assertEquals(LinkState.NoAnswer, f.m.link); assertNull(f.m.note); assertNull(f.m.stats!!.over); assertEquals(f.plain, f.fake.up)
        assertFalse(f.engine.shut()); assertEquals(0, f.fake.opened)
        // so a name that isn't found then takes it down, and this one never was connected
        f.fake.dead = true; f.m.useType(f.tokyo, LinkType.OpenVPN); advanceTimeBy(1_100); assertEquals(1, f.fake.opened); assertNull(f.fake.up); assertNull(f.prefs.values["x.reached"])
        advanceTimeBy(60_000); assertEquals(LinkState.Off, f.m.link); assertEquals(LinkNote.NoName, f.m.note)
    }

    @Test fun anEngineThatKeepsNothingShutIsNotToldOfIt() = test { f ->
        f.all(); f.m.connect(); advanceTimeBy(1_100); f.m.optionsChanged(); runCurrent()
        assertEquals(LinkOptions(), f.fake.options); assertFalse("x.reached" in f.prefs.values)          // (a Linux computer compares them)
    }

    @Test fun theTypesAreWrittenOnlyWhenThereIsMoreThanWireGuard() = test { f ->
        f.m.fetched("Tokyo", "phone", wg to f.plain)
        assertNull(f.prefs.values["x.types"])
        f.m.fetched("Tokyo", "phone", wg to f.plain, awg to f.disguised)
        assertEquals("""{"Tokyo/phone":{"use":"wireguard","has":["wireguard","amneziawg"]}}""", f.prefs.values["x.types"])
        assertEquals(setOf("x.Tokyo/phone", "x/amneziawg/Tokyo/phone"), f.secrets.values.keys)
        assertEquals("x/amneziawg/Tokyo/phone", f.m.under(f.tokyo, awg))
        f.m.useType(f.tokyo, awg)
        assertEquals("""{"Tokyo/phone":{"use":"amneziawg","has":["wireguard","amneziawg"]}}""", f.prefs.values["x.types"])
        // the same choice, read back
        val g = Fx(this, f.prefs, f.secrets)
        assertEquals(setOf(wg, awg), g.m.has(g.tokyo)); assertEquals(awg, g.m.use(g.tokyo))
        g.m.connect(); runCurrent(); assertEquals(TypedProfile(awg, g.disguised), g.engine.last)
        g.m.disconnect(); runCurrent()
        // back to nothing but WireGuard: as it was before there were types
        g.m.useType(g.tokyo, wg); g.m.fetched("Tokyo", "phone", wg to g.plain)
        assertNull(f.prefs.values["x.types"]); assertEquals(setOf("x.Tokyo/phone"), f.secrets.values.keys)
    }

    @Test fun aNewOneWithoutWireGuardGetsTheFirstThereIs() = test { f ->
        f.m.fetched("Tokyo", "phone", reality to f.other, awg to f.disguised)
        assertEquals(awg, f.m.use(f.tokyo)); assertEquals(setOf(awg, reality), f.m.has(f.tokyo))
        f.m.connect(); runCurrent(); assertEquals(TypedProfile(awg, f.disguised), f.engine.last)
    }

    @Test fun choosingATypeReconnects() = test { f ->
        f.all()
        f.m.useType(f.tokyo, awg); runCurrent(); assertNull(f.fake.up); assertEquals(LinkState.Off, f.m.link)      // (off: only chosen)
        f.m.connect(); advanceTimeBy(1_100); assertEquals(f.disguised, f.fake.up)
        f.m.useType(f.tokyo, reality); assertEquals(LinkState.Connecting, f.m.link); assertNull(f.m.since)
        advanceTimeBy(1_100)
        assertEquals(TypedProfile(reality, f.other), f.engine.last); assertEquals(LinkState.Connected, f.m.link)
        f.m.useType(f.tokyo, reality); runCurrent()                                                                 // (it is that already)
        assertEquals(listOf(awg, reality), f.engine.ups)
    }

    @Test fun anotherEntrysTypeLeavesWhatIsUp() = test { f ->
        f.all(); f.m.fetched("Paris", "phone", wg to profile(PARIS), awg to profile(PARIS, "d"))
        f.m.choose(f.tokyo); f.m.connect(); runCurrent(); f.m.useType(LinkEntry("Paris", "phone"), awg); runCurrent()
        assertEquals(listOf(wg), f.engine.ups); assertEquals(LinkState.Connected, f.m.link)
    }

    @Test fun aGoneTypeIsNotReplacedByWireGuard() = test { f ->
        f.all(); f.m.useType(f.tokyo, awg); f.m.connect(); advanceTimeBy(1_100)
        // fetched again, and the server has it no more: it stays chosen, its secret goes, and the tunnel comes down
        f.m.fetched("Tokyo", "phone", wg to f.plain, reality to f.other); runCurrent()
        assertEquals(awg, f.m.use(f.tokyo)); assertEquals(setOf(wg, reality), f.m.has(f.tokyo))
        assertEquals(LinkState.Off, f.m.link); assertEquals(LinkNote.TypeGone, f.m.note); assertNull(f.fake.up)
        assertEquals(setOf("x.Tokyo/phone", "x/reality/Tokyo/phone"), f.secrets.values.keys)
        f.m.connect(); advanceTimeBy(60_000)
        assertEquals(LinkNote.TypeGone, f.m.note); assertNull(f.fake.up); assertEquals(listOf(awg), f.engine.ups)
        // nor after the app starts again, or when the system asks
        val g = Fx(this, f.prefs, f.secrets); g.m.systemAsks(started = true); advanceTimeBy(60_000)
        assertEquals(LinkNote.TypeGone, g.m.note); assertTrue(g.engine.ups.isEmpty())
        // another one is chosen: then it connects
        f.m.useType(f.tokyo, wg); assertNull(f.m.note); f.m.connect(); runCurrent(); assertEquals(f.plain, f.fake.up)
    }

    /** As the app finds it when it starts, with Tokyo's and Paris's WireGuard profiles and these words about their types. */
    private fun TestScope.found(types: String): Fx {
        val prefs = MemoryPrefs(); val secrets = MemorySecrets()
        prefs.setString("x.profiles", """["Tokyo/phone","Paris/phone"]"""); prefs.setString("x.chosen", "Tokyo/phone"); prefs.setString("x.types", types)
        secrets.set("x.Tokyo/phone", profile(TOKYO, "plain")); secrets.set("x.Paris/phone", profile(PARIS))
        return Fx(this, prefs, secrets)
    }
    private val paris = LinkEntry("Paris", "phone")

    @Test fun aTypeThisVersionDoesNotKnowIsNotTakenForWireGuard() = runTest {
        val f = found("""{"Tokyo/phone":{"use":"quic9","has":["wireguard","quic9"]}}""")
        f.secrets.set("x/quic9/Tokyo/phone", "from a later version")
        assertNull(f.m.use(f.tokyo)); assertEquals(setOf(wg), f.m.has(f.tokyo))
        f.m.connect(); runCurrent()
        assertEquals(LinkNote.TypeGone, f.m.note); assertEquals(LinkState.Off, f.m.link); assertNull(f.fake.up)
        f.m.systemAsks(started = false); advanceTimeBy(60_000); assertTrue(f.engine.ups.isEmpty())
        // what is written for another entry, and for this one's profiles, leaves its choice as it was
        f.m.fetched("Paris", "phone", wg to profile(PARIS), awg to f.disguised)
        f.m.fetched("Tokyo", "phone", wg to f.plain, awg to f.disguised)
        val kept = f.prefs.values["x.types"]!!
        assertTrue(""""Tokyo/phone":{"use":"quic9","has":["wireguard","amneziawg","quic9"]}""" in kept, kept)
        assertNull(f.m.use(f.tokyo))
        // removed, what a later version kept for it goes too
        f.m.remove(f.tokyo); runCurrent()
        assertTrue(f.secrets.values.keys.none { "Tokyo" in it }, f.secrets.values.keys.toString())
    }

    @Test fun aFieldThisVersionDoesNotKnowChangesNothing() = runTest {
        val f = found("""{"Tokyo/phone":{"use":"amneziawg","has":["wireguard","amneziawg"],"since":5}}""")
        f.secrets.set("x/amneziawg/Tokyo/phone", f.disguised)
        assertEquals(awg, f.m.use(f.tokyo)); assertEquals(setOf(wg, awg), f.m.has(f.tokyo))
        f.m.connect(); runCurrent(); assertEquals(TypedProfile(awg, f.disguised), f.engine.last)
        f.m.useType(f.tokyo, wg); runCurrent()
        assertEquals("""{"Tokyo/phone":{"use":"wireguard","has":["wireguard","amneziawg"],"since":5}}""", f.prefs.values["x.types"])
    }

    @Test fun anEntryThatCannotBeReadIsNotTakenForWireGuard() = runTest {
        val f = found("""{"Tokyo/phone":{"use":7},"Paris/phone":{"use":"amneziawg","has":["wireguard","amneziawg"]}}""")
        assertNull(f.m.use(f.tokyo)); assertEquals(awg, f.m.use(paris)); assertEquals(setOf(wg), f.m.has(f.tokyo))
        f.m.connect(); runCurrent(); assertEquals(LinkNote.TypeGone, f.m.note); assertTrue(f.engine.ups.isEmpty())
        f.m.useType(paris, wg)
        assertTrue(""""Tokyo/phone":{"use":7}""" in f.prefs.values["x.types"]!!, f.prefs.values["x.types"])
        // until a type is chosen for it
        f.m.useType(f.tokyo, wg); f.m.connect(); runCurrent(); assertEquals(f.plain, f.fake.up)
        assertNull(f.prefs.values["x.types"]?.takeIf { "Tokyo" in it })
    }

    @Test fun textThatCannotBeReadAtAllIsNotTakenForWireGuard() = runTest {
        val broken = """{"Tokyo/phone":{"use":"amnez"""
        val f = found(broken)
        for (e in listOf(f.tokyo, paris)) assertNull(f.m.use(e))
        f.m.connect(); runCurrent(); assertEquals(LinkNote.TypeGone, f.m.note); assertTrue(f.engine.ups.isEmpty())
        // a fetch doesn't write over it: only a choice the person makes does
        f.m.fetched("Paris", "phone", wg to profile(PARIS), awg to f.disguised)
        assertEquals(broken, f.prefs.values["x.types"]); assertNull(f.m.use(paris))
        f.m.choose(f.tokyo); f.m.useType(f.tokyo, wg); f.m.connect(); runCurrent(); assertEquals(f.plain, f.fake.up)
        // and the others are still to be chosen after the next start
        val g = Fx(this, f.prefs, f.secrets)
        assertEquals(wg, g.m.use(g.tokyo)); assertNull(g.m.use(paris))
    }

    @Test fun withEveryProfileRemovedTextThatCannotBeReadGoes() = runTest {
        val broken = """{"Tokyo/phone":{"use":"amnez"""
        val f = found(broken)
        // while one is left, it stays
        f.m.remove(f.tokyo); runCurrent()
        assertEquals(broken, f.prefs.values["x.types"])
        f.m.remove(paris); runCurrent()
        assertNull(f.prefs.values["x.types"])
        // set up anew, and read the same after the next start
        f.m.fetched("Tokyo", "phone", wg to f.plain, awg to f.disguised); f.m.useType(f.tokyo, awg)
        f.m.fetched("Paris", "phone", wg to profile(PARIS))
        val g = Fx(this, f.prefs, f.secrets)
        assertEquals(awg, g.m.use(g.tokyo)); assertEquals(wg, g.m.use(paris))
    }

    @Test fun removingClearsEveryType() = test { f ->
        f.all(); f.m.useType(f.tokyo, awg); f.m.connect(); runCurrent()
        f.m.remove(f.tokyo); runCurrent()
        assertTrue(f.secrets.values.isEmpty()); assertNull(f.prefs.values["x.types"]); assertNull(f.fake.up)
        assertEquals(setOf(wg), f.m.has(f.tokyo)); assertEquals(wg, f.m.use(f.tokyo))
    }

    @Test fun anotherDeviceOnTheSameAccountKeepsTheChoice() = runTest {
        val f = Fx(this)
        // (as This Device, where a server has one profile, whatever the device is called there)
        val m = object : LinkModel(f.prefs, f.secrets, f.engine, backgroundScope, "this.", f.now) {
            override fun account(e: LinkEntry) = "this." + e.server
            fun fetched(device: String, vararg found: Pair<LinkType, String>) {
                val e = LinkEntry("Tokyo", device); writeTypes(e, found.toMap()); keepTypes(e, found.toMap().keys)
            }
        }
        m.fetched("phone", wg to f.plain, awg to f.disguised); m.useType(f.tokyo, awg)
        assertEquals(setOf("this.Tokyo", "this/amneziawg/Tokyo"), f.secrets.values.keys)
        m.fetched("pixel", wg to f.plain)
        val pixel = LinkEntry("Tokyo", "pixel")
        assertEquals(awg, m.use(pixel)); assertEquals(setOf(wg), m.has(pixel)); assertEquals(setOf("this.Tokyo"), f.secrets.values.keys)
        assertEquals("""{"Tokyo/pixel":{"use":"amneziawg","has":["wireguard"]}}""", f.prefs.values["this.types"])
    }

    @Test fun quickTypeChangesEndWithTheLast() = test { f ->
        f.all(); f.fake.slow = 700
        f.m.connect()
        val order = listOf(awg, reality, wg, awg, wg, reality)
        order.forEachIndexed { i, t -> f.m.useType(f.tokyo, t); advanceTimeBy(130L * (i + 1)) }
        advanceTimeBy(10_000)
        assertEquals(f.other, f.fake.up); assertEquals(reality, f.engine.ups.last()); assertEquals(LinkState.Connected, f.m.link)
        assertEquals(1, f.fake.together)
    }

    @Test fun whatFailsWithTheTypeBeforeDoesNotTurnItOff() = test { f ->
        f.all(); f.fake.slow = 700; f.fake.fail += LinkFailed.Why.Other
        f.m.connect(); advanceTimeBy(100); f.m.useType(f.tokyo, awg); advanceTimeBy(5_000)
        assertEquals(f.disguised, f.fake.up); assertEquals(LinkState.Connected, f.m.link); assertNull(f.m.note)
    }

    @Test fun whatIsTriedAgainAndAgainIsTheTypeChosenNow() = test { f ->
        f.all(); f.fake.dead = true
        f.m.systemAsks(started = false); advanceTimeBy(100_000)
        f.m.useType(f.tokyo, awg); f.fake.dead = false; advanceTimeBy(40_000)
        assertEquals(f.disguised, f.fake.up); assertEquals(awg, f.engine.ups.last())
    }

    @Test fun anEngineThatOnlyKnowsWireGuardRefusesAnotherType() = test { f ->
        val only = FakeEngine(f.now)
        assertEquals(setOf(wg), (only as LinkEngine).types)
        val no = runCatching { only.up(TypedProfile(awg, f.disguised), LinkOptions()) }.exceptionOrNull()
        assertEquals(LinkFailed.Why.Other, (no as LinkFailed).why); assertNull(only.up); assertTrue(only.log.isEmpty())
        only.up(TypedProfile(wg, f.plain), LinkOptions()); assertEquals(f.plain, only.up)
    }
}

internal const val TOKYO = "203.0.113.1"
internal const val PARIS = "203.0.113.2"
