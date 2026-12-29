// The cards of a server's page, in the iPhone's order (ServerView.swift): the header, the stopped banner, the VPNs'
// buttons, Check Profiles' result, the ports with their dots, the allowance, server health and the speed test.
package local.vpnsync.ui.server

import local.vpnsync.model.ServiceInfo
import local.vpnsync.ui.LocalSheets
import androidx.compose.ui.platform.testTag
import androidx.compose.foundation.layout.FlowRow
import local.vpnsync.ui.LocalRemote
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.ServiceAction
import local.vpnsync.model.cFormat
import local.vpnsync.model.formatBytes
import local.vpnsync.model.joinNames
import local.vpnsync.model.listSep
import local.vpnsync.model.portLabel
import local.vpnsync.model.text
import local.vpnsync.platform.Platforms
import local.vpnsync.store.ServerExtras
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.canPower
import local.vpnsync.store.provider
import local.vpnsync.store.providerLabel
import local.vpnsync.store.refreshAllowance
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.Pill
import local.vpnsync.ui.StatusDot
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette
import local.vpnsync.ui.smooth

// MARK: small pieces used across the page's cards

/** The grey of secondary text. */
internal val secondaryColor: Color @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant
internal val tertiaryColor: Color @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f)

/** A card the way the iPhone's server page draws its second-level cards: 18 radius, 14 padding. */
@Composable
internal fun InfoCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) =
    Card(modifier, radius = 18.dp, padding = 14.dp) { Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp), content = content) }

/** An icon and a title in a card ("Ports", "Speed test"). */
@Composable
internal fun CardTitle(icon: String, text: String, tint: Color = MaterialTheme.colorScheme.onSurface, modifier: Modifier = Modifier) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        LucideIcon(icon, size = 16.dp, tint = tint)
        Text(text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = tint)
    }
}

/** A small round spinner. */
@Composable
internal fun Spinner(size: Dp = 16.dp) = CircularProgressIndicator(Modifier.size(size), strokeWidth = 2.dp)

/** A small text button ("Again", "Run", "Try Again"). */
@Composable
internal fun LinkButton(label: String, enabled: Boolean = true, size: Int = 14, modifier: Modifier = Modifier, onClick: () -> Unit) =
    // (always at a row's end: moved out by its padding, so its label ends at the card's edge, as the other buttons do;
    // no 58 dp least width, which put a short label such as "Again" in the middle of it)
    TextButton(onClick, enabled = enabled, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp), modifier = modifier.height(32.dp).offset(x = 8.dp).defaultMinSize(minWidth = 1.dp)) {
        Text(label, fontSize = size.sp, fontWeight = FontWeight.SemiBold)
    }

/** The iPhone's `.bordered` / `.borderedProminent` small buttons. */
@Composable
internal fun SmallButton(label: String, enabled: Boolean = true, prominent: Boolean = false, icon: String? = null, onClick: () -> Unit) {
    val pad = PaddingValues(horizontal = 12.dp, vertical = 0.dp)
    val body: @Composable () -> Unit = {
        if (icon != null) { LucideIcon(icon, size = 14.dp); Box(Modifier.size(6.dp)) }
        Text(label, fontSize = 14.sp)
    }
    if (prominent) Button(onClick, enabled = enabled, contentPadding = pad, modifier = Modifier.height(32.dp), colors = mainButtonColors()) { body() }
    else FilledTonalButton(
        onClick, enabled = enabled, contentPadding = pad, modifier = Modifier.height(32.dp),
        colors = ButtonDefaults.filledTonalButtonColors(containerColor = palette.pill, contentColor = MaterialTheme.colorScheme.primary),
        border = BorderStroke(1.dp, palette.rim),
    ) { body() }
}

/** "Title: value" in a footnote, the title bold. */
@Composable
internal fun LabeledLine(title: String, value: String) {
    Text(buildAnnotatedString {
        withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append("$title: ") }
        append(value)
    }, fontSize = 13.sp)
}

// MARK: header and banner

