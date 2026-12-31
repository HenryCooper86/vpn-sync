package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import java.net.InetAddress
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.link.LinkType
import local.vpnsync.link.awgProfile
import local.vpnsync.platform.Platforms
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.tr
import local.vpnsync.tv.CONF
import local.vpnsync.tv.TvAddress
import local.vpnsync.tv.TvProfile
import local.vpnsync.tv.TvReceiver
import local.vpnsync.tv.TvSender
import local.vpnsync.ui.App
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.settings.StoreFixture
import local.vpnsync.ui.snapshot
import local.vpnsync.link.hysteriaLink
import local.vpnsync.link.ovpnProfile
import local.vpnsync.link.realityLink
import local.vpnsync.link.shadowsocksLink
import androidx.compose.ui.test.assertIsDisplayed

/** Send to TV: what is asked, what goes to the TV (its own receiver here), what is said when it doesn't, and pictures. */
@OptIn(ExperimentalTestApi::class)
class SendToTvTest {
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }

    /** A plain tar, as vpn-export-profiles prints. */
    private fun tar(vararg files: Pair<String, String>): String = files.joinToString("") { (name, text) ->
        val h = CharArray(512) { '\u0000' }
        fun put(at: Int, s: String) = s.forEachIndexed { i, c -> h[at + i] = c }
        put(0, name); put(100, "0000600\u0000"); put(124, "%011o\u0000".format(text.length)); put(156, "0"); put(257, "ustar\u000000")
        put(148, "%06o\u0000 ".format(h.sumOf { it.code } + 8 * 32))
        String(h) + text + "\u0000".repeat((512 - text.length % 512) % 512)
    } + "\u0000".repeat(1024)

    private fun fixture(body: (StoreFixture) -> Unit) {
        val f = StoreFixture()
        try {
            f.connector.answers["vpn-export-profiles --device 'tv'"] = ok(tar("OpenVPN/tv.ovpn" to "remote 203.0.113.7\n", "Links/amneziawg/tv.conf" to "[Interface]\nJc = 4\n", "WireGuard/tv.conf" to CONF))
            f.connector.answers["vpn-export-profiles --device 'old'"] = ok(tar("OpenVPN/old.ovpn" to "remote 203.0.113.7\n"))
            runBlocking { f.store.importExported(listOf(exported("Tokyo"))) }
            body(f)
        } finally { f.close() }
    }

    private fun english(body: ComposeUiTest.() -> Unit) = runComposeUiTest {
        runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = Strings.Language.English
        try { body() } finally { Strings.language = was }
    }

    private fun ComposeUiTest.show(m: SendToTvModel) {
        setContent { VPNSyncTheme(false) { SheetHost(Sheets()) { Box(Modifier.fillMaxSize()) {
            val s = LocalSheets.current
            LaunchedEffect(Unit) { m.sheet = s.show(tr("Send to TV")) { SendToTvContent(m) } }
        } } } }
        waitForIdle()
    }

    @Test fun theTVGetsItsWireGuardProfileAndNothingElse() = fixture { f ->
        val got = CopyOnWriteArrayList<TvProfile>()
        val tv = TvReceiver(InetAddress.getByName("127.0.0.1"), "7K2M9QXA4TBE", taken = { got += it as TvProfile; TvReceiver.OK }, ended = {})
        val real = tv.start()
        try {
            val m = SendToTvModel(f.store, "Tokyo", "tv", send = { a, p -> assertEquals("192.168.1.20:47800", a.at); TvSender.send(real.copy(code = a.code), p) })
            english {
                show(m)
                onNodeWithTag("tv-send-go").assertIsNotEnabled()
                // (set, not typed: a test's keyboard has no place for the cursor in a field of the platform's own)
                m.at = "192.168.1.20:47800"; m.code = "AAAA-AAAA-AAAA"; waitForIdle()
                onNodeWithTag("tv-send-go").assertIsEnabled().performClick(); waitForIdle()
                onNodeWithText("That isn't the code on the TV. After 10 wrong ones the TV needs a new code.").assertExists()
                assertTrue(got.isEmpty())
                m.code = "7k2m 9qxa 4tbe"; waitForIdle()
                onNodeWithTag("tv-send-go").performScrollTo().performClick(); waitForIdle()
                onNodeWithText("tv is on the TV").assertExists(); onNodeWithTag("tv-send-go").assertDoesNotExist(); onNodeWithText("Done").assertExists()
            }
            assertEquals(listOf(TvProfile("Tokyo", "tv", CONF)), got.toList())
            // nothing of it stays here
            assertEquals("", m.code)
            assertTrue(f.store.profilesDir.listFiles().isNullOrEmpty())
            assertTrue(f.platform.prefs.keys().none { "PrivateKey" in (f.platform.prefs.string(it) ?: "") })
        } finally { tv.close() }
    }

    /** A device with both types, and one with AmneziaWG alone. */
    private fun StoreFixture.disguised() {
        connector.answers["vpn-export-profiles --device 'two'"] = ok(tar("WireGuard/two.conf" to CONF, "Links/amneziawg/two.conf" to awgProfile()))
        connector.answers["vpn-export-profiles --device 'awg'"] = ok(tar("Links/amneziawg/awg.conf" to awgProfile()))
    }

    @Test fun theTypeIsAskedOnlyWithTwo() = fixture { f ->
        f.disguised()
        val got = mutableListOf<String>()
        fun model(device: String) = SendToTvModel(f.store, "Tokyo", device, send = { _, p -> got += (p as TvProfile).conf; TvSender.Result.Sent }).also { it.at = "192.168.1.20"; it.code = "7K2M9QXA4TBE" }
        english {
            val m = model("two")
            show(m)
            onNodeWithText("Connect with").assertExists(); onNodeWithTag("tv-send-type-wireguard").assertIsSelected()
            onNodeWithText("WireGuard in disguise, for networks that block WireGuard.").assertExists()
            onNodeWithTag("tv-send-type-amneziawg").performScrollTo().performClick(); waitForIdle(); onNodeWithTag("tv-send-type-amneziawg").assertIsSelected()
            onNodeWithTag("tv-send-go").performScrollTo().performClick(); waitForIdle()
            assertTrue(m.sent, m.error)
            // one type, whichever it is: nothing to choose, and it's the one that goes (tv's AmneziaWG one here is
            // not whole, so it isn't one to send)
            val one = model("tv"); runBlocking { one.look() }; assertEquals(emptyList(), one.choices); one.go()
            val awg = model("awg"); runBlocking { awg.look() }; assertEquals(emptyList(), awg.choices); awg.go()
        }
        assertEquals(listOf(awgProfile(), CONF, awgProfile()), got)
    }

    @Test fun sendBeforeTheTypesWereLookedUpAsksFirst() = fixture { f ->
        f.disguised()
        var sends = 0
        val m = SendToTvModel(f.store, "Tokyo", "two", send = { _, _ -> sends++; TvSender.Result.Sent }); m.at = "192.168.1.20"; m.code = "7K2M9QXA4TBE"
        english {
            // the look that the sheet makes fails, so nothing was offered
            val real = f.connector.answers.getValue("vpn-export-profiles --device 'two'")
            f.connector.answers["vpn-export-profiles --device 'two'"] = ok("", 65, "no such device")
            runBlocking { m.look() }; assertEquals(emptyList(), m.choices)
            f.connector.answers["vpn-export-profiles --device 'two'"] = real
            m.go()
            assertEquals(0, sends); assertEquals(listOf(LinkType.WireGuard, LinkType.AmneziaWG), m.choices)
            assertEquals("two has more than one type. Choose one above, then press Send.", m.error)
            m.go(); assertEquals(1, sends); assertTrue(m.sent, m.error)
        }
    }

    @Test fun aChosenTypeThatIsGoneIsNotSwappedForAnother() = fixture { f ->
        f.disguised()
        var sends = 0
        val m = SendToTvModel(f.store, "Tokyo", "two", send = { _, _ -> sends++; TvSender.Result.Sent }); m.at = "192.168.1.20"; m.code = "7K2M9QXA4TBE"
        english {
            runBlocking { m.look() }; m.useType(LinkType.AmneziaWG)
            f.connector.answers["vpn-export-profiles --device 'two'"] = ok(tar("WireGuard/two.conf" to CONF))
            m.go(); assertEquals(0, sends); assertEquals("AmneziaWG isn't set up for two on Tokyo any more. Choose another type to connect.", m.error)
            assertEquals(listOf(LinkType.WireGuard), m.choices)
            m.useType(LinkType.WireGuard); assertNull(m.error); m.go(); assertEquals(1, sends)
        }
    }

    @Test fun anOldTvIsSaidToBeTooOld() = fixture { f ->
        f.disguised()
        // (an old TV's receiver knew WireGuard alone)
        val tv = TvReceiver(InetAddress.getByName("127.0.0.1"), "7K2M9QXA4TBE", taken = { TvReceiver.OK }, ended = {})
        val real = tv.start()
        try {
            val m = SendToTvModel(f.store, "Tokyo", "awg", send = { _, p -> sendToTv(real, p) }); m.at = "192.168.1.20"; m.code = "7K2M9QXA4TBE"
            english {
                m.go()
                assertTrue(!m.sent)
                assertEquals("The TV's VPN Sync is too old for this. Update it there first.", m.error)
            }
        } finally { tv.close() }
    }

    @Test fun cancelStopsWhatIsNotOnItsWayYet() = fixture { f ->
        var sends = 0
        val m = SendToTvModel(f.store, "Tokyo", "tv", send = { _, _ -> sends++; TvSender.Result.Sent }); m.at = "192.168.1.20"; m.code = "7K2M9QXA4TBE"
        // (closed while the server is still asked for the profile)
        f.connector.before = { m.close() }
        m.go(); assertEquals(0, sends); assertTrue(!m.sent && !m.working)
        // on its way already: it goes through, and that is said
        f.connector.before = {}
        lateinit var n: SendToTvModel
        n = SendToTvModel(f.store, "Tokyo", "tv", send = { _, _ -> n.close(); TvSender.Result.Sent }); n.at = m.at; n.code = m.code
        n.go(); assertTrue(n.sent); assertEquals("tv is on the TV", f.store.toast)
    }

    @Test fun whatIsSaidWhenItDoesNotGetThere() = fixture { f ->
        var r = TvSender.Result.NoTV; var sends = 0
        val m = SendToTvModel(f.store, "Tokyo", "tv", send = { _, _ -> sends++; r })
        m.at = "192.168.1.20"; m.code = "7K2M9QXA4TBE"
        english {
            m.go(); assertTrue(m.error!!.startsWith("No TV answered at 192.168.1.20:47800.")); assertTrue("A VPN is on here too" !in m.error!!)
            f.store.vpnOn = { true }; m.go(); assertTrue(m.error!!.endsWith("A VPN is on here too: turn it off while you send."))
            val seen = mutableSetOf<String>()
            for (x in TvSender.Result.entries - TvSender.Result.Sent) { r = x; m.go(); assertTrue(!m.sent && !m.working); assertTrue(seen.add(m.error!!), "$x") }
            // a device without WireGuard, and one that isn't there: the TV isn't asked at all
            sends = 0
            val old = SendToTvModel(f.store, "Tokyo", "old", send = { _, _ -> sends++; TvSender.Result.Sent }); old.at = m.at; old.code = m.code; old.go()
            assertEquals("old has no profile that the TV can connect with.", old.error)
            f.connector.answers["vpn-export-profiles --device 'gone'"] = ok("", 65, "no such device: gone")
            val gone = SendToTvModel(f.store, "Tokyo", "gone", send = { _, _ -> sends++; TvSender.Result.Sent }); gone.at = m.at; gone.code = m.code; gone.go()
            assertTrue("no such device" in gone.error!!); assertEquals(0, sends)
        }
    }

    @Test fun onlyATVAtHome() = fixture { f ->
        val m = SendToTvModel(f.store, "Tokyo", "tv", send = { _, _ -> error("not to be sent") })
        m.code = "7K2M9QXA4TBE"
        for (a in listOf("203.0.113.9:47800", "8.8.8.8", "192.168.1.300", "192.168.1.20:0", "192.168.1.20:70000")) { m.at = a; assertTrue(m.addressProblem, a); assertTrue(!m.ready, a); m.go() }
        for (a in listOf("", "192.168", "192.168.1.")) { m.at = a; assertTrue(!m.addressProblem, a); assertTrue(!m.ready, a) }
        m.at = "10.0.0.7"; assertTrue(m.ready)
        m.code = "7K2M"; assertTrue(!m.ready)
    }

    @Test fun aScannedCodeAsksWhoseProfileAndSendsNothingByItself() = Demo().use { d ->
        d.quiet()
        english {
            val sheets = Sheets()
            setContent { App(d.store, sheets = sheets) }
            waitForIdle()
            Platforms.incomingLink.value = "vpnsync://tv?at=192.168.1.20:47800&code=7K2M9QXA4TBE"; waitForIdle()
            assertNull(Platforms.incomingLink.value)
            onNodeWithText("Whose profile").assertExists(); onNodeWithText("7K2M-9QXA-4TBE").assertExists(); onNodeWithText("192.168.1.20:47800").assertExists()
            onNodeWithTag("tv-send-go").assertExists(); assertTrue(onAllNodesWithText("living-room-tv is on the TV").fetchSemanticsNodes().isEmpty())
            sheets.closeAll(); waitForIdle()
            // another's link, or an address that isn't at home
            for (l in listOf("vpnsync://tv?at=8.8.8.8:47800&code=7K2M9QXA4TBE", "vpnsync://other", "vpnsync://tv?at=192.168.1.20&code=short")) {
                Platforms.incomingLink.value = l; waitForIdle(); assertTrue(!sheets.open, l); assertNull(Platforms.incomingLink.value)
            }
        }
    }

    @Test fun theOneTVIsSuggested() = Demo().use { d ->
        d.quiet()
        val a = TvAddress("192.168.1.20", 47800, "7K2M9QXA4TBE")
        val m = SendToTvModel(d.store, "Tokyo", null, a); m.suggest()
        assertEquals("living-room-tv", m.device); assertTrue(m.ready)
        val f = StoreFixture()
        try {
            runBlocking { f.store.importExported(listOf(exported("Tokyo"), exported("Osaka"))) }
            f.connector.answers["vpn-export-profiles --list"] = ok(listOf("bedroom-tv", "living-room-tv", "phone").joinToString("") { "DEVICE\t$it\tyes\tyes\tno\n" })
            runBlocking { f.store.live["Tokyo"]!!.refreshDevices() }
            val two = SendToTvModel(f.store, "Tokyo", null, a); two.suggest(); assertNull(two.device); assertTrue(!two.ready)
            two.pick("phone"); assertTrue(two.ready)
            // another server: its devices are others
            two.choose("Osaka"); assertNull(two.device); assertTrue(!two.ready)
        } finally { f.close() }
    }

    @Test fun serversGoWithTheirKeysAndNothingOfTheirCloud() = fixture { f ->
        runBlocking { f.store.importExported(listOf(exported("Outside", host = "203.0.113.2", hostKey = "ssh-ed25519 AAAAo", jump = "Tokyo", privateIP = "172.26.0.2", region = "ap-northeast-1", instance = "x"), exported("Alone", host = "203.0.113.3", hostKey = "ssh-ed25519 AAAAa"))) }
        var got: local.vpnsync.tv.TvHandOver? = null
        val m = SendToTvModel(f.store, "", null, servers = true, send = { _, p -> got = p; TvSender.Result.Sent })
        m.at = "192.168.1.20"; m.code = "7K2M-9QXA-4TBE"; assertTrue(m.ready)
        m.toggle("Tokyo"); m.toggle("Alone"); assertEquals(listOf("Outside", "Tokyo"), m.going, "the one it's reached through")
        m.go(); assertTrue(m.sent, m.error)
        val s = (got as local.vpnsync.tv.TvServerKeys).servers
        assertEquals(listOf("Outside", "Tokyo"), s.map { it.name }); assertEquals("Tokyo", s[0].jump); assertNull(s[0].region); assertNull(s[0].instance); assertTrue(s.all { it.key == f.key })
        val none = SendToTvModel(f.store, "", null, servers = true); none.at = m.at; none.code = "7K2M-9QXA-4TBE"; f.store.servers.forEach { none.toggle(it.name) }; assertEquals(false, none.ready)
        for ((r, says) in listOf(TvSender.Result.TooOld to "too old", TvSender.Result.NotTaken to "take the servers", TvSender.Result.Unknown to "has the servers")) {
            val x = SendToTvModel(f.store, "", null, servers = true, send = { _, _ -> r }); x.at = "192.168.1.20"; x.code = "7K2M-9QXA-4TBE"; x.go(); assertTrue(says in x.error!!, x.error)
        }
    }

    @Test fun pictures() = Demo().use { d ->
        d.quiet()
        fun shot(name: String, width: Int = 400, height: Int = 860, dark: Boolean = false, chinese: Boolean = false, make: () -> SendToTvModel) {
            val sheets = Sheets(); val m = make()
            assertTrue(snapshot("send-to-tv-$name", width = width, height = height, dark = dark, chinese = chinese) {
                SheetHost(sheets) { Box(Modifier.fillMaxSize()) { LaunchedEffect(Unit) { m.sheet = sheets.show(tr("Send to TV"), dismissLabel = tr(if (m.sent) "Done" else "Cancel")) { SendToTvContent(m) } } } }
            }.length() > 1000)
        }
        val a = TvAddress("192.168.1.20", 47800, "7K2M9QXA4TBE")
        shot("typed") { SendToTvModel(d.store, "Tokyo", "living-room-tv") }
        shot("scanned-dark", dark = true) { SendToTvModel(d.store, "Tokyo", null, a).apply { suggest() } }
        shot("scanned-zh", chinese = true) { SendToTvModel(d.store, "Tokyo", null, a).apply { suggest() } }
        shot("wide", width = 1100, height = 800) { SendToTvModel(d.store, "Tokyo", "living-room-tv").apply { at = "8.8.8.8" } }
        shot("servers") { SendToTvModel(d.store, "", null, a, servers = true) }
        shot("servers-sent-dark", dark = true) { SendToTvModel(d.store, "", null, a, servers = true).apply { go(); d.advance(5_000) } }
        shot("sent-dark", dark = true) { SendToTvModel(d.store, "Tokyo", "living-room-tv", a).apply { go(); d.advance(5_000) } }
    }

    /** The types a current TV takes. */
    private val every = LinkType.entries.toSet()

    private fun links(d: String, host: String = "203.0.113.7") = arrayOf(
        "Reality/$d.txt" to realityLink(host) + "\n", "Links/hysteria2/$d.txt" to hysteriaLink(host) + "\n",
        "Links/shadowsocks/$d.txt" to shadowsocksLink(host) + "\n", "OpenVPN/$d.ovpn" to ovpnProfile("remote $host 1194\n"),
    )

    @Test fun theLinksAreOfferedAndGoToATvThatTakesThem() = fixture { f ->
        f.connector.answers["vpn-export-profiles --device 'all'"] = ok(tar("WireGuard/all.conf" to CONF, "Links/amneziawg/all.conf" to awgProfile(), *links("all")))
        val got = CopyOnWriteArrayList<TvProfile>()
        fun tv() = TvReceiver(InetAddress.getByName("127.0.0.1"), "7K2M9QXA4TBE", taken = { got += it as TvProfile; TvReceiver.OK }, ended = {}, types = every)
        fun model(on: TvReceiver) = on.start().let { real -> SendToTvModel(f.store, "Tokyo", "all", send = { _, p -> sendToTv(real, p) }) }.also { it.at = "192.168.1.20"; it.code = "7K2M9QXA4TBE" }
        val about = mapOf(
            LinkType.Reality to "Looks like a visit to an ordinary website. For strict networks.",
            LinkType.Hysteria2 to "Fast on poor connections. Uses UDP, which some networks slow down.",
            LinkType.Shadowsocks to "Simple and light. Encrypted, but not disguised.",
            LinkType.OpenVPN to "The oldest one. Slower, but works in many places.",
        )
        val receivers = mutableListOf<TvReceiver>()
        try {
            val m = model(tv().also { receivers += it })
            english {
                show(m)
                assertEquals(every.sorted(), m.choices); onNodeWithTag("tv-send-type-wireguard").assertIsSelected()
                for ((type, said) in about) { onNodeWithText(said).assertExists(); onNodeWithTag("tv-send-type-${type.id}").performScrollTo().assertIsDisplayed() }
                onNodeWithTag("tv-send-type-shadowsocks").performClick(); waitForIdle(); onNodeWithTag("tv-send-type-shadowsocks").assertIsSelected()
                // (the note is WireGuard's: it says nothing about a link)
                onNodeWithText("is connected with WireGuard right now", substring = true).assertDoesNotExist()
                onNodeWithTag("tv-send-go").performScrollTo().performClick()
                waitUntil(timeoutMillis = 10_000) { m.sent || m.error != null }
                assertTrue(m.sent, m.error)
            }
            assertEquals(listOf(TvProfile("Tokyo", "all", shadowsocksLink() + "\n")), got.toList())
            for (type in listOf(LinkType.Reality, LinkType.Hysteria2, LinkType.OpenVPN)) {
                val n = model(tv().also { receivers += it })
                runBlocking { n.look() }; n.useType(type); english { n.go(); waitUntil(timeoutMillis = 10_000) { n.sent || n.error != null } }
                assertTrue(n.sent, n.error)
                assertEquals(when (type) { LinkType.Reality -> realityLink() + "\n"; LinkType.OpenVPN -> ovpnProfile("remote 203.0.113.7 1194\n"); else -> hysteriaLink() + "\n" }, got.last().conf)
            }
        } finally { receivers.forEach { it.close() } }
    }

    @Test fun aDeviceWithOneLinkHasNothingToChoose() = fixture { f ->
        f.connector.answers["vpn-export-profiles --device 'ss'"] = ok(tar("Links/shadowsocks/ss.txt" to shadowsocksLink()))
        val got = mutableListOf<String>()
        val m = SendToTvModel(f.store, "Tokyo", "ss", send = { _, p -> got += (p as TvProfile).conf; TvSender.Result.Sent }); m.at = "192.168.1.20"; m.code = "7K2M9QXA4TBE"
        runBlocking { m.look() }; assertEquals(emptyList(), m.choices); assertEquals(LinkType.Shadowsocks, m.type)
        m.go(); assertTrue(m.sent, m.error); assertEquals(listOf(shadowsocksLink()), got)
    }

    @Test fun aLinkTheTvWouldRefuseIsNotOffered() = fixture { f ->
        // a server at home, and a Hysteria2 link from before links named the certificate
        f.connector.answers["vpn-export-profiles --device 'home'"] = ok(tar("WireGuard/home.conf" to CONF, *links("home", "192.168.1.5")))
        f.connector.answers["vpn-export-profiles --device 'nopin'"] = ok(tar("WireGuard/nopin.conf" to CONF, "Links/hysteria2/nopin.txt" to hysteriaLink(pin = ""), "Links/shadowsocks/nopin.txt" to shadowsocksLink()))
        f.connector.answers["vpn-export-profiles --device 'only'"] = ok(tar(*links("only", "10.0.0.5")))
        fun model(device: String) = SendToTvModel(f.store, "Tokyo", device, send = { _, _ -> error("not to be sent") }).also { it.at = "192.168.1.20"; it.code = "7K2M9QXA4TBE" }
        val home = model("home"); runBlocking { home.look() }; assertEquals(emptyList(), home.choices); assertEquals(LinkType.WireGuard, home.type)
        val pinless = model("nopin"); runBlocking { pinless.look() }; assertEquals(listOf(LinkType.WireGuard, LinkType.Shadowsocks), pinless.choices)
        val only = model("only")
        english { only.go() }
        assertEquals("only has no profile that the TV can connect with.", only.error)
    }

    @Test fun aTvFromBeforeTheLinksIsSaidToBeTooOld() = fixture { f ->
        f.connector.answers["vpn-export-profiles --device 'all'"] = ok(tar("WireGuard/all.conf" to CONF, *links("all")))
        // (the version before: WireGuard and AmneziaWG)
        val tv = TvReceiver(InetAddress.getByName("127.0.0.1"), "7K2M9QXA4TBE", taken = { error("not to be taken") }, ended = {}, types = setOf(LinkType.WireGuard, LinkType.AmneziaWG))
        val real = tv.start()
        try {
            for (type in listOf(LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks, LinkType.OpenVPN)) {
                val m = SendToTvModel(f.store, "Tokyo", "all", send = { _, p -> sendToTv(real, p) }); m.at = "192.168.1.20"; m.code = "7K2M9QXA4TBE"
                runBlocking { m.look() }; m.useType(type)
                english { m.go(); waitUntil(timeoutMillis = 10_000) { m.sent || m.error != null } }
                assertTrue(!m.sent)
                assertEquals("The TV's VPN Sync is too old for this. Update it there first.", m.error)
            }
        } finally { tv.close() }
    }
}
