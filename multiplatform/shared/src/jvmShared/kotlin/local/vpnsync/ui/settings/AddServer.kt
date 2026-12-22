package local.vpnsync.ui.settings

// Add a server by hand, in two steps as ssh does it: its name, address, port, user and private key; then the
// server's host key fingerprint, which the user checks and accepts before anything is saved or pinned.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import local.vpnsync.store.NewServer
import local.vpnsync.store.Store
import local.vpnsync.store.addServer
import local.vpnsync.store.addServerByHand
import local.vpnsync.store.remove
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.server.openSetUp

/** What the add-server sheet holds and does. Nothing is saved until [accept]; the private key stays in memory. */
internal class AddServerModel(val store: Store, private val scope: CoroutineScope = store.scope) {
    var name by mutableStateOf("")
    var host by mutableStateOf("")
    var port by mutableStateOf("22")
    var user by mutableStateOf("ubuntu")
    var key by mutableStateOf("")
    /** The key came from a file: its name, instead of the text. */
    var keyFile by mutableStateOf<String?>(null)

    /** Step two: the host key the server showed, waiting for the user's yes. */
    var found by mutableStateOf<NewServer?>(null)
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    val canLookUp: Boolean get() = !working && name.isNotBlank() && host.isNotBlank() && key.isNotBlank()

    /** Reads the key file the user picks. */
    fun chooseFile() {
        scope.launch {
            try {
                val f = store.platform.pickFile() ?: return@launch
                key = f.bytes.decodeToString(); keyFile = f.name; error = null
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) }
        }
    }

    /** Step one: checks what was typed and asks the server for its host key. Nothing is saved. */
    fun lookUp() {
        if (!canLookUp) return
        val p = port.trim().toIntOrNull()
        if (p == null || p !in 1..65535) { error = tr("The SSH port is a number from 1 to 65535."); return }
        working = true; error = null
        scope.launch {
            try {
                found = store.addServerByHand(name, host, p, user, key)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false }
        }
    }

    /** Step two, only on the user's yes: logs in with the host key pinned, then saves; [done] when that worked. */
    fun accept(done: (needsSetUp: Boolean) -> Unit) {
        val s = found ?: return
        if (working) return
        working = true; error = null
        scope.launch {
            try {
                val added = store.addServer(s)
                key = ""            // (the key is saved in the secret store now)
                done(added.needsSetUp)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false }
        }
    }

    /**
     * Setting the added server up failed, and what was typed is to be changed: it is forgotten on this device (the server
     * itself isn't touched), so its name is free again, and the form is as it was filled in, with its key.
     */
    fun startOver() {
        val s = found ?: return
        if (store.server(s.name) != null) store.remove(s.name)
        key = s.pem; found = null; error = null
    }

    /** Back from the host key to the form: the key is not trusted. */
    fun back() { if (!working) { found = null; error = null } }
}

/** Add Server by hand, as a sheet. */
fun openAddServer(sheets: Sheets, store: Store) = openAddServer(sheets, AddServerModel(store))

private fun openAddServer(sheets: Sheets, model: AddServerModel) {
    var me: Sheet? = null
    me = sheets.show(tr("Add Server"), dismissLabel = tr("Cancel")) { AddServerContent(model, onDone = { setUp ->
        sheets.close(me)
        // a server with no VPN Sync tools on it: what it needs is next
        if (setUp) model.found?.let { openSetUp(sheets, model.store, it.name, onStartOver = { model.startOver(); openAddServer(sheets, model) }) }
    }) }
}

@Composable
internal fun AddServerContent(model: AddServerModel, onDone: (needsSetUp: Boolean) -> Unit) {
    val found = model.found
    if (found == null) FormStep(model) else HostKeyStep(model, found, onDone)
}

@Composable
private fun FormStep(m: AddServerModel) {
    var show by remember { mutableStateOf(false) }
    val fieldModifier = Modifier.fillMaxWidth()
    Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        OutlinedTextField(m.name, { m.name = it }, fieldModifier.testTag("name"), label = { Text(tr("Name")) }, placeholder = { Text(tr("MyServer")) }, singleLine = true, enabled = !m.working)
        OutlinedTextField(
            m.host, { m.host = it }, fieldModifier.testTag("host"), label = { Text(tr("Address")) }, singleLine = true, enabled = !m.working,
            supportingText = { Text(tr("The server's public IP or hostname.")) },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(
                m.port, { m.port = it.filter(Char::isDigit).take(5) }, Modifier.weight(1f).testTag("port"), label = { Text(tr("SSH Port")) },
                singleLine = true, enabled = !m.working, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
            )
            OutlinedTextField(
                m.user, { m.user = it }, Modifier.weight(2f).testTag("user"), label = { Text(tr("User")) }, singleLine = true, enabled = !m.working,
                keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
            )
        }
        if (m.keyFile != null) {
            Card(padding = 12.dp) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LucideIcon("key", size = 18.dp)
                    Text(tr("Key from %@", m.keyFile ?: ""), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                    TextButton({ m.key = ""; m.keyFile = null }, enabled = !m.working) { Text(tr("Remove")) }
                }
            }
        } else {
            OutlinedTextField(
                m.key, { m.key = it }, fieldModifier.testTag("key"), label = { Text(tr("Private Key")) }, minLines = 4, maxLines = 6, enabled = !m.working,
                textStyle = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                visualTransformation = if (show) VisualTransformation.None else PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
                supportingText = { Text(tr("Paste the private key, or choose its file. Ed25519, ECDSA and RSA keys work.")) },
                trailingIcon = {
                    IconButton({ show = !show }, Modifier.semantics { contentDescription = if (show) tr("Hide") else tr("Show") }) {
                        LucideIcon(if (show) "eye-off" else "eye", size = 18.dp)
                    }
                },
            )
            OutlinedButton({ m.chooseFile() }, enabled = !m.working) {
                LucideIcon("folder-open", size = 16.dp)
                Text(tr("Choose File…"), Modifier.padding(start = 8.dp))
            }
        }
        ErrorLine(m.error)
        if (m.working) Progress(tr("Fetching host key…"))
        PrimaryButton(tr("Next"), enabled = m.canLookUp, working = false) { m.lookUp() }
    }
}

@Composable
private fun HostKeyStep(m: AddServerModel, s: NewServer, onDone: (needsSetUp: Boolean) -> Unit) {
    Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(tr("Check the server's identity"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        Text(
            tr("This is the fingerprint of %@'s SSH host key. VPN Sync will only ever talk to a server with this key. On a server you just created it's normally fine to accept; to be sure, compare it with the output of `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the server.", s.name),
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Card(padding = 14.dp) {
            Text(s.hostKeyType, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            SelectionContainer {
                Text(s.fingerprint, Modifier.padding(top = 4.dp).testTag("fingerprint"), style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Medium))
            }
            Text("${s.user}@${s.host}:${s.port}", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        ErrorLine(m.error)
        if (m.working) Progress(tr("Logging in to %@…", s.name))
        PrimaryButton(tr("Accept and Add Server"), enabled = !m.working) { m.accept(onDone) }
        TextButton({ m.back() }, Modifier.fillMaxWidth(), enabled = !m.working) { Text(tr("Back")) }
    }
}

@Composable
private fun Progress(text: String) {
    Row(Modifier.padding(start = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}
