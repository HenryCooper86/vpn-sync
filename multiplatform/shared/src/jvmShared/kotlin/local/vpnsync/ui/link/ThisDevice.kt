// This phone or computer on the VPN of the person's own servers: the card at the top of the servers list, Set Up, and
// the sheet with what can be chosen. What it does is in link/ThisDevice.kt; it's only there where the app can connect.
package local.vpnsync.ui.link

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import local.vpnsync.link.LinkNote
import local.vpnsync.link.LinkState
import local.vpnsync.link.LinkType
import local.vpnsync.link.ThisDevice
import local.vpnsync.link.overNotice
import local.vpnsync.model.formatBytes
import local.vpnsync.model.formatLasted
import local.vpnsync.model.joinNames
import local.vpnsync.model.sentences
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.ActionRow
import local.vpnsync.ui.devices.FormError
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.MenuPicker
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.Spinner
import local.vpnsync.ui.devices.SwitchRow
import local.vpnsync.ui.devices.Tick
import local.vpnsync.ui.devices.NoteRow
import local.vpnsync.ui.devices.openAddDevice
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette
import local.vpnsync.ui.server.SmallButton

/**
 * Rows a platform adds to the sheet This Phone (which apps use the VPN, the block, trusted Wi-Fi): each one a row of the
 * card of choices, under "Connect when this phone starts". The platform sets this once, where it makes its [ThisDevice].
 */
var thisDeviceRows: List<@Composable (ThisDevice, Store) -> Unit> = emptyList()

/** Android is "phone" (a tablet isn't told apart), the rest "computer". */
internal val Store.phone: Boolean get() = platform.os == "android"

private fun sheetTitle(store: Store) = if (store.phone) tr("This Phone") else tr("This Computer")

