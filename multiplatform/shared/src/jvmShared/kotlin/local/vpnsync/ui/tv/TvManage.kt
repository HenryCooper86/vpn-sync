// Everything the other apps do, on the TV (docs/tv-app.md): the parts at the left, and at the right the phone app's own
// cards and pages for the one that's chosen, a size larger and made to go through with a remote (ui/Remote.kt). So what
// is new there is here too. The PIN was typed before any of it is shown.
package local.vpnsync.ui.tv

import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.foundation.layout.size
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.background
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.ProvideTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import local.vpnsync.model.ServiceAction
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.canPower
import local.vpnsync.tr
import local.vpnsync.tv.TvPart
import local.vpnsync.tv.TvServers
import local.vpnsync.ui.BackPress
import local.vpnsync.ui.ForRemote
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.REMOTE_EDGES
import local.vpnsync.ui.RemoteScroll
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.ActionRow
import local.vpnsync.ui.devices.DevicesTab
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.NavRow
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.openAddDevice
import local.vpnsync.ui.devices.openDevice
import local.vpnsync.ui.devices.openGuestPass
import local.vpnsync.ui.devices.openMultiServerLinks
import local.vpnsync.ui.devices.openNotice
import local.vpnsync.ui.devices.openPeople
import local.vpnsync.ui.palette
import local.vpnsync.ui.server.AllowanceCard
import local.vpnsync.ui.server.CheckCard
import local.vpnsync.ui.server.HealthCard
import local.vpnsync.ui.server.NetworkAdviceCard
import local.vpnsync.ui.server.PortsCard
import local.vpnsync.ui.server.ServerActions
import local.vpnsync.ui.server.ServerCareCard
import local.vpnsync.ui.server.ServerLoads
import local.vpnsync.ui.server.ServicesRow
import local.vpnsync.ui.server.SetUpCard
import local.vpnsync.ui.server.SpeedCard
import local.vpnsync.ui.server.StoppedBanner
import local.vpnsync.ui.server.UpkeepCard
import local.vpnsync.ui.server.openNetworks
import local.vpnsync.ui.server.openSetUp
import local.vpnsync.ui.servers.BestRightNow
import local.vpnsync.ui.servers.ProtectionEntry
import local.vpnsync.ui.servers.ServersSummary
import local.vpnsync.ui.servers.openProtection
import local.vpnsync.ui.settings.SettingsContent
import local.vpnsync.ui.traffic.ActivityTab
import local.vpnsync.ui.traffic.TrafficTab
import local.vpnsync.ui.traffic.activityCount
import local.vpnsync.ui.traffic.openServerReport

private fun TvPart.icon() = when (this) {
    TvPart.Devices -> "smartphone"; TvPart.Traffic -> "chart-column"; TvPart.Activity -> "list"; TvPart.Health -> "activity"
    TvPart.Ports -> "network"; TvPart.Care -> "shield-check"; TvPart.Server -> "wrench"; TvPart.All -> "layers"
}

private fun TvPart.title(live: ServerLive) = when (this) {
    TvPart.Devices -> tr("Devices"); TvPart.Traffic -> tr("Traffic"); TvPart.Activity -> activityCount(live).let { if (it > 0) tr("Activity (%lld)", it) else tr("Activity") }
    TvPart.Health -> tr("Health & Updates"); TvPart.Ports -> tr("Ports & Networks"); TvPart.Care -> tr("Server Care"); TvPart.Server -> tr("This Server"); TvPart.All -> tr("All Servers")
}

@Composable
internal fun TvManage(s: TvServers, page: TvServers.Page.Manage, live: ServerLive) {
    val sheets = remember(page) { Sheets() }
    ForRemote({ s.store.platform.heard(it) { s.touched() } }) {
        SheetHost(sheets) {
            val rail = remember(page) { FocusRequester() }
            // Right goes into the part, to where one was in it; Left and Back lead to the list of them, and from there Back leads out
            var within by remember(page) { mutableStateOf(false) }
            BackPress(within) { rail.requestFocus() }
            Row(Modifier.fillMaxSize().padding(REMOTE_EDGES), horizontalArrangement = Arrangement.spacedBy(22.dp)) {
                Parts(page, live, s.doing(page.server), rail, Modifier.width(208.dp).fillMaxHeight().onFocusChanged { if (it.hasFocus) within = false }) { within = true }
                key(page.part) {
                    // (looked at as one goes down the list: what's read from the server waits until one stays)
                    var there by remember { mutableStateOf(false) }
                    LaunchedEffect(Unit) { delay(250); there = true }
                    Box(Modifier.weight(1f).fillMaxHeight().testTag("tv-part")) {
                        if (there) ProvideTextStyle(LocalTextStyle.current.copy(lineHeight = 1.3.em)) {
                            Column(Modifier.fillMaxSize()) {
                                // what's being done, where one looks: the button that began it is only off meanwhile
                                s.doing(page.server)?.let { Doing(it) }
                                RemoteScroll(active = within && !sheets.covered, Modifier.weight(1f).fillMaxWidth(), spacing = 14.dp) { Part(s, page, live) }
                            }
                        }
                    }
                }
            }
            // a device was asked for: its page is on top, and closing it leads back to where it was asked for
            if (page.device != null) LaunchedEffect(page) {
                val m = openDevice(sheets, s.store, page.server, page.device, live)
                while (m.me in sheets.stack) delay(100)
                if (s.page === page) s.back()
            }
        }
    }
}

