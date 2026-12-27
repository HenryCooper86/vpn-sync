// The connection report (ios/VPNSyncPhone/Views/ReportViews.swift): every device on a server over 24 hours, 3 or 7
// days, and one device in detail, with the blocking checks this device made. The server records and analyses
// (vpn-report); this draws it.
package local.vpnsync.ui.traffic

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.MaterialTheme
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import local.vpnsync.model.BlockedPeriod
import local.vpnsync.model.ConnectionReport
import local.vpnsync.model.DeviceReport
import local.vpnsync.model.ReachLog
import local.vpnsync.model.ReportIssue
import local.vpnsync.model.ReportSegment
import local.vpnsync.model.TimelineScale
import local.vpnsync.model.clauseSep
import local.vpnsync.model.mark
import local.vpnsync.model.portLabel
import local.vpnsync.model.reportReason
import local.vpnsync.model.reportSpan
import local.vpnsync.model.secondsSince
import local.vpnsync.model.text
import local.vpnsync.model.times
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.loadReport
import local.vpnsync.store.reachChecks
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.StatusDot
import local.vpnsync.ui.palette

/** Loads the report and the blocking checks; the sheet, the device's detail and the device's entry all read one. */
internal class ReportLoader {
    var report by mutableStateOf<ConnectionReport?>(null)
    var error by mutableStateOf<String?>(null)
    var loading by mutableStateOf(false)
    var checks by mutableStateOf<List<ReachLog.Check>>(emptyList())

    suspend fun load(store: Store, server: String, ports: List<local.vpnsync.model.ServerPort>, hours: Int = 24) {
        loading = true
        try {
            report = store.loadReport(server, ports, hours)
            error = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (report == null) error = e.message?.takeIf { it.isNotEmpty() } ?: e.javaClass.simpleName
        } finally {
            loading = false
        }
        checks = store.reachChecks(server, hours)
    }

    val blocked: List<BlockedPeriod> get() = ReachLog.blocked(checks)
}

private fun rangeTitle(hours: Int) = when (hours) {
    24 -> tr("Last 24 Hours")
    72 -> tr("Last 3 Days")
    else -> tr("Last 7 Days")
}

private fun reading(server: String, hours: Int) =
    if (hours == 24) tr("Reading %@'s last 24 hours…", server) else tr("Reading %@'s last %lld days…", server, hours / 24)

/** The sheet's trailing button: Share where the system has a share sheet, else Copy (the desktop copies the text). */
private fun shareAction(store: Store, sheets: Sheets, enabled: () -> Boolean, text: () -> String?): SheetAction? {
    if (store.platform.tv) return null          // (nowhere to paste it, and it is on the screen)
    val android = store.platform.os == "android"
    return SheetAction(if (android) tr("Share") else tr("Copy Report"), enabled) {
        val t = text() ?: return@SheetAction
        store.scope.launch {
            try {
                store.platform.share(emptyList(), t)
                if (!android) sheets.toast(tr("Copied"))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                sheets.toast(e.message?.takeIf { it.isNotEmpty() } ?: e.javaClass.simpleName)
            }
        }
    }
}

/** The report for a whole server, as a sheet (24 hours, 3 days, 7 days). */
internal fun openReportSheet(sheets: Sheets, store: Store, name: String, live: ServerLive) {
    val loader = ReportLoader()
    var mine: Sheet? = null
    val action = shareAction(store, sheets, { loader.report != null }) {
        loader.report?.text(name, null, loader.blocked, loader.checks.size)
    }
    mine = sheets.show(rangeTitle(24), action = action) {
        var hours by remember { mutableIntStateOf(24) }
        LaunchedEffect(hours) {
            mine?.title = rangeTitle(hours)
            loader.load(store, name, live.ports, hours)
        }
        ServerReportContent(store, sheets, name, live, loader, hours) { hours = it }
    }
}

/** The sheet's content: the range, each device with its timeline, what happened, the blocking checks, the services. */
@Composable
internal fun ServerReportContent(store: Store, sheets: Sheets, server: String, live: ServerLive, loader: ReportLoader, hours: Int, onHours: (Int) -> Unit) {
    val r = loader.report
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Segmented(listOf(24 to tr("24 hours"), 72 to tr("3 days"), 168 to tr("7 days")), hours, onHours, Modifier.fillMaxWidth(), fill = true)
        if (r != null) {
            ListSection(tr("Devices")) {
                r.devices.forEachIndexed { i, d ->
                    ListRow(i > 0, onClick = { openDeviceReport(sheets, store, server, d.name, loader) }) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(live.title(d.name), style = Ty.body.copy(fontWeight = FontWeight.Medium), modifier = Modifier.weight(1f))
                            VerdictBadge(d.verdict.mark, d.verdict.label)
                            LucideIcon("chevron.right", size = 14.dp, tint = palette.secondary)
                        }
                        Gap(6)
                        ReportTimeline(d.segments, emptyList(), r.from, r.now, 10.dp)
                        Gap(6)
                        Secondary(d.summary)
                    }
                }
            }
            ListSection(tr("What happened")) { IssueRows(r.issues) }
            ReachSection(loader.blocked, loader.checks.size)
            ListSection(tr("Services")) {
                r.services.forEachIndexed { i, s ->
                    ListRow(i > 0) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            StatusDot(if (s.state == "active") palette.online else if (s.state == "unknown") palette.secondary else palette.danger, on = s.state == "active")
                            Text(portLabel(s.id), style = Ty.body)
                            Text(s.text, style = Ty.caption, color = palette.secondary, modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.End)
                        }
                    }
                }
            }
        } else if (loader.error != null) {
            Secondary(loader.error ?: "", Ty.body)
        } else {
            Reading(reading(server, hours))
        }
    }
}

