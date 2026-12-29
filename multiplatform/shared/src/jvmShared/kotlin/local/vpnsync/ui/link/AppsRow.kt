// Apps That Use the VPN: the row in the sheet This Phone, and the list it opens. Android's alone.
package local.vpnsync.ui.link

import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.link.AppChoice
import local.vpnsync.link.AppMode
import local.vpnsync.link.PhoneApp
import local.vpnsync.link.PhoneApps
import local.vpnsync.link.ThisDevice
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.Tick

private fun modeName(m: AppMode) = when (m) { AppMode.All -> tr("All apps"); AppMode.Only -> tr("Only these apps"); AppMode.Except -> tr("All except these") }

/** The row: what is chosen, and how many of it are on the phone. */
@Composable
fun AppsRow(t: ThisDevice, choice: AppChoice, apps: PhoneApps) {
    val sheets = LocalSheets.current
    val there = choice.chosen.count { apps.installed(it) }
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.Button) { openApps(sheets, t, choice, apps) }.testTag("this-apps").heightIn(min = 48.dp).then(RowPadding),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(tr("Apps That Use the VPN"), fontSize = 16.sp)
            Text(
                when {
                    choice.mode == AppMode.All -> modeName(AppMode.All)
                    there == 0 -> tr("All apps (none is chosen)")
                    else -> tr("%@: %lld", modeName(choice.mode), there)
                },
                fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        LucideIcon("chevron.right", size = 16.dp, tint = MaterialTheme.colorScheme.outline)
    }
}

/** What is chosen takes effect when the list is closed: one reconnection, not one for every tick. */
internal fun openApps(sheets: Sheets, t: ThisDevice, choice: AppChoice, apps: PhoneApps) {
    val before = choice.options()
    sheets.show(tr("Apps That Use the VPN"), id = "thisApps", onClose = { if (choice.options() != before) t.optionsChanged() }) { AppsContent(choice, apps) }
}

@Composable
private fun AppsContent(choice: AppChoice, apps: PhoneApps) {
    var list by remember { mutableStateOf<List<PhoneApp>?>(null) }
    // (the chosen ones first, as they were when the list was opened: rows don't move under the finger)
    LaunchedEffect(Unit) {
        val first = choice.only + choice.except
        list = apps.list().sortedWith(compareBy({ it.id !in first }, { it.name.lowercase() }))
    }
    Column(Modifier.fillMaxWidth()) {
        val mode = choice.mode
        val l = list
        // (an empty list doesn't mean no app: said up here, where it's seen before a long list of apps)
        val none = mode == AppMode.Only && l != null && choice.chosen.none { apps.installed(it) }
        FormSection(footer = if (none) tr("No app is chosen, so all apps use the VPN.") else tr("VPN Sync itself always uses the VPN.")) {
            for (m in AppMode.entries) row {
                Row(
                    Modifier.fillMaxWidth().selectable(m == mode, role = Role.RadioButton) { choice.choose(m) }.testTag("this-mode-${m.name}").heightIn(min = 48.dp).then(RowPadding),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Tick(m == mode)
                    Text(modeName(m), fontSize = 16.sp)
                }
            }
        }
        if (mode == AppMode.All) return@Column
        FormSection {
            if (l == null) row { ProgressRow(tr("Looking at this phone's apps…")) }
            else for (a in l) row {
                val on = a.id in choice.chosen
                Row(
                    Modifier.fillMaxWidth().toggleable(on, role = Role.Checkbox) { choice.toggle(a.id) }.testTag("this-app-${a.id}").heightIn(min = 52.dp).then(RowPadding),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    val icon = a.icon
                    if (icon != null) Image(icon, contentDescription = null, Modifier.size(32.dp)) else Box(Modifier.size(32.dp), contentAlignment = Alignment.Center) { LucideIcon("smartphone", size = 22.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant) }
                    Text(a.name, Modifier.weight(1f), fontSize = 16.sp)
                    Tick(on)
                }
            }
        }
    }
}
