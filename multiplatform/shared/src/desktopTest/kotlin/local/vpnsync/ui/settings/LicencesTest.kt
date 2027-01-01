package local.vpnsync.ui.settings

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotDisplayed
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.test.runDesktopComposeUiTest
import androidx.navigationevent.DirectNavigationEventInput
import androidx.navigationevent.NavigationEvent
import androidx.navigationevent.compose.LocalNavigationEventDispatcherOwner
import java.io.File
import java.net.InetAddress
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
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
import local.vpnsync.store.FakeConnector
import local.vpnsync.store.Store
import local.vpnsync.tv.CONF
import local.vpnsync.tv.TvModel
import local.vpnsync.tv.TvModelTest
import local.vpnsync.tv.TvPin
import local.vpnsync.tv.TvProfile
import local.vpnsync.tv.TvServers
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.tv.TvApp

/** Settings → Licences: the text of the two VPN libraries' LICENSES.txt, on Android only. */
@OptIn(ExperimentalTestApi::class)
class LicencesTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    private val scope = CoroutineScope(Job() + Dispatchers.Main)
    private val stores = mutableListOf<Store>()
    @AfterTest fun reset() { stores.forEach { it.end() }; scope.cancel(); Strings.language = Strings.Language.System }

    private val repo = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "shared/Localizable.xcstrings").exists() }
    private val sources = listOf("androidtunnel", "androidopenvpn").map { File(repo, "$it/LICENSES.txt").readText() }
    private val source = sources.joinToString("\n")
    private val firstLine = source.lines().first()
    private val parts = licenceParagraphs(source)
    /** The last paragraph. (Several licences end with the same one: it's the last of those.) */
    private fun ComposeUiTest.last() = onAllNodes(hasText(parts.last())).onLast()

    private fun store(os: String, tv: Boolean = false) = Store(
        demo = false, platform = MemoryPlatform(os = os).apply { this.tv = tv; prefs.setBool("lockEnabled", false) },
        connector = FakeConnector(), io = Dispatchers.Unconfined, main = Dispatchers.Unconfined,
    ).also { stores += it }

    /** The app carries both files as they are now, not an older copy. */
    @Test fun theTextInTheAppIsTheRepositorys() {
        val inApp = runBlocking { licencesText() }
        assertTrue(inApp.isNotBlank())
        assertEquals(source, inApp)
        for (part in listOf("github.com/xtls/xray-core", "OpenVPN 3 Core", "OpenSSL", "Mozilla Public License")) assertTrue(part in inApp, part)
    }

    /** Lines wrapped by hand are joined for the screen: no word goes or moves, and the list of parts stays a list. */
    @Test fun joiningLinesKeepsEveryWord() {
        fun words(s: String) = s.split(Regex("\\s+")).filter { it.isNotEmpty() }
        val shown = licenceParagraphs(source)
        assertEquals(words(source), words(shown.joinToString("\n\n")))
        val parts = source.lines().filter { Regex("^  \\S.* \\(.+\\)$").matches(it) }
        assertTrue(parts.size > 3)
        for (part in parts) assertTrue(shown.any { part in it.lines() }, part)
    }

    @Test fun aPhoneOpensItFromSettingsAndReadsToTheEnd() = runComposeUiTest {
        val s = store("android")
        setContent { SheetHost(remember { Sheets().also { openSettings(it, s) } }) {} }
        onNodeWithText("Licences").performScrollTo().performClick()
        waitUntil(timeoutMillis = 5_000) { onAllNodes(hasText(firstLine, substring = true)).fetchSemanticsNodes().isNotEmpty() }
        onNodeWithText("These are the open-source parts", substring = true).assertIsDisplayed()
        // (straight to the last paragraph: going there screen by screen draws them all, which takes minutes on GitHub)
        onNode(hasScrollToIndexAction()).performScrollToIndex(parts.size)          // (what it is comes before the first)
        last().assertIsDisplayed()
    }

    @Test fun theDesktopHasNoSuchRow() {
        for (os in listOf("macos", "windows", "linux")) runComposeUiTest {
            val s = store(os)
            setContent { SheetHost { SettingsContent(s) } }
            onNodeWithText("Privacy").assertExists()
            onNodeWithText("Licences").assertDoesNotExist()
        }
    }

    /** The TV's Settings are under Manage Servers: the row is among them. */
    @Test fun theTvsSettingsHaveIt() = runComposeUiTest {
        val s = store("android", tv = true)
        setContent { SheetHost { SettingsContent(s) } }
        onNodeWithText("Privacy").assertDoesNotExist()
        onNodeWithText("Licences").assertExists()
    }

    private fun tunnel() = TvModel(MemoryPrefs(), MemorySecrets(), TvModelTest.FakeTunnel(System::currentTimeMillis), scope, { InetAddress.getByName("127.0.0.1") })

    /** Android's Back button. */
    private val back = DirectNavigationEventInput()

    /** Arrows move the focus, as Android does by itself and a desktop doesn't; Back is heard from [back]. */
    @Composable private fun Remote(content: @Composable () -> Unit) {
        val dispatcher = LocalNavigationEventDispatcherOwner.current!!.navigationEventDispatcher
        DisposableEffect(Unit) { dispatcher.addInput(back); onDispose { dispatcher.removeInput(back) } }
        val focus = LocalFocusManager.current
        val ways = mapOf(Key.DirectionUp to FocusDirection.Up, Key.DirectionDown to FocusDirection.Down, Key.DirectionLeft to FocusDirection.Left, Key.DirectionRight to FocusDirection.Right)
        Box(Modifier.onKeyEvent { e -> ways[e.key]?.let { if (e.type == KeyEventType.KeyDown) focus.moveFocus(it); true } ?: false }) { content() }
    }
    private fun ComposeUiTest.press(k: Key) { onRoot().performKeyInput { pressKey(k) }; waitForIdle() }
    private fun ComposeUiTest.focus(tag: String) = waitUntil("$tag has the focus", timeoutMillis = 5_000) { runCatching { onNodeWithTag(tag).assertIsFocused() }.isSuccess }

    /**
     * Read with the arrows, then Back leaves. The arrows are pressed where it matters: away from the start, at the end and
     * away from it, and at the start again. The long way between is the page's own scrolling at once. All the way with
     * the arrows is some hundreds of presses down and as many up, each drawn frame by frame: minutes for each test
     * where there is no graphics chip, and more with every licence that is added.
     */
    private fun ComposeUiTest.readAndLeave() {
        fun first() = onNodeWithText(firstLine, substring = true)
        fun until(key: Key, gone: () -> SemanticsNodeInteraction): Int {
            var n = 0
            while (n < 20 && runCatching { gone().assertIsDisplayed() }.isSuccess) { press(key); n++ }
            return n
        }
        waitUntil(timeoutMillis = 5_000) { onAllNodes(hasText(firstLine, substring = true)).fetchSemanticsNodes().isNotEmpty() }
        first().assertIsDisplayed()
        last().assertIsNotDisplayed()
        mainClock.advanceTimeBy(1_000); waitForIdle()
        // down: a step at a time, and the start is out of sight
        val down = until(Key.DirectionDown) { first() }
        assertTrue(down in 1..19, "the first line went after $down presses")
        // the end is the last paragraph, the arrows stay there, and come away from it a step at a time
        last().performScrollTo(); waitForIdle()
        repeat(3) { press(Key.DirectionDown) }
        last().assertIsDisplayed()
        val up = until(Key.DirectionUp) { last() }
        assertTrue(up in 1..19, "the last paragraph went after $up presses")
        // and the start, where they stay as well
        first().performScrollTo(); waitForIdle()
        repeat(3) { press(Key.DirectionUp) }
        first().assertIsDisplayed()
        runOnIdle { back.backStarted(NavigationEvent()); back.backCompleted() }; waitForIdle()
    }

    /** A TV that was sent a profile and no servers has no Settings: the row is on its first screen. */
    @Test fun aTvWithoutServersHasItOnItsFirstScreen() = runDesktopComposeUiTest(960, 540) {
        val m = tunnel()
        m.keep(TvProfile("Tokyo", "tv", CONF))
        val servers = TvServers(store("android", tv = true), TvPin(MemorySecrets()), { null })
        setContent { Remote { TvApp(m, null, servers) } }
        focus("tv-press"); press(Key.DirectionRight)
        repeat(6) { press(Key.DirectionDown) }
        focus("tv-licences"); press(Key.DirectionCenter)
        readAndLeave()
        focus("tv-press")
    }

    @Test fun soDoesATvThatHasNothingYet() = runDesktopComposeUiTest(960, 540) {
        val servers = TvServers(store("android", tv = true), TvPin(MemorySecrets()), { null })
        setContent { Remote { TvApp(tunnel(), null, servers) } }
        focus("tv-add"); press(Key.DirectionDown); focus("tv-licences"); press(Key.DirectionCenter)
        readAndLeave()
        focus("tv-add")
    }
}
