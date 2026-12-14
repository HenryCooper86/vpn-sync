package local.vpnsync.ui.traffic

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.ui.Demo
import local.vpnsync.ui.LocalStore
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.openDevice
import local.vpnsync.ui.devices.NoticeModel
import local.vpnsync.ui.devices.openNotice
import local.vpnsync.ui.snapshot

/** Pictures of the trends, the device's page row and the message sheet, in build/snapshots/: look at them. */
class TrendsSnapshotTest {
    private fun shot(
        name: String, d: Demo, w: Int = 400, h: Int = 700, dark: Boolean = false, chinese: Boolean = false, scale: Float = 1f,
        sheets: Sheets = Sheets(), body: @androidx.compose.runtime.Composable () -> Unit = {},
    ) = snapshot(name, w, h, dark, chinese, scale) {
        CompositionLocalProvider(LocalStore provides d.store) {
            SheetHost(sheets) {
                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
                    Column(Modifier.widthIn(max = 820.dp).padding(horizontal = 16.dp, vertical = 12.dp)) { body() }
                }
            }
        }
    }.also { assertTrue(it.length() > 3000, name) }

    private fun demo(block: (Demo) -> Unit) = Demo().use { d ->
        val live = d.store.live["Tokyo"]!!
        d.run { live.readTrends(emptyList()); live.readTrends(listOf("alex-iphone", "macbook-pro")); live.readTrends(listOf("living-room-tv")) }
        block(d)
    }

    @Test fun theCard() = demo { d ->
        val live = d.store.live["Tokyo"]!!
        shot("trends-light", d) { TrendsCard(live) }
        shot("trends-dark", d, dark = true) { TrendsCard(live) }
        shot("trends-zh", d, chinese = true) { TrendsCard(live) }
        shot("trends-big-text", d, h = 1500, scale = 1.6f) { TrendsCard(live) }
        shot("trends-wide", d, w = 820, h = 560) { TrendsCard(live) }
        shot("trends-device", d, h = 640) { TrendsCard(live, "living-room-tv") }
    }

    @Test fun waitingAndFailed() = Demo().use { d ->
        val live = d.store.live["Tokyo"]!!
        shot("trends-reading", d, h = 260) { TrendsCard(live) }
        Unit
    }

    @Test fun aDevicesTrendsAndPage() = demo { d ->
        val sheets = Sheets()
        val m = openDevice(sheets, d.store, "Tokyo", "living-room-tv", d.store.live["Tokyo"]!!)
        d.run { m.loadAll() }
        shot("device-trends-row", d, h = 2500, sheets = sheets)
    }

    @Test fun theMessageSheet() = Demo().use { d ->
        // a message and a contact the server has already
        d.run {
            d.store.run("Tokyo", "/usr/local/sbin/vpn-sub notice set --days 7", stdin = "We move to a new address on Sunday.\nThe old one stops working then.".toByteArray())
            d.store.run("Tokyo", "/usr/local/sbin/vpn-sub contact t.me/alex")
        }
        for ((name, dark, zh) in listOf(Triple("notice-light", false, false), Triple("notice-dark-zh", true, true))) {
            val sheets = Sheets()
            val m = NoticeModel(sheets, d.store, "Tokyo")
            d.run { m.load() }
            openNotice(sheets, d.store, "Tokyo", m)
            shot(name, d, h = 820, dark = dark, chinese = zh, sheets = sheets)
        }
        Unit
    }
}
