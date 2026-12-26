// Adding devices: one name, several (commas, spaces or new lines), or a generated series (phone1…phone5).
package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.joinNames
import local.vpnsync.model.parseNames
import local.vpnsync.model.shellQuoted
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.palette

/** Adds one or several devices: the server makes a profile for each VPN. */
fun openAddDevice(sheets: Sheets, store: Store, name: String, live: ServerLive) {
    val m = AddDeviceModel(sheets, store, name, live)
    m.me = sheets.open(
        tr("Add Devices"), tr("Cancel"),
        SheetAction(tr("Add"), enabled = { !m.working && m.names.isNotEmpty() && m.problems.isEmpty() }) { m.add() },
    ) { AddDeviceForm(m) }
}

private val deviceName = Regex("^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}$")

internal class AddDeviceModel(val sheets: Sheets, val store: Store, val server: String, val live: ServerLive) {
    var me: Sheet? = null
    var text by mutableStateOf("")
    var prefix by mutableStateOf("device")
    var start by mutableIntStateOf(1)
    var count by mutableIntStateOf(5)
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    val names: List<String> get() = parseNames(text)

    val problems: List<String> get() {
        // names that differ only in case are one (as for vpn-sync and the Desktop folders)
        val existing = live.allDevices.map { it.name.lowercase() }.toSet()
        val seen = mutableSetOf<String>()
        val out = mutableListOf<String>()
        for (n in names) {
            if (n.lowercase() in seen) out += tr("%@ is listed twice.", n)
            seen += n.lowercase()
            if (!deviceName.matches(n)) out += tr("%@: use 1–15 letters, numbers, - or _, not starting with -.", n)
            else if (n.lowercase() in existing) out += tr("%@ already exists.", n)
        }
        if (names.size > 50) out += tr("At most 50 devices at a time.")
        return out
    }

    fun fill() { text = (start until start + count).joinToString(", ") { "$prefix$it" } }

    fun add() {
        val list = names
        if (working || list.isEmpty()) return
        working = true; error = null
        store.launchChange {
            try {
                store.tool(server, "/usr/local/sbin/vpn-add-client ${list.joinToString(" ") { shellQuoted(it) }}", timeout = 120 + 60 * list.size)
                live.refreshDevices()
                store.show(if (list.size == 1) tr("Created %@. Sync on the Mac to copy its profiles to the Desktop.", list[0])
                           else tr("Created %lld devices. Sync on the Mac to copy their profiles to the Desktop.", list.size))
                sheets.close(me)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                live.refreshDevices()        // some may have been created before the failure
                error = said(e)
            } finally { working = false }
        }
    }
}

@Composable
private fun AddDeviceForm(m: AddDeviceModel) {
    BusyOverlay(m.working) {
        Column {
            val vpns = m.live.vpns.map { it.second }.ifEmpty { listOf("OpenVPN", "WireGuard") }
            val problem = m.problems.firstOrNull()
            FormSection(
                footer = problem ?: tr("One or more names, separated by commas, spaces or new lines. Each device gets a profile for every VPN on %@: %@.", m.server, joinNames(vpns)),
                footerColor = if (problem != null) palette.danger else null,
            ) {
                row { RowTextField(m.text, { m.text = it }, tr("Names, e.g. phone2, tv, laptop"), RowPadding.fillMaxWidth(), enabled = !m.working, singleLine = false) }
            }
            FormSection(header = tr("Or generate names")) {
                row { RowTextField(m.prefix, { m.prefix = it }, tr("Prefix"), RowPadding.fillMaxWidth(), enabled = !m.working) }
                row { StepperRow(tr("From %lld", m.start), m.start, 0..999) { m.start = it } }
                row { StepperRow(if (m.count == 1) tr("1 device") else tr("%lld devices", m.count), m.count, 1..50) { m.count = it } }
                row { ActionRow(tr("Fill In %@%lld…%@%lld", m.prefix, m.start, m.prefix, m.start + m.count - 1), enabled = m.prefix.isNotEmpty()) { m.fill() } }
            }
            if (m.working) {
                FormSection { row { ProgressRow(if (m.names.size == 1) tr("Creating 1 device… about 10 seconds each.") else tr("Creating %lld devices… about 10 seconds each.", m.names.size)) } }
            }
            FormError(m.error)
        }
    }
}
