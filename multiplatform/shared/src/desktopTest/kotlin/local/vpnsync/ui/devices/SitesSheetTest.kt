package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.DemoAnswers
import local.vpnsync.model.ServerSites
import local.vpnsync.store.sites
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.snapshot

/** Choose Sites on the sample servers: choosing and saving on a phone and a wide window, its other states, pictures. */
@OptIn(ExperimentalTestApi::class)
class SitesSheetTest {
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }
    private fun Demo.kept(device: String = "alex-iphone"): ServerSites {
        var s: ServerSites? = null
        run { s = store.sites("Tokyo", device) }
        return s!!
    }

    private fun sheet(d: Demo, sheets: Sheets, wide: Boolean = false, server: String = "Tokyo", body: ComposeUiTest.() -> Unit) = runComposeUiTest {
        kotlinx.coroutines.runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = Strings.Language.English
        try {
            setContent {
                VPNSyncTheme(false) {
                    androidx.compose.runtime.CompositionLocalProvider(androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(if (wide) 1f else 2f)) {
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            val s = LocalSheets.current
                            LaunchedEffect(Unit) { openSites(s, d.store, server, "alex-iphone", d.store.live[server]!!) }
                        } }
                    }
                }
            }
            waitForIdle()
            settle(d)
            body()
        } finally { Strings.language = was }
    }

    private fun ComposeUiTest.settle(d: Demo) { d.advance(1_000); waitForIdle() }
    private fun ComposeUiTest.tap(tag: String, d: Demo) { onNodeWithTag(tag).performScrollTo().performClick(); settle(d) }
    private fun ComposeUiTest.press(text: String, d: Demo) { onNodeWithText(text).performClick(); settle(d) }

    @Test fun aPhoneChoosesAndSaves() = Demo(os = "android").use { d ->
        d.quiet()
        val sheets = Sheets()
        sheet(d, sheets) {
            onNodeWithText("These go direct").assertExists()
            onNodeWithText("bank.example.com").assertExists()
            onNodeWithText("Done").assertExists()
            onNodeWithText("Save").assertDoesNotExist()
            onNodeWithTag("sites-mode-but").assertIsSelected()
            onNodeWithTag("sites-try").performTextInput("https://map.baidu.com/x")
            settle(d)
            onNodeWithText("Direct, without the VPN").assertExists()
            onNodeWithTag("sites-try").performTextReplacement("youtube.com")
            settle(d)
            onNodeWithText("Through Tokyo").assertExists()
            tap("sites-group-streaming", d)
            onNodeWithText("Direct, without the VPN").assertExists()
            onNodeWithText("Cancel").assertExists()
            tap("sites-remove-work.example.com", d)
            tap("sites-add", d)
            onNodeWithText("Add").assertIsNotEnabled()
            onNodeWithTag("sites-new").performTextInput("HTTPS://www.News.example.org/a")
            settle(d)
            press("Add", d)
            onNodeWithText("news.example.org").assertExists()
            press("Save", d)
            assertEquals(0, sheets.stack.size)
        }
        val s = d.kept()
        assertEquals(listOf("but", "@cn", "@streaming", "bank.example.com", "news.example.org"), s.toolWords)
    }

    @Test fun aWideWindowSwitchesTheWay() = Demo(os = "linux").use { d ->
        d.quiet()
        val sheets = Sheets()
        sheet(d, sheets, wide = true) {
            onNodeWithText("alex-iphone", substring = true).assertExists()
            onNodeWithText("Save").assertIsNotEnabled()
            tap("sites-mode-only", d)
            onNodeWithText("Only these use the VPN").assertExists()
            // only nothing isn't a choice
            tap("sites-group-cn", d)
            tap("sites-remove-bank.example.com", d)
            tap("sites-remove-work.example.com", d)
            onNodeWithText("Save").assertIsNotEnabled()
            tap("sites-mode-everything", d)
            onNodeWithText("Only these use the VPN").assertDoesNotExist()
            onNodeWithText("Every site sees Tokyo's address.").assertExists()
            press("Save", d)
            assertEquals(0, sheets.stack.size)
        }
        assertEquals(ServerSites.Mode.everything, d.kept().mode)
    }

    @Test fun cancelKeepsTheServersChoice() = Demo(os = "android").use { d ->
        d.quiet()
        val sheets = Sheets()
        sheet(d, sheets) {
            tap("sites-mode-everything", d)
            press("Cancel", d)
            assertEquals(0, sheets.stack.size)
        }
        assertEquals(ServerSites.Mode.but, d.kept().mode)
    }

    @Test fun subscriptionsOffAndOldTools() = Demo(os = "android").use { d ->
        d.quiet()
        DemoAnswers.sitesStart = "off"
        val sheets = Sheets()
        sheet(d, sheets) {
            onNodeWithText("Turn subscriptions on for Tokyo first.", substring = true).assertExists()
            onNodeWithText("Turn them on in VPN Sync on the Mac.").assertExists()
            DemoAnswers.sitesStart = ""
            press("Try Again", d)
            onNodeWithText("These go direct").assertExists()
        }
        val old = Sheets()
        sheet(d, old, server = DemoAnswers.oldTools) {
            onNodeWithText("tools are too old", substring = true).assertExists()
            press("Set Up…", d)
            assertEquals(1, old.stack.size)
            onNodeWithText("Update the Server Tools").assertExists()
        }
    }

    @Test fun pictures() {
        for (chinese in listOf(false, true)) for (wide in listOf(false, true)) Demo(os = if (wide) "linux" else "android").use { d ->
            d.quiet()
            val sfx = if (chinese) "-zh" else ""
            fun shots(state: String, start: String = "", server: String = "Tokyo", set: (SitesModel) -> Unit = {}) {
                for (dark in listOf(true, false)) {
                    DemoAnswers.sitesStart = start
                    val m = SitesModel(Sheets(), d.store, server, "alex-iphone", "alex-iphone")
                    // (what went wrong is worded when it's read, so that is in the picture's language too)
                    kotlinx.coroutines.runBlocking { Strings.load() }
                    val was = Strings.language
                    Strings.language = if (chinese) Strings.Language.Chinese else Strings.Language.English
                    try { d.run { m.load() } } finally { Strings.language = was }
                    set(m)
                    val name = "sites-$state-${if (wide) "wide" else "phone"}-${if (dark) "dark" else "light"}$sfx"
                    assertTrue(snapshot(name, width = if (wide) 1100 else 390, height = if (wide) 800 else 844, dark = dark, chinese = chinese) {
                        val sheets = androidx.compose.runtime.remember { Sheets() }
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            LaunchedEffect(Unit) { m.me = sheets.open(local.vpnsync.tr("Choose Sites")) { SitesContent(m) } }
                        } }
                    }.length() > 1000)
                }
            }
            shots("but") { it.typed = "baidu.com" }
            shots("only", "only streaming ai bank.example.com") { it.typed = "youtube.com" }
            shots("everything", "everything")
            shots("adding") { m -> m.change { it.copy(groups = setOf(ServerSites.Group.cn, ServerSites.Group.social)) }; m.adding = true; m.newSite = "news.example.org"; m.typed = "hello" }
            shots("off", "off")
            shots("old", server = DemoAnswers.oldTools)
        }
    }
}
