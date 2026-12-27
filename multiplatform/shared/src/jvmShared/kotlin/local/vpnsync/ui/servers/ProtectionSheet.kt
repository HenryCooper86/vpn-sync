package local.vpnsync.ui.servers

// Am I Protected? (app/ProtectionSheet.swift): one answer about this device, the way its traffic takes, and what leaks,
// with what to do about it. What the answers mean is in model/Protection.kt, how they're found in probe/ProtectionCheck.kt.

import local.vpnsync.ui.LocalRemote
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import local.vpnsync.model.Protection
import local.vpnsync.probe.ProtectionCheck
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalWide
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette
import local.vpnsync.ui.server.SmallButton

/** What the sheet holds: the last answer, whether one is being looked for, and whose steps are unfolded. */
internal class ProtectionModel(
    val sheets: Sheets,
    val store: Store,
    val android: Boolean = store.platform.os == "android",
    private val look: suspend () -> Protection.Seen = { seen(store) },
) {
    var found by mutableStateOf<Protection?>(null)
        private set
    var checking by mutableStateOf(false)
        private set
    var fixing by mutableStateOf<Protection.Key?>(null)
    /** Goes up with Check Again; [answered] is the last one that got its answer. */
    var asked by mutableIntStateOf(0)
        private set
    private var answered = -1

    fun again() { if (!checking) asked += 1 }

    /** Looks, unless this one has its answer (the sheet composed again, a window resized). */
    suspend fun check() {
        val n = asked
        if (answered == n) return
        checking = true; fixing = null
        try {
            val seen = look()
            val servers = store.servers.associate { s -> s.name to setOfNotNull(s.lastIP, s.host) }
            found = Protection(seen, servers, android)
            answered = n
        } finally {
            checking = false
        }
    }

    fun copyResolver() {
        if (store.platform.tv) return
        store.platform.copy(Protection.resolver)
        if (!android) sheets.toast(tr("Copied"))       // (Android says so itself)
    }
}

/** What this device sees; the sample's answer is made up (all is well) and nothing is asked. */
private suspend fun seen(store: Store): Protection.Seen {
    if (!store.demo) return ProtectionCheck.look(store.platform.deviceNet)
    delay(400)
    return demoSeen
}

internal val demoSeen = Protection.Seen(
    v4 = "198.51.100.24", way = Protection.Way.tunnel,
    resolvers = listOf(Protection.Resolver("10.7.0.1", Protection.Resolver.Side.inside)),
)

internal fun openProtection(sheets: Sheets, store: Store, model: ProtectionModel = ProtectionModel(sheets, store)) {
    sheets.show(tr("Am I Protected?"), scrolls = true, id = "protection") { ProtectionContent(model) }
}

/** The answer above what it is made of; Check Again and the note stay at the bottom. */
@Composable
internal fun androidx.compose.foundation.layout.ColumnScope.ProtectionContent(m: ProtectionModel) {
    LaunchedEffect(m.asked) { m.check() }
    val wide = LocalWide.current
    val found = m.found
    // (a phone's page is filled, the button at its foot; a dialog is as high as what's in it; on a TV the page scrolls)
    Column(if (LocalRemote.current) Modifier.fillMaxWidth() else Modifier.fillMaxWidth().weight(1f, fill = !wide).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(if (wide) 12.dp else 14.dp)) {
        Hero(m, wide)
        if (wide) RouteCard(found, m.android)
        Card(Modifier.alpha(if (found == null) 0.5f else 1f), padding = 0.dp) {
            for (k in Protection.Key.entries) {
                if (k != Protection.Key.entries.first()) HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                ResultRow(m, found?.row(k) ?: waiting(k))
            }
        }
    }
    val button = @Composable { modifier: Modifier ->
        Button(m::again, enabled = !m.checking, colors = mainButtonColors(), modifier = modifier.testTag("protection-again")) {
            LucideIcon("refresh-cw", size = 16.dp)
            Box(Modifier.size(8.dp))
            Text(tr("Check Again"), fontWeight = FontWeight.SemiBold)
        }
    }
    @Composable fun Note(modifier: Modifier, align: TextAlign) =
        Text(Protection.note, fontSize = 12.sp, lineHeight = 16.sp, textAlign = align, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = modifier)
    if (wide) {
        Row(Modifier.fillMaxWidth().padding(top = 14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Note(Modifier.weight(1f), TextAlign.Start)
            button(Modifier)
        }
    } else {
        button(Modifier.fillMaxWidth().padding(top = 12.dp).height(50.dp))
        Note(Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, top = 8.dp, bottom = 4.dp), TextAlign.Center)
    }
}

private fun waiting(k: Protection.Key) = Protection.Row(
    k, Protection.Level.unknown,
    when (k) { Protection.Key.address -> tr("Your address"); Protection.Key.names -> tr("Site names"); Protection.Key.around -> tr("Around the VPN") },
    tr("Checking…"),
)

