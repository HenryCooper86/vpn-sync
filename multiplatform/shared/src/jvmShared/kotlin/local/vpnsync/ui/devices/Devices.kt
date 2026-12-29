// The Devices tab: who is on the server, online first or under their person, with pause and remove (DevicesList and
// DeviceRow in DeviceViews.swift). The device's own sheet is in DeviceSheet.kt.
package local.vpnsync.ui.devices

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.model.DeviceInfo
import local.vpnsync.model.DeviceUsage
import local.vpnsync.model.formatBytes
import local.vpnsync.model.formatRate
import local.vpnsync.model.listSep
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.DeviceAvatar
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.PausedBadge
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.Switch
import local.vpnsync.ui.UsageMeter
import local.vpnsync.ui.palette
import local.vpnsync.ui.relative

fun openGuestPass(sheets: Sheets, store: Store, name: String, live: ServerLive) = openGuestPassSheet(sheets, store, name, live)

private sealed class Group {
    object All : Group()
    object Online : Group()
    object Offline : Group()
    class Person(val name: String?) : Group()
}

private class DeviceGroup(val kind: Group, val devices: List<DeviceInfo>)

/** The Devices tab: the list, selecting and removing several, pause/resume; a device opens its sheet. */
@Composable
fun DevicesTab(store: Store, name: String, live: ServerLive) {
    val sheets = LocalSheets.current
    var selecting by remember { mutableStateOf(false) }
    var selection by remember { mutableStateOf(setOf<String>()) }
    var busy by remember { mutableStateOf<String?>(null) }

    val all = live.allDevices
    val people = live.usage?.people ?: emptyList()
    val grouped = store.groupByPerson && people.isNotEmpty() && !selecting

    fun remove(names: List<String>) {
        busy = if (names.size == 1) tr("Removing %@…", names[0]) else tr("Removing %lld devices…", names.size)
        store.launchChange {
            try { if (live.remove(names)) { selecting = false; selection = emptySet() } } finally { busy = null }
        }
    }

    fun askRemove(names: List<String>) {
        val list = names.take(6).joinToString(listSep) + if (names.size > 6) "…" else ""
        sheets.confirm(
            if (names.size == 1) tr("Remove %@?", names[0]) else tr("Remove %lld devices: %@?", names.size, list),
            listOfNotNull(
                tr("Their OpenVPN certificates are revoked, WireGuard peers removed. Their profiles stop working. This can't be undone."),
                store.thisDevice?.blockStays(store, live.name, names),
            ).joinToString("\n\n"),
            if (names.size == 1) tr("Remove %@", names[0]) else tr("Remove %lld Devices", names.size),
        ) { remove(names) }
    }

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (all.isEmpty()) {
            Card { Text(if (live.link == ServerLive.Link.Live) tr("No devices on this server yet.") else tr("Loading devices…"), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            return@Column
        }
        // the group switch, Select, or the select bar
        if (selecting) {
            Card(radius = 22.dp, padding = 8.dp) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TextButton({ selecting = false; selection = emptySet() }) { Text(tr("Cancel")) }
                    TextButton({ selection = if (selection.size == all.size) emptySet() else all.map { it.name }.toSet() }) {
                        Text(if (selection.size == all.size) tr("Select None") else tr("Select All"))
                    }
                    Spacer(Modifier.weight(1f))
                    Button(
                        { askRemove(all.map { it.name }.filter { it in selection }) }, enabled = selection.isNotEmpty() && busy == null,
                        colors = ButtonDefaults.buttonColors(containerColor = palette.dangerFill, contentColor = androidx.compose.ui.graphics.Color.White),
                    ) {
                        LucideIcon("trash", size = 16.dp)
                        Text(tr("Remove %lld…", selection.size), modifier = Modifier.padding(start = 6.dp))
                    }
                }
            }
        } else {
            // (its text starts where the cards' text does, 15 dp in, and Select's label ends where theirs do: the
            // button's own 12 dp padding plus 3)
            Row(Modifier.fillMaxWidth().padding(start = 15.dp, end = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                if (people.isNotEmpty()) {
                    Text(tr("Group by person"), fontSize = 14.sp)
                    Spacer(Modifier.weight(1f))
                    Switch(store.groupByPerson, { store.groupByPerson = it })
                    Spacer(Modifier.padding(start = 8.dp))
                } else Spacer(Modifier.weight(1f))
                TextButton({ selecting = true }) {
                    LucideIcon("checkmark.circle", size = 16.dp)
                    Text(tr("Select"), modifier = Modifier.padding(start = 6.dp))
                }
            }
        }
        busy?.let { b -> Card(radius = 22.dp, padding = 4.dp) { ProgressRow(b) } }

        val groups: List<DeviceGroup> = run {
            if (grouped) {
                val of = live.usage?.person ?: emptyMap()
                (people.map { p -> DeviceGroup(Group.Person(p.name), all.filter { of[it.name] == p.name }) } +
                    DeviceGroup(Group.Person(null), all.filter { of[it.name] == null })).filter { it.devices.isNotEmpty() }
            } else {
                val on = all.filter { live.isOnline(it.name) }
                val off = all.filter { !live.isOnline(it.name) }
                if (live.lastSnapshot == null || on.isEmpty() || off.isEmpty()) listOf(DeviceGroup(Group.All, all))
                else listOf(DeviceGroup(Group.Online, on), DeviceGroup(Group.Offline, off))
            }
        }
        for (g in groups) {
            Card(radius = 22.dp, padding = 8.dp) {
                when (val k = g.kind) {
                    Group.All -> {}
                    Group.Online -> CountHeader(tr("Online"), g.devices.size)
                    Group.Offline -> CountHeader(tr("Offline"), g.devices.size)
                    is Group.Person -> PersonHeader(live, k.name)
                }
                g.devices.forEachIndexed { i, d ->
                    DeviceListRow(store, name, live, d, selecting, d.name in selection, showPerson = !grouped,
                        onToggle = { selection = if (d.name in selection) selection - d.name else selection + d.name },
                        onRemove = { askRemove(listOf(d.name)) })
                    if (i < g.devices.size - 1) HorizontalDivider(Modifier.padding(start = 56.dp), thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                }
            }
        }
    }
}

@Composable
private fun CountHeader(title: String, count: Int) {
    Row(Modifier.padding(start = 8.dp, top = 6.dp, bottom = 2.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text("$count", fontSize = 13.sp, fontWeight = FontWeight.Medium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun PersonHeader(live: ServerLive, person: String?) {
    Row(Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, top = 6.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(person ?: tr("No person"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        val u = live.usage
        if (person != null && u != null) {
            val sum = u.usageOfPerson(person)
            Text(tr("%@ this month", formatBytes(sum.month)), fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            u.personLimits[person]?.tightest(sum)?.let { UsageMeter(it.fraction, width = 40.dp) }
        }
    }
}

/** One row of the list: tap opens the device (or ticks it while selecting); a long press has Pause, Resume and Remove. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun DeviceListRow(
    store: Store, server: String, live: ServerLive, d: DeviceInfo, selecting: Boolean, selected: Boolean, showPerson: Boolean,
    onToggle: () -> Unit, onRemove: () -> Unit,
) {
    val sheets = LocalSheets.current
    var menu by remember { mutableStateOf(false) }
    val paused = live.usage?.paused?.get(d.name)
    Box {
        Row(
            Modifier.fillMaxWidth().combinedClickable(
                role = Role.Button,
                onClick = { if (selecting) onToggle() else openDevice(sheets, store, server, d.name, live) },
                onLongClick = { if (!selecting) menu = true },
            ),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (selecting) Box(Modifier.padding(start = 8.dp)) { Tick(selected) }
            DeviceRow(store, d, live, showChevron = !selecting, showPerson = showPerson)
        }
        Menu(menu, { menu = false }) {
            DropdownMenuItem(text = { Text(tr("Open")) }, leadingIcon = { LucideIcon("info.circle", size = 18.dp) },
                onClick = { menu = false; openDevice(sheets, store, server, d.name, live) })
            if (paused == null) {
                DropdownMenuItem(text = { Text(tr("Pause Internet")) }, leadingIcon = { LucideIcon("pause", size = 18.dp) },
                    onClick = { menu = false; store.launchChange { live.setPaused(d.name, true) } })
            } else if (paused.reason != "expired") {
                DropdownMenuItem(text = { Text(tr("Resume Internet")) }, leadingIcon = { LucideIcon("play", size = 18.dp) },
                    onClick = { menu = false; store.launchChange { live.setPaused(d.name, false) } })
            }
            DropdownMenuItem(text = { Text(tr("Choose Sites…")) }, leadingIcon = { LucideIcon("globe", size = 18.dp) },
                onClick = { menu = false; openSites(sheets, store, server, d.name, live) })
            DropdownMenuItem(text = { Text(tr("Two Servers in a Row…")) }, leadingIcon = { LucideIcon("server.rack", size = 18.dp) },
                onClick = { menu = false; openTwoServers(sheets, store, server, d.name, live) })
            if (!store.platform.tv) DropdownMenuItem(text = { Text(tr("Send to TV…")) }, leadingIcon = { LucideIcon("tv", size = 18.dp) },
                onClick = { menu = false; openSendToTv(sheets, store, server, d.name) })
            HorizontalDivider()
            DropdownMenuItem(text = { Text(tr("Remove %@…", d.name), color = palette.danger) }, leadingIcon = { LucideIcon("trash", size = 18.dp, tint = palette.danger) },
                onClick = { menu = false; onRemove() })
        }
    }
}

/** A device in a list: its avatar, name, where it is connected from, usage, rules and speed. */
@Composable
internal fun DeviceRow(store: Store, device: DeviceInfo, live: ServerLive, showChevron: Boolean = true, showPerson: Boolean = false) {
    val n = device.name
    val online = live.isOnline(n)
    val dimmed = !online && live.lastSnapshot != null
    val secondary = MaterialTheme.colorScheme.onSurfaceVariant
    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp, horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.alpha(if (dimmed) 0.6f else 1f)) { DeviceAvatar(live.kind(n), online, name = n) }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(live.title(n), fontSize = 16.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.alpha(if (dimmed) 0.85f else 1f))
                if (live.title(n) != n) Text(n, fontSize = 12.sp, lineHeight = 15.sp, color = secondary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                live.usage?.paused?.get(n)?.let { PausedBadge(it) }
            }
            Text(
                live.via(n) ?: live.lastSeen(n)?.let { tr("Last seen %@", relative(it, store.clock())) } ?: tr("Not connected"),
                fontSize = 12.sp, lineHeight = 15.sp, color = if (online) MaterialTheme.colorScheme.onSurface else secondary, maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            UsageLine(live, n)
            RulesLine(live, n, showPerson)
        }
        val r = live.rates[n]
        if (online && r != null) {
            // (as wide as the wider line: both arrows sit at its start, one above the other)
            Column(Modifier.width(IntrinsicSize.Max).widthIn(min = 62.dp), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Speed(r.down, "arrow.down", MaterialTheme.colorScheme.onSurface)
                Speed(r.up, "arrow.up", secondary)
            }
        }
        if (showChevron) LucideIcon("chevron.right", size = 14.dp, tint = MaterialTheme.colorScheme.outline)
    }
}

@Composable
private fun Speed(rate: Double, symbol: String, color: androidx.compose.ui.graphics.Color) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        LucideIcon(symbol, size = 10.dp, tint = color)
        Text(formatRate(rate), fontSize = 11.sp, lineHeight = 14.sp, fontWeight = FontWeight.Medium, color = color, maxLines = 1, softWrap = false,
            textAlign = androidx.compose.ui.text.style.TextAlign.End, modifier = Modifier.weight(1f))
    }
}

@Composable
private fun UsageLine(live: ServerLive, n: String) {
    val usage = live.usage
    val u = usage?.usage?.get(n)
    val l = usage?.limits?.get(n)
    if (u == null && l == null) return
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(tr("%@ today, %@ this month", formatBytes(u?.today ?: 0), formatBytes(u?.month ?: 0)), fontSize = 11.sp, lineHeight = 14.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        l?.tightest(u ?: DeviceUsage())?.let { UsageMeter(it.fraction, width = 40.dp) }
    }
    usage?.expiryNote(n)?.let { last ->
        Text(last.text, fontSize = 11.sp, lineHeight = 14.sp, color = if (last.soon) palette.warning else MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Who uses it, its speed cap, its internet hours, its limit of places, and from how many it's in use now. */
@Composable
private fun RulesLine(live: ServerLive, n: String, showPerson: Boolean) {
    val usage = live.usage
    val person = if (showPerson) usage?.person?.get(n) else null
    val cap = usage?.caps?.get(n)
    val hours = usage?.hours?.get(n)
    if (person != null || cap != null) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (person != null) Small(person, "person")
            if (cap != null) Small(cap.summary, "speedometer")
        }
    }
    if (hours != null) Small(hours.summary, "clock")
    usage?.places?.get(n)?.let { Small(it.summary, "mappin.and.ellipse") }
    usage?.inUse?.get(n)?.let { Text(it.label, fontSize = 11.sp, lineHeight = 14.sp, color = palette.warning) }
}

@Composable
private fun Small(text: String, symbol: String) {
    Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        LucideIcon(symbol, size = 11.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 1.dp))
        Text(text, fontSize = 11.sp, lineHeight = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
    }
}
