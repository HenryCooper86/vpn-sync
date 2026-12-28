// What only a Linux computer has in the sheet This Computer. Connect away from Wi-Fi you trust: with NetworkManager. Block the
// internet without the VPN: the app does it itself (a table of nftables), so it's a switch.
package local.vpnsync.ui.link

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import local.vpnsync.link.LinuxAway
import local.vpnsync.link.LinuxDevice
import local.vpnsync.link.Net
import local.vpnsync.model.sentences
import local.vpnsync.tr
import local.vpnsync.ui.devices.SwitchRow
import local.vpnsync.ui.palette

@Composable
fun LinuxAwayRow(linux: LinuxDevice) {
    val away = linux.away
    LaunchedEffect(away) { while (true) { away.look(); delay(LinuxAway.LOOK_MS) } }
    // (switched on, it stays to be switched off, also when NetworkManager is gone)
    if (!away.possible && !away.enabled) return
    Column(Modifier.fillMaxWidth()) {
        SwitchRow(tr("Connect away from Wi-Fi you trust"), away.enabled) { away.enable(it) }
        val note = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp)
        @Composable fun say(text: String, warns: Boolean = false) =
            Text(text, note, fontSize = 13.sp, lineHeight = 17.sp, color = if (warns) palette.warning else MaterialTheme.colorScheme.onSurfaceVariant)
        away.problem?.let { say(it, warns = true) }
        if (!away.enabled) return@Column
        TrustedNames(away.names, LinuxAway::title) { away.forget(it) }
        val net = away.here?.net
        val name = (net as? Net.Wifi)?.name
        if (away.idle) say(tr("This computer no longer does this by itself. Switch it off and on again."), warns = true)
        if (net is Net.Wifi && name == null) say(tr("This Wi-Fi's name isn't known, so it isn't trusted."), warns = true)
        if (name != null && name !in away.names) TrustThis(LinuxAway.title(name)) { away.trust(name) }
        if (name != null && name in away.names && !linux.device.on) say(tr("On a Wi-Fi you trust."))
        say(tr("VPN Sync does this while it's closed too. On a cable or mobile data it connects: they aren't a Wi-Fi you trust."))
        if (linux.block) say(tr("While “Block the internet without the VPN” is on, it stays connected on a Wi-Fi you trust too."))
    }
}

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
