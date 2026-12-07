package local.vpnsync.ui.server

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.ui.Demo
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.snapshot

/** Pictures of the server page: look at build/snapshots/server-*.png. */
class ServerPageSnapshotTest {
    @Composable
    private fun Page(d: Demo, onBack: (() -> Unit)? = {}) {
        SheetHost { Box(Modifier.fillMaxSize()) { ServerPage(d.store, "Tokyo", d.store.live["Tokyo"]!!, onBack, d.extras) } }
    }

    @Test fun phone() = Demo().use { d ->
        assertTrue(snapshot("server-phone") { Page(d) }.length() > 1000)
        assertTrue(snapshot("server-phone-dark", dark = true) { Page(d) }.length() > 1000)
    }

    @Test fun phoneTall() = Demo().use { d ->
        assertTrue(snapshot("server-phone-tall", height = 2400) { Page(d) }.length() > 1000)
        assertTrue(snapshot("server-phone-tall-dark", height = 2400, dark = true) { Page(d) }.length() > 1000)
    }

    @Test fun wide() = Demo().use { d ->
        assertTrue(snapshot("server-wide", width = 1100, height = 760) { Page(d, onBack = null) }.length() > 1000)
    }

    @Test fun chinese() = Demo().use { d ->
        assertTrue(snapshot("server-phone-zh", height = 1500, chinese = true) { Page(d) }.length() > 1000)
    }

    @Test fun networksSheet() = Demo().use { d ->
        assertTrue(snapshot("server-networks") {
            SheetHost { Box(Modifier.fillMaxSize()) { LocalSheets.current.let { s -> androidx.compose.runtime.LaunchedEffect(Unit) { openNetworks(s, d.store, "Tokyo", d.extras) } } } }
        }.length() > 1000)
        assertTrue(snapshot("server-networks-dark", dark = true, chinese = true) {
            SheetHost { Box(Modifier.fillMaxSize()) { LocalSheets.current.let { s -> androidx.compose.runtime.LaunchedEffect(Unit) { openNetworks(s, d.store, "Tokyo", d.extras) } } } }
        }.length() > 1000)
    }

    @Test fun confirmDialog() = Demo().use { d ->
        val live = d.store.live["Tokyo"]!!
        assertTrue(snapshot("server-confirm") {
            SheetHost {
                Page(d)
                val s = LocalSheets.current
                androidx.compose.runtime.LaunchedEffect(Unit) {
                    ServerActions(d.store, "Tokyo", live, androidx.compose.runtime.mutableStateOf(null))
                        .ask(s, local.vpnsync.model.ServiceAction("Tokyo", "reboot", "reboot"))
                }
            }
        }.length() > 1000)
    }
}