@Composable
internal fun HeaderCard(store: Store, name: String, live: ServerLive) {
    val s = store.server(name)
    Card(padding = 16.dp) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(s?.address ?: "", fontFamily = FontFamily.Monospace, fontSize = 17.sp)
                Text(statusText(live), fontSize = 12.sp, color = secondaryColor)
            }
            Column(horizontalAlignment = Alignment.End) {
                Text("${live.onlineNames.size}", fontSize = 34.sp, fontWeight = FontWeight.SemiBold, lineHeight = 38.sp)
                Text(tr("online"), fontSize = 12.sp, color = secondaryColor)
            }
        }
    }
}

/** "Tokyo is stopped" with a Start button, when its provider says so. */
@Composable
internal fun StoppedBanner(store: Store, name: String, busy: MutableState<String?>, onStart: () -> Unit) {
    val st = store.instances[name] ?: return
    if (st.isRunning) return
    Card(padding = 16.dp) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            LucideIcon(if (st.state == "pending") "arrow.clockwise.circle" else "power.circle", size = 26.dp, tint = palette.warning)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(tr("%@ is %@", name, st.label), fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                Text(
                    if (st.state == "pending") tr("It's booting; this reconnects when it's ready.") else tr("No device can connect while it's stopped."),
                    fontSize = 12.sp, color = secondaryColor,
                )
            }
            if (st.state == "stopped" && store.canPower(name)) SmallButton(tr("Start"), enabled = busy.value == null, prominent = true, onClick = onStart)
            else if (st.state != "stopped") Spinner(20.dp)
        }
    }
}

// MARK: the VPNs' buttons

/** One button per VPN of the server: its state, and a menu to start, stop or restart it. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
internal fun ServicesRow(name: String, live: ServerLive, ask: (ServiceAction) -> Unit, run: (ServiceAction) -> Unit) {
    val p = palette
    @Composable fun Buttons() {
        for ((key, label) in live.vpns) {
            val s = live.services[key] ?: continue
            val active = s.state == "active"
            var open by remember { mutableStateOf(false) }
            val running = tr("running")
            Box {
                Pill(
                    tint = if (s.state == "failed") p.danger else null,
                    modifier = Modifier.clip(CircleShape).clickable { open = true }
                        .semantics { contentDescription = "$label, ${if (active) running else serviceStateLabel(s.state)}" },
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        StatusDot(if (active) p.online else if (s.state == "failed") p.danger else p.offline, on = active)
                        Text(label, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                        if (!active) Text(serviceStateLabel(s.state), fontSize = 15.sp, color = secondaryColor)
                    }
                }
                Menu(open, { open = false }) {
                    if (active) {
                        DropdownMenuItem({ Text(tr("Restart %@…", label)) }, { open = false; ask(ServiceAction(name, key, "restart")) })
                        DropdownMenuItem({ Text(tr("Stop %@…", label), color = p.danger) }, { open = false; ask(ServiceAction(name, key, "stop")) })
                    } else {
                        DropdownMenuItem({ Text(tr("Start %@", label)) }, { open = false; run(ServiceAction(name, key, "start")) })
                    }
                }
            }
        }
    }
    // (with a remote all of them are on the screen: it can't push them aside)
    if (LocalRemote.current) FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) { Buttons() }
    else Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) { Buttons() }
}

// MARK: Check Profiles

/** The result of Check Profiles: up to date, or what changed since the last check. */
@Composable
internal fun CheckCard(live: ServerLive, onCheck: () -> Unit, onUpdateProfiles: () -> Unit) {
    val p = palette
    val c = live.lastCheck
    val e = live.checkError
    when {
        live.checking && c == null -> InfoCard {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Spinner(); Text(tr("Checking profiles…"), color = secondaryColor)
            }
        }
        e != null -> InfoCard {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                CardTitle("exclamationmark.triangle", tr("Couldn't check the profiles"))
                Text(e, fontSize = 13.sp, color = secondaryColor)
                SmallButton(tr("Check again"), enabled = !live.checking, icon = "arrow.clockwise", onClick = onCheck)
            }
        }
        c != null -> InfoCard {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                CardTitle(
                    if (c.changed) "exclamationmark.circle" else "checkmark.circle",
                    if (c.changed) (if (c.staleFiles > 0) tr("Profiles need updating") else tr("Changed since your last check")) else tr("Profiles up to date"),
                    tint = if (c.changed) p.warning else p.online, modifier = Modifier.weight(1f),
                )
                if (live.checking) Spinner()
                else TextButton(onCheck, contentPadding = PaddingValues(8.dp), modifier = Modifier.size(32.dp).offset(x = 7.dp)) {      // (icon at the card's edge)
                    LucideIcon("arrow.clockwise", size = 18.dp, label = tr("Check again"), tint = MaterialTheme.colorScheme.primary)
                }
            }
            if (c.staleFiles > 0) {
                Text(staleText(c), fontSize = 13.sp)
                SmallButton(tr("Update Profiles…"), prominent = true, icon = "arrow.triangle.2.circlepath", onClick = onUpdateProfiles)
            }
            if (c.added.isNotEmpty()) LabeledLine(tr("Added"), c.added.joinToString(listSep))
            if (c.removed.isNotEmpty()) LabeledLine(tr("Removed"), c.removed.joinToString(listSep))
            if (c.updated.isNotEmpty()) {
                LabeledLine(tr("New profiles"), c.updated.joinToString(listSep) { "${it.name} (${it.vpns.joinToString(listSep)})" })
                Text(tr("Those devices need their new profile: open the device and share it, or scan its QR code."), fontSize = 12.sp, color = secondaryColor)
            }
            if (!c.changed) Text(unchangedText(c), fontSize = 13.sp, color = secondaryColor)
            c.ipv6?.let { Text(ipv6Text(c, it), fontSize = 13.sp, color = secondaryColor) }
            Text(tr("Checked %@", local.vpnsync.model.shortTime(c.time)), fontSize = 11.sp, color = tertiaryColor)
        }
    }
}

