package local.vpnsync.ui.tv

import kotlinx.coroutines.launch
import kotlinx.coroutines.CompletableDeferred
import local.vpnsync.tv.TvWork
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
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runDesktopComposeUiTest
import java.io.File
import java.net.InetAddress
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets
import local.vpnsync.store.Store
import local.vpnsync.tv.CONF
import local.vpnsync.tv.TvModel
import local.vpnsync.tv.TvModelTest
import local.vpnsync.tv.TvPin
import local.vpnsync.tv.TvProfile
import local.vpnsync.tv.TvServers

/** The servers on the TV with nothing but a remote, on the made-up servers. */
@OptIn(ExperimentalTestApi::class)
class TvServerPagesTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    private val scope = CoroutineScope(Job() + Dispatchers.Main)
    private val store = Store(demo = true, platform = MemoryPlatform())
    private val pin = TvPin(MemorySecrets())
    private val m = TvModel(MemoryPrefs(), MemorySecrets(), TvModelTest.FakeTunnel(System::currentTimeMillis), scope, { InetAddress.getByName("127.0.0.1") })
    private val s = TvServers(store, pin, { null })
    @AfterTest fun reset() { store.end(); scope.cancel(); Strings.language = Strings.Language.System }

    @Composable private fun Remote(content: @Composable () -> Unit) {
        val focus = LocalFocusManager.current
        val ways = mapOf(Key.DirectionUp to FocusDirection.Up, Key.DirectionDown to FocusDirection.Down, Key.DirectionLeft to FocusDirection.Left, Key.DirectionRight to FocusDirection.Right)
        Box(Modifier.onKeyEvent { e -> ways[e.key]?.let { if (e.type == KeyEventType.KeyDown) focus.moveFocus(it); true } ?: false }) { content() }
    }
    private fun ComposeUiTest.press(vararg k: Any) { for (x in k.map { it as Key }) { onRoot().performKeyInput { pressKey(x) }; waitForIdle() } }
    private fun ComposeUiTest.focused(tag: String) = runCatching { onNodeWithTag(tag).assertIsFocused() }.isSuccess
    private fun ComposeUiTest.focus(tag: String) = waitUntil("$tag has the focus", timeoutMillis = 5_000) { focused(tag) }
    private fun ComposeUiTest.picture(name: String) = javax.imageio.ImageIO.write(onRoot().captureToImage().toAwtImage(), "png", File("build/snapshots/$name.png").apply { parentFile.mkdirs() })
    private fun ComposeUiTest.type(d: String) { for (c in d) press(KEYS[c - '0']) }
    private val KEYS = listOf(Key.Zero, Key.One, Key.Two, Key.Three, Key.Four, Key.Five, Key.Six, Key.Seven, Key.Eight, Key.Nine)

    @Test fun lookingAndAChange() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        m.keep(TvProfile("Tokyo", "tv", CONF)); pin.set("042042")
        setContent { Remote { TvApp(m, null, s) } }
        focus("tv-press"); press(Key.DirectionRight); repeat(4) { press(Key.DirectionDown) }; focus("tv-manage"); picture("tv-home-manage")
        press(Key.DirectionCenter); focus("tv-one-Tokyo")
        waitUntil(timeoutMillis = 5_000) { store.live["Tokyo"]!!.health != null }; waitForIdle(); picture("tv-servers")
        press(Key.DirectionCenter); focus("tv-vpn-openvpn"); waitUntil(timeoutMillis = 5_000) { s.extras("Tokyo").upkeep != null }; waitForIdle(); picture("tv-server")
        press(Key.DirectionDown, Key.DirectionCenter); focus("tv-key-5"); onNodeWithText("Restart WireGuard on Tokyo?").assertExists()
        type("99"); picture("tv-pin"); type("9999")
        waitUntil(timeoutMillis = 5_000) { runCatching { onNodeWithTag("tv-pin-note").assertTextEquals("That isn't the PIN.") }.isSuccess }
        // with the digits on the screen: 0 4 2 0
        focus("tv-key-5"); press(Key.DirectionDown, Key.DirectionDown); focus("tv-key-0"); press(Key.DirectionCenter)
        press(Key.DirectionUp, Key.DirectionUp, Key.DirectionLeft); focus("tv-key-4"); press(Key.DirectionCenter)
        press(Key.DirectionUp, Key.DirectionRight); focus("tv-key-2"); press(Key.DirectionCenter)
        press(Key.DirectionDown, Key.DirectionDown, Key.DirectionDown); focus("tv-key-0"); press(Key.DirectionCenter); picture("tv-pin-four"); type("42")
        // back where it was asked, and it says what was done
        focus("tv-vpn-wireguard"); waitUntil(timeoutMillis = 5_000) { store.toast != null }; assertEquals("WireGuard: restarted.", store.toast); picture("tv-done")
    }

    /** While updates are installed: every part, on a page that can be left, and what came of it stays until it was read. */
    @Test fun howFarTheUpdatesAre() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        for (zh in listOf(false, true)) {
            if (zh) Strings.language = Strings.Language.Chinese else { pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }; focus("tv-add") }
            val n = if (zh) "tv-zh-work" else "tv-work"
            val w = TvWork("Tokyo", listOf("Server tools", "Security updates", "Xray (Reality)", "sing-box (Hysteria2)").map { local.vpnsync.tr(it) }) { 84_000 }
            val gates = List(4) { CompletableDeferred<String>() }
            runOnIdle { s.works["Tokyo"] = w; s.enter(); s.open(TvServers.Page.One("Tokyo")); s.open(TvServers.Page.Work("Tokyo")) }
            scope.launch { gates.forEachIndexed { i, g -> w.step(i) { t -> if (i == 0) t.now = { "Installing helper packages (expect, qrencode, python3, vnstat)" }; g.await() } }; w.ended = true }
            focus("tv-work-close"); picture("$n-1"); gates[0].complete("The server tools on Tokyo are now 1.22.0."); waitUntil(timeoutMillis = 5_000) { w.at == 2 }; waitForIdle(); picture("$n-2")
            press(Key.DirectionCenter); focus(if (zh) "tv-updates" else "tv-vpn-openvpn"); picture("$n-row"); onNodeWithTag("tv-updates").assertExists()
            while (!focused("tv-updates")) press(Key.DirectionDown); press(Key.DirectionCenter); focus("tv-work-close")
            gates[1].complete("3 security updates installed. The server needs a restart to finish."); gates[2].complete("Xray (Reality) is now 26.11.9.")
            if (zh) gates[3].complete("sing-box (Hysteria2) is now 1.14.7.") else gates[3].completeExceptionally(local.vpnsync.model.StoreError.Failed("sing-box wasn't updated"))
            waitUntil(timeoutMillis = 5_000) { w.ended }; waitForIdle(); focus("tv-work-close"); picture("$n-end"); assertEquals(zh, w.allDone)
            press(Key.DirectionCenter); focus("tv-updates"); assertEquals(null, s.works["Tokyo"])
        }
    }

    /** Android gives the focus to what is drawn first, which is the button below the list: the list opens on its first server all the same. */
    @Test fun theListOpensOnAServer() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        pin.set("042042")
        setContent { Remote { TvApp(m, null, s) }; val p = s.page; androidx.compose.runtime.SideEffect { if (p == TvServers.Page.All) s.focus.putIfAbsent(p, "tv-forget") } }
        focus("tv-add"); runOnIdle { s.enter() }; focus("tv-one-Tokyo")
        // and Back leads to the one that was opened
        press(Key.DirectionDown); focus("tv-one-Frankfurt"); press(Key.DirectionCenter); focus("tv-vpn-openvpn"); runOnIdle { s.back() }; focus("tv-one-Frankfurt")
        press(Key.DirectionDown, Key.DirectionDown); focus("tv-forget")
    }

    /** The same screens in Chinese, to be looked at: longer or shorter words, and nothing left in English. */
    @Test fun inChinese() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        Strings.language = Strings.Language.Chinese; for (n in listOf("Tokyo", "Frankfurt", "Oregon")) m.keep(TvProfile(n, "tv", CONF)); m.choose(m.profiles[0]); m.connectAtStart(true); pin.set("042042")
        setContent { Remote { TvApp(m, null, s) } }; focus("tv-press"); picture("tv-zh-home"); press(Key.DirectionRight); repeat(8) { press(Key.DirectionDown) }; focus("tv-manage"); press(Key.DirectionCenter); focus("tv-one-Tokyo"); press(Key.DirectionCenter)
        focus("tv-vpn-openvpn"); waitUntil(timeoutMillis = 5_000) { store.live["Tokyo"]!!.let { it.health != null && it.usage != null } }; waitForIdle(); picture("tv-zh-server")
        press(Key.DirectionRight, Key.DirectionCenter); focus("tv-pause"); picture("tv-zh-device"); press(Key.DirectionCenter); focus("tv-key-5"); type("04"); picture("tv-zh-pin")
    }

    @Test fun devicesAndBack() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }
        focus("tv-add"); press(Key.DirectionDown); focus("tv-manage"); press(Key.DirectionCenter); focus("tv-one-Tokyo"); press(Key.DirectionCenter); focus("tv-vpn-openvpn")
        waitUntil(timeoutMillis = 5_000) { store.live["Tokyo"]!!.let { it.usage != null && it.devices.isNotEmpty() } }; waitForIdle()
        press(Key.DirectionRight); val names = store.live["Tokyo"]!!.allDevices.map { it.name }
        repeat(names.size) { press(Key.DirectionDown) }; focus("tv-device-${names.last()}"); press(Key.DirectionCenter); focus("tv-pause"); picture("tv-device")
        assertEquals(TvServers.Page.Device("Tokyo", names.last()), s.page)
        runOnIdle { s.back() }; focus("tv-device-${names.last()}")
        runOnIdle { s.back() }; focus("tv-one-Tokyo"); runOnIdle { s.back() }; assertNull(s.page); focus("tv-add")
    }

    @Test fun everythingOnAServersPageIsReached() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        setContent { Remote { TvApp(m, null, s) } }; runOnIdle { s.open(TvServers.Page.One("Tokyo")) }
        val live = store.live["Tokyo"]!!
        waitUntil(timeoutMillis = 5_000) { live.usage != null && live.devices.isNotEmpty() && s.extras("Tokyo").upkeep != null }; focus("tv-vpn-openvpn"); waitForIdle()
        val want = live.vpns.map { "tv-vpn-${it.first}" } + (if (s.canUpdate(s.extras("Tokyo").upkeep)) listOf("tv-updates") else emptyList()) + "tv-reboot" + live.allDevices.map { "tv-device-${it.name}" }
        val seen = mutableSetOf<String>(); fun look() { want.firstOrNull { focused(it) }?.let { seen += it } }
        look(); repeat(12) { press(Key.DirectionDown); look() }; picture("tv-server-end"); repeat(12) { press(Key.DirectionUp); look() }
        press(Key.DirectionRight); look(); repeat(20) { press(Key.DirectionUp); look() }; repeat(20) { press(Key.DirectionDown); look() }
        assertEquals(want.toSet(), seen)
    }

    @Test fun withoutAPinNothingIsChanged() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        setContent { Remote { TvApp(m, null, s) } }; runOnIdle { s.open(TvServers.Page.One("Tokyo")) }
        focus("tv-vpn-openvpn"); press(Key.DirectionCenter); focus("tv-no-pin"); picture("tv-no-pin"); press(Key.DirectionCenter); focus("tv-vpn-openvpn"); assertNull(store.toast)
    }

    @Test fun tooManyWrongTries() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }; runOnIdle { s.open(TvServers.Page.One("Tokyo")) }
        focus("tv-vpn-openvpn"); press(Key.DirectionCenter); focus("tv-key-5")
        repeat(5) { n -> type("999999"); waitUntil(timeoutMillis = 5_000) { !s.checking && store.toast == null }; waitForIdle() }
        assertTrue(pin.wait in 50..60); picture("tv-pin-wait"); type("042042"); assertIs<TvServers.Page.Ask>(s.page); assertNull(store.toast)
        // (looked at again from the page: the wait is still there)
        runOnIdle { s.back() }; focus("tv-vpn-openvpn"); press(Key.DirectionCenter); focus("tv-key-5"); type("042042"); assertIs<TvServers.Page.Ask>(s.page)
    }

    @Test fun backIsWhereItWasAsked() = runDesktopComposeUiTest(960, 330, testTimeout = LONG) {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }; runOnIdle { s.open(TvServers.Page.One("Tokyo")) }; focus("tv-vpn-openvpn")
        waitUntil(timeoutMillis = 5_000) { s.extras("Tokyo").upkeep != null }; waitForIdle()
        // below the edge
        repeat(12) { if (!focused("tv-reboot")) press(Key.DirectionDown) }; focus("tv-reboot"); press(Key.DirectionCenter); focus("tv-key-5"); runOnIdle { s.back() }; focus("tv-reboot")
        // something that's no longer there: the first one
        runOnIdle { s.open(null) }; waitForIdle(); runOnIdle { s.focus[TvServers.Page.One("Tokyo")] = "tv-gone"; s.open(TvServers.Page.One("Tokyo")) }; focus("tv-vpn-openvpn")
    }

    @Test fun keysHeldAndQuick() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }; runOnIdle { s.open(TvServers.Page.One("Tokyo")) }; focus("tv-vpn-openvpn"); press(Key.DirectionCenter); focus("tv-key-5")
        onRoot().performKeyInput { keyDown(Key.Zero); advanceEventTime(3_000); keyUp(Key.Zero) }; waitForIdle()
        onNodeWithContentDescription("1 of 6 digits").assertExists()
        onRoot().performKeyInput { for (k in listOf(Key.Four, Key.Two, Key.Zero, Key.Four, Key.Two)) { keyDown(k); keyUp(k) } }
        focus("tv-vpn-openvpn"); waitUntil(timeoutMillis = 5_000) { store.toast != null }
    }

    @Test fun choosingAPin() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        setContent { Remote { TvApp(m, null, s) } }; runOnIdle { s.open(TvServers.Page.NewPin) }
        focus("tv-key-5"); picture("tv-new-pin"); type("042042"); onNodeWithText("Type the same PIN again").assertExists(); type("042043"); onNodeWithText("Choose a PIN of 6 digits").assertExists()
        assertTrue(!pin.exists); type("042042"); type("042042"); focus("tv-one-Tokyo"); assertTrue(pin.check("042042"))
    }

    @Test fun forgettingAsks() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        setContent { Remote { TvApp(m, null, s) } }; runOnIdle { s.enter() }
        focus("tv-one-Tokyo"); repeat(5) { press(Key.DirectionDown) }; focus("tv-forget"); press(Key.DirectionCenter); focus("tv-forget-no"); picture("tv-forget"); press(Key.DirectionCenter); focus("tv-forget")
        press(Key.DirectionCenter); focus("tv-forget-no"); press(Key.DirectionRight); focus("tv-forget-yes"); press(Key.DirectionCenter); focus("tv-add"); assertTrue(!s.any)
        assertTrue(runCatching { onNodeWithTag("tv-manage").assertExists() }.isFailure)
    }
}
