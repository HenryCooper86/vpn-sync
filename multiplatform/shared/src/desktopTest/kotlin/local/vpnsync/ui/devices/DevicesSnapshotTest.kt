package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.store.ServerLive
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalNav
import local.vpnsync.ui.LocalStore
import local.vpnsync.ui.Nav
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.snapshot

/** Pictures of the screens of this package, in build/snapshots/: look at them. */
class DevicesSnapshotTest {
    private fun shot(
        name: String, d: Demo, sheets: Sheets = Sheets(), w: Int = 400, h: Int = 900, dark: Boolean = false, chinese: Boolean = false,
        body: @Composable () -> Unit = {},
    ) = snapshot(name, w, h, dark, chinese) {
        CompositionLocalProvider(LocalStore provides d.store, LocalNav provides Nav()) { SheetHost(sheets) { body() } }
    }.also { assertTrue(it.length() > 3000, name) }

    private fun demo(block: (Demo) -> Unit) { Demo().use(block) }

    private fun tokyo(d: Demo): ServerLive = d.store.live["Tokyo"]!!

    @Composable private fun Tab(d: Demo) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp)) { DevicesTab(d.store, "Tokyo", tokyo(d)) }
    }

    @Test fun tab() = demo { d ->
        shot("devices-tab-light", d, h = 1000) { Tab(d) }
        shot("devices-tab-dark", d, h = 1000, dark = true) { Tab(d) }
        d.store.groupByPerson = true
        shot("devices-tab-grouped", d, h = 900) { Tab(d) }
        shot("devices-tab-zh", d, h = 1000, chinese = true) { Tab(d) }
        shot("devices-tab-wide", d, w = 900, h = 700) { Tab(d) }
    }

    /** A device's sheet with its profiles loaded, as it looks when it's tall enough to show everything. */
    private fun deviceSheet(d: Demo, device: String): Sheets {
        val sheets = Sheets()
        val m = openDevice(sheets, d.store, "Tokyo", device, tokyo(d))
        d.run { m.loadAll() }
        return sheets
    }

    @Test fun deviceSheets() = demo { d ->
        shot("device-online", d, deviceSheet(d, "macbook-pro"), h = 2300)
        shot("device-online-dark", d, deviceSheet(d, "macbook-pro"), h = 2300, dark = true)
        shot("device-paused", d, deviceSheet(d, "work-laptop"), h = 2300)
        shot("device-rules", d, deviceSheet(d, "living-room-tv"), h = 2300)
        shot("device-online-zh", d, deviceSheet(d, "macbook-pro"), h = 2300, chinese = true)
        shot("device-wide", d, deviceSheet(d, "macbook-pro"), w = 1000, h = 900)
    }

    @Test fun qrProfiles() = demo { d ->
        val live = tokyo(d)
        val m = DeviceSheetModel(Sheets(), d.store, "Tokyo", "macbook-pro", live)
        d.run { m.loadAll() }
        for (f in m.files) {
            val text = profileText(f) ?: continue
            if (f.url.extension != "conf") continue
            val sheets = Sheets()
            openQR(sheets, "macbook-pro", text)
            shot("qr-" + f.name.removeSuffix(".conf").replace('/', '-'), d, sheets, h = 800)
            shot("qr-" + f.name.removeSuffix(".conf").replace('/', '-') + "-dark", d, Sheets().also { openQR(it, "macbook-pro", text) }, h = 800, dark = true)
        }
    }

    @Test fun limitAndLastDay() = demo { d ->
        val live = tokyo(d)
        val a = Sheets().also { openLimit(it, d.store, "Tokyo", UsageTarget.Device("work-laptop"), live) }
        shot("limit-sheet", d, a, h = 700)
        shot("limit-sheet-new", d, Sheets().also { openLimit(it, d.store, "Tokyo", UsageTarget.Device("pixel-8"), live) }, h = 700)
        shot("last-day-sheet", d, Sheets().also { openLastDay(it, d.store, "Tokyo", UsageTarget.Device("pixel-8"), live) }, h = 1000)
    }

    @Test fun rules() = demo { d ->
        val live = tokyo(d)
        fun open(rule: DeviceRule) = Sheets().also { openRule(it, d.store, "Tokyo", "living-room-tv", live, rule) }
        shot("rule-label", d, open(DeviceRule.label), h = 500)
        shot("rule-person", d, open(DeviceRule.person), h = 600)
        shot("rule-cap", d, open(DeviceRule.cap), h = 500)
        shot("rule-hours", d, open(DeviceRule.hours), h = 1100)
        shot("rule-hours-zh", d, open(DeviceRule.hours), h = 1100, chinese = true)
        shot("rule-places", d, Sheets().also { openRule(it, d.store, "Tokyo", "pixel-8", live, DeviceRule.places) }, h = 700)
        shot("rule-places-person-zh", d, Sheets().also { openRule(it, d.store, "Tokyo", "Alex", live, DeviceRule.places, person = true) }, h = 700, chinese = true)
    }

    @Test fun people() = demo { d ->
        val live = tokyo(d)
        shot("people", d, Sheets().also { openPeople(it, d.store, "Tokyo", live) }, h = 700)
        shot("person", d, Sheets().also { openPerson(it, d.store, "Tokyo", "Alex", live) }, h = 1100)
        shot("person-add", d, Sheets().also { openAssign(it, d.store, "Tokyo", null, live) }, h = 900)
        shot("people-zh", d, Sheets().also { openPeople(it, d.store, "Tokyo", live) }, h = 700, chinese = true)
    }

    @Test fun addAndGuest() = demo { d ->
        val live = tokyo(d)
        val add = Sheets().also { openAddDevice(it, d.store, "Tokyo", live) }
        shot("add-device", d, add, h = 800)
        shot("guest-pass", d, Sheets().also { openGuestPass(it, d.store, "Tokyo", live) }, h = 600)
        shot("lost-device", d, Sheets().also { openLostDevice(it, d.store, "Tokyo", "pixel-8", live) }, h = 600)
        shot("multi-server-links", d, Sheets().also { openMultiServerLinks(it, d.store) }, h = 500)
    }
}