// MARK: ports

/** What the server listens on: the ports its cloud firewall has to allow, with a dot for each VPN that answers from here. */
@Composable
internal fun PortsCard(store: Store, name: String, live: ServerLive, extras: ServerExtras, busy: MutableState<String?>) {
    val vpns = (listOf("openvpn", "wireguard", "reality") + live.addons.map { it.id } + listOf("home", "relay", "ssh", "ssh2")).filter { live.ports.text(it) != null }
    if (vpns.isEmpty()) return
    var menu by remember { mutableStateOf(false) }
    val sheets = local.vpnsync.ui.LocalSheets.current
    val copied = tr("Copied")
    Box {
        InfoCard(if (store.platform.tv) Modifier else Modifier.combinedClickable(onClick = {}, onLongClick = { menu = true })) {
            CardTitle("network", tr("Ports"))
            for (pair in vpns.chunked(2)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (v in pair) PortCell(live, v, Modifier.weight(1f))
                    if (pair.size == 1) Box(Modifier.weight(1f))
                }
            }
            ReachLine(name, live)
            if ("reality" in vpns) CoverSiteRow(store, name)
            SecondPortRow(store, name, extras, busy)
        }
        Menu(menu, { menu = false }) {
            DropdownMenuItem({ Text(tr("Copy Ports")) }, leadingIcon = { LucideIcon("doc.on.doc") }, onClick = {
                menu = false
                Platforms.current.copy(vpns.joinToString("\n") { "${portLabel(it)}: ${live.ports.text(it) ?: ""}" })
                sheets.toast(copied)
            })
        }
    }
}

@Composable
private fun PortCell(live: ServerLive, vpn: String, modifier: Modifier) {
    val reach = reachOf(live, vpn)
    val p = palette
    Column(modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(1.dp)) {
        Text(portLabel(vpn), fontSize = 12.sp, color = secondaryColor)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(live.ports.text(vpn) ?: "", fontSize = 15.sp, fontWeight = FontWeight.Medium)
            if (reach != null) {
                val color = when (reach) {
                    Reach.Answers -> p.online
                    Reach.Silent -> p.warning
                    else -> p.offline
                }
                Box(Modifier.size(7.dp).clip(CircleShape).background(color).semantics { contentDescription = reachLabel(reach) })
            }
        }
    }
}

