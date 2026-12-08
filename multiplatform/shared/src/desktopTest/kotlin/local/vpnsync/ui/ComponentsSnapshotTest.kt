package local.vpnsync.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.time.Instant
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.model.DeviceKind
import local.vpnsync.model.PauseInfo
import local.vpnsync.model.TrafficPoint

class ComponentsSnapshotTest {
    private val points = (0 until 60).map { i ->
        TrafficPoint(Instant.ofEpochSecond(1_000_000L + i * 15), 400_000 + 300_000 * sin(i / 5.0), 60_000 + 30_000 * sin(i / 3.0))
    }

    private fun gallery(dark: Boolean, chinese: Boolean) = snapshot("components-${if (dark) "dark" else "light"}${if (chinese) "-zh" else ""}", height = 420, dark = dark, chinese = chinese) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Card {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    DeviceAvatar(DeviceKind.iphone, online = true)
                    Column(Modifier.weight(1f)) {
                        Text("alex-iphone", style = MaterialTheme.typography.titleMedium)
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                            UsageMeter(0.82); PausedBadge(PauseInfo("monthly", "2026-12-01"))
                        }
                    }
                    DeviceAvatar(DeviceKind.laptop, online = false)
                }
                Gap()
                Sparkline(points)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Pill(palette.online) { Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) { StatusDot(palette.online); Text("WireGuard") } }
                Pill { Text("OpenVPN") }
                for (n in listOf("checkmark.circle", "server.rack", "qrcode", "trash", "wifi.exclamationmark", "gearshape")) LucideIcon(n, size = 20.dp)
            }
        }
    }

    @Test fun draws() {
        for (dark in listOf(false, true)) assertTrue(gallery(dark, false).length() > 10_000)
        assertTrue(gallery(false, true).length() > 10_000)
    }
}
