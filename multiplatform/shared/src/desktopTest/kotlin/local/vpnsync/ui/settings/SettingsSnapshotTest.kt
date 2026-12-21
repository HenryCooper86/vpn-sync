package local.vpnsync.ui.settings

import androidx.compose.runtime.remember
import kotlin.test.Test
import kotlin.test.assertTrue
import local.vpnsync.ssh.ExportedServer
import local.vpnsync.ui.Demo
import local.vpnsync.ui.SheetHost
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.snapshot

/** Settings, the sheets it opens, the welcome screen and the lock, drawn to build/snapshots. */
class SettingsSnapshotTest {
    private fun big(f: java.io.File) = assertTrue(f.length() > 3000, f.name)

    private fun sheet(name: String, w: Int = 400, h: Int = 860, dark: Boolean = false, chinese: Boolean = false, open: (Sheets) -> Unit) =
        big(snapshot(name, w, h, dark, chinese) { SheetHost(remember { Sheets().also(open) }) {} })

    @Test fun settings() = Demo().use { d ->
        sheet("settings", h = 1500) { openSettings(it, d.store) }
        sheet("settings-dark", h = 1500, dark = true) { openSettings(it, d.store) }
        sheet("settings-zh", h = 1500, chinese = true) { openSettings(it, d.store) }
        sheet("settings-wide", w = 1000, h = 900) { openSettings(it, d.store) }
    }

    @Test fun addServerBothSteps() {
        val fx = StoreFixture()
        val form = AddServerModel(fx.store).apply { name = "Berlin"; host = "203.0.113.9"; key = "-----BEGIN OPENSSH PRIVATE KEY-----" }
        sheet("add-server", h = 900) { it.show("Add Server", "Cancel") { AddServerContent(form, {}) } }
        val m = AddServerModel(fx.store).apply { name = "Berlin"; host = "203.0.113.9"; key = fx.key }
        m.lookUp()
        assertTrue(m.found != null, m.error ?: "no host key")
        sheet("add-server-fingerprint", h = 900) { it.show("Add Server", "Cancel") { AddServerContent(m, {}) } }
        sheet("add-server-fingerprint-dark", h = 900, dark = true) { it.show("Add Server", "Cancel") { AddServerContent(m, {}) } }
        sheet("add-server-fingerprint-zh", h = 900, chinese = true) { it.show("Add Server", "Cancel") { AddServerContent(m, {}) } }
        fx.close()
    }

    @Test fun importPassphrase() = Demo().use { d ->
        sheet("import-passphrase", h = 500) { s -> s.show("Import Servers", "Cancel") { ImportContent(ImportModel(d.store).apply { passphrase = "K7QD-" }, {}) } }
        sheet("import-error", h = 500) { s ->
            s.show("Import Servers", "Cancel") { ImportContent(ImportModel(d.store).apply { passphrase = "K7QD-2MWE-9XHA-4PTB"; error = "The passphrase is wrong, or the file is damaged." }, {}) }
        }
    }

    @Test fun welcomeAndLock() = Demo().use { d ->
        LocalImport.scan = { emptyList() }
        try {
            big(snapshot("welcome", height = 900) { SheetHost { WelcomeScreen(d.store) } })
            big(snapshot("welcome-dark", height = 900, dark = true) { SheetHost { WelcomeScreen(d.store) } })
            big(snapshot("welcome-wide", width = 1000, height = 800) { SheetHost { WelcomeScreen(d.store) } })
        } finally { LocalImport.scan = null }
        big(snapshot("lock") { LockScreen(d.store) })
        big(snapshot("lock-dark", dark = true) { LockScreen(d.store) })
    }

    @Test fun localAndExport() = Demo().use { d ->
        fun ex(n: String) = ExportedServer(n, "203.0.113.5", "ubuntu", 22, hostKey = "ssh-ed25519 AAAA", key = "k")
        val rows = listOf(
            LocalServerRow("tokyo", ex("tokyo"), null), LocalServerRow("old", ex("old"), null),
            LocalServerRow("nokey", null, "key file not found"), LocalServerRow("nopin", null, "no host key pinned"),
        )
        sheet("local-vpn-sync", h = 700) { s -> s.show("This Computer's vpn-sync", "Cancel") { LocalServersContent(LocalModel(d.store, rows)) } }
        sheet("export", h = 900) { s -> s.show("Export to Other Devices", "Close") { ExportContent(ExportModel(d.store), {}) } }
        sheet("export-wide-zh", w = 1000, h = 800, chinese = true) { s -> s.show("Export to Other Devices", "Close") { ExportContent(ExportModel(d.store), {}) } }
    }
}