/** "Checked from Wi-Fi: WireGuard doesn't answer…" with its Check / Again button. */
@Composable
private fun ReachLine(name: String, live: ServerLive) {
    val scope = rememberStore()
    val blocked = reachBlocked(live)
    Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (live.reaching) Box(Modifier.padding(top = 2.dp)) { Spinner(12.dp) }
        Text(reachText(live, name), fontSize = 12.sp, color = if (blocked.isEmpty()) secondaryColor else palette.warning, modifier = Modifier.weight(1f))
        LinkButton(if (live.reach == null) tr("Check") else tr("Again"), enabled = !live.reaching, size = 12) { scope.launch { live.checkReach() } }
    }
}

// MARK: the allowance

/** The plan's data allowance this month (Lightsail's key, or the token or key of another provider). DigitalOcean and Huawei have none. */
@Composable
internal fun AllowanceCard(store: Store, name: String, live: ServerLive? = null) {
    if (!(store.provider(name)?.hasAllowance ?: true)) return
    val scope = rememberStore()
    val p = palette
    val a = store.allowances[name]
    val label = store.providerLabel(name)
    InfoCard {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            CardTitle(
                "chart.bar.xaxis",
                if (store.provider(name)?.let { it == local.vpnsync.cloud.CloudProvider.lightsail } ?: true) tr("Lightsail data this month") else tr("%@ data this month", label),
                modifier = Modifier.weight(1f),
            )
            if (a != null) Text(tr("%@ of %@", formatBytes(a.used), a.allowanceText), fontSize = 12.sp, color = secondaryColor)
        }
        when {
            a != null -> {
                val m = a.barMetrics
                val fill = when (a.level) { DataAllowance.Level.over -> p.danger; DataAllowance.Level.heading -> p.warning; else -> p.download }
                Box(Modifier.fillMaxWidth().height(8.dp).clip(CircleShape).background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f))) {
                    Box(Modifier.fillMaxWidth(m.projectedFraction.coerceIn(0.0, 1.0).toFloat()).height(8.dp).clip(CircleShape).background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.14f)))
                    Box(Modifier.fillMaxWidth(m.usedFraction.coerceIn(0.0, 1.0).toFloat()).height(8.dp).clip(CircleShape).background(fill))
                }
                Text(a.summary, fontSize = 13.sp, color = when (a.level) { DataAllowance.Level.fine -> secondaryColor; DataAllowance.Level.over -> p.danger; else -> p.warning })
                if (a.outOnly) Text(tr("Only data out counts against the %@ allowance; data in is free.", label), fontSize = 12.sp, color = secondaryColor)
                GuardRow(store, name, live)
            }
            // without the key or token (or the server's provider details) say how to get it
            !store.canPower(name) && !store.demo -> Text(powerHelpText(store, name), fontSize = 13.sp, color = secondaryColor)
            store.allowanceErrors[name] != null -> Row(verticalAlignment = Alignment.Top) {
                Text(store.allowanceErrors[name] ?: "", fontSize = 13.sp, color = secondaryColor, modifier = Modifier.weight(1f))
                LinkButton(tr("Try Again"), size = 13) { scope.launch { store.refreshAllowance(name) } }
            }
            else -> Text(tr("Reading from %@…", label), fontSize = 13.sp, color = secondaryColor)
        }
    }
}

// MARK: server health

/** CPU, memory and disk, from the live stream; add-on services listed underneath. */
@Composable
internal fun HealthCard(store: Store, server: String, live: ServerLive) {
    val h = live.health ?: return
    val pts = live.healthHistory
    val p = palette
    InfoCard {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            CardTitle("cpu", tr("Server health"), modifier = Modifier.weight(1f))
            Text(tr("load %@", cFormat(h.load, 2)), fontSize = 12.sp, color = secondaryColor)
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            HealthMeter(tr("CPU"), h.cpu / 100.0, "${h.cpu}%", pts.map { it.cpu / 100.0 }, Modifier.weight(1f))
            HealthMeter(tr("Memory"), h.memFraction, "${(h.memFraction * 100).toInt()}%", pts.map { it.memFraction }, Modifier.weight(1f))
            HealthMeter(tr("Disk"), h.diskFraction, "${(h.diskFraction * 100).toInt()}%", emptyList(), Modifier.weight(1f))
        }
        if (h.warnings.isNotEmpty()) Text(tr("Running low: %@.", joinNames(h.warnings)), fontSize = 13.sp, color = p.warning)
        val svc = live.addons.filter { !it.isVPN }
        if (svc.isNotEmpty()) {
            Text(svc.joinToString("   ") { a -> "${a.name} ${if (live.services[a.id]?.state == "active") "✓" else "·"}" }, fontSize = 12.sp, color = secondaryColor)
        }
        // those with an address to open, and Pocket ID's sign-in link
        val sheets = LocalSheets.current
        for (a in svc.filter { it.id in ServiceInfo.shown }) {
            CardDivider()
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(a.name, fontSize = 15.sp, modifier = Modifier.weight(1f))
                LinkButton(tr("Show…"), modifier = Modifier.testTag("service-${a.id}")) { openService(sheets, store, server, a) }
            }
        }
    }
}

