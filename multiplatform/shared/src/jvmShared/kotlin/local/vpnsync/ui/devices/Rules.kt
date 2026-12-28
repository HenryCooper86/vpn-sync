// A device's label, person, speed cap, internet hours and places at once (vpn-usage label, person, cap, hours,
// places): the section on its sheet and the editors (DeviceRuleViews.swift). The last one also edits how many of a
// person's devices may be in use at once (vpn-usage person-places).
package local.vpnsync.ui.devices

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.model.InternetHours
import local.vpnsync.model.PlacesLimit
import local.vpnsync.model.ServerText
import local.vpnsync.model.SpeedCap
import local.vpnsync.model.shellQuoted
import local.vpnsync.model.trimSpaces
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.palette

internal enum class DeviceRule { label, person, cap, hours, places }

/** Label, person, speed cap, internet hours and places at once, each opening its editor. */
@Composable
internal fun DeviceRulesSection(store: Store, server: String, device: String, live: ServerLive) {
    val sheets = LocalSheets.current
    val u = live.usage
    val none = tr("None")
    FormSection(header = tr("Name and rules")) {
        row { NavRow("pencil", tr("Label"), u?.labels?.get(device) ?: none) { openRule(sheets, store, server, device, live, DeviceRule.label) } }
        row { NavRow("person", tr("Person"), u?.person?.get(device) ?: none) { openRule(sheets, store, server, device, live, DeviceRule.person) } }
        row { NavRow("speedometer", tr("Speed cap"), u?.caps?.get(device)?.summary ?: none) { openRule(sheets, store, server, device, live, DeviceRule.cap) } }
        row { NavRow("clock", tr("Internet hours"), u?.hours?.get(device)?.summary ?: none) { openRule(sheets, store, server, device, live, DeviceRule.hours) } }
        row { NavRow("mappin.and.ellipse", tr("Places at once"), u?.places?.get(device)?.summary ?: none) { openRule(sheets, store, server, device, live, DeviceRule.places) } }
        row { NavRow("globe", tr("Choose Sites"), null) { openSites(sheets, store, server, device, live) } }
        row { NavRow("server.rack", tr("Two Servers in a Row"), null) { openTwoServers(sheets, store, server, device, live) } }
    }
}

/** [person]: [device] is a person: how many of their devices may be in use at once (only [DeviceRule.places]). */
internal fun openRule(sheets: Sheets, store: Store, server: String, device: String, live: ServerLive, rule: DeviceRule, person: Boolean = false) {
    val m = RuleModel(sheets, store, rule, server, device, live, person)
    m.me = sheets.open(
        m.heading, tr("Cancel"),
        SheetAction(tr("Save"), enabled = { !m.working && m.arguments != null }) { m.save() },
    ) { RuleForm(m) }
}

