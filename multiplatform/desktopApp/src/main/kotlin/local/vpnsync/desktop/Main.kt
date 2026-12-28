package local.vpnsync.desktop

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.awtTransferable
import androidx.compose.ui.graphics.painter.BitmapPainter
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import java.awt.Dimension
import java.awt.datatransfer.DataFlavor
import java.io.File
import javax.swing.UIManager
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.platform.DesktopPlatform
import local.vpnsync.platform.PickedFile
import local.vpnsync.platform.Platforms
import local.vpnsync.ui.App
import local.vpnsync.ui.AppStore
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.settings.LocalImport
import local.vpnsync.ui.settings.openAddServer
import local.vpnsync.ui.settings.openExport
import local.vpnsync.ui.settings.openLocalServers
import local.vpnsync.ui.settings.openSettings
import local.vpnsync.ui.settings.pickServersFile
import local.vpnsync.store.Store
import local.vpnsync.tr
import androidx.compose.runtime.Composable
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyShortcut
import androidx.compose.ui.window.FrameWindowScope
import androidx.compose.ui.window.MenuBar
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalWindowInfo

@OptIn(ExperimentalFoundationApi::class)
fun main(args: Array<String>) {
    val demo = "--demo" in args
    val platform = if (demo) demoPlatform() else DesktopPlatform()
    Platforms.current = platform
    Strings.systemIsChinese = platform.systemIsChinese
    local.vpnsync.platform.AppInfo.version = System.getProperty("vpnsync.version").orEmpty()
    local.vpnsync.ui.settings.LocalImport.scan = { local.vpnsync.platform.LocalVpnSync.scan().map { local.vpnsync.ui.settings.LocalServerRow(it.name, it.server, it.problem) } }
    runBlocking { Strings.load() }
    // Windows' file choosers (folders) look like the system's; Linux keeps Swing's own, without GTK's quirks
    if (platform.os == "windows") runCatching { UIManager.setLookAndFeel(UIManager.getSystemLookAndFeelClassName()) }
    // one copy at a time: each keeps the settings and secrets in memory and writes them whole, so a second one
    // would write over what the first saved
    if (!demo && !onlyCopy(platform.dataDir)) {
        System.err.println("VPN Sync is already open.")      // (for whoever started it from a terminal, and CI's check)
        javax.swing.JOptionPane.showMessageDialog(null, tr("VPN Sync is already open."), "VPN Sync", javax.swing.JOptionPane.INFORMATION_MESSAGE)
        return
    }

    // --demo: the made-up demo servers, no network (pictures, tests)
    AppStore.get(demo = demo)
    // Linux and Windows connect this computer by themselves (the Mac: not yet); never in the demo. Before the window, which
    // shows the card only when the device is there as it's first drawn
    if (!demo && platform.os == "linux") runBlocking(kotlinx.coroutines.Dispatchers.Main) { local.vpnsync.link.LinuxDevice.start(platform) }
    if (!demo && platform.os == "windows") runBlocking(kotlinx.coroutines.Dispatchers.Main) { local.vpnsync.link.WindowsDevice.start(platform) }
    // the app lock (Windows): the session locked, the computer asleep, the window unused for a while
    if (!demo && platform.canLock) local.vpnsync.platform.DesktopLockWatch({ AppStore.get() }).start()

    application {
        // (read here, so a swap to the sample's store, or back, redraws the window with the new one)
        val store = AppStore.get()
        // 1100 x 760, or less on a smaller screen (less its taskbar), in the middle of it
        val state = rememberWindowState(size = startSize(), position = androidx.compose.ui.window.WindowPosition(androidx.compose.ui.Alignment.Center))
        val quit = { AppStore.get().end(); exitApplication() }
        // (the Update button ends the app this way once the new version is on its way in)
        platform.quit = quit
        Window(onCloseRequest = quit, state = state, title = "VPN Sync", icon = remember { BitmapPainter(AppIcon.image) }) {
            val sheets = remember { Sheets() }
            Menus(store, sheets, platform, quit)
            DisposableEffect(window) {
                // (AWT sizes are in the same scaled units as dp)
                window.minimumSize = Dimension(760, 560)
                platform.window = window
                onDispose { platform.window = null }
            }
            // the window coming to the front after a while elsewhere: maybe another network (a laptop moved)
            LaunchedEffect(Unit) { store.becameActive() }
            val focused = LocalWindowInfo.current.isWindowFocused
            LaunchedEffect(focused) { if (focused) store.networkChanged() }
            val drop = remember { FileDrop() }
            // (nothing is taken while the app is locked)
            Box(Modifier.fillMaxSize().dragAndDropTarget(shouldStartDragAndDrop = { it.hasFiles() && !AppStore.get().locked }, target = drop)) { App(store, sheets = sheets) }
        }
    }
}

/** The menu bar: File (getting servers in and out, Settings, Quit) and Help. A server's own shortcuts (Ctrl+R, Ctrl+N,
 * Ctrl+1/2/3) are on its page. */
