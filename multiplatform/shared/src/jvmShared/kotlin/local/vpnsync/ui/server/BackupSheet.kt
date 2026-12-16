package local.vpnsync.ui.server

// An encrypted backup of the server: a passphrase typed twice, the server's backup sealed with it here (BackupSeal), opened
// again, then saved where the user says (the desktop's save dialog; Android's) or shared (Android's share sheet). The
// passphrase and the sealed file are kept by this sheet only and dropped when it closes; the temporary file made for the
// share sheet is deleted as soon as it's handed on.

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.sp
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import local.vpnsync.model.BackupFile
import local.vpnsync.store.ServerCare
import local.vpnsync.store.Store
import local.vpnsync.store.launchCareWork
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.ActionRow
import local.vpnsync.ui.devices.FormError
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.palette

internal class BackupModel(val store: Store, val server: String, val care: ServerCare) {
    var pass by mutableStateOf("")
    var again by mutableStateOf("")
    var making by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    /** The sealed file, once it's made. */
    var file by mutableStateOf<ByteArray?>(null); private set
    val name: String = BackupFile.safeFileName(server, store.clock())
    private var closed = false

    val problem: BackupFile.Problem? get() = BackupFile.problem(pass, again)
    val onAndroid: Boolean get() = store.platform.os == "android"

    fun make() {
        if (making || problem != null) return
        making = true; error = null
        val p = pass
        store.launchCareWork {
            try {
                val made = care.backup(server, p, store)
                if (closed) return@launchCareWork
                file = made; pass = ""; again = ""
            } catch (e: CancellationException) { throw e } catch (e: Exception) { if (!closed) error = said(e) } finally { making = false }
        }
    }

    /** Asks where to save it (a computer's dialog, Android's file picker). */
    fun save() {
        val bytes = file ?: return
        store.launchCareWork { if (store.platform.saveAs(name, bytes)) store.show(tr("Saved %@", name)) }
    }

    /** Android's share sheet: the file is written for it and deleted once handed on (the share sheet makes its own copy). */
    fun share() {
        val bytes = file ?: return
        store.launchCareWork {
            val dir = File(store.platform.cacheDir, "backup-" + UUID.randomUUID())
            try {
                val f = withContext(Dispatchers.IO) {
                    dir.mkdirs()
                    File(dir, name).also { it.writeBytes(bytes); it.setReadable(false, false); it.setReadable(true, true) }
                }
                store.platform.share(listOf(f))
            } finally { withContext(Dispatchers.IO) { dir.deleteRecursively() } }
        }
    }

    /** The sheet closed: nothing of it stays. */
    fun clear() { closed = true; pass = ""; again = ""; file?.fill(0); file = null }
}

internal fun openBackup(sheets: Sheets, store: Store, server: String, care: ServerCare) {
    val m = BackupModel(store, server, care)
    sheets.show(tr("Backup"), onClose = { m.clear() }) { BackupContent(m) }
}

@Composable
internal fun BackupContent(m: BackupModel) {
    val made = m.file
    Column(Modifier.fillMaxWidth()) {
        if (made != null) {
            FormSection(footer = tr("Keep it somewhere other than this device, such as a cloud drive or another computer.")) {
                row { NoteText(tr("The backup is made."), palette.online) }
                if (m.onAndroid) row { ActionRow(tr("Save or Share the Backup…"), "square.and.arrow.up") { m.share() } }
                row { ActionRow(tr("Save File…"), "square.and.arrow.down") { m.save() } }
                row { Text(m.name, fontSize = 12.sp, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = androidx.compose.ui.Modifier.then(local.vpnsync.ui.devices.RowPadding)) }
            }
        } else {
            FormSection(
                header = tr("Passphrase"),
                footer = tr("Without this passphrase the file is of no use: nobody can open it, and it can't be found out. Write it down somewhere else too. It isn't kept on this device or on %@.", m.server),
            ) {
                row { CareField(m.pass, { m.pass = it }, tr("Passphrase"), "backup-pass", enabled = !m.making, secret = true) }
                row { CareField(m.again, { m.again = it }, tr("Passphrase again"), "backup-again", enabled = !m.making, secret = true) }
                val p = m.problem
                if (m.pass.isNotEmpty() && p != null && p != BackupFile.Problem.empty && (m.again.isNotEmpty() || p == BackupFile.Problem.short)) {
                    row { NoteText(BackupFile.words(p), palette.warning) }
                }
                row { ActionRow(tr("Make Backup"), enabled = p == null && !m.making) { m.make() } }
            }
            FormSection(footer = tr("It holds the server's keys, devices, limits, people and usage, and its alerts and dynamic DNS settings, encrypted. It's the same file the vpn-sync command and the Mac make. Restoring is done on the computer: vpn-sync restore, or Restore a Backup in VPN Sync on the Mac.")) {
                if (m.making) row { ProgressRow(tr("Making the backup of %@…", m.server)) }
            }
            FormError(m.error)
        }
    }
}
