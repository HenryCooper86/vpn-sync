// Settings' app lock: a phone's switch as it always was; on Windows the switch (turning it off asks for Windows Hello),
// how long without use before it locks, and why it can't be turned on when Windows Hello isn't set up; on Linux why
// there is none (DesktopPlatform.canLock). Honest about what it is: it covers the app and encrypts nothing.
package local.vpnsync.ui.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import local.vpnsync.store.LOCK_AFTER_CHOICES
import local.vpnsync.store.Store
import local.vpnsync.store.lockAfterMinutes
import local.vpnsync.store.onComputer
import local.vpnsync.store.setLock
import local.vpnsync.tr

@Composable
internal fun LockSection(store: Store) {
    val p = store.platform
    if (!store.onComputer) {
        if (p.canLock) {
            Section(footer = tr("Asks for your fingerprint, face or screen lock when VPN Sync opens. Your servers' keys stay in this device's secure storage either way.")) {
                SettingsRow(tr("Lock the app"), icon = "lock", trailing = {
                    Switch(store.lockEnabled, { store.lockEnabled = it })
                })
            }
        }
        return
    }
    // (asked each time Settings opens: Windows Hello can be set up or removed meanwhile)
    var unavailable by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { unavailable = p.lockUnavailable() }
    if (!p.canLock) {
        if (p.os == "linux") Section(footer = unavailable) {
            SettingsRow(tr("Lock VPN Sync"), icon = "lock", trailing = { Switch(false, null, enabled = false) })
        }
        return
    }
    var minutes by remember { mutableStateOf(store.lockAfterMinutes) }
    Section(footer = tr("Asks for Windows Hello (your face, a fingerprint or your PIN) when VPN Sync opens, after the computer was locked or asleep, and after the time above without use. Turning it off asks too. It covers the app, and encrypts nothing: the vpn-sync command and the app's files aren't behind it.")) {
        SettingsRow(tr("Lock VPN Sync"), icon = "lock", trailing = {
            Switch(store.lockEnabled, { store.setLock(it) }, enabled = !store.unlocking && (store.lockEnabled || unavailable == null))
        })
        if (store.lockEnabled) {
            RowDivider()
            Column(Modifier.padding(12.dp)) {
                Text(tr("Lock after"), style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(start = 4.dp, bottom = 8.dp))
                Choices(LOCK_AFTER_CHOICES, minutes, { when (it) { 1 -> tr("1 minute"); 5 -> tr("5 minutes"); 15 -> tr("15 minutes"); else -> tr("1 hour") } }) {
                    minutes = it; store.lockAfterMinutes = it
                }
            }
        }
    }
    ErrorLine(store.lockProblem ?: unavailable.takeIf { !store.lockEnabled })
}
