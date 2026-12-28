package local.vpnsync.ui.devices

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.toAwtImage
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import com.google.zxing.BinaryBitmap
import com.google.zxing.MultiFormatReader
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import kotlinx.coroutines.test.resetMain
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalNav
import local.vpnsync.ui.LocalStore
import local.vpnsync.ui.Nav
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme

@OptIn(ExperimentalTestApi::class)
class DevicesBehaviourTest {
    private fun decode(text: String): String {
        val img = qrBitmap(text)!!.toAwtImage()
        return MultiFormatReader().decode(BinaryBitmap(HybridBinarizer(RGBLuminanceSource(img.width, img.height, img.getRGB(0, 0, img.width, img.height, null, 0, img.width))))).text
    }

    @Test fun theQRCodeReadsBack() {
        val wg = "[Interface]\nPrivateKey = aGVsbG8gd29ybGQgdGhpcyBpcyBhIGtleSBvZiBzb3J0cyE=\nAddress = 10.7.0.2/32\nDNS = 1.1.1.1\n\n[Peer]\nPublicKey = c29tZSBwdWJsaWMga2V5IGhlcmUgZm9yIHRoZSBzZXJ2ZXI=\nEndpoint = 198.51.100.24:51820\nAllowedIPs = 0.0.0.0/0, ::/0\nPersistentKeepalive = 25\n"
        assertEquals(wg, decode(wg))
        val link = "https://198.51.100.24:8443/p/" + "A".repeat(43)
        assertEquals(link, decode(link))
        assertEquals("Scan with the device's camera", qrHeadline(link))
    }

    /** The compose test must not wait for the demo's endless virtual time: the demo's dispatcher stops being Main. */
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private fun ui(block: androidx.compose.ui.test.ComposeUiTest.() -> Unit) {
        kotlinx.coroutines.Dispatchers.resetMain()
        runComposeUiTest(block = block)
    }

    private fun sheetOf(d: Demo, device: String): Pair<Sheets, DeviceSheetModel> {
        val sheets = Sheets()
        val m = openDevice(sheets, d.store, "Tokyo", device, d.store.live["Tokyo"]!!)
        d.run { m.loadAll() }
        return sheets to m
    }

    @Test fun removeAsksFirst() = Demo().use { d ->
        val (sheets, _) = sheetOf(d, "pixel-8")
        ui {
            setContent {
                Strings.language = Strings.Language.English
                VPNSyncTheme(false) { CompositionLocalProvider(LocalStore provides d.store, LocalNav provides Nav()) { SheetHost(sheets) {} } }
            }
            onNodeWithText("Remove Device…").performScrollTo().performClick()
            waitForIdle()
            // asked first: the question is up, and nothing is removed yet
            onNodeWithText("Remove pixel-8?").assertExists()
            assertTrue(d.store.live["Tokyo"]!!.allDevices.any { it.name == "pixel-8" })
            onAllNodesWithText("Cancel").onFirst().performClick()
            waitForIdle()
            assertTrue(d.store.live["Tokyo"]!!.allDevices.any { it.name == "pixel-8" })
        }
    }

    @Test fun pauseGoesThroughTheStore() = Demo().use { d ->
        val (sheets, _) = sheetOf(d, "pixel-8")
        ui {
            setContent { VPNSyncTheme(false) { CompositionLocalProvider(LocalStore provides d.store, LocalNav provides Nav()) { SheetHost(sheets) {} } } }
            onNodeWithText("Pause Internet").performScrollTo()     // below the places it's in use from
            mainClock.autoAdvance = false      // the busy bar never stops moving
            onNodeWithText("Pause Internet").performClick()
            d.advance(3_000)
            mainClock.advanceTimeBy(100)
            assertEquals("pixel-8 is paused: connected, but no internet.", d.store.toast)
        }
    }

    @Test fun limitSheetKnowsWhenItCanSave() = Demo().use { d ->
        val m = LimitModel(Sheets(), d.store, "Tokyo", UsageTarget.Device("pixel-8"), d.store.live["Tokyo"]!!)
        assertTrue(!m.canSave)            // nothing switched on
        m.monthlyOn = true
        assertTrue(m.canSave)
        m.monthlyValue = "abc"
        assertTrue(!m.canSave)
    }
}
