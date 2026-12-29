package local.vpnsync.ui.servers

// The servers screen (ServersView.swift's ServersStack, ServersSummary): a summary line, "Am I Protected?", "Best
// right now", then a card per server. A top bar with the title, the all-server tools and Settings; pull down (or Refresh) to start every
// live view over.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import local.vpnsync.model.clauseSep
import local.vpnsync.model.formatRate
import local.vpnsync.probe.ServerRank
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.palette
import local.vpnsync.ui.devices.openMultiServerLinks
import local.vpnsync.ui.link.ThisDeviceCard
import local.vpnsync.ui.settings.openSettings
import androidx.compose.foundation.clickable

/**
 * The servers screen: the summary, a card per server, the settings button and the multi-server links. `selected`
 * outlines the chosen server in a sidebar; null on a phone.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ServersList(store: Store, selected: String?, onOpen: (String) -> Unit) {
    run {
        val sheets = LocalSheets.current
        val scope = rememberCoroutineScope()
        var refreshing by remember { mutableStateOf(false) }
        var probing by remember { mutableStateOf(false) }
        fun refresh() {
            store.restartAll()
            refreshing = true
            scope.launch { delay(700); refreshing = false }
        }
        Backdrop {
            Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
                TopRow(
                    many = store.servers.size >= 2, probing = probing,
                    onProbe = {
                        // (on a computer whose own VPN the check would go through, nothing would be checked: said, as in This Computer)
                        if (store.thisDevice?.probesInside() == true) sheets.toast(tr("Disconnect to check for blocked ports. Now the check would go through the VPN."))
                        else scope.launch { probing = true; try { store.probeAll() } finally { probing = false } }
                    },
                    onLinks = { openMultiServerLinks(sheets, store) },
                    onRefresh = ::refresh,
                    onSettings = { openSettings(sheets, store) },
                )
                SampleBar()
                PullToRefreshBox(isRefreshing = refreshing, onRefresh = ::refresh, modifier = Modifier.weight(1f).fillMaxWidth()) {
                    LazyColumn(
                        Modifier.fillMaxSize(), contentPadding = androidx.compose.foundation.layout.PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        item("summary") { ServersSummary(store) }
                        if (store.newVersion != null) item("newVersion") { NewVersionNote(store) }
                        store.thisDevice?.let { t -> item("thisDevice") { ThisDeviceCard(store, t) } }
                        item("protection") { ProtectionEntry { openProtection(sheets, store) } }
                        val best = store.bestServer
                        if (best != null && store.servers.size >= 2) item("best") { BestRightNow(best) { onOpen(best.server) } }
                        items(store.servers, key = { it.name }) { s ->
                            val live = store.live[s.name]
                            if (live != null) ServerCard(store, s, live, selected = s.name == selected, onClick = { onOpen(s.name) })
                        }
                    }
                }
            }
        }
    }
}

/** In the sample, a bar that stays above the list: these servers are made up, and this is the way out. */
@Composable
fun SampleBar() {
    if (!local.vpnsync.ui.AppStore.inSample) return
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        LucideIcon("eye", size = 18.dp)
        Text(tr("Sample servers"), Modifier.weight(1f).padding(start = 8.dp), style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
        androidx.compose.material3.TextButton({ local.vpnsync.ui.AppStore.leaveSample() }) { Text(tr("Leave the Sample")) }
    }
    androidx.compose.material3.HorizontalDivider()
}

