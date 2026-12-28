// Block the internet without the VPN: Android does that itself, so the row says where, and opens it. Android's alone.
package local.vpnsync.ui.link

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.link.AppChoice
import local.vpnsync.link.PhoneApps
import local.vpnsync.link.ThisDevice
import local.vpnsync.tr
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.palette
import local.vpnsync.ui.server.SmallButton

/** Android says whether it blocks only while the tunnel is up (ThisDevice.blocks). */
@Composable
fun BlockRow(t: ThisDevice, choice: AppChoice, apps: PhoneApps, openSettings: () -> Unit) {
    Column(Modifier.fillMaxWidth().then(RowPadding), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(tr("Block the internet without the VPN"), fontSize = 16.sp)
        val small = MaterialTheme.colorScheme.onSurfaceVariant
        if (t.blocks) Text(tr("On: Android lets nothing out past the VPN."), fontSize = 13.sp, lineHeight = 17.sp, color = palette.online)
        else if (t.keptOn) Text(tr("Always-on VPN is on. Block connections without VPN is off."), fontSize = 13.sp, lineHeight = 17.sp, color = palette.warning)
        Text(tr("Android does this. In its VPN settings, tap the gear beside VPN Sync, then turn on Always-on VPN and Block connections without VPN."), fontSize = 13.sp, lineHeight = 17.sp, color = small)
        if (choice.chosen.any { apps.installed(it) }) Text(tr("Apps that don't use the VPN will have no internet while Android blocks connections."), fontSize = 13.sp, lineHeight = 17.sp, color = palette.warning)
        SmallButton(tr("Open VPN Settings")) { openSettings() }
    }
}
