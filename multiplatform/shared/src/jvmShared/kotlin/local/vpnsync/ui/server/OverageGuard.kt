package local.vpnsync.ui.server

// The overage guard in the data allowance card: a switch, and a sheet to tick the devices to keep. Turning it on asks which
// devices to keep; the server does the rest by itself, also while this app is closed.

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.model.ServerGuard
import local.vpnsync.model.sentences
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.launchCareWork
import local.vpnsync.store.setGuard
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.FormError
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.Tick
import local.vpnsync.ui.palette

/** In the data allowance card: the server's own guard. Turning it on asks which devices to keep. */
@Composable
internal fun GuardRow(store: Store, server: String, live: ServerLive?) {
    val sheets = LocalSheets.current
    val g = store.guards[server]
    var error by remember(server) { mutableStateOf<String?>(null) }
    if (g != null) {
        val changing = server in store.guardChanging
        CardDivider()
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(tr("Overage guard: pause devices at 95%"), fontSize = 14.sp, modifier = Modifier.weight(1f))
            if (changing) Spinner(16.dp)
            Switch(g.on, { on ->
                if (on) openGuard(sheets, store, server, live)
                else { error = null; store.launchCareWork { error = store.setGuard(server, null) } }
            }, enabled = !changing, modifier = Modifier.testTag("guard-switch"))
        }
        Text(tr("The server does this by itself, also while this device is off. Devices you keep are never paused; the others resume when the next month starts."), fontSize = 12.sp, color = secondaryColor)
        if (g.on) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    listOfNotNull(g.keptText, g.pausedText).reduce { a, b -> sentences(a, b) }, fontSize = 12.sp,
                    color = if (g.kept.isEmpty() || g.paused > 0) palette.warning else secondaryColor, modifier = Modifier.weight(1f),
                )
                LinkButton(tr("Change…"), enabled = !changing, size = 12) { openGuard(sheets, store, server, live) }
            }
        }
        error?.let { Text(it, fontSize = 12.sp, color = palette.danger) }
    } else store.guardNotes[server]?.let { Text(it, fontSize = 12.sp, color = secondaryColor) }
}

internal class GuardModel(val sheets: Sheets, val store: Store, val server: String, val live: ServerLive?) {
    val keep = mutableStateListOf<String>().also { it += store.guards[server]?.kept ?: emptyList() }
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    /** The devices loaded so far, and the ones the guard keeps already (also when they aren't loaded: they stay kept until they are unticked). */
    val names: List<String> get() = ServerGuard.keepable((live?.allDevices?.map { it.name } ?: emptyList()) + (store.guards[server]?.kept ?: emptyList())).distinct()
    /** The device list isn't there yet: what is listed may not be all. */
    val notLoaded: Boolean get() = live?.allDevices.isNullOrEmpty()
    /** What is sent as the devices to keep: every ticked one, loaded or not. */
    val kept: List<String> get() = ServerGuard.keepable(keep).distinct()
    val on: Boolean get() = store.guards[server]?.on == true
    val canApply: Boolean get() = !working && store.allowances[server] != null

    fun toggle(n: String) { if (n in keep) keep.remove(n) else keep.add(n) }

    fun apply() {
        if (!canApply) return
        working = true; error = null
        val k = kept
        store.launchCareWork {
            try {
                val e = store.setGuard(server, k)
                if (e != null) error = e else sheets.close()
            } finally { working = false }
        }
    }
}

internal fun openGuard(sheets: Sheets, store: Store, server: String, live: ServerLive?) {
    val m = GuardModel(sheets, store, server, live)
    sheets.show(tr("Overage Guard"), dismissLabel = tr("Cancel"), action = SheetAction(if (m.on) tr("Save") else tr("Turn On"), enabled = { m.canApply }) { m.apply() }) { GuardContent(m) }
}

@Composable
internal fun GuardContent(m: GuardModel) {
    val a = m.store.allowances[m.server]
    Column(Modifier.fillMaxWidth()) {
        FormSection(header = tr("Devices to keep"), footer = if (a != null) tr("At 95%% of %@ a month, %@ pauses every device but the ones you keep, until the next month. A device you resume by hand stays resumed.", a.allowanceText, m.server) else null) {
            for (n in m.names) row {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Checkbox) { m.toggle(n) }.then(RowPadding).testTag("keep-$n"),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(m.live?.title(n) ?: n, fontSize = 16.sp, modifier = Modifier.weight(1f))
                    Tick(n in m.keep)
                }
            }
        }
        if (m.notLoaded) NoteText(tr("This server's devices haven't been read yet: only those kept already are listed."), palette.warning)
        if (m.kept.isEmpty()) NoteText(ServerGuard().keptText, palette.warning)
        FormError(m.error)
    }
}
