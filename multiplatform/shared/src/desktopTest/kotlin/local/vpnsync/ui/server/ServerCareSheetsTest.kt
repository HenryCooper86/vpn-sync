package local.vpnsync.ui.server

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.DemoAnswers
import local.vpnsync.store.ServerCare
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.snapshot

/** The card and its sheets on the sample servers: each opens, asks before it changes anything, and keeps no secret. */
@OptIn(ExperimentalTestApi::class)
class ServerCareSheetsTest {
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }
    private fun strings() = kotlinx.coroutines.runBlocking { Strings.load() }

    private fun ui(d: Demo, care: ServerCare, sheets: local.vpnsync.ui.Sheets = local.vpnsync.ui.Sheets(), body: androidx.compose.ui.test.ComposeUiTest.() -> Unit) = runComposeUiTest {
        setContent {
            VPNSyncTheme(false) { SheetHost(sheets) { Box(Modifier.fillMaxSize()) { ServerPage(d.store, "Tokyo", d.store.live["Tokyo"]!!, {}, d.extras, care) } } }
        }
        body()
    }

    @Test fun theCardOpensEachSheet() = Demo().use { d ->
        strings(); d.quiet()
        val care = ServerCare()
        d.run { care.load("Tokyo", d.store) }
        ui(d, care) {
            onNodeWithText("Server care").performScrollTo().assertExists()
            onNodeWithText("Off").assertExists()
            onNodeWithText("Dynamic DNS").performScrollTo().assertExists()
            onNodeWithText("Privacy & Protection").performScrollTo().assertExists()
            onNodeWithText("Backup").performScrollTo().assertExists()
        }
    }

    @Test fun hardeningAsksFirstThenFixesAndAuditsAgain() = Demo().use { d ->
        strings(); d.quiet()
        val care = ServerCare()
        val sheets = local.vpnsync.ui.Sheets()
        ui(d, care, sheets) {
            onNodeWithTag("care-privacy").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("Security").performClick(); waitForIdle()
            d.advance(1_000); waitForIdle()
            onNodeWithText("Apply Safe Hardening").assertExists()
            onNodeWithText("Apply Safe Hardening").performScrollTo().performClick(); waitForIdle()
            d.advance(100); waitForIdle()
            assertEquals("Apply safe hardening to Tokyo?", sheets.asking?.title)
            // nothing changed until it's confirmed
            assertEquals(5, local.vpnsync.model.SecurityAudit.problems(care.findings!!))
            sheets.asking!!.run(); waitForIdle()
            d.advance(2_000); waitForIdle()
            assertEquals(2, local.vpnsync.model.SecurityAudit.problems(care.findings!!))
        }
        DemoAnswers.reset()
    }

    @Test fun theDynamicDNSSheetKeepsNothingAndNeedsAValidName() = Demo().use { d ->
        strings(); d.quiet()
        val care = ServerCare()
        d.run { care.loadDDNS("Tokyo", d.store) }
        ui(d, care) {
            onNodeWithTag("care-ddns").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("Use This Name").assertIsNotEnabled()
            onNodeWithTag("ddns-name").performTextInput("mytokyo")
            onNodeWithTag("ddns-token").performTextInput("secret-token")
            waitForIdle()
            onNodeWithText("Use This Name").assertIsEnabled()
            onNodeWithText("Use This Name").performClick(); waitForIdle()
            d.advance(2_000); waitForIdle()
            assertEquals("mytokyo", care.ddnsNow?.name)
        }
        DemoAnswers.reset()
    }

    @Test fun aNameOfYourOwnAsksForNoToken() = Demo().use { d ->
        strings(); d.quiet()
        val care = ServerCare()
        d.run { care.loadDDNS("Tokyo", d.store) }
        ui(d, care) {
            onNodeWithTag("care-ddns").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("DuckDNS").performClick(); waitForIdle()
            onNodeWithText("Your own name").performClick(); waitForIdle()
            onNodeWithTag("ddns-token").assertDoesNotExist()
            onNodeWithText("Use This Name").assertIsNotEnabled()
            onNodeWithTag("ddns-name").performTextInput("vpn.example.com")
            waitForIdle()
            onNodeWithText("Use This Name").assertIsEnabled()
            onNodeWithText("Use This Name").performClick(); waitForIdle()
            d.advance(2_000); waitForIdle()
            assertEquals("own" to "vpn.example.com", care.ddnsNow?.let { it.provider to it.name })
        }
        DemoAnswers.reset()
    }

    @Test fun alertsAndBackupSheetsOpenAndTheBackupNeedsAGoodPassphrase() = Demo().use { d ->
        strings(); d.quiet()
        val care = ServerCare()
        ui(d, care) {
            onNodeWithTag("care-alerts").performScrollTo().performClick(); waitForIdle()
            d.advance(1_000); waitForIdle()
            onNodeWithText("Save and Send a Test").assertIsNotEnabled()
            onNodeWithTag("alerts-address").performTextInput("https://ntfy.sh/topic"); waitForIdle()
            onNodeWithText("Save and Send a Test").assertIsEnabled()
        }
        DemoAnswers.reset()
        Demo().use { d2 ->
            d2.quiet()
            ui(d2, ServerCare()) {
                onNodeWithTag("care-backup").performScrollTo().performClick(); waitForIdle()
                onNodeWithText("Make Backup").assertIsNotEnabled()
                onNodeWithTag("backup-pass").performTextInput("a long enough pass")
                onNodeWithTag("backup-again").performTextInput("a long enough pasz"); waitForIdle()
                onNodeWithText("The two passphrases differ.").assertExists()
                onNodeWithText("Make Backup").assertIsNotEnabled()
                onNodeWithTag("backup-again").performTextInput("") ; waitForIdle()
            }
        }
    }

    @Test fun theBackupIsMadeAndHandedOutOnceAndForgotten() = Demo().use { d ->
        strings(); d.quiet()
        val care = ServerCare()
        val m = BackupModel(d.store, "Tokyo", care)
        m.pass = "a long enough pass"; m.again = "a long enough pass"
        m.make()
        repeat(20) { d.advance(1_000) }
        val bytes = m.file
        assertTrue(bytes != null && local.vpnsync.model.BackupSeal.open(bytes, "a long enough pass").isNotEmpty())
        assertEquals("", m.pass); assertEquals("", m.again)
        m.clear()
        assertEquals(null, m.file)
        DemoAnswers.reset()
    }

    @Test fun pictures() {
        for (chinese in listOf(false, true)) Demo().use { d ->
            val sfx = if (chinese) "-zh" else ""
            val care = ServerCare()
            d.run { care.load("Tokyo", d.store); care.audit("Tokyo", d.store) }
            fun shot(name: String, h: Int = 860, dark: Boolean = false, open: (local.vpnsync.ui.Sheets) -> Unit) {
                assertTrue(snapshot("care-$name$sfx", height = h, dark = dark, chinese = chinese) {
                    SheetHost { Box(Modifier.fillMaxSize()) {
                        val s = LocalSheets.current
                        LaunchedEffect(Unit) { open(s) }
                    } }
                }.length() > 1000)
            }
            assertTrue(snapshot("care-page$sfx", height = 2000, chinese = chinese) {
                SheetHost { Box(Modifier.fillMaxSize()) { ServerPage(d.store, "Tokyo", d.store.live["Tokyo"]!!, {}, d.extras, care) } }
            }.length() > 1000)
            shot("audit", 1100) { openPrivacy(it, d.store, "Tokyo", care, PrivacyTab.security) }
            shot("alerts", 1500) { openAlerts(it, d.store, "Tokyo", care) }
            shot("ddns") { openDynamicDNS(it, d.store, "Tokyo", care, d.store.live["Tokyo"]) }
            shot("backup", dark = true) { openBackup(it, d.store, "Tokyo", care) }
            shot("guard") { sheets -> openGuard(sheets, d.store, "Tokyo", d.store.live["Tokyo"]) }
        }
    }
}
