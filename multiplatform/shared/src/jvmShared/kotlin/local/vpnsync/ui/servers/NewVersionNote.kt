package local.vpnsync.ui.servers

// "VPN Sync 1.12.0 is out (this is 1.11.1)." with a button for its page (app/NewVersion.swift's NewVersionNote), at
// the top of the servers list; it can be hidden for that version. It downloads and installs nothing.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import local.vpnsync.model.VersionCheck
import local.vpnsync.store.Store
import local.vpnsync.store.dismissNewVersion
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon

/** Nothing when there is no newer version, or the switch is off, or the sample is open. */
@Composable
internal fun NewVersionNote(store: Store) {
    val v = store.newVersion ?: return
    Card(radius = 16.dp, padding = 12.dp) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            LucideIcon("arrow.up", size = 16.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                tr("VPN Sync %@ is out (this is %@).", v, store.appVersion()),
                Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium,
            )
            TextButton({ VersionCheck.page(v)?.let { store.platform.openUrl(it) } }) { Text(tr("Release Page")) }
            IconButton({ store.dismissNewVersion() }, Modifier.semantics { contentDescription = tr("Hide") }) { LucideIcon("xmark", size = 16.dp) }
        }
    }
}
