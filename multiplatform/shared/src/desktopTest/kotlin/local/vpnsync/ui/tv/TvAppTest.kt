package local.vpnsync.ui.tv

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.graphics.toAwtImage
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runDesktopComposeUiTest
import java.net.InetAddress
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.link.LinkEngine
import local.vpnsync.link.LinkFailed
import local.vpnsync.link.LinkStats
import local.vpnsync.link.LinkType
import local.vpnsync.link.awgProfile
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets
import local.vpnsync.tv.CONF
import local.vpnsync.tv.TvLink
import local.vpnsync.tv.TvModel
import local.vpnsync.tv.TvModelTest
import local.vpnsync.tv.TvProfile
import local.vpnsync.tv.TvSender
import local.vpnsync.tv.TvUpdate
import local.vpnsync.link.hysteriaLink
import local.vpnsync.link.ovpnProfile
import local.vpnsync.link.realityLink
import local.vpnsync.link.shadowsocksLink
import androidx.compose.ui.test.assertIsDisplayed

/** The TV app with nothing but a remote: arrows, OK and (on Android) Back. */
@OptIn(ExperimentalTestApi::class)
class TvAppTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    private val scope = CoroutineScope(Job() + Dispatchers.Main)
    @AfterTest fun reset() { Strings.language = Strings.Language.System; scope.cancel() }

    private val tunnel = TvModelTest.FakeTunnel(System::currentTimeMillis)
    private var other = false
    private val m = TvModel(MemoryPrefs(), MemorySecrets(), tunnel, scope, { InetAddress.getByName("127.0.0.1") }, otherVpn = { other })

    /** Arrows move the focus, as Android does by itself and a desktop doesn't. */
    @Composable private fun Remote(content: @Composable () -> Unit) {
        val focus = LocalFocusManager.current
        val ways = mapOf(Key.DirectionUp to FocusDirection.Up, Key.DirectionDown to FocusDirection.Down, Key.DirectionLeft to FocusDirection.Left, Key.DirectionRight to FocusDirection.Right)
        Box(Modifier.onKeyEvent { e -> ways[e.key]?.let { if (e.type == KeyEventType.KeyDown) focus.moveFocus(it); true } ?: false }) { content() }
    }
    private fun ComposeUiTest.press(k: Key, vararg more: Any) { for (x in listOf(k) + more.map { it as Key }) { onRoot().performKeyInput { pressKey(x) }; waitForIdle() } }
    private fun ComposeUiTest.focus(tag: String) = waitUntil(timeoutMillis = 5_000) { runCatching { onNodeWithTag(tag).assertIsFocused() }.isSuccess }

    private fun ComposeUiTest.keep(name: String) =
        javax.imageio.ImageIO.write(onRoot().captureToImage().toAwtImage(), "png", java.io.File("build/snapshots/$name.png").apply { parentFile.mkdirs() })

    /** The app's own picture is on the screen, which is kept to be looked at. */
    private fun ComposeUiTest.picture(name: String) {
        onNodeWithTag("tv-picture", useUnmergedTree = true).assertExists()
        javax.imageio.ImageIO.write(onRoot().captureToImage().toAwtImage(), "png", java.io.File("build/snapshots/$name.png").apply { parentFile.mkdirs() })
    }

    @Test fun fromNothingToConnected() = runDesktopComposeUiTest(960, 540) {
        setContent { Remote { TvApp(m) } }
        focus("tv-add"); picture("tv-welcome"); press(Key.DirectionCenter); focus("tv-cancel")
        val at = (assertNotNull(m.adding) as TvModel.Adding.Waiting).at
        onNodeWithTag("tv-at").assertTextEquals(at.at)
        // cancelled: that code is good for nothing
        press(Key.DirectionCenter); focus("tv-add")
        assertEquals(TvSender.Result.NoTV, TvSender.send(at, TvProfile("Tokyo", "tv", CONF), connectMs = 1000))
        press(Key.DirectionCenter); focus("tv-cancel")
        val again = (m.adding as TvModel.Adding.Waiting).at
        assertTrue(again.code != at.code)
        assertEquals(TvSender.Result.Sent, TvSender.send(again, TvProfile("Tokyo", "tv", CONF)))
        waitUntil(timeoutMillis = 5_000) { m.adding is TvModel.Adding.Got }; focus("tv-connect-now"); onNodeWithText("Tokyo is on this TV").assertExists()
        press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { m.link == TvLink.Connected }
        focus("tv-press"); onNodeWithTag("tv-state", useUnmergedTree = true).assertTextEquals("Connected"); assertEquals(CONF, tunnel.up)
        // connected, the app's own picture is there in place of an icon
        picture("tv-connected")
        press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { tunnel.up == null }; onNodeWithTag("tv-state", useUnmergedTree = true).assertTextEquals("Not connected"); onNodeWithTag("tv-picture", useUnmergedTree = true).assertDoesNotExist()
    }

    @Test fun anotherServersProfileWhileConnected() = runDesktopComposeUiTest(960, 540) {
        m.keep(TvProfile("Tokyo", "tv", CONF)); setContent { Remote { TvApp(m) } }
        focus("tv-press"); press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { m.on }
        runOnIdle { m.add() }; waitUntil(timeoutMillis = 5_000) { m.adding is TvModel.Adding.Waiting }
        val at = (m.adding as TvModel.Adding.Waiting).at
        assertEquals(TvSender.Result.Sent, kotlinx.coroutines.runBlocking(kotlinx.coroutines.Dispatchers.IO) { TvSender.send(at, TvProfile("Paris", "tv", CONF)) })
        waitUntil(timeoutMillis = 5_000) { m.adding is TvModel.Adding.Got }; focus("tv-done")
        onNodeWithText("The TV stays connected to Tokyo until you change it.").assertExists(); assertEquals("Tokyo", m.chosen?.server)
        press(Key.DirectionRight); focus("tv-connect-now"); press(Key.DirectionCenter); waitForIdle(); assertEquals("Paris", m.chosen?.server); assertTrue(m.on)
    }

    private fun both(prefs: MemoryPrefs = MemoryPrefs(), secrets: MemorySecrets = MemorySecrets()) =
        TvModel(prefs, secrets, TvModelTest.BothTunnel(tunnel), scope, { InetAddress.getByName("127.0.0.1") })

    @Test fun connectWithIsThereOnlyWithTwoTypes() = runDesktopComposeUiTest(960, 540) {
        val m = both()
        m.keep(TvProfile("Tokyo", "tv", CONF)); setContent { Remote { TvApp(m) } }
        focus("tv-press"); onNodeWithTag("tv-type").assertDoesNotExist(); onNodeWithText("as tv", useUnmergedTree = true).assertExists()
        runOnIdle { m.keep(TvProfile("Tokyo", "tv", awgProfile())); m.useType(m.profiles[0], LinkType.AmneziaWG) }; waitForIdle()
        onNodeWithText("as tv, with AmneziaWG", useUnmergedTree = true).assertExists(); onNodeWithTag("tv-type").assertExists()
        keep("tv-types-home")
        // under the servers, over the switch
        press(Key.DirectionRight, Key.DirectionUp, Key.DirectionUp, Key.DirectionUp); focus("tv-server-Tokyo/tv")
        press(Key.DirectionDown); focus("tv-type"); press(Key.DirectionDown); focus("tv-start"); press(Key.DirectionUp); focus("tv-type")
        // the focus starts on the one in use
        press(Key.DirectionCenter); focus("tv-type-amneziawg"); keep("tv-types")
        press(Key.DirectionDown); focus("tv-type-cancel"); press(Key.DirectionCenter); focus("tv-press")
        assertEquals(LinkType.AmneziaWG, m.use(m.profiles[0]))
        press(Key.DirectionRight, Key.DirectionUp, Key.DirectionUp, Key.DirectionUp, Key.DirectionDown, Key.DirectionCenter); focus("tv-type-amneziawg")
        press(Key.DirectionUp); focus("tv-type-wireguard"); press(Key.DirectionCenter); focus("tv-press")
        assertEquals(LinkType.WireGuard, m.use(m.profiles[0])); onNodeWithText("as tv", useUnmergedTree = true).assertExists()
        press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { tunnel.up == CONF }
    }

    /** Sending one of another type doesn't switch the TV, so where the profile arrives it is said how to. */
    @Test fun anotherTypeThanTheOneInUseIsSaidWhenItArrives() = runDesktopComposeUiTest(960, 540) {
        val m = both()
        m.keep(TvProfile("Tokyo", "tv", CONF)); setContent { Remote { TvApp(m) } }
        val said = "It is still set to WireGuard. To use AmneziaWG, choose it under Connect with."
        fun send(conf: String) {
            runOnIdle { m.add() }; waitUntil(timeoutMillis = 5_000) { m.adding is TvModel.Adding.Waiting }
            val at = (m.adding as TvModel.Adding.Waiting).at
            assertEquals(TvSender.Result.Sent, runBlocking(Dispatchers.IO) { TvSender.send(at, TvProfile("Tokyo", "tv", conf), type = local.vpnsync.link.ProfileCheck.typeOf(conf)!!) })
            waitUntil(timeoutMillis = 5_000) { m.adding is TvModel.Adding.Got }; waitForIdle()
        }
        send(awgProfile()); onNodeWithText(said, substring = true).assertExists(); keep("tv-got-other-type")
        runOnIdle { m.stopAdding() }
        send(CONF); onNodeWithText("It is still set to", substring = true).assertDoesNotExist()
    }

    @Test fun oneThatIsOverSaysWhyAndHasDisconnect() = runDesktopComposeUiTest(960, 540) {
        m.keep(TvProfile("Tokyo", "tv", CONF)); setContent { Remote { TvApp(m) } }
        focus("tv-press"); press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { m.link == TvLink.Connected }
        // (the longest of what can be said)
        tunnel.over = LinkFailed(LinkFailed.Why.Profile, sentence = local.vpnsync.tr("What answered couldn't prove that it's your server, so VPN Sync didn't connect. If the server was set up anew, this device needs a new profile. A wrong date on this device can be the reason too."))
        waitUntil(timeoutMillis = 5_000) { m.link == TvLink.NoAnswer }; waitForIdle()
        onNodeWithTag("tv-state", useUnmergedTree = true).assertTextEquals("No Answer")
        onNodeWithTag("tv-sentence", useUnmergedTree = true).assertTextEquals(tunnel.over!!.sentence + " Until you disconnect, this TV has no internet.")
        onNodeWithTag("tv-press").assertIsDisplayed(); keep("tv-over")
        // (in the usual words where there are no others: another profile sent meanwhile whose server's name isn't found, say)
        tunnel.over = LinkFailed(LinkFailed.Why.NoName); waitUntil(timeoutMillis = 5_000) { m.detail == null }; waitForIdle()
        onNodeWithTag("tv-sentence", useUnmergedTree = true).assertTextEquals("The server's name wasn't found. Is the TV online? Until you disconnect, this TV has no internet.")
        press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { m.link == TvLink.Off && tunnel.up == null }
    }

    @Test fun aGoneTypeIsSaidAndLeadsToTheChoice() = runDesktopComposeUiTest(960, 540) {
        val prefs = MemoryPrefs(); val secrets = MemorySecrets()
        both(prefs, secrets).keep(TvProfile("Tokyo", "tv", CONF))
        prefs.setString("tv.types", """{"Tokyo/tv":{"use":"amneziawg","has":["wireguard"]}}""")
        val m = both(prefs, secrets)
        setContent { Remote { TvApp(m) } }
        focus("tv-press"); press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { m.note != null }
        onNodeWithTag("tv-sentence", useUnmergedTree = true).assertTextEquals("AmneziaWG isn't set up for tv on Tokyo any more. Choose another type to connect.")
        onNodeWithTag("tv-type").assertExists(); keep("tv-type-gone")
        press(Key.DirectionRight, Key.DirectionUp, Key.DirectionUp, Key.DirectionUp, Key.DirectionDown); focus("tv-type")
        press(Key.DirectionCenter); focus("tv-type-wireguard"); press(Key.DirectionCenter); focus("tv-press")
        onNodeWithTag("tv-type").assertDoesNotExist()
        press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { tunnel.up == CONF }
    }

    private fun ComposeUiTest.send(m: TvModel, p: TvProfile) {
        runOnIdle { m.add() }; waitUntil(timeoutMillis = 5_000) { m.adding is TvModel.Adding.Waiting }
        val at = (m.adding as TvModel.Adding.Waiting).at
        assertEquals(TvSender.Result.Sent, runBlocking(Dispatchers.IO) { TvSender.send(at, p, type = local.vpnsync.link.ProfileCheck.typeOf(p.conf)!!) })
        waitUntil(timeoutMillis = 5_000) { m.adding is TvModel.Adding.Got }; waitForIdle()
    }

    /** New keys drop the type the TV was using: the screen for the profile that brought them doesn't call the TV ready. */
    @Test fun aTypeThatWentWithTheProfileIsSaidWhereItArrives() = runDesktopComposeUiTest(960, 540) {
        val m = both()
        m.keep(TvProfile("Tokyo", "tv", CONF)); m.keep(TvProfile("Tokyo", "tv", awgProfile())); m.useType(m.profiles[0], LinkType.AmneziaWG)
        setContent { Remote { TvApp(m) } }
        focus("tv-press"); press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { m.link == TvLink.Connected }
        send(m, TvProfile("Tokyo", "tv", CONF.replace("PrivateKey = ${local.vpnsync.tv.KEY}", "PrivateKey = ${local.vpnsync.link.PRIVATE}")))
        waitUntil(timeoutMillis = 5_000) { m.link == TvLink.Off }; waitForIdle()
        onNodeWithText("This TV was set to AmneziaWG for Tokyo, which isn't there any more. The TV is not connected now. Choose a type under Connect with.").assertExists()
        onNodeWithText("Ready to connect", substring = true).assertDoesNotExist(); onNodeWithTag("tv-connect-now").assertDoesNotExist()
        keep("tv-got-type-gone")
        focus("tv-done"); press(Key.DirectionCenter); focus("tv-press"); onNodeWithTag("tv-type").assertExists()
    }

    @Test fun aChoiceThatCannotBeReadIsSaidWhereAProfileArrives() = runDesktopComposeUiTest(960, 540) {
        val prefs = MemoryPrefs(); val secrets = MemorySecrets()
        both(prefs, secrets).keep(TvProfile("Tokyo", "tv", CONF))
        prefs.setString("tv.types", "not json")
        val m = both(prefs, secrets)
        setContent { Remote { TvApp(m) } }
        focus("tv-press"); send(m, TvProfile("Tokyo", "tv", CONF))
        onNodeWithText("This version of VPN Sync can't read which type was chosen for Tokyo. The TV is not connected now. Choose a type under Connect with.").assertExists()
        onNodeWithTag("tv-connect-now").assertDoesNotExist(); focus("tv-done")
    }

    @Test fun anotherDeviceNameDoesNotTakeOverFromAChosenType() = runDesktopComposeUiTest(960, 540) {
        val m = both()
        m.keep(TvProfile("Tokyo", "tv", awgProfile()))
        setContent { Remote { TvApp(m) } }
        focus("tv-press"); send(m, TvProfile("Tokyo", "tv2", CONF))
        onNodeWithText("This TV is still set to connect as tv, with AmneziaWG. To use tv2, choose it under Connect through.").assertExists()
        onNodeWithText("Ready to connect", substring = true).assertDoesNotExist(); onNodeWithTag("tv-connect-now").assertDoesNotExist()
        keep("tv-got-held")
        focus("tv-done"); press(Key.DirectionCenter); focus("tv-press")
        assertEquals("tv", m.chosen?.device)
        press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { tunnel.up == awgProfile() }
    }

    @Test fun aNewVersionIsOneMoreRow() = runDesktopComposeUiTest(960, 540) {
        val dir = java.nio.file.Files.createTempDirectory("tvupdate").toFile()
        val way = local.vpnsync.store.FakeInstall("android-tv").apply { readyAnswer = "Allow VPN Sync to install apps, then press Update again." }
        val u = TvUpdate(MemoryPrefs(), way, dir, "1.20.0", scope).also { it.newest = "1.21.0" }
        m.keep(TvProfile("Tokyo", "tv", CONF)); setContent { Remote { TvApp(m, u) } }
        focus("tv-press"); press(Key.DirectionRight); repeat(4) { press(Key.DirectionDown) }; focus("tv-update"); onNodeWithText("VPN Sync 1.21.0 is out", useUnmergedTree = true).assertExists()
        press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { u.updating is local.vpnsync.store.Updating.Stopped }; focus("tv-update")
        onNodeWithText("Allow VPN Sync to install apps, then press Update again.", useUnmergedTree = true).assertExists()
        javax.imageio.ImageIO.write(onRoot().captureToImage().toAwtImage(), "png", java.io.File("build/snapshots/tv-update.png").apply { parentFile.mkdirs() })
        dir.deleteRecursively()
    }

    @Test fun anotherAppsVpnIsSaidBeforeACodeIsShown() = runDesktopComposeUiTest(960, 540) {
        other = true; setContent { Remote { TvApp(m) } }
        focus("tv-add"); press(Key.DirectionCenter); focus("tv-again"); onNodeWithText("Another VPN app is on").assertExists()
        press(Key.DirectionCenter); focus("tv-again"); assertEquals(TvModel.Adding.OtherVpn, m.adding)
        other = false; press(Key.DirectionCenter); focus("tv-cancel"); assertTrue(m.adding is TvModel.Adding.Waiting)
    }

    @Test fun everyButtonIsReachedWithArrows() = runDesktopComposeUiTest(960, 540) {
        for (s in listOf("Tokyo", "Paris", "Osaka", "Berlin", "Oslo", "Lima", "Rome")) m.keep(TvProfile(s, "tv", CONF))
        m.choose(m.profiles[0])
        setContent { Remote { TvApp(m) } }
        focus("tv-press")
        val seen = mutableSetOf<String>()
        val all = m.profiles.flatMap { listOf("tv-server-${it.id}", "tv-remove-${it.id}") } + listOf("tv-press", "tv-start", "tv-add")
        fun look() = all.firstOrNull { runCatching { onNodeWithTag(it).assertIsFocused() }.isSuccess }?.also { seen += it }
        look(); press(Key.DirectionRight); look()
        repeat(9) { press(Key.DirectionUp); look() }
        repeat(9) { press(Key.DirectionDown); look() }
        // (Left only from a Remove: from a row it leads to the large button)
        repeat(9) { press(Key.DirectionUp); look(); press(Key.DirectionRight); if (look()?.startsWith("tv-remove") == true) { press(Key.DirectionLeft); assertTrue(look()!!.startsWith("tv-server")) } }
        assertEquals(all.toSet(), seen)
    }

    @Test fun removingAsksAndCancelIsFirst() = runDesktopComposeUiTest(960, 540) {
        m.keep(TvProfile("Tokyo", "tv", CONF)); setContent { Remote { TvApp(m) } }
        focus("tv-press"); press(Key.DirectionRight, Key.DirectionUp, Key.DirectionUp); focus("tv-server-Tokyo/tv"); press(Key.DirectionRight); focus("tv-remove-Tokyo/tv")
        press(Key.DirectionCenter); focus("tv-remove-no"); press(Key.DirectionCenter); assertEquals(1, m.profiles.size)
        focus("tv-press"); press(Key.DirectionRight, Key.DirectionUp, Key.DirectionUp, Key.DirectionRight, Key.DirectionCenter); focus("tv-remove-no")
        press(Key.DirectionRight); focus("tv-remove-yes"); press(Key.DirectionCenter); assertTrue(m.profiles.isEmpty()); focus("tv-add")
    }

    /** Six types are a longer list than the screen: it scrolls with the focus, and Cancel stays. */
    @Test fun everyTypeIsReachedAndSeenWithTheArrows() = runDesktopComposeUiTest(960, 540) {
        val m = TvModel(MemoryPrefs(), MemorySecrets(), TvModelTest.AllTunnel(tunnel), scope, { InetAddress.getByName("127.0.0.1") })
        for (text in listOf(CONF, awgProfile(), realityLink(), hysteriaLink(), shadowsocksLink(), ovpnProfile())) m.keep(TvProfile("Tokyo", "tv", text))
        setContent { Remote { TvApp(m) } }
        focus("tv-press"); onNodeWithText("as tv", useUnmergedTree = true).assertExists()
        press(Key.DirectionRight, Key.DirectionUp, Key.DirectionUp, Key.DirectionUp, Key.DirectionDown); focus("tv-type")
        press(Key.DirectionCenter); focus("tv-type-wireguard")
        // the whole of what has the focus is on the screen: not cut off at the list's edge, nor squeezed to fit (none is
        // lower than the first, whose line about it is the shortest; in a wider font, as on Linux, a longer one takes two)
        var tall = 0
        fun whole(tag: String) {
            focus(tag)
            if (tall == 0) tall = onNodeWithTag(tag).fetchSemanticsNode().size.height
            waitUntil("all of $tag is on the screen", timeoutMillis = 5_000) { onNodeWithTag(tag).fetchSemanticsNode().let { it.size.height >= tall && it.boundsInRoot.height >= it.size.height - 0.5f } }
            onNodeWithTag("tv-type-cancel").assertIsDisplayed()
        }
        val ids = listOf("wireguard", "amneziawg", "reality", "hysteria2", "shadowsocks", "openvpn")
        whole("tv-type-wireguard")
        for (id in ids.drop(1)) { press(Key.DirectionDown); whole("tv-type-$id") }
        keep("tv-types-all")
        press(Key.DirectionDown); focus("tv-type-cancel"); press(Key.DirectionUp); whole("tv-type-openvpn")
        press(Key.DirectionCenter); focus("tv-press")
        assertEquals(LinkType.OpenVPN, m.use(m.profiles[0])); onNodeWithText("as tv, with OpenVPN", useUnmergedTree = true).assertExists()
        keep("tv-types-all-home")
        // opened again the focus is on the one in use, at the list's end, and the way up is all there
        press(Key.DirectionRight, Key.DirectionUp, Key.DirectionUp, Key.DirectionUp, Key.DirectionDown, Key.DirectionCenter); whole("tv-type-openvpn")
        for (id in ids.dropLast(1).reversed()) { press(Key.DirectionUp); whole("tv-type-$id") }
        press(Key.DirectionCenter); focus("tv-press")
        assertEquals(LinkType.WireGuard, m.use(m.profiles[0]))
    }

    /** What OpenVPN's library says after it was put up has words of its own; the usual ones are for the rest. */
    @Test fun whyItEndedIsSaid() = runDesktopComposeUiTest(960, 540) {
        var ended: LinkFailed? = null
        val engine = object : LinkEngine by TvModelTest.AllTunnel(tunnel) {
            override suspend fun stats(): LinkStats? { ended?.let { ended = null; throw it }; return tunnel.stats() }
        }
        val m = TvModel(MemoryPrefs(), MemorySecrets(), engine, scope, { InetAddress.getByName("127.0.0.1") })
        m.keep(TvProfile("Tokyo", "tv", ovpnProfile()))
        setContent { Remote { TvApp(m) } }
        for ((failed, said) in listOf(
            LinkFailed(LinkFailed.Why.Profile, sentence = "The server doesn't accept it.") to "The server doesn't accept it.",
            LinkFailed(LinkFailed.Why.Profile) to "This profile can't be read any more. Send it to the TV again.",
            LinkFailed(LinkFailed.Why.Other) to "The connection couldn't be started. Try again.",
        )) {
            runOnIdle { m.connect() }
            waitUntil(timeoutMillis = 10_000) { m.link == TvLink.Connected }
            ended = failed
            waitUntil(timeoutMillis = 10_000) { m.link == TvLink.Off }
            waitForIdle(); onNodeWithText(said).assertExists(); onNodeWithText("Not connected").assertExists()
        }
    }
}
