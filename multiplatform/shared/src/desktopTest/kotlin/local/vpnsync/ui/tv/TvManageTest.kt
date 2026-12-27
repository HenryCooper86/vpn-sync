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
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runDesktopComposeUiTest
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import java.io.File
import java.net.InetAddress
import kotlin.test.AfterTest
import kotlin.test.Test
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
import local.vpnsync.tv.TvModel
import local.vpnsync.tv.TvModelTest
import local.vpnsync.tv.TvPart
import local.vpnsync.tv.TvPin
import local.vpnsync.tv.TvServers

/** Everything the other apps do, on the TV, with nothing but a remote: on the made-up servers. */
@OptIn(ExperimentalTestApi::class)
class TvManageTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    private val scope = CoroutineScope(Job() + Dispatchers.Main)
    private val store = Store(demo = true, platform = MemoryPlatform(os = "android").apply { tv = true })
    private val pin = TvPin(MemorySecrets())
    private val m = TvModel(MemoryPrefs(), MemorySecrets(), TvModelTest.FakeTunnel(System::currentTimeMillis), scope, { InetAddress.getByName("127.0.0.1") })
    private var now = 0L
    private val s = TvServers(store, pin, { null }, clock = { now })
    @AfterTest fun reset() { store.end(); scope.cancel(); Strings.language = Strings.Language.System }

    @Composable private fun Remote(content: @Composable () -> Unit) {
        val focus = LocalFocusManager.current
        val ways = mapOf(Key.DirectionUp to FocusDirection.Up, Key.DirectionDown to FocusDirection.Down, Key.DirectionLeft to FocusDirection.Left, Key.DirectionRight to FocusDirection.Right)
        Box(Modifier.onKeyEvent { e -> ways[e.key]?.let { if (e.type == KeyEventType.KeyDown) focus.moveFocus(it); true } ?: false }) { content() }
    }
    private fun ComposeUiTest.press(vararg k: Any) { for (x in k.map { it as Key }) { onRoot().performKeyInput { pressKey(x) }; waitForIdle() } }
    private fun ComposeUiTest.focus(tag: String) = waitUntil("$tag has the focus, not ${now()}", timeoutMillis = 5_000) { runCatching { onNodeWithTag(tag).assertIsFocused() }.isSuccess }
    private fun ComposeUiTest.picture(name: String) = javax.imageio.ImageIO.write(onRoot().captureToImage().toAwtImage(), "png", File("build/snapshots/$name.png").apply { parentFile.mkdirs() })
    private fun ComposeUiTest.type(d: String) { for (c in d) press(KEYS[c - '0']) }
    private val KEYS = listOf(Key.Zero, Key.One, Key.Two, Key.Three, Key.Four, Key.Five, Key.Six, Key.Seven, Key.Eight, Key.Nine)
    /** What has the focus, in words. */
    private fun ComposeUiTest.now(): String = onAllNodes(isFocused()).fetchSemanticsNodes().joinToString { n ->
        val c = n.config
        listOfNotNull(c.getOrNull(SemanticsProperties.TestTag), c.getOrNull(SemanticsProperties.Text)?.joinToString("/") { it.text }, c.getOrNull(SemanticsProperties.ContentDescription)?.joinToString()).joinToString("|").ifEmpty { "?" } + "@${n.boundsInRoot.top.toInt()}"
    }

    private fun ComposeUiTest.enter() {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }
        focus("tv-add"); runOnIdle { s.enter(); s.open(TvServers.Page.One("Tokyo")) }; focus("tv-vpn-openvpn")
        waitUntil(timeoutMillis = 5_000) { store.live["Tokyo"]!!.let { it.usage != null && it.devices.isNotEmpty() && it.health != null } }; waitForIdle()
        while (now().startsWith("tv-vpn")) press(Key.DirectionDown)
        focus("tv-more"); press(Key.DirectionCenter); focus("tv-key-5"); type("042042"); focus("tv-part-Devices")
    }

    @Test fun everyPart() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        enter()
        for (p in TvPart.entries) {
            focus("tv-part-${p.name}"); mainClock.advanceTimeBy(300); waitForIdle(); Thread.sleep(200); waitForIdle(); picture("tvm-${p.name}-0")
            press(Key.DirectionRight); val seen = mutableListOf(now()); var n = 0
            var same = 0
            while (same < 4 && n < 60) { press(Key.DirectionDown); n++; val t = now(); if (t == seen.last()) same++ else { same = 0; seen += t }; if (n == 5 || n == 12) picture("tvm-${p.name}-$n") }
            println("== $p ($n)\n   " + seen.joinToString("\n   "))
            var k = 0; while (!now().startsWith("tv-part-") && k++ < 6) press(Key.DirectionLeft)
            focus("tv-part-${p.name}"); press(Key.DirectionDown)
        }
    }

    /** A device's page from the TV's own page of it, a menu, a question, and back the same way. */
    @Test fun aDevicesPageAndBack() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }
        focus("tv-add"); runOnIdle { s.enter(); s.open(TvServers.Page.Device("Tokyo", "alex-iphone")) }; focus("tv-pause")
        press(Key.DirectionRight); focus("tv-device-more"); picture("tvm-device-tv"); press(Key.DirectionCenter); focus("tv-key-5"); type("042042")
        waitUntil(timeoutMillis = 5_000) { "Trends" in now() }; picture("tvm-device-sheet")
        // Pause Internet, two down: done, and said
        press(Key.DirectionDown); assertTrue("Pause Internet" in now(), now()); press(Key.DirectionCenter); waitUntil(timeoutMillis = 5_000) { "is paused" in (store.toast ?: "") }   // (the made-up server says so, and keeps nothing)
        assertTrue("Pause Internet" in now(), now())
        // a menu has the focus to itself, and gives it back
        var n = 0; while ("Can be opened for" !in now() && n++ < 40) press(Key.DirectionDown)
        press(Key.DirectionCenter); waitUntil("the menu, on its first line: ${now()}", timeoutMillis = 5_000) { "1 hour" in now() }; picture("tvm-menu")
        repeat(8) { press(Key.DirectionDown) }; assertTrue("7 days" in now(), now()); press(Key.DirectionUp); press(Key.DirectionCenter)
        waitUntil("back on the row, not ${now()}", timeoutMillis = 5_000) { "Can be opened for" in now() }; assertTrue("3 days" in now(), now())
        // a question: Cancel first, and it leads back to where it was asked
        n = 0; while ("Remove Device" !in now() && n++ < 20) press(Key.DirectionDown)
        press(Key.DirectionCenter); focus("remote-no"); picture("tvm-question"); press(Key.DirectionDown); focus("remote-no"); press(Key.DirectionRight); focus("remote-yes"); press(Key.DirectionLeft); press(Key.DirectionCenter)
        waitUntil("back on Remove Device, not ${now()}", timeoutMillis = 5_000) { "Remove Device" in now() }; assertTrue("alex-iphone" in store.live["Tokyo"]!!.allDevices.map { it.name })
        // Yes is one step to the right: the page closes with its device, back to the TV's own page of it
        press(Key.DirectionCenter); focus("remote-no"); press(Key.DirectionRight); focus("remote-yes"); press(Key.DirectionCenter)
        waitUntil("Removed is said: ${store.toast}", timeoutMillis = 8_000) { "Removed alex-iphone" in (store.toast ?: "") && s.page !is TvServers.Page.Manage }
        waitUntil("something has the focus on ${s.page}", timeoutMillis = 5_000) { now().startsWith("tv-") }; picture("tvm-removed"); println("AFTER ${s.page} ${now()}")
    }

    /** Typed once: the next change has only a button, and left alone everything closes. */
    @Test fun theNextQuestionHasAButton() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        enter(); runOnIdle { s.back() }; focus("tv-more"); press(Key.DirectionDown)
        while ("tv-reboot" !in now()) press(Key.DirectionDown)
        press(Key.DirectionCenter); focus("tv-sure-no"); picture("tvm-sure"); press(Key.DirectionCenter); focus("tv-reboot")
        now = 300_000; press(Key.DirectionCenter); focus("tv-key-5")
    }

    /** Nobody pressed anything for five minutes with a code on the screen: it goes, with all that was open. A press just before keeps it. */
    @Test fun aCodeLeftOpenGoes() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }
        focus("tv-add"); runOnIdle { s.enter(); s.open(TvServers.Page.Device("Tokyo", "alex-iphone")) }; focus("tv-pause"); press(Key.DirectionRight, Key.DirectionCenter); focus("tv-key-5"); type("042042")
        waitUntil(timeoutMillis = 5_000) { "Trends" in now() }
        var n = 0; while ("Show WireGuard QR" !in now() && n++ < 40) press(Key.DirectionDown)
        press(Key.DirectionCenter); val code = SemanticsMatcher("a code") { c -> c.config.getOrNull(SemanticsProperties.ContentDescription)?.any { "QR code" in it } == true && c.boundsInRoot.height > 200 }
        waitUntil("the code is there", timeoutMillis = 8_000) { onAllNodes(code).fetchSemanticsNodes().isNotEmpty() }
        now = 299_000; press(Key.DirectionDown); now = 598_000; mainClock.advanceTimeBy(11_000); waitForIdle(); assertTrue(onAllNodes(code).fetchSemanticsNodes().isNotEmpty(), "still in use")
        now = 599_000; mainClock.advanceTimeBy(11_000); waitForIdle()
        assertTrue(onAllNodes(code).fetchSemanticsNodes().isEmpty(), "gone"); assertTrue(!s.unlocked); focus("tv-device-more")
        val kept = store.profilesDir.walkTopDown().filter { it.isFile }.toList(); assertTrue(kept.isEmpty(), "left on disk: $kept")
    }

    /** The key that comes when the time is over does nothing on the page that is still drawn, however quick. */
    @Test fun aKeyThatComesTooLate() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }
        focus("tv-add"); runOnIdle { s.enter(); s.open(TvServers.Page.Device("Tokyo", "alex-iphone")) }; focus("tv-pause"); press(Key.DirectionRight, Key.DirectionCenter); focus("tv-key-5"); type("042042")
        waitUntil(timeoutMillis = 5_000) { "Trends" in now() }; press(Key.DirectionDown); assertTrue("Pause Internet" in now(), now())
        now = 300_000; onRoot().performKeyInput { keyDown(Key.DirectionCenter); keyUp(Key.DirectionCenter) }; waitForIdle()
        Thread.sleep(300); waitForIdle(); assertTrue("paused" !in (store.toast ?: ""), "${store.toast}"); assertTrue(!s.unlocked); focus("tv-device-more")
    }

    /** Closed while its files are still coming: none is left on the disk. */
    @Test fun filesThatComeTooLate() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        pin.set("042042"); setContent { Remote { TvApp(m, null, s) } }
        focus("tv-add"); runOnIdle { s.enter(); s.open(TvServers.Page.Device("Tokyo", "alex-iphone")) }; focus("tv-pause")
        val sheets = local.vpnsync.ui.Sheets(); val live = store.live["Tokyo"]!!
        fun files() = store.profilesDir.walkTopDown().filter { it.isFile }.toList()
        repeat(12) { i ->
            val d = local.vpnsync.ui.devices.openDevice(sheets, store, "Tokyo", "alex-iphone", live)
            runOnIdle { d.start() }; Thread.sleep(i * 3L); runOnIdle { d.closed(); if (i % 2 == 0) d.load() }; Thread.sleep(80); waitForIdle(); Thread.sleep(40); waitForIdle()
            assertTrue(files().isEmpty(), "after ${i * 3} ms: ${files()}")
        }
        // open it has them
        val d = local.vpnsync.ui.devices.openDevice(sheets, store, "Tokyo", "alex-iphone", live); runOnIdle { d.start() }; waitUntil(timeoutMillis = 5_000) { d.files.isNotEmpty() }; assertTrue(files().isNotEmpty()); runOnIdle { d.closed() }; assertTrue(files().isEmpty())
    }

    /** What is being done is said above the part one is in, for as long as it takes. */
    @Test fun whatIsBeingDone() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        enter(); while (!now().startsWith("tv-part-Health")) press(Key.DirectionDown); Thread.sleep(300); mainClock.advanceTimeBy(300); waitForIdle()
        onNodeWithTag("tv-doing").assertDoesNotExist(); runOnIdle { s.busy("Tokyo").value = "Installing security updates…" }; waitForIdle(); onNodeWithTag("tv-doing").assertExists(); picture("tvm-doing")
        runOnIdle { s.busy("Tokyo").value = null }; waitForIdle(); onNodeWithTag("tv-doing").assertDoesNotExist()
    }

    /** In Chinese, to be looked at. */
    @Test fun inChinese() = runDesktopComposeUiTest(960, 540, testTimeout = LONG) {
        Strings.language = Strings.Language.Chinese; enter()
        for (p in listOf(TvPart.Devices, TvPart.Traffic, TvPart.Activity, TvPart.Health, TvPart.Ports, TvPart.Care, TvPart.Server, TvPart.All)) {
            focus("tv-part-${p.name}"); mainClock.advanceTimeBy(300); waitForIdle(); Thread.sleep(150); waitForIdle(); picture("tvm-zh-${p.name}"); press(Key.DirectionDown)
        }
    }
}
