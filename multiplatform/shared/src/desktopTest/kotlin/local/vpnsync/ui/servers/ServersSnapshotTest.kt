package local.vpnsync.ui.servers

import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.ui.App
import local.vpnsync.ui.Demo
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.snapshot

/** The servers list drawn to build/snapshots: phone light and dark, in Chinese, and the wide window with its sidebar. */
class ServersSnapshotTest {
    private fun big(f: java.io.File) = assertTrue(f.length() > 5000, f.name)

    @Test fun phoneLightAndDark() = Demo().use { d ->
        big(snapshot("servers-phone", height = 1000) { SheetHost { ServersList(d.store, null) {} } })
        big(snapshot("servers-phone-dark", height = 1000, dark = true) { SheetHost { ServersList(d.store, null) {} } })
    }

    @Test fun phoneChinese() = Demo().use { d ->
        big(snapshot("servers-phone-zh", height = 1000, chinese = true) { SheetHost { ServersList(d.store, null) {} } })
    }

    @Test fun wideWithSidebar() = Demo().use { d ->
        d.store.chosenServer = "Tokyo"
        big(snapshot("servers-wide", width = 1100, height = 760) { App(d.store, dark = false) })
        big(snapshot("servers-wide-dark", width = 1100, height = 760, dark = true) { App(d.store, dark = true) })
    }
}