@Composable
private fun FrameWindowScope.Menus(store: Store, sheets: Sheets, platform: DesktopPlatform, quit: () -> Unit) {
    val mac = platform.os == "macos"
    fun key(k: Key) = KeyShortcut(k, ctrl = !mac, meta = mac)
    // (greyed out while the app is locked, their shortcuts too)
    val open = !store.locked
    MenuBar {
        Menu(tr("File")) {
            Item(tr("Import Servers…"), shortcut = key(Key.O), enabled = open) { pickServersFile(store) }
            Item(tr("Add Server…"), enabled = open) { openAddServer(sheets, store) }
            if (LocalImport.scan != null) Item(tr("This Computer's vpn-sync…"), enabled = open) { openLocalServers(sheets, store) }
            Item(tr("Export to Other Devices…"), shortcut = key(Key.E), enabled = open) { openExport(sheets, store) }
            Separator()
            Item(tr("Settings…"), shortcut = key(Key.Comma), enabled = open) { openSettings(sheets, store) }
            if (!mac) { Separator(); Item(tr("Quit VPN Sync"), shortcut = key(Key.Q)) { quit() } }
        }
        Menu(tr("Help")) {
            Item(tr("How VPN Sync Works")) { platform.openUrl("https://vpnsync.bionicloud.net/" + (if (Strings.chinese) "zh/" else "") + "how-it-works/") }
            Item(tr("VPN Sync Website")) { platform.openUrl("https://vpnsync.bionicloud.net/" + if (Strings.chinese) "zh/" else "") }
            Item(tr("Privacy")) { platform.openUrl("https://vpnsync.bionicloud.net/" + (if (Strings.chinese) "zh/" else "") + "privacy/") }
        }
    }
}

/** The demo's platform: settings in a folder of its own that goes when the app quits, and no keyring at all. */
private fun demoPlatform(): DesktopPlatform {
    val tmp = java.nio.file.Files.createTempDirectory("vpn-sync-demo").toFile().apply { deleteOnExit() }
    Runtime.getRuntime().addShutdownHook(Thread { tmp.deleteRecursively() })
    val env = mapOf("APPDATA" to "$tmp", "LOCALAPPDATA" to "$tmp", "XDG_DATA_HOME" to "$tmp/data", "XDG_CACHE_HOME" to "$tmp/cache")
    return DesktopPlatform(env = env, home = tmp, keyring = { null })
}

/** A file dropped on the window goes to the app as if it were opened (the first one, when there are several). */
private class FileDrop : DragAndDropTarget {
    override fun onDrop(event: DragAndDropEvent): Boolean {
        if (AppStore.get().locked) return false
        val f = event.files()?.firstOrNull { it.isFile && it.length() <= DesktopPlatform.MAX_PICK } ?: return false
        Thread {
            runCatching { f.readBytes() }.getOrNull()?.let { Platforms.incoming.value = PickedFile(f.name, it) }
        }.apply { isDaemon = true }.start()
        return true
    }
}

/** (Only the kind of data while dragging: Windows gives the data itself only on the drop.) */
@OptIn(ExperimentalComposeUiApi::class)
private fun DragAndDropEvent.hasFiles(): Boolean = awtTransferable.isDataFlavorSupported(DataFlavor.javaFileListFlavor)

@OptIn(ExperimentalComposeUiApi::class)
private fun DragAndDropEvent.files(): List<File>? {
    val t = awtTransferable
    if (!t.isDataFlavorSupported(DataFlavor.javaFileListFlavor)) return null
    return (runCatching { t.getTransferData(DataFlavor.javaFileListFlavor) }.getOrNull() as? List<*>)?.filterIsInstance<File>()
}

/** The lock that says this copy of the app is running; kept (never closed) while it runs, and the system lets go of it when it ends. */
private var running: java.nio.channels.FileLock? = null

/** Whether this is the only copy of the app running for this user (its lock file in the app's folder). */
private fun onlyCopy(dir: java.io.File): Boolean = try {
    dir.mkdirs()
    val channel = java.io.RandomAccessFile(java.io.File(dir, "app.lock"), "rw").channel
    running = channel.tryLock()
    if (running == null) channel.close()
    running != null
} catch (_: java.nio.channels.OverlappingFileLockException) {
    false
} catch (_: java.io.IOException) {
    true                                    // (a folder that can't be locked: open, as before)
}

/** The window's first size: 1100 x 760 where that fits, else what the screen has room for, but never under the window's least. */
private fun startSize(): DpSize {
    val room = runCatching { java.awt.GraphicsEnvironment.getLocalGraphicsEnvironment().maximumWindowBounds }.getOrNull()
        ?: return DpSize(1100.dp, 760.dp)
    // (AWT's sizes are in the same scaled units as dp)
    return DpSize(minOf(1100, maxOf(760, room.width - 40)).dp, minOf(760, maxOf(560, room.height - 40)).dp)
}