internal class RuleModel(
    val sheets: Sheets, val store: Store, val rule: DeviceRule, val server: String, val device: String, val live: ServerLive,
    val person: Boolean = false,
) {
    var me: Sheet? = null
    var text by mutableStateOf("")
    var down by mutableStateOf("")
    var up by mutableStateOf("")
    var hours by mutableStateOf<List<InternetHours.Rule>>(emptyList())
    var count by mutableStateOf(2)
    var pauses by mutableStateOf(false)
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    val heading: String get() = when (rule) {
        DeviceRule.label -> tr("Label")
        DeviceRule.person -> tr("Person")
        DeviceRule.cap -> tr("Speed cap")
        DeviceRule.hours -> tr("Internet hours")
        DeviceRule.places -> if (person) tr("Devices at once") else tr("Places at once")
    }

    val placesNow: PlacesLimit? get() = if (person) live.usage?.personPlaces?.get(device) else live.usage?.places?.get(device)

    init {
        val u = live.usage
        when (rule) {
            DeviceRule.label -> text = u?.labels?.get(device) ?: ""
            DeviceRule.person -> text = u?.person?.get(device) ?: ""
            DeviceRule.cap -> {
                val c = u?.caps?.get(device) ?: SpeedCap()
                down = if (c.down > 0) SpeedCap.mbit(c.down) else ""
                up = if (c.up > 0) SpeedCap.mbit(c.up) else ""
            }
            DeviceRule.hours -> hours = u?.hours?.get(device)?.rules ?: listOf(InternetHours.Rule(from = 1, to = 5))
            DeviceRule.places -> placesNow?.let { count = it.max.coerceIn(1, PlacesLimit.most); pauses = it.pauses }
        }
    }

    /** What follows the device's name on the server; null while what's typed can't be saved. */
    val arguments: String? get() {
        val empty = text.trimSpaces().isEmpty()
        return when (rule) {
            DeviceRule.label -> if (empty) "--clear" else ServerText.clean(text)?.let { shellQuoted(it) }
            DeviceRule.person ->
                // "alex" for an "Alex" who's there already is Alex, not a second person
                if (empty) "none" else ServerText.clean(text)?.let { n ->
                    shellQuoted(live.usage?.people?.firstOrNull { it.name.lowercase() == n.lowercase() }?.name ?: n)
                }
            DeviceRule.cap -> {
                val d = SpeedCap.argument(down)
                val u = SpeedCap.argument(up)
                if (d == null || u == null) null else if (d == "0" && u == "0") "--clear" else "--down $d --up $u"
            }
            DeviceRule.hours -> {
                if (hours.isEmpty()) "always" + timeZoneArg()
                else {
                    val spec = InternetHours(hours).spec
                    if (InternetHours.fromSpec(spec) == null) null else shellQuoted(spec) + timeZoneArg()
                }
            }
            DeviceRule.places -> "$count --action ${if (pauses) "pause" else "alert"}"
        }
    }

    fun save(what: String? = null) {
        val a = what ?: arguments ?: return
        if (working) return
        working = true; error = null
        store.launchChange {
            try {
                store.newTool(server, "vpn-usage", if (person) "person-places" else rule.name, "${shellQuoted(device)} $a")
                live.refreshUsage()
                store.show(tr("Saved for %@.", if (person) device else live.title(device)))
                sheets.close(me)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                error = local.vpnsync.store.said(e)
            } finally { working = false }
        }
    }

    // the one-tap clears of the forms
    fun clearLabel() { text = ""; save() }
    fun clearPerson() { text = ""; save() }
    fun clearCap() { down = ""; up = ""; save() }
    fun alwaysOn() { hours = emptyList(); save() }
    fun noLimit() { save("none") }

    fun setRule(i: Int, r: InternetHours.Rule) { hours = hours.toMutableList().also { it[i] = r } }
}

@Composable
private fun RuleForm(m: RuleModel) {
    BusyOverlay(m.working) {
        Column {
            when (m.rule) {
                DeviceRule.label -> LabelForm(m)
                DeviceRule.person -> PersonForm(m)
                DeviceRule.cap -> CapForm(m)
                DeviceRule.hours -> HoursForm(m)
                DeviceRule.places -> PlacesForm(m)
            }
            FormError(m.error)
        }
    }
}

@Composable
private fun PlacesForm(m: RuleModel) {
    val about = if (m.person) tr("How many of %@'s devices may be in use at the same time. A device in use from two places counts as two. One that is connected counts, even when nobody is using it.", m.device)
        else tr("How many places may use %@'s VPN at the same time. It takes 10 to 40 minutes to be sure, so a phone that changes networks isn't taken for two. People behind one router count as one place.", m.live.title(m.device))
    FormSection(footer = about) {
        row { MenuPicker(tr("At most"), (1..PlacesLimit.most).map { it to it.toString() }, m.count) { m.count = it } }
    }
    if (m.count == 1) Text(
        tr("With 1, a phone that keeps switching between Wi-Fi and mobile data can look like two places. 2 is safer."),
        fontSize = 12.sp, lineHeight = 16.sp, color = palette.warning, modifier = Modifier.padding(start = 12.dp, end = 12.dp, top = 6.dp),
    )
    FormSection(header = tr("When there are more:")) {
        row { ChoiceRow(tr("Only tell me"), !m.pauses) { m.pauses = false } }
        row { ChoiceRow(if (m.person) tr("Pause their devices") else tr("Pause it"), m.pauses) { m.pauses = true } }
    }
    if (m.placesNow != null) {
        FormSection { row { ActionRow(tr("No Limit"), destructive = true) { m.noLimit() } } }
    }
}

@Composable
private fun LabelForm(m: RuleModel) {
    FormSection(footer = tr("Shown instead of %@, which stays its name on the server and in its profiles. At most 40 characters.", m.device)) {
        row { RowTextField(m.text, { m.text = it }, tr("Label, e.g. Mum's phone"), RowPadding.fillMaxWidth(), enabled = !m.working) }
        if (m.live.usage?.labels?.get(m.device) != null) row { ActionRow(tr("No Label"), destructive = true) { m.clearLabel() } }
    }
}

