// Two Servers in a Row, on a device's page and in its menu (app/TwoServersSheet.swift): it goes in through one server and
// comes out of another, so that neither knows both who it is and what it visits. What it does is in store/StoreRelay.kt.
package local.vpnsync.ui.devices

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.coroutines.cancellation.CancellationException
import local.vpnsync.model.StoreError
import local.vpnsync.model.TwoServers
import local.vpnsync.model.toolsTooOld
import local.vpnsync.store.RelayChange
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.relayOff
import local.vpnsync.store.relayOn
import local.vpnsync.store.said
import local.vpnsync.store.twoServers
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheet
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LocalWide
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.icon
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette
import local.vpnsync.ui.server.SmallButton
import local.vpnsync.ui.server.openSetUp
import local.vpnsync.ui.server.secondaryColor

internal class RelayModel(
    val sheets: Sheets, val store: Store, val server: String, val device: String, val live: ServerLive,
) {
    var me: Sheet? = null
    var two by mutableStateOf<TwoServers?>(null); private set
    /** The server couldn't be read. */
    var error by mutableStateOf<String?>(null); private set
    var needsTools by mutableStateOf(false); private set
    var loading by mutableStateOf(false); private set
    var entry by mutableStateOf(server); private set
    var exit by mutableStateOf(""); private set
    /** This device's way is being changed, from this sheet or from one that was closed since. */
    val working: Boolean get() = device in store.relayChanging
    var failed by mutableStateOf<String?>(null); private set
    /** What became of its port in a cloud firewall. */
    var said by mutableStateOf<String?>(null); private set

    val title: String get() = live.title(device)
    val servers: List<String> get() = store.servers.map { it.name }
    val way: TwoServers.Way? get() = two?.way(device)
    /** What's picked is what the device has already. */
    val isOn: Boolean get() = way?.let { it.entry == entry && it.exit == exit } ?: false
    /** On, and nothing gets through as it is, or nobody can say. */
    val stuck: Boolean get() = isOn && way?.let { it.broken || it.state == TwoServers.State.unknown } == true

    fun pickEntry(name: String) {
        entry = name; failed = null; said = null
        if (exit == name || exit.isEmpty()) exit = TwoServers.suggested(name, servers).orEmpty()
    }

    fun pickExit(name: String) { exit = name; failed = null; said = null }

    suspend fun start() { if (two == null && servers.size > 1) load() }

    suspend fun load() {
        if (loading) return
        loading = true; error = null; needsTools = false
        try {
            val now = store.twoServers(server)
            two = now
            entry = way?.entry ?: server
            exit = way?.exit ?: TwoServers.suggested(server, servers).orEmpty()
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            val why = said(e)
            needsTools = why == toolsTooOld(server)
            error = why
        } finally { loading = false }
    }

    /** Two servers for it, as picked; with [send], the setup link follows. */
    fun turnOn(send: Boolean) {
        val had = way
        val from = entry
        val to = exit
        val old = had?.takeIf { it.entry != from || it.exit != to }
        var read = from
        change(to, { read }) {
            // (in through another one until now: that one lets go of it first, and if it can't, nothing more is done)
            var left: String? = null
            if (old != null) {
                read = old.entry
                left = try { store.relayOff(old).said } catch (e: CancellationException) { throw e } catch (e: Exception) {
                    val why = said(e)
                    throw StoreError.Failed(if (old.entry in why) why else "${old.entry}: $why")
                }
                read = from
            }
            var now = store.relayOn(from, device, to)
            now = now.copy(said = listOfNotNull(left, now.said).joinToString(" ").ifEmpty { null })
            if (send && sheets.stack.any { it === me }) openSendProfile(sheets, store, to, device, title)
            now
        }
    }

    fun turnOff() {
        val had = way ?: return
        change(had.exit, { had.entry }) { store.relayOff(had) }
    }

    /** [read]: the server to ask how things are if it fails. */
    private fun change(out: String, read: () -> String, what: suspend () -> RelayChange) {
        if (working) return
        store.relayChanging.add(device); failed = null; said = null
        store.launchChange {
            try {
                val now = what()
                two = now.two
                said = now.said
                // (the device may be new on the way out, or gone from it)
                store.live[out]?.let { it.refreshDevices(); it.refreshUsage() }
            } catch (e: CancellationException) { throw e } catch (e: Exception) {
                failed = said(e)
                // (left meanwhile: said all the same)
                if (sheets.stack.none { it === me }) store.show(said(e))
                // what is, is read again: part of it may be done
                try { two = store.twoServers(read()) } catch (c: CancellationException) { throw c } catch (_: Exception) {}
            } finally { store.relayChanging.remove(device) }
        }
    }

    fun sendLink() = openSendProfile(sheets, store, exit, device, title)
}

