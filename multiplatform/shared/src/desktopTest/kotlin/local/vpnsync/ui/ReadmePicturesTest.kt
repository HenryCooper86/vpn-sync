package local.vpnsync.ui

import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.ui.devices.openDevice

/**
 * The desktop app's window as the README and the website show it (build/snapshots/readme-*.png): the servers beside
 * Tokyo, and a device's sheet over it in dark mode; in English and Chinese. All made up (the demo).
 */
class ReadmePicturesTest {
    private fun big(f: java.io.File) = assertTrue(f.length() > 20_000, f.name)

    @Test fun desktopWindow() {
        for (chinese in listOf(false, true)) Demo().use { d ->
            val sfx = if (chinese) "-zh" else ""
            d.store.chosenServer = "Tokyo"
            big(snapshot("readme-desktop$sfx", width = 1100, height = 760, chinese = chinese) { App(d.store, dark = false) })
            val sheets = Sheets()
            val m = openDevice(sheets, d.store, "Tokyo", "macbook-pro", d.store.live["Tokyo"]!!)
            d.run { m.loadAll() }
            big(snapshot("readme-desktop-device$sfx", width = 1100, height = 760, dark = true, chinese = chinese) { App(d.store, dark = true, sheets = sheets) })
        }
    }
}
