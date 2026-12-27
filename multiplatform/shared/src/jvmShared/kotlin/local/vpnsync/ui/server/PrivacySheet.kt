package local.vpnsync.ui.server

// Privacy & Protection, one sheet for each server (app/PrivacySheet.swift): what devices can reach and what is kept about
// them (vpn-privacy) on the Privacy tab, how the server itself is secured (the audit, in ServerCareCard.kt) on Security.

import local.vpnsync.ui.LocalRemote
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.model.ServerPrivacy
import local.vpnsync.store.ServerCare
import local.vpnsync.store.Store
import local.vpnsync.store.launchCareWork
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.Switch
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.Segments
import local.vpnsync.ui.palette

internal enum class PrivacyTab { privacy, security }

/** What the sheet holds: the tab, and what each of the two shows and does. */
internal class PrivacyModel(val sheets: Sheets, val store: Store, val server: String, val care: ServerCare, tab: PrivacyTab = PrivacyTab.privacy) {
    var tab by mutableStateOf(tab)
    val audit = AuditModel(sheets, store, server, care)

    fun load() { store.launchCareWork { care.loadPrivacy(server, store) } }

    fun set(k: ServerPrivacy.Key, on: Boolean, choice: String? = null, samePerson: Boolean? = null) {
        store.launchChange { care.setPrivacy(k, on, server, store, choice, samePerson) }
    }

    /** The server's tools are too old: they're updated from here, in this sheet's place. */
    fun setUp() { sheets.close(); openSetUp(sheets, store, server, toolsOnly = true) }
}

internal fun openPrivacy(sheets: Sheets, store: Store, server: String, care: ServerCare, tab: PrivacyTab = PrivacyTab.privacy) {
    val m = PrivacyModel(sheets, store, server, care, tab)
    sheets.show(tr("Privacy & Protection")) { PrivacySheetContent(m) }
}

@Composable
internal fun PrivacySheetContent(m: PrivacyModel) {
    Column(Modifier.fillMaxWidth()) {
        Text(
            m.server, fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.align(Alignment.CenterHorizontally).padding(bottom = 8.dp),
        )
        Segments(listOf(PrivacyTab.privacy to tr("Privacy"), PrivacyTab.security to tr("Security")), m.tab, modifier = Modifier.fillMaxWidth()) { m.tab = it }
        if (m.tab == PrivacyTab.privacy) PrivacyContent(m) else AuditContent(m.audit)
    }
}

/** The four switches, under a card that says how many are on and what is missing. */
@Composable
internal fun PrivacyContent(m: PrivacyModel) {
    val care = m.care
    LaunchedEffect(Unit) { m.load() }
    val state = care.privacy
    Column(Modifier.fillMaxWidth().padding(top = 14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (state == null) {
            Card(padding = 0.dp) {
                val note = care.privacyNote
                if (note == null) ProgressRow(tr("Asking %@…", m.server))
                else Column(RowPadding.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(note, fontSize = 14.sp, color = if (care.privacyNeedsTools) MaterialTheme.colorScheme.onSurfaceVariant else palette.danger)
                    if (care.privacyNeedsTools) SmallButton(tr("Set Up…")) { m.setUp() } else SmallButton(tr("Try Again")) { m.load() }
                }
            }
        } else {
            PrivacyHero(state, m.server)
            Card(padding = 0.dp) {
                for (k in ServerPrivacy.Key.entries) {
                    if (k != ServerPrivacy.Key.entries.first()) HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                    PrivacyRow(m, k, state)
                }
            }
            Text(
                tr("Changes take a few seconds. Devices stay connected and need no new profile."),
                fontSize = 12.sp, lineHeight = 16.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 12.dp),
            )
        }
    }
}

