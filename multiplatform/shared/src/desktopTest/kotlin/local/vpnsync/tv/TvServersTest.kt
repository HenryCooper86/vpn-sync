package local.vpnsync.tv

import java.net.InetAddress
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.model.ServerUpkeep
import local.vpnsync.model.ServiceAction
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets
import local.vpnsync.store.exported
import local.vpnsync.store.ok
import local.vpnsync.ui.settings.StoreFixture

/** The servers' part of the TV app: how they come, who may change what, and when the servers are asked. */
class TvServersTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    private val fx = StoreFixture()
    private val pin = TvPin(MemorySecrets())
    private var tv: TvEntry? = null
    private val s = TvServers(fx.store, pin, { tv }, work = Dispatchers.Unconfined)
    private val scope = CoroutineScope(Job() + Dispatchers.Default)
    @AfterTest fun end() { fx.close(); scope.cancel(); Strings.language = Strings.Language.System }

    private fun take(vararg names: String) = runBlocking { s.take(names.mapIndexed { i, n -> exported(n, host = "203.0.113.${i + 1}", hostKey = "ssh-ed25519 AAAA$n") }) }
    private val commands: List<String> get() = fx.connector.opened.flatMap { it.runs }

    @Test fun whatIsSentReplacesWhatWasThere() {
        assertTrue(take("Tokyo", "Paris")); assertEquals(TvServers.Page.NewPin, s.page)
        assertTrue(s.choosePin("042042")); assertTrue(pin.exists)
        assertFalse(s.choosePin("111111"), "only once"); assertTrue(pin.check("042042"))
        // servers of somebody else's: a PIN of their own, and nothing left of the ones before
        assertTrue(take("Mine"))
        assertFalse(pin.exists); assertEquals(listOf("Mine"), fx.store.servers.map { it.name })
        assertNull(fx.platform.secrets.get("key.Tokyo")); assertNull(fx.platform.secrets.get("key.Paris"))
    }

    @Test fun whatIsntWholeChangesNothing() {
        take("Tokyo"); s.choosePin("042042")
        val bad = listOf(emptyList(), listOf(exported("A"), exported("A")), listOf(exported(" ")), listOf(exported("A", host = "")), listOf(exported("A").copy(key = "no key")))
        for (b in bad) assertFalse(runBlocking { s.take(b) })
        assertEquals(listOf("Tokyo"), fx.store.servers.map { it.name }); assertTrue(pin.check("042042"))
    }

    @Test fun aPinOnlyRightAfterServersCame() {
        take("Tokyo"); s.back(); assertNull(s.page)
        assertFalse(s.choosePin("042042")); s.enter(); assertFalse(s.choosePin("042042")); assertFalse(pin.exists)
    }

    @Test fun changesNeedThePin() {
        take("Tokyo"); s.choosePin("042042"); s.enter(); assertEquals(TvServers.Page.One("Tokyo"), s.page)
        val live = fx.store.live["Tokyo"]!!
        s.ask(s.action(ServiceAction("Tokyo", "openvpn", "restart"), live)); assertIs<TvServers.Page.Ask>(s.page)
        var right: Boolean? = null
        s.confirm("999999") { right = it }; assertEquals(false, right); assertIs<TvServers.Page.Ask>(s.page)
        assertTrue(commands.none { "vpn-service" in it })
        s.confirm("042042") { right = it }; assertEquals(true, right); assertEquals(TvServers.Page.One("Tokyo"), s.page)
        assertTrue(commands.any { "vpn-service" in it && "openvpn" in it && it.endsWith("restart") }, "$commands")
        // for the next one it's asked again
        s.ask(s.pause("Tokyo", "phone", live, true)); s.back(); assertTrue(commands.none { "vpn-usage pause" in it })
        s.ask(s.pause("Tokyo", "phone", live, true)); s.confirm("042042"); assertTrue(commands.any { "vpn-usage pause" in it && "phone" in it })
        // nothing to confirm: a right PIN does nothing
        val n = commands.size; s.confirm("042042"); assertEquals(n, commands.size)
    }

    @Test fun whatItSaysOfThisTv() {
        take("Tokyo"); val live = fx.store.live["Tokyo"]!!; tv = TvEntry("Tokyo", "tv")
        assertTrue("This TV is that device" in s.pause("Tokyo", "tv", live, true).text); assertFalse("This TV" in s.pause("Tokyo", "phone", live, true).text)
        assertTrue("This TV" in s.action(ServiceAction("Tokyo", "wireguard", "restart"), live).text); assertFalse("This TV" in s.action(ServiceAction("Tokyo", "openvpn", "restart"), live).text)
        tv = null; assertFalse("This TV" in s.action(ServiceAction("Tokyo", "reboot", "reboot"), live).text)
    }

    @Test fun serversAreAskedOnlyWhileTheirScreensAreOpen() {
        take("Tokyo"); s.choosePin("042042"); s.open(null)
        assertTrue(fx.connector.opened.none { it.isActive })
        s.enter(); assertTrue(fx.connector.opened.any { it.isActive })
        s.back(); assertTrue(fx.connector.opened.none { it.isActive }, "back on the first screen")
        s.enter(); s.shown(false); assertTrue(fx.connector.opened.none { it.isActive }, "the app is left"); assertNull(s.page)
        s.shown(true); assertTrue(fx.connector.opened.none { it.isActive })
        assertFalse(fx.store.locked)
    }

    /** Installing takes minutes and goes by the server's name: it doesn't go on, on another one that got the name meanwhile. */
    @Test fun whatWasRunningEndsWithItsServer() {
        take("Tokyo"); s.choosePin("042042"); s.enter()
        fx.connector.takes = { if ("vpn-update security" in it) 400L else 0L }
        val u = ServerUpkeep(security = 3, programs = listOf(ServerUpkeep.Program("xray", "Xray", "1", "2", newer = true)))
        assertTrue(s.canUpdate(u)); s.ask(s.updates("Tokyo", u)); s.confirm("042042")
        assertTrue(commands.any { "vpn-update security" in it })
        runBlocking { assertTrue(s.take(listOf(exported("Tokyo", host = "198.51.100.7", hostKey = "ssh-ed25519 AAAAother")))); kotlinx.coroutines.delay(700) }
        assertTrue(commands.none { "vpn-update apply" in it }, "$commands"); assertNull(s.busy("Tokyo").value)
    }

    @Test fun aSecondPressIsNoSecondQuestion() {
        take("Tokyo"); s.choosePin("042042"); s.enter(); val live = fx.store.live["Tokyo"]!!
        repeat(2) { s.ask(s.action(ServiceAction("Tokyo", "reboot", "reboot"), live)) }
        s.confirm("042042"); assertEquals(TvServers.Page.One("Tokyo"), s.page); assertEquals(1, commands.count { "vpn-service reboot" in it })
    }

    /** A key whose removal couldn't be written goes when the app starts again. */
    @Test fun keysOfNoServerGo() {
        take("Tokyo"); fx.platform.secrets.set("key.Gone", "x"); fx.platform.secrets.set("tv.Gone", "x")
        TvServers(fx.store, pin, { null })
        assertNull(fx.platform.secrets.get("key.Gone")); assertEquals("x", fx.platform.secrets.get("tv.Gone")); assertTrue(fx.platform.secrets.get("key.Tokyo") != null)
    }

    @Test fun forgotten() {
        take("Tokyo", "Paris"); s.choosePin("042042"); s.open(TvServers.Page.Forget); s.forgetAll()
        assertNull(s.page); assertFalse(s.any); assertFalse(pin.exists); assertNull(fx.platform.secrets.get("key.Tokyo"))
    }

    /** From a sender to the TV, over a real socket. */
    @Test fun handedOver() {
        val m = TvModel(MemoryPrefs(), MemorySecrets(), TvModelTest.FakeTunnel(System::currentTimeMillis), scope, { InetAddress.getByName("127.0.0.1") }, takeServers = { s.take(it) })
        fun at(): TvAddress { m.add(); return (m.adding as TvModel.Adding.Waiting).at }
        val a = at()
        assertEquals(TvSender.Result.Sent, TvSender.send(a, TvServerKeys(listOf(exported("Tokyo", altPort = 2222)))))
        assertEquals(2222, fx.store.server("Tokyo")?.altPort); assertEquals(TvServers.Page.NewPin, s.page)
        assertEquals(TvSender.Result.NoTV, TvSender.send(a, TvServerKeys(listOf(exported("Tokyo"))), connectMs = 1000), "a code is good once")
        assertEquals(TvSender.Result.NotTaken, TvSender.send(at(), TvServerKeys(emptyList())))
        // a profile still is one
        assertEquals(TvSender.Result.Sent, TvSender.send(at(), TvProfile("Tokyo", "tv", CONF))); assertEquals(1, m.profiles.size)
        assertFalse(TvServerKeys(listOf(exported("Tokyo"))).toString().contains("PRIVATE KEY"))
    }

    /** A TV with 1.20 knows only profiles. */
    @Test fun anOlderTv() {
        val old = TvReceiver(InetAddress.getByName("127.0.0.1"), taken = { TvReceiver.NOT_A_PROFILE }, ended = {})
        try { assertEquals(TvSender.Result.TooOld, TvSender.send(old.start(), TvServerKeys(listOf(exported("Tokyo"))))) } finally { old.close() }
    }
}