internal fun openTwoServers(sheets: Sheets, store: Store, server: String, device: String, live: ServerLive) {
    val m = RelayModel(sheets, store, server, device, live)
    m.me = sheets.open(tr("Two Servers in a Row")) { TwoServersContent(m) }
}

@Composable
internal fun TwoServersContent(m: RelayModel) {
    val wide = LocalWide.current
    val sheet = LocalSheet.current
    LaunchedEffect(Unit) { m.start() }
    // (a change begun by a sheet that was closed: what it left is read once it's done)
    var waited by remember { mutableStateOf(false) }
    val busy = m.working
    val away = m.store.inBackground || m.store.locked
    LaunchedEffect(busy, away) { if (busy) waited = true else if (waited && !away) { waited = false; m.load() } }
    // a wide window's dialog is left with Cancel until the device goes this way; a phone's page has its own large heading,
    // so its bar names the device
    val bar = if (wide) tr("Two Servers in a Row") else m.title
    val leave = if (wide && m.servers.size > 1 && m.two != null && !m.isOn) tr("Cancel") else tr("Done")
    LaunchedEffect(bar, leave) { sheet?.title = bar; sheet?.dismissLabel = leave }
    Column(Modifier.fillMaxWidth().padding(top = 2.dp), verticalArrangement = Arrangement.spacedBy(if (wide) 12.dp else 14.dp)) {
        if (wide) {
            Text(m.title, fontSize = 14.sp, color = secondaryColor, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
        } else {
            Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(tr("Two Servers"), fontSize = 30.sp, lineHeight = 34.sp, fontWeight = FontWeight.Bold)
                Text(tr("In through one, out through the other"), fontSize = 15.sp, color = secondaryColor)
            }
        }
        when {
            m.servers.size < 2 -> Alone()
            m.two == null -> Asking(m)
            else -> Choices(m, wide)
        }
    }
}

@Composable
private fun Alone() {
    val orange = palette.warning
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(orange.copy(alpha = 0.14f)).padding(horizontal = 16.dp, vertical = 14.dp)
            .semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        LucideIcon("triangle-alert", size = 17.dp, tint = orange, modifier = Modifier.padding(top = 1.dp))
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(tr("This needs a second server"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(tr("One lets the device in, the other lets it out. A server in another country helps most."), fontSize = 14.sp, lineHeight = 19.sp, color = secondaryColor)
        }
    }
}

@Composable
private fun Asking(m: RelayModel) {
    val error = m.error
    Card(padding = 0.dp) {
        if (error == null) ProgressRow(tr("Asking %@…", m.server))
        else Column(RowPadding.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(error, fontSize = 14.sp, lineHeight = 19.sp, textAlign = TextAlign.Center, color = if (m.needsTools) MaterialTheme.colorScheme.onSurface else palette.danger)
            if (m.needsTools) SmallButton(tr("Set Up…")) { m.sheets.close(m.me); openSetUp(m.sheets, m.store, m.server, toolsOnly = true) }
            else SmallButton(tr("Try Again"), enabled = !m.loading) { m.store.launchWork { m.load() } }
        }
    }
}

@Composable
private fun Choices(m: RelayModel, wide: Boolean) {
    val others = m.servers.filter { it != m.entry }
    if (wide) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Picker(tr("In through"), m.entry, m.servers, !m.working, "relay-entry", Modifier.weight(1f), m::pickEntry)
            Picker(tr("Out through"), m.exit, others, !m.working, "relay-exit", Modifier.weight(1f), m::pickExit)
        }
        Across(m)
        Card(radius = 16.dp, padding = 0.dp) {
            Fact("person", tr("%@ knows your address, not the sites", m.entry), tr("It passes sealed packets on and can't open them."))
            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
            Fact("globe", tr("%@ knows the sites, not your address", m.exit), tr("All it sees of you is %@.", m.entry))
            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
            Fact("clock", tr("A little slower"), tr("Every page takes the longer way, and the data counts on both servers."))
        }
    } else {
        Down(m)
        Picker(tr("In through"), m.entry, m.servers, !m.working, "relay-entry", Modifier.fillMaxWidth(), m::pickEntry)
        Picker(tr("Out through"), m.exit, others, !m.working, "relay-exit", Modifier.fillMaxWidth(), m::pickExit)
    }
    m.failed?.let { Text(it, fontSize = 13.sp, lineHeight = 17.sp, color = palette.danger, modifier = Modifier.padding(horizontal = 6.dp)) }
    m.said?.let { Text(it, fontSize = 13.sp, lineHeight = 17.sp, color = secondaryColor, modifier = Modifier.padding(horizontal = 6.dp)) }
    Actions(m, wide)
}

