package local.vpnsync.ui.server

import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.store.FakeConnection
import local.vpnsync.store.ServerToolsBundle
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.settings.StoreFixture
import local.vpnsync.ui.snapshot

/** The Set Up This Server sheet: the choices a fresh server starts with, what a tap changes, the install and its end. */
@OptIn(ExperimentalTestApi::class)
class SetUpTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    @AfterTest fun reset() { Strings.language = Strings.Language.System }

    private val probe = "OS=Debian GNU/Linux 12 (bookworm)\nOPENVPN=none\nWIREGUARD=none\nREALITY=none\nTOOLS=none\nPKG=apt\nPUBLIC_IP=203.0.113.9\n"
    private val status = "SNAPSHOT\t1\nPORT\topenvpn\tudp\t1194\nPORT\twireguard\tudp\t443\nPORT\treality\ttcp\t443\nPORT\tssh\ttcp\t22\nEND\n"

    /** As a sheet shows it: in a column that scrolls. */
    @androidx.compose.runtime.Composable
    private fun Scrolled(m: SetUpModel) = SheetHost {
        androidx.compose.foundation.layout.Column(androidx.compose.ui.Modifier.verticalScroll(androidx.compose.foundation.rememberScrollState())) { SetUpContent(m) }
    }

    private fun fixture(probeText: String = probe): Pair<StoreFixture, SetUpModel> {
        val fx = StoreFixture()
        runBlocking { fx.store.importExported(listOf(exported("Tokyo"))) }
        fx.store.live["Tokyo"]!!.stop()
        fx.connector.answers["bash -s"] = ok(probeText)
        fx.connector.answers["vpn-status"] = ok(status)
        return Pair(fx, SetUpModel(fx.store, "Tokyo"))
    }

    @Test fun aFreshServerStartsWithTheMacsChoices() = runComposeUiTest {
        val (fx, m) = fixture()
        m.check()
        assertEquals(SetUpModel.Phase.Ready, m.phase)
        setContent { Scrolled(m) }
        onNodeWithText("Debian GNU/Linux 12 (bookworm)").assertExists()
        onNodeWithText("Install OpenVPN").assertExists()
        onNodeWithText("Install WireGuard").assertExists()
        onNodeWithText("Also install VLESS + Reality").assertExists()
        onNodeWithTag("openvpn-port").assertExists()
        assertEquals("udp" to "1194", m.choices.openvpnProto to m.choices.openvpnPort)
        assertEquals("443", m.choices.wireguardPort)
        assertTrue(m.choices.reality)
        onNodeWithText("Install").assertIsEnabled()
        // Reality unticked: OpenVPN goes to TCP 443
        onNodeWithTag("reality").performScrollTo().performClick()
        waitForIdle()
        assertEquals(false, m.choices.reality)
        assertEquals("tcp" to "443", m.choices.openvpnProto to m.choices.openvpnPort)
        fx.close()
    }

    @Test fun aWrongOrClashingPortIsSaidAndStopsTheInstall() = runComposeUiTest {
        val (fx, m) = fixture()
        m.check()
        setContent { Scrolled(m) }
        onNodeWithTag("wireguard-port").performTextClearance()
        onNodeWithTag("wireguard-port").performTextInput("1194")
        waitForIdle()
        onNodeWithText("OpenVPN (UDP) and WireGuard can't share a UDP port.").assertExists()
        onNodeWithText("Install").assertIsNotEnabled()
        m.install()
        assertEquals(SetUpModel.Phase.Ready, m.phase, "can't be started")
        assertTrue(fx.connector.opened.all { c -> c.runs.none { it.contains("install.sh") } })
        onNodeWithTag("wireguard-port").performTextClearance()
        onNodeWithTag("wireguard-port").performTextInput("70000")
        waitForIdle()
        onNodeWithText("WireGuard port must be 1–65535.").assertExists()
        onNodeWithTag("client").performTextClearance()
        onNodeWithTag("client").performTextInput("bad name")
        onNodeWithTag("wireguard-port").performTextClearance()
        onNodeWithTag("wireguard-port").performTextInput("51820")
        waitForIdle()
        onNodeWithText("First device name: 1–15 letters, numbers, - or _.").assertExists()
        fx.close()
    }

    @Test fun anInstallShowsItsOutputThenWhatMustBeOpen() = runComposeUiTest {
        val (fx, m) = fixture()
        val was = ServerToolsBundle.load
        ServerToolsBundle.load = { "bundle".toByteArray() }
        try {
            m.check()
            val c = runBlocking { fx.store.connection("Tokyo") } as FakeConnection
            setContent { Scrolled(m) }
            c.stream.trySend("==> Installing OpenVPN (udp 1194) with Nyr's openvpn-install")
            onNodeWithText("Install").performScrollTo().performClick()
            waitForIdle()
            assertEquals(SetUpModel.Phase.Installing, m.phase)
            onNodeWithText("Installing… a fresh OpenVPN install takes a few minutes. Keep this window open.").assertExists()
            assertTrue(m.output.contains("==> Installing OpenVPN (udp 1194) with Nyr's openvpn-install"))
            c.stream.trySend("SETUP_OK"); c.stream.close()
            waitForIdle()
            assertEquals(SetUpModel.Phase.Finished, m.phase, m.error ?: "")
            onNodeWithText("Tokyo is ready.").assertExists()
            onNodeWithText("These ports must be open in the server's firewall: UDP 1194, UDP 443, TCP 443.").assertExists()
            onNodeWithText("Its first device, client, is on its page now: open it for the profile and QR code.").assertExists()
            assertTrue(c.runs.any { it.contains("--openvpn-proto udp --openvpn-port 1194 --wireguard-port 443 --reality --reality-port 443") })
        } finally { ServerToolsBundle.load = was; fx.close() }
    }

    @Test fun aServerThatNeedsNoPasswordFreeSudoSaysSo() = runComposeUiTest {
        val (fx, m) = fixture()
        fx.connector.answers["true"] = ok("", 1, "sudo: a password is required\n")
        m.check()
        assertEquals(SetUpModel.Phase.Failed, m.phase)
        setContent { Scrolled(m) }
        onNodeWithText("The SSH user can't run sudo without a password. Use root or a user with passwordless sudo.").assertExists()
        // Check Again looks once more
        fx.connector.answers.remove("true")
        onNodeWithText("Check Again").performScrollTo().performClick()
        waitForIdle()
        assertEquals(SetUpModel.Phase.Ready, m.phase)
        fx.close()
    }

    @Test fun updatingTheToolsAsksNothingAndRunsWithoutTheVPNs() = runComposeUiTest {
        val fx = StoreFixture()
        runBlocking { fx.store.importExported(listOf(exported("Tokyo"))) }
        fx.store.live["Tokyo"]!!.stop()
        fx.connector.answers["vpn-status"] = ok(status)
        val m = SetUpModel(fx.store, "Tokyo", toolsOnly = true)
        val was = ServerToolsBundle.load
        ServerToolsBundle.load = { "bundle".toByteArray() }
        try {
            val c = runBlocking { fx.store.connection("Tokyo") } as FakeConnection
            c.stream.close()
            setContent { Scrolled(m) }
            onNodeWithText("Update Tools").performScrollTo().performClick()
            waitForIdle()
            assertEquals(SetUpModel.Phase.Finished, m.phase, m.error ?: "")
            assertTrue(c.runs.any { it.contains("install.sh --no-openvpn --no-wireguard 2>&1") })
        } finally { ServerToolsBundle.load = was; fx.close() }
    }

    /** Pictures: look at build/snapshots/setup-*.png. */
    @Test fun pictures() {
        val (fx, m) = fixture()
        m.check()
        for ((name, dark, zh) in listOf(Triple("setup-choose", false, false), Triple("setup-choose-dark-zh", true, true))) {
            assertTrue(snapshot(name, height = 1500, dark = dark, chinese = zh) { SheetHost { SetUpContent(m) } }.length() > 1000)
        }
        m.output += listOf("Installing on Tokyo", "Uploading the tools", "==> Installing helper packages (expect, qrencode, python3, vnstat)")
        m.phase = SetUpModel.Phase.Installing
        assertTrue(snapshot("setup-installing") { SheetHost { SetUpContent(m) } }.length() > 1000)
        m.outcome = local.vpnsync.store.SetupOutcome(
            listOf(local.vpnsync.model.ServerPort("openvpn", "udp", 1194), local.vpnsync.model.ServerPort("wireguard", "udp", 443)),
            listOf("UDP 1194 is open in the Hetzner firewall.", "UDP 443 is already allowed in the Hetzner firewall."))
        m.phase = SetUpModel.Phase.Finished
        assertTrue(snapshot("setup-finished", height = 900) { SheetHost { SetUpContent(m) } }.length() > 1000)
        m.error = "The connection to Tokyo was lost. It may still be setting up: wait a few minutes, then Check Again. Setup keeps what is already there."
        m.phase = SetUpModel.Phase.Failed
        assertTrue(snapshot("setup-failed-zh", height = 900, chinese = true) { SheetHost { SetUpContent(m) } }.length() > 1000)
        fx.close()
    }
}
