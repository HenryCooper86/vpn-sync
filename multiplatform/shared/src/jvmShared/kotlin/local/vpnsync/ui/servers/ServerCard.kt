package local.vpnsync.ui.servers

// One server as a card (ServersView.swift's ServerCard, ServicesStrip) and the soft background behind the cards.

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.model.ServerConfig
import local.vpnsync.model.clauseSep
import local.vpnsync.model.listSep
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sparkline
import local.vpnsync.ui.StatusDot
import local.vpnsync.ui.palette

/** A soft gradient behind the cards, as the iPhone's Backdrop. */
@Composable
internal fun Backdrop(content: @Composable () -> Unit) {
    val colors = if (palette.dark) listOf(Color(0xFF0F1429), Color(0xFF1A1233)) else listOf(Color(0xFFE6F0FF), Color(0xFFF5EDFF))
    Box(Modifier.fillMaxSize().background(Brush.verticalGradient(colors))) { content() }
}

@Composable
internal fun ServerCard(store: Store, server: ServerConfig, live: ServerLive, selected: Boolean, onClick: () -> Unit) {
    val p = palette
    val shape = RoundedCornerShape(22.dp)
    val reach = live.reach
    val answerColor = if (reach?.silent?.isEmpty() != false) p.online else p.warning
    val mark = if (selected) Modifier.border(2.dp, MaterialTheme.colorScheme.primary, shape) else Modifier
    Card(Modifier.then(mark).clip(shape).clickable(onClick = onClick), radius = 22.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.Top) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            server.name, style = MaterialTheme.typography.titleLarge.copy(fontSize = 20.sp), fontWeight = FontWeight.SemiBold,
                            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
                        )
                        reach?.bestLatencyMs?.let { ms ->
                            Text(
                                "$ms ms", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = answerColor,
                                modifier = Modifier.clip(CircleShape).background(answerColor.copy(alpha = 0.14f)).padding(horizontal = 6.dp, vertical = 2.dp),
                            )
                        }
                    }
                    Text(
                        linkText(store, server, live), style = MaterialTheme.typography.bodySmall, maxLines = 2,
                        color = if (live.link is ServerLive.Link.Retrying) p.warning else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Column(horizontalAlignment = Alignment.End) {
                    Text("${live.onlineNames.size}", fontSize = 30.sp, fontWeight = FontWeight.SemiBold, lineHeight = 34.sp)
                    Text(tr("online"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            ServicesStrip(live)
            if (live.history.size > 2) {
                if (live.history.any { it.down > 0 || it.up > 0 }) Sparkline(live.history)
                else Text(tr("No traffic in the last 15 minutes"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f))
            }
            val names = live.onlineNames.sorted()
            if (names.isNotEmpty()) OnlineNames(live, names)
            val a = live.limitAttention
            if (a.paused + a.near > 0) {
                Text(
                    listOfNotNull(
                        if (a.paused > 0) tr("%lld paused", a.paused) else null,
                        if (a.near > 0) tr("%lld near a limit", a.near) else null,
                    ).joinToString(clauseSep),
                    style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, color = p.warning,
                )
            }
            live.upkeep?.summary?.let { k ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LucideIcon("wrench.and.screwdriver", size = 17.dp, tint = p.warning)
                    Text(k, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, color = p.warning)
                }
            }
        }
    }
}

private fun linkText(store: Store, server: ServerConfig, live: ServerLive): String {
    store.instances[server.name]?.let { if (!it.isRunning) return tr("Server %@", it.label) }
    return when (val l = live.link) {
        ServerLive.Link.Off -> server.address
        ServerLive.Link.Connecting -> tr("Connecting to %@…", server.address)
        ServerLive.Link.Live -> tr("Live, %@", server.address)
        is ServerLive.Link.Retrying -> l.why
    }
}

/** As many names as fit on the line (up to 4), and how many more: never "and 1…". */
@Composable
private fun OnlineNames(live: ServerLive, names: List<String>) {
    val style = MaterialTheme.typography.bodyMedium.copy(fontSize = 14.sp)
    val measurer = rememberTextMeasurer()
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val room = constraints.maxWidth
        val sep = listSep
        fun line(n: Int) = names.take(n).joinToString(sep) { live.title(it) } + if (names.size > n) tr(" and %lld more", names.size - n) else ""
        val text = (minOf(4, names.size) downTo 1).map { line(it) }
            .firstOrNull { measurer.measure(it, style, maxLines = 1).size.width <= room }
            ?: names.joinToString(sep) { live.title(it) }
        Text(text, style = style, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** OpenVPN · WireGuard · Reality dots, then the add-on VPNs (Hysteria2…): "+2" for those that don't fit. */
@Composable
internal fun ServicesStrip(live: ServerLive) {
    val all = live.vpns
    if (all.isEmpty()) return
    val p = palette
    val measurer = rememberTextMeasurer()
    val style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Medium)
    val density = LocalDensity.current
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val room = constraints.maxWidth
        // a dot is 7dp, 5dp gap, its label, 12dp before the next; "+n" closes the line when some are left out
        val gap = with(density) { 12.dp.toPx() }
        val dot = with(density) { 12.dp.toPx() }
        fun width(label: String) = measurer.measure(label, style, maxLines = 1).size.width
        var shown = all.size
        while (shown > 1) {
            val dots = all.take(shown).sumOf { (width(it.second) + dot + gap).toDouble() }
            val more = if (shown < all.size) width("+${all.size - shown}") else 0
            if (dots + more - gap <= room) break
            shown--
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            for ((key, label) in all.take(shown)) {
                val state = live.services[key]?.state
                val color = when (state) { "active" -> p.online; "failed" -> p.danger; else -> MaterialTheme.colorScheme.onSurfaceVariant }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp), modifier = Modifier.semantics { contentDescription = label }) {
                    StatusDot(color, on = state == "active", size = 7.dp)
                    Text(label, style = style, maxLines = 1)
                }
            }
            if (shown < all.size) Text("+${all.size - shown}", style = style, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
