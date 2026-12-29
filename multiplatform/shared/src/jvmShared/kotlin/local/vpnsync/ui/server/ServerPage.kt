package local.vpnsync.ui.server

// One server's page (ServerView.swift): the header, the stopped banner, the VPNs' buttons, what this network cuts,
// upkeep, Check Profiles, the ports and their dots, the allowance, server health, the speed test, then
// Devices · Traffic · Activity. A phone shows a back arrow; the wide window's detail pane doesn't, and keeps its
// content to 820 dp like the iPad.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ProvideTextStyle
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import local.vpnsync.model.ServiceAction
import local.vpnsync.model.shellQuoted
import local.vpnsync.platform.Platforms
import local.vpnsync.store.ServerCare
import local.vpnsync.store.ServerExtras
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.canPower
import local.vpnsync.store.power
import local.vpnsync.store.refreshAllowance
import local.vpnsync.store.refreshInstance
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LocalWindowKeys
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.DevicesTab
import local.vpnsync.ui.devices.openAddDevice
import local.vpnsync.ui.devices.openGuestPass
import local.vpnsync.ui.devices.openNotice
import local.vpnsync.ui.devices.openPeople
import local.vpnsync.ui.palette
import local.vpnsync.ui.segmentColors
import local.vpnsync.ui.traffic.ActivityTab
import local.vpnsync.ui.traffic.TrafficTab
import local.vpnsync.ui.traffic.activityCount
import local.vpnsync.ui.traffic.openServerReport

internal enum class ServerTab { Devices, Traffic, Activity }

/**
 * One server's page. `onBack` shows a back arrow on a phone; null in the wide window's detail pane.
 */
@Composable
fun ServerPage(store: Store, name: String, live: ServerLive, onBack: (() -> Unit)?) {
    ServerPage(store, name, live, onBack, remember(name) { ServerExtras() })
}

