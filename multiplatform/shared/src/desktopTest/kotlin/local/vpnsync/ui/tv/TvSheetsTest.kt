package local.vpnsync.ui.tv

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toAwtImage
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runDesktopComposeUiTest
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.store.ServerCare
import local.vpnsync.store.ServerExtras
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.ui.ForRemote
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.backdrop
import local.vpnsync.ui.devices.*
import local.vpnsync.ui.server.*
import local.vpnsync.ui.servers.openProtection
import local.vpnsync.ui.traffic.openServerReport

/** Every page that opens from the TV's manage pages: all that can be pressed on it is reached with the arrows. */
@OptIn(ExperimentalTestApi::class)
class TvSheetsTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    private val store = Store(demo = true, platform = MemoryPlatform(os = "android").apply { tv = true })
    private val live: ServerLive get() = store.live["Tokyo"]!!
    @AfterTest fun reset() { store.end(); Strings.language = Strings.Language.System }

    private fun ComposeUiTest.press(k: Key) { onAllNodes(androidx.compose.ui.test.isRoot())[0].performKeyInput { pressKey(k) }; waitForIdle() }
    private fun ComposeUiTest.picture(name: String) = javax.imageio.ImageIO.write(onAllNodes(androidx.compose.ui.test.isRoot())[0].captureToImage().toAwtImage(), "png", File("build/snapshots/$name.png").apply { parentFile.mkdirs() })
    private fun words(n: androidx.compose.ui.semantics.SemanticsNode): String { val c = n.config
        return listOfNotNull(c.getOrNull(SemanticsProperties.TestTag), c.getOrNull(SemanticsProperties.Text)?.joinToString("/") { it.text }, c.getOrNull(SemanticsProperties.ContentDescription)?.joinToString()).joinToString("|").ifEmpty { "#${n.id}" }.take(60) }

    private fun walk(name: String, chinese: Boolean = false, all: Boolean = true, open: (Sheets) -> Unit) = runDesktopComposeUiTest(960, 540) {
        if (chinese) Strings.language = Strings.Language.Chinese
        val sheets = Sheets()
        setContent {
            VPNSyncTheme(true) { Surface(Modifier.fillMaxSize().backdrop(), color = Color.Transparent, contentColor = MaterialTheme.colorScheme.onBackground) {
                val focus = LocalFocusManager.current
                val ways = mapOf(Key.DirectionUp to FocusDirection.Up, Key.DirectionDown to FocusDirection.Down, Key.DirectionLeft to FocusDirection.Left, Key.DirectionRight to FocusDirection.Right)
                Box(Modifier.onKeyEvent { e -> ways[e.key]?.let { if (e.type == KeyEventType.KeyDown) focus.moveFocus(it); true } ?: false }) { ForRemote { SheetHost(sheets) { Text(" ") } } }
            } }
        }
        runOnIdle { store.becameActive() }
        waitUntil(timeoutMillis = 5_000) { live.usage != null && live.devices.isNotEmpty() && live.health != null }
        runOnIdle { open(sheets) }
        waitUntil(timeoutMillis = 5_000) { onAllNodes(isFocused()).fetchSemanticsNodes().isNotEmpty() }
        Thread.sleep(700); waitForIdle(); picture("tvs-$name-0")
        val seen = mutableSetOf<Int>(); val order = mutableListOf<String>()
        fun look(): Int { val n = onAllNodes(isFocused()).fetchSemanticsNodes().firstOrNull() ?: return -1; if (seen.add(n.id)) order += words(n); return n.id }
        // left and right of it, and back to it: whoever goes down again does so from there
        fun beside() {
            val from = look()
            for (way in listOf(Key.DirectionLeft, Key.DirectionRight)) {
                var k = 0; var r = from
                while (k++ < 7) { press(way); val q = look(); if (q == r) break; r = q }
                // (a calendar's day is gone once its month is)
                if (r != from) { runCatching { onAllNodes(SemanticsMatcher("it") { it.id == from })[0].performSemanticsAction(SemanticsActions.RequestFocus) }.let { if (all) it.getOrThrow() }; waitForIdle() }
            }
        }
        // it opens on the first thing there is to press
        fun pressable() = onAllNodes(SemanticsMatcher("can be pressed") { c -> (c.config.contains(SemanticsActions.OnClick) || c.config.contains(SemanticsActions.SetText)) && !c.config.contains(SemanticsProperties.Disabled) }).fetchSemanticsNodes()
        val opened = onAllNodes(isFocused()).fetchSemanticsNodes().lastOrNull(); val top = pressable().minOfOrNull { it.positionInRoot.y }
        val skips = opened == null || top != null && opened.positionInRoot.y > top + 24
        if (skips) println("== $name OPENS AT ${opened?.let { words(it) }} not ${pressable().minByOrNull { it.positionInRoot.y }?.let { words(it) }}")
        look(); beside(); var last = look(); var same = 0; var n = 0; var shot = false
        while (same < 3 && n < 45) {
            press(Key.DirectionDown); n++
            val at = look(); if (at == last) same++ else same = 0
            // what's beside it
            beside()
            last = look()
            if (n == 6 && !shot) { picture("tvs-$name-6"); shot = true }
        }
        picture("tvs-$name-end")
        val can = onAllNodes(SemanticsMatcher("can be pressed") { c -> (c.config.contains(SemanticsActions.OnClick) || c.config.contains(SemanticsActions.SetText)) && !c.config.contains(SemanticsProperties.Disabled) }).fetchSemanticsNodes()
        val missed = can.filter { it.id !in seen }.map { words(it) }
        println("== $name ($n)\n   " + order.joinToString("\n   ") + "\n   MISSED $missed")
        assertTrue(!skips, "$name opens past its first line")
        if (all) assertTrue(missed.isEmpty(), "$name: not reached $missed")
    }

    @Test fun device() = walk("device") { openDevice(it, store, "Tokyo", "alex-iphone", live) }
    @Test fun add() = walk("add") { openAddDevice(it, store, "Tokyo", live) }
    @Test fun guest() = walk("guest") { openGuestPass(it, store, "Tokyo", live) }
    @Test fun people() = walk("people") { openPeople(it, store, "Tokyo", live) }
    @Test fun person() = walk("person") { openPerson(it, store, "Tokyo", "Alex", live) }
    @Test fun message() = walk("message") { openNotice(it, store, "Tokyo") }
    @Test fun report() = walk("report") { openServerReport(it, store, "Tokyo", live) }
    @Test fun limit() = walk("limit") { openLimit(it, store, "Tokyo", UsageTarget.Device("alex-iphone"), live) }
    @Test fun lastDay() = walk("lastday", all = false) { openLastDay(it, store, "Tokyo", UsageTarget.Device("alex-iphone"), live) }
    @Test fun hours() = walk("hours") { openRule(it, store, "Tokyo", "alex-iphone", live, DeviceRule.hours) }
    @Test fun cap() = walk("cap") { openRule(it, store, "Tokyo", "alex-iphone", live, DeviceRule.cap) }
    @Test fun places() = walk("places") { openRule(it, store, "Tokyo", "pixel-8", live, DeviceRule.places) }
    @Test fun personPlaces() = walk("person-places") { openRule(it, store, "Tokyo", "Alex", live, DeviceRule.places, person = true) }
    @Test fun sites() = walk("sites") { openSites(it, store, "Tokyo", "alex-iphone", live) }
    @Test fun twoServers() = walk("two") { openTwoServers(it, store, "Tokyo", "alex-iphone", live) }
    @Test fun auto() = walk("auto") { openAutoConnect(it, store, "Tokyo", "alex-iphone", live) }
    @Test fun lost() = walk("lost") { openLostDevice(it, store, "Tokyo", "alex-iphone", live) }
    @Test fun links() = walk("links") { openMultiServerLinks(it, store) }
    @Test fun setUp() = walk("setup") { openSetUp(it, store, "Tokyo") }
    @Test fun networks() = walk("networks") { openNetworks(it, store, "Tokyo", ServerExtras()) }
    @Test fun cover() = walk("cover") { openCoverSite(it, store, "Tokyo") }
    @Test fun privacy() = walk("privacy") { openPrivacy(it, store, "Tokyo", ServerCare()) }
    @Test fun home() = walk("home") { val c = ServerCare(); openHome(it, store, "Tokyo", c, live) }
    @Test fun disguise() = walk("disguise") { openDisguise(it, store, "Tokyo", ServerCare(), live) }
    @Test fun alerts() = walk("alerts") { openAlerts(it, store, "Tokyo", ServerCare()) }
    @Test fun ddns() = walk("ddns") { openDynamicDNS(it, store, "Tokyo", ServerCare(), live) }
    @Test fun protection() = walk("protection") { openProtection(it, store) }
}
