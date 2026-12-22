package local.vpnsync.ui.server

// Set Up This Server (InstallPanel in app/ServerViews.swift): look at what the server has, choose what to put on it,
// install, watch the output, and see which ports must be open. Update Server Tools is the same sheet without the
// choices. The work is in StoreSetup.kt; this holds what the sheet shows and does, so a test can drive it without a screen.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import local.vpnsync.model.ServerPort
import local.vpnsync.model.SetupChoices
import local.vpnsync.model.SetupCommand
import local.vpnsync.model.SetupProbe
import local.vpnsync.store.ServerLive
import local.vpnsync.store.SetupOutcome
import local.vpnsync.store.SetupRun
import local.vpnsync.store.Store
import local.vpnsync.store.probeServer
import local.vpnsync.store.provider
import local.vpnsync.store.providerLabel
import local.vpnsync.store.resumeSetUp
import local.vpnsync.store.said
import local.vpnsync.store.spoken
import local.vpnsync.store.startSetUp
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.Switch
import local.vpnsync.ui.palette
import local.vpnsync.ui.segmentColors
import local.vpnsync.ui.settings.ErrorLine
import local.vpnsync.ui.settings.PrimaryButton

/**
 * What the sheet holds and does. [toolsOnly] is Update Server Tools: nothing is looked at or chosen, the installer is
 * run with --no-openvpn --no-wireguard, as `vpn-sync update NAME tools` does. The run itself is the store's
 * ([SetupRun]): it goes on when the sheet is closed, and a sheet opened meanwhile shows it instead of starting another.
 */
internal class SetUpModel(val store: Store, val name: String, toolsOnly: Boolean = false, private val scope: CoroutineScope = store.scope) {
    enum class Phase { Probing, Ready, Installing, Finished, Failed }

    /** The run this sheet shows: the server's that is going, or one that ended and wasn't seen yet. */
    var run by mutableStateOf(store.setups[name]?.takeIf { it.active || !it.seen })
    private var own by mutableStateOf(if (toolsOnly) Phase.Ready else Phase.Probing)
    private val asked = toolsOnly
    var probe by mutableStateOf<SetupProbe?>(null)
    var choices by mutableStateOf(SetupChoices())
    private var probeError by mutableStateOf<String?>(null)

    val toolsOnly: Boolean get() = run?.toolsOnly ?: asked
    val phase: Phase get() = when (run?.phase) {
        null -> own
        SetupRun.Phase.Running, SetupRun.Phase.Reconnecting -> Phase.Installing
        SetupRun.Phase.Finished -> Phase.Finished
        SetupRun.Phase.Failed -> Phase.Failed
    }
    val error: String? get() = run?.error ?: probeError
    /** The installer's output, as it comes (and what this app says between). */
    val output: List<String> get() = run?.output ?: emptyList()
    val outcome: SetupOutcome? get() = run?.outcome
    /** The connection went and it is being made again; the installer goes on meanwhile. */
    val reconnecting: Boolean get() = run?.phase == SetupRun.Phase.Reconnecting

    val problem: String? get() = probe?.let { choices.problem(it) }
    val unsupported: Boolean get() = probe?.let { !it.supported } ?: false
    val canInstall: Boolean get() = phase == Phase.Ready && (toolsOnly || (probe != null && problem == null && !unsupported))
    /** Whether the first device is made (OpenVPN or WireGuard is installed). */
    val makesDevice: Boolean get() = run?.let { it.client != null } ?: probe?.let { choices.installsVPN(it) } ?: false
    /** The first device's name. */
    val client: String get() = run?.client ?: choices.client

    /** Looks at the server; on a server without a password for sudo, or that doesn't answer, says so. */
    fun check() {
        if (run?.active == true) return
        run = null
        if (asked) { own = Phase.Ready; return }
        own = Phase.Probing; probeError = null
        scope.launch {
            try {
                val p = store.probeServer(name)
                probe = p
                choices = SetupChoices.defaults(p)
                own = Phase.Ready
            } catch (e: CancellationException) { throw e } catch (e: Exception) { probeError = said(e); own = Phase.Failed }
        }
    }

    fun choose(change: (SetupChoices) -> SetupChoices) { choices = change(choices) }

    /** The Reality tick: OpenVPN moves out of its way (or back). */
    fun tickReality(on: Boolean) { choices = choices.copy(reality = on).placed(probe ?: return) }

