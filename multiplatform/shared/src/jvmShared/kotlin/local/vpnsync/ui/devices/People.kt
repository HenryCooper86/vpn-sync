// People on a server: whoever uses the devices, with their data together, a limit, a last day and pausing for all
// of their devices (vpn-usage person…), as PeopleViews.swift does.
package local.vpnsync.ui.devices

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.DeviceInfo
import local.vpnsync.model.ServerText
import local.vpnsync.model.UsageState
import local.vpnsync.model.formatBytes
import local.vpnsync.model.listSep
import local.vpnsync.model.shellQuoted
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.PausedBadge
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.UsageMeter
import local.vpnsync.ui.palette
import local.vpnsync.ui.LocalSheet

/** People: who uses the devices, with a limit, a last day and pausing for all of their devices. */
fun openPeople(sheets: Sheets, store: Store, name: String, live: ServerLive) {
    sheets.show(tr("People")) { PeopleList(store, name, live) }
}

@Composable
private fun PeopleList(store: Store, server: String, live: ServerLive) {
    val sheets = LocalSheets.current
    val people = live.usage?.people ?: emptyList()
    Column {
        FormSection {
            if (people.isEmpty()) row { NoteRow(tr("No one yet. Give a device to a person here or on the device's page.")) }
            for (p in people) row { PersonRow(store, p.name, p.devices, live) { openPerson(sheets, store, server, p.name, live) } }
        }
        FormSection(footer = tr("A person's devices can share a data limit and a last day, and be paused together. Names stay on the server.")) {
            row { ActionRow(tr("Add Person…"), "person.badge.plus") { openAssign(sheets, store, server, null, live) } }
        }
    }
}

