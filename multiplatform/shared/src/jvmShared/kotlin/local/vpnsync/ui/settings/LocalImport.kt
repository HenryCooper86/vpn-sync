package local.vpnsync.ui.settings

// This computer's own `vpn-sync` command: the servers it already knows, offered for import (desktop only). The list
// itself comes from desktopMain's LocalVpnSync, handed over through [LocalImport.scan] by the desktop's Main.

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import local.vpnsync.ssh.ExportedServer
import local.vpnsync.store.Store
import local.vpnsync.store.importExported
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets

/** A server `vpn-sync` knows: importable ([server] set) or not, and why ([problem]). */
class LocalServerRow(val name: String, val server: ExportedServer?, val problem: String?)

/** Set at start by the desktop app: reads this computer's vpn-sync servers. Null where there is no such command (Android). */
object LocalImport {
    var scan: (() -> List<LocalServerRow>)? = null
}

/** The rows, which are ticked, and the work of importing them. */
internal class LocalModel(val store: Store, val rows: List<LocalServerRow>, private val scope: CoroutineScope = store.scope) {
    val picked = mutableStateListOf<String>().also { l -> rows.filter { it.server != null }.forEach { l += it.name } }
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    val canImport: Boolean get() = picked.isNotEmpty() && !working

    fun toggle(name: String) { if (name in picked) picked -= name else picked += name }

    fun import(done: () -> Unit) {
        if (!canImport) return
        val chosen = rows.filter { it.name in picked }.mapNotNull { it.server }
        working = true; error = null
        scope.launch {
            try {
                val n = store.importExported(chosen)
                store.show(if (n == 1) tr("Imported 1 server.") else tr("Imported %lld servers.", n))
                done()
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false }
        }
    }
}

/** This computer's vpn-sync servers, as a sheet. */
fun openLocalServers(sheets: Sheets, store: Store) {
    val rows = try { LocalImport.scan?.invoke() ?: emptyList() } catch (e: Exception) { emptyList() }
    val model = LocalModel(store, rows)
    sheets.show(
        tr("This Computer's vpn-sync"), dismissLabel = tr("Cancel"),
        action = SheetAction(tr("Import"), enabled = { model.canImport }) { model.import { sheets.close() } },
    ) { LocalServersContent(model) }
}

@Composable
internal fun LocalServersContent(m: LocalModel) {
    Column {
        if (m.rows.isEmpty()) {
            Footnote(tr("This computer's vpn-sync has no servers."))
        } else {
            Section(
                footer = tr("The servers the vpn-sync command here already knows, with their keys and pinned host keys. Importing copies the keys into this app's secure storage."),
            ) {
                m.rows.forEachIndexed { i, r ->
                    if (i > 0) RowDivider()
                    val ok = r.server != null
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 56.dp).let { if (ok) it.clickable { m.toggle(r.name) } else it }.padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Checkbox(r.name in m.picked, { m.toggle(r.name) }, enabled = ok && !m.working)
                        Column(Modifier.weight(1f)) {
                            Text(
                                r.name, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium,
                                color = if (ok) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
                            )
                            val line = r.server?.let { "${it.user}@${it.host}" } ?: r.problem ?: ""
                            Text(line, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = if (ok) 1f else 0.7f))
                        }
                    }
                }
            }
        }
        ErrorLine(m.error)
        if (m.working) {
            Row(Modifier.padding(top = 16.dp, start = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text(tr("Importing…"), style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
}
