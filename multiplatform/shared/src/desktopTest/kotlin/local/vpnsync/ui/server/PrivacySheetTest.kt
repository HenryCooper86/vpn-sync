package local.vpnsync.ui.server

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.store.ServerCare
import local.vpnsync.store.Store
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.settings.StoreFixture
import local.vpnsync.ui.snapshot

/** Privacy & Protection: the four switches, a refusal, tools that are too old, and pictures of it. */
@OptIn(ExperimentalTestApi::class)
class PrivacySheetTest {
    /** The demo's moving lines stopped, or the screen is never idle. */
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }

    private fun sheet(store: Store, server: String, care: ServerCare, sheets: Sheets = Sheets(), body: ComposeUiTest.() -> Unit) = runComposeUiTest {
        kotlinx.coroutines.runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = Strings.Language.English
        try {
            setContent {
                VPNSyncTheme(false) { SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                    val s = LocalSheets.current
                    LaunchedEffect(Unit) { openPrivacy(s, store, server, care) }
                } } }
            }
            waitForIdle()
            body()
        } finally { Strings.language = was }
    }

    private fun lines(logs: String = "off", dns: String = "PRIVACY\tdns\ton\tquad9\t-") =
        "PRIVACY\tapart\ton\tsame\t-\n$dns\nPRIVACY\tlogs\t$logs\t1\t-\nPRIVACY\tinternals\ton\t-\t-\n"

    private fun fixture(status: String, body: (StoreFixture) -> Unit) {
        val f = StoreFixture()
        try {
            f.connector.answers["vpn-privacy status"] = ok(status)
            kotlinx.coroutines.runBlocking { f.store.importExported(listOf(exported("Tokyo"))) }
            body(f)
        } finally { f.close() }
    }

    @Test fun switching() = Demo().use { d ->
        d.quiet()
        val care = ServerCare()
        sheet(d.store, "Tokyo", care) {
            d.advance(100); waitForIdle()
            onNodeWithText("3 of 4 on").assertExists()
            onNodeWithTag("privacy-logs").assertIsOff()
            onNodeWithTag("privacy-days").assertDoesNotExist()
            onNodeWithTag("privacy-logs").performScrollTo().performClick(); waitForIdle()
            d.advance(100); waitForIdle()
            onNodeWithTag("privacy-logs").assertIsOn()
            onNodeWithText("Everything is on").assertExists()
            onNodeWithTag("privacy-days").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("After 7 days").performClick(); waitForIdle()
            d.advance(100); waitForIdle()
            assertEquals(7, care.privacy?.days)
            onNodeWithTag("privacy-same-person").performScrollTo().performClick(); waitForIdle()
            d.advance(100); waitForIdle()
            assertEquals(false, care.privacy?.samePerson)
            // the other tab is the audit
            onNodeWithText("Security").performScrollTo().performClick(); waitForIdle()
            d.advance(1_000); waitForIdle()
            onNodeWithText("Apply Safe Hardening").assertExists()
        }
    }

    @Test fun aRefusalGoesBackAndSaysWhy() = fixture(lines(dns = "PRIVACY\tdns\toff\tquad9\t-")) { f ->
        f.connector.answers["vpn-privacy dns"] = ok("", 1, "vpn-privacy: Quad9 doesn't answer this server over TLS (port 853)")
        sheet(f.store, "Tokyo", ServerCare()) {
            onNodeWithTag("privacy-dns").performScrollTo().performClick(); waitForIdle()
            onNodeWithTag("privacy-dns").assertIsOff()
            onNodeWithText("Quad9 doesn't answer this server, so nothing was changed. Try another provider.").assertExists()
        }
    }

    @Test fun oneChangeAtATime() = fixture(lines()) { f ->
        f.connector.answers["vpn-privacy logs"] = ok(lines("on"))
        f.connector.takes = { if ("vpn-privacy logs" in it) 600L else 0L }
        sheet(f.store, "Tokyo", ServerCare()) {
            mainClock.autoAdvance = false
            onNodeWithTag("privacy-logs").performScrollTo().performClick()
            mainClock.advanceTimeByFrame(); mainClock.advanceTimeByFrame()
            onNodeWithTag("privacy-logs").assertIsOn().assertIsNotEnabled()
            onNodeWithTag("privacy-apart").assertIsNotEnabled()
            onNodeWithTag("privacy-provider").assertIsNotEnabled()
            Thread.sleep(1_500)                 // (the fake server answers after 600 ms of real time: Unconfined)
            mainClock.autoAdvance = true
            waitForIdle()
            onNodeWithTag("privacy-apart").assertIsEnabled()
        }
    }

    @Test fun adGuardsSwitchIsItsOwnPanels() = fixture(lines(dns = "PRIVACY\tdns\toff\tadguard\t-")) { f ->
        sheet(f.store, "Tokyo", ServerCare()) {
            onNodeWithTag("privacy-dns").assertIsNotEnabled()
            onNodeWithText("AdGuard Home looks names up here, in the clear. Its panel sets that, under DNS settings.").assertExists()
            onNodeWithTag("privacy-provider").assertDoesNotExist()
        }
    }

    @Test fun toolsTooOld() = Demo().use { d ->
        d.quiet()
        val sheets = Sheets()
        sheet(d.store, "Oregon", ServerCare(), sheets) {
            d.advance(1_000); waitForIdle()
            onNodeWithText(local.vpnsync.model.toolsTooOld("Oregon")).assertExists()
            onNodeWithText("Set Up…").assertExists()
            onNodeWithTag("privacy-logs").assertDoesNotExist()
        }
    }

    @Test fun pictures() = Demo().use { d ->
        d.quiet()
        fun shot(name: String, width: Int = 400, height: Int = 900, dark: Boolean = false, chinese: Boolean = false, server: String = "Tokyo", care: ServerCare = ServerCare(), tab: PrivacyTab = PrivacyTab.privacy) {
            d.run { care.loadPrivacy(server, d.store); care.audit(server, d.store) }
            assertTrue(snapshot("privacy-$name", width = width, height = height, dark = dark, chinese = chinese) {
                SheetHost { Box(Modifier.fillMaxSize()) {
                    val s = LocalSheets.current
                    LaunchedEffect(Unit) { openPrivacy(s, d.store, server, care, tab) }
                } }
            }.length() > 1000)
        }
        shot("phone")
        shot("phone-dark", dark = true)
        shot("wide", width = 1100, height = 800)
        shot("wide-dark", width = 1100, height = 800, dark = true)
        shot("phone-zh", chinese = true)
        shot("security-dark", dark = true, height = 1100, tab = PrivacyTab.security)
        shot("too-old", server = "Oregon")
        val all = ServerCare()
        d.run { all.loadPrivacy("Tokyo", d.store); all.setPrivacy(local.vpnsync.model.ServerPrivacy.Key.logs, true, "Tokyo", d.store) }
        shot("all-on-dark", dark = true, care = all, height = 960)
        shot("all-on-wide", width = 1100, height = 800, care = all)
        shot("narrow-zh-dark", width = 340, height = 960, dark = true, chinese = true, care = all)
    }
}