@Composable
private fun Doing(what: String) = Row(
    Modifier.fillMaxWidth().padding(bottom = 10.dp).clip(RoundedCornerShape(14.dp)).background(palette.accent).padding(horizontal = 16.dp, vertical = 11.dp).semantics { liveRegion = LiveRegionMode.Polite }.testTag("tv-doing"),
    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
) {
    CompositionLocalProvider(LocalContentColor provides Color.White) { TvSpinner(20.dp) }
    Text(what, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
}

@Composable
private fun Parts(page: TvServers.Page.Manage, live: ServerLive, busy: String?, rail: FocusRequester, modifier: Modifier, go: () -> Unit) {
    val at = first(page)
    Column(modifier) {
        Text(page.server, Modifier.padding(start = 14.dp), fontSize = 24.sp, lineHeight = 29.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Row(Modifier.padding(start = 14.dp, top = 2.dp, bottom = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            LinkDot(live, 8.dp)
            Text(busy ?: state(live), Modifier.testTag("tv-manage-state"), fontSize = 12.sp, lineHeight = 15.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, color = if (busy != null) palette.accentInk else palette.secondary)
        }
        Column(Modifier.focusProperties { onEnter = { rail.requestFocus() } }.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            for (p in TvPart.entries) {
                val chosen = p == page.part
                TvPress(go, Modifier.fillMaxWidth().onKeyEvent { e -> (e.key == Key.DirectionRight).also { if (it && e.type == KeyEventType.KeyDown) go() } }.then(if (chosen) Modifier.focusRequester(rail).focusRequester(at) else Modifier)
                    .onFocusChanged { if (it.isFocused) page.part = p }.semantics { selected = chosen }.testTag("tv-part-${p.name}"),
                    fill = if (chosen) palette.pill else androidx.compose.ui.graphics.Color.Transparent, edge = false, role = Role.Tab, radius = 12.dp, low = true) { focused ->
                    LucideIcon(p.icon(), size = 17.dp, modifier = Modifier.alpha(if (chosen || focused) 1f else 0.7f))
                    Text(p.title(live), fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@Composable
private fun Part(s: TvServers, page: TvServers.Page.Manage, live: ServerLive) {
    val store = s.store
    val name = page.server
    val sheets = LocalSheets.current
    val busy = s.busy(name)
    val extras = s.extras(name)
    val care = s.care(name)
    val actions = remember(name) { ServerActions(store, name, live, busy) }
    ServerLoads(store, name, live, extras, care, actions)
    when (page.part) {
        TvPart.Devices -> {
            FormSection {
                row { ActionRow(tr("Add Devices…"), "plus") { openAddDevice(sheets, store, name, live) } }
                row { ActionRow(tr("Guest Pass…"), "person.badge.clock") { openGuestPass(sheets, store, name, live) } }
                row { NavRow("person.2", tr("People"), null) { openPeople(sheets, store, name, live) } }
                if (extras.pages) row { NavRow("megaphone", tr("Message…"), null) { openNotice(sheets, store, name) } }
            }
            DevicesTab(store, name, live)
        }
        TvPart.Traffic -> {
            FormSection { row { NavRow("chart.bar.doc.horizontal", tr("Last 24 Hours"), null) { openServerReport(sheets, store, name, live) } } }
            TrafficTab(store, name, live)
        }
        TvPart.Activity -> ActivityTab(store, name, live)
        TvPart.Health -> {
            UpkeepCard(store, name, live, extras, busy) { actions.ask(sheets, ServiceAction(name, "reboot", "reboot")) }
            HealthCard(store, name, live)
            SpeedCard(name, live)
            CheckCard(live, onCheck = { actions.runCheck() }, onUpdateProfiles = { actions.askUpdateProfiles(sheets) })
            if (store.canPower(name)) AllowanceCard(store, name, live)
        }
        TvPart.Ports -> {
            NetworkAdviceCard(extras) { openNetworks(sheets, store, name, extras) }
            PortsCard(store, name, live, extras, busy)
            FormSection { row { NavRow("wifi", tr("Networks"), null) { openNetworks(sheets, store, name, extras) } } }
        }
        TvPart.Care -> ServerCareCard(store, name, live, care, busy.value != null)
        TvPart.Server -> {
            SetUpCard(store, name, live) { openSetUp(sheets, store, name) }
            StoppedBanner(store, name, busy) { actions.run(ServiceAction(name, "instance", "start")) }
            ServicesRow(name, live, ask = { actions.ask(sheets, it) }, run = { actions.run(it) })
            FormSection {
                row { ActionRow(tr("Set Up This Server…"), "wrench.and.screwdriver") { openSetUp(sheets, store, name) } }
                row { ActionRow(tr("Refresh"), "arrow.clockwise") { live.restart() } }
                row { ActionRow(tr("Restart All VPNs…"), "arrow.triangle.2.circlepath", enabled = busy.value == null) { actions.ask(sheets, ServiceAction(name, "all", "restart")) } }
                row { ActionRow(tr("Reboot Server…"), "power", destructive = true, enabled = busy.value == null) { actions.ask(sheets, ServiceAction(name, "reboot", "reboot")) } }
            }
        }
        TvPart.All -> All(store, sheets)
    }
}

/** What's about all of them, and this app. */
@Composable
private fun All(store: Store, sheets: Sheets) {
    val scope = rememberCoroutineScope()
    var probing by remember { mutableStateOf(false) }
    ServersSummary(store)
    store.bestServer?.takeIf { store.servers.size >= 2 }?.let { BestRightNow(it, null) }
    ProtectionEntry { openProtection(sheets, store) }
    if (store.servers.size >= 2) FormSection {
        if (probing) row { ProgressRow(tr("Probing…")) }
        row { ActionRow(tr("Best Server Now"), "gauge.with.dots.needle.67percent", enabled = !probing) { scope.launch { probing = true; try { store.probeAll() } finally { probing = false } } } }
        row { ActionRow(tr("Multi-Server Links…"), "link.badge.plus") { openMultiServerLinks(sheets, store) } }
    }
    SettingsContent(store)
}
