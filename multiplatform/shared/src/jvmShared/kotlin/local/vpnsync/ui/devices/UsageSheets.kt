// The usage limit and the last day of a device or a person (vpn-usage limit, expire, person-limit, person-expire).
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
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SelectableDates
import androidx.compose.material3.Text
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.LimitSize
import local.vpnsync.model.ServerDay
import local.vpnsync.model.sentences
import local.vpnsync.model.shellQuoted
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.palette

/** What a limit or a last day is for: one device, or all of a person's together. */
internal sealed class UsageTarget {
    class Device(val name: String) : UsageTarget()
    class Person(val name: String) : UsageTarget()

    fun title(live: ServerLive): String = when (this) { is Device -> live.title(name); is Person -> name }
    val arg: String get() = when (this) { is Device -> shellQuoted(name); is Person -> shellQuoted(name) }
    fun command(c: String): String = if (this is Person) "person-$c" else c
}

// MARK: limit

internal fun openLimit(sheets: Sheets, store: Store, server: String, target: UsageTarget, live: ServerLive) {
    val m = LimitModel(sheets, store, server, target, live)
    m.me = sheets.open(
        tr("Limit for %@", m.device), tr("Cancel"),
        SheetAction(tr("Save"), enabled = { m.canSave }) { m.save() },
    ) { LimitForm(m) }
}

internal class LimitModel(val sheets: Sheets, val store: Store, val server: String, val target: UsageTarget, val live: ServerLive) {
    var me: Sheet? = null
    val device: String get() = target.title(live)
    var dailyOn by mutableStateOf(false)
    var dailyValue by mutableStateOf("2")
    var dailyUnit by mutableStateOf(LimitSize.Unit.GB)
    var monthlyOn by mutableStateOf(false)
    var monthlyValue by mutableStateOf("50")
    var monthlyUnit by mutableStateOf(LimitSize.Unit.GB)
    var pauses by mutableStateOf(false)
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    init {
        val current = when (target) {
            is UsageTarget.Device -> live.usage?.limits?.get(target.name)
            is UsageTarget.Person -> live.usage?.personLimits?.get(target.name)
        }
        if (current != null) {
            if (current.daily > 0) { dailyOn = true; LimitSize.split(current.daily).let { dailyValue = it.first; dailyUnit = it.second } }
            if (current.monthly > 0) { monthlyOn = true; LimitSize.split(current.monthly).let { monthlyValue = it.first; monthlyUnit = it.second } }
            pauses = current.pauses
        }
    }

    /** 0 when off, null when the number isn't valid. */
    private fun bytes(on: Boolean, v: String, u: LimitSize.Unit): Long? = if (on) LimitSize.bytes(v, u) else 0L

    val canSave: Boolean get() = !working && (dailyOn || monthlyOn) &&
        bytes(dailyOn, dailyValue, dailyUnit) != null && bytes(monthlyOn, monthlyValue, monthlyUnit) != null

    fun save() {
        val d = bytes(dailyOn, dailyValue, dailyUnit) ?: return
        val mo = bytes(monthlyOn, monthlyValue, monthlyUnit) ?: return
        if (working) return
        working = true; error = null
        store.launchWork {
            try {
                store.newTool(server, "vpn-usage", target.command("limit"), "${target.arg} --daily $d --monthly $mo --action ${if (pauses) "pause" else "alert"}${timeZoneArg()}")
                live.refreshUsage()
                store.show(tr("Saved the limit for %@.", device))
                sheets.close(me)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false }
        }
    }
}

@Composable
private fun LimitForm(m: LimitModel) {
    BusyOverlay(m.working) {
        Column {
            val days = tr("Days follow this device's time zone (%@).", timeZoneName())
            FormSection(footer = m.live.usage?.uncountedNote?.let { sentences(days, it) } ?: days) {
                row { LimitRow(tr("Daily"), m.dailyOn, { m.dailyOn = it }, m.dailyValue, { m.dailyValue = it }, m.dailyUnit, { m.dailyUnit = it }) }
                row { LimitRow(tr("Monthly"), m.monthlyOn, { m.monthlyOn = it }, m.monthlyValue, { m.monthlyValue = it }, m.monthlyUnit, { m.monthlyUnit = it }) }
            }
            FormSection(
                header = tr("When it reaches the limit"),
                footer = tr("Alerts appear on your Mac, and where the server sends its own alerts. A paused device stays connected but gets no internet until midnight (daily) or the 1st (monthly); you can resume it early."),
            ) {
                row { ChoiceRow(tr("Alert only"), !m.pauses) { m.pauses = false } }
                row { ChoiceRow(tr("Pause its internet"), m.pauses) { m.pauses = true } }
            }
            FormError(m.error)
        }
    }
}

