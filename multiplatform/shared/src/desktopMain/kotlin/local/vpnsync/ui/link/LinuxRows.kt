// Block the internet without the VPN on Linux: the app does it itself (a table of nftables), so it's a switch.
package local.vpnsync.ui.link

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.link.LinuxDevice
import local.vpnsync.model.sentences
import local.vpnsync.tr
import local.vpnsync.ui.devices.SwitchRow

@Composable
fun LinuxBlockRow(linux: LinuxDevice) {
    Column(Modifier.fillMaxWidth()) {
        SwitchRow(tr("Block the internet without the VPN"), linux.block) { linux.block(it) }
        Text(
            sentences(tr("While you're connected, nothing leaves this computer outside the VPN. Printers and other devices at home can't be reached either."), tr("It doesn't cover containers and virtual machines.")),
            Modifier.padding(start = 16.dp, end = 16.dp, bottom = 10.dp),
            fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
