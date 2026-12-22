package local.vpnsync.ui.settings

// Export to other devices: a .vpnsync file of the chosen servers (with their keys, and optionally the Lightsail key and
// provider tokens), sealed with a passphrase that is shown here, once, in the same format the Mac makes.

import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.model.listSep
import local.vpnsync.store.EXPORT_FILE_NAME
import local.vpnsync.store.Store
import local.vpnsync.store.awsKey
import local.vpnsync.store.exportBundle
import local.vpnsync.store.hasToken
import local.vpnsync.store.keyWorksOnIPhone
import local.vpnsync.store.newPassphrase
import local.vpnsync.store.provider
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.Switch
import local.vpnsync.ui.palette

/** What the export sheet holds: the chosen servers, the extras, the passphrase, and the work of saving. */
internal class ExportModel(val store: Store, private val scope: CoroutineScope = store.scope) {
    val picked = mutableStateListOf<String>().also { it += store.servers.map { s -> s.name } }
    var includeAWS by mutableStateOf(false)
    var includeTokens by mutableStateOf(false)
    /** Made once per sheet; shown, never kept anywhere else. */
    val passphrase: String = store.newPassphrase()
    var working by mutableStateOf(false)
    var saved by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    /** The servers whose key the iPhone can't use (RSA, ECDSA): a file with one is refused there, as a whole. */
    val notForIPhone: Set<String> by lazy { store.servers.map { it.name }.filter { !store.keyWorksOnIPhone(it) }.toSet() }

    val hasAWK: Boolean get() = store.awsKey != null
    /** The providers (Hetzner, DigitalOcean, Vultr, Tencent, Alibaba, Huawei) the chosen servers are on that this device has a token for. */
    val tokenProviders: List<CloudProvider> get() =
        CloudProvider.withTokens.filter { p -> store.hasToken(p) && picked.any { store.provider(it) == p } }

    val canSave: Boolean get() = picked.isNotEmpty() && !working

    fun toggle(name: String) { if (name in picked) picked -= name else picked += name; saved = false }

    /** Seals the file and asks where to save it. */
    fun save() {
        if (!canSave) return
        working = true; error = null
        val names = store.servers.map { it.name }.filter { it in picked }
        scope.launch {
            try {
                val bytes = store.exportBundle(names, includeAWS && hasAWK, includeTokens && tokenProviders.isNotEmpty(), passphrase)
                if (store.platform.saveAs(EXPORT_FILE_NAME, bytes)) saved = true
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false }
        }
    }
}

/** Export to other devices, as a sheet. */
fun openExport(sheets: Sheets, store: Store) {
    val model = ExportModel(store)
    sheets.show(tr("Export to Other Devices"), dismissLabel = tr("Close")) { ExportContent(model, onDone = { sheets.close() }) }
}

@Composable
internal fun ExportContent(m: ExportModel, onDone: () -> Unit) {
    val s = m.store
    Column {
        Section(tr("Servers")) {
            s.servers.forEachIndexed { i, srv ->
                if (i > 0) RowDivider()
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 52.dp).testTag("pick-${srv.name}")
                        .toggleable(srv.name in m.picked, enabled = !m.working, role = Role.Checkbox) { m.toggle(srv.name) }
                        .padding(horizontal = 16.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    // (no touch target of its own, which would push it 15 dp in from the other rows' icons)
                    Checkbox(srv.name in m.picked, null, enabled = !m.working)
                    Column(Modifier.weight(1f)) {
                        Text(srv.name, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
                        Text("${srv.user}@${srv.address}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (srv.name in m.notForIPhone) {
                            Text(tr("Not for an iPhone: its key isn't Ed25519, and the iPhone refuses a file with it."), Modifier.testTag("iphone-${srv.name}"),
                                style = MaterialTheme.typography.bodySmall, color = palette.danger)
                        }
                    }
                }
            }
        }
        if (m.hasAWK || m.tokenProviders.isNotEmpty()) {
            Section(footer = tr("They let the other device stop and start these servers. Leave them out if it shouldn't.")) {
                if (m.hasAWK) {
                    SettingsRow(tr("Include the Lightsail key"), icon = "key", trailing = { Switch(m.includeAWS, { m.includeAWS = it }, enabled = !m.working) })
                }
                if (m.hasAWK && m.tokenProviders.isNotEmpty()) RowDivider()
                if (m.tokenProviders.isNotEmpty()) {
                    SettingsRow(
                        m.tokenProviders.joinToString(listSep) { it.label }.let { names ->
                            when {
                                m.tokenProviders.all { it.isKeyed } -> tr("Include the %@ key", names)
                                m.tokenProviders.any { it.isKeyed } -> tr("Include the %@ token or key", names)
                                else -> tr("Include the %@ token", names)
                            }
                        }, icon = "key",
                        trailing = { Switch(m.includeTokens, { m.includeTokens = it }, enabled = !m.working) },
                    )
                }
            }
        }
        Section(tr("Passphrase"), footer = tr("Type it on the other device when it opens the file. It isn't kept anywhere: write it down before you close this.")) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, top = 8.dp, bottom = 8.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                SelectionContainer(Modifier.weight(1f)) {
                    Text(m.passphrase, Modifier.testTag("passphrase"), fontFamily = FontFamily.Monospace, fontSize = 20.sp, fontWeight = FontWeight.Medium)
                }
                IconButton(
                    { s.platform.copy(m.passphrase, sensitive = true); s.show(tr("Copied")) },
                    Modifier.semantics { contentDescription = tr("Copy") },
                ) { LucideIcon("doc.on.doc", size = 18.dp) }
            }
        }
        ErrorLine(m.error)
        if (m.working) {
            Row(Modifier.padding(top = 12.dp, start = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text(tr("Sealing the file…"), style = MaterialTheme.typography.bodyMedium)
            }
        }
        if (m.saved) Footnote(tr("Saved. Keep the passphrase until the file is imported."), color = local.vpnsync.ui.LocalPalette.current.online)
        Column(Modifier.padding(top = 16.dp)) {
            if (m.saved) PrimaryButton(tr("Done"), onClick = onDone)
            else PrimaryButton(tr("Save File…"), enabled = m.canSave, working = false) { m.save() }
        }
    }
}
