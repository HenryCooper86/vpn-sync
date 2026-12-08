// The Activity tab (ActivitySection in ios/VPNSyncPhone/Views/TrafficActivity.swift) and what other screens call
// of this package. The Traffic tab is in TrafficTab.kt, the report in Report.kt.
package local.vpnsync.ui.traffic

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import java.time.Instant
import local.vpnsync.model.LiveEvent
import local.vpnsync.model.UsageEvent
import local.vpnsync.model.shortTime
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.StatusDot
import local.vpnsync.ui.palette

/** How many events the Activity tab's title shows ("Activity (3)"): connects, disconnects and limit events. */
fun activityCount(live: ServerLive): Int = live.events.size + live.usageEvents.size

private sealed class Item(val time: Instant) {
    class Conn(val e: LiveEvent) : Item(e.time)
    class Limit(val e: UsageEvent) : Item(e.time)
}

/** Connects, disconnects and limit events while the app is open (newest first), and the way into the 24-hour report. */
@Composable
fun ActivityTab(store: Store, name: String, live: ServerLive) {
    val sheets = LocalSheets.current
    val items = (live.events.map { Item.Conn(it) } + live.usageEvents.map { Item.Limit(it) }).sortedByDescending { it.time }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Card(radius = 16.dp, padding = 0.dp) {
            Row(
                Modifier.fillMaxWidth().clickable { openServerReport(sheets, store, name, live) }.padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                LucideIcon("chart.bar.doc.horizontal", size = 18.dp, tint = MaterialTheme.colorScheme.primary)
                Text(tr("Last 24 Hours"), style = Ty.subheadSemi, color = MaterialTheme.colorScheme.primary, modifier = Modifier.weight(1f))
                LucideIcon("chevron.right", size = 16.dp, tint = palette.secondary)
            }
        }
        if (items.isEmpty()) {
            Card { Text(tr("Connects, disconnects and usage-limit events show up here while the app is open."), style = Ty.callout, color = palette.secondary) }
        } else {
            Card(radius = 22.dp, padding = 14.dp) {
                items.forEachIndexed { i, item ->
                    if (i > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    EventRow(live, item)
                }
            }
        }
    }
}

@Composable
private fun EventRow(live: ServerLive, item: Item) {
    val p = palette
    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(shortTime(item.time), style = Ty.caption.merge(Ty.digits), color = p.secondary, modifier = Modifier.width(64.dp).padding(top = 2.dp))
        when (item) {
            is Item.Conn -> {
                val e = item.e
                Column(Modifier.padding(top = 5.dp)) { StatusDot(if (e.connected) p.online else p.secondary, on = e.connected, size = 7.dp) }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(who(live.title(e.device), if (e.connected) tr("connected") else tr("disconnected")), style = Ty.subhead)
                    Text(if (e.ip == "-") e.vpn else tr("%@ from %@", e.vpn, e.ip), style = Ty.caption, color = p.secondary)
                }
            }
            is Item.Limit -> {
                val e = item.e
                Column(Modifier.padding(top = 3.dp)) { LucideIcon(limitIcon(e.kind), size = 13.dp, tint = limitColor(e.kind)) }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(who(live.title(e.device), e.text), style = Ty.subhead)
                    if (e.detail.isNotEmpty()) Text(e.detail, style = Ty.caption, color = p.secondary)
                }
            }
        }
    }
}

/** "**tv** connected". */
private fun who(device: String, what: String) = buildAnnotatedString {
    withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(device) }
    append(" ")
    append(what)
}

private fun limitIcon(k: UsageEvent.Kind): String = when (k) {
    UsageEvent.Kind.nearing, UsageEvent.Kind.reached, UsageEvent.Kind.limitSet, UsageEvent.Kind.limitRemoved -> "gauge.with.dots.needle.67percent"
    UsageEvent.Kind.paused -> "pause.fill"
    UsageEvent.Kind.resumed -> "checkmark.circle.fill"
}

@Composable
private fun limitColor(k: UsageEvent.Kind): Color = when (k) {
    UsageEvent.Kind.nearing, UsageEvent.Kind.paused -> palette.warning
    UsageEvent.Kind.reached -> palette.danger
    UsageEvent.Kind.resumed -> palette.online
    UsageEvent.Kind.limitSet, UsageEvent.Kind.limitRemoved -> palette.secondary
}

/** The 24-hour (3-day, 7-day) report for the server, as a sheet. */
fun openServerReport(sheets: Sheets, store: Store, name: String, live: ServerLive) = openReportSheet(sheets, store, name, live)

/** A device's report, inside its device sheet: the verdict and timeline, and the way into the detail. */
@Composable
fun DeviceReportSection(store: Store, name: String, live: ServerLive, device: String) = DeviceReportEntry(store, name, live, device)