/** Where the device has got to, and what can be done: along the bottom of a wide window, one below another on a phone. */
@Composable
private fun Actions(m: RelayModel, wide: Boolean) {
    val sheets = LocalSheets.current
    val way = m.way
    val on = m.isOn && way != null
    val again = on && way?.broken == true
    val status: @Composable (Modifier) -> Unit = { modifier ->
        val text = if (on) way!!.say(m.store.clock()) else tr("The device needs this new profile once.")
        val color = if (again) palette.warning else secondaryColor
        Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp, if (wide) Alignment.Start else Alignment.CenterHorizontally)) {
            if (m.working) Spinner()
            Text(text, fontSize = if (wide) 12.sp else 14.sp, lineHeight = 18.sp, color = color, textAlign = if (wide) TextAlign.Start else TextAlign.Center, modifier = Modifier.weight(1f, fill = false))
        }
    }
    val main: @Composable (Modifier) -> Unit = { modifier ->
        Button(
            { if (again) m.turnOn(send = false) else if (on) m.sendLink() else m.turnOn(send = true) },
            enabled = !m.working && m.exit.isNotEmpty(), colors = mainButtonColors(), modifier = modifier.testTag("relay-main"),
        ) {
            if (!again) LucideIcon("link", size = 15.dp, modifier = Modifier.padding(end = 7.dp))
            Text(if (again) tr("Set Up Again") else tr("Send Setup Link"), fontSize = if (wide) 14.sp else 16.sp, fontWeight = FontWeight.SemiBold)
        }
    }
    val one: @Composable (Modifier) -> Unit = { modifier ->
        if (on) Button(
            colors = ButtonDefaults.buttonColors(containerColor = palette.track, contentColor = MaterialTheme.colorScheme.onSurface),
            onClick = {
                sheets.confirm(
                    tr("Back to one server?"), tr("The profile that leads through both stops working. The device's other profiles go on as they are."),
                    tr("Use One Server"), destructive = false,
                ) { m.turnOff() }
            },
            enabled = !m.working, modifier = modifier.testTag("relay-off"),
        ) { Text(tr("Use One Server…"), fontSize = if (wide) 14.sp else 16.sp, fontWeight = FontWeight.SemiBold) }
    }
    if (wide) {
        Row(Modifier.fillMaxWidth().padding(start = 6.dp, top = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            status(Modifier.weight(1f))
            one(Modifier.heightIn(min = 32.dp))
            main(Modifier.heightIn(min = 32.dp))
        }
    } else {
        Column(Modifier.fillMaxWidth().padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            status(Modifier.fillMaxWidth())
            main(Modifier.fillMaxWidth().heightIn(min = 50.dp))
            one(Modifier.fillMaxWidth().heightIn(min = 46.dp))
            Text(tr("A little slower, and the data counts on both servers."), fontSize = 13.sp, lineHeight = 18.sp, color = secondaryColor, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
        }
    }
}

@Composable
private fun Picker(title: String, value: String, from: List<String>, enabled: Boolean, tag: String, modifier: Modifier, pick: (String) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val wide = LocalWide.current
    Card(modifier, radius = if (wide) 14.dp else 18.dp, padding = 0.dp) {
        Row(
            Modifier.fillMaxWidth().clickable(enabled, role = Role.DropdownList) { menu = true }.testTag(tag)
                .semantics(mergeDescendants = true) { contentDescription = title; stateDescription = value }
                .padding(start = if (wide) 14.dp else 16.dp, end = if (wide) 8.dp else 10.dp, top = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(title, fontSize = if (wide) 13.sp else 16.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
            // (a server's long name is cut short, not the title beside it)
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
                Row(
                    Modifier.clip(RoundedCornerShape(10.dp)).background(palette.track).heightIn(min = if (wide) 30.dp else 42.dp).padding(horizontal = if (wide) 10.dp else 12.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Text(value, fontSize = if (wide) 13.sp else 16.sp, fontWeight = FontWeight.SemiBold, color = palette.accentInk, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    LucideIcon("chevron-down", size = 14.dp, tint = palette.accentInk)
                }
                Menu(menu, { menu = false }) {
                    for (s in from) DropdownMenuItem({ Text(s) }, onClick = { menu = false; pick(s) })
                }
            }
        }
    }
}

/** The route's colour: grey until it's on, orange when nothing gets through. */
@Composable
private fun routeColor(m: RelayModel) = if (!m.isOn) MaterialTheme.colorScheme.outlineVariant else if (m.stuck) palette.warning else palette.online

@Composable
private fun Stop(icon: String, size: Int, color: Color) {
    Box(Modifier.size(size.dp).clip(CircleShape).background(palette.track).border(2.dp, color, CircleShape), contentAlignment = Alignment.Center) {
        LucideIcon(icon, size = (size * 0.45f).dp)
    }
}

/** The way there, from left to right. */
@Composable
private fun Across(m: RelayModel) {
    val stops = listOf(
        Triple(m.live.kind(m.device).icon(), m.title, "WireGuard"),
        Triple("server", m.entry, tr("the way in")),
        Triple("server", m.exit, tr("the way out")),
        Triple("globe", tr("Websites"), tr("see %@", m.exit)),
    )
    val color = routeColor(m)
    Card(radius = 16.dp, padding = 0.dp) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 16.dp).drawBehind {
                val each = size.width / stops.size
                val clear = 26.dp.toPx() + 8.dp.toPx()
                for (i in 0 until stops.size - 1) {
                    val from = Offset(each * (i + 0.5f) + clear, 26.dp.toPx())
                    drawLine(color, from, Offset(each * (i + 1.5f) - clear, from.y), strokeWidth = 3.dp.toPx(), cap = StrokeCap.Round)
                }
            },
            verticalAlignment = Alignment.Top,
        ) {
            for (s in stops) {
                Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Stop(s.first, 52, color)
                    Text(s.second, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 5.dp, start = 4.dp, end = 4.dp))
                    Text(s.third, fontSize = 12.sp, lineHeight = 16.sp, color = secondaryColor, textAlign = TextAlign.Center)
                }
            }
        }
    }
}