/** "VPN Sync" in large type, with the all-server menu and Settings at the right. */
@Composable
private fun TopRow(many: Boolean, probing: Boolean, onProbe: () -> Unit, onLinks: () -> Unit, onRefresh: () -> Unit, onSettings: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 8.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text("VPN Sync", style = MaterialTheme.typography.headlineLarge.copy(fontWeight = FontWeight.Bold), modifier = Modifier.weight(1f))
        var menu by remember { mutableStateOf(false) }
        Box {
            IconButton({ menu = true }, Modifier.semantics { contentDescription = tr("All-server tools") }) {
                if (probing) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                else LucideIcon("ellipsis.circle", size = 22.dp)
            }
            Menu(menu, { menu = false }) {
                if (many) {
                    DropdownMenuItem(
                        text = { Text(if (probing) tr("Probing…") else tr("Best Server Now")) }, enabled = !probing,
                        leadingIcon = { LucideIcon("gauge.with.dots.needle.67percent") },
                        onClick = { menu = false; onProbe() },
                    )
                    DropdownMenuItem(
                        text = { Text(tr("Multi-Server Links…")) }, leadingIcon = { LucideIcon("link.badge.plus") },
                        onClick = { menu = false; onLinks() },
                    )
                }
                DropdownMenuItem(
                    text = { Text(tr("Refresh")) }, leadingIcon = { LucideIcon("arrow.clockwise") },
                    onClick = { menu = false; onRefresh() },
                )
            }
        }
        IconButton(onSettings, Modifier.semantics { contentDescription = tr("Settings") }) { LucideIcon("gearshape", size = 22.dp) }
    }
}

/** "3 devices online on 2 servers", and what is paused or near a limit. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ServersSummary(store: Store) {
    val p = palette
    val n = store.onlineEverywhere
    val a = store.limitAttention
    store.rateUnit      // (read, so a change of unit draws again)
    val down = store.totalDown
    val up = store.totalUp
    fun devices(n: Int) = if (n == 1) tr("1 device") else tr("%lld devices", n)
    fun servers(n: Int) = if (n == 1) tr("1 server") else tr("%lld servers", n)
    Column(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        // the speeds go under the sentence when the two don't fit side by side (a sidebar)
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = BetweenWithGap, verticalArrangement = Arrangement.spacedBy(2.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            Text(
                tr("%@ online on %@", devices(n), servers(store.servers.size)),
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (down > 0 || up > 0) {
                Text(
                    "↓ ${formatRate(down)} · ↑ ${formatRate(up)}",
                    style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Medium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        if (a.paused + a.near > 0) {
            val text = listOfNotNull(
                if (a.paused > 0) tr("%lld paused", a.paused) else null,
                if (a.near > 0) tr("%lld at %lld%% or more", a.near, store.warnAt) else null,
            ).joinToString(clauseSep)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LucideIcon(if (a.paused > 0) "pause.circle" else "gauge.with.dots.needle.67percent", size = 17.dp, tint = p.warning)
                Text(text, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, color = p.warning)
            }
        }
    }
}

/** Ends apart, as SpaceBetween, but never closer than 12 dp: a FlowRow wraps rather than letting them touch. */
private object BetweenWithGap : Arrangement.Horizontal {
    override val spacing = 12.dp
    override fun androidx.compose.ui.unit.Density.arrange(
        totalSize: Int, sizes: IntArray, layoutDirection: androidx.compose.ui.unit.LayoutDirection, outPositions: IntArray,
    ) = with(Arrangement.SpaceBetween) { arrange(totalSize, sizes, layoutDirection, outPositions) }
}

/** The best server from here, with its answer time and blocked ports; opens that server. */
@Composable
internal fun BestRightNow(best: ServerRank, onClick: (() -> Unit)?) {
    val ms = best.latencyMs?.let { "$it ms" } ?: "–"
    Card(if (onClick != null) Modifier.clip(RoundedCornerShape(16.dp)).clickable(onClick = onClick) else Modifier, radius = 16.dp, padding = 12.dp) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            LucideIcon("checkmark.seal", size = 22.dp, tint = palette.online)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(tr("Best right now: %@", best.server), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
                Text(
                    if (best.blocked > 0) tr("%@ · %lld port blocked", ms, best.blocked) else tr("%@ · all ports open", ms),
                    style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (onClick != null) LucideIcon("chevron.right", size = 14.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