// MARK: the card

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ThisDeviceCard(store: Store, t: ThisDevice) {
    val sheets = LocalSheets.current
    val chosen = t.chosen
    val leftOver = t.leftOver
    if (leftOver != null) {
        Card(Modifier.testTag("this-device"), radius = 16.dp, padding = 12.dp) {
            Text(
                if (leftOver) tr("VPN Sync's block is still on this computer, and no profile here goes with it: nothing leaves outside the VPN until you disconnect.")
                else tr("VPN Sync's connection is still on this computer, and no profile here goes with it."),
                style = MaterialTheme.typography.bodyMedium,
            )
            t.problem?.let { Text(it, Modifier.padding(top = 8.dp), fontSize = 13.sp, lineHeight = 17.sp, color = palette.danger) }
            Row(Modifier.padding(top = 10.dp)) { SmallButton(tr("Disconnect")) { t.disconnectLeftOver() } }
        }
        return
    }
    if (chosen == null) {
        Card(Modifier.testTag("this-device"), radius = 16.dp, padding = 12.dp) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                LucideIcon(if (store.phone) "smartphone" else "laptop", size = 22.dp, tint = palette.accentInk)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        if (store.phone) tr("Use the VPN on This Phone") else tr("Use the VPN on This Computer"),
                        style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold,
                    )
                    Text(tr("Connect without another app."), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    t.problem?.let { Text(it, fontSize = 13.sp, lineHeight = 17.sp, color = palette.danger) }
                }
                SmallButton(tr("Set Up…"), prominent = true) { openSetUpThisDevice(sheets, store, t) }
            }
        }
        return
    }
    val link = t.link
    val color = when (link) { LinkState.Connected -> palette.online; LinkState.Connecting -> palette.accentInk; LinkState.NoAnswer -> palette.warning; LinkState.Off -> palette.offline }
    Card(Modifier.clip(RoundedCornerShape(16.dp)).clickable { openThisDevice(sheets, store, t) }.testTag("this-device"), radius = 16.dp, padding = 12.dp) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            LucideIcon(when (link) { LinkState.Connected -> "shield-check"; LinkState.Connecting -> "refresh-cw"; LinkState.NoAnswer -> "shield-alert"; LinkState.Off -> "power" }, size = 22.dp, tint = color)
            Column(Modifier.weight(1f).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    when (link) { LinkState.Connected -> tr("Connected"); LinkState.Connecting -> tr("Connecting…"); LinkState.NoAnswer -> tr("No Answer"); LinkState.Off -> tr("Not connected") },
                    style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold,
                )
                val device = store.live[chosen.server]?.title(chosen.device) ?: chosen.device
                val type = t.use(chosen)
                Text(
                    if (type == null || type == LinkType.WireGuard) tr("%@ as %@", chosen.server, device) else tr("%@ as %@, with %@", chosen.server, device, type.shown),
                    style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            LucideIcon("chevron.right", size = 14.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        sentence(store, t, chosen.server)?.let {
            Text(it, Modifier.padding(top = 8.dp), fontSize = 13.sp, lineHeight = 17.sp, color = palette.warning)
        }
        // (a "no" to Android's question says so already)
        if (t.note != LinkNote.NotAllowed) t.warning()?.let { Text(it, Modifier.padding(top = 8.dp), fontSize = 13.sp, lineHeight = 17.sp, color = palette.warning) }
        t.problem?.let { Text(it, Modifier.padding(top = 8.dp), fontSize = 13.sp, lineHeight = 17.sp, color = palette.danger) }
        val stats = t.stats
        if (link == LinkState.Connected && stats != null) {
            FlowRow(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Amount("arrow-down", palette.download, formatBytes(stats.received))
                Amount("arrow-up", palette.upload, formatBytes(stats.sent))
                Lasted(t)
            }
        }
        // (a profile that's being fetched: the buttons wait)
        val fetching = t.fetching != null
        FlowRow(Modifier.fillMaxWidth().padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            if (t.on && t.keptOn) Text(tr("Android keeps this on. Turn it off in VPN settings."), fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            // (the chosen type went from the server: connecting with it is refused, so the way on is another, and a Connect
            // beside it would only do nothing)
            else if (t.on || t.note != LinkNote.TypeGone) SmallButton(if (t.on) tr("Disconnect") else tr("Connect"), prominent = !t.on) { t.press() }
            if (t.note == LinkNote.TypeGone) SmallButton(tr("Choose Type…"), prominent = true) { openTypes(sheets, store, t, chosen) }
            // (no tunnel, after one that didn't come up, or one that is over for good: once more, with a block staying)
            if (t.stats?.gone == true && t.note == LinkNote.Failed || t.stats?.over != null && t.note != LinkNote.TypeGone) SmallButton(tr("Connect"), prominent = true) { t.tryAgain() }
            if (link == LinkState.NoAnswer || t.note == LinkNote.NotReadable) {
                SmallButton(tr("Get Its Profile Again"), enabled = !fetching, prominent = true) {
                    fun get() { store.launchChange { t.getAgain(store, chosen.server) } }
                    val lifts = t.blockLifts(store, chosen.server)
                    if (lifts == null) get() else sheets.confirm(tr("Get its profile again?"), lifts, tr("Get Its Profile Again"), destructive = false) { get() }
                }
            }
            if (fetching) {
                Spinner()
                Text(tr("Getting its profile…"), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

/** What else there is to say about how it is: why it's off though it was wanted, or what no answer means. */
private fun sentence(store: Store, t: ThisDevice, server: String): String? {
    val own = t.detail
    if (t.stats?.over != null) return t.overNotice(own ?: usual(store, t, server).orEmpty())
    // (what was there stayed: said with what went wrong)
    if (own != null && t.on && t.blocks) return sentences(own, tr("Nothing leaves this computer outside the VPN until you disconnect."))
    return own ?: usual(store, t, server)
}

private fun usual(store: Store, t: ThisDevice, server: String): String? = when (t.note) {
    LinkNote.NotAllowed -> if (store.phone) tr("Android didn't let VPN Sync connect. Press Connect and say yes to its question.")
        else tr("VPN Sync wasn't allowed to connect. Press Connect and allow it.")
    LinkNote.NoName -> if (store.phone) tr("The server's name wasn't found. Is this phone online?") else tr("The server's name wasn't found. Is this computer online?")
    LinkNote.TakenOver -> if (store.phone) tr("Another VPN app took over, or Android ended the connection.")
        else tr("Another VPN app took over, or the computer ended the connection.")
    LinkNote.NotReadable -> tr("This profile can't be read any more. Get its profile again.")
    LinkNote.Failed -> tr("The connection couldn't be started. Try again.")
    LinkNote.TypeGone -> t.entry(server)?.let {
        val type = t.use(it)
        if (type == null) tr("This version of VPN Sync can't read which type was chosen for %@. Choose one to connect.", server)
        else tr("%@ isn't set up for %@ on %@ any more. Choose another type to connect.", type.shown, store.live[server]?.title(it.device) ?: it.device, server)
    }
    null -> if (t.link != LinkState.NoAnswer) null
        else if (t.stats?.gone == true && t.blocks) tr("The VPN connection is down. Nothing leaves this computer outside the VPN until it's back or you disconnect.")
        else if (t.stats?.gone == true) tr("The VPN connection is down, so what this computer sends doesn't go through the VPN. If it doesn't come back, press Disconnect, then Connect.")
        else if (store.phone && t.keptOn) tr("%@ isn't answering. Until it does, this phone has no internet. To get out, turn off Always-on VPN in VPN settings.", server)
        else if (store.phone) tr("%@ isn't answering. Until it does, or you disconnect, this phone has no internet.", server)
        else tr("%@ isn't answering. Until it does, or you disconnect, this computer has no internet.", server)
}

@Composable
private fun Amount(icon: String, tint: androidx.compose.ui.graphics.Color, text: String) =
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        LucideIcon(icon, size = 13.dp, tint = tint)
        Text(text, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }

@Composable
private fun Lasted(t: ThisDevice) {
    val since = t.since ?: return
    var ticks by remember { mutableIntStateOf(0) }
    LaunchedEffect(since) { while (true) { delay(1000); ticks++ } }
    ticks      // (read, so the time is drawn again)
    Amount("clock", MaterialTheme.colorScheme.onSurfaceVariant, formatLasted(t.connectedFor() ?: 0))
}

// MARK: Set Up

internal class SetUpThisDeviceModel(val sheets: Sheets, val store: Store, val t: ThisDevice, server: String?) {
    var sheet: Sheet? = null
    var server by mutableStateOf(server ?: store.chosenServer?.takeIf { store.live[it] != null } ?: store.servers.firstOrNull()?.name.orEmpty()); private set
    var device by mutableStateOf<String?>(null); private set
    var working by mutableStateOf(false); private set
    var error by mutableStateOf<String?>(null); private set
    /** The server's devices couldn't be read. */
    var unread by mutableStateOf(false); private set
    /** Goes up with Try Again. */
    var asked by mutableIntStateOf(0); private set

    private var job: Job? = null

    val live get() = store.live[server]
    val devices: List<String> get() = live?.devices?.map { it.name }.orEmpty()

    fun choose(server: String) { if (server != this.server && !working) { this.server = server; device = null; error = null; unread = false } }
    fun pick(device: String) { this.device = device; error = null }
    fun again() { asked++ }

    suspend fun read() {
        val l = live ?: return
        unread = false
        if (!l.refreshDevices()) unread = l.devices.isEmpty()
    }

    fun setUp() {
        val d = device ?: return
        val s = server
        if (working) return
        working = true; error = null
        job = store.launchChange {
            try {
                t.setUp(store, s, d)
                // (also the one to connect through, when another server is the one now)
                t.entry(s)?.let(t::choose)
                sheets.close(sheet)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false }
        }
    }

    /** The sheet was closed: nothing is set up. */
    fun close() { job?.cancel() }
}

internal fun openSetUpThisDevice(sheets: Sheets, store: Store, t: ThisDevice, server: String? = null) {
    val m = SetUpThisDeviceModel(sheets, store, t, server)
    m.sheet = sheets.show(tr("Set Up"), dismissLabel = tr("Cancel"), onClose = { m.close() }) { SetUpThisDeviceContent(m) }
}

@Composable
private fun SetUpThisDeviceContent(m: SetUpThisDeviceModel) {
    val live = m.live
    val d = m.device
    LaunchedEffect(m.server, m.asked) { m.read() }
    Column(Modifier.fillMaxWidth()) {
        if (m.store.servers.size > 1) FormSection {
            row { MenuPicker(tr("Server"), m.store.servers.map { it.name to it.name }, m.server) { m.choose(it) } }
        }
        FormSection(header = if (m.store.phone) tr("Which device is this phone on %@?", m.server) else tr("Which device is this computer on %@?", m.server)) {
            for (name in m.devices) row {
                Row(
                    Modifier.fillMaxWidth().selectable(name == d, enabled = !m.working, role = Role.RadioButton) { m.pick(name) }
                        .testTag("this-pick-$name").heightIn(min = 48.dp).then(RowPadding),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Tick(name == d)
                    Text(live?.title(name) ?: name, fontSize = 16.sp)
                }
            }
            if (m.devices.isEmpty() && m.unread) {
                row { NoteRow(tr("Couldn't read the devices on %@.", m.server), palette.warning) }
                row { ActionRow(tr("Try Again"), "arrow.clockwise") { m.again() } }
            } else if (m.devices.isEmpty()) row { ProgressRow(tr("Asking %@…", m.server)) }
            if (live != null) row { ActionRow(tr("New Device…"), "plus", enabled = !m.working) { openAddDevice(m.sheets, m.store, m.server, live) } }
        }
        if (d != null && live?.wgOnline(d) == true) FormSection {
            val title = live.title(d)
            row {
                NoteRow(
                    if (m.store.phone) tr("%@ is connected with WireGuard right now. If that isn't this phone, choose another device or add a new one: two can't use one at the same time.", title)
                    else tr("%@ is connected with WireGuard right now. If that isn't this computer, choose another device or add a new one: two can't use one at the same time.", title),
                    palette.warning,
                )
            }
        }
        FormError(m.error)
        Button({ m.setUp() }, Modifier.fillMaxWidth().padding(top = 18.dp).heightIn(min = 46.dp).testTag("this-set-up"), enabled = d != null && !m.working, colors = mainButtonColors()) {
            if (m.working) Spinner() else Text(tr("Set Up"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

// MARK: the sheet This Phone

internal fun openThisDevice(sheets: Sheets, store: Store, t: ThisDevice) {
    var me: Sheet? = null
    me = sheets.show(sheetTitle(store), id = "thisDevice") { ThisDeviceContent(store, t) { sheets.close(me) } }
}

@Composable
private fun ThisDeviceContent(store: Store, t: ThisDevice, close: () -> Unit) {
    val sheets = LocalSheets.current
    val scope = rememberCoroutineScope()
    var probing by remember { mutableStateOf(false) }
    // (its last profile went, with its server or its device: there's nothing left to choose)
    LaunchedEffect(t.profiles.isEmpty()) { if (t.profiles.isEmpty()) close() }
    val chosen = t.chosen
    val types = t.types.size > 1
    // (set up before there were types: what else the server has is looked up, without a word when that fails)
    LaunchedEffect(chosen, types) {
        if (chosen != null && types) store.launchChange {
            try { t.lookForTypes(store, chosen.server) } catch (e: CancellationException) { throw e } catch (_: Exception) {}
        }
    }
    /** Through [server]: at once when this device is set up there, else it's set up first. */
    fun through(server: String) {
        val e = t.entry(server)
        if (e != null) t.choose(e) else openSetUpThisDevice(sheets, store, t, server)
    }
    Column(Modifier.fillMaxWidth()) {
        FormSection(header = tr("Connect through")) {
            for (s in store.servers) row {
                val e = t.entry(s.name)
                val on = t.chosen?.server == s.name
                Row(
                    Modifier.fillMaxWidth().selectable(on, role = Role.RadioButton) { through(s.name) }
                        .testTag("this-through-${s.name}").heightIn(min = 48.dp).then(RowPadding),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Tick(on)
                    Column(Modifier.weight(1f)) {
                        Text(s.name, fontSize = 16.sp)
                        Text(
                            if (e == null) tr("Set Up…") else tr("as %@", store.live[s.name]?.title(e.device) ?: e.device),
                            fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
            if (store.servers.size >= 2) row {
                if (probing) ProgressRow(tr("Probing…"))
                else ActionRow(tr("Best Server Now"), "gauge.with.dots.needle.67percent") {
                    scope.launch {
                        probing = true
                        try {
                            if (t.probesInside()) { sheets.toast(tr("Disconnect to check for blocked ports. Now the check would go through the VPN.")); return@launch }
                            store.probeAll()
                            val best = store.bestServer
                            if (best == null) sheets.toast(tr("No server answered.")) else through(best.server)
                        } finally { probing = false }
                    }
                }
            }
        }
        FormSection {
            if (chosen != null && types) row { TypeRow(store, t, chosen) }
            row { SwitchRow(if (store.phone) tr("Connect when this phone starts") else tr("Connect when this computer starts"), t.atStart) { t.connectAtStart(it) } }
            for (extra in thisDeviceRows) row { extra(t, store) }
        }
        FormSection {
            row {
                ActionRow(if (store.phone) tr("Stop Using the VPN on This Phone…") else tr("Stop Using the VPN on This Computer…"), destructive = true) {
                    val servers = t.profiles.map { it.server }
                    val on = joinNames(servers)
                    // (Android goes on wanting a VPN that isn't there, and may block everything for it)
                    val kept = if (t.keptOn) "\n\n" + tr("Always-on VPN is on for VPN Sync. Turn it off in Android's VPN settings too, or this phone may be left without internet.") else ""
                    sheets.confirm(
                        if (store.phone) tr("Stop Using the VPN on This Phone?") else tr("Stop Using the VPN on This Computer?"),
                        when {
                            servers.size == 1 -> if (store.phone) tr("Its profile is removed from this phone. The device stays on %@.", on)
                                else tr("Its profile is removed from this computer. The device stays on %@.", on)
                            store.phone -> tr("Its profiles are removed from this phone. The devices stay on %@.", on)
                            else -> tr("Its profiles are removed from this computer. The devices stay on %@.", on)
                        } + kept,
                        tr("Stop Using"),
                    ) { t.stopUsing(); close() }
                }
            }
        }
    }
}