@Composable
private fun Reading(text: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        Secondary(text, Ty.body)
    }
}

/** The issues as rows of a section, or "Nothing unusual." */
@Composable
private fun IssueRows(issues: List<ReportIssue>) {
    if (issues.isEmpty()) ListRow(false) { Secondary(tr("Nothing unusual."), Ty.body) }
    issues.forEachIndexed { i, issue -> ListRow(i > 0) { IssueRow(issue) } }
}

@Composable
internal fun IssueRow(issue: ReportIssue) {
    val mark = issue.mark
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        LucideIcon(mark.iconName, size = 16.dp, label = mark.spoken, tint = mark.tint(), modifier = Modifier.padding(top = 2.dp))
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(issue.text, style = Ty.subhead)
            issue.advice?.let { Secondary(it) }
        }
    }
}

/** What this device found out about the VPN ports from its own network: the blocked ones, or that none were. */
@Composable
internal fun ReachSection(blocked: List<BlockedPeriod>, checks: Int) {
    ListSection(tr("From this device's network"), tr("This device checks when you open a server. The Mac checks every 5 minutes.")) {
        if (checks == 0) ListRow(false) { Secondary(tr("No checks yet."), Ty.body) }
        else if (blocked.isEmpty()) ListRow(false) { Secondary(tr("No blocked VPN port (checks: %lld).", checks), Ty.body) }
        blocked.forEachIndexed { i, b ->
            ListRow(i > 0 || checks == 0) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LucideIcon("exclamationmark.shield", size = 16.dp, tint = palette.warning, modifier = Modifier.padding(top = 2.dp))
                    Text(b.text, style = Ty.subhead, color = palette.warning)
                }
            }
        }
    }
}

/** A device's detail: its verdict and timeline with the axis, the numbers, why it dropped, what happened, each connection. */
@Composable
internal fun DeviceReportDetail(server: String, name: String, loader: ReportLoader) {
    val r = loader.report
    val d = r?.devices?.firstOrNull { it.name == name }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        if (r != null && d != null) {
            val blocked = loader.blocked.filter { d.vpns.isEmpty() || d.vpns.contains(it.vpn) }
            ListSection(null) {
                ListRow(false) {
                    Row { VerdictBadge(d.verdict.mark, d.verdict.label) }
                    Gap(10)
                    ReportTimeline(d.segments, blocked, r.from, r.now, 20.dp)
                    Gap(4)
                    ReportAxis(r.from, r.now)
                    Gap(10)
                    Text(d.summary, style = Ty.subhead)
                }
                if (d.longestOffline > 0) LabeledRow(true, tr("Longest offline"), reportSpan(d.longestOffline))
                if (d.interruptions > 0) LabeledRow(true, tr("Interruptions"), "${d.interruptions}")
                if (d.networks > 0) LabeledRow(true, tr("Networks used"), "${d.networks}")
            }
            if (d.reasons.isNotEmpty()) {
                ListSection(tr("Why it dropped")) {
                    d.reasons.forEachIndexed { i, x -> LabeledRow(i > 0, reportReason(x.code), "${x.count}") }
                }
            }
            ListSection(tr("What happened")) { IssueRows(d.issues + r.serverIssues(d)) }
            ReachSection(blocked, loader.checks.size)
            ListSection(
                tr("Connections"),
                tr("A WireGuard or AmneziaWG device counts as connected until 3 minutes after its last handshake, and neither gives a reason when it stops. Reality only shows while it's in use. The other add-on VPNs aren't recorded."),
            ) {
                if (d.segments.isEmpty()) ListRow(false) { Secondary(tr("None in this time."), Ty.body) }
                d.segments.reversed().forEachIndexed { i, s ->
                    ListRow(i > 0) {
                        Row(Modifier.fillMaxWidth()) {
                            Text(s.times, style = Ty.subhead.merge(Ty.digits), modifier = Modifier.weight(1f))
                            Text(portLabel(s.vpn), style = Ty.subhead, color = palette.secondary)
                        }
                        Gap(2)
                        Secondary("${reportSpan(s.end.secondsSince(s.start))}$clauseSep${s.ending}")
                    }
                }
            }
        } else if (loader.error != null) {
            Secondary(loader.error ?: "", Ty.body)
        } else if (loader.report != null) {
            Secondary(tr("%@ has no record yet.", name), Ty.body)
        } else {
            Reading(tr("Reading %@'s last 24 hours…", server))
        }
    }
}

