// Connect away from Wi-Fi you trust: the switch, and while it's on the names that are trusted. Android's; a Linux computer's is in
// LinuxRows.kt, with the same list.
package local.vpnsync.ui.link

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import local.vpnsync.link.Away
import local.vpnsync.link.Net
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.Switch
import local.vpnsync.ui.devices.IconAction
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.palette
import local.vpnsync.ui.server.SmallButton

/** What the platform is asked for it. */
interface AwayAccess {
    /** Asks to be the VPN and for the precise location, with the system's questions; whether both were said yes to. */
    suspend fun ask(): Boolean
    fun granted(): Boolean
    /** The phone's own location switch: off, no app gets a Wi-Fi's name. */
    fun locationOn(): Boolean
}

private val why get() = tr("Android calls a Wi-Fi's name a location. VPN Sync uses it only to recognise the networks you trust.")

@Composable
fun AwayRow(away: Away, access: AwayAccess) {
    val sheets = LocalSheets.current
    val scope = rememberCoroutineScope()
    val small = MaterialTheme.colorScheme.onSurfaceVariant
    fun switch(yes: Boolean) {
        if (!yes) { away.enable(false); return }
        // (said first, then Android asks: only now, when it's switched on)
        sheets.confirm(tr("Recognise the Wi-Fi you trust?"), why, tr("Continue"), destructive = false) {
            scope.launch { if (access.ask()) away.enable(true) else sheets.toast(tr("Without the precise location VPN Sync can't tell one Wi-Fi from another.")) }
        }
    }
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).then(RowPadding), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(tr("Connect away from Wi-Fi you trust"), Modifier.weight(1f), fontSize = 16.sp)
            Switch(away.enabled, { switch(it) })
        }
        if (!away.enabled) return@Column
        val net = away.net
        val note = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp)
        TrustedNames(away.names, { it }) { away.forget(it) }
        val problem = away.warning() ?: when {
            !access.granted() -> tr("VPN Sync may not see the precise location any more, so it connects on every Wi-Fi.")
            !access.locationOn() -> tr("Location is off in Android's settings, so no Wi-Fi can be recognised: VPN Sync connects on all of them.")
            net is Net.Wifi && net.name == null -> tr("Android doesn't say this Wi-Fi's name, so it isn't trusted.")
            else -> null
        }
        if (problem != null) Text(problem, note, fontSize = 13.sp, lineHeight = 17.sp, color = palette.warning)
        val here = (net as? Net.Wifi)?.name
        if (here != null && here !in away.names) TrustThis(here) { away.trust(here) }
        Text(why, note, fontSize = 13.sp, lineHeight = 17.sp, color = small)
        Text(tr("After this phone restarts, it connects on every network until you open VPN Sync once."), note, fontSize = 13.sp, lineHeight = 17.sp, color = small)
    }
}

/** The Wi-Fi that is trusted, by [title], each with a way to stop; or that there is none. */
@Composable
internal fun TrustedNames(names: List<String>, title: (String) -> String, forget: (String) -> Unit) {
    for (name in names) Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title(name), Modifier.weight(1f), fontSize = 15.sp)
        IconAction("trash", tr("Stop trusting %@", title(name))) { forget(name) }
    }
    if (names.isEmpty()) Text(
        tr("No Wi-Fi is trusted yet, so VPN Sync connects on all of them."), Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp),
        fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
internal fun TrustThis(title: String, trust: () -> Unit) =
    Column(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp).testTag("this-trust")) { SmallButton(tr("Trust “%@”", title)) { trust() } }
