package local.vpnsync.ui.traffic

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import local.vpnsync.model.rateUnit
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LocalStore
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.snapshot

class TrafficSnapshotTest {
    private fun filled(): Demo = Demo().also { it.advance(6 * 60_000) }

    private fun page(d: Demo, name: String = "Tokyo", content: @androidx.compose.runtime.Composable (local.vpnsync.store.ServerLive) -> Unit): @androidx.compose.runtime.Composable () -> Unit = {
        CompositionLocalProvider(LocalStore provides d.store) {
            SheetHost {
                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
                    Column(Modifier.widthIn(max = 820.dp).padding(horizontal = 16.dp, vertical = 12.dp)) { content(d.store.live[name]!!) }
                }
            }
        }
    }

    @Test fun trafficTab() = filled().use { d ->
        val tokyo = d.store.live["Tokyo"]!!
        assertTrue(tokyo.history.size > 10, "the speed line has shape")
        assertTrue(snapshot("traffic-light", 400, 2400, content = page(d) { TrafficTab(d.store, "Tokyo", it) }).length() > 10_000)
        assertTrue(snapshot("traffic-dark", 400, 2400, dark = true, content = page(d) { TrafficTab(d.store, "Tokyo", it) }).length() > 10_000)
        assertTrue(snapshot("traffic-zh", 400, 2400, chinese = true, content = page(d) { TrafficTab(d.store, "Tokyo", it) }).length() > 10_000)
        assertTrue(snapshot("traffic-wide", 820, 1700, content = page(d) { TrafficTab(d.store, "Tokyo", it) }).length() > 10_000)
        rateUnit = "bits"
        try {
            assertTrue(snapshot("traffic-bits", 400, 760, content = page(d) { TrafficTab(d.store, "Tokyo", it) }).length() > 10_000)
        } finally { rateUnit = "bytes" }
    }

    @Test fun activityTab() = filled().use { d ->
        val tokyo = d.store.live["Tokyo"]!!
        assertEquals(tokyo.events.size + tokyo.usageEvents.size, activityCount(tokyo))
        assertTrue(snapshot("activity-light", 400, 900, content = page(d) { ActivityTab(d.store, "Tokyo", it) }).length() > 5_000)
        assertTrue(snapshot("activity-dark", 400, 900, dark = true, content = page(d) { ActivityTab(d.store, "Tokyo", it) }).length() > 5_000)
        assertTrue(snapshot("activity-zh", 400, 900, chinese = true, content = page(d) { ActivityTab(d.store, "Tokyo", it) }).length() > 5_000)
    }

    @Test fun serverReportSheet() = filled().use { d ->
        for ((hours, label) in listOf(24 to "24h", 168 to "7d")) {
            val loader = ReportLoader()
            d.run { loader.load(d.store, "Tokyo", d.store.live["Tokyo"]!!.ports, hours) }
            assertNotNull(loader.report, loader.error)
            assertTrue(loader.checks.isNotEmpty())
            val sheets = Sheets()
            val file = snapshot("report-$label", 400, 1500, content = {
                CompositionLocalProvider(LocalStore provides d.store) {
                    SheetHost(sheets) {
                        androidx.compose.material3.Text("")
                        val live = d.store.live["Tokyo"]!!
                        Column(Modifier.padding(16.dp)) { ServerReportContent(d.store, remember { Sheets() }, "Tokyo", live, loader, hours) {} }
                    }
                }
            })
            assertTrue(file.length() > 10_000)
        }
        // the same in Chinese and dark
        val loader = ReportLoader()
        d.run { loader.load(d.store, "Tokyo", d.store.live["Tokyo"]!!.ports, 24) }
        assertTrue(snapshot("report-dark-zh", 400, 1500, dark = true, chinese = true, content = {
            CompositionLocalProvider(LocalStore provides d.store) {
                SheetHost { Column(Modifier.padding(16.dp)) { ServerReportContent(d.store, LocalSheets.current, "Tokyo", d.store.live["Tokyo"]!!, loader, 24) {} } }
            }
        }).length() > 10_000)
    }

    @Test fun serverReportAsSheet() = filled().use { d ->
        val sheets = Sheets()
        val live = d.store.live["Tokyo"]!!
        openServerReport(sheets, d.store, "Tokyo", live)
        assertTrue(snapshot("report-sheet-phone", 400, 800, content = {
            CompositionLocalProvider(LocalStore provides d.store) {
                SheetHost(sheets) { androidx.compose.material3.Text("behind") }
            }
        }).length() > 5_000)
        assertEquals(1, sheets.stack.size)
    }

    @Test fun deviceReport() = filled().use { d ->
        val live = d.store.live["Tokyo"]!!
        val device = d.store.live["Tokyo"]!!.devices.first().name
        val loader = ReportLoader()
        d.run { loader.load(d.store, "Tokyo", live.ports) }
        val name = loader.report!!.devices.first().name
        assertTrue(snapshot("device-report-section", 400, 300, content = page(d) { l -> DeviceReportSection(d.store, "Tokyo", l, device) }).length() > 5_000)
        assertTrue(snapshot("device-report-detail", 400, 1300, content = {
            CompositionLocalProvider(LocalStore provides d.store) { SheetHost { Column(Modifier.padding(16.dp)) { DeviceReportDetail("Tokyo", name, loader) } } }
        }).length() > 10_000)
    }
}