    fun install() {
        if (!canInstall) return
        val p = probe
        val args = if (toolsOnly) SetupCommand.toolsOnly else choices.arguments(p ?: return)
        val client = if (!toolsOnly && p != null && choices.installsVPN(p)) choices.client else null
        run = store.startSetUp(name, args, client)
    }

    /**
     * After a failure: follow the run again when its end isn't known yet (it gave up waiting for the server); else look
     * again (a setup that was cut off keeps what it did), or run the update again.
     */
    fun again() {
        run?.let { r -> if (!r.active) { r.seen = true; if (store.setups[name] === r) store.setups.remove(name) } }
        store.resumeSetUp(name)?.let { run = it; return }
        check()
    }

    /** The ports that must be open: the server's own list once it is installed, else what the choices make. */
    val ports: List<ServerPort> get() = outcome?.ports?.takeIf { it.isNotEmpty() } ?: probe?.let { choices.ports(it) } ?: emptyList()
}

/**
 * Opens Set Up This Server (or, with [toolsOnly], Update Server Tools) for a saved server. A setup going on the server
 * (or one this device followed before it was ended) is shown instead of starting another.
 * [onStartOver]: only for a server that was just added: after a failure, back to its details.
 */
fun openSetUp(sheets: Sheets, store: Store, name: String, toolsOnly: Boolean = false, onStartOver: (() -> Unit)? = null) {
    val model = SetUpModel(store, name, toolsOnly)
    store.resumeSetUp(name)?.let { model.run = it }
    if (model.run == null && !toolsOnly) model.check()
    var me: Sheet? = null
    me = sheets.show(if (model.toolsOnly) tr("Update the Server Tools") else tr("Set Up %@", name), dismissLabel = tr("Close")) {
        SetUpContent(model, onStartOver?.let { back -> { sheets.close(me); back() } })
    }
}

@Composable
internal fun SetUpContent(m: SetUpModel, onStartOver: (() -> Unit)? = null) {
    // while a sheet shows the run, its end is said here and not in a toast
    val r = m.run
    DisposableEffect(r) {
        r?.let { it.watching += 1 }
        onDispose { r?.let { it.watching -= 1 } }
    }
    LaunchedEffect(r, r?.active) { if (r != null && !r.active) r.seen = true }
    Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        when (m.phase) {
            SetUpModel.Phase.Probing -> {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Text(tr("Checking what's installed on %@…", m.name))
                }
            }
            SetUpModel.Phase.Ready -> if (m.toolsOnly) UpdateStep(m) else ChooseStep(m)
            SetUpModel.Phase.Installing -> {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Text(if (m.makesDevice) tr("Installing… a fresh OpenVPN install takes a few minutes.") else tr("Setting up…"))
                }
                Text(
                    if (m.reconnecting) tr("The connection to %@ was lost. The installer goes on there by itself; connecting again…", m.name)
                    else tr("The installer runs on the server by itself: closing this, leaving the app or a lost connection doesn't stop it."),
                    Modifier.testTag("setup-note"), style = MaterialTheme.typography.bodySmall,
                    color = if (m.reconnecting) palette.warning else MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Output(m, 260)
            }
            SetUpModel.Phase.Finished -> FinishedStep(m)
            SetUpModel.Phase.Failed -> {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LucideIcon("octagon-x", size = 18.dp, tint = palette.danger)
                    Text(tr("Setup didn't finish."), fontWeight = FontWeight.SemiBold, color = palette.danger)
                }
                m.error?.let { Text(it, Modifier.testTag("setup-error"), style = MaterialTheme.typography.bodyMedium) }
                if (m.output.isNotEmpty()) Output(m, 200)
                PrimaryButton(tr("Check Again"), enabled = true) { m.again() }
                if (onStartOver != null) TextButton(onStartOver, Modifier.fillMaxWidth()) { Text(tr("Change Details…")) }
            }
        }
    }
}

