// Connect with: the row in the sheet This Phone, and the list of VPN types it opens. It's there only where the app can
// connect with more than WireGuard.
package local.vpnsync.ui.link

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import local.vpnsync.link.LinkEntry
import local.vpnsync.link.LinkType
import local.vpnsync.link.ThisDevice
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.ActionRow
import local.vpnsync.ui.devices.FormError
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.NoteRow
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.Tick

/** What each type is, in a line. */
internal fun typeAbout(type: LinkType) = when (type) {
    LinkType.WireGuard -> tr("The usual one. Fast, and easy on the battery.")
    LinkType.AmneziaWG -> tr("WireGuard in disguise, for networks that block WireGuard.")
    LinkType.Reality -> tr("Looks like a visit to an ordinary website. For strict networks.")
    LinkType.Hysteria2 -> tr("Fast on poor connections. Uses UDP, which some networks slow down.")
    LinkType.Shadowsocks -> tr("Simple and light. Encrypted, but not disguised.")
    LinkType.OpenVPN -> tr("The oldest one. Slower, but works in many places.")
}

/** The row: the type the connection through [e]'s server uses. */
@Composable
internal fun TypeRow(store: Store, t: ThisDevice, e: LinkEntry) {
    val sheets = LocalSheets.current
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.Button) { openTypes(sheets, store, t, e) }.testTag("this-type").heightIn(min = 48.dp).then(RowPadding),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(tr("Connect with"), fontSize = 16.sp)
            Text(t.use(e)?.shown ?: tr("Choose…"), fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        LucideIcon("chevron.right", size = 16.dp, tint = MaterialTheme.colorScheme.outline)
    }
}

internal fun openTypes(sheets: Sheets, store: Store, t: ThisDevice, e: LinkEntry) {
    var me: Sheet? = null
    me = sheets.show(tr("Connect with"), id = "thisTypes") { TypesContent(store, t, e) { sheets.close(me) } }
}

@Composable
private fun TypesContent(store: Store, t: ThisDevice, e: LinkEntry, close: () -> Unit) {
    var looking by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var none by remember { mutableStateOf(false) }
    // (removed meanwhile, with its server or its device)
    val there = t.entry(e.server) == e
    LaunchedEffect(there) { if (!there) close() }
    if (!there) return
    val has = t.has(e)
    val use = t.use(e)
    // (two servers in a row are WireGuard's alone: any other type goes straight to this server)
    val first by produceState<String?>(null, e, use, t.fetching) { value = if (use == LinkType.WireGuard || use !in has) null else t.firstThrough(store, e) }
    val shown = use?.shown.orEmpty()
    fun look() {
        looking = true; error = null; none = false
        val before = has
        store.launchChange {
            try {
                t.lookForTypes(store, e.server, again = true)
                none = t.has(e) == before
            } catch (x: CancellationException) { throw x } catch (x: Exception) { error = said(x) } finally { looking = false }
        }
    }
    Column(Modifier.fillMaxWidth()) {
        val through = first
        FormSection(
            footer = if (through == null) null
                else if (store.phone) tr("With %@, this phone goes straight to %@, not through %@ first.", shown, e.server, through)
                else tr("With %@, this computer goes straight to %@, not through %@ first.", shown, e.server, through),
        ) {
            for (type in LinkType.entries.filter { it in has }) row { TypeChoice(type, type == use, "this-type-${type.id}") { t.useType(e, type) } }
            // (with the chosen one gone, the server may have it again by now)
            if (has == setOf(LinkType.WireGuard) && use == LinkType.WireGuard || use !in has && (t.types - has).isNotEmpty()) {
                row {
                    if (looking || t.fetching == e.server) ProgressRow(tr("Getting its profile…"))
                    else ActionRow(tr("Look for Other Types"), "arrow.clockwise") { look() }
                }
                if (none) row { NoteRow(tr("%@ has no other type on %@.", store.live[e.server]?.title(e.device) ?: e.device, e.server)) }
            }
        }
        FormError(error)
    }
}

/** One type to choose: its name, what it is, and whether it's the one. */
@Composable
internal fun TypeChoice(type: LinkType, chosen: Boolean, tag: String, enabled: Boolean = true, choose: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().selectable(chosen, enabled = enabled, role = Role.RadioButton, onClick = choose).testTag(tag).heightIn(min = 48.dp).then(RowPadding),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Tick(chosen)
        Column(Modifier.weight(1f)) {
            Text(type.shown, fontSize = 16.sp)
            Text(typeAbout(type), fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