/** The same from top to bottom, on a phone, saying what each one knows. */
@Composable
private fun Down(m: RelayModel) {
    val stops = listOf(
        Triple(m.live.kind(m.device).icon(), m.title, tr("On WireGuard")),
        Triple("server", m.entry, tr("Knows your address, not the sites")),
        Triple("server", m.exit, tr("Knows the sites, not your address")),
        Triple("globe", tr("Websites"), tr("See %@'s address", m.exit)),
    )
    val color = routeColor(m)
    Card(radius = 20.dp, padding = 0.dp) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 18.dp)) {
            for ((i, s) in stops.withIndex()) {
                val last = i == stops.lastIndex
                Row(Modifier.height(IntrinsicSize.Min).semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    Column(Modifier.fillMaxHeight(), horizontalAlignment = Alignment.CenterHorizontally) {
                        Stop(s.first, 46, color)
                        if (!last) Box(Modifier.weight(1f).width(3.dp).background(color))
                    }
                    Column(Modifier.weight(1f).heightIn(min = if (last) 46.dp else 68.dp).padding(top = 3.dp, bottom = if (last) 0.dp else 18.dp)) {
                        Text(s.second, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(s.third, fontSize = 14.sp, lineHeight = 18.sp, color = secondaryColor)
                    }
                }
            }
        }
    }
}

@Composable
private fun Fact(icon: String, title: String, text: String) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(34.dp).clip(RoundedCornerShape(10.dp)).background(palette.track), contentAlignment = Alignment.Center) {
            LucideIcon(icon, size = 17.dp, tint = palette.accentInk)
        }
        Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(title, fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold)
            Text(text, fontSize = 13.sp, lineHeight = 17.sp, color = secondaryColor)
        }
    }
}