@Composable
private fun UpdateStep(m: SetUpModel) {
    Text(tr("Updating the server tools puts this app's version of VPN Sync's tools on %@. The VPNs and their devices stay as they are.", m.name),
        style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    PortsHint(m)
    PrimaryButton(tr("Update Tools"), enabled = m.canInstall) { m.install() }
}

@Composable
private fun ChooseStep(m: SetUpModel) {
    val p = m.probe ?: return
    val c = m.choices
    Card(padding = 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Facts(tr("System"), p.os ?: tr("unknown"))
            Facts(tr("OpenVPN"), p.openvpn?.let { tr("installed (%@), devices kept", it.text) } ?: tr("not installed"))
            Facts(tr("WireGuard"), p.wireguard?.let { tr("installed (%@), devices kept", it.text) } ?: tr("not installed"))
            Facts(tr("VLESS + Reality"), p.reality?.let { tr("installed (%@), will be kept", it.text) } ?: tr("not installed"))
            Facts(tr("Server tools"), if (p.tools) tr("installed (will be updated)") else tr("will be installed"))
        }
    }
    if (!p.supported) Text(tr("This system isn't supported (needs apt or dnf)."), color = palette.danger)
    if (!p.hasOpenVPN || !p.hasWireGuard) {
        Card(padding = 14.dp) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (!p.hasOpenVPN) {
                    Check(tr("Install OpenVPN"), c.openvpn, "openvpn") { on -> m.choose { it.copy(openvpn = on) } }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Proto(c.openvpnProto, c.openvpn) { proto -> m.choose { it.copy(openvpnProto = proto) } }
                        PortField(c.openvpnPort, c.openvpn, "openvpn-port") { t -> m.choose { it.copy(openvpnPort = t) } }
                    }
                }
                if (!p.hasWireGuard) {
                    Check(tr("Install WireGuard"), c.wireguard, "wireguard") { on -> m.choose { it.copy(wireguard = on) } }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(tr("UDP port"), color = MaterialTheme.colorScheme.onSurfaceVariant)
                        PortField(c.wireguardPort, c.wireguard, "wireguard-port") { t -> m.choose { it.copy(wireguardPort = t) } }
                    }
                }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(tr("DNS for devices"), Modifier.weight(1f))
                    DnsMenu(c.dns) { n -> m.choose { it.copy(dns = n, dnsChosen = true) } }
                }
                OutlinedTextField(
                    c.client, { t -> m.choose { it.copy(client = t.trim().take(15)) } }, Modifier.fillMaxWidth().testTag("client"),
                    label = { Text(tr("First device name")) }, placeholder = { Text("client") }, singleLine = true,
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
                )
                PortsHint(m)
            }
        }
    }
    if (p.hasOpenVPN && p.hasWireGuard) {
        Text(if (p.tools) tr("Everything is installed. Running setup again updates the server tools and keeps all VPN settings and devices.")
             else tr("Both VPNs are installed. Setup adds the server tools and keeps all VPN settings and devices."),
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    if (!p.hasReality) {
        Card(padding = 14.dp) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Check(tr("Also install VLESS + Reality"), c.reality, "reality") { on -> m.tickReality(on) }
                if (c.reality) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(tr("TCP"), color = MaterialTheme.colorScheme.onSurfaceVariant)
                        PortField(c.realityPort, true, "reality-port") { t -> m.choose { it.copy(realityPort = t) } }
                    }
                }
                Text(tr("Looks like a visit to an ordinary HTTPS site, which makes it hard to block. Uses Xray; every device gets a vless:// link and QR code for V2Box, Streisand, FoXray or Shadowrocket. It belongs on TCP 443: on another port a server is blocked much more easily."),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    m.problem?.let { Text(it, Modifier.testTag("setup-problem"), color = palette.danger) }
    PrimaryButton(
        if (c.installsAnything(p)) tr("Install") else if (p.tools) tr("Update Tools") else tr("Set Up"), enabled = m.canInstall,
    ) { m.install() }
}

@Composable
private fun FinishedStep(m: SetUpModel) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        LucideIcon("circle-check", size = 18.dp, tint = palette.online)
        Text(tr("%@ is ready.", m.name), Modifier.testTag("setup-ready"), fontWeight = FontWeight.SemiBold, color = palette.online)
    }
    val ports = m.ports
    if (ports.isNotEmpty()) {
        Text(tr("These ports must be open in the server's firewall: %@.", ports.spoken()), Modifier.testTag("setup-ports"), style = MaterialTheme.typography.bodyMedium)
    }
    for (n in m.outcome?.notes.orEmpty()) Text(n, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    if (m.makesDevice) Text(tr("Its first device, %@, is on its page now: open it for the profile and QR code.", m.client), style = MaterialTheme.typography.bodyMedium)
    Output(m, 160)
}

