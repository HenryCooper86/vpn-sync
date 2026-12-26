package local.vpnsync.ui.server

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.graphics.toAwtImage
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.DemoAnswers
import local.vpnsync.model.DemoData
import local.vpnsync.model.ServerDisguise
import local.vpnsync.store.ServerCare
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.snapshot

/** Stronger Disguise on the sample servers: picking, asking first, sending the profile, its other states, pictures. */
@OptIn(ExperimentalTestApi::class)
class DisguiseSheetTest {
    private fun Demo.quiet() { store.live.values.forEach { it.stop() }; advance(1_000) }

    private fun sheet(d: Demo, care: ServerCare, sheets: Sheets, wide: Boolean = false, server: String = "Tokyo", body: ComposeUiTest.() -> Unit) = runComposeUiTest {
        kotlinx.coroutines.runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = Strings.Language.English
        try {
            setContent {
                VPNSyncTheme(false) {
                    androidx.compose.runtime.CompositionLocalProvider(androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(if (wide) 1f else 2f)) {
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            val s = LocalSheets.current
                            LaunchedEffect(Unit) { openDisguise(s, d.store, server, care, d.store.live[server]!!) }
                        } }
                    }
                }
            }
            waitForIdle()
            settle(d)
            body()
        } finally { Strings.language = was }
    }

    private fun ComposeUiTest.settle(d: Demo) { d.advance(2_000); waitForIdle() }
    private fun ComposeUiTest.tap(tag: String, d: Demo) { onNodeWithTag(tag).performScrollTo().performClick(); settle(d) }

    @Test fun aPhonePicksAndAsksBeforeGoingBack() = Demo(os = "android").use { d ->
        d.quiet()
        val care = ServerCare()
        val sheets = Sheets()
        val names = DemoData.server("Tokyo")!!.devices.map { it.name }
        sheet(d, care, sheets) {
            onNodeWithText("2 of ${names.size} devices use the stronger one").assertExists()
            onNodeWithText("Send the new profile to finish").assertExists()
            onNodeWithText("Send New Profile").assertExists()
            onNodeWithText("A newer disguise is out").assertDoesNotExist()
            onNodeWithTag("disguise-${names[0]}-stronger").assertIsSelected()
            // one that has connected with it asks first
            tap("disguise-${names[0]}-standard", d)
            assertEquals("Back to the standard one?", sheets.asking?.title)
            sheets.asking = null
            assertEquals(2, care.disguise?.stronger)
            // one that never did goes back at once
            tap("disguise-${names[1]}-standard", d)
            assertEquals(1, care.disguise?.stronger)
            onNodeWithText("Send New Profile").assertDoesNotExist()
            tap("disguise-${names[1]}-stronger", d)
            tap("disguise-${names[2]}-stronger", d)
            onNodeWithText("Send New Profiles").performScrollTo().performClick()
            settle(d)
            onNodeWithTag("disguise-send").assertExists()
        }
    }

    @Test fun anOldOneIsRenewedAfterAsking() {
        for (wide in listOf(false, true)) Demo(os = if (wide) "linux" else "android").use { d ->
            d.quiet()
            DemoAnswers.disguiseOld = true
            val care = ServerCare()
            val sheets = Sheets()
            sheet(d, care, sheets, wide = wide) {
                onNodeWithText("A newer disguise is out").assertExists()
                onNodeWithText("Renew the Disguise").performClick()
                settle(d)
                assertEquals("Renew the disguise on Tokyo?", sheets.asking?.title)
                assertEquals("The devices on it need their new profile. Until they have it, their standard one keeps working.", sheets.asking?.message)
                assertEquals(true, care.disguise?.old)          // (nothing yet)
                val go = sheets.asking!!.run
                sheets.asking = null
                go()
                settle(d)
                assertEquals(false, care.disguise?.old)
                onNodeWithText("A newer disguise is out").assertDoesNotExist()
            }
        }
    }

    @Test fun sendingOpensTheSetupLink() = Demo(os = "linux").use { d ->
        d.quiet()
        val care = ServerCare()
        val sheets = Sheets()
        sheet(d, care, sheets, wide = true) {
            tap("disguise-send", d)
            assertEquals(2, sheets.stack.size)
            onNodeWithText("Make Setup Link").assertExists()
        }
    }

    @Test fun noAmneziaAndOldTools() = Demo(os = "android").use { d ->
        d.quiet()
        DemoAnswers.disguiseMissing = true
        val sheets = Sheets()
        sheet(d, ServerCare(), sheets) {
            onNodeWithText("Install it on Tokyo first.", substring = true).assertExists()
            onNodeWithText("Add it in VPN Sync on the Mac.").assertExists()
            DemoAnswers.disguiseMissing = false
            onNodeWithText("Try Again").performClick()
            settle(d)
            onNodeWithText("Harder for a network to recognise and block.").assertExists()
        }
        val old = Sheets()
        sheet(d, ServerCare(), old, server = DemoAnswers.oldTools) {
            onNodeWithText("tools are too old", substring = true).assertExists()
            onNodeWithText("Set Up…").performClick()
            settle(d)
            onNodeWithText("Update the Server Tools").assertExists()
        }
    }

    @Test fun pictures() {
        for (chinese in listOf(false, true)) for (wide in listOf(false, true)) Demo(os = if (wide) "linux" else "android").use { d ->
            d.quiet()
            val sfx = if (chinese) "-zh" else ""
            val live = d.store.live["Tokyo"]!!
            fun shots(state: String, missing: Boolean = false, old: Boolean = false, height: Int = 844, set: (ServerCare) -> Unit = {}) {
                for (dark in listOf(true, false)) {
                    DemoAnswers.reset()
                    DemoAnswers.disguiseMissing = missing
                    DemoAnswers.disguiseOld = old
                    val care = ServerCare()
                    kotlinx.coroutines.runBlocking { Strings.load() }
                    val was = Strings.language
                    Strings.language = if (chinese) Strings.Language.Chinese else Strings.Language.English
                    try { d.run { care.loadDisguise("Tokyo", d.store) }; set(care) } finally { Strings.language = was }
                    val name = "disguise-$state-${if (wide) "wide" else "phone"}-${if (dark) "dark" else "light"}$sfx"
                    assertTrue(snapshot(name, width = if (wide) 1100 else 390, height = if (wide) 800 else height, dark = dark, chinese = chinese) {
                        val sheets = androidx.compose.runtime.remember { Sheets() }
                        SheetHost(sheets) { Box(Modifier.fillMaxSize()) {
                            LaunchedEffect(Unit) { sheets.show(local.vpnsync.tr("Stronger Disguise")) { DisguiseContent(d.store, "Tokyo", care, live) } }
                        } }
                    }.length() > 1000)
                }
            }
            shots("list")
            if (!wide) shots("whole", height = 1400)          // (to the end of the page: Send New Profile and the words under it)
            shots("changing") { care ->
                // the change is on its way: its spinner, and the others wait (the sample answers at once, so it's set here)
                care.disguiseBusy = care.disguise!!.devices[2].name
            }
            shots("missing", missing = true)
            shots("old", old = true)
        }
    }

    /** The two places the stronger disguise shows outside its own sheet: sending the new profile, and the device's page. */
    @Test fun sendingAndTheDevicesPage() {
        for (chinese in listOf(false, true)) Demo(os = "android").use { d ->
            d.quiet()
            val name = DemoData.server("Tokyo")!!.devices[1].name
            fun show(picture: String, open: (Sheets) -> Unit, check: ComposeUiTest.() -> Unit) = runComposeUiTest {
                kotlinx.coroutines.runBlocking { Strings.load() }
                val was = Strings.language
                Strings.language = if (chinese) Strings.Language.Chinese else Strings.Language.English
                try {
                    val sheets = Sheets()
                    setContent {
                        VPNSyncTheme(true) {
                            androidx.compose.runtime.CompositionLocalProvider(androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(1f)) {
                                SheetHost(sheets) { Box(Modifier.fillMaxSize()) { LaunchedEffect(Unit) { open(sheets) } } }
                            }
                        }
                    }
                    waitForIdle()
                    repeat(3) { settle(d) }
                    check()
                    val file = java.io.File("build/snapshots/$picture${if (chinese) "-zh" else ""}.png")
                    javax.imageio.ImageIO.write(onAllNodes(isRoot()).onLast().captureToImage().toAwtImage(), "png", file)
                } finally { Strings.language = was }
            }
            show("disguise-send", { local.vpnsync.ui.devices.openSendProfile(it, d.store, "Tokyo", name, name) }) {
                onNodeWithText(if (chinese) "生成设置链接" else "Make Setup Link", substring = true).assertExists()
            }
            show("disguise-device", { local.vpnsync.ui.devices.openDevice(it, d.store, "Tokyo", name, d.store.live["Tokyo"]!!) }) {
                onNodeWithText(local.vpnsync.tr("Needs %@ or later", ServerDisguise.app)).performScrollTo().assertExists()
            }
        }
    }

    @Test fun theCodeSaysWhichAppReadsIt() {
        kotlinx.coroutines.runBlocking { Strings.load() }
        val was = Strings.language
        Strings.language = Strings.Language.English
        try {
            val standard = "[Interface]\nPrivateKey = x\nJc = 4\nS1 = 1\nH1 = 5\n"
            assertEquals("Scan with the AmneziaWG app", local.vpnsync.ui.devices.qrHeadline(standard))
            assertEquals("Scan with AmneziaVPN 5.0.1.5 or AmneziaWG 3.1 or later", local.vpnsync.ui.devices.qrHeadline(standard + "S3 = 24\n"))
        } finally { Strings.language = was }
    }
}