@Composable
private fun PersonForm(m: RuleModel) {
    FormSection(footer = tr("Whoever uses the device. A person's devices can share a data limit and a last day, and be paused together.")) {
        row { RowTextField(m.text, { m.text = it }, tr("Name"), RowPadding.fillMaxWidth(), enabled = !m.working) }
    }
    val people = m.live.usage?.people?.map { it.name } ?: emptyList()
    if (people.isNotEmpty()) {
        FormSection(header = tr("People on %@", m.server)) {
            for (p in people) row {
                Row(
                    Modifier.fillMaxWidth().clickable(role = Role.Button) { m.text = p }.heightIn(min = 48.dp).then(RowPadding),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(p, fontSize = 16.sp)
                    Spacer(Modifier.weight(1f))
                    if (m.text == p) LucideIcon("checkmark", size = 18.dp, tint = MaterialTheme.colorScheme.primary)
                }
            }
        }
    }
    if (m.live.usage?.person?.get(m.device) != null) {
        FormSection { row { ActionRow(tr("No Person"), destructive = true) { m.clearPerson() } } }
    }
}

@Composable
private fun CapForm(m: RuleModel) {
    FormSection(footer = tr("The fastest it gets on WireGuard and OpenVPN; leave one empty for no cap. Reality and the add-on VPNs aren't capped.")) {
        row { SpeedRow(tr("Download"), m.down, !m.working) { m.down = it } }
        row { SpeedRow(tr("Upload"), m.up, !m.working) { m.up = it } }
        if (m.live.usage?.caps?.get(m.device) != null) row { ActionRow(tr("No Speed Cap"), destructive = true) { m.clearCap() } }
    }
}

@Composable
private fun SpeedRow(title: String, value: String, enabled: Boolean, onChange: (String) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).then(RowPadding), verticalAlignment = Alignment.CenterVertically) {
        Text(title, fontSize = 16.sp)
        Spacer(Modifier.weight(1f))
        RowTextField(value, onChange, tr("No cap"), Modifier.width(110.dp), keyboard = KeyboardType.Decimal, enabled = enabled, align = TextAlign.End, description = title)
        Text(" Mbit/s", fontSize = 16.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun HoursForm(m: RuleModel) {
    m.hours.forEachIndexed { i, r ->
        FormSection(footer = if (r.end <= r.start) tr("Runs past midnight, into the next day.") else if (r.end == 1440) tr("Until midnight.") else null) {
            val days = (1..7).map { it to InternetHours.day(it) }
            row { MenuPicker(tr("From"), days, r.from) { d -> m.setRule(i, r.copy(from = d, to = maxOf(r.to, d))) } }
            row { MenuPicker(tr("To"), days, r.to) { d -> m.setRule(i, r.copy(to = d, from = minOf(r.from, d))) } }
            row { TimeRow(tr("Starts"), r.start, end = false) { m.setRule(i, r.copy(start = it)) } }
            row { TimeRow(tr("Ends"), r.end, end = true) { m.setRule(i, r.copy(end = it)) } }
            row { ActionRow(tr("Remove These Hours"), destructive = true) { m.hours = m.hours.filterIndexed { j, _ -> j != i } } }
        }
    }
    FormSection(footer = tr("It has internet during these hours and is paused outside them. Times follow this device's time zone (%@). Resuming it outside them lasts until its next hours begin.", timeZoneName())) {
        row {
            ActionRow(tr("Add Hours"), "plus", enabled = m.hours.size < InternetHours.most) {
                val weekend = m.hours.any { it.to == 5 } && !m.hours.any { it.to > 5 }
                m.hours = m.hours + InternetHours.Rule(from = if (weekend) 6 else 1, to = if (m.hours.isEmpty()) 5 else 7)
            }
        }
        if (m.live.usage?.hours?.get(m.device) != null) row { ActionRow(tr("Always On"), destructive = true) { m.alwaysOn() } }
    }
}

/** A time of day in minutes; an end at 00:00 is midnight at the end of the day (24:00). */
@Composable
private fun TimeRow(title: String, minutes: Int, end: Boolean, onChange: (Int) -> Unit) {
    val h = (minutes % 1440) / 60
    val mi = minutes % 60
    fun set(nh: Int, nm: Int) { val v = nh * 60 + nm; onChange(if (end && v == 0) 1440 else v) }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, fontSize = 16.sp)
        Spacer(Modifier.weight(1f))
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            NumberMenu(h, 0..23, { "%02d".format(it) }) { set(it, mi) }
            Text(":", fontSize = 16.sp)
            NumberMenu(mi, 0..59, { "%02d".format(it) }) { set(h, it) }
        }
    }
}