@Composable
private fun Hero(m: ProtectionModel, wide: Boolean) {
    val p = palette
    val found = m.found
    val answer = found?.answer.takeUnless { m.checking }
    val tint = when (answer) {
        Protection.Answer.yes -> p.online
        Protection.Answer.almost -> p.warning
        Protection.Answer.no -> p.danger
        else -> p.offline
    }
    val circle = if (wide) 52.dp else 86.dp
    Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.testTag("protection-hero"), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier.padding(top = if (wide) 0.dp else 12.dp, bottom = if (wide) 8.dp else 14.dp).size(circle).clip(CircleShape).background(tint.copy(alpha = 0.18f))
                .then(if (wide) Modifier else Modifier.border(1.5.dp, tint, CircleShape)),
            contentAlignment = Alignment.Center,
        ) {
            if (m.checking || found == null) CircularProgressIndicator(Modifier.size(if (wide) 26.dp else 34.dp), strokeWidth = 3.dp)
            else LucideIcon(
                when (answer) { Protection.Answer.yes -> "shield-check"; Protection.Answer.no -> "shield-off"; else -> "shield-alert" },
                size = circle * 0.48f, tint = tint,
            )
        }
        Text(
            if (m.checking || found == null) tr("Checking…") else found.headline,
            fontSize = if (wide) 22.sp else 24.sp, lineHeight = if (wide) 27.sp else 29.sp, fontWeight = FontWeight.Bold,
            textAlign = TextAlign.Center,
        )
        // (the last sentence keeps its room while the next is looked for, so that nothing below jumps)
        Text(
            found?.summary ?: " ", fontSize = 14.sp, lineHeight = 19.sp, minLines = if (wide) 1 else 2, textAlign = TextAlign.Center,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(start = 8.dp, end = 8.dp, top = if (wide) 4.dp else 6.dp).alpha(if (m.checking) 0f else 1f),
        )
    }
}

@Composable
private fun ResultRow(m: ProtectionModel, r: Protection.Row) {
    val p = palette
    val steps = m.found?.fix(r.key).orEmpty()
    val open = m.fixing == r.key && steps.isNotEmpty()
    Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = if (LocalWide.current) 11.dp else 13.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            val good = r.level == Protection.Level.good
            val bad = r.level == Protection.Level.bad
            LucideIcon(
                if (good) "circle-check" else if (bad) "triangle-alert" else "circle-question-mark", size = 20.dp,
                tint = if (good) p.online else if (bad) p.warning else MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(r.title, fontSize = 15.sp, lineHeight = 19.sp, fontWeight = FontWeight.SemiBold)
                Text(r.text, fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (steps.isNotEmpty()) SmallButton(tr("Fix"), prominent = !open) { m.fixing = if (open) null else r.key }
        }
        if (open) Steps(m, steps, r.key)
    }
}

@Composable
private fun Steps(m: ProtectionModel, steps: List<String>, k: Protection.Key) {
    Column(
        // (under the row's words, past its mark)
        Modifier.fillMaxWidth().padding(start = 32.dp).clip(RoundedCornerShape(10.dp)).background(palette.track).padding(12.dp).testTag("protection-steps"),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        for ((i, s) in steps.withIndex()) {
            Row(horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                if (steps.size > 1) Text("${i + 1}", Modifier.width(12.dp), fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Bold, color = palette.accentInk)
                Text(s, fontSize = 13.sp, lineHeight = 18.sp, modifier = Modifier.weight(1f))
            }
        }
        if (k == Protection.Key.names) SmallButton(tr("Copy %@", Protection.resolver), icon = "copy") { m.copyResolver() }
    }
}

/** This device, the server, the internet, and what joins them. */
@Composable
private fun RouteCard(found: Protection?, android: Boolean) {
    val p = palette
    val through = found?.through == true
    val way = found?.seen?.way
    Card(padding = 14.dp) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
            Stop(
                if (android) "smartphone" else "laptop", Protection.deviceTitle(android),
                when (way) { Protection.Way.tunnel -> "VPN"; Protection.Way.proxy -> tr("Proxy"); Protection.Way.open -> tr("No VPN"); null -> " " },
                found != null && way != Protection.Way.open,
            )
            Line(through)
            Stop("server", found?.server ?: tr("Your server"), if (through) found?.seen?.v4 ?: found?.seen?.v6 ?: " " else " ", through)
            Line(through)
            val server = found?.server
            Stop("globe", tr("The internet"), if (server != null) tr("sees %@", server) else if (found?.answer == Protection.Answer.no) tr("sees you") else " ", through)
        }
        found?.past?.let { past ->
            Row(
                Modifier.padding(top = 12.dp).fillMaxWidth().clip(RoundedCornerShape(9.dp)).background(p.warning.copy(alpha = 0.16f))
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp),
            ) {
                LucideIcon("triangle-alert", size = 15.dp, tint = p.warning)
                Text(past, fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.SemiBold, color = p.warning, modifier = Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun Stop(icon: String, name: String, what: String, on: Boolean) {
    val p = palette
    Column(Modifier.width(116.dp).semantics(mergeDescendants = true) { contentDescription = "$name $what" }, horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier.size(56.dp).clip(CircleShape).background(p.track).border(2.dp, if (on) p.online else p.rim, CircleShape),
            contentAlignment = Alignment.Center,
        ) { LucideIcon(icon, size = 22.dp) }
        Text(name, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 8.dp))
        // (an IPv6 address takes three lines)
        Text(what, fontSize = 12.sp, lineHeight = 15.sp, maxLines = 3, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.Line(on: Boolean) {
    Box(Modifier.weight(1f).padding(top = 27.dp).height(2.5.dp).clip(CircleShape).background(if (on) palette.online else palette.rim))
}

/** The line in the servers list that opens the sheet. */
@Composable
internal fun ProtectionEntry(onClick: () -> Unit) {
    Card(Modifier.clip(RoundedCornerShape(16.dp)).clickable(onClick = onClick), radius = 16.dp, padding = 12.dp) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            LucideIcon("shield", size = 22.dp, tint = palette.accentInk)
            Text(tr("Am I Protected?"), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
            LucideIcon("chevron.right", size = 14.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