/** [ServerPage] with the page's [ServerExtras] given (the tests give a loaded one). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ServerPage(store: Store, name: String, live: ServerLive, onBack: (() -> Unit)?, extras: ServerExtras, care: ServerCare = remember(name) { ServerCare() }) {
    val sheets = LocalSheets.current
    val busy = remember(name) { mutableStateOf<String?>(null) }
    var tab by remember(name) { mutableStateOf(ServerTab.Devices) }
    val actions = remember(name) { ServerActions(store, name, live, busy) }
    val desktop = Platforms.isSet && Platforms.current.os != "android"

    ServerLoads(store, name, live, extras, care, actions)
    // Ctrl+R/N/1/2/3 on a computer, taken at the root (see WindowKeys). Not with a sheet or a question open, and not with
    // Alt: Windows reports AltGr as Ctrl+Alt, and AltGr+N or +1 types a letter on some keyboards.
    val windowKeys = LocalWindowKeys.current
    DisposableEffect(desktop, name) {
        if (!desktop) return@DisposableEffect onDispose { }
        val mine: (KeyEvent) -> Boolean = { e ->
            if (e.type != KeyEventType.KeyDown || !e.isCtrlPressed || e.isAltPressed || e.isMetaPressed || sheets.open || sheets.asking != null) false
            else when (e.key) {
                Key.R -> { actions.runCheck(); store.scope.launch { live.checkReach() }; true }
                Key.N -> { openAddDevice(sheets, store, name, live); true }
                Key.One -> { tab = ServerTab.Devices; true }
                Key.Two -> { tab = ServerTab.Traffic; true }
                Key.Three -> { tab = ServerTab.Activity; true }
                else -> false
            }
        }
        windowKeys.handler = mine
        onDispose { if (windowKeys.handler === mine) windowKeys.handler = null }
    }

    val ld = LocalLayoutDirection.current
    // (Material's body text is 16/24; the iPhone's page is tighter)
    ProvideTextStyle(LocalTextStyle.current.copy(lineHeight = 1.3.em)) {
    Scaffold(
        containerColor = Color.Transparent, contentColor = MaterialTheme.colorScheme.onBackground,
        topBar = { ServerBar(store, name, live, onBack, sheets, actions, extras, desktop) { openAddDevice(sheets, store, name, live) } },
    ) { pad ->
        Box(Modifier.fillMaxSize().padding(top = pad.calculateTopPadding()), contentAlignment = Alignment.TopCenter) {
            Column(
                Modifier.widthIn(max = 820.dp + 32.dp).fillMaxWidth().verticalScroll(rememberScrollState())
                    .padding(start = 16.dp + pad.calculateLeftPadding(ld), end = 16.dp + pad.calculateRightPadding(ld), top = 4.dp, bottom = 24.dp + pad.calculateBottomPadding()),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                HeaderCard(store, name, live)
                SetUpCard(store, name, live) { openSetUp(sheets, store, name) }
                StoppedBanner(store, name, busy) { actions.run(ServiceAction(name, "instance", "start")) }
                ServicesRow(name, live, ask = { actions.ask(sheets, it) }, run = { actions.run(it) })
                NetworkAdviceCard(extras) { openNetworks(sheets, store, name, extras) }
                UpkeepCard(store, name, live, extras, busy) { actions.ask(sheets, ServiceAction(name, "reboot", "reboot")) }
                ServerCareCard(store, name, live, care, busy.value != null)
                CheckCard(live, onCheck = { actions.runCheck() }, onUpdateProfiles = { actions.askUpdateProfiles(sheets) })
                PortsCard(store, name, live, extras, busy)
                AllowanceCard(store, name, live)
                HealthCard(store, name, live)
                SpeedCard(name, live)
                TabPicker(tab, activityCount(live)) { tab = it }
                when (tab) {
                    ServerTab.Devices -> DevicesTab(store, name, live)
                    ServerTab.Traffic -> TrafficTab(store, name, live)
                    ServerTab.Activity -> ActivityTab(store, name, live)
                }
            }
            busy.value?.let { text ->
                Box(Modifier.align(Alignment.BottomCenter).padding(16.dp).padding(bottom = pad.calculateBottomPadding())) {
                    local.vpnsync.ui.Card(radius = 16.dp, padding = 14.dp) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Spinner(20.dp); Text(text, fontSize = 15.sp)
                        }
                    }
                }
            }
        }
    }
    }
}

/** What a server's page reads when it's opened, and when things change. */
@Composable
internal fun ServerLoads(store: Store, name: String, live: ServerLive, extras: ServerExtras, care: ServerCare, actions: ServerActions) {
    // like the Mac at launch: check once when the server is first opened
    LaunchedEffect(name) { if (live.lastCheck == null && !live.checking && live.checkError == null) actions.runCheck() }
    // a first check that failed (just after waking, say): again once the connection is back
    LaunchedEffect(live.link) {
        if (live.link == ServerLive.Link.Live && live.lastCheck == null && !live.checking && live.checkError != null) actions.runCheck()
    }
    LaunchedEffect(name) { store.refreshInstance(name) }
    // once it answers, again on another network, and when its stream says something else
    LaunchedEffect(live.link == ServerLive.Link.Live, live.recheck, live.upkeep?.summary) {
        if (live.link == ServerLive.Link.Live) { extras.load(name, store); care.load(name, store) }
    }
    LaunchedEffect(name, store.canPower(name)) { store.refreshAllowance(name) }
    // each time the server is opened, and again on another network
    LaunchedEffect(live.recheck, live.ports.isEmpty()) { if (live.ports.isNotEmpty()) live.checkReach() }
    // a check that waited for this computer's VPN to be off runs once it is (in the store's scope: it clears what starts it)
    val free = live.reachThroughVpn && store.thisDevice?.link == local.vpnsync.link.LinkState.Off
    LaunchedEffect(free) { if (free) store.scope.launch { live.checkReach() } }
}