@Composable
private fun HealthMeter(title: String, f: Double, value: String, series: List<Double>, modifier: Modifier) {
    val p = palette
    val tint = if (f >= 0.9) p.danger else if (f >= 0.75) p.warning else p.download
    Column(modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, fontSize = 12.sp, color = secondaryColor, modifier = Modifier.weight(1f))
            Text(value, fontSize = 12.sp, fontWeight = FontWeight.Medium)
        }
        Box(Modifier.fillMaxWidth().height(5.dp).clip(CircleShape).background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.12f))) {
            Box(Modifier.fillMaxWidth(f.coerceIn(0.0, 1.0).toFloat()).height(5.dp).clip(CircleShape).background(tint))
        }
        if (series.size >= 2) MiniArea(series, tint)
    }
}

/** A small area chart of 0...1 values, no axes. */
@Composable
private fun MiniArea(values: List<Double>, tint: Color) {
    Canvas(Modifier.fillMaxWidth().height(20.dp)) {
        val w = size.width
        val h = size.height
        val pts = values.mapIndexed { i, v -> Offset(w * i / (values.size - 1), (h - v.coerceIn(0.0, 1.0).toFloat() * h)) }
        val line = smooth(pts)
        val area = Path().apply { addPath(line); lineTo(pts.last().x, h); lineTo(pts.first().x, h); close() }
        drawPath(area, tint.copy(alpha = 0.18f))
        drawPath(line, tint, style = Stroke(width = 1.5.dp.toPx()))
    }
}

// MARK: the speed test

/** Latency, download and upload between this device and the server (over SSH). */
@Composable
internal fun SpeedCard(name: String, live: ServerLive) {
    val scope = rememberStore()
    val sp = live.speed
    InfoCard {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            CardTitle("speedometer", tr("Speed test"), modifier = Modifier.weight(1f))
            if (live.speedRunning) { Spinner(16.dp); Box(Modifier.size(8.dp)) }
            LinkButton(if (sp == null) tr("Run") else tr("Again"), enabled = !live.speedRunning) { scope.launch { live.runSpeed() } }
        }
        if (sp != null) {
            Row(Modifier.fillMaxWidth()) {
                SpeedFigure(tr("Latency"), "${sp.rtt} ms", Modifier.weight(1f))
                SpeedFigure(tr("Download"), cFormat(sp.down * 8 / 1_000_000, 0) + " Mbit/s", Modifier.weight(1f))
                SpeedFigure(tr("Upload"), cFormat(sp.up * 8 / 1_000_000, 0) + " Mbit/s", Modifier.weight(1f))
            }
        }
        val err = live.speedError
        Text(
            err ?: if (sp == null) tr("From this device to %@ over its current connection (through the VPN if one is on). Uses about 10 MB down and 5 MB up.", name)
            else tr("Over one SSH connection, so a VPN app can do somewhat better."),
            fontSize = 12.sp, color = if (err == null) secondaryColor else palette.danger,
        )
    }
}

@Composable
private fun SpeedFigure(title: String, value: String, modifier: Modifier) {
    Column(modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(1.dp)) {
        Text(title, fontSize = 12.sp, color = secondaryColor)
        Text(value, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    }
}

/** A divider inside a card. */
@Composable
internal fun CardDivider() = HorizontalDivider(Modifier.padding(vertical = 2.dp), color = MaterialTheme.colorScheme.outlineVariant)

@Composable
internal fun rememberStore() = androidx.compose.runtime.rememberCoroutineScope()

internal fun AnnotatedString.Builder.bold(text: String) = withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(text) }
