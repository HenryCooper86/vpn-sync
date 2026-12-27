// The Traffic tab (ios/VPNSyncPhone/Views/TrafficActivity.swift's TrafficSection): the speed chart, link quality,
// the server today and this month, traffic by hour, data per device (or person), the server per day, Share CSV.
package local.vpnsync.ui.traffic

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.vpnsync.model.DeviceUsage
import local.vpnsync.model.ServerTotals
import local.vpnsync.model.UsageState
import local.vpnsync.model.formatBytes
import local.vpnsync.model.formatRate
import local.vpnsync.model.joinNames
import local.vpnsync.model.portLabel
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.UsageMeter
import local.vpnsync.ui.palette

private enum class Period { Today, Month }
private enum class GroupMode { Devices, People }

@Composable
fun TrafficTab(store: Store, name: String, live: ServerLive) {
    var period by remember(name) { mutableStateOf(Period.Month) }
    var group by remember(name) { mutableStateOf(GroupMode.Devices) }
    var selectedDevice by remember(name) { mutableStateOf<String?>(null) }
    var pickedDay by remember(name) { mutableStateOf<String?>(null) }

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        SpeedCard(live, selectedDevice) { selectedDevice = null }
        LinkQualityCard(live)
        live.totals?.let { TotalsCard(live, it, period == Period.Month) }
        HourlyCard(live)
        PerDeviceCard(live, period, { period = it }, group, { group = it }, selectedDevice) { selectedDevice = if (selectedDevice == it) null else it }
        TrendsCard(live)
        if (live.days.isNotEmpty()) PerDayCard(store, live, pickedDay) { pickedDay = it }
        if (!store.platform.tv) ExportCard(store, live)
    }
}

// MARK: speed

@Composable
private fun SpeedCard(live: ServerLive, device: String?, onClear: () -> Unit) {
    val p = palette
    val pts = if (device != null) live.deviceHistory[device] ?: emptyList() else live.history
    val last = pts.lastOrNull()
    Card {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(tr("Speed"), style = Ty.headline)
            if (device != null) {
                val accent = MaterialTheme.colorScheme.primary
                Row(
                    Modifier.clip(CircleShape).background(accent.copy(alpha = 0.14f)).clickable(onClick = onClear).padding(horizontal = 8.dp, vertical = 3.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(live.title(device), style = Ty.captionMedium, color = accent, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    LucideIcon("xmark.circle.fill", size = 12.dp, tint = accent)
                }
            }
            Spacer(Modifier.weight(1f))
            Secondary(tr("last 15 minutes"))
        }
        Gap(10)
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Legend(p.download, tr("Download"), last?.let { formatRate(it.down) } ?: "–")
            Legend(p.upload, tr("Upload"), last?.let { formatRate(it.up) } ?: "–")
        }
        Gap(10)
        if (pts.size > 1) SpeedChart(pts)
        else Box60 {
            Secondary(if (device != null) tr("No live speed samples for this device yet.") else tr("Collecting…"))
        }
    }
}

@Composable
private fun Box60(content: @Composable () -> Unit) =
    androidx.compose.foundation.layout.Box(Modifier.fillMaxWidth().height(60.dp), contentAlignment = Alignment.CenterStart) { content() }

@Composable
private fun Legend(color: Color, title: String, value: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Spacer(Modifier.width(12.dp).height(4.dp).clip(CircleShape).background(color))
        Secondary(title)
        Text(value, style = Ty.captionSemi)
    }
}

// MARK: link quality

@Composable
private fun LinkQualityCard(live: ServerLive) {
    val p = palette
    val q = live.linkQualityHistory
    val reach = live.reach
    val blocked = (reach?.silent ?: emptyList()).filter { !live.notRunning(it.vpn) }
    if (q.isEmpty() && reach == null) return
    Card {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            LucideIcon("waveform.path.ecg", size = 16.dp)
            Text(tr("Link quality"), style = Ty.subheadSemi)
            Spacer(Modifier.weight(1f))
            reach?.bestLatencyMs?.let { Secondary(tr("%lld ms", it), Ty.captionSemi) }
            q.lastOrNull()?.let { l ->
                Text(tr("%.1f%% retransmits", l.retransmitPct), style = Ty.captionSemi, color = retransmitColor(l.retransmitPct))
            }
        }
        if (q.size >= 2) {
            Gap(8)
            LinkChart(q, retransmitColor(q.last().retransmitPct))
        }
        if (blocked.isNotEmpty()) {
            Gap(8)
            val names = joinNames(blocked.map { "${portLabel(it.vpn)} ${it.proto.uppercase()} ${it.port}" })
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LucideIcon("exclamationmark.triangle.fill", size = 16.dp, tint = p.warning)
                Text(tr("Blocked on this network: %@. Try Reality, AmneziaWG, or another server.", names), style = Ty.caption, color = p.warning)
            }
        }
    }
}

