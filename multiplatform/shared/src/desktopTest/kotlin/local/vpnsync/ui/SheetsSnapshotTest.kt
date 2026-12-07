package local.vpnsync.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.tr

class SheetsSnapshotTest {
    private fun draw(name: String, w: Int, h: Int) = snapshot(name, width = w, height = h) {
        val sheets = remember { Sheets().apply {
            show(tr("People"), action = SheetAction(tr("Save")) {}) { Card { Text("Alex"); Text("alex-iphone, macbook-pro") } }
        } }
        SheetHost(sheets) { Column(Modifier.padding(24.dp)) { Text("VPN Sync — the page behind") } }
    }

    @Test fun phoneAndWide() {
        assertTrue(draw("sheet-phone", 400, 700).length() > 5000)
        assertTrue(draw("sheet-wide", 1000, 700).length() > 5000)
    }
}