@Composable
private fun PersonRow(store: Store, name: String, devices: List<String>, live: ServerLive, onClick: () -> Unit) {
    val u = live.usage ?: UsageState()
    val sum = u.usageOfPerson(name)
    val online = devices.count { live.isOnline(it) }
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).padding(start = 16.dp, end = 12.dp, top = 12.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(name, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                devices.mapNotNull { u.paused[it] }.firstOrNull { it.person == name }?.let { PausedBadge(it) }
                Spacer(Modifier.weight(1f))
                if (online > 0) Text(tr("%lld online", online), fontSize = 12.sp, color = palette.online)
            }
            Text(devices.joinToString(listSep) { u.title(it) }, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(tr("%@ today, %@ this month", formatBytes(sum.today), formatBytes(sum.month)), fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                u.personLimits[name]?.tightest(sum)?.let { UsageMeter(it.fraction, width = 40.dp) }
            }
            u.expiryNoteOfPerson(name)?.let { Text(it.text, fontSize = 11.sp, color = if (it.soon) palette.warning else MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        LucideIcon("chevron.right", size = 16.dp, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(start = 8.dp))
    }
}

// MARK: one person

internal fun openPerson(sheets: Sheets, store: Store, server: String, person: String, live: ServerLive) {
    sheets.show(person) { PersonView(store, server, person, live) }
}

@Composable
private fun PersonView(store: Store, server: String, person: String, live: ServerLive) {
    val sheets = LocalSheets.current
    var busy by remember { mutableStateOf(false) }
    val u = live.usage ?: UsageState()
    val sum = u.usageOfPerson(person)
    val devices = u.people.firstOrNull { it.name == person }?.devices ?: emptyList()
    val limit = u.personLimits[person]
    val pauses = devices.mapNotNull { u.paused[it] }
    // a person with no devices left is gone
    val me = LocalSheet.current
    LaunchedEffect(devices.isEmpty()) { if (devices.isEmpty()) sheets.close(me) }

    fun run(command: String, done: String, more: String = "") {
        busy = true
        store.launchChange {
            try {
                store.newTool(server, "vpn-usage", command, shellQuoted(person) + more)
                store.show(done)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { store.show(said(e)) }
            finally { busy = false }
            live.refreshUsage()
        }
    }

    BusyOverlay(busy) {
        Column {
            FormSection(header = tr("Data of all devices")) {
                row { ValueRow(tr("Today"), formatBytes(sum.today)) }
                row { ValueRow(tr("This month"), formatBytes(sum.month)) }
                if (limit != null) row {
                    Column(RowPadding.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(limit.summary, fontSize = 15.sp)
                        limit.tightest(sum)?.let { t ->
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                UsageMeter(t.fraction, width = 120.dp)
                                Text(t.text, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
                u.personPlaces[person]?.let { row { ValueRow(tr("Devices at once"), it.summary) } }
                pauses.firstOrNull { it.person == person }?.let { p ->
                    row {
                        Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            LucideIcon("pause.circle.fill", size = 18.dp, tint = palette.warning)
                            Text(p.label, fontSize = 15.sp, color = palette.warning)
                        }
                    }
                }
                u.expiryNoteOfPerson(person)?.let { row { ValueRow(tr("Internet"), it.text) } }
            }
            FormSection {
                if (pauses.size < devices.size || pauses.any { it.person != person || it.reason != "manual" }) {
                    row { ActionRow(tr("Pause All Devices"), "pause") { run("person-pause", tr("%@'s devices are paused.", person)) } }
                }
                if (pauses.any { it.person == person && it.reason != "expired" }) {
                    row { ActionRow(tr("Resume All Devices"), "play") { run("person-resume", tr("%@'s devices have internet again.", person)) } }
                }
                row { ActionRow(if (u.personExpiry[person] == null) tr("Set Last Day…") else tr("Change Last Day…"), "calendar") { openLastDay(sheets, store, server, UsageTarget.Person(person), live) } }
                row { ActionRow(if (limit == null) tr("Set Usage Limit…") else tr("Edit Usage Limit…"), "gauge.with.dots.needle.50percent") { openLimit(sheets, store, server, UsageTarget.Person(person), live) } }
                row { ActionRow(tr("Devices at Once…"), "mappin.and.ellipse") { openRule(sheets, store, server, person, live, DeviceRule.places, person = true) } }
                if (limit != null) row {
                    ActionRow(tr("Remove Limit"), "xmark.circle", destructive = true) {
                        sheets.confirm(
                            tr("Remove the usage limit for %@?", person),
                            tr("If this limit paused the devices, they get internet again. Each device's own limit stays."),
                            tr("Remove Limit"),
                        ) { run("person-limit", tr("%@ has no usage limit now.", person), " --clear") }
                    }
                }
            }
            FormSection(header = tr("Devices"), padding = 0.dp) {
                for (d in devices) row { DeviceRow(store, DeviceInfo(d), live, showChevron = false) }
                row { ActionRow(tr("Choose Devices…"), "checklist") { openAssign(sheets, store, server, person, live) } }
            }
        }
    }
}

// MARK: which devices

/** Which devices are a person's. `person` null: a new one. */
internal fun openAssign(sheets: Sheets, store: Store, server: String, person: String?, live: ServerLive) {
    val m = AssignModel(sheets, store, server, person, live)
    m.me = sheets.open(
        person ?: tr("Add Person"), tr("Cancel"),
        SheetAction(tr("Save"), enabled = { m.canSave }) { m.save() },
    ) { AssignForm(m) }
}

internal class AssignModel(val sheets: Sheets, val store: Store, val server: String, val person: String?, val live: ServerLive) {
    var me: Sheet? = null
    var name by mutableStateOf("")
    var chosen by mutableStateOf(
        if (person != null) (live.usage?.people?.firstOrNull { it.name == person }?.devices ?: emptyList()).toSet() else emptySet<String>()
    )
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    val who: String? get() = person ?: ServerText.clean(name)
    val taken: Boolean get() = person == null && live.usage?.people?.any { it.name.lowercase() == who?.lowercase() } == true
    val canSave: Boolean get() = !working && who != null && !taken && !(person == null && chosen.isEmpty())

    fun toggle(d: String) { chosen = if (d in chosen) chosen - d else chosen + d }

    fun save() {
        val who = who ?: return
        if (working) return
        val had = (live.usage?.people?.firstOrNull { it.name == who }?.devices ?: emptyList()).toSet()
        working = true; error = null
        store.launchChange {
            try {
                // the new ones first: a person with no devices left loses its limit and last day
                for (d in (chosen - had).sorted()) store.newTool(server, "vpn-usage", "person", "${shellQuoted(d)} ${shellQuoted(who)}")
                for (d in (had - chosen).sorted()) store.newTool(server, "vpn-usage", "person", "${shellQuoted(d)} none")
                live.refreshUsage()
                store.show(tr("Saved for %@.", who))
                sheets.close(me)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                live.refreshUsage()         // some may have been saved before the failure
                error = said(e)
            } finally { working = false }
        }
    }
}

@Composable
private fun AssignForm(m: AssignModel) {
    val live = m.live
    BusyOverlay(m.working) {
        Column {
            if (m.person == null) {
                FormSection(footer = if (m.taken) tr("There's already a person with this name.") else null, footerColor = palette.danger) {
                    row { RowTextField(m.name, { m.name = it }, tr("Name"), RowPadding.fillMaxWidth(), enabled = !m.working) }
                }
            }
            FormSection(
                header = tr("Devices"),
                footer = if (m.person == null) tr("A device belongs to one person; choosing someone else's device moves it.")
                else tr("A device belongs to one person; choosing someone else's device moves it. A person with no devices left is gone, with the limit and last day."),
            ) {
                for (d in live.allDevices) row {
                    Row(
                        Modifier.fillMaxWidth().clickable(role = Role.Checkbox) { m.toggle(d.name) }.heightIn(min = 52.dp).padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Tick(d.name in m.chosen)
                        Column(Modifier.weight(1f)) {
                            Text(live.title(d.name), fontSize = 16.sp)
                            if (live.title(d.name) != d.name) Text(d.name, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        live.usage?.person?.get(d.name)?.takeIf { it != m.person }?.let { Text(it, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                }
            }
            FormError(m.error)
        }
    }
}
