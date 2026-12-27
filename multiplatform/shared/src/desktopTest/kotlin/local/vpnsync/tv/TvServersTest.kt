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
import kotlinx.coroutines.channels.Channel
import local.vpnsync.model.ServerTools
import local.vpnsync.model.ServerUpkeep
import local.vpnsync.model.ServiceAction
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets
import local.vpnsync.store.ServerToolsBundle
import local.vpnsync.store.exported
import local.vpnsync.store.ok
import local.vpnsync.ui.settings.StoreFixture

/** The servers' part of the TV app: how they come, who may change what, and when the servers are asked. */
class TvServersTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    private val fx = StoreFixture()
    private val pin = TvPin(MemorySecrets())
    private var tv: TvEntry? = null
    private var now = 0L
    private val s = TvServers(fx.store, pin, { tv }, work = Dispatchers.Unconfined, clock = { now })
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
        // left, and for the next one it's asked again
        s.open(null); s.enter(); s.ask(s.pause("Tokyo", "phone", live, true)); s.back(); assertTrue(commands.none { "vpn-usage pause" in it })
        s.ask(s.pause("Tokyo", "phone", live, true)); s.confirm("042042"); assertTrue(commands.any { "vpn-usage pause" in it && "phone" in it })
        // nothing to confirm: a right PIN does nothing
        val n = commands.size; s.confirm("042042"); assertEquals(n, commands.size)
    }

    /** One PIN for all there is to do, until the servers are left or nobody pressed anything for five minutes. */
    @Test fun thePinIsGoodForAWhile() {
        take("Tokyo"); s.choosePin("042042"); s.enter(); val live = fx.store.live["Tokyo"]!!; val one = TvServers.Page.One("Tokyo")
        s.manage("Tokyo"); assertIs<TvServers.Page.Ask>(s.page); s.yes(); assertIs<TvServers.Page.Ask>(s.page, "not without the PIN")
        s.confirm("999999"); assertFalse(s.unlocked); s.confirm("042042"); assertIs<TvServers.Page.Manage>(s.page); assertTrue(s.unlocked)
        s.back(); assertEquals(one, s.page)
        // a button is enough now
        s.ask(s.action(ServiceAction("Tokyo", "openvpn", "restart"), live)); assertTrue(commands.none { "openvpn" in it && it.endsWith("restart") })
        s.yes(); assertEquals(1, commands.count { "openvpn" in it && it.endsWith("restart") }); s.yes(); assertEquals(1, commands.count { "openvpn" in it && it.endsWith("restart") })
        // pressed now and then it stays good; left alone it doesn't, and what was open closes
        s.manage("Tokyo", "phone"); assertEquals("phone", assertIs<TvServers.Page.Manage>(s.page).device)
        repeat(3) { now += 200_000; s.touched(); assertTrue(s.unlocked) }
        now += 299_000; s.lockIfLeft(); assertTrue(s.unlocked); now += 1_000; s.lockIfLeft(); assertFalse(s.unlocked); assertEquals(one, s.page)
        // the key that comes too late doesn't bring it back, and a question that waited isn't answered with a button
        s.ask(s.action(ServiceAction("Tokyo", "reboot", "reboot"), live)); s.confirm("042042"); s.ask(s.pause("Tokyo", "phone", live, true))
        now += 300_000; s.touched(); s.yes(); assertFalse(s.unlocked); assertIs<TvServers.Page.Ask>(s.page); assertTrue(commands.none { "vpn-usage pause" in it })
        // leaving the servers, or the app, ends it
        s.confirm("042042"); assertTrue(s.unlocked); s.open(null); assertFalse(s.unlocked)
        s.enter(); s.manage("Tokyo"); s.confirm("042042"); s.shown(false); assertFalse(s.unlocked); assertNull(s.page)
        // and other servers' coming does
        s.shown(true); s.enter(); s.manage("Tokyo"); s.confirm("042042"); assertTrue(s.unlocked); take("Tokyo"); assertFalse(s.unlocked); assertEquals(TvServers.Page.NewPin, s.page)
        // without a PIN there's none to type, and nothing opens
        s.enter(); s.manage("Tokyo"); s.yes(); s.confirm("042042"); assertIs<TvServers.Page.Ask>(s.page); assertFalse(s.unlocked)
    }

    /** What takes long doesn't keep everything open: the PIN is needed again after five minutes, and the work goes on. */
    @Test fun lockedAlsoWhileItWorks() {
        take("Tokyo"); s.choosePin("042042"); s.enter(); s.manage("Tokyo"); s.confirm("042042"); assertIs<TvServers.Page.Manage>(s.page)
        s.busy("Tokyo").value = "Installing updates…"; now += 300_000; s.lockIfLeft()
        assertFalse(s.unlocked); assertEquals(TvServers.Page.One("Tokyo"), s.page); assertEquals("Installing updates…", s.doing("Tokyo"))
        // and with the PIN the pages open all the same; another change waits
        s.manage("Tokyo"); s.confirm("042042"); assertIs<TvServers.Page.Manage>(s.page)
        s.back(); s.ask(s.action(ServiceAction("Tokyo", "openvpn", "restart"), fx.store.live["Tokyo"]!!)); assertEquals(TvServers.Page.One("Tokyo"), s.page)
    }

    /** Another server of the same name shows nothing of the old one's. */
    @Test fun aNewServerOfTheSameNameIsNew() {
        take("Tokyo"); val old = fx.store.live["Tokyo"]!!; fx.platform.prefs.setString("devices.Tokyo", "[\"old-phone\"]")
        take("Tokyo"); assertTrue(old !== fx.store.live["Tokyo"]); assertNull(fx.platform.prefs.string("devices.Tokyo")); assertEquals(1, fx.store.live.size)
    }

    /** What the other apps' pages began here goes by the server's name too. */
    @Test fun whatWasBegunOnItsPagesEndsWithItsServer() {
        take("Tokyo"); s.choosePin("042042"); s.enter(); var after = false
        fx.store.launchChange { fx.store.tool("Tokyo", "/usr/local/sbin/vpn-one"); kotlinx.coroutines.delay(300); after = true; fx.store.tool("Tokyo", "/usr/local/sbin/vpn-two") }
        assertTrue(commands.any { "vpn-one" in it }); take("Tokyo"); runBlocking { kotlinx.coroutines.delay(500) }
        assertFalse(after); assertTrue(commands.none { "vpn-two" in it })
    }

    /** The server tools are older than the TV app: Install Updates brings them too, also when they're all there is. */
    @Test fun olderServerToolsAreUpdatedToo() {
        val was = ServerToolsBundle.load; ServerToolsBundle.load = { "tools".toByteArray() }
        try {
            take("Tokyo"); s.choosePin("042042"); s.enter()
            val old = ServerUpkeep(reboot = false, security = 0, updates = 0, tools = "1.20.0"); val c = fx.connector
            assertTrue(s.canUpdate(old)); assertEquals(1, s.toInstall(old)); assertFalse(s.canUpdate(old.copy(tools = ServerTools.version))); assertFalse(s.canUpdate(old.copy(tools = "99.0")))
            val all = old.copy(security = 2); assertEquals(3, s.toInstall(all)); assertTrue("Security updates" in s.updates("Tokyo", all).text && "server tools" in s.updates("Tokyo", all).text)
            assertFalse("Security updates" in s.updates("Tokyo", old).text)
            var end = Channel<String>(Channel.UNLIMITED); val scripts = mutableListOf<String>()
            c.respond = { cmd, stdin -> stdin?.decodeToString()?.takeIf { cmd.endsWith("bash -s") && "STARTED" in it }?.let { scripts += it; ok(Regex("STARTED [0-9a-f]{16}").find(it)!!.value + "\n") } }
            c.linesFor = { _, cmd -> if ("/follow " in cmd) end else null }
            s.ask(s.updates("Tokyo", old)); s.confirm("042042")
            assertEquals(TvServers.Page.Work("Tokyo"), s.page, "how far it is"); val w = s.works["Tokyo"]!!; assertEquals(listOf("Server tools"), w.steps.map { it.name }); assertEquals(TvWork.State.Works, w.steps[0].state)
            end.trySend("|==> Installing vpn-sync tools"); assertEquals("Installing vpn-sync tools", w.steps[0].now()); now += 65_000; assertEquals(65, w.steps[0].seconds)
            assertEquals("Installing updates…", s.doing("Tokyo")); assertTrue("--no-openvpn --no-wireguard" in scripts.single())
            // one thing at a time
            s.back(); assertEquals(TvServers.Page.One("Tokyo"), s.page); assertTrue(s.works["Tokyo"] === w); s.ask(s.updates("Tokyo", old)); assertEquals(TvServers.Page.One("Tokyo"), s.page)
            end.trySend("=RC 0"); end.close()
            assertEquals("The server tools on Tokyo are now ${ServerTools.version}.", fx.store.toast); assertNull(s.doing("Tokyo")); assertTrue(commands.none { "vpn-update security" in it || "vpn-update apply" in it })
            // not looked at yet: it stays to be read, and goes once it was
            assertTrue(w.ended && w.allDone); s.open(TvServers.Page.Work("Tokyo")); s.back(); assertNull(s.works["Tokyo"])
            // it fails: that's said, and nothing more is installed
            end = Channel(Channel.UNLIMITED); s.ask(s.updates("Tokyo", all)); s.confirm("042042"); end.trySend("|no space left"); end.trySend("=RC 1"); end.close()
            val f = s.works["Tokyo"]!!; assertEquals("The install failed on Tokyo. no space left", f.steps[0].note); assertEquals(listOf(TvWork.State.Failed, TvWork.State.Waits), f.steps.map { it.state }); assertTrue(f.ended && !f.allDone)
            assertEquals("The server tools on Tokyo are now ${ServerTools.version}.", fx.store.toast, "read on its page, not said twice"); s.back(); assertNull(s.doing("Tokyo")); assertTrue(commands.none { "vpn-update security" in it })
            // other servers come meanwhile: it's no longer followed, now or at the next start
            end = Channel(Channel.UNLIMITED); s.ask(s.updates("Tokyo", old)); s.confirm("042042"); assertTrue(fx.platform.prefs.string("setup.Tokyo") != null)
            take("Tokyo"); assertNull(fx.platform.prefs.string("setup.Tokyo")); assertNull(s.doing("Tokyo"))
        } finally { ServerToolsBundle.load = was }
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