/** Devices · Traffic · Activity (3). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TabPicker(tab: ServerTab, activity: Int, onPick: (ServerTab) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        ServerTab.entries.forEachIndexed { i, t ->
            SegmentedButton(
                selected = tab == t, onClick = { onPick(t) }, shape = SegmentedButtonDefaults.itemShape(i, ServerTab.entries.size),
                icon = {}, colors = segmentColors(),
            ) { Text(tabTitle(t, activity), maxLines = 1) }
        }
    }
}

internal fun tabTitle(t: ServerTab, activity: Int): String = when (t) {
    ServerTab.Devices -> tr("Devices")
    ServerTab.Traffic -> tr("Traffic")
    ServerTab.Activity -> if (activity > 0) tr("Activity (%lld)", activity) else tr("Activity")
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ServerBar(
    store: Store, name: String, live: ServerLive, onBack: (() -> Unit)?, sheets: Sheets, actions: ServerActions, extras: ServerExtras,
    desktop: Boolean, onAdd: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    TopAppBar(
        title = { Text(name, fontWeight = FontWeight.Bold, maxLines = 1) },
        navigationIcon = {
            if (onBack != null) IconButton(onBack) { LucideIcon("chevron.left", size = 24.dp, label = tr("Back")) }
        },
        actions = {
            IconButton(onAdd) { LucideIcon("plus", size = 22.dp, label = tr("Add Devices")) }
            Box {
                IconButton({ menu = true }) { LucideIcon("ellipsis.circle", size = 22.dp, label = tr("Server actions")) }
                Menu(menu, { menu = false }) {
                    MenuItem(tr("Add Devices…"), "plus", shortcut = if (desktop) "Ctrl+N" else null) { menu = false; onAdd() }
                    MenuItem(tr("Guest Pass…"), "person.badge.clock") { menu = false; openGuestPass(sheets, store, name, live) }
                    HorizontalDivider()
                    MenuItem(tr("Set Up This Server…"), "wrench.and.screwdriver") { menu = false; openSetUp(sheets, store, name) }
                    MenuItem(tr("Refresh"), "arrow.clockwise") { menu = false; live.restart() }
                    MenuItem(tr("Check Profiles"), "checklist", enabled = !live.checking, shortcut = if (desktop) "Ctrl+R" else null) { menu = false; actions.runCheck() }
                    MenuItem(tr("Last 24 Hours"), "chart.bar.doc.horizontal") { menu = false; openServerReport(sheets, store, name, live) }
                    MenuItem(tr("People"), "person.2") { menu = false; openPeople(sheets, store, name, live) }
                    MenuItem(tr("Networks"), "wifi") { menu = false; openNetworks(sheets, store, name, extras) }
                    if (extras.pages) MenuItem(tr("Message…"), "megaphone", note = tr("A message on every device's page")) { menu = false; openNotice(sheets, store, name) }
                    HorizontalDivider()
                    MenuItem(tr("Restart All VPNs…"), "arrow.triangle.2.circlepath") { menu = false; actions.ask(sheets, ServiceAction(name, "all", "restart")) }
                    MenuItem(tr("Reboot Server…"), "power", danger = true) { menu = false; actions.ask(sheets, ServiceAction(name, "reboot", "reboot")) }
                    HorizontalDivider()
                    val st = store.instances[name]
                    if (store.canPower(name)) {
                        MenuItem(tr("Stop Server…"), "stop.circle", enabled = !(st?.isDown == true || st?.state == "pending"), danger = true) {
                            menu = false; actions.ask(sheets, ServiceAction(name, "instance", "stop"))
                        }
                        MenuItem(tr("Start Server"), "play.circle", enabled = !(st?.isRunning == true || st?.state == "pending" || st?.state == "stopping")) {
                            menu = false; actions.run(ServiceAction(name, "instance", "start"))
                        }
                    } else {
                        // not set up yet: say what's missing instead of hiding the actions
                        MenuItem(tr("Stop Server…"), "stop.circle") { menu = false; actions.powerHelp(sheets) }
                        MenuItem(tr("Start Server"), "play.circle") { menu = false; actions.powerHelp(sheets) }
                    }
                }
            }
        },
        colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent, scrolledContainerColor = Color.Transparent),
    )
}

@Composable
private fun MenuItem(label: String, icon: String, enabled: Boolean = true, danger: Boolean = false, shortcut: String? = null, note: String? = null, onClick: () -> Unit) {
    val p = palette
    DropdownMenuItem(
        text = {
            Column {
                Text(label, color = if (danger && enabled) p.danger else Color.Unspecified)
                if (note != null) Text(note, fontSize = 12.sp, color = secondaryColor)
            }
        },
        leadingIcon = { LucideIcon(icon, size = 18.dp, tint = if (danger && enabled) p.danger else LocalContentColor.current) },
        trailingIcon = shortcut?.let { s -> { Text(s, fontSize = 12.sp, color = secondaryColor) } },
        enabled = enabled, onClick = onClick,
    )
}

/** What the page does: the check, the services, Start and Stop at the provider. Work goes on if the page is left. */
internal class ServerActions(private val store: Store, private val name: String, private val live: ServerLive, private val busy: androidx.compose.runtime.MutableState<String?>) {
    fun runCheck() {
        if (live.checking) return
        store.scope.launch {
            try { live.check() }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                val msg = e.message?.takeIf { it.isNotEmpty() } ?: e.javaClass.simpleName
                live.checkError = if (msg.contains("--hashes") || msg.contains("usage: vpn-export-profiles"))
                    tr("%@'s server tools are older than this app. Choose Set Up This Server… in its menu to update them.", name)
                else msg
            }
        }
    }

    fun askUpdateProfiles(sheets: Sheets) {
        sheets.confirm(tr("Update %@'s profiles?", name), updateMessage(live), confirm = tr("Update Profiles"), destructive = false) { updateProfiles() }
    }

    private fun updateProfiles() {
        busy.value = tr("Updating profiles…")
        store.launchChange {
            try {
                live.updateProfiles()
                store.show(tr("Profiles updated."))
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { store.show(e.message ?: e.javaClass.simpleName) }
            finally { busy.value = null }
        }
    }

    /** Asks first (restart, stop, reboot), then runs. */
    fun ask(sheets: Sheets, a: ServiceAction) {
        sheets.confirm(confirmTitle(a, name), confirmMessage(a, store, name, live), confirm = confirmButtonTitle(a)) { run(a) }
    }

    fun powerHelp(sheets: Sheets) {
        sheets.confirm(powerHelpTitle(store, name), powerHelpText(store, name), confirm = tr("OK"), destructive = false) {}
    }

    fun run(a: ServiceAction): Job {
        if (a.vpn == "instance") {
            val start = a.action == "start"
            busy.value = if (start) tr("Starting %@… this takes a minute or two.", name) else tr("Stopping %@…", name)
            return store.scope.launch {
                try {
                    val notes = store.power(name, start)
                    store.show((listOf(if (start) tr("%@ is running again.", name) else tr("%@ is stopping.", name)) + notes).joinToString(" "))
                } catch (e: CancellationException) { throw e }
                catch (e: Exception) { store.show(e.message ?: e.javaClass.simpleName) }
                finally { busy.value = null }
            }
        }
        busy.value = when (a.action) {
            "reboot" -> tr("Rebooting…")
            "start" -> tr("Starting %@…", a.vpnLabel)
            "stop" -> tr("Stopping %@…", a.vpnLabel)
            else -> tr("Restarting %@…", a.vpnLabel)
        }
        return store.launchChange {
            try {
                if (a.action == "reboot") {
                    store.tool(name, "/usr/local/sbin/vpn-service reboot", timeout = 30)
                    store.show(tr("%@ is rebooting. It's usually back within a minute.", name))
                } else {
                    store.tool(name, "/usr/local/sbin/vpn-service ${shellQuoted(a.vpn)} ${a.action}", timeout = 90)
                    store.show(when (a.action) {
                        "stop" -> tr("%@: stopped.", a.vpnLabel)
                        "start" -> tr("%@: started.", a.vpnLabel)
                        else -> tr("%@: restarted.", a.vpnLabel)
                    })
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { store.show(e.message ?: e.javaClass.simpleName) }
            finally { busy.value = null }
        }
    }
}
