package local.vpnsync.ui.server

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.AddonInfo
import local.vpnsync.model.DynamicDNS
import local.vpnsync.model.SnapshotParser
import local.vpnsync.store.ServerCare
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.ui.LocalRemote
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.settings.StoreFixture

/** Pocket ID's panel and one-time sign-in link, from a server's page: shown, copied as a secret, and kept nowhere. */
@OptIn(ExperimentalTestApi::class)
class ServicesSheetTest {
    private val link = "https://me.duckdns.org:8449/lc/SecretToken123"
    private val pocket = AddonInfo("pocketid", "service", "Pocket ID")

    private fun fixture(tv: Boolean = false, body: (StoreFixture, MutableList<String>) -> Unit) {
        val f = StoreFixture()
        f.platform.tv = tv
        try {
            val asked = mutableListOf<String>()
            f.connector.before = { if ("vpn-addon" in it) asked += it }
            f.connector.answers["vpn-addon info"] = ok("PANEL=https://me.duckdns.org:8449\nSIGNIN=$link\nNOTE=Pocket ID isn't running.\n")
            kotlinx.coroutines.runBlocking { f.store.importExported(listOf(exported("Tokyo"))) }
            body(f, asked)
        } finally { f.close() }
    }

    private fun sheet(f: StoreFixture, sheets: Sheets, remote: Boolean = false, service: AddonInfo = pocket, body: ComposeUiTest.() -> Unit) = runComposeUiTest {
        kotlinx.coroutines.runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = Strings.Language.English
        try {
            setContent {
                VPNSyncTheme(false) {
                    CompositionLocalProvider(LocalRemote provides remote) {
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            val s = LocalSheets.current
                            LaunchedEffect(Unit) { openService(s, f.store, "Tokyo", service) }
                        } }
                    }
                }
            }
            waitForIdle()
            body()
        } finally { Strings.language = was }
    }

    @Test fun theSignInLinkIsOpenedAndCopiedAndNotKept() = fixture { f, asked ->
        val sheets = Sheets()
        sheet(f, sheets) {
            onNodeWithText("https://me.duckdns.org:8449").assertExists()
            onNodeWithText("Pocket ID isn't running.").assertExists()
            // the link itself isn't written on the screen
            onNodeWithText(link).assertDoesNotExist()
            onNodeWithText("Open Sign-In Link").performScrollTo().performClick()
            onNodeWithText("Copy Link").performScrollTo().performClick()
            waitForIdle()
        }
        assertEquals(listOf(link), f.platform.opened.toList())
        assertEquals(listOf(link), f.platform.copied.toList())
        assertTrue(f.platform.prefs.keys().none { "SecretToken123" in (f.platform.prefs.string(it) ?: "") })
        assertEquals(listOf("sudo -n /usr/local/sbin/vpn-addon info pocketid"), asked.toList())
        // opened again: asked again, as the link works once
        sheet(f, Sheets()) { onNodeWithText("Copy Link").assertExists() }
        assertEquals(2, asked.size)
    }

    @Test fun aTvShowsTheAddressAndSaysWhereToOpenTheLink() = fixture(tv = true) { f, _ ->
        sheet(f, Sheets(), remote = true) {
            onNodeWithText("https://me.duckdns.org:8449").assertExists()
            onNodeWithText("Open the sign-in link from a phone or computer: VPN Sync there shows it.").assertExists()
            onNodeWithText("Open Sign-In Link").assertDoesNotExist()
            onNodeWithText("Copy Link").assertDoesNotExist()
            onNodeWithText("Open Panel").assertDoesNotExist()
        }
    }

    @Test fun aTvShowsNoServicesLogin() = fixture(tv = true) { f, _ ->
        f.connector.answers["vpn-addon info"] = ok("PANEL=http://10.7.0.1\nUSER=boss\nPASSWORD=SecretPassword9\n")
        sheet(f, Sheets(), remote = true, service = AddonInfo("adguard", "service", "AdGuard Home")) {
            onNodeWithText("http://10.7.0.1").assertExists()
            onNodeWithText("Login").assertDoesNotExist()
            onNodeWithText("boss").assertDoesNotExist()
            onNodeWithText("SecretPassword9").assertDoesNotExist()
        }
    }

    @Test fun askingAboutANewNameReadsPocketIDsAndMakesNoSignInLink() = fixture { f, _ ->
        val asked = mutableListOf<String>()
        f.connector.before = { asked += it }
        f.connector.answers["addons/pocketid/conf"] = ok("NAME=me.duckdns.org\n")
        val live = f.store.live["Tokyo"]!!
        val parser = SnapshotParser()
        for (l in listOf("SNAPSHOT\t1000", "ADDON\tpocketid\tservice\tPocket ID", "END")) parser.feed(l)?.let { live.apply(it) }
        val model = DDNSModel(Sheets(), f.store, "Tokyo", ServerCare(), live)
        model.name = "other"
        model.token = "token-0123456789"
        model.use()
        assertTrue(asked.any { it == "sudo -n " + DynamicDNS.pocketIDNameCommand }, asked.toString())
        assertTrue(asked.none { "vpn-addon" in it }, asked.toString())
        // another name than Pocket ID's: asked first, so nothing is set yet
        assertTrue(asked.none { "vpn-ddns set" in it }, asked.toString())
    }
}