@Composable
private fun LimitRow(
    title: String, on: Boolean, setOn: (Boolean) -> Unit, value: String, setValue: (String) -> Unit,
    unit: LimitSize.Unit, setUnit: (LimitSize.Unit) -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(start = 16.dp, end = 12.dp, top = 6.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(title, fontSize = 16.sp, modifier = Modifier.width(66.dp), maxLines = 1)
        androidx.compose.material3.Switch(on, setOn, modifier = Modifier.scale(0.8f))
        Spacer(Modifier.weight(1f))
        RowTextField(value, setValue, "0", Modifier.width(52.dp), keyboard = KeyboardType.Decimal, enabled = on, align = TextAlign.End, description = title)
        Segments(LimitSize.Unit.entries.map { it to it.raw }, unit, enabled = on, modifier = Modifier.width(104.dp)) { setUnit(it) }
    }
}

/** A choice of one, with a tick at the end. */
@Composable
internal fun ChoiceRow(title: String, on: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.RadioButton, onClick = onClick).heightIn(min = 48.dp).then(RowPadding),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, fontSize = 16.sp)
        Spacer(Modifier.weight(1f))
        if (on) LucideIcon("checkmark", size = 18.dp, tint = MaterialTheme.colorScheme.primary)
    }
}

// MARK: last day

internal fun openLastDay(sheets: Sheets, store: Store, server: String, target: UsageTarget, live: ServerLive) {
    val m = LastDayModel(sheets, store, server, target, live)
    m.me = sheets.open(tr("Last Day for %@", m.device), tr("Cancel"), SheetAction(tr("Save"), enabled = { !m.working }) { m.save(ServerDay.string(m.instant)) }) { LastDayForm(m) }
}

private const val DAY = 86_400_000L

internal class LastDayModel(val sheets: Sheets, val store: Store, val server: String, val target: UsageTarget, val live: ServerLive) {
    var me: Sheet? = null
    val device: String get() = target.title(live)
    val zone: ZoneId = ZoneId.systemDefault()
    val today: LocalDate = store.clock().atZone(zone).toLocalDate()
    val current: String? get() = when (target) {
        is UsageTarget.Device -> live.usage?.expiry?.get(target.name)
        is UsageTarget.Person -> live.usage?.personExpiry?.get(target.name)
    }
    var day by mutableStateOf(maxOf(current?.let { ServerDay.date(it) }?.atZone(zone)?.toLocalDate() ?: today.plusDays(30), today))
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    /** The chosen day, at noon, so no time zone moves it to the day before or after. */
    val instant get() = day.atTime(12, 0).atZone(zone).toInstant()

    fun save(d: String?) {
        if (working) return
        working = true; error = null
        store.launchWork {
            try {
                store.newTool(server, "vpn-usage", target.command("expire"), "${target.arg} ${d ?: "never"}${if (d == null) "" else timeZoneArg()}")
                live.refreshUsage()
                store.show(d?.let { tr("%@ has internet until %@.", device, ServerDay.label(it)) } ?: tr("%@ has no last day now.", device))
                sheets.close(me)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LastDayForm(m: LastDayModel) {
    val state = rememberDatePickerState(
        initialSelectedDateMillis = m.day.toEpochDay() * DAY,
        selectableDates = object : SelectableDates {
            override fun isSelectableDate(utcTimeMillis: Long) = utcTimeMillis >= m.today.toEpochDay() * DAY
        },
    )
    LaunchedEffect(state.selectedDateMillis) { state.selectedDateMillis?.let { m.day = LocalDate.ofEpochDay(it / DAY) } }
    BusyOverlay(m.working) {
        Column {
            FormSection(
                footer = if (m.target is UsageTarget.Person)
                    tr("All of %@'s devices have internet through this day. After that they're paused on every VPN on %@ until you change the day.", m.device, m.server)
                else tr("It has internet through this day. After that it's paused on every VPN on %@ until you change the day. Nothing is revoked, and its profiles stay the same.", m.server),
            ) {
                row {
                    DatePicker(
                        state, title = null, headline = null, showModeToggle = false,
                        modifier = Modifier.fillMaxWidth(),
                        colors = DatePickerDefaults.colors(containerColor = Color.Transparent),
                    )
                }
                for (n in listOf(7, 30, 90)) row {
                    ActionRow(tr("%lld days", n)) { state.selectedDateMillis = m.today.plusDays(n.toLong()).toEpochDay() * DAY }
                }
            }
            if (m.current != null) FormSection { row { ActionRow(tr("No Last Day"), destructive = true) { m.save(null) } } }
            FormError(m.error)
        }
    }
}