@Composable
private fun PortsHint(m: SetUpModel) {
    val label = m.store.provider(m.name)?.let { m.store.providerLabel(m.name) }
    Text(
        if (label != null) tr("WireGuard is the fastest. OpenVPN gets through most networks on TCP 443, as long as Reality doesn't need that port. VPN Sync opens the ports in the %@ firewall (the key or token needs the port permissions; Settings → Cloud).", label)
        else tr("WireGuard is the fastest. OpenVPN gets through most networks on TCP 443, as long as Reality doesn't need that port. Open the same ports in the server's firewall."),
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
private fun Facts(title: String, value: String) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(title, Modifier.weight(0.38f), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
        Text(value, Modifier.weight(0.62f), style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun Check(label: String, on: Boolean, tag: String, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        Switch(on, onChange, Modifier.testTag(tag))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Proto(proto: String, enabled: Boolean, onPick: (String) -> Unit) {
    SingleChoiceSegmentedButtonRow {
        listOf("tcp" to "TCP", "udp" to "UDP").forEachIndexed { i, (v, label) ->
            SegmentedButton(proto == v, { onPick(v) }, SegmentedButtonDefaults.itemShape(i, 2), enabled = enabled, icon = {}, colors = segmentColors(),
                modifier = Modifier.testTag("openvpn-$v")) { Text(label) }
        }
    }
}

@Composable
private fun RowScope.PortField(value: String, enabled: Boolean, tag: String, onChange: (String) -> Unit) {
    OutlinedTextField(
        value, { onChange(it.filter(Char::isDigit).take(5)) }, Modifier.weight(1f).testTag(tag), enabled = enabled,
        label = { Text(tr("Port")) }, placeholder = { Text("443") }, singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
    )
}

@Composable
private fun DnsMenu(dns: Int, onPick: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        OutlinedButton({ open = true }, Modifier.testTag("dns")) { Text(SetupChoices.dnsChoices.firstOrNull { it.first == dns }?.second ?: "") }
        Menu(open, { open = false }) {
            for ((n, label) in SetupChoices.dnsChoices) DropdownMenuItem(text = { Text(label) }, onClick = { open = false; onPick(n) })
        }
    }
}

/** The installer's output as it comes, in a box that stays at the end. */
@Composable
private fun Output(m: SetUpModel, height: Int) {
    val scroll = rememberScrollState()
    LaunchedEffect(m.output.size) { scroll.scrollTo(scroll.maxValue) }
    Card(padding = 10.dp) {
        SelectionContainer {
            Column(Modifier.fillMaxWidth().heightIn(max = height.dp).verticalScroll(scroll).testTag("setup-output")) {
                Text(m.output.joinToString("\n").ifEmpty { " " }, fontFamily = FontFamily.Monospace, fontSize = 12.sp, lineHeight = 16.sp)
            }
        }
    }
}

/** The server's page says a setup is going on it (or how one ended), or that its tools aren't there, and where to set them up. */
@Composable
internal fun SetUpCard(store: Store, name: String, live: ServerLive, onSetUp: () -> Unit) {
    val run = store.setups[name]
    if (run != null && (run.active || !run.seen)) {
        InfoCard {
            CardTitle("wrench.and.screwdriver", if (run.toolsOnly) tr("Update the Server Tools") else tr("Set Up %@", name),
                tint = if (run.phase == SetupRun.Phase.Failed) palette.danger else palette.warning)
            Text(when (run.phase) {
                SetupRun.Phase.Running, SetupRun.Phase.Reconnecting -> tr("The installer is running on %@. It goes on by itself while this app is closed.", name)
                SetupRun.Phase.Finished -> tr("%@ is ready.", name)
                SetupRun.Phase.Failed -> tr("Setting up %@ didn't finish.", name)
            }, fontSize = 13.sp, color = secondaryColor)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) { SmallButton(tr("Show…"), prominent = true, onClick = onSetUp) }
        }
        return
    }
    if (!live.toolsMissing) return
    InfoCard {
        CardTitle("wrench.and.screwdriver", tr("Set Up This Server"), tint = palette.warning)
        Text(tr("%@ doesn't have VPN Sync's server tools yet. This app can put them on it and set up OpenVPN, WireGuard and Reality.", name), fontSize = 13.sp, color = secondaryColor)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) { SmallButton(tr("Set Up…"), prominent = true, onClick = onSetUp) }
    }
}
