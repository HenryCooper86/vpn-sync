// A device's one-time setup link, which has its new profile: the same section as on the device's page, on its own
// (Send New Profile in the Disguise sheet).
package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.Sheets

internal fun openSendProfile(sheets: Sheets, store: Store, server: String, device: String, title: String) {
    sheets.show(title) { SendProfileContent(store, server, device, title) }
}

@Composable
private fun SendProfileContent(store: Store, server: String, device: String, title: String) {
    val sub = remember { DeviceSubscription() }
    val setup = remember { DeviceSetupLink() }
    // (opened by a change that ended while the app was left: asked once it's open again)
    val away = store.inBackground || store.locked
    var asked by remember { mutableStateOf(false) }
    LaunchedEffect(away) {
        if (away || asked) return@LaunchedEffect
        sub.load(device, server, store)
        if (sub.state?.on == true) setup.load(device, server, store)
        asked = true
    }
    Column(Modifier.fillMaxWidth()) {
        // why there is no link: subscriptions are off, or the server didn't answer
        if (sub.loading || sub.state?.on != true) FormSection {
            val note = sub.note
            if (note != null) row { NoteRow(note) } else row { ProgressRow(tr("Asking %@…", server)) }
        }
        SetupLinkSection(store, setup, sub, server, device, title)
    }
}