@Composable
private fun retransmitColor(pct: Double): Color = when {
    pct >= 3 -> palette.danger
    pct >= 1 -> palette.warning
    else -> palette.online
}

// MARK: totals

@Composable
private fun TotalsCard(live: ServerLive, t: ServerTotals, month: Boolean) {
    val counted = live.usage?.totalUsage ?: DeviceUsage()
    val uncounted = UsageState.uncountedBytes(
        serverRx = if (month) t.monthRx else t.todayRx,
        serverTx = if (month) t.monthTx else t.todayTx,
        countedVPN = if (month) counted.month else counted.today,
    )
    Card {
        Row(Modifier.fillMaxWidth()) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Secondary(tr("Server today"))
                Text(formatBytes(t.todayRx + t.todayTx), style = Ty.title3)
                Secondary(tr("In %@ · Out %@", formatBytes(t.todayRx), formatBytes(t.todayTx)), Ty.caption2.merge(Ty.digits))
            }
            Column(Modifier.weight(1f), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Secondary(tr("This month"))
                Text(formatBytes(t.monthRx + t.monthTx), style = Ty.title3)
                Secondary(tr("In %@ · Out %@", formatBytes(t.monthRx), formatBytes(t.monthTx)), Ty.caption2.merge(Ty.digits))
            }
        }
        if (uncounted > 0) {
            Gap(8)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Dot(palette.other)
                Secondary(
                    if (month) tr("Other / uncounted this month: ~%@", formatBytes(uncounted)) else tr("Other / uncounted today: ~%@", formatBytes(uncounted)),
                    Ty.caption.merge(Ty.digits),
                )
            }
        }
    }
}

// MARK: by hour

@Composable
private fun HourlyCard(live: ServerLive) {
    val u = live.usage ?: return
    if (u.hourly.isEmpty()) return
    val series = u.hourlySeries
    val peak = series.maxByOrNull { it.total }
    Card {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(tr("Traffic by hour (today)"), style = Ty.headline, modifier = Modifier.weight(1f))
            if (peak != null && peak.total > 0) Secondary(tr("Peak %@: %@", peak.label, formatBytes(peak.total)), Ty.captionSemi)
        }
        Gap(8)
        HourChart(series)
    }
}

// MARK: per device

@Composable
private fun PerDeviceCard(
    live: ServerLive, period: Period, onPeriod: (Period) -> Unit, group: GroupMode, onGroup: (GroupMode) -> Unit,
    selected: String?, onSelect: (String) -> Unit,
) {
    val p = palette
    val month = period == Period.Month
    val usage = live.usage
    val hasPeople = usage?.people?.isNotEmpty() ?: false
    val showPeople = hasPeople && group == GroupMode.People
    fun amount(u: DeviceUsage) = if (month) u.month else u.today
    val deviceRows = (usage?.usage ?: emptyMap()).entries.filter { amount(it.value) > 0 }.sortedByDescending { amount(it.value) }
    val peopleRows = if (showPeople) usage?.personRows(month) ?: emptyList() else emptyList()
    val top = maxOf(
        if (showPeople) peopleRows.maxOfOrNull { amount(it.usage) } ?: 1L else deviceRows.firstOrNull()?.let { amount(it.value) } ?: 1L, 1L)
    Card {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(if (month) tr("Data this month") else tr("Data today"), style = Ty.headline, modifier = Modifier.weight(1f))
            Segmented(listOf(Period.Today to tr("Today"), Period.Month to tr("Month")), period, onPeriod)
        }
        if (hasPeople) {
            Gap(12)
            Segmented(listOf(GroupMode.Devices to tr("Devices"), GroupMode.People to tr("People")), group, onGroup, Modifier.fillMaxWidth(), fill = true)
        }
        Gap(12)
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (showPeople) {
                if (peopleRows.isEmpty()) Secondary(if (month) tr("No data yet this month.") else tr("No data yet today."))
                for (row in peopleRows) {
                    val u = row.usage
                    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            LucideIcon(if (row.name == null) "rectangle.stack" else "person.fill", size = 13.dp, tint = p.secondary)
                            Text(row.name ?: tr("Other devices"), style = Ty.subhead.copy(fontWeight = androidx.compose.ui.text.font.FontWeight.Medium))
                            Secondary(if (row.deviceCount == 1) tr("1 device") else tr("%lld devices", row.deviceCount))
                            Spacer(Modifier.weight(1f))
                            Text(formatBytes(amount(u)), style = Ty.subhead.merge(Ty.digits))
                        }
                        SplitBar(if (month) u.monthDown else u.todayDown, if (month) u.monthUp else u.todayUp, amount(u), top)
                        row.limit?.tightest(u)?.let { t -> LimitLine(t.fraction, t.text) }
                    }
                }
            } else {
                if (deviceRows.isEmpty()) {
                    Secondary(if (usage == null) tr("Waiting for the server's usage report…") else if (month) tr("No data yet this month.") else tr("No data yet today."))
                }
                for ((n, u) in deviceRows) {
                    val isSelected = selected == n
                    Column(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp))
                            .background(if (isSelected) MaterialTheme.colorScheme.primary.copy(alpha = 0.12f) else Color.Transparent)
                            .clickable { onSelect(n) }.padding(horizontal = 8.dp, vertical = 6.dp),
                        verticalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(live.title(n), style = Ty.subhead.copy(fontWeight = androidx.compose.ui.text.font.FontWeight.Medium), modifier = Modifier.weight(1f, fill = false), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                if (usage?.paused?.get(n) != null) LucideIcon("pause.circle.fill", size = 13.dp, tint = p.warning)
                            }
                            Text(formatBytes(amount(u)), style = Ty.subhead.merge(Ty.digits))
                        }
                        SplitBar(if (month) u.monthDown else u.todayDown, if (month) u.monthUp else u.todayUp, amount(u), top)
                        usage?.limits?.get(n)?.tightest(u)?.let { t -> LimitLine(t.fraction, t.text) }
                    }
                }
            }
            usage?.uncountedNote?.let { Secondary(it, Ty.caption2) }
        }
    }
}

