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
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.AutoConnect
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

/** Connect Automatically…: the choices, the trusted Wi-Fi, the link, what stops it, and pictures of it. */
@OptIn(ExperimentalTestApi::class)
class AutoConnectTest {
    /** The demo's moving lines stopped, or the screen is never idle. */
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }

    private fun sheet(store: Store, device: String, sheets: Sheets = Sheets(), body: ComposeUiTest.() -> Unit) = runComposeUiTest {
        kotlinx.coroutines.runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = Strings.Language.English
        try {
            setContent {
                VPNSyncTheme(false) { SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                    val s = LocalSheets.current
                    LaunchedEffect(Unit) { openAutoConnect(s, store, "Tokyo", device, store.live["Tokyo"]!!) }
                } } }
            }
            waitForIdle()
            body()
        } finally { Strings.language = was }
    }

    private fun fixture(body: (StoreFixture) -> Unit) {
        val f = StoreFixture()
        try {
            f.connector.answers["vpn-sub status"] = ok("SUB\ton\t8446\t198.51.100.1\t2000000000\n")
            kotlinx.coroutines.runBlocking { f.store.importExported(listOf(exported("Tokyo"))) }
            body(f)
        } finally { f.close() }
    }

    @Test fun choosingAndMakingALink() = Demo().use { d ->
        d.quiet()
        sheet(d.store, "alex-iphone") {
            d.advance(100); waitForIdle()
            onNodeWithTag("auto-away").assertIsSelected()
            // away from home needs a Wi-Fi
            onNodeWithTag("auto-send").assertIsNotEnabled()
            onNodeWithTag("auto-qr").assertIsNotEnabled()
            onNodeWithTag("auto-add").performScrollTo().performClick(); waitForIdle()
            onNodeWithTag("auto-name").performTextInput("  Home  "); waitForIdle()
            onNodeWithTag("auto-name").performImeAction(); waitForIdle()
            onNodeWithTag("auto-name").assertDoesNotExist()
            onNodeWithTag("auto-send").assertIsEnabled()
            // the same again is refused
            onNodeWithTag("auto-add").performScrollTo().performClick(); waitForIdle()
            onNodeWithTag("auto-name").performTextInput("Home"); waitForIdle()
            onNodeWithText("Home is already in the list.").assertExists()
            onNodeWithTag("auto-take").assertIsNotEnabled()
            assertEquals("Home", d.store.prefs.string("trustedWiFi"))
            onNodeWithContentDescription("Remove Home").performScrollTo().performClick(); waitForIdle()
            onNodeWithTag("auto-send").assertIsNotEnabled()
            // another choice needs none
            onNodeWithTag("auto-always").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("Wi-Fi you trust").assertDoesNotExist()
            onNodeWithTag("auto-qr").performScrollTo().performClick(); waitForIdle()
            d.advance(1_000); waitForIdle()
            onNodeWithText("The link is ready").assertExists()
            onNodeWithContentDescription("QR code").assertExists()
            onNodeWithText("Done").assertExists()
            onNodeWithText("Copy Link").assertExists()
            onNodeWithTag("auto-send").assertDoesNotExist()
        }
    }

    @Test fun theTrustedOnesAreForEveryDeviceAndSentAsInput() = fixture { f ->
        f.platform.prefs.setString("trustedWiFi", "Home\nOffice 5G")
        var sent = ""
        f.connector.respond = { command, stdin ->
            if ("vpn-sub invite" in command) { sent = "$command|${stdin?.decodeToString()}"; ok("https://198.51.100.1:8446/p/secretsecretsecretsecretsecretsecretsecret1\n") } else null
        }
        sheet(f.store, "pad") {
            onNodeWithText("Office 5G").assertExists()
            onNodeWithTag("auto-send").performScrollTo().performClick(); waitForIdle()
            onNodeWithText("https://198.51.100.1:8446/p/secretsecretsecretsecretsecretsecretsecret1").assertExists()
            onNodeWithContentDescription("QR code").assertDoesNotExist()
            onNodeWithText("Show QR Code").performScrollTo().performClick(); waitForIdle()
            onNodeWithContentDescription("QR code").assertExists()
        }
        assertEquals("sudo -n /usr/local/sbin/vpn-sub invite 'pad' --hours 24 --auto away|Home\nOffice 5G\n", sent)
        // the link isn't kept
        assertTrue(f.platform.prefs.keys().none { "secret" in (f.platform.prefs.string(it) ?: "") })
    }

    @Test fun subscriptionsOff() = fixture { f ->
        f.connector.answers["vpn-sub status"] = ok("SUB\toff\n")
        sheet(f.store, "pad") {
            onNodeWithText("Setup links need subscriptions: the page uses their certificate.").assertExists()
            onNodeWithTag("auto-send").assertIsNotEnabled()
        }
    }

    @Test fun toolsTooOld() = fixture { f ->
        f.platform.prefs.setString("trustedWiFi", "Home")
        f.connector.answers["vpn-sub invite"] = ok("", 1, "vpn-sub: unknown option: --auto")
        sheet(f.store, "pad") {
            onNodeWithTag("auto-send").performScrollTo().performClick(); waitForIdle()
            onNodeWithText(local.vpnsync.model.toolsTooOld("Tokyo")).assertExists()
            onNodeWithTag("auto-send").assertIsEnabled()
        }
    }

    @Test fun theEntryIsOnTheDevicesPage() = Demo().use { d ->
        d.quiet()
        fun entry(device: String, there: Boolean) = runComposeUiTest {
            kotlinx.coroutines.runBlocking { Strings.load() }
            val was = Strings.language
            Strings.language = Strings.Language.English
            try {
                val sheets = Sheets()
                var model: DeviceSheetModel? = null
                setContent {
                    VPNSyncTheme(false) { SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                        val s = LocalSheets.current
                        LaunchedEffect(Unit) { model = openDevice(s, d.store, "Tokyo", device, d.store.live["Tokyo"]!!) }
                    } } }
                }
                waitForIdle()
                repeat(5) { d.advance(1_000); waitForIdle() }
                assertTrue(model!!.files.isNotEmpty())
                if (there) {
                    onNodeWithText("Connect Automatically…").performScrollTo().performClick(); waitForIdle()
                    onNodeWithText("Connect Automatically").assertExists()
                } else onNodeWithText("Connect Automatically…").assertDoesNotExist()
            } finally { Strings.language = was }
        }
        entry("alex-iphone", true)
        entry("living-room-tv", false)
    }

    @Test fun pictures() = Demo().use { d ->
        d.quiet()
        fun shot(
            name: String, device: String = "alex-iphone", width: Int = 400, height: Int = 900, dark: Boolean = false, chinese: Boolean = false,
            wifi: String? = "Home\nOffice-5G", prepare: (AutoConnectModel) -> Unit = {},
        ) {
            d.store.prefs.setString("trustedWiFi", wifi)
            val sheets = Sheets()
            val m = AutoConnectModel(d.store, "Tokyo", device, d.store.live["Tokyo"]!!)
            d.run { m.check() }
            prepare(m)
            assertTrue(snapshot("auto-$name", width = width, height = height, dark = dark, chinese = chinese) {
                SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                    LaunchedEffect(Unit) {
                        m.sheet = sheets.show(local.vpnsync.tr("Connect Automatically"), dismissLabel = local.vpnsync.tr(if (m.link == null) "Cancel" else "Done")) { AutoConnectContent(m) }
                    }
                } }
            }.length() > 1000)
        }
        shot("phone")
        shot("phone-dark", dark = true)
        shot("phone-zh", chinese = true)
        shot("narrow-zh-dark", width = 340, dark = true, chinese = true)
        shot("narrow", width = 320, height = 960)
        shot("wide", width = 1100, height = 800)
        shot("wide-dark", width = 1100, height = 800, dark = true)
        shot("wide-zh", width = 1100, height = 800, chinese = true)
        shot("empty-dark", width = 1100, height = 800, dark = true, wifi = null)
        shot("typing", wifi = "Home") { it.typing = "" }
        shot("typing-problem-dark", dark = true, wifi = "Home") { it.typing = "Home" }
        shot("mac-wide", device = "macbook", width = 1100, height = 800) { it.mode = AutoConnect.Mode.always }
        shot("android-phone", device = "pixel-8")
        fun made(code: Boolean): (AutoConnectModel) -> Unit = { m -> m.make(code); d.advance(5_000) }
        shot("ready-qr", prepare = made(true))
        shot("ready-wide-dark", width = 1100, height = 800, dark = true, prepare = made(false))
        shot("ready-qr-zh-dark", width = 1100, height = 800, dark = true, chinese = true, prepare = made(true))
    }
}