/** How many of the four are on: orange until all are on and work, then green. */
@Composable
private fun PrivacyHero(state: ServerPrivacy, server: String) {
    val p = palette
    val tint = if (state.allGood) p.online else p.warning
    Card {
        Row(
            Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.testTag("privacy-hero"),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Box(Modifier.size(52.dp).clip(CircleShape).background(tint.copy(alpha = 0.18f)), contentAlignment = Alignment.Center) {
                LucideIcon(if (state.allGood) "shield-check" else "shield-alert", size = 26.dp, tint = tint)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(state.headline, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                Text(state.summary(server), fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                for (i in ServerPrivacy.Key.entries.indices) {
                    Box(Modifier.width(6.dp).height(26.dp).clip(CircleShape).background(if (i < state.onCount) tint else p.rim))
                }
            }
        }
    }
}

private val ServerPrivacy.Key.icon: String
    get() = when (this) {
        ServerPrivacy.Key.apart -> "monitor-smartphone"
        ServerPrivacy.Key.dns -> "globe"
        ServerPrivacy.Key.logs -> "clock"
        ServerPrivacy.Key.internals -> "server"
    }

/** The height of a row's icon; the switch is centred on it, whatever room it takes to be touched. */
private val iconSize = 34.dp

@Composable
private fun PrivacyRow(m: PrivacyModel, k: ServerPrivacy.Key, s: ServerPrivacy) {
    val care = m.care
    val idle = care.privacyChanging == null
    val fixed = k == ServerPrivacy.Key.dns && s.adGuard
    Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 14.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(iconSize).clip(RoundedCornerShape(9.dp)).background(palette.track), contentAlignment = Alignment.Center) {
            LucideIcon(k.icon, size = 18.dp, tint = palette.accentInk)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(k.title, fontSize = 15.sp, lineHeight = 19.sp, fontWeight = FontWeight.SemiBold)
                Text(k.about(m.server), fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (s[k].on || fixed) PrivacyChoice(m, k, s, idle)
            val why = care.privacyFailed?.takeIf { it.key == k }?.why ?: if (s[k].on) s.problem(k) else null
            if (why != null) Text(why, fontSize = 12.sp, lineHeight = 16.sp, color = palette.warning)
        }
        // (the spinner is under the switch: beside it, the words would be wrapped again while it turns)
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(Modifier.height(iconSize), contentAlignment = Alignment.Center) {
                Switch(
                    s[k].on, { m.set(k, it) }, enabled = idle && !fixed,
                    modifier = Modifier.wrapContentHeight(unbounded = true).testTag("privacy-${k.name}").semantics { contentDescription = k.title },
                )
            }
            if (care.privacyChanging == k) Spinner()
        }
    }
}

/** What goes with a switch that is on. */
@Composable
private fun PrivacyChoice(m: PrivacyModel, k: ServerPrivacy.Key, s: ServerPrivacy, idle: Boolean) {
    when (k) {
        ServerPrivacy.Key.apart -> {
            val label = tr("Allow it between one person's devices")
            Row(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(palette.track).padding(horizontal = 12.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(label, fontSize = 13.sp, lineHeight = 17.sp, modifier = Modifier.weight(1f))
                Switch(
                    s.samePerson, { m.set(ServerPrivacy.Key.apart, true, samePerson = it) }, enabled = idle,
                    modifier = Modifier.testTag("privacy-same-person").semantics { contentDescription = label },
                )
            }
        }
        ServerPrivacy.Key.dns ->
            if (s.adGuard) Text(
                if (s[k].on) tr("AdGuard Home does this here.") else s.problem(k) ?: tr("AdGuard Home looks names up here, in the clear. Its panel sets that, under DNS settings."),
                fontSize = 12.sp, lineHeight = 16.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
            ) else ChoiceMenu(tr("DNS provider"), ServerPrivacy.providers, s.provider, idle, "privacy-provider") { m.set(k, true, choice = it) }
        ServerPrivacy.Key.logs ->
            ChoiceMenu(tr("Delete logs"), ServerPrivacy.dayChoices.map { it to ServerPrivacy.after(it) }, s.days, idle, "privacy-days") { m.set(k, true, choice = it.toString()) }
        ServerPrivacy.Key.internals -> {}
    }
}

/** A small button that shows what is chosen and opens the others. */
@Composable
private fun <T> ChoiceMenu(what: String, options: List<Pair<T, String>>, selected: T, enabled: Boolean, tag: String, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val title = options.firstOrNull { it.first == selected }?.second ?: selected.toString()
    Box {
        androidx.compose.material3.FilledTonalButton(
            { open = true }, enabled = enabled, contentPadding = PaddingValues(start = 12.dp, end = 10.dp),
            colors = androidx.compose.material3.ButtonDefaults.filledTonalButtonColors(containerColor = palette.pill, contentColor = palette.accentInk),
            border = androidx.compose.foundation.BorderStroke(1.dp, palette.rim),
            // (as wide as the row with a remote: the arrows go down to what's under the switch they come from)
            modifier = (if (LocalRemote.current) Modifier.fillMaxWidth() else Modifier).height(32.dp).testTag(tag).semantics { contentDescription = what },
        ) {
            Text(title, fontSize = 14.sp)
            Box(Modifier.size(6.dp))
            LucideIcon("chevron.down", size = 14.dp)
        }
        Menu(open, { open = false }) {
            for ((v, text) in options) DropdownMenuItem(
                text = { Text(text) }, onClick = { open = false; if (v != selected) onSelect(v) },
                trailingIcon = if (v == selected) { { LucideIcon("check", size = 16.dp) } } else null,
            )
        }
    }
}
