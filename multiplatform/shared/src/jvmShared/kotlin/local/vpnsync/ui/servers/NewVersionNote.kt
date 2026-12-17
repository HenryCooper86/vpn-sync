package local.vpnsync.ui.servers

// "VPN Sync 1.12.0 is out (this is 1.11.1)." at the top of the servers list (app/NewVersion.swift's NewVersionNote),
// with Update where this copy can replace itself (store/Update.kt, docs/updates.md) and the release's page; it can be
// hidden for that version. While it updates: the download's progress with Cancel, then the check, then the install.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import local.vpnsync.model.VersionCheck
import local.vpnsync.store.Store
import local.vpnsync.store.Updating
import local.vpnsync.store.cancelUpdate
import local.vpnsync.store.dismissNewVersion
import local.vpnsync.store.startUpdate
import local.vpnsync.store.updateWay
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon

/** Nothing when there is no newer version, or the switch is off, or the sample is open. */
@Composable
internal fun NewVersionNote(store: Store) {
    val v = store.newVersion ?: return
    val u = store.updating?.takeIf { it.version == v }
    Card(radius = 16.dp, padding = 12.dp) {
        if (u != null && u.busy) Busy(store, u) else Offer(store, v, u as? Updating.Stopped)
    }
}

/** The line with its buttons, and under it what helps before Update is pressed, or why the last try stopped. */
@Composable
private fun Offer(store: Store, v: String, stopped: Updating.Stopped?) {
    val way = store.updateWay
    // where the system could replace itself but this copy can't, it says so; the Mac and the tests just have the page
    val note = stopped?.message ?: way?.note(v)
        ?: if (way == null && store.platform.os in setOf("windows", "linux")) tr("This copy of VPN Sync can't replace itself. Download the new version from the release page.") else null
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            LucideIcon("arrow.up", size = 16.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                tr("VPN Sync %@ is out (this is %@).", v, store.appVersion()),
                Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium,
            )
            IconButton({ store.dismissNewVersion() }, Modifier.semantics { contentDescription = tr("Hide") }) { LucideIcon("xmark", size = 16.dp) }
        }
        if (note != null) {
            Text(
                note, style = MaterialTheme.typography.bodySmall,
                color = if (stopped != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.End)) {
            TextButton({ VersionCheck.page(v)?.let { store.platform.openUrl(it) } }) { Text(tr("Release Page")) }
            if (way != null && way.fileName(v) != null) {
                TextButton({ store.startUpdate() }) { Text(tr("Update"), fontWeight = FontWeight.SemiBold) }
            }
        }
    }
}

/** Downloading (with its progress and Cancel), checking, installing. */
@Composable
private fun Busy(store: Store, u: Updating) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            LucideIcon("arrow.up", size = 16.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                when (u) {
                    is Updating.Downloading -> tr("Downloading VPN Sync %@…", u.version)
                    is Updating.Checking -> tr("Checking the download…")
                    else -> tr("Installing VPN Sync %@…", u.version)
                },
                Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium,
            )
            if (u is Updating.Downloading || u is Updating.Checking) TextButton({ store.cancelUpdate() }) { Text(tr("Cancel")) }
        }
        val total = (u as? Updating.Downloading)?.total
        if (u is Updating.Downloading && total != null && total > 0) {
            LinearProgressIndicator({ (u.done.toFloat() / total).coerceIn(0f, 1f) }, Modifier.fillMaxWidth())
        } else {
            LinearProgressIndicator(Modifier.fillMaxWidth())
        }
    }
}