@Composable
private fun LimitLine(fraction: Double, text: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        UsageMeter(fraction, 70.dp)
        Secondary(text, Ty.caption2)
    }
}

// MARK: per day

@Composable
private fun PerDayCard(store: Store, live: ServerLive, pickedDay: String?, onPick: (String?) -> Unit) {
    val p = palette
    val allowance = store.allowances[live.name]
    val budget = if (allowance != null && !allowance.outOnly) allowance.dailyBudget else null
    val days = live.days
    val pickedIndex = pickedDay?.let { d -> days.indexOfFirst { it.day == d }.takeIf { it >= 0 } }
    val shown = pickedIndex?.let { days[it] } ?: days.lastOrNull()
    Card {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(tr("Server traffic per day"), style = Ty.headline, modifier = Modifier.weight(1f))
            if (shown != null) Secondary("${dayLabel(shown.date)}: ${formatBytes(shown.total)}", Ty.captionSemi)
        }
        Gap(8)
        if (shown != null) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(tr("In %@", formatBytes(shown.rx)), style = Ty.caption2.merge(Ty.digits), color = p.download)
                Text(tr("Out %@", formatBytes(shown.tx)), style = Ty.caption2.merge(Ty.digits), color = p.upload)
                Spacer(Modifier.weight(1f))
                if (budget != null) Secondary(tr("Pace %@/day", formatBytes(budget.toLong())), Ty.caption2.merge(Ty.digits))
            }
            Gap(8)
        }
        DayChart(days, pickedIndex, budget, onPick = { i -> onPick(i?.let { days[it].day }) })
    }
}

// MARK: export

@Composable
private fun ExportCard(store: Store, live: ServerLive) {
    val scope = rememberCoroutineScope()
    val sheets = LocalSheets.current
    Card(radius = 16.dp, padding = 12.dp) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Secondary(tr("Export traffic & usage"), Ty.subhead, Modifier.weight(1f))
            Row(
                Modifier.clip(CircleShape).clickable {
                    scope.launch {
                        try {
                            val csv = trafficCsv(live.name, live.days, live.usage)
                            val file = withContext(store.io) { File(store.platform.cacheDir, csvFileName(live.name)).also { it.writeText(csv) } }
                            store.platform.share(listOf(file))
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            sheets.toast(e.message?.takeIf { it.isNotEmpty() } ?: e.javaClass.simpleName)
                        }
                    }
                }.padding(horizontal = 6.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                LucideIcon("square.and.arrow.up", size = 16.dp, tint = MaterialTheme.colorScheme.primary)
                Text(tr("Share CSV"), style = Ty.subheadSemi, color = MaterialTheme.colorScheme.primary)
            }
        }
    }
}