/** Opens a device's detail over whatever is showing. */
internal fun openDeviceReport(sheets: Sheets, store: Store, server: String, device: String, loader: ReportLoader) {
    val action = shareAction(store, sheets, { loader.report?.devices?.any { it.name == device } == true }) {
        val r = loader.report
        val d = r?.devices?.firstOrNull { it.name == device }
        if (r == null || d == null) null
        else r.text(server, d, loader.blocked, loader.checks.size)
    }
    sheets.show(device, action = action) { DeviceReportDetail(server, device, loader) }
}

/** On a device's sheet: the last 24 hours' verdict and timeline, and the way into the detail. */
@Composable
internal fun DeviceReportEntry(store: Store, server: String, live: ServerLive, device: String) {
    val loader = remember(server, device) { ReportLoader() }
    val sheets = LocalSheets.current
    LaunchedEffect(server, device) { loader.load(store, server, live.ports) }
    val r = loader.report
    val d = r?.devices?.firstOrNull { it.name == device }
    // (the device sheet's own kind of section: the space above, header and row padding of the sections around it)
    local.vpnsync.ui.devices.FormSection(header = tr("Last 24 Hours")) {
        row {
            if (r != null && d != null) {
                Column(Modifier.fillMaxWidth().clickable { openDeviceReport(sheets, store, server, device, loader) }.then(local.vpnsync.ui.devices.RowPadding)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Row(Modifier.weight(1f)) { VerdictBadge(d.verdict.mark, d.verdict.label) }
                        LucideIcon("chevron.right", size = 16.dp, tint = MaterialTheme.colorScheme.outline)
                    }
                    Gap(6)
                    ReportTimeline(d.segments, emptyList(), r.from, r.now, 12.dp)
                    Gap(6)
                    Secondary(d.summary)
                }
            } else {
                Column(Modifier.fillMaxWidth().then(local.vpnsync.ui.devices.RowPadding)) {
                    when {
                        loader.error != null -> Secondary(loader.error ?: "", Ty.caption)
                        r != null -> Secondary(tr("%@ has no record yet.", device), Ty.body)
                        else -> Reading(tr("Reading…"))
                    }
                }
            }
        }
    }
}

/** A time range as a bar: filled while connected (paler for a run of short connections); a band below it while a port was blocked. */
@Composable
internal fun ReportTimeline(segments: List<ReportSegment>, blocked: List<BlockedPeriod>, from: Instant, to: Instant, height: Dp) {
    val p = palette
    val track = androidx.compose.material3.MaterialTheme.colorScheme.onSurface.copy(alpha = 0.1f)
    Canvas(Modifier.fillMaxWidth().height(if (blocked.isEmpty()) height else height + 8.dp).clearAndSetSemantics { }) {
        val scale = TimelineScale(from, to, size.width.toDouble())
        val h = height.toPx()
        drawRoundRect(track, Offset.Zero, Size(size.width, h), CornerRadius(4.dp.toPx()))
        for (s in segments) {
            val sp = scale.span(s)
            drawRoundRect(p.online.copy(alpha = TimelineScale.opacity(s).toFloat()), Offset(sp.x.toFloat(), 0f), Size(sp.width.toFloat(), h), CornerRadius(3.dp.toPx()))
        }
        for (b in blocked) {
            val sp = scale.span(b)
            drawRoundRect(p.warning, Offset(sp.x.toFloat(), h + 3.dp.toPx()), Size(sp.width.toFloat(), 5.dp.toPx()), CornerRadius(2.dp.toPx()))
        }
    }
}

/** The five times under a timeline; every other one when they don't all fit. */
@Composable
internal fun ReportAxis(from: Instant, to: Instant) {
    val all = TimelineScale.axis(from, to)
    val measurer = rememberTextMeasurer()
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val style = Ty.caption2.merge(Ty.digits).copy(color = palette.secondary)
        val gap = 6.dp
        val widths = all.map { with(androidx.compose.ui.platform.LocalDensity.current) { measurer.measure(it, style).size.width.toDp() } }
        val fits = widths.fold(0.dp) { a, w -> a + w } + gap * (all.size - 1) <= maxWidth
        val shown = if (fits) all else all.filterIndexed { i, _ -> i % 2 == 0 }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            for (t in shown) Text(t, style = style, maxLines = 1, softWrap = false)
        }
    }
}
